//! The v1 wire codec. Six pure functions over bytes; little-endian
//! throughout.
//!
//! **Decode validates strictly** — an unknown version, opcode/kind,
//! out-of-domain field, or wrong length is an
//! [`RemoteProtocolError`](super::RemoteProtocolError), never a silent
//! default. **Encode normalizes defensively** — command args are
//! canonicalized (cue steps clamp to ≥ 1, ladder directions collapse to
//! ±1), the rate clamps into 50..=200, the Step clamps into 0..=5, the
//! title truncates to UTF-8 character boundaries within the byte budget,
//! and a cue index equal to the `0xFFFF` sentinel saturates below it — so
//! encoding can never fail and can never emit a packet the canonical
//! decoder would reject or alter. `decode(encode(x))` is the identity for
//! every canonical value, and every packet the encoder emits round-trips.

use super::command::{RemoteCommand, RemoteCommandPacket};
use super::error::RemoteProtocolError;
use super::feedback::{cue_index_from_wire, cue_index_to_wire, RemoteFeedback};
use super::state::{subtitle_mode_from_u8, subtitle_mode_to_u8, RemoteState};
use super::{
    RemoteFeedbackKind, REMOTE_FEEDBACK_PACKET_LEN, REMOTE_CMD_PACKET_LEN,
    REMOTE_PROTOCOL_VERSION, REMOTE_RATE_X100_MAX, REMOTE_RATE_X100_MIN, REMOTE_STATE_HEADER_LEN,
    REMOTE_STATE_TITLE_MAX_BYTES,
};

// =====================================================================
// CMD (Remote → Phone, Notify)
// =====================================================================

/// Encode one CMD packet: `[version, seq, opcode, arg]`. The command is
/// canonicalized first, so the arg byte always reads back unchanged.
pub fn encode_command(packet: RemoteCommandPacket) -> [u8; REMOTE_CMD_PACKET_LEN] {
    let command = packet.command.normalized();
    [
        REMOTE_PROTOCOL_VERSION,
        packet.seq,
        command.opcode(),
        command.canonical_arg() as u8,
    ]
}

/// Decode one CMD packet. Rejects wrong lengths, unknown versions, and
/// unknown opcodes; normalizes the arg per the ADR table (argless
/// commands ignore their arg byte).
pub fn decode_command(bytes: &[u8]) -> Result<RemoteCommandPacket, RemoteProtocolError> {
    if bytes.len() != REMOTE_CMD_PACKET_LEN {
        return Err(RemoteProtocolError::InvalidLength {
            expected: REMOTE_CMD_PACKET_LEN,
            actual: bytes.len(),
        });
    }
    if bytes[0] != REMOTE_PROTOCOL_VERSION {
        return Err(RemoteProtocolError::UnsupportedVersion(bytes[0]));
    }
    Ok(RemoteCommandPacket {
        seq: bytes[1],
        command: RemoteCommand::from_wire(bytes[2], bytes[3] as i8)?,
    })
}

// =====================================================================
// FEEDBACK (Phone → Remote, WriteWithoutResponse / Write)
// =====================================================================

/// Encode one FEEDBACK packet: `[version, kind, cue_index_lo, cue_index_hi]`
/// (little-endian; `None` becomes the `0xFFFF` sentinel).
pub fn encode_feedback(feedback: RemoteFeedback) -> [u8; REMOTE_FEEDBACK_PACKET_LEN] {
    let cue_index = cue_index_to_wire(feedback.cue_index).to_le_bytes();
    [
        REMOTE_PROTOCOL_VERSION,
        feedback.kind.wire_value(),
        cue_index[0],
        cue_index[1],
    ]
}

/// Decode one FEEDBACK packet. Rejects wrong lengths, unknown versions,
/// and unknown kinds; `0xFFFF` decodes to `cue_index: None`.
pub fn decode_feedback(bytes: &[u8]) -> Result<RemoteFeedback, RemoteProtocolError> {
    if bytes.len() != REMOTE_FEEDBACK_PACKET_LEN {
        return Err(RemoteProtocolError::InvalidLength {
            expected: REMOTE_FEEDBACK_PACKET_LEN,
            actual: bytes.len(),
        });
    }
    if bytes[0] != REMOTE_PROTOCOL_VERSION {
        return Err(RemoteProtocolError::UnsupportedVersion(bytes[0]));
    }
    Ok(RemoteFeedback {
        kind: RemoteFeedbackKind::from_wire(bytes[1])?,
        cue_index: cue_index_from_wire(u16::from_le_bytes([bytes[2], bytes[3]])),
    })
}

// =====================================================================
// STATE (Phone → Remote, Write / WriteWithoutResponse)
// =====================================================================

/// Encode one STATE packet: the 16-byte header plus `title_len` title
/// bytes — `16 + title_len` bytes in total.
///
/// `max_payload_bytes` is the **total packet budget** (header + title):
/// pass the GATT write budget, i.e. `ATT_MTU − 3`. The title truncates to
/// UTF-8 character boundaries within what remains after the header (so a
/// 20-byte MTU cleanly yields `title_len ≤ 4`, or `0` when even the first
/// character does not fit); budgets below 16 still emit the fixed header
/// with an empty title, and the title never exceeds 48 bytes. The Step
/// clamps into 0..=5 and the rate into 50..=200, so the output always
/// re-decodes.
pub fn encode_state(state: &RemoteState, max_payload_bytes: u16) -> Vec<u8> {
    let budget = title_budget(max_payload_bytes);
    let title = truncate_utf8(&state.title, budget);
    let title_bytes = title.as_bytes();
    let cue_index = cue_index_to_wire(state.cue_index).to_le_bytes();

    let mut out = Vec::with_capacity(REMOTE_STATE_HEADER_LEN + title_bytes.len());
    out.push(REMOTE_PROTOCOL_VERSION); // byte 0
    out.push(state.flags()); // byte 1
    out.push(state.step.min(5)); // byte 2 (clamped: 0 = no clip, else 1..=5)
    out.push(subtitle_mode_to_u8(state.subtitle_mode)); // byte 3
    out.extend_from_slice(&state.pass_count.to_le_bytes()); // bytes 4..5
    out.extend_from_slice(&state.pass_target.to_le_bytes()); // bytes 6..7
    out.extend_from_slice(&cue_index); // bytes 8..9 (0xFFFF = none)
    out.extend_from_slice(&state.cue_total.to_le_bytes()); // bytes 10..11
    out.extend_from_slice(&state.drill_count.to_le_bytes()); // bytes 12..13
    out.push(state.rate_x100.clamp(REMOTE_RATE_X100_MIN, REMOTE_RATE_X100_MAX)); // byte 14
    out.push(title_bytes.len() as u8); // byte 15
    out.extend_from_slice(title_bytes); // bytes 16..16+len
    out
}

/// Decode one STATE packet. Rejects short/long packets, unknown versions,
/// a `title_len` over 48 or shorter than the payload actually carries,
/// out-of-domain Step/subtitle-mode/rate values, and non-UTF-8 titles.
/// Unknown flag bits are ignored (reserved for forward compatibility).
pub fn decode_state(bytes: &[u8]) -> Result<RemoteState, RemoteProtocolError> {
    if bytes.len() < REMOTE_STATE_HEADER_LEN {
        return Err(RemoteProtocolError::InvalidLength {
            expected: REMOTE_STATE_HEADER_LEN,
            actual: bytes.len(),
        });
    }
    if bytes[0] != REMOTE_PROTOCOL_VERSION {
        return Err(RemoteProtocolError::UnsupportedVersion(bytes[0]));
    }
    let title_len = bytes[15] as usize;
    if title_len > REMOTE_STATE_TITLE_MAX_BYTES {
        return Err(RemoteProtocolError::InvalidValue("title_len (must be 0..=48)"));
    }
    let expected = REMOTE_STATE_HEADER_LEN + title_len;
    if bytes.len() != expected {
        return Err(RemoteProtocolError::InvalidLength { expected, actual: bytes.len() });
    }
    let title = std::str::from_utf8(&bytes[REMOTE_STATE_HEADER_LEN..expected])
        .map_err(|_| RemoteProtocolError::InvalidValue("title (must be valid UTF-8)"))?
        .to_string();

    let step = bytes[2];
    if step > 5 {
        return Err(RemoteProtocolError::InvalidValue("step (must be 0..=5)"));
    }
    let rate_x100 = bytes[14];
    if !(REMOTE_RATE_X100_MIN..=REMOTE_RATE_X100_MAX).contains(&rate_x100) {
        return Err(RemoteProtocolError::InvalidValue("rate_x100 (must be 50..=200)"));
    }

    let (is_playing, drill_mode, current_cue_needs_work, audio_only, ab_loop_active) =
        RemoteState::from_flags(bytes[1]);
    Ok(RemoteState {
        is_playing,
        drill_mode,
        current_cue_needs_work,
        audio_only,
        ab_loop_active,
        step,
        subtitle_mode: subtitle_mode_from_u8(bytes[3])?,
        pass_count: u16::from_le_bytes([bytes[4], bytes[5]]),
        pass_target: u16::from_le_bytes([bytes[6], bytes[7]]),
        cue_index: cue_index_from_wire(u16::from_le_bytes([bytes[8], bytes[9]])),
        cue_total: u16::from_le_bytes([bytes[10], bytes[11]]),
        drill_count: u16::from_le_bytes([bytes[12], bytes[13]]),
        rate_x100,
        title,
    })
}

/// The title's byte budget: what remains of `max_payload_bytes` after the
/// fixed 16-byte header, clamped into `0..=48`.
fn title_budget(max_payload_bytes: u16) -> usize {
    (max_payload_bytes.saturating_sub(REMOTE_STATE_HEADER_LEN as u16))
        .min(REMOTE_STATE_TITLE_MAX_BYTES as u16) as usize
}

/// The largest prefix of `title` that is at most `max_bytes` long **and**
/// ends on a UTF-8 character boundary (never splits a character).
fn truncate_utf8(title: &str, max_bytes: usize) -> &str {
    let mut end = max_bytes.min(title.len());
    while end > 0 && !title.is_char_boundary(end) {
        end -= 1;
    }
    &title[..end]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::remote::command::RemoteCommand;
    use crate::remote::feedback::RemoteFeedbackKind;
    use crate::study::SubtitleMode;

    /// Parse a "01 15 03 …" hex string into bytes (golden-vector helper).
    fn h(s: &str) -> Vec<u8> {
        s.split_whitespace()
            .map(|tok| u8::from_str_radix(tok, 16).expect("valid hex byte"))
            .collect()
    }

    // ---- Golden CMD vectors (ADR-0005; every implementation matches) ----

    const GOLDEN_CMD: &[(RemoteCommandPacket, &str)] = &[
        (
            RemoteCommandPacket { seq: 0x00, command: RemoteCommand::TogglePlayPause },
            "01 00 01 00",
        ),
        (
            RemoteCommandPacket { seq: 0x07, command: RemoteCommand::NextCue { steps: 1 } },
            "01 07 02 01",
        ),
        (
            RemoteCommandPacket { seq: 0x2A, command: RemoteCommand::PrevCue { steps: 3 } },
            "01 2A 03 03",
        ),
        (
            RemoteCommandPacket { seq: 0xFF, command: RemoteCommand::ToggleDrill },
            "01 FF 04 00",
        ),
        (
            RemoteCommandPacket { seq: 0x80, command: RemoteCommand::ToggleNeedsWork },
            "01 80 05 00",
        ),
        (
            RemoteCommandPacket { seq: 0x0C, command: RemoteCommand::CycleSpeed { direction: 1 } },
            "01 0C 06 01",
        ),
        (
            RemoteCommandPacket { seq: 0x0D, command: RemoteCommand::CycleSpeed { direction: -1 } },
            "01 0D 06 FF",
        ),
        (
            RemoteCommandPacket { seq: 0x10, command: RemoteCommand::CycleSubtitleMode },
            "01 10 07 00",
        ),
        (
            RemoteCommandPacket { seq: 0x11, command: RemoteCommand::AdvanceAbLoop },
            "01 11 08 00",
        ),
        (
            RemoteCommandPacket { seq: 0x05, command: RemoteCommand::AdjustPass { delta: 1 } },
            "01 05 09 01",
        ),
        (
            RemoteCommandPacket { seq: 0x63, command: RemoteCommand::RequestStateSync },
            "01 63 0A 00",
        ),
    ];

    #[test]
    fn golden_cmd_vectors_match_byte_for_byte() {
        for (packet, hex) in GOLDEN_CMD {
            assert_eq!(&encode_command(*packet).to_vec(), &h(hex), "encode {hex}");
            assert_eq!(&decode_command(&h(hex)).unwrap(), packet, "decode {hex}");
        }
    }

    #[test]
    fn cmd_arg_normalization_matches_the_adr() {
        // arg 0 / negative → a single step (the "default 1" rule).
        assert_eq!(
            decode_command(&h("01 00 02 00")).unwrap().command,
            RemoteCommand::NextCue { steps: 1 }
        );
        assert_eq!(
            decode_command(&h("01 00 02 FB")).unwrap().command, // arg = −5
            RemoteCommand::NextCue { steps: 1 }
        );
        assert_eq!(
            decode_command(&h("01 00 03 80")).unwrap().command, // arg = −128
            RemoteCommand::PrevCue { steps: 1 }
        );
        // CycleSpeed: 0 counts as +1, only the sign survives.
        assert_eq!(
            decode_command(&h("01 01 06 00")).unwrap().command,
            RemoteCommand::CycleSpeed { direction: 1 }
        );
        assert_eq!(
            decode_command(&h("01 01 06 FC")).unwrap().command, // arg = −4
            RemoteCommand::CycleSpeed { direction: -1 }
        );
        // AdjustPass: same sign rule.
        assert_eq!(
            decode_command(&h("01 01 09 FC")).unwrap().command,
            RemoteCommand::AdjustPass { delta: -1 }
        );
        // Argless commands ignore their arg byte.
        assert_eq!(
            decode_command(&h("01 00 01 7F")).unwrap().command,
            RemoteCommand::TogglePlayPause
        );
    }

    #[test]
    fn encode_canonicalizes_so_every_packet_re_decodes_identically() {
        let raw = [
            RemoteCommandPacket { seq: 0, command: RemoteCommand::NextCue { steps: 0 } },
            RemoteCommandPacket { seq: 1, command: RemoteCommand::PrevCue { steps: -9 } },
            RemoteCommandPacket { seq: 2, command: RemoteCommand::CycleSpeed { direction: 0 } },
            RemoteCommandPacket { seq: 3, command: RemoteCommand::AdjustPass { delta: 42 } },
        ];
        for packet in raw {
            let encoded = encode_command(packet);
            let decoded = decode_command(&encoded).unwrap();
            let re_encoded = encode_command(decoded);
            assert_eq!(encoded, re_encoded, "canonical emission must be stable");
        }
    }

    #[test]
    fn cmd_args_sweep_every_byte_value() {
        // Exhaustive: every arg byte for the two step opcodes and the two
        // sign opcodes canonicalizes exactly per the ADR rules.
        for raw in 0..=255u8 {
            let arg = raw as i8;
            let steps = if arg <= 0 { 1 } else { arg };
            let sign = if arg < 0 { -1 } else { 1 };
            assert_eq!(
                decode_command(&[0x01, 0x9C, 0x02, raw]).unwrap().command,
                RemoteCommand::NextCue { steps }
            );
            assert_eq!(
                decode_command(&[0x01, 0x9C, 0x03, raw]).unwrap().command,
                RemoteCommand::PrevCue { steps }
            );
            assert_eq!(
                decode_command(&[0x01, 0x9C, 0x06, raw]).unwrap().command,
                RemoteCommand::CycleSpeed { direction: sign }
            );
            assert_eq!(
                decode_command(&[0x01, 0x9C, 0x09, raw]).unwrap().command,
                RemoteCommand::AdjustPass { delta: sign }
            );
        }
    }

    #[test]
    fn cmd_round_trips_for_every_opcode_and_seq_edge() {
        for (packet, _) in GOLDEN_CMD {
            for seq in [0x00, 0x01, 0x7F, 0xFE, 0xFF] {
                let packet = RemoteCommandPacket { seq, command: packet.command };
                let decoded = decode_command(&encode_command(packet)).unwrap();
                assert_eq!(decoded, packet);
            }
        }
    }

    #[test]
    fn cmd_rejects_invalid_versions_lengths_and_opcodes() {
        assert!(matches!(
            decode_command(&h("02 00 01 00")),
            Err(RemoteProtocolError::UnsupportedVersion(0x02))
        ));
        assert!(matches!(
            decode_command(&h("01 00 0B 00")),
            Err(RemoteProtocolError::UnknownOpcode(0x0B))
        ));
        assert!(matches!(
            decode_command(&h("01 00 01")),
            Err(RemoteProtocolError::InvalidLength { expected: 4, actual: 3 })
        ));
        assert!(matches!(
            decode_command(&h("01 00 01 00 00")),
            Err(RemoteProtocolError::InvalidLength { expected: 4, actual: 5 })
        ));
        assert!(decode_command(&[]).is_err());
    }

    // ---- Golden FEEDBACK vectors ----

    const GOLDEN_FEEDBACK: &[(RemoteFeedback, &str)] = &[
        (
            RemoteFeedback { kind: RemoteFeedbackKind::LineCross, cue_index: Some(1234) },
            "01 01 D2 04",
        ),
        (
            RemoteFeedback { kind: RemoteFeedbackKind::NeedsWorkCue, cue_index: Some(7) },
            "01 02 07 00",
        ),
        (
            RemoteFeedback { kind: RemoteFeedbackKind::DrillWrap, cue_index: None },
            "01 03 FF FF",
        ),
        (
            RemoteFeedback { kind: RemoteFeedbackKind::PassIncremented, cue_index: None },
            "01 04 FF FF",
        ),
        (
            RemoteFeedback { kind: RemoteFeedbackKind::CommandAck, cue_index: Some(42) },
            "01 05 2A 00",
        ),
    ];

    #[test]
    fn golden_feedback_vectors_match_byte_for_byte() {
        for (feedback, hex) in GOLDEN_FEEDBACK {
            assert_eq!(&encode_feedback(*feedback).to_vec(), &h(hex), "encode {hex}");
            assert_eq!(&decode_feedback(&h(hex)).unwrap(), feedback, "decode {hex}");
        }
    }

    #[test]
    fn feedback_rejects_invalid_versions_lengths_and_kinds() {
        assert!(matches!(
            decode_feedback(&h("02 01 D2 04")),
            Err(RemoteProtocolError::UnsupportedVersion(0x02))
        ));
        assert!(matches!(
            decode_feedback(&h("01 06 00 00")),
            Err(RemoteProtocolError::UnknownFeedbackKind(0x06))
        ));
        assert!(matches!(
            decode_feedback(&h("01 01 D2")),
            Err(RemoteProtocolError::InvalidLength { expected: 4, actual: 3 })
        ));
        assert!(matches!(
            decode_feedback(&h("01 01 D2 04 00")),
            Err(RemoteProtocolError::InvalidLength { expected: 4, actual: 5 })
        ));
    }

    // ---- Golden STATE vectors ----

    fn sample_state_a() -> RemoteState {
        RemoteState {
            is_playing: true,
            drill_mode: false,
            current_cue_needs_work: true,
            audio_only: false,
            ab_loop_active: true,
            step: 3,
            subtitle_mode: SubtitleMode::Target,
            pass_count: 12,
            pass_target: 100,
            cue_index: Some(45),
            cue_total: 613,
            drill_count: 3,
            rate_x100: 75, // 0.75×
            title: "Friends S01E01".to_string(),
        }
    }

    #[test]
    fn golden_state_vector_full_packet() {
        // 16-byte header + 14-byte ASCII title = 30 bytes; no MTU limit.
        let hex = "01 15 03 02 0C 00 64 00 2D 00 65 02 03 00 4B 0E \
                   46 72 69 65 6E 64 73 20 53 30 31 45 30 31";
        let bytes = h(hex);
        assert_eq!(bytes.len(), 30);
        let encoded = encode_state(&sample_state_a(), u16::MAX);
        assert_eq!(encoded, bytes);
        assert_eq!(decode_state(&bytes).unwrap(), sample_state_a());
    }

    #[test]
    fn golden_state_vector_idle_screen() {
        // Default state = no clip loaded; rate stays at the 1.00× default.
        let hex = "01 00 00 00 00 00 00 00 FF FF 00 00 00 00 64 00";
        let bytes = h(hex);
        assert_eq!(bytes.len(), 16);
        assert_eq!(encode_state(&RemoteState::default(), u16::MAX), bytes);
        assert_eq!(decode_state(&bytes).unwrap(), RemoteState::default());
    }

    #[test]
    fn golden_state_vector_mtu20_cjk_title() {
        // ATT_MTU 23 → 20 value bytes → 16 header + 4 title budget; the
        // 18-byte CJK title truncates to one character ("日", 3 bytes).
        let state = RemoteState {
            is_playing: true,
            step: 5,
            pass_count: 99,
            pass_target: 100,
            cue_index: Some(8),
            cue_total: 9,
            drill_count: 2,
            rate_x100: 100,
            title: "日本語の字幕".to_string(), // 6 chars × 3 bytes
            ..RemoteState::default()
        };
        let hex = "01 01 05 00 63 00 64 00 08 00 09 00 02 00 64 03 E6 97 A5";
        let bytes = h(hex);
        assert_eq!(bytes.len(), 19); // ≤ 20-byte MTU budget
        assert_eq!(encode_state(&state, 20), bytes);
        let decoded = decode_state(&bytes).unwrap();
        assert_eq!(decoded.title, "日");
        assert!(decoded.is_playing);
        assert_eq!(decoded.step, 5);
        assert_eq!(decoded.pass_count, 99);
    }

    #[test]
    fn state_mtu20_fits_a_single_emoji_exactly() {
        // "🎉" is 4 UTF-8 bytes — an MTU-20 budget keeps exactly one.
        let state = RemoteState {
            title: "🎉🚀".to_string(), // 8 bytes
            ..RemoteState::default()
        };
        let bytes = encode_state(&state, 20);
        assert_eq!(bytes.len(), 20);
        assert_eq!(bytes[15], 4);
        assert_eq!(&bytes[16..], &[0xF0, 0x9F, 0x8E, 0x89]);
        assert_eq!(decode_state(&bytes).unwrap().title, "🎉");
    }

    #[test]
    fn state_title_truncation_respects_char_boundaries() {
        // A 4-byte budget cuts a 3-byte CJK char mid-character → keeps
        // exactly one character, never a broken byte sequence.
        let state = RemoteState {
            title: "あいう".to_string(), // 9 bytes
            ..RemoteState::default()
        };
        let bytes = encode_state(&state, 20);
        assert_eq!(bytes[15], 3);
        assert_eq!(decode_state(&bytes).unwrap().title, "あ");

        // A 3-byte budget cannot fit a 4-byte emoji at all → 0 bytes, and
        // the "or 0" case of the MTU-20 rule.
        let emoji = RemoteState {
            title: "🎉x".to_string(),
            ..RemoteState::default()
        };
        let bytes = encode_state(&emoji, 19); // header 16 + budget 3
        assert_eq!(bytes.len(), 16);
        assert_eq!(bytes[15], 0);
        assert_eq!(decode_state(&bytes).unwrap().title, "");
    }

    #[test]
    fn state_title_caps_at_48_bytes() {
        // 60 ASCII chars → exactly 48; 20 CJK chars (60 bytes) → 16 chars
        // (48 bytes) — both cut on character boundaries.
        let ascii = RemoteState {
            title: "x".repeat(60),
            ..RemoteState::default()
        };
        let bytes = encode_state(&ascii, u16::MAX);
        assert_eq!(bytes.len(), 16 + 48);
        assert_eq!(bytes[15], 48);
        assert_eq!(decode_state(&bytes).unwrap().title, "x".repeat(48));

        let cjk = RemoteState {
            title: "あ".repeat(20), // 60 bytes
            ..RemoteState::default()
        };
        let bytes = encode_state(&cjk, u16::MAX);
        assert_eq!(bytes.len(), 16 + 48);
        assert_eq!(decode_state(&bytes).unwrap().title, "あ".repeat(16));
    }

    #[test]
    fn state_budget_below_the_header_keeps_the_empty_title() {
        let state = RemoteState {
            title: "Still Playing".to_string(),
            ..RemoteState::default()
        };
        let bytes = encode_state(&state, 16);
        assert_eq!(bytes.len(), 16);
        assert_eq!(bytes[15], 0);
        let bytes = encode_state(&state, 0);
        assert_eq!(bytes.len(), 16);
        assert_eq!(bytes[15], 0);
    }

    #[test]
    fn state_encode_clamps_step_and_rate_defensively() {
        let state = RemoteState {
            step: 9,
            rate_x100: 250,
            ..RemoteState::default()
        };
        let bytes = encode_state(&state, u16::MAX);
        assert_eq!(decode_state(&bytes).unwrap().step, 5);
        assert_eq!(decode_state(&bytes).unwrap().rate_x100, 200);

        let state = RemoteState {
            rate_x100: 10,
            ..state
        };
        let bytes = encode_state(&state, u16::MAX);
        assert_eq!(decode_state(&bytes).unwrap().rate_x100, 50);
    }

    #[test]
    fn state_cue_index_sentinel_saturates_on_encode() {
        // A pathological >65k-cue clip: the index equal to the sentinel
        // saturates below it instead of decoding as "no cue".
        let state = RemoteState {
            cue_index: Some(0xFFFF),
            ..RemoteState::default()
        };
        let bytes = encode_state(&state, u16::MAX);
        assert_eq!(&bytes[8..10], &[0xFE, 0xFF]);
        assert_eq!(decode_state(&bytes).unwrap().cue_index, Some(0xFFFE));
    }

    #[test]
    fn state_rejects_malformed_packets() {
        // Short header.
        assert!(matches!(
            decode_state(&h("01 15 03")),
            Err(RemoteProtocolError::InvalidLength { expected: 16, actual: 3 })
        ));
        // Unknown version.
        assert!(matches!(
            decode_state(&h("02 00 00 00 00 00 00 00 FF FF 00 00 00 00 64 00")),
            Err(RemoteProtocolError::UnsupportedVersion(0x02))
        ));
        // Title truncated below its declared length …
        assert!(matches!(
            decode_state(&h("01 00 00 00 00 00 00 00 FF FF 00 00 00 00 64 05 41 42")),
            Err(RemoteProtocolError::InvalidLength { expected: 21, actual: 18 })
        ));
        // … and extra bytes trailing the declared length.
        assert!(matches!(
            decode_state(&h("01 00 00 00 00 00 00 00 FF FF 00 00 00 00 64 00 00")),
            Err(RemoteProtocolError::InvalidLength { expected: 16, actual: 17 })
        ));
        // title_len beyond the 48-byte cap.
        assert!(matches!(
            decode_state(&h("01 00 00 00 00 00 00 00 FF FF 00 00 00 00 64 31")),
            Err(RemoteProtocolError::InvalidValue("title_len (must be 0..=48)"))
        ));
        // Out-of-domain subtitle mode / step / rate.
        assert!(matches!(
            decode_state(&h("01 00 00 04 00 00 00 00 FF FF 00 00 00 00 64 00")),
            Err(RemoteProtocolError::InvalidValue("subtitle_mode (must be 0..=3)"))
        ));
        assert!(matches!(
            decode_state(&h("01 00 06 00 00 00 00 00 FF FF 00 00 00 00 64 00")),
            Err(RemoteProtocolError::InvalidValue("step (must be 0..=5)"))
        ));
        assert!(matches!(
            decode_state(&h("01 00 00 00 00 00 00 00 FF FF 00 00 00 00 31 00")),
            Err(RemoteProtocolError::InvalidValue("rate_x100 (must be 50..=200)"))
        ));
        // Invalid UTF-8 title bytes.
        let mut bytes = h("01 00 00 00 00 00 00 00 FF FF 00 00 00 00 64 02");
        bytes.extend_from_slice(&[0xF0, 0x9F]); // a broken 4-byte sequence
        assert!(matches!(
            decode_state(&bytes),
            Err(RemoteProtocolError::InvalidValue("title (must be valid UTF-8)"))
        ));
    }

    #[test]
    fn state_ignores_reserved_flag_bits() {
        // bits 5..7 set: decoded flags stay readable, no error.
        let bytes = h("01 E0 01 01 05 00 64 00 2D 00 65 02 03 00 64 00");
        let decoded = decode_state(&bytes).unwrap();
        assert_eq!(decoded.step, 1);
        assert_eq!(
            (decoded.is_playing, decoded.drill_mode, decoded.current_cue_needs_work, decoded.audio_only, decoded.ab_loop_active),
            (false, false, false, false, false)
        );
    }

    #[test]
    fn state_round_trips_every_field() {
        let states = [
            sample_state_a(),
            RemoteState {
                is_playing: false,
                drill_mode: true,
                current_cue_needs_work: true,
                audio_only: true,
                ab_loop_active: false,
                step: 4,
                subtitle_mode: SubtitleMode::Dual,
                pass_count: 0,
                pass_target: 100,
                cue_index: None,
                cue_total: 1024,
                drill_count: 65535,
                rate_x100: 200,
                title: String::new(),
            },
        ];
        for state in states {
            assert_eq!(decode_state(&encode_state(&state, u16::MAX)).unwrap(), state);
        }
    }
}
