use crate::db;
use crate::db::models::{AbLoop, LineProgress, LlmCache, Subtitle, Video, WatchProgress};
use serde::Serialize;
use tauri::State;

/// Wrapper for database connection managed by Tauri state
pub struct DbState(pub std::sync::Mutex<rusqlite::Connection>);

// ============== Progress Commands ==============

#[tauri::command]
pub fn save_progress(
    state: State<'_, DbState>,
    video_id: i64,
    position_seconds: f64,
    playback_rate: f64,
    last_position: i64,
) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let device = db::clip_state::this_device(&conn).map_err(|e| e.to_string())?;
    let stamp = db::clip_state::now_stamp();
    db::clip_state::apply_save_progress(
        &conn,
        video_id,
        position_seconds,
        playback_rate,
        last_position,
        &device,
        stamp,
    )
    .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn get_progress(state: State<'_, DbState>, video_id: i64) -> Result<Option<WatchProgress>, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::get_watch_progress(&conn, video_id).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn increment_watch_count(state: State<'_, DbState>, video_id: i64) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::increment_watch_count(&conn, video_id).map_err(|e| e.to_string())
}

// ============== Video List Commands ==============

/// Video info with progress percentage for the video list view.
/// Serialized as camelCase to match the frontend `VideoInfo` contract.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoInfo {
    pub id: i64,
    pub file_name: String,
    pub file_path: String,
    pub watch_count: i32,
    pub last_watched_at: Option<String>,
    pub progress_percent: f64,
    /// 100LS current Step (1..5), advisory.
    pub current_step: i32,
    /// Step-5 whole-clip Passes accrued.
    pub pass_count: i32,
    /// The Pass goal (the "100").
    pub pass_target: i32,
    /// Count of lines marked Needs-work for this Clip.
    pub needs_work_count: i32,
}

#[tauri::command]
pub fn list_videos(state: State<'_, DbState>) -> Result<Vec<VideoInfo>, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;

    let mut stmt = conn
        .prepare(
            "SELECT v.id, v.file_name, v.file_path, v.watch_count, v.last_watched_at, v.duration,
                    wp.position_seconds, v.current_step, v.pass_count, v.pass_target,
                    (SELECT COUNT(*) FROM line_progress lp
                       WHERE lp.video_id = v.id AND lp.needs_work = 1) AS needs_work_count
             FROM videos v
             LEFT JOIN watch_progress wp ON v.id = wp.video_id
             ORDER BY v.last_watched_at DESC NULLS LAST, v.created_at DESC",
        )
        .map_err(|e| e.to_string())?;

    let rows = stmt
        .query_map([], |row| {
            let id: i64 = row.get(0)?;
            let file_name: String = row.get(1)?;
            let file_path: String = row.get(2)?;
            let watch_count: i32 = row.get(3)?;
            let last_watched_at: Option<String> = row.get(4)?;
            let duration: Option<f64> = row.get(5)?;
            let position_seconds: Option<f64> = row.get(6)?;
            let current_step: i32 = row.get(7)?;
            let pass_count: i32 = row.get(8)?;
            let pass_target: i32 = row.get(9)?;
            let needs_work_count: i32 = row.get(10)?;

            let progress_percent = match (duration, position_seconds) {
                (Some(dur), Some(pos)) if dur > 0.0 => (pos / dur * 100.0).min(100.0),
                _ => 0.0,
            };

            Ok(VideoInfo {
                id,
                file_name,
                file_path,
                watch_count,
                last_watched_at,
                progress_percent,
                current_step,
                pass_count,
                pass_target,
                needs_work_count,
            })
        })
        .map_err(|e| e.to_string())?;

    rows.collect::<Result<Vec<_>, _>>().map_err(|e| e.to_string())
}

// ============== 100LS Learning-State Commands ==============

#[tauri::command]
pub fn set_clip_step(state: State<'_, DbState>, video_id: i64, step: i32) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let device = db::clip_state::this_device(&conn).map_err(|e| e.to_string())?;
    let stamp = db::clip_state::now_stamp();
    db::clip_state::apply_set_clip_step(&conn, video_id, step, &device, stamp)
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn increment_pass(state: State<'_, DbState>, video_id: i64) -> Result<i32, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let device = db::clip_state::this_device(&conn).map_err(|e| e.to_string())?;
    db::clip_state::apply_pass_increment(&conn, video_id, &device).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn set_pass_count(
    state: State<'_, DbState>,
    video_id: i64,
    pass_count: i32,
) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let device = db::clip_state::this_device(&conn).map_err(|e| e.to_string())?;
    db::clip_state::apply_set_pass_count(&conn, video_id, &device, pass_count)
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn set_pass_target(
    state: State<'_, DbState>,
    video_id: i64,
    pass_target: i32,
) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::set_pass_target(&conn, video_id, pass_target).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn increment_drill(
    state: State<'_, DbState>,
    video_id: i64,
    cue_index: i32,
) -> Result<i32, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let device = db::clip_state::this_device(&conn).map_err(|e| e.to_string())?;
    db::clip_state::apply_increment_drill(&conn, video_id, cue_index, &device)
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn set_needs_work(
    state: State<'_, DbState>,
    video_id: i64,
    cue_index: i32,
    needs_work: bool,
) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let stamp = db::clip_state::now_stamp();
    db::clip_state::apply_set_needs_work(&conn, video_id, cue_index, needs_work, stamp)
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn get_line_progress(
    state: State<'_, DbState>,
    video_id: i64,
) -> Result<Vec<LineProgress>, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::get_line_progress(&conn, video_id).map_err(|e| e.to_string())
}

// ============== Subtitle Track Commands ==============

#[tauri::command]
pub fn insert_subtitle(
    state: State<'_, DbState>,
    video_id: i64,
    format: String,
    language: Option<String>,
    content_raw: String,
    role: Option<String>,
    is_generated: bool,
) -> Result<i64, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::insert_subtitle(
        &conn,
        video_id,
        &format,
        language.as_deref(),
        &content_raw,
        role.as_deref(),
        is_generated,
    )
    .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn get_subtitles(state: State<'_, DbState>, video_id: i64) -> Result<Vec<Subtitle>, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::get_subtitles_by_video(&conn, video_id).map_err(|e| e.to_string())
}

// ============== LLM Cache Commands ==============
// Backs the hybrid Native subtitle (ADR-0002): LLM-generated per-line
// translations are cached here so a Clip is only translated once.

#[tauri::command]
pub fn get_llm_cache(
    state: State<'_, DbState>,
    subtitle_text_hash: String,
) -> Result<Option<LlmCache>, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::get_llm_cache(&conn, &subtitle_text_hash).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn set_llm_cache(
    state: State<'_, DbState>,
    subtitle_text_hash: String,
    llm_response_json: String,
) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::insert_llm_cache(&conn, &subtitle_text_hash, &llm_response_json)
        .map(|_| ())
        .map_err(|e| e.to_string())
}

// ============== A-B Loop Commands ==============

#[tauri::command]
pub fn save_ab_loop(
    state: State<'_, DbState>,
    video_id: i64,
    start_time: f64,
    end_time: f64,
    label: Option<String>,
) -> Result<i64, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let stamp = db::clip_state::now_stamp();
    db::clip_state::apply_insert_ab_loop(
        &conn,
        video_id,
        start_time,
        end_time,
        label.as_deref(),
        stamp,
    )
    .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn delete_ab_loop(state: State<'_, DbState>, loop_id: i64) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let stamp = db::clip_state::now_stamp();
    db::clip_state::apply_delete_ab_loop(&conn, loop_id, stamp).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn get_ab_loops(state: State<'_, DbState>, video_id: i64) -> Result<Vec<AbLoop>, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::get_ab_loops_by_video(&conn, video_id).map_err(|e| e.to_string())
}

// ============== Video Commands ==============

#[tauri::command]
pub fn get_video_by_path(state: State<'_, DbState>, file_path: String) -> Result<Option<Video>, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::get_video_by_path(&conn, &file_path).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn insert_video(
    state: State<'_, DbState>,
    file_path: String,
    file_name: String,
) -> Result<i64, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let video_id = db::insert_video(&conn, &file_path, &file_name).map_err(|e| e.to_string())?;

    // Stamp the Clip's cross-device identity (ADR-0003) so it can sync. Best
    // effort: a hash failure (e.g. an unreadable path) must not block the
    // import — the Clip simply stays out of sync until it's hashed.
    match crate::mirror::content_hash(std::path::Path::new(&file_path)) {
        Ok(hash) => {
            if let Err(err) = db::clip_state::set_content_hash(&conn, video_id, &hash) {
                log::warn!("could not store content hash for {file_path}: {err}");
            }
        }
        Err(err) => log::warn!("could not hash {file_path} for sync: {err}"),
    }
    Ok(video_id)
}

#[tauri::command]
pub fn update_video_duration(
    state: State<'_, DbState>,
    video_id: i64,
    duration: f64,
) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::update_video_duration(&conn, video_id, duration).map_err(|e| e.to_string())
}

// ============== Settings Commands ==============

#[tauri::command]
pub fn get_setting(state: State<'_, DbState>, key: String) -> Result<Option<String>, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::get_setting(&conn, &key).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn set_setting(state: State<'_, DbState>, key: String, value: String) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::set_setting(&conn, &key, &value).map_err(|e| e.to_string())
}