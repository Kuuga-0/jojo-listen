import Carbon.HIToolbox
import Foundation

/// The production `HotkeyBackend`: Carbon `RegisterEventHotKey` with a
/// `kEventHotKeyPressed` handler installed on the application event
/// target — the classic AppKit-compatible global-hotkey path, running
/// inside NSApplication's event loop.
///
/// The backend lives for the process lifetime; the unit tests never
/// touch it (they drive the fake) so `swift test` never grabs the user's
/// real global hotkeys.
@MainActor
public final class CarbonHotkeyBackend: HotkeyBackend {

    /// Four-char signature on every `EventHotKeyID` — proves a fired
    /// hotkey is ours before dispatching.
    private let hotKeySignature: OSType = 0x6A_6F_6A_6F // 'jojo'

    public var onHotkeyEvent: (@MainActor (UInt32) -> Void)?

    // C pointer bookkeeping, touched only from the MainActor.
    private nonisolated(unsafe) var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?

    public init() {
        installKeyboardEventHandler()
    }

    deinit {
        // Releases only on the main thread (the AppKit controller graph
        // owns the backend for the app's lifetime).
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
    }

    // MARK: - HotkeyBackend

    public func register(id: UInt32, keyCode: UInt32, modifiers: UInt32) -> Bool {
        unregister(id: id)
        let hotKeyID = EventHotKeyID(signature: hotKeySignature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }
        hotKeyRefs[id] = ref
        return true
    }

    @discardableResult
    public func unregister(id: UInt32) -> Bool {
        guard let ref = hotKeyRefs.removeValue(forKey: id) else { return false }
        UnregisterEventHotKey(ref)
        return true
    }

    public func unregisterAll() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    // MARK: - Event handler

    private func installKeyboardEventHandler() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        // @convention(c): no captures — the backend pointer travels via
        // the user-data field, and the main-thread event loop lets us hop
        // back onto the MainActor.
        let handler: EventHandlerUPP = { _, event, userData in
            guard let event else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                OSType(kEventParamDirectObject),
                OSType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr, hotKeyID.signature == 0x6A_6F_6A_6F else { return noErr }
            let backend = Unmanaged<CarbonHotkeyBackend>.fromOpaque(userData!).takeUnretainedValue()
            let id = hotKeyID.id
            MainActor.assumeIsolated {
                backend.onHotkeyEvent?(id)
            }
            return noErr
        }
        let userData = Unmanaged<CarbonHotkeyBackend>.passUnretained(self).toOpaque()
        var installed: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            handler,
            1,
            &spec,
            userData,
            &installed
        )
        if status == noErr {
            eventHandlerRef = installed
        }
    }
}
