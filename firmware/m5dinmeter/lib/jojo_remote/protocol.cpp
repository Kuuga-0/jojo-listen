#include "protocol.hpp"

namespace jojo {

namespace {

uint16_t read_u16_le(const uint8_t* p) {
    return static_cast<uint16_t>(
        static_cast<uint16_t>(p[0]) |
        static_cast<uint16_t>(static_cast<uint16_t>(p[1]) << 8));
}

// True when [s, s+len) is a well-formed UTF-8 sequence (RFC 3629).
bool is_valid_utf8(const uint8_t* s, size_t len) {
    size_t i = 0;
    while (i < len) {
        uint8_t c = s[i];
        size_t cont;  // continuation bytes required after this lead byte
        if ((c & 0x80) == 0x00) {
            cont = 0;
        } else if ((c & 0xE0) == 0xC0) {
            cont = 1;
        } else if ((c & 0xF0) == 0xE0) {
            cont = 2;
        } else if ((c & 0xF8) == 0xF0) {
            cont = 3;
        } else {
            return false;  // stray continuation byte or invalid lead
        }
        if (c == 0xC0 || c == 0xC1 || c >= 0xF5) return false;  // overlong / out of range
        if (cont >= len - i) return false;  // truncated sequence
        for (size_t k = 1; k <= cont; ++k) {
            if ((s[i + k] & 0xC0) != 0x80) return false;
        }
        if (cont == 2) {
            if (c == 0xE0 && s[i + 1] < 0xA0) return false;   // overlong 3-byte
            if (c == 0xED && s[i + 1] >= 0xA0) return false;  // UTF-16 surrogate
        } else if (cont == 3) {
            if (c == 0xF0 && s[i + 1] < 0x90) return false;   // overlong 4-byte
            if (c == 0xF4 && s[i + 1] >= 0x90) return false;  // > U+10FFFF
        }
        i += cont + 1;
    }
    return true;
}

}  // namespace

bool command_arg_valid(CommandOpcode op, int8_t arg) {
    switch (op) {
    case CommandOpcode::TogglePlayPause:
    case CommandOpcode::ToggleDrill:
    case CommandOpcode::ToggleNeedsWork:
    case CommandOpcode::CycleSubtitleMode:
    case CommandOpcode::AdvanceAbLoop:
    case CommandOpcode::RequestStateSync:
        return arg == 0;
    case CommandOpcode::NextCue:
    case CommandOpcode::PrevCue:
        return arg >= 1;
    case CommandOpcode::CycleSpeed:
    case CommandOpcode::AdjustPass:
        return arg == 1 || arg == -1;
    }
    return false;  // unknown opcode
}

bool encode_command(uint8_t seq, CommandOpcode op, int8_t arg, uint8_t out[4]) {
    if (out == nullptr || !command_arg_valid(op, arg)) return false;
    out[0] = kProtocolVersion;
    out[1] = seq;
    out[2] = static_cast<uint8_t>(op);
    out[3] = static_cast<uint8_t>(arg);
    return true;
}

bool encode_command(const CommandPacket& p, uint8_t out[4]) {
    return encode_command(p.seq, p.opcode, p.arg, out);
}

bool decode_command(const uint8_t* data, size_t len, CommandPacket& out) {
    if (data == nullptr || len != kCmdSize) return false;
    if (data[0] != kProtocolVersion) return false;
    uint8_t raw_op = data[2];
    if (raw_op < 0x01 || raw_op > 0x0A) return false;  // only the frozen ten exist
    CommandOpcode op = static_cast<CommandOpcode>(raw_op);
    int8_t arg = static_cast<int8_t>(data[3]);
    if (!command_arg_valid(op, arg)) return false;
    out.seq = data[1];
    out.opcode = op;
    out.arg = arg;
    return true;
}

bool encode_feedback(FeedbackKind kind, uint16_t cue_index, uint8_t out[4]) {
    if (out == nullptr) return false;
    uint8_t k = static_cast<uint8_t>(kind);
    if (k < 0x01 || k > 0x05) return false;
    out[0] = kProtocolVersion;
    out[1] = k;
    out[2] = static_cast<uint8_t>(cue_index & 0xFF);
    out[3] = static_cast<uint8_t>((cue_index >> 8) & 0xFF);
    return true;
}

bool decode_feedback(const uint8_t* data, size_t len, RemoteFeedback& out) {
    if (data == nullptr || len != kFeedbackSize) return false;
    if (data[0] != kProtocolVersion) return false;
    uint8_t k = data[1];
    if (k < 0x01 || k > 0x05) return false;
    out.kind = static_cast<FeedbackKind>(k);
    out.cue_index = read_u16_le(data + 2);
    return true;
}

std::string clamp_utf8(const std::string& s, size_t max_bytes) {
    if (s.size() <= max_bytes) {
        // Still guarantee no partial sequences enter the state.
        if (is_valid_utf8(reinterpret_cast<const uint8_t*>(s.data()), s.size())) {
            return s;
        }
        // Malformed input: keep only the longest valid prefix.
        for (size_t cut = s.size(); cut > 0; --cut) {
            if (is_valid_utf8(reinterpret_cast<const uint8_t*>(s.data()), cut)) {
                return s.substr(0, cut);
            }
        }
        return std::string();
    }
    // Longest valid UTF-8 prefix that fits max_bytes without splitting a char.
    for (size_t cut = max_bytes; cut > 0; --cut) {
        if (is_valid_utf8(reinterpret_cast<const uint8_t*>(s.data()), cut)) {
            return s.substr(0, cut);
        }
    }
    return std::string();
}

size_t encode_state(const RemoteState& s, uint8_t* out) {
    if (out == nullptr) return 0;
    if (s.step > 5) return 0;
    if (static_cast<uint8_t>(s.subtitle_mode) > 3) return 0;

    std::string title = clamp_utf8(s.title, kTitleMaxBytes);

    uint8_t flags = 0;
    if (s.is_playing) flags |= kFlagPlaying;
    if (s.drill_mode) flags |= kFlagDrillMode;
    if (s.current_cue_needs_work) flags |= kFlagCueNeedsWork;
    if (s.audio_only) flags |= kFlagAudioOnly;
    if (s.ab_loop_active) flags |= kFlagAbLoopActive;

    out[0] = kProtocolVersion;
    out[1] = flags;
    out[2] = s.step;
    out[3] = static_cast<uint8_t>(s.subtitle_mode);
    out[4] = static_cast<uint8_t>(s.pass_count & 0xFF);
    out[5] = static_cast<uint8_t>((s.pass_count >> 8) & 0xFF);
    out[6] = static_cast<uint8_t>(s.pass_target & 0xFF);
    out[7] = static_cast<uint8_t>((s.pass_target >> 8) & 0xFF);
    out[8] = static_cast<uint8_t>(s.cue_index & 0xFF);
    out[9] = static_cast<uint8_t>((s.cue_index >> 8) & 0xFF);
    out[10] = static_cast<uint8_t>(s.cue_total & 0xFF);
    out[11] = static_cast<uint8_t>((s.cue_total >> 8) & 0xFF);
    out[12] = static_cast<uint8_t>(s.drill_count & 0xFF);
    out[13] = static_cast<uint8_t>((s.drill_count >> 8) & 0xFF);
    out[14] = s.rate_x100;
    out[15] = static_cast<uint8_t>(title.size());

    for (size_t i = 0; i < title.size(); ++i) {
        out[kStateHeaderSize + i] = static_cast<uint8_t>(title[i]);
    }
    return kStateHeaderSize + title.size();
}

bool decode_state(const uint8_t* data, size_t len, RemoteState& out) {
    if (data == nullptr || len < kStateHeaderSize) return false;
    if (data[0] != kProtocolVersion) return false;

    uint8_t title_len = data[15];
    if (title_len > kTitleMaxBytes) return false;
    if (len != kStateHeaderSize + title_len) return false;

    uint8_t step = data[2];
    if (step > 5) return false;
    uint8_t sub = data[3];
    if (sub > 3) return false;

    if (title_len > 0 &&
        !is_valid_utf8(data + kStateHeaderSize, title_len)) {
        return false;
    }

    RemoteState r;
    uint8_t flags = data[1];
    r.is_playing = (flags & kFlagPlaying) != 0;
    r.drill_mode = (flags & kFlagDrillMode) != 0;
    r.current_cue_needs_work = (flags & kFlagCueNeedsWork) != 0;
    r.audio_only = (flags & kFlagAudioOnly) != 0;
    r.ab_loop_active = (flags & kFlagAbLoopActive) != 0;
    r.step = step;
    r.subtitle_mode = static_cast<SubtitleMode>(sub);
    r.pass_count = read_u16_le(data + 4);
    r.pass_target = read_u16_le(data + 6);
    r.cue_index = read_u16_le(data + 8);
    r.cue_total = read_u16_le(data + 10);
    r.drill_count = read_u16_le(data + 12);
    r.rate_x100 = data[14];
    r.title.assign(reinterpret_cast<const char*>(data + kStateHeaderSize), title_len);

    out = r;
    return true;
}

}  // namespace jojo
