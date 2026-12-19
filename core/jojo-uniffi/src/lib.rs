//! The UniFFI bridge over [`jojo_core`]: one `JoJoCore` object the native
//! shells (macOS AppKit/SwiftUI, iOS SwiftUI, Android Jetpack Compose) drive,
//! plus the records/enums/handles that make the whole domain idiomatic in
//! Swift and Kotlin.
//!
//! Everything here is a thin translation layer — all logic lives in
//! `jojo-core`. Types mirror the core's 1:1 (with `From` conversions), the
//! error is a UniFFI-friendly copy of [`jojo_core::CoreError`], and the
//! playback state machines are wrapped in `…Handle` objects the shells tick
//! from their player callbacks. The ADR-0005 Remote GATT codec is exported
//! as plain records/enums plus encode/decode free functions so the shells'
//! BLE stacks speak the exact same bytes as the DinMeter firmware.

use std::sync::Mutex;

use jojo_core::db::models as core_models;
use jojo_core::engine::{ClipSummary as CoreClipSummary, JoJoEngine};
use jojo_core::llm as core_llm;
use jojo_core::remote::{
    self as core_remote, RemoteCommand as CoreRemoteCommand,
    RemoteCommandPacket as CoreRemoteCommandPacket, RemoteFeedback as CoreRemoteFeedback,
    RemoteFeedbackKind as CoreRemoteFeedbackKind, RemoteProtocolError,
    RemoteState as CoreRemoteState,
};
use jojo_core::study::{self as core_study, AbLoopError, AbLoopState as CoreAbLoopState, DrillMode as CoreDrillMode, LoopAction as CoreLoopAction, PassTracker as CorePassTracker};
use jojo_core::subtitle::{self as core_subtitle, SubtitleCue as CoreSubtitleCue};
use jojo_core::sync::SyncRoundOutcome as CoreSyncRoundOutcome;
use jojo_core::{CoreError as CoreErrorInner, Result as CoreResult};

// =====================================================================
// Error
// =====================================================================

/// Everything the bridge can fail with — a UniFFI-exposed copy of
/// `jojo_core::CoreError` (fieldless enums don't carry messages well across
/// FFI, so variants stay flat and messages go into the display string).
#[derive(Debug, thiserror::Error, uniffi::Error)]
#[non_exhaustive]
pub enum CoreError {
    /// SQLite persistence failure.
    #[error("database error")]
    Database,
    /// Filesystem failure.
    #[error("io error")]
    Io,
    /// LLM request/parse failure.
    #[error("llm error")]
    Llm,
    /// LAN sync failure.
    #[error("sync error")]
    Sync,
    /// Missing/invalid runtime input (e.g. no API key).
    #[error("invalid input")]
    InvalidInput,
    /// A requested record does not exist.
    #[error("not found")]
    NotFound,
}

impl From<CoreErrorInner> for CoreError {
    fn from(e: CoreErrorInner) -> Self {
        match e {
            CoreErrorInner::Database(_) => CoreError::Database,
            CoreErrorInner::Io(_) => CoreError::Io,
            CoreErrorInner::Llm(_) => CoreError::Llm,
            CoreErrorInner::Sync(_) => CoreError::Sync,
            CoreErrorInner::InvalidInput(_) => CoreError::InvalidInput,
            CoreErrorInner::NotFound(_) => CoreError::NotFound,
            _ => CoreError::Database,
        }
    }
}

/// Bridge-wide result alias.
type Result<T> = std::result::Result<T, CoreError>;

fn map_err<T>(result: CoreResult<T>) -> Result<T> {
    result.map_err(CoreError::from)
}

// =====================================================================
// Enums (mirror of the core's)
// =====================================================================

/// One of the five canonical 100LS stages. Advisory — advanced by hand.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum StudyStep {
    /// Blind watch.
    Step1,
    /// Native-subtitle watch.
    Step2,
    /// Target-subtitle + lookup.
    Step3,
    /// Line-by-line shadowing.
    Step4,
    /// Subtitle-off ×100.
    Step5,
}

impl From<core_study::StudyStep> for StudyStep {
    fn from(step: core_study::StudyStep) -> Self {
        use core_study::StudyStep as S;
        match step {
            S::Step1 => StudyStep::Step1,
            S::Step2 => StudyStep::Step2,
            S::Step3 => StudyStep::Step3,
            S::Step4 => StudyStep::Step4,
            S::Step5 => StudyStep::Step5,
        }
    }
}

impl From<StudyStep> for core_study::StudyStep {
    fn from(step: StudyStep) -> Self {
        core_study::StudyStep::from_i32(match step {
            StudyStep::Step1 => 1,
            StudyStep::Step2 => 2,
            StudyStep::Step3 => 3,
            StudyStep::Step4 => 4,
            StudyStep::Step5 => 5,
        })
    }
}

/// Which subtitle track a player Surface shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SubtitleMode {
    /// Blind.
    Off,
    /// The learner's language.
    Native,
    /// The language being learned.
    Target,
    /// Both tracks at once.
    Dual,
}

impl From<core_study::SubtitleMode> for SubtitleMode {
    fn from(mode: core_study::SubtitleMode) -> Self {
        use core_study::SubtitleMode as M;
        match mode {
            M::Off => SubtitleMode::Off,
            M::Native => SubtitleMode::Native,
            M::Target => SubtitleMode::Target,
            M::Dual => SubtitleMode::Dual,
        }
    }
}

impl From<SubtitleMode> for core_study::SubtitleMode {
    fn from(mode: SubtitleMode) -> Self {
        match mode {
            SubtitleMode::Off => core_study::SubtitleMode::Off,
            SubtitleMode::Native => core_study::SubtitleMode::Native,
            SubtitleMode::Target => core_study::SubtitleMode::Target,
            SubtitleMode::Dual => core_study::SubtitleMode::Dual,
        }
    }
}

/// A subtitle file format the parser understands.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SubtitleFormat {
    /// SubRip (`.srt`).
    Srt,
    /// Advanced SubStation Alpha (`.ass` / `.ssa`).
    Ass,
    /// WebVTT (`.vtt`).
    Vtt,
}

impl From<core_subtitle::SubtitleFormat> for SubtitleFormat {
    fn from(format: core_subtitle::SubtitleFormat) -> Self {
        use core_subtitle::SubtitleFormat as F;
        match format {
            F::Srt => SubtitleFormat::Srt,
            F::Ass => SubtitleFormat::Ass,
            F::Vtt => SubtitleFormat::Vtt,
        }
    }
}

impl From<SubtitleFormat> for core_subtitle::SubtitleFormat {
    fn from(format: SubtitleFormat) -> Self {
        match format {
            SubtitleFormat::Srt => core_subtitle::SubtitleFormat::Srt,
            SubtitleFormat::Ass => core_subtitle::SubtitleFormat::Ass,
            SubtitleFormat::Vtt => core_subtitle::SubtitleFormat::Vtt,
        }
    }
}

/// The 100LS role a subtitle track plays.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SubtitleRole {
    /// The learner's language (Step 2).
    Native,
    /// The language being learned (Steps 3–4).
    Target,
}

impl From<core_subtitle::SubtitleRole> for SubtitleRole {
    fn from(role: core_subtitle::SubtitleRole) -> Self {
        match role {
            core_subtitle::SubtitleRole::Native => SubtitleRole::Native,
            core_subtitle::SubtitleRole::Target => SubtitleRole::Target,
        }
    }
}

impl From<SubtitleRole> for core_subtitle::SubtitleRole {
    fn from(role: SubtitleRole) -> Self {
        match role {
            SubtitleRole::Native => core_subtitle::SubtitleRole::Native,
            SubtitleRole::Target => core_subtitle::SubtitleRole::Target,
        }
    }
}

/// The manual A–B loop's state-machine shape.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AbLoopStatus {
    /// No loop placed.
    Idle,
    /// A placed, B not yet.
    ASet,
    /// Both points placed, not yet looping.
    AbSet,
    /// Actively looping.
    Looping,
}

impl From<core_study::AbLoopStatus> for AbLoopStatus {
    fn from(status: core_study::AbLoopStatus) -> Self {
        use core_study::AbLoopStatus as S;
        match status {
            S::Idle => AbLoopStatus::Idle,
            S::ASet => AbLoopStatus::ASet,
            S::AbSet => AbLoopStatus::AbSet,
            S::Looping => AbLoopStatus::Looping,
        }
    }
}

/// What a playback tick should do about the running loop.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum LoopAction {
    /// Stay put.
    None,
    /// Passed B — jump back to `a_time` (one completed repetition).
    WrapBack { a_time: f64 },
    /// Fell before A — snap back to `a_time`.
    CorrectBack { a_time: f64 },
}

impl From<CoreLoopAction> for LoopAction {
    fn from(action: CoreLoopAction) -> Self {
        match action {
            CoreLoopAction::None => LoopAction::None,
            CoreLoopAction::WrapBack { a_time } => LoopAction::WrapBack { a_time },
            CoreLoopAction::CorrectBack { a_time } => LoopAction::CorrectBack { a_time },
        }
    }
}

// =====================================================================
// Records (mirror of the core's)
// =====================================================================

/// A single subtitle cue (timed text entry).
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SubtitleCue {
    /// Unique id (SRT number, ASS layer, VTT id).
    pub id: String,
    /// Start time in seconds.
    pub start_time: f64,
    /// End time in seconds.
    pub end_time: f64,
    /// Cleaned text (tags stripped, newlines flattened).
    pub text: String,
    /// Original text with formatting preserved.
    pub original_text: String,
}

impl From<CoreSubtitleCue> for SubtitleCue {
    fn from(cue: CoreSubtitleCue) -> Self {
        SubtitleCue {
            id: cue.id,
            start_time: cue.start_time,
            end_time: cue.end_time,
            text: cue.text,
            original_text: cue.original_text,
        }
    }
}

impl From<SubtitleCue> for CoreSubtitleCue {
    fn from(cue: SubtitleCue) -> Self {
        CoreSubtitleCue {
            id: cue.id,
            start_time: cue.start_time,
            end_time: cue.end_time,
            text: cue.text,
            original_text: cue.original_text,
        }
    }
}

/// A parsed subtitle track attached to a Clip.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SubtitleTrack {
    pub id: i64,
    pub video_id: i64,
    pub format: String,
    pub language: Option<String>,
    pub role: Option<SubtitleRole>,
    pub is_generated: bool,
    pub cues: Vec<SubtitleCue>,
}

impl From<core_subtitle::SubtitleTrack> for SubtitleTrack {
    fn from(track: core_subtitle::SubtitleTrack) -> Self {
        SubtitleTrack {
            id: track.id,
            video_id: track.video_id,
            format: track.format,
            language: track.language,
            role: track.role.map(SubtitleRole::from),
            is_generated: track.is_generated,
            cues: track.cues.into_iter().map(SubtitleCue::from).collect(),
        }
    }
}

/// A clickable word/token in a cue (UTF-16 indices).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct WordToken {
    pub word: String,
    pub is_punctuation: bool,
    pub start_index: u32,
    pub end_index: u32,
}

impl From<core_subtitle::WordToken> for WordToken {
    fn from(token: core_subtitle::WordToken) -> Self {
        WordToken {
            word: token.word,
            is_punctuation: token.is_punctuation,
            start_index: token.start_index,
            end_index: token.end_index,
        }
    }
}

/// One Clip as the clip list shows it.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ClipSummary {
    pub id: i64,
    pub file_path: String,
    pub file_name: String,
    pub content_hash: Option<String>,
    pub duration: Option<f64>,
    pub current_step: i32,
    pub pass_count: i32,
    pub pass_target: i32,
    pub last_position_seconds: Option<f64>,
    pub subtitle_count: i64,
    pub needs_work_count: i64,
    pub created_at: String,
    pub last_watched_at: Option<String>,
}

impl From<CoreClipSummary> for ClipSummary {
    fn from(clip: CoreClipSummary) -> Self {
        ClipSummary {
            id: clip.id,
            file_path: clip.file_path,
            file_name: clip.file_name,
            content_hash: clip.content_hash,
            duration: clip.duration,
            current_step: clip.current_step,
            pass_count: clip.pass_count,
            pass_target: clip.pass_target,
            last_position_seconds: clip.last_position_seconds,
            subtitle_count: clip.subtitle_count,
            needs_work_count: clip.needs_work_count,
            created_at: clip.created_at,
            last_watched_at: clip.last_watched_at,
        }
    }
}

/// Per-line Step-4 state: Drill count + Needs-work flag.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LineProgress {
    pub id: i64,
    pub video_id: i64,
    pub cue_index: i32,
    pub drill_count: i32,
    pub needs_work: bool,
    pub updated_at: String,
}

impl From<core_models::LineProgress> for LineProgress {
    fn from(line: core_models::LineProgress) -> Self {
        LineProgress {
            id: line.id,
            video_id: line.video_id,
            cue_index: line.cue_index,
            drill_count: line.drill_count,
            needs_work: line.needs_work,
            updated_at: line.updated_at,
        }
    }
}

/// A saved playback position.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct WatchProgress {
    pub id: i64,
    pub video_id: i64,
    pub position_seconds: f64,
    pub playback_rate: f64,
    pub last_position: i64,
}

impl From<core_models::WatchProgress> for WatchProgress {
    fn from(p: core_models::WatchProgress) -> Self {
        WatchProgress {
            id: p.id,
            video_id: p.video_id,
            position_seconds: p.position_seconds,
            playback_rate: p.playback_rate,
            last_position: p.last_position,
        }
    }
}

/// A saved A–B loop.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AbLoop {
    pub id: i64,
    pub video_id: i64,
    pub start_time: f64,
    pub end_time: f64,
    pub label: Option<String>,
    pub created_at: String,
}

impl From<core_models::AbLoop> for AbLoop {
    fn from(l: core_models::AbLoop) -> Self {
        AbLoop {
            id: l.id,
            video_id: l.video_id,
            start_time: l.start_time,
            end_time: l.end_time,
            label: l.label,
            created_at: l.created_at,
        }
    }
}

/// Response from LLM analysis of a sentence or word.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LlmResponse {
    pub translation: String,
    pub usage_context: Vec<LlmUsageContext>,
    pub grammar_notes: Vec<LlmGrammarNote>,
    pub vocabulary: Vec<LlmVocabularyItem>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LlmUsageContext {
    pub example: String,
    pub explanation: String,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LlmGrammarNote {
    pub point: String,
    pub explanation: String,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LlmVocabularyItem {
    pub word: String,
    pub definition: String,
    pub pronunciation: String,
}

impl From<core_llm::LLMResponse> for LlmResponse {
    fn from(r: core_llm::LLMResponse) -> Self {
        LlmResponse {
            translation: r.translation,
            usage_context: r
                .usage_context
                .into_iter()
                .map(|u| LlmUsageContext {
                    example: u.example,
                    explanation: u.explanation,
                })
                .collect(),
            grammar_notes: r
                .grammar_notes
                .into_iter()
                .map(|g| LlmGrammarNote {
                    point: g.point,
                    explanation: g.explanation,
                })
                .collect(),
            vocabulary: r
                .vocabulary
                .into_iter()
                .map(|v| LlmVocabularyItem {
                    word: v.word,
                    definition: v.definition,
                    pronunciation: v.pronunciation,
                })
                .collect(),
        }
    }
}

/// Where LLM requests go (from the `llm_api_url` / `llm_model` settings).
/// Never carries the API key — that is per-call from the Keychain.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LlmConfig {
    pub api_url: String,
    pub model: String,
}

impl From<core_llm::LlmConfig> for LlmConfig {
    fn from(c: core_llm::LlmConfig) -> Self {
        LlmConfig {
            api_url: c.api_url,
            model: c.model,
        }
    }
}

/// A full one-shot LAN sync report (ADR-0003).
#[derive(Debug, Clone, PartialEq, Eq, Default, uniffi::Record)]
pub struct SyncRoundOutcome {
    /// Distinct peers that resolved over mDNS during the round.
    pub peers_found: u32,
    /// Shared Clips field-level merged from peers.
    pub clips_merged: u32,
    /// Whole Clips Mirrored in from peers.
    pub clips_mirrored_in: u32,
    /// Whole Clips Mirrored out to peers.
    pub clips_mirrored_out: u32,
    /// Non-fatal per-peer errors.
    pub errors: Vec<String>,
    /// One-line human status (e.g. "no peers found").
    pub status: String,
}

impl From<CoreSyncRoundOutcome> for SyncRoundOutcome {
    fn from(outcome: CoreSyncRoundOutcome) -> Self {
        SyncRoundOutcome {
            peers_found: outcome.peers_found as u32,
            clips_merged: outcome.clips_merged as u32,
            clips_mirrored_in: outcome.clips_mirrored_in as u32,
            clips_mirrored_out: outcome.clips_mirrored_out as u32,
            errors: outcome.errors,
            status: outcome.status,
        }
    }
}

/// What leaving (or moving off) a drilled line reports.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct DrillDeparture {
    /// The cue index of the line being left.
    pub cue_index: i32,
    /// Completed loop wraps on that line.
    pub wraps: u32,
}

impl From<core_study::DrillDeparture> for DrillDeparture {
    fn from(d: core_study::DrillDeparture) -> Self {
        DrillDeparture {
            cue_index: d.cue_index,
            wraps: d.wraps,
        }
    }
}

/// One Drill-mode move: the line being left (to record its Drill count) and
/// the loop bounds now in force.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct DrillMove {
    /// The departed line.
    pub departure: DrillDeparture,
    /// The new loop's start time.
    pub start_time: f64,
    /// The new loop's end time.
    pub end_time: f64,
}

impl From<(core_study::DrillDeparture, (f64, f64))> for DrillMove {
    fn from(value: (core_study::DrillDeparture, (f64, f64))) -> Self {
        let (departure, (start_time, end_time)) = value;
        DrillMove {
            departure: DrillDeparture::from(departure),
            start_time,
            end_time,
        }
    }
}

// =====================================================================
// JoJoCore — the facade object
// =====================================================================

/// The shared-domain facade: everything a shell needs from the core.
///
/// Create one per app launch (or per database), keep it for the process's
/// life, and call it from any thread/queue. The API key for LLM calls is
/// passed per request — sourced by the shell from the OS Keychain/Keystore,
/// never stored here.
#[derive(uniffi::Object)]
pub struct JoJoCore {
    engine: Mutex<JoJoEngine>,
}

impl JoJoCore {
    fn lock(&self) -> Result<std::sync::MutexGuard<'_, JoJoEngine>> {
        self.engine.lock().map_err(|_| CoreError::Database)
    }
}

#[uniffi::export]
impl JoJoCore {
    /// Open (and migrate) the database at `db_path` with `media_dir` as the
    /// clip-library root.
    #[uniffi::constructor]
    pub fn new(db_path: String, media_dir: String) -> Result<Self> {
        let engine = map_err(JoJoEngine::open(
            std::path::Path::new(&db_path),
            std::path::Path::new(&media_dir),
        ))?;
        Ok(JoJoCore {
            engine: Mutex::new(engine),
        })
    }

    /// An in-memory engine (previews/tests — no LAN sync).
    #[uniffi::constructor]
    pub fn new_in_memory() -> Result<Self> {
        let engine = map_err(JoJoEngine::open_in_memory())?;
        Ok(JoJoCore {
            engine: Mutex::new(engine),
        })
    }

    // ============== Clips ==============

    /// Import a clip: record the row, compute its content hash, optionally
    /// auto-attach the adjacent subtitle file as the Target track.
    pub fn import_clip(
        &self,
        file_path: String,
        file_name: String,
        duration: Option<f64>,
        auto_discover_subtitles: bool,
    ) -> Result<ClipSummary> {
        let engine = self.lock()?;
        map_err(engine.import_clip(&file_path, &file_name, duration, auto_discover_subtitles))
            .map(ClipSummary::from)
    }

    /// Attach a subtitle file (auto-detected format) in an explicit role.
    pub fn attach_subtitle_file(
        &self,
        video_id: i64,
        subtitle_path: String,
        role: SubtitleRole,
        language: Option<String>,
    ) -> Result<SubtitleTrack> {
        let engine = self.lock()?;
        map_err(engine.attach_subtitle_file(
            video_id,
            &subtitle_path,
            role.into(),
            language.as_deref(),
        ))
        .map(SubtitleTrack::from)
    }

    /// Attach already-read (or LLM-generated) subtitle content.
    pub fn attach_subtitle_content(
        &self,
        video_id: i64,
        content: String,
        format: SubtitleFormat,
        language: Option<String>,
        role: SubtitleRole,
        is_generated: bool,
    ) -> Result<SubtitleTrack> {
        let engine = self.lock()?;
        map_err(engine.attach_subtitle_content(
            video_id,
            &content,
            format.into(),
            language.as_deref(),
            role.into(),
            is_generated,
        ))
        .map(SubtitleTrack::from)
    }

    /// Every subtitle track attached to a Clip, cues parsed.
    pub fn get_subtitle_tracks(&self, video_id: i64) -> Result<Vec<SubtitleTrack>> {
        let engine = self.lock()?;
        map_err(engine.get_subtitle_tracks(video_id)).map(|tracks| {
            tracks.into_iter().map(SubtitleTrack::from).collect()
        })
    }

    /// Every Clip with its full learning/play summary.
    pub fn list_clips(&self) -> Result<Vec<ClipSummary>> {
        let engine = self.lock()?;
        map_err(engine.list_clips())
            .map(|clips| clips.into_iter().map(ClipSummary::from).collect())
    }

    /// One Clip's full summary.
    pub fn get_clip(&self, video_id: i64) -> Result<ClipSummary> {
        let engine = self.lock()?;
        map_err(engine.get_clip(video_id)).map(ClipSummary::from)
    }

    /// Record a Clip's real duration once the shell's player has measured
    /// it (the shell owns playback; the core owns the row).
    pub fn update_clip_duration(&self, video_id: i64, duration: f64) -> Result<()> {
        let engine = self.lock()?;
        map_err(engine.update_clip_duration(video_id, duration))
    }

    // ============== Onboarding & settings ==============

    /// Whether the onboarding banner has not been shown yet.
    pub fn is_first_launch(&self) -> Result<bool> {
        let engine = self.lock()?;
        map_err(engine.is_first_launch())
    }

    /// Persist the onboarding-shown flag.
    pub fn mark_onboarding_shown(&self) -> Result<()> {
        let engine = self.lock()?;
        map_err(engine.mark_onboarding_shown())
    }

    /// Read a settings value.
    pub fn get_setting(&self, key: String) -> Result<Option<String>> {
        let engine = self.lock()?;
        map_err(engine.get_setting(&key))
    }

    /// Write a settings value.
    pub fn set_setting(&self, key: String, value: String) -> Result<()> {
        let engine = self.lock()?;
        map_err(engine.set_setting(&key, &value))
    }

    // ============== 100LS learning state ==============

    /// Set the advisory current Step (clamped 1..=5).
    pub fn set_clip_step(&self, video_id: i64, step: i32) -> Result<()> {
        let engine = self.lock()?;
        map_err(engine.set_clip_step(video_id, step))
    }

    /// Earn one whole-clip Pass; returns the new count.
    pub fn increment_pass(&self, video_id: i64) -> Result<i32> {
        let engine = self.lock()?;
        map_err(engine.increment_pass(video_id))
    }

    /// Manual +/- correction of the Pass count.
    pub fn set_pass_count(&self, video_id: i64, pass_count: i32) -> Result<()> {
        let engine = self.lock()?;
        map_err(engine.set_pass_count(video_id, pass_count))
    }

    /// Set the Pass goal (the "100").
    pub fn set_pass_target(&self, video_id: i64, pass_target: i32) -> Result<()> {
        let engine = self.lock()?;
        map_err(engine.set_pass_target(video_id, pass_target))
    }

    /// Record one Step-4 Drill of a line; returns the new count.
    pub fn increment_drill(&self, video_id: i64, cue_index: i32) -> Result<i32> {
        let engine = self.lock()?;
        map_err(engine.increment_drill(video_id, cue_index))
    }

    /// Record `count` Drills at once (Drill mode leaving a line).
    pub fn increment_drill_by(
        &self,
        video_id: i64,
        cue_index: i32,
        count: u32,
    ) -> Result<i32> {
        let engine = self.lock()?;
        map_err(engine.increment_drill_by(video_id, cue_index, count))
    }

    /// Mark / unmark a line as Needs-work (待加强).
    pub fn set_needs_work(&self, video_id: i64, cue_index: i32, needs_work: bool) -> Result<()> {
        let engine = self.lock()?;
        map_err(engine.set_needs_work(video_id, cue_index, needs_work))
    }

    /// All per-line state (Drill counts + Needs-work) for a Clip.
    pub fn get_line_progress(&self, video_id: i64) -> Result<Vec<LineProgress>> {
        let engine = self.lock()?;
        map_err(engine.get_line_progress(video_id))
            .map(|lines| lines.into_iter().map(LineProgress::from).collect())
    }

    // ============== Playback progress ==============

    /// Persist the playhead (position + rate + ms timestamp).
    pub fn save_progress(
        &self,
        video_id: i64,
        position_seconds: f64,
        playback_rate: f64,
        last_position: i64,
    ) -> Result<()> {
        let engine = self.lock()?;
        map_err(engine.save_progress(video_id, position_seconds, playback_rate, last_position))
    }

    /// Where playback resumes, when the Clip has been watched.
    pub fn get_progress(&self, video_id: i64) -> Result<Option<WatchProgress>> {
        let engine = self.lock()?;
        map_err(engine.get_progress(video_id)).map(|p| p.map(WatchProgress::from))
    }

    // ============== A–B loops ==============

    /// Save an A–B loop; returns its row id.
    pub fn insert_ab_loop(
        &self,
        video_id: i64,
        start_time: f64,
        end_time: f64,
        label: Option<String>,
    ) -> Result<i64> {
        let engine = self.lock()?;
        map_err(engine.insert_ab_loop(video_id, start_time, end_time, label.as_deref()))
    }

    /// Delete an A–B loop by row id.
    pub fn delete_ab_loop(&self, loop_id: i64) -> Result<()> {
        let engine = self.lock()?;
        map_err(engine.delete_ab_loop(loop_id))
    }

    /// All saved A–B loops for a Clip, ordered by start time.
    pub fn get_ab_loops(&self, video_id: i64) -> Result<Vec<AbLoop>> {
        let engine = self.lock()?;
        map_err(engine.get_ab_loops(video_id))
            .map(|loops| loops.into_iter().map(AbLoop::from).collect())
    }

    // ============== LLM (API key per call — never stored) ==============

    /// Analyze a sentence (cache-first). The `api_key` comes from the shell's
    /// Keychain/Keystore and is used for this request only.
    pub fn analyze_sentence(
        &self,
        sentence: String,
        context: Vec<String>,
        api_key: String,
    ) -> Result<LlmResponse> {
        let engine = self.lock()?;
        map_err(engine.analyze_sentence(&sentence, &context, &api_key))
            .map(LlmResponse::from)
    }

    /// Analyze a single word in context (cache-first).
    pub fn analyze_word(
        &self,
        word: String,
        context: Vec<String>,
        api_key: String,
    ) -> Result<LlmResponse> {
        let engine = self.lock()?;
        map_err(engine.analyze_word(&word, &context, &api_key))
            .map(LlmResponse::from)
    }

    /// Translate Target cue lines into Native translations (ADR-0002 hybrid,
    /// cache-first, batch form).
    pub fn translate_native_lines(
        &self,
        lines: Vec<String>,
        api_key: String,
    ) -> Result<Vec<String>> {
        let engine = self.lock()?;
        map_err(engine.translate_native_lines(&lines, &api_key))
    }

    /// The active LLM configuration (for settings UIs).
    pub fn llm_config(&self) -> Result<LlmConfig> {
        let engine = self.lock()?;
        map_err(engine.llm_config()).map(LlmConfig::from)
    }

    // ============== LAN sync (ADR-0003) ==============

    /// One-shot LAN sync: discover peers for up to `timeout_secs`, then one
    /// two-phase round against the first dialable peer.
    pub fn sync_now(&self, timeout_secs: u64) -> Result<SyncRoundOutcome> {
        let engine = self.lock()?;
        map_err(engine.sync_now(timeout_secs)).map(SyncRoundOutcome::from)
    }

    /// Start the background LAN sync listener (mDNS advertise + browse +
    /// accept); stops a running one first.
    pub fn start_sync_listener(&self) -> Result<()> {
        let mut engine = self.lock()?;
        map_err(engine.start_sync_listener())
    }

    /// Stop the background listener, if running.
    pub fn stop_sync_listener(&self) -> Result<()> {
        let mut engine = self.lock()?;
        map_err(engine.stop_sync_listener())
    }
}

// =====================================================================
// Handles: playback state machines the shells tick
// =====================================================================

/// The ADR-0001 Step-5 Pass tracker. Create per play-through context; call
/// `reset` when tracking (re-)engages; feed player events; `on_ended`
/// tells you whether to record a Pass.
#[derive(uniffi::Object)]
pub struct PassTrackerHandle {
    inner: Mutex<CorePassTracker>,
}

#[uniffi::export]
impl PassTrackerHandle {
    /// A fresh tracker (playhead at `current_time`).
    #[uniffi::constructor]
    pub fn new(current_time: f64) -> Self {
        let mut tracker = CorePassTracker::default();
        tracker.reset(current_time);
        PassTrackerHandle {
            inner: Mutex::new(tracker),
        }
    }

    /// A fresh play-through begins (entering Step 5, opening a surface,
    /// loading a different Clip).
    pub fn reset(&self, current_time: f64) {
        self.inner.lock().expect("PassTracker poisoned").reset(current_time);
    }

    /// A playhead tick — pass the Target-track cues.
    pub fn on_time_update(&self, time: f64, cues: Vec<SubtitleCue>) {
        let cues: Vec<CoreSubtitleCue> = cues.into_iter().map(CoreSubtitleCue::from).collect();
        self.inner
            .lock()
            .expect("PassTracker poisoned")
            .on_time_update(time, &cues);
    }

    /// A seek landed at `time`.
    pub fn on_seeked(&self, time: f64) {
        self.inner.lock().expect("PassTracker poisoned").on_seeked(time);
    }

    /// Playback reached the clip end: `true` iff the play-through was
    /// substantially continuous (≥90% cues, no large forward seek) — then
    /// record one Pass via [`JoJoCore::increment_pass`].
    pub fn on_ended(&self, cues: Vec<SubtitleCue>) -> bool {
        let cues: Vec<CoreSubtitleCue> = cues.into_iter().map(CoreSubtitleCue::from).collect();
        self.inner
            .lock()
            .expect("PassTracker poisoned")
            .on_ended(&cues)
    }
}

/// The manual A–B loop state machine. Feed playhead ticks from the player
/// callback and apply the returned [`LoopAction`] jump.
#[derive(uniffi::Object)]
pub struct AbLoopHandle {
    inner: Mutex<CoreAbLoopState>,
}

#[uniffi::export]
impl AbLoopHandle {
    /// A fresh (idle) loop state.
    #[uniffi::constructor]
    pub fn new() -> Self {
        AbLoopHandle {
            inner: Mutex::new(CoreAbLoopState::new()),
        }
    }

    /// Place the A point (snapping to the nearest cue start when cues are
    /// known).
    pub fn set_a_point(&self, time: f64, cues: Option<Vec<SubtitleCue>>) -> Result<()> {
        let cues = cues.map(|c| c.into_iter().map(CoreSubtitleCue::from).collect::<Vec<_>>());
        self.inner
            .lock()
            .expect("AbLoop poisoned")
            .set_a_point(time, cues.as_deref())
            .map_err(map_loop_err)
    }

    /// Place the B point (snapping to the nearest cue end).
    pub fn set_b_point(&self, time: f64, cues: Option<Vec<SubtitleCue>>) -> Result<()> {
        let cues = cues.map(|c| c.into_iter().map(CoreSubtitleCue::from).collect::<Vec<_>>());
        self.inner
            .lock()
            .expect("AbLoop poisoned")
            .set_b_point(time, cues.as_deref())
            .map_err(map_loop_err)
    }

    /// Start looping (from fully-placed); returns the A point to seek to.
    pub fn start_loop(&self) -> Result<f64> {
        self.inner
            .lock()
            .expect("AbLoop poisoned")
            .start_loop()
            .map_err(map_loop_err)
    }

    /// Stop looping (the points stay for a re-start).
    pub fn stop_loop(&self) -> Result<()> {
        self.inner
            .lock()
            .expect("AbLoop poisoned")
            .stop_loop()
            .map_err(map_loop_err)
    }

    /// Clear the loop from any state.
    pub fn clear_loop(&self) {
        self.inner.lock().expect("AbLoop poisoned").clear_loop();
    }

    /// Playback ended — a running loop demotes to placed.
    pub fn on_ended(&self) {
        self.inner.lock().expect("AbLoop poisoned").on_ended();
    }

    /// Should the playhead jump back? Call per tick and apply the action.
    pub fn tick(&self, current_time: f64) -> LoopAction {
        self.inner
            .lock()
            .expect("AbLoop poisoned")
            .tick(current_time)
            .into()
    }

    /// The current state (for OSD rendering).
    pub fn status(&self) -> AbLoopStatus {
        self.inner.lock().expect("AbLoop poisoned").status.into()
    }
}

fn map_loop_err(err: AbLoopError) -> CoreError {
    match err {
        AbLoopError::AAfterB
        | AbLoopError::BWithoutA
        | AbLoopError::BBeforeA
        | AbLoopError::NotAbSet
        | AbLoopError::NotLooping => CoreError::InvalidInput,
    }
}

/// The Step-4 Drill mode: an A–B loop auto-locked to one line at a time.
/// The bounds each move returns are what the shell's player should loop.
#[derive(uniffi::Object)]
pub struct DrillModeHandle {
    inner: Mutex<CoreDrillMode>,
}

#[uniffi::export]
impl DrillModeHandle {
    /// A fresh (inactive) Drill mode.
    #[uniffi::constructor]
    pub fn new() -> Self {
        DrillModeHandle {
            inner: Mutex::new(CoreDrillMode::new()),
        }
    }

    /// Enter Drill mode locked to the line at `cue_index`; returns the loop
    /// bounds to apply, or `None` when the cue does not exist.
    pub fn enter(&self, cue_index: i32, cues: Vec<SubtitleCue>) -> Option<Vec<f64>> {
        let cues: Vec<CoreSubtitleCue> = cues.into_iter().map(CoreSubtitleCue::from).collect();
        self.inner
            .lock()
            .expect("DrillMode poisoned")
            .enter(cue_index, &cues)
            .map(|(start, end)| vec![start, end])
    }

    /// One completed loop wrap on the current line; returns its cue index
    /// (record a Drill via [`JoJoCore::increment_drill`] per wrap, or tally
    /// and record on leave).
    pub fn on_loop_wrap(&self) -> i32 {
        self.inner.lock().expect("DrillMode poisoned").on_loop_wrap()
    }

    /// Move the loop to the next line; the result carries the departed line
    /// (its cue index and wrap count, to record its Drill count) plus the new
    /// loop bounds. `None` when already at the last line.
    pub fn move_next(&self, cues: Vec<SubtitleCue>) -> Option<DrillMove> {
        let cues: Vec<CoreSubtitleCue> = cues.into_iter().map(CoreSubtitleCue::from).collect();
        self.inner
            .lock()
            .expect("DrillMode poisoned")
            .move_next(&cues)
            .map(DrillMove::from)
    }

    /// Move the loop to the previous line (same emission contract). `None`
    /// when already at the first line.
    pub fn move_prev(&self, cues: Vec<SubtitleCue>) -> Option<DrillMove> {
        let cues: Vec<CoreSubtitleCue> = cues.into_iter().map(CoreSubtitleCue::from).collect();
        self.inner
            .lock()
            .expect("DrillMode poisoned")
            .move_prev(&cues)
            .map(DrillMove::from)
    }

    /// Leave Drill mode; emits the final line's index and wrap count so the
    /// shell records its Drill count on leave.
    pub fn leave(&self) -> Option<DrillDeparture> {
        self.inner
            .lock()
            .expect("DrillMode poisoned")
            .leave()
            .map(DrillDeparture::from)
    }
}

// =====================================================================
// Remote — the ADR-0005 BLE GATT protocol records/enums
// =====================================================================

/// The complete JoJo Remote GATT identity: everything a shell's BLE stack
/// needs to discover and drive the hardware Remote (the M5Stack DinMeter
/// first) — the advertised name, the service, its three characteristics,
/// the standard Battery Service, and the protocol version they all speak.
/// Frozen by ADR-0005; never hand-edited.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RemoteGattUuids {
    /// The wire protocol version every packet carries (`0x01`).
    pub protocol_version: u8,
    /// The advertised GAP device name (`"JoJo Remote"`).
    pub device_name: String,
    /// The primary JoJo Remote service UUID.
    pub service_uuid: String,
    /// CMD characteristic (Remote → Phone, Notify).
    pub cmd_char_uuid: String,
    /// STATE characteristic (Phone → Remote, Write).
    pub state_char_uuid: String,
    /// FEEDBACK characteristic (Phone → Remote, WriteWithoutResponse).
    pub feedback_char_uuid: String,
    /// The standard BLE Battery Service UUID.
    pub battery_service_uuid: String,
    /// The standard Battery Level characteristic UUID (u8 0..=100).
    pub battery_level_char_uuid: String,
}

/// One user intent from the Remote, decoded from a CMD packet (or built by
/// a shell to send as one). Arg-carrying variants hold canonical values:
/// cue steps clamp to ≥ 1, ladder directions collapse to ±1.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RemoteCommand {
    /// Play ↔ pause.
    TogglePlayPause,
    /// Jump `steps` cues forward.
    NextCue { steps: i8 },
    /// Jump `steps` cues back.
    PrevCue { steps: i8 },
    /// Enter/leave Drill mode.
    ToggleDrill,
    /// Flag/unflag the current cue as Needs-work.
    ToggleNeedsWork,
    /// One step on the rate ladder: `+1` faster, `−1` slower.
    CycleSpeed { direction: i8 },
    /// Advance the subtitle mode ring (Off → Native → Target → Dual).
    CycleSubtitleMode,
    /// Advance the A–B loop ring (place A, place B, clear).
    AdvanceAbLoop,
    /// Manual Pass correction: `+1` / `−1`.
    AdjustPass { delta: i8 },
    /// Re-send the full STATE packet (sent on connect/reconnect).
    RequestStateSync,
}

impl From<CoreRemoteCommand> for RemoteCommand {
    fn from(cmd: CoreRemoteCommand) -> Self {
        match cmd {
            CoreRemoteCommand::TogglePlayPause => RemoteCommand::TogglePlayPause,
            CoreRemoteCommand::NextCue { steps } => RemoteCommand::NextCue { steps },
            CoreRemoteCommand::PrevCue { steps } => RemoteCommand::PrevCue { steps },
            CoreRemoteCommand::ToggleDrill => RemoteCommand::ToggleDrill,
            CoreRemoteCommand::ToggleNeedsWork => RemoteCommand::ToggleNeedsWork,
            CoreRemoteCommand::CycleSpeed { direction } => RemoteCommand::CycleSpeed { direction },
            CoreRemoteCommand::CycleSubtitleMode => RemoteCommand::CycleSubtitleMode,
            CoreRemoteCommand::AdvanceAbLoop => RemoteCommand::AdvanceAbLoop,
            CoreRemoteCommand::AdjustPass { delta } => RemoteCommand::AdjustPass { delta },
            CoreRemoteCommand::RequestStateSync => RemoteCommand::RequestStateSync,
        }
    }
}

impl From<RemoteCommand> for CoreRemoteCommand {
    fn from(cmd: RemoteCommand) -> Self {
        match cmd {
            RemoteCommand::TogglePlayPause => CoreRemoteCommand::TogglePlayPause,
            RemoteCommand::NextCue { steps } => CoreRemoteCommand::NextCue { steps },
            RemoteCommand::PrevCue { steps } => CoreRemoteCommand::PrevCue { steps },
            RemoteCommand::ToggleDrill => CoreRemoteCommand::ToggleDrill,
            RemoteCommand::ToggleNeedsWork => CoreRemoteCommand::ToggleNeedsWork,
            RemoteCommand::CycleSpeed { direction } => CoreRemoteCommand::CycleSpeed { direction },
            RemoteCommand::CycleSubtitleMode => CoreRemoteCommand::CycleSubtitleMode,
            RemoteCommand::AdvanceAbLoop => CoreRemoteCommand::AdvanceAbLoop,
            RemoteCommand::AdjustPass { delta } => CoreRemoteCommand::AdjustPass { delta },
            RemoteCommand::RequestStateSync => CoreRemoteCommand::RequestStateSync,
        }
    }
}

/// One decoded CMD packet: the Remote's wrapping sequence number plus the
/// (canonical) command.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct RemoteCommandPacket {
    /// The Remote's wrapping sequence number (dedup key; never validated).
    pub seq: u8,
    /// The user intent.
    pub command: RemoteCommand,
}

impl From<CoreRemoteCommandPacket> for RemoteCommandPacket {
    fn from(p: CoreRemoteCommandPacket) -> Self {
        RemoteCommandPacket { seq: p.seq, command: p.command.into() }
    }
}

impl From<RemoteCommandPacket> for CoreRemoteCommandPacket {
    fn from(p: RemoteCommandPacket) -> Self {
        CoreRemoteCommandPacket { seq: p.seq, command: p.command.into() }
    }
}

/// What happened on the phone, for the Remote to buzz about.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RemoteFeedbackKind {
    /// The playhead crossed into a new cue line.
    LineCross,
    /// The now-current cue is flagged Needs-work.
    NeedsWorkCue,
    /// Drill mode completed one loop wrap on the locked line.
    DrillWrap,
    /// A whole-clip Pass was earned.
    PassIncremented,
    /// A CMD packet was applied.
    CommandAck,
}

impl From<CoreRemoteFeedbackKind> for RemoteFeedbackKind {
    fn from(kind: CoreRemoteFeedbackKind) -> Self {
        match kind {
            CoreRemoteFeedbackKind::LineCross => RemoteFeedbackKind::LineCross,
            CoreRemoteFeedbackKind::NeedsWorkCue => RemoteFeedbackKind::NeedsWorkCue,
            CoreRemoteFeedbackKind::DrillWrap => RemoteFeedbackKind::DrillWrap,
            CoreRemoteFeedbackKind::PassIncremented => RemoteFeedbackKind::PassIncremented,
            CoreRemoteFeedbackKind::CommandAck => RemoteFeedbackKind::CommandAck,
        }
    }
}

impl From<RemoteFeedbackKind> for CoreRemoteFeedbackKind {
    fn from(kind: RemoteFeedbackKind) -> Self {
        match kind {
            RemoteFeedbackKind::LineCross => CoreRemoteFeedbackKind::LineCross,
            RemoteFeedbackKind::NeedsWorkCue => CoreRemoteFeedbackKind::NeedsWorkCue,
            RemoteFeedbackKind::DrillWrap => CoreRemoteFeedbackKind::DrillWrap,
            RemoteFeedbackKind::PassIncremented => CoreRemoteFeedbackKind::PassIncremented,
            RemoteFeedbackKind::CommandAck => CoreRemoteFeedbackKind::CommandAck,
        }
    }
}

/// One FEEDBACK packet: the event kind plus the cue it concerns, if any.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct RemoteFeedback {
    /// What happened.
    pub kind: RemoteFeedbackKind,
    /// The cue the event concerns, if any.
    pub cue_index: Option<u16>,
}

impl From<CoreRemoteFeedback> for RemoteFeedback {
    fn from(f: CoreRemoteFeedback) -> Self {
        RemoteFeedback { kind: f.kind.into(), cue_index: f.cue_index }
    }
}

impl From<RemoteFeedback> for CoreRemoteFeedback {
    fn from(f: RemoteFeedback) -> Self {
        CoreRemoteFeedback { kind: f.kind.into(), cue_index: f.cue_index }
    }
}

/// The full Remote status: one screen frame of the phone's study state,
/// encoded into a STATE packet (16-byte header + MTU-sized UTF-8 title).
/// Field domains are the wire domains: `step` is 0 (no Clip) or 1..=5,
/// `rate_x100` clamps to 50..=200, and the title truncates to fit.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RemoteState {
    /// Playback is running.
    pub is_playing: bool,
    /// Drill mode is locked onto a line.
    pub drill_mode: bool,
    /// The current cue is flagged Needs-work.
    pub current_cue_needs_work: bool,
    /// Audio-only ghost mode.
    pub audio_only: bool,
    /// An A–B loop is actively looping.
    pub ab_loop_active: bool,
    /// `0` = no Clip loaded, else the current 100LS Step (1..=5).
    pub step: u8,
    /// Which subtitle track the phone is showing.
    pub subtitle_mode: SubtitleMode,
    /// Whole-clip Passes earned (the 100LS counter).
    pub pass_count: u16,
    /// The Pass goal (the "100").
    pub pass_target: u16,
    /// The cue covering the playhead, if any.
    pub cue_index: Option<u16>,
    /// Total cues in the loaded Clip's Target track.
    pub cue_total: u16,
    /// Drills completed on the current (or last) line.
    pub drill_count: u16,
    /// Playback rate × 100 (100 = 1.00×), domain 50..=200.
    pub rate_x100: u8,
    /// The clip title; encode truncates it to UTF-8 boundaries to fit.
    pub title: String,
}

impl From<CoreRemoteState> for RemoteState {
    fn from(s: CoreRemoteState) -> Self {
        RemoteState {
            is_playing: s.is_playing,
            drill_mode: s.drill_mode,
            current_cue_needs_work: s.current_cue_needs_work,
            audio_only: s.audio_only,
            ab_loop_active: s.ab_loop_active,
            step: s.step,
            subtitle_mode: s.subtitle_mode.into(),
            pass_count: s.pass_count,
            pass_target: s.pass_target,
            cue_index: s.cue_index,
            cue_total: s.cue_total,
            drill_count: s.drill_count,
            rate_x100: s.rate_x100,
            title: s.title,
        }
    }
}

impl From<RemoteState> for CoreRemoteState {
    fn from(s: RemoteState) -> Self {
        CoreRemoteState {
            is_playing: s.is_playing,
            drill_mode: s.drill_mode,
            current_cue_needs_work: s.current_cue_needs_work,
            audio_only: s.audio_only,
            ab_loop_active: s.ab_loop_active,
            step: s.step,
            subtitle_mode: s.subtitle_mode.into(),
            pass_count: s.pass_count,
            pass_target: s.pass_target,
            cue_index: s.cue_index,
            cue_total: s.cue_total,
            drill_count: s.drill_count,
            rate_x100: s.rate_x100,
            title: s.title,
        }
    }
}

/// Map a Remote protocol failure onto the bridge error surface. A packet
/// that fails v1 validation is invalid input, exactly like an `AbLoopError`.
fn map_remote_err(_: RemoteProtocolError) -> CoreError {
    CoreError::InvalidInput
}

// =====================================================================
// Pure helpers exported directly
// =====================================================================

/// Parse subtitle content of a known format into cues.
#[uniffi::export]
pub fn parse_subtitle(content: String, format: SubtitleFormat) -> Vec<SubtitleCue> {
    core_subtitle::parse_subtitle(&content, format.into())
        .into_iter()
        .map(SubtitleCue::from)
        .collect()
}

/// Sniff the subtitle format from content.
#[uniffi::export]
pub fn detect_subtitle_format(content: String) -> Option<SubtitleFormat> {
    core_subtitle::detect_subtitle_format(&content).map(SubtitleFormat::from)
}

/// Segment a cue's text into clickable word tokens (UTF-16 indices).
#[uniffi::export]
pub fn segment_words(text: String) -> Vec<WordToken> {
    core_subtitle::segment_words(&text)
        .into_iter()
        .map(WordToken::from)
        .collect()
}

/// The index of the cue covering `time`, if any.
#[uniffi::export]
pub fn find_cue_at_time(cues: Vec<SubtitleCue>, time: f64) -> Option<u32> {
    let cues: Vec<CoreSubtitleCue> = cues.into_iter().map(CoreSubtitleCue::from).collect();
    core_subtitle::find_cue_at_time(&cues, time).map(|idx| idx as u32)
}

/// The first cue starting strictly after `time`.
#[uniffi::export]
pub fn find_next_cue(cues: Vec<SubtitleCue>, time: f64) -> Option<u32> {
    let cues: Vec<CoreSubtitleCue> = cues.into_iter().map(CoreSubtitleCue::from).collect();
    core_subtitle::find_next_cue(&cues, time).map(|idx| idx as u32)
}

/// The last cue ending strictly before `time`.
#[uniffi::export]
pub fn find_prev_cue(cues: Vec<SubtitleCue>, time: f64) -> Option<u32> {
    let cues: Vec<CoreSubtitleCue> = cues.into_iter().map(CoreSubtitleCue::from).collect();
    core_subtitle::find_prev_cue(&cues, time).map(|idx| idx as u32)
}

/// The advisory default subtitle mode for a Step (overridable, never gating).
#[uniffi::export]
pub fn default_subtitle_mode_for_step(step: StudyStep) -> SubtitleMode {
    core_study::default_subtitle_mode_for_step(step.into()).into()
}

/// Advance the subtitle mode in the control's cycle
/// (Off → Native → Target → Dual → Off).
#[uniffi::export]
pub fn cycle_subtitle_mode(mode: SubtitleMode) -> SubtitleMode {
    core_study::SubtitleMode::from(mode).cycle().into()
}

/// The supported playback-rate presets, ascending.
#[uniffi::export]
pub fn playback_rates() -> Vec<f64> {
    core_study::PLAYBACK_RATES.to_vec()
}

/// The next preset up (saturating at 2.0).
#[uniffi::export]
pub fn next_playback_rate(rate: f64) -> f64 {
    core_study::next_rate(rate)
}

/// The previous preset down (saturating at 0.5).
#[uniffi::export]
pub fn prev_playback_rate(rate: f64) -> f64 {
    core_study::prev_rate(rate)
}

/// Snap an arbitrary rate to the nearest preset (clamped into the ladder).
#[uniffi::export]
pub fn clamp_playback_rate(rate: f64) -> f64 {
    core_study::clamp_rate(rate)
}

/// The ADR-0001 continuity constants, for shells that reimplement guards.
#[uniffi::export]
pub fn pass_tracking_constants() -> Vec<f64> {
    vec![
        core_study::LARGE_FORWARD_SEEK_SECONDS,
        core_study::MIN_CUE_COVERAGE,
        core_study::RESTART_THRESHOLD_SECONDS,
    ]
}

// =====================================================================
// Remote GATT codec (ADR-0005) — pure functions over bytes
// =====================================================================

/// The frozen JoJo Remote GATT identity (ADR-0005): the advertised device
/// name, service/characteristic UUIDs, Battery Service, and protocol
/// version — everything a shell's BLE stack needs to discover the Remote.
#[uniffi::export]
pub fn remote_gatt_uuids() -> RemoteGattUuids {
    RemoteGattUuids {
        protocol_version: core_remote::REMOTE_PROTOCOL_VERSION,
        device_name: core_remote::REMOTE_DEVICE_NAME.to_string(),
        service_uuid: core_remote::REMOTE_SERVICE_UUID.to_string(),
        cmd_char_uuid: core_remote::REMOTE_CMD_CHAR_UUID.to_string(),
        state_char_uuid: core_remote::REMOTE_STATE_CHAR_UUID.to_string(),
        feedback_char_uuid: core_remote::REMOTE_FEEDBACK_CHAR_UUID.to_string(),
        battery_service_uuid: core_remote::BATTERY_SERVICE_UUID.to_string(),
        battery_level_char_uuid: core_remote::BATTERY_LEVEL_CHAR_UUID.to_string(),
    }
}

/// Encode a CMD packet: `[version, seq, opcode, arg]` (4 bytes). The
/// command is canonicalized first, so the arg byte always decodes back
/// unchanged.
#[uniffi::export]
pub fn encode_remote_command(packet: RemoteCommandPacket) -> Vec<u8> {
    core_remote::encode_command(packet.into()).to_vec()
}

/// Decode a CMD packet (from the Remote's CMD notifications). Rejects wrong
/// lengths, unknown versions, and unknown opcodes; normalizes the arg per
/// the ADR-0005 table.
#[uniffi::export]
pub fn decode_remote_command(bytes: Vec<u8>) -> Result<RemoteCommandPacket> {
    core_remote::decode_command(&bytes).map(RemoteCommandPacket::from).map_err(map_remote_err)
}

/// Encode a FEEDBACK packet: `[version, kind, cue_index_lo, cue_index_hi]`
/// (4 bytes, little-endian; `null` cue index becomes the `0xFFFF` sentinel).
#[uniffi::export]
pub fn encode_remote_feedback(feedback: RemoteFeedback) -> Vec<u8> {
    core_remote::encode_feedback(feedback.into()).to_vec()
}

/// Decode a FEEDBACK packet (mainly for tests and cross-implementation
/// verification — the phone is the FEEDBACK's sender).
#[uniffi::export]
pub fn decode_remote_feedback(bytes: Vec<u8>) -> Result<RemoteFeedback> {
    core_remote::decode_feedback(&bytes).map(RemoteFeedback::from).map_err(map_remote_err)
}

/// Encode a STATE packet: the 16-byte Night-Glass status header plus the
/// clip title truncated to UTF-8 boundaries. `max_payload_bytes` is the
/// **total packet budget** — pass the GATT write budget (`ATT_MTU − 3`;
/// e.g. 20 for the minimum 23-byte MTU, which leaves `title_len ≤ 4`).
#[uniffi::export]
pub fn encode_remote_state(state: RemoteState, max_payload_bytes: u16) -> Vec<u8> {
    core_remote::encode_state(&state.into(), max_payload_bytes)
}

/// Decode a STATE packet: strict v1 validation (length, version, field
/// domains, UTF-8 title).
#[uniffi::export]
pub fn decode_remote_state(bytes: Vec<u8>) -> Result<RemoteState> {
    core_remote::decode_state(&bytes).map(RemoteState::from).map_err(map_remote_err)
}

uniffi::setup_scaffolding!();
