//! The FEEDBACK packet (Phone → Remote, WriteWithoutResponse / Write):
//! exactly 4 bytes — `version, kind, cue_index_lo, cue_index_hi` — the
//! reverse channel that makes the Remote usable from a pocket. Best-effort
//! by design: the phone sends it as it happens and never retries.

use super::error::RemoteProtocolError;
use super::REMOTE_CUE_INDEX_NONE;

// ---- The v1 kind table (frozen; matches ADR-0005 byte-for-byte) ----

/// `0x01` — the playhead crossed into a new cue line (the pocket "tick").
pub const FEEDBACK_KIND_LINE_CROSS: u8 = 0x01;
/// `0x02` — the current cue is flagged Needs-work (the pocket "double buzz").
pub const FEEDBACK_KIND_NEEDS_WORK_CUE: u8 = 0x02;
/// `0x03` — Drill mode completed one loop wrap on the locked line.
pub const FEEDBACK_KIND_DRILL_WRAP: u8 = 0x03;
/// `0x04` — a whole-clip Pass was earned (the pocket "celebration").
pub const FEEDBACK_KIND_PASS_INCREMENTED: u8 = 0x04;
/// `0x05` — a CMD packet was applied (confirms delivery, closes the loop).
pub const FEEDBACK_KIND_COMMAND_ACK: u8 = 0x05;

/// What happened on the phone, for the Remote to buzz about.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RemoteFeedbackKind {
    /// The playhead crossed into a new cue line.
    LineCross,
    /// The now-current cue is flagged Needs-work.
    NeedsWorkCue,
    /// Drill mode completed one loop wrap on the locked line.
    DrillWrap,
    /// A whole-clip Pass was earned.
    PassIncremented,
    /// A CMD packet was applied.
    CommandAck,
}

impl RemoteFeedbackKind {
    /// The v1 wire kind byte (0x01..=0x05).
    pub fn wire_value(&self) -> u8 {
        match self {
            RemoteFeedbackKind::LineCross => FEEDBACK_KIND_LINE_CROSS,
            RemoteFeedbackKind::NeedsWorkCue => FEEDBACK_KIND_NEEDS_WORK_CUE,
            RemoteFeedbackKind::DrillWrap => FEEDBACK_KIND_DRILL_WRAP,
            RemoteFeedbackKind::PassIncremented => FEEDBACK_KIND_PASS_INCREMENTED,
            RemoteFeedbackKind::CommandAck => FEEDBACK_KIND_COMMAND_ACK,
        }
    }

    /// Decode a kind byte; values outside the table are rejected.
    pub fn from_wire(value: u8) -> Result<RemoteFeedbackKind, RemoteProtocolError> {
        match value {
            FEEDBACK_KIND_LINE_CROSS => Ok(RemoteFeedbackKind::LineCross),
            FEEDBACK_KIND_NEEDS_WORK_CUE => Ok(RemoteFeedbackKind::NeedsWorkCue),
            FEEDBACK_KIND_DRILL_WRAP => Ok(RemoteFeedbackKind::DrillWrap),
            FEEDBACK_KIND_PASS_INCREMENTED => Ok(RemoteFeedbackKind::PassIncremented),
            FEEDBACK_KIND_COMMAND_ACK => Ok(RemoteFeedbackKind::CommandAck),
            other => Err(RemoteProtocolError::UnknownFeedbackKind(other)),
        }
    }
}

/// One FEEDBACK packet. `cue_index` is the cue the event is about, when it
/// is about a cue at all (`0xFFFF` on the wire means "none").
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RemoteFeedback {
    /// What happened.
    pub kind: RemoteFeedbackKind,
    /// The cue the event concerns, if any.
    pub cue_index: Option<u16>,
}

/// The wire value for a cue index: `None` becomes the `0xFFFF` sentinel; a
/// real index equal to the sentinel saturates to `0xFFFE` (a >65k-cue file
/// shows a one-off position rather than "no cue" on the pocket display).
pub fn cue_index_to_wire(cue_index: Option<u16>) -> u16 {
    match cue_index {
        Some(idx) => idx.min(REMOTE_CUE_INDEX_NONE - 1),
        None => REMOTE_CUE_INDEX_NONE,
    }
}

/// Read a wire cue index: the `0xFFFF` sentinel decodes to `None`.
pub fn cue_index_from_wire(raw: u16) -> Option<u16> {
    if raw == REMOTE_CUE_INDEX_NONE { None } else { Some(raw) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kind_table_matches_the_adr() {
        assert_eq!(RemoteFeedbackKind::LineCross.wire_value(), 0x01);
        assert_eq!(RemoteFeedbackKind::NeedsWorkCue.wire_value(), 0x02);
        assert_eq!(RemoteFeedbackKind::DrillWrap.wire_value(), 0x03);
        assert_eq!(RemoteFeedbackKind::PassIncremented.wire_value(), 0x04);
        assert_eq!(RemoteFeedbackKind::CommandAck.wire_value(), 0x05);
    }

    #[test]
    fn from_wire_rejects_kinds_outside_the_table() {
        for value in [0x00, 0x06, 0x80, 0xFF] {
            assert!(matches!(
                RemoteFeedbackKind::from_wire(value),
                Err(RemoteProtocolError::UnknownFeedbackKind(v)) if v == value
            ));
        }
    }

    #[test]
    fn cue_index_sentinel_round_trips() {
        assert_eq!(cue_index_to_wire(None), 0xFFFF);
        assert_eq!(cue_index_from_wire(0xFFFF), None);
        assert_eq!(cue_index_to_wire(Some(0)), 0x0000);
        assert_eq!(cue_index_from_wire(0x0000), Some(0));
        assert_eq!(cue_index_to_wire(Some(0xFFFE)), 0xFFFE);
        // A real index equal to the sentinel saturates below it, never
        // round-tripping as "no cue".
        assert_eq!(cue_index_to_wire(Some(0xFFFF)), 0xFFFE);
        assert_eq!(cue_index_from_wire(0xFFFE), Some(0xFFFE));
    }
}
