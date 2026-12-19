import Foundation
import Testing
@testable import JoJoKit

/// End-to-end tests of `LiveJoJoCoreClient`: every call crosses the real
/// Swift → UniFFI → Rust → SQLite seam (`JoJoCoreFFI.xcframework`, built by
/// `scripts/build-apple-xcframework.sh`), over a throwaway in-memory
/// database. These are the contract tests for the native shells' production
/// core client — the in-memory Swift client's twin suite is
/// `InMemoryCoreContractTests`.
@Suite(.serialized)
struct LiveJoJoCoreClientTests {

    /// A fresh live client over its own in-memory SQLite database.
    private func makeClient() throws -> LiveJoJoCoreClient {
        try LiveJoJoCoreClient.inMemory()
    }

    /// The core reads the file bytes to compute the Clip's content hash
    /// (its cross-device identity), so imports need a real temp file.
    private func makeMediaFile(name: String = "episode.mp4", bytes: [UInt8] = Array(0..<64)) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-core-\(UUID().uuidString)-\(name)")
        try Data(bytes).write(to: url)
        return url
    }

    // MARK: - First launch / onboarding

    @Test
    func firstLaunchPersistsAcrossTheOnboardingMark() async throws {
        let client = try makeClient()

        // A fresh database has never shown the onboarding banner.
        #expect(try await client.isFirstLaunch() == true)

        try await client.markOnboardingShown()
        #expect(try await client.isFirstLaunch() == false)
    }

    // MARK: - Settings

    @Test
    func settingsRoundTripThroughSQLite() async throws {
        let client = try makeClient()

        #expect(try await client.getSetting(key: "llm_model") == nil)
        try await client.setSetting(key: "llm_model", value: "gpt-4o-mini")
        try await client.setSetting(key: "llm_api_url", value: "https://api.openai.com/v1/")

        #expect(try await client.getSetting(key: "llm_model") == "gpt-4o-mini")
        #expect(try await client.getSetting(key: "llm_api_url") == "https://api.openai.com/v1/")

        // Overwrite takes the later value.
        try await client.setSetting(key: "llm_model", value: "gpt-4o")
        #expect(try await client.getSetting(key: "llm_model") == "gpt-4o")
    }

    // MARK: - Clip import + subtitles

    @Test
    func importClipRecordsHashAndListsInLibrary() async throws {
        let client = try makeClient()
        let media = try makeMediaFile()

        let clip = try await client.importClip(filePath: media.path)
        #expect(clip.id > 0)
        #expect(clip.fileName == media.lastPathComponent)
        #expect(clip.filePath == media.path)
        // The content hash is the real SHA-256 of the file bytes.
        #expect(!clip.contentHash.isEmpty)
        #expect(clip.currentStep == .blindWatch)
        #expect(clip.passCount == 0)
        #expect(clip.passTarget == 100)

        let listed = try await client.listClips()
        #expect(listed.map(\.id) == [clip.id])
        #expect(listed[0].contentHash == clip.contentHash)
        #expect(listed[0].hasTargetSubtitle == false)
        #expect(listed[0].hasNativeSubtitle == false)
    }

    @Test
    func attachSubtitleParsesCuesAndFeedsTheSummary() async throws {
        let client = try makeClient()
        let clip = try await client.importClip(filePath: try makeMediaFile().path)

        let track = try await client.attachSubtitle(
            videoId: clip.id,
            format: "srt",
            language: "en",
            role: .target,
            content: Fixtures.sampleSrt
        )
        #expect(track.videoId == clip.id)
        #expect(track.format == "srt")
        #expect(track.effectiveRole == .target)
        // Three cues, tag-stripped, with sequential indexes.
        #expect(track.cues.count == 3)
        #expect(track.cues[0].text == "Hello world, it's a fine day.")
        #expect(track.cues[0].startTime == 1.0)
        #expect(track.cues[0].endTime == 4.0)
        #expect(track.cues.map(\.index) == [0, 1, 2])

        let stored = try await client.getSubtitles(videoId: clip.id)
        #expect(stored.count == 1)
        #expect(stored[0].cues.map(\.text) == track.cues.map(\.text))

        // The library summary reflects the attached Target track.
        let summary = try await client.listClips()[0]
        #expect(summary.hasTargetSubtitle == true)
        #expect(summary.hasNativeSubtitle == false)
    }

    @Test
    func attachSubtitleRejectsUnknownFormats() async throws {
        let client = try makeClient()
        let clip = try await client.importClip(filePath: try makeMediaFile().path)

        await #expect(throws: JoJoError.self) {
            _ = try await client.attachSubtitle(
                videoId: clip.id,
                format: "sub",
                language: nil,
                role: .target,
                content: "not a subtitle"
            )
        }
    }

    // MARK: - Word segmentation (the real Rust segmenter)

    @Test
    func segmentsEnglishTextIntoWordAndPunctuationTokens() async throws {
        let client = try makeClient()

        let tokens = try await client.segmentText("Hello, world!")
        let words = tokens.filter(\.isWord)
        #expect(words.map(\.text) == ["Hello", "world"])
        #expect(tokens.contains { !$0.isWord && $0.text == "," })
        // Offsets address the original UTF-16 text; whitespace is skipped
        // by the segmenter (the legacy web contract), so tokens join
        // without the spaces.
        let utf16 = Array("Hello, world!".utf16)
        let reconstructed = tokens.map {
            String(decoding: utf16[$0.startOffset..<$0.endOffset], as: UTF16.self)
        }
        #expect(reconstructed.joined() == "Hello,world!")
    }

    @Test
    func segmentsCJKTextIntoWordTokens() async throws {
        let client = try makeClient()
        let text = "今日はとても良い天気ですね"

        let tokens = try await client.segmentText(text)
        let words = tokens.filter(\.isWord)
        #expect(words.count > 1, "CJK text is segmented, not one blob")
        #expect(words.allSatisfy { !$0.text.isEmpty })
        #expect(words.map(\.text).joined() == text)
    }

    // MARK: - 100LS learning state

    @Test
    func clipStepAdvancesThroughAllFiveSteps() async throws {
        let client = try makeClient()
        let clip = try await client.importClip(filePath: try makeMediaFile().path)

        for step in StudyStep.allCases {
            try await client.setClipStep(videoId: clip.id, step: step)
            let summary = try await client.listClips()[0]
            #expect(summary.currentStep == step)
        }
    }

    @Test
    func passAutoIncrementsAndManuallySets() async throws {
        let client = try makeClient()
        let clip = try await client.importClip(filePath: try makeMediaFile().path)

        // Auto-increment (the Step-5 whole-clip trigger's destination).
        #expect(try await client.incrementPass(videoId: clip.id) == 1)
        #expect(try await client.incrementPass(videoId: clip.id) == 2)
        #expect(try await client.listClips()[0].passCount == 2)

        // Manual +/− correction and the "100" goal.
        try await client.setPassCount(videoId: clip.id, count: 41)
        #expect(try await client.listClips()[0].passCount == 41)
        try await client.setPassTarget(videoId: clip.id, target: 200)
        #expect(try await client.listClips()[0].passTarget == 200)
    }

    @Test
    func drillIncrementCountsPerLine() async throws {
        let client = try makeClient()
        let clip = try await client.importClip(filePath: try makeMediaFile().path)

        #expect(try await client.incrementDrill(videoId: clip.id, cueIndex: 2) == 1)
        #expect(try await client.incrementDrill(videoId: clip.id, cueIndex: 2) == 2)
        #expect(try await client.incrementDrill(videoId: clip.id, cueIndex: 5) == 1)

        let lines = try await client.getLineProgress(videoId: clip.id)
        #expect(lines.count == 2)
        #expect(lines.first(where: { $0.cueIndex == 2 })?.drillCount == 2)
        #expect(lines.first(where: { $0.cueIndex == 5 })?.drillCount == 1)
    }

    @Test
    func needsWorkTogglesOnAndOff() async throws {
        let client = try makeClient()
        let clip = try await client.importClip(filePath: try makeMediaFile().path)

        try await client.setNeedsWork(videoId: clip.id, cueIndex: 1, needsWork: true)
        var lines = try await client.getLineProgress(videoId: clip.id)
        #expect(lines.first(where: { $0.cueIndex == 1 })?.needsWork == true)
        #expect(try await client.listClips()[0].needsWorkCount == 1)

        try await client.setNeedsWork(videoId: clip.id, cueIndex: 1, needsWork: false)
        lines = try await client.getLineProgress(videoId: clip.id)
        #expect(lines.first(where: { $0.cueIndex == 1 })?.needsWork == false)
        #expect(try await client.listClips()[0].needsWorkCount == 0)
    }

    // MARK: - A–B loops

    @Test
    func abLoopsSaveListAndDelete() async throws {
        let client = try makeClient()
        let clip = try await client.importClip(filePath: try makeMediaFile().path)

        let loop = try await client.saveAbLoop(
            videoId: clip.id,
            startTime: 12.5,
            endTime: 20.0,
            label: "hard line"
        )
        #expect(loop.videoId == clip.id)
        #expect(loop.startTime == 12.5)
        #expect(loop.endTime == 20.0)
        #expect(loop.label == "hard line")

        _ = try await client.saveAbLoop(videoId: clip.id, startTime: 30, endTime: 40, label: nil)
        let loops = try await client.getAbLoops(videoId: clip.id)
        #expect(loops.count == 2)
        #expect(loops.map(\.startTime) == [12.5, 30.0])

        try await client.deleteAbLoop(id: loop.id)
        let remaining = try await client.getAbLoops(videoId: clip.id)
        #expect(remaining.count == 1)
        #expect(remaining.first?.label == nil)
    }

    // MARK: - Watch progress

    @Test
    func watchProgressSavesAndResumes() async throws {
        let client = try makeClient()
        let clip = try await client.importClip(filePath: try makeMediaFile().path)

        #expect(try await client.getProgress(videoId: clip.id) == nil)

        try await client.saveProgress(videoId: clip.id, positionSeconds: 95.5, playbackRate: 0.75)
        let progress = try await client.getProgress(videoId: clip.id)
        #expect(progress?.videoId == clip.id)
        #expect(progress?.positionSeconds == 95.5)
        #expect(progress?.playbackRate == 0.75)

        // The library summary carries the resume position.
        #expect(try await client.listClips()[0].lastPosition == 95.5)
    }

    // MARK: - Duration (the shell's player measures it)

    @Test
    func updateClipDurationFeedsTheSummary() async throws {
        let client = try makeClient()
        let clip = try await client.importClip(filePath: try makeMediaFile().path)
        #expect(try await client.listClips()[0].duration == nil)

        try await client.updateClipDuration(videoId: clip.id, duration: 187.5)
        #expect(try await client.listClips()[0].duration == 187.5)
    }
}
