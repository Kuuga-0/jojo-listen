# Mobile is a local-first Companion synced peer-to-peer over LAN

JoJo gains a mobile build for studying on the go (commuting), and we had to decide
what it *is* relative to the desktop app and where Clips and 100LS state live. We
chose a **Companion**: the same study running on a phone, local-first (no server,
no account), with the desktop's small library **Mirrored** wholesale onto the phone
and per-Clip state reconciled by **field-level Merge** when both devices change it.
Sync runs **device-to-device over the same WiFi** (mDNS discovery + a desktop-side
listener): video files copy as opaque blobs, while state travels through an
app-level channel that understands the fields.

Why: it preserves the existing local-first / no-backend / Keychain architecture (a
cloud would force a server, accounts, and storage cost); a full mirror is viable
*only* because 100LS deliberately keeps libraries tiny (a handful of short Clips),
which is also what makes "switch to video when I can't hear a line" work offline on
a no-signal commute; and field-level merge is required because the headline 100LS
Pass counter (ADR 0001) must keep accruing on the commute and then *add* — never
overwrite — back on the desktop.

Recorded because it is expensive to reverse — it shapes the sync layer, the on-device
storage budget, and every Clip's state schema — and because, against the "Desktop
Tauri only — no mobile code" guardrail in `AGENTS.md`, a future reader needs to know
mobile was a deliberate, scoped addition, not scope creep.

_Considered options:_ cloud-first backend (rejected: server + account + storage cost,
breaks local-first); standalone phone app with no sync (rejected: loses "study at the
desk, continue on the commute," and importing video on a phone is painful);
iCloud/Syncthing dumb-file sync (rejected: they treat the state DB as an opaque file
and would last-write-wins or conflict-copy it, destroying field-level Merge — the
merge work isn't saved, only relocated above the file-sync layer).

_Consequences:_ sync happens only when both devices are awake on the same network
(desktop asleep/away → no sync until reunited); `AGENTS.md`'s "no mobile code"
guardrail has been revised accordingly; the per-Clip state schema needs merge metadata (last-write
timestamps for single-value fields, increment deltas for counters, membership for
sets) so Merge is deterministic regardless of sync order.

_Status (complete on every platform):_ the sync engine is finished and the
Companions ship with it. The core carries, test-first: field-level Merge
(`merge.rs`), relational merge-metadata persistence with read-model
re-materialization for every field (`db/clip_state.rs`, migration 003),
cross-device Clip identity by video **content hash** (`mirror.rs`, migration
004), and a two-phase session behind a `Transport` seam (`sync.rs`): phase 1
field-merges shared Clips, phase 2 **Mirrors** whole Clips the peer lacks — a
small manifest (name + size + subtitles + state) over the control channel, then
the video **streamed** chunk-by-chunk straight disk-to-wire-to-disk, never
buffered whole. The Mirror is half-duplex and role-ordered (initiator pushes
first, responder receives first) so two devices never stream at once into a
buffer deadlock. The mDNS discovery + LAN TCP adapter (`discovery.rs`) drives it.
Both Companions now run the whole thing through the shared Rust core
(ADR-0004): the iOS shell (SwiftUI, `LiveJoJoCoreClient`) and the Android
shell (Jetpack Compose + Media3, `UniFfiJoJoCoreClient`) each expose Sync now
in their ledger UI and tie the background listener to their foreground
lifecycle, while the macOS desktop anchors the listener for the whole session.
Validated by integration tests run on one host over the real mDNS multicast group
+ LAN TCP: two nodes discover each other and converge, and a Clip present on only
one node is Mirrored — file and all — onto the other.
