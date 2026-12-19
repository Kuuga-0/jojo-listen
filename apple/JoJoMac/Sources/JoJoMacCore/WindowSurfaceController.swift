import AppKit
import JoJoKit

// MARK: - NightGlassPanel

/// **The** single JoJo window — one borderless `NSPanel` that reshapes
/// between the three Surfaces at runtime (`AGENTS.md` single-window
/// contract: never a second window, never a WebView).
///
/// Window constitution, per `DESIGN.md`'s "half-finished frameless
/// window" anti-reference — every surface reads as *designed*:
/// - `.borderless | .nonactivatingPanel`: no OS chrome, and showing the
///   popover never steals focus from the app the user is working in;
/// - transparent background + `hasShadow = true`: the night-glass pane
///   floats with a real soft shadow, corners drawn by the SwiftUI
///   `NightGlassSurface`;
/// - `.floating` + `.canJoinAllSpaces` + `.fullScreenAuxiliary`: the
///   always-on-top overlay posture across Spaces and full-screen apps;
/// - `sharingType = .none` — **content protection, always on**: screen
///   captures, recordings, and screen shares never leak the subtitles
///   (`CONTEXT.md` "Content protection"). Non-negotiable on every surface;
///   enforced again on every state application.
public final class NightGlassPanel: NSPanel {

    /// The real desktop blur behind the frosted glass — an
    /// `NSVisualEffectView` (`behindWindow` blending, `.darkAqua`,
    /// `.active`) living under the JoJoKit Night-Glass tokens so the
    /// desktop dissolves softly behind every Surface.
    public var backdrop: NSVisualEffectView { _backdrop }
    private let _backdrop: NSVisualEffectView

    public init(contentRect: NSRect) {
        let base = contentRect.size == .zero
            ? NSRect(x: 0, y: 0, width: MacSurface.popover.size.width, height: MacSurface.popover.size.height)
            : contentRect
        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: base.size))
        backdrop.autoresizingMask = [.width, .height]
        backdrop.blendingMode = .behindWindow
        backdrop.material = .hudWindow
        backdrop.appearance = NSAppearance(named: .darkAqua)
        backdrop.state = .active
        _backdrop = backdrop

        super.init(
            contentRect: base,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        // Content protection ALWAYS ON (the `sharingType = .none` invariant).
        sharingType = .none
        contentView = backdrop
    }

    /// Installs the SwiftUI content above the blur backdrop.
    public func installContent(_ hostingView: NSView) {
        hostingView.autoresizingMask = [.width, .height]
        hostingView.frame = backdrop.bounds
        backdrop.addSubview(hostingView)
    }

    /// The blur material follows the surface forwardness
    /// (`.popover` for the popover; `.hudWindow` for the overlays).
    public func applyBackdropMaterial(for surface: MacSurface) {
        backdrop.material = surface == .popover ? .popover : .hudWindow
    }

    /// The content-protection invariant, re-asserted on every mutation:
    /// this window is excluded from every capture, recording, and share.
    public func enforceContentProtection() {
        sharingType = .none
    }
}

// MARK: - WindowSurfaceController

/// Applies the `SurfaceState` machine to the real `NightGlassPanel`:
/// reshaping geometry, anchoring, click-through, visibility, per-surface
/// frame persistence — and the popover's outside-click dismissal.
///
/// Conforms to `CovertWindow` so `StealthController` can hide / restore
/// without knowing anything about AppKit.
@MainActor
public final class WindowSurfaceController: NSObject, CovertWindow, NSWindowDelegate {

    public let panel: NightGlassPanel
    public private(set) var state: SurfaceState

    private let frameStore: any SurfaceFrameStore
    private var isApplyingFrame = false

    /// The status item's screen frame (owned by `StatusBarController`) —
    /// used to anchor the popover beneath the menubar icon.
    public var statusItemFrameProvider: (() -> CGRect?)?

    /// The screen the window should stay inside. Overridable for tests;
    /// defaults to the main screen's visible frame with a headless-safe
    /// fallback rect.
    public var visibleFrameProvider: () -> CGRect

    /// When false (tests), the panel is never ordered front and no
    /// dismissal monitors are installed.
    public let allowsWindowOrdering: Bool

    /// Fired after every state change so the shell model can re-mirror
    /// (the outside-click dismissal mutates state without a model call).
    public var onStateChange: (@MainActor () -> Void)?

    /// The subtitle bar's remembered frame before an analysis-card
    /// expansion, so collapsing returns the bar exactly where it was.
    private var preAnalysisFrame: CGRect?

    public init(
        panel: NightGlassPanel,
        frameStore: any SurfaceFrameStore = InMemorySurfaceFrameStore(),
        allowsWindowOrdering: Bool = true,
        visibleFrameProvider: (() -> CGRect)? = nil
    ) {
        self.panel = panel
        self.frameStore = frameStore
        self.allowsWindowOrdering = allowsWindowOrdering
        self.state = SurfaceState()
        let fallback = CGRect(x: 0, y: 25, width: 1440, height: 875)
        self.visibleFrameProvider = visibleFrameProvider ?? {
            NSScreen.main?.visibleFrame ?? fallback
        }
        super.init()
        panel.delegate = self
        panel.enforceContentProtection()
    }

    // MARK: - Surface entry points

    /// Shows a surface on the single window — reshaping from whatever
    /// posture it was in. Landing frame: the surface's remembered position,
    /// else its default anchor (the popover anchors under the status
    /// item).
    public func show(surface: MacSurface) {
        collapseAnalysisIfNeeded()
        state.enter(surface)
        applyCurrentState(frame: targetFrame(for: surface))
    }

    /// Reshapes to another surface; shows it if the window was hidden.
    public func reshape(to surface: MacSurface) {
        show(surface: surface)
    }

    /// Hides the window without changing the surface posture.
    public func hide() {
        collapseAnalysisIfNeeded()
        state.hide()
        panel.enforceContentProtection()
        if allowsWindowOrdering {
            panel.orderOut(nil)
        }
        updateDismissalMonitors()
        onStateChange?()
    }

    /// Tray / shortcut toggle: hide when the popover is the visible
    /// surface; otherwise summon the popover under the status item.
    public func togglePopover() {
        if state.surface == .popover, state.isVisible {
            hide()
        } else {
            show(surface: .popover)
        }
    }

    /// Sets the click-through preference; effective only on the
    /// Subtitle-bar surface. Returns the new effective value.
    @discardableResult
    public func setClickThrough(_ on: Bool) -> Bool {
        state.setClickThroughPreferred(on)
        applyCurrentState(frame: panel.frame)
        return state.isClickThrough
    }

    @discardableResult
    public func toggleClickThrough() -> Bool {
        setClickThrough(!state.clickThroughPreferred)
    }

    // MARK: - Analysis-card expansion (Subtitle bar)

    /// The single window grows below the bar to host the analysis card —
    /// the one-window answer to "words are clickable to open
    /// `AnalysisCardView`" (no second window, no NSPopover shell-window).
    public func expandSubtitleBarForAnalysis() {
        guard state.surface == .subtitleBar, state.isVisible, preAnalysisFrame == nil else { return }
        preAnalysisFrame = panel.frame
        var expanded = panel.frame
        expanded.size.width = max(expanded.size.width, 360)
        expanded.size.height = 460
        // Grow downward: the bar itself stays exactly where it is.
        expanded.origin.y = panel.frame.maxY - expanded.size.height
        state.setClickThroughPreferred(false)
        applyCurrentState(frame: expanded)
    }

    /// Returns the bar to its exact pre-analysis frame and posture.
    public func collapseSubtitleBarAnalysis() {
        collapseAnalysisIfNeeded()
    }

    private func collapseAnalysisIfNeeded() {
        guard let frame = preAnalysisFrame else { return }
        preAnalysisFrame = nil
        applyCurrentState(frame: frame)
    }

    public var isAnalysisExpanded: Bool { preAnalysisFrame != nil }

    // MARK: - Frame resolution

    /// The frame a surface should land on: its remembered position
    /// (clamped to the current screen — displays change), else its
    /// default anchor.
    public func targetFrame(for surface: MacSurface) -> CGRect {
        let visibleFrame = visibleFrameProvider()
        if let remembered = frameStore.savedFrame(for: surface) {
            state.remember(frame: remembered, for: surface)
            return WindowAnchorCalculator.clamp(remembered, to: visibleFrame)
        }
        switch surface {
        case .popover:
            if let statusItemFrame = statusItemFrameProvider?() {
                return WindowAnchorCalculator.popoverFrame(
                    statusItemFrame: statusItemFrame,
                    visibleFrame: visibleFrame
                )
            }
            return WindowAnchorCalculator.popoverFallbackFrame(visibleFrame: visibleFrame)
        case .mini:
            return WindowAnchorCalculator.miniDefaultFrame(visibleFrame: visibleFrame)
        case .subtitleBar:
            return WindowAnchorCalculator.subtitleBarDefaultFrame(visibleFrame: visibleFrame)
        }
    }

    // MARK: - Application

    private func applyCurrentState(frame: CGRect) {
        isApplyingFrame = true
        defer { isApplyingFrame = false }

        let sizeChanged = panel.frame.size != frame.size
        if sizeChanged {
            panel.setFrame(frame, display: false)
        } else if panel.frame.origin != frame.origin {
            panel.setFrameOrigin(frame.origin)
        }

        // The single-window constitution, re-asserted on every mutation.
        panel.enforceContentProtection()
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = state.surface != .popover
        panel.ignoresMouseEvents = state.isClickThrough
        panel.applyBackdropMaterial(for: state.surface)

        if allowsWindowOrdering, !panel.isVisible {
            panel.orderFront(nil)
        }
        updateDismissalMonitors()
        onStateChange?()
    }

    // MARK: - Popover dismissal (outside click / resign key)

    /// The popover behaves like a native menubar popover: any click
    /// outside it (or focus landing elsewhere) dismisses it. Monitors are
    /// installed only while the popover is the visible surface.
    private var localDismissMonitor: Any?
    private var globalDismissMonitor: Any?

    private func updateDismissalMonitors() {
        let shouldWatch = allowsWindowOrdering && state.isVisible && state.surface == .popover && !state.isClickThrough
        guard shouldWatch else {
            removeDismissalMonitors()
            return
        }
        guard localDismissMonitor == nil else { return }
        localDismissMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.state.isVisible, self.state.surface == .popover else { return event }
            // Clicks inside the popover keep it open (SwiftUI content
            // lives inside the panel's frame).
            let location = NSEvent.mouseLocation
            if self.panel.frame.contains(location) { return event }
            self.hide()
            return event
        }
        globalDismissMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state.isVisible, self.state.surface == .popover else { return }
                self.hide()
            }
        }
    }

    private func removeDismissalMonitors() {
        if let localDismissMonitor {
            NSEvent.removeMonitor(localDismissMonitor)
            self.localDismissMonitor = nil
        }
        if let globalDismissMonitor {
            NSEvent.removeMonitor(globalDismissMonitor)
            self.globalDismissMonitor = nil
        }
    }

    // MARK: - NSWindowDelegate

    /// A user drag repositioned the window: remember the frame for the
    /// current surface (per-Surface position persistence).
    public func windowDidMove(_ notification: Notification) {
        guard !isApplyingFrame else { return }
        guard panel.isVisible || state.isVisible else { return }
        let frame = panel.frame
        state.remember(frame: frame, for: state.surface)
        frameStore.save(frame: frame, for: state.surface)
        onStateChange?()
    }

    public func windowDidChangeScreen(_ notification: Notification) {
        // A new display may be smaller: clamp back inside its visible frame
        // (only while the window is actually being shown).
        guard state.isVisible else { return }
        let visibleFrame = visibleFrameProvider()
        let clamped = WindowAnchorCalculator.clamp(panel.frame, to: visibleFrame)
        if clamped != panel.frame {
            applyCurrentState(frame: clamped)
        }
    }

    // MARK: - CovertWindow (the stealth seam)

    public var surfaceForSnapshot: MacSurface { state.surface }
    public var frameForSnapshot: CGRect { panel.frame }
    public var isWindowVisible: Bool { panel.isVisible }

    public var isClickThroughActive: Bool { state.isClickThrough }

    public func hideForStealth() {
        // From a stealth engage the monitors come down quietly; the state
        // keeps the surface posture for the exact restore.
        state.hide()
        panel.enforceContentProtection()
        if allowsWindowOrdering {
            panel.orderOut(nil)
        }
        removeDismissalMonitors()
    }

    public func restoreFromStealth(surface: MacSurface, frame: CGRect, clickThrough: Bool) {
        state.restoreVisible(surface: surface, clickThrough: clickThrough)
        applyCurrentState(frame: frame)
    }
}
