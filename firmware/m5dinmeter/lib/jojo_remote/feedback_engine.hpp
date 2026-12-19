// ------------------------------------------------------------------
// JoJo Remote — feedback engine (pure logic, no Arduino).
//
// Maps a decoded FEEDBACK packet to a non-blocking buzzer tone
// sequence plus a short visual pulse. The hardware layer asks
// hw_tone() after every tick and drives the piezo accordingly;
// nothing here ever blocks or touches hardware.
//
// Mute (triple click) silences the BUZZER only — the screen pulse
// and the Needs-work display wake still happen.
// ------------------------------------------------------------------
#pragma once

#include <cstdint>
#include "protocol.hpp"

namespace jojo {

struct ToneStep {
    uint16_t freq_hz;      // 0 = rest/pause
    uint16_t duration_ms;
    uint16_t pause_ms;     // silence AFTER the tone before the next step
};

enum class PulseKind : uint8_t {
    None = 0,
    Iris,             // soft iris edge pulse (PassIncremented)
    AmberNeedsWork,   // amber edge pulse + display wake (NeedsWorkCue)
};

class FeedbackEngine {
public:
    static constexpr size_t kMaxSteps = 4;
    static constexpr uint16_t kInvalidStep = 0xFF;

    // The frozen tone vocabulary (see protocol FEEDBACK table).
    static const ToneStep kLineCross[kMaxSteps];        // 1800Hz 18ms tick
    static const ToneStep kNeedsWorkCue[kMaxSteps];     // 2400/3000 double chirp
    static const ToneStep kDrillWrap[kMaxSteps];        // 1200Hz 20ms low tick
    static const ToneStep kPassIncremented[kMaxSteps];  // 1600->2200 chime
    static const ToneStep kCommandAck[kMaxSteps];       // 2000Hz 12ms click

    void set_muted(bool muted) { muted_ = muted; }
    bool muted() const { return muted_; }
    void toggle_mute() { muted_ = !muted_; }

    // Begin a feedback sequence. Returns false for an invalid kind.
    // A new start overrides whatever is currently playing (latest wins).
    // NeedsWorkCue also raises the display-wake flag even when muted.
    bool start(FeedbackKind kind, uint32_t now_ms);

    // Advance the sequence timeline. Non-blocking; call every loop.
    void tick(uint32_t now_ms);

    bool active() const { return running_; }

    // Monotonic start counter: lets the hardware layer distinguish a
    // fresh sequence from a continuing step (identical step index).
    uint32_t start_epoch() const { return epoch_; }

    // Index of the step that should be sounding right now, or
    // kInvalidStep when nothing is running / in a pause / muted.
    uint16_t step_index() const;

    // The step the hardware should be playing right now. `on` is true
    // only during the tone part of the current step — the step's
    // trailing pause_ms is silent.
    struct HwTone {
        bool on = false;
        uint16_t freq_hz = 0;
        uint16_t duration_ms = 0;
        uint16_t pause_ms = 0;
    };
    HwTone hw_tone(uint32_t now_ms) const;

    // Visual pulse state for the display.
    PulseKind pulse_kind() const { return pulse_kind_; }
    uint32_t pulse_start_ms() const { return pulse_start_ms_; }
    static constexpr uint32_t kPulseDurationMs = 500;
    bool pulse_active(uint32_t now_ms) const {
        return pulse_kind_ != PulseKind::None &&
               (now_ms - pulse_start_ms_) < kPulseDurationMs;
    }
    void clear_pulse() { pulse_kind_ = PulseKind::None; }

    // One-shot display wake raised by NeedsWorkCue (consumed by the UI).
    bool wake_pending() const { return wake_pending_; }
    bool consume_wake() {
        bool w = wake_pending_;
        wake_pending_ = false;
        return w;
    }

    static const ToneStep* sequence_for(FeedbackKind kind, size_t& len);

private:
    bool muted_ = false;
    bool running_ = false;
    uint32_t epoch_ = 0;
    bool wake_pending_ = false;
    const ToneStep* seq_ = nullptr;
    size_t seq_len_ = 0;
    uint16_t step_ = 0;
    uint32_t step_start_ms_ = 0;
    PulseKind pulse_kind_ = PulseKind::None;
    uint32_t pulse_start_ms_ = 0;
};

}  // namespace jojo
