import Foundation
import Observation

enum RemoteMatchConfidence: String, Sendable {
    /// Title and body of a delivered record equal the banner's.
    case exact
    /// The only app whose delivered list changed at that moment, and the
    /// banner's app name agrees with the app's known identity.
    case high
    /// Timing alone (single candidate). Must be verified before use.
    case timing
}

struct RemoteIdentityMatch: Equatable, Sendable {
    let bundleIdentifier: String
    let confidence: RemoteMatchConfidence
}

struct RemoteMatchCandidate: Sendable {
    let identity: RemoteAppIdentity
    /// Modification date of the app's `DeliveredNotifications.plist`.
    let deliveredModifiedAt: Date?
    let records: [RemoteDeliveredRecord]
}

/// Correlates a banner captured through Accessibility with a mirrored app
/// in the remote notification store. Pure.
enum RemoteIdentityMatcher {
    /// Delivery file write relative to the Accessibility capture.
    static let timingWindow: ClosedRange<TimeInterval> = -8...3

    static func match(
        candidates: [RemoteMatchCandidate],
        appName: String?,
        title: String?,
        body: String?,
        capturedAt: Date
    ) -> RemoteIdentityMatch? {
        // 1. Content: a delivered record with the same title and body.
        let wantedTitle = NotificationTextNormalizer.fingerprintComponent(title)
        let wantedBody = NotificationTextNormalizer.fingerprintComponent(body)
        if !(wantedTitle.isEmpty && wantedBody.isEmpty) {
            let byContent = candidates.filter { candidate in
                candidate.records.contains { record in
                    NotificationTextNormalizer.fingerprintComponent(record.title) == wantedTitle
                        && NotificationTextNormalizer.fingerprintComponent(record.body) == wantedBody
                        && (record.date.map { abs($0.timeIntervalSince(capturedAt)) < 120 } ?? true)
                }
            }
            let bundles = Set(byContent.map(\.identity.bundleIdentifier))
            if bundles.count == 1, let bundle = bundles.first {
                return RemoteIdentityMatch(bundleIdentifier: bundle, confidence: .exact)
            }
            if bundles.count > 1 { return nil } // same text in two apps: ambiguous
        }

        // 2. Timing: which app's delivered list was written just now?
        let recent = candidates.filter { candidate in
            guard let modified = candidate.deliveredModifiedAt else { return false }
            return timingWindow.contains(modified.timeIntervalSince(capturedAt))
        }
        if let known = KnownAppIdentity.match(appName: appName, bundleIdentifier: nil) {
            let agreeing = recent.filter { known.bundleIdentifiers.contains($0.identity.bundleIdentifier) }
            if agreeing.count == 1 {
                return RemoteIdentityMatch(bundleIdentifier: agreeing[0].identity.bundleIdentifier, confidence: .high)
            }
        }
        if recent.count == 1 {
            return RemoteIdentityMatch(bundleIdentifier: recent[0].identity.bundleIdentifier, confidence: .timing)
        }
        return nil
    }
}

/// Optional source of *real* iOS bundle identifiers for mirrored
/// notifications, read from the iPhone Mirroring notification store.
///
/// - Off unless the user turns on *Enhanced iPhone App Identification*
///   (`isEnabled`): then nothing is read at all.
/// - On macOS 27 the store is protected: without Full Disk Access reads fail
///   with EPERM (`NSCocoaErrorDomain 257 / NSPOSIXErrorDomain 1`), silently —
///   no dialog. This provider never asks for access; it only reports
///   `.permissionRequired`. Once the user grants Full Disk Access it starts
///   working on the next probe.
/// - Read only; never written.
@MainActor
@Observable
final class RemoteNotificationIdentityProvider {
    private(set) var availability: RemoteNotificationStore.Availability = .unavailable("not probed yet")
    private(set) var knownApps: [RemoteAppIdentity] = []
    /// Every mirrored iOS bundle id the store lists (Library + SectionSettings).
    private(set) var catalogBundleIdentifiers: Set<String> = []
    private(set) var lastMatchSummary: String?
    /// The user's opt-in (Settings › Notifications).
    @ObservationIgnored var isEnabled: () -> Bool = { false }

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var lastProbe: Date?

    init(directory: URL = RemoteNotificationStore.directory) {
        self.directory = directory
    }

    /// Re-checks access (cheap; rate-limited to once a minute unless forced).
    func refreshAvailability(force: Bool = false) async {
        guard isEnabled() else {
            availability = .unavailable("off (Enhanced iPhone App Identification)")
            knownApps = []
            catalogBundleIdentifiers = []
            return
        }
        if !force, let lastProbe, Date().timeIntervalSince(lastProbe) < 60 { return }
        lastProbe = Date()
        let directory = directory
        let (availability, apps, catalog) = await Task.detached(priority: .utility) {
            let availability = RemoteNotificationStore.probe(directory: directory)
            guard availability == .available else { return (availability, [RemoteAppIdentity](), Set<String>()) }
            let apps = (try? RemoteNotificationStore.loadLibrary(directory: directory)) ?? []
            let catalog = (try? MirroredAppCatalog.load(directory: directory)) ?? Set(apps.map(\.bundleIdentifier))
            return (availability, apps, catalog)
        }.value
        catalogBundleIdentifiers = catalog
        if availability != self.availability {
            Log.accessibility.notice("[RemoteNotifications] readable=\(availability == .available) \(availability.label, privacy: .public)")
        }
        self.availability = availability
        knownApps = apps
    }

    /// Which iOS app posted this banner? `nil` unless the store is readable
    /// and the evidence is unambiguous.
    func identify(appName: String?, title: String?, body: String?, capturedAt: Date) async -> RemoteIdentityMatch? {
        await refreshAvailability()
        guard availability == .available, !knownApps.isEmpty else { return nil }
        let apps = knownApps
        let directory = directory
        let candidates = await Task.detached(priority: .userInitiated) {
            apps.compactMap { identity -> RemoteMatchCandidate? in
                guard let storage = identity.storageIdentifier else { return nil }
                let modified = RemoteNotificationStore.deliveredModificationDate(storageIdentifier: storage, in: directory)
                // Only decode lists that changed recently (cheap and keeps content out of memory).
                let isRecent = modified.map { abs($0.timeIntervalSince(capturedAt)) < 30 } ?? false
                return RemoteMatchCandidate(
                    identity: identity,
                    deliveredModifiedAt: modified,
                    records: isRecent ? RemoteNotificationStore.deliveredRecords(storageIdentifier: storage, in: directory) : []
                )
            }
        }.value
        let match = RemoteIdentityMatcher.match(
            candidates: candidates, appName: appName, title: title, body: body, capturedAt: capturedAt
        )
        let summary = "[RemoteIdentity] AX app: \(appName ?? "-") matched: \(match?.bundleIdentifier ?? "none") confidence: \(match?.confidence.rawValue ?? "-")"
        lastMatchSummary = summary
        Log.accessibility.info("\(summary, privacy: .public)")
        return match
    }

    /// Mirrored apps, most recently notifying first (for cache prewarming).
    func recentBundleIdentifiers(limit: Int) async -> [String] {
        await refreshAvailability()
        guard availability == .available else { return [] }
        let apps = knownApps
        let directory = directory
        return await Task.detached(priority: .utility) {
            apps.compactMap { app -> (String, Date)? in
                guard let storage = app.storageIdentifier,
                      let date = RemoteNotificationStore.deliveredModificationDate(storageIdentifier: storage, in: directory) else { return nil }
                return (app.bundleIdentifier, date)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
        }.value
    }
}
