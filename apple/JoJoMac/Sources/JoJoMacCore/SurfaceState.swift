import Foundation

// MARK: - MacSurface

/// One of the three runtime shapes the single JoJo window takes — the
/// same tool changing posture, never three apps (`CONTEXT.md` "Surface").
///
/// Geometry follows the macOS-shell contract (task T3a): the single
/// `NightGlassPanel` reshapes between these sizes at runtime; no second
/// window is ever created.
public enum MacSurface: String, CaseIterable, Codable, Hashable, Sendable {
    /// The library / settings control surface, anchored under the tray.
    case popover
    /// The compact floating player.
    case mini
    /// The sub-only always-on-top overlay (optionally click-through).
    case subtitleBar

    /// The surface's resting size, in logical points.
    public var size: CGSize {
        switch self {
        case .popover: return CGSize(width: 360, height: 520)
        case .mini: return CGSize(width: 400, height: 280)
        case .subtitleBar: return CGSize(width: 680, height: 110)
        }
    }

    /// Corner radius per `DESIGN.md`: popover 16 (`rounded.lg`),
    /// subtitle-bar 12 (`rounded.md`); the mini player shares the popover's
    /// 16 so it reads as the same pane.
    public var cornerRadius: CGFloat {
        switch self {
        case .popover, .mini: return 16
        case .subtitleBar: return 12
        }
    }

    /// True click-through is only ever meaningful on the Subtitle-bar
    /// surface — the popover and mini are interactive by contract.
    public var allowsClickThrough: Bool {
        self == .subtitleBar
    }

    /// Menu / label copy ("Popover", "Mini", "Subtitle bar").
    public var title: String {
        switch self {
        case .popover: return "Popover"
        case .mini: return "Mini"
        case .subtitleBar: return "Subtitle bar"
        }
    }
}

// MARK: - SurfaceState

/// The pure surface state machine: which surface the single window is on,
/// whether it is visible, the effective click-through flag, and the
/// per-surface remembered frames. No AppKit — `WindowSurfaceController`
/// applies this state to the real `NightGlassPanel`, and the unit tests
/// drive it directly.
public struct SurfaceState: Equatable, Sendable {

    public private(set) var surface: MacSurface
    public private(set) var isVisible: Bool
    /// The effective click-through flag (only true on `.subtitleBar` while
    /// visible — a hidden window is never "click-through", it is simply
    /// not there).
    public private(set) var isClickThrough: Bool
    /// The user's click-through preference. Persists across surface hops
    /// so returning to the Subtitle bar restores the passthrough posture.
    public private(set) var clickThroughPreferred: Bool
    /// Last-known frame per surface — the persisted window positions.
    public private(set) var savedFrames: [MacSurface: CGRect]

    public init(
        surface: MacSurface = .popover,
        isVisible: Bool = false,
        clickThroughPreferred: Bool = false,
        savedFrames: [MacSurface: CGRect] = [:]
    ) {
        self.surface = surface
        self.isVisible = isVisible
        self.clickThroughPreferred = clickThroughPreferred
        self.savedFrames = savedFrames
        // A fresh state is hidden → never effectively click-through.
        self.isClickThrough = false
    }

    // MARK: Transitions

    /// Enters a surface, showing the window. Click-through re-materializes
    /// only when the new surface allows it.
    public mutating func enter(_ newSurface: MacSurface) {
        surface = newSurface
        isVisible = true
        isClickThrough = newSurface.allowsClickThrough && clickThroughPreferred
    }

    /// Re-shows on the current surface (e.g. restoring from stealth).
    public mutating func show() {
        isVisible = true
        isClickThrough = surface.allowsClickThrough && clickThroughPreferred
    }

    /// Hides the window without changing the surface — the posture the
    /// tray / shortcuts can always bring back.
    public mutating func hide() {
        isVisible = false
        isClickThrough = false
    }

    /// Sets the click-through preference; effective only while the current
    /// surface is the Subtitle bar. Returns the new effective value.
    @discardableResult
    public mutating func setClickThroughPreferred(_ on: Bool) -> Bool {
        clickThroughPreferred = on
        isClickThrough = surface.allowsClickThrough && on && isVisible
        return isClickThrough
    }

    /// Tray / shortcut toggler: flips the preference, only effective on the
    /// Subtitle bar. Returns the new effective value.
    @discardableResult
    public mutating func toggleClickThrough() -> Bool {
        setClickThroughPreferred(!clickThroughPreferred)
    }

    /// Exact-snapshot restore (Panic / ghost): lands on the recorded
    /// surface with the recorded effective click-through.
    public mutating func restoreVisible(surface restored: MacSurface, clickThrough: Bool) {
        surface = restored
        isVisible = true
        if restored.allowsClickThrough {
            clickThroughPreferred = clickThrough
        } else {
            clickThroughPreferred = false
        }
        isClickThrough = restored.allowsClickThrough && clickThroughPreferred
    }

    /// Remembers a user-positioned frame for a surface.
    public mutating func remember(frame: CGRect, for surface: MacSurface) {
        savedFrames[surface] = frame
    }

    public func savedFrame(for surface: MacSurface) -> CGRect? {
        savedFrames[surface]
    }
}

// MARK: - SurfaceFrameStore

/// Where per-surface window positions persist — **per-shell native
/// state** (AGENTS.md): window geometry is shell chrome, not domain
/// state, so it never flows into the SQLite core. Touched only from the
/// MainActor window controller.
public protocol SurfaceFrameStore: AnyObject {
    func savedFrame(for surface: MacSurface) -> CGRect?
    func save(frame: CGRect, for surface: MacSurface)
}

/// The in-memory store — previews and unit tests.
public final class InMemorySurfaceFrameStore: SurfaceFrameStore {
    private let lock = NSLock()
    private var frames: [MacSurface: CGRect] = [:]

    public init() {}

    public func savedFrame(for surface: MacSurface) -> CGRect? {
        lock.lock()
        defer { lock.unlock() }
        return frames[surface]
    }

    public func save(frame: CGRect, for surface: MacSurface) {
        lock.lock()
        defer { lock.unlock() }
        frames[surface] = frame
    }
}

/// The production store: a UserDefaults row under the shell's own domain
/// (`com.jojo.listen.mac`) — the macOS-native home for window placement.
/// (UserDefaults is thread-safe; the shell reads it from the MainActor.)
public final class UserDefaultsSurfaceFrameStore: SurfaceFrameStore {
    private let defaults: UserDefaults
    private let storageKey: String

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = UserDefaultsSurfaceFrameStore.defaultStorageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public static let defaultStorageKey = "com.jojo.listen.mac.surfaceFrames"
    public static let defaultsDomain = "com.jojo.listen.mac"

    public func savedFrame(for surface: MacSurface) -> CGRect? {
        guard let raw = frameTable()[surface.rawValue] else { return nil }
        return Self.decode(raw)
    }

    public func save(frame: CGRect, for surface: MacSurface) {
        var table = frameTable()
        table[surface.rawValue] = Self.encode(frame)
        defaults.set(table, forKey: storageKey)
    }

    private func frameTable() -> [String: String] {
        (defaults.dictionary(forKey: storageKey) as? [String: String]) ?? [:]
    }

    // "x,y,w,h" — Foundation-only rect encoding.
    static func encode(_ frame: CGRect) -> String {
        "\(frame.origin.x),\(frame.origin.y),\(frame.size.width),\(frame.size.height)"
    }

    static func decode(_ raw: String) -> CGRect? {
        let parts = raw.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else { return nil }
        return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }
}
