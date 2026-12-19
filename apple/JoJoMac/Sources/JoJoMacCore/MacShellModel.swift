import Foundation
import JoJoKit
import Observation

/// The composition root of the macOS shell's observable state — the one
/// object the SwiftUI surfaces read (`@Observable`), and the dispatch
/// table for tray + global-shortcut actions.
///
/// All window truth lives in `WindowSurfaceController` (surface geometry)
/// and `StealthController` (Panic / ghost); this model mirrors their
/// state after every action so the views re-render, and exposes the
/// playback read-outs the JoJoKit views need (`PlaybackController` is
/// deliberately not observable — the model surfaces it here).
@MainActor
@Observable
public final class MacShellModel {

    // MARK: - Mirrored surface & stealth state (view read-outs)

    public private(set) var surface: MacSurface = .popover
    public private(set) var isWindowVisible = false
    public private(set) var isClickThrough = false
    public private(set) var isPanicked = false
    public private(set) var isAudioOnlyActive = false
    public var showsSettings = false
    public private(set) var isFirstLaunch = true

    // MARK: - Mirrored playback read-outs

    /// Live playhead (drives the active-word highlight + mono clocks).
    public private(set) var playbackTime: Double = 0
    public private(set) var activeCueIndex: Int?
    public private(set) var isPlayingNow = false
    public private(set) var playbackRate: Double = 1.0

    // MARK: - Dependencies

    public let container: MacAppContainer
    private let windowController: WindowSurfaceController
    private let stealth: StealthController
    private let importer: ClipImporter

    public var library: LibraryViewModel { container.library }
    public var player: PlayerViewModel { container.player }
    public var settings: SettingsViewModel { container.settings }

    public init(
        container: MacAppContainer,
        windowController: WindowSurfaceController,
        stealth: StealthController,
        importer: ClipImporter
    ) {
        self.container = container
        self.windowController = windowController
        self.stealth = stealth
        self.importer = importer
        windowController.onStateChange = { [weak self] in
            self?.syncFromControllers()
        }
        mirrorPlaybackHooks()
    }

    // MARK: - Boot

    /// Loads the library + settings, resolves first-launch, and — on a
    /// fresh install — summons the popover under the menubar icon (the
    /// legacy first-launch contract).
    public func bootstrap() async {
        await library.loadClips()
        await settings.load()
        isFirstLaunch = (try? await container.core.isFirstLaunch()) ?? false
        if isFirstLaunch {
            showSurface(.popover)
        }
    }

    public func markOnboardingShown() async {
        isFirstLaunch = false
        try? await container.core.markOnboardingShown()
    }

    // MARK: - Surfaces

    /// Summons a surface on the single window. An explicit summon always
    /// lifts any stealth state first — the user asked for the tool.
    public func showSurface(_ newSurface: MacSurface) {
        if isPanicked {
            stealth.restoreFromPanic()
        }
        if isAudioOnlyActive {
            stealth.exitAudioOnly()
        }
        windowController.show(surface: newSurface)
        syncFromControllers()
    }

    /// Tray left-click / `⌃⌘J`: restore from Panic, exit ghost mode, or
    /// toggle the popover.
    public func togglePopover() {
        if stealth.restoreAnyStealth() {
            syncFromControllers()
            return
        }
        windowController.togglePopover()
        syncFromControllers()
    }

    public func toggleClickThrough() {
        windowController.toggleClickThrough()
        syncFromControllers()
    }

    public func hideWindow() {
        windowController.hide()
        syncFromControllers()
    }

    // MARK: - Stealth

    /// The boss-key toggle: engage when clear, restore when engaged.
    public func panic() {
        stealth.togglePanic()
        syncFromControllers()
    }

    /// Ghost toggle: audio keeps playing with zero window.
    public func toggleAudioOnly() {
        stealth.toggleAudioOnly()
        syncFromControllers()
    }

    // MARK: - Clip lifecycle

    /// Tray "Import Clip…" → `NSOpenPanel` → core import + adjacent
    /// subtitle auto-attach. The popover (dismissed by the modal panel's
    /// outside-click) is brought back so the new Clip shows in the
    /// ledger.
    public func importClip() async {
        let wasPopoverVisible = windowController.state.isVisible && windowController.state.surface == .popover
        guard let url = await importer.presentMediaSelection() else { return }
        guard let clip = await library.importClip(filePath: url.path) else { return }
        await importer.attachAdjacentSubtitle(for: url, videoID: clip.id)
        if wasPopoverVisible {
            windowController.show(surface: .popover)
        }
        syncFromControllers()
    }

    /// Manual subtitle attach for the active Clip (the popover's
    /// "Attach subtitle…" affordance when no Target track exists yet).
    public func attachSubtitleForActiveClip() async {
        guard let clip = player.clip else { return }
        guard let url = await importer.presentSubtitleSelection() else { return }
        guard await importer.attach(subtitleURL: url, videoID: clip.id) != nil else { return }
        // Re-read the Clip so the fresh track flows into the cockpit.
        await player.load(clip: clip)
        mirrorPlaybackNow()
    }

    /// Loads a Clip into the cockpit and moves to the Mini surface.
    public func openClip(_ clip: ClipSummary) async {
        await player.load(clip: clip)
        mirrorPlaybackNow()
        showSurface(.mini)
    }

    // MARK: - Sync & settings

    public func syncNow() async {
        await library.syncNow()
    }

    /// "Settings…" from the tray: lands on the popover with the settings
    /// sub-screen raised.
    public func openSettings() {
        showsSettings = true
        showSurface(.popover)
    }

    // MARK: - Analysis (word tap)

    public private(set) var isAnalysisPresented = false

    /// A subtitle word was tapped: pause, highlight, analyze. On the
    /// Subtitle bar the single window grows to host the analysis card.
    public func analyzeWord(_ token: WordToken, in cue: SubtitleCue) {
        isAnalysisPresented = true
        if surface == .subtitleBar {
            windowController.expandSubtitleBarForAnalysis()
        }
        Task { [weak self] in
            await self?.player.analyzeWord(token, in: cue)
        }
    }

    public func closeAnalysis() {
        player.closeAnalysis()
        isAnalysisPresented = false
        windowController.collapseSubtitleBarAnalysis()
    }

    public func retryAnalysis() async {
        await player.retryAnalysis()
    }

    // MARK: - Global shortcut dispatch

    /// The single dispatch table for tray + global shortcuts — the
    /// macOS twin of the legacy `useGlobalShortcutEvents` map.
    public func handleShortcut(_ action: MacShortcutAction) {
        switch action {
        case .playPause:
            togglePlayPause()
        case .seekBackward:
            player.playback.seek(to: max(0, player.playback.currentTime - 10))
        case .seekForward:
            player.playback.seek(to: player.playback.currentTime + 10)
        case .prevSubtitle:
            player.stepToPreviousCue()
        case .nextSubtitle:
            player.stepToNextCue()
        case .setAPoint:
            player.setAPoint()
        case .setBPoint:
            player.setBPoint()
        case .toggleAbLoop:
            player.toggleLooping()
        case .clearAbLoop:
            player.clearLoop()
        case .decreaseSpeed:
            stepRate(-1)
        case .increaseSpeed:
            stepRate(+1)
        case .cycleMode:
            player.cycleSubtitleMode()
        case .toggleClickThrough:
            toggleClickThrough()
        case .toggleDrillMode:
            player.setDrillMode(!player.isDrillMode)
        case .markNeedsWork:
            Task { await player.toggleNeedsWork() }
        case .panicHide:
            panic()
        case .toggleAudioOnly:
            toggleAudioOnly()
        case .openSettings:
            openSettings()
        case .escape:
            handleEscape()
        case .togglePopover:
            togglePopover()
        }
    }

    /// Transport actions route through here so the observable
    /// `isPlayingNow` mirror updates on the same tick as the state flip.
    public func togglePlayPause() {
        player.playback.togglePlayPause()
        mirrorTransport()
    }

    /// Steps through the configured rate ladder (0.5×…2×).
    public func cycleRate() {
        player.playback.cycleRate()
        mirrorTransport()
    }

    private func stepRate(_ direction: Int) {
        let rates = player.playback.configuration.rates
        guard let index = rates.firstIndex(of: player.playback.rate) else { return }
        let next = rates[(index + direction).clamped(to: rates.indices)]
        player.playback.setRate(next)
        playbackRate = next
    }

    /// Escape closes the analysis card first; otherwise it dismisses the
    /// popover (the legacy `escape` contract).
    private func handleEscape() {
        if isAnalysisPresented || player.analysis != nil || player.analysisError != nil {
            closeAnalysis()
        } else if surface == .popover, isWindowVisible {
            hideWindow()
        }
    }

    // MARK: - Playback mirroring

    /// Wires the shell's observable mirrors onto the shared playback
    /// engine's tick callback. The cue-change / needs-work mirrors stay
    /// untouched — JoJoKit's own wiring drives them (`player.activeLineNeedsWork`).
    private func mirrorPlaybackHooks() {
        let playback = container.player.playback
        playback.onTick = { [weak self] _ in
            guard let self else { return }
            self.playbackTime = self.player.playback.currentTime
            self.activeCueIndex = self.player.playback.activeCueIndex
            self.isPlayingNow = self.player.playback.state == .playing
        }
    }

    /// One-shot mirror refresh after explicit loads / transport actions.
    private func mirrorPlaybackNow() {
        activeCueIndex = player.playback.activeCueIndex
        playbackTime = player.playback.currentTime
        playbackRate = player.playback.rate
        mirrorTransport()
    }

    private func mirrorTransport() {
        isPlayingNow = player.playback.state == .playing
        playbackRate = player.playback.rate
    }

    // MARK: - Controller mirroring

    private func syncFromControllers() {
        surface = windowController.state.surface
        isWindowVisible = windowController.state.isVisible
        isClickThrough = windowController.state.isClickThrough
        isPanicked = stealth.isPanicked
        isAudioOnlyActive = stealth.isAudioOnlyActive
    }
}

// MARK: - Small helpers

extension Int {
    /// Clamps into a `Range<Int>` (the rate ladder's ends).
    fileprivate func clamped(to range: Range<Int>) -> Int {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound - 1)
    }
}
