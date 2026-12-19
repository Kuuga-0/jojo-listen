import Foundation

// MARK: - Protocol constants (frozen GATT contract v1)

/// The frozen BLE GATT contract between the iOS Companion and the
/// **JoJo Remote** (the M5Stack DinMeter firmware — `CONTEXT.md`
/// "Remote"). Byte-for-byte, little-endian, protocol version `0x01`.
/// Any change here is a breaking remote firmware change.
public enum RemoteProtocolSpec {

    /// Protocol version byte — every packet starts with it.
    public static let version: UInt8 = 0x01

    /// The name the DinMeter advertises.
    public static let advertisedName = "JoJo Remote"

    /// Primary service UUID (`6a6f6a6f-0001-…` — "jojo…listen").
    public static let serviceUUID = "6a6f6a6f-0001-4c53-9100-6c697374656e"
    /// CMD characteristic (Remote → Phone, Notify).
    public static let commandUUID = "6a6f6a6f-0002-4c53-9100-6c697374656e"
    /// STATE characteristic (Phone → Remote, Write / WriteWithoutResponse).
    public static let stateUUID = "6a6f6a6f-0003-4c53-9100-6c697374656e"
    /// FEEDBACK characteristic (Phone → Remote, WriteWithoutResponse / Write).
    public static let feedbackUUID = "6a6f6a6f-0004-4c53-9100-6c697374656e"
    /// The standard BLE Battery Service / Battery Level (optional).
    public static let batteryServiceUUID = "180F"
    public static let batteryLevelUUID = "2A19"
}

// MARK: - CMD (Remote → Phone, 4 bytes: [0x01, seq, opcode, arg(i8)])

/// One hands-free command from the JoJo Remote's rotary dial / buttons.
public enum RemoteCommand: Equatable, Sendable {
    case togglePlayPause
    /// `arg` = how many encoder detents to step the cue forward by.
    case nextCue(steps: Int)
    /// `arg` = how many encoder detents to step the cue back by.
    case prevCue(steps: Int)
    case toggleDrill
    case toggleNeedsWork
    /// `arg` = +1 faster / −1 slower on the rate ladder.
    case cycleSpeed(delta: Int)
    case cycleSubtitleMode
    case advanceAbLoop
    /// `arg` = +1 / −1 on the 100LS Pass count.
    case adjustPass(delta: Int)
    /// Ask the phone to push the full STATE snapshot right now.
    case requestStateSync

    /// The frozen opcode byte.
    public var opcode: UInt8 {
        switch self {
        case .togglePlayPause: return 0x01
        case .nextCue: return 0x02
        case .prevCue: return 0x03
        case .toggleDrill: return 0x04
        case .toggleNeedsWork: return 0x05
        case .cycleSpeed: return 0x06
        case .cycleSubtitleMode: return 0x07
        case .advanceAbLoop: return 0x08
        case .adjustPass: return 0x09
        case .requestStateSync: return 0x0A
        }
    }

    /// The signed argument byte as transmitted (0 for argument-less
    /// commands).
    public var encodedArg: Int8 {
        switch self {
        case .nextCue(let steps): return Int8(clamping: steps)
        case .prevCue(let steps): return Int8(clamping: steps)
        case .cycleSpeed(let delta): return Int8(clamping: delta)
        case .adjustPass(let delta): return Int8(clamping: delta)
        default: return 0
        }
    }

    /// Decodes opcode + arg into a command; unknown opcodes (a future
    /// remote firmware) come back nil and are dropped quietly.
    public init?(opcode: UInt8, arg: Int8) {
        switch opcode {
        case 0x01: self = .togglePlayPause
        case 0x02: self = .nextCue(steps: Int(arg))
        case 0x03: self = .prevCue(steps: Int(arg))
        case 0x04: self = .toggleDrill
        case 0x05: self = .toggleNeedsWork
        case 0x06: self = .cycleSpeed(delta: Int(arg))
        case 0x07: self = .cycleSubtitleMode
        case 0x08: self = .advanceAbLoop
        case 0x09: self = .adjustPass(delta: Int(arg))
        case 0x0A: self = .requestStateSync
        default: return nil
        }
    }
}

/// One CMD notify packet: `[0x01, seq(u8), opcode(u8), arg(i8)]`.
public struct RemoteCommandPacket: Equatable, Sendable {

    /// The remote's rolling sequence byte — de-duplicated upstream so a
    /// re-delivered packet never double-fires.
    public let seq: UInt8
    public let command: RemoteCommand

    public init(seq: UInt8, command: RemoteCommand) {
        self.seq = seq
        self.command = command
    }

    /// The exact 4 bytes on air.
    public var encoded: [UInt8] {
        [
            RemoteProtocolSpec.version,
            seq,
            command.opcode,
            UInt8(bitPattern: command.encodedArg),
        ]
    }

    /// Decodes a CMD packet; nil for any malformed byte (wrong length,
    /// wrong version, unknown opcode).
    public static func decode<S: Sequence>(_ bytes: S) -> RemoteCommandPacket?
    where S.Element == UInt8 {
        let data = Array(bytes)
        guard data.count == 4, data[0] == RemoteProtocolSpec.version else { return nil }
        guard let command = RemoteCommand(opcode: data[2], arg: Int8(bitPattern: data[3]))
        else { return nil }
        return RemoteCommandPacket(seq: data[1], command: command)
    }
}

// MARK: - SeqDeduplicator

/// Drops repeat deliveries of the same CMD packet by its rolling `seq`
/// byte. The remote's seq wraps 255 → 0 — wrap-around is a fresh
/// command, while a repeat of a *recent* seq is a duplicate (a window,
/// so a single late re-delivery can never double-fire a command). Reset
/// on (re)connect: a freshly booted remote restarts its seq at 0.
public struct SeqDeduplicator: Sendable {

    /// How many recent seqs are remembered.
    public static let windowSize = 8

    public private(set) var recentSeqs: [UInt8] = []

    public init() {}

    /// Records `seq` and returns whether it is a fresh command.
    @discardableResult
    public mutating func accept(_ seq: UInt8) -> Bool {
        guard !recentSeqs.contains(seq) else { return false }
        recentSeqs.append(seq)
        if recentSeqs.count > Self.windowSize {
            recentSeqs.removeFirst(recentSeqs.count - Self.windowSize)
        }
        return true
    }

    /// A new remote (or a reconnect) may restart its seq at 0.
    public mutating func reset() {
        recentSeqs.removeAll()
    }
}

// MARK: - FEEDBACK (Phone → Remote, 4 bytes: [0x01, kind, cue_lo, cue_hi])

/// One pocket-signal pulse for the remote's display / LEDs.
public enum RemoteFeedbackKind: UInt8, Equatable, Sendable {
    /// The playhead crossed into a normal line.
    case lineCross = 0x01
    /// The playhead crossed into a Needs-work (待加强) line.
    case needsWorkCue = 0x02
    /// The drill loop wrapped B → A — one repetition completed.
    case drillWrap = 0x03
    /// The Step-5 tracker earned a whole-clip Pass.
    case passIncremented = 0x04
    /// A remote button press was applied — the quiet "it worked" blink.
    case commandAck = 0x05
}

/// One FEEDBACK packet: `[0x01, kind(u8), cue_index_lo, cue_index_hi]`
/// with `0xFFFF` meaning "no cue".
public struct RemoteFeedback: Equatable, Sendable {

    public static let noCueIndex: UInt16 = 0xFFFF

    public let kind: RemoteFeedbackKind
    /// The cue the feedback is about, nil = none.
    public let cueIndex: Int?

    public init(kind: RemoteFeedbackKind, cueIndex: Int? = nil) {
        self.kind = kind
        self.cueIndex = cueIndex
    }

    /// The exact 4 bytes on air.
    public var encoded: [UInt8] {
        let index = UInt16(
            cueIndex.map { UInt16(clamping: max(0, $0)) } ?? Self.noCueIndex
        )
        return [
            RemoteProtocolSpec.version,
            kind.rawValue,
            UInt8(index & 0xFF),
            UInt8((index >> 8) & 0xFF),
        ]
    }

    /// Decodes a FEEDBACK packet; nil for malformed bytes.
    public static func decode<S: Sequence>(_ bytes: S) -> RemoteFeedback?
    where S.Element == UInt8 {
        let data = Array(bytes)
        guard data.count == 4, data[0] == RemoteProtocolSpec.version,
            let kind = RemoteFeedbackKind(rawValue: data[1])
        else { return nil }
        let index = UInt16(data[2]) | (UInt16(data[3]) << 8)
        return RemoteFeedback(kind: kind, cueIndex: index == Self.noCueIndex ? nil : Int(index))
    }
}

// MARK: - STATE (Phone → Remote, 16-byte header + 0…48 title bytes)

/// The full 100LS snapshot the remote renders on its little display:
/// 16-byte header plus up to 48 UTF-8 bytes of the Clip title.
public struct RemoteState: Equatable, Sendable {

    /// Header size in bytes (before the title).
    public static let headerLength = 16
    /// The most title bytes the packet ever carries.
    public static let maxTitleBytes = 48
    /// The cue_index sentinel for "no active cue".
    public static let noCueIndex: UInt16 = 0xFFFF

    // Byte 1 — flags bits.
    public static let flagPlaying: UInt8 = 0x01
    public static let flagDrillMode: UInt8 = 0x02
    public static let flagCueNeedsWork: UInt8 = 0x04
    public static let flagAudioOnly: UInt8 = 0x08
    public static let flagAbLoopActive: UInt8 = 0x10

    public var isPlaying: Bool
    public var isDrillMode: Bool
    public var currentCueNeedsWork: Bool
    public var isAudioOnly: Bool
    public var isAbLoopActive: Bool
    /// 0 if none, else the canonical 1…5.
    public var step: UInt8
    /// 0=Off, 1=Native, 2=Target, 3=Dual.
    public var subtitleMode: UInt8
    public var passCount: UInt16
    public var passTarget: UInt16
    /// 0xFFFF when no cue is active.
    public var cueIndex: UInt16
    public var cueTotal: UInt16
    public var drillCount: UInt16
    /// Playback rate ×100, clamped 50…200.
    public var rateX100: UInt8
    public var title: String

    public init(
        isPlaying: Bool,
        isDrillMode: Bool,
        currentCueNeedsWork: Bool,
        isAudioOnly: Bool,
        isAbLoopActive: Bool,
        step: UInt8,
        subtitleMode: UInt8,
        passCount: UInt16,
        passTarget: UInt16,
        cueIndex: UInt16?,
        cueTotal: UInt16,
        drillCount: UInt16,
        rateX100: UInt8,
        title: String
    ) {
        self.isPlaying = isPlaying
        self.isDrillMode = isDrillMode
        self.currentCueNeedsWork = currentCueNeedsWork
        self.isAudioOnly = isAudioOnly
        self.isAbLoopActive = isAbLoopActive
        self.step = min(step, 5)
        self.subtitleMode = min(subtitleMode, 3)
        self.passCount = passCount
        self.passTarget = passTarget
        self.cueIndex = cueIndex ?? Self.noCueIndex
        self.cueTotal = cueTotal
        self.drillCount = drillCount
        self.rateX100 = min(max(rateX100, 50), 200)
        self.title = title
    }

    /// Maps a live playback rate into the wire byte (×100, clamped 50…200).
    public static func rateCode(_ rate: Double) -> UInt8 {
        let rounded = Int((rate * 100).rounded())
        return UInt8(clamping: min(max(rounded, 50), 200))
    }

    /// The flags byte — every boolean the remote displays in one place.
    public var flagsByte: UInt8 {
        var flags: UInt8 = 0
        if isPlaying { flags |= Self.flagPlaying }
        if isDrillMode { flags |= Self.flagDrillMode }
        if currentCueNeedsWork { flags |= Self.flagCueNeedsWork }
        if isAudioOnly { flags |= Self.flagAudioOnly }
        if isAbLoopActive { flags |= Self.flagAbLoopActive }
        return flags
    }

    /// The exact bytes on air: 16-byte header (little-endian) plus the
    /// UTF-8 title, truncated safely to 48 bytes — and further, when
    /// `maxWriteLength` (the peripheral's ATT payload budget) is known,
    /// to whatever fits in one write.
    public func encoded(maxWriteLength: Int? = nil) -> [UInt8] {
        var titleBudget = Self.maxTitleBytes
        if let maxWriteLength, maxWriteLength < Self.headerLength + Self.maxTitleBytes {
            titleBudget = max(0, min(Self.maxTitleBytes, maxWriteLength - Self.headerLength))
        }
        let titleBytes = Self.truncatedTitleBytes(title, limit: titleBudget)
        var bytes: [UInt8] = [
            RemoteProtocolSpec.version,
            flagsByte,
            step,
            subtitleMode,
        ]
        bytes.append(contentsOf: Self.littleEndianBytes(passCount))
        bytes.append(contentsOf: Self.littleEndianBytes(passTarget))
        bytes.append(contentsOf: Self.littleEndianBytes(cueIndex))
        bytes.append(contentsOf: Self.littleEndianBytes(cueTotal))
        bytes.append(contentsOf: Self.littleEndianBytes(drillCount))
        bytes.append(rateX100)
        bytes.append(UInt8(titleBytes.count))
        bytes.append(contentsOf: titleBytes)
        return bytes
    }

    /// Decodes a STATE packet; nil for malformed bytes (bad version,
    /// truncated header, title length lying about the payload, or an
    /// invalid UTF-8 title).
    public static func decode<S: Sequence>(_ bytes: S) -> RemoteState?
    where S.Element == UInt8 {
        let data = Array(bytes)
        guard data.count >= headerLength, data[0] == RemoteProtocolSpec.version else {
            return nil
        }
        let titleLength = Int(data[15])
        guard titleLength <= maxTitleBytes, data.count >= headerLength + titleLength else {
            return nil
        }
        let titleBytes = data[16..<(16 + titleLength)]
        guard let title = String(bytes: titleBytes, encoding: .utf8) else { return nil }
        func u16(_ offset: Int) -> UInt16 {
            UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }
        return RemoteState(
            isPlaying: data[1] & flagPlaying != 0,
            isDrillMode: data[1] & flagDrillMode != 0,
            currentCueNeedsWork: data[1] & flagCueNeedsWork != 0,
            isAudioOnly: data[1] & flagAudioOnly != 0,
            isAbLoopActive: data[1] & flagAbLoopActive != 0,
            step: data[2],
            subtitleMode: data[3],
            passCount: u16(4),
            passTarget: u16(6),
            cueIndex: u16(8) == noCueIndex ? nil : u16(8),
            cueTotal: u16(10),
            drillCount: u16(12),
            rateX100: data[14],
            title: title
        )
    }

    /// UTF-8 bytes of `title`, never cut mid-code-point: scalars
    /// accumulate whole until the budget is full, so what's left is
    /// always valid UTF-8 (the remote renders it without mojibake).
    public static func truncatedTitleBytes(_ title: String, limit: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(min(limit, maxTitleBytes))
        for scalar in title.unicodeScalars {
            let width = UTF8.width(scalar)
            guard bytes.count + width <= limit else { break }
            UTF8.encode(scalar) { bytes.append($0) }
        }
        return bytes
    }

    private static func littleEndianBytes(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
    }
}

// MARK: - Connection state

/// Where the BLE link stands — rendered quietly in the Settings sheet's
/// Remote section and the player's status pill.
public enum RemoteConnectionState: Equatable, Sendable {
    case disconnected
    case scanning
    case connecting
    case connected(name: String, batteryPercent: Int?)
}
