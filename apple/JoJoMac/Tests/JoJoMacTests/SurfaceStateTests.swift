import Foundation
import Testing
@testable import JoJoMacCore

/// The single-window surface state machine: transitions across the three
/// Surfaces, the click-through rule (Subtitle-bar only), frame
/// persistence per Surface — and the content-protection invariant on the
/// real `NightGlassPanel` (`sharingType == .none` across every Surface).
@Suite
struct SurfaceStateTests {

    // MARK: - Surface contract

    @Test
    func surfaceGeometryMatchesTaskContract() {
        #expect(MacSurface.popover.size == CGSize(width: 360, height: 520))
        #expect(MacSurface.mini.size == CGSize(width: 400, height: 280))
        #expect(MacSurface.subtitleBar.size == CGSize(width: 680, height: 110))
    }

    @Test
    func onlySubtitleBarAllowsClickThrough() {
        #expect(MacSurface.popover.allowsClickThrough == false)
        #expect(MacSurface.mini.allowsClickThrough == false)
        #expect(MacSurface.subtitleBar.allowsClickThrough == true)
    }

    // MARK: - Transitions

    @Test
    func enterWalksAllThreeSurfacesAndStaysVisible() {
        var state = SurfaceState()

        state.enter(.popover)
        #expect(state.surface == .popover)
        #expect(state.isVisible)

        state.enter(.mini)
        #expect(state.surface == .mini)
        #expect(state.isVisible)
        #expect(state.isClickThrough == false)

        state.enter(.subtitleBar)
        #expect(state.surface == .subtitleBar)
        #expect(state.isVisible)
    }

    @Test
    func hideKeepsSurfacePostureAndClearsClickThroughThenShowRestores() {
        var state = SurfaceState()
        state.setClickThroughPreferred(true)
        state.enter(.subtitleBar)
        #expect(state.isClickThrough)

        state.hide()
        #expect(state.isVisible == false)
        #expect(state.surface == .subtitleBar, "the posture survives hiding")
        #expect(state.isClickThrough == false, "a hidden window is not click-through — it is simply not there")

        state.show()
        #expect(state.isVisible)
        #expect(state.isClickThrough, "the preference re-materializes on the Subtitle bar")
    }

    @Test
    func clickThroughOnlyEverAppliesOnSubtitleBar() {
        var state = SurfaceState()
        state.setClickThroughPreferred(true)

        // Preferred while on the popover: not effective.
        state.enter(.popover)
        #expect(state.isClickThrough == false)

        state.enter(.mini)
        #expect(state.isClickThrough == false)

        state.enter(.subtitleBar)
        #expect(state.isClickThrough == true, "the preference lands on the only surface that allows it")

        state.enter(.mini)
        #expect(state.isClickThrough == false, "and lifts again when leaving the bar")
    }

    @Test
    func toggleClickThroughFlipsThePreference() {
        var state = SurfaceState()
        state.enter(.subtitleBar)

        #expect(state.toggleClickThrough() == true)
        #expect(state.isClickThrough)
        #expect(state.toggleClickThrough() == false)
        #expect(state.isClickThrough == false)
    }

    // MARK: - Exact restore

    @Test
    func restoreVisibleReplaysTheSnapshotExactly() {
        var state = SurfaceState()
        state.enter(.subtitleBar)
        state.setClickThroughPreferred(true)

        state.restoreVisible(surface: .mini, clickThrough: false)
        #expect(state.surface == .mini)
        #expect(state.isVisible)
        #expect(state.isClickThrough == false)
    }

    @Test
    func restoreVisibleOnSubtitleBarReplaysClickThrough() {
        var state = SurfaceState()
        state.enter(.popover)

        state.restoreVisible(surface: .subtitleBar, clickThrough: true)
        #expect(state.surface == .subtitleBar)
        #expect(state.isClickThrough == true)
    }

    // MARK: - Frame persistence

    @Test
    func rememberedFramesArePerSurface() {
        var state = SurfaceState()
        let miniFrame = CGRect(x: 100, y: 200, width: 400, height: 280)
        let barFrame = CGRect(x: 300, y: 400, width: 680, height: 110)

        state.remember(frame: miniFrame, for: .mini)
        state.remember(frame: barFrame, for: .subtitleBar)

        #expect(state.savedFrame(for: .mini) == miniFrame)
        #expect(state.savedFrame(for: .subtitleBar) == barFrame)
        #expect(state.savedFrame(for: .popover) == nil)
    }

    // MARK: - Frame store

    @Test
    func inMemoryFrameStoreRoundTripsPerSurface() {
        let store = InMemorySurfaceFrameStore()
        let frame = CGRect(x: 12, y: 34, width: 360, height: 520)

        #expect(store.savedFrame(for: .popover) == nil)
        store.save(frame: frame, for: .popover)
        #expect(store.savedFrame(for: .popover) == frame)
        #expect(store.savedFrame(for: .mini) == nil)
    }

    @Test
    func userDefaultsFrameStoreRoundTrips() {
        let suiteName = "jojo-mac-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsSurfaceFrameStore(defaults: defaults)

        let frame = CGRect(x: -0.5, y: 1042.25, width: 680, height: 110)
        store.save(frame: frame, for: .subtitleBar)
        #expect(store.savedFrame(for: .subtitleBar) == frame)
        #expect(store.savedFrame(for: .popover) == nil)

        store.save(frame: CGRect(x: 0, y: 0, width: 400, height: 280), for: .mini)
        #expect(store.savedFrame(for: .mini) == CGRect(x: 0, y: 0, width: 400, height: 280))
    }

    // MARK: - The content-protection invariant (real panel)

    @MainActor
    @Test
    func panelContentProtectionIsNoneAcrossEverySurfaceAndMutation() {
        let controller = makeHeadlessController()

        // Popover → Mini → Subtitle bar, with click-through, hiding, and
        // a stealth restore in the mix: sharingType stays .none the whole
        // way — the invariant nothing may ever break.
        controller.show(surface: .popover)
        #expect(controller.panel.sharingType == .none)

        controller.show(surface: .mini)
        #expect(controller.panel.sharingType == .none)

        controller.show(surface: .subtitleBar)
        #expect(controller.panel.sharingType == .none)

        controller.setClickThrough(true)
        #expect(controller.panel.sharingType == .none)
        #expect(controller.panel.ignoresMouseEvents == true, "true click-through on the bar")

        controller.hide()
        #expect(controller.panel.sharingType == .none)

        controller.restoreFromStealth(
            surface: .subtitleBar,
            frame: CGRect(x: 40, y: 40, width: 680, height: 110),
            clickThrough: true
        )
        #expect(controller.panel.sharingType == .none)

        // Tamper detection: even a forced change is corrected on the next
        // mutation (the controller re-asserts on every apply).
        controller.panel.sharingType = .readOnly
        controller.show(surface: .mini)
        #expect(controller.panel.sharingType == .none)
    }

    @MainActor
    @Test
    func panelConstitutionIsTheSingleWindowContract() {
        let panel = NightGlassPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 520))
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.isOpaque == false)
        #expect(panel.hasShadow)
        #expect(panel.level == .floating)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.sharingType == .none)
        #expect(panel.backdrop.blendingMode == .behindWindow)
        #expect(panel.backdrop.state == .active)
    }

    // MARK: - Controller-level behaviour

    @MainActor
    @Test
    func controllerUsesRememberedFramesAndDefaultsForTheRest() {
        let store = InMemorySurfaceFrameStore()
        let saved = CGRect(x: 90, y: 500, width: 400, height: 280)
        store.save(frame: saved, for: .mini)

        let visibleFrame = CGRect(x: 0, y: 25, width: 1920, height: 1055)
        let controller = makeHeadlessController(frameStore: store, visibleFrame: visibleFrame)

        // Saved: lands exactly on it.
        controller.show(surface: .mini)
        #expect(controller.panel.frame == saved)

        // Unsaved popover: anchored + clamped inside the visible frame.
        controller.statusItemFrameProvider = {
            CGRect(x: 500, y: 1055, width: 24, height: 24)
        }
        controller.show(surface: .popover)
        let frame = controller.panel.frame
        #expect(frame.size == MacSurface.popover.size)
        #expect(frame.maxX <= visibleFrame.maxX)
        #expect(frame.minY >= visibleFrame.minY)
        #expect(frame.maxY <= visibleFrame.maxY)
    }

    @MainActor
    @Test
    func controllerResizesTheSingleWindowBetweenSurfaces() {
        let controller = makeHeadlessController()

        controller.show(surface: .popover)
        #expect(controller.panel.frame.size == MacSurface.popover.size)
        controller.show(surface: .mini)
        #expect(controller.panel.frame.size == MacSurface.mini.size)
        controller.show(surface: .subtitleBar)
        #expect(controller.panel.frame.size == MacSurface.subtitleBar.size)
        // One panel the whole time — the single-window contract.
        #expect(controller.panel === controller.panel)
    }

    @MainActor
    @Test
    func togglePopoverHidesAndResummonsUnderTheStatusItem() {
        let controller = makeHeadlessController()

        controller.togglePopover()
        #expect(controller.state.surface == .popover)

        controller.togglePopover()
        #expect(controller.state.isVisible == false)

        controller.togglePopover()
        #expect(controller.state.isVisible)
        #expect(controller.state.surface == .popover)
    }

    @MainActor
    @Test
    func userMovePersistsTheFrameForTheSurface() {
        let store = InMemorySurfaceFrameStore()
        let controller = makeHeadlessController(frameStore: store)
        controller.show(surface: .mini)

        let dragged = CGRect(x: 200, y: 600, width: 400, height: 280)
        controller.panel.setFrameOrigin(dragged.origin)
        controller.windowDidMove(Notification(name: .init("test")))

        #expect(store.savedFrame(for: .mini) == dragged)
    }

    // MARK: - Helpers

    @MainActor
    private func makeHeadlessController(
        frameStore: (any SurfaceFrameStore)? = nil,
        visibleFrame: CGRect = CGRect(x: 0, y: 25, width: 1440, height: 875)
    ) -> WindowSurfaceController {
        let panel = NightGlassPanel(
            contentRect: NSRect(origin: .zero, size: MacSurface.popover.size)
        )
        return WindowSurfaceController(
            panel: panel,
            frameStore: frameStore ?? InMemorySurfaceFrameStore(),
            allowsWindowOrdering: false, // headless: never order front, no monitors
            visibleFrameProvider: { visibleFrame }
        )
    }
}
