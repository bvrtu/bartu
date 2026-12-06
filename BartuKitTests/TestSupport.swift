import Foundation
@testable import BartuKit

/// Deterministic scheduler: nothing runs until the test advances time.
@MainActor
final class ManualScheduler: PresentationScheduling {
    private struct Entry {
        let id: Int
        let fireAt: TimeInterval
        let work: ScheduledWork
        let action: @MainActor () -> Void
    }

    private(set) var elapsed: TimeInterval = 0
    private var entries: [Entry] = []
    private var nextID = 0
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    var now: Date { start.addingTimeInterval(elapsed) }

    var pendingCount: Int { entries.filter { !$0.work.isCancelled }.count }

    @discardableResult
    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> ScheduledWork {
        let work = ScheduledWork()
        entries.append(Entry(id: nextID, fireAt: elapsed + max(0, delay), work: work, action: action))
        nextID += 1
        return work
    }

    /// Advances time, running due work in order (including work scheduled by work).
    func advance(by interval: TimeInterval) {
        let target = elapsed + interval
        while let next = entries
            .filter({ !$0.work.isCancelled && $0.fireAt <= target })
            .min(by: { ($0.fireAt, $0.id) < ($1.fireAt, $1.id) }) {
            entries.removeAll { $0.id == next.id }
            elapsed = next.fireAt
            next.action()
        }
        elapsed = target
        entries.removeAll { $0.work.isCancelled }
    }
}

/// Reference wrappers so mutating calls can be used inside `#expect`.
final class DedupBox {
    var value: NotificationDeduplicator
    init(_ value: NotificationDeduplicator) { self.value = value }
    func observe(_ fingerprint: NotificationFingerprint, at date: Date) -> Bool { value.observe(fingerprint, at: date) }
    func prune(now: Date) { value.prune(now: now) }
    var count: Int { value.count }
}

final class QueueBox {
    var value: PresentationQueue
    init(capacity: Int) { value = PresentationQueue(capacity: capacity) }
    @discardableResult
    func push(_ notification: CapturedNotification) -> PresentationQueue.PushResult { value.push(notification) }
    func popFirst() -> CapturedNotification? { value.popFirst() }
    var count: Int { value.count }
    var items: [CapturedNotification] { value.items }
}

func makeNotification(
    app: String = "WhatsApp",
    bundle: String? = "net.whatsapp.WhatsApp",
    title: String? = "Ayşe",
    subtitle: String? = nil,
    body: String? = "Neredesin?",
    origin: NotificationOrigin = .unknown
) -> CapturedNotification {
    CapturedNotification(
        appName: app,
        bundleIdentifier: bundle,
        title: title,
        subtitle: subtitle,
        body: body,
        appIcon: nil,
        receivedAt: Date(timeIntervalSinceReferenceDate: 0),
        source: origin
    )
}

/// Small builders for AX snapshot fixtures.
enum AX {
    static func text(_ value: String, id: String? = nil) -> AXNodeSnapshot {
        AXNodeSnapshot(role: "AXStaticText", value: value, identifier: id)
    }

    static func group(
        subrole: String? = nil,
        title: String? = nil,
        description: String? = nil,
        identifier: String? = nil,
        frame: CGRect? = nil,
        _ children: [AXNodeSnapshot] = []
    ) -> AXNodeSnapshot {
        AXNodeSnapshot(role: "AXGroup", subrole: subrole, title: title, description: description, identifier: identifier, frame: frame, children: children)
    }

    static func button(_ title: String) -> AXNodeSnapshot {
        AXNodeSnapshot(role: "AXButton", title: title)
    }

    static func image(description: String? = nil) -> AXNodeSnapshot {
        AXNodeSnapshot(role: "AXImage", description: description)
    }

    static func window(frame: CGRect? = CGRect(x: 1100, y: 40, width: 380, height: 90), _ children: [AXNodeSnapshot]) -> AXNodeSnapshot {
        AXNodeSnapshot(role: "AXWindow", title: "Notification Center", frame: frame, children: children)
    }

    static func app(_ windows: [AXNodeSnapshot], screens: [CGRect] = [CGRect(x: 0, y: 0, width: 1512, height: 982)]) -> AXApplicationSnapshot {
        AXApplicationSnapshot(
            processIdentifier: 1,
            bundleIdentifier: "com.apple.notificationcenterui",
            capturedAt: Date(timeIntervalSinceReferenceDate: 0),
            operatingSystem: "test",
            screens: screens,
            windows: windows
        )
    }
}
