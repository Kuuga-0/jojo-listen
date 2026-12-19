import AppKit
import AVFoundation
import SwiftUI
import JoJoKit

// MARK: - MacRootView

/// The root of the single window: the `NSVisualEffectView` blur lives in
/// the panel's backdrop (`NightGlassPanel.backdrop`), and this view
/// crossfades between the three surfaces with the reduced-motion path
/// (`DESIGN.md`: crossfade or instant).
public struct MacRootView: View {

    private let model: MacShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: MacShellModel) {
        self.model = model
    }

    public var body: some View {
        MacSurfaceContent(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: model.surface)
    }
}

private struct MacSurfaceContent: View {
    let model: MacShellModel

    var body: some View {
        switch model.surface {
        case .popover:
            PopoverSurfaceView(model: model)
                .id(MacSurface.popover)
        case .mini:
            MiniSurfaceView(model: model)
                .id(MacSurface.mini)
        case .subtitleBar:
            SubtitleBarSurfaceView(model: model)
                .id(MacSurface.subtitleBar)
        }
    }
}

// MARK: - WindowDragRegion

/// The native drag affordance: a transparent AppKit strip that hands
/// mouse-downs to `NSWindow.performDrag` — the macOS twin of the legacy
/// `data-tauri-drag-region` (never a manual move loop).
public struct WindowDragRegion: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> DragStripView {
        DragStripView()
    }

    public func updateNSView(_ nsView: DragStripView, context: Context) {}
}

public final class DragStripView: NSView {
    public override var mouseDownCanMoveWindow: Bool { true }

    public override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    public override func draw(_ dirtyRect: NSRect) {
        // A subtle hairline so the affordance is discoverable, not
        // decorative: 1 px, 10% white (the Night-Glass hairline).
        NSColor.white.withAlphaComponent(0.1).setFill()
        let hairline = NSRect(x: bounds.minX + 16, y: bounds.midY, width: bounds.width - 32, height: 1)
        NSIntersectionRect(bounds, hairline).fill()
    }
}

// MARK: - MacVideoLayerView

/// The platform video surface: a native `AVPlayerLayer` view
/// (`ADR-0004`: the shell owns playback, never a WebView). Hidden while
/// Audio-only renders nothing.
public struct MacVideoLayerView: NSViewRepresentable {

    private let player: AVPlayer
    private var isHiddenWhileAudioOnly: Bool

    public init(player: AVPlayer, hidesInAudioOnly: Bool = false) {
        self.player = player
        self.isHiddenWhileAudioOnly = hidesInAudioOnly
    }

    public func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.player = player
        return view
    }

    public func updateNSView(_ view: PlayerLayerView, context: Context) {
        view.player = player
        view.isHidden = isHiddenWhileAudioOnly
    }
}

public final class PlayerLayerView: NSView {
    var player: AVPlayer? {
        didSet { (layer as? AVPlayerLayer)?.player = player }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    public override func makeBackingLayer() -> CALayer {
        let layer = AVPlayerLayer()
        layer.videoGravity = .resizeAspect
        return layer
    }

    public override var wantsUpdateLayer: Bool { true }

    public override func layout() {
        super.layout()
        layer?.frame = bounds
    }
}
