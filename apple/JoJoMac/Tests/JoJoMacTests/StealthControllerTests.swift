import Foundation
import Testing
import JoJoKit
@testable import JoJoMacCore

/// The covert-study coordinator: Panic captures an exact snapshot, hides,
/// pauses, and mutes — and restores the exact prior Surface/frame/mute
/// state (resuming only if the user had it playing). Audio-only hides the
/// window **without** pausing. Panic from Audio-only behaves safely.
@Suite
@MainActor
struct StealthControllerTests {

    // MARK: - Fakes

    final class FakeCovertWindow: CovertWindow {
        var surface: MacSurface = .mini
        var frame: CGRect = CGRect(x: 100, y: 500, width: 400, height: 280)
        var visible = true
        var clickThrough = false

        private(set) var hideCount = 0
        private(set) var restores: [(surface: MacSurface, frame: CGRect, clickThrough: Bool)] = []

        var surfaceForSnapshot: MacSurface { surface }
        var frameForSnapshot: CGRect { frame }
        var isWindowVisible: Bool { visible }
        var isClickThroughActive: Bool { clickThrough }

        func hideForStealth() {
            hideCount += 1
            visible = false
        }

        func restoreFromStealth(surface: MacSurface, frame: CGRect, clickThrough: Bool) {
            restores.append((surface, frame, clickThrough))
            self.surface = surface
            self.frame = frame
            self.clickThrough = clickThrough
            visible = true
        }
    }

    final class FakeCovertPlayback: CovertPlayback {
        var playing = true
        var muted = false
        var step: StudyStep = .shadowing
        var audioOnly = false

        private(set) var pauseCount = 0
        private(set) var resumeCount = 0
        private(set) var muteCommands: [Bool] = []
        private(set) var audioOnlyCommands: [Bool] = []

        var isPlaying: Bool { playing }
        var isMuted: Bool { muted }
        var currentStep: StudyStep { step }
        var isAudioOnlyActive: Bool { audioOnly }

        func pausePlayback() {
            pauseCount += 1
            playing = false
        }
        func resumePlayback() {
            resumeCount += 1
            playing = true
        }
        func setPlaybackMuted(_ muted: Bool) {
            muteCommands.append(muted)
            self.muted = muted
        }
        func setAudioOnly(_ audioOnly: Bool) {
            audioOnlyCommands.append(audioOnly)
            self.audioOnly = audioOnly
        }
    }

    private func makeFixture() -> (stealth: StealthController, window: FakeCovertWindow, playback: FakeCovertPlayback) {
        let window = FakeCovertWindow()
        let playback = FakeCovertPlayback()
        let stealth = StealthController(window: window, playback: playback)
        return (stealth, window, playback)
    }

    // MARK: - Panic engages

    @Test
    func panicCapturesExactSnapshotAndHidesPausesMutes() {
        let (stealth, window, playback) = makeFixture()
        window.surface = .mini
        window.frame = CGRect(x: 320, y: 640, width: 400, height: 280)
        window.clickThrough = false
        playback.playing = true
        playback.muted = false
        playback.step = .shadowing

        stealth.engagePanic()

        #expect(stealth.isPanicked)
        let snapshot = stealth.panicSnapshot
        #expect(snapshot?.surface == .mini)
        #expect(snapshot?.frame == CGRect(x: 320, y: 640, width: 400, height: 280))
        #expect(snapshot?.wasVisible == true)
        #expect(snapshot?.wasPlaying == true)
        #expect(snapshot?.wasMuted == false)
        #expect(snapshot?.priorStep == .shadowing)
        #expect(snapshot?.wasClickThrough == false)
        #expect(snapshot?.wasAudioOnly == false)

        #expect(window.hideCount == 1)
        #expect(window.visible == false)
        #expect(playback.pauseCount == 1)
        #expect(playback.playing == false)
        #expect(playback.muteCommands.last == true, "panic always mutes")
    }

    @Test
    func panicToggleEngagesThenRestores() {
        let (stealth, window, _) = makeFixture()

        #expect(stealth.togglePanic() == true)
        #expect(stealth.isPanicked)

        #expect(stealth.togglePanic() == false)
        #expect(stealth.isPanicked == false)
        #expect(window.visible == true)
    }

    // MARK: - Panic restores exactly

    @Test
    func panicRestoresExactPriorSurfaceFrameAndMuteState() {
        let (stealth, window, playback) = makeFixture()
        window.surface = .subtitleBar
        let priorFrame = CGRect(x: 62, y: 130, width: 680, height: 110)
        window.frame = priorFrame
        window.clickThrough = true
        playback.playing = true
        playback.muted = false

        stealth.engagePanic()
        stealth.restoreFromPanic()

        #expect(window.restores.count == 1)
        #expect(window.restores.first?.surface == .subtitleBar)
        #expect(window.restores.first?.frame == priorFrame)
        #expect(window.restores.first?.clickThrough == true)
        #expect(window.surface == .subtitleBar)
        #expect(window.frame == priorFrame)
        #expect(window.clickThrough == true)

        // Mute state restored exactly (was unmuted before).
        #expect(playback.muteCommands == [true, false])
        #expect(playback.muted == false)
        // It was playing before → resumes.
        #expect(playback.resumeCount == 1)
        #expect(playback.playing == true)
    }

    @Test
    func panicRestoreDoesNotAutoResumeWhenTheUserHadPaused() {
        let (stealth, _, playback) = makeFixture()
        playback.playing = false

        stealth.engagePanic()
        stealth.restoreFromPanic()

        #expect(playback.resumeCount == 0, "never an unexpected auto-resume")
        #expect(playback.playing == false)
    }

    @Test
    func panicRestoreKeepsThePriorMutedStateWhenUserWasMuted() {
        let (stealth, _, playback) = makeFixture()
        playback.muted = true

        stealth.engagePanic()
        #expect(playback.muted == true)

        stealth.restoreFromPanic()
        #expect(playback.muted == true, "the learner's mute choice survives the panic round-trip")
        #expect(playback.muteCommands == [true, true])
    }

    @Test
    func doublePanicWithoutRestoreKeepsOneSnapshot() {
        let (stealth, _, _) = makeFixture()

        stealth.engagePanic()
        let first = stealth.panicSnapshot
        stealth.engagePanic()

        #expect(stealth.panicSnapshot == first, "re-panicking does not overwrite the original snapshot")
    }

    // MARK: - Audio-only (ghost)

    @Test
    func audioOnlyHidesWindowWithoutPausingPlayback() {
        let (stealth, window, playback) = makeFixture()
        window.surface = .mini
        window.frame = CGRect(x: 10, y: 700, width: 400, height: 280)

        stealth.engageAudioOnly()

        #expect(stealth.isAudioOnlyActive)
        #expect(window.visible == false)
        #expect(window.hideCount == 1)
        #expect(playback.pauseCount == 0, "ghost mode keeps playing — distinct from Panic by contract")
        #expect(playback.playing == true)
        #expect(playback.audioOnlyCommands == [true])
        #expect(playback.audioOnly == true)
    }

    @Test
    func audioOnlyToggleRoundTripsBackToThePriorSurface() {
        let (stealth, window, playback) = makeFixture()
        window.surface = .subtitleBar
        let priorFrame = CGRect(x: 40, y: 90, width: 680, height: 110)
        window.frame = priorFrame
        window.clickThrough = true

        #expect(stealth.toggleAudioOnly() == true)
        #expect(stealth.isAudioOnlyActive)

        #expect(stealth.toggleAudioOnly() == false)
        #expect(stealth.isAudioOnlyActive == false)
        #expect(playback.audioOnlyCommands == [true, false])

        #expect(window.restores.count == 1)
        #expect(window.restores.first?.surface == .subtitleBar)
        #expect(window.restores.first?.frame == priorFrame)
        #expect(window.restores.first?.clickThrough == true)
        #expect(window.visible == true)
    }

    @Test
    func audioOnlyKeepsPlayingWhileEngaged() {
        let (stealth, _, playback) = makeFixture()

        stealth.engageAudioOnly()
        stealth.engagePanic() // even a later panic pauses first…

        #expect(playback.pauseCount == 1)
        #expect(playback.playing == false)
    }

    // MARK: - Panic from Audio-only: the safe composite

    @Test
    func panicFromAudioOnlyPausesAndMutesAndRecordsTheGhost() {
        let (stealth, window, playback) = makeFixture()
        window.surface = .mini
        window.frame = CGRect(x: 15, y: 60, width: 400, height: 280)

        stealth.engageAudioOnly()

        stealth.engagePanic()

        // The snapshot knows it came from ghost mode and carries the
        // ghost's own return state (the mini posture), not a hidden window.
        #expect(stealth.isPanicked)
        #expect(stealth.panicSnapshot?.wasAudioOnly == true)
        #expect(stealth.panicSnapshot?.surface == .mini)
        #expect(stealth.panicSnapshot?.frame == CGRect(x: 15, y: 60, width: 400, height: 280))
        #expect(stealth.panicSnapshot?.wasPlaying == true, "ghost keeps playing until the panic")

        // Panic still pauses + mutes — even from the ghost.
        #expect(playback.pauseCount == 1)
        #expect(playback.playing == false)
        #expect(playback.muted == true)

        // No window resurrection mid-panic.
        #expect(window.restores.isEmpty)
        #expect(window.visible == false)
        #expect(stealth.isAudioOnlyActive, "the ghost's return state is preserved for the restore")
    }

    @Test
    func restoreAfterPanicFromAudioOnlyReturnsToGhostPlaying() {
        let (stealth, window, playback) = makeFixture()
        window.surface = .mini
        playback.muted = false

        stealth.engageAudioOnly()
        stealth.engagePanic()
        stealth.restoreFromPanic()

        // Back to the exact prior state: ghost mode, still hidden.
        #expect(stealth.isPanicked == false)
        #expect(stealth.isAudioOnlyActive == true)
        #expect(window.visible == false)
        #expect(window.restores.isEmpty)

        // Mute restored to the ghost's unmuted state; audio resumes.
        #expect(playback.muted == false)
        #expect(playback.muteCommands == [true, false])
        #expect(playback.resumeCount == 1)
        #expect(playback.playing == true)
    }

    @Test
    func audioOnlyFromPanickedGoesStraightToGhostWithoutAWindowFlash() {
        let (stealth, window, playback) = makeFixture()
        window.surface = .subtitleBar
        window.clickThrough = true
        playback.playing = true

        stealth.engagePanic()
        #expect(playback.pauseCount == 1)

        // The user asks for ghost audio straight out of panic: no window
        // flash in between.
        stealth.engageAudioOnly()

        #expect(stealth.isPanicked == false)
        #expect(stealth.isAudioOnlyActive)
        #expect(window.visible == false)
        #expect(window.restores.isEmpty)
        #expect(playback.playing == true, "the audio resumes — that is what ghost means")
        #expect(playback.muted == false, "the panic mute lifts with the panic")
        #expect(stealth.audioOnlyReturn?.surface == .subtitleBar)
        #expect(stealth.audioOnlyReturn?.clickThrough == true)
    }

    // MARK: - Tray restore

    @Test
    func trayRestoreLiftsPanicThenGhostThenFallsThrough() {
        let (stealth, _, _) = makeFixture()

        // Clear: nothing to restore.
        #expect(stealth.restoreAnyStealth() == false)

        // Panicked: lifts the panic.
        stealth.engagePanic()
        #expect(stealth.restoreAnyStealth() == true)
        #expect(stealth.isPanicked == false)

        // Ghosted: lifts the ghost.
        stealth.engageAudioOnly()
        #expect(stealth.restoreAnyStealth() == true)
        #expect(stealth.isAudioOnlyActive == false)

        // Clear again.
        #expect(stealth.restoreAnyStealth() == false)
    }
}
