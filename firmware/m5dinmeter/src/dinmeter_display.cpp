#include "dinmeter_display.hpp"

#include <M5DinMeter.h>

namespace jojo {

namespace {
// Night-glass palette on the wire (RGB888, converted by LovyanGFX).
constexpr uint32_t kBg    = kColorBg;      // 0x14141E night base
constexpr uint32_t kRaised = kColorRaised; // 0x1E1E2D hairlines
constexpr uint32_t kInk   = kColorInk;     // 0xE8E8F0
constexpr uint32_t kMuted = kColorMuted;   // 0xA0A0B0
constexpr uint32_t kIris  = kColorIris;    // 0x6C63FF
constexpr uint32_t kAmber = kColorAmber;   // 0xFBBF24

constexpr int kWidth  = 240;
constexpr int kHeight = 135;

// Back up over one UTF-8 character (assumes a well-formed sequence).
size_t back_one_utf8(const std::string& s, size_t end) {
    if (end == 0) return 0;
    size_t i = end - 1;
    while (i > 0 && (static_cast<uint8_t>(s[i]) & 0xC0) == 0x80) --i;
    return i;
}
}  // namespace

void DinMeterDisplay::begin() {
    // 16bpp needs 64.8 KB of the ESP32-S3's 512 KB SRAM — always fits,
    // but degrade to 8bpp rather than give up the double buffer.
    canvas_.setColorDepth(16);
    sprite_ok_ = canvas_.createSprite(kWidth, kHeight) != nullptr;
    if (!sprite_ok_) {
        canvas_.setColorDepth(8);
        sprite_ok_ = canvas_.createSprite(kWidth, kHeight) != nullptr;
    }
    if (sprite_ok_) {
        canvas_.fillScreen(kBg);
        canvas_.pushSprite(0, 0);
    }
}

void DinMeterDisplay::apply_brightness(const DisplayModel& model) {
    const uint8_t b = model.brightness();
    if (b != last_brightness_) {
        DinMeter.Display.setBrightness(b);
        last_brightness_ = b;
    }
}

std::string DinMeterDisplay::fit_title(const std::string& title, int max_w) {
    std::string s = title;
    while (!s.empty() && canvas_.textWidth(s.c_str()) > max_w) {
        s.resize(back_one_utf8(s, s.size()));
    }
    return s;
}

void DinMeterDisplay::draw_badge(int x, int y, int w, int h, const char* text,
                                 uint32_t border, uint32_t fg, bool filled) {
    if (filled) {
        canvas_.fillRoundRect(x, y, w, h, 3, border);
    } else {
        canvas_.drawRoundRect(x, y, w, h, 3, border);
    }
    canvas_.setTextColor(fg, filled ? border : kBg);
    canvas_.setTextFont(1);
    canvas_.setTextDatum(middle_center);
    canvas_.drawString(text, x + w / 2, y + h / 2 + 1);
    canvas_.setTextDatum(top_left);
}

void DinMeterDisplay::draw_header(const DisplayModel& model) {
    // BLE badge (iris when connected, muted while scanning).
    const bool conn = model.ble_state() == BleLinkState::Connected;
    draw_badge(4, 4, conn ? 30 : 38, 15, model.ble_badge(),
               conn ? kIris : kMuted, conn ? kIris : kMuted, false);

    // STEP n
    char buf[24];
    model.step_label(buf, sizeof(buf));
    canvas_.setTextColor(kMuted, kBg);
    canvas_.setTextFont(1);
    canvas_.drawString(buf, 48, 9);

    // pass/target, right-aligned before the battery
    model.pass_label(buf, sizeof(buf));
    int w = canvas_.textWidth(buf);
    canvas_.drawString(buf, 196 - w, 9);

    // battery
    model.battery_label(buf, sizeof(buf));
    w = canvas_.textWidth(buf);
    canvas_.setTextColor(model.battery_known() ? kInk : kMuted, kBg);
    canvas_.drawString(buf, kWidth - 4 - w, 9);

    // hairline
    canvas_.drawFastHLine(0, 22, kWidth, kRaised);
}

void DinMeterDisplay::draw_body(const DisplayModel& model) {
    // Title (gracefully truncated to the full width).
    canvas_.setTextColor(kInk, kBg);
    canvas_.setTextFont(2);
    std::string title = fit_title(model.title(), kWidth - 8);
    if (title.empty()) {
        title = "(no clip)";
        canvas_.setTextColor(kMuted, kBg);
    }
    canvas_.drawString(title.c_str(), 4, 28);

    // Big cue line.
    char buf[24];
    model.cue_label(buf, sizeof(buf));
    const bool has_cue = model.remote().cue_index != kNoCueIndex;
    canvas_.setTextColor(has_cue ? kInk : kMuted, kBg);
    canvas_.setTextFont(2);
    canvas_.setTextSize(2);  // 32px effective
    canvas_.drawString(buf, 4, 50);
    canvas_.setTextSize(1);

    // Iris active bar under the cue while playing (the one live moment).
    if (model.remote().is_playing) {
        canvas_.fillRect(4, 88, 36, 3, kIris);
    }

    // Playback state on the right.
    const char* play = model.play_state_label();
    canvas_.setTextFont(2);
    canvas_.setTextColor(model.remote().is_playing ? kIris : kMuted, kBg);
    int pw = canvas_.textWidth(play);
    canvas_.drawString(play, kWidth - 4 - pw, 50);

    // DRILL xN badge (only in drill mode).
    if (model.drill_badge()) {
        model.drill_label(buf, sizeof(buf));
        // Use 'x' (ASCII) for the sprite font.
        int bw = canvas_.textWidth(buf) + 14;
        draw_badge(kWidth - 4 - bw, 76, bw, 15, buf, kIris, kInk, false);
    }

    // Playback rate under the play state.
    model.rate_label(buf, sizeof(buf));
    canvas_.setTextFont(1);
    canvas_.setTextColor(kMuted, kBg);
    int rw = canvas_.textWidth(buf);
    canvas_.drawString(buf, kWidth - 4 - rw, 72);

    // Subtitle mode label, right side.
    const char* sub = model.subtitle_mode_label();
    int sw = canvas_.textWidth(sub);
    canvas_.drawString(sub, kWidth - 4 - sw, 88);

    canvas_.drawFastHLine(0, 100, kWidth, kRaised);
}

void DinMeterDisplay::draw_footer(const DisplayModel& model) {
    int x = 4;

    // NEEDS WORK amber pill.
    if (model.needs_work_active()) {
        canvas_.fillRoundRect(x, 106, 84, 14, 3, kAmber);
        canvas_.setTextColor(kBg, kAmber);
        canvas_.setTextFont(1);
        canvas_.setTextDatum(middle_center);
        canvas_.drawString("NEEDS WORK", x + 42, 113);
        canvas_.setTextDatum(top_left);
        x += 92;
    }

    // Buzzer-mute tell (local silence).
    if (model.buzzer_muted()) {
        draw_badge(x, 106, 34, 14, "MUTE", kMuted, kMuted, false);
        x += 42;
    }

    // A-B loop badge.
    if (model.ab_loop_badge()) {
        draw_badge(x, 106, 26, 14, "AB", kIris, kIris, false);
        x += 34;
    }

    // Audio-only ghost badge.
    if (model.audio_only_badge()) {
        draw_badge(x, 106, 46, 14, "AUDIO", kMuted, kMuted, false);
    }
}

void DinMeterDisplay::draw_flash(const DisplayModel& model, uint32_t now_ms) {
    if (!model.flash_active(now_ms)) return;
    uint32_t color = (model.flash_kind() == PulseKind::AmberNeedsWork)
                         ? kAmber
                         : kIris;
    // 2px edge flash around the whole glass.
    canvas_.drawRect(0, 0, kWidth, kHeight, color);
    canvas_.drawRect(1, 1, kWidth - 2, kHeight - 2, color);
}

void DinMeterDisplay::render(const DisplayModel& model, uint32_t now_ms) {
    apply_brightness(model);

    // While the backlight sleeps there is nothing to show; skip the
    // push (any input or Needs-work wake brings it straight back).
    const bool sleeping =
        model.backlight() == BacklightPhase::Sleep && !model.flash_active(now_ms);
    if (sleeping) return;

    canvas_.fillScreen(kBg);
    canvas_.setTextDatum(top_left);
    draw_header(model);
    draw_body(model);
    draw_footer(model);
    draw_flash(model, now_ms);

    if (sprite_ok_) {
        canvas_.pushSprite(0, 0);
    }
}

}  // namespace jojo
