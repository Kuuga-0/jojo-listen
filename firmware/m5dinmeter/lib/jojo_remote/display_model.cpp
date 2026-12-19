#include "display_model.hpp"

#include <cstdio>
#include <cstring>

namespace jojo {

void DisplayModel::step_label(char* out, size_t cap) const {
    if (out == nullptr || cap == 0) return;
    if (rs_.step >= 1 && rs_.step <= 5) {
        std::snprintf(out, cap, "STEP %u", static_cast<unsigned>(rs_.step));
    } else {
        std::snprintf(out, cap, "STEP -");
    }
}

void DisplayModel::pass_label(char* out, size_t cap) const {
    if (out == nullptr || cap == 0) return;
    std::snprintf(out, cap, "%u/%u",
                  static_cast<unsigned>(rs_.pass_count),
                  static_cast<unsigned>(rs_.pass_target));
}

void DisplayModel::battery_label(char* out, size_t cap) const {
    if (out == nullptr || cap == 0) return;
    if (battery_ == kBatteryUnknown) {
        std::snprintf(out, cap, "--%%");
    } else {
        std::snprintf(out, cap, "%u%%", static_cast<unsigned>(battery_));
    }
}

void DisplayModel::cue_label(char* out, size_t cap) const {
    if (out == nullptr || cap == 0) return;
    if (rs_.cue_index == kNoCueIndex) {
        std::snprintf(out, cap, "-");
        return;
    }
    std::snprintf(out, cap, "#%u/%u",
                  static_cast<unsigned>(rs_.cue_index),
                  static_cast<unsigned>(rs_.cue_total));
}

void DisplayModel::drill_label(char* out, size_t cap) const {
    if (out == nullptr || cap == 0) return;
    std::snprintf(out, cap, "DRILL x%u", static_cast<unsigned>(rs_.drill_count));
}

void DisplayModel::rate_label(char* out, size_t cap) const {
    if (out == nullptr || cap == 0) return;
    const unsigned whole = rs_.rate_x100 / 100;
    const unsigned frac = rs_.rate_x100 % 100;
    std::snprintf(out, cap, "%u.%02ux", whole, frac);
}

}  // namespace jojo
