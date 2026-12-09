//! The ADR-0003 sync engine: field-level Merge, the content-hash Mirror, the
//! two-phase LAN session, and mDNS + TCP peer discovery.
//!
//! All of it is pure Rust and socket I/O — no platform code, so the desktop
//! and every mobile Companion run the exact same engine ([`discovery`]
//! advertises over mDNS and accepts/browses peers on any of them).

pub mod discovery;
pub mod merge;
pub mod mirror;
pub mod sync;

pub use merge::{AbLoopContent, ClipState, Counter, DeviceId, LatestWins, Stamp, UnionSet};
pub use mirror::{clip_path, content_hash, mirror_file};
pub use sync::{sync_round, ClipManifest, ClipSnapshot, Role, SubtitleBundle, SyncMsg, SyncOutcome, SyncRoundOutcome, TcpTransport, Transport};
pub use discovery::{discover_peers, sync_now, PeerInfo, SyncListenerHandle, SERVICE_TYPE};
