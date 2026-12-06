import AppKit

/// FIFO of notifications waiting for the island, with bounded size and
/// same-sender coalescing.
///
/// Coalescing: when a notification arrives whose `coalescingKey` (app + title,
/// i.e. usually app + sender) matches one already waiting, the waiting entry
/// is updated in place with the newest content and its count incremented. The
/// entry keeps its original position, so ordering stays deterministic.
struct PresentationQueue {
    enum PushResult: Equatable {
        case appended
        case coalesced
        /// Appended, but the queue was full so the oldest entry was dropped.
        case appendedDroppingOldest
    }

    let capacity: Int
    private(set) var items: [CapturedNotification] = []

    init(capacity: Int = NotchStyle.maxQueueSize) {
        precondition(capacity > 0, "Queue capacity must be positive")
        self.capacity = capacity
    }

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }

    @discardableResult
    mutating func push(_ notification: CapturedNotification) -> PushResult {
        if let index = items.firstIndex(where: { $0.coalescingKey == notification.coalescingKey }) {
            items[index] = items[index].merging(notification)
            return .coalesced
        }
        items.append(notification)
        if items.count > capacity {
            items.removeFirst()
            return .appendedDroppingOldest
        }
        return .appended
    }

    mutating func upgradeIcon(applicationKey: String, icon: NSImage, source: AppIconSource, remoteBundleIdentifier: String?, confidence: IdentityConfidence? = nil) {
        for index in items.indices where items[index].applicationKey == applicationKey && source.rank > items[index].iconSource.rank {
            items[index] = items[index].withIcon(icon, source: source, remoteBundleIdentifier: remoteBundleIdentifier, confidence: confidence)
        }
    }

    mutating func popFirst() -> CapturedNotification? {
        items.isEmpty ? nil : items.removeFirst()
    }

    mutating func removeAll() {
        items.removeAll()
    }
}
