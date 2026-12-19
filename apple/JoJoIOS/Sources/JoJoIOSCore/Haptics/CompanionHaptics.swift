import Foundation

// MARK: - Patterns (pure)

/// Which `UIImpactFeedbackGenerator` strength a pulse uses.
public enum HapticImpactStyle: String, Equatable, Sendable {
    case light
    case medium
    case heavy
    case rigid
}

/// One impact: a style plus the delay before it fires (0 for the first).
public struct HapticPulse: Equatable, Sendable {
    public let style: HapticImpactStyle
    public let delay: TimeInterval

    public init(style: HapticImpactStyle, delay: TimeInterval) {
        self.style = style
        self.delay = delay
    }
}

/// The two quiet patterns the Companion speaks (`CONTEXT.md` "Remote" —
/// feedback the learner feels from a pocket without looking):
/// - `.single` — the playhead crossed into a normal line: one light pulse.
/// - `.needsWorkAlert` — a Needs-work (待加强) line: a distinct double
///   pulse (medium, then heavy 90 ms later).
public enum HapticPattern: Equatable, Sendable {
    case single
    case needsWorkAlert

    public var pulses: [HapticPulse] {
        switch self {
        case .single:
            return [HapticPulse(style: .light, delay: 0)]
        case .needsWorkAlert:
            return [
                HapticPulse(style: .medium, delay: 0),
                HapticPulse(style: .heavy, delay: Self.needsWorkGap),
            ]
        }
    }

    /// The gap between the two Needs-work pulses — 90 ms.
    public static let needsWorkGap: TimeInterval = 0.09
}

// MARK: - Cue policy (pure, tested)

/// Decides which haptic a cue crossing earns. Duplicate crossings of the
/// same cue never double-fire, and a disabled engine suppresses everything
/// while still tracking the playhead (so re-enabling mid-line never fires
/// a stale pulse for the line you're already in).
public struct HapticCuePolicy: Sendable {

    public private(set) var lastCueIndex: Int?

    public init() {}

    public mutating func decide(
        cueIndex: Int,
        needsWork: Bool,
        hapticsEnabled: Bool
    ) -> HapticPattern? {
        let isNewCue = cueIndex != lastCueIndex
        lastCueIndex = cueIndex
        guard hapticsEnabled, isNewCue else { return nil }
        return needsWork ? .needsWorkAlert : .single
    }

    /// Resets the duplicate guard — a new Clip's cue indices start fresh.
    public mutating func reset() {
        lastCueIndex = nil
    }
}

// MARK: - CompanionHapticsProviding

/// The pocket-haptics seam. The real engine (`IOSHapticsEngine`,
/// `#if os(iOS)`) drives `UIImpactFeedbackGenerator`; host tests and
/// previews use `RecordingHapticsEngine`.
@MainActor
public protocol CompanionHapticsProviding: AnyObject, Sendable {
    /// User preference — when false, no haptic ever fires.
    var hapticsEnabled: Bool { get set }
    /// Fires a pattern's pulses with their delays.
    func fire(_ pattern: HapticPattern)
}

/// The settings-store key for the persisted haptics preference.
public enum CompanionHaptics {
    public static let settingKey = "haptics_enabled"
}

// MARK: - Recording engine (host tests / previews)

/// Cross-platform recording stand-in: fires nothing, records everything —
/// the macOS host default and the test double.
@MainActor
public final class RecordingHapticsEngine: CompanionHapticsProviding {

    public var hapticsEnabled = true

    public private(set) var firedPulses: [HapticPulse] = []

    nonisolated public init() {}

    public func fire(_ pattern: HapticPattern) {
        firedPulses.append(contentsOf: pattern.pulses)
    }
}

// MARK: - The real iOS engine

#if os(iOS)
import UIKit

/// The real pocket haptics — one `UIImpactFeedbackGenerator` per strength,
/// pulses delivered with their pattern delays (the Needs-work double
/// pulse is separated by its 90 ms gap so a flagged line feels
/// unmistakably different from a normal line change).
@MainActor
public final class IOSHapticsEngine: CompanionHapticsProviding {

    public var hapticsEnabled = true

    private let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let heavyGenerator = UIImpactFeedbackGenerator(style: .heavy)
    private let rigidGenerator = UIImpactFeedbackGenerator(style: .rigid)

    nonisolated public init() {}

    public func fire(_ pattern: HapticPattern) {
        guard hapticsEnabled else { return }
        for pulse in pattern.pulses {
            let generator = generator(for: pulse.style)
            if pulse.delay > 0 {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(Int(pulse.delay * 1000)))
                    generator.impactOccurred()
                }
            } else {
                generator.impactOccurred()
            }
        }
    }

    /// Warms the Taptic Engine so the first line change isn't lost.
    public func prepare() {
        lightGenerator.prepare()
        mediumGenerator.prepare()
        heavyGenerator.prepare()
        rigidGenerator.prepare()
    }

    private func generator(for style: HapticImpactStyle) -> UIImpactFeedbackGenerator {
        switch style {
        case .light: return lightGenerator
        case .medium: return mediumGenerator
        case .heavy: return heavyGenerator
        case .rigid: return rigidGenerator
        }
    }
}
#endif
