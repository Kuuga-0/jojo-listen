import Testing
@testable import JoJoKit

/// The A–B loop state machine and the Step-4 Drill mode: manual cycle,
/// loop boundary trigger, auto-lock to the active cue, and the drill
/// count recorded on line leave.
@Suite
struct AbLoopControllerTests {

    private let cues = Fixtures.makeCues([
        (0, 2, "one"),
        (2, 4, "two"),
        (4, 6, "three"),
        (6, 8, "four"),
    ])

    // MARK: - Manual A–B cycle

    @Test
    func manualCycleIdleToLoopingAndBack() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        #expect(loop.status == .idle)

        loop.setAPoint(0.2)
        #expect(loop.status == .aSet)
        #expect(loop.aTime == 0, "A snaps to the nearest cue start")

        loop.setBPoint(3.9)
        #expect(loop.status == .abSet)
        #expect(loop.bTime == 4, "B snaps to the nearest cue end")

        guard case .jumpTo(let a)? = loop.startLoop() else {
            Issue.record("startLoop must command a jump to A")
            return
        }
        #expect(a == 0)
        #expect(loop.isLooping)

        loop.stopLoop()
        #expect(loop.status == .abSet)
        #expect(!loop.isLooping)

        loop.clearLoop()
        #expect(loop.status == .idle)
        #expect(loop.aTime == nil)
        #expect(loop.bTime == nil)
    }

    @Test
    func aAfterBIsRejected() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        loop.setAPoint(2.1)   // snaps to 2
        loop.setBPoint(3.5)   // snaps to 4
        loop.setAPoint(7.4)   // would snap to 6 — after B
        #expect(loop.aTime == 2, "A must not move past an existing B")
        #expect(loop.status == .abSet)
    }

    @Test
    func bRequiresAAndMustFollowIt() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        loop.setBPoint(1.0)
        #expect(loop.status == .idle, "B without A is a no-op")

        loop.setAPoint(0.1)
        loop.setBPoint(0.5)   // snaps to cue 0's end (2) — after A, allowed
        #expect(loop.bTime == 2)

        loop.setAPoint(1.9)   // re-set A keeps the state at .aSet
        #expect(loop.status == .aSet)
    }

    // MARK: - Loop boundary trigger

    @Test
    func tickAtBoundaryCommandsJumpAndCountsOneWrap() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        loop.setAPoint(0)
        loop.setBPoint(4)
        _ = loop.startLoop()

        // The commanded jump is pending until a tick observes the playhead
        // actually behind B — no double wrap while the seek lands.
        #expect(loop.tick(currentTime: 3.9) == nil)

        // Seek landed at A: pending clears, playhead climbs to B again.
        #expect(loop.tick(currentTime: 0.1) == nil)
        guard case .jumpTo(let target)? = loop.tick(currentTime: 3.9) else {
            Issue.record("crossing B must command a jump back to A")
            return
        }
        #expect(target == 0)

        #expect(loop.tick(currentTime: 0.2) == nil, "no second command until B is crossed again")
        #expect(loop.tick(currentTime: 3.9) != nil, "a second wrap commands a second jump")
    }

    @Test
    func playheadBeforeAIsPulledBack() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        loop.setAPoint(2)
        loop.setBPoint(4)
        _ = loop.startLoop()
        guard case .jumpTo(let target)? = loop.tick(currentTime: 0.1) else {
            Issue.record("a playhead before A must be dragged back")
            return
        }
        #expect(target == 2)
    }

    // MARK: - Drill mode

    @Test
    func drillModeAutoLocksToActiveCue() {
        let loop = AbLoopController()
        loop.updateCues(cues)

        guard case .jumpTo(let target)? = loop.setDrillMode(true, activeCueIndex: 1) else {
            Issue.record("entering drill mode must lock and jump to the cue start")
            return
        }
        #expect(target == 2, "locked to cue 1's start")
        #expect(loop.drillCueIndex == 1)
        #expect(loop.isLooping)
        #expect(loop.aTime == 2)
        #expect(loop.bTime == 4)
    }

    @Test
    func drillWrapsAccumulateAndRecordOnLineLeave() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        _ = loop.setDrillMode(true, activeCueIndex: 1)

        var wraps = 0
        loop.onLoopWrap = { _ in wraps += 1 }

        var left: (cueIndex: Int, reps: Int)?
        loop.onLineLeft = { cueIndex, reps in left = (cueIndex, reps) }

        // The lock's commanded jump is pending until the playhead is seen
        // back at the line start — no spurious wrap at the lock moment.
        #expect(loop.tick(currentTime: 3.9) == nil)
        #expect(loop.tick(currentTime: 2.1) == nil)

        // Two completed repetitions of the locked line.
        #expect(loop.tick(currentTime: 3.9) != nil)   // wrap #1 → jump to 2
        #expect(loop.tick(currentTime: 2.1) == nil)   // seek landed; pending cleared
        #expect(loop.tick(currentTime: 3.9) != nil)   // wrap #2
        #expect(loop.currentLineReps == 2)
        #expect(wraps == 2)
        #expect(left == nil, "the locked line is not left yet")

        // Advance by hand — the drill count for line 1 is recorded.
        guard case .jumpTo(let target)? = loop.advanceDrillLine() else {
            Issue.record("advancing must re-lock to the next line")
            return
        }
        #expect(target == 4)
        #expect(loop.drillCueIndex == 2)
        #expect(left?.cueIndex == 1)
        #expect(left?.reps == 2)
        #expect(loop.currentLineReps == 0, "the new line starts with a clean tally")
    }

    @Test
    func retreatDrillLineRecordsReps() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        _ = loop.setDrillMode(true, activeCueIndex: 2)

        // One completed repetition of line 2.
        #expect(loop.tick(currentTime: 5.9) == nil)   // lock jump still pending
        #expect(loop.tick(currentTime: 4.2) == nil)   // seek landed
        #expect(loop.tick(currentTime: 5.9) != nil)   // wrap

        var left: (cueIndex: Int, reps: Int)?
        loop.onLineLeft = { cueIndex, reps in left = (cueIndex, reps) }

        guard case .jumpTo(let target)? = loop.retreatDrillLine() else {
            Issue.record("retreating must re-lock to the previous line")
            return
        }
        #expect(target == 2)
        #expect(loop.drillCueIndex == 1)
        #expect(left?.cueIndex == 2)
        #expect(left?.reps == 1)
    }

    @Test
    func exitingDrillModeRecordsRepsAndClears() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        _ = loop.setDrillMode(true, activeCueIndex: 1)
        #expect(loop.tick(currentTime: 3.9) == nil)   // lock jump still pending
        #expect(loop.tick(currentTime: 2.1) == nil)
        #expect(loop.tick(currentTime: 3.9) != nil)   // wrap #1
        #expect(loop.tick(currentTime: 2.1) == nil)
        #expect(loop.tick(currentTime: 3.9) != nil)   // wrap #2

        var left: (cueIndex: Int, reps: Int)?
        loop.onLineLeft = { cueIndex, reps in left = (cueIndex, reps) }

        #expect(loop.setDrillMode(false, activeCueIndex: nil) == nil)
        #expect(!loop.isDrillMode)
        #expect(loop.status == .idle)
        #expect(left?.cueIndex == 1)
        #expect(left?.reps == 2)
    }

    @Test
    func drillDoesNotAdvancePastEdges() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        _ = loop.setDrillMode(true, activeCueIndex: 0)
        #expect(loop.retreatDrillLine() == nil, "no line before the first")
        _ = loop.setDrillMode(true, activeCueIndex: 3)
        #expect(loop.advanceDrillLine() == nil, "no line after the last")
    }

    @Test
    func manualPointsAreIgnoredWhileDrilling() {
        let loop = AbLoopController()
        loop.updateCues(cues)
        _ = loop.setDrillMode(true, activeCueIndex: 1)
        loop.setAPoint(6)
        #expect(loop.aTime == 2, "drill mode owns the loop bounds")
    }
}
