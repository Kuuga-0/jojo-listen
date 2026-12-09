import Foundation
import JoJoKit

/// The dependency-injection seam between the macOS shell and the shared
/// core (`ADR-0004` ownership boundary).
///
/// Everything downstream (views, controllers, tests) depends on
/// `any JoJoCoreClient` + `any SecretStore` through this container —
/// never on a concrete client. The default container runs on the **real
/// Rust core** through UniFFI (`LiveJoJoCoreClient`, SQLite at
/// `~/Library/Application Support/JoJoListen/`); tests and previews use
/// `makeInMemory()`.
///
/// API keys live **only** in the OS Keychain (`KeychainStore`) — they are
/// passed into core LLM calls per request and never persisted by the
/// shell.
@MainActor
public final class MacAppContainer {

    public let core: any JoJoCoreClient
    public let secrets: any SecretStore

    /// The Popover library surface (the quiet hairline ledger).
    public let library: LibraryViewModel
    /// The 100LS cockpit for the loaded Clip.
    public let player: PlayerViewModel
    /// The LLM endpoint / Keychain / sync surface.
    public let settings: SettingsViewModel

    public init(core: any JoJoCoreClient, secrets: any SecretStore) {
        self.core = core
        self.secrets = secrets
        self.library = LibraryViewModel(core: core)
        self.player = PlayerViewModel(core: core, secrets: secrets)
        self.settings = SettingsViewModel(core: core, secrets: secrets)
    }

    /// The production container: the live Rust core over the on-disk
    /// SQLite database (`~/Library/Application Support/JoJoListen/`) plus
    /// the real Keychain store (no key ever leaves it). Throws when the
    /// core cannot open its database — the app delegate surfaces that.
    public static func makeDefault() throws -> MacAppContainer {
        MacAppContainer(core: try LiveJoJoCoreClient.openDefault(), secrets: KeychainStore())
    }

    /// The injectable live seam (tests drive a client over a fixture
    /// database through here).
    public static func makeLive(
        coreClient: any JoJoCoreClient,
        secrets: any SecretStore = KeychainStore()
    ) -> MacAppContainer {
        MacAppContainer(core: coreClient, secrets: secrets)
    }

    /// A fully in-memory container (previews and unit tests — never a
    /// Keychain touch).
    public static func makeInMemory(
        core: InMemoryJoJoCoreClient = InMemoryJoJoCoreClient(),
        secrets: InMemorySecretStore = InMemorySecretStore()
    ) -> MacAppContainer {
        MacAppContainer(core: core, secrets: secrets)
    }
}
