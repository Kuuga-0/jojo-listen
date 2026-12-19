// ------------------------------------------------------------------
// JoJo Remote — Night-Glass display model (pure logic, no Arduino).
//
// Formats everything the 240x135 screen shows from protocol state and
// owns the auto-dim/sleep backlight state machine:
//   awake -> dim (15s idle) -> sleep (45s idle), wake on ANY input or
//   on a NeedsWorkCue feedback pulse (pocket relevance: the amber
//   flash must be visible even from a dimmed screen).
//
// The hardware renderer (src/dinmeter_display) draws exactly this
// model; the palette here is the JoJo night-glass one:
//   bg #14141E, ink #E8E8F0, muted #A0A0B0, iris #6C63FF, amber #FBBF24.
// ------------------------------------------------------------------
#pragma once

#include <cstdint>
#include <string>
#include "feedback_engine.hpp"
#include "protocol.hpp"

namespace jojo {

// Night-glass palette (RGB888).
constexpr uint32_t kColorBg    = 0x14141E;  // night base
constexpr uint32_t kColorRaised = 0x1E1E2D;  // night raised (hairlines)
constexpr uint32_t kColorInk   = 0xE8E8F0;
constexpr uint32_t kColorMuted = 0xA0A0B0;
constexpr uint32_t kColorIris  = 0x6C63FF;
constexpr uint32_t kColorAmber = 0xFBBF24;

enum class BleLinkState : uint8_t {
    Scanning = 0,   // advertising, no phone connected
    Connected = 1,
};

enum class BacklightPhase : uint8_t {
    Awake = 0,   // full brightness
    Dim = 1,     // idle > 15s
    Sleep = 2,   // idle > 45s, backlight off
};

constexpr uint32_t kDimAfterMs   = 15000;
constexpr uint32_t kSleepAfterMs = 45000;
constexpr uint8_t kBrightnessAwake = 200;
constexpr uint8_t kBrightnessDim   = 60;
constexpr uint8_t kBrightnessSleep = 0;

class DisplayModel {
public:
    // ---- inputs -----------------------------------------------------
    void set_ble_state(BleLinkState s) { ble_ = s; }
    BleLinkState ble_state() const { return ble_; }

    void set_battery_pct(uint8_t pct) {
        battery_ = (pct > 100 && pct != kBatteryUnknown) ? 100 : pct;
    }
    uint8_t battery_pct() const { return battery_; }

    static constexpr uint8_t kBatteryUnknown = 255;
    bool battery_known() const { return battery_ != kBatteryUnknown; }

    void set_remote_state(const RemoteState& rs) { rs_ = rs; }
    const RemoteState& remote() const { return rs_; }

    void set_buzzer_muted(bool m) { muted_ = m; }
    bool buzzer_muted() const { return muted_; }

    // Any user input: resets the idle timers.
    void mark_input_activity(uint32_t now_ms) {
        last_activity_ms_ = now_ms;
        woke_at_ms_ = now_ms;
    }

    // External wake (NeedsWorkCue) — wakes even from sleep, and is
    // raised by feedback regardless of the buzzer mute.
    void wake(uint32_t now_ms) {
        last_activity_ms_ = now_ms;
        woke_at_ms_ = now_ms;
    }

    // Edge flash started by the feedback engine.
    void apply_pulse(PulseKind kind, uint32_t now_ms) {
        flash_kind_ = kind;
        flash_start_ms_ = now_ms;
        if (kind == PulseKind::AmberNeedsWork) wake(now_ms);
    }

    // ---- time ---------------------------------------------------------
    static constexpr uint32_t kFlashDurationMs = 500;

    void tick(uint32_t now_ms) {
        last_tick_ms_ = now_ms;
        const uint32_t idle = now_ms - last_activity_ms_;  // modular, wrap-safe
        if (idle >= kSleepAfterMs) {
            phase_ = BacklightPhase::Sleep;
        } else if (idle >= kDimAfterMs) {
            phase_ = BacklightPhase::Dim;
        } else {
            phase_ = BacklightPhase::Awake;
        }
    }

    BacklightPhase backlight() const { return phase_; }
    uint8_t brightness() const {
        switch (phase_) {
        case BacklightPhase::Awake: return kBrightnessAwake;
        case BacklightPhase::Dim: return kBrightnessDim;
        case BacklightPhase::Sleep: return kBrightnessSleep;
        }
        return kBrightnessAwake;
    }

    // ---- formatted labels ---------------------------------------------
    const char* ble_badge() const {
        return (ble_ == BleLinkState::Connected) ? "BLE" : "SCAN";
    }

    // "STEP 3" or "STEP -" when no step is set.
    void step_label(char* out, size_t cap) const;

    // "12/100"
    void pass_label(char* out, size_t cap) const;

    // "82%" / "--%" (unknown)
    void battery_label(char* out, size_t cap) const;

    // "PLAY" / "PAUSE"
    const char* play_state_label() const {
        return rs_.is_playing ? "PLAY" : "PAUSE";
    }

    // "#42/128" or "-" when no cue.
    void cue_label(char* out, size_t cap) const;

    // "DRILL x7" — only meaningful in drill mode.
    void drill_label(char* out, size_t cap) const;

    // "1.25x"
    void rate_label(char* out, size_t cap) const;

    // "OFF" / "NAT" / "TGT" / "DUAL"
    const char* subtitle_mode_label() const {
        switch (rs_.subtitle_mode) {
        case SubtitleMode::Off: return "OFF";
        case SubtitleMode::Native: return "NAT";
        case SubtitleMode::Target: return "TGT";
        case SubtitleMode::Dual: return "DUAL";
        }
        return "OFF";
    }

    // Badges for flags.
    bool needs_work_active() const { return rs_.current_cue_needs_work; }
    bool drill_badge() const { return rs_.drill_mode; }
    bool ab_loop_badge() const { return rs_.ab_loop_active; }
    bool audio_only_badge() const { return rs_.audio_only; }

    const std::string& title() const { return rs_.title; }

    // ---- edge flash -----------------------------------------------------
    bool flash_active(uint32_t now_ms) const {
        return flash_kind_ != PulseKind::None &&
               (now_ms - flash_start_ms_) < kFlashDurationMs;
    }
    PulseKind flash_kind() const { return flash_kind_; }
    void clear_flash() { flash_kind_ = PulseKind::None; }

private:
    BleLinkState ble_ = BleLinkState::Scanning;
    uint8_t battery_ = kBatteryUnknown;
    RemoteState rs_;
    bool muted_ = false;

    uint32_t last_activity_ms_ = 0;
    uint32_t woke_at_ms_ = 0;
    uint32_t last_tick_ms_ = 0;
    BacklightPhase phase_ = BacklightPhase::Awake;

    PulseKind flash_kind_ = PulseKind::None;
    uint32_t flash_start_ms_ = 0;
};

}  // namespace jojo
