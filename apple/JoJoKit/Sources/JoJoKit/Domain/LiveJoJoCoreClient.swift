import Foundation
import JoJoCoreBindings

/// The production `JoJoCoreClient`: the real Rust core
/// (`core/jojo-core`) behind the UniFFI-generated `JoJoCore` object
/// (`JoJoCoreBindings`), mapped onto the shared Apple-side domain models.
///
/// Everything downstream (views, view models, tests) keeps depending on
/// `any JoJoCoreClient`; this is the implementation the macOS and iOS
/// shells launch with. The wrapped `JoJoCore` is thread-safe (a mutex
/// guards the engine inside Rust), and every blocking SQLite / filesystem
/// / network call is hopped off the caller's actor (the main actor in the
/// shells) onto a detached task before it crosses the FFI seam.
///
/// API keys are passed **per call** from the shell's Keychain
/// (`SecretStore`) straight into the core's LLM request — never stored in
/// SQLite, never held here.
public struct LiveJoJoCoreClient: JoJoCoreClient {

    /// The UniFFI-generated facade over `JoJoEngine` (thread-safe;
    /// `@unchecked Sendable` by construction).
    public let core: JoJoCoreBindings.JoJoCore

    /// Wraps an already-open UniFFI `JoJoCore`.
    public init(core: JoJoCoreBindings.JoJoCore) {
        self.core = core
    }

    /// The default on-disk location (macOS and iOS alike): the app's
    /// Application Support directory.
    ///
    /// - macOS: `~/Library/Application Support/JoJoListen/jojo-listen.db`
    ///   with media under `…/JoJoListen/media`.
    /// - iOS: the sandbox's Application Support directory, same layout.
    public static func openDefault() throws -> LiveJoJoCoreClient {
        let fileManager = FileManager.default
        let appSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = appSupport.appendingPathComponent("JoJoListen", isDirectory: true)
        let database = root.appendingPathComponent("jojo-listen.db")
        let media = root.appendingPathComponent("media", isDirectory: true)
        try fileManager.createDirectory(at: media, withIntermediateDirectories: true)
        return LiveJoJoCoreClient(
            core: try JoJoCoreBindings.JoJoCore(dbPath: database.path, mediaDir: media.path)
        )
    }

    /// An engine over a throwaway in-memory SQLite database — previews and
    /// end-to-end tests of this client (`LiveJoJoCoreClientTests`). An
    /// in-memory database cannot run the LAN sync listener.
    public static func inMemory() throws -> LiveJoJoCoreClient {
        LiveJoJoCoreClient(core: try JoJoCoreBindings.JoJoCore.newInMemory())
    }

    // MARK: - Off-actor FFI hop

    /// Runs one blocking core call off the caller's actor. The Rust object
    /// is `Sendable`; the hop keeps SQLite/LLM/network latency off the
    /// main thread the shells drive their UI from.
    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    // MARK: - Clips

    public func listClips() async throws -> [ClipSummary] {
        try await run { [core] in
            try core.listClips().map { try Self.summary($0, tracksOf: core) }
        }
    }

    public func importClip(filePath: String) async throws -> ClipSummary {
        let fileName = (filePath as NSString).lastPathComponent
        return try await run { [core] in
            // Auto-discovery stays off: the macOS shell's ClipImporter
            // attaches the adjacent subtitle itself (with its own UI
            // affordances), and a re-attach would just replace the track.
            let raw = try core.importClip(
                filePath: filePath,
                fileName: fileName,
                duration: nil,
                autoDiscoverSubtitles: false
            )
            return try Self.summary(raw, tracksOf: core)
        }
    }

    public func updateClipDuration(videoId: Int, duration: Double) async throws {
        try await run { [core] in
            try core.updateClipDuration(videoId: Int64(videoId), duration: duration)
        }
    }

    // MARK: - Subtitles (ADR-0002: hybrid Native — real file or LLM-generated)

    public func attachSubtitle(
        videoId: Int,
        format: String,
        language: String?,
        role: SubtitleRole?,
        content: String
    ) async throws -> SubtitleTrack {
        let ffiFormat: JoJoCoreBindings.SubtitleFormat
        switch format.lowercased() {
        case "srt": ffiFormat = .srt
        case "ass", "ssa": ffiFormat = .ass
        case "vtt": ffiFormat = .vtt
        default: throw JoJoError.unsupportedSubtitleFormat(format)
        }
        return try await run { [core] in
            let track = try core.attachSubtitleContent(
                videoId: Int64(videoId),
                content: content,
                format: ffiFormat,
                language: language,
                role: Self.ffiRole(role),
                isGenerated: false
            )
            return Self.track(track)
        }
    }

    public func getSubtitles(videoId: Int) async throws -> [SubtitleTrack] {
        try await run { [core] in
            try core.getSubtitleTracks(videoId: Int64(videoId)).map(Self.track)
        }
    }

    public func segmentText(_ text: String) async throws -> [WordToken] {
        try await run {
            JoJoCoreBindings.segmentWords(text: text).map(Self.token)
        }
    }

    // MARK: - 100LS learning state (ADR-0001)

    public func getLineProgress(videoId: Int) async throws -> [LineProgress] {
        try await run { [core] in
            try core.getLineProgress(videoId: Int64(videoId)).map(Self.line)
        }
    }

    public func setClipStep(videoId: Int, step: StudyStep) async throws {
        try await run { [core] in
            try core.setClipStep(videoId: Int64(videoId), step: Int32(step.rawValue))
        }
    }

    public func incrementPass(videoId: Int) async throws -> Int {
        try await run { [core] in
            Int(try core.incrementPass(videoId: Int64(videoId)))
        }
    }

    public func setPassCount(videoId: Int, count: Int) async throws {
        try await run { [core] in
            try core.setPassCount(videoId: Int64(videoId), passCount: Int32(count))
        }
    }

    public func setPassTarget(videoId: Int, target: Int) async throws {
        try await run { [core] in
            try core.setPassTarget(videoId: Int64(videoId), passTarget: Int32(target))
        }
    }

    public func incrementDrill(videoId: Int, cueIndex: Int) async throws -> Int {
        try await run { [core] in
            Int(try core.incrementDrill(videoId: Int64(videoId), cueIndex: Int32(cueIndex)))
        }
    }

    public func setNeedsWork(videoId: Int, cueIndex: Int, needsWork: Bool) async throws {
        try await run { [core] in
            try core.setNeedsWork(videoId: Int64(videoId), cueIndex: Int32(cueIndex), needsWork: needsWork)
        }
    }

    // MARK: - A–B loops

    public func getAbLoops(videoId: Int) async throws -> [AbLoop] {
        try await run { [core] in
            try core.getAbLoops(videoId: Int64(videoId)).map(Self.loop)
        }
    }

    public func saveAbLoop(
        videoId: Int,
        startTime: Double,
        endTime: Double,
        label: String?
    ) async throws -> AbLoop {
        try await run { [core] in
            let id = try core.insertAbLoop(
                videoId: Int64(videoId),
                startTime: startTime,
                endTime: endTime,
                label: label
            )
            return AbLoop(
                id: Int(id),
                videoId: videoId,
                startTime: startTime,
                endTime: endTime,
                label: label
            )
        }
    }

    public func deleteAbLoop(id: Int) async throws {
        try await run { [core] in
            try core.deleteAbLoop(loopId: Int64(id))
        }
    }

    // MARK: - Playback position

    public func saveProgress(videoId: Int, positionSeconds: Double, playbackRate: Double) async throws {
        try await run { [core] in
            try core.saveProgress(
                videoId: Int64(videoId),
                positionSeconds: positionSeconds,
                playbackRate: playbackRate,
                lastPosition: Int64(Date().timeIntervalSince1970 * 1000)
            )
        }
    }

    public func getProgress(videoId: Int) async throws -> WatchProgress? {
        try await run { [core] in
            try core.getProgress(videoId: Int64(videoId)).map(Self.progress)
        }
    }

    // MARK: - LLM (API key per call, from the Keychain — never stored)

    public func analyzeSentence(sentence: String, context: [String], apiKey: String) async throws -> LlmResponse {
        try await run { [core] in
            Self.response(try core.analyzeSentence(sentence: sentence, context: context, apiKey: apiKey))
        }
    }

    public func translateCueToNative(videoId: Int, cueIndex: Int, apiKey: String) async throws -> String {
        try await run { [core] in
            let tracks = try core.getSubtitleTracks(videoId: Int64(videoId))
            guard let target = tracks.first(where: { ($0.role ?? .target) == .target }),
                  target.cues.indices.contains(cueIndex)
            else {
                throw JoJoError.cueNotFound(videoId: videoId, cueIndex: cueIndex)
            }
            let glosses = try core.translateNativeLines(
                lines: [target.cues[cueIndex].text],
                apiKey: apiKey
            )
            guard let gloss = glosses.first else {
                throw JoJoError.invalidSubtitle("the core returned no translation")
            }
            return gloss
        }
    }

    // MARK: - Settings

    public func getSetting(key: String) async throws -> String? {
        try await run { [core] in
            try core.getSetting(key: key)
        }
    }

    public func setSetting(key: String, value: String) async throws {
        try await run { [core] in
            try core.setSetting(key: key, value: value)
        }
    }

    // MARK: - First launch

    public func isFirstLaunch() async throws -> Bool {
        try await run { [core] in
            try core.isFirstLaunch()
        }
    }

    public func markOnboardingShown() async throws {
        try await run { [core] in
            try core.markOnboardingShown()
        }
    }

    // MARK: - LAN sync (ADR-0003)

    /// How long `syncNow()` browses mDNS for peers before giving up —
    /// kept short so the manual sync toast answers quickly.
    private static let syncDiscoveryTimeoutSeconds: UInt64 = 2

    public func syncNow() async throws -> SyncRoundOutcome {
        try await run { [core] in
            Self.round(try core.syncNow(timeoutSecs: Self.syncDiscoveryTimeoutSeconds))
        }
    }

    /// The background LAN sync listener (mDNS advertise + browse + accept
    /// on the canonical `_jojo-sync._tcp` service — the core owns the
    /// port, the shell only decides *when* it runs). The macOS shell
    /// starts it at launch and stops it on terminate; the iOS Companion
    /// ties it to active/background transitions.
    public func startSyncListener() async throws {
        try await run { [core] in
            try core.startSyncListener()
        }
    }

    public func stopSyncListener() async throws {
        try await run { [core] in
            try core.stopSyncListener()
        }
    }
}

// MARK: - FFI ↔ domain mapping

/// Pure translations between the UniFFI-generated records and the shared
/// Apple-side models. The FFI types are module-qualified; the unqualified
/// names are JoJoKit's own (`Models.swift`).
extension LiveJoJoCoreClient {

    /// The Target-role view of a track's role (untagged tracks read as
    /// Target, matching `SubtitleTrack.effectiveRole`).
    private static func ffiRole(_ role: SubtitleRole?) -> JoJoCoreBindings.SubtitleRole {
        role == .native ? .native : .target
    }

    private static func kitRole(_ role: JoJoCoreBindings.SubtitleRole?) -> SubtitleRole? {
        switch role {
        case .native: return .native
        case .target: return .target
        case nil: return nil
        }
    }

    private static func cue(_ raw: JoJoCoreBindings.SubtitleCue, index: Int) -> SubtitleCue {
        SubtitleCue(
            id: raw.id,
            index: index,
            startTime: raw.startTime,
            endTime: raw.endTime,
            text: raw.text,
            originalText: raw.originalText
        )
    }

    private static func token(_ raw: JoJoCoreBindings.WordToken) -> WordToken {
        WordToken(
            text: raw.word,
            isWord: !raw.isPunctuation,
            startOffset: Int(raw.startIndex),
            endOffset: Int(raw.endIndex)
        )
    }

    private static func track(_ raw: JoJoCoreBindings.SubtitleTrack) -> SubtitleTrack {
        SubtitleTrack(
            id: Int(raw.id),
            videoId: Int(raw.videoId),
            format: raw.format,
            language: raw.language,
            role: kitRole(raw.role),
            isGenerated: raw.isGenerated,
            cues: raw.cues.enumerated().map { cue($0.element, index: $0.offset) }
        )
    }

    private static func line(_ raw: JoJoCoreBindings.LineProgress) -> LineProgress {
        LineProgress(cueIndex: Int(raw.cueIndex), drillCount: Int(raw.drillCount), needsWork: raw.needsWork)
    }

    private static func loop(_ raw: JoJoCoreBindings.AbLoop) -> AbLoop {
        AbLoop(
            id: Int(raw.id),
            videoId: Int(raw.videoId),
            startTime: raw.startTime,
            endTime: raw.endTime,
            label: raw.label
        )
    }

    private static func progress(_ raw: JoJoCoreBindings.WatchProgress) -> WatchProgress {
        WatchProgress(
            videoId: Int(raw.videoId),
            positionSeconds: raw.positionSeconds,
            playbackRate: raw.playbackRate
        )
    }

    /// A full Clip summary, resolving the role booleans through the
    /// attached tracks (the core's summary counts tracks, not roles).
    private static func summary(
        _ raw: JoJoCoreBindings.ClipSummary,
        tracksOf core: JoJoCoreBindings.JoJoCore
    ) throws -> ClipSummary {
        let tracks = try core.getSubtitleTracks(videoId: raw.id)
        return ClipSummary(
            id: Int(raw.id),
            filePath: raw.filePath,
            fileName: raw.fileName,
            duration: raw.duration,
            lastPosition: raw.lastPositionSeconds,
            currentStep: StudyStep(clamping: Int(raw.currentStep)),
            passCount: Int(raw.passCount),
            passTarget: Int(raw.passTarget),
            contentHash: raw.contentHash ?? "",
            hasTargetSubtitle: tracks.contains { ($0.role ?? .target) == .target },
            hasNativeSubtitle: tracks.contains { $0.role == .native },
            needsWorkCount: Int(raw.needsWorkCount)
        )
    }

    private static func round(_ raw: JoJoCoreBindings.SyncRoundOutcome) -> SyncRoundOutcome {
        SyncRoundOutcome(
            peersFound: Int(raw.peersFound),
            clipsMerged: Int(raw.clipsMerged),
            clipsSent: Int(raw.clipsMirroredOut),
            clipsReceived: Int(raw.clipsMirroredIn),
            summary: raw.status,
            hadError: !raw.errors.isEmpty
        )
    }

    private static func response(_ raw: JoJoCoreBindings.LlmResponse) -> LlmResponse {
        LlmResponse(
            translation: raw.translation,
            usageContext: raw.usageContext.map {
                LlmUsageContext(example: $0.example, explanation: $0.explanation)
            },
            grammarNotes: raw.grammarNotes.map {
                LlmGrammarNote(point: $0.point, explanation: $0.explanation)
            },
            vocabulary: raw.vocabulary.map {
                LlmVocabularyItem(word: $0.word, definition: $0.definition, pronunciation: $0.pronunciation)
            }
        )
    }
}
