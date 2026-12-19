import AppKit
import JoJoKit

// MARK: - TrayAction

/// Every tray-menu verb — the hands-free control surface that keeps the
/// tool operable when no window is visible (`PRODUCT.md`: "Control never
/// depends on a visible window").
public enum TrayAction: String, CaseIterable, Sendable {
    case togglePlayPause
    case surfacePopover
    case surfaceMini
    case surfaceSubtitleBar
    case toggleAudioOnly
    case toggleClickThrough
    case panic
    case importClip
    case syncNow
    case openSettings
    case quit

    /// The menu title, with the live state where it helps the learner.
    public func title(isAudioOnlyActive: Bool, isClickThroughActive: Bool) -> String {
        switch self {
        case .togglePlayPause: return "Toggle Play/Pause"
        case .surfacePopover: return "Surface: Popover"
        case .surfaceMini: return "Surface: Mini"
        case .surfaceSubtitleBar: return "Surface: Subtitle-bar"
        case .toggleAudioOnly: return isAudioOnlyActive ? "Audio-only (ghost): On" : "Audio-only (ghost)"
        case .toggleClickThrough: return isClickThroughActive ? "Click-through: On" : "Click-through"
        case .panic: return "Panic (boss-key)"
        case .importClip: return "Import Clip…"
        case .syncNow: return "Sync now"
        case .openSettings: return "Settings…"
        case .quit: return "Quit JoJo Listen"
        }
    }

    /// Menu order (matching the task's tray contract), with separators.
    public static let menuOrder: [[TrayAction]] = [
        [.togglePlayPause],
        [.surfacePopover, .surfaceMini, .surfaceSubtitleBar],
        [.toggleAudioOnly, .toggleClickThrough, .panic],
        [.importClip, .syncNow],
        [.openSettings],
        [.quit],
    ]
}

// MARK: - StatusBarController

/// The menubar accessory: owns the `NSStatusItem`, the tray icon
/// (SF Symbols, template-tinted so it integrates natively), left-click
/// popover toggling (with Panic / ghost restore), and the right-click
/// hands-free menu.
@MainActor
public final class StatusBarController: NSObject {

    private let model: MacShellModel
    private let windowController: WindowSurfaceController
    private var statusItem: NSStatusItem?

    /// A quiet poller keeping the icon honest between actions (the
    /// AVPlayer state isn't observable). Only ticks while the app runs.
    private var iconPollTimer: Timer?

    public private(set) var lastAppliedSymbol: String?

    public init(model: MacShellModel, windowController: WindowSurfaceController) {
        self.model = model
        self.windowController = windowController
        super.init()
        installStatusItem()
        // The popover anchors beneath this status item.
        windowController.statusItemFrameProvider = { [weak self] in
            self?.statusItemScreenFrame
        }
        startIconPolling()
    }

    // MARK: - Status item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.image = NSImage(
            systemSymbolName: Self.idleSymbol,
            accessibilityDescription: "JoJo Listen"
        )
        item.button?.image?.isTemplate = true
        item.button?.toolTip = "JoJo Listen"
        statusItem = item
        lastAppliedSymbol = Self.idleSymbol
    }

    /// SF Symbol for the tray: `headphones` at rest, `waveform` while
    /// playing — subtle template images that blend into the menubar.
    public static let idleSymbol = "headphones"
    public static let playingSymbol = "waveform"

    public func refreshIcon() {
        guard let item = statusItem else { return }
        let symbol = model.player.playback.state == .playing ? Self.playingSymbol : Self.idleSymbol
        guard symbol != lastAppliedSymbol else { return }
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "JoJo Listen")
        item.button?.image?.isTemplate = true
        lastAppliedSymbol = symbol
    }

    private func startIconPolling() {
        iconPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshIcon()
            }
        }
    }

    /// The status item button's frame in screen coordinates — the anchor
    /// for the popover.
    public var statusItemScreenFrame: CGRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        let frameInWindow = button.convert(button.bounds, to: nil)
        return window.convertToScreen(frameInWindow)
    }

    // MARK: - Click handling

    /// Left-click toggles the popover (or restores from Panic /
    /// Audio-only); right-click opens the hands-free menu.
    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            presentMenu()
            return
        }
        model.togglePopover()
    }

    private func presentMenu() {
        guard let item = statusItem else { return }
        item.menu = buildMenu()
        // The classic menubar trick: pop the menu from the button, then
        // detach it so left-clicks keep toggling the popover.
        item.button?.performClick(nil)
        item.menu = nil
    }

    // MARK: - Menu

    public func buildMenu() -> NSMenu {
        let menu = NSMenu()
        for (index, group) in TrayAction.menuOrder.enumerated() {
            if index > 0 {
                menu.addItem(.separator())
            }
            for action in group {
                menu.addItem(makeMenuItem(action))
            }
        }
        return menu
    }

    private func makeMenuItem(_ action: TrayAction) -> NSMenuItem {
        let state: NSControl.StateValue
        switch action {
        case .toggleAudioOnly:
            state = model.isAudioOnlyActive ? .on : .off
        case .toggleClickThrough:
            state = model.isClickThrough ? .on : .off
        case .surfacePopover:
            state = (model.surface == .popover && model.isWindowVisible) ? .on : .off
        case .surfaceMini:
            state = (model.surface == .mini && model.isWindowVisible) ? .on : .off
        case .surfaceSubtitleBar:
            state = (model.surface == .subtitleBar && model.isWindowVisible) ? .on : .off
        default:
            state = .off
        }

        let item = NSMenuItem(
            title: action.title(
                isAudioOnlyActive: model.isAudioOnlyActive,
                isClickThroughActive: model.isClickThrough
            ),
            action: #selector(menuAction(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = action
        item.state = state
        return item
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? TrayAction else { return }
        perform(action)
    }

    /// The tray verb table — every hands-free control the menu exposes.
    public func perform(_ action: TrayAction) {
        switch action {
        case .togglePlayPause:
            model.togglePlayPause()
        case .surfacePopover:
            model.showSurface(.popover)
        case .surfaceMini:
            model.showSurface(.mini)
        case .surfaceSubtitleBar:
            model.showSurface(.subtitleBar)
        case .toggleAudioOnly:
            model.toggleAudioOnly()
        case .toggleClickThrough:
            model.toggleClickThrough()
        case .panic:
            model.panic()
        case .importClip:
            Task { await model.importClip() }
        case .syncNow:
            Task { await model.syncNow() }
        case .openSettings:
            model.openSettings()
        case .quit:
            NSApp.terminate(nil)
        }
        refreshIcon()
    }
}
