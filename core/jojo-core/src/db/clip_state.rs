//! Persisting and reconstructing a Clip's mergeable [`ClipState`] across the
//! relational Merge-metadata tables added in migration 003.
//!
//! Values live in the existing materialized columns (the UI read-model);
//! `clip_counter_contributions`, `clip_register_meta`, and `clip_set_members`
//! carry the per-device tallies, write stamps, and set tombstones. `load`
//! seeds a `ClipState` from the materialized columns when no metadata is stored
//! yet (so existing Clips can sync), then overlays whatever metadata exists.
//!
//! The local-edit path (`this_device` + the `apply_*` functions) is what the
//! engine facade calls; `merge_remote_clip_state` / `clips_with_hash` /
//! `video_id_for_hash` are driven by the sync session ([`crate::sync`]) and its
//! mDNS discovery adapter.

use crate::sync::merge::{AbLoopContent, ClipState, Counter, DeviceId, LatestWins, Stamp, UnionSet};
use rusqlite::{params, Connection, OptionalExtension, Result};
use std::collections::{BTreeMap, HashMap};

/// Persist a Clip's mergeable state into the Merge-metadata tables, keeping the
/// materialized read-model columns in step with the reconciled values.
pub fn save_clip_state(conn: &Connection, video_id: i64, state: &ClipState) -> Result<()> {
    save_counter(conn, video_id, "pass", &state.pass_count)?;
    save_drill_counts(conn, video_id, &state.drill_counts)?;
    conn.execute(
        "UPDATE videos SET pass_count = ?1, current_step = ?2 WHERE id = ?3",
        params![
            state.pass_count.value() as i32,
            *state.current_step.value() as i32,
            video_id
        ],
    )?;
    save_register(conn, video_id, "current_step", &state.current_step)?;

    upsert_position(conn, video_id, *state.position.value())?;
    save_register(conn, video_id, "position", &state.position)?;

    save_set(conn, video_id, "needs_work", &state.needs_work, |e| *e as i64)?;
    save_set(conn, video_id, "ab_loops", &state.ab_loops, |e| *e)?;

    // Re-materialize the Needs-work read-model column from the merged set. The
    // OR-set metadata above is the source of truth; the UI reads `line_progress`,
    // so a mark or unmark merged in from a peer has to land in the column too —
    // otherwise a Companion's flag (or its later removal) stays invisible on the
    // desktop. `contains` already resolves add-vs-tombstone by stamp.
    for (cue, _added, _removed) in state.needs_work.entries() {
        crate::db::set_needs_work(conn, video_id, cue, state.needs_work.contains(&cue))?;
    }

    // Re-materialize the A–B loop read-model from the merged set + content
    // sidecar: create a real, playable row for any loop merged in from a peer,
    // and delete any whose membership is now tombstoned. Existing rows are
    // matched by their content hash, so re-syncing the same state is idempotent.
    let existing_keys: HashMap<i64, i64> = crate::db::get_ab_loops_by_video(conn, video_id)?
        .iter()
        .map(|l| (ab_loop_key(l.start_time, l.end_time, l.label.as_deref()), l.id))
        .collect();
    for (key, content) in &state.ab_loop_contents {
        if state.ab_loops.contains(key) && !existing_keys.contains_key(key) {
            crate::db::insert_ab_loop(
                conn,
                video_id,
                content.start_ms as f64 / 1000.0,
                content.end_ms as f64 / 1000.0,
                content.label.as_deref(),
            )?;
        }
    }
    for (key, row_id) in &existing_keys {
        if !state.ab_loops.contains(key) {
            crate::db::delete_ab_loop(conn, *row_id)?;
        }
    }
    Ok(())
}

/// Reconstruct a Clip's mergeable state. `this_device` attributes any values
/// seeded from the materialized columns. Returns `None` only when the Clip row
/// itself does not exist.
pub fn load_clip_state(
    conn: &Connection,
    video_id: i64,
    this_device: &DeviceId,
) -> Result<Option<ClipState>> {
    let exists: i32 = conn.query_row(
        "SELECT COUNT(*) FROM videos WHERE id = ?1",
        [video_id],
        |r| r.get(0),
    )?;
    if exists == 0 {
        return Ok(None);
    }

    // Seed from the materialized read-model, then overlay any stored metadata.
    let mut state = seed_clip_state(conn, video_id, this_device)?;

    let contributions = load_counter_contributions(conn, video_id, "pass")?;
    if !contributions.is_empty() {
        state.pass_count = Counter::from_contributions(contributions);
    }

    // Overlay single-value fields: keep the seeded value, adopt the stored
    // write stamp and origin device.
    let registers = load_registers(conn, video_id)?;
    let has_metadata = !registers.is_empty();
    for (field, stamp, device) in registers {
        match field.as_str() {
            "current_step" => {
                let value = *state.current_step.value();
                state.current_step = LatestWins::new(value, stamp, device);
            }
            "position" => {
                let value = *state.position.value();
                state.position = LatestWins::new(value, stamp, device);
            }
            _ => {}
        }
    }

    // Overlay sets only once this Clip carries stored metadata, so a saved-empty
    // set is honored instead of falling back to a stale read-model seed.
    if has_metadata {
        state.drill_counts = load_drill_counts(conn, video_id)?;
        state.needs_work = load_set(conn, video_id, "needs_work", |e| e as i32)?;
        state.ab_loops = load_set(conn, video_id, "ab_loops", |e| e)?;
    }

    Ok(Some(state))
}

/// Reconcile a `remote` replica of a Clip's state into the local store: load the
/// local state (seeding from the read-model if needed), field-level merge it with
/// `remote`, persist the result, and return it. This is the desktop-side entry
/// point a sync session calls for each Clip.
pub fn merge_remote_clip_state(
    conn: &Connection,
    video_id: i64,
    remote: &ClipState,
    this_device: &DeviceId,
) -> Result<ClipState> {
    let merged = match load_clip_state(conn, video_id, this_device)? {
        Some(local) => local.merge(remote),
        None => remote.clone(),
    };
    save_clip_state(conn, video_id, &merged)?;
    Ok(merged)
}

/// Earn one Pass locally, recording it in both the read-model column and the
/// merge metadata so it survives the next sync.
pub fn apply_pass_increment(conn: &Connection, video_id: i64, device: &DeviceId) -> Result<i32> {
    let new_value = crate::db::increment_pass(conn, video_id)?;
    bump_counter(conn, video_id, "pass", device, 1)?;
    Ok(new_value)
}

/// Add `by` (negative for a manual −) to one device's contribution to a counter.
fn bump_counter(
    conn: &Connection,
    video_id: i64,
    field: &str,
    device: &DeviceId,
    by: i64,
) -> Result<()> {
    let (increments, decrements) = if by >= 0 { (by, 0) } else { (0, -by) };
    conn.execute(
        "INSERT INTO clip_counter_contributions
            (video_id, field, device_id, increments, decrements)
         VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT(video_id, field, device_id) DO UPDATE SET
            increments = increments + ?4,
            decrements = decrements + ?5",
        params![video_id, field, device.as_str(), increments, decrements],
    )?;
    Ok(())
}

/// Drill one line once locally, recording the per-line counter bump so it
/// survives a merge.
pub fn apply_increment_drill(
    conn: &Connection,
    video_id: i64,
    cue_index: i32,
    device: &DeviceId,
) -> Result<i32> {
    let new_count = crate::db::increment_drill(conn, video_id, cue_index)?;
    bump_counter(conn, video_id, &format!("drill:{cue_index}"), device, 1)?;
    Ok(new_count)
}

/// Apply a manual Pass correction (the +/- control), recording the delta in the
/// merge metadata so the correction survives sync.
pub fn apply_set_pass_count(
    conn: &Connection,
    video_id: i64,
    device: &DeviceId,
    target: i32,
) -> Result<()> {
    let target = target.max(0);
    let current = load_clip_state(conn, video_id, device)?
        .map(|s| s.pass_count.value())
        .unwrap_or(0);
    crate::db::set_pass_count(conn, video_id, target)?;
    let delta = target as i64 - current;
    if delta != 0 {
        bump_counter(conn, video_id, "pass", device, delta)?;
    }
    Ok(())
}

/// Set the advisory current Step locally, recording the write stamp and origin
/// device so a merge keeps the later Step.
pub fn apply_set_clip_step(
    conn: &Connection,
    video_id: i64,
    step: i32,
    device: &DeviceId,
    stamp: Stamp,
) -> Result<()> {
    crate::db::set_clip_step(conn, video_id, step)?;
    upsert_register(conn, video_id, "current_step", stamp, device)?;
    Ok(())
}

/// Upsert a single-value field's write stamp and origin device.
fn upsert_register(
    conn: &Connection,
    video_id: i64,
    field: &str,
    stamp: Stamp,
    device: &DeviceId,
) -> Result<()> {
    conn.execute(
        "INSERT INTO clip_register_meta (video_id, field, stamp, device_id)
         VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(video_id, field) DO UPDATE SET stamp = ?3, device_id = ?4",
        params![video_id, field, stamp, device.as_str()],
    )?;
    Ok(())
}

/// Mark / unmark a Needs-work line locally, recording the add or remove stamp as
/// an OR-set tombstone so the change survives a merge with a stale replica.
pub fn apply_set_needs_work(
    conn: &Connection,
    video_id: i64,
    cue_index: i32,
    needs_work: bool,
    stamp: Stamp,
) -> Result<()> {
    crate::db::set_needs_work(conn, video_id, cue_index, needs_work)?;
    let stamp_column = if needs_work { "added_stamp" } else { "removed_stamp" };
    upsert_set_member(conn, video_id, "needs_work", cue_index as i64, stamp_column, stamp)
}

/// Stamp one element's add or remove in a set's OR-set metadata, keeping the
/// latest stamp on that side. `stamp_column` is a fixed `"added_stamp"` /
/// `"removed_stamp"` literal, never user input.
fn upsert_set_member(
    conn: &Connection,
    video_id: i64,
    set_name: &str,
    element: i64,
    stamp_column: &str,
    stamp: Stamp,
) -> Result<()> {
    let sql = format!(
        "INSERT INTO clip_set_members (video_id, set_name, element, {col})
         VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(video_id, set_name, element) DO UPDATE SET
            {col} = max(coalesce({col}, ?4), ?4)",
        col = stamp_column
    );
    conn.execute(&sql, params![video_id, set_name, element, stamp])?;
    Ok(())
}

/// Persist playback progress locally, recording the position write's stamp and
/// origin device so a merge keeps the later position.
pub fn apply_save_progress(
    conn: &Connection,
    video_id: i64,
    position_seconds: f64,
    playback_rate: f64,
    last_position: i64,
    device: &DeviceId,
    stamp: Stamp,
) -> Result<()> {
    crate::db::upsert_watch_progress(
        conn,
        video_id,
        position_seconds,
        playback_rate,
        last_position,
    )?;
    upsert_register(conn, video_id, "position", stamp, device)?;
    Ok(())
}

/// This install's stable device id, used to attribute local writes. Generated
/// once and persisted in `settings` so it is the same on every later call.
pub fn this_device(conn: &Connection) -> Result<DeviceId> {
    if let Some(id) = crate::db::get_setting(conn, "device_id")? {
        return Ok(DeviceId::new(id));
    }
    let id = generate_device_id();
    crate::db::set_setting(conn, "device_id", &id)?;
    Ok(DeviceId::new(id))
}

/// Stamp a Clip's cross-device content hash — the stable identity the sync
/// session pairs Clips by. Computed once from the video file (at import / Mirror
/// time) and persisted, so the session loop never has to touch the file.
pub fn set_content_hash(conn: &Connection, video_id: i64, hash: &str) -> Result<()> {
    conn.execute(
        "UPDATE videos SET content_hash = ?1 WHERE id = ?2",
        params![hash, video_id],
    )?;
    Ok(())
}

/// Every Clip that carries a content hash, as `(hash, video_id)` — the Clips
/// eligible to sync. Clips without a hash are skipped until one is computed.
pub fn clips_with_hash(conn: &Connection) -> Result<Vec<(String, i64)>> {
    let mut stmt = conn.prepare(
        "SELECT content_hash, id FROM videos
         WHERE content_hash IS NOT NULL ORDER BY id",
    )?;
    let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
    rows.collect()
}

/// The local Clip that shares `hash` with a peer, if any. `None` means the peer
/// holds a Clip not Mirrored here yet — the Mirror, not state sync, brings it in.
pub fn video_id_for_hash(conn: &Connection, hash: &str) -> Result<Option<i64>> {
    conn.query_row(
        "SELECT id FROM videos WHERE content_hash = ?1",
        [hash],
        |r| r.get(0),
    )
    .optional()
}

/// A Clip's `(file_path, file_name)` — the source path the Mirror reads its
/// video bytes from, and the display name to carry to the peer.
pub fn clip_file(conn: &Connection, video_id: i64) -> Result<(String, String)> {
    conn.query_row(
        "SELECT file_path, file_name FROM videos WHERE id = ?1",
        [video_id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )
}

fn generate_device_id() -> String {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("desktop-{nanos}")
}

/// Wall-clock milliseconds since the Unix epoch, for stamping local writes from
/// the command layer (`apply_*` take the stamp as a parameter so tests stay
/// deterministic).
pub fn now_stamp() -> Stamp {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as Stamp)
        .unwrap_or(0)
}

/// A cross-device-stable identity for an A–B loop, derived from its content
/// (start/end quantized to milliseconds, plus label) rather than its per-device
/// autoincrement row id — so the same loop saved on two devices is one set
/// element, not two that collide by coincident id.
fn ab_loop_key(start_time: f64, end_time: f64, label: Option<&str>) -> i64 {
    // FNV-1a over the quantized content — an explicit, stable hash (not
    // `DefaultHasher`, whose output may drift across std versions).
    let start_ms = (start_time * 1000.0).round() as i64;
    let end_ms = (end_time * 1000.0).round() as i64;
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for chunk in [start_ms.to_le_bytes(), end_ms.to_le_bytes()] {
        for byte in chunk {
            hash ^= byte as u64;
            hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
        }
    }
    if let Some(label) = label {
        for &byte in label.as_bytes() {
            hash ^= byte as u64;
            hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
        }
    }
    hash as i64
}

/// Save an A–B loop locally, recording its content-keyed membership so the loop
/// survives a merge.
pub fn apply_insert_ab_loop(
    conn: &Connection,
    video_id: i64,
    start_time: f64,
    end_time: f64,
    label: Option<&str>,
    stamp: Stamp,
) -> Result<i64> {
    let id = crate::db::insert_ab_loop(conn, video_id, start_time, end_time, label)?;
    let key = ab_loop_key(start_time, end_time, label);
    upsert_set_member(conn, video_id, "ab_loops", key, "added_stamp", stamp)?;
    Ok(id)
}

/// Delete an A–B loop locally, recording a tombstone so the removal survives a
/// merge with a replica that still shows the loop.
pub fn apply_delete_ab_loop(conn: &Connection, loop_id: i64, stamp: Stamp) -> Result<()> {
    // Read the loop's content (and its Clip) before deleting, to compute the
    // same stable key the metadata is tracked under.
    let row: Option<(i64, f64, f64, Option<String>)> = conn
        .query_row(
            "SELECT video_id, start_time, end_time, label FROM ab_loops WHERE id = ?1",
            [loop_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?;
    crate::db::delete_ab_loop(conn, loop_id)?;
    if let Some((video_id, start, end, label)) = row {
        let key = ab_loop_key(start, end, label.as_deref());
        upsert_set_member(conn, video_id, "ab_loops", key, "removed_stamp", stamp)?;
    }
    Ok(())
}

/// Build a `ClipState` from the materialized columns alone, attributing every
/// value to `this_device`. Used for Clips that predate the Merge metadata so
/// they can start syncing without losing the progress already on disk.
fn seed_clip_state(
    conn: &Connection,
    video_id: i64,
    this_device: &DeviceId,
) -> Result<ClipState> {
    let (pass_count, current_step): (i32, i32) = conn.query_row(
        "SELECT pass_count, current_step FROM videos WHERE id = ?1",
        [video_id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let position: f64 = conn
        .query_row(
            "SELECT position_seconds FROM watch_progress WHERE video_id = ?1",
            [video_id],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(0.0);

    let mut state = ClipState::new(this_device.clone(), 0);
    if pass_count != 0 {
        state.pass_count.bump(this_device, pass_count as i64);
    }
    state.current_step = LatestWins::new(current_step as u8, 0, this_device.clone());
    state.position = LatestWins::new(position, 0, this_device.clone());

    let needs_work: Vec<i32> = conn
        .prepare("SELECT cue_index FROM line_progress WHERE video_id = ?1 AND needs_work = 1")?
        .query_map([video_id], |r| r.get(0))?
        .collect::<Result<_>>()?;
    for cue in needs_work {
        state.needs_work.add(cue, 0);
    }

    let ab_loops: Vec<(f64, f64, Option<String>)> = conn
        .prepare("SELECT start_time, end_time, label FROM ab_loops WHERE video_id = ?1")?
        .query_map([video_id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<Result<_>>()?;
    for (start, end, label) in ab_loops {
        let key = ab_loop_key(start, end, label.as_deref());
        state.ab_loops.add(key, 0);
        // Carry the loop's content alongside its identity so a merge can hand the
        // start/end/label back to the read-model (and to a peer over the wire).
        state.ab_loop_contents.insert(
            key,
            AbLoopContent {
                start_ms: (start * 1000.0).round() as i64,
                end_ms: (end * 1000.0).round() as i64,
                label,
            },
        );
    }

    let drills: Vec<(i32, i32)> = conn
        .prepare(
            "SELECT cue_index, drill_count FROM line_progress
             WHERE video_id = ?1 AND drill_count > 0",
        )?
        .query_map([video_id], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_>>()?;
    for (cue, count) in drills {
        state
            .drill_counts
            .entry(cue)
            .or_default()
            .bump(this_device, count as i64);
    }

    Ok(state)
}

/// Replace one counter field's per-device contributions wholesale.
fn save_counter(conn: &Connection, video_id: i64, field: &str, counter: &Counter) -> Result<()> {
    conn.execute(
        "DELETE FROM clip_counter_contributions WHERE video_id = ?1 AND field = ?2",
        params![video_id, field],
    )?;
    for (device, increments, decrements) in counter.contributions() {
        conn.execute(
            "INSERT INTO clip_counter_contributions
                (video_id, field, device_id, increments, decrements)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![video_id, field, device.as_str(), increments, decrements],
        )?;
    }
    Ok(())
}

fn load_counter_contributions(
    conn: &Connection,
    video_id: i64,
    field: &str,
) -> Result<Vec<(DeviceId, i64, i64)>> {
    let mut stmt = conn.prepare(
        "SELECT device_id, increments, decrements FROM clip_counter_contributions
         WHERE video_id = ?1 AND field = ?2",
    )?;
    let rows = stmt.query_map(params![video_id, field], |r| {
        let device: String = r.get(0)?;
        Ok((DeviceId::new(device), r.get(1)?, r.get(2)?))
    })?;
    rows.collect()
}

/// Replace a Clip's per-line Drill counters wholesale, one counter field per cue
/// (`drill:<cue>`), sharing the counter-contributions table with the Pass count.
fn save_drill_counts(
    conn: &Connection,
    video_id: i64,
    drill_counts: &BTreeMap<i32, Counter>,
) -> Result<()> {
    conn.execute(
        "DELETE FROM clip_counter_contributions WHERE video_id = ?1 AND field LIKE 'drill:%'",
        [video_id],
    )?;
    for (cue, counter) in drill_counts {
        save_counter(conn, video_id, &format!("drill:{cue}"), counter)?;
    }
    Ok(())
}

fn load_drill_counts(conn: &Connection, video_id: i64) -> Result<BTreeMap<i32, Counter>> {
    let fields: Vec<String> = conn
        .prepare(
            "SELECT DISTINCT field FROM clip_counter_contributions
             WHERE video_id = ?1 AND field LIKE 'drill:%'",
        )?
        .query_map([video_id], |r| r.get(0))?
        .collect::<Result<_>>()?;
    let mut out = BTreeMap::new();
    for field in fields {
        if let Some(cue) = field.strip_prefix("drill:").and_then(|s| s.parse::<i32>().ok()) {
            let contributions = load_counter_contributions(conn, video_id, &field)?;
            out.insert(cue, Counter::from_contributions(contributions));
        }
    }
    Ok(out)
}

/// Upsert a single-value field's write stamp and origin device.
fn save_register<T: Clone>(
    conn: &Connection,
    video_id: i64,
    field: &str,
    register: &LatestWins<T>,
) -> Result<()> {
    upsert_register(conn, video_id, field, register.stamp(), register.device())
}

fn load_registers(conn: &Connection, video_id: i64) -> Result<Vec<(String, Stamp, DeviceId)>> {
    let mut stmt = conn
        .prepare("SELECT field, stamp, device_id FROM clip_register_meta WHERE video_id = ?1")?;
    let rows = stmt.query_map([video_id], |r| {
        let field: String = r.get(0)?;
        let stamp: Stamp = r.get(1)?;
        let device: String = r.get(2)?;
        Ok((field, stamp, DeviceId::new(device)))
    })?;
    rows.collect()
}

/// Materialize the playback position into the read-model, preserving the
/// existing playback rate.
fn upsert_position(conn: &Connection, video_id: i64, position: f64) -> Result<()> {
    conn.execute(
        "INSERT INTO watch_progress (video_id, position_seconds) VALUES (?1, ?2)
         ON CONFLICT(video_id) DO UPDATE SET position_seconds = ?2",
        params![video_id, position],
    )?;
    Ok(())
}

/// Replace one set field's members and tombstones wholesale.
fn save_set<T: Ord + Clone>(
    conn: &Connection,
    video_id: i64,
    set_name: &str,
    set: &UnionSet<T>,
    to_element: impl Fn(&T) -> i64,
) -> Result<()> {
    conn.execute(
        "DELETE FROM clip_set_members WHERE video_id = ?1 AND set_name = ?2",
        params![video_id, set_name],
    )?;
    for (element, added, removed) in set.entries() {
        conn.execute(
            "INSERT INTO clip_set_members
                (video_id, set_name, element, added_stamp, removed_stamp)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![video_id, set_name, to_element(&element), added, removed],
        )?;
    }
    Ok(())
}

fn load_set<T: Ord + Clone>(
    conn: &Connection,
    video_id: i64,
    set_name: &str,
    from_element: impl Fn(i64) -> T,
) -> Result<UnionSet<T>> {
    let mut stmt = conn.prepare(
        "SELECT element, added_stamp, removed_stamp FROM clip_set_members
         WHERE video_id = ?1 AND set_name = ?2",
    )?;
    let rows = stmt.query_map(params![video_id, set_name], |r| {
        let element: i64 = r.get(0)?;
        let added: Option<Stamp> = r.get(1)?;
        let removed: Option<Stamp> = r.get(2)?;
        Ok((from_element(element), added, removed))
    })?;
    let entries: Vec<_> = rows.collect::<Result<_>>()?;
    Ok(UnionSet::from_entries(entries))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::insert_video;
    use crate::db::migrations::run_migrations;
    use rusqlite::Connection;

    fn test_db() -> Connection {
        let conn = Connection::open_in_memory().unwrap();
        run_migrations(&conn).unwrap();
        conn
    }

    #[test]
    fn pass_count_round_trips_through_the_database() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // A Pass counter with contributions from two devices (net 15).
        let mut state = ClipState::new(desktop.clone(), 0);
        state.pass_count.bump(&desktop, 12);
        state.pass_count.bump(&phone, 3);

        save_clip_state(&conn, vid, &state).unwrap();
        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();

        // Both the net value and the per-device breakdown survive the round trip.
        assert_eq!(loaded.pass_count.value(), 15);
        assert_eq!(loaded.pass_count, state.pass_count);
    }

    #[test]
    fn load_seeds_pass_count_from_the_legacy_column_when_no_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        // A pre-003 Clip: Passes earned the old way, straight into the column,
        // with no merge metadata recorded.
        crate::db::set_pass_count(&conn, vid, 7).unwrap();

        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();

        // Seeded from the column and attributed to this device, so it can sync.
        assert_eq!(loaded.pass_count.value(), 7);
    }

    #[test]
    fn step_and_position_round_trip_with_stamp_and_device() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        let mut state = ClipState::new(desktop.clone(), 0);
        state.current_step = LatestWins::new(4, 200, phone.clone());
        state.position = LatestWins::new(42.5, 300, desktop.clone());

        save_clip_state(&conn, vid, &state).unwrap();
        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();

        // Value, stamp, and origin device all survive for both fields.
        assert_eq!(loaded.current_step, state.current_step);
        assert_eq!(loaded.position, state.position);
    }

    #[test]
    fn sets_round_trip_with_tombstones() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        let mut state = ClipState::new(desktop.clone(), 0);
        // Needs-work: line 3 marked; line 5 marked then unmarked (a tombstone).
        state.needs_work.add(3, 100);
        state.needs_work.add(5, 100);
        state.needs_work.remove(5, 200);
        // A saved A–B loop.
        state.ab_loops.add(9, 150);

        save_clip_state(&conn, vid, &state).unwrap();
        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();

        assert!(loaded.needs_work.contains(&3));
        assert!(!loaded.needs_work.contains(&5)); // the tombstone survived
        assert!(loaded.ab_loops.contains(&9));
        // Full structural fidelity, including the add/remove stamps.
        assert_eq!(loaded.needs_work, state.needs_work);
        assert_eq!(loaded.ab_loops, state.ab_loops);
    }

    #[test]
    fn load_seeds_sets_from_legacy_rows_when_no_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        // Pre-003 marks made the old way: a Needs-work line and a saved A–B loop.
        crate::db::set_needs_work(&conn, vid, 4, true).unwrap();
        crate::db::insert_ab_loop(&conn, vid, 10.0, 20.0, None).unwrap();

        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();

        assert!(loaded.needs_work.contains(&4));
        // A–B loops seed keyed by content (start/end/label), not the row id.
        assert!(loaded.ab_loops.contains(&ab_loop_key(10.0, 20.0, None)));
    }

    #[test]
    fn merging_a_remote_adds_its_passes_on_disk() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // Local desktop state: 10 Passes earned here, already persisted.
        let mut local = ClipState::new(desktop.clone(), 0);
        local.pass_count.bump(&desktop, 10);
        save_clip_state(&conn, vid, &local).unwrap();

        // The Companion returns from a commute with 3 more Passes.
        let mut remote = ClipState::new(phone.clone(), 0);
        remote.pass_count.bump(&phone, 3);

        let merged = merge_remote_clip_state(&conn, vid, &remote, &desktop).unwrap();

        // Increments add, both in the returned state and on disk.
        assert_eq!(merged.pass_count.value(), 13);
        let reloaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert_eq!(reloaded.pass_count.value(), 13);
    }

    #[test]
    fn re_merging_the_same_remote_does_not_double_count() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        let mut local = ClipState::new(desktop.clone(), 0);
        local.pass_count.bump(&desktop, 10);
        save_clip_state(&conn, vid, &local).unwrap();

        let mut remote = ClipState::new(phone.clone(), 0);
        remote.pass_count.bump(&phone, 3);

        // Two sync passes carrying the same commute state (e.g. one WiFi join).
        merge_remote_clip_state(&conn, vid, &remote, &desktop).unwrap();
        let twice = merge_remote_clip_state(&conn, vid, &remote, &desktop).unwrap();

        // Still 13 — the phone's +3 is counted once, not twice.
        assert_eq!(twice.pass_count.value(), 13);
        let reloaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert_eq!(reloaded.pass_count.value(), 13);
    }

    #[test]
    fn a_local_pass_increment_is_not_lost_after_the_clip_has_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        // The Clip has already synced once, so it carries merge metadata.
        let mut state = ClipState::new(desktop.clone(), 0);
        state.pass_count.bump(&desktop, 10);
        save_clip_state(&conn, vid, &state).unwrap();

        // A Pass earned locally through the metadata-aware path.
        apply_pass_increment(&conn, vid, &desktop).unwrap();

        // The +1 survives a reload — the stored metadata reflects it rather than
        // overwriting it back to 10.
        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert_eq!(loaded.pass_count.value(), 11);
    }

    #[test]
    fn a_manual_pass_correction_is_recorded_in_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        let mut state = ClipState::new(desktop.clone(), 0);
        state.pass_count.bump(&desktop, 10);
        save_clip_state(&conn, vid, &state).unwrap();

        // The learner corrects the count down to 8 via the +/- control.
        apply_set_pass_count(&conn, vid, &desktop, 8).unwrap();

        // The correction is in the metadata, so a reload reads 8, not 10.
        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert_eq!(loaded.pass_count.value(), 8);
    }

    #[test]
    fn setting_the_step_records_register_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        // Clip with metadata already on disk.
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();

        // Advance the Step to 4 at stamp 500.
        apply_set_clip_step(&conn, vid, 4, &desktop, 500).unwrap();

        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert_eq!(*loaded.current_step.value(), 4);
        assert_eq!(loaded.current_step.stamp(), 500); // the write stamp was recorded
    }

    #[test]
    fn marking_and_unmarking_needs_work_records_set_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        // Clip with metadata, so loads trust the set metadata over the read-model.
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();

        apply_set_needs_work(&conn, vid, 3, true, 100).unwrap();
        apply_set_needs_work(&conn, vid, 5, true, 100).unwrap();
        apply_set_needs_work(&conn, vid, 5, false, 200).unwrap();

        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert!(loaded.needs_work.contains(&3));
        assert!(!loaded.needs_work.contains(&5)); // the unmark was recorded as a tombstone
    }

    #[test]
    fn merging_a_remote_needs_work_mark_shows_in_the_read_model() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // Local Clip carries metadata but no marks; nothing flagged in the UI yet.
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();

        // The Companion returns from a commute having flagged line 5.
        let mut remote = ClipState::new(phone.clone(), 0);
        remote.needs_work.add(5, 100);

        merge_remote_clip_state(&conn, vid, &remote, &desktop).unwrap();

        // The merged mark must surface in the read-model the UI renders from
        // (line_progress) — not only in the merge metadata.
        let lines = crate::db::get_line_progress(&conn, vid).unwrap();
        let line5 = lines
            .iter()
            .find(|l| l.cue_index == 5)
            .expect("a line_progress row for the merged-in mark");
        assert!(
            line5.needs_work,
            "a remote needs-work mark must materialize in the read-model column"
        );
    }

    #[test]
    fn merging_a_remote_unmark_clears_it_from_the_read_model() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // Locally line 5 is flagged — both the column and the merge metadata.
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();
        apply_set_needs_work(&conn, vid, 5, true, 100).unwrap();

        // The Companion later unmarked the same line at a higher stamp.
        let mut remote = ClipState::new(phone.clone(), 0);
        remote.needs_work.add(5, 100);
        remote.needs_work.remove(5, 200);

        merge_remote_clip_state(&conn, vid, &remote, &desktop).unwrap();

        // The later unmark wins in the read-model too — the column clears.
        let lines = crate::db::get_line_progress(&conn, vid).unwrap();
        let still_flagged = lines.iter().any(|l| l.cue_index == 5 && l.needs_work);
        assert!(
            !still_flagged,
            "a remote unmark must clear the read-model column, not just the metadata"
        );
    }

    #[test]
    fn this_device_provisions_and_persists_a_stable_id() {
        let conn = test_db();

        let first = this_device(&conn).unwrap();

        // Persisted under the device_id setting...
        assert_eq!(
            crate::db::get_setting(&conn, "device_id").unwrap(),
            Some(first.as_str().to_string())
        );
        // ...and the same on the next call.
        let second = this_device(&conn).unwrap();
        assert_eq!(first, second);
    }

    #[test]
    fn saving_progress_records_position_register_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        // Clip with metadata already on disk.
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();

        // Local playback reaches 42.5s at stamp 500.
        apply_save_progress(&conn, vid, 42.5, 1.0, 42_500, &desktop, 500).unwrap();

        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert_eq!(*loaded.position.value(), 42.5);
        assert_eq!(loaded.position.stamp(), 500); // the write stamp was recorded
    }

    #[test]
    fn ab_loop_key_is_content_derived_and_stable() {
        // Same content → same key (so two devices agree on identity).
        assert_eq!(
            ab_loop_key(12.0, 15.5, Some("hook")),
            ab_loop_key(12.0, 15.5, Some("hook")),
        );
        // Different end, or different label → different key.
        assert_ne!(
            ab_loop_key(12.0, 15.5, Some("hook")),
            ab_loop_key(12.0, 16.0, Some("hook")),
        );
        assert_ne!(
            ab_loop_key(12.0, 15.5, Some("hook")),
            ab_loop_key(12.0, 15.5, None),
        );
    }

    #[test]
    fn saving_an_ab_loop_records_set_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();

        apply_insert_ab_loop(&conn, vid, 12.0, 15.5, Some("hook"), 100).unwrap();

        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert!(loaded.ab_loops.contains(&ab_loop_key(12.0, 15.5, Some("hook"))));
    }

    #[test]
    fn merging_a_remote_ab_loop_materializes_a_playable_row() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // Local Clip carries metadata but no saved loops.
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();

        // The Companion saved an A–B loop on the commute — membership AND content.
        let mut remote = ClipState::new(phone.clone(), 0);
        let key = ab_loop_key(12.0, 15.5, Some("hook"));
        remote.ab_loops.add(key, 100);
        remote.ab_loop_contents.insert(
            key,
            AbLoopContent { start_ms: 12_000, end_ms: 15_500, label: Some("hook".into()) },
        );

        merge_remote_clip_state(&conn, vid, &remote, &desktop).unwrap();

        // The desktop now has a real, playable loop row with the right content.
        let loops = crate::db::get_ab_loops_by_video(&conn, vid).unwrap();
        assert_eq!(loops.len(), 1);
        assert_eq!(loops[0].start_time, 12.0);
        assert_eq!(loops[0].end_time, 15.5);
        assert_eq!(loops[0].label, Some("hook".to_string()));
    }

    #[test]
    fn re_merging_a_remote_ab_loop_does_not_duplicate_the_row() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();

        let mut remote = ClipState::new(phone.clone(), 0);
        let key = ab_loop_key(12.0, 15.5, Some("hook"));
        remote.ab_loops.add(key, 100);
        remote.ab_loop_contents.insert(
            key,
            AbLoopContent { start_ms: 12_000, end_ms: 15_500, label: Some("hook".into()) },
        );

        // Two sync passes carrying the same loop (e.g. one WiFi reunion).
        merge_remote_clip_state(&conn, vid, &remote, &desktop).unwrap();
        merge_remote_clip_state(&conn, vid, &remote, &desktop).unwrap();

        // The loop materializes once, not twice.
        let loops = crate::db::get_ab_loops_by_video(&conn, vid).unwrap();
        assert_eq!(loops.len(), 1);
    }

    #[test]
    fn merging_a_remote_ab_loop_deletion_removes_the_local_row() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // A loop saved locally — a real row plus its OR-set metadata.
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();
        apply_insert_ab_loop(&conn, vid, 12.0, 15.5, Some("hook"), 100).unwrap();

        // The Companion deleted that same loop later, on the commute.
        let key = ab_loop_key(12.0, 15.5, Some("hook"));
        let mut remote = ClipState::new(phone.clone(), 0);
        remote.ab_loops.add(key, 100);
        remote.ab_loops.remove(key, 200);
        remote.ab_loop_contents.insert(
            key,
            AbLoopContent { start_ms: 12_000, end_ms: 15_500, label: Some("hook".into()) },
        );

        merge_remote_clip_state(&conn, vid, &remote, &desktop).unwrap();

        // The remote deletion wins in the read-model: the real row is gone.
        let loops = crate::db::get_ab_loops_by_video(&conn, vid).unwrap();
        assert!(loops.is_empty());
    }

    #[test]
    fn deleting_an_ab_loop_records_a_tombstone() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");
        save_clip_state(&conn, vid, &ClipState::new(desktop.clone(), 0)).unwrap();

        let id = apply_insert_ab_loop(&conn, vid, 12.0, 15.5, Some("hook"), 100).unwrap();
        apply_delete_ab_loop(&conn, id, 200).unwrap();

        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        // The unsaved loop stays gone — the removal was recorded as a tombstone.
        assert!(!loaded.ab_loops.contains(&ab_loop_key(12.0, 15.5, Some("hook"))));
    }

    #[test]
    fn drill_counts_round_trip_through_the_database() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        let mut state = ClipState::new(desktop.clone(), 0);
        state.drill_counts.entry(3).or_default().bump(&desktop, 4);
        state.drill_counts.entry(7).or_default().bump(&desktop, 2);

        save_clip_state(&conn, vid, &state).unwrap();
        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();

        assert_eq!(loaded.drill_counts.get(&3).map(|c| c.value()), Some(4));
        assert_eq!(loaded.drill_counts.get(&7).map(|c| c.value()), Some(2));
    }

    #[test]
    fn load_seeds_drill_counts_from_legacy_rows_when_no_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        // Pre-003 drilling the old way: line 3 drilled 5 times.
        for _ in 0..5 {
            crate::db::increment_drill(&conn, vid, 3).unwrap();
        }

        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert_eq!(loaded.drill_counts.get(&3).map(|c| c.value()), Some(5));
    }

    #[test]
    fn a_local_drill_is_not_lost_after_the_clip_has_metadata() {
        let conn = test_db();
        let vid = insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let desktop = DeviceId::new("desktop");

        // Clip with metadata; line 3 already drilled 4× (recorded in metadata).
        let mut state = ClipState::new(desktop.clone(), 0);
        state.drill_counts.entry(3).or_default().bump(&desktop, 4);
        save_clip_state(&conn, vid, &state).unwrap();

        // One more drill through the metadata-aware path.
        apply_increment_drill(&conn, vid, 3, &desktop).unwrap();

        let loaded = load_clip_state(&conn, vid, &desktop).unwrap().unwrap();
        assert_eq!(loaded.drill_counts.get(&3).map(|c| c.value()), Some(5));
    }
}
