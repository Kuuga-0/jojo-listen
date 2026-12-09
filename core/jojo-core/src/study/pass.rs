//! The ADR-0001 Step-5 Pass auto-increment tracker.
//!
//! A whole-clip Pass counts **only** when the playhead reaches the clip end
//! after a *substantially continuous* play-through — not on the bare "ended"
//! event, which would also reward a skip-to-the-end. "Substantially
//! continuous" is, per the ADR:
//!
//! - **≥90% of the Target cues elapsed** (the primary guard — skipping a
//!   chunk forward leaves cues unseen, so coverage drops below the bar), and
//! - **no large forward seek** (a secondary taint that additionally rejects
//!   the case where the learner had already seen ≥90% and then jumped past
//!   the tail just to fire `ended`).
//!
//! The shell feeds the tracker player events (time updates, seeks, end) —
//! exactly the event shape `usePassTracking` listened to on the HTML5
//! `<video>` element; the tracker itself is pure and clock-free.
//!
//! Enable tracking only while the Clip is on Step 5 and a player surface is
//! live; toggling (or loading a new clip) starts a fresh play-through via
//! [`PassTracker::reset`].

use std::collections::BTreeSet;

use crate::subtitle::SubtitleCue;

/// A forward jump larger than this (seconds) disqualifies the play-through.
pub const LARGE_FORWARD_SEEK_SECONDS: f64 = 10.0;

/// Fraction of the Target cues that must elapse for the play-through to count.
pub const MIN_CUE_COVERAGE: f64 = 0.9;

/// A jump back to (or before) this position opens a fresh play-through.
pub const RESTART_THRESHOLD_SECONDS: f64 = 1.0;

/// One play-through's worth of continuity evidence (ADR-0001).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct PassTracker {
    /// Cue indices whose time window the playhead has passed through.
    seen_cues: BTreeSet<usize>,
    /// Set when a large forward seek taints this play-through.
    tainted: bool,
    /// The playhead position the tracker last saw.
    last_time: f64,
}

impl PassTracker {
    /// A fresh play-through begins: call when tracking (re-)engages (entering
    /// Step 5, opening a player surface, loading a different Clip) and after
    /// every "ended".
    pub fn reset(&mut self, current_time: f64) {
        self.seen_cues.clear();
        self.tainted = false;
        self.last_time = current_time;
    }

    /// A playhead tick: remember which cue (if any) the playhead is inside.
    pub fn on_time_update(&mut self, time: f64, cues: &[SubtitleCue]) {
        if let Some(idx) = cue_index_at_time(cues, time) {
            self.seen_cues.insert(idx);
        }
        self.last_time = time;
    }

    /// A seek landed at `time`: a jump back to the very start opens a new
    /// play-through; a large forward jump taints this one.
    pub fn on_seeked(&mut self, time: f64) {
        if time <= RESTART_THRESHOLD_SECONDS {
            // Jumping back to the very start opens a new play-through.
            self.seen_cues.clear();
            self.tainted = false;
        } else if time - self.last_time > LARGE_FORWARD_SEEK_SECONDS {
            self.tainted = true;
        }
        self.last_time = time;
    }

    /// Playback reached the clip end: returns `true` **iff** the play-through
    /// was substantially continuous (untainted AND ≥90% of cues elapsed) —
    /// the caller then records one whole-clip Pass. Whether or not it
    /// counted, the next play-through starts clean.
    pub fn on_ended(&mut self, cues: &[SubtitleCue]) -> bool {
        let needed = needed_cues(cues.len());
        let covered = self.seen_cues.len() >= needed;
        let counts = !self.tainted && covered;
        self.seen_cues.clear();
        self.tainted = false;
        counts
    }

    /// Cue windows covered so far (test/diagnostic use).
    pub fn seen_cue_count(&self) -> usize {
        self.seen_cues.len()
    }

    /// Whether a large forward seek has tainted the current play-through.
    pub fn is_tainted(&self) -> bool {
        self.tainted
    }
}

/// How many of `total` cues must elapse: `ceil(total * 0.9)`.
pub fn needed_cues(total: usize) -> usize {
    (total as f64 * MIN_CUE_COVERAGE).ceil() as usize
}

/// The cue covering `time` (`start <= time <= end`), matching the desktop's
/// linear scan.
fn cue_index_at_time(cues: &[SubtitleCue], time: f64) -> Option<usize> {
    cues.iter()
        .position(|cue| time >= cue.start_time && time <= cue.end_time)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Ten 1s cues at 0–1, 2–3, ... 18–19 (the original suite's shape).
    fn make_cues(n: usize) -> Vec<SubtitleCue> {
        (0..n)
            .map(|i| SubtitleCue {
                id: i.to_string(),
                start_time: (i * 2) as f64,
                end_time: (i * 2 + 1) as f64,
                text: format!("line {i}"),
                original_text: format!("line {i}"),
            })
            .collect()
    }

    /// Play through the first `count` cues (playhead to each cue midpoint).
    fn play_through(tracker: &mut PassTracker, cues: &[SubtitleCue], count: usize) {
        for i in 0..count {
            let t = cues[i].start_time + 0.5;
            tracker.on_time_update(t, cues);
        }
    }

    #[test]
    fn counts_a_pass_on_a_continuous_full_play_through() {
        let cues = make_cues(10);
        let mut tracker = PassTracker::default();
        tracker.reset(0.0);

        play_through(&mut tracker, &cues, 10);
        assert!(tracker.on_ended(&cues));
    }

    #[test]
    fn counts_when_coverage_is_exactly_90_percent() {
        let cues = make_cues(10);
        let mut tracker = PassTracker::default();
        tracker.reset(0.0);

        play_through(&mut tracker, &cues, 9); // 9/10 = 0.9
        assert!(tracker.on_ended(&cues));
    }

    #[test]
    fn does_not_count_when_coverage_is_below_90_percent() {
        let cues = make_cues(10);
        let mut tracker = PassTracker::default();
        tracker.reset(0.0);

        play_through(&mut tracker, &cues, 5); // only half the cues seen
        assert!(!tracker.on_ended(&cues));
    }

    #[test]
    fn does_not_count_when_a_large_forward_seek_taints_the_play_through() {
        let cues = make_cues(10);
        let mut tracker = PassTracker::default();
        tracker.reset(0.0);

        play_through(&mut tracker, &cues, 9); // coverage met...
        // ...but then jump far forward (from the last playhead position) past
        // the tail to force the end.
        let last_played = cues[8].start_time + 0.5;
        tracker.on_seeked(last_played + LARGE_FORWARD_SEEK_SECONDS + 5.0);
        assert!(!tracker.on_ended(&cues));
    }

    #[test]
    fn tolerates_a_small_forward_seek() {
        let cues = make_cues(10);
        let mut tracker = PassTracker::default();
        tracker.reset(0.0);

        // Nudge forward 5s a couple of times while covering the cues — normal use.
        for i in 0..10 {
            let t = cues[i].start_time + 0.5;
            tracker.on_time_update(t, &cues);
            tracker.on_seeked(t + 5.0); // +5s nudge, under the 10s bar
        }
        assert!(tracker.on_ended(&cues));
    }

    #[test]
    fn starts_a_fresh_play_through_after_each_end() {
        let cues = make_cues(10);
        let mut tracker = PassTracker::default();
        tracker.reset(0.0);

        play_through(&mut tracker, &cues, 10);
        assert!(tracker.on_ended(&cues)); // Pass #1

        // Second play-through only covers half → must not count.
        play_through(&mut tracker, &cues, 4);
        assert!(!tracker.on_ended(&cues));
    }

    #[test]
    fn seeking_back_to_the_start_resets_a_tainted_play_through() {
        let cues = make_cues(10);
        let mut tracker = PassTracker::default();
        tracker.reset(0.0);

        // Taint, then rewind to the start and watch cleanly through.
        tracker.on_seeked(50.0); // large forward from 0 → tainted
        assert!(tracker.is_tainted());
        tracker.on_seeked(0.0); // back to start → fresh play-through
        assert!(!tracker.is_tainted());
        play_through(&mut tracker, &cues, 10);
        assert!(tracker.on_ended(&cues));
    }

    #[test]
    fn the_100th_cue_boundary_uses_ceiling() {
        // ceil(100 * 0.9) = 90; 89 covered must not count, 90 must.
        let cues = make_cues(100);
        let mut tracker = PassTracker::default();
        tracker.reset(0.0);
        play_through(&mut tracker, &cues, 89);
        assert!(!tracker.on_ended(&cues));

        let mut tracker = PassTracker::default();
        tracker.reset(0.0);
        play_through(&mut tracker, &cues, 90);
        assert!(tracker.on_ended(&cues));
    }

    #[test]
    fn empty_cue_list_counts_a_clean_play_through() {
        // No cues → needed = 0 → an untainted "ended" counts (the ADR's guard
        // is about skipping; with no cues there is nothing to skip).
        let mut tracker = PassTracker::default();
        tracker.reset(0.0);
        tracker.on_time_update(42.0, &[]);
        assert!(tracker.on_ended(&[]));
    }

    #[test]
    fn needed_cues_matches_the_ceiling_rule() {
        assert_eq!(needed_cues(0), 0);
        assert_eq!(needed_cues(1), 1);
        assert_eq!(needed_cues(10), 9);
        assert_eq!(needed_cues(11), 10); // ceil(9.9)
        assert_eq!(needed_cues(100), 90);
    }
}
