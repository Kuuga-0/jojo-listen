use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Video {
    pub id: i64,
    pub file_path: String,
    pub file_name: String,
    pub duration: Option<f64>,
    pub created_at: String,
    pub last_watched_at: Option<String>,
    pub watch_count: i32,
    /// 100LS current Step (1..5), advisory; the learner advances it by hand.
    pub current_step: i32,
    /// Step-5 whole-clip shadowing Passes accrued so far.
    pub pass_count: i32,
    /// The Pass goal — the "100" in 100LS.
    pub pass_target: i32,
    /// Stable cross-device Clip identity: SHA-256 of the video bytes
    /// (migration 004 / ADR-0003). `None` until computed at import/Mirror time.
    pub content_hash: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Subtitle {
    pub id: i64,
    pub video_id: i64,
    pub format: String,
    pub language: Option<String>,
    pub content_raw: String,
    pub created_at: String,
    /// 'native' | 'target' (None = legacy/untagged, treated as target).
    pub role: Option<String>,
    /// True when this track was LLM-generated rather than imported.
    pub is_generated: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WatchProgress {
    pub id: i64,
    pub video_id: i64,
    pub position_seconds: f64,
    pub playback_rate: f64,
    pub last_position: i64,
}

/// Per-line state for Step-4 drilling and the Needs-work (待加强) list.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LineProgress {
    pub id: i64,
    pub video_id: i64,
    pub cue_index: i32,
    pub drill_count: i32,
    pub needs_work: bool,
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LlmCache {
    pub id: i64,
    pub subtitle_text_hash: String,
    pub llm_response_json: String,
    pub created_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AbLoop {
    pub id: i64,
    pub video_id: i64,
    pub start_time: f64,
    pub end_time: f64,
    pub label: Option<String>,
    pub created_at: String,
}
