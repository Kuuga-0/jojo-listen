import Foundation

/// The Step-5 whole-clip Pass auto-increment trigger (ADR-0001).
///
/// A Pass counts **only** when the Clip's current Step is 5 (`isEnabled`)
/// and the playhead reaches the clip end after a *substantially continuous*
/// play-through:
/// - **≥90% of the Target cues elapsed** (the primary guard — skipping
///   forward leaves cues unseen), and
/// - **no large forward seek** (a >10 s jump additionally taints a
///   play-through that had already seen ≥90%).
///
/// A seek back to ≤1 s from the start opens a fresh play-through (clears
/// seen cues and any taint), mirroring the web `usePassTracking` hook.
/// Manual ± correction lives elsewhere; this tracker only decides when the
/// automatic increment fires.
public final class PassTracker {

    /// A forward jump larger than this (seconds) disqualifies the play-through.
    public static let largeForwardSeekSeconds: Double = 10

    /// Fraction of the Target cues that must elapse for a play-through to count.
    public static let minCueCoverage: Double = 0.9

    /// A seek back to at most this many seconds resets the play-through.
    public static let rewindResetSeconds: Double = 1.0

    /// Tracking is engaged only while the Clip's current Step is 5 and a
    /// player surface is live. (Re-)enabling starts a fresh play-through.
    public private(set) var isEnabled: Bool

    /// The Target-track cues — the coverage denominator.
    public let cues: [SubtitleCue]

    private var seenCues: Set<Int> = []
    private var tainted = false
    private var lastTime: Double = 0

    public init(cues: [SubtitleCue], isEnabled: Bool = false) {
        self.cues = cues
        self.isEnabled = isEnabled
    }

    // MARK: - Observations (driven by PlaybackController ticks)

    public func setEnabled(_ enabled: Bool) {
        if enabled != isEnabled {
            isEnabled = enabled
            reset()
        }
    }

    /// Marks the cue under the playhead as seen (a no-op while disabled).
    public func notePlaybackTime(_ time: Double) {
        guard isEnabled else { return }
        if let index = cues.index(at: time) {
            seenCues.insert(index)
        }
        lastTime = time
    }

    /// Applies a seek: a rewind to ≤1 s resets the play-through; a forward
    /// jump larger than `largeForwardSeekSeconds` taints it.
    public func noteSeek(to time: Double) {
        guard isEnabled else { return }
        if time <= Self.rewindResetSeconds {
            reset()
        } else if time - lastTime > Self.largeForwardSeekSeconds {
            tainted = true
        }
        lastTime = time
    }

    /// Decides whether the play-through that just reached the clip end
    /// earns a Pass, then starts the next play-through clean either way.
    @discardableResult
    public func evaluateAtClipEnd() -> Bool {
        let counts = isEnabled && !tainted && seenCues.count >= requiredCueCount
        reset()
        return counts
    }

    // MARK: - Introspection

    /// Cue indices observed this play-through.
    public var seenCueCount: Int { seenCues.count }

    /// Coverage achieved so far, 0…1.
    public var coverageFraction: Double {
        guard !cues.isEmpty else { return 1 }
        return Double(seenCues.count) / Double(cues.count)
    }

    /// Whether a large forward seek has disqualified this play-through.
    public var isTainted: Bool { tainted }

    /// The ≥90% bar, rounded up.
    public var requiredCueCount: Int {
        Int(ceil(Double(cues.count) * Self.minCueCoverage))
    }

    /// Starts a fresh play-through: clears seen cues and any taint.
    public func reset() {
        seenCues.removeAll()
        tainted = false
        lastTime = 0
    }
}
