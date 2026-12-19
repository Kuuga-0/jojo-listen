// ------------------------------------------------------------------
// JoJo Remote — host unit tests (pio test -e native).
//
// Covers 100% of the hardware-independent core:
//   protocol   : encode/decode round-trips, golden bytes, rejects,
//                UTF-8 title clamping
//   input      : every gesture + debounce, multi-click window,
//                hold+rotate suppression, fast-spin aggregation,
//                millis() wrap-around
//   feedback   : tone sequences, mute, Needs-work double chirp + wake
//   display    : label formatting, auto-dim/sleep/wake transitions
// ------------------------------------------------------------------
#include <unity.h>

#include <cstring>
#include <string>

#include "display_model.hpp"
#include "feedback_engine.hpp"
#include "input_machine.hpp"
#include "protocol.hpp"

using namespace jojo;

// ---- helpers ---------------------------------------------------------

static bool array_eq(const uint8_t* a, const uint8_t* b, size_t n) {
    return std::memcmp(a, b, n) == 0;
}

// Advance an InputMachine through a press/release with fine ticks.
static InputAction press_release(InputMachine& im, uint32_t down_ms,
                                 uint32_t up_ms, uint32_t settle_ms) {
    InputAction last;
    for (uint32_t t = down_ms; t <= up_ms; t += 5) {
        InputAction a = im.tick(t, true, 0);
        if (a.event != InputEvent::None) last = a;
    }
    // release
    for (uint32_t t = up_ms; t <= up_ms + 20; t += 5) {
        InputAction a = im.tick(t, false, 0);
        if (a.event != InputEvent::None) last = a;
    }
    // settle through the multi-click window
    for (uint32_t t = up_ms + 20; t <= settle_ms; t += 5) {
        InputAction a = im.tick(t, false, 0);
        if (a.event != InputEvent::None) last = a;
    }
    return last;
}

void setUp(void) {}
void tearDown(void) {}

// =====================================================================
// PROTOCOL — commands
// =====================================================================

void test_command_golden_bytes(void) {
    uint8_t out[4];
    TEST_ASSERT_TRUE(encode_command(7, CommandOpcode::TogglePlayPause, 0, out));
    const uint8_t golden1[4] = {0x01, 0x07, 0x01, 0x00};
    TEST_ASSERT_TRUE(array_eq(out, golden1, 4));

    TEST_ASSERT_TRUE(encode_command(1, CommandOpcode::NextCue, 3, out));
    const uint8_t golden2[4] = {0x01, 0x01, 0x02, 0x03};
    TEST_ASSERT_TRUE(array_eq(out, golden2, 4));

    TEST_ASSERT_TRUE(encode_command(200, CommandOpcode::CycleSpeed, -1, out));
    const uint8_t golden3[4] = {0x01, 0xC8, 0x06, 0xFF};  // -1 = 0xFF (i8)
    TEST_ASSERT_TRUE(array_eq(out, golden3, 4));

    TEST_ASSERT_TRUE(encode_command(0, CommandOpcode::RequestStateSync, 0, out));
    const uint8_t golden4[4] = {0x01, 0x00, 0x0A, 0x00};
    TEST_ASSERT_TRUE(array_eq(out, golden4, 4));
}

void test_command_roundtrip_all_opcodes(void) {
    struct Case { CommandOpcode op; int8_t arg; };
    const Case cases[] = {
        {CommandOpcode::TogglePlayPause, 0},
        {CommandOpcode::NextCue, 1},
        {CommandOpcode::NextCue, 127},
        {CommandOpcode::PrevCue, 1},
        {CommandOpcode::PrevCue, 127},
        {CommandOpcode::ToggleDrill, 0},
        {CommandOpcode::ToggleNeedsWork, 0},
        {CommandOpcode::CycleSpeed, 1},
        {CommandOpcode::CycleSpeed, -1},
        {CommandOpcode::CycleSubtitleMode, 0},
        {CommandOpcode::AdvanceAbLoop, 0},
        {CommandOpcode::AdjustPass, 1},
        {CommandOpcode::AdjustPass, -1},
        {CommandOpcode::RequestStateSync, 0},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        uint8_t out[4];
        TEST_ASSERT_TRUE_MESSAGE(
            encode_command(static_cast<uint8_t>(i + 1), cases[i].op, cases[i].arg, out),
            "encode should accept valid case");
        CommandPacket p;
        TEST_ASSERT_TRUE_MESSAGE(decode_command(out, 4, p), "decode should accept");
        TEST_ASSERT_EQUAL_UINT8(i + 1, p.seq);
        TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(cases[i].op),
                                static_cast<uint8_t>(p.opcode));
        TEST_ASSERT_EQUAL_INT8(cases[i].arg, p.arg);
    }
}

void test_command_encode_rejects_invalid(void) {
    uint8_t out[4] = {0, 0, 0, 0};
    TEST_ASSERT_FALSE(encode_command(0, CommandOpcode::NextCue, 0, out));
    TEST_ASSERT_FALSE(encode_command(0, CommandOpcode::NextCue, -1, out));
    TEST_ASSERT_FALSE(encode_command(0, CommandOpcode::NextCue, -128, out));
    TEST_ASSERT_FALSE(encode_command(0, CommandOpcode::CycleSpeed, 0, out));
    TEST_ASSERT_FALSE(encode_command(0, CommandOpcode::CycleSpeed, 2, out));
    TEST_ASSERT_FALSE(encode_command(0, CommandOpcode::AdjustPass, 0, out));
    TEST_ASSERT_FALSE(encode_command(0, CommandOpcode::TogglePlayPause, 1, out));
    // On failure nothing is written.
    TEST_ASSERT_EQUAL_UINT8(0, out[0]);
}

void test_command_decode_rejects_invalid(void) {
    CommandPacket p;
    const uint8_t wrong_len[3] = {0x01, 0x00, 0x01};
    TEST_ASSERT_FALSE(decode_command(wrong_len, 3, p));
    TEST_ASSERT_FALSE(decode_command(nullptr, 4, p));

    const uint8_t wrong_ver[4] = {0x02, 0x00, 0x01, 0x00};
    TEST_ASSERT_FALSE(decode_command(wrong_ver, 4, p));

    const uint8_t wrong_op[4] = {0x01, 0x00, 0x0B, 0x00};
    TEST_ASSERT_FALSE(decode_command(wrong_op, 4, p));

    const uint8_t zero_op[4] = {0x01, 0x00, 0x00, 0x00};
    TEST_ASSERT_FALSE(decode_command(zero_op, 4, p));

    // arg out of opcode range
    const uint8_t bad_arg[4] = {0x01, 0x00, 0x02, 0x00};  // NextCue steps=0
    TEST_ASSERT_FALSE(decode_command(bad_arg, 4, p));
    const uint8_t bad_arg2[4] = {0x01, 0x00, 0x06, 0x02};  // CycleSpeed +2
    TEST_ASSERT_FALSE(decode_command(bad_arg2, 4, p));
}

// =====================================================================
// PROTOCOL — feedback
// =====================================================================

void test_feedback_golden_and_roundtrip(void) {
    uint8_t out[4];
    TEST_ASSERT_TRUE(encode_feedback(FeedbackKind::LineCross, kNoCueIndex, out));
    const uint8_t golden1[4] = {0x01, 0x01, 0xFF, 0xFF};
    TEST_ASSERT_TRUE(array_eq(out, golden1, 4));

    TEST_ASSERT_TRUE(encode_feedback(FeedbackKind::NeedsWorkCue, 42, out));
    const uint8_t golden2[4] = {0x01, 0x02, 0x2A, 0x00};  // LE 42
    TEST_ASSERT_TRUE(array_eq(out, golden2, 4));

    TEST_ASSERT_TRUE(encode_feedback(FeedbackKind::PassIncremented, 0x1234, out));
    const uint8_t golden3[4] = {0x01, 0x04, 0x34, 0x12};
    TEST_ASSERT_TRUE(array_eq(out, golden3, 4));

    RemoteFeedback f;
    TEST_ASSERT_TRUE(decode_feedback(golden2, 4, f));
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(FeedbackKind::NeedsWorkCue),
                            static_cast<uint8_t>(f.kind));
    TEST_ASSERT_EQUAL_UINT16(42, f.cue_index);

    // 0xFFFF decodes back to kNoCueIndex.
    TEST_ASSERT_TRUE(decode_feedback(golden1, 4, f));
    TEST_ASSERT_EQUAL_UINT16(kNoCueIndex, f.cue_index);
}

void test_feedback_rejects_invalid(void) {
    uint8_t out[4] = {0, 0, 0, 0};
    TEST_ASSERT_FALSE(encode_feedback(static_cast<FeedbackKind>(0x00), 0, out));
    TEST_ASSERT_FALSE(encode_feedback(static_cast<FeedbackKind>(0x06), 0, out));

    RemoteFeedback f;
    const uint8_t bad_len[4] = {0x01, 0x01, 0xFF};
    TEST_ASSERT_FALSE(decode_feedback(bad_len, 3, f));
    const uint8_t bad_ver[4] = {0x00, 0x01, 0x00, 0x00};
    TEST_ASSERT_FALSE(decode_feedback(bad_ver, 4, f));
    const uint8_t bad_kind[4] = {0x01, 0x07, 0x00, 0x00};
    TEST_ASSERT_FALSE(decode_feedback(bad_kind, 4, f));
}

// =====================================================================
// PROTOCOL — state
// =====================================================================

void test_state_golden_bytes(void) {
    RemoteState s;
    s.is_playing = true;
    s.drill_mode = false;
    s.current_cue_needs_work = true;
    s.audio_only = false;
    s.ab_loop_active = true;
    s.step = 5;
    s.subtitle_mode = SubtitleMode::Dual;
    s.pass_count = 12;
    s.pass_target = 100;
    s.cue_index = 3;
    s.cue_total = 128;
    s.drill_count = 4;
    s.rate_x100 = 125;
    s.title = "My Clip";

    uint8_t out[kStateMaxSize];
    size_t n = encode_state(s, out);
    TEST_ASSERT_EQUAL_UINT32(kStateHeaderSize + 7, n);  // 16 + "My Clip"

    // header, hand-checked
    TEST_ASSERT_EQUAL_UINT8(0x01, out[0]);
    TEST_ASSERT_EQUAL_UINT8(kFlagPlaying | kFlagCueNeedsWork | kFlagAbLoopActive, out[1]);
    TEST_ASSERT_EQUAL_UINT8(5, out[2]);
    TEST_ASSERT_EQUAL_UINT8(3, out[3]);  // Dual
    TEST_ASSERT_EQUAL_UINT8(12, out[4]);   TEST_ASSERT_EQUAL_UINT8(0, out[5]);   // pass 12
    TEST_ASSERT_EQUAL_UINT8(100, out[6]);  TEST_ASSERT_EQUAL_UINT8(0, out[7]);  // target 100
    TEST_ASSERT_EQUAL_UINT8(3, out[8]);    TEST_ASSERT_EQUAL_UINT8(0, out[9]);   // cue 3
    TEST_ASSERT_EQUAL_UINT8(128, out[10]); TEST_ASSERT_EQUAL_UINT8(0, out[11]); // total 128
    TEST_ASSERT_EQUAL_UINT8(4, out[12]);   TEST_ASSERT_EQUAL_UINT8(0, out[13]);  // drill 4
    TEST_ASSERT_EQUAL_UINT8(125, out[14]);
    TEST_ASSERT_EQUAL_UINT8(7, out[15]);
    TEST_ASSERT_EQUAL_UINT8('M', out[16]);
    TEST_ASSERT_EQUAL_UINT8('p', out[22]);

    // round trip
    RemoteState r;
    TEST_ASSERT_TRUE(decode_state(out, n, r));
    TEST_ASSERT_TRUE(r.is_playing);
    TEST_ASSERT_FALSE(r.drill_mode);
    TEST_ASSERT_TRUE(r.current_cue_needs_work);
    TEST_ASSERT_FALSE(r.audio_only);
    TEST_ASSERT_TRUE(r.ab_loop_active);
    TEST_ASSERT_EQUAL_UINT8(5, r.step);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(SubtitleMode::Dual),
                            static_cast<uint8_t>(r.subtitle_mode));
    TEST_ASSERT_EQUAL_UINT16(12, r.pass_count);
    TEST_ASSERT_EQUAL_UINT16(100, r.pass_target);
    TEST_ASSERT_EQUAL_UINT16(3, r.cue_index);
    TEST_ASSERT_EQUAL_UINT16(128, r.cue_total);
    TEST_ASSERT_EQUAL_UINT16(4, r.drill_count);
    TEST_ASSERT_EQUAL_UINT8(125, r.rate_x100);
    TEST_ASSERT_EQUAL_STRING("My Clip", r.title.c_str());
}

void test_state_empty_title_and_no_cue(void) {
    RemoteState s;
    s.title = "";
    s.cue_index = kNoCueIndex;
    s.cue_total = 0;
    uint8_t out[kStateMaxSize];
    size_t n = encode_state(s, out);
    TEST_ASSERT_EQUAL_UINT32(kStateHeaderSize, n);
    TEST_ASSERT_EQUAL_UINT8(0, out[15]);

    RemoteState r;
    TEST_ASSERT_TRUE(decode_state(out, n, r));
    TEST_ASSERT_TRUE(r.title.empty());
    TEST_ASSERT_EQUAL_UINT16(kNoCueIndex, r.cue_index);
}

void test_state_utf8_clamping(void) {
    // 17 x U+3042 (3 bytes each) = 51 bytes -> clamped to 16 chars = 48 bytes.
    std::string big;
    for (int i = 0; i < 17; ++i) big += "\xe3\x81\x82";
    std::string clamped = clamp_utf8(big, kTitleMaxBytes);
    TEST_ASSERT_EQUAL_UINT32(48, clamped.size());
    TEST_ASSERT_EQUAL_UINT32(16, clamped.size() / 3);

    RemoteState s;
    s.title = big;
    uint8_t out[kStateMaxSize];
    size_t n = encode_state(s, out);
    TEST_ASSERT_EQUAL_UINT32(kStateMaxSize, n);
    TEST_ASSERT_EQUAL_UINT8(48, out[15]);

    RemoteState r;
    TEST_ASSERT_TRUE(decode_state(out, n, r));
    TEST_ASSERT_EQUAL_UINT32(48, r.title.size());
    TEST_ASSERT_TRUE(r.title == clamped);

    // A short ASCII title passes through untouched.
    std::string short_ascii = "hello";
    TEST_ASSERT_TRUE(clamp_utf8(short_ascii, kTitleMaxBytes) == short_ascii);
}

void test_state_decode_rejects_invalid(void) {
    RemoteState r;
    uint8_t buf[kStateMaxSize] = {};

    // too short
    TEST_ASSERT_FALSE(decode_state(buf, 15, r));
    TEST_ASSERT_FALSE(decode_state(nullptr, 16, r));

    // wrong version
    uint8_t base[kStateHeaderSize] = {};
    base[0] = 0x01;
    base[15] = 0;
    std::memcpy(buf, base, kStateHeaderSize);
    buf[0] = 0x02;
    TEST_ASSERT_FALSE(decode_state(buf, kStateHeaderSize, r));
    buf[0] = 0x01;

    // title_len disagrees with the packet length
    buf[15] = 4;
    TEST_ASSERT_FALSE(decode_state(buf, kStateHeaderSize, r));
    buf[15] = 0;
    TEST_ASSERT_FALSE(decode_state(buf, kStateHeaderSize + 4, r));
    TEST_ASSERT_TRUE(decode_state(buf, kStateHeaderSize, r));

    // title_len exceeds kTitleMaxBytes
    buf[15] = kTitleMaxBytes + 1;
    TEST_ASSERT_FALSE(decode_state(buf, kStateHeaderSize, r));
    buf[15] = 0;

    // step > 5
    buf[2] = 6;
    TEST_ASSERT_FALSE(decode_state(buf, kStateHeaderSize, r));
    buf[2] = 0;

    // subtitle mode 4
    buf[3] = 4;
    TEST_ASSERT_FALSE(decode_state(buf, kStateHeaderSize, r));
    buf[3] = 0;

    // invalid UTF-8 in the title: 0xFF is never a valid lead/continuation start
    buf[15] = 2;
    buf[16] = 0xFF;
    buf[17] = 0x41;
    TEST_ASSERT_FALSE(decode_state(buf, kStateHeaderSize + 2, r));

    // truncated multibyte sequence at the title end
    buf[15] = 2;
    buf[16] = 0xE3;  // lead byte expecting 2 continuations
    buf[17] = 0x81;
    TEST_ASSERT_FALSE(decode_state(buf, kStateHeaderSize + 2, r));
}

void test_state_encode_rejects_invalid_fields(void) {
    RemoteState s;
    s.step = 6;
    uint8_t out[kStateMaxSize];
    TEST_ASSERT_EQUAL_UINT32(0, encode_state(s, out));
    s.step = 0;
    s.subtitle_mode = static_cast<SubtitleMode>(4);
    TEST_ASSERT_EQUAL_UINT32(0, encode_state(s, out));
}

// =====================================================================
// INPUT MACHINE
// =====================================================================

void test_input_single_click(void) {
    InputMachine im;
    // press at t=100 (stable at 115), release at t=150 (stable at 165),
    // window expires at 465.
    InputAction a = press_release(im, 100, 150, 600);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::TogglePlayPause),
                            static_cast<uint8_t>(a.event));
    TEST_ASSERT_EQUAL_INT8(0, a.arg);
}

void test_input_double_click_clean(void) {
    InputMachine im;
    InputAction last;

    // first click
    for (uint32_t t = 100; t <= 140; t += 5) im.tick(t, true, 0);
    for (uint32_t t = 145; t <= 160; t += 5) im.tick(t, false, 0);
    // second click begins well within 300ms
    for (uint32_t t = 200; t <= 240; t += 5) {
        InputAction a = im.tick(t, true, 0);
        if (a.event != InputEvent::None) last = a;
    }
    for (uint32_t t = 245; t <= 260; t += 5) im.tick(t, false, 0);
    // settle past the window
    for (uint32_t t = 260; t <= 600; t += 10) {
        InputAction a = im.tick(t, false, 0);
        if (a.event != InputEvent::None) last = a;
    }
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::ToggleDrill),
                            static_cast<uint8_t>(last.event));
}

void test_input_triple_click_mutes(void) {
    InputMachine im;
    InputAction last;
    // three clicks: 100-140, 200-240, 300-340; settle after.
    for (uint32_t t = 100; t <= 140; t += 5) im.tick(t, true, 0);
    for (uint32_t t = 145; t <= 160; t += 5) im.tick(t, false, 0);
    for (uint32_t t = 200; t <= 240; t += 5) {
        InputAction a = im.tick(t, true, 0);
        if (a.event != InputEvent::None) last = a;
    }
    for (uint32_t t = 245; t <= 260; t += 5) im.tick(t, false, 0);
    for (uint32_t t = 300; t <= 340; t += 5) {
        InputAction a = im.tick(t, true, 0);
        if (a.event != InputEvent::None) last = a;
    }
    for (uint32_t t = 345; t <= 360; t += 5) im.tick(t, false, 0);
    for (uint32_t t = 360; t <= 700; t += 10) {
        InputAction a = im.tick(t, false, 0);
        if (a.event != InputEvent::None) last = a;
    }
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::ToggleBuzzerMute),
                            static_cast<uint8_t>(last.event));
}

void test_input_long_press_needs_work(void) {
    InputMachine im;
    InputAction long_evt, very_long_evt;
    // press at 1000; debounced stable at 1015; 600ms later -> 1615.
    for (uint32_t t = 1000; t <= 1610; t += 5) {
        InputAction a = im.tick(t, true, 0);
        if (a.event != InputEvent::None) long_evt = a;
    }
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::None),
                            static_cast<uint8_t>(long_evt.event));  // not yet
    for (uint32_t t = 1615; t <= 1620; t += 5) {
        InputAction a = im.tick(t, true, 0);
        if (a.event != InputEvent::None) long_evt = a;
    }
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::ToggleNeedsWork),
                            static_cast<uint8_t>(long_evt.event));
    // release afterwards: no click action
    InputAction after_release;
    for (uint32_t t = 1621; t <= 1700; t += 5) {
        InputAction a = im.tick(t, t <= 1640, 0);
        if (a.event != InputEvent::None) after_release = a;
    }
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::None),
                            static_cast<uint8_t>(after_release.event));
    (void)very_long_evt;
}

void test_input_very_long_press_subtitle_mode(void) {
    InputMachine im;
    bool needs_work = false, subtitle_mode = false;
    // press at 1000 (stable 1015): 600ms -> 1615, 1800ms -> 2815.
    for (uint32_t t = 1000; t <= 2820; t += 5) {
        InputAction a = im.tick(t, true, 0);
        if (a.event == InputEvent::ToggleNeedsWork) needs_work = true;
        if (a.event == InputEvent::CycleSubtitleMode) subtitle_mode = true;
    }
    TEST_ASSERT_TRUE(needs_work);
    TEST_ASSERT_TRUE(subtitle_mode);
}

void test_input_encoder_next_prev_cue(void) {
    InputMachine im;
    // single CW detent at t=1000 -> NextCue(1) after the 250ms window.
    InputAction a = im.tick(1000, false, 1);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::None),
                            static_cast<uint8_t>(a.event));
    a = im.tick(1249, false, 0);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::None),
                            static_cast<uint8_t>(a.event));  // window not yet closed
    a = im.tick(1250, false, 0);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::NextCue),
                            static_cast<uint8_t>(a.event));
    TEST_ASSERT_EQUAL_INT8(1, a.arg);

    // CCW single detent -> PrevCue(1)
    InputMachine im2;
    im2.tick(2000, false, -1);
    InputAction b = im2.tick(2250, false, 0);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::PrevCue),
                            static_cast<uint8_t>(b.event));
    TEST_ASSERT_EQUAL_INT8(1, b.arg);
}

void test_input_fast_spin_aggregates(void) {
    InputMachine im;
    // +1 at 1000, +2 at 1010, +2 at 1030, all inside the window -> one NextCue(5).
    im.tick(1000, false, 1);
    im.tick(1010, false, 2);
    im.tick(1030, false, 2);
    // keep ticking without rotation; window closes 250ms after last rotation.
    InputAction a;
    for (uint32_t t = 1035; t <= 1300; t += 5) {
        a = im.tick(t, false, 0);
        if (a.event != InputEvent::None) break;
    }
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::NextCue),
                            static_cast<uint8_t>(a.event));
    TEST_ASSERT_EQUAL_INT8(5, a.arg);
    // and the machine is quiet afterwards (single aggregated event).
    for (uint32_t t = 1305; t <= 1500; t += 5) {
        a = im.tick(t, false, 0);
        TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::None),
                                 static_cast<uint8_t>(a.event));
    }
}

void test_input_spin_net_zero_no_event(void) {
    InputMachine im;
    im.tick(1000, false, 1);
    im.tick(1010, false, -1);
    InputAction a;
    for (uint32_t t = 1015; t <= 1300; t += 5) {
        a = im.tick(t, false, 0);
        TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::None),
                                 static_cast<uint8_t>(a.event));
    }
}

void test_input_hold_rotate_speed_and_suppressed_click(void) {
    InputMachine im;
    // press at 1000 (stable 1015)
    for (uint32_t t = 1000; t <= 1015; t += 5) im.tick(t, true, 0);
    // rotate CW while held -> CycleSpeedUp(+1)
    InputAction a = im.tick(1020, true, 1);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::CycleSpeedUp),
                            static_cast<uint8_t>(a.event));
    TEST_ASSERT_EQUAL_INT8(1, a.arg);
    // rotate CCW while held -> CycleSpeedDown(-1)
    a = im.tick(1030, true, -1);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::CycleSpeedDown),
                            static_cast<uint8_t>(a.event));
    TEST_ASSERT_EQUAL_INT8(-1, a.arg);
    // release: the click is suppressed (no TogglePlayPause ever)
    bool any_event = false;
    for (uint32_t t = 1035; t <= 1400; t += 5) {
        a = im.tick(t, t <= 1050, 0);
        if (a.event != InputEvent::None) any_event = true;
    }
    TEST_ASSERT_FALSE(any_event);  // release after hold+rotate is silent
}

void test_input_hold_rotate_suppresses_needs_work(void) {
    InputMachine im;
    // press at 1000, rotate at 1020, keep holding past 600ms:
    // no ToggleNeedsWork (rotation cancels the hold).
    for (uint32_t t = 1000; t <= 1015; t += 5) im.tick(t, true, 0);
    im.tick(1020, true, 2);
    bool needs_work = false;
    for (uint32_t t = 1025; t <= 3000; t += 5) {
        InputAction a = im.tick(t, true, 0);
        if (a.event == InputEvent::ToggleNeedsWork) needs_work = true;
    }
    TEST_ASSERT_FALSE(needs_work);
}

void test_input_debounce_ignores_bounce(void) {
    InputMachine im;
    // a contact bounce: up at 100, down at 103, up at 106 — under the
    // 15ms debounce, the stable state must never register a press.
    im.tick(100, true, 0);
    im.tick(103, false, 0);
    im.tick(106, true, 0);
    im.tick(109, false, 0);
    // a real press afterwards behaves normally (fresh single click).
    InputAction a = press_release(im, 200, 250, 700);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::TogglePlayPause),
                            static_cast<uint8_t>(a.event));
}

void test_input_wraparound(void) {
    InputMachine im;
    // Start just below the u32 rollover; the spin window must still
    // close 250ms later with modular arithmetic (0xFFFFFFF0 + 250
    // wraps to 0xEA = 234).
    const uint32_t base = 0xFFFFFFF0;
    im.tick(base, false, 1);
    InputAction a = im.tick(233, false, 0);  // 249ms modular: not yet
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::None),
                            static_cast<uint8_t>(a.event));
    a = im.tick(234, false, 0);  // 250ms modular: flush
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::NextCue),
                            static_cast<uint8_t>(a.event));
    TEST_ASSERT_EQUAL_INT8(1, a.arg);

    // a click across the rollover
    InputMachine im2;
    uint32_t t = base;
    for (int i = 0; i < 5; ++i) {  // press across the rollover
        im2.tick(t, true, 0);
        t += 5;
    }
    for (int i = 0; i < 4; ++i) {  // release; stable ~23
        im2.tick(t, false, 0);
        t += 5;
    }
    InputAction last;
    while (t <= 400) {  // click window expires 300ms after release
        InputAction r = im2.tick(t, false, 0);
        if (r.event != InputEvent::None) last = r;
        t += 5;
    }
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::TogglePlayPause),
                            static_cast<uint8_t>(last.event));
}

void test_input_click_then_rotate_flushes_click(void) {
    InputMachine im;
    // single click released, then a rotation arrives BEFORE the 300ms
    // window expires: the click must flush immediately, rotation then
    // aggregates normally.
    for (uint32_t t = 100; t <= 140; t += 5) im.tick(t, true, 0);
    for (uint32_t t = 145; t <= 160; t += 5) im.tick(t, false, 0);
    InputAction a = im.tick(200, false, 1);  // rotate during click window
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::TogglePlayPause),
                            static_cast<uint8_t>(a.event));
    a = im.tick(450, false, 0);  // spin window closes
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(InputEvent::NextCue),
                            static_cast<uint8_t>(a.event));
    TEST_ASSERT_EQUAL_INT8(1, a.arg);
}

// =====================================================================
// FEEDBACK ENGINE
// =====================================================================

void test_feedback_line_cross_tick(void) {
    FeedbackEngine fe;
    TEST_ASSERT_TRUE(fe.start(FeedbackKind::LineCross, 1000));
    fe.tick(1000);
    TEST_ASSERT_TRUE(fe.active());
    TEST_ASSERT_EQUAL_UINT16(0, fe.step_index());
    TEST_ASSERT_TRUE(fe.hw_tone(1000).on);
    TEST_ASSERT_EQUAL_UINT16(1800, fe.hw_tone(1000).freq_hz);

    fe.tick(1017);
    TEST_ASSERT_EQUAL_UINT16(0, fe.step_index());  // 17 < 18
    TEST_ASSERT_TRUE(fe.hw_tone(1017).on);
    fe.tick(1018);
    TEST_ASSERT_EQUAL_UINT16(FeedbackEngine::kInvalidStep, fe.step_index());
    TEST_ASSERT_FALSE(fe.hw_tone(1018).on);
    TEST_ASSERT_FALSE(fe.active());
    TEST_ASSERT_FALSE(fe.pulse_active(1018));  // LineCross has no visual
}

void test_feedback_needs_work_double_chirp(void) {
    FeedbackEngine fe;
    TEST_ASSERT_TRUE(fe.start(FeedbackKind::NeedsWorkCue, 2000));
    TEST_ASSERT_TRUE(fe.consume_wake());  // one-shot wake flag
    TEST_ASSERT_FALSE(fe.consume_wake());

    // Step 0 spans 35ms tone + 65ms pause = 100ms total.
    fe.tick(2000);
    TEST_ASSERT_EQUAL_UINT16(0, fe.step_index());
    TEST_ASSERT_TRUE(fe.hw_tone(2000).on);
    TEST_ASSERT_EQUAL_UINT16(2400, fe.hw_tone(2000).freq_hz);

    fe.tick(2034);
    TEST_ASSERT_EQUAL_UINT16(0, fe.step_index());
    TEST_ASSERT_TRUE(fe.hw_tone(2034).on);   // last ms of the tone
    fe.tick(2036);
    TEST_ASSERT_EQUAL_UINT16(0, fe.step_index());  // inside the 65ms pause
    TEST_ASSERT_FALSE(fe.hw_tone(2036).on);

    fe.tick(2099);
    TEST_ASSERT_EQUAL_UINT16(0, fe.step_index());  // still within pause
    fe.tick(2100);                                  // 35+65 = 100ms: step 1
    TEST_ASSERT_EQUAL_UINT16(1, fe.step_index());
    TEST_ASSERT_TRUE(fe.hw_tone(2100).on);
    TEST_ASSERT_EQUAL_UINT16(3000, fe.hw_tone(2100).freq_hz);

    fe.tick(2144);
    TEST_ASSERT_TRUE(fe.hw_tone(2144).on);   // last ms of the second chirp
    fe.tick(2145);                            // 45ms later the sequence ends
    TEST_ASSERT_FALSE(fe.active());
    TEST_ASSERT_EQUAL_UINT16(FeedbackEngine::kInvalidStep, fe.step_index());
    TEST_ASSERT_FALSE(fe.hw_tone(2145).on);

    // amber pulse + still visible within 500ms of start
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(PulseKind::AmberNeedsWork),
                            static_cast<uint8_t>(fe.pulse_kind()));
    TEST_ASSERT_TRUE(fe.pulse_active(2400));
    TEST_ASSERT_FALSE(fe.pulse_active(2501));
}

void test_feedback_muted_silences_tone_keeps_pulse_and_wake(void) {
    FeedbackEngine fe;
    fe.set_muted(true);
    TEST_ASSERT_TRUE(fe.muted());
    TEST_ASSERT_TRUE(fe.start(FeedbackKind::NeedsWorkCue, 5000));
    fe.tick(5000);
    TEST_ASSERT_EQUAL_UINT16(FeedbackEngine::kInvalidStep, fe.step_index());
    TEST_ASSERT_FALSE(fe.hw_tone(5000).on);
    // visual pulse and wake still raise
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(PulseKind::AmberNeedsWork),
                            static_cast<uint8_t>(fe.pulse_kind()));
    TEST_ASSERT_TRUE(fe.pulse_active(5000));
    TEST_ASSERT_TRUE(fe.consume_wake());
}

void test_feedback_pass_incremented_chime(void) {
    FeedbackEngine fe;
    TEST_ASSERT_TRUE(fe.start(FeedbackKind::PassIncremented, 100));
    fe.tick(100);
    TEST_ASSERT_EQUAL_UINT16(0, fe.step_index());
    TEST_ASSERT_TRUE(fe.hw_tone(100).on);
    TEST_ASSERT_EQUAL_UINT16(1600, fe.hw_tone(100).freq_hz);

    fe.tick(139);
    TEST_ASSERT_TRUE(fe.hw_tone(139).on);  // last ms of 1600Hz
    fe.tick(140);
    // 1600Hz 40ms + 10ms pause: still step 0, silent during the pause
    TEST_ASSERT_EQUAL_UINT16(0, fe.step_index());
    TEST_ASSERT_FALSE(fe.hw_tone(140).on);
    fe.tick(150);  // 40+10 = 50ms: step 1 starts
    TEST_ASSERT_EQUAL_UINT16(1, fe.step_index());
    TEST_ASSERT_TRUE(fe.hw_tone(150).on);
    TEST_ASSERT_EQUAL_UINT16(2200, fe.hw_tone(150).freq_hz);

    fe.tick(209);
    TEST_ASSERT_TRUE(fe.active());
    fe.tick(210);  // 60ms later
    TEST_ASSERT_FALSE(fe.active());
    // iris pulse for the pass chime
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(PulseKind::Iris),
                            static_cast<uint8_t>(fe.pulse_kind()));
    TEST_ASSERT_FALSE(fe.wake_pending());
}

void test_feedback_drill_and_ack_and_restart(void) {
    FeedbackEngine fe;
    TEST_ASSERT_TRUE(fe.start(FeedbackKind::DrillWrap, 0));
    fe.tick(0);
    TEST_ASSERT_EQUAL_UINT16(1200, fe.hw_tone(0).freq_hz);
    fe.tick(20);
    TEST_ASSERT_FALSE(fe.active());

    TEST_ASSERT_TRUE(fe.start(FeedbackKind::CommandAck, 100));
    fe.tick(100);
    TEST_ASSERT_EQUAL_UINT16(2000, fe.hw_tone(100).freq_hz);
    TEST_ASSERT_EQUAL_UINT16(12, fe.hw_tone(100).duration_ms);
    // latest wins: restart mid-sequence
    TEST_ASSERT_TRUE(fe.start(FeedbackKind::LineCross, 102));
    fe.tick(102);
    TEST_ASSERT_EQUAL_UINT16(1800, fe.hw_tone(102).freq_hz);

    // invalid kind is refused
    TEST_ASSERT_FALSE(fe.start(static_cast<FeedbackKind>(0x99), 200));
}

// =====================================================================
// DISPLAY MODEL
// =====================================================================

void test_display_labels(void) {
    DisplayModel m;
    m.set_ble_state(BleLinkState::Connected);
    TEST_ASSERT_EQUAL_STRING("BLE", m.ble_badge());
    m.set_ble_state(BleLinkState::Scanning);
    TEST_ASSERT_EQUAL_STRING("SCAN", m.ble_badge());

    RemoteState rs;
    rs.is_playing = true;
    rs.step = 3;
    rs.pass_count = 12;
    rs.pass_target = 100;
    rs.cue_index = 42;
    rs.cue_total = 128;
    rs.drill_mode = true;
    rs.drill_count = 7;
    rs.rate_x100 = 125;
    rs.subtitle_mode = SubtitleMode::Target;
    m.set_remote_state(rs);
    m.set_battery_pct(82);

    char buf[32];
    TEST_ASSERT_EQUAL_STRING("PLAY", m.play_state_label());
    m.step_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("STEP 3", buf);
    m.pass_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("12/100", buf);
    m.battery_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("82%", buf);
    m.cue_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("#42/128", buf);
    m.drill_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("DRILL x7", buf);
    m.rate_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("1.25x", buf);
    TEST_ASSERT_EQUAL_STRING("TGT", m.subtitle_mode_label());
    TEST_ASSERT_TRUE(m.drill_badge());
    TEST_ASSERT_FALSE(m.needs_work_active());

    rs.is_playing = false;
    rs.step = 0;
    rs.cue_index = kNoCueIndex;
    rs.subtitle_mode = SubtitleMode::Dual;
    rs.drill_mode = false;
    m.set_remote_state(rs);
    TEST_ASSERT_EQUAL_STRING("PAUSE", m.play_state_label());
    m.step_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("STEP -", buf);
    m.cue_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("-", buf);
    TEST_ASSERT_EQUAL_STRING("DUAL", m.subtitle_mode_label());
    TEST_ASSERT_FALSE(m.drill_badge());

    // rate 100 -> "1.00x", 50 -> "0.50x"
    rs.rate_x100 = 100;
    m.set_remote_state(rs);
    m.rate_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("1.00x", buf);
    rs.rate_x100 = 50;
    m.set_remote_state(rs);
    m.rate_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("0.50x", buf);
}

void test_display_subtitle_mode_labels(void) {
    DisplayModel m;
    RemoteState rs;
    rs.subtitle_mode = SubtitleMode::Off;
    m.set_remote_state(rs);
    TEST_ASSERT_EQUAL_STRING("OFF", m.subtitle_mode_label());
    rs.subtitle_mode = SubtitleMode::Native;
    m.set_remote_state(rs);
    TEST_ASSERT_EQUAL_STRING("NAT", m.subtitle_mode_label());
}

void test_display_battery_unknown(void) {
    DisplayModel m;
    m.set_battery_pct(DisplayModel::kBatteryUnknown);
    TEST_ASSERT_FALSE(m.battery_known());
    char buf[8];
    m.battery_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("--%", buf);
    m.set_battery_pct(150);  // clamps to 100
    TEST_ASSERT_TRUE(m.battery_known());
    m.battery_label(buf, sizeof(buf));
    TEST_ASSERT_EQUAL_STRING("100%", buf);
}

void test_display_auto_dim_sleep_wake(void) {
    DisplayModel m;
    m.mark_input_activity(0);
    m.tick(1000);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Awake),
                            static_cast<uint8_t>(m.backlight()));
    TEST_ASSERT_EQUAL_UINT8(kBrightnessAwake, m.brightness());

    // 15s idle -> dim
    m.tick(14999);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Awake),
                            static_cast<uint8_t>(m.backlight()));
    m.tick(15000);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Dim),
                            static_cast<uint8_t>(m.backlight()));
    TEST_ASSERT_EQUAL_UINT8(kBrightnessDim, m.brightness());

    // 45s idle -> sleep
    m.tick(44999);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Dim),
                            static_cast<uint8_t>(m.backlight()));
    m.tick(45000);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Sleep),
                            static_cast<uint8_t>(m.backlight()));
    TEST_ASSERT_EQUAL_UINT8(kBrightnessSleep, m.brightness());

    // any input wakes immediately
    m.mark_input_activity(45001);
    m.tick(45001);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Awake),
                            static_cast<uint8_t>(m.backlight()));

    // sleep again (idle is measured from the 45001 wake), then a
    // Needs-work external wake
    m.tick(95000);  // idle 49999 >= 45s
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Sleep),
                            static_cast<uint8_t>(m.backlight()));
    m.wake(95001);
    m.tick(95001);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Awake),
                            static_cast<uint8_t>(m.backlight()));
}

void test_display_flash_pulse(void) {
    DisplayModel m;
    TEST_ASSERT_FALSE(m.flash_active(100));
    m.apply_pulse(PulseKind::AmberNeedsWork, 100);
    TEST_ASSERT_TRUE(m.flash_active(104));
    TEST_ASSERT_TRUE(m.flash_active(599));
    TEST_ASSERT_FALSE(m.flash_active(601));  // 500ms window
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(PulseKind::AmberNeedsWork),
                            static_cast<uint8_t>(m.flash_kind()));
    m.clear_flash();
    TEST_ASSERT_FALSE(m.flash_active(200));
}

void test_display_flash_wakes_from_sleep(void) {
    DisplayModel m;
    m.mark_input_activity(0);
    m.tick(60000);  // long idle -> sleep
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Sleep),
                            static_cast<uint8_t>(m.backlight()));
    m.apply_pulse(PulseKind::AmberNeedsWork, 60001);  // NeedsWorkCue arrives
    m.tick(60001);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Awake),
                            static_cast<uint8_t>(m.backlight()));
    // an iris pass pulse is subtler: it flashes but does not wake.
    DisplayModel m2;
    m2.mark_input_activity(0);
    m2.tick(60000);
    m2.apply_pulse(PulseKind::Iris, 60001);
    m2.tick(60001);
    TEST_ASSERT_EQUAL_UINT8(static_cast<uint8_t>(BacklightPhase::Sleep),
                            static_cast<uint8_t>(m2.backlight()));
    TEST_ASSERT_TRUE(m2.flash_active(60001));
}

// ---------------------------------------------------------------------

int main(void) {
    UNITY_BEGIN();

    // protocol
    RUN_TEST(test_command_golden_bytes);
    RUN_TEST(test_command_roundtrip_all_opcodes);
    RUN_TEST(test_command_encode_rejects_invalid);
    RUN_TEST(test_command_decode_rejects_invalid);
    RUN_TEST(test_feedback_golden_and_roundtrip);
    RUN_TEST(test_feedback_rejects_invalid);
    RUN_TEST(test_state_golden_bytes);
    RUN_TEST(test_state_empty_title_and_no_cue);
    RUN_TEST(test_state_utf8_clamping);
    RUN_TEST(test_state_decode_rejects_invalid);
    RUN_TEST(test_state_encode_rejects_invalid_fields);

    // input machine
    RUN_TEST(test_input_single_click);
    RUN_TEST(test_input_double_click_clean);
    RUN_TEST(test_input_triple_click_mutes);
    RUN_TEST(test_input_long_press_needs_work);
    RUN_TEST(test_input_very_long_press_subtitle_mode);
    RUN_TEST(test_input_encoder_next_prev_cue);
    RUN_TEST(test_input_fast_spin_aggregates);
    RUN_TEST(test_input_spin_net_zero_no_event);
    RUN_TEST(test_input_hold_rotate_speed_and_suppressed_click);
    RUN_TEST(test_input_hold_rotate_suppresses_needs_work);
    RUN_TEST(test_input_debounce_ignores_bounce);
    RUN_TEST(test_input_wraparound);
    RUN_TEST(test_input_click_then_rotate_flushes_click);

    // feedback engine
    RUN_TEST(test_feedback_line_cross_tick);
    RUN_TEST(test_feedback_needs_work_double_chirp);
    RUN_TEST(test_feedback_muted_silences_tone_keeps_pulse_and_wake);
    RUN_TEST(test_feedback_pass_incremented_chime);
    RUN_TEST(test_feedback_drill_and_ack_and_restart);

    // display model
    RUN_TEST(test_display_labels);
    RUN_TEST(test_display_subtitle_mode_labels);
    RUN_TEST(test_display_battery_unknown);
    RUN_TEST(test_display_auto_dim_sleep_wake);
    RUN_TEST(test_display_flash_pulse);
    RUN_TEST(test_display_flash_wakes_from_sleep);

    return UNITY_END();
}
