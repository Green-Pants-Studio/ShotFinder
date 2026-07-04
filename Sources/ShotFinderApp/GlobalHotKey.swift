import Foundation
import Carbon.HIToolbox

/// Registers a single system-wide hotkey via the Carbon Event Manager, the reliable way to get
/// a global shortcut on macOS without extra entitlements. Fires `onFire` on the main thread when
/// the combination is pressed from anywhere.
///
/// ShotFinder uses this to pop open search Spotlight-style with Cmd-Shift-Space.
final class GlobalHotKey {

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private let onFire: () -> Void

    /// A process-wide registry so the C callback (which cannot capture context) can find the
    /// right instance by the hotkey id it was registered with.
    private static var instances: [UInt32: GlobalHotKey] = [:]
    private static var nextID: UInt32 = 1

    private let id: UInt32

    /// - Parameters:
    ///   - keyCode: a virtual key code, e.g. `kVK_Space`.
    ///   - modifiers: Carbon modifier mask, e.g. `cmdKey | shiftKey`.
    ///   - onFire: called on the main thread when the hotkey is pressed.
    init(keyCode: UInt32, modifiers: UInt32, onFire: @escaping () -> Void) {
        self.onFire = onFire
        self.id = GlobalHotKey.nextID
        GlobalHotKey.nextID += 1
        GlobalHotKey.instances[id] = self

        installHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(signature: OSType(0x53484654 /* "SHFT" */), id: id)
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        GlobalHotKey.instances.removeValue(forKey: id)
    }

    /// Install the shared Carbon event handler once per process. It dispatches each hotkey
    /// event to the matching instance by id.
    private func installHandlerIfNeeded() {
        guard GlobalHotKey.sharedHandlerInstalled == false else { return }
        GlobalHotKey.sharedHandlerInstalled = true

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var firedID = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &firedID
                )
                if let instance = GlobalHotKey.instances[firedID.id] {
                    DispatchQueue.main.async { instance.onFire() }
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &GlobalHotKey.sharedHandler
        )
    }

    private static var sharedHandlerInstalled = false
    private static var sharedHandler: EventHandlerRef?
}
