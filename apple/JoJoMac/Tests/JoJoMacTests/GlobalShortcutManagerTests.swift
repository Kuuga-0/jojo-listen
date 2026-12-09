import Carbon.HIToolbox
import Testing
@testable import JoJoMacCore

/// The global-shortcut registry: registration of the full action table
/// via a fake backend, key-down dispatch to the right actions, and clean
/// unregister behavior (the fake backend never touches the user's real
/// hotkeys).
@Suite
@MainActor
struct GlobalShortcutManagerTests {

    // MARK: - Fake backend

    final class FakeHotkeyBackend: HotkeyBackend {
        var onHotkeyEvent: (@MainActor (UInt32) -> Void)?

        private(set) var registrations: [UInt32: (keyCode: UInt32, modifiers: UInt32)] = [:]
        private(set) var registerCalls = 0
        private(set) var unregisterCalls: [UInt32] = []
        private(set) var unregisterAllCalls = 0
        var failingIDs: Set<UInt32> = []

        func register(id: UInt32, keyCode: UInt32, modifiers: UInt32) -> Bool {
            registerCalls += 1
            guard !failingIDs.contains(id) else { return false }
            registrations[id] = (keyCode, modifiers)
            return true
        }

        func unregister(id: UInt32) -> Bool {
            unregisterCalls.append(id)
            return registrations.removeValue(forKey: id) != nil
        }

        func unregisterAll() {
            unregisterAllCalls += 1
            registrations.removeAll()
        }

        func fire(id: UInt32) {
            onHotkeyEvent?(id)
        }
    }

    // MARK: - The action table

    @Test
    func actionTableMirrorsTheLegacyShortcutRegistryPlusStudyActions() {
        // The 18 legacy ids (from the removed Tauri shortcut registry) …
        let legacy = [
            "play_pause", "seek_backward", "seek_forward", "prev_subtitle", "next_subtitle",
            "set_a_point", "set_b_point", "toggle_ab_loop", "clear_ab_loop",
            "decrease_speed", "increase_speed", "cycle_mode", "toggle_click_through",
            "panic_hide", "toggle_audio_only", "open_settings", "escape", "toggle_popover",
        ]
        // … plus the two Step-4 study actions the native shell adds.
        let additions = ["toggle_drill_mode", "mark_needs_work"]

        let ids = Set(MacShortcutAction.allCases.map(\.rawValue))
        for id in legacy + additions {
            #expect(ids.contains(id), "missing action id \(id)")
        }
        #expect(MacShortcutAction.allCases.count == 20)
    }

    @Test
    func actionIdsAndHotkeyIDsAreUnique() {
        let ids = MacShortcutAction.allCases.map(\.hotkeyID)
        #expect(Set(ids).count == ids.count, "every hotkey id is distinct")
        #expect(Set(MacShortcutAction.allCases.map(\.rawValue)).count == 20)

        let keys = MacShortcutAction.allCases.map(\.keyCode)
        #expect(Set(keys).count == keys.count, "every binding key is distinct")
    }

    @Test
    func everyBindingUsesTheControlCommandPrefix() {
        let controlCommand = UInt32(controlKey | cmdKey)
        for action in MacShortcutAction.allCases {
            #expect(action.modifiers == controlCommand, "\(action.rawValue) lost the ⌃⌘ prefix")
        }
    }

    @Test
    func spotChecksTheCovertAndCoreBindings() {
        #expect(MacShortcutAction.playPause.keyCode == UInt32(kVK_ANSI_P))
        #expect(MacShortcutAction.panicHide.keyCode == UInt32(kVK_ANSI_H))
        #expect(MacShortcutAction.toggleAudioOnly.keyCode == UInt32(kVK_ANSI_O))
        #expect(MacShortcutAction.toggleClickThrough.keyCode == UInt32(kVK_ANSI_T))
        #expect(MacShortcutAction.togglePopover.keyCode == UInt32(kVK_ANSI_J))
        #expect(MacShortcutAction.escape.keyCode == UInt32(kVK_Escape))
        #expect(MacShortcutAction.toggleDrillMode.keyCode == UInt32(kVK_ANSI_D))
        #expect(MacShortcutAction.markNeedsWork.keyCode == UInt32(kVK_ANSI_M))
        #expect(MacShortcutAction.panicHide.displayAccelerator == "⌃⌘H")
        #expect(MacShortcutAction.toggleAudioOnly.displayAccelerator == "⌃⌘O")
    }

    // MARK: - Registration

    @Test
    func registerAllRegistersEveryActionWithTheBackend() {
        let backend = FakeHotkeyBackend()
        let manager = GlobalShortcutManager(backend: backend) { _ in }

        let registered = manager.registerAll()

        #expect(registered.count == 20)
        #expect(manager.registered.count == 20)
        #expect(backend.registerCalls == 20)
        #expect(backend.registrations.count == 20)
        #expect(backend.registrations[MacShortcutAction.panicHide.hotkeyID]?.keyCode == UInt32(kVK_ANSI_H))
        #expect(backend.registrations[MacShortcutAction.playPause.hotkeyID]?.modifiers == UInt32(controlKey | cmdKey))
    }

    @Test
    func registerAllIsIdempotentAndAutoClearsFirst() {
        let backend = FakeHotkeyBackend()
        let manager = GlobalShortcutManager(backend: backend) { _ in }

        manager.registerAll()
        manager.registerAll()

        #expect(manager.registered.count == 20)
        #expect(backend.registrations.count == 20, "no duplicate registrations")
        #expect(backend.unregisterAllCalls == 1, "the second pass cleared the first set")
    }

    @Test
    func failedRegistrationsAreReportedAndSkipped() {
        let backend = FakeHotkeyBackend()
        backend.failingIDs = [MacShortcutAction.playPause.hotkeyID]
        let manager = GlobalShortcutManager(backend: backend) { _ in }

        let registered = manager.registerAll()

        #expect(registered.count == 19)
        #expect(registered.contains(.playPause) == false)
        #expect(manager.registered.contains(.playPause) == false)
    }

    @Test
    func disabledManagerRegistersNothing() {
        let backend = FakeHotkeyBackend()
        let manager = GlobalShortcutManager(backend: backend) { _ in }
        manager.isEnabled = false

        #expect(manager.registerAll().isEmpty)
        #expect(manager.registered.isEmpty)
        #expect(backend.registerCalls == 0)
    }

    // MARK: - Dispatch

    @Test
    func dispatchRoutesEachIDToItsAction() {
        let backend = FakeHotkeyBackend()
        var received: [MacShortcutAction] = []
        let manager = GlobalShortcutManager(backend: backend) { received.append($0) }
        manager.registerAll()

        backend.fire(id: MacShortcutAction.panicHide.hotkeyID)
        backend.fire(id: MacShortcutAction.playPause.hotkeyID)
        backend.fire(id: MacShortcutAction.toggleAudioOnly.hotkeyID)
        backend.fire(id: MacShortcutAction.toggleClickThrough.hotkeyID)
        backend.fire(id: MacShortcutAction.toggleDrillMode.hotkeyID)
        backend.fire(id: MacShortcutAction.markNeedsWork.hotkeyID)

        #expect(received == [
            .panicHide, .playPause, .toggleAudioOnly, .toggleClickThrough,
            .toggleDrillMode, .markNeedsWork,
        ])
    }

    @Test
    func unknownIDsAreIgnoredSilently() {
        let backend = FakeHotkeyBackend()
        var received: [MacShortcutAction] = []
        let manager = GlobalShortcutManager(backend: backend) { received.append($0) }
        manager.registerAll()

        backend.fire(id: 0)
        backend.fire(id: 999)
        backend.fire(id: 99_999)

        #expect(received.isEmpty)
    }

    @Test
    func unregisteredBindingsNoLongerDispatch() {
        let backend = FakeHotkeyBackend()
        var received: [MacShortcutAction] = []
        let manager = GlobalShortcutManager(backend: backend) { received.append($0) }
        manager.registerAll()

        backend.fire(id: MacShortcutAction.panicHide.hotkeyID)
        #expect(received == [.panicHide])

        manager.unregisterAll()
        backend.fire(id: MacShortcutAction.panicHide.hotkeyID)

        #expect(received == [.panicHide], "after unregisterAll the binding is dead")
    }

    // MARK: - Unregister cleanup

    @Test
    func unregisterAllCleansTheBackendCompletely() {
        let backend = FakeHotkeyBackend()
        let manager = GlobalShortcutManager(backend: backend) { _ in }
        manager.registerAll()

        manager.unregisterAll()

        #expect(backend.registrations.isEmpty)
        #expect(backend.unregisterAllCalls == 1)
        #expect(manager.registered.isEmpty)
    }

    @Test
    func masterSwitchReRegistersLive() {
        let backend = FakeHotkeyBackend()
        let manager = GlobalShortcutManager(backend: backend) { _ in }

        manager.setEnabled(false)
        #expect(manager.registered.isEmpty)
        #expect(backend.registrations.isEmpty)

        manager.setEnabled(true)
        #expect(manager.registered.count == 20)
        #expect(backend.registrations.count == 20)
    }
}
