//! The pure 100LS domain rules — Step & Subtitle-mode advisories, the
//! ADR-0001 Pass tracker, the A–B loop + Drill-mode state machines, and
//! playback-rate helpers. No I/O, no clocks: every shell drives these with
//! its own player events and gets the exact desktop behavior back.

pub mod ab_loop;
pub mod pass;
pub mod rate;
pub mod step;

pub use ab_loop::{
    AbLoopError, AbLoopState, AbLoopStatus, DrillDeparture, DrillMode, LoopAction, END_MARGIN,
    START_MARGIN,
};
pub use pass::{
    needed_cues, PassTracker, LARGE_FORWARD_SEEK_SECONDS, MIN_CUE_COVERAGE,
    RESTART_THRESHOLD_SECONDS,
};
pub use rate::{
    clamp_rate, is_supported_rate, next_rate, prev_rate, DEFAULT_RATE, PLAYBACK_RATES,
};
pub use step::{default_subtitle_mode_for_step, StudyStep, SubtitleMode};
