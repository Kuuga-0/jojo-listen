//! 100LS Steps and Subtitle modes: the advisory scaffolding around a Clip.
//!
//! Ported from the desktop's `App.tsx` constants and
//! `useLearningState`/`CONTEXT.md` semantics. The Step is the learner's
//! manual marker; the core only ever uses it as a default (never a gate).

use serde::{Deserialize, Serialize};

/// One of the five canonical 100LS stages (1 blind-watch → 2 native-subtitle
/// watch → 3 target-subtitle + lookup → 4 line-by-line shadowing →
/// 5 subtitle-off ×100). The learner advances it **by hand**.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub enum StudyStep {
    /// Blind watch — no subtitles.
    Step1,
    /// Native-subtitle watch — grasp the plot.
    Step2,
    /// Target-subtitle watch + word lookup.
    Step3,
    /// Line-by-line shadowing (Drill mode lives here).
    Step4,
    /// Subtitle-off whole-clip shadowing ×100 (Passes accrue here).
    Step5,
}

impl StudyStep {
    /// The numeric Step (1..5) persisted in `videos.current_step`.
    pub fn value(&self) -> i32 {
        match self {
            StudyStep::Step1 => 1,
            StudyStep::Step2 => 2,
            StudyStep::Step3 => 3,
            StudyStep::Step4 => 4,
            StudyStep::Step5 => 5,
        }
    }

    /// Parse a stored Step value, clamped to 1..=5 (the DB stays advisory).
    pub fn from_i32(value: i32) -> Self {
        match value.clamp(1, 5) {
            1 => StudyStep::Step1,
            2 => StudyStep::Step2,
            3 => StudyStep::Step3,
            4 => StudyStep::Step4,
            _ => StudyStep::Step5,
        }
    }

    /// The next Step up (saturating at 5) — the "advance Step" control.
    pub fn next(&self) -> Self {
        StudyStep::from_i32(self.value() + 1)
    }
}

/// Which subtitle track a player Surface shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SubtitleMode {
    /// Blind — no subtitles (Step 1, Step 5).
    Off,
    /// The learner's language (Step 2).
    Native,
    /// The language being learned — word-segmented, clickable (Steps 3–4).
    Target,
    /// Both tracks at once.
    Dual,
}

/// The cycle order of the subtitle-mode control (wraps around).
const SUBTITLE_MODE_ORDER: [SubtitleMode; 4] = [
    SubtitleMode::Off,
    SubtitleMode::Native,
    SubtitleMode::Target,
    SubtitleMode::Dual,
];

impl SubtitleMode {
    /// Advance to the next mode in the control's cycle: Off → Native →
    /// Target → Dual → Off.
    pub fn cycle(&self) -> Self {
        let idx = SUBTITLE_MODE_ORDER
            .iter()
            .position(|m| m == self)
            .unwrap_or(0);
        SUBTITLE_MODE_ORDER[(idx + 1) % SUBTITLE_MODE_ORDER.len()]
    }

    /// The lower-case tag persisted in the `subtitle_mode` setting.
    pub fn as_str(&self) -> &'static str {
        match self {
            SubtitleMode::Off => "off",
            SubtitleMode::Native => "native",
            SubtitleMode::Target => "target",
            SubtitleMode::Dual => "dual",
        }
    }

    /// Parse a stored `subtitle_mode` setting value.
    pub fn from_str_tag(tag: &str) -> Option<Self> {
        match tag.trim().to_ascii_lowercase().as_str() {
            "off" => Some(SubtitleMode::Off),
            "native" => Some(SubtitleMode::Native),
            "target" => Some(SubtitleMode::Target),
            "dual" => Some(SubtitleMode::Dual),
            _ => None,
        }
    }
}

/// The advisory default subtitle mode for each 100LS Step (always overridable):
/// `1 → Off`, `2 → Native`, `3 → Target`, `4 → Target`, `5 → Off`.
pub fn default_subtitle_mode_for_step(step: StudyStep) -> SubtitleMode {
    match step {
        StudyStep::Step1 => SubtitleMode::Off, // blind watch
        StudyStep::Step2 => SubtitleMode::Native, // grasp the plot
        StudyStep::Step3 | StudyStep::Step4 => SubtitleMode::Target, // + lookup / shadowing
        StudyStep::Step5 => SubtitleMode::Off, // subtitle-off ×100
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn step_values_round_trip() {
        for value in 1..=5 {
            assert_eq!(StudyStep::from_i32(value).value(), value);
        }
    }

    #[test]
    fn step_clamps_out_of_range_values() {
        assert_eq!(StudyStep::from_i32(0), StudyStep::Step1);
        assert_eq!(StudyStep::from_i32(-3), StudyStep::Step1);
        assert_eq!(StudyStep::from_i32(99), StudyStep::Step5);
    }

    #[test]
    fn step_advances_and_saturates() {
        assert_eq!(StudyStep::Step1.next(), StudyStep::Step2);
        assert_eq!(StudyStep::Step4.next(), StudyStep::Step5);
        assert_eq!(StudyStep::Step5.next(), StudyStep::Step5);
    }

    #[test]
    fn advisory_defaults_match_the_100ls_method() {
        assert_eq!(
            default_subtitle_mode_for_step(StudyStep::Step1),
            SubtitleMode::Off
        );
        assert_eq!(
            default_subtitle_mode_for_step(StudyStep::Step2),
            SubtitleMode::Native
        );
        assert_eq!(
            default_subtitle_mode_for_step(StudyStep::Step3),
            SubtitleMode::Target
        );
        assert_eq!(
            default_subtitle_mode_for_step(StudyStep::Step4),
            SubtitleMode::Target
        );
        assert_eq!(
            default_subtitle_mode_for_step(StudyStep::Step5),
            SubtitleMode::Off
        );
    }

    #[test]
    fn subtitle_mode_cycles_off_native_target_dual() {
        assert_eq!(SubtitleMode::Off.cycle(), SubtitleMode::Native);
        assert_eq!(SubtitleMode::Native.cycle(), SubtitleMode::Target);
        assert_eq!(SubtitleMode::Target.cycle(), SubtitleMode::Dual);
        assert_eq!(SubtitleMode::Dual.cycle(), SubtitleMode::Off);
    }

    #[test]
    fn subtitle_mode_tags_round_trip() {
        for mode in SUBTITLE_MODE_ORDER {
            assert_eq!(SubtitleMode::from_str_tag(mode.as_str()), Some(mode));
        }
        assert_eq!(SubtitleMode::from_str_tag("nonsense"), None);
    }
}
