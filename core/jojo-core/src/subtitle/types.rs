//! Subtitle domain types: the cross-shell vocabulary for tracks, cues, and
//! the format/role tags the database stores.

use serde::{Deserialize, Serialize};

/// A subtitle file format the parser understands.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SubtitleFormat {
    /// SubRip (`.srt`) — `00:00:01,000 --> 00:00:03.000`, numbered blocks.
    Srt,
    /// Advanced SubStation Alpha (`.ass` / `.ssa`) — `[Events]` dialogue lines.
    Ass,
    /// WebVTT (`.vtt`) — `WEBVTT` header, `.` millisecond separator.
    Vtt,
}

impl SubtitleFormat {
    /// The lower-case tag stored in the `subtitles.format` column.
    pub fn as_str(&self) -> &'static str {
        match self {
            SubtitleFormat::Srt => "srt",
            SubtitleFormat::Ass => "ass",
            SubtitleFormat::Vtt => "vtt",
        }
    }

    /// Parse a stored `format` tag (or a file extension) back.
    pub fn from_str_tag(tag: &str) -> Option<Self> {
        match tag.trim().to_ascii_lowercase().as_str() {
            "srt" => Some(SubtitleFormat::Srt),
            "ass" | "ssa" => Some(SubtitleFormat::Ass),
            "vtt" => Some(SubtitleFormat::Vtt),
            _ => None,
        }
    }

    /// The conventional file extension (used for adjacent-track discovery).
    pub fn file_extension(&self) -> &'static str {
        match self {
            SubtitleFormat::Srt => "srt",
            SubtitleFormat::Ass => "ass",
            SubtitleFormat::Vtt => "vtt",
        }
    }
}

/// The role a subtitle track plays for a Clip in the 100LS flow.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SubtitleRole {
    /// The learner's own language, for Step-2 plot comprehension.
    Native,
    /// The language being learned — the word-segmented, clickable track.
    Target,
}

impl SubtitleRole {
    /// The tag stored in the `subtitles.role` column ('native' | 'target').
    pub fn as_str(&self) -> &'static str {
        match self {
            SubtitleRole::Native => "native",
            SubtitleRole::Target => "target",
        }
    }

    /// Parse a stored `role` tag. Legacy/untagged tracks read as Target.
    pub fn from_str_tag(tag: &str) -> Option<Self> {
        match tag.trim().to_ascii_lowercase().as_str() {
            "native" => Some(SubtitleRole::Native),
            "target" => Some(SubtitleRole::Target),
            _ => None,
        }
    }
}

/// A parsed subtitle track attached to a Clip, with its cues decoded.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SubtitleTrack {
    /// The `subtitles.id` row.
    pub id: i64,
    /// The owning Clip (video) id.
    pub video_id: i64,
    /// The source format tag.
    pub format: String,
    /// BCP-47-ish language tag, when known.
    pub language: Option<String>,
    /// The track's 100LS role (Native/Target). `None` = legacy untagged.
    pub role: Option<SubtitleRole>,
    /// True when the track was LLM-generated rather than imported (ADR-0002).
    pub is_generated: bool,
    /// The parsed cues, in file order.
    pub cues: Vec<SubtitleCue>,
}

/// A single subtitle cue representing one timed text entry.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SubtitleCue {
    /// Unique identifier (SRT sequence number, ASS layer field, or VTT id).
    pub id: String,
    /// Start time in seconds.
    pub start_time: f64,
    /// End time in seconds.
    pub end_time: f64,
    /// Cleaned text with HTML/formatting tags stripped, newlines flattened.
    pub text: String,
    /// Original text with formatting preserved (`\N` as real newlines, etc.).
    pub original_text: String,
}

/// A clickable word/token in a cue, produced by the segmenter.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordToken {
    /// The token's text.
    pub word: String,
    /// True for punctuation/whitespace-adjacent marks; word tokens are false.
    pub is_punctuation: bool,
    /// Token start, in UTF-16 code units (matches the TS segmenter and the
    /// NSString/Kotlin-String offsets the native shells measure clicks in).
    pub start_index: u32,
    /// Token end (exclusive), same index space as `start_index`.
    pub end_index: u32,
}
