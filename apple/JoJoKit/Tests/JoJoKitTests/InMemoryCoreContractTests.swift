import Testing
@testable import JoJoKit

/// The in-memory core contract: learning-state rules, loops, settings,
/// first-launch, and the Secrets policy (the API key's only homes).
@Suite
struct InMemoryCoreContractTests {

    private let core: InMemoryJoJoCoreClient

    init() async {
        core = InMemoryJoJoCoreClient()
    }

    // MARK: - Learning state rules

    @Test
    func stepClampsIntoOneThroughFive() async throws {
        let clip = try await core.importClip(filePath: "/tmp/a.mp4")
        try await core.setClipStep(videoId: clip.id, step: StudyStep(clamping: 99))
        var summary = try await core.listClips()[0]
        #expect(summary.currentStep == .byEar)
        try await core.setClipStep(videoId: clip.id, step: StudyStep(clamping: -3))
        summary = try await core.listClips()[0]
        #expect(summary.currentStep == .blindWatch)
    }

    @Test
    func passTargetNeverDropsBelowOne() async throws {
        let clip = try await core.importClip(filePath: "/tmp/a.mp4")
        try await core.setPassTarget(videoId: clip.id, target: 0)
        let summary = try await core.listClips()[0]
        #expect(summary.passTarget == 1)
    }

    @Test
    func drillAndNeedsWorkPersistPerLine() async throws {
        let clip = try await core.importClip(filePath: "/tmp/a.mp4")
        _ = try await core.incrementDrill(videoId: clip.id, cueIndex: 4)
        let afterOne = try await core.incrementDrill(videoId: clip.id, cueIndex: 4)
        #expect(afterOne == 2)

        try await core.setNeedsWork(videoId: clip.id, cueIndex: 4, needsWork: true)
        let lines = try await core.getLineProgress(videoId: clip.id)
        #expect(lines.first?.cueIndex == 4)
        #expect(lines.first?.drillCount == 2)
        #expect(lines.first?.needsWork == true)
        let summary = try await core.listClips()[0]
        #expect(summary.needsWorkCount == 1)
    }

    @Test
    func subtitleRolesSurfaceInSummary() async throws {
        let clip = try await core.importClip(filePath: "/tmp/a.mp4")
        var summary = try await core.listClips()[0]
        #expect(!summary.hasTargetSubtitle)
        #expect(!summary.hasNativeSubtitle)

        _ = try await core.attachSubtitle(
            videoId: clip.id, format: "srt", language: "en", role: .target,
            content: "1\n00:00:01,000 --> 00:00:02,000\nHi.\n"
        )
        summary = try await core.listClips()[0]
        #expect(summary.hasTargetSubtitle, "untagged defaults to target semantics")
        #expect(!summary.hasNativeSubtitle)

        _ = try await core.attachSubtitle(
            videoId: clip.id, format: "srt", language: "zh", role: .native,
            content: "1\n00:00:01,000 --> 00:00:02,000\n你好。\n"
        )
        summary = try await core.listClips()[0]
        #expect(summary.hasNativeSubtitle)
    }

    @Test
    func unsupportedSubtitleFormatThrows() async throws {
        let clip = try await core.importClip(filePath: "/tmp/a.mp4")
        await #expect(throws: JoJoError.unsupportedSubtitleFormat("ass")) {
            _ = try await core.attachSubtitle(
                videoId: clip.id, format: "ass", language: nil, role: .target, content: ""
            )
        }
    }

    // MARK: - A–B loops

    @Test
    func savedLoopsRoundTrip() async throws {
        let clip = try await core.importClip(filePath: "/tmp/a.mp4")
        let saved = try await core.saveAbLoop(
            videoId: clip.id, startTime: 3, endTime: 8, label: "hard bit"
        )
        var loops = try await core.getAbLoops(videoId: clip.id)
        #expect(loops.count == 1)
        #expect(saved.label == "hard bit")

        try await core.deleteAbLoop(id: saved.id)
        loops = try await core.getAbLoops(videoId: clip.id)
        #expect(loops.isEmpty)
    }

    // MARK: - Native gloss (ADR-0002)

    @Test
    func translateCueToNativeIsCachedPerLine() async throws {
        let clip = try await core.importClip(filePath: "/tmp/a.mp4")
        _ = try await core.attachSubtitle(
            videoId: clip.id, format: "srt", language: "en", role: .target,
            content: "1\n00:00:01,000 --> 00:00:02,000\nHello.\n"
        )
        let first = try await core.translateCueToNative(videoId: clip.id, cueIndex: 0, apiKey: "test-key")
        #expect(!first.isEmpty)
        let second = try await core.translateCueToNative(videoId: clip.id, cueIndex: 0, apiKey: "test-key")
        #expect(first == second, "the generated Native line is cached")
    }

    // MARK: - Settings & first launch

    @Test
    func settingsRoundTrip() async throws {
        let existing = try await core.getSetting(key: "api_base_url")
        #expect(existing == nil)
        try await core.setSetting(key: "api_base_url", value: "https://api.example.com/v1")
        let loaded = try await core.getSetting(key: "api_base_url")
        #expect(loaded == "https://api.example.com/v1")
    }

    @Test
    func firstLaunchFlipsOnce() async throws {
        let before = try await core.isFirstLaunch()
        #expect(before)
        try await core.markOnboardingShown()
        let after = try await core.isFirstLaunch()
        #expect(!after)
    }

    // MARK: - Content identity

    @Test
    func importsAreIdentifiedByContentHash() async throws {
        let a = try await core.importClip(filePath: "/tmp/same.mp4")
        let b = try await core.importClip(filePath: "/tmp/same.mp4")
        #expect(a.contentHash == b.contentHash, "same file → same cross-device identity")
        let c = try await core.importClip(filePath: "/tmp/other.mp4")
        #expect(a.contentHash != c.contentHash)
    }

    // MARK: - Secrets policy

    @Test
    func inMemorySecretStoreRoundTrip() throws {
        let store = InMemorySecretStore()
        #expect(try store.loadAPIKey() == nil)
        try store.saveAPIKey("sk-abc")
        #expect(try store.loadAPIKey() == "sk-abc")
        try store.saveAPIKey("sk-xyz")
        #expect(try store.loadAPIKey() == "sk-xyz", "saving overwrites")
        try store.deleteAPIKey()
        #expect(try store.loadAPIKey() == nil)
        // Deleting a missing key is not an error.
        try store.deleteAPIKey()
    }

    @Test
    func keychainStoreUsesJojoServiceAndLlmAccount() {
        let store = KeychainStore()
        #expect(store.service == KeychainStore.defaultService)
        #expect(store.account == KeychainStore.llmAPIKeyAccount)
    }
}
