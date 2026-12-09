//! The Remote protocol's own error type: everything a malformed packet can
//! fail with. The engine never converts this into [`crate::CoreError`]
//! (the codec is not an engine seam); the UniFFI bridge maps it onto
//! `CoreError::InvalidInput`, mirroring how it treats `AbLoopError`.

/// A Remote packet could not be decoded under protocol v1.
///
/// Encoding is infallible (it clamps and normalizes defensively), so this
/// only ever comes out of the `decode_*` functions.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[non_exhaustive]
pub enum RemoteProtocolError {
    /// Byte 0 was not [`REMOTE_PROTOCOL_VERSION`](super::REMOTE_PROTOCOL_VERSION).
    #[error("unsupported remote protocol version {0:#04x}")]
    UnsupportedVersion(u8),
    /// The packet was not the exact length its layout requires.
    #[error("invalid packet length: expected {expected} bytes, got {actual}")]
    InvalidLength {
        /// The length this packet needed (its header + declared title).
        expected: usize,
        /// What actually arrived.
        actual: usize,
    },
    /// The CMD opcode byte was outside the v1 table (0x01..=0x0A).
    #[error("unknown remote CMD opcode {0:#04x}")]
    UnknownOpcode(u8),
    /// The FEEDBACK kind byte was outside the v1 table (0x01..=0x05).
    #[error("unknown remote FEEDBACK kind {0:#04x}")]
    UnknownFeedbackKind(u8),
    /// A header field held a value the v1 domain forbids (out-of-range
    /// subtitle mode, Step, or rate; a title longer than 48 bytes; a title
    /// that is not valid UTF-8).
    #[error("invalid remote packet value: {0}")]
    InvalidValue(&'static str),
}
