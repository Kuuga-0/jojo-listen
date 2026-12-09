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

    /// The composition root. Overridable by tests / previews.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        bootstrap()
    }

    /// Builds the entire shell. `MacAppContainer.makeLive(coreClient:)`
    /// is the one-line T5 snap-in point for the live UniFFI core.
    private func bootstrap() {
        // 1. The core seam (in-memory client + real Keychain until T5).
        let container = MacAppContainer.makeDefault()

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
    }

    /// The shortcut master-switch path for a future settings toggle —
    /// kept so `set_global_shortcuts_enabled` parity is one call away.
    public func setGlobalShortcutsEnabled(_ enabled: Bool) {
        shortcuts?.setEnabled(enabled)
    }

    public func applicationWillTerminate(_ notification: Notification) {
        shortcuts?.unregisterAll()
    }
}
