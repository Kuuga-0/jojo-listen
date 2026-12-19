//! The **JoJo Remote** BLE GATT protocol v1 (ADR-0005): the canonical wire
//! codec for hardware Remotes — the M5Stack DinMeter first — defined once
//! here and shared by every side of the link. The DinMeter firmware (ESP32
//! C++) and the phone shells (iOS CoreBluetooth / Android BLE, through
//! `jojo-uniffi`) generate their bytes against this crate's vectors, so the
//! three implementations stay byte-for-byte identical.
//!
//! The link is one custom GATT service plus the standard Battery Service:
//!
//! - **CMD** (Remote → Phone, Notify) — 4-byte packets: play/pause, cue
//!   stepping, Drill, Needs-work, speed/subtitle cycling, A–B loop, Pass,
//!   state sync requests. Sequence-numbered for deduplication
//!   ([`SeqDeduplicator`]).
//! - **STATE** (Phone → Remote, Write / WriteWithoutResponse) — a fixed
//!   16-byte Night-Glass status header plus an MTU-sized UTF-8 clip title,
//!   so the pocket screen always mirrors the phone.
//! - **FEEDBACK** (Phone → Remote, WriteWithoutResponse / Write) — the
//!   reverse channel: line-cross ticks, Needs-work buzzes, Drill wraps,
//!   Pass celebrations, and command acks.
//!
//! Every packet self-describes its protocol version (byte 0 = `0x01`), the
//! integers are little-endian throughout, and the codec is pure functions
//! over bytes: **decode validates strictly** (rejecting unknown versions,
//! opcodes, and malformed lengths), **encode normalizes defensively** (so
//! it can never emit a packet the canonical decoder would reject or alter).
//! See [`codec`] for the exact rules.

pub mod codec;
pub mod command;
pub mod dedup;
pub mod error;
pub mod feedback;
pub mod state;

pub use codec::{decode_command, decode_feedback, decode_state, encode_command, encode_feedback, encode_state};
pub use command::{
    RemoteCommand, RemoteCommandPacket, OPCODE_ADJUST_PASS, OPCODE_ADVANCE_AB_LOOP,
    OPCODE_CYCLE_SPEED, OPCODE_CYCLE_SUBTITLE_MODE, OPCODE_NEXT_CUE, OPCODE_PREV_CUE,
    OPCODE_REQUEST_STATE_SYNC, OPCODE_TOGGLE_DRILL, OPCODE_TOGGLE_NEEDS_WORK,
    OPCODE_TOGGLE_PLAY_PAUSE,
};
pub use dedup::SeqDeduplicator;
pub use error::RemoteProtocolError;
pub use feedback::{
    RemoteFeedback, RemoteFeedbackKind, FEEDBACK_KIND_COMMAND_ACK, FEEDBACK_KIND_DRILL_WRAP,
    FEEDBACK_KIND_LINE_CROSS, FEEDBACK_KIND_NEEDS_WORK_CUE, FEEDBACK_KIND_PASS_INCREMENTED,
};
pub use state::{
    RemoteState, STATE_FLAG_AB_LOOP_ACTIVE, STATE_FLAG_AUDIO_ONLY,
    STATE_FLAG_CURRENT_CUE_NEEDS_WORK, STATE_FLAG_DRILL_MODE, STATE_FLAG_IS_PLAYING,
};

// =====================================================================
// GATT identity (ADR-0005 — frozen; all three implementations match this)
// =====================================================================

/// The wire protocol version every v1 packet carries in byte 0.
pub const REMOTE_PROTOCOL_VERSION: u8 = 0x01;

/// The GAP device name the Remote advertises (`6a6f6a6f…` spells
/// `jojo-…-listen` in ASCII: `6a6f6a6f` = "jojo", `4c53` = "LS",
/// `6c697374656e` = "listen").
pub const REMOTE_DEVICE_NAME: &str = "JoJo Remote";

/// The primary JoJo Remote service (CMD + STATE + FEEDBACK characteristics).
pub const REMOTE_SERVICE_UUID: &str = "6a6f6a6f-0001-4c53-9100-6c697374656e";

/// CMD characteristic (Remote → Phone, Notify): 4-byte command packets.
pub const REMOTE_CMD_CHAR_UUID: &str = "6a6f6a6f-0002-4c53-9100-6c697374656e";

/// STATE characteristic (Phone → Remote, Write / WriteWithoutResponse):
/// 16-byte header + 0..=48 UTF-8 title bytes.
pub const REMOTE_STATE_CHAR_UUID: &str = "6a6f6a6f-0003-4c53-9100-6c697374656e";

/// FEEDBACK characteristic (Phone → Remote, WriteWithoutResponse / Write):
/// 4-byte feedback packets.
pub const REMOTE_FEEDBACK_CHAR_UUID: &str = "6a6f6a6f-0004-4c53-9100-6c697374656e";

/// The standard BLE Battery Service (0x180F).
pub const BATTERY_SERVICE_UUID: &str = "0000180f-0000-1000-8000-00805f9b34fb";

/// The standard Battery Level characteristic (0x2A19, u8 0..=100).
pub const BATTERY_LEVEL_CHAR_UUID: &str = "00002a19-0000-1000-8000-00805f9b34fb";

// =====================================================================
// Packet geometry
// =====================================================================

/// A CMD packet is exactly 4 bytes: `version, seq, opcode, arg`.
pub const REMOTE_CMD_PACKET_LEN: usize = 4;

/// A FEEDBACK packet is exactly 4 bytes: `version, kind, cue_index_lo, cue_index_hi`.
pub const REMOTE_FEEDBACK_PACKET_LEN: usize = 4;

/// The fixed STATE header size, before the clip title bytes.
pub const REMOTE_STATE_HEADER_LEN: usize = 16;

/// The largest clip title the STATE packet may carry (UTF-8 bytes).
pub const REMOTE_STATE_TITLE_MAX_BYTES: usize = 48;

/// The largest STATE packet: header + full title.
pub const REMOTE_STATE_MAX_PACKET_LEN: usize = REMOTE_STATE_HEADER_LEN + REMOTE_STATE_TITLE_MAX_BYTES;

/// `cue_index` sentinel meaning "no cue" in FEEDBACK and STATE packets.
pub const REMOTE_CUE_INDEX_NONE: u16 = 0xFFFF;

/// The lowest accepted `rate_x100` (0.50×).
pub const REMOTE_RATE_X100_MIN: u8 = 50;

/// The highest accepted `rate_x100` (2.00×).
pub const REMOTE_RATE_X100_MAX: u8 = 200;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gatt_identity_is_the_adr_table() {
        assert_eq!(REMOTE_PROTOCOL_VERSION, 0x01);
        assert_eq!(REMOTE_DEVICE_NAME, "JoJo Remote");
        assert_eq!(REMOTE_SERVICE_UUID, "6a6f6a6f-0001-4c53-9100-6c697374656e");
        assert_eq!(REMOTE_CMD_CHAR_UUID, "6a6f6a6f-0002-4c53-9100-6c697374656e");
        assert_eq!(REMOTE_STATE_CHAR_UUID, "6a6f6a6f-0003-4c53-9100-6c697374656e");
        assert_eq!(REMOTE_FEEDBACK_CHAR_UUID, "6a6f6a6f-0004-4c53-9100-6c697374656e");
        assert_eq!(BATTERY_SERVICE_UUID, "0000180f-0000-1000-8000-00805f9b34fb");
        assert_eq!(BATTERY_LEVEL_CHAR_UUID, "00002a19-0000-1000-8000-00805f9b34fb");
    }

    #[test]
    fn packet_geometry_is_fixed() {
        assert_eq!(REMOTE_CMD_PACKET_LEN, 4);
        assert_eq!(REMOTE_FEEDBACK_PACKET_LEN, 4);
        assert_eq!(REMOTE_STATE_HEADER_LEN, 16);
        assert_eq!(REMOTE_STATE_TITLE_MAX_BYTES, 48);
        assert_eq!(REMOTE_STATE_MAX_PACKET_LEN, 64);
        assert_eq!(REMOTE_CUE_INDEX_NONE, 0xFFFF);
        assert_eq!((REMOTE_RATE_X100_MIN, REMOTE_RATE_X100_MAX), (50, 200));
    }
}
