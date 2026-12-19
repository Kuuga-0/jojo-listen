import Foundation
import JoJoKit

/// The Companion's dependency bundle: the core seam, the OS secret store,
/// and the protocol-backed iOS integrations (audio session, Now Playing,
/// haptics, the BLE JoJo Remote transport). A `Sendable` value the app
/// entry builds once and hands down through the coordinator.
public struct CompanionContainer: Sendable {

    /// The Rust-core seam. `InMemoryJoJoCoreClient` drives previews and
    /// tests; the app entry builds the container with the live UniFFI
    /// client (`openLive()` — `LiveJoJoCoreClient.openDefault()`).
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
    /// The BLE JoJo Remote transport. `CoreBluetoothRemoteTransport` on
    /// iOS; `RecordingBleRemoteTransport` on the macOS host so the whole
    /// coordinator stays testable.
    public let remoteTransport: any BleRemoteTransport

    public init(
        core: any JoJoCoreClient,
        secrets: any SecretStore,
        audioSession: any AudioSessionControlling,
        nowPlaying: any NowPlayingPublishing & RemoteCommandRegistering,
        haptics: any CompanionHapticsProviding,
        remoteTransport: any BleRemoteTransport = RecordingBleRemoteTransport()
    ) {
        self.core = core
        self.secrets = secrets
        self.audioSession = audioSession
        self.nowPlaying = nowPlaying
        self.haptics = haptics
        self.remoteTransport = remoteTransport
    }

    /// The production bundle: the **live Rust core** over the sandbox's
    /// Application Support directory (`LiveJoJoCoreClient.openDefault()`),
    /// plus the real iOS integrations. Throws when the core cannot open
    /// its database — the app entry treats that as unrecoverable.
    ///
    /// On the macOS host (these unit tests) the engines become the
    /// recording stand-ins, so calling this never touches Keychain,
    /// audio, or haptics outside the app.
    public static func openLive() throws -> CompanionContainer {
        try makeLive(coreClient: LiveJoJoCoreClient.openDefault())
    }

    /// The injectable live seam (previews drive a fixture client through
    /// here). With no client, the in-memory core keeps the whole shell
    /// testable on the macOS host.
    public static func makeLive(coreClient: (any JoJoCoreClient)? = nil) -> CompanionContainer {
        let core = coreClient ?? InMemoryJoJoCoreClient()
        #if os(iOS)
        return CompanionContainer(
            core: core,
            secrets: KeychainStore(),
            audioSession: IOSAudioSessionManager(),
            nowPlaying: IOSNowPlayingController(),
            haptics: IOSHapticsEngine(),
            remoteTransport: CoreBluetoothRemoteTransport()
        )
        #else
        // macOS host: previews and unit tests run against recording
        // stand-ins and an in-memory secret store — never the real
        // Keychain or radio.
        return CompanionContainer(
            core: core,
            secrets: InMemorySecretStore(),
            audioSession: StubAudioSessionController(),
            nowPlaying: RecordingNowPlayingController(),
            haptics: RecordingHapticsEngine(),
            remoteTransport: RecordingBleRemoteTransport()
        )
        #endif
    }
}
