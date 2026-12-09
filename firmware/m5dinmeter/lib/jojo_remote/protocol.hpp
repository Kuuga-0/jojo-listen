// ------------------------------------------------------------------
// JoJo Remote — frozen BLE GATT protocol v1 (pure logic, no Arduino).
//
// Shared byte-for-byte contract between the M5Stack DinMeter firmware
// (this project), the Rust core codec (core/jojo-core), and the
// iOS (CoreBluetooth) / Android (BluetoothGatt) shells.
//
// All integers are LITTLE-ENDIAN on the wire. Every packet carries
// protocol version 0x01 in byte 0.
// ------------------------------------------------------------------
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>

namespace jojo {

// --- Frozen constants ------------------------------------------------

constexpr uint8_t kProtocolVersion = 0x01;
constexpr const char* kDeviceName  = "JoJo Remote";

// Primary service + characteristics (128-bit UUIDs).
constexpr const char* kUuidService  = "6a6f6a6f-0001-4c53-9100-6c697374656e";
constexpr const char* kUuidCmd     = "6a6f6a6f-0002-4c53-9100-6c697374656e";
constexpr const char* kUuidState   = "6a6f6a6f-0003-4c53-9100-6c697374656e";
constexpr const char* kUuidFeedback = "6a6f6a6f-0004-4c53-9100-6c697374656e";

// Standard BLE Battery Service.
constexpr uint16_t kBatteryServiceUuid = 0x180F;
constexpr uint16_t kBatteryLevelUuid    = 0x2A19;

// The 16 UUID bytes in the order they appear in the hex string
// ("big-endian reading": 6a 6f 6a 6f 00 01 4c 53 91 00 6c 69 73 74 65 6e).
constexpr uint8_t kServiceUuidBytes[16] = {
    0x6a, 0x6f, 0x6a, 0x6f, 0x00, 0x01, 0x4c, 0x53,
    0x91, 0x00, 0x6c, 0x69, 0x73, 0x74, 0x65, 0x6e,
};

// --- CMD (Remote -> Phone, NOTIFY): [version, seq, opcode, arg] ------

enum class CommandOpcode : uint8_t {
    TogglePlayPause  = 0x01,  // arg = 0
    NextCue          = 0x02,  // arg = steps, 1..127
    PrevCue          = 0x03,  // arg = steps, 1..127
    ToggleDrill      = 0x04,  // arg = 0
    ToggleNeedsWork  = 0x05,  // arg = 0
    CycleSpeed       = 0x06,  // arg = +1 faster / -1 slower
    CycleSubtitleMode = 0x07, // arg = 0
    AdvanceAbLoop    = 0x08,  // arg = 0
    AdjustPass       = 0x09,  // arg = +1 / -1
    RequestStateSync = 0x0A,  // arg = 0; sent when the phone subscribes
};

constexpr size_t kCmdSize = 4;

struct CommandPacket {
    uint8_t seq = 0;
    CommandOpcode opcode = CommandOpcode::TogglePlayPause;
    int8_t arg = 0;
};

// Arg validity for a given opcode (strict decode + encode validation).
bool command_arg_valid(CommandOpcode op, int8_t arg);

// Encode into out[4]. Returns false when the opcode/arg combination is
// invalid per the frozen protocol (nothing is written in that case).
bool encode_command(uint8_t seq, CommandOpcode op, int8_t arg, uint8_t out[4]);
bool encode_command(const CommandPacket& p, uint8_t out[4]);

// Strict decode: length must be exactly 4, version 0x01, opcode known,
// and the arg must be in the opcode's valid range.
bool decode_command(const uint8_t* data, size_t len, CommandPacket& out);

// --- FEEDBACK (Phone -> Remote, WRITE_NR/WRITE) ----------------------
// [version, kind, cue_index_lo, cue_index_hi] — 0xFFFF = "no cue".

enum class FeedbackKind : uint8_t {
    LineCross      = 0x01,
    NeedsWorkCue   = 0x02,
    DrillWrap      = 0x03,
    PassIncremented = 0x04,
    CommandAck     = 0x05,
};

constexpr size_t kFeedbackSize = 4;
constexpr uint16_t kNoCueIndex = 0xFFFF;

struct RemoteFeedback {
    FeedbackKind kind = FeedbackKind::LineCross;
    uint16_t cue_index = kNoCueIndex;
};

bool encode_feedback(FeedbackKind kind, uint16_t cue_index, uint8_t out[4]);
bool decode_feedback(const uint8_t* data, size_t len, RemoteFeedback& out);

// --- STATE (Phone -> Remote, WRITE | WRITE_NR) ------------------------
// 16-byte header + 0..=48 bytes of UTF-8 clip title.

constexpr size_t kStateHeaderSize = 16;
constexpr uint8_t kTitleMaxBytes  = 48;
constexpr size_t kStateMaxSize    = kStateHeaderSize + kTitleMaxBytes;  // 64

// Header flags byte.
constexpr uint8_t kFlagPlaying       = 0x01;
constexpr uint8_t kFlagDrillMode      = 0x02;
constexpr uint8_t kFlagCueNeedsWork  = 0x04;
constexpr uint8_t kFlagAudioOnly     = 0x08;
constexpr uint8_t kFlagAbLoopActive   = 0x10;

constexpr uint8_t kNoStep = 0;     // step is 0 (none) or 1..5
constexpr uint16_t kNoCueTotal = 0;  // cue_total 0 = unknown

enum class SubtitleMode : uint8_t {
    Off    = 0,
    Native = 1,
    Target = 2,
    Dual   = 3,
};

struct RemoteState {
    bool is_playing            = false;
    bool drill_mode            = false;
    bool current_cue_needs_work = false;
    bool audio_only            = false;
    bool ab_loop_active        = false;
    uint8_t step               = kNoStep;            // 0 none, else 1..5
    SubtitleMode subtitle_mode = SubtitleMode::Off;
    uint16_t pass_count        = 0;
    uint16_t pass_target       = 0;
    uint16_t cue_index         = kNoCueIndex;        // 0xFFFF = none
    uint16_t cue_total         = 0;
    uint16_t drill_count       = 0;
    uint8_t rate_x100          = 100;                // 100 = 1.00x
    std::string title;                               // <= 48 valid UTF-8 bytes
};

// Clamp a title to at most kTitleMaxBytes without splitting a UTF-8
// multi-byte sequence. Used on encode; the stored state is always clamped.
std::string clamp_utf8(const std::string& s, size_t max_bytes);

// Returns bytes written (16..64) or 0 if the state is not encodable.
size_t encode_state(const RemoteState& s, uint8_t* out);

// Strict decode: version must match, len must be exactly 16+title_len,
// step must be 0..5, subtitle mode 0..3, title must be valid UTF-8.
bool decode_state(const uint8_t* data, size_t len, RemoteState& out);

}  // namespace jojo
