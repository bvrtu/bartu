#if DEBUG
import Carbon.HIToolbox
import Foundation

/// DEBUG-only global shortcut (⌃⌥⌘N by default) that fires a simulated
/// notification while iterating on the UI. Carbon's RegisterEventHotKey
/// needs no permission and doesn't require the app to be active.
@MainActor
final class DebugHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let box: ActionBox

    private final class ActionBox {
        let action: @MainActor () -> Void
        init(action: @escaping @MainActor () -> Void) { self.action = action }
    }

    init?(
        keyCode: Int = kVK_ANSI_N,
        modifiers: Int = controlKey | optionKey | cmdKey,
        action: @escaping @MainActor () -> Void
    ) {
        box = ActionBox(action: action)
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let refcon = Unmanaged.passUnretained(box).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, refcon in
            guard let event, let refcon else { return OSStatus(eventNotHandledErr) }
            // Only our own hot key (other shortcuts share the app target).
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard pressed.signature == OSType(0x4E4E_4442) else { return OSStatus(eventNotHandledErr) }
            let box = Unmanaged<ActionBox>.fromOpaque(refcon).takeUnretainedValue()
            // Carbon dispatches application events on the main thread.
            MainActor.assumeIsolated { box.action() }
            return noErr
        }, 1, &eventType, refcon, &handlerRef)
        guard status == noErr else { return nil }

        let identifier = EventHotKeyID(signature: OSType(0x4E4E_4442), id: 1) // 'NNDB'
        let registered = RegisterEventHotKey(
            UInt32(keyCode), UInt32(modifiers), identifier, GetApplicationEventTarget(), 0, &hotKeyRef
        )
        guard registered == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            return nil
        }
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil
        handlerRef = nil
    }
}
#endif
