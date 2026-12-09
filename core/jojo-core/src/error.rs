//! The single error type surfaced by the engine facade and the UniFFI bridge.
//!
//! Low-level modules keep their natural result types (`rusqlite::Result` in
//! [`crate::db`], plain `String` messages on the sync seam); [`CoreError`] is
//! the unified, shell-friendly enum everything converts into at the
//! [`crate::engine`] boundary. Its variants carry only strings so the UniFFI
//! bindings can expose them 1:1 on every platform.

/// Everything the engine facade can fail with, as plain messages.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[non_exhaustive]
pub enum CoreError {
    /// SQLite persistence failure (schema, constraint, busy, I/O).
    #[error("database error: {0}")]
    Database(String),
    /// Filesystem failure (clip import, Mirror writes, subtitle reads).
    #[error("io error: {0}")]
    Io(String),
    /// LLM request/parse failure (network, API, malformed output).
    #[error("llm error: {0}")]
    Llm(String),
    /// LAN sync failure (mDNS, socket, protocol, merge persistence).
    #[error("sync error: {0}")]
    Sync(String),
    /// The API key (or another required runtime input) is missing/invalid.
    #[error("{0}")]
    InvalidInput(String),
    /// A requested record does not exist (bad clip id, unknown subtitle).
    #[error("not found: {0}")]
    NotFound(String),
}

impl From<rusqlite::Error> for CoreError {
    fn from(e: rusqlite::Error) -> Self {
        CoreError::Database(e.to_string())
    }
}

impl From<std::io::Error> for CoreError {
    fn from(e: std::io::Error) -> Self {
        CoreError::Io(e.to_string())
    }
}

impl From<serde_json::Error> for CoreError {
    fn from(e: serde_json::Error) -> Self {
        CoreError::Llm(e.to_string())
    }
}

/// Convenient alias used throughout the engine facade.
pub type Result<T> = std::result::Result<T, CoreError>;
