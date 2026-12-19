// ------------------------------------------------------------------
// JoJo Remote — rotary encoder + push button gesture recognizer
// for the M5Stack DinMeter (pure logic, no Arduino).
//
// Fully deterministic: the caller feeds timestamped hardware samples
// via tick(now_ms, btn_down, encoder_delta) and receives at most one
// InputAction per call. All internal time math is modular (uint32_t),
// so millis() wrap-around is handled by construction.
//
// Gesture map (JoJo Remote cheat sheet):
//   Rotate CW / CCW            -> NextCue(+steps) / PrevCue(steps)
//                                  (fast spins aggregate into `steps`
//                                   within the spin window)
//   Hold + Rotate CW / CCW     -> CycleSpeed(+1 / -1)
//                                  (and the release click is suppressed)
//   Single click              -> TogglePlayPause
//   Double click (<=300ms gap) -> ToggleDrill
//   Triple click (<=300ms gap) -> ToggleBuzzerMute (local only, no BLE)
//   Long press (>=600ms, no rotation)       -> ToggleNeedsWork
//   Very long press (>=1800ms, no rotation) -> CycleSubtitleMode
// ------------------------------------------------------------------
#pragma once

#include <cstdint>

namespace jojo {

enum class InputEvent : uint8_t {
    None = 0,
    TogglePlayPause,    // single click
    NextCue,            // rotate CW, arg = steps 1..127
    PrevCue,            // rotate CCW, arg = steps 1..127
    CycleSpeedUp,       // hold + rotate CW, arg = +1
    CycleSpeedDown,     // hold + rotate CCW, arg = -1
    ToggleDrill,        // double click
    ToggleBuzzerMute,   // triple click (local action, never leaves the device)
    ToggleNeedsWork,     // long press
    CycleSubtitleMode,   // very long press
};

struct InputAction {
    InputEvent event = InputEvent::None;
    int8_t arg = 0;
};

class InputMachine {
public:
    // Tunables (all exposed as constants for tests).
    static constexpr uint32_t kBtnDebounceMs    = 15;   // raw bounce filter
    static constexpr uint32_t kMultiClickWindowMs = 300;  // double/triple click gap
    static constexpr uint32_t kLongPressMs      = 600;   // ToggleNeedsWork
    static constexpr uint32_t kVeryLongPressMs = 1800;  // CycleSubtitleMode
    static constexpr uint32_t kSpinAggregateMs = 250;   // fast-spin aggregation window
    static constexpr int16_t kMaxCueSteps      = 127;   // protocol arg limit

    InputAction tick(uint32_t now_ms, bool btn_down, int encoder_delta);

    // True when a multi-click window or a spin aggregation is pending
    // (the caller must keep ticking to let the state machine settle).
    bool busy() const;

private:
    // --- button debouncer -------------------------------------------
    struct Debounced {
        bool stable = false;
        bool last_raw = false;
        uint32_t last_raw_change_ms = 0;
        void update(uint32_t now_ms, bool raw, uint32_t debounce_ms);
    };

    InputAction flush_clicks();
    InputAction flush_spin();
    static uint32_t elapsed(uint32_t now_ms, uint32_t since_ms) {
        return now_ms - since_ms;  // modular: wrap-around safe
    }
    bool button_down_phase() const { return phase_ == Phase::Down; }

    enum class Phase : uint8_t {
        Idle,         // button up, no pending clicks
        Down,         // button held down
        ClickWindow,  // button up, waiting for a possible next click
    };

    Phase phase_ = Phase::Idle;
    Debounced btn_;

    // per-press bookkeeping
    uint32_t press_start_ms_ = 0;
    bool rotated_while_down_ = false;
    bool fired_long_ = false;
    bool fired_very_long_ = false;

    // multi-click bookkeeping
    uint8_t click_count_ = 0;
    uint32_t click_window_start_ms_ = 0;

    // free-rotation aggregation
    bool rotation_pending_ = false;
    int32_t pending_steps_ = 0;
    uint32_t last_rotation_ms_ = 0;
};

}  // namespace jojo
