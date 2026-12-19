import Foundation

// MARK: - The transport seam

/// The BLE Remote transport seam — everything the `RemoteController`
/// needs from CoreBluetooth, abstracted so the whole coordinator runs its
/// unit tests on the macOS host against `RecordingBleRemoteTransport`
/// while the real `CoreBluetoothRemoteTransport` is proven by the
/// Simulator SDK typecheck.
@MainActor
public protocol BleRemoteTransport: AnyObject, Sendable {
    /// Connection lifecycle broadcasts (scanning → connecting →
    /// connected, and the quiet slide back on loss).
    var onStateChange: (@MainActor @Sendable (RemoteConnectionState) -> Void)? { get set }
    /// Raw CMD packets from the remote — already trimmed to exact packet
    /// bytes by the GATT layer; the controller decodes + de-duplicates.
    var onCommandData: (@MainActor @Sendable (Data) -> Void)? { get set }
    /// Battery level percent (0…100) from the standard Battery Service.
    var onBatteryLevel: (@MainActor @Sendable (Int) -> Void)? { get set }

    /// Whether the transport should find its way back to the remote on
    /// its own (the persisted user preference, kept in sync by the
    /// controller): powers on → scan; link lost → scan again.
    var autoReconnect: Bool { get set }

    /// Scans for the JoJo Remote service and connects on sight.
    func startScanning()
    /// Stops an in-flight scan without touching an existing link.
    func stopScanning()
    /// Drops the link (and stops scanning) — user-initiated, so it never
    /// auto-reconnects until the next explicit Connect.
    func disconnect()

    /// Writes one STATE packet (Phone → Remote).
    func writeState(_ data: Data)
    /// Writes one FEEDBACK packet (Phone → Remote).
    func writeFeedback(_ data: Data)

    /// The largest single GATT write the remote accepts (MTU-derived).
    /// 20 — the minimum safe ATT payload — until the link is up.
    var maxWriteLength: Int { get }
}

// MARK: - Recording stand-in (host tests / previews)

/// Cross-platform recording stand-in — the macOS host default and the
/// test double: no radio, just the ledger of what the coordinator asked
/// the airwaves to do, plus the little hooks tests use to play remote.
@MainActor
public final class RecordingBleRemoteTransport: BleRemoteTransport {

    public var onStateChange: (@MainActor @Sendable (RemoteConnectionState) -> Void)?
    public var onCommandData: (@MainActor @Sendable (Data) -> Void)?
    public var onBatteryLevel: (@MainActor @Sendable (Int) -> Void)?
    public var autoReconnect = false

    /// The ATT payload budget tests simulate (real default until linked).
    public var maxWriteLength = 20

    public private(set) var isScanning = false
    public private(set) var writtenStateData: [Data] = []
    public private(set) var writtenFeedbackData: [Data] = []

    nonisolated public init() {}

    public func startScanning() {
        isScanning = true
        onStateChange?(.scanning)
    }

    public func stopScanning() {
        isScanning = false
        onStateChange?(.disconnected)
    }

    public func disconnect() {
        isScanning = false
        onStateChange?(.disconnected)
    }

    public func writeState(_ data: Data) {
        writtenStateData.append(data)
    }

    public func writeFeedback(_ data: Data) {
        writtenFeedbackData.append(data)
    }

    // MARK: Test hooks (play remote)

    /// Broadcasts a connection-state change, as CoreBluetooth would.
    public func reportState(_ state: RemoteConnectionState) {
        onStateChange?(state)
    }

    /// Delivers one CMD packet from the "remote".
    public func deliver(_ packet: RemoteCommandPacket) {
        onCommandData?(Data(packet.encoded))
    }

    /// Delivers one raw CMD payload from the "remote".
    public func deliverRaw(_ bytes: [UInt8]) {
        onCommandData?(Data(bytes))
    }

    /// Reports a battery reading, as the Battery Service would.
    public func reportBattery(_ percent: Int) {
        onBatteryLevel?(percent)
    }
}

// MARK: - The real CoreBluetooth central

#if os(iOS)
import CoreBluetooth

/// The real BLE Central: `CBCentralManager` + `CBPeripheralDelegate`
/// speaking the frozen GATT contract (`RemoteProtocolSpec`) to the
/// M5Stack DinMeter "JoJo Remote".
///
/// - Scans strictly for the primary service UUID, connects on sight
///   (matching the advertised name when one is present).
/// - Discovers CMD / STATE / FEEDBACK and the optional standard Battery
///   Service, subscribes to CMD notifications, and reads + subscribes
///   the battery level.
/// - Writes STATE / FEEDBACK with `withoutResponse` when the remote
///   allows it (never blocking the cue-crossing path), holding the
///   newest packet until the characteristics are discovered.
/// - Auto-reconnects when the user enabled it: Bluetooth powers on →
///   scan; link lost → scan again. A user-initiated Disconnect stays
///   down until the next explicit Connect.
@MainActor
public final class CoreBluetoothRemoteTransport: NSObject, BleRemoteTransport {

    /// The minimum safe ATT payload until the link is up.
    private static let defaultWriteLength = 20

    public var onStateChange: (@MainActor @Sendable (RemoteConnectionState) -> Void)?
    public var onCommandData: (@MainActor @Sendable (Data) -> Void)?
    public var onBatteryLevel: (@MainActor @Sendable (Int) -> Void)?
    public var autoReconnect = false

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var commandCharacteristic: CBCharacteristic?
    private var stateCharacteristic: CBCharacteristic?
    private var feedbackCharacteristic: CBCharacteristic?
    private var batteryLevelCharacteristic: CBCharacteristic?

    /// Packets held while the characteristics are still being discovered
    /// (the newest STATE / FEEDBACK wins; they are snapshots, not queues).
    private var pendingStateWrite: Data?
    private var pendingFeedbackWrite: Data?

    /// A user Disconnect must not arm the auto-reconnect path.
    private var userRequestedDisconnect = false

    // The frozen GATT identifiers (immutable, so plain lets).
    private let serviceUUID = CBUUID(string: RemoteProtocolSpec.serviceUUID)
    private let commandUUID = CBUUID(string: RemoteProtocolSpec.commandUUID)
    private let stateUUID = CBUUID(string: RemoteProtocolSpec.stateUUID)
    private let feedbackUUID = CBUUID(string: RemoteProtocolSpec.feedbackUUID)
    private let batteryServiceUUID = CBUUID(string: RemoteProtocolSpec.batteryServiceUUID)
    private let batteryLevelUUID = CBUUID(string: RemoteProtocolSpec.batteryLevelUUID)

    nonisolated public override init() {
        super.init()
    }

    // MARK: Scanning / connection lifecycle

    public func startScanning() {
        userRequestedDisconnect = false
        let central = ensureCentral()
        central.scanForPeripherals(
            withServices: [serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        onStateChange?(.scanning)
    }

    public func stopScanning() {
        central?.stopScan()
        if peripheral?.state != .connected {
            onStateChange?(.disconnected)
        }
    }

    public func disconnect() {
        userRequestedDisconnect = true
        central?.stopScan()
        if let peripheral, peripheral.state == .connected {
            central?.cancelPeripheralConnection(peripheral)
        } else {
            clearLink()
            onStateChange?(.disconnected)
        }
    }

    // MARK: Writes

    public func writeState(_ data: Data) {
        guard let characteristic = stateCharacteristic else {
            pendingStateWrite = data
            return
        }
        write(data, to: characteristic)
    }

    public func writeFeedback(_ data: Data) {
        guard let characteristic = feedbackCharacteristic else {
            pendingFeedbackWrite = data
            return
        }
        write(data, to: characteristic)
    }

    public var maxWriteLength: Int {
        guard let peripheral, peripheral.state == .connected else {
            return Self.defaultWriteLength
        }
        return peripheral.maximumWriteValueLength(for: .withoutResponse)
    }

    // MARK: - Central manager plumbing

    private func ensureCentral() -> CBCentralManager {
        if let central { return central }
        // CBCentralManager state-updates arrive on the main queue; every
        // delegate hop below re-enters the MainActor from there.
        let central = CBCentralManager(delegate: self, queue: .main)
        self.central = central
        return central
    }

    private func connect(to peripheral: CBPeripheral) {
        self.peripheral = peripheral
        onStateChange?(.connecting)
        central?.connect(peripheral, options: nil)
    }

    private func handleLinkLost() {
        clearLink()
        onStateChange?(.disconnected)
        if autoReconnect && !userRequestedDisconnect {
            startScanning()
        }
    }

    private func clearLink() {
        peripheral?.delegate = nil
        peripheral = nil
        commandCharacteristic = nil
        stateCharacteristic = nil
        feedbackCharacteristic = nil
        batteryLevelCharacteristic = nil
        pendingStateWrite = nil
        pendingFeedbackWrite = nil
    }

    private func write(_ data: Data, to characteristic: CBCharacteristic) {
        guard let peripheral else { return }
        if characteristic.properties.contains(.writeWithoutResponse) {
            peripheral.writeValue(data, for: characteristic, type: .withoutResponse)
        } else {
            peripheral.writeValue(data, for: characteristic, type: .withResponse)
        }
    }
}

// MARK: CBCentralManagerDelegate

extension CoreBluetoothRemoteTransport: CBCentralManagerDelegate {

    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                // Cleanly (re)engaged auto-connect: the radio just woke up.
                if self.autoReconnect, self.peripheral?.state != .connected {
                    self.startScanning()
                }
            case .poweredOff, .resetting, .unauthorized, .unsupported, .unknown:
                self.clearLink()
                self.onStateChange?(.disconnected)
            @unknown default:
                break
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        MainActor.assumeIsolated {
            // The service-UUID scan filter already picked this peripheral;
            // honor the advertised name whenever the remote bothers to
            // include one.
            let localName =
                (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
                ?? peripheral.name
            if let localName, localName != RemoteProtocolSpec.advertisedName { return }
            central.stopScan()
            self.connect(to: peripheral)
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didConnect peripheral: CBPeripheral
    ) {
        MainActor.assumeIsolated {
            peripheral.delegate = self
            let name = peripheral.name ?? RemoteProtocolSpec.advertisedName
            self.onStateChange?(.connected(name: name, batteryPercent: nil))
            peripheral.discoverServices([self.serviceUUID, self.batteryServiceUUID])
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            self.handleLinkLost()
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            self.handleLinkLost()
        }
    }
}

// MARK: CBPeripheralDelegate

extension CoreBluetoothRemoteTransport: CBPeripheralDelegate {

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        MainActor.assumeIsolated {
            for service in peripheral.services ?? [] {
                switch service.uuid {
                case self.serviceUUID:
                    peripheral.discoverCharacteristics(
                        [self.commandUUID, self.stateUUID, self.feedbackUUID],
                        for: service
                    )
                case self.batteryServiceUUID:
                    peripheral.discoverCharacteristics(
                        [self.batteryLevelUUID],
                        for: service
                    )
                default:
                    continue
                }
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            for characteristic in service.characteristics ?? [] {
                switch characteristic.uuid {
                case self.commandUUID:
                    self.commandCharacteristic = characteristic
                    if characteristic.properties.contains(.notify) {
                        peripheral.setNotifyValue(true, for: characteristic)
                    }
                case self.stateUUID:
                    self.stateCharacteristic = characteristic
                case self.feedbackUUID:
                    self.feedbackCharacteristic = characteristic
                case self.batteryLevelUUID:
                    self.batteryLevelCharacteristic = characteristic
                    if characteristic.properties.contains(.read) {
                        peripheral.readValue(for: characteristic)
                    }
                    if characteristic.properties.contains(.notify) {
                        peripheral.setNotifyValue(true, for: characteristic)
                    }
                default:
                    continue
                }
            }
            // The pipe is up — anything held during discovery goes now
            // (newest STATE / FEEDBACK wins: they are snapshots).
            if self.stateCharacteristic != nil, let pending = self.pendingStateWrite {
                self.pendingStateWrite = nil
                self.write(pending, to: self.stateCharacteristic!)
            }
            if self.feedbackCharacteristic != nil, let pending = self.pendingFeedbackWrite {
                self.pendingFeedbackWrite = nil
                self.write(pending, to: self.feedbackCharacteristic!)
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            guard error == nil, let data = characteristic.value else { return }
            switch characteristic.uuid {
            case self.commandUUID:
                self.onCommandData?(data)
            case self.batteryLevelUUID:
                if let level = data.first {
                    self.onBatteryLevel?(Int(level))
                }
            default:
                break
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        // Notification-state results land here; the notify failures of a
        // half-awake remote are retried by its own reconnects, quietly.
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        // Write receipts land here; STATE / FEEDBACK are snapshots — the
        // next one always carries the truth forward.
    }
}
#endif
