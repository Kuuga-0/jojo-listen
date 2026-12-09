// ------------------------------------------------------------------
// JoJo Remote — Night-Glass renderer for the M5DinMeter 240x135 IPS.
//
// Draws the DisplayModel into an off-screen M5Canvas (double buffer,
// zero flicker) and pushes it in one go. Owns backlight brightness
// for the auto-dim/sleep machine plus the amber/iris edge flash.
// ------------------------------------------------------------------
#pragma once

#include <cstdint>

#include <M5GFX.h>

#include "display_model.hpp"
#include "feedback_engine.hpp"

namespace jojo {

class DinMeterDisplay {
public:
    // Must be called after DinMeter.begin().
    void begin();

    // Render one frame from the model. Safe to call repeatedly.
    void render(const DisplayModel& model, uint32_t now_ms);

    // Copy of the last applied backlight (avoids repeated PWM writes).
    void apply_brightness(const DisplayModel& model);

private:
    void draw_header(const DisplayModel& model);
    void draw_body(const DisplayModel& model);
    void draw_footer(const DisplayModel& model);
    void draw_flash(const DisplayModel& model, uint32_t now_ms);
    void draw_badge(int x, int y, int w, int h, const char* text,
                    uint32_t border, uint32_t fg, bool filled);

    // Clip a UTF-8 title to `max_w` pixels using real font metrics.
    std::string fit_title(const std::string& title, int max_w);

    M5Canvas canvas_;
    bool sprite_ok_ = false;
    uint8_t last_brightness_ = 255;
};

}  // namespace jojo
