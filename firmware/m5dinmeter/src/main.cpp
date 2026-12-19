// ------------------------------------------------------------------
// JoJo Remote — M5Stack DinMeter firmware entry point.
//
// Wires the pure logic core (lib/jojo_remote) to the M5DinMeter
// hardware: rotary encoder + center button -> BLE commands, GATT
// feedback -> buzzer + Night-Glass screen, with auto-dim/sleep and
// a ~30s battery refresh.
// ------------------------------------------------------------------
#include <Arduino.h>

#include <M5DinMeter.h>

#include "ble_peripheral.hpp"
#include "dinmeter_display.hpp"
#include "feedback_engine.hpp"
#include "input_machine.hpp"
#include "protocol.hpp"

using namespace jojo;

namespace {

InputMachine input;
FeedbackEngine feedback;
DisplayModel model;
DinMeterDisplay display;

// --- timing ----------------------------------------------------------
constexpr uint32_t kBatteryPeriodMs = 30000;  // ~30s battery refresh
constexpr uint32_t kRenderPeriodMs  = 100;    // ~10 fps UI refresh

uint32_t last_battery_ms = 0;
uint32_t last_render_ms  = 0;
int32_t last_encoder_pos = 0;

// Feedback -> hardware tone application (sequence/step transitions).
uint32_t last_tone_epoch = 0;
uint16_t last_tone_step = FeedbackEngine::kInvalidStep;

void refresh_battery(uint32_t now_ms) {
    const int32_t level = DinMeter.Power.getBatteryLevel();
    if (level >= 0 && level <= 100) {
        model.set_battery_pct(static_cast<uint8_t>(level));
        ble.set_battery_level(static_cast<uint8_t>(level));
    } else {
        model.set_battery_pct(DisplayModel::kBatteryUnknown);
    }
    (void)now_ms;
}

// Translate one input action into BLE / local effects.
void apply_action(const InputAction& a, uint32_t now_ms) {
    switch (a.event) {
    case InputEvent::TogglePlayPause:
        ble.send_command(CommandOpcode::TogglePlayPause, 0);
        break;
    case InputEvent::NextCue:
        ble.send_command(CommandOpcode::NextCue, a.arg);
        break;
    case InputEvent::PrevCue:
        ble.send_command(CommandOpcode::PrevCue, a.arg);
        break;
    case InputEvent::CycleSpeedUp:
        ble.send_command(CommandOpcode::CycleSpeed, +1);
        break;
    case InputEvent::CycleSpeedDown:
        ble.send_command(CommandOpcode::CycleSpeed, -1);
        break;
    case InputEvent::ToggleDrill:
        ble.send_command(CommandOpcode::ToggleDrill, 0);
        break;
    case InputEvent::ToggleNeedsWork:
        ble.send_command(CommandOpcode::ToggleNeedsWork, 0);
        break;
    case InputEvent::CycleSubtitleMode:
        ble.send_command(CommandOpcode::CycleSubtitleMode, 0);
        break;
    case InputEvent::ToggleBuzzerMute:
        // Local-only: never leaves the device.
        feedback.toggle_mute();
        model.set_buzzer_muted(feedback.muted());
        break;
    case InputEvent::None:
        break;
    }
    if (a.event != InputEvent::None) {
        model.mark_input_activity(now_ms);  // any input wakes the screen
    }
}

// Push one feedback through the buzzer + the visual pulse.
void start_feedback(const RemoteFeedback& fb, uint32_t now_ms) {
    if (!feedback.start(fb.kind, now_ms)) return;
    if (feedback.pulse_kind() != PulseKind::None) {
        model.apply_pulse(feedback.pulse_kind(), now_ms);
    }
    if (feedback.consume_wake()) {
        model.wake(now_ms);
    }
}

// Drive the piezo on feedback tone-step transitions (non-blocking).
void drive_speaker(uint32_t now_ms) {
    feedback.tick(now_ms);
    const uint32_t epoch = feedback.start_epoch();
    const uint16_t step = feedback.step_index();
    if (epoch == last_tone_epoch && step == last_tone_step) return;
    last_tone_epoch = epoch;
    last_tone_step = step;

    const FeedbackEngine::HwTone tone = feedback.hw_tone(now_ms);
    if (tone.on) {
        DinMeter.Speaker.tone(tone.freq_hz, tone.duration_ms);
    }
}

}  // namespace

void setup() {
    auto cfg = M5.config();
    cfg.serial_baudrate = 115200;
    cfg.internal_imu = false;   // DinMeter firmware has no IMU use
    cfg.internal_rtc = false;   // and no RTC use (both stay powered down)
    cfg.internal_spk = true;     // the DinMeter's piezo buzzer
    DinMeter.begin(cfg, true);  // true = rotary encoder interrupts on

    DinMeter.Display.setRotation(1);  // 240x135 landscape
    DinMeter.Display.setBrightness(kBrightnessAwake);

    display.begin();
    ble.begin();

    // Prime battery + encoder baseline.
    refresh_battery(millis());
    last_encoder_pos = DinMeter.Encoder.read();
    last_battery_ms = millis();
    last_render_ms  = 0;

    Serial.println("[jojo-remote] JoJo Remote ready");
}

void loop() {
    DinMeter.update();
    const uint32_t now_ms = millis();

    // ---- input ----------------------------------------------------------
    const bool btn_down = DinMeter.BtnA.isPressed();
    const int32_t encoder_pos = DinMeter.Encoder.read();
    const int encoder_delta =
        static_cast<int>(encoder_pos - last_encoder_pos);
    last_encoder_pos = encoder_pos;

    const InputAction action = input.tick(now_ms, btn_down, encoder_delta);
    if (action.event != InputEvent::None) {
        apply_action(action, now_ms);
    } else if (encoder_delta != 0 || btn_down) {
        // any raw input still counts as activity for the dim timer
        model.mark_input_activity(now_ms);
    }

    // ---- phone -> remote -------------------------------------------------
    if (ble.take_sync_request()) {
        // The phone just subscribed to CMD: pull a full state sync.
        ble.send_command(CommandOpcode::RequestStateSync, 0);
    }

    RemoteState rs;
    while (ble.pop_state(rs)) {
        model.set_remote_state(rs);
        // A fresh state from the phone is also "something happened".
        model.mark_input_activity(now_ms);
    }

    RemoteFeedback fb;
    while (ble.pop_feedback(fb)) {
        start_feedback(fb, now_ms);
    }

    drive_speaker(now_ms);

    // ---- link badge -------------------------------------------------------
    model.set_ble_state(ble.connected() ? BleLinkState::Connected
                                        : BleLinkState::Scanning);

    // ---- battery (~30s) -----------------------------------------------------
    if (now_ms - last_battery_ms >= kBatteryPeriodMs) {
        last_battery_ms = now_ms;
        refresh_battery(now_ms);
    }

    // ---- UI ----------------------------------------------------------
    model.tick(now_ms);
    if (now_ms - last_render_ms >= kRenderPeriodMs) {
        last_render_ms = now_ms;
        display.render(model, now_ms);
    }

    delay(2);  // keep the loop responsive without spinning at 100%
}
