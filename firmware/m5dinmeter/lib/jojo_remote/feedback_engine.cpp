#include "feedback_engine.hpp"

namespace jojo {

const ToneStep FeedbackEngine::kLineCross[kMaxSteps] = {
    {1800, 18, 0},
    {0, 0, 0},
    {0, 0, 0},
    {0, 0, 0},
};

// 2400Hz 35ms + 65ms pause + 3000Hz 45ms — the distinct double chirp.
const ToneStep FeedbackEngine::kNeedsWorkCue[kMaxSteps] = {
    {2400, 35, 65},
    {3000, 45, 0},
    {0, 0, 0},
    {0, 0, 0},
};

const ToneStep FeedbackEngine::kDrillWrap[kMaxSteps] = {
    {1200, 20, 0},
    {0, 0, 0},
    {0, 0, 0},
    {0, 0, 0},
};

// Ascending chime: 1600Hz 40ms, brief hand-off, 2200Hz 60ms.
const ToneStep FeedbackEngine::kPassIncremented[kMaxSteps] = {
    {1600, 40, 10},
    {2200, 60, 0},
    {0, 0, 0},
    {0, 0, 0},
};

const ToneStep FeedbackEngine::kCommandAck[kMaxSteps] = {
    {2000, 12, 0},
    {0, 0, 0},
    {0, 0, 0},
    {0, 0, 0},
};

const ToneStep* FeedbackEngine::sequence_for(FeedbackKind kind, size_t& len) {
    switch (kind) {
    case FeedbackKind::LineCross:      len = 1; return kLineCross;
    case FeedbackKind::NeedsWorkCue:   len = 2; return kNeedsWorkCue;
    case FeedbackKind::DrillWrap:      len = 1; return kDrillWrap;
    case FeedbackKind::PassIncremented: len = 2; return kPassIncremented;
    case FeedbackKind::CommandAck:     len = 1; return kCommandAck;
    }
    len = 0;
    return nullptr;
}

bool FeedbackEngine::start(FeedbackKind kind, uint32_t now_ms) {
    size_t len = 0;
    const ToneStep* seq = sequence_for(kind, len);
    if (seq == nullptr || len == 0) return false;

    seq_ = seq;
    seq_len_ = len;
    step_ = 0;
    step_start_ms_ = now_ms;
    running_ = true;
    ++epoch_;

    // Visual pulse: amber + wake for Needs-work, iris for a Pass chime.
    if (kind == FeedbackKind::NeedsWorkCue) {
        pulse_kind_ = PulseKind::AmberNeedsWork;
        pulse_start_ms_ = now_ms;
        wake_pending_ = true;  // wakes the dimmed/sleeping display even when muted
    } else if (kind == FeedbackKind::PassIncremented) {
        pulse_kind_ = PulseKind::Iris;
        pulse_start_ms_ = now_ms;
    }
    return true;
}

void FeedbackEngine::tick(uint32_t now_ms) {
    if (!running_ || seq_ == nullptr) return;

    while (running_) {
        if (step_ >= seq_len_) {
            running_ = false;
            step_ = kInvalidStep;
            return;
        }
        const ToneStep& ts = seq_[step_];
        uint32_t step_len =
            static_cast<uint32_t>(ts.duration_ms) + static_cast<uint32_t>(ts.pause_ms);
        if (step_len == 0) {  // past the end (a zero-length trailing entry)
            running_ = false;
            step_ = kInvalidStep;
            return;
        }
        if ((now_ms - step_start_ms_) < step_len) return;  // still inside
        // Advance.
        if (step_ + 1 >= seq_len_) {
            running_ = false;
            step_ = kInvalidStep;
            return;
        }
        ++step_;
        step_start_ms_ += step_len;
    }
}

uint16_t FeedbackEngine::step_index() const {
    if (!running_ || muted_) return kInvalidStep;
    return step_;
}

FeedbackEngine::HwTone FeedbackEngine::hw_tone(uint32_t now_ms) const {
    HwTone t;
    if (!running_ || muted_ || seq_ == nullptr || step_ >= seq_len_) return t;
    const ToneStep& ts = seq_[step_];
    if (ts.freq_hz != 0) {
        t.freq_hz = ts.freq_hz;
        t.duration_ms = ts.duration_ms;
        t.pause_ms = ts.pause_ms;
        // Sound only during the tone part of the step; the trailing
        // pause_ms inside the step is silence.
        t.on = (now_ms - step_start_ms_) < ts.duration_ms;
    }
    return t;
}

}  // namespace jojo
