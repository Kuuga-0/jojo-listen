import Foundation
import JoJoKit

/// The two-screen Companion flow: `library` ⇄ `player`, plus the shared
/// quiet toast channel, the Settings sheet, the Audio / Video stage
/// choice, and LAN sync (ADR-0003). Views stay thin; everything testable
/// lives here.
@MainActor
@Observable
public final class CompanionCoordinator {

    // MARK: - Screens

    public enum Screen: Hashable, Sendable {
        case library
        case player(clipID: Int)
    }

    /// The player stage posture: the clean audio-only pocket surface vs
    /// offline video playback (the Mirror keeps Clips fully usable
    /// offline — `CONTEXT.md` "Mirror").
    public enum PlayerSurface: String, Equatable, Sendable, CaseIterable {
        case audio
        case video
    }

    // MARK: - State

    public let container: CompanionContainer

    public private(set) var path: [Screen] = []
    public private(set) var toasts: [ToastMessage] = []
    public private(set) var isSyncing = false
    public private(set) var isSettingsPresented = false
    /// The commute default — audio-first, video on demand
    /// (`CONTEXT.md` "Companion").
    public private(set) var playerSurface: PlayerSurface = .audio
    public private(set) var playerSession: CompanionPlayerSession?

    // Lazily-built @MainActor view models (their inits are MainActor-only,
    // so they can't be built from this type's nonisolated init).
    private var _library: LibraryViewModel?
    private var _settings: SettingsViewModel?
    private var _remote: RemoteController?

    nonisolated public init(container: CompanionContainer) {
        self.container = container
    }

    // MARK: - View models

    /// The library ledger model.
    public var library: LibraryViewModel {
        if let cached = _library { return cached }
        let model = LibraryViewModel(core: container.core)
        _library = model
        return model
    }

    /// The Settings sheet model.
    public var settings: SettingsViewModel {
        if let cached = _settings { return cached }
        let model = SettingsViewModel(core: container.core, secrets: container.secrets)
        _settings = model
        return model
    }

    /// The BLE JoJo Remote coordinator, built lazily over the container's
    /// injectable transport (the recording stand-in on the macOS host,
    /// `CoreBluetoothRemoteTransport` on iOS).
    public var remote: RemoteController {
        if let cached = _remote { return cached }
        let controller = RemoteController(
            container: container,
            transport: container.remoteTransport
        )
        _remote = controller
        return controller
    }

    // MARK: - Navigation (library → player → back)

    /// Loads the library ledger (first appearance + post-sync refresh).
    public func reloadLibrary() async {
        await library.loadClips()
    }

    /// One-time scene bootstrap for the JoJo Remote: loads the persisted
    /// auto-connect preference and starts scanning when the user enabled
    /// it (the root view's `.task` calls this once).
    public func bootstrapRemote() async {
        await remote.bootstrap()
    }

    /// Opens a Clip: pushes the player screen, builds its session, wires
    /// the pocket integrations, and applies the current stage posture.
    public func openClip(_ clip: ClipSummary) async {
        let session = CompanionPlayerSession(container: container)
        playerSession = session
        path = [.player(clipID: clip.id)]
        await session.start(clip: clip)
        session.applySurface(playerSurface)
        // The JoJo Remote now mirrors this cockpit (STATE snapshots +
        // pocket feedback) until the player is dismissed.
        remote.attach(session: session)
    }

    /// The player's back button: pop to the library and tear down.
    public func dismissPlayer() {
        path = []
        syncPlayerSession(with: path)
    }

    /// The `NavigationStack` path binding target — funnels the system's
    /// own mutations (back-pop / swipe) through the coordinator.
    public func setPath(_ newPath: [Screen]) {
        path = newPath
    }

    /// The Settings sheet binding target.
    public func setSettingsPresented(_ presented: Bool) {
        isSettingsPresented = presented
    }

    /// Called by the root view on every path change (the system back /
    /// swipe pop bypasses `dismissPlayer`): tears the session down once
    /// the path no longer holds the player screen.
    public func syncPlayerSession(with newPath: [Screen]) {
        let onPlayerScreen: Bool
        switch newPath.last {
        case .player: onPlayerScreen = true
        default: onPlayerScreen = false
        }
        if !onPlayerScreen, playerSession != nil {
            playerSession?.stop()
            playerSession = nil
            remote.detach()
        }
    }

    // MARK: - Stage posture

    /// Toggles the player stage between the audio-only pocket surface and
    /// offline video playback.
    public func setPlayerSurface(_ surface: PlayerSurface) {
        playerSurface = surface
        playerSession?.applySurface(surface)
    }

    // MARK: - LAN sync (ADR-0003)

    /// Runs one sync round with the desktop over the same WiFi and reports
    /// it as a quiet toast, then refreshes the ledger (a Mirror round may
    /// have brought new Clips in).
    public func syncNow() async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let outcome = try await container.core.syncNow()
            appendToast(
                kind: outcome.hadError ? .error : (outcome.peersFound > 0 ? .success : .info),
                message: Self.syncMessage(outcome)
            )
            await library.loadClips()
        } catch {
            appendToast(kind: .error, message: "Sync failed.")
        }
    }

    /// The quiet peers / merged / mirrored summary for the sync toast.
    public static func syncMessage(_ outcome: SyncRoundOutcome) -> String {
        guard outcome.peersFound > 0 else { return outcome.summary }
        var parts = ["\(outcome.peersFound) peer\(outcome.peersFound == 1 ? "" : "s")"]
        if outcome.clipsMerged > 0 { parts.append("\(outcome.clipsMerged) merged") }
        if outcome.clipsReceived > 0 { parts.append("\(outcome.clipsReceived) mirrored in") }
        if outcome.clipsSent > 0 { parts.append("\(outcome.clipsSent) mirrored out") }
        if outcome.hadError { parts.append("with errors") }
        return "Synced · " + parts.joined(separator: " · ")
    }

    // MARK: - Toasts

    public func appendToast(kind: ToastMessage.Kind, message: String) {
        toasts.append(ToastMessage(kind: kind, message: message))
    }

    public func dismissToast(id: UUID) {
        toasts.removeAll { $0.id == id }
    }
}
