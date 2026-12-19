import Foundation
import Observation

/// The 100LS cockpit for the loaded Clip — the 100LS learning state, the
/// playback surface, and the LLM word-analysis flow. Everything the
/// LearningControlsView, SubtitleOverlayView, and AnalysisCardView render.
@MainActor
@Observable
public final class PlayerViewModel {

    // MARK: - Loaded Clip & learning state

    public private(set) var clip: ClipSummary?
    public private(set) var step: StudyStep = .blindWatch
    public private(set) var passCount = 0
    public private(set) var passTarget = 100
    /// Per-cue-index line state (drill count + needs-work).
    public private(set) var lines: [Int: LineProgress] = [:]
    /// Advisory: which subtitle track is shown. Cycling is always allowed.
    public private(set) var subtitleMode: SubtitleMode = .off

    public private(set) var targetTrack: SubtitleTrack?
    public private(set) var nativeTrack: SubtitleTrack?
    public private(set) var abLoops: [AbLoop] = []
    public private(set) var isDrillMode = false

    /// The currently visible line's needs-work flag (mirrors
    /// `lineStateResolver` output for the overlay's subtle indicator).
    public private(set) var activeLineNeedsWork = false

    // MARK: - LLM analysis

    public private(set) var analysis: LlmResponse?
    public private(set) var isAnalyzing = false
    public private(set) var analysisError: String?
    /// The word the learner tapped (kept for the Iris selection ring).
    public private(set) var selectedWord: String?
    public private(set) var analyzedCue: SubtitleCue?

    /// The playback engine. Views read time / active cue / state from it.
    public let playback: PlaybackController

    private let core: any JoJoCoreClient
    private let secrets: any SecretStore
    private var tokenCache: [String: [WordToken]] = [:]
    private var analysisContextWindow = 2

    public convenience init(core: any JoJoCoreClient, secrets: any SecretStore) {
        self.init(core: core, secrets: secrets, playback: PlaybackController())
    }

    public init(
        core: any JoJoCoreClient,
        secrets: any SecretStore,
        playback: PlaybackController
    ) {
        self.core = core
        self.secrets = secrets
        self.playback = playback
        wirePlayback()
    }

    // MARK: - Loading

    /// Loads a Clip: advisory defaults, tracks, line state, saved loops,
    /// and the resume position.
    public func load(clip: ClipSummary) async {
        self.clip = clip
        step = clip.currentStep
        passCount = clip.passCount
        passTarget = clip.passTarget
        subtitleMode = clip.currentStep.advisorySubtitleMode
        isDrillMode = false
        analysis = nil
        analysisError = nil
        selectedWord = nil
        analyzedCue = nil
        isAnalyzing = false
        tokenCache.removeAll()

        playback.load(fileURLPath: clip.filePath)
        playback.clearLoop()

        do {
            let tracks = try await core.getSubtitles(videoId: clip.id)
            targetTrack = tracks.first { $0.effectiveRole == .target }
            nativeTrack = tracks.first { $0.role == .native }
            lines = Dictionary(
                uniqueKeysWithValues: (try await core.getLineProgress(videoId: clip.id))
                    .map { ($0.cueIndex, $0) }
            )
            abLoops = try await core.getAbLoops(videoId: clip.id)

            let targetCues = targetTrack?.cues ?? []
            playback.setCues(targetCues)
            // ADR-0001: the tracker runs only while the Clip is on Step 5.
            playback.setPassTrackingEnabled(step == .byEar)

            if let progress = try await core.getProgress(videoId: clip.id),
               progress.positionSeconds > 0 {
                playback.seek(to: progress.positionSeconds)
            }
        } catch {
            analysisError = nil // subtitle/LLM errors surface per-action
            lines = [:]
            abLoops = []
            playback.setCues([])
            playback.setPassTrackingEnabled(false)
        }
    }

    // MARK: - Step & Pass (ADR-0001)

    /// Sets the Clip's advisory Step marker (by hand, never gated) and
    /// applies the advisory subtitle-mode default.
    public func setStep(_ newStep: StudyStep) async {
        step = newStep
        subtitleMode = newStep.advisorySubtitleMode
        playback.setPassTrackingEnabled(newStep == .byEar)
        if let clip {
            try? await core.setClipStep(videoId: clip.id, step: newStep)
        }
    }

    /// Manual ± correction of the Pass count — always available.
    public func adjustPass(by delta: Int) async {
        let next = max(0, passCount + delta)
        passCount = next
        if let clip {
            try? await core.setPassCount(videoId: clip.id, count: next)
        }
    }

    /// The tracker decided this play-through earned a Step-5 Pass.
    private func handlePassCompleted() {
        guard clip != nil, step == .byEar else { return }
        Task { await self.recordEarnedPass() }
    }

    private func recordEarnedPass() async {
        guard let clip else { return }
        if let next = try? await core.incrementPass(videoId: clip.id) {
            passCount = next
        }
    }

    // MARK: - Subtitle mode & rate

    public func cycleSubtitleMode() {
        subtitleMode = subtitleMode.cycle()
    }

    public func setSubtitleMode(_ mode: SubtitleMode) {
        subtitleMode = mode
    }

    public func cycleRate() {
        playback.cycleRate()
    }

    // MARK: - Cue stepping

    public func stepToNextCue() {
        playback.stepToNextCue()
    }

    public func stepToPreviousCue() {
        playback.stepToPreviousCue()
    }

    public func seekToCue(index: Int) {
        playback.seekToCue(index: index)
    }

    // MARK: - Needs-work (待加强)

    /// Toggles the needs-work mark on a line (defaults to the active line).
    public func toggleNeedsWork(cueIndex: Int? = nil) async {
        guard let clip,
              let index = cueIndex ?? playback.activeCueIndex
        else { return }
        let current = lines[index]
        let next = !(current?.needsWork ?? false)
        lines[index] = LineProgress(
            cueIndex: index,
            drillCount: current?.drillCount ?? 0,
            needsWork: next
        )
        if index == playback.activeCueIndex {
            activeLineNeedsWork = next
        }
        try? await core.setNeedsWork(videoId: clip.id, cueIndex: index, needsWork: next)
    }

    /// The Needs-work list, in playhead order.
    public var needsWorkEntries: [(cueIndex: Int, line: LineProgress)] {
        lines
            .filter(\.value.needsWork)
            .map { ($0.key, $0.value) }
            .sorted { $0.cueIndex < $1.cueIndex }
    }

    // MARK: - Drill mode (Step-4)

    /// Enters / leaves Drill mode. Entering auto-locks the loop to the
    /// active line; leaving records that line's reps. Returns whether the
    /// mode actually engaged (it needs an active line).
    @discardableResult
    public func setDrillMode(_ on: Bool) -> Bool {
        if on {
            isDrillMode = playback.setDrillMode(true)
            return isDrillMode
        }
        playback.setDrillMode(false)
        isDrillMode = false
        return false
    }

    /// The per-line drill tally for the locked line (live UI readout).
    public var currentLineDrillCount: Int {
        guard let index = playback.abLoop.drillCueIndex else { return 0 }
        return lines[index]?.drillCount ?? 0
    }

    // MARK: - A–B loops

    public func setAPoint() {
        playback.setAPoint()
    }

    public func setBPoint() {
        playback.setBPoint()
    }

    public func toggleLooping() {
        playback.toggleLooping()
    }

    public func clearLoop() {
        playback.clearLoop()
    }

    /// Saves the armed A–B loop for the Clip.
    public func saveCurrentLoop(label: String?) async {
        guard let clip,
              let a = playback.abLoop.aTime,
              let b = playback.abLoop.bTime
        else { return }
        if let saved = try? await core.saveAbLoop(
            videoId: clip.id,
            startTime: a,
            endTime: b,
            label: label
        ) {
            abLoops.append(saved)
        }
    }

    public func deleteLoop(id: Int) async {
        try? await core.deleteAbLoop(id: id)
        abLoops.removeAll { $0.id == id }
    }

    public func recall(loop: AbLoop) {
        playback.recall(loop: loop)
    }

    // MARK: - Word tokens

    /// Segmented tokens for a cue (cached per cue id). The in-memory core
    /// (and later the live UniFFI core) can override the built-in
    /// segmenter via `segmentText`; locally we keep a deterministic
    /// fallback so the overlay never waits on the core.
    public func tokens(for cue: SubtitleCue) -> [WordToken] {
        if let cached = tokenCache[cue.id] {
            return cached
        }
        let tokens = WordSegmenter.segment(cue.text)
        tokenCache[cue.id] = tokens
        return tokens
    }

    // MARK: - LLM analysis

    /// Analyze a tapped word: pauses playback, highlights the word, then
    /// runs the sentence analysis with surrounding context. With no API
    /// key saved in the Keychain, nothing is sent and a quiet error shows.
    public func analyzeWord(_ token: WordToken, in cue: SubtitleCue) async {
        selectedWord = token.text
        analyzedCue = cue
        playback.pause()
        await runAnalysis(sentence: cue.text)
    }

    public func closeAnalysis() {
        analysis = nil
        analysisError = nil
        selectedWord = nil
        analyzedCue = nil
        isAnalyzing = false
    }

    public func retryAnalysis() async {
        guard let cue = analyzedCue else { return }
        await runAnalysis(sentence: cue.text)
    }

    private func runAnalysis(sentence: String) async {
        guard let key = try? secrets.loadAPIKey(), !key.isEmpty else {
            isAnalyzing = false
            analysis = nil
            analysisError = "No API key saved. Add one in Settings."
            return
        }
        isAnalyzing = true
        analysisError = nil
        do {
            analysis = try await core.analyzeSentence(
                sentence: sentence,
                context: analysisContext(sentence: sentence),
                apiKey: key
            )
            isAnalyzing = false
        } catch {
            isAnalyzing = false
            analysis = nil
            analysisError = "Analysis failed. Please try again."
        }
    }

    /// Two cues before and after the analyzed line, like the web flow.
    private func analysisContext(sentence: String) -> [String] {
        guard let cues = targetTrack?.cues,
              let index = cues.firstIndex(where: { $0.id == analyzedCue?.id })
        else { return [sentence] }
        let start = max(0, index - analysisContextWindow)
        let end = min(cues.count - 1, index + analysisContextWindow)
        return cues[start...end].map(\.text)
    }

    // MARK: - Wiring

    private func wirePlayback() {
        playback.lineStateResolver = { [weak self] index in
            self?.lines[index]
        }
        playback.onCueChanged = { [weak self] _, _, needsWork in
            self?.activeLineNeedsWork = needsWork
        }
        playback.onPassCompleted = { [weak self] in
            self?.handlePassCompleted()
        }
        playback.abLoop.onLineLeft = { [weak self] cueIndex, reps in
            self?.recordDrillReps(cueIndex: cueIndex, reps: reps)
        }
        playback.onDurationResolved = { [weak self] duration in
            self?.persistDuration(duration)
        }
    }

    /// Leaving a drill line records its Drill count (`CONTEXT.md`).
    private func recordDrillReps(cueIndex: Int, reps: Int) {
        guard let clip else { return }
        let current = lines[cueIndex]
        lines[cueIndex] = LineProgress(
            cueIndex: cueIndex,
            drillCount: (current?.drillCount ?? 0) + reps,
            needsWork: current?.needsWork ?? false
        )
        Task { [weak self] in
            guard let self else { return }
            for _ in 0..<reps {
                _ = try? await self.core.incrementDrill(videoId: clip.id, cueIndex: cueIndex)
            }
        }
    }

    private func persistDuration(_ duration: Double) {
        guard let clip else { return }
        Task { [weak self] in
            guard let self else { return }
            try? await self.core.updateClipDuration(videoId: clip.id, duration: duration)
        }
    }
}
