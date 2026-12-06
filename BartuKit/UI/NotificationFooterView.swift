import LinkPresentation
import Observation
import SwiftUI

/// Opt-in page titles for links in notifications. Off by default: fetching
/// a title contacts the linked website (the notification text itself is
/// never sent anywhere). Titles are kept in memory for this session only.
@MainActor
@Observable
final class LinkPreviewProvider {
    private(set) var titles: [URL: String] = [:]
    @ObservationIgnored var isEnabled: () -> Bool = { false }
    @ObservationIgnored private var requested = Set<URL>()

    func title(for url: URL) -> String? {
        guard isEnabled() else { return nil }
        if !requested.contains(url) { fetch(url) }
        return titles[url]
    }

    private func fetch(_ url: URL) {
        requested.insert(url)
        Self.fetchTitle(url) { [weak self] title in
            Task { @MainActor [weak self] in
                if let title, !title.isEmpty { self?.titles[url] = title }
            }
        }
    }

    /// LinkPresentation calls back on a background queue: the callback is
    /// formed outside the main actor so it isn't main-actor isolated (Swift 6
    /// would trap, as dictation's permission callback once did).
    nonisolated private static func fetchTitle(_ url: URL, completion: @escaping @Sendable (String?) -> Void) {
        let provider = LPMetadataProvider()
        provider.timeout = 4
        provider.shouldFetchSubresources = false
        provider.startFetchingMetadata(for: url) { metadata, _ in
            completion(metadata?.title?.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

/// Expanded notification footer:
///
///     2 min ago · iPhone          [🔗 github.com] [Reply]
///
/// Links show their domain (the whole host); app actions are the banner's
/// own. Nothing here is decorative — every button does what it says.
struct NotificationFooterView: View {
    let notification: CapturedNotification
    var previews: LinkPreviewProvider?
    /// Off when the rows above already show each message's time.
    var showsTime = true
    let onAction: (NotificationAction) -> Void
    let onLink: (URL) -> Void

    var body: some View {
        HStack(spacing: 6) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                IslandMetadataLabel(text: metadata(now: context.date))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            ForEach(notification.links.prefix(1), id: \.self) { url in
                Button { onLink(url) } label: {
                    Label {
                        Text(linkLabel(url))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: NotificationFooterMetrics.linkMaxWidth)
                            .fixedSize(horizontal: true, vertical: false)
                    } icon: {
                        Image(systemName: "link")
                    }
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .padding(.horizontal, 8)
                    .frame(height: NotificationFooterMetrics.height)
                }
                .buttonStyle(IslandSurfaceStyle(kind: .chip))
                .layoutPriority(2)
                .help(url.absoluteString)
                .accessibilityLabel("Open link to \(NotificationLinks.displayDomain(url))")
            }
            ForEach(notification.actions) { action in
                Button { onAction(action) } label: {
                    Text(action.title)
                        .font(IslandTypography.font(IslandTypography.metadata))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: NotificationFooterMetrics.height)
                        .fixedSize()
                }
                .buttonStyle(IslandSurfaceStyle(kind: .capsule))
                .layoutPriority(3)
                .accessibilityHint("Performs this action on the macOS notification")
            }
        }
        .frame(height: NotificationFooterMetrics.height)
    }

    private func linkLabel(_ url: URL) -> String {
        let domain = NotificationLinks.displayDomain(url)
        guard let title = previews?.title(for: url) else { return domain }
        return "\(title) — \(domain)"
    }

    private func metadata(now: Date) -> String {
        var parts = showsTime ? [Self.relative(notification.receivedAt, now: now)] : []
        switch notification.source {
        case .iPhoneMirroring: parts.append("iPhone")
        case .macApplication: parts.append("This Mac")
        default: break
        }
        return parts.joined(separator: " · ")
    }

    static func relative(_ date: Date, now: Date) -> String {
        if now.timeIntervalSince(date) < 45 { return String(localized: "now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// Queued notifications peek out under the island as thin sheets, like a
/// stack of cards — at most two, however long the queue.
struct NotificationStackHint: View {
    let count: Int
    let width: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<min(count, 2), id: \.self) { index in
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8, style: .continuous)
                    .fill(Color(white: index == 0 ? 0.11 : 0.07))
                    .frame(width: max(40, width - 28 - CGFloat(index) * 24), height: 5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}
