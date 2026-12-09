import Foundation

/// The A–B loop state machine plus the Step-4 Drill mode.
///
/// Manual A–B mirrors the web `useABLoop` hook:
///
///     idle + setA → aSet    aSet + setA → aSet (re-set A)
///     aSet + setB → abSet   abSet + start → looping
///     looping + stop → abSet
///     any + clear → idle
///
/// **Drill mode** (Step-4 working state, `CONTEXT.md`): the loop
/// auto-targets the line under the playhead — no manual A/B. Every wrap
/// from B back to A counts one repetition for the locked line, and leaving
/// the line (advance / retreat / exit) records its Drill count via
/// `onLineLeft`. The learner advances by hand; nothing auto-advances.
///
/// The controller is a pure state machine: the `PlaybackController` drives
/// it with `tick(currentTime:)` on each periodic observer tick (≈50 ms) and
/// applies the returned jump command, which keeps the logic exactly
/// testable without a real player.
public final class AbLoopController {

    /// Playhead allowed slightly past A before being pulled back.
    public static let startMargin: Double = 0.3
    /// The loop wraps this much before B so the tail isn't clipped.
    public static let endMargin: Double = 0.5

    public private(set) var status: AbLoopStatus = .idle
    public private(set) var aTime: Double?
    public private(set) var bTime: Double?
    public private(set) var isDrillMode = false
    public private(set) var drillCueIndex: Int?

    /// Repetitions completed on the currently locked drill line (since it
    /// was locked). Reset when the line is left.
    public private(set) var currentLineReps = 0

    /// Quiet, transient status line for an OSD ("A–B: A = 12.3s").
    public private(set) var lastMessage: String?

    /// One completed repetition: the loop wrapped B → A. `(cueIndex)` is
    /// the locked drill line when in Drill mode.
    public var onLoopWrap: ((_ cueIndex: Int?) -> Void)?

    /// Fired once when a drill line is left, with the reps completed on it.
    /// This is where the Drill count is recorded (`CONTEXT.md`).
    public var onLineLeft: ((_ cueIndex: Int, _ reps: Int) -> Void)?

    private var cues: [SubtitleCue] = []
    private var jumpPending = false

    public init() {}

    // MARK: - Cues

    public func updateCues(_ cues: [SubtitleCue]) {
        self.cues = cues
    }

    // MARK: - Manual A–B

    /// Sets point A, snapped to the nearest cue start when cues are known.
    public func setAPoint(_ time: Double) {
        guard !isDrillMode else {
            lastMessage = "Drill mode locks the loop to the active line."
            return
        }
        let snapped = snapToNearest(time, cueBoundaries: cues.map(\.startTime))
        if let b = bTime, snapped > b {
            lastMessage = "A–B: A must be before B."
            return
        }
        aTime = snapped
        status = .aSet
        lastMessage = "A–B: A = \(String(format: "%.1f", snapped))s"
    }

    /// Sets point B, snapped to the nearest cue end. Requires A first.
    public func setBPoint(_ time: Double) {
        guard !isDrillMode else {
            lastMessage = "Drill mode locks the loop to the active line."
            return
        }
        guard let a = aTime else {
            lastMessage = "A–B: set A first."
            return
        }
        let snapped = snapToNearest(time, cueBoundaries: cues.map(\.endTime))
        guard snapped > a else {
            lastMessage = "A–B: B must be after A."
            return
        }
        bTime = snapped
        status = .abSet
        lastMessage = "A–B: B = \(String(format: "%.1f", snapped))s"
    }

    /// Starts looping; returns the command that jumps the playhead to A.
    public func startLoop() -> AbLoopCommand? {
        guard status == .abSet, let a = aTime, bTime != nil else { return nil }
        status = .looping
        jumpPending = true
        lastMessage = "A–B: looping."
        return .jumpTo(a)
    }

    public func stopLoop() {
        guard status == .looping else { return }
        status = .abSet
        lastMessage = "A–B: stopped."
    }

    /// Clears everything; in Drill mode also records the locked line's reps.
    public func clearLoop() {
        if isDrillMode {
            recordLineLeave()
            isDrillMode = false
            drillCueIndex = nil
        }
        status = .idle
        aTime = nil
        bTime = nil
        lastMessage = "A–B: cleared."
    }

    // MARK: - Drill mode (Step-4)

    /// Enables Drill mode and auto-locks the loop to `activeCueIndex`
    /// (the line under the playhead). Returns the jump to the line start.
    public func setDrillMode(_ on: Bool, activeCueIndex: Int?) -> AbLoopCommand? {
        if on {
            guard let index = activeCueIndex, cues.indices.contains(index) else {
                lastMessage = "Drill: no active line to lock."
                return nil
            }
            recordLineLeave()
            isDrillMode = true
            return lockDrill(to: index)
        }
        guard isDrillMode else { return nil }
        recordLineLeave()
        isDrillMode = false
        drillCueIndex = nil
        status = .idle
        aTime = nil
        bTime = nil
        lastMessage = "Drill: off."
        return nil
    }

    /// Moves the Drill loop to the next line by hand. Records the reps
    /// completed on the line being left.
    public func advanceDrillLine() -> AbLoopCommand? {
        guard isDrillMode, let current = drillCueIndex else { return nil }
        let next = current + 1
        guard cues.indices.contains(next) else {
            lastMessage = "Drill: last line."
            return nil
        }
        recordLineLeave()
        return lockDrill(to: next)
    }

    /// Moves the Drill loop to the previous line by hand.
    public func retreatDrillLine() -> AbLoopCommand? {
        guard isDrillMode, let current = drillCueIndex else { return nil }
        let previous = current - 1
        guard cues.indices.contains(previous) else {
            lastMessage = "Drill: first line."
            return nil
        }
        recordLineLeave()
        return lockDrill(to: previous)
    }

    // MARK: - Tick

    /// Enforces the loop on one periodic tick. Returns a jump command when
    /// the playhead must be pulled (wrap at B, or dragged back before A).
    ///
    /// A commanded jump is *pending* until a later tick observes the
    /// playhead actually behind B — that guards against the player still
    /// reporting the pre-seek time and double-counting a wrap.
    public func tick(currentTime: Double) -> AbLoopCommand? {
        guard status == .looping, let a = aTime, let b = bTime else {
            return nil
        }
        if jumpPending {
            if currentTime < b - Self.endMargin {
                jumpPending = false
            } else {
                return nil
            }
        }
        if currentTime >= b - Self.endMargin {
            jumpPending = true
            if isDrillMode, drillCueIndex != nil {
                currentLineReps += 1
            }
            onLoopWrap?(drillCueIndex)
            return .jumpTo(a)
        }
        if currentTime < a - Self.startMargin {
            jumpPending = true
            return .jumpTo(a)
        }
        return nil
    }

    // MARK: - Introspection

    /// True when the loop is active (wraps at B).
    public var isLooping: Bool { status == .looping }

    // MARK: - Private

    private func lockDrill(to index: Int) -> AbLoopCommand? {
        let cue = cues[index]
        drillCueIndex = index
        aTime = cue.startTime
        bTime = cue.endTime
        status = .looping
        jumpPending = true
        lastMessage = "Drill: line \(index + 1)."
        return .jumpTo(cue.startTime)
    }

    private func recordLineLeave() {
        if let cue = drillCueIndex, currentLineReps > 0 {
            onLineLeft?(cue, currentLineReps)
        }
        currentLineReps = 0
    }

    private func snapToNearest(_ time: Double, cueBoundaries: [Double]) -> Double {
        guard !cueBoundaries.isEmpty else { return time }
        var nearest = cueBoundaries[0]
        var best = abs(cueBoundaries[0] - time)
        for boundary in cueBoundaries.dropFirst() {
            let distance = abs(boundary - time)
            if distance < best {
                best = distance
                nearest = boundary
            }
        }
        return nearest
    }
}

public enum AbLoopStatus: String, Equatable, Sendable, CaseIterable {
    case idle
    case aSet
    case abSet
    case looping
}

/// A playhead adjustment the `PlaybackController` must apply.
public enum AbLoopCommand: Equatable, Sendable {
    case jumpTo(Double)
}
