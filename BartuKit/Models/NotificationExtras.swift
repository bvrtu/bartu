@preconcurrency import ApplicationServices
import Foundation

/// An action the *app* attached to its banner (e.g. "Reply", "Mark as
/// Read"), discovered through Accessibility. Performing it presses the
/// same action on the native banner — nothing is simulated. Only offered
/// while that banner still exists; system actions (Close, Clear, Show,
/// Show Details, Options) are never offered, so nothing is ever cleared
/// from Notification Center history.
struct NotificationAction: Equatable, Identifiable, Sendable {
    let title: String
    /// The AX action name ("Name:Reply\nTarget:0x0\nSelector:(null)").
    let rawName: String
    let banner: AXElementHandle
    var id: String { rawName }
}

enum NotificationActionCatalog {
    /// Notification Center's own actions, in every localization macOS ships.
    static let systemKeys = ["Close", "Clear", "Show Details", "Show", "Options"]

    static let systemTitles: Set<String> = {
        var titles = Set(systemKeys.map(normalize))
        if let table = NSDictionary(contentsOf: BannerLabelCatalog.notificationCenterTable) as? [String: [String: Any]] {
            for localization in table.values {
                for key in systemKeys {
                    if let value = localization[key] as? String { titles.insert(normalize(value)) }
                }
            }
        }
        return titles.union(AccessibilityBannerCloser.closeWords.map(normalize))
    }()

    /// The display title of a named custom action, or nil for standard AX
    /// actions (`AXPress`, `AXShowMenu`, …).
    static func title(fromRaw raw: String) -> String? {
        let firstLine = raw.split(separator: "\n").first.map(String.init) ?? raw
        guard firstLine.hasPrefix("Name:") else { return nil }
        return NotificationTextNormalizer.clean(String(firstLine.dropFirst(5)))
    }

    /// App-provided actions only, in banner order, at most `limit`.
    static func appActions(from rawNames: [String], banner: AXElementHandle, limit: Int = 2,
                           system: Set<String> = systemTitles) -> [NotificationAction] {
        var seen = Set<String>()
        var actions: [NotificationAction] = []
        for raw in rawNames {
            guard let title = title(fromRaw: raw), !title.isEmpty else { continue }
            let key = normalize(title)
            guard !system.contains(key), seen.insert(key).inserted else { continue }
            actions.append(NotificationAction(title: title, rawName: raw, banner: banner))
            if actions.count == limit { break }
        }
        return actions
    }

    static func normalize(_ text: String) -> String {
        BannerLabelCatalog.normalize(text)
    }
}

enum NotificationActionPerformer {
    /// Presses `action` on its banner if the banner still offers it.
    /// Runs off the main thread; the completion reports success.
    static func perform(_ action: NotificationAction, completion: @escaping @MainActor (Bool) -> Void) {
        // The handle is Sendable (a CF object used from one queue at a time).
        let banner = action.banner
        let raw = action.rawName
        DispatchQueue.global(qos: .userInitiated).async {
            let element = banner.element
            var names: CFArray?
            var ok = false
            if AXUIElementCopyActionNames(element, &names) == .success,
               let list = names as? [String], list.contains(raw) {
                ok = AXUIElementPerformAction(element, raw as CFString) == .success
            }
            Task { @MainActor in completion(ok) }
        }
    }

    /// Reads the banner's action names (one AX call).
    static func actionNames(of banner: AXElementHandle) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(banner.element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }
}

/// Links in notification text, detected on this Mac (NSDataDetector).
/// Only web links; shown as their domain unless rich previews are on.
enum NotificationLinks {
    static func detect(in texts: [String?], limit: Int = 2) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var urls: [URL] = []
        for text in texts.compactMap({ $0 }) {
            let range = NSRange(text.startIndex..., in: text)
            for match in detector.matches(in: text, range: range) {
                guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                      url.host != nil, !urls.contains(url) else { continue }
                urls.append(url)
                if urls.count == limit { return urls }
            }
        }
        return urls
    }

    /// "github.com" for "https://www.github.com/a/b" — the full host, so a
    /// look-alike domain can't hide behind a friendly title.
    static func displayDomain(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
