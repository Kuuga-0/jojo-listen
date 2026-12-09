#include "ble_peripheral.hpp"

#include <NimBLEDevice.h>

namespace jojo {

namespace {

// --- NimBLE callbacks (run on the BLE host task; never block) --------

class ServerCallbacks : public NimBLEServerCallbacks {
public:
    void onConnect(NimBLEServer* /*server*/, ble_gap_conn_desc* /*desc*/) override {
        ble.notify_connected(true);
        // Advertising stops automatically while connected; it is
        // restarted in onDisconnect.
    }

    void onDisconnect(NimBLEServer* /*server*/, ble_gap_conn_desc* /*desc*/) override {
        ble.notify_connected(false);
        // Re-advertise so the phone can find us again.
        NimBLEDevice::startAdvertising();
    }
};

class CmdCallbacks : public NimBLECharacteristicCallbacks {
public:
    // The phone subscribed to CMD notifications: ask it for a full
    // state sync. The main loop performs the actual notify.
    void onSubscribe(NimBLECharacteristic* /*ch*/, ble_gap_conn_desc* /*desc*/,
                     uint16_t subValue) override {
        if (subValue != 0) {
            ble.request_sync();
        }
    }
};

class StateCallbacks : public NimBLECharacteristicCallbacks {
public:
    void onWrite(NimBLECharacteristic* ch, ble_gap_conn_desc* /*desc*/) override {
        const NimBLEAttValue value = ch->getValue();
        RemoteState rs;
        if (decode_state(value.data(), value.size(), rs)) {
            // Drop when full: the phone re-syncs on the next change.
            ble.push_state_ring(rs);
        }
    }
};

class FeedbackCallbacks : public NimBLECharacteristicCallbacks {
public:
    void onWrite(NimBLECharacteristic* ch, ble_gap_conn_desc* /*desc*/) override {
        const NimBLEAttValue value = ch->getValue();
        RemoteFeedback fb;
        if (decode_feedback(value.data(), value.size(), fb)) {
            ble.push_feedback_ring(fb);
        }
    }
};

}  // namespace

void BlePeripheral::begin() {
    NimBLEDevice::init(kDeviceName);
    NimBLEDevice::setDeviceName(kDeviceName);

    NimBLEServer* server = NimBLEDevice::createServer();
    server->setCallbacks(new ServerCallbacks());

    // ---- primary JoJo service -----------------------------------------
    NimBLEService* svc = server->createService(kUuidService);

    static NimBLECharacteristic* cmd = svc->createCharacteristic(
        kUuidCmd, NIMBLE_PROPERTY::NOTIFY);
    cmd->setCallbacks(new CmdCallbacks());

    NimBLECharacteristic* state = svc->createCharacteristic(
        kUuidState, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR);
    state->setCallbacks(new StateCallbacks());

    NimBLECharacteristic* feedback = svc->createCharacteristic(
        kUuidFeedback, NIMBLE_PROPERTY::WRITE_NR | NIMBLE_PROPERTY::WRITE);
    feedback->setCallbacks(new FeedbackCallbacks());

    // ---- standard Battery Service -------------------------------------
    NimBLEService* battSvc =
        server->createService(NimBLEUUID(kBatteryServiceUuid));
    static NimBLECharacteristic* battLevel = battSvc->createCharacteristic(
        NimBLEUUID(kBatteryLevelUuid),
        NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY);
    uint8_t initial = 100;
    battLevel->setValue(&initial, 1);

    svc->start();
    battSvc->start();

    // ---- advertise ------------------------------------------------------
    NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
    adv->addServiceUUID(kUuidService);
    adv->setName(kDeviceName);
    adv->setAppearance(0x0180);  // generic remote control (category 12)
    adv->start();
}

bool BlePeripheral::send_command(CommandOpcode op, int8_t arg) {
    uint8_t packet[kCmdSize];
    const uint8_t seq = seq_++;
    if (!encode_command(seq, op, arg, packet)) return false;

    NimBLECharacteristic* cmd = nullptr;
    // The CMD characteristic handle is stable; re-discover is cheap and
    // avoids storing a raw pointer that could dangle across reboots.
    NimBLEServer* server = NimBLEDevice::getServer();
    if (server != nullptr) {
        NimBLEService* svc = server->getServiceByUUID(kUuidService);
        if (svc != nullptr) {
            cmd = svc->getCharacteristic(kUuidCmd);
        }
    }
    if (cmd == nullptr) return false;

    cmd->setValue(packet, kCmdSize);
    cmd->notify();  // no subscribers -> harmless no-op
    return true;
}

void BlePeripheral::set_battery_level(uint8_t pct) {
    if (pct > 100) pct = 100;
    NimBLEServer* server = NimBLEDevice::getServer();
    if (server == nullptr) return;
    NimBLEService* battSvc = server->getServiceByUUID(NimBLEUUID(kBatteryServiceUuid));
    if (battSvc == nullptr) return;
    NimBLECharacteristic* level = battSvc->getCharacteristic(NimBLEUUID(kBatteryLevelUuid));
    if (level == nullptr) return;
    level->setValue(&pct, 1);
    level->notify();
}

// The single global peripheral instance (declared in the header).
BlePeripheral ble;

}  // namespace jojo
