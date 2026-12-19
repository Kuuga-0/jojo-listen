//! The manual A–B loop state machine and the Step-4 **Drill mode** that
//! auto-drives it.
//!
//! Manual loop (`AbLoopState`): `Idle → ASet → AbSet → Looping`, with the
//! desktop's exact rules — A snaps to the nearest cue start, B to the nearest
//! cue end; A may be re-set while only A is placed; A after B and B at/before
//! A are rejected; `ended` demotes Looping back to AbSet.
//!
//! Drill mode (`DrillMode`): the Step-4 working state — the loop auto-targets
//! the line under the playhead (no manual A/B), next/prev moves the loop to
//! the adjacent line, and leaving a line **emits its cue index and wrap
//! count** so the caller records the Drill count for that line. The learner
//! advances by hand when they feel fluent — never auto-advanced.

use crate::subtitle::SubtitleCue;

/// Loop-wrap margins from the desktop hook: the playhead may run this far
/// past B (or fall this far behind A) before the jump back triggers.
pub const START_MARGIN: f64 = 0.3;
pub const END_MARGIN: f64 = 0.5;

/// The state machine's shape.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AbLoopStatus {
    /// No loop placed.
    Idle,
    /// A placed, B not yet.
    ASet,
    /// Both points placed, not yet looping.
    AbSet,
    /// Actively looping between A and B.
    Looping,
}

/// What a playback-surface tick should do about the loop.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum LoopAction {
    /// Do nothing — the playhead is inside the loop (or no loop is running).
    None,
    /// The playhead passed B: jump back to `a_time`. One completed
    /// repetition — Drill mode counts a wrap per one of these.
    WrapBack { a_time: f64 },
    /// The playhead fell before A: snap back to `a_time` (not a repetition).
    CorrectBack { a_time: f64 },
}

/// Why a loop point was rejected (the shell renders these as its OSD).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AbLoopError {
    /// A was placed after the existing B point.
    AAfterB,
    /// B was placed before B was ever set.
    BWithoutA,
    /// B was placed at or before the A point.
    BBeforeA,
    /// Loop start requested while not fully placed.
    NotAbSet,
    /// Loop stop requested while not looping.
    NotLooping,
}

impl std::fmt::Display for AbLoopError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let msg = match self {
            AbLoopError::AAfterB => "A-B Loop: A must be before B",
            AbLoopError::BWithoutA => "A-B Loop: Set A point first",
            AbLoopError::BBeforeA => "A-B Loop: B must be after A",
            AbLoopError::NotAbSet => "A-B Loop: place A and B first",
            AbLoopError::NotLooping => "A-B Loop: not looping",
        };
        write!(f, "{msg}")
    }
}

/// The manual A–B loop state machine. Pure: the shell feeds playhead ticks
/// through [`AbLoopState::tick`] and applies the returned [`LoopAction`].
#[derive(Debug, Clone, PartialEq)]
pub struct AbLoopState {
    pub status: AbLoopStatus,
    pub a_time: Option<f64>,
    pub b_time: Option<f64>,
}

impl Default for AbLoopState {
    fn default() -> Self {
        AbLoopState {
            status: AbLoopStatus::Idle,
            a_time: None,
            b_time: None,
        }
    }
}

/// Snap `time` to the nearest cue start (for the A point).
fn snap_to_start_time(time: f64, cues: Option<&[SubtitleCue]>) -> f64 {
    match cues {
        None => time,
        Some(cues) if cues.is_empty() => time,
        Some(cues) => cues
            .iter()
            .map(|c| c.start_time)
            .min_by(|a, b| {
                (a - time)
                    .abs()
                    .partial_cmp(&(b - time).abs())
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .unwrap_or(time),
    }
}

/// Snap `time` to the nearest cue end (for the B point).
fn snap_to_end_time(time: f64, cues: Option<&[SubtitleCue]>) -> f64 {
    match cues {
        None => time,
        Some(cues) if cues.is_empty() => time,
        Some(cues) => cues
            .iter()
            .map(|c| c.end_time)
            .min_by(|a, b| {
                (a - time)
                    .abs()
                    .partial_cmp(&(b - time).abs())
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .unwrap_or(time),
    }
}

impl AbLoopState {
    pub fn new() -> Self {
        Self::default()
    }

    /// Place the A point, snapping to the nearest cue start when cues are
    /// known. Re-setting A while only A is placed moves it; A after an
    /// existing B is rejected.
    pub fn set_a_point(
        &mut self,
        time: f64,
        cues: Option<&[SubtitleCue]>,
    ) -> Result<(), AbLoopError> {
        let snapped = snap_to_start_time(time, cues);
        if let Some(b) = self.b_time {
            if snapped > b {
                return Err(AbLoopError::AAfterB);
            }
        }
        self.status = AbLoopStatus::ASet;
        self.a_time = Some(snapped);
        Ok(())
    }

    /// Place the B point, snapping to the nearest cue end. Requires A first;
    /// B at or before A is rejected. Completes the pair (`AbSet`).
    pub fn set_b_point(
        &mut self,
        time: f64,
        cues: Option<&[SubtitleCue]>,
    ) -> Result<(), AbLoopError> {
        let snapped = snap_to_end_time(time, cues);
        let Some(a) = self.a_time else {
            return Err(AbLoopError::BWithoutA);
        };
        if snapped <= a {
            return Err(AbLoopError::BBeforeA);
        }
        self.status = AbLoopStatus::AbSet;
        self.b_time = Some(snapped);
        Ok(())
    }

    /// Start looping (only from `AbSet`). Returns the A point the shell
    /// should seek to.
    pub fn start_loop(&mut self) -> Result<f64, AbLoopError> {
        if self.status != AbLoopStatus::AbSet {
            return Err(AbLoopError::NotAbSet);
        }
        self.status = AbLoopStatus::Looping;
        Ok(self.a_time.expect("AbSet always carries an A point"))
    }

    /// Stop looping — back to `AbSet` (the points stay for a re-start).
    pub fn stop_loop(&mut self) -> Result<(), AbLoopError> {
        if self.status != AbLoopStatus::Looping {
            return Err(AbLoopError::NotLooping);
        }
        self.status = AbLoopStatus::AbSet;
        Ok(())
    }

    /// Clear the loop from any state (a no-op from `Idle`).
    pub fn clear_loop(&mut self) {
        self.status = AbLoopStatus::Idle;
        self.a_time = None;
        self.b_time = None;
    }

    /// Playback ended: a running loop demotes to `AbSet` (never keeps
    /// looping past the clip end).
    pub fn on_ended(&mut self) {
        if self.status == AbLoopStatus::Looping {
            self.status = AbLoopStatus::AbSet;
        }
    }

    /// Should the playhead jump back? The shell calls this per tick (its own
    /// ~200 ms cooldown applies — the desktop's dedupe for double events).
    pub fn should_loop_back(&self, current_time: f64) -> LoopAction {
        if self.status != AbLoopStatus::Looping {
            return LoopAction::None;
        }
        let (a, b) = (
            self.a_time.expect("Looping always carries an A point"),
            self.b_time.expect("Looping always carries a B point"),
        );
        if current_time >= b - END_MARGIN {
            LoopAction::WrapBack { a_time: a }
        } else if current_time < a - START_MARGIN {
            LoopAction::CorrectBack { a_time: a }
        } else {
            LoopAction::None
        }
    }

    /// Alias for [`AbLoopState::should_loop_back`], named for how the shell
    /// drives it.
    pub fn tick(&self, current_time: f64) -> LoopAction {
        self.should_loop_back(current_time)
    }
}

/// The Step-4 Drill mode: an A–B loop auto-locked to one line at a time.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DrillMode {
    /// Whether Drill mode is engaged.
    pub active: bool,
    /// The 0-based cue index the loop is currently locked to.
    pub cue_index: i32,
    /// Wraps completed on the current line since entering it.
    pub wraps: u32,
}

/// What moving on (or leaving) a drilled line reports, so the caller can
/// record its Drill count.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DrillDeparture {
    /// The cue index of the line being left.
    pub cue_index: i32,
    /// Completed loop wraps on that line.
    pub wraps: u32,
}

impl Default for DrillMode {
    fn default() -> Self {
        DrillMode {
            active: false,
            cue_index: 0,
            wraps: 0,
        }
    }
}

impl DrillMode {
    pub fn new() -> Self {
        Self::default()
    }

    /// Enter Drill mode locked to the line at `cue_index`, wiring the loop to
    /// that cue's bounds. Returns the loop bounds the shell should apply
    /// (`(start, end)`), or `None` when the cue does not exist.
    pub fn enter(&mut self, cue_index: i32, cues: &[SubtitleCue]) -> Option<(f64, f64)> {
        if cue_index < 0 {
            return None;
        }
        let cue = cues.get(cue_index as usize)?;
        self.active = true;
        self.cue_index = cue_index;
        self.wraps = 0;
        Some((cue.start_time, cue.end_time))
    }

    /// One completed loop wrap on the current line — the caller may record a
    /// Drill per wrap; Drill mode just tallies. Returns the line's cue index.
    pub fn on_loop_wrap(&mut self) -> i32 {
        self.wraps += 1;
        self.cue_index
    }

    /// Move the loop to the next line. Emits the departed line's index and
    /// wrap count so the caller records its Drill count on leave. `None` when
    /// already at the last line (the learner advances by hand, never auto).
    pub fn move_next(&mut self, cues: &[SubtitleCue]) -> Option<(DrillDeparture, (f64, f64))> {
        self.move_to(self.cue_index + 1, cues)
    }

    /// Move the loop to the previous line (same emission contract).
    pub fn move_prev(&mut self, cues: &[SubtitleCue]) -> Option<(DrillDeparture, (f64, f64))> {
        self.move_to(self.cue_index - 1, cues)
    }

    fn move_to(
        &mut self,
        target: i32,
        cues: &[SubtitleCue],
    ) -> Option<(DrillDeparture, (f64, f64))> {
        if !self.active {
            return None;
        }
        if target < 0 || target as usize >= cues.len() {
            return None;
        }
        let departure = DrillDeparture {
            cue_index: self.cue_index,
            wraps: self.wraps,
        };
        let cue = &cues[target as usize];
        self.cue_index = target;
        self.wraps = 0;
        Some((departure, (cue.start_time, cue.end_time)))
    }

    /// Leave Drill mode. Emits the final line's index and wrap count so the
    /// caller records its Drill count on leave.
    pub fn leave(&mut self) -> Option<DrillDeparture> {
        if !self.active {
            return None;
        }
        self.active = false;
        Some(DrillDeparture {
            cue_index: self.cue_index,
            wraps: self.wraps,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cue(id: &str, start: f64, end: f64) -> SubtitleCue {
        SubtitleCue {
            id: id.to_string(),
            start_time: start,
            end_time: end,
            text: format!("line {id}"),
            original_text: format!("line {id}"),
        }
    }

    fn three_cues() -> Vec<SubtitleCue> {
        vec![
            cue("1", 0.0, 3.0),
            cue("2", 3.0, 7.0),
            cue("3", 7.0, 10.0),
        ]
    }

    // ===================== initial state =====================

    #[test]
    fn starts_idle_with_no_points() {
        let state = AbLoopState::new();
        assert_eq!(state.status, AbLoopStatus::Idle);
        assert_eq!(state.a_time, None);
        assert_eq!(state.b_time, None);
    }

    // ===================== set_a_point =====================

    #[test]
    fn transitions_from_idle_to_a_set() {
        let mut state = AbLoopState::new();
        state.set_a_point(5.0, None).unwrap();
        assert_eq!(state.status, AbLoopStatus::ASet);
        assert_eq!(state.a_time, Some(5.0));
        assert_eq!(state.b_time, None);
    }

    #[test]
    fn can_re_set_a_point_when_already_in_a_set() {
        let mut state = AbLoopState::new();
        state.set_a_point(5.0, None).unwrap();
        state.set_a_point(8.0, None).unwrap();
        assert_eq!(state.status, AbLoopStatus::ASet);
        assert_eq!(state.a_time, Some(8.0));
    }

    #[test]
    fn rejects_a_point_after_existing_b_point() {
        let mut state = AbLoopState::new();
        state.set_a_point(5.0, None).unwrap();
        state.set_b_point(10.0, None).unwrap();
        assert_eq!(state.status, AbLoopStatus::AbSet);

        assert_eq!(state.set_a_point(15.0, None), Err(AbLoopError::AAfterB));
        assert_eq!(state.a_time, Some(5.0));
        assert_eq!(state.b_time, Some(10.0));
    }

    #[test]
    fn snaps_to_nearest_subtitle_start_when_cues_provided() {
        let cues = three_cues();
        let mut state = AbLoopState::new();
        // 6.0 is nearest to cue 2's start (3.0) vs cue 3's start (7.0)?
        // |6-3|=3 > |6-7|=1 → snaps to 7.0.
        state.set_a_point(6.0, Some(&cues)).unwrap();
        assert_eq!(state.a_time, Some(7.0));
    }

    #[test]
    fn uses_exact_time_when_no_cues_provided() {
        let mut state = AbLoopState::new();
        state.set_a_point(5.0, None).unwrap();
        assert_eq!(state.a_time, Some(5.0));

        let mut state = AbLoopState::new();
        state.set_a_point(5.0, Some(&[])).unwrap();
        assert_eq!(state.a_time, Some(5.0));
    }

    // ===================== set_b_point =====================

    #[test]
    fn transitions_from_a_set_to_ab_set() {
        let mut state = AbLoopState::new();
        state.set_a_point(5.0, None).unwrap();
        state.set_b_point(10.0, None).unwrap();
        assert_eq!(state.status, AbLoopStatus::AbSet);
        assert_eq!(state.b_time, Some(10.0));
    }

    #[test]
    fn rejects_b_point_when_a_point_not_set() {
        let mut state = AbLoopState::new();
        assert_eq!(state.set_b_point(10.0, None), Err(AbLoopError::BWithoutA));
        assert_eq!(state.status, AbLoopStatus::Idle);
    }

    #[test]
    fn rejects_b_point_before_a_point() {
        let mut state = AbLoopState::new();
        state.set_a_point(10.0, None).unwrap();
        assert_eq!(state.set_b_point(5.0, None), Err(AbLoopError::BBeforeA));
        assert_eq!(state.b_time, None);
    }

    #[test]
    fn rejects_b_point_equal_to_a_point() {
        let mut state = AbLoopState::new();
        state.set_a_point(10.0, None).unwrap();
        assert_eq!(state.set_b_point(10.0, None), Err(AbLoopError::BBeforeA));
    }

    #[test]
    fn snaps_to_nearest_subtitle_end_when_cues_provided() {
        let cues = three_cues();
        let mut state = AbLoopState::new();
        state.set_a_point(0.0, Some(&cues)).unwrap();
        // 6.0 is nearest cue 2's end (7.0).
        state.set_b_point(6.0, Some(&cues)).unwrap();
        assert_eq!(state.b_time, Some(7.0));
    }

    // ===================== start/stop/clear =====================

    #[test]
    fn start_loop_only_from_ab_set_and_returns_a() {
        let mut state = AbLoopState::new();
        assert_eq!(state.start_loop(), Err(AbLoopError::NotAbSet));

        state.set_a_point(5.0, None).unwrap();
        assert_eq!(state.start_loop(), Err(AbLoopError::NotAbSet));

        state.set_b_point(10.0, None).unwrap();
        assert_eq!(state.start_loop(), Ok(5.0));
        assert_eq!(state.status, AbLoopStatus::Looping);

        // Already looping: no double start.
        assert_eq!(state.start_loop(), Err(AbLoopError::NotAbSet));
    }

    #[test]
    fn stop_loop_demotes_to_ab_set() {
        let mut state = AbLoopState::new();
        state.set_a_point(5.0, None).unwrap();
        state.set_b_point(10.0, None).unwrap();
        state.start_loop().unwrap();

        state.stop_loop().unwrap();
        assert_eq!(state.status, AbLoopStatus::AbSet);
        // The points survive a stop for a re-start.
        assert_eq!(state.start_loop(), Ok(5.0));
    }

    #[test]
    fn stop_loop_rejects_when_not_looping() {
        let mut state = AbLoopState::new();
        assert_eq!(state.stop_loop(), Err(AbLoopError::NotLooping));
    }

    #[test]
    fn clear_loop_returns_to_idle_from_any_state() {
        let mut state = AbLoopState::new();
        state.set_a_point(5.0, None).unwrap();
        state.clear_loop();
        assert_eq!(state.status, AbLoopStatus::Idle);
        assert_eq!(state.a_time, None);

        let mut state = AbLoopState::new();
        state.set_a_point(5.0, None).unwrap();
        state.set_b_point(10.0, None).unwrap();
        state.start_loop().unwrap();
        state.clear_loop();
        assert_eq!(state.status, AbLoopStatus::Idle);

        // Clearing from idle is a no-op.
        let mut state = AbLoopState::new();
        state.clear_loop();
        assert_eq!(state.status, AbLoopStatus::Idle);
    }

    // ===================== loop checks =====================

    fn looping_state() -> AbLoopState {
        let mut state = AbLoopState::new();
        state.set_a_point(10.0, None).unwrap();
        state.set_b_point(20.0, None).unwrap();
        state.start_loop().unwrap();
        state
    }

    #[test]
    fn wraps_back_when_playhead_passes_b() {
        let state = looping_state();
        // B=20 minus the 0.5 end margin → 19.5 triggers.
        assert_eq!(state.tick(19.6), LoopAction::WrapBack { a_time: 10.0 });
        assert_eq!(state.tick(25.0), LoopAction::WrapBack { a_time: 10.0 });
    }

    #[test]
    fn corrects_back_when_playhead_is_before_a() {
        let state = looping_state();
        // A=10 minus the 0.3 start margin → below 9.7 triggers.
        assert_eq!(state.tick(9.5), LoopAction::CorrectBack { a_time: 10.0 });
        assert_eq!(state.tick(0.0), LoopAction::CorrectBack { a_time: 10.0 });
    }

    #[test]
    fn does_nothing_when_playhead_is_inside_the_loop() {
        let state = looping_state();
        assert_eq!(state.tick(10.0), LoopAction::None);
        assert_eq!(state.tick(15.0), LoopAction::None);
        assert_eq!(state.tick(19.4), LoopAction::None); // inside the end margin
        assert_eq!(state.tick(9.8), LoopAction::None); // inside the start margin
    }

    #[test]
    fn non_looping_states_never_jump() {
        let mut state = AbLoopState::new();
        assert_eq!(state.tick(100.0), LoopAction::None);
        state.set_a_point(10.0, None).unwrap();
        assert_eq!(state.tick(100.0), LoopAction::None);
        state.set_b_point(20.0, None).unwrap();
        assert_eq!(state.tick(100.0), LoopAction::None);
    }

    // ===================== ended =====================

    #[test]
    fn ended_demotes_looping_to_ab_set() {
        let mut state = looping_state();
        state.on_ended();
        assert_eq!(state.status, AbLoopStatus::AbSet);
    }

    #[test]
    fn ended_leaves_other_states_alone() {
        let mut state = AbLoopState::new();
        state.set_a_point(5.0, None).unwrap();
        state.on_ended();
        assert_eq!(state.status, AbLoopStatus::ASet);
    }

    // ===================== Drill mode =====================

    #[test]
    fn drill_mode_locks_the_loop_to_the_current_cue_bounds() {
        let cues = three_cues();
        let mut drill = DrillMode::new();
        let bounds = drill.enter(1, &cues).unwrap();
        assert_eq!(bounds, (3.0, 7.0)); // cue 2's bounds
        assert!(drill.active);
        assert_eq!(drill.cue_index, 1);
    }

    #[test]
    fn drill_mode_rejects_out_of_range_cues() {
        let cues = three_cues();
        let mut drill = DrillMode::new();
        assert_eq!(drill.enter(3, &cues), None);
        assert_eq!(drill.enter(-1, &cues), None);
    }

    #[test]
    fn drill_wraps_tally_per_line() {
        let cues = three_cues();
        let mut drill = DrillMode::new();
        drill.enter(1, &cues).unwrap();
        assert_eq!(drill.on_loop_wrap(), 1);
        drill.on_loop_wrap();
        assert_eq!(drill.wraps, 2);
    }

    #[test]
    fn drill_next_moves_the_loop_and_emits_the_departed_line() {
        let cues = three_cues();
        let mut drill = DrillMode::new();
        drill.enter(0, &cues).unwrap();
        drill.on_loop_wrap();
        drill.on_loop_wrap();
        drill.on_loop_wrap();

        let (departure, bounds) = drill.move_next(&cues).unwrap();
        assert_eq!(departure.cue_index, 0);
        assert_eq!(departure.wraps, 3); // the wraps before leaving
        assert_eq!(bounds, (3.0, 7.0)); // cue 2's bounds
        assert_eq!(drill.cue_index, 1);
        assert_eq!(drill.wraps, 0); // fresh tally on the new line
    }

    #[test]
    fn drill_prev_moves_backwards() {
        let cues = three_cues();
        let mut drill = DrillMode::new();
        drill.enter(2, &cues).unwrap();
        let (departure, bounds) = drill.move_prev(&cues).unwrap();
        assert_eq!(departure.cue_index, 2);
        assert_eq!(bounds, (3.0, 7.0));
        assert_eq!(drill.cue_index, 1);
    }

    #[test]
    fn drill_saturates_at_the_ends() {
        let cues = three_cues();
        let mut drill = DrillMode::new();
        drill.enter(0, &cues).unwrap();
        assert_eq!(drill.move_prev(&cues), None); // already first line
        assert_eq!(drill.cue_index, 0);

        let mut drill = DrillMode::new();
        drill.enter(2, &cues).unwrap();
        assert_eq!(drill.move_next(&cues), None); // already last line
    }

    #[test]
    fn drill_leave_emits_the_final_line() {
        let cues = three_cues();
        let mut drill = DrillMode::new();
        drill.enter(1, &cues).unwrap();
        drill.on_loop_wrap();

        let departure = drill.leave().unwrap();
        assert_eq!(departure.cue_index, 1);
        assert_eq!(departure.wraps, 1);
        assert!(!drill.active);

        // Leaving twice emits nothing.
        assert_eq!(drill.leave(), None);
    }

    #[test]
    fn complete_manual_workflow_set_start_stop_start_clear() {
        let cues = three_cues();
        let mut state = AbLoopState::new();
        state.set_a_point(3.0, Some(&cues)).unwrap();
        state.set_b_point(7.0, Some(&cues)).unwrap();
        assert_eq!(state.start_loop(), Ok(3.0));
        state.stop_loop().unwrap();
        assert_eq!(state.start_loop(), Ok(3.0));
        state.clear_loop();
        assert_eq!(state.status, AbLoopStatus::Idle);
    }
}
