//! Subtitle parsing, cue lookup, and word segmentation — the pure text side
//! of the app, shared byte-for-byte by every shell.

pub mod lookup;
pub mod parser;
pub mod segmenter;
pub mod types;

pub use lookup::{find_cue_at_time, find_next_cue, find_prev_cue, nearest_cue};
pub use parser::{
    detect_subtitle_format, format_time, parse_ass, parse_srt, parse_subtitle, parse_vtt,
    parse_ass_time, parse_srt_time, parse_vtt_time, strip_bom, strip_html_tags,
};
pub use segmenter::{is_contraction, is_punctuation, segment_words};
pub use types::{SubtitleCue, SubtitleFormat, SubtitleRole, SubtitleTrack, WordToken};
