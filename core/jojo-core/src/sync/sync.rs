//! The app-level sync channel (ADR-0003).
//!
//! A Clip's state travels between desktop and Companion as a **self-describing,
//! field-by-field wire payload** — never the opaque SQLite file — so the
//! receiver can field-level [`merge`](crate::merge) it (counters add, single
//! values take the later write, sets union with tombstones). This module owns
//! that wire encoding **and the session loop** ([`sync_round`]) that drives one
//! exchange; the discovery + socket adapters that carry the bytes (mDNS + LAN
//! TCP) and the file Mirror are I/O layered behind the [`Transport`] seam.

use crate::db::clip_state::{
    clip_file, clips_with_hash, load_clip_state, merge_remote_clip_state, save_clip_state,
    set_content_hash, video_id_for_hash,
};
use crate::db::{get_subtitles_by_video, insert_subtitle, insert_video};
use crate::sync::merge::{ClipState, DeviceId};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::path::Path;

/// Encode a [`ClipState`] to its sync wire form (field-by-field JSON).
pub fn to_wire(state: &ClipState) -> String {
    serde_json::to_string(state).expect("ClipState always serializes")
}

/// Decode a [`ClipState`] from its sync wire form.
pub fn from_wire(wire: &str) -> Result<ClipState, String> {
    serde_json::from_str(wire).map_err(|e| e.to_string())
}

/// One Clip's state tagged with the cross-device content hash that identifies
/// it, so the peer can pair it with its own copy of the same Clip.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ClipSnapshot {
    pub clip_hash: String,
    pub state: ClipState,
}

/// One subtitle track, carried whole inside a [`ClipBundle`] so a Mirrored Clip
/// arrives usable (100LS needs the Native/Target tracks, not just the video).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SubtitleBundle {
    pub format: String,
    pub language: Option<String>,
    pub content_raw: String,
    pub role: Option<String>,
    pub is_generated: bool,
}

/// The metadata for a whole Clip the peer is missing — the **Mirror** manifest
/// (ADR-0003). It names the Clip, carries its subtitle tracks and state, and
/// gives the size of the video that streams separately right after. The video
/// **bytes do not ride in this message**: keeping the control plane small is what
/// lets the file stream chunk-by-chunk, so a large Clip never sits whole in
/// memory or balloons the wire.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ClipManifest {
    pub clip_hash: String,
    pub file_name: String,
    pub file_size: u64,
    pub subtitles: Vec<SubtitleBundle>,
    pub state: ClipState,
}

/// A control message on the sync channel: first the field-level state of every
/// Clip, then a manifest of Clips the peer lacks. The video files stream as raw
/// bytes (not JSON) right after the [`SyncMsg::Clips`] manifest, in its order.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum SyncMsg {
    /// Every Clip this device holds that is eligible to sync (state only).
    States(Vec<ClipSnapshot>),
    /// Manifest of the whole Clips the peer lacks; each one's video streams
    /// immediately after this message, in manifest order.
    Clips(Vec<ClipManifest>),
}

/// Which side of a sync session this device is — it matters only for the Mirror
/// phase. Bulk file transfer is half-duplex (one side streams while the other
/// receives), so the two take turns: the initiator pushes first, the responder
/// receives first. Both streaming at once would fill the connection's buffers
/// into a deadlock.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    /// Dialed the peer (the mDNS browser side).
    Initiator,
    /// Accepted the connection (the listener side).
    Responder,
}

/// What one [`sync_round`] reconciled.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SyncOutcome {
    /// How many shared Clips were field-level merged from the peer.
    pub clips_merged: usize,
    /// How many whole Clips were Mirrored in from the peer (newly materialized).
    pub clips_mirrored: usize,
    /// How many whole Clips were Mirrored out to the peer (it lacked them).
    pub clips_mirrored_out: usize,
}

/// A full one-shot sync report for the engine/shell surface: one or more
/// [`sync_round`]s against the peers discovered on the LAN, aggregated.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SyncRoundOutcome {
    /// Distinct peers that resolved over mDNS during the round.
    pub peers_found: usize,
    /// How many shared Clips were field-level merged from peers.
    pub clips_merged: usize,
    /// How many whole Clips were Mirrored in from peers (newly materialized).
    pub clips_mirrored_in: usize,
    /// How many whole Clips were Mirrored out to peers (they lacked them).
    pub clips_mirrored_out: usize,
    /// Non-fatal per-peer errors (unreachable address, failed round).
    pub errors: Vec<String>,
    /// One-line human status, e.g. "no peers found" or "synced with 1 peer".
    pub status: String,
}

/// Bytes copied per chunk when streaming a video — bounded so a large file
/// never sits whole in memory.
const STREAM_CHUNK: usize = 64 * 1024;

/// The byte channel a sync session runs over. The session loop is written
/// entirely against this seam, so it is driven by an in-memory pair under test
/// and by a real LAN socket (mDNS-discovered) in production — the loop never
/// knows which. Control messages go through [`send`](Transport::send) /
/// [`recv`](Transport::recv); a Clip's video bytes stream through
/// [`stream_out`](Transport::stream_out) / [`stream_in`](Transport::stream_in),
/// never buffered whole.
pub trait Transport {
    /// Hand one control message to the peer.
    fn send(&mut self, msg: &SyncMsg) -> Result<(), String>;
    /// Block for the next control message from the peer.
    fn recv(&mut self) -> Result<SyncMsg, String>;
    /// Stream exactly `len` bytes from `src` to the peer, in bounded chunks.
    fn stream_out(&mut self, src: &mut dyn Read, len: u64) -> Result<(), String>;
    /// Receive exactly `len` bytes from the peer into `dst`, in bounded chunks.
    fn stream_in(&mut self, dst: &mut dyn Write, len: u64) -> Result<(), String>;
}

/// Copy exactly `len` bytes `reader` → `writer` in [`STREAM_CHUNK`] pieces. The
/// shared core of every [`Transport`]'s streaming, so a file moves disk-to-wire
/// (or wire-to-disk) without a full-size buffer.
fn copy_exact(reader: &mut dyn Read, writer: &mut dyn Write, len: u64) -> Result<(), String> {
    let mut remaining = len;
    let mut buf = [0u8; STREAM_CHUNK];
    while remaining > 0 {
        let want = remaining.min(STREAM_CHUNK as u64) as usize;
        let read = reader.read(&mut buf[..want]).map_err(|e| e.to_string())?;
        if read == 0 {
            return Err("sync stream ended early".into());
        }
        writer.write_all(&buf[..read]).map_err(|e| e.to_string())?;
        remaining -= read as u64;
    }
    Ok(())
}

/// A [`Transport`] over a TCP stream — the LAN socket a sync session actually
/// runs on once mDNS has introduced two devices. Each message is framed as a
/// 4-byte big-endian length followed by its JSON bytes, so reads recover exact
/// message boundaries from the stream.
pub struct TcpTransport {
    stream: TcpStream,
}

impl TcpTransport {
    pub fn new(stream: TcpStream) -> Self {
        TcpTransport { stream }
    }
}

impl Transport for TcpTransport {
    fn send(&mut self, msg: &SyncMsg) -> Result<(), String> {
        let bytes = serde_json::to_vec(msg).map_err(|e| e.to_string())?;
        let len = u32::try_from(bytes.len()).map_err(|_| "sync message too large".to_string())?;
        self.stream
            .write_all(&len.to_be_bytes())
            .map_err(|e| e.to_string())?;
        self.stream.write_all(&bytes).map_err(|e| e.to_string())?;
        self.stream.flush().map_err(|e| e.to_string())
    }

    fn recv(&mut self) -> Result<SyncMsg, String> {
        let mut len_buf = [0u8; 4];
        self.stream
            .read_exact(&mut len_buf)
            .map_err(|e| e.to_string())?;
        let len = u32::from_be_bytes(len_buf) as usize;
        let mut buf = vec![0u8; len];
        self.stream.read_exact(&mut buf).map_err(|e| e.to_string())?;
        serde_json::from_slice(&buf).map_err(|e| e.to_string())
    }

    fn stream_out(&mut self, src: &mut dyn Read, len: u64) -> Result<(), String> {
        copy_exact(src, &mut self.stream, len)?;
        self.stream.flush().map_err(|e| e.to_string())
    }

    fn stream_in(&mut self, dst: &mut dyn Write, len: u64) -> Result<(), String> {
        copy_exact(&mut self.stream, dst, len)
    }
}

/// Snapshot every Clip eligible to sync (those carrying a content hash).
fn local_snapshots(conn: &Connection, this_device: &DeviceId) -> Result<Vec<ClipSnapshot>, String> {
    let mut out = Vec::new();
    for (clip_hash, video_id) in clips_with_hash(conn).map_err(|e| e.to_string())? {
        if let Some(state) =
            load_clip_state(conn, video_id, this_device).map_err(|e| e.to_string())?
        {
            out.push(ClipSnapshot { clip_hash, state });
        }
    }
    Ok(out)
}

/// Run one sync round against `transport`. Phase 1 exchanges every hashed Clip's
/// field-level state and merges the ones both devices share. Phase 2 — the
/// **Mirror** — sends the peer the whole of every Clip its state shows it lacks
/// (a manifest, then the video streamed file-to-wire) and materializes the whole
/// Clips it sends back. The merge is a CRDT join, so a round converges both
/// devices regardless of who initiates; `role` only orders the half-duplex
/// Mirror so the two don't stream at once.
pub fn sync_round(
    conn: &Connection,
    this_device: &DeviceId,
    library_dir: &Path,
    role: Role,
    transport: &mut dyn Transport,
) -> Result<SyncOutcome, String> {
    // Phase 1 — exchange the field-level state of every Clip and merge the ones
    // we share with the peer (paired by content hash). The messages are small, so
    // both sides may send then receive without filling the connection's buffers.
    let mine = local_snapshots(conn, this_device)?;
    transport.send(&SyncMsg::States(mine.clone()))?;
    let incoming = expect_states(transport.recv()?)?;

    let mut clips_merged = 0;
    for snapshot in &incoming {
        if let Some(video_id) =
            video_id_for_hash(conn, &snapshot.clip_hash).map_err(|e| e.to_string())?
        {
            merge_remote_clip_state(conn, video_id, &snapshot.state, this_device)
                .map_err(|e| e.to_string())?;
            clips_merged += 1;
        }
    }

    // Phase 2 — Mirror. Whole-file transfer is half-duplex, so the two devices
    // take turns by role rather than both streaming at once (which would deadlock
    // on a full send buffer): the initiator pushes first, the responder receives
    // first.
    let peer_has: HashSet<&str> = incoming.iter().map(|s| s.clip_hash.as_str()).collect();
    let to_push: Vec<&ClipSnapshot> = mine
        .iter()
        .filter(|s| !peer_has.contains(s.clip_hash.as_str()))
        .collect();

    let (clips_mirrored, clips_mirrored_out) = match role {
        Role::Initiator => {
            let out = push_clips(conn, transport, &to_push)?;
            (receive_clips(conn, library_dir, transport)?, out)
        }
        Role::Responder => {
            let received = receive_clips(conn, library_dir, transport)?;
            let out = push_clips(conn, transport, &to_push)?;
            (received, out)
        }
    };

    Ok(SyncOutcome {
        clips_merged,
        clips_mirrored,
        clips_mirrored_out,
    })
}

/// Send the peer a manifest of the Clips it lacks, then stream each one's video
/// file straight off disk, in manifest order.
fn push_clips(
    conn: &Connection,
    transport: &mut dyn Transport,
    to_push: &[&ClipSnapshot],
) -> Result<usize, String> {
    let mut manifests = Vec::with_capacity(to_push.len());
    let mut paths = Vec::with_capacity(to_push.len());
    for snapshot in to_push {
        let (manifest, file_path) = manifest_for_clip(conn, snapshot)?;
        manifests.push(manifest);
        paths.push(file_path);
    }
    transport.send(&SyncMsg::Clips(manifests.clone()))?;
    for (manifest, file_path) in manifests.iter().zip(&paths) {
        let mut file = std::fs::File::open(file_path).map_err(|e| e.to_string())?;
        transport.stream_out(&mut file, manifest.file_size)?;
    }
    Ok(manifests.len())
}

/// Receive the peer's manifest, then stream each Clip's video straight to disk
/// and materialize it. A Clip we already hold is drained to nowhere — the bytes
/// must still be consumed to keep the stream aligned — and skipped.
fn receive_clips(
    conn: &Connection,
    library_dir: &Path,
    transport: &mut dyn Transport,
) -> Result<usize, String> {
    let manifests = expect_clips(transport.recv()?)?;
    let mut clips_mirrored = 0;
    for manifest in manifests {
        let already = video_id_for_hash(conn, &manifest.clip_hash)
            .map_err(|e| e.to_string())?
            .is_some();
        if already {
            transport.stream_in(&mut std::io::sink(), manifest.file_size)?;
            continue;
        }
        let path = crate::sync::mirror::clip_path(library_dir, &manifest.clip_hash, &manifest.file_name)
            .map_err(|e| e.to_string())?;
        let mut file = std::fs::File::create(&path).map_err(|e| e.to_string())?;
        transport.stream_in(&mut file, manifest.file_size)?;
        drop(file);
        materialize_manifest(conn, &path, &manifest)?;
        clips_mirrored += 1;
    }
    Ok(clips_mirrored)
}

/// Unwrap the [`SyncMsg::States`] the protocol expects at this step.
fn expect_states(msg: SyncMsg) -> Result<Vec<ClipSnapshot>, String> {
    match msg {
        SyncMsg::States(states) => Ok(states),
        SyncMsg::Clips(_) => Err("sync protocol: expected States, got Clips".into()),
    }
}

/// Unwrap the [`SyncMsg::Clips`] the protocol expects at this step.
fn expect_clips(msg: SyncMsg) -> Result<Vec<ClipManifest>, String> {
    match msg {
        SyncMsg::Clips(clips) => Ok(clips),
        SyncMsg::States(_) => Err("sync protocol: expected Clips, got States".into()),
    }
}

/// Build the Mirror manifest for a Clip the peer lacks (its name, file size,
/// subtitle tracks, and state) and return the local path its video streams from.
fn manifest_for_clip(
    conn: &Connection,
    snapshot: &ClipSnapshot,
) -> Result<(ClipManifest, String), String> {
    let video_id = video_id_for_hash(conn, &snapshot.clip_hash)
        .map_err(|e| e.to_string())?
        .ok_or("clip vanished before Mirror")?;
    let (file_path, file_name) = clip_file(conn, video_id).map_err(|e| e.to_string())?;
    let file_size = std::fs::metadata(&file_path)
        .map_err(|e| e.to_string())?
        .len();
    let subtitles = get_subtitles_by_video(conn, video_id)
        .map_err(|e| e.to_string())?
        .into_iter()
        .map(|s| SubtitleBundle {
            format: s.format,
            language: s.language,
            content_raw: s.content_raw,
            role: s.role,
            is_generated: s.is_generated,
        })
        .collect();
    Ok((
        ClipManifest {
            clip_hash: snapshot.clip_hash.clone(),
            file_name,
            file_size,
            subtitles,
            state: snapshot.state.clone(),
        },
        file_path,
    ))
}

/// Materialize a Mirrored Clip whose video is already on disk at `path`: create
/// its row + content-hash identity and subtitle tracks, then save its state
/// (which re-materializes the read-models). Idempotency is the caller's job.
fn materialize_manifest(
    conn: &Connection,
    path: &Path,
    manifest: &ClipManifest,
) -> Result<(), String> {
    let video_id = insert_video(conn, &path.to_string_lossy(), &manifest.file_name)
        .map_err(|e| e.to_string())?;
    set_content_hash(conn, video_id, &manifest.clip_hash).map_err(|e| e.to_string())?;
    for sub in &manifest.subtitles {
        insert_subtitle(
            conn,
            video_id,
            &sub.format,
            sub.language.as_deref(),
            &sub.content_raw,
            sub.role.as_deref(),
            sub.is_generated,
        )
        .map_err(|e| e.to_string())?;
    }
    save_clip_state(conn, video_id, &manifest.state).map_err(|e| e.to_string())?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sync::merge::{DeviceId, LatestWins};

    #[test]
    fn clip_state_survives_a_wire_round_trip() {
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // A state touching every field kind, with metadata from two devices.
        let mut state = ClipState::new(desktop.clone(), 0);
        state.pass_count.bump(&desktop, 7);
        state.pass_count.bump(&phone, 2);
        state.drill_counts.entry(3).or_default().bump(&desktop, 4);
        state.current_step = LatestWins::new(4, 200, phone.clone());
        state.position = LatestWins::new(42.5, 300, desktop.clone());
        state.needs_work.add(5, 100);
        state.needs_work.remove(8, 150);

        let back = from_wire(&to_wire(&state)).unwrap();

        // The whole structure — values AND merge metadata — survives intact.
        assert_eq!(back, state);
    }

    #[test]
    fn two_devices_converge_after_exchanging_state_over_the_wire() {
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // Desktop earned Passes and advanced the Step at t=300.
        let mut desk = ClipState::new(desktop.clone(), 0);
        desk.pass_count.bump(&desktop, 5);
        desk.current_step = LatestWins::new(3, 300, desktop.clone());

        // The phone earned its own Passes and flagged a line.
        let mut companion = ClipState::new(phone.clone(), 0);
        companion.pass_count.bump(&phone, 2);
        companion.needs_work.add(7, 250);

        // Each side merges the other's state as received over the wire.
        let desk_after = desk.merge(&from_wire(&to_wire(&companion)).unwrap());
        let phone_after = companion.merge(&from_wire(&to_wire(&desk)).unwrap());

        // Both devices land on the same state — Passes added, both edits kept.
        assert_eq!(desk_after, phone_after);
        assert_eq!(desk_after.pass_count.value(), 7);
        assert!(desk_after.needs_work.contains(&7));
        assert_eq!(*desk_after.current_step.value(), 3);
    }

    use std::sync::mpsc::{channel, Receiver, Sender};

    /// An in-memory [`Transport`]: cross-wired channels standing in for a LAN
    /// socket, so the session loop streams end-to-end without I/O. Control
    /// messages and file bytes ride separate channels (the file channel buffers
    /// per transfer — fine for the test; the real `TcpTransport` chunks).
    struct ChannelTransport {
        tx: Sender<SyncMsg>,
        rx: Receiver<SyncMsg>,
        bytes_tx: Sender<Vec<u8>>,
        bytes_rx: Receiver<Vec<u8>>,
    }

    impl Transport for ChannelTransport {
        fn send(&mut self, msg: &SyncMsg) -> Result<(), String> {
            self.tx.send(msg.clone()).map_err(|e| e.to_string())
        }
        fn recv(&mut self) -> Result<SyncMsg, String> {
            self.rx.recv().map_err(|e| e.to_string())
        }
        fn stream_out(&mut self, src: &mut dyn Read, len: u64) -> Result<(), String> {
            let mut buf = vec![0u8; len as usize];
            src.read_exact(&mut buf).map_err(|e| e.to_string())?;
            self.bytes_tx.send(buf).map_err(|e| e.to_string())
        }
        fn stream_in(&mut self, dst: &mut dyn Write, len: u64) -> Result<(), String> {
            let buf = self.bytes_rx.recv().map_err(|e| e.to_string())?;
            if buf.len() as u64 != len {
                return Err("stream length mismatch".into());
            }
            dst.write_all(&buf).map_err(|e| e.to_string())
        }
    }

    /// Run one full sync session (both phases) between two devices over a
    /// cross-wired channel pair, returning both connections so the caller can
    /// assert on them or run another session. `a` initiates, `b` responds.
    fn run_channel_session(
        a: (Connection, &Path),
        b: (Connection, &Path),
    ) -> (Connection, Connection) {
        use std::thread;
        let (a_conn, a_lib) = (a.0, a.1.to_path_buf());
        let (b_conn, b_lib) = (b.0, b.1.to_path_buf());
        let (a_tx, a_rx) = channel::<SyncMsg>();
        let (b_tx, b_rx) = channel::<SyncMsg>();
        let (a_btx, a_brx) = channel::<Vec<u8>>();
        let (b_btx, b_brx) = channel::<Vec<u8>>();
        let mut a_t = ChannelTransport {
            tx: a_tx,
            rx: b_rx,
            bytes_tx: a_btx,
            bytes_rx: b_brx,
        };
        let mut b_t = ChannelTransport {
            tx: b_tx,
            rx: a_rx,
            bytes_tx: b_btx,
            bytes_rx: a_brx,
        };
        let a_h = thread::spawn(move || {
            sync_round(
                &a_conn,
                &DeviceId::new("desktop"),
                &a_lib,
                Role::Initiator,
                &mut a_t,
            )
            .unwrap();
            a_conn
        });
        let b_h = thread::spawn(move || {
            sync_round(
                &b_conn,
                &DeviceId::new("phone"),
                &b_lib,
                Role::Responder,
                &mut b_t,
            )
            .unwrap();
            b_conn
        });
        (a_h.join().unwrap(), b_h.join().unwrap())
    }

    /// Build two devices each holding the SAME Mirrored Clip (one content hash,
    /// but a different row id and file path on each), already diverged: the
    /// desktop earned 3 Passes and flagged line 2; the phone earned 2 Passes on
    /// the commute and saved an A–B loop.
    fn diverged_devices() -> (Connection, i64, Connection, i64) {
        use crate::db::clip_state::{
            apply_insert_ab_loop, apply_pass_increment, apply_set_needs_work, set_content_hash,
        };
        use crate::db::insert_video;
        use crate::db::migrations::run_migrations;

        const HASH: &str = "sha256-of-the-clip";
        fn device(path: &str) -> (Connection, i64) {
            let conn = Connection::open_in_memory().unwrap();
            run_migrations(&conn).unwrap();
            let vid = insert_video(&conn, path, "clip.mp4").unwrap();
            set_content_hash(&conn, vid, HASH).unwrap();
            (conn, vid)
        }

        let (desk_conn, desk_vid) = device("/Users/jojo/clip.mp4");
        let (phone_conn, phone_vid) = device("/var/mobile/clip.mp4");
        for _ in 0..3 {
            apply_pass_increment(&desk_conn, desk_vid, &DeviceId::new("desktop")).unwrap();
        }
        apply_set_needs_work(&desk_conn, desk_vid, 2, true, 100).unwrap();
        for _ in 0..2 {
            apply_pass_increment(&phone_conn, phone_vid, &DeviceId::new("phone")).unwrap();
        }
        apply_insert_ab_loop(&phone_conn, phone_vid, 12.0, 15.5, Some("hook"), 150).unwrap();
        (desk_conn, desk_vid, phone_conn, phone_vid)
    }

    /// Both devices reconciled: Passes added (3 + 2 = 5), the desktop's mark
    /// reached the phone, and the phone's loop materialized on the desktop.
    fn assert_converged(
        desk_conn: &Connection,
        desk_vid: i64,
        phone_conn: &Connection,
        phone_vid: i64,
    ) {
        let desk = load_clip_state(desk_conn, desk_vid, &DeviceId::new("desktop"))
            .unwrap()
            .unwrap();
        let phone = load_clip_state(phone_conn, phone_vid, &DeviceId::new("phone"))
            .unwrap()
            .unwrap();
        assert_eq!(desk.pass_count.value(), 5);
        assert_eq!(phone.pass_count.value(), 5);
        assert!(phone.needs_work.contains(&2));
        let desk_loops = crate::db::get_ab_loops_by_video(desk_conn, desk_vid).unwrap();
        assert_eq!(desk_loops.len(), 1, "phone's loop materialized on the desktop");
        assert_eq!(desk_loops[0].label, Some("hook".to_string()));
    }

    #[test]
    fn two_devices_converge_through_a_full_sync_round() {
        let (desk_conn, desk_vid, phone_conn, phone_vid) = diverged_devices();

        // Both sides share the Clip, so no file Mirror runs; an unused dir suffices.
        let lib = tempfile::tempdir().unwrap();
        let (desk_conn, phone_conn) =
            run_channel_session((desk_conn, lib.path()), (phone_conn, lib.path()));

        assert_converged(&desk_conn, desk_vid, &phone_conn, phone_vid);
    }

    #[test]
    #[ignore = "binds a loopback TCP socket; run with --ignored where the network is available (verified passing)"]
    fn two_devices_converge_over_a_real_tcp_socket() {
        use std::net::{TcpListener, TcpStream};
        use std::thread;
        let (desk_conn, desk_vid, phone_conn, phone_vid) = diverged_devices();

        // The desktop listens; the phone dials in — the shape mDNS sets up for
        // real. Exercises [`TcpTransport`]'s framing end-to-end over loopback.
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let lib = tempfile::tempdir().unwrap();
        let (desk_lib, phone_lib) = (lib.path().to_path_buf(), lib.path().to_path_buf());

        let desk_h = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut transport = TcpTransport::new(stream);
            sync_round(
                &desk_conn,
                &DeviceId::new("desktop"),
                &desk_lib,
                Role::Responder,
                &mut transport,
            )
            .unwrap();
            desk_conn
        });
        let phone_h = thread::spawn(move || {
            let stream = TcpStream::connect(addr).unwrap();
            let mut transport = TcpTransport::new(stream);
            sync_round(
                &phone_conn,
                &DeviceId::new("phone"),
                &phone_lib,
                Role::Initiator,
                &mut transport,
            )
            .unwrap();
            phone_conn
        });
        let desk_conn = desk_h.join().unwrap();
        let phone_conn = phone_h.join().unwrap();

        assert_converged(&desk_conn, desk_vid, &phone_conn, phone_vid);
    }

    #[test]
    fn mirror_pushes_a_missing_clip_to_a_peer() {
        use crate::db::clip_state::{
            apply_pass_increment, load_clip_state, set_content_hash, video_id_for_hash,
        };
        use crate::db::migrations::run_migrations;
        use crate::db::{get_subtitles_by_video, insert_subtitle, insert_video};

        // Device A: a fully-set-up Clip — real video file on disk, a subtitle
        // track, and earned state.
        let a_dir = tempfile::tempdir().unwrap();
        let a_video = a_dir.path().join("clip.mp4");
        std::fs::write(&a_video, b"pretend video bytes").unwrap();
        let hash = crate::sync::mirror::content_hash(&a_video).unwrap();

        let a_conn = Connection::open_in_memory().unwrap();
        run_migrations(&a_conn).unwrap();
        let vid_a = insert_video(&a_conn, &a_video.display().to_string(), "clip.mp4").unwrap();
        set_content_hash(&a_conn, vid_a, &hash).unwrap();
        insert_subtitle(
            &a_conn,
            vid_a,
            "srt",
            Some("ja"),
            "1\n00:00:00,0 --> 00:00:01,0\nこんにちは\n",
            Some("target"),
            false,
        )
        .unwrap();
        for _ in 0..3 {
            apply_pass_increment(&a_conn, vid_a, &DeviceId::new("desktop")).unwrap();
        }

        // Device B: empty, with its own library folder to receive into.
        let b_lib = tempfile::tempdir().unwrap();
        let b_conn = Connection::open_in_memory().unwrap();
        run_migrations(&b_conn).unwrap();

        // A reads its source dir; B materializes into its own library.
        let (_a_conn, b_conn) = run_channel_session((a_conn, a_dir.path()), (b_conn, b_lib.path()));

        // B now holds the whole Clip: row (by hash), file on disk, subtitle, state.
        let vid_b = video_id_for_hash(&b_conn, &hash)
            .unwrap()
            .expect("the Clip was Mirrored to B");
        let stored: String = b_conn
            .query_row("SELECT file_path FROM videos WHERE id = ?1", [vid_b], |r| {
                r.get(0)
            })
            .unwrap();
        assert!(
            Path::new(&stored).starts_with(b_lib.path()),
            "the video was written into B's library"
        );
        assert_eq!(std::fs::read(&stored).unwrap(), b"pretend video bytes");

        let subs = get_subtitles_by_video(&b_conn, vid_b).unwrap();
        assert_eq!(subs.len(), 1, "the subtitle track came across");
        assert_eq!(subs[0].role.as_deref(), Some("target"));
        assert_eq!(subs[0].content_raw, "1\n00:00:00,0 --> 00:00:01,0\nこんにちは\n");

        let state = load_clip_state(&b_conn, vid_b, &DeviceId::new("phone"))
            .unwrap()
            .unwrap();
        assert_eq!(state.pass_count.value(), 3, "the earned state came across");
    }

    #[test]
    fn the_mirror_control_message_excludes_the_video_bytes() {
        use crate::db::clip_state::set_content_hash;
        use crate::db::insert_video;
        use crate::db::migrations::run_migrations;

        // A Clip backed by a deliberately large (2 MiB) file.
        let dir = tempfile::tempdir().unwrap();
        let video = dir.path().join("big.mp4");
        let big = vec![7u8; 2 * 1024 * 1024];
        std::fs::write(&video, &big).unwrap();
        let hash = crate::sync::mirror::content_hash(&video).unwrap();

        let conn = Connection::open_in_memory().unwrap();
        run_migrations(&conn).unwrap();
        let vid = insert_video(&conn, &video.display().to_string(), "big.mp4").unwrap();
        set_content_hash(&conn, vid, &hash).unwrap();

        let snapshot = ClipSnapshot {
            clip_hash: hash.clone(),
            state: load_clip_state(&conn, vid, &DeviceId::new("desktop"))
                .unwrap()
                .unwrap(),
        };
        let (manifest, _path) = manifest_for_clip(&conn, &snapshot).unwrap();

        // The manifest knows the size but does NOT carry the bytes — the control
        // message stays tiny however large the video is (that's what lets the
        // file stream separately instead of buffering whole).
        assert_eq!(manifest.file_size, big.len() as u64);
        let wire = serde_json::to_vec(&SyncMsg::Clips(vec![manifest])).unwrap();
        assert!(
            wire.len() < 4096,
            "the Clips control message must not embed the {}-byte video (was {} bytes)",
            big.len(),
            wire.len()
        );
    }

    #[test]
    fn re_mirroring_the_same_clip_does_not_duplicate_it() {
        use crate::db::clip_state::set_content_hash;
        use crate::db::insert_video;
        use crate::db::migrations::run_migrations;

        let a_dir = tempfile::tempdir().unwrap();
        let a_video = a_dir.path().join("clip.mp4");
        std::fs::write(&a_video, b"pretend video bytes").unwrap();
        let hash = crate::sync::mirror::content_hash(&a_video).unwrap();

        let a_conn = Connection::open_in_memory().unwrap();
        run_migrations(&a_conn).unwrap();
        let vid_a = insert_video(&a_conn, &a_video.display().to_string(), "clip.mp4").unwrap();
        set_content_hash(&a_conn, vid_a, &hash).unwrap();

        let b_lib = tempfile::tempdir().unwrap();
        let b_conn = Connection::open_in_memory().unwrap();
        run_migrations(&b_conn).unwrap();

        // Sync twice over the same library (e.g. the discovery loop reuniting).
        let (a_conn, b_conn) = run_channel_session((a_conn, a_dir.path()), (b_conn, b_lib.path()));
        let (_a_conn, b_conn) = run_channel_session((a_conn, a_dir.path()), (b_conn, b_lib.path()));

        // Exactly one row and one file — the second pass neither re-pushed nor
        // re-materialized (B already advertised the hash, and the guard skips it).
        let rows: i64 = b_conn
            .query_row(
                "SELECT COUNT(*) FROM videos WHERE content_hash = ?1",
                [&hash],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(rows, 1, "the Clip materialized once, not twice");
        let files = std::fs::read_dir(b_lib.path()).unwrap().count();
        assert_eq!(files, 1, "one file in the library, no duplicate");
    }
}
