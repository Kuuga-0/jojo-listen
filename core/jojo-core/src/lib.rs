//! # jojo-core
//!
//! The shared, pure-Rust domain core of **JoJo Listen** (ADR-0004): everything
//! the app does that is *not* UI, owned once and reused by every native shell
//! (macOS AppKit/SwiftUI, iOS SwiftUI, Android Jetpack Compose) through the
//! UniFFI bridge in `jojo-uniffi`. Zero Tauri, zero platform code.
//!
//! Module map (each mirrors the desktop logic it ports):
//!
//! - [`db`] — SQLite persistence: embedded migrations 001–004 (schema identical
//!   to the Tauri app), materialized read-model CRUD, and the relational
//!   merge-metadata layer ([`db::clip_state`]).
//! - [`sync`] — the ADR-0003 engine: field-level [`sync::merge`], content-hash
//!   [`sync::mirror`], the two-phase session ([`sync::sync_round`]), and mDNS +
//!   LAN TCP [`sync::discovery`] with a one-shot [`sync::discovery::sync_now`].
//! - [`llm`] — the OpenAI-compatible HTTP client (reqwest + rustls), sentence /
//!   word analysis, the `llm_cache` SQLite cache, and the ADR-0002 hybrid
//!   Native-subtitle translation. The API key is always a per-call parameter —
//!   the shell sources it from the OS Keychain/Keystore; this crate never
//!   persists it.
//! - [`subtitle`] — SRT / ASS-SSA / WebVTT parsing into [`subtitle::SubtitleCue`],
//!   cue lookup helpers, and the Latin + CJK word segmenter.
//! - [`study`] — the pure 100LS domain rules: Step & Subtitle-mode advisories
//!   ([`study::step`]), the ADR-0001 Pass-tracker ([`study::pass`]), the A–B
//!   loop + Drill-mode state machines ([`study::ab_loop`]), and playback-rate
//!   helpers ([`study::rate`]).
//! - [`engine`] — [`engine::JoJoEngine`], the thread-safe facade every shell
//!   drives; also the surface `jojo-uniffi` exports.

//! - [`remote`] — the ADR-0005 JoJo Remote BLE GATT protocol v1: the frozen
//!   UUID table and the canonical CMD / STATE / FEEDBACK byte codecs
//!   (strict decode, defensive encode) the M5Stack DinMeter firmware and
//!   every phone shell assert byte equality against.
pub mod db;
pub mod engine;
pub mod error;
pub mod llm;
pub mod remote;
pub mod study;
pub mod subtitle;
pub mod sync;

pub use error::{CoreError, Result};
