import Foundation

/// A complete, working in-memory `JoJoCoreClient` — the engine behind
/// SwiftUI previews and the unit tests. Later, `LiveJoJoCoreClient` will
/// wrap the UniFFI bindings over the Rust core; until then this client
/// exercises every rule of the real contract (ADR-0001 / ADR-0002).
public actor InMemoryJoJoCoreClient: JoJoCoreClient {

    // MARK: - Test hooks

    /// Number of *cache-missing* `analyzeSentence` computations performed.
    public private(set) var analyzeComputeCount = 0

    /// Optional stub the tests can install to fake the LLM.
    /// Return nil to fall back to the canned response.
    public var analyzeHandler: (@Sendable (_ sentence: String, _ context: [String]) async throws -> LlmResponse?)?

    /// The outcome the next `syncNow()` reports (defaults to `.noPeers`).
    public private(set) var syncOutcome: SyncRoundOutcome?

    /// When set, the next `syncNow()` throws this error.
    public private(set) var syncError: (any Error)?

    /// Test seam: the outcome the next `syncNow()` reports.
    public func setSyncOutcome(_ outcome: SyncRoundOutcome?) {
        syncOutcome = outcome
    }

    /// Test seam: makes the next `syncNow()` throw.
    public func setSyncError(_ error: (any Error)?) {
        syncError = error
    }

    /// Test seam: installs a stub LLM handler.
    public func setAnalyzeHandler(_ handler: (@Sendable (_ sentence: String, _ context: [String]) async throws -> LlmResponse?)?) {
        analyzeHandler = handler
    }

    /// Snapshot of every stored setting — lets tests assert that an API key
    /// never leaked into the settings store.
    public func allSettings() -> [String: String] { settings }

    // MARK: - State

    private struct ClipRecord {
        var id: Int
        var filePath: String
        var fileName: String
        var duration: Double?
        var lastPosition: Double?
        var step: StudyStep
        var passCount: Int
        var passTarget: Int
        var contentHash: String
        var createdAt: Int
        var lastTouchedAt: Int
    }

    private var clips: [Int: ClipRecord] = [:]
    private var subtitles: [Int: [SubtitleTrack]] = [:]
    private var lines: [Int: [Int: LineProgress]] = [:]
    private var loops: [Int: [AbLoop]] = [:]
    private var progress: [Int: WatchProgress] = [:]
    private var settings: [String: String] = [:]
    private var llmCache: [String: LlmResponse] = [:]
    private var nativeCache: [String: String] = [:]
    private var firstLaunch = true
    private var clock = 0
    private var nextID = 1

    public init() {}

    // MARK: - Clips

    public func listClips() async throws -> [ClipSummary] {
        let sorted = clips.values.sorted {
            $0.lastTouchedAt == $1.lastTouchedAt ? $0.createdAt > $1.createdAt : $0.lastTouchedAt > $1.lastTouchedAt
        }
        return sorted.map(summary(of:))
    }

    public func importClip(filePath: String) async throws -> ClipSummary {
        let id = nextID
        nextID += 1
        clock += 1
        let record = ClipRecord(
            id: id,
            filePath: filePath,
            fileName: URL(fileURLWithPath: filePath).lastPathComponent,
            duration: nil,
            lastPosition: nil,
            step: .blindWatch,
            passCount: 0,
            passTarget: 100,
            contentHash: Self.contentHash(of: filePath),
            createdAt: clock,
            lastTouchedAt: clock
        )
        clips[id] = record
        return summary(of: record)
    }

    public func updateClipDuration(videoId: Int, duration: Double) async throws {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        clips[videoId]?.duration = duration
    }

    // MARK: - Subtitles

    @discardableResult
    public func attachSubtitle(
        videoId: Int,
        format: String,
        language: String?,
        role: SubtitleRole?,
        content: String
    ) async throws -> SubtitleTrack {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        let normalized = format.lowercased()
        guard normalized == "srt" else {
            throw JoJoError.unsupportedSubtitleFormat(format)
        }
        let cues = try SrtParser.parse(content)
        let track = SubtitleTrack(
            id: nextID,
            videoId: videoId,
            format: normalized,
            language: language,
            role: role,
            isGenerated: false,
            cues: cues
        )
        nextID += 1
        subtitles[videoId, default: []].append(track)
        return track
    }

    /// Attaches pre-built cues directly — convenience for previews/tests.
    @discardableResult
    public func attachCues(
        videoId: Int,
        format: String = "srt",
        language: String? = nil,
        role: SubtitleRole? = .target,
        cues: [SubtitleCue]
    ) async throws -> SubtitleTrack {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        let track = SubtitleTrack(
            id: nextID,
            videoId: videoId,
            format: format,
            language: language,
            role: role,
            isGenerated: false,
            cues: cues
        )
        nextID += 1
        subtitles[videoId, default: []].append(track)
        return track
    }

    public func getSubtitles(videoId: Int) async throws -> [SubtitleTrack] {
        subtitles[videoId] ?? []
    }

    public func segmentText(_ text: String) async throws -> [WordToken] {
        WordSegmenter.segment(text)
    }

    // MARK: - Learning state

    public func getLineProgress(videoId: Int) async throws -> [LineProgress] {
        (lines[videoId] ?? [:]).values.sorted { $0.cueIndex < $1.cueIndex }
    }

    public func setClipStep(videoId: Int, step: StudyStep) async throws {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        clips[videoId]?.step = StudyStep(clamping: step.rawValue)
    }

    public func incrementPass(videoId: Int) async throws -> Int {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        clips[videoId]?.passCount += 1
        return clips[videoId]?.passCount ?? 0
    }

    public func setPassCount(videoId: Int, count: Int) async throws {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        clips[videoId]?.passCount = max(0, count)
    }

    public func setPassTarget(videoId: Int, target: Int) async throws {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        clips[videoId]?.passTarget = max(1, target)
    }

    public func incrementDrill(videoId: Int, cueIndex: Int) async throws -> Int {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        var map = lines[videoId] ?? [:]
        let current = map[cueIndex] ?? LineProgress(cueIndex: cueIndex, drillCount: 0, needsWork: false)
        let next = LineProgress(cueIndex: cueIndex, drillCount: current.drillCount + 1, needsWork: current.needsWork)
        map[cueIndex] = next
        lines[videoId] = map
        return next.drillCount
    }

    public func setNeedsWork(videoId: Int, cueIndex: Int, needsWork: Bool) async throws {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        var map = lines[videoId] ?? [:]
        let current = map[cueIndex] ?? LineProgress(cueIndex: cueIndex, drillCount: 0, needsWork: false)
        map[cueIndex] = LineProgress(cueIndex: cueIndex, drillCount: current.drillCount, needsWork: needsWork)
        lines[videoId] = map
    }

    // MARK: - A–B loops

    public func getAbLoops(videoId: Int) async throws -> [AbLoop] {
        loops[videoId] ?? []
    }

    public func saveAbLoop(
        videoId: Int,
        startTime: Double,
        endTime: Double,
        label: String?
    ) async throws -> AbLoop {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        let loop = AbLoop(
            id: nextID,
            videoId: videoId,
            startTime: startTime,
            endTime: endTime,
            label: label
        )
        nextID += 1
        loops[videoId, default: []].append(loop)
        return loop
    }

    public func deleteAbLoop(id: Int) async throws {
        for (videoId, videoLoops) in loops {
            if let index = videoLoops.firstIndex(where: { $0.id == id }) {
                loops[videoId]?.remove(at: index)
                return
            }
        }
    }

    // MARK: - Progress

    public func saveProgress(videoId: Int, positionSeconds: Double, playbackRate: Double) async throws {
        guard clips[videoId] != nil else { throw JoJoError.clipNotFound(videoId) }
        clock += 1
        progress[videoId] = WatchProgress(
            videoId: videoId,
            positionSeconds: positionSeconds,
            playbackRate: playbackRate
        )
        clips[videoId]?.lastPosition = positionSeconds
        clips[videoId]?.lastTouchedAt = clock
    }

    public func getProgress(videoId: Int) async throws -> WatchProgress? {
        progress[videoId]
    }

    // MARK: - LLM

    /// The API key is accepted per call (the shell loads it from the
    /// Keychain) but the in-memory client never needs it — it answers from
    /// its canned-response cache.
    public func analyzeSentence(sentence: String, context: [String], apiKey: String) async throws -> LlmResponse {
        let key = Self.textHash(sentence)
        if let cached = llmCache[key] {
            return cached
        }
        analyzeComputeCount += 1
        let response = try await analyzeHandler?(sentence, context) ?? Self.cannedResponse(sentence: sentence, context: context)
        llmCache[key] = response
        return response
    }

    /// The LLM-generated Native gloss of one Target line (ADR-0002),
    /// cached per line like the real core caches into `llm_cache`.
    public func translateCueToNative(videoId: Int, cueIndex: Int, apiKey: String) async throws -> String {
        let tracks = subtitles[videoId] ?? []
        guard let target = tracks.first(where: { $0.effectiveRole == .target }),
              target.cues.indices.contains(cueIndex)
        else {
            throw JoJoError.cueNotFound(videoId: videoId, cueIndex: cueIndex)
        }
        let key = "\(videoId):\(cueIndex)"
        if let cached = nativeCache[key] {
            return cached
        }
        let gloss = "Native gloss of “\(target.cues[cueIndex].text)”"
        nativeCache[key] = gloss
        return gloss
    }

    // MARK: - Settings

    public func getSetting(key: String) async throws -> String? {
        settings[key]
    }

    public func setSetting(key: String, value: String) async throws {
        settings[key] = value
    }

    // MARK: - First launch

    public func isFirstLaunch() async throws -> Bool {
        firstLaunch
    }

    public func markOnboardingShown() async throws {
        firstLaunch = false
    }

    // MARK: - Sync

    public func syncNow() async throws -> SyncRoundOutcome {
        if let syncError {
            throw syncError
        }
        return syncOutcome ?? .noPeers
    }

    /// No-op: an in-memory database has no LAN identity to advertise.
    public func startSyncListener() async throws {}

    /// No-op (the listener was never running).
    public func stopSyncListener() async throws {}

    // MARK: - Helpers

    private func summary(of record: ClipRecord) -> ClipSummary {
        let tracks = subtitles[record.id] ?? []
        return ClipSummary(
            id: record.id,
            filePath: record.filePath,
            fileName: record.fileName,
            duration: record.duration,
            lastPosition: record.lastPosition,
            currentStep: record.step,
            passCount: record.passCount,
            passTarget: record.passTarget,
            contentHash: record.contentHash,
            hasTargetSubtitle: tracks.contains { $0.effectiveRole == .target },
            hasNativeSubtitle: tracks.contains { $0.role == .native },
            needsWorkCount: (lines[record.id] ?? [:]).values.count(where: \.needsWork)
        )
    }

    /// FNV-1a — the stand-in for the real core's content hash until the
    /// UniFFI bindings land.
    private static func contentHash(of string: String) -> String {
        var hash: UInt32 = 2166136261
        for byte in string.utf8 {
            hash = (hash ^ UInt32(byte)) &* 16777619
        }
        return String(format: "%08x", hash)
    }

    /// DJB2, mirroring the web `hashText` cache key.
    private static func textHash(_ string: String) -> String {
        var hash: UInt32 = 5381
        for unit in string.utf16 {
            hash = (hash &<< 5) &+ hash &+ UInt32(unit)
        }
        return String(format: "%08x", hash)
    }

    private static func cannedResponse(sentence: String, context: [String]) -> LlmResponse {
        LlmResponse(
            translation: "Native gloss of: \(sentence)",
            usageContext: [
                LlmUsageContext(
                    example: "The phrase turns up in “\(context.first ?? sentence)”.",
                    explanation: "A typical surrounding line for this usage."
                )
            ],
            grammarNotes: [
                LlmGrammarNote(
                    point: "Sentence shape",
                    explanation: "Breakdown of how “\(sentence)” is put together."
                )
            ],
            vocabulary: [
                LlmVocabularyItem(
                    word: String(sentence.prefix(12)),
                    definition: "The tapped word in context.",
                    pronunciation: "/sample/"
                )
            ]
        )
    }
}
