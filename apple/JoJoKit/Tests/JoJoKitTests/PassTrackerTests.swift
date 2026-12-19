import Testing
@testable import JoJoKit

/// ADR-0001 — the Step-5 Pass trigger:
/// ≥90% cue coverage, large forward seeks taint, rewinds to ≤1 s reset,
/// and only Step 5 (`isEnabled`) ever counts.
@Suite
struct PassTrackerTests {

    /// Ten cues of 10 s each — the coverage denominator.
    private let cues = Fixtures.makeCues((0..<10).map { i in
        (Double(i) * 10, Double(i) * 10 + 8, "line \(i)")
    })

    private func makeTracker(enabled: Bool = true) -> PassTracker {
        PassTracker(cues: cues, isEnabled: enabled)
    }

    /// Ticks through cues `[0...upper]` inclusive.
    private func watchCues(_ tracker: PassTracker, through upper: Int) {
        for index in 0...upper {
            tracker.notePlaybackTime(Double(index) * 10 + 4)
        }
    }

    // MARK: - Coverage

    @Test
    func continuousPlaythroughCountsAt90PercentCoverage() {
        let tracker = makeTracker()
        watchCues(tracker, through: 8)   // 9 of 10 cues seen — the ≥90% bar
        #expect(tracker.evaluateAtClipEnd(), "9/10 cues elapsed should earn a Pass")
    }

    @Test
    func below90PercentCoverageDoesNotCount() {
        let tracker = makeTracker()
        watchCues(tracker, through: 7)   // 8 of 10 cues = 80%
        #expect(!tracker.evaluateAtClipEnd(), "80% coverage is under the bar")
    }

    @Test
    func requiredCueCountRoundsUp() {
        #expect(makeTracker().requiredCueCount == 9)
        let sparse = PassTracker(cues: Array(cues.prefix(1)))
        #expect(sparse.requiredCueCount == 1)
    }

    // MARK: - Large forward seek

    @Test
    func largeForwardSeekTaintsEvenWithFullCoverage() {
        let tracker = makeTracker()
        watchCues(tracker, through: 8)
        tracker.noteSeek(to: 95)   // > LARGE_FORWARD_SEEK_SECONDS past lastTime
        #expect(tracker.isTainted)
        #expect(!tracker.evaluateAtClipEnd(), "a >10 s forward jump disqualifies the play-through")
    }

    @Test
    func smallForwardSeekDoesNotTaint() {
        let tracker = makeTracker()
        watchCues(tracker, through: 8)
        tracker.noteSeek(to: 88)   // 8 s forward — under the limit
        #expect(!tracker.isTainted)
        #expect(tracker.evaluateAtClipEnd())
    }

    @Test
    func backwardSeekNeverTaints() {
        let tracker = makeTracker()
        watchCues(tracker, through: 8)
        tracker.noteSeek(to: 12)   // rewound
        #expect(!tracker.isTainted)
        #expect(tracker.evaluateAtClipEnd())
    }

    // MARK: - Rewind reset

    @Test
    func rewindToStartResetsTaintAndCoverage() {
        let tracker = makeTracker()
        watchCues(tracker, through: 8)
        tracker.noteSeek(to: 95)   // taint
        #expect(tracker.isTainted)

        tracker.noteSeek(to: 0.5)  // rewind to ≤1 s opens a fresh play-through
        #expect(!tracker.isTainted)
        #expect(tracker.seenCueCount == 0)

        // The fresh play-through can still earn its Pass.
        watchCues(tracker, through: 9)
        #expect(tracker.evaluateAtClipEnd())
    }

    // MARK: - Step != 5 never counts

    @Test
    func disabledTrackerNeverCounts() {
        let tracker = makeTracker(enabled: false)
        watchCues(tracker, through: 9)
        #expect(!tracker.evaluateAtClipEnd(), "Steps 1–4 watch-throughs never count as Passes")
    }

    @Test
    func enablingMidwayStartsAFreshPlaythrough() {
        let tracker = makeTracker(enabled: false)
        watchCues(tracker, through: 9)
        tracker.setEnabled(true)
        #expect(tracker.seenCueCount == 0, "engaging Step-5 tracking opens a new play-through")
        watchCues(tracker, through: 9)
        #expect(tracker.evaluateAtClipEnd())
    }

    // MARK: - Lifecycle

    @Test
    func evaluateResetsForNextPlaythrough() {
        let tracker = makeTracker()
        watchCues(tracker, through: 9)
        #expect(tracker.evaluateAtClipEnd())
        #expect(tracker.seenCueCount == 0, "the next play-through starts clean")
        #expect(!tracker.evaluateAtClipEnd(), "an immediate second ended event must not double-count")
    }

    @Test
    func clipWithoutCuesCountsContinuousWatch() {
        let tracker = PassTracker(cues: [], isEnabled: true)
        #expect(tracker.evaluateAtClipEnd(), "a cue-less clip still counts a continuous watch")
    }
}
