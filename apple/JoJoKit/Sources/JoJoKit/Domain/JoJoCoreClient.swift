import Foundation

/// The seam between the Apple shells and the JoJo core.
///
/// `InMemoryJoJoCoreClient` is the complete working implementation used by
/// previews and tests; `LiveJoJoCoreClient` wraps the UniFFI-generated
/// Swift bindings over the real Rust core (`core/jojo-uniffi`). The method
/// set mirrors the core's command surface (`core/jojo-uniffi/src/lib.rs`).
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

    // LLM (analysis + the generated Native view). The API key is passed
    // **per call** — sourced by the shell from the OS Keychain
    // (`SecretStore`) and never stored in SQLite or any config file.
    func analyzeSentence(sentence: String, context: [String], apiKey: String) async throws -> LlmResponse
    func translateCueToNative(videoId: Int, cueIndex: Int, apiKey: String) async throws -> String

    // Settings (API keys live ONLY in the OS Keychain — never here)
    func getSetting(key: String) async throws -> String?
    func setSetting(key: String, value: String) async throws

    // First launch
    func isFirstLaunch() async throws -> Bool
    func markOnboardingShown() async throws

    // LAN sync (ADR-0003: device-to-device over WiFi)
    func syncNow() async throws -> SyncRoundOutcome

    /// The background LAN sync listener (mDNS advertise + browse + accept).
    /// The macOS shell runs it for the whole session; the iOS Companion
    /// runs it while active. In-memory clients treat it as a no-op — an
    /// in-memory database has nothing to sync.
    func startSyncListener() async throws
    /// Stops the background listener (clean: mDNS down, threads joined).
    func stopSyncListener() async throws
}
