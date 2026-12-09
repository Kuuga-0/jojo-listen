import Testing
@testable import JoJoKit

/// The player surface: loading a Clip with its advisory defaults, cue
/// stepping, Needs-work toggling, the LLM word-analysis flow (API key
/// present vs missing), Pass manual ±, and the ADR-0001 auto Pass.
@Suite
@MainActor
struct PlayerViewModelTests {

    private let core: InMemoryJoJoCoreClient
    private let secrets: InMemorySecretStore
    private let viewModel: PlayerViewModel

    init() async throws {
        core = InMemoryJoJoCoreClient()
        secrets = InMemorySecretStore()
        let clip = try await core.importClip(filePath: "/tmp/episode.mp4")
        _ = try await core.attachSubtitle(
            videoId: clip.id,
            format: "srt",
            language: "en",
            role: .target,
            content: Fixtures.sampleSrt
        )
        try await core.setClipStep(videoId: clip.id, step: .nativeSubtitles)
        try await core.setPassCount(videoId: clip.id, count: 2)
        viewModel = PlayerViewModel(core: core, secrets: secrets)
    }

    private var loadedClip: ClipSummary {
        get async throws {
            try await core.listClips()[0]
        }
    }

    // MARK: - Loading

    @Test
    func loadAppliesAdvisorySubtitleModeDefaults() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)

        #expect(viewModel.clip?.id == clip.id)
        #expect(viewModel.step == .nativeSubtitles, "the Clip's Step is the seed")
        #expect(viewModel.subtitleMode == .native, "Step 2 advisories Native subs")
        #expect(viewModel.passCount == 2)
        #expect(viewModel.passTarget == 100)
        #expect(viewModel.targetTrack != nil)
        #expect(viewModel.targetTrack?.cues.count == 3)
        #expect(!viewModel.playback.isPassTrackingEnabled, "Step 2 never tracks Passes")
    }

    @Test
    func advisoryModeMappingAcrossAllSteps() {
        // 1 → off, 2 → native, 3 → target, 4 → target, 5 → off
        #expect(StudyStep.blindWatch.advisorySubtitleMode == .off)
        #expect(StudyStep.nativeSubtitles.advisorySubtitleMode == .native)
        #expect(StudyStep.lookup.advisorySubtitleMode == .target)
        #expect(StudyStep.shadowing.advisorySubtitleMode == .target)
        #expect(StudyStep.byEar.advisorySubtitleMode == .off)
    }

    @Test
    func setStepEngagesPassTrackingOnlyOnStep5() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)

        await viewModel.setStep(.byEar)
        #expect(viewModel.playback.isPassTrackingEnabled)
        #expect(viewModel.subtitleMode == .off, "Step 5 advisories subs off")

        await viewModel.setStep(.shadowing)
        #expect(!viewModel.playback.isPassTrackingEnabled, "leaving Step 5 disengages the tracker")
        #expect(viewModel.subtitleMode == .target)
    }

    // MARK: - Cue stepping

    @Test
    func stepPrevAndNextMovesThroughCues() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)
        // The fixture's cues: [1–4], [5.5–7.25], [8–10].
        viewModel.playback.processTick(2.0)
        #expect(viewModel.playback.activeCueIndex == 0)

        viewModel.stepToNextCue()
        #expect(abs(viewModel.playback.currentTime - 5.5) < 0.001)
        #expect(viewModel.playback.activeCueIndex == 1)

        viewModel.stepToNextCue()
        #expect(viewModel.playback.activeCueIndex == 2)
        #expect(!viewModel.playback.stepToNextCue(), "the last cue has no successor")

        // More than a second into cue 2 → step-previous restarts cue 2.
        viewModel.playback.processTick(9.5)
        viewModel.stepToPreviousCue()
        #expect(viewModel.playback.activeCueIndex == 2)

        // Exactly at the line start → step-previous retreats to cue 1.
        viewModel.playback.processTick(8.1)
        viewModel.stepToPreviousCue()
        #expect(viewModel.playback.activeCueIndex == 1)
    }

    // MARK: - Needs-work

    @Test
    func toggleNeedsWorkMarksAndUnmarksTheActiveLine() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)
        viewModel.playback.processTick(2.0)   // active cue 0

        await viewModel.toggleNeedsWork()
        #expect(viewModel.lines[0]?.needsWork == true)
        #expect(viewModel.activeLineNeedsWork)
        let afterMark = try await core.listClips()[0]
        #expect(afterMark.needsWorkCount == 1)

        await viewModel.toggleNeedsWork()
        #expect(viewModel.lines[0]?.needsWork == false)
        let afterUnmark = try await core.listClips()[0]
        #expect(afterUnmark.needsWorkCount == 0)
    }

    @Test
    func needsWorkEntriesListIsOrdered() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)
        await viewModel.toggleNeedsWork(cueIndex: 2)
        await viewModel.toggleNeedsWork(cueIndex: 0)

        #expect(viewModel.needsWorkEntries.map(\.cueIndex) == [0, 2])
    }

    // MARK: - LLM word analysis

    @Test
    func analyzeWordWithoutAPIKeyFailsQuietlyWithoutCallingTheLLM() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)
        let cue = viewModel.targetTrack!.cues[0]
        let token = viewModel.tokens(for: cue)[0]

        await viewModel.analyzeWord(token, in: cue)

        #expect(viewModel.analysisError != nil)
        #expect(viewModel.analysis == nil)
        #expect(viewModel.selectedWord == token.text)
        let computeCount = await core.analyzeComputeCount
        #expect(computeCount == 0, "no key saved → nothing is sent")
    }

    @Test
    func analyzeWordWithAPIKeyReturnsAnalysis() async throws {
        try secrets.saveAPIKey("sk-test-key")
        let clip = try await loadedClip
        await viewModel.load(clip: clip)
        let cue = viewModel.targetTrack!.cues[0]
        let token = viewModel.tokens(for: cue)[0]

        await viewModel.analyzeWord(token, in: cue)

        #expect(viewModel.analysisError == nil)
        #expect(viewModel.analysis != nil)
        #expect(viewModel.analysis?.translation.isEmpty == false)
        let computeCount = await core.analyzeComputeCount
        #expect(computeCount == 1)

        // The Keychain secret never leaked into the settings store.
        let settings = await core.allSettings()
        #expect(!settings.values.contains("sk-test-key"))
    }

    @Test
    func analysisCachesBySentence() async throws {
        try secrets.saveAPIKey("sk-test-key")
        let clip = try await loadedClip
        await viewModel.load(clip: clip)
        let cue = viewModel.targetTrack!.cues[0]
        let token = viewModel.tokens(for: cue)[0]

        await viewModel.analyzeWord(token, in: cue)
        viewModel.closeAnalysis()
        await viewModel.analyzeWord(token, in: cue)

        let computeCount = await core.analyzeComputeCount
        #expect(computeCount == 1, "the second analysis of the same sentence hits the cache")
    }

    // MARK: - Pass ±

    @Test
    func adjustPassClampsAtZeroAndPersists() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)

        await viewModel.adjustPass(by: 1)
        #expect(viewModel.passCount == 3)
        await viewModel.adjustPass(by: -10)
        #expect(viewModel.passCount == 0, "the counter never goes negative")
        let stored = try await core.listClips()[0]
        #expect(stored.passCount == 0)
    }

    // MARK: - ADR-0001 end to end

    @Test
    func step5ContinuousPlaythroughAutoIncrementsPass() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)
        await viewModel.setStep(.byEar)

        // Watch every cue substantially through (≥90% coverage).
        viewModel.playback.processTick(2.0)
        viewModel.playback.processTick(6.0)
        viewModel.playback.processTick(9.0)
        viewModel.playback.handleEnded()
        await waitForPassCount(3)

        #expect(viewModel.passCount == 3, "2 stored + 1 earned")
    }

    @Test
    func step5TaintedPlaythroughDoesNotIncrement() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)
        await viewModel.setStep(.byEar)

        viewModel.playback.processTick(2.0)
        viewModel.playback.processTick(6.0)
        viewModel.playback.seek(to: 200)   // a big forward jump taints it
        viewModel.playback.processTick(201)
        viewModel.playback.handleEnded()
        await settleTasks()

        #expect(viewModel.passCount == 2, "a skipped-to-the-end watch earns nothing")
    }

    @Test
    func step2WatchthroughNeverIncrementsPass() async throws {
        let clip = try await loadedClip
        await viewModel.load(clip: clip)
        await viewModel.setStep(.lookup)

        viewModel.playback.processTick(2.0)
        viewModel.playback.processTick(6.0)
        viewModel.playback.processTick(9.0)
        viewModel.playback.handleEnded()
        await settleTasks()

        #expect(viewModel.passCount == 2, "Steps 1–4 watch-throughs never count")
    }

    /// The earned Pass is recorded through a spawned MainActor task;
    /// yield until it lands.
    private func waitForPassCount(_ expected: Int) async {
        for _ in 0..<1000 {
            if viewModel.passCount == expected { return }
            await Task.yield()
        }
    }

    /// Yields a bounded number of times so a (wrongly) spawned record task
    /// would have had its chance to run.
    private func settleTasks() async {
        for _ in 0..<50 {
            await Task.yield()
        }
    }
}
