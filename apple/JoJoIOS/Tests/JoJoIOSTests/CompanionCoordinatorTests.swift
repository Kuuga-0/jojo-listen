import Foundation
@testable import JoJoIOSCore
import JoJoKit
import Testing

/// The two-screen Companion flow: library → open Clip → player → back,
/// sync-now toast messaging (peers / merged / mirrored), and the
/// audio / video stage switching.
@Suite
@MainActor
struct CompanionCoordinatorTests {

    private struct SyncFailed: Error {}

    private func makeCoordinator(
        core: InMemoryJoJoCoreClient = InMemoryJoJoCoreClient()
    ) async throws -> (CompanionCoordinator, InMemoryJoJoCoreClient) {
        let coordinator = CompanionCoordinator(container: Fixtures.makeTestContainer(core: core))
        await coordinator.reloadLibrary()
        return (coordinator, core)
    }

    // MARK: - Two-screen navigation

    @Test
    func startsOnTheLibraryScreen() async throws {
        let (coordinator, _) = try await makeCoordinator()
        #expect(coordinator.path.isEmpty)
        #expect(coordinator.playerSession == nil)
        #expect(coordinator.playerSurface == .audio, "the commute default is the pocket posture")
    }

    @Test
    func openingAClipPushesThePlayerScreenAndBuildsItsSession() async throws {
        let core = try await Fixtures.makeClientWithClip(passCount: 3, step: .shadowing)
        let (coordinator, _) = try await makeCoordinator(core: core)
        let clip = try await Fixtures.firstClip(of: core)

        await coordinator.openClip(clip)

        #expect(coordinator.path == [.player(clipID: clip.id)])
        let session = try #require(coordinator.playerSession)
        #expect(session.viewModel.clip?.id == clip.id)
        #expect(session.viewModel.step == .shadowing, "the Clip's Step was loaded")
        #expect(session.viewModel.passCount == 3)
        #expect(session.playback.isAudioOnly, "the audio pocket posture applied on open")
    }

    @Test
    func dismissingThePlayerPopsBackToTheLibrary() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let (coordinator, _) = try await makeCoordinator(core: core)
        let clip = try await Fixtures.firstClip(of: core)

        await coordinator.openClip(clip)
        coordinator.dismissPlayer()

        #expect(coordinator.path.isEmpty)
        #expect(coordinator.playerSession == nil, "the session was torn down")
    }

    @Test
    func systemBackSwipeTearsTheSessionDownToo() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let (coordinator, _) = try await makeCoordinator(core: core)
        let clip = try await Fixtures.firstClip(of: core)

        await coordinator.openClip(clip)
        // The NavigationStack popped on its own (back swipe): the root view
        // reports the new path.
        coordinator.syncPlayerSession(with: [])

        #expect(coordinator.playerSession == nil)
    }

    @Test
    func dismissingThePlayerSavesThePocketPosition() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let (coordinator, _) = try await makeCoordinator(core: core)
        let clip = try await Fixtures.firstClip(of: core)

        await coordinator.openClip(clip)
        coordinator.playerSession?.seek(to: 3.0)
        coordinator.dismissPlayer()

        // stop() persists from a detached task — bounded wait.
        await Fixtures.waitUntil {
            let progress = try? await core.getProgress(videoId: clip.id)
            return progress?.positionSeconds == 3.0
        }
        let progress = try await core.getProgress(videoId: clip.id)
        #expect(progress?.positionSeconds == 3.0)
        #expect(progress?.playbackRate == 1.0)
    }

    // MARK: - Sync now (ADR-0003)

    @Test
    func syncNowReportsPeersMergedAndMirrored() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let (coordinator, _) = try await makeCoordinator(core: core)
        await core.setSyncOutcome(
            SyncRoundOutcome(
                peersFound: 2,
                clipsMerged: 3,
                clipsSent: 1,
                clipsReceived: 1,
                summary: "Full round.",
                hadError: false
            )
        )

        await coordinator.syncNow()

        #expect(!coordinator.isSyncing)
        #expect(coordinator.toasts.count == 1)
        #expect(coordinator.toasts[0].kind == .success)
        #expect(
            coordinator.toasts[0].message
                == "Synced · 2 peers · 3 merged · 1 mirrored in · 1 mirrored out"
        )
    }

    @Test
    func syncNowWithoutPeersIsAQuietInfoToast() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let (coordinator, _) = try await makeCoordinator(core: core)
        // Default outcome: .noPeers.

        await coordinator.syncNow()

        #expect(coordinator.toasts.count == 1)
        #expect(coordinator.toasts[0].kind == .info)
        #expect(coordinator.toasts[0].message == "No peers found on this network.")
    }

    @Test
    func syncFailureShowsAnErrorToast() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let (coordinator, _) = try await makeCoordinator(core: core)
        await core.setSyncError(SyncFailed())

        await coordinator.syncNow()

        #expect(coordinator.toasts.count == 1)
        #expect(coordinator.toasts[0].kind == .error)
        #expect(coordinator.toasts[0].message == "Sync failed.")
    }

    @Test
    func syncMessageFormatsEveryVariant() {
        // A single quiet peer with only a merge.
        let mergedOnly = SyncRoundOutcome(
            peersFound: 1, clipsMerged: 2, clipsSent: 0, clipsReceived: 0,
            summary: "s", hadError: false
        )
        #expect(CompanionCoordinator.syncMessage(mergedOnly) == "Synced · 1 peer · 2 merged")

        // Errors are named, never loud.
        let withErrors = SyncRoundOutcome(
            peersFound: 2, clipsMerged: 0, clipsSent: 0, clipsReceived: 0,
            summary: "s", hadError: true
        )
        #expect(CompanionCoordinator.syncMessage(withErrors) == "Synced · 2 peers · with errors")

        // No peers — the core's quiet line passes through untouched.
        #expect(
            CompanionCoordinator.syncMessage(.noPeers)
                == "No peers found on this network."
        )
    }

    @Test
    func syncToastIsDismissible() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let (coordinator, _) = try await makeCoordinator(core: core)

        coordinator.appendToast(kind: .info, message: "line")
        #expect(coordinator.toasts.count == 1)
        coordinator.dismissToast(id: coordinator.toasts[0].id)
        #expect(coordinator.toasts.isEmpty)
    }

    // MARK: - Audio / Video mode switching

    @Test
    func switchingSurfacesDrivesTheAudioOnlyFlag() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let (coordinator, _) = try await makeCoordinator(core: core)
        let clip = try await Fixtures.firstClip(of: core)
        await coordinator.openClip(clip)

        // Default: the clean audio-only pocket surface.
        #expect(coordinator.playerSurface == .audio)
        #expect(coordinator.playerSession?.playback.isAudioOnly == true)

        // A line is hard to catch — switch to offline video.
        coordinator.setPlayerSurface(.video)
        #expect(coordinator.playerSurface == .video)
        #expect(coordinator.playerSession?.playback.isAudioOnly == false)

        // Back to the pocket posture.
        coordinator.setPlayerSurface(.audio)
        #expect(coordinator.playerSession?.playback.isAudioOnly == true)

        // The choice outlives the session.
        coordinator.dismissPlayer()
        await coordinator.openClip(clip)
        #expect(coordinator.playerSession?.playback.isAudioOnly == true)
    }

    // MARK: - View models & library

    @Test
    func libraryAndSettingsModelsAreSharedInstances() async throws {
        let (coordinator, _) = try await makeCoordinator()
        #expect(coordinator.library === coordinator.library)
        #expect(coordinator.settings === coordinator.settings)
        #expect(coordinator.library.clips.isEmpty)
    }

    @Test
    func reloadLibraryReflectsTheCoreLedger() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let (coordinator, _) = try await makeCoordinator(core: core)

        await coordinator.reloadLibrary()
        #expect(coordinator.library.clips.count == 1)
        #expect(coordinator.library.clips[0].fileName == "episode.mp4")
        #expect(coordinator.library.clips[0].currentStep == .blindWatch)
    }

    @Test
    func makeLiveOnTheHostBuildsRecordingStandIns() {
        // On the macOS host (these very tests), makeLive wires the
        // in-memory core + recording stand-ins and never touches the real
        // Keychain. On iOS the real engines are verified by the Simulator
        // SDK typecheck instead.
        let container = CompanionContainer.makeLive()
        #expect(container.core is InMemoryJoJoCoreClient)
        #expect(container.secrets is InMemorySecretStore)
        #expect(container.audioSession is StubAudioSessionController)
        #expect(container.nowPlaying is RecordingNowPlayingController)
        #expect(container.haptics is RecordingHapticsEngine)
    }
}
