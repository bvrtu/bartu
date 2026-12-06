import Foundation
import Testing
@testable import BartuKit

@Suite("Deduplication")
struct NotificationDeduplicatorTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 1000)
    let fingerprint = NotificationFingerprint(appName: "WhatsApp", title: "Ayşe", subtitle: nil, body: "Neredesin?")

    @Test func firstSightingIsNew() {
        let dedup = DedupBox(NotificationDeduplicator(ttl: 10))
        #expect(dedup.observe(fingerprint, at: t0))
    }

    @Test func repeatedCallbacksAreNotNew() {
        let dedup = DedupBox(NotificationDeduplicator(ttl: 10))
        #expect(dedup.observe(fingerprint, at: t0))
        #expect(!dedup.observe(fingerprint, at: t0))
        #expect(!dedup.observe(fingerprint, at: t0.addingTimeInterval(0.2)))
    }

    @Test func stillVisibleBannerStaysSeenBeyondTTL() {
        // Each scan refreshes "last seen", so a banner visible for longer than
        // the TTL is never reported twice.
        let dedup = DedupBox(NotificationDeduplicator(ttl: 10))
        #expect(dedup.observe(fingerprint, at: t0))
        for second in stride(from: 2.0, through: 30.0, by: 2.0) {
            #expect(!dedup.observe(fingerprint, at: t0.addingTimeInterval(second)))
        }
    }

    @Test func sameTextAfterTTLIsNewAgain() {
        let dedup = DedupBox(NotificationDeduplicator(ttl: 10))
        #expect(dedup.observe(fingerprint, at: t0))
        #expect(dedup.observe(fingerprint, at: t0.addingTimeInterval(10.5)))
    }

    @Test func differentBodyIsNew() {
        let dedup = DedupBox(NotificationDeduplicator(ttl: 10))
        #expect(dedup.observe(fingerprint, at: t0))
        let other = NotificationFingerprint(appName: "WhatsApp", title: "Ayşe", subtitle: nil, body: "Geliyor musun?")
        #expect(dedup.observe(other, at: t0))
    }

    @Test func fingerprintIgnoresCaseWhitespaceAndInvisibleCharacters() {
        let a = NotificationFingerprint(appName: "WhatsApp", title: "\u{2068}Ayşe\u{2069}", subtitle: nil, body: "  Neredesin?  ")
        let b = NotificationFingerprint(appName: "whatsapp", title: "Ayşe", subtitle: nil, body: "Neredesin?")
        #expect(a == b)
    }

    @Test func fingerprintDistinguishesFieldBoundaries() {
        let a = NotificationFingerprint(appName: "App", title: "a b", subtitle: nil, body: "c")
        let b = NotificationFingerprint(appName: "App", title: "a", subtitle: nil, body: "b c")
        #expect(a != b)
    }

    @Test func pruneDropsExpiredEntries() {
        let dedup = DedupBox(NotificationDeduplicator(ttl: 10))
        _ = dedup.observe(fingerprint, at: t0)
        dedup.prune(now: t0.addingTimeInterval(11))
        #expect(dedup.count == 0)
    }

    @Test func capacityIsBounded() {
        let dedup = DedupBox(NotificationDeduplicator(ttl: 1000, capacity: 5))
        for index in 0..<50 {
            _ = dedup.observe(NotificationFingerprint(appName: "A", title: "\(index)", subtitle: nil, body: nil), at: t0.addingTimeInterval(Double(index)))
        }
        #expect(dedup.count <= 5)
    }
}
