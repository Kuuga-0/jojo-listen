//! The STATE packet (Phone → Remote, Write / WriteWithoutResponse): a
//! fixed 16-byte Night-Glass status header followed by `0..=48` bytes of
//! UTF-8 clip title. Everything the Remote's 240×135 display shows, in one
//! packet, so the pocket screen always mirrors the phone.

use super::error::RemoteProtocolError;
use crate::study::SubtitleMode;

// ---- The v1 flag bits (byte 1; high bits are reserved and ignored) ----

/// bit 0 (`0x01`) — playback is running.
pub const STATE_FLAG_IS_PLAYING: u8 = 0x01;
/// bit 1 (`0x02`) — Drill mode is locked onto a line.
pub const STATE_FLAG_DRILL_MODE: u8 = 0x02;
/// bit 2 (`0x04`) — the current cue is flagged Needs-work.
pub const STATE_FLAG_CURRENT_CUE_NEEDS_WORK: u8 = 0x04;
/// bit 3 (`0x08`) — audio-only ghost mode (no subtitle bar).
pub const STATE_FLAG_AUDIO_ONLY: u8 = 0x08;
/// bit 4 (`0x10`) — an A–B loop is actively looping.
pub const STATE_FLAG_AB_LOOP_ACTIVE: u8 = 0x10;

/// The full Remote status: one screen frame of the phone's study state.
///
/// Field domains are the wire domains: `step` is `0` (no Clip loaded) or
/// `1..=5`; `rate_x100` is the rate in hundredths (75 = 0.75×) clamped to
/// 50..=200; `cue_index` is `None` while no cue is current.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteState {
    /// Playback is running.
    pub is_playing: bool,
    /// Drill mode is locked onto a line.
    pub drill_mode: bool,
    /// The current cue is flagged Needs-work.
    pub current_cue_needs_work: bool,
    /// Audio-only ghost mode.
    pub audio_only: bool,
    /// An A–B loop is actively looping.
    pub ab_loop_active: bool,
    /// `0` = no Clip loaded, else the current 100LS Step (1..=5).
    pub step: u8,
    /// Which subtitle track the phone is showing.
    pub subtitle_mode: SubtitleMode,
    /// Whole-clip Passes earned (the 100LS counter).
    pub pass_count: u16,
    /// The Pass goal (the "100").
    pub pass_target: u16,
    /// The cue covering the playhead, if any.
    pub cue_index: Option<u16>,
    /// Total cues in the loaded Clip's Target track.
    pub cue_total: u16,
    /// Drills completed on the current (or last) line.
    pub drill_count: u16,
    /// Playback rate × 100 (100 = 1.00×), domain 50..=200.
    pub rate_x100: u8,
    /// The clip title, UTF-8; encode truncates it to fit (see
    /// [`encode_state`](super::encode_state)).
    pub title: String,
}

impl Default for RemoteState {
    /// The idle screen: no Clip loaded, 1.00×, everything off/zeroed.
    fn default() -> Self {
        RemoteState {
            is_playing: false,
            drill_mode: false,
            current_cue_needs_work: false,
            audio_only: false,
            ab_loop_active: false,
            step: 0,
            subtitle_mode: SubtitleMode::Off,
            pass_count: 0,
            pass_target: 0,
            cue_index: None,
            cue_total: 0,
            drill_count: 0,
            rate_x100: 100,
            title: String::new(),
        }
    }
}

impl RemoteState {
    /// Byte 1: the five v1 flag bits (high bits dropped — they are
    /// reserved for forward-compatible additions and always read as 0).
    pub fn flags(&self) -> u8 {
        let mut flags = 0u8;
        if self.is_playing {
            flags |= STATE_FLAG_IS_PLAYING;
        }
        if self.drill_mode {
            flags |= STATE_FLAG_DRILL_MODE;
        }
        if self.current_cue_needs_work {
            flags |= STATE_FLAG_CURRENT_CUE_NEEDS_WORK;
        }
        if self.audio_only {
            flags |= STATE_FLAG_AUDIO_ONLY;
        }
        if self.ab_loop_active {
            flags |= STATE_FLAG_AB_LOOP_ACTIVE;
        }
        flags
    }

    /// Read the five flag fields back out of byte 1; unknown high bits are
    /// ignored (a future revision may add flags without breaking v1
    /// decoders — the version byte still guards incompatible changes).
    pub fn from_flags(flags: u8) -> (bool, bool, bool, bool, bool) {
        (
            flags & STATE_FLAG_IS_PLAYING != 0,
            flags & STATE_FLAG_DRILL_MODE != 0,
            flags & STATE_FLAG_CURRENT_CUE_NEEDS_WORK != 0,
            flags & STATE_FLAG_AUDIO_ONLY != 0,
            flags & STATE_FLAG_AB_LOOP_ACTIVE != 0,
        )
    }
}

/// The wire value for byte 3 (0 = Off, 1 = Native, 2 = Target, 3 = Dual).
pub fn subtitle_mode_to_u8(mode: SubtitleMode) -> u8 {
    match mode {
        SubtitleMode::Off => 0,
        SubtitleMode::Native => 1,
        SubtitleMode::Target => 2,
        SubtitleMode::Dual => 3,
    }
}

/// Read byte 3 back; values outside 0..=3 are a corrupt packet.
pub fn subtitle_mode_from_u8(value: u8) -> Result<SubtitleMode, RemoteProtocolError> {
    match value {
        0 => Ok(SubtitleMode::Off),
        1 => Ok(SubtitleMode::Native),
        2 => Ok(SubtitleMode::Target),
        3 => Ok(SubtitleMode::Dual),
        _ => Err(RemoteProtocolError::InvalidValue("subtitle_mode (must be 0..=3)")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flags_round_trip() {
        let state = RemoteState {
            is_playing: true,
            current_cue_needs_work: true,
            ab_loop_active: true,
            ..RemoteState::default()
        };
        assert_eq!(state.flags(), 0x01 | 0x04 | 0x10);
        assert_eq!(
            RemoteState::from_flags(0x01 | 0x04 | 0x10),
            (true, false, true, false, true)
        );
        assert_eq!(RemoteState::from_flags(0x02 | 0x08), (false, true, false, true, false));
        assert_eq!(RemoteState::from_flags(0), (false, false, false, false, false));
    }

    #[test]
    fn unknown_flag_bits_are_ignored() {
        // bits 5..7 are reserved: set high bits must not flip any field
        // nor be treated as an error.
        assert_eq!(
            RemoteState::from_flags(0xE0),
            (false, false, false, false, false)
        );
    }

    #[test]
    fn subtitle_mode_wire_values_match_the_adr() {
        assert_eq!(subtitle_mode_to_u8(SubtitleMode::Off), 0);
        assert_eq!(subtitle_mode_to_u8(SubtitleMode::Native), 1);
        assert_eq!(subtitle_mode_to_u8(SubtitleMode::Target), 2);
        assert_eq!(subtitle_mode_to_u8(SubtitleMode::Dual), 3);
        for value in 0..=3u8 {
            assert_eq!(
                subtitle_mode_to_u8(subtitle_mode_from_u8(value).unwrap()),
                value
            );
        }
        for value in [4, 7, 0xFF] {
            assert!(matches!(
                subtitle_mode_from_u8(value),
                Err(RemoteProtocolError::InvalidValue(_))
            ));
        }
    }

    #[test]
    fn default_is_the_idle_screen() {
        let state = RemoteState::default();
        assert_eq!(state.flags(), 0);
        assert_eq!(state.step, 0);
        assert_eq!(state.subtitle_mode, SubtitleMode::Off);
        assert_eq!(state.cue_index, None);
        assert_eq!(state.rate_x100, 100);
        assert_eq!(state.title, "");
    }
}
