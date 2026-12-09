// ------------------------------------------------------------------
// JoJo Remote — BLE GATT peripheral (NimBLE-Arduino 1.4.x, ESP32-S3).
//
// Frozen GATT protocol v1:
//   Service  6a6f6a6f-0001-4c53-9100-6c697374656e ("JoJo Remote")
//     CMD      ...0002  NOTIFY          remote -> phone (4 bytes)
//     STATE    ...0003  WRITE | WRITE_NR phone -> remote (16..64 bytes)
//     FEEDBACK ...0004  WRITE_NR | WRITE phone -> remote (4 bytes)
//   Standard Battery Service 0x180F / Battery Level 0x2A19
//     READ | NOTIFY (single u8 0..100)
//
// All NimBLE callbacks run on the BLE host task; nothing here touches
// the display or the speaker. Events cross into the main loop through
// fixed-capacity spinlock-protected rings — no dynamic allocation, no
// blocking inside callbacks.
// ------------------------------------------------------------------
#pragma once

#include <atomic>
#include <cstdint>

#include <Arduino.h>

#include "protocol.hpp"

namespace jojo {

// Fixed-capacity single-producer/single-consumer ring used to move
// decoded packets from the NimBLE host task into the main loop.
template <typename T, size_t N>
class BleRing {
public:
    bool push(const T& v) {
        portENTER_CRITICAL(&mux_);
        const size_t next = advance(head_);
        bool ok = false;
        if (next != tail_) {
            buf_[head_] = v;
            head_ = next;
            ok = true;
        }
        portEXIT_CRITICAL(&mux_);
        return ok;
    }

    bool pop(T& v) {
        portENTER_CRITICAL(&mux_);
        bool ok = false;
        if (tail_ != head_) {
            v = buf_[tail_];
            tail_ = advance(tail_);
            ok = true;
        }
        portEXIT_CRITICAL(&mux_);
        return ok;
    }

private:
    static size_t advance(size_t i) { return (i + 1) % N; }
    T buf_[N];
    size_t head_ = 0;
    size_t tail_ = 0;
    portMUX_TYPE mux_ = portMUX_INITIALIZER_UNLOCKED;
};

class BlePeripheral {
public:
    void begin();

    // --- main-loop side ------------------------------------------------
    // True when the phone just subscribed to CMD notifications (the
    // main loop then sends the RequestStateSync command).
    bool take_sync_request() {
        bool s = sync_pending_.exchange(false);
        return s;
    }

    bool pop_state(RemoteState& out) { return state_ring_.pop(out); }
    bool pop_feedback(RemoteFeedback& out) { return feedback_ring_.pop(out); }

    bool connected() const { return connected_.load(std::memory_order_relaxed); }

    // Notify a command on the CMD characteristic. Main-loop only.
    bool send_command(CommandOpcode op, int8_t arg);

    // Update the standard battery level characteristic (and notify
    // subscribers). pct must be 0..100.
    void set_battery_level(uint8_t pct);

    uint8_t last_seq() const { return seq_; }

    // --- BLE-host-task plumbing (safe to call from NimBLE callbacks) ---
    void notify_connected(bool c) { connected_.store(c, std::memory_order_relaxed); }
    void request_sync() { sync_pending_.store(true, std::memory_order_relaxed); }
    bool push_state_ring(const RemoteState& rs) { return state_ring_.push(rs); }
    bool push_feedback_ring(const RemoteFeedback& fb) { return feedback_ring_.push(fb); }

private:
    std::atomic<bool> connected_{false};
    std::atomic<bool> sync_pending_{false};
    uint8_t seq_ = 0;

    BleRing<RemoteState, 4> state_ring_;
    BleRing<RemoteFeedback, 8> feedback_ring_;
};

// The single global peripheral instance (defined in ble_peripheral.cpp).
extern BlePeripheral ble;

}  // namespace jojo
