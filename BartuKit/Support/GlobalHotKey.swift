import Carbon.HIToolbox
import Foundation

/// A global keyboard shortcut via Carbon's `RegisterEventHotKey`: no
/// permission needed, works while the app is inactive. The handler checks
/// the hot-key id, so several shortcuts can coexist.
@MainActor
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let box: Box

    private final class Box {
        let id: UInt32
        let action: @MainActor () -> Void
        init(id: UInt32, action: @escaping @MainActor () -> Void) {
            self.id = id
            self.action = action
        }
    }

    /// `signature`: a four-char code identifying this app's hot keys.
    init?(keyCode: Int, modifiers: Int, id: UInt32, signature: OSType = 0x4E4E_484B /* 'NNHK' */,
          action: @escaping @MainActor () -> Void) {
        box = Box(id: id, action: action)
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let refcon = Unmanaged.passUnretained(box).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, refcon in
            guard let event, let refcon else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let box = Unmanaged<Box>.fromOpaque(refcon).takeUnretainedValue()
            guard pressed.id == box.id else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { box.action() }
            return noErr
        }, 1, &eventType, refcon, &handlerRef)
        guard status == noErr else { return nil }
        let identifier = EventHotKeyID(signature: signature, id: id)
        guard RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), identifier, GetApplicationEventTarget(), 0, &hotKeyRef) == noErr else {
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
