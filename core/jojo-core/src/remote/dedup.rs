//! CMD sequence deduplication: the phone's guard against a BLE layer that
//! can deliver the same notification twice. The comparison is **equality
//! only** — never an ordering test — so the wrapping `u8` sequence space
//! (255 → 0 → 1) needs no special cases, and a Remote that reboots and
//! restarts its counter is correctly treated as fresh input rather than a
//! replay. Only an exact repeat of the last-seen number is dropped.

/// Remembers the last accepted CMD `seq` and flags its exact repeat as a
/// duplicate. Create one per Remote connection and feed every decoded
/// [`RemoteCommandPacket`](super::RemoteCommandPacket)'s `seq` through
/// [`SeqDeduplicator::is_new`] before applying the command.
#[derive(Debug, Clone, Default)]
pub struct SeqDeduplicator {
    last_seq: Option<u8>,
}

impl SeqDeduplicator {
    /// A fresh deduplicator (nothing seen yet; the first packet is new).
    pub fn new() -> Self {
        SeqDeduplicator { last_seq: None }
    }

    /// Whether `seq` is a new sequence number — and, when it is, remember
    /// it. An exact repeat of the last accepted number reports `false`
    /// (the packet is a duplicate delivery and should be dropped);
    /// everything else — including any value after a wrap, or a restart
    /// at 0 after the Remote reboots — reports `true`.
    pub fn is_new(&mut self, seq: u8) -> bool {
        if self.last_seq == Some(seq) {
            false
        } else {
            self.last_seq = Some(seq);
            true
        }
    }

    /// The last accepted sequence number, if any packet was seen.
    pub fn last_seq(&self) -> Option<u8> {
        self.last_seq
    }

    /// Forget everything (call when the Remote reconnects, if the shell
    /// prefers an explicit reset over relying on the fresh-restart rule).
    pub fn reset(&mut self) {
        self.last_seq = None;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_first_packet_is_always_new() {
        for seq in [0, 1, 127, 255] {
            let mut dedup = SeqDeduplicator::new();
            assert!(dedup.is_new(seq));
            assert_eq!(dedup.last_seq(), Some(seq));
        }
    }

    #[test]
    fn immediate_repeats_are_dropped() {
        let mut dedup = SeqDeduplicator::new();
        assert!(dedup.is_new(5));
        assert!(!dedup.is_new(5));
        assert!(!dedup.is_new(5));
        assert!(dedup.is_new(6));
        assert!(!dedup.is_new(6));
    }

    #[test]
    fn wraps_cleanly_from_255_to_0() {
        let mut dedup = SeqDeduplicator::new();
        assert!(dedup.is_new(254));
        assert!(dedup.is_new(255));
        assert!(dedup.is_new(0)); // the wrap step: fresh, not a replay
        assert!(dedup.is_new(1));
        assert!(!dedup.is_new(1));
    }

    #[test]
    fn a_remote_reboot_restart_is_fresh_input() {
        // The Remote wrapped to 200, then powered off and on, sending its
        // first packet with seq 0 again: equality-only dedup accepts it.
        let mut dedup = SeqDeduplicator::new();
        assert!(dedup.is_new(200));
        assert!(dedup.is_new(0));
        assert!(!dedup.is_new(0));
    }

    #[test]
    fn skipped_numbers_are_not_duplicates() {
        let mut dedup = SeqDeduplicator::new();
        assert!(dedup.is_new(3));
        assert!(dedup.is_new(10)); // lost packets in between never matter
    }

    #[test]
    fn reset_forgets_the_history() {
        let mut dedup = SeqDeduplicator::new();
        assert!(dedup.is_new(5));
        assert!(!dedup.is_new(5));
        dedup.reset();
        assert_eq!(dedup.last_seq(), None);
        assert!(dedup.is_new(5));
    }

    #[test]
    fn default_starts_empty() {
        let mut dedup = SeqDeduplicator::default();
        assert_eq!(dedup.last_seq(), None);
        assert!(dedup.is_new(0));
    }
}
