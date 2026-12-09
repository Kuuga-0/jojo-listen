import Foundation
@testable import JoJoIOSCore
import JoJoKit
import Testing

/// Shared fixtures for the JoJoIOS test suite.
enum Fixtures {

    /// A minimal valid SRT payload — three lines at 1–4s / 5.5–7.25s /
    /// 8–10s.
    static let sampleSrt = """
    1
    00:00:01,000 --> 00:00:04,000
    Hello <i>world</i>, it's a fine day.

    2
    00:00:05,500 --> 00:00:07,250
    Second line.

    3
    00:00:08,000 --> 00:00:10,000
    Third line.
    """

    /// A container wired for host tests: in-memory core + secret store,
    /// recording stand-ins for every iOS integration.
    static func makeTestContainer(
        core: InMemoryJoJoCoreClient = InMemoryJoJoCoreClient(),
        secrets: InMemorySecretStore = InMemorySecretStore(),
        audioSession: StubAudioSessionController = StubAudioSessionController(),
        nowPlaying: RecordingNowPlayingController = RecordingNowPlayingController(),
        haptics: RecordingHapticsEngine = RecordingHapticsEngine(),
        remoteTransport: RecordingBleRemoteTransport = RecordingBleRemoteTransport()
    ) -> CompanionContainer {
        CompanionContainer(
            core: core,
            secrets: secrets,
            audioSession: audioSession,
            nowPlaying: nowPlaying,
            haptics: haptics,
            remoteTransport: remoteTransport
        )
    }

    /// A core client with one clip whose Target track is the sample SRT —
    /// the standard session/coordinator fixture. When `needsWorkCue` is
    /// set, that line is pre-marked 待加强.
    @discardableResult
    static func makeClientWithClip(
        needsWorkCue: Int? = nil,
        passCount: Int = 0,
        step: StudyStep = .blindWatch
    ) async throws -> InMemoryJoJoCoreClient {
        let core = InMemoryJoJoCoreClient()
        let clip = try await core.importClip(filePath: "/tmp/episode.mp4")
        _ = try await core.attachSubtitle(
            videoId: clip.id,
            format: "srt",
            language: "en",
            role: .target,
            content: sampleSrt
        )
        if let needsWorkCue {
            try await core.setNeedsWork(videoId: clip.id, cueIndex: needsWorkCue, needsWork: true)
        }
        try await core.setPassCount(videoId: clip.id, count: passCount)
        try await core.setClipStep(videoId: clip.id, step: step)
        return core
    }

    /// The single clip of `makeClientWithClip`, as a summary.
    static func firstClip(of core: InMemoryJoJoCoreClient) async throws -> ClipSummary {
        try await core.listClips()[0]
    }

    /// Polls until `condition` holds (bounded), for the session's detached
    /// persistence tasks. Runs on the main actor so tests can read
    /// MainActor-isolated state directly.
    @MainActor
    static func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @escaping () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
