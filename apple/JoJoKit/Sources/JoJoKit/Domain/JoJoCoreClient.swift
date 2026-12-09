import Foundation

/// The seam between the Apple shells and the JoJo core.
///
/// `InMemoryJoJoCoreClient` is the complete working implementation used by
/// previews and tests; a future `LiveJoJoCoreClient` will wrap the UniFFI
/// generated Swift bindings over the Rust core (T1). The method set
/// mirrors the Rust core's command surface (`src-tauri/src/db/commands.rs`).
public protocol JoJoCoreClient: Sendable {
    // Clips
    func listClips() async throws -> [ClipSummary]
    func importClip(filePath: String) async throws -> ClipSummary
    func updateClipDuration(videoId: Int, duration: Double) async throws

    // Subtitles (ADR-0002: hybrid Native — real file or LLM-generated)
    func attachSubtitle(
        videoId: Int,
        format: String,
        language: String?,
        role: SubtitleRole?,
        content: String
    ) async throws -> SubtitleTrack
    func getSubtitles(videoId: Int) async throws -> [SubtitleTrack]
    func segmentText(_ text: String) async throws -> [WordToken]

    // 100LS learning state (ADR-0001)
    func getLineProgress(videoId: Int) async throws -> [LineProgress]
    func setClipStep(videoId: Int, step: StudyStep) async throws
    func incrementPass(videoId: Int) async throws -> Int
    func setPassCount(videoId: Int, count: Int) async throws
    func setPassTarget(videoId: Int, target: Int) async throws
    func incrementDrill(videoId: Int, cueIndex: Int) async throws -> Int
    func setNeedsWork(videoId: Int, cueIndex: Int, needsWork: Bool) async throws

    // A–B loops
    func getAbLoops(videoId: Int) async throws -> [AbLoop]
    func saveAbLoop(videoId: Int, startTime: Double, endTime: Double, label: String?) async throws -> AbLoop
    func deleteAbLoop(id: Int) async throws

    // Playback position
    func saveProgress(videoId: Int, positionSeconds: Double, playbackRate: Double) async throws
    func getProgress(videoId: Int) async throws -> WatchProgress?

    // LLM (analysis + the generated Native view)
    func analyzeSentence(sentence: String, context: [String]) async throws -> LlmResponse
    func translateCueToNative(videoId: Int, cueIndex: Int) async throws -> String

    // Settings (API keys live ONLY in the OS Keychain — never here)
    func getSetting(key: String) async throws -> String?
    func setSetting(key: String, value: String) async throws

    // First launch
    func isFirstLaunch() async throws -> Bool
    func markOnboardingShown() async throws

    // LAN sync (ADR-0003: device-to-device over WiFi)
    func syncNow() async throws -> SyncRoundOutcome
}
