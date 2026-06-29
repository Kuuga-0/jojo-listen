//! LAN peer discovery for sync (ADR-0003): advertise this desktop as a
//! `_jojo-sync._tcp` service and browse for a Companion offering the same, so
//! the two find each other on one WiFi with no server, account, or manual IP —
//! the "device-to-device over the same WiFi (mDNS)" the ADR calls for. When a
//! peer resolves, a LAN socket opens and [`crate::sync::sync_round`] reconciles
//! every shared Clip.
//!
//! This module is the real-I/O adapter behind the [`crate::sync::Transport`]
//! seam: the session loop it drives is unit-tested with an in-memory pair, while
//! the discovery + socket plumbing here is exercised on real devices on a LAN.

use crate::db::clip_state::this_device;
use crate::sync::{sync_round, Role, SyncOutcome, TcpTransport};
use mdns_sd::{ResolvedService, ServiceDaemon, ServiceEvent, ServiceInfo};
use rusqlite::Connection;
use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr, TcpListener, TcpStream};
use std::path::PathBuf;
use std::time::Duration;

/// The mDNS service type JoJo desktops and Companions advertise and browse for.
pub const SERVICE_TYPE: &str = "_jojo-sync._tcp.local.";

/// How long to wait dialing a resolved peer before giving up.
const DIAL_TIMEOUT: Duration = Duration::from_secs(5);

/// A running sync service. Holding it keeps mDNS advertising/browsing alive;
/// [`SyncService::shutdown`] stops it. The app starts one and lets it run for
/// the process's life (so `shutdown` is exercised only by the integration test
/// and reserved for a future "stop sync" control); an integration test starts
/// two (one per DB) and shuts them down at the end.
#[allow(dead_code)] // `daemon` is read only via `shutdown`, which the app never calls
pub struct SyncService {
    daemon: ServiceDaemon,
}

impl SyncService {
    /// Stop advertising, browsing, and the mDNS daemon.
    #[allow(dead_code)] // used by the integration test; reserved for a "stop sync" control
    pub fn shutdown(self) -> Result<(), String> {
        self.daemon.shutdown().map_err(|e| e.to_string())?;
        Ok(())
    }
}

/// Start the background sync service for the app's database. Non-fatal — JoJo
/// runs fine offline; the handle is dropped so the service runs for the app's life.
pub fn run_sync_service() -> Result<(), String> {
    let db_path = crate::db::get_db_path().ok_or("database not initialized")?;
    start(db_path)?;
    Ok(())
}

/// Start a sync service bound to `db_path`: open a LAN listener, advertise it
/// over mDNS, and browse for peers — syncing with each as it appears. Spawns its
/// own threads and returns a handle to shut it down.
pub fn start(db_path: PathBuf) -> Result<SyncService, String> {
    // Server side: a TCP listener on an ephemeral port, advertised so peers dial in.
    let listener = TcpListener::bind("0.0.0.0:0").map_err(|e| e.to_string())?;
    let port = listener.local_addr().map_err(|e| e.to_string())?.port();

    let daemon = ServiceDaemon::new().map_err(|e| e.to_string())?;
    let instance = format!("jojo-{port}");
    let my_fullname = format!("{instance}.{SERVICE_TYPE}");
    advertise(&daemon, &instance, port)?;
    log::info!("sync: advertising {my_fullname} on port {port}");

    spawn_listener(listener, db_path.clone());
    spawn_browser(daemon.clone(), my_fullname, db_path);
    Ok(SyncService { daemon })
}

/// Accept incoming peer connections and run a sync round for each (server side).
fn spawn_listener(listener: TcpListener, db_path: PathBuf) {
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { continue };
            // We accepted the connection, so we are the Mirror responder.
            if let Err(err) = sync_over(stream, &db_path, Role::Responder) {
                log::warn!("sync: inbound round failed: {err}");
            }
        }
    });
}

/// Browse mDNS and, for each resolved peer that isn't us, dial it and sync
/// (client side). Both devices advertise and browse, so either may initiate;
/// the merge is idempotent, so a double round just converges twice.
fn spawn_browser(daemon: ServiceDaemon, my_fullname: String, db_path: PathBuf) {
    let receiver = match daemon.browse(SERVICE_TYPE) {
        Ok(rx) => rx,
        Err(err) => {
            log::warn!("sync: browse failed: {err}");
            return;
        }
    };
    std::thread::spawn(move || {
        // Hold the daemon for the thread's life so browsing keeps running.
        let _daemon = daemon;
        while let Ok(event) = receiver.recv() {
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
                    Ok(stream) => match sync_over(stream, &db_path, Role::Initiator) {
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
    });
}

/// Run one sync round over `stream`, using a fresh connection to the shared DB so
/// the round never contends on the UI's connection mutex. Mirrored-in Clips land
/// in a `library/` folder beside the database (the app data dir).
fn sync_over(stream: TcpStream, db_path: &PathBuf, role: Role) -> Result<SyncOutcome, String> {
    let conn = Connection::open(db_path).map_err(|e| e.to_string())?;
    // Wait out a brief lock rather than failing if the UI is mid-write.
    conn.busy_timeout(Duration::from_secs(5))
        .map_err(|e| e.to_string())?;
    let device = this_device(&conn).map_err(|e| e.to_string())?;
    let library_dir = db_path
        .parent()
        .map(|p| p.join("library"))
        .unwrap_or_else(|| PathBuf::from("library"));
    let mut transport = TcpTransport::new(stream);
    sync_round(&conn, &device, &library_dir, role, &mut transport)
}

/// Advertise this device's sync listener so peers on the LAN can find it. The
/// address is left empty + `enable_addr_auto`, so mdns-sd fills in (and keeps
/// current) this host's addresses on the interfaces it actually serves mDNS on —
/// more reliable than guessing a single "LAN IP", which can land on a VPN or
/// virtual NIC that mDNS never touches.
fn advertise(daemon: &ServiceDaemon, instance: &str, port: u16) -> Result<(), String> {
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

    enum Role {
        Desktop,
        Phone,
    }

    /// Seed a file-backed DB with the same shared Clip (one content hash), already
    /// diverged: the desktop has 3 Passes and a needs-work mark; the phone has 2
    /// Passes and an A–B loop. File-backed (not in-memory) because the sync
    /// threads each open their own connection to it.
    fn seed(path: &PathBuf, role: Role) {
        let conn = Connection::open(path).unwrap();
        run_migrations(&conn).unwrap();
        let vid = insert_video(&conn, &path.display().to_string(), "clip.mp4").unwrap();
        set_content_hash(&conn, vid, HASH).unwrap();
        let device = this_device(&conn).unwrap();
        match role {
            Role::Desktop => {
                for _ in 0..3 {
                    apply_pass_increment(&conn, vid, &device).unwrap();
                }
                apply_set_needs_work(&conn, vid, 2, true, 100).unwrap();
            }
            Role::Phone => {
                for _ in 0..2 {
                    apply_pass_increment(&conn, vid, &device).unwrap();
                }
                apply_insert_ab_loop(&conn, vid, 12.0, 15.5, Some("hook"), 150).unwrap();
            }
        }
    }

    /// The materialized Pass count for the shared Clip, read fresh from disk.
    fn pass_count(path: &PathBuf) -> i64 {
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
        seed(&desk_db, Role::Desktop);
        seed(&phone_db, Role::Phone);

        // Start the REAL service for each node: mDNS advertise + browse over the
        // local multicast group, syncing over LAN TCP. Two processes on one host
        // discover each other exactly as two devices on one WiFi would.
        let desk = start(desk_db.clone()).unwrap();
        let phone = start(phone_db.clone()).unwrap();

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
        let _ = desk.shutdown();
        let _ = phone.shutdown();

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
        let hash = crate::mirror::content_hash(&a_video).unwrap();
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

        let a = start(a_db.clone()).unwrap();
        let b = start(b_db).unwrap();

        // Poll until B has acquired the Clip's row by content hash.
        let deadline = Instant::now() + Duration::from_secs(25);
        let mut mirrored = false;
        while Instant::now() < deadline {
            let conn = Connection::open(b_home.join("phone.db")).unwrap();
            conn.busy_timeout(Duration::from_secs(5)).unwrap();
            if matches!(video_id_for_hash(&conn, &hash), Ok(Some(_))) {
                mirrored = true;
                break;
            }
            std::thread::sleep(Duration::from_millis(300));
        }
        let _ = a.shutdown();
        let _ = b.shutdown();

        assert!(mirrored, "B should acquire the Clip over the mDNS+TCP Mirror");
        // The video file itself was copied into B's library.
        let files = std::fs::read_dir(b_home.join("library"))
            .map(|d| d.count())
            .unwrap_or(0);
        assert!(files >= 1, "the video file landed in B's library");
    }
}
