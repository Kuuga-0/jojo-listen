//! SQLite persistence: the app's single local-first state store.
//!
//! Every function takes the [`Connection`] it works on — the [`crate::engine`]
//! facade owns the connection and hands it down. The schema is exactly the
//! Tauri app's (migrations 001–004 embedded in [`migrations`]), so a database
//! file moves between the desktop app and any native shell (and through the
//! ADR-0003 sync wire protocol) with zero translation.

pub mod clip_state;
pub mod migrations;
pub mod models;

use migrations::run_migrations;
use models::*;
use rusqlite::{Connection, Result};
use std::path::Path;

/// Open the database at `path` and bring it to the latest schema.
///
/// Shells call this once at launch with their app-data path (and never
/// elsewhere); tests use [`open_in_memory`].
pub fn open(path: &Path) -> Result<Connection> {
    let conn = Connection::open(path)?;
    run_migrations(&conn)?;
    Ok(conn)
}

/// An in-memory database with all migrations applied (tests + throwaway use).
pub fn open_in_memory() -> Result<Connection> {
    let conn = Connection::open_in_memory()?;
    run_migrations(&conn)?;
    Ok(conn)
}

// ============== Video CRUD ==============

pub fn insert_video(conn: &Connection, file_path: &str, file_name: &str) -> Result<i64> {
    conn.execute(
        "INSERT INTO videos (file_path, file_name) VALUES (?1, ?2)",
        [file_path, file_name],
    )?;
    Ok(conn.last_insert_rowid())
}

pub fn get_video_by_path(conn: &Connection, file_path: &str) -> Result<Option<Video>> {
    let mut stmt = conn.prepare(
        "SELECT id, file_path, file_name, duration, created_at, last_watched_at, watch_count,
                current_step, pass_count, pass_target, content_hash
         FROM videos WHERE file_path = ?1",
    )?;
    let mut rows = stmt.query([file_path])?;
    if let Some(row) = rows.next()? {
        Ok(Some(video_from_row(row)))
    } else {
        Ok(None)
    }
}

pub fn get_video_by_id(conn: &Connection, video_id: i64) -> Result<Option<Video>> {
    let mut stmt = conn.prepare(
        "SELECT id, file_path, file_name, duration, created_at, last_watched_at, watch_count,
                current_step, pass_count, pass_target, content_hash
         FROM videos WHERE id = ?1",
    )?;
    let mut rows = stmt.query([video_id])?;
    if let Some(row) = rows.next()? {
        Ok(Some(video_from_row(row)))
    } else {
        Ok(None)
    }
}

/// Every Clip row, most recently watched first (the clip-list order).
pub fn get_all_videos(conn: &Connection) -> Result<Vec<Video>> {
    let mut stmt = conn.prepare(
        "SELECT id, file_path, file_name, duration, created_at, last_watched_at, watch_count,
                current_step, pass_count, pass_target, content_hash
         FROM videos
         ORDER BY last_watched_at IS NULL, last_watched_at DESC, created_at DESC, id ASC",
    )?;
    let rows = stmt.query_map([], |row| Ok(video_from_row(row)))?;
    rows.collect()
}

fn video_from_row(row: &rusqlite::Row<'_>) -> Video {
    Video {
        id: row.get(0).unwrap(),
        file_path: row.get(1).unwrap(),
        file_name: row.get(2).unwrap(),
        duration: row.get(3).unwrap(),
        created_at: row.get(4).unwrap(),
        last_watched_at: row.get(5).unwrap(),
        watch_count: row.get(6).unwrap(),
        current_step: row.get(7).unwrap(),
        pass_count: row.get(8).unwrap(),
        pass_target: row.get(9).unwrap(),
        content_hash: row.get(10).unwrap(),
    }
}

// ============== 100LS Clip Learning State ==============

/// Set the advisory current Step (clamped to 1..=5) for a Clip.
pub fn set_clip_step(conn: &Connection, video_id: i64, step: i32) -> Result<()> {
    let step = step.clamp(1, 5);
    conn.execute(
        "UPDATE videos SET current_step = ?1 WHERE id = ?2",
        rusqlite::params![step, video_id],
    )?;
    Ok(())
}

/// Increment the whole-clip Pass count by one and return the new value.
pub fn increment_pass(conn: &Connection, video_id: i64) -> Result<i32> {
    conn.execute(
        "UPDATE videos SET pass_count = pass_count + 1 WHERE id = ?1",
        [video_id],
    )?;
    conn.query_row(
        "SELECT pass_count FROM videos WHERE id = ?1",
        [video_id],
        |r| r.get(0),
    )
}

/// Set the Pass count directly (for manual +/- correction).
pub fn set_pass_count(conn: &Connection, video_id: i64, pass_count: i32) -> Result<()> {
    let pass_count = pass_count.max(0);
    conn.execute(
        "UPDATE videos SET pass_count = ?1 WHERE id = ?2",
        rusqlite::params![pass_count, video_id],
    )?;
    Ok(())
}

/// Set the Pass target (the "100"); kept configurable per Clip.
pub fn set_pass_target(conn: &Connection, video_id: i64, pass_target: i32) -> Result<()> {
    let pass_target = pass_target.max(1);
    conn.execute(
        "UPDATE videos SET pass_target = ?1 WHERE id = ?2",
        rusqlite::params![pass_target, video_id],
    )?;
    Ok(())
}

// ============== Line Progress (Step-4 drilling + Needs-work) ==============

/// Increment a line's Drill count by one and return the new value.
pub fn increment_drill(conn: &Connection, video_id: i64, cue_index: i32) -> Result<i32> {
    conn.execute(
        "INSERT INTO line_progress (video_id, cue_index, drill_count)
         VALUES (?1, ?2, 1)
         ON CONFLICT(video_id, cue_index) DO UPDATE SET
            drill_count = drill_count + 1,
            updated_at = datetime('now')",
        rusqlite::params![video_id, cue_index],
    )?;
    conn.query_row(
        "SELECT drill_count FROM line_progress WHERE video_id = ?1 AND cue_index = ?2",
        rusqlite::params![video_id, cue_index],
        |r| r.get(0),
    )
}

/// Mark / unmark a line as Needs-work (待加强).
pub fn set_needs_work(
    conn: &Connection,
    video_id: i64,
    cue_index: i32,
    needs_work: bool,
) -> Result<()> {
    conn.execute(
        "INSERT INTO line_progress (video_id, cue_index, needs_work)
         VALUES (?1, ?2, ?3)
         ON CONFLICT(video_id, cue_index) DO UPDATE SET
            needs_work = ?3,
            updated_at = datetime('now')",
        rusqlite::params![video_id, cue_index, needs_work],
    )?;
    Ok(())
}

/// All line-progress rows for a Clip, ordered by cue index.
pub fn get_line_progress(conn: &Connection, video_id: i64) -> Result<Vec<LineProgress>> {
    let mut stmt = conn.prepare(
        "SELECT id, video_id, cue_index, drill_count, needs_work, updated_at
         FROM line_progress WHERE video_id = ?1 ORDER BY cue_index",
    )?;
    let rows = stmt.query_map([video_id], |row| {
        Ok(LineProgress {
            id: row.get(0)?,
            video_id: row.get(1)?,
            cue_index: row.get(2)?,
            drill_count: row.get(3)?,
            needs_work: row.get(4)?,
            updated_at: row.get(5)?,
        })
    })?;
    rows.collect()
}

/// How many lines of a Clip are currently on the Needs-work list.
pub fn count_needs_work(conn: &Connection, video_id: i64) -> Result<i64> {
    conn.query_row(
        "SELECT COUNT(*) FROM line_progress WHERE video_id = ?1 AND needs_work = 1",
        [video_id],
        |r| r.get(0),
    )
}

pub fn update_video_duration(conn: &Connection, video_id: i64, duration: f64) -> Result<()> {
    conn.execute(
        "UPDATE videos SET duration = ?1 WHERE id = ?2",
        rusqlite::params![duration, video_id],
    )?;
    Ok(())
}

pub fn increment_watch_count(conn: &Connection, video_id: i64) -> Result<()> {
    conn.execute(
        "UPDATE videos SET watch_count = watch_count + 1, last_watched_at = datetime('now') WHERE id = ?1",
        [video_id],
    )?;
    Ok(())
}

// ============== Subtitle CRUD ==============

pub fn insert_subtitle(
    conn: &Connection,
    video_id: i64,
    format: &str,
    language: Option<&str>,
    content_raw: &str,
    role: Option<&str>,
    is_generated: bool,
) -> Result<i64> {
    // One track per (video, role): re-importing a Native/Target track replaces it.
    if let Some(r) = role {
        conn.execute(
            "DELETE FROM subtitles WHERE video_id = ?1 AND role = ?2",
            rusqlite::params![video_id, r],
        )?;
    }
    conn.execute(
        "INSERT INTO subtitles (video_id, format, language, content_raw, role, is_generated)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        rusqlite::params![video_id, format, language, content_raw, role, is_generated],
    )?;
    Ok(conn.last_insert_rowid())
}

pub fn get_subtitles_by_video(conn: &Connection, video_id: i64) -> Result<Vec<Subtitle>> {
    let mut stmt = conn.prepare(
        "SELECT id, video_id, format, language, content_raw, created_at, role, is_generated
         FROM subtitles WHERE video_id = ?1",
    )?;
    let rows = stmt.query_map([video_id], |row| {
        Ok(Subtitle {
            id: row.get(0)?,
            video_id: row.get(1)?,
            format: row.get(2)?,
            language: row.get(3)?,
            content_raw: row.get(4)?,
            created_at: row.get(5)?,
            role: row.get(6)?,
            is_generated: row.get(7)?,
        })
    })?;
    rows.collect()
}

/// How many subtitle tracks are attached to a Clip.
pub fn count_subtitles(conn: &Connection, video_id: i64) -> Result<i64> {
    conn.query_row(
        "SELECT COUNT(*) FROM subtitles WHERE video_id = ?1",
        [video_id],
        |r| r.get(0),
    )
}

// ============== Watch Progress CRUD ==============

pub fn upsert_watch_progress(
    conn: &Connection,
    video_id: i64,
    position_seconds: f64,
    playback_rate: f64,
    last_position: i64,
) -> Result<()> {
    conn.execute(
        "INSERT INTO watch_progress (video_id, position_seconds, playback_rate, last_position)
         VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(video_id) DO UPDATE SET
         position_seconds = ?2, playback_rate = ?3, last_position = ?4",
        rusqlite::params![video_id, position_seconds, playback_rate, last_position],
    )?;
    Ok(())
}

pub fn get_watch_progress(conn: &Connection, video_id: i64) -> Result<Option<WatchProgress>> {
    let mut stmt = conn.prepare(
        "SELECT id, video_id, position_seconds, playback_rate, last_position
         FROM watch_progress WHERE video_id = ?1",
    )?;
    let mut rows = stmt.query([video_id])?;
    if let Some(row) = rows.next()? {
        Ok(Some(WatchProgress {
            id: row.get(0)?,
            video_id: row.get(1)?,
            position_seconds: row.get(2)?,
            playback_rate: row.get(3)?,
            last_position: row.get(4)?,
        }))
    } else {
        Ok(None)
    }
}

// ============== LLM Cache CRUD ==============

pub fn get_llm_cache(conn: &Connection, subtitle_text_hash: &str) -> Result<Option<LlmCache>> {
    let mut stmt = conn.prepare(
        "SELECT id, subtitle_text_hash, llm_response_json, created_at
         FROM llm_cache WHERE subtitle_text_hash = ?1",
    )?;
    let mut rows = stmt.query([subtitle_text_hash])?;
    if let Some(row) = rows.next()? {
        Ok(Some(LlmCache {
            id: row.get(0)?,
            subtitle_text_hash: row.get(1)?,
            llm_response_json: row.get(2)?,
            created_at: row.get(3)?,
        }))
    } else {
        Ok(None)
    }
}

pub fn insert_llm_cache(conn: &Connection, subtitle_text_hash: &str, llm_response_json: &str) -> Result<i64> {
    // Upsert: re-caching the same hash replaces the stored payload.
    conn.execute(
        "INSERT INTO llm_cache (subtitle_text_hash, llm_response_json) VALUES (?1, ?2)
         ON CONFLICT(subtitle_text_hash) DO UPDATE SET llm_response_json = ?2",
        [subtitle_text_hash, llm_response_json],
    )?;
    Ok(conn.last_insert_rowid())
}

// ============== AB Loop CRUD ==============

pub fn insert_ab_loop(
    conn: &Connection,
    video_id: i64,
    start_time: f64,
    end_time: f64,
    label: Option<&str>,
) -> Result<i64> {
    conn.execute(
        "INSERT INTO ab_loops (video_id, start_time, end_time, label) VALUES (?1, ?2, ?3, ?4)",
        rusqlite::params![video_id, start_time, end_time, label],
    )?;
    Ok(conn.last_insert_rowid())
}

pub fn get_ab_loops_by_video(conn: &Connection, video_id: i64) -> Result<Vec<AbLoop>> {
    let mut stmt = conn.prepare(
        "SELECT id, video_id, start_time, end_time, label, created_at
         FROM ab_loops WHERE video_id = ?1 ORDER BY start_time",
    )?;
    let rows = stmt.query_map([video_id], |row| {
        Ok(AbLoop {
            id: row.get(0)?,
            video_id: row.get(1)?,
            start_time: row.get(2)?,
            end_time: row.get(3)?,
            label: row.get(4)?,
            created_at: row.get(5)?,
        })
    })?;
    rows.collect()
}

pub fn delete_ab_loop(conn: &Connection, loop_id: i64) -> Result<()> {
    conn.execute("DELETE FROM ab_loops WHERE id = ?1", [loop_id])?;
    Ok(())
}

// ============== Settings CRUD ==============

pub fn set_setting(conn: &Connection, key: &str, value: &str) -> Result<()> {
    conn.execute(
        "INSERT INTO settings (key, value) VALUES (?1, ?2)
         ON CONFLICT(key) DO UPDATE SET value = ?2",
        [key, value],
    )?;
    Ok(())
}

pub fn get_setting(conn: &Connection, key: &str) -> Result<Option<String>> {
    let mut stmt = conn.prepare("SELECT value FROM settings WHERE key = ?1")?;
    let mut rows = stmt.query([key])?;
    if let Some(row) = rows.next()? {
        Ok(Some(row.get(0)?))
    } else {
        Ok(None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // In-memory DB with all embedded migrations applied. Connection stays open
    // for the test's lifetime, so the schema persists.
    fn create_test_db() -> Connection {
        open_in_memory().unwrap()
    }

    #[test]
    fn test_video_crud() {
        let conn = create_test_db();

        let id = insert_video(&conn, "/path/to/video.mp4", "video.mp4").unwrap();
        assert!(id > 0);

        let video = get_video_by_path(&conn, "/path/to/video.mp4").unwrap();
        assert!(video.is_some());
        let v = video.unwrap();
        assert_eq!(v.id, id);
        assert_eq!(v.file_name, "video.mp4");
        assert_eq!(v.watch_count, 0);
        // 100LS defaults from migration 002.
        assert_eq!(v.current_step, 1);
        assert_eq!(v.pass_count, 0);
        assert_eq!(v.pass_target, 100);
        assert_eq!(v.content_hash, None);

        let again = get_video_by_id(&conn, id).unwrap().unwrap();
        assert_eq!(again.file_path, "/path/to/video.mp4");
    }

    #[test]
    fn test_get_all_videos_orders_by_recency() {
        let conn = create_test_db();
        insert_video(&conn, "/a.mp4", "a.mp4").unwrap();
        insert_video(&conn, "/b.mp4", "b.mp4").unwrap();

        // Watching B makes it the most recently watched.
        increment_watch_count(&conn, 2).unwrap();

        let all = get_all_videos(&conn).unwrap();
        assert_eq!(all.len(), 2);
        assert_eq!(all[0].file_name, "b.mp4");
        assert_eq!(all[0].watch_count, 1);
    }

    #[test]
    fn test_watch_progress_upsert() {
        let conn = create_test_db();

        let video_id = insert_video(&conn, "/test.mp4", "test.mp4").unwrap();

        upsert_watch_progress(&conn, video_id, 30.5, 1.0, 30000).unwrap();

        let progress = get_watch_progress(&conn, video_id).unwrap();
        assert!(progress.is_some());
        let p = progress.unwrap();
        assert_eq!(p.position_seconds, 30.5);
    }

    #[test]
    fn test_settings_crud() {
        let conn = create_test_db();

        set_setting(&conn, "playback_rate", "1.5").unwrap();
        let value = get_setting(&conn, "playback_rate").unwrap();
        assert_eq!(value, Some("1.5".to_string()));

        set_setting(&conn, "playback_rate", "2.0").unwrap();
        let value = get_setting(&conn, "playback_rate").unwrap();
        assert_eq!(value, Some("2.0".to_string()));
    }

    #[test]
    fn test_llm_cache_crud() {
        let conn = create_test_db();

        let hash = "abc123";
        let response = r#"{"translation": "hello"}"#;
        insert_llm_cache(&conn, hash, response).unwrap();

        let cached = get_llm_cache(&conn, hash).unwrap();
        assert!(cached.is_some());
        assert_eq!(cached.unwrap().llm_response_json, response);
    }

    #[test]
    fn test_ab_loop_crud() {
        let conn = create_test_db();

        let video_id = insert_video(&conn, "/loop_test.mp4", "loop_test.mp4").unwrap();

        let loop_id = insert_ab_loop(&conn, video_id, 10.0, 20.0, Some("intro")).unwrap();
        assert!(loop_id > 0);

        let loops = get_ab_loops_by_video(&conn, video_id).unwrap();
        assert_eq!(loops.len(), 1);
        assert_eq!(loops[0].start_time, 10.0);
        assert_eq!(loops[0].label, Some("intro".to_string()));

        delete_ab_loop(&conn, loop_id).unwrap();
        let loops = get_ab_loops_by_video(&conn, video_id).unwrap();
        assert!(loops.is_empty());
    }

    #[test]
    fn test_clip_step_and_pass_state() {
        let conn = create_test_db();
        let video_id = insert_video(&conn, "/clip.mp4", "clip.mp4").unwrap();

        set_clip_step(&conn, video_id, 5).unwrap();
        // Out-of-range steps are clamped.
        set_clip_step(&conn, video_id, 99).unwrap();
        let v = get_video_by_path(&conn, "/clip.mp4").unwrap().unwrap();
        assert_eq!(v.current_step, 5);

        assert_eq!(increment_pass(&conn, video_id).unwrap(), 1);
        assert_eq!(increment_pass(&conn, video_id).unwrap(), 2);
        set_pass_count(&conn, video_id, 1).unwrap();
        let v = get_video_by_path(&conn, "/clip.mp4").unwrap().unwrap();
        assert_eq!(v.pass_count, 1);

        set_pass_target(&conn, video_id, 50).unwrap();
        let v = get_video_by_path(&conn, "/clip.mp4").unwrap().unwrap();
        assert_eq!(v.pass_target, 50);
    }

    #[test]
    fn test_line_progress_drill_and_needs_work() {
        let conn = create_test_db();
        let video_id = insert_video(&conn, "/drill.mp4", "drill.mp4").unwrap();

        assert_eq!(increment_drill(&conn, video_id, 3).unwrap(), 1);
        assert_eq!(increment_drill(&conn, video_id, 3).unwrap(), 2);
        set_needs_work(&conn, video_id, 3, true).unwrap();
        set_needs_work(&conn, video_id, 7, true).unwrap();

        let lines = get_line_progress(&conn, video_id).unwrap();
        assert_eq!(lines.len(), 2);
        assert_eq!(lines[0].cue_index, 3);
        assert_eq!(lines[0].drill_count, 2);
        assert!(lines[0].needs_work);
        assert_eq!(lines[1].cue_index, 7);
        assert_eq!(lines[1].drill_count, 0);
        assert!(lines[1].needs_work);

        assert_eq!(count_needs_work(&conn, video_id).unwrap(), 2);
    }

    #[test]
    fn test_subtitle_roles_replace_per_role() {
        let conn = create_test_db();
        let video_id = insert_video(&conn, "/subs.mp4", "subs.mp4").unwrap();

        insert_subtitle(&conn, video_id, "srt", Some("en"), "target v1", Some("target"), false)
            .unwrap();
        insert_subtitle(&conn, video_id, "srt", Some("zh"), "native v1", Some("native"), true)
            .unwrap();
        // Re-importing the target track replaces the old one (one track per role).
        insert_subtitle(&conn, video_id, "srt", Some("en"), "target v2", Some("target"), false)
            .unwrap();

        let subs = get_subtitles_by_video(&conn, video_id).unwrap();
        assert_eq!(subs.len(), 2);
        let target = subs.iter().find(|s| s.role.as_deref() == Some("target")).unwrap();
        assert_eq!(target.content_raw, "target v2");
        assert!(!target.is_generated);
        let native = subs.iter().find(|s| s.role.as_deref() == Some("native")).unwrap();
        assert_eq!(native.content_raw, "native v1");
        assert!(native.is_generated);

        assert_eq!(count_subtitles(&conn, video_id).unwrap(), 2);
    }
}
