//! The CMD packet (Remote → Phone, Notify): exactly 4 bytes —
//! `version, seq, opcode, arg` — where `arg` is a signed step count whose
//! meaning (and canonicalization) is per-opcode.

use super::error::RemoteProtocolError;

// ---- The v1 opcode table (frozen; matches ADR-0005 byte-for-byte) ----

/// `0x01` — toggle playback. Arg: 0.
pub const OPCODE_TOGGLE_PLAY_PAUSE: u8 = 0x01;
/// `0x02` — jump `arg` cues forward (arg ≤ 0 clamps to a single step).
pub const OPCODE_NEXT_CUE: u8 = 0x02;
/// `0x03` — jump `arg` cues back (arg ≤ 0 clamps to a single step).
pub const OPCODE_PREV_CUE: u8 = 0x03;
/// `0x04` — enter/leave Drill mode. Arg: 0.
pub const OPCODE_TOGGLE_DRILL: u8 = 0x04;
/// `0x05` — flag/unflag the current cue as Needs-work. Arg: 0.
pub const OPCODE_TOGGLE_NEEDS_WORK: u8 = 0x05;
/// `0x06` — step the playback-rate ladder: +1 faster, −1 slower.
pub const OPCODE_CYCLE_SPEED: u8 = 0x06;
/// `0x07` — advance the subtitle mode ring (Off → Native → Target → Dual).
pub const OPCODE_CYCLE_SUBTITLE_MODE: u8 = 0x07;
/// `0x08` — advance the manual A–B loop ring (idle → A → A+B → looping → clear).
pub const OPCODE_ADVANCE_AB_LOOP: u8 = 0x08;
/// `0x09` — manual Pass correction: +1 / −1.
pub const OPCODE_ADJUST_PASS: u8 = 0x09;
/// `0x0A` — ask the phone to re-send a full STATE packet. Arg: 0.
pub const OPCODE_REQUEST_STATE_SYNC: u8 = 0x0A;

// ---- Types ----

/// One user intent from the Remote. The arg-carrying variants hold the
/// **canonical** value: decoding normalizes the wire arg into the domain
/// (see [`RemoteCommand::normalized`]), and encoding re-applies the same
/// normalization, so `decode(encode(command))` is always the identity.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RemoteCommand {
    /// Play ↔ pause.
    TogglePlayPause,
    /// Jump `steps` cues forward (`1..=127` after canonicalization).
    NextCue { steps: i8 },
    /// Jump `steps` cues back (`1..=127` after canonicalization).
    PrevCue { steps: i8 },
    /// Enter/leave Drill mode.
    ToggleDrill,
    /// Flag/unflag the current cue as Needs-work.
    ToggleNeedsWork,
    /// One step on the rate ladder: `+1` faster, `−1` slower.
    CycleSpeed { direction: i8 },
    /// Advance the subtitle mode ring.
    CycleSubtitleMode,
    /// Advance the A–B loop ring (place A, place B, clear).
    AdvanceAbLoop,
    /// Manual Pass correction: `+1` / `−1`.
    AdjustPass { delta: i8 },
    /// Re-send the full STATE packet (sent on connect/reconnect).
    RequestStateSync,
}

/// One CMD packet: the wrapping sequence number plus the command.
///
/// `seq` increments per transmitted command (wrapping 0..=255) so the phone
/// can drop duplicated BLE deliveries; see [`super::SeqDeduplicator`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RemoteCommandPacket {
    /// The Remote's wrapping sequence number (dedup key; never validated).
    pub seq: u8,
    /// The user intent (canonical after [`decode_command`](super::decode_command)).
    pub command: RemoteCommand,
}

impl RemoteCommand {
    /// The v1 wire opcode of this command (0x01..=0x0A).
    pub fn opcode(&self) -> u8 {
        match self {
            RemoteCommand::TogglePlayPause => OPCODE_TOGGLE_PLAY_PAUSE,
            RemoteCommand::NextCue { .. } => OPCODE_NEXT_CUE,
            RemoteCommand::PrevCue { .. } => OPCODE_PREV_CUE,
            RemoteCommand::ToggleDrill => OPCODE_TOGGLE_DRILL,
            RemoteCommand::ToggleNeedsWork => OPCODE_TOGGLE_NEEDS_WORK,
            RemoteCommand::CycleSpeed { .. } => OPCODE_CYCLE_SPEED,
            RemoteCommand::CycleSubtitleMode => OPCODE_CYCLE_SUBTITLE_MODE,
            RemoteCommand::AdvanceAbLoop => OPCODE_ADVANCE_AB_LOOP,
            RemoteCommand::AdjustPass { .. } => OPCODE_ADJUST_PASS,
            RemoteCommand::RequestStateSync => OPCODE_REQUEST_STATE_SYNC,
        }
    }

    /// The canonical arg byte this command writes. Argless commands always
    /// emit 0; step counts clamp to ≥ 1; ladder directions collapse to ±1
    /// (0 counts as +1) — exactly what the decoder will read back.
    pub fn canonical_arg(&self) -> i8 {
        match self {
            RemoteCommand::TogglePlayPause
            | RemoteCommand::ToggleDrill
            | RemoteCommand::ToggleNeedsWork
            | RemoteCommand::CycleSubtitleMode
            | RemoteCommand::AdvanceAbLoop
            | RemoteCommand::RequestStateSync => 0,
            RemoteCommand::NextCue { steps } => clamp_steps(*steps),
            RemoteCommand::PrevCue { steps } => clamp_steps(*steps),
            RemoteCommand::CycleSpeed { direction } => sign_of(*direction),
            RemoteCommand::AdjustPass { delta } => sign_of(*delta),
        }
    }

    /// The canonical form: the value [`decode_command`](super::decode_command)
    /// produces and [`encode_command`](super::encode_command) emits. Idempotent.
    pub fn normalized(&self) -> RemoteCommand {
        match *self {
            RemoteCommand::NextCue { steps } => RemoteCommand::NextCue { steps: clamp_steps(steps) },
            RemoteCommand::PrevCue { steps } => RemoteCommand::PrevCue { steps: clamp_steps(steps) },
            RemoteCommand::CycleSpeed { direction } => RemoteCommand::CycleSpeed { direction: sign_of(direction) },
            RemoteCommand::AdjustPass { delta } => RemoteCommand::AdjustPass { delta: sign_of(delta) },
            other => other,
        }
    }

    /// Decode an opcode/arg pair into the canonical command. Unknown
    /// opcodes are rejected; arg normalization follows the ADR table.
    pub fn from_wire(opcode: u8, arg: i8) -> Result<RemoteCommand, RemoteProtocolError> {
        match opcode {
            OPCODE_TOGGLE_PLAY_PAUSE => Ok(RemoteCommand::TogglePlayPause),
            OPCODE_NEXT_CUE => Ok(RemoteCommand::NextCue { steps: clamp_steps(arg) }),
            OPCODE_PREV_CUE => Ok(RemoteCommand::PrevCue { steps: clamp_steps(arg) }),
            OPCODE_TOGGLE_DRILL => Ok(RemoteCommand::ToggleDrill),
            OPCODE_TOGGLE_NEEDS_WORK => Ok(RemoteCommand::ToggleNeedsWork),
            OPCODE_CYCLE_SPEED => Ok(RemoteCommand::CycleSpeed { direction: sign_of(arg) }),
            OPCODE_CYCLE_SUBTITLE_MODE => Ok(RemoteCommand::CycleSubtitleMode),
            OPCODE_ADVANCE_AB_LOOP => Ok(RemoteCommand::AdvanceAbLoop),
            OPCODE_ADJUST_PASS => Ok(RemoteCommand::AdjustPass { delta: sign_of(arg) }),
            OPCODE_REQUEST_STATE_SYNC => Ok(RemoteCommand::RequestStateSync),
            other => Err(RemoteProtocolError::UnknownOpcode(other)),
        }
    }
}

/// Cue steps are a positive count: `arg ≤ 0` means the default single step.
fn clamp_steps(arg: i8) -> i8 {
    if arg <= 0 { 1 } else { arg }
}

/// Ladder directions only carry a sign: 0 counts as +1 per the ADR table.
fn sign_of(arg: i8) -> i8 {
    if arg < 0 { -1 } else { 1 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opcode_table_matches_the_adr() {
        assert_eq!(RemoteCommand::TogglePlayPause.opcode(), 0x01);
        assert_eq!(RemoteCommand::NextCue { steps: 1 }.opcode(), 0x02);
        assert_eq!(RemoteCommand::PrevCue { steps: 1 }.opcode(), 0x03);
        assert_eq!(RemoteCommand::ToggleDrill.opcode(), 0x04);
        assert_eq!(RemoteCommand::ToggleNeedsWork.opcode(), 0x05);
        assert_eq!(RemoteCommand::CycleSpeed { direction: 1 }.opcode(), 0x06);
        assert_eq!(RemoteCommand::CycleSubtitleMode.opcode(), 0x07);
        assert_eq!(RemoteCommand::AdvanceAbLoop.opcode(), 0x08);
        assert_eq!(RemoteCommand::AdjustPass { delta: 1 }.opcode(), 0x09);
        assert_eq!(RemoteCommand::RequestStateSync.opcode(), 0x0A);
    }

    #[test]
    fn normalized_is_idempotent() {
        let samples = [
            RemoteCommand::NextCue { steps: 0 },
            RemoteCommand::PrevCue { steps: -9 },
            RemoteCommand::CycleSpeed { direction: 0 },
            RemoteCommand::AdjustPass { delta: 42 },
            RemoteCommand::TogglePlayPause,
        ];
        for cmd in samples {
            let once = cmd.normalized();
            assert_eq!(once.normalized(), once, "{:?}", once);
        }
    }

    #[test]
    fn from_wire_rejects_opcodes_outside_the_table() {
        for opcode in [0x00, 0x0B, 0x7F, 0xFF] {
            assert!(matches!(
                RemoteCommand::from_wire(opcode, 0),
                Err(RemoteProtocolError::UnknownOpcode(op)) if op == opcode
            ));
        }
    }

    #[test]
    fn every_opcode_round_trips_through_from_wire() {
        let samples = [
            RemoteCommand::TogglePlayPause,
            RemoteCommand::NextCue { steps: 5 },
            RemoteCommand::PrevCue { steps: 2 },
            RemoteCommand::ToggleDrill,
            RemoteCommand::ToggleNeedsWork,
            RemoteCommand::CycleSpeed { direction: -1 },
            RemoteCommand::CycleSubtitleMode,
            RemoteCommand::AdvanceAbLoop,
            RemoteCommand::AdjustPass { delta: 1 },
            RemoteCommand::RequestStateSync,
        ];
        for cmd in samples {
            let canonical = cmd.normalized();
            let back = RemoteCommand::from_wire(canonical.opcode(), canonical.canonical_arg()).unwrap();
            assert_eq!(back, canonical);
        }
    }
}
