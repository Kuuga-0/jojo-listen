//! [`JoJoEngine`] — the thread-safe facade every native shell drives.
//!
//! It owns the SQLite connection (behind a mutex), the media directory, a
//! tokio runtime for LLM calls, and the optional background LAN sync
//! listener. All learning-state writes go through the merge-metadata-aware
//! `apply_*` layer ([`crate::db::clip_state`]) so local edits survive sync,
//! and the API key never touches this crate — LLM calls take it per request.
//!
//! Rust callers use this directly; `jojo-uniffi` wraps exactly these methods
//! for Swift and Kotlin.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};

use rusqlite::Connection;

use crate::db;
use crate::db::clip_state::{self, now_stamp};
use crate::db::models::{AbLoop, LineProgress, WatchProgress};
use crate::error::{CoreError, Result};
use crate::llm::{self, LlmClient, LlmConfig, LLMResponse};
use crate::subtitle::{self, SubtitleFormat, SubtitleRole, SubtitleTrack};
use crate::sync::discovery::{self, SyncListenerHandle};
use crate::sync::merge::DeviceId;
use crate::sync::{mirror, SyncRoundOutcome};

/// The settings key backing [`JoJoEngine::is_first_launch`].
const ONBOARDING_KEY: &str = "onboarding_shown";

/// One Clip as the clip list shows it: the learning state, the play state,
/// and the counts, all in one read.
#[derive(Debug, Clone, PartialEq)]
pub struct ClipSummary {
    pub id: i64,
    pub file_path: String,
    pub file_name: String,
    /// Cross-device identity (SHA-256 of the video bytes), when computed.
    pub content_hash: Option<String>,
    pub duration: Option<f64>,
    /// 100LS current Step (1..5), advisory.
    pub current_step: i32,
    /// Step-5 whole-clip Passes so far.
    pub pass_count: i32,
    /// The Pass goal (the "100").
    pub pass_target: i32,
    /// Where playback resumes, when the Clip has been watched.
    pub last_position_seconds: Option<f64>,
    /// Attached subtitle tracks (Native + Target).
    pub subtitle_count: i64,
    /// Lines currently on the Needs-work (待加强) list.
    pub needs_work_count: i64,
    pub created_at: String,
    pub last_watched_at: Option<String>,
}

/// The shared-domain facade: everything a shell needs from the core, behind
/// one thread-safe object.
pub struct JoJoEngine {
    conn: Arc<Mutex<Connection>>,
    /// The database file (sync rounds re-open it per round, like the desktop).
    db_path: PathBuf,
    /// Where clip files live; the LAN Mirror streams new files into
    /// `<media_dir>/library`.
    media_dir: PathBuf,
    /// This install's stable device id (for Merge attribution).
    device: DeviceId,
    /// Runtime for LLM (and any other async I/O) calls.
    runtime: tokio::runtime::Runtime,
    /// The background LAN sync listener, when started.
    sync_listener: Option<SyncListenerHandle>,
}

impl JoJoEngine {
    /// Open (and migrate) the database at `db_path`, with `media_dir` as the
    /// clip-library root.
    pub fn open(db_path: &Path, media_dir: &Path) -> Result<Self> {
        let conn = db::open(db_path)?;
        let device = clip_state::this_device(&conn)?;
        Ok(JoJoEngine {
            conn: Arc::new(Mutex::new(conn)),
            db_path: db_path.to_path_buf(),
            media_dir: media_dir.to_path_buf(),
            device,
            runtime: tokio::runtime::Runtime::new()?,
            sync_listener: None,
        })
    }

    /// An in-memory engine for tests and throwaway analysis (no LAN sync).
    pub fn open_in_memory() -> Result<Self> {
        let conn = db::open_in_memory()?;
        let device = clip_state::this_device(&conn)?;
        Ok(JoJoEngine {
            conn: Arc::new(Mutex::new(conn)),
            db_path: PathBuf::new(),
            media_dir: std::env::temp_dir(),
            device,
            runtime: tokio::runtime::Runtime::new()?,
            sync_listener: None,
        })
    }

    fn lock(&self) -> Result<MutexGuard<'_, Connection>> {
        self.conn
            .lock()
            .map_err(|_| CoreError::Database("database mutex poisoned".to_string()))
    }

    /// This install's sync device id.
    pub fn device_id(&self) -> &DeviceId {
        &self.device
    }

    // ============== Clips ==============

    /// Import a clip: record the video row, compute its content hash (the
    /// cross-device identity from ADR-0003), store the duration when known,
    /// and — when asked — auto-attach an adjacent subtitle file
    /// (`<stem>.srt` / `.ass` / `.ssa` / `.vtt` beside the video) as the
    /// Target track. Use [`JoJoEngine::attach_subtitle_file`] to attach a
    /// Native/Target track explicitly.
    pub fn import_clip(
        &self,
        file_path: &str,
        file_name: &str,
        duration: Option<f64>,
        auto_discover_subtitles: bool,
    ) -> Result<ClipSummary> {
        let hash = mirror::content_hash(Path::new(file_path))?;
        let conn = self.lock()?;

        let video_id = db::insert_video(&conn, file_path, file_name)?;
        clip_state::set_content_hash(&conn, video_id, &hash)?;
        if let Some(duration) = duration {
            db::update_video_duration(&conn, video_id, duration)?;
        }

        let attached = if auto_discover_subtitles {
            discover_adjacent_subtitle(Path::new(file_path))
        } else {
            None
        };
        if let Some((path, format)) = attached {
            let content = std::fs::read_to_string(&path)?;
            db::insert_subtitle(
                &conn,
                video_id,
                format.as_str(),
                None,
                &content,
                Some(SubtitleRole::Target.as_str()),
                false,
            )?;
        }

        drop(conn);
        self.get_clip(video_id)
    }

    /// Attach a subtitle file (any format) to a Clip in an explicit role.
    /// Re-attaching a role replaces its previous track (one track per role).
    pub fn attach_subtitle_file(
        &self,
        video_id: i64,
        subtitle_path: &str,
        role: SubtitleRole,
        language: Option<&str>,
    ) -> Result<SubtitleTrack> {
        let content = std::fs::read_to_string(subtitle_path)?;
        let format = subtitle::detect_subtitle_format(&content)
            .or_else(|| {
                Path::new(subtitle_path)
                    .extension()
                    .and_then(|e| SubtitleFormat::from_str_tag(&e.to_string_lossy()))
            })
            .ok_or_else(|| {
                CoreError::InvalidInput(format!(
                    "unrecognized subtitle format: {subtitle_path}"
                ))
            })?;
        self.attach_subtitle_content(video_id, &content, format, language, role, false)
    }

    /// Attach subtitle content already read (or LLM-generated) to a Clip.
    pub fn attach_subtitle_content(
        &self,
        video_id: i64,
        content: &str,
        format: SubtitleFormat,
        language: Option<&str>,
        role: SubtitleRole,
        is_generated: bool,
    ) -> Result<SubtitleTrack> {
        let cues = subtitle::parse_subtitle(content, format);
        let conn = self.lock()?;
        let id = db::insert_subtitle(
            &conn,
            video_id,
            format.as_str(),
            language,
            content,
            Some(role.as_str()),
            is_generated,
        )?;
        Ok(SubtitleTrack {
            id,
            video_id,
            format: format.as_str().to_string(),
            language: language.map(str::to_string),
            role: Some(role),
            is_generated,
            cues,
        })
    }

    /// Every subtitle track attached to a Clip, with its cues parsed.
    pub fn get_subtitle_tracks(&self, video_id: i64) -> Result<Vec<SubtitleTrack>> {
        let conn = self.lock()?;
        db::get_subtitles_by_video(&conn, video_id)?
            .into_iter()
            .map(|row| {
                let format = SubtitleFormat::from_str_tag(&row.format)
                    .unwrap_or(SubtitleFormat::Srt);
                Ok(SubtitleTrack {
                    id: row.id,
                    video_id: row.video_id,
                    format: row.format,
                    language: row.language,
                    role: row.role.as_deref().and_then(SubtitleRole::from_str_tag),
                    is_generated: row.is_generated,
                    cues: subtitle::parse_subtitle(&row.content_raw, format),
                })
            })
            .collect()
    }

    /// Every Clip with its full learning/play summary, most recently watched
    /// first.
    pub fn list_clips(&self) -> Result<Vec<ClipSummary>> {
        let conn = self.lock()?;
        let mut stmt = conn.prepare(
            "SELECT v.id, v.file_path, v.file_name, v.content_hash, v.duration,
                    v.current_step, v.pass_count, v.pass_target, v.created_at, v.last_watched_at,
                    (SELECT COUNT(*) FROM subtitles s WHERE s.video_id = v.id),
                    (SELECT COUNT(*) FROM line_progress lp
                     WHERE lp.video_id = v.id AND lp.needs_work = 1),
                    (SELECT wp.position_seconds FROM watch_progress wp WHERE wp.video_id = v.id)
             FROM videos v
             ORDER BY v.last_watched_at IS NULL, v.last_watched_at DESC, v.created_at DESC, v.id ASC",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok(ClipSummary {
                id: row.get(0)?,
                file_path: row.get(1)?,
                file_name: row.get(2)?,
                content_hash: row.get(3)?,
                duration: row.get(4)?,
                current_step: row.get(5)?,
                pass_count: row.get(6)?,
                pass_target: row.get(7)?,
                created_at: row.get(8)?,
                last_watched_at: row.get(9)?,
                subtitle_count: row.get(10)?,
                needs_work_count: row.get(11)?,
                last_position_seconds: row.get(12)?,
            })
        })?;
        Ok(rows.collect::<std::result::Result<Vec<_>, _>>()?)
    }

    /// One Clip's full summary.
    pub fn get_clip(&self, video_id: i64) -> Result<ClipSummary> {
        self.list_clips()?
            .into_iter()
            .find(|clip| clip.id == video_id)
            .ok_or_else(|| CoreError::NotFound(format!("clip {video_id}")))
    }

    /// Record a Clip's real duration once the shell's player has loaded
    /// it (the shell owns playback, so only it can measure — the legacy
    /// desktop's `update_video_duration` command, now on the shared core).
    pub fn update_clip_duration(&self, video_id: i64, duration: f64) -> Result<()> {
        let conn = self.lock()?;
        Ok(db::update_video_duration(&conn, video_id, duration)?)
    }

    // ============== Onboarding & settings ==============

    /// Whether the onboarding banner has not been shown yet (fresh install).
    pub fn is_first_launch(&self) -> Result<bool> {
        let conn = self.lock()?;
        Ok(db::get_setting(&conn, ONBOARDING_KEY)?.is_none())
    }

    /// Persist the onboarding-shown flag so the banner never re-appears.
    pub fn mark_onboarding_shown(&self) -> Result<()> {
        let conn = self.lock()?;
        db::set_setting(&conn, ONBOARDING_KEY, "true")?;
        Ok(())
    }

    /// Read a settings value (`settings` table, string-to-string).
    pub fn get_setting(&self, key: &str) -> Result<Option<String>> {
        let conn = self.lock()?;
        Ok(db::get_setting(&conn, key)?)
    }

    /// Write a settings value.
    pub fn set_setting(&self, key: &str, value: &str) -> Result<()> {
        let conn = self.lock()?;
        db::set_setting(&conn, key, value)?;
        Ok(())
    }

    // ============== 100LS learning state (merge-metadata aware) ==============

    /// Set the advisory current Step (clamped 1..=5), recording the write
    /// stamp so a Merge keeps the later Step.
    pub fn set_clip_step(&self, video_id: i64, step: i32) -> Result<()> {
        let conn = self.lock()?;
        clip_state::apply_set_clip_step(&conn, video_id, step, &self.device, now_stamp())?;
        Ok(())
    }

    /// Earn one whole-clip Pass and return the new count.
    pub fn increment_pass(&self, video_id: i64) -> Result<i32> {
        let conn = self.lock()?;
        Ok(clip_state::apply_pass_increment(&conn, video_id, &self.device)?)
    }

    /// Manual +/- correction of the Pass count.
    pub fn set_pass_count(&self, video_id: i64, pass_count: i32) -> Result<()> {
        let conn = self.lock()?;
        clip_state::apply_set_pass_count(&conn, video_id, &self.device, pass_count)?;
        Ok(())
    }

    /// Set the Pass goal (the "100"), per Clip.
    pub fn set_pass_target(&self, video_id: i64, pass_target: i32) -> Result<()> {
        let conn = self.lock()?;
        db::set_pass_target(&conn, video_id, pass_target)?;
        Ok(())
    }

    /// Record one Step-4 Drill of a line; returns the new Drill count.
    pub fn increment_drill(&self, video_id: i64, cue_index: i32) -> Result<i32> {
        let conn = self.lock()?;
        Ok(clip_state::apply_increment_drill(&conn, video_id, cue_index, &self.device)?)
    }

    /// Record `count` Drills of one line at once (Drill mode leaving a line
    /// reports its wrap count). Returns the new Drill count.
    pub fn increment_drill_by(&self, video_id: i64, cue_index: i32, count: u32) -> Result<i32> {
        let conn = self.lock()?;
        let mut current = 0;
        for _ in 0..count.max(1) {
            current = clip_state::apply_increment_drill(&conn, video_id, cue_index, &self.device)?;
        }
        Ok(current)
    }

    /// Mark / unmark one line as Needs-work (待加强).
    pub fn set_needs_work(&self, video_id: i64, cue_index: i32, needs_work: bool) -> Result<()> {
        let conn = self.lock()?;
        clip_state::apply_set_needs_work(&conn, video_id, cue_index, needs_work, now_stamp())?;
        Ok(())
    }

    /// All per-line state (Drill counts + Needs-work) for a Clip.
    pub fn get_line_progress(&self, video_id: i64) -> Result<Vec<LineProgress>> {
        let conn = self.lock()?;
        Ok(db::get_line_progress(&conn, video_id)?)
    }

    // ============== Playback progress ==============

    /// Persist the playhead (with the stamp that keeps Merged positions
    /// sane).
    pub fn save_progress(
        &self,
        video_id: i64,
        position_seconds: f64,
        playback_rate: f64,
        last_position: i64,
    ) -> Result<()> {
        let conn = self.lock()?;
        clip_state::apply_save_progress(
            &conn,
            video_id,
            position_seconds,
            playback_rate,
            last_position,
            &self.device,
            now_stamp(),
        )?;
        Ok(())
    }

    /// Where playback resumes, when the Clip has been watched.
    pub fn get_progress(&self, video_id: i64) -> Result<Option<WatchProgress>> {
        let conn = self.lock()?;
        Ok(db::get_watch_progress(&conn, video_id)?)
    }

    // ============== A–B loops ==============

    /// Save an A–B loop (merge-safe: membership keyed by content).
    pub fn insert_ab_loop(
        &self,
        video_id: i64,
        start_time: f64,
        end_time: f64,
        label: Option<&str>,
    ) -> Result<i64> {
        let conn = self.lock()?;
        Ok(clip_state::apply_insert_ab_loop(
            &conn,
            video_id,
            start_time,
            end_time,
            label,
            now_stamp(),
        )?)
    }

    /// Delete an A–B loop (recorded as a Merge tombstone).
    pub fn delete_ab_loop(&self, loop_id: i64) -> Result<()> {
        let conn = self.lock()?;
        clip_state::apply_delete_ab_loop(&conn, loop_id, now_stamp())?;
        Ok(())
    }

    /// All saved A–B loops for a Clip, ordered by start time.
    pub fn get_ab_loops(&self, video_id: i64) -> Result<Vec<AbLoop>> {
        let conn = self.lock()?;
        Ok(db::get_ab_loops_by_video(&conn, video_id)?)
    }

    // ============== LLM (API key passed per call — never stored) ==============

    /// Analyze a sentence (cache-first). The `api_key` comes from the shell's
    /// Keychain/Keystore and is used for this request only. The DB lock is
    /// taken only for the cache lookup/write — never held across the network
    /// call, so a slow request never freezes other engine calls.
    pub fn analyze_sentence(
        &self,
        sentence: &str,
        context: &[String],
        api_key: &str,
    ) -> Result<LLMResponse> {
        let key = llm::analysis_cache_key(sentence);
        let client = {
            let conn = self.lock()?;
            if let Some(cached) = llm::cached_llm_response(&conn, &key)? {
                return Ok(cached);
            }
            LlmClient::open(&conn)?
        };
        let response =
            self.runtime
                .block_on(client.analyze_sentence(sentence, context, api_key))?;
        let conn = self.lock()?;
        llm::store_llm_response(&conn, &key, &response)?;
        Ok(response)
    }

    /// Analyze a single word in context (cache-first), same lock discipline.
    pub fn analyze_word(
        &self,
        word: &str,
        context: &[String],
        api_key: &str,
    ) -> Result<LLMResponse> {
        let key = llm::word_cache_key(word);
        let client = {
            let conn = self.lock()?;
            if let Some(cached) = llm::cached_llm_response(&conn, &key)? {
                return Ok(cached);
            }
            LlmClient::open(&conn)?
        };
        let response = self
            .runtime
            .block_on(client.analyze_word(word, context, api_key))?;
        let conn = self.lock()?;
        llm::store_llm_response(&conn, &key, &response)?;
        Ok(response)
    }

    /// Translate Target cue lines into Native translations, lazily and
    /// cache-first (the ADR-0002 hybrid Native view). Per line the DB lock is
    /// only held for the cache lookup/write; the request runs unlocked.
    pub fn translate_native_lines(
        &self,
        lines: &[String],
        api_key: &str,
    ) -> Result<Vec<String>> {
        let client = {
            let conn = self.lock()?;
            LlmClient::open(&conn)?
        };
        let mut out = Vec::with_capacity(lines.len());
        for line in lines {
            let trimmed = line.trim();
            if trimmed.is_empty() {
                out.push(String::new());
                continue;
            }
            {
                let conn = self.lock()?;
                if let Some(cached) = llm::cached_native_translation(&conn, trimmed)? {
                    out.push(cached);
                    continue;
                }
            }
            let native = self
                .runtime
                .block_on(client.translate_native(trimmed, api_key))?;
            if !native.is_empty() {
                let conn = self.lock()?;
                llm::store_native_translation(&conn, trimmed, &native)?;
            }
            out.push(native);
        }
        Ok(out)
    }

    /// The active LLM configuration (for settings UIs).
    pub fn llm_config(&self) -> Result<LlmConfig> {
        let conn = self.lock()?;
        Ok(LlmConfig::from_settings(&conn)?)
    }

    // ============== LAN sync (ADR-0003) ==============

    /// One-shot LAN sync: discover peers for up to `timeout_secs` and run one
    /// two-phase round against the first dialable peer. "No peers found" is
    /// a normal outcome, surfaced in the [`SyncRoundOutcome`] status.
    pub fn sync_now(&self, timeout_secs: u64) -> Result<SyncRoundOutcome> {
        if self.db_path.as_os_str().is_empty() {
            return Err(CoreError::Sync(
                "in-memory database cannot sync over the LAN".to_string(),
            ));
        }
        let library_dir = self.media_dir.join("library");
        Ok(discovery::sync_now(&self.db_path, &library_dir, timeout_secs))
    }

    /// Start the background LAN sync listener (mDNS advertise + browse +
    /// accept). Idempotent-ish: a running listener is stopped first so there
    /// is never more than one.
    pub fn start_sync_listener(&mut self) -> Result<()> {
        if self.db_path.as_os_str().is_empty() {
            return Err(CoreError::Sync(
                "in-memory database cannot sync over the LAN".to_string(),
            ));
        }
        self.stop_sync_listener()?;
        let handle =
            discovery::start(self.db_path.clone(), self.media_dir.join("library"))
                .map_err(CoreError::Sync)?;
        self.sync_listener = Some(handle);
        Ok(())
    }

    /// Stop the background listener, if running. Clean: mDNS down, threads
    /// joined.
    pub fn stop_sync_listener(&mut self) -> Result<()> {
        if let Some(handle) = self.sync_listener.take() {
            handle
                .stop()
                .map_err(|e| CoreError::Sync(format!("sync listener shutdown failed: {e}")))?;
        }
        Ok(())
    }
}

/// Find an adjacent subtitle file for a video (`<stem>.srt/.ass/.ssa/.vtt`),
/// returning its path and detected format. First match wins; the auto
/// discovery attaches it as the Target track.
fn discover_adjacent_subtitle(video_path: &Path) -> Option<(PathBuf, SubtitleFormat)> {
    let stem = video_path.file_stem()?.to_string_lossy().into_owned();
    let parent = video_path.parent()?;
    for format in [
        SubtitleFormat::Srt,
        SubtitleFormat::Ass,
        SubtitleFormat::Vtt,
    ] {
        let candidate = parent.join(format!("{stem}.{}", format.file_extension()));
        if candidate.exists() {
            return Some((candidate, format));
        }
    }
    // `.ssa` files parse with the ASS parser too.
    let ssa = parent.join(format!("{stem}.ssa"));
    if ssa.exists() {
        return Some((ssa, SubtitleFormat::Ass));
    }
    None
}

impl Drop for JoJoEngine {
    fn drop(&mut self) {
        // Best-effort listener shutdown; the handle's Drop would leave the
        // mDNS daemon to its own devices otherwise.
        let _ = self.stop_sync_listener();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::study::{StudyStep, SubtitleMode};
    use crate::subtitle::SubtitleCue;

    fn engine() -> JoJoEngine {
        JoJoEngine::open_in_memory().unwrap()
    }

    #[test]
    fn onboarding_shows_once() {
        let e = engine();
        assert!(e.is_first_launch().unwrap());
        e.mark_onboarding_shown().unwrap();
        assert!(!e.is_first_launch().unwrap());
    }

    #[test]
    fn settings_round_trip() {
        let e = engine();
        assert_eq!(e.get_setting("llm_model").unwrap(), None);
        e.set_setting("llm_model", "gpt-4o").unwrap();
        assert_eq!(e.get_setting("llm_model").unwrap(), Some("gpt-4o".to_string()));
    }

    #[test]
    fn import_clip_hashes_and_summarizes() {
        let dir = tempfile::tempdir().unwrap();
        let video = dir.path().join("clip.mp4");
        std::fs::write(&video, b"fake video bytes").unwrap();

        let e = engine();
        let clip = e
            .import_clip(&video.display().to_string(), "clip.mp4", Some(42.5), false)
            .unwrap();

        assert_eq!(clip.file_name, "clip.mp4");
        assert_eq!(clip.duration, Some(42.5));
        assert_eq!(
            clip.content_hash.as_deref(),
            Some(mirror::content_hash(&video).unwrap().as_str())
        );
        assert_eq!(clip.current_step, 1);
        assert_eq!(clip.pass_target, 100);

        let all = e.list_clips().unwrap();
        assert_eq!(all.len(), 1);
        assert_eq!(all[0].id, clip.id);
    }

    #[test]
    fn import_clip_auto_discovers_adjacent_srt() {
        let dir = tempfile::tempdir().unwrap();
        let video = dir.path().join("movie.mp4");
        std::fs::write(&video, b"video!").unwrap();
        let srt = dir.path().join("movie.srt");
        std::fs::write(
            &srt,
            "1\n00:00:01,000 --> 00:00:03,000\nHello World",
        )
        .unwrap();

        let e = engine();
        let clip = e
            .import_clip(&video.display().to_string(), "movie.mp4", None, true)
            .unwrap();
        assert_eq!(clip.subtitle_count, 1);

        let tracks = e.get_subtitle_tracks(clip.id).unwrap();
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0].role, Some(SubtitleRole::Target));
        assert_eq!(tracks[0].cues.len(), 1);
        assert_eq!(tracks[0].cues[0].text, "Hello World");
    }

    #[test]
    fn import_clip_auto_discovers_adjacent_ass_and_vtt() {
        for (ext, content) in [
            (
                "ass",
                "[Script Info]\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello",
            ),
            (
                "vtt",
                "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello",
            ),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let video = dir.path().join("clip.mp4");
            std::fs::write(&video, b"v").unwrap();
            std::fs::write(dir.path().join(format!("clip.{ext}")), content).unwrap();

            let e = engine();
            let clip = e
                .import_clip(&video.display().to_string(), "clip.mp4", None, true)
                .unwrap();
            let tracks = e.get_subtitle_tracks(clip.id).unwrap();
            assert_eq!(tracks.len(), 1, "{ext} should attach");
            assert_eq!(tracks[0].cues[0].text, "Hello");
        }
    }

    #[test]
    fn attach_subtitle_replaces_per_role() {
        let dir = tempfile::tempdir().unwrap();
        let video = dir.path().join("clip.mp4");
        std::fs::write(&video, b"v").unwrap();
        let e = engine();
        let clip = e
            .import_clip(&video.display().to_string(), "clip.mp4", None, false)
            .unwrap();

        let srt = dir.path().join("target.srt");
        std::fs::write(&srt, "1\n00:00:01,000 --> 00:00:03,000\nUn").unwrap();
        e.attach_subtitle_file(clip.id, &srt.display().to_string(), SubtitleRole::Target, Some("ja"))
            .unwrap();
        // Re-attach the target role: replaces, not duplicates.
        std::fs::write(&srt, "1\n00:00:01,000 --> 00:00:03,000\nDeux").unwrap();
        e.attach_subtitle_file(clip.id, &srt.display().to_string(), SubtitleRole::Target, Some("ja"))
            .unwrap();
        // And a native track alongside it.
        e.attach_subtitle_content(
            clip.id,
            "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nTwo",
            SubtitleFormat::Vtt,
            Some("en"),
            SubtitleRole::Native,
            true,
        )
        .unwrap();

        let tracks = e.get_subtitle_tracks(clip.id).unwrap();
        assert_eq!(tracks.len(), 2);
        let target = tracks.iter().find(|t| t.role == Some(SubtitleRole::Target)).unwrap();
        assert_eq!(target.cues[0].text, "Deux");
        assert!(!target.is_generated);
        let native = tracks.iter().find(|t| t.role == Some(SubtitleRole::Native)).unwrap();
        assert_eq!(native.cues[0].text, "Two");
        assert!(native.is_generated);
    }

    #[test]
    fn update_clip_duration_persists_for_the_summary() {
        let e = engine();
        let dir = tempfile::tempdir().unwrap();
        let video = dir.path().join("clip.mp4");
        std::fs::write(&video, b"v").unwrap();
        let clip = e
            .import_clip(&video.display().to_string(), "clip.mp4", None, false)
            .unwrap();
        assert_eq!(clip.duration, None);

        // The shell's player measured the real length.
        e.update_clip_duration(clip.id, 187.5).unwrap();

        assert_eq!(e.get_clip(clip.id).unwrap().duration, Some(187.5));
    }

    #[test]
    fn learning_state_flows_through_merge_aware_paths() {
        let e = engine();
        let dir = tempfile::tempdir().unwrap();
        let video = dir.path().join("c.mp4");
        std::fs::write(&video, b"v").unwrap();
        let clip = e.import_clip(&video.display().to_string(), "c.mp4", None, false).unwrap();

        // Step advances by hand, clamped.
        e.set_clip_step(clip.id, 5).unwrap();
        e.set_clip_step(clip.id, 99).unwrap();
        assert_eq!(e.get_clip(clip.id).unwrap().current_step, 5);

        // Passes accrue; manual correction clamps at 0.
        assert_eq!(e.increment_pass(clip.id).unwrap(), 1);
        assert_eq!(e.increment_pass(clip.id).unwrap(), 2);
        e.set_pass_count(clip.id, 1).unwrap();
        e.set_pass_count(clip.id, -5).unwrap();
        assert_eq!(e.get_clip(clip.id).unwrap().pass_count, 0);

        e.set_pass_target(clip.id, 50).unwrap();
        assert_eq!(e.get_clip(clip.id).unwrap().pass_target, 50);

        // Drills per line, Needs-work marks, and the summary counts.
        assert_eq!(e.increment_drill(clip.id, 3).unwrap(), 1);
        assert_eq!(e.increment_drill_by(clip.id, 3, 2).unwrap(), 3);
        e.set_needs_work(clip.id, 3, true).unwrap();
        e.set_needs_work(clip.id, 7, true).unwrap();

        let summary = e.get_clip(clip.id).unwrap();
        assert_eq!(summary.needs_work_count, 2);
        let lines = e.get_line_progress(clip.id).unwrap();
        assert_eq!(lines.iter().find(|l| l.cue_index == 3).unwrap().drill_count, 3);
    }

    #[test]
    fn progress_persists_and_resumes() {
        let e = engine();
        let dir = tempfile::tempdir().unwrap();
        let video = dir.path().join("c.mp4");
        std::fs::write(&video, b"v").unwrap();
        let clip = e.import_clip(&video.display().to_string(), "c.mp4", None, false).unwrap();

        assert!(e.get_progress(clip.id).unwrap().is_none());
        e.save_progress(clip.id, 30.5, 1.25, 30_500).unwrap();
        let progress = e.get_progress(clip.id).unwrap().unwrap();
        assert_eq!(progress.position_seconds, 30.5);
        assert_eq!(progress.playback_rate, 1.25);

        let summary = e.get_clip(clip.id).unwrap();
        assert_eq!(summary.last_position_seconds, Some(30.5));
    }

    #[test]
    fn ab_loops_save_and_delete() {
        let e = engine();
        let dir = tempfile::tempdir().unwrap();
        let video = dir.path().join("c.mp4");
        std::fs::write(&video, b"v").unwrap();
        let clip = e.import_clip(&video.display().to_string(), "c.mp4", None, false).unwrap();

        let id = e.insert_ab_loop(clip.id, 10.0, 20.0, Some("intro")).unwrap();
        let loops = e.get_ab_loops(clip.id).unwrap();
        assert_eq!(loops.len(), 1);
        assert_eq!(loops[0].label.as_deref(), Some("intro"));

        e.delete_ab_loop(id).unwrap();
        assert!(e.get_ab_loops(clip.id).unwrap().is_empty());
    }

    #[test]
    fn in_memory_engine_cannot_sync_but_says_so_cleanly() {
        let mut e = engine();
        assert!(matches!(
            e.sync_now(1),
            Err(CoreError::Sync(_))
        ));
        assert!(e.start_sync_listener().is_err());
    }

    #[test]
    fn engine_is_send_and_sync_for_uniffi_threads() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<JoJoEngine>();
        assert_send_sync::<ClipSummary>();
    }

    #[test]
    fn study_advisories_are_reachable_through_the_engine_types() {
        // The engine re-exports nothing new here; this pins the advisory
        // behavior shells build their defaults from.
        assert_eq!(
            crate::study::default_subtitle_mode_for_step(StudyStep::Step2),
            SubtitleMode::Native
        );
    }

    #[test]
    fn cues_for_a_track_are_parsed_on_demand() {
        let e = engine();
        let dir = tempfile::tempdir().unwrap();
        let video = dir.path().join("c.mp4");
        std::fs::write(&video, b"v").unwrap();
        let clip = e.import_clip(&video.display().to_string(), "c.mp4", None, false).unwrap();
        e.attach_subtitle_content(
            clip.id,
            "1\n00:00:01,000 --> 00:00:03,000\nこんにちは世界",
            SubtitleFormat::Srt,
            Some("ja"),
            SubtitleRole::Target,
            false,
        )
        .unwrap();

        let tracks = e.get_subtitle_tracks(clip.id).unwrap();
        let cues: Vec<SubtitleCue> = tracks[0].cues.clone();
        assert_eq!(cues[0].text, "こんにちは世界");
        // Hiragana run → one token, then one token per Han ideograph.
        assert_eq!(
            crate::subtitle::segment_words(&cues[0].text)
                .iter()
                .map(|t| t.word.clone())
                .collect::<Vec<_>>(),
            vec!["こんにちは", "世", "界"]
        );
    }
}
