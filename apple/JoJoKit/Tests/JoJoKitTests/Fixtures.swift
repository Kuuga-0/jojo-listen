import Foundation
@testable import JoJoKit

/// Shared fixtures for the JoJoKit test suite.
enum Fixtures {

    /// Builds evenly spaced cues: `makeCues([(0, 2, "Hello"), (2, 4, "World")])`.
    static func makeCues(_ specs: [(start: Double, end: Double, text: String)]) -> [SubtitleCue] {
        specs.enumerated().map { index, spec in
            SubtitleCue(
                id: "\(index + 1)",
                index: index,
                startTime: spec.start,
                endTime: spec.end,
                text: spec.text
            )
        }
    }

    /// A minimal valid SRT payload.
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

    /// A client with one imported clip that carries the sample SRT as its
    /// Target track — the standard PlayerViewModel fixture.
    static func makeClient() async throws -> InMemoryJoJoCoreClient {
        let client = InMemoryJoJoCoreClient()
        let clip = try await client.importClip(filePath: "/tmp/episode.mp4")
        _ = try await client.attachSubtitle(
            videoId: clip.id,
            format: "srt",
            language: "en",
            role: .target,
            content: sampleSrt
        )
        return client
    }
}
