import Foundation
@testable import JoJoIOSCore
import JoJoKit
import Testing

/// The background audio session: a headphone disconnect
/// (`.oldDeviceUnavailable`) pauses playback cleanly; an interruption
/// `.began` pauses and remembers live audio, and `.ended` with
/// `.shouldResume` resumes only when it was live. Verified at the policy
/// level and through the real session wiring.
@Suite
@MainActor
struct AudioSessionManagerTests {

    // MARK: - Route changes

    @Test
    func headphoneDisconnectTriggersThePauseCallback() {
        let controller = StubAudioSessionController()
        var paused = false
        controller.onPlaybackShouldPause = { paused = true }

        controller.handleRouteChange(.oldDeviceUnavailable)

        #expect(paused)
    }

    @Test
    func otherRouteChangesStayQuiet() {
        let controller = StubAudioSessionController()
        var paused = false
        controller.onPlaybackShouldPause = { paused = true }

        controller.handleRouteChange(.newDeviceAvailable)
        controller.handleRouteChange(.categoryChange)
        controller.handleRouteChange(.unknown)

        #expect(!paused)
    }

    // MARK: - Interruptions

    @Test
    func interruptionBeganPausesWhenAudioIsLive() {
        let controller = StubAudioSessionController()
        controller.isPlayingProvider = { true }
        var paused = false
        controller.onPlaybackShouldPause = { paused = true }

        controller.handleInterruption(.began)

        #expect(paused)
    }

    @Test
    func interruptionBeganWhilePausedStaysQuiet() {
        let controller = StubAudioSessionController()
        controller.isPlayingProvider = { false }
        var paused = false
        controller.onPlaybackShouldPause = { paused = true }

        controller.handleInterruption(.began)

        #expect(!paused)
    }

    @Test
    func endedShouldResumeResumesOnlyAfterBeganWhilePlaying() {
        let controller = StubAudioSessionController()
        controller.isPlayingProvider = { true }
        var resumed = false
        controller.onPlaybackShouldResume = { resumed = true }

        // No .began before it — nothing to resume.
        controller.handleInterruption(.ended(shouldResume: true))
        #expect(!resumed)

        // Interruption while live, but the system says don't resume.
        controller.handleInterruption(.began)
        controller.handleInterruption(.ended(shouldResume: false))
        #expect(!resumed)

        // The real commute case: call ends, resume the shadowing.
        controller.handleInterruption(.began)
        controller.handleInterruption(.ended(shouldResume: true))
        #expect(resumed)
    }

    @Test
    func endedWhilePreviouslyPausedNeverResumes() {
        let controller = StubAudioSessionController()
        var isPlaying = false
        controller.isPlayingProvider = { isPlaying }

        var resumed = false
        controller.onPlaybackShouldResume = { resumed = true }

        // The interruption began while paused (the learner had already
        // stopped), so .ended(shouldResume: true) must not start audio.
        controller.handleInterruption(.began)
        isPlaying = true // Playing now is irrelevant — it was paused then.
        controller.handleInterruption(.ended(shouldResume: true))

        #expect(!resumed)
    }

    // MARK: - Session wiring (the real playback callbacks)

    @Test
    func headphoneDisconnectPausesTheLiveEngine() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let audioSession = StubAudioSessionController()
        let session = CompanionPlayerSession(
            container: Fixtures.makeTestContainer(core: core, audioSession: audioSession)
        )
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)
        defer { session.stop() }

        session.play()
        #expect(session.playback.state == .playing)

        // Headphones unplugged on the commute.
        audioSession.handleRouteChange(.oldDeviceUnavailable)

        #expect(session.playback.state == .paused)
        #expect(!session.isPlaying, "the Cockpit readout followed")
    }

    @Test
    func interruptionEndedResumesTheLiveEngine() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let audioSession = StubAudioSessionController()
        let session = CompanionPlayerSession(
            container: Fixtures.makeTestContainer(core: core, audioSession: audioSession)
        )
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)
        defer { session.stop() }

        // A call comes in mid-shadowing.
        session.play()
        audioSession.handleInterruption(.began)
        #expect(session.playback.state == .paused)

        // The call ends and the system says resume.
        audioSession.handleInterruption(.ended(shouldResume: true))
        #expect(session.playback.state == .playing)
    }

    @Test
    func sessionActivatesOnStartAndDeactivatesOnStop() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let audioSession = StubAudioSessionController()
        let session = CompanionPlayerSession(
            container: Fixtures.makeTestContainer(core: core, audioSession: audioSession)
        )
        let clip = try await Fixtures.firstClip(of: core)

        #expect(!audioSession.isActive)
        await session.start(clip: clip)
        #expect(audioSession.isActive, "the background session is live while studying")

        session.stop()
        // stop() deactivates from a detached task — bounded wait.
        await Fixtures.waitUntil {
            !audioSession.isActive
        }
        #expect(!audioSession.isActive)
    }
}
