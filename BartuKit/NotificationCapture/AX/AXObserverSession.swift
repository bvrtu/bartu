import ApplicationServices
import Foundation

/// Wraps an `AXObserver` subscribed to one process.
///
/// Callbacks are delivered on the main run loop (common modes, so they keep
/// arriving while a menu is open). We only use them as *triggers* — the
/// actual content is read by a separate snapshot — so it doesn't matter
/// which element a notification refers to.
@MainActor
final class AXObserverSession {
    /// Notifications we ask for on the application element. Not every one is
    /// supported by every process; unsupported ones are reported and skipped.
    static let notifications = [
        "AXWindowCreated",
        "AXCreated",
        "AXUIElementDestroyed",
        "AXLayoutChanged",
        "AXValueChanged",
        "AXTitleChanged",
        "AXWindowMoved",
        "AXWindowResized",
        "AXFocusedWindowChanged",
        // VoiceOver announcement; Notification Center may post one per banner.
        "AXAnnouncementRequested",
    ]

    let processIdentifier: pid_t
    /// Result of each registration (for diagnostics).
    private(set) var registrations: [String: AXError] = [:]

    private let observer: AXObserver
    private let applicationElement: AXUIElement
    private let box: CallbackBox

    /// Holds the Swift handler for the C callback (passed as `refcon`).
    private final class CallbackBox {
        let handler: @MainActor (String) -> Void
        init(handler: @escaping @MainActor (String) -> Void) { self.handler = handler }
    }

    /// Returns `nil` if the observer cannot be created (e.g. no permission).
    init?(processIdentifier: pid_t, handler: @escaping @MainActor (String) -> Void) {
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(refcon).takeUnretainedValue()
            let name = notification as String
            // Added to the main run loop below, so we are on the main thread.
            MainActor.assumeIsolated { box.handler(name) }
        }
        let error = AXObserverCreate(processIdentifier, callback, &created)
        guard error == .success, let created else {
            Log.accessibility.error("AXObserverCreate failed: \(error.rawValue)")
            return nil
        }
        self.processIdentifier = processIdentifier
        self.observer = created
        self.applicationElement = AXUIElementCreateApplication(processIdentifier)
        self.box = CallbackBox(handler: handler)
        AXUIElementSetMessagingTimeout(applicationElement, AXSnapshotter.messagingTimeout)
    }

    /// Registers for notifications and attaches to the main run loop.
    /// Returns `true` if at least one registration succeeded.
    @discardableResult
    func start() -> Bool {
        let refcon = Unmanaged.passUnretained(box).toOpaque()
        for name in Self.notifications {
            registrations[name] = AXObserverAddNotification(observer, applicationElement, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        let succeeded = registrations.filter { $0.value == .success }.keys.sorted()
        let failed = registrations.filter { $0.value != .success }.map { "\($0.key)=\($0.value.rawValue)" }.sorted()
        Log.accessibility.info("AXObserver pid \(self.processIdentifier): ok=\(succeeded.joined(separator: ","), privacy: .public) failed=\(failed.joined(separator: ","), privacy: .public)")
        return !succeeded.isEmpty
    }

    func invalidate() {
        for (name, result) in registrations where result == .success {
            AXObserverRemoveNotification(observer, applicationElement, name as CFString)
        }
        registrations.removeAll()
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
}
