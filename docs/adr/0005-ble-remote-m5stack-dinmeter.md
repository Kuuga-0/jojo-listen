# The JoJo Remote: custom bidirectional BLE GATT on the M5Stack DinMeter

JoJo's covert-study story has always had a hands-free gap on the commute: the
Companion (ADR-0003) runs in a pocket, and touch or lock-screen media controls
mean taking the phone out and looking at it. The domain already reserves the
word (**Remote**, `CONTEXT.md`): a custom Bluetooth hardware controller that
drives the Companion the way global shortcuts and the tray drive the desktop.
We decided to build it as the **M5Stack DinMeter** (ESP32-S3, rotary encoder
with push-button shaft, 240×135 TFT, piezo buzzer, Li-ion cell, standard BLE
Battery Service) speaking a **custom bidirectional GATT protocol v1**, with the
wire format owned once by the Rust core (`core/jojo-core/src/remote`) and
exported to the phone shells through `jojo-uniffi` — the same ADR-0004
ownership boundary: protocol bytes in the core, platform BLE stacks
(CoreBluetooth / Android BLE) in the shells, GATT server in the firmware.

Why a custom GATT service instead of **BLE HID**: HID consumer-control is
one-way input — it can send play/pause and volume, but it has no reverse
channel, so the Remote could not buzz on a line change, on a Needs-work cue,
on a Drill wrap, or celebrate a Pass, and the whole "operate it from a pocket
without looking" intent dies. HID also cannot carry JoJo's domain semantics
(Next/Prev cue, Drill, Needs-work, Speed/Subtitle-mode cycling, A–B loop,
Pass) — mapping ten intents onto six consumer-control codes and decoding
durations in the shell is a protocol with extra steps. And HID gives the
DinMeter's 240×135 screen nothing to show: STATE mirrors the phone's Night
Glass status (title, Step, Passes, cue position, rate, flags) so the Remote
is a *display* too, not just a knob. A custom service costs us our own
byte-level spec — so this document *is* that spec, frozen, with canonical test
vectors the firmware (C++) and the shells (Swift/Kotlin, via the shared Rust
codec) assert byte equality against.

Recorded because it is expensive to reverse: the UUID table, packet layouts,
and arg normalization rules below are implemented in three languages at once
(DinMeter firmware, iOS, Android), and every future Remote inherits them.

## DinMeter ergonomics (the default gesture map)

One encoder shaft, one button — the gestures, with the firmware's timing
constants:

| Gesture | Timing | Sends |
|---|---|---|
| Rotate CW / CCW | one step per detent; consecutive detents within 30 ms batch into one packet (`arg` = steps) | `NextCue (+steps)` / `PrevCue (steps)` |
| Press (short click) | release < 300 ms, no rotation | `TogglePlayPause` |
| Double-press | two clicks within 300 ms | `ToggleDrill` |
| Triple-press | three clicks within 300 ms | *(local)* buzzer mute toggle, persisted in NVS — no CMD packet |
| Long-press | hold ≥ 600 ms without rotating | `ToggleNeedsWork` |
| Hold + rotate | rotate while held, before the 600 ms threshold | `CycleSpeed (+1 CW / −1 CCW)` per detent |
| Held double-press + rotate | the double-press's second press is held, then rotate | `CycleSubtitleMode` per detent (direction ignored — the ring is short) |
| Long-hold + rotate | keep holding past the 600 ms long-press, then rotate | `AdvanceAbLoop` per detent (direction ignored) |
| *(automatic)* | on (re)connect and after MTU exchange | `RequestStateSync` |
| *(automatic)* | 5 s without input or STATE change | auto-dim: drop to a low-brightness idle face (clock + battery); any event restores the full face |

The three hold depths are one deliberate family: turn early for **Speed**,
hold through the Needs-work flag and keep turning to place the **A–B loop**
(flag the hard line, then loop it — one continuous intent), and reach the
deeper **held double-press** for the rarer Subtitle-mode ring. Multi-click
resolution (double vs triple) inherently waits out the 300 ms window; a
double-press only resolves to `ToggleDrill` when the second press is released
in-window **and** was never rotated under.

Two opcodes have no default DinMeter gesture: `AdjustPass` (manual Pass
correction stays in the app UI; the opcode exists for future Remotes and
debug consoles) and `RequestStateSync` (automatic above). The CMD table is
the *wire* contract; the gesture table is the DinMeter's default keymap.

## GATT profile (v1, frozen)

Advertised device name **`JoJo Remote`**, service UUID in the advertisement
(for iOS/Android background scanning). Pairing: **Just Works + bonding** —
the link carries no secrets (API keys never leave the phone's
Keychain/Keystore, ADR-0004); the only user content on it is the clip title.
The UUIDs spell `jojo-…-LS-…-listen` in ASCII (`6a6f6a6f` = "jojo",
`4c53` = "LS", `6c697374656e` = "listen").

| Handle | UUID | Properties |
|---|---|---|
| JoJo Remote service | `6a6f6a6f-0001-4c53-9100-6c697374656e` | — |
| CMD | `6a6f6a6f-0002-4c53-9100-6c697374656e` | Notify (Remote → Phone) |
| STATE | `6a6f6a6f-0003-4c53-9100-6c697374656e` | Write, WriteWithoutResponse (Phone → Remote) |
| FEEDBACK | `6a6f6a6f-0004-4c53-9100-6c697374656e` | WriteWithoutResponse, Write (Phone → Remote) |
| Battery Service | `0000180f-0000-1000-8000-00805f9b34fb` | standard (0x180F) |
| Battery Level | `00002a19-0000-1000-8000-00805f9b34fb` | Read, Notify (u8 0..=100) |

The phone is the GATT client: scan by service UUID, connect, request
`ATT_MTU` (247 if offered), subscribe to CMD notifications, write STATE on
every meaningful change (debounced ≥ 50 ms) and immediately after any
`RequestStateSync`, and write FEEDBACK as events happen — best-effort, never
retried. The Remote dedups nothing; the phone dedups CMD by `seq` (equality
with the last seen value — the core ships `SeqDeduplicator`, a one-line
compare the shells may also inline) and buzzes:

- `LineCross` — 15 ms tick per cue line crossed (pocket beat-tracking),
- `NeedsWorkCue` — double 30 ms buzz when a flagged line comes up,
- `DrillWrap` — 10 ms tick per completed loop wrap,
- `PassIncremented` — rising three-tone celebration,
- `CommandAck` — 5 ms blip confirming a CMD was applied (or not — silence
  means dropped; the learner glances at the screen).

## Packet formats (little-endian; every packet self-versions)

**CMD** (Remote → Phone, exactly 4 bytes): `version=0x01, seq (u8, wrapping),
opcode (u8), arg (i8)`. `seq` increments per transmitted command (wrapping
0..=255) for duplicate-delivery dedup; after a Remote reboot the counter
restarts and the phone treats it as fresh (equality-only dedup, never
ordering). Opcodes:

| Op | Command | Arg rule (canonical) |
|---|---|---|
| `0x01` | `TogglePlayPause` | 0 (ignored) |
| `0x02` | `NextCue` | steps; `≤ 0` clamps to 1 |
| `0x03` | `PrevCue` | steps; `≤ 0` clamps to 1 |
| `0x04` | `ToggleDrill` | 0 (ignored) |
| `0x05` | `ToggleNeedsWork` | 0 (ignored) |
| `0x06` | `CycleSpeed` | `+1` faster / `−1` slower; `0` (and any non-negative) = `+1`, any negative = `−1` |
| `0x07` | `CycleSubtitleMode` | 0 (ignored) |
| `0x08` | `AdvanceAbLoop` | 0 (ignored) |
| `0x09` | `AdjustPass` | `+1` / `−1` (same sign rule as `CycleSpeed`) |
| `0x0A` | `RequestStateSync` | 0 (ignored) |

**FEEDBACK** (Phone → Remote, exactly 4 bytes): `version=0x01, kind (u8),
cue_index (u16 LE; 0xFFFF = none)`. Kinds: `0x01 LineCross`, `0x02
NeedsWorkCue`, `0x03 DrillWrap`, `0x04 PassIncremented`, `0x05 CommandAck`.

**STATE** (Phone → Remote): a 16-byte fixed header plus `title_len` bytes of
UTF-8 clip title (so the packet is `16 + title_len` bytes):

| Byte | Field |
|---|---|
| 0 | `version` = `0x01` |
| 1 | flags: bit0 `0x01` is_playing, bit1 `0x02` drill_mode, bit2 `0x04` current_cue_needs_work, bit3 `0x08` audio_only, bit4 `0x10` ab_loop_active (bits 5–7 reserved, ignored by v1 decoders) |
| 2 | `step` (0 = no Clip loaded, else 1..=5) |
| 3 | `subtitle_mode` (0 Off, 1 Native, 2 Target, 3 Dual) |
| 4–5 | `pass_count` (u16 LE) |
| 6–7 | `pass_target` (u16 LE) |
| 8–9 | `cue_index` (u16 LE; `0xFFFF` = none) |
| 10–11 | `cue_total` (u16 LE) |
| 12–13 | `drill_count` (u16 LE) |
| 14 | `rate_x100` (u8; 100 = 1.00×, domain 50..=200) |
| 15 | `title_len` (u8, 0..=48) |
| 16.. | clip title, UTF-8 |

**Codec rules (implemented once in `jojo-core`, mirrored by every decoder):**
decode validates strictly — wrong length, wrong version, unknown
opcode/kind, out-of-domain field, non-UTF-8 title ⇒ the packet is dropped
whole, never silently defaulted. Encode normalizes defensively — args
canonicalize per the table above, `step` clamps into 0..=5, `rate_x100`
clamps into 50..=200, the title truncates to UTF-8 character boundaries, and
a real `cue_index` of `0xFFFF` (a >65k-cue pathological file) saturates to
`0xFFFE` so it never reads as "no cue". Therefore encoding is infallible and
`decode(encode(x))` is the identity for every canonical value: what the Rust
core emits, the C++ firmware and both shells re-read exactly.

**MTU:** `encode_state(state, max_payload_bytes)` takes the **total packet
budget** — pass the GATT write budget `ATT_MTU − 3`. The minimum 23-byte MTU
leaves 20 bytes, which cleanly yields `title_len ≤ 4` (one CJK char or one
emoji) — or `0` when even the first character does not fit. A budget below 16
still emits the fixed header with an empty title (the header is not
truncatable); the title never exceeds 48 bytes regardless of budget.

## Canonical test vectors

These are asserted byte-for-byte in `core/jojo-core/src/remote/codec.rs`
(`golden_*` tests) and re-asserted by every implementation against this
table.

**CMD:**

```
01 00 01 00   TogglePlayPause, seq 0x00
01 07 02 01   NextCue steps=1,   seq 0x07
01 2A 03 03   PrevCue steps=3,  seq 0x2A
01 FF 04 00   ToggleDrill,     seq 0xFF
01 80 05 00   ToggleNeedsWork, seq 0x80
01 0C 06 01   CycleSpeed +1,    seq 0x0C
01 0D 06 FF   CycleSpeed −1,    seq 0x0D   (arg 0xFF = i8 −1)
01 10 07 00   CycleSubtitleMode, seq 0x10
01 11 08 00   AdvanceAbLoop,   seq 0x11
01 05 09 01   AdjustPass +1,   seq 0x05
01 63 0A 00   RequestStateSync, seq 0x63
```

Arg normalization (decode → canonical; re-encode is stable):

```
01 00 02 00   NextCue steps=1   (arg 0 → default single step)
01 00 02 FB   NextCue steps=1   (arg −5 → clamp to 1)
01 01 06 00   CycleSpeed +1     (arg 0 → +1)
01 01 09 FC   AdjustPass −1     (arg −4 → sign rule)
```

**FEEDBACK:**

```
01 01 D2 04   LineCross,       cue 1234 (0x04D2)
01 02 07 00   NeedsWorkCue,    cue 7
01 03 FF FF   DrillWrap,       no cue
01 04 FF FF   PassIncremented, no cue
01 05 2A 00   CommandAck,      cue 42
```

**STATE** — a full study frame (playing, current cue flagged Needs-work,
A–B loop active, Step 3, Target subtitles, 12/100 Passes, cue 45 of 613,
3 drills on the line, 0.75×; 14-byte ASCII title → 30 bytes total):

```
01 15 03 02 0C 00 64 00 2D 00 65 02 03 00 4B 0E
46 72 69 65 6E 64 73 20 53 30 31 45 30 31
```

**STATE** — the idle screen (no Clip loaded, 1.00×; exactly the 16-byte
header; also the Rust `RemoteState::default()`):

```
01 00 00 00 00 00 00 00 FF FF 00 00 00 00 64 00
```

**STATE** — MTU 20 (playing, Step 5, 99/100 Passes, cue 8 of 9, 2 drills,
1.00×; the 18-byte CJK title 「日本語の字幕」 truncates to one character
「日」= `E6 97 A5`, 19 bytes ≤ 20):

```
01 01 05 00 63 00 64 00 08 00 09 00 02 00 64 03 E6 97 A5
```

Rejection vectors (each fails decode with the named error): `02 00 01 00`
(unknown version), `01 00 0B 00` (unknown opcode), `01 00 01` / `01 00 01
00 00` (wrong length), `01 06 00 00` (unknown FEEDBACK kind), STATE with
`title_len 5` but only 2 title bytes (length), `subtitle_mode 4`, `step 6`,
`rate_x100 49`/`201`, `title_len 49` (invalid values), and a title carrying
a broken UTF-8 sequence (invalid UTF-8).

## Where it lives

- `core/jojo-core/src/remote/` — the frozen constants (`REMOTE_*`,
  `BATTERY_*`), the types (`RemoteCommand`, `RemoteCommandPacket`,
  `RemoteFeedbackKind`, `RemoteFeedback`, `RemoteState`,
  `RemoteProtocolError`), the six codec functions, `SeqDeduplicator`, and
  the conformance suite (golden vectors, exhaustive 256-value arg sweeps,
  CJK/emoji boundary truncation, MTU-20 cases, rejection cases).
- `core/jojo-uniffi` — `RemoteGattUuids`, the five records/enums above, and
  the free functions `remote_gatt_uuids()`,
  `encode_remote_command`/`decode_remote_command`,
  `encode_remote_feedback`/`decode_remote_feedback`,
  `encode_remote_state(state, max_payload_bytes)`/`decode_remote_state`;
  a decode failure surfaces as `CoreError.InvalidInput`.
- The shells (R3 iOS / R4 Android) own their platform BLE stacks and call
  the bridge; the firmware (R2, `firmware/m5dinmeter/`) owns the GATT
  server and asserts this document's vectors.

_Considered options:_ BLE HID consumer-control (rejected: one-way — no
reverse buzz/display channel, no room for JoJo's ten domain intents, and the
DinMeter's screen and buzzer would sit idle); Nordic-UART-style raw stream
over GATT (rejected: reinvents framing/permissions and loses standard
discovery and the Battery Service); Wi-Fi/ESP-NOW (rejected: the phone side
must speak something it natively supports everywhere — BLE is it); a phone
app as the remote (rejected: defeats the pocket-hardware intent — the screen
must stay dark and the hand must stay free); waiting for a second hardware
candidate before freezing v1 (rejected: the packet formats are cheap to
version — every packet carries its version byte — and three implementations
need one document now).

_Consequences:_ three implementations must stay byte-identical (held by the
shared Rust vectors, not by review); the STATE title budget makes long titles
lossy on tiny MTUs (a display-only off-by-a-few-characters, never a data
loss — the title lives in SQLite, not on the wire); v1 reserves no spare
opcode (unknown opcodes are dropped, and any v2 bumps the version byte);
and the Remote inherits the covert promise — nothing on the link identifies
the study content beyond a title the learner chose to load.

_Status (accepted; core complete):_ the protocol, codec, dedup, and the
full conformance suite live in `core/jojo-core` (workspace suite: 317
passing, 0 failures — 47 of them the remote module's), and
`core/jojo-uniffi` generates clean Swift (`JoJoCore.swift`) and Kotlin
(`dev.jojo.listen.core`) bindings including the whole Remote surface. The
DinMeter firmware and the shell BLE stacks (R2–R4) implement against this
document in parallel workstreams.
