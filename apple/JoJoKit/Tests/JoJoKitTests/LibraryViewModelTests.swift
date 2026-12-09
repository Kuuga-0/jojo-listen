import Testing
@testable import JoJoKit

/// The Popover library: listing, importing, and the LAN sync round with
/// its toast / outcome handling.
@Suite
@MainActor
struct LibraryViewModelTests {

    private let core: InMemoryJoJoCoreClient
    private let viewModel: LibraryViewModel

    init() {
        core = InMemoryJoJoCoreClient()
        viewModel = LibraryViewModel(core: core)
    }

    // MARK: - Listing

    @Test
    func loadClipsListsTheLibrary() async throws {
        _ = try await core.importClip(filePath: "/tmp/a.mp4")
        _ = try await core.importClip(filePath: "/tmp/b.mp4")
        await viewModel.loadClips()

        #expect(viewModel.clips.count == 2)
        #expect(viewModel.clips[0].fileName == "b.mp4", "most recently touched first")
        #expect(viewModel.clips[0].passTarget == 100)
        #expect(viewModel.clips[0].currentStep == .blindWatch)
        #expect(!viewModel.isLoading)
    }

    @Test
    func emptyLibraryLoadsCleanly() async {
        await viewModel.loadClips()
        #expect(viewModel.clips.isEmpty)
        #expect(viewModel.toast == nil)
    }

    // MARK: - Import

    @Test
    func importClipPrependsAndToastsQuietly() async throws {
        _ = try await core.importClip(filePath: "/tmp/first.mp4")
        await viewModel.loadClips()

        let imported = await viewModel.importClip(filePath: "/tmp/second.mp4")
        #expect(imported != nil)
        #expect(viewModel.clips.count == 2)
        #expect(viewModel.clips.first?.id == imported?.id, "new imports surface at the top")
        #expect(viewModel.toast?.message == "Imported second.mp4.")
        #expect(viewModel.toast?.kind == .info)

        let stored = try await core.listClips()
        #expect(stored.count == 2)
    }

    @Test
    func failedImportToastsAnError() async {
        let failing = StubFailingClient()
        let vm = LibraryViewModel(core: failing)
        let imported = await vm.importClip(filePath: "/tmp/x.mp4")
        #expect(imported == nil)
        #expect(vm.toast?.kind == .error)
    }

    // MARK: - Sync

    @Test
    func syncNowReportsTheOutcomeAndToasts() async throws {
        await core.setSyncOutcome(SyncRoundOutcome(
            peersFound: 1,
            clipsMerged: 2,
            clipsSent: 3,
            clipsReceived: 1,
            summary: "Synced with 1 peer.",
            hadError: false
        ))
        await viewModel.syncNow()

        #expect(viewModel.lastSyncOutcome?.peersFound == 1)
        #expect(viewModel.lastSyncOutcome?.clipsMerged == 2)
        #expect(viewModel.toast?.message == "Synced with 1 peer.")
        #expect(viewModel.toast?.kind == .success)
    }

    @Test
    func syncWithNoPeersStaysQuiet() async {
        await viewModel.syncNow()
        #expect(viewModel.toast?.kind == .info)
        #expect(viewModel.toast?.message == SyncRoundOutcome.noPeers.summary)
    }

    @Test
    func syncFailureToastsAnErrorAndKeepsOutcomeNil() async {
        await core.setSyncError(StubError.network)
        await viewModel.syncNow()

        #expect(viewModel.toast?.kind == .error)
        #expect(viewModel.lastSyncOutcome == nil)
    }

    @Test
    func dismissToastClearsIt() async {
        await viewModel.syncNow()
        #expect(viewModel.toast != nil)
        viewModel.dismissToast()
        #expect(viewModel.toast == nil)
    }
}

// MARK: - Stub client for failure paths

private struct StubError: Error, Sendable {
    static let network = StubError()
}

private struct StubFailingClient: JoJoCoreClient {
    func listClips() async throws -> [ClipSummary] { [] }
    func importClip(filePath: String) async throws -> ClipSummary {
        throw StubError.network
    }
    func updateClipDuration(videoId: Int, duration: Double) async throws {}
    func attachSubtitle(videoId: Int, format: String, language: String?, role: SubtitleRole?, content: String) async throws -> SubtitleTrack {
        SubtitleTrack(id: 0, videoId: videoId, format: format, language: language, role: role, isGenerated: false, cues: [])
    }
    func getSubtitles(videoId: Int) async throws -> [SubtitleTrack] { [] }
    func segmentText(_ text: String) async throws -> [WordToken] { [] }
    func getLineProgress(videoId: Int) async throws -> [LineProgress] { [] }
    func setClipStep(videoId: Int, step: StudyStep) async throws {}
    func incrementPass(videoId: Int) async throws -> Int { 0 }
    func setPassCount(videoId: Int, count: Int) async throws {}
    func setPassTarget(videoId: Int, target: Int) async throws {}
    func incrementDrill(videoId: Int, cueIndex: Int) async throws -> Int { 0 }
    func setNeedsWork(videoId: Int, cueIndex: Int, needsWork: Bool) async throws {}
    func getAbLoops(videoId: Int) async throws -> [AbLoop] { [] }
    func saveAbLoop(videoId: Int, startTime: Double, endTime: Double, label: String?) async throws -> AbLoop {
        AbLoop(id: 0, videoId: videoId, startTime: startTime, endTime: endTime, label: label)
    }
    func deleteAbLoop(id: Int) async throws {}
    func saveProgress(videoId: Int, positionSeconds: Double, playbackRate: Double) async throws {}
    func getProgress(videoId: Int) async throws -> WatchProgress? { nil }
    func analyzeSentence(sentence: String, context: [String], apiKey: String) async throws -> LlmResponse {
        LlmResponse(translation: "", usageContext: [], grammarNotes: [], vocabulary: [])
    }
    func translateCueToNative(videoId: Int, cueIndex: Int, apiKey: String) async throws -> String { "" }
    func getSetting(key: String) async throws -> String? { nil }
    func setSetting(key: String, value: String) async throws {}
    func isFirstLaunch() async throws -> Bool { true }
    func markOnboardingShown() async throws {}
    func syncNow() async throws -> SyncRoundOutcome { .noPeers }
    func startSyncListener() async throws {}
    func stopSyncListener() async throws {}
}
