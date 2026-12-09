import Foundation
import JoJoKit

/// The Companion's dependency bundle: the core seam, the OS secret store,
/// and the three protocol-backed iOS integrations (audio session, Now
/// Playing, haptics). A `Sendable` value the app entry builds once and
/// hands down through the coordinator.
public struct CompanionContainer: Sendable {

    /// The Rust-core seam. `InMemoryJoJoCoreClient` drives previews and
    /// tests; T5 swaps in the live UniFFI client in one line.
    public let core: any JoJoCoreClient
    /// API keys live **only** in the OS Keychain (`KeychainStore` on iOS).
    public let secrets: any SecretStore
    /// Background audio continuity: `.playback` / `.spokenAudio`, route
    /// changes, and interruptions.
    public let audioSession: any AudioSessionControlling
    /// Lock-screen / headset metadata + commands.
    public let nowPlaying: any NowPlayingPublishing & RemoteCommandRegistering
    /// Pocket haptics — a light pulse per line, a double pulse for
    /// Needs-work.
    public let haptics: any CompanionHapticsProviding

    public init(
        core: any JoJoCoreClient,
        secrets: any SecretStore,
        audioSession: any AudioSessionControlling,
        nowPlaying: any NowPlayingPublishing & RemoteCommandRegistering,
        haptics: any CompanionHapticsProviding
    ) {
        self.core = core
        self.secrets = secrets
        self.audioSession = audioSession
        self.nowPlaying = nowPlaying
        self.haptics = haptics
    }

    /// The production bundle for the iOS device: real Keychain, real
    /// `AVAudioSession`, real `MPNowPlayingInfoCenter`, real Taptic
    /// Engine. Pass the live core when it exists:
    ///
    ///     CompanionContainer.makeLive(coreClient: LiveJoJoCoreClient(...))
    ///
    /// Until then the in-memory core keeps the whole shell testable.
    public static func makeLive(coreClient: (any JoJoCoreClient)? = nil) -> CompanionContainer {
        let core = coreClient ?? InMemoryJoJoCoreClient()
        #if os(iOS)
        return CompanionContainer(
            core: core,
            secrets: KeychainStore(),
            audioSession: IOSAudioSessionManager(),
            nowPlaying: IOSNowPlayingController(),
            haptics: IOSHapticsEngine()
        )
        #else
        // macOS host: previews and unit tests run against recording
        // stand-ins and an in-memory secret store — never the real
        // Keychain.
        return CompanionContainer(
            core: core,
            secrets: InMemorySecretStore(),
            audioSession: StubAudioSessionController(),
            nowPlaying: RecordingNowPlayingController(),
            haptics: RecordingHapticsEngine()
        )
        #endif
    }
}
