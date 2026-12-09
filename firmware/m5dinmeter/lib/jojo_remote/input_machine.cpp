#include "input_machine.hpp"

namespace jojo {

void InputMachine::Debounced::update(uint32_t now_ms, bool raw, uint32_t debounce_ms) {
    if (raw != last_raw) {
        last_raw = raw;
        last_raw_change_ms = now_ms;
    }
    if (raw != stable && (now_ms - last_raw_change_ms) >= debounce_ms) {
        stable = raw;
    }
}

bool InputMachine::busy() const {
    return phase_ != Phase::Idle || rotation_pending_;
}

InputAction InputMachine::flush_clicks() {
    InputAction a;
    if (click_count_ == 1) {
        a.event = InputEvent::TogglePlayPause;
    } else if (click_count_ == 2) {
        a.event = InputEvent::ToggleDrill;
    } else if (click_count_ >= 3) {
        a.event = InputEvent::ToggleBuzzerMute;
    }
    click_count_ = 0;
    phase_ = Phase::Idle;
    return a;
}

InputAction InputMachine::flush_spin() {
    InputAction a;
    rotation_pending_ = false;
    int32_t steps = pending_steps_;
    pending_steps_ = 0;
    if (steps != 0) {
        if (steps > 0) {
            a.event = InputEvent::NextCue;
        } else {
            a.event = InputEvent::PrevCue;
            steps = -steps;
        }
        if (steps > kMaxCueSteps) steps = kMaxCueSteps;
        a.arg = static_cast<int8_t>(steps);
    }
    return a;
}

InputAction InputMachine::tick(uint32_t now_ms, bool btn_raw, int encoder_delta) {
    // ---- 1. debounce the raw button --------------------------------
    const bool prev_stable = btn_.stable;
    btn_.update(now_ms, btn_raw, kBtnDebounceMs);
    const bool down = btn_.stable;

    // ---- 2. edge bookkeeping ----------------------------------------
    // PRESS (stable rising edge)
    if (!prev_stable && down) {
        if (phase_ == Phase::ClickWindow) {
            // multi-click continues; keep click_count_.
        } else {
            click_count_ = 0;
        }
        // Rotation that happened before this press belongs to the
        // pre-hold gesture: settle it now instead of stalling it.
        if (rotation_pending_) {
            InputAction spin = flush_spin();
            if (spin.event != InputEvent::None) {
                // Fall through to register the press below, then hand
                // the settled spin to the caller.
                phase_ = Phase::Down;
                press_start_ms_ = now_ms;
                rotated_while_down_ = false;
                fired_long_ = false;
                fired_very_long_ = false;
                return spin;
            }
        }
        phase_ = Phase::Down;
        press_start_ms_ = now_ms;
        rotated_while_down_ = false;
        fired_long_ = false;
        fired_very_long_ = false;
    }
    // RELEASE (stable falling edge)
    else if (prev_stable && !down) {
        if (phase_ == Phase::Down) {
            if (rotated_while_down_ || fired_long_) {
                // Hold+rotate or long-press already acted: the release
                // click is suppressed entirely.
                phase_ = Phase::Idle;
                click_count_ = 0;
            } else {
                ++click_count_;
                phase_ = Phase::ClickWindow;
                click_window_start_ms_ = now_ms;
            }
        }
    }

    // ---- 3. long-press timers (only while held and unrotated) ------
    if (down && phase_ == Phase::Down && !rotated_while_down_) {
        if (!fired_long_ && elapsed(now_ms, press_start_ms_) >= kLongPressMs) {
            fired_long_ = true;
            InputAction a;
            a.event = InputEvent::ToggleNeedsWork;
            return a;
        }
        if (!fired_very_long_ && elapsed(now_ms, press_start_ms_) >= kVeryLongPressMs) {
            fired_very_long_ = true;
            InputAction a;
            a.event = InputEvent::CycleSubtitleMode;
            return a;
        }
    }

    // ---- 4. rotation ------------------------------------------------
    InputAction immediate;  // holds a click/long/speed event if one fires
    bool have_immediate = false;

    if (encoder_delta != 0) {
        last_rotation_ms_ = now_ms;
        if (down) {
            // Hold+rotate: one speed step per detent (per tick). This
            // also permanently suppresses the release click.
            if (phase_ == Phase::Down) rotated_while_down_ = true;
            immediate.event = (encoder_delta > 0) ? InputEvent::CycleSpeedUp
                                                  : InputEvent::CycleSpeedDown;
            immediate.arg = (encoder_delta > 0) ? 1 : -1;
            have_immediate = true;
        } else {
            rotation_pending_ = true;
            pending_steps_ += encoder_delta;
            // A rotation interrupts a pending multi-click: the clicks
            // already made should not be lost.
            if (phase_ == Phase::ClickWindow) {
                InputAction clicks = flush_clicks();
                if (clicks.event != InputEvent::None) {
                    immediate = clicks;
                    have_immediate = true;
                }
            }
        }
    }

    // ---- 5. multi-click window expiry -------------------------------
    if (!have_immediate && phase_ == Phase::ClickWindow && !down) {
        if (elapsed(now_ms, click_window_start_ms_) >= kMultiClickWindowMs) {
            InputAction clicks = flush_clicks();
            if (clicks.event != InputEvent::None) {
                immediate = clicks;
                have_immediate = true;
            }
        }
    }

    if (have_immediate) return immediate;

    // ---- 6. free-rotation aggregation window expiry -----------------
    if (rotation_pending_ && elapsed(now_ms, last_rotation_ms_) >= kSpinAggregateMs) {
        return flush_spin();
    }

    InputAction none;
    return none;
}

}  // namespace jojo
