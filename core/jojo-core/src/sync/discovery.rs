//! LAN peer discovery for sync (ADR-0003): advertise this device as a
//! `_jojo-sync._tcp` service and browse for peers offering the same, so two
//! devices find each other on one WiFi with no server, account, or manual IP.
//! When a peer resolves, a LAN socket opens and [`crate::sync::sync_round`]
//! reconciles every shared Clip.
//!
//! Two entry points:
//!
//! - [`start`] — the long-lived background service (mDNS advertise + browse +
//!   a TCP accept loop). Returns a [`SyncListenerHandle`] that shuts it all
//!   down cleanly; the engine holds it as its optional background listener.
//! - [`sync_now`] — a **one-shot**: browse for up to `timeout_secs`, then run a
//!   single sync round against the first dialable peer, returning a structured
//!   [`SyncRoundOutcome`] (peers found, Clips merged, Clips sent/received,
//!   errors). What a "Sync now" button or an app-resume hook calls.
//!
//! This module is the real-I/O adapter behind the [`crate::sync::Transport`]
//! seam: the session loop it drives is unit-tested with an in-memory pair,
//! while the discovery + socket plumbing here is exercised on real devices on
//! a LAN (the `--ignored` integration tests below).

use crate::db::clip_state::this_device;
use crate::sync::sync::{sync_round, Role, SyncRoundOutcome, TcpTransport};
use mdns_sd::{ResolvedService, ServiceDaemon, ServiceEvent, ServiceInfo};
use rusqlite::Connection;
use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// The mDNS service type JoJo desktops and Companions advertise and browse for.
pub const SERVICE_TYPE: &str = "_jojo-sync._tcp.local.";

/// How long to wait dialing a resolved peer before giving up.
const DIAL_TIMEOUT: Duration = Duration::from_secs(5);

/// How often the browse loop wakes to re-check its stop flag while waiting
/// for mDNS events (a shutdown-latency bound, not a discovery bound).
const STOP_POLL: Duration = Duration::from_millis(150);

/// A resolved LAN peer: its mDNS instance fullname plus every address worth
/// dialing (a peer advertises every interface mDNS sees it on; some may be
/// a VPN or virtual NIC that is unreachable from here).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PeerInfo {
    /// The peer's mDNS service fullname (`jojo-<port>._jojo-sync._tcp.local.`).
    pub fullname: String,
    /// Each advertised IPv4 address paired with the peer's listener port.
    pub addrs: Vec<SocketAddr>,
}

/// A running background sync service. Holding it keeps mDNS
/// advertising/browsing alive and the LAN listener accepting peers;
/// [`SyncListenerHandle::stop`] shuts everything down cleanly. The engine
/// holds at most one (start on demand, stop on "sync off" or app exit).
pub struct SyncListenerHandle {
    daemon: ServiceDaemon,
    listen_addr: SocketAddr,
    stop: Arc<AtomicBool>,
    threads: Vec<std::thread::JoinHandle<()>>,
}

impl SyncListenerHandle {
    /// Stop advertising, browsing, and the LAN listener; wait for the threads.
    /// Idempotent per handle (consumes it) and never panics on join.
    pub fn stop(self) -> std::result::Result<(), String> {
        self.stop.store(true, Ordering::SeqCst);
        // Shutting the daemon down closes its channels, which ends the
        // browse thread's recv loop.
        self.daemon.shutdown().map_err(|e| e.to_string())?;
        // Wake the blocking accept() with a doorknock to our own listener so
        // the accept thread sees the stop flag and exits (the knock
        // connection is dropped unread). Without it the thread would sit in
        // accept() until the next real peer dialed in.
        let knock = SocketAddr::new(IpAddr::from([127, 0, 0, 1]), self.listen_addr.port());
        let _ = TcpStream::connect_timeout(&knock, Duration::from_secs(1));
        for handle in self.threads {
            let _ = handle.join();
        }
        Ok(())
    }
}

/// Start the background sync service bound to the database at `db_path`:
/// open a LAN listener on an ephemeral port, advertise it over mDNS, browse
/// for peers, and sync with each as it appears. Sync rounds open their own
/// connection to the shared database (with a busy timeout) so they never
/// contend on the caller's connection. Mirrored-in Clips land in
/// `library_dir`.
pub fn start(db_path: PathBuf, library_dir: PathBuf) -> std::result::Result<SyncListenerHandle, String> {
    // Server side: a TCP listener on an ephemeral port, advertised so peers
    // dial in. Kept blocking: accepted sockets must not inherit O_NONBLOCK
    // (they do on macOS), or every sync stream read would fail mid-protocol.
    let listener = TcpListener::bind("0.0.0.0:0").map_err(|e| e.to_string())?;
    let listen_addr = listener.local_addr().map_err(|e| e.to_string())?;
    let port = listen_addr.port();

    let daemon = ServiceDaemon::new().map_err(|e| e.to_string())?;
    let instance = format!("jojo-{port}");
    let my_fullname = format!("{instance}.{SERVICE_TYPE}");
    advertise(&daemon, &instance, port)?;
    log::info!("sync: advertising {my_fullname} on port {port}");

    let stop = Arc::new(AtomicBool::new(false));
    let threads = vec![
        spawn_listener(listener, db_path.clone(), library_dir.clone(), Arc::clone(&stop)),
        spawn_browser(daemon.clone(), my_fullname, db_path, library_dir, Arc::clone(&stop)),
    ];
    Ok(SyncListenerHandle {
        daemon,
        listen_addr,
        stop,
        threads,
    })
}

/// Accept incoming peer connections and run a sync round for each (server
/// side). Blocking, one round at a time — exactly the original desktop
/// behavior; [`SyncListenerHandle::stop`] unblocks the accept with a
/// self-knock so this thread exits promptly.
fn spawn_listener(
    listener: TcpListener,
    db_path: PathBuf,
    library_dir: PathBuf,
    stop: Arc<AtomicBool>,
) -> std::thread::JoinHandle<()> {
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { continue };
            if stop.load(Ordering::SeqCst) {
                break;
            }
            // We accepted the connection, so we are the Mirror responder.
            if let Err(err) = sync_over(stream, &db_path, &library_dir, Role::Responder) {
                log::warn!("sync: inbound round failed: {err}");
            }
        }
    })
}

/// Browse mDNS and, for each resolved peer that isn't us, dial it and sync
/// (client side). Both devices advertise and browse, so either may initiate;
/// the merge is idempotent, so a double round just converges twice.
fn spawn_browser(
    daemon: ServiceDaemon,
    my_fullname: String,
    db_path: PathBuf,
    library_dir: PathBuf,
    stop: Arc<AtomicBool>,
) -> std::thread::JoinHandle<()> {
    let receiver = match daemon.browse(SERVICE_TYPE) {
        Ok(rx) => rx,
        Err(err) => {
            log::warn!("sync: browse failed: {err}");
            return std::thread::spawn(|| ());
        }
    };
    std::thread::spawn(move || {
        // Hold the daemon for the thread's life so browsing keeps running.
        let _daemon = daemon;
        loop {
            if stop.load(Ordering::SeqCst) {
                break;
            }
            let event = match receiver.recv_timeout(STOP_POLL) {
                Ok(event) => event,
                Err(_) => continue, // timed out (poll stop) or channel closed (shutdown)
            };
            let ServiceEvent::ServiceResolved(info) = event else {
                continue;
            };
            if info.get_fullname() == my_fullname {
                continue; // our own advertisement
            }
            // A peer advertises every address mDNS sees it on; some (a VPN or
            // virtual NIC) may be unreachable from here, so try each until one
            // connects and a round completes.
            let addrs = peer_addrs(&info);
            if addrs.is_empty() {
                log::warn!("sync: resolved peer has no IPv4 address; skipping");
                continue;
            }
            for addr in addrs {
                match TcpStream::connect_timeout(&addr, DIAL_TIMEOUT) {
                    // We dialed, so we are the Mirror initiator (push first).
                    Ok(stream) => match sync_over(stream, &db_path, &library_dir, Role::Initiator) {
                        Ok(outcome) => {
                            log::info!(
                                "sync: reconciled {} clip(s) with {addr}",
                                outcome.clips_merged
                            );
                            break;
                        }
                        Err(err) => log::warn!("sync: round with {addr} failed: {err}"),
                    },
                    Err(err) => log::debug!("sync: could not dial {addr}: {err}"),
                }
            }
        }
    })
}

/// Run one sync round over `stream`, using a fresh connection to the shared
/// DB so the round never contends on the UI's connection. Mirrored-in Clips
/// land in `library_dir`.
fn sync_over(
    stream: TcpStream,
    db_path: &Path,
    library_dir: &Path,
    role: Role,
) -> std::result::Result<crate::sync::sync::SyncOutcome, String> {
    let conn = Connection::open(db_path).map_err(|e| e.to_string())?;
    // Wait out a brief lock rather than failing if the UI is mid-write.
    conn.busy_timeout(Duration::from_secs(5))
        .map_err(|e| e.to_string())?;
    let device = this_device(&conn).map_err(|e| e.to_string())?;
    let mut transport = TcpTransport::new(stream);
    sync_round(&conn, &device, library_dir, role, &mut transport)
}

/// Browse for up to `timeout` and return every peer that resolved, never
/// blocking longer. One-shot discovery for [`sync_now`]; also handy for a
/// "who's on the LAN" UI.
pub fn discover_peers(timeout: Duration) -> Vec<PeerInfo> {
    let daemon = match ServiceDaemon::new() {
        Ok(daemon) => daemon,
        Err(err) => {
            log::warn!("sync: could not start mDNS daemon: {err}");
            return Vec::new();
        }
    };
    let receiver = match daemon.browse(SERVICE_TYPE) {
        Ok(rx) => rx,
        Err(err) => {
            log::warn!("sync: browse failed: {err}");
            let _ = daemon.shutdown();
            return Vec::new();
        }
    };

    let deadline = Instant::now() + timeout;
    let mut peers: HashMap<String, PeerInfo> = HashMap::new();
    loop {
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        let event = match receiver.recv_timeout(deadline.saturating_duration_since(now)) {
            Ok(event) => event,
            Err(_) => break, // timed out or channel closed
        };
        if let ServiceEvent::ServiceResolved(info) = event {
            let fullname = info.get_fullname().to_string();
            let addrs = peer_addrs(&info);
            if !addrs.is_empty() {
                peers.insert(fullname.clone(), PeerInfo { fullname, addrs });
            }
        }
    }
    let _ = daemon.shutdown();
    peers.into_values().collect()
}

/// One-shot LAN sync for the engine facade: discover peers for up to
/// `timeout_secs`, then run a single two-phase round against the first
/// dialable peer. Returns a structured [`SyncRoundOutcome`] either way —
/// "no peers found" is a normal outcome, not an error.
pub fn sync_now(
    db_path: &Path,
    library_dir: &Path,
    timeout_secs: u64,
) -> SyncRoundOutcome {
    let peers = discover_peers(Duration::from_secs(timeout_secs));
    let mut outcome = SyncRoundOutcome {
        peers_found: peers.len(),
        ..SyncRoundOutcome::default()
    };
    if peers.is_empty() {
        outcome.status = "no peers found".to_string();
        return outcome;
    }

    for peer in &peers {
        for addr in &peer.addrs {
            let stream = match TcpStream::connect_timeout(addr, DIAL_TIMEOUT) {
                Ok(stream) => stream,
                Err(err) => {
                    outcome
                        .errors
                        .push(format!("could not dial {addr}: {err}"));
                    continue;
                }
            };
            match sync_over(stream, db_path, library_dir, Role::Initiator) {
                Ok(result) => {
                    outcome.clips_merged += result.clips_merged;
                    outcome.clips_mirrored_in += result.clips_mirrored;
                    outcome.clips_mirrored_out += result.clips_mirrored_out;
                }
                Err(err) => outcome.errors.push(format!("round with {addr} failed: {err}")),
            }
            break; // first dialable address only
        }
        if !outcome.errors.is_empty() {
            break; // one peer per one-shot round
        }
    }

    outcome.status = if outcome.errors.is_empty() {
        format!("synced with {} peer(s)", outcome.peers_found)
    } else {
        outcome.errors[0].clone()
    };
    outcome
}

/// Advertise this device's sync listener so peers on the LAN can find it. The
/// address is left empty + `enable_addr_auto`, so mdns-sd fills in (and keeps
/// current) this host's addresses on the interfaces it actually serves mDNS on —
/// more reliable than guessing a single "LAN IP", which can land on a VPN or
/// virtual NIC that mDNS never touches.
fn advertise(daemon: &ServiceDaemon, instance: &str, port: u16) -> std::result::Result<(), String> {
    let host = format!("{instance}.local.");
    let info = ServiceInfo::new(
        SERVICE_TYPE,
        instance,
        &host,
        (),
        port,
        HashMap::<String, String>::new(),
    )
    .map_err(|e| e.to_string())?
    .enable_addr_auto();
    daemon.register(info).map_err(|e| e.to_string())
}

/// Every address worth dialing for a resolved peer: each advertised IPv4 paired
/// with the port its listener is on.
fn peer_addrs(info: &ResolvedService) -> Vec<SocketAddr> {
    let port = info.get_port();
    info.get_addresses_v4()
        .into_iter()
        .map(|ip| SocketAddr::new(IpAddr::V4(ip), port))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::clip_state::{
        apply_insert_ab_loop, apply_pass_increment, apply_set_needs_work, set_content_hash,
    };
    use crate::db::insert_video;
    use crate::db::migrations::run_migrations;
    use std::time::Instant;

    const HASH: &str = "integration-shared-clip-hash";

    enum NodeRole {
        Desktop,
        Phone,
    }

    /// Seed a file-backed DB with the same shared Clip (one content hash), already
    /// diverged: the desktop has 3 Passes and a needs-work mark; the phone has 2
    /// Passes and an A–B loop. File-backed (not in-memory) because the sync
    /// threads each open their own connection to it.
    fn seed(path: &Path, role: NodeRole) {
        let conn = Connection::open(path).unwrap();
        run_migrations(&conn).unwrap();
        let vid = insert_video(&conn, &path.display().to_string(), "clip.mp4").unwrap();
        set_content_hash(&conn, vid, HASH).unwrap();
        let device = this_device(&conn).unwrap();
        match role {
            NodeRole::Desktop => {
                for _ in 0..3 {
                    apply_pass_increment(&conn, vid, &device).unwrap();
                }
                apply_set_needs_work(&conn, vid, 2, true, 100).unwrap();
            }
            NodeRole::Phone => {
                for _ in 0..2 {
                    apply_pass_increment(&conn, vid, &device).unwrap();
                }
                apply_insert_ab_loop(&conn, vid, 12.0, 15.5, Some("hook"), 150).unwrap();
            }
        }
    }

    /// The materialized Pass count for the shared Clip, read fresh from disk.
    fn pass_count(path: &Path) -> i64 {
        let conn = Connection::open(path).unwrap();
        conn.busy_timeout(Duration::from_secs(5)).unwrap();
        conn.query_row(
            "SELECT pass_count FROM videos WHERE content_hash = ?1",
            [HASH],
            |r| r.get(0),
        )
        .unwrap()
    }

    #[test]
    #[ignore = "drives real mDNS multicast + LAN TCP; run with --ignored where the network is available"]
    fn two_nodes_discover_over_mdns_and_converge() {
        let dir = tempfile::tempdir().unwrap();
        let desk_db = dir.path().join("desktop.db");
        let phone_db = dir.path().join("phone.db");
        seed(&desk_db, NodeRole::Desktop);
        seed(&phone_db, NodeRole::Phone);

        // Start the REAL service for each node: mDNS advertise + browse over the
        // local multicast group, syncing over LAN TCP. Two processes on one host
        // discover each other exactly as two devices on one WiFi would.
        let desk = start(desk_db.clone(), dir.path().join("desk-lib")).unwrap();
        let phone = start(phone_db.clone(), dir.path().join("phone-lib")).unwrap();

        // Poll for convergence: both Pass counts reach 3 + 2 = 5.
        let deadline = Instant::now() + Duration::from_secs(25);
        let mut converged = false;
        while Instant::now() < deadline {
            if pass_count(&desk_db) == 5 && pass_count(&phone_db) == 5 {
                converged = true;
                break;
            }
            std::thread::sleep(Duration::from_millis(300));
        }

        let desk_final = pass_count(&desk_db);
        let phone_final = pass_count(&phone_db);
        desk.stop().unwrap();
        phone.stop().unwrap();

        assert!(
            converged,
            "two nodes should discover each other over mDNS and converge to 5 Passes \
             each (desktop={desk_final}, phone={phone_final})"
        );
    }

    #[test]
    #[ignore = "drives the real mDNS + LAN TCP file Mirror; run with --ignored where the network is available"]
    fn mirror_copies_a_missing_clip_over_mdns() {
        use crate::db::clip_state::video_id_for_hash;

        let dir = tempfile::tempdir().unwrap();
        // Each node gets its own home dir, so their `library/` folders are separate.
        let a_home = dir.path().join("a");
        let b_home = dir.path().join("b");
        std::fs::create_dir_all(&a_home).unwrap();
        std::fs::create_dir_all(&b_home).unwrap();

        // Node A (desktop): a real video file and a Clip row hashed to it.
        let a_video = a_home.join("clip.mp4");
        std::fs::write(&a_video, b"the actual clip bytes, copied over the LAN").unwrap();
        let hash = crate::sync::mirror::content_hash(&a_video).unwrap();
        let a_db = a_home.join("desktop.db");
        {
            let conn = Connection::open(&a_db).unwrap();
            run_migrations(&conn).unwrap();
            let vid = insert_video(&conn, &a_video.display().to_string(), "clip.mp4").unwrap();
            set_content_hash(&conn, vid, &hash).unwrap();
        }

        // Node B (phone): an empty library.
        let b_db = b_home.join("phone.db");
        {
            let conn = Connection::open(&b_db).unwrap();
            run_migrations(&conn).unwrap();
        }

        let a = start(a_db.clone(), a_home.join("library")).unwrap();
        let b = start(b_db.clone(), b_home.join("library")).unwrap();

        // Poll until B has acquired the Clip's row by content hash.
        let deadline = Instant::now() + Duration::from_secs(25);
        let mut mirrored = false;
        while Instant::now() < deadline {
            let conn = Connection::open(&b_db).unwrap();
            conn.busy_timeout(Duration::from_secs(5)).unwrap();
            if matches!(video_id_for_hash(&conn, &hash), Ok(Some(_))) {
                mirrored = true;
                break;
            }
            std::thread::sleep(Duration::from_millis(300));
        }
        a.stop().unwrap();
        b.stop().unwrap();

        assert!(mirrored, "B should acquire the Clip over the mDNS+TCP Mirror");
        // The video file itself was copied into B's library.
        let files = std::fs::read_dir(b_home.join("library"))
            .map(|d| d.count())
            .unwrap_or(0);
        assert!(files >= 1, "the video file landed in B's library");
    }
}
