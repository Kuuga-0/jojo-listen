# JoJo Remote — M5Stack DinMeter firmware

The **JoJo Remote** (see the repo's `CONTEXT.md`): a pocket/desk hardware
controller for JoJo Listen's **Companion**, running on the
**M5Stack DinMeter** (M5StampS3 / ESP32-S3, 1.14" 240×135 IPS, rotary
encoder + center push button, piezo buzzer, internal LiPo).

It is a bidirectional BLE GATT peripheral — frozen **protocol v1**:

- it **sends commands** (play/pause, cue stepping, drill, needs-work,
  speed, subtitle mode, A/B, pass nudge) from the encoder/button, and
- it **receives feedback + full playback state** from the phone,
  rendered on the Night-Glass screen and the buzzer.

All non-UI logic lives in the pure C++17 core under `lib/jojo_remote/`
(no Arduino/M5/NimBLE headers), so **100% of the protocol, gesture,
buzzer-pattern and display-model logic is unit-tested on the host**
via `pio test -e native`.

---

## Hardware gesture cheat-sheet

| Gesture                          | Action                  | BLE command                            |
| -------------------------------- | ------------------------ | -------------------------------------- |
| Rotate CW / CCW                  | Next / Prev cue          | `NextCue(steps)` / `PrevCue(steps)` — fast spins aggregate into `steps` (1..127) within a 250 ms window |
| Hold button + rotate CW / CCW    | Playback speed up / down| `CycleSpeed(+1)` / `CycleSpeed(-1)` — the button-release click is suppressed |
| Single click                     | Play / pause             | `TogglePlayPause`                       |
| Double click (≤300 ms gap)       | Toggle drill mode        | `ToggleDrill`                           |
| Triple click (≤300 ms gap)       | **Buzzer mute** (local)  | none — stays on the device (library/office silent mode) |
| Long press (≥600 ms, no rotate)  | Toggle needs-work        | `ToggleNeedsWork`                       |
| Very long press (≥1800 ms)       | Cycle subtitle mode      | `CycleSubtitleMode`                     |

Buzzer feedback patterns (sent by the phone, from `FEEDBACK`):

| Kind            | Pattern                                                | Visual                       |
| --------------- | ------------------------------------------------------- | ---------------------------- |
| `LineCross`     | tick 1800 Hz 18 ms                                      | —                            |
| `NeedsWorkCue`  | double chirp 2400 Hz 35 ms + 65 ms + 3000 Hz 45 ms      | amber edge flash + **wakes the dimmed display** |
| `DrillWrap`     | low tick 1200 Hz 20 ms                                   | —                            |
| `PassIncremented` | ascending chime 1600 Hz 40 ms + 2200 Hz 60 ms          | iris edge flash              |
| `CommandAck`    | micro-click 2000 Hz 12 ms                               | —                            |

Display (Night-Glass: `#14141E` bg, `#6C63FF` iris, `#E8E8F0` ink,
`#A0A0B0` muted, `#FBBF24` needs-work amber):

- **Header**: BLE badge (`BLE` / `SCAN`), battery %, `STEP n`, `pass/target`
- **Main**: clip title (truncated to fit 240 px), `#cue/total`,
  `PLAY`/`PAUSE` (iris bar while playing), `DRILL xN` badge, rate
  (`1.00x`), subtitle mode (`OFF`/`NAT`/`TGT`/`DUAL`)
- **Footer**: `NEEDS WORK` amber pill, `MUTE` badge, `AB` and `AUDIO` badges
- **Power**: auto-dim after 15 s idle, backlight sleep after 45 s,
  instant wake on any input or a Needs-work cue

---

## BLE GATT table (protocol v1 — byte-for-byte frozen)

Advertised name **`JoJo Remote`**, all integers little-endian, protocol
version `0x01` in byte 0 of every packet.

| Service / Characteristic | UUID                                   | Properties        |
| ------------------------ | -------------------------------------- | ----------------- |
| Primary service          | `6a6f6a6f-0001-4c53-9100-6c697374656e` | —                 |
| `CMD` (commands)         | `6a6f6a6f-0002-4c53-9100-6c697374656e` | NOTIFY           |
| `STATE` (playback state) | `6a6f6a6f-0003-4c53-9100-6c697374656e` | WRITE, WRITE_NR  |
| `FEEDBACK` (haptics)     | `6a6f6a6f-0004-4c53-9100-6c697374656e` | WRITE_NR, WRITE  |
| Battery service          | `0x180F`                               | —                 |
| Battery level            | `0x2A19`                               | READ, NOTIFY (u8 0..100) |

### `CMD` — Remote → Phone, 4 bytes: `[0x01, seq, opcode, arg(i8)]`

| Opcode | Meaning            | Valid `arg`            |
| ------ | ------------------ | ---------------------- |
| `0x01` | TogglePlayPause    | 0                      |
| `0x02` | NextCue            | steps, 1..127           |
| `0x03` | PrevCue            | steps, 1..127           |
| `0x04` | ToggleDrill        | 0                       |
| `0x05` | ToggleNeedsWork    | 0                       |
| `0x06` | CycleSpeed         | +1 faster / −1 slower   |
| `0x07` | CycleSubtitleMode  | 0                       |
| `0x08` | AdvanceAbLoop      | 0                       |
| `0x09` | AdjustPass         | +1 / −1                 |
| `0x0A` | RequestStateSync   | 0 — sent automatically when the phone subscribes to `CMD` |

### `FEEDBACK` — Phone → Remote, 4 bytes: `[0x01, kind, cue_lo, cue_hi]`

`kind`: `0x01` LineCross, `0x02` NeedsWorkCue, `0x03` DrillWrap,
`0x04` PassIncremented, `0x05` CommandAck. `cue` is `0xFFFF` for none.

### `STATE` — Phone → Remote, 16-byte header + 0..=48-byte UTF-8 title

| Bytes | Field                                   |
| ----- | --------------------------------------- |
| 0     | version `0x01`                           |
| 1     | flags: `0x01` playing, `0x02` drill, `0x04` cue needs-work, `0x08` audio-only, `0x10` A-B loop |
| 2     | step (0 none, else 1..5)                 |
| 3     | subtitle mode (0 Off, 1 Native, 2 Target, 3 Dual) |
| 4..5  | pass count (u16 LE)                      |
| 6..7  | pass target (u16 LE)                     |
| 8..9  | cue index (u16 LE, `0xFFFF` none)        |
| 10..11| cue total (u16 LE)                       |
| 12..13| drill count (u16 LE)                     |
| 14    | rate ×100 (u8, `100` = 1.00×)            |
| 15    | title length (u8, 0..=48)                |
| 16..  | UTF-8 clip title bytes                   |

The firmware strictly validates every incoming packet (length, version,
opcode/arg ranges, step/subtitle-mode ranges, title length, UTF-8) and
silently drops invalid ones.

---

## Build, flash, monitor, test

Requires [PlatformIO Core](https://docs.platformio.org/en/latest/core/).
Pinned deps: `m5stack/M5DinMeter@1.0.0`, `m5stack/M5Unified@0.3.1`,
`h2zero/NimBLE-Arduino@1.4.3` (the 1.x line — matches the resolved
espressif32 platform's arduino-esp32 2.x / esp-idf 4.4 core).

```sh
# 1. Host unit tests for the pure logic core (35 tests):
pio test -e native

# 2. Real firmware build (ESP32-S3):
pio run -e m5dinmeter

# 3. Flash over USB (hold the DinMeter's G0 button while plugging in
#    if the port doesn't enumerate):
pio run -e m5dinmeter -t upload

# 4. Serial monitor (USB CDC, 115200):
pio device monitor -e m5dinmeter
```

Build result: RAM 10.7% (34,980 / 327,680 bytes), Flash 23.7%
(791,117 / 3,342,336 bytes), zero warnings.

---

## Layout

```
firmware/m5dinmeter/
├── platformio.ini          # envs: m5dinmeter (ESP32-S3) + native (host tests)
├── lib/jojo_remote/        # pure hardware-independent core (unit-tested)
│   ├── protocol.{hpp,cpp}      # frozen BLE GATT v1 codec + strict validation
│   ├── input_machine.{hpp,cpp}# timestamp-driven rotary+button gesture FSM
│   ├── feedback_engine.{hpp,cpp} # buzzer tone sequences + visual pulses
│   └── display_model.{hpp,cpp} # Night-Glass labels + auto-dim/sleep machine
├── src/
│   ├── ble_peripheral.{hpp,cpp}  # NimBLE GATT server + task-safe rings
│   ├── dinmeter_display.{hpp,cpp} # double-buffered M5Canvas renderer
│   └── main.cpp                # wiring: M5DinMeter <-> core <-> BLE
└── test/test_jojo_remote/   # 35 Unity tests run on the host
```

Design notes:

- **Task safety**: NimBLE callbacks run on the BLE host task; they only
  push decoded packets into fixed-capacity spinlock rings. Display and
  speaker work happens exclusively in the Arduino main loop.
- **Re-advertising** starts automatically on disconnect, and a
  `RequestStateSync` command is notified the moment the phone
  subscribes to `CMD` — no stale UI.
- **Buzzer mute is purely local** (triple click): the phone never learns
  about it; the visual Needs-work wake still works.
- **Determinism**: every timing decision is a pure function of
  `(now_ms, button_state, encoder_delta)` — which is what makes the
  host test suite exhaustive (multi-click windows, debounce, spin
  aggregation, hold+rotate suppression, even millis() wrap-around).
