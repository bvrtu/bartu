import Foundation

/// Identity of a notification's *content*: app + title + subtitle + body.
struct NotificationFingerprint: Hashable, Sendable {
    let rawValue: String

    init(appName: String?, title: String?, subtitle: String?, body: String?) {
        rawValue = [appName, title, subtitle, body]
            .map(NotificationTextNormalizer.fingerprintComponent)
            .joined(separator: "\u{1F}")
    }
}

/// Short-TTL "have we seen this already?" cache.
///
/// The same banner is visible across many AX callbacks and scans. Each
/// sighting refreshes its timestamp, so it counts as "seen" while it stays on
/// screen and for `ttl` seconds after it was last seen (i.e. after it
/// closed). A genuinely new message with identical text sent later than that
/// is shown again.
struct NotificationDeduplicator {
    let ttl: TimeInterval
    let capacity: Int
    private(set) var lastSeen: [NotificationFingerprint: Date] = [:]

    init(ttl: TimeInterval = NotchStyle.deduplicationTTL, capacity: Int = 512) {
        self.ttl = ttl
        self.capacity = capacity
    }

    /// Records a sighting. Returns `true` if the fingerprint had not been
    /// seen within the TTL (i.e. the notification is new).
    mutating func observe(_ fingerprint: NotificationFingerprint, at now: Date) -> Bool {
        let isNew = lastSeen[fingerprint].map { now.timeIntervalSince($0) > ttl } ?? true
        lastSeen[fingerprint] = now
        if lastSeen.count > capacity { prune(now: now) }
        return isNew
    }

    /// Drops fingerprints not seen within the TTL.
    mutating func prune(now: Date) {
        lastSeen = lastSeen.filter { now.timeIntervalSince($0.value) <= ttl }
        // Still over capacity (pathological flood): keep the most recent.
        if lastSeen.count > capacity {
            let kept = lastSeen.sorted { $0.value > $1.value }.prefix(capacity)
            lastSeen = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
    }

    mutating func removeAll() {
        lastSeen.removeAll()
    }

    var count: Int { lastSeen.count }
}
