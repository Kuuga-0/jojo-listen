import Carbon.HIToolbox
import Foundation

// MARK: - MacShortcutAction

/// One global keyboard action. The table mirrors the legacy Tauri
/// shortcut layer (18 actions, macOS prefix `Control+Command+`; removed
/// with the Tauri app in T5) plus the two Step-4 study actions the
/// native shell adds (`⌃⌘D` drill, `⌃⌘M` needs-work).
public enum MacShortcutAction: String, CaseIterable, Sendable {

    // Playback
    case playPause = "play_pause"
    case seekBackward = "seek_backward"
    case seekForward = "seek_forward"
    case prevSubtitle = "prev_subtitle"
    case nextSubtitle = "next_subtitle"

    // A–B loop
    case setAPoint = "set_a_point"
    case setBPoint = "set_b_point"
    case toggleAbLoop = "toggle_ab_loop"
    case clearAbLoop = "clear_ab_loop"

    // Speed
    case decreaseSpeed = "decrease_speed"
    case increaseSpeed = "increase_speed"

    // Mode + overlay
    case cycleMode = "cycle_mode"
    case toggleClickThrough = "toggle_click_through"

    // Step-4 study (native-shell additions)
    case toggleDrillMode = "toggle_drill_mode"
    case markNeedsWork = "mark_needs_work"

    // Covert / stealth
    case panicHide = "panic_hide"
    case toggleAudioOnly = "toggle_audio_only"

    // App-level
    case openSettings = "open_settings"
    case escape = "escape"
    case togglePopover = "toggle_popover"

    /// The stable registration id (1-based position in `allCases`).
    public var hotkeyID: UInt32 {
        let ordered = Self.allCases
        return UInt32(ordered.firstIndex(of: self)! - ordered.startIndex + 1)
    }

    /// The Carbon virtual key code (`kVK_ANSI_*`) for the binding.
    public var keyCode: UInt32 {
        switch self {
        case .playPause: return UInt32(kVK_ANSI_P)
        case .seekBackward: return UInt32(kVK_ANSI_LeftBracket)
        case .seekForward: return UInt32(kVK_ANSI_RightBracket)
        case .prevSubtitle: return UInt32(kVK_ANSI_Semicolon)
        case .nextSubtitle: return UInt32(kVK_ANSI_Quote)
        case .setAPoint: return UInt32(kVK_ANSI_A)
        case .setBPoint: return UInt32(kVK_ANSI_B)
        case .toggleAbLoop: return UInt32(kVK_ANSI_L)
        case .clearAbLoop: return UInt32(kVK_ANSI_K)
        case .decreaseSpeed: return UInt32(kVK_ANSI_Minus)
        case .increaseSpeed: return UInt32(kVK_ANSI_Equal)
        case .cycleMode: return UInt32(kVK_ANSI_S)
        case .toggleClickThrough: return UInt32(kVK_ANSI_T)
        case .toggleDrillMode: return UInt32(kVK_ANSI_D)
        case .markNeedsWork: return UInt32(kVK_ANSI_M)
        case .panicHide: return UInt32(kVK_ANSI_H)
        case .toggleAudioOnly: return UInt32(kVK_ANSI_O)
        case .openSettings: return UInt32(kVK_ANSI_Comma)
        case .escape: return UInt32(kVK_Escape)
        case .togglePopover: return UInt32(kVK_ANSI_J)
        }
    }

    /// The macOS modifier mask: **Control+Command** (the unified prefix
    /// the legacy web shell's window-chrome guideline introduced).
    public var modifiers: UInt32 {
        UInt32(controlKey | cmdKey)
    }

    /// Human-facing accelerator ("⌃⌘P") for the settings list.
    public var displayAccelerator: String {
        "⌃⌘" + keyGlyph
    }

    private var keyGlyph: String {
        switch self {
        case .playPause: return "P"
        case .seekBackward: return "["
        case .seekForward: return "]"
        case .prevSubtitle: return ";"
        case .nextSubtitle: return "'"
        case .setAPoint: return "A"
        case .setBPoint: return "B"
        case .toggleAbLoop: return "L"
        case .clearAbLoop: return "K"
        case .decreaseSpeed: return "-"
        case .increaseSpeed: return "="
        case .cycleMode: return "S"
        case .toggleClickThrough: return "T"
        case .toggleDrillMode: return "D"
        case .markNeedsWork: return "M"
        case .panicHide: return "H"
        case .toggleAudioOnly: return "O"
        case .openSettings: return ","
        case .escape: return "Esc"
        case .togglePopover: return "J"
        }
    }

    /// The user-visible description for the settings keybinding list.
    public var title: String {
        switch self {
        case .playPause: return "Play / Pause"
        case .seekBackward: return "Seek backward 10 s"
        case .seekForward: return "Seek forward 10 s"
        case .prevSubtitle: return "Previous subtitle line"
        case .nextSubtitle: return "Next subtitle line"
        case .setAPoint: return "Set A point"
        case .setBPoint: return "Set B point"
        case .toggleAbLoop: return "Toggle A–B loop"
        case .clearAbLoop: return "Clear A–B loop"
        case .decreaseSpeed: return "Slower"
        case .increaseSpeed: return "Faster"
        case .cycleMode: return "Cycle subtitle mode"
        case .toggleClickThrough: return "Toggle click-through"
        case .toggleDrillMode: return "Toggle drill mode"
        case .markNeedsWork: return "Mark needs-work"
        case .panicHide: return "Panic (boss key)"
        case .toggleAudioOnly: return "Toggle audio-only"
        case .openSettings: return "Open settings"
        case .escape: return "Close analysis"
        case .togglePopover: return "Show / hide popover"
        }
    }
}

// MARK: - HotkeyBackend

/// The OS-registration seam behind the shortcut registry. The production
/// implementation is Carbon `RegisterEventHotKey`
/// (`CarbonHotkeyBackend`); the unit tests drive a fake.
@MainActor
public protocol HotkeyBackend: AnyObject {
    /// Set by the manager; the backend calls it on key-down with the
    /// registered hotkey id.
    var onHotkeyEvent: (@MainActor (UInt32) -> Void)? { get set }
    /// Registers `keyCode` + `modifiers` under `id`. False when the OS
    /// refuses the binding (e.g. a conflict with another app).
    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32) -> Bool
    @discardableResult
    func unregister(id: UInt32) -> Bool
    func unregisterAll()
}

// MARK: - GlobalShortcutManager

/// Registers every `MacShortcutAction` with the backend and dispatches
/// key-down events to a single handler — the macOS twin of the legacy
/// Rust `shortcuts.rs` layer.
///
/// Firing only on key-down, auto-clearing before re-registration, and
/// ignoring unknown ids: the exact semantics the legacy layer pinned.
@MainActor
public final class GlobalShortcutManager {

    public let backend: any HotkeyBackend
    public private(set) var registered: [MacShortcutAction] = []
    /// The master switch (default on). Toggling re-registers /
    /// unregisters live, no restart.
    public var isEnabled = true

    private let handler: @MainActor (MacShortcutAction) -> Void

    public init(
        backend: any HotkeyBackend,
        handler: @escaping @MainActor (MacShortcutAction) -> Void
    ) {
        self.backend = backend
        self.handler = handler
        backend.onHotkeyEvent = { [weak self] id in
            self?.dispatch(id: id)
        }
    }

    /// Registers every action. Auto-clears any previous set first
    /// (mirrors the legacy `register_all` contract: callers must not
    /// double-register). Returns the actions that registered cleanly.
    @discardableResult
    public func registerAll() -> [MacShortcutAction] {
        guard isEnabled else { return [] }
        if !registered.isEmpty {
            unregisterAll()
        }
        var succeeded: [MacShortcutAction] = []
        for action in MacShortcutAction.allCases {
            if backend.register(id: action.hotkeyID, keyCode: action.keyCode, modifiers: action.modifiers) {
                succeeded.append(action)
            }
        }
        registered = succeeded
        return succeeded
    }

    /// Unregisters every shortcut owned by the shell.
    public func unregisterAll() {
        backend.unregisterAll()
        registered = []
    }

    /// Master switch: re-registers / unregisters live.
    public func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if enabled {
            registerAll()
        } else {
            unregisterAll()
        }
    }

    /// Routes a hotkey id to its action. Only registered bindings
    /// dispatch (a registration the OS refused, or an id from someone
    /// else's hotkey, is ignored — never a crash).
    public func dispatch(id: UInt32) {
        guard let action = registered.first(where: { $0.hotkeyID == id }) else { return }
        handler(action)
    }
}
