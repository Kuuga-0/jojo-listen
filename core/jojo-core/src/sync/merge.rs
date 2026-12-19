//! Field-level Merge (ADR-0003): reconcile one Clip's state when **both** the
//! desktop and the Companion changed it, field-by-field —
//!
//!   - counting fields (Pass count, Drill count) **add** their increments,
//!   - single-value fields (current Step, position) take the **later write**,
//!   - set fields (Needs-work, A–B loops) take the **union**.
//!
//! `merge` is commutative and idempotent, so device-to-device sync is safe
//! regardless of which side initiates it or how often. The functions here are
//! pure: they never read the clock — write timestamps are data carried in the
//! inputs (the caller stamps a write when it happens), which keeps merges
//! deterministic and fully testable.

use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// Identifies the device that made a write. Used to attribute a [`Counter`]'s
/// increments — so two devices that both advanced a count **add** rather than
/// overwrite — and (later) to break ties when two single-value writes share a
/// timestamp.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(transparent)]
pub struct DeviceId(String);

impl DeviceId {
    pub fn new(id: impl Into<String>) -> Self {
        DeviceId(id.into())
    }

    /// The id as a string, for persistence.
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// A counting field — Pass count or per-line Drill count. Each device's net
/// contribution is tracked separately, so reconciling two replicas that both
/// advanced the count **sums** their increments instead of overwriting to one
/// side (the ADR-0001 "must keep accruing, never overwrite" guarantee).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Counter {
    /// Each device's total of positive bumps (grow-only).
    increments: BTreeMap<DeviceId, i64>,
    /// Each device's total of negative bumps, as positive magnitudes (grow-only).
    /// Kept separate from `increments` so a manual − is itself a monotonic
    /// fact: merging never has to "lose" a decrement to win a race.
    decrements: BTreeMap<DeviceId, i64>,
}

impl Counter {
    /// Record a change of `by` attributed to `device` (negative for a manual −).
    pub fn bump(&mut self, device: &DeviceId, by: i64) {
        let tally = if by >= 0 {
            &mut self.increments
        } else {
            &mut self.decrements
        };
        *tally.entry(device.clone()).or_insert(0) += by.abs();
    }

    /// The current count: every device's increments minus its decrements.
    pub fn value(&self) -> i64 {
        let sum = |m: &BTreeMap<DeviceId, i64>| -> i64 { m.values().sum() };
        sum(&self.increments) - sum(&self.decrements)
    }

    /// Reconcile with another replica. Both tallies are grow-only, so the join
    /// is each device's larger total per tally — making `merge` commutative,
    /// idempotent, and order-independent (deterministic regardless of sync order).
    pub fn merge(&self, other: &Counter) -> Counter {
        Counter {
            increments: merge_max(&self.increments, &other.increments),
            decrements: merge_max(&self.decrements, &other.decrements),
        }
    }

    /// Each contributing device's `(increments, decrements)`, for persistence.
    pub fn contributions(&self) -> Vec<(DeviceId, i64, i64)> {
        let mut devices: BTreeSet<&DeviceId> = self.increments.keys().collect();
        devices.extend(self.decrements.keys());
        devices
            .into_iter()
            .map(|d| {
                (
                    d.clone(),
                    self.increments.get(d).copied().unwrap_or(0),
                    self.decrements.get(d).copied().unwrap_or(0),
                )
            })
            .collect()
    }

    /// Rebuild a counter from stored per-device `(increments, decrements)`.
    pub fn from_contributions(items: impl IntoIterator<Item = (DeviceId, i64, i64)>) -> Counter {
        let mut increments = BTreeMap::new();
        let mut decrements = BTreeMap::new();
        for (device, inc, dec) in items {
            if inc != 0 {
                increments.insert(device.clone(), inc);
            }
            if dec != 0 {
                decrements.insert(device, dec);
            }
        }
        Counter {
            increments,
            decrements,
        }
    }
}

/// Join two per-key tallies by keeping each key's larger value — the shared
/// building block behind [`Counter`] (per-device counts) and [`UnionSet`]
/// (per-member stamps). A per-key max is a semilattice join, which is exactly
/// what makes every `merge` in this module commutative, idempotent, and
/// independent of sync order.
fn merge_max<K: Ord + Clone>(a: &BTreeMap<K, i64>, b: &BTreeMap<K, i64>) -> BTreeMap<K, i64> {
    let mut out = a.clone();
    for (key, &n) in b {
        let slot = out.entry(key.clone()).or_insert(n);
        *slot = (*slot).max(n);
    }
    out
}

/// Merge two per-line Drill maps line by line — each line's counter adds.
fn merge_drill_counts(
    a: &BTreeMap<i32, Counter>,
    b: &BTreeMap<i32, Counter>,
) -> BTreeMap<i32, Counter> {
    let mut out = a.clone();
    for (cue, counter) in b {
        let merged = match out.get(cue) {
            Some(existing) => existing.merge(counter),
            None => counter.clone(),
        };
        out.insert(*cue, merged);
    }
    out
}

/// A wall-clock or logical timestamp attached to a write. Supplied by the
/// caller — the merge layer never reads the clock — so merges stay deterministic.
pub type Stamp = i64;

/// A single-value field — current Step or playback position. On merge the
/// **later write wins**; the timestamp and origin device travel with the value
/// so the winner is decided from the inputs alone.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LatestWins<T> {
    value: T,
    at: Stamp,
    by: DeviceId,
}

impl<T: Clone> LatestWins<T> {
    pub fn new(value: T, at: Stamp, by: DeviceId) -> Self {
        LatestWins { value, at, by }
    }

    /// The current value.
    pub fn value(&self) -> &T {
        &self.value
    }

    /// The write timestamp, for persistence.
    pub fn stamp(&self) -> Stamp {
        self.at
    }

    /// The device that made the write, for persistence.
    pub fn device(&self) -> &DeviceId {
        &self.by
    }

    /// Reconcile with another replica, keeping the later write. Equal stamps
    /// (clock skew) are broken by the higher device id, so both sides pick the
    /// same winner regardless of merge order.
    pub fn merge(&self, other: &Self) -> Self {
        let other_wins =
            other.at > self.at || (other.at == self.at && other.by > self.by);
        if other_wins {
            other.clone()
        } else {
            self.clone()
        }
    }
}

/// A set field — the Needs-work list or the saved A–B loops. Merges by
/// **union**: a mark made on either device is kept. Each member carries the
/// stamp of its latest add, so a later removal can be made to stick without a
/// stale replica resurrecting it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct UnionSet<T: Ord + Clone> {
    added: BTreeMap<T, Stamp>,
    removed: BTreeMap<T, Stamp>,
}

impl<T: Ord + Clone> Default for UnionSet<T> {
    fn default() -> Self {
        UnionSet {
            added: BTreeMap::new(),
            removed: BTreeMap::new(),
        }
    }
}

impl<T: Ord + Clone> UnionSet<T> {
    /// Mark `elem` as a member, as of `at`.
    pub fn add(&mut self, elem: T, at: Stamp) {
        let slot = self.added.entry(elem).or_insert(at);
        *slot = (*slot).max(at);
    }

    /// Unmark `elem`, as of `at`. Recorded as a tombstone so the removal
    /// survives a later merge with a replica that still shows the mark.
    pub fn remove(&mut self, elem: T, at: Stamp) {
        let slot = self.removed.entry(elem).or_insert(at);
        *slot = (*slot).max(at);
    }

    /// Whether `elem` is currently a member: it must have been added at least
    /// as recently as it was last removed (so a re-mark after an unmark wins).
    pub fn contains(&self, elem: &T) -> bool {
        match (self.added.get(elem), self.removed.get(elem)) {
            (Some(added), Some(removed)) => added >= removed,
            (Some(_), None) => true,
            _ => false,
        }
    }

    /// Reconcile with another replica by unioning members and tombstones.
    pub fn merge(&self, other: &Self) -> Self {
        UnionSet {
            added: merge_max(&self.added, &other.added),
            removed: merge_max(&self.removed, &other.removed),
        }
    }

    /// Every element ever touched, as `(element, added_stamp, removed_stamp)`,
    /// for persistence.
    pub fn entries(&self) -> Vec<(T, Option<Stamp>, Option<Stamp>)> {
        let mut elements: BTreeSet<&T> = self.added.keys().collect();
        elements.extend(self.removed.keys());
        elements
            .into_iter()
            .map(|e| {
                (
                    e.clone(),
                    self.added.get(e).copied(),
                    self.removed.get(e).copied(),
                )
            })
            .collect()
    }

    /// Rebuild a set from stored `(element, added_stamp, removed_stamp)` rows.
    pub fn from_entries(items: impl IntoIterator<Item = (T, Option<Stamp>, Option<Stamp>)>) -> Self {
        let mut added = BTreeMap::new();
        let mut removed = BTreeMap::new();
        for (element, add, remove) in items {
            if let Some(add) = add {
                added.insert(element.clone(), add);
            }
            if let Some(remove) = remove {
                removed.insert(element, remove);
            }
        }
        UnionSet { added, removed }
    }
}

/// The content of one saved A–B loop, carried alongside the [`UnionSet`] of loop
/// identities so a loop earned on a peer can be re-created as a real, playable
/// row. The OR-set tracks only a content hash (its stable cross-device id); this
/// carries the start/end/label that hash stands for. Immutable for a given hash
/// — the same content always hashes the same — so merging the contents is a
/// plain union with no conflict.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AbLoopContent {
    /// Loop start, quantized to whole milliseconds (matches the hash key).
    pub start_ms: i64,
    /// Loop end, quantized to whole milliseconds.
    pub end_ms: i64,
    /// Optional user label.
    pub label: Option<String>,
}

/// The mergeable state of one Clip — every field both the desktop and the
/// Companion can change. [`ClipState::merge`] reconciles each field by its own
/// rule, so the whole is commutative and idempotent: sync is safe in either
/// direction and however many times it runs.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ClipState {
    /// Step-5 whole-clip Passes (counting field).
    pub pass_count: Counter,
    /// Per-line Step-4 Drill counts, by cue index (counting fields).
    pub drill_counts: BTreeMap<i32, Counter>,
    /// 100LS current Step 1..5 (single-value field).
    pub current_step: LatestWins<u8>,
    /// Playback position in seconds (single-value field).
    pub position: LatestWins<f64>,
    /// Needs-work lines, by cue index (set field).
    pub needs_work: UnionSet<i32>,
    /// Saved A–B loops, by content hash (set field). Identity + tombstones only;
    /// the start/end/label travel in [`ab_loop_contents`](Self::ab_loop_contents).
    pub ab_loops: UnionSet<i64>,
    /// Content for each A–B loop the set tracks, keyed by the same content hash.
    /// A loop merged in from a peer arrives here so it can be materialized into a
    /// playable row — the OR-set alone carries only the hash.
    pub ab_loop_contents: BTreeMap<i64, AbLoopContent>,
}

impl ClipState {
    /// A fresh Clip as first seen by `by` at `at`: Step 1, position 0, nothing
    /// counted or flagged yet.
    pub fn new(by: DeviceId, at: Stamp) -> Self {
        ClipState {
            pass_count: Counter::default(),
            drill_counts: BTreeMap::new(),
            current_step: LatestWins::new(1, at, by.clone()),
            position: LatestWins::new(0.0, at, by),
            needs_work: UnionSet::default(),
            ab_loops: UnionSet::default(),
            ab_loop_contents: BTreeMap::new(),
        }
    }

    /// Reconcile two replicas of the same Clip, field by field.
    pub fn merge(&self, other: &Self) -> Self {
        ClipState {
            pass_count: self.pass_count.merge(&other.pass_count),
            drill_counts: merge_drill_counts(&self.drill_counts, &other.drill_counts),
            current_step: self.current_step.merge(&other.current_step),
            position: self.position.merge(&other.position),
            needs_work: self.needs_work.merge(&other.needs_work),
            ab_loops: self.ab_loops.merge(&other.ab_loops),
            ab_loop_contents: merge_ab_loop_contents(
                &self.ab_loop_contents,
                &other.ab_loop_contents,
            ),
        }
    }
}

/// Union two A–B loop content sidecars. A hash always stands for the same
/// content, so the join is a plain key union — keep whichever side already has
/// the entry; a key present on both carries identical content.
fn merge_ab_loop_contents(
    a: &BTreeMap<i64, AbLoopContent>,
    b: &BTreeMap<i64, AbLoopContent>,
) -> BTreeMap<i64, AbLoopContent> {
    let mut out = a.clone();
    for (key, content) in b {
        out.entry(*key).or_insert_with(|| content.clone());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counter_merge_adds_both_devices_increments() {
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // A shared starting point: 10 Passes earned on the desktop, already
        // Mirrored to the phone so both replicas read 10.
        let mut base = Counter::default();
        base.bump(&desktop, 10);

        // The two devices then diverge on the same commute-vs-desk Clip.
        let mut desk = base.clone();
        desk.bump(&desktop, 2); // desktop advances to 12

        let mut companion = base.clone();
        companion.bump(&phone, 3); // phone advances to 13

        let merged = desk.merge(&companion);

        // The increments ADD (10 + 2 + 3) — neither write is overwritten.
        assert_eq!(merged.value(), 15);
    }

    #[test]
    fn counter_merge_keeps_a_manual_decrement() {
        let phone = DeviceId::new("phone");

        // The phone earns 5 Passes; an earlier replica was Mirrored at that point.
        let mut early = Counter::default();
        early.bump(&phone, 5);

        // Later, the learner manually corrects the count down by one: 5 → 4.
        let mut corrected = early.clone();
        corrected.bump(&phone, -1);

        // Reconciling the corrected state against the stale +5 replica must keep
        // 4 — the decrement is not allowed to resurrect the 5th Pass.
        let merged = corrected.merge(&early);

        assert_eq!(merged.value(), 4);
    }

    #[test]
    fn step_takes_the_later_write() {
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // Desktop set Step 3 at t=100; later, on the commute, the phone moved
        // the same Clip to Step 4 at t=200.
        let desk = LatestWins::new(3u8, 100, desktop);
        let companion = LatestWins::new(4u8, 200, phone);

        let merged = desk.merge(&companion);

        assert_eq!(*merged.value(), 4);
    }

    #[test]
    fn step_tie_breaks_deterministically_by_device() {
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // Clock skew: both devices stamped a Step write at the same instant.
        let desk = LatestWins::new(2u8, 500, desktop);
        let companion = LatestWins::new(5u8, 500, phone);

        // Whichever side runs the merge, both must land on the same Step — so
        // the two devices never disagree once synced.
        assert_eq!(desk.merge(&companion), companion.merge(&desk));
    }

    #[test]
    fn needs_work_unions_marks_from_both_devices() {
        // Desktop flagged line 3; on the commute the phone flagged line 7.
        let mut desk = UnionSet::default();
        desk.add(3i32, 100);

        let mut companion = UnionSet::default();
        companion.add(7i32, 110);

        let merged = desk.merge(&companion);

        assert!(merged.contains(&3));
        assert!(merged.contains(&7));
    }

    #[test]
    fn unmarking_needs_work_is_not_resurrected_by_a_stale_replica() {
        // The phone marks line 5 at t=100, then the learner unmarks it at t=200.
        let mut early = UnionSet::default();
        early.add(5i32, 100);
        let mut corrected = early.clone();
        corrected.remove(5i32, 200);

        // Merging with the stale replica that still shows line 5 marked must
        // keep it unmarked — the later removal wins.
        let merged = corrected.merge(&early);

        assert!(!merged.contains(&5));
    }

    #[test]
    fn clip_state_merges_each_field_independently() {
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // A shared baseline both devices started from: 10 Passes already earned.
        let mut base = ClipState::new(desktop.clone(), 0);
        base.pass_count.bump(&desktop, 10);

        // Desktop advanced the Step and saved an A–B loop.
        let mut desk = base.clone();
        desk.current_step = LatestWins::new(4, 200, desktop.clone());
        desk.ab_loops.add(1, 200);

        // Phone earned a Pass, moved the playhead, and flagged a Needs-work line.
        let mut companion = base.clone();
        companion.pass_count.bump(&phone, 1);
        companion.position = LatestWins::new(42.0, 300, phone.clone());
        companion.needs_work.add(7, 300);

        let merged = desk.merge(&companion);

        assert_eq!(merged.pass_count.value(), 11); // 10 + phone's +1
        assert_eq!(*merged.current_step.value(), 4); // desktop's later Step
        assert_eq!(*merged.position.value(), 42.0); // phone's later position
        assert!(merged.needs_work.contains(&7)); // phone's mark
        assert!(merged.ab_loops.contains(&1)); // desktop's loop
    }

    #[test]
    fn drill_counts_merge_per_line() {
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // Line 3 drilled on both devices; line 7 only on the phone.
        let mut a = ClipState::new(desktop.clone(), 0);
        a.drill_counts.entry(3).or_default().bump(&desktop, 4);

        let mut b = ClipState::new(phone.clone(), 0);
        b.drill_counts.entry(3).or_default().bump(&phone, 2);
        b.drill_counts.entry(7).or_default().bump(&phone, 5);

        let merged = a.merge(&b);

        assert_eq!(merged.drill_counts[&3].value(), 6); // 4 + 2 add per line
        assert_eq!(merged.drill_counts[&7].value(), 5); // line 7 kept
    }

    #[test]
    fn ab_loop_content_survives_the_merge() {
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // The phone saved an A–B loop on the commute: both its membership (by
        // content hash) and the content itself travel in the state.
        let key = 0x1234_5678;
        let mut companion = ClipState::new(phone.clone(), 0);
        companion.ab_loops.add(key, 100);
        companion.ab_loop_contents.insert(
            key,
            AbLoopContent { start_ms: 12_000, end_ms: 15_500, label: Some("hook".into()) },
        );

        // The desktop, which never saw this loop, merges the phone's state.
        let desk = ClipState::new(desktop.clone(), 0);
        let merged = desk.merge(&companion);

        // The loop is a member AND its content is present, so the desktop can
        // re-create it as a real, playable row.
        assert!(merged.ab_loops.contains(&key));
        assert_eq!(
            merged.ab_loop_contents.get(&key),
            Some(&AbLoopContent { start_ms: 12_000, end_ms: 15_500, label: Some("hook".into()) }),
        );
    }

    #[test]
    fn clip_state_merge_is_commutative() {
        let desktop = DeviceId::new("desktop");
        let phone = DeviceId::new("phone");

        // Both replicas touched the SAME fields, including a Step write that
        // collides on the exact same stamp — the case only the tiebreak saves.
        let mut a = ClipState::new(desktop.clone(), 0);
        a.pass_count.bump(&desktop, 5);
        a.current_step = LatestWins::new(3, 500, desktop.clone());
        a.needs_work.add(2, 100);

        let mut b = ClipState::new(phone.clone(), 0);
        b.pass_count.bump(&phone, 4);
        b.current_step = LatestWins::new(4, 500, phone.clone());
        b.needs_work.remove(2, 200);
        b.ab_loops.add(9, 250);

        // Order of merge must not matter: both devices converge identically.
        assert_eq!(a.merge(&b), b.merge(&a));
    }

    #[test]
    fn clip_state_merge_is_idempotent() {
        let phone = DeviceId::new("phone");

        let mut a = ClipState::new(phone.clone(), 0);
        a.pass_count.bump(&phone, 3);
        a.needs_work.add(1, 100);
        a.ab_loops.add(5, 120);

        // Re-syncing the same state again changes nothing (no double-count).
        assert_eq!(a.merge(&a), a);
    }
}
