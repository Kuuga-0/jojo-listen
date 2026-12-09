import AppKit
import SwiftUI
import JoJoKit

/// The AppKit bootstrap for JoJoMac: builds the composition graph
/// (container → single panel → controllers → tray → shortcuts), installs
/// the SwiftUI root into the one `NightGlassPanel`, and registers the
/// global shortcuts. The executable target's `main.swift` hands
/// `NSApplication` over here.
@MainActor
public final class JoJoAppDelegate: NSObject, NSApplicationDelegate {

    public private(set) var shell: MacShellModel?
    public private(set) var windowController: WindowSurfaceController?
    public private(set) var stealth: StealthController?
    public private(set) var shortcuts: GlobalShortcutManager?
    public private(set) var statusBar: StatusBarController?
    private var panel: NightGlassPanel?
    private var container: MacAppContainer?

    /// The composition root. Overridable by tests / previews.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        bootstrap()
    }

    /// Builds the entire shell over the **live Rust core** (UniFFI over
    /// `core/jojo-core`, SQLite in Application Support) and starts the LAN
    /// sync listener for the whole session (ADR-0003).
    private func bootstrap() {
        // 1. The core seam. A failure to open the on-disk database is
        //    unrecoverable for a study tool — surface it and quit rather
        //    than silently studying against nothing.
        let container: MacAppContainer
        do {
            container = try MacAppContainer.makeDefault()
        } catch {
            presentFatalError("JoJo Listen could not open its study database", underlying: error)
            return
        }
        self.container = container

        // 2. The single reshaping window.
        let panel = NightGlassPanel(contentRect: NSRect(
            origin: .zero,
            size: MacSurface.popover.size
        ))
        self.panel = panel

        // 3. Window controller + per-surface frame persistence.
        let windowController = WindowSurfaceController(
            panel: panel,
            frameStore: UserDefaultsSurfaceFrameStore()
        )
        self.windowController = windowController

        // 4. Stealth: the single window + the shared playback engine.
        let playerAdapter = PlayerCovertAdapter(
            playback: container.player.playback,
            stepProvider: { [weak container] in container?.player.step ?? .blindWatch }
        )
        let stealth = StealthController(window: windowController, playback: playerAdapter)
        self.stealth = stealth

        // 5. Native file import.
        let importer = ClipImporter(
            core: container.core,
            panelFactory: ClipImporter.defaultMediaPanelFactory()
        )

        // 6. The observable shell model every surface reads.
        let shell = MacShellModel(
            container: container,
            windowController: windowController,
            stealth: stealth,
            importer: importer
        )
        self.shell = shell

        // 7. SwiftUI root, above the NSVisualEffectView backdrop.
        panel.installContent(NSHostingView(rootView: MacRootView(model: shell)))

        // 8. Global shortcuts (Carbon RegisterEventHotKey behind the seam).
        let shortcuts = GlobalShortcutManager(
            backend: CarbonHotkeyBackend(),
            handler: { [weak shell] action in
                shell?.handleShortcut(action)
            }
        )
        self.shortcuts = shortcuts
        shortcuts.registerAll()

        // 9. The menubar accessory: tray icon, menu, popover anchoring.
        let statusBar = StatusBarController(model: shell, windowController: windowController)
        self.statusBar = statusBar

        // 10. First load: library, settings, first-launch popover.
        Task { await shell.bootstrap() }

        // 11. The LAN sync listener runs for the whole desktop session
        //     (the desktop is the sync anchor; Companions dial in and out).
        Task { try? await container.core.startSyncListener() }
    }

    /// The shortcut master-switch path for a future settings toggle —
    /// kept so `set_global_shortcuts_enabled` parity is one call away.
    public func setGlobalShortcutsEnabled(_ enabled: Bool) {
        shortcuts?.setEnabled(enabled)
    }

    public func applicationWillTerminate(_ notification: Notification) {
        // Stop the LAN sync listener cleanly: mDNS down, threads joined —
        // never leave a ghost `_jojo-sync._tcp` service on the network.
        if let core = container?.core {
            // A detached task (not a main-actor Task — the main thread is
            // about to block on the semaphore below) so the listener truly
            // stops before the process exits: mDNS down, threads joined.
            let stopped = DispatchSemaphore(value: 0)
            Task.detached {
                try? await core.stopSyncListener()
                stopped.signal()
            }
            _ = stopped.wait(timeout: .now() + 2)
        }
        shortcuts?.unregisterAll()
    }

    /// A modal critical alert for unrecoverable launch failures — honest
    /// and loud, because silently studying against a missing database
    /// would be worse.
    private func presentFatalError(_ message: String, underlying error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = message
        alert.informativeText = "\(error)\n\nYour study data was not touched."
        alert.addButton(withTitle: "Quit")
        _ = alert.runModal()
        NSApp.terminate(nil)
    }
}
