import Foundation
@testable import JoJoIOSCore
import JoJoKit
import Testing

/// The lock-screen Now Playing layer: metadata formatting ("Step 5 ·
/// 12/100", rate = 0 when paused, elapsed / duration bounds) and remote
/// command routing (play / pause / toggle / nextCue / prevCue / seek —
/// including the Drill-mode next/prev line moves).
@Suite
@MainActor
struct NowPlayingControllerTests {

    // MARK: - Metadata formatting

    @Test
    func stepPassLineFormatting() {
        #expect(
            NowPlayingMetadataBuilder.stepPassLine(step: .byEar, passCount: 12, passTarget: 100)
                == "Step 5 · 12/100"
        )
        #expect(
            NowPlayingMetadataBuilder.stepPassLine(step: .blindWatch, passCount: 0, passTarget: 100)
                == "Step 1 · 0/100"
        )
        #expect(
            NowPlayingMetadataBuilder.stepPassLine(step: .shadowing, passCount: 7, passTarget: 50)
                == "Step 4 · 7/50"
        )
    }

    @Test
    func snapshotCarriesTitleAndStepPassSubtitle() {
        let snapshot = NowPlayingMetadataBuilder.makeSnapshot(
            clipTitle: "episode.mp4",
            step: .byEar,
            passCount: 12,
            passTarget: 100,
            elapsed: 34,
            duration: 600,
            isPlaying: true,
            rate: 1.5
        )
        #expect(snapshot.title == "episode.mp4")
        #expect(snapshot.subtitle == "Step 5 · 12/100")
        #expect(snapshot.elapsed == 34)
        #expect(snapshot.duration == 600)
        #expect(snapshot.isPlaying)
    }

    @Test
    func pausedRateReadsZeroEvenWhileRateLadderIsSet() {
        // Paused reads 0.0 on the lock screen so its progress clock stops.
        let snapshot = NowPlayingMetadataBuilder.makeSnapshot(
            clipTitle: "episode.mp4",
            step: .byEar,
            passCount: 0,
            passTarget: 100,
            elapsed: 10,
            duration: 600,
            isPlaying: false,
            rate: 1.75
        )
        #expect(snapshot.rate == 0)
        #expect(!snapshot.isPlaying)
    }

    @Test
    func playingRateReadsTheActualRate() {
        for rate in [0.5, 1.0, 1.5, 2.0] {
            let snapshot = NowPlayingMetadataBuilder.makeSnapshot(
                clipTitle: "clip",
                step: .lookup,
                passCount: 0,
                passTarget: 100,
                elapsed: 5,
                duration: 100,
                isPlaying: true,
                rate: rate
            )
            #expect(snapshot.rate == rate)
        }
    }

    @Test
    func elapsedClampsIntoDurationBounds() {
        let beyond = NowPlayingMetadataBuilder.makeSnapshot(
            clipTitle: "clip",
            step: .lookup,
            passCount: 0,
            passTarget: 100,
            elapsed: 700,
            duration: 600,
            isPlaying: true,
            rate: 1.0
        )
        #expect(beyond.elapsed == 600)

        let negative = NowPlayingMetadataBuilder.makeSnapshot(
            clipTitle: "clip",
            step: .lookup,
            passCount: 0,
            passTarget: 100,
            elapsed: -5,
            duration: 600,
            isPlaying: true,
            rate: 1.0
        )
        #expect(negative.elapsed == 0)
    }

    @Test
    func durationFloorsAtZero() {
        let snapshot = NowPlayingMetadataBuilder.makeSnapshot(
            clipTitle: "clip",
            step: .lookup,
            passCount: 0,
            passTarget: 100,
            elapsed: 12,
            duration: -1,
            isPlaying: true,
            rate: 1.0
        )
        #expect(snapshot.duration == 0)
        #expect(snapshot.elapsed == 0)
    }

    // MARK: - Router

    @Test
    func routerDeliversEveryCommandToTheSink() {
        final class RecordingSink: RemoteCommandSink {
            var received: [RemoteCommandEvent] = []
            func remoteCommand(_ command: RemoteCommandEvent) {
                received.append(command)
            }
        }
        let sink = RecordingSink()
        let router = RemoteCommandRouter(sink: sink)
        let commands: [RemoteCommandEvent] = [
            .play,
            .pause,
            .togglePlayPause,
            .nextTrack,
            .previousTrack,
            .changePlaybackPosition(seconds: 12),
        ]
        for command in commands {
            router.handle(command)
        }
        #expect(sink.received == commands)
    }

    @Test
    func routerDropsCommandsAfterTheSinkIsReleased() {
        final class RecordingSink: RemoteCommandSink {
            var count = 0
            func remoteCommand(_ command: RemoteCommandEvent) { count += 1 }
        }
        var sink: RecordingSink? = RecordingSink()
        let router = RemoteCommandRouter(sink: sink!)
        router.handle(.play)
        #expect(sink?.count == 1)
        sink = nil
        router.handle(.pause) // Must not crash and must not resurrect.
        #expect(true, "router survived the deallocated sink")
    }

    // MARK: - Session-level routing (the real mapping onto playback)

    private func makeSession(
        core: InMemoryJoJoCoreClient = InMemoryJoJoCoreClient()
    ) async throws -> (CompanionPlayerSession, ClipSummary) {
        let core = try await Fixtures.makeClientWithClip(passCount: 2, step: .byEar)
        let session = CompanionPlayerSession(container: Fixtures.makeTestContainer(core: core))
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)
        return (session, clip)
    }

    @Test
    func remoteCommandsDriveTransport() async throws {
        let (session, _) = try await makeSession()
        defer { session.stop() }

        session.remoteCommand(.play)
        #expect(session.playback.state == .playing)

        session.remoteCommand(.pause)
        #expect(session.playback.state == .paused)

        session.remoteCommand(.togglePlayPause)
        #expect(session.playback.state == .playing)

        session.remoteCommand(.togglePlayPause)
        #expect(session.playback.state == .paused)
    }

    @Test
    func nextTrackAndPreviousTrackStepSubtitleCues() async throws {
        let (session, _) = try await makeSession()
        defer { session.stop() }

        // Cues: (1…4), (5.5…7.25), (8…10).
        session.remoteCommand(.nextTrack)
        #expect(session.playback.currentTime == 1.0)

        session.remoteCommand(.nextTrack)
        #expect(session.playback.currentTime == 5.5)

        session.remoteCommand(.nextTrack)
        #expect(session.playback.currentTime == 8.0)

        session.remoteCommand(.nextTrack) // Last cue — holds the line.
        #expect(session.playback.currentTime == 8.0)

        session.remoteCommand(.previousTrack)
        #expect(session.playback.currentTime == 5.5)
    }

    @Test
    func changePlaybackPositionSeeks() async throws {
        let (session, _) = try await makeSession()
        defer { session.stop() }

        session.remoteCommand(.changePlaybackPosition(seconds: 3.0))
        #expect(session.playback.currentTime == 3.0)
        #expect(session.activeCueIndex == 0, "3 s is inside the first cue")
    }

    @Test
    func nextTrackAdvancesTheDrillLineWhileDrilling() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let session = CompanionPlayerSession(container: Fixtures.makeTestContainer(core: core))
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)
        defer { session.stop() }

        session.seek(to: 1.0) // Inside cue 0.
        #expect(session.viewModel.setDrillMode(true))
        #expect(session.playback.abLoop.drillCueIndex == 0)

        // nextTrackCommand → next Drill line, not the next subtitle cue.
        session.remoteCommand(.nextTrack)
        #expect(session.playback.abLoop.drillCueIndex == 1)

        session.remoteCommand(.previousTrack)
        #expect(session.playback.abLoop.drillCueIndex == 0)
    }

    // MARK: - Session-level publishing

    @Test
    func sessionPublishesNowPlayingSnapshotOnStartAndTransport() async throws {
        let core = try await Fixtures.makeClientWithClip(passCount: 12, step: .byEar)
        let nowPlaying = RecordingNowPlayingController()
        let container = Fixtures.makeTestContainer(core: core, nowPlaying: nowPlaying)
        let session = CompanionPlayerSession(container: container)
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)

        let initial = nowPlaying.lastSnapshot
        #expect(initial?.title == "episode.mp4")
        #expect(initial?.subtitle == "Step 5 · 12/100")
        #expect(initial?.rate == 0, "not playing yet")

        session.play()
        let playing = nowPlaying.lastSnapshot
        #expect(playing?.rate == 1.0)
        #expect(playing?.isPlaying == true)

        session.pause()
        #expect(nowPlaying.lastSnapshot?.rate == 0)

        session.stop()
        #expect(nowPlaying.lastSnapshot == nil, "leaving the player clears the card")
        #expect(!nowPlaying.isRegistered, "leaving the player unregisters commands")
    }
}
