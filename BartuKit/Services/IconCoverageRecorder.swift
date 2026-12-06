import Foundation
import Observation

/// Tracks, per source app, whether its notifications got an official icon
/// and — if not — why. Identity metadata only (app name, origin, bundle ids,
/// confidence, icon source); never notification content. In memory only;
/// the DEBUG menu can write it out as a Markdown report.
@MainActor
@Observable
final class IconCoverageRecorder {
    struct Entry: Identifiable, Equatable, Sendable {
        var id: String { key }
        let key: String
        var appName: String
        var origin: NotificationOrigin
        var macBundleIdentifier: String?
        var iosBundleIdentifier: String?
        var confidence: IdentityConfidence
        var iconSource: AppIconSource
        var failure: IconResolutionFailure?
        var notificationCount: Int
        var lastSeen: Date

        var isOfficial: Bool { iconSource.isOfficialArtwork }
    }

    private(set) var entries: [String: Entry] = [:]

    var officialCount: Int { entries.values.filter(\.isOfficial).count }

    /// A notification was shown with this identity / icon.
    func record(_ notification: CapturedNotification, at date: Date = Date()) {
        let key = notification.applicationKey
        var entry = entries[key] ?? Entry(
            key: key, appName: notification.appName, origin: notification.source,
            macBundleIdentifier: notification.bundleIdentifier,
            iosBundleIdentifier: notification.remoteBundleIdentifier,
            confidence: notification.identityConfidence, iconSource: notification.iconSource,
            failure: nil, notificationCount: 0, lastSeen: date
        )
        entry.notificationCount += 1
        entry.lastSeen = date
        entry.origin = notification.source
        entry.macBundleIdentifier = notification.bundleIdentifier ?? entry.macBundleIdentifier
        entry.iosBundleIdentifier = notification.remoteBundleIdentifier ?? entry.iosBundleIdentifier
        if notification.iconSource.rank >= entry.iconSource.rank {
            entry.iconSource = notification.iconSource
            entry.confidence = max(entry.confidence, notification.identityConfidence)
        }
        if entry.isOfficial { entry.failure = nil }
        entries[key] = entry
    }

    /// Official artwork arrived after presentation.
    func recordUpgrade(applicationKey: String, source: AppIconSource, iosBundleIdentifier: String?, confidence: IdentityConfidence) {
        guard var entry = entries[applicationKey], source.rank >= entry.iconSource.rank else { return }
        entry.iconSource = source
        entry.iosBundleIdentifier = iosBundleIdentifier ?? entry.iosBundleIdentifier
        entry.confidence = max(entry.confidence, confidence)
        entry.failure = nil
        entries[applicationKey] = entry
    }

    /// Official artwork could not be resolved, and why.
    func recordFailure(applicationKey: String, reason: IconResolutionFailure) {
        guard var entry = entries[applicationKey], !entry.isOfficial else { return }
        entry.failure = reason
        entries[applicationKey] = entry
    }

    func removeAll() { entries.removeAll() }

    // MARK: - Report

    func markdownReport(title: String = "Icon Coverage Report", generatedAt: Date = Date(), context: [String] = []) -> String {
        let sorted = entries.values.sorted {
            ($0.isOfficial ? 1 : 0, $0.appName.lowercased()) < ($1.isOfficial ? 1 : 0, $1.appName.lowercased())
        }
        let official = sorted.filter(\.isOfficial).count
        var lines = [
            "# \(title)",
            "",
            "Generated: \(ISO8601DateFormatter().string(from: generatedAt))",
            "",
            "**\(official) / \(sorted.count)** sources show official artwork.",
            "",
        ]
        lines += context.map { "- \($0)" }
        if !context.isEmpty { lines.append("") }
        lines += [
            "| App | Origin | Mac bundle | iOS bundle | Confidence | Icon | Official | Why not |",
            "| --- | --- | --- | --- | --- | --- | --- | --- |",
        ]
        for entry in sorted {
            let origin: String
            switch entry.origin {
            case .iPhoneMirroring: origin = "iPhone mirrored"
            case .macApplication: origin = "Mac"
            case .unknown: origin = "unknown"
            }
            lines.append("| \(entry.appName) | \(origin) | \(entry.macBundleIdentifier ?? "—") | \(entry.iosBundleIdentifier ?? "—") | \(entry.confidence) | \(entry.iconSource.rawValue) | \(entry.isOfficial ? "yes" : "no") | \(entry.isOfficial ? "" : entry.failure?.rawValue ?? "pending") |")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
