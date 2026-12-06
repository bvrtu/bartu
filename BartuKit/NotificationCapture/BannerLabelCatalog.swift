import Foundation

/// Labels Notification Center adds to banners that are *not* part of the
/// notification — interruption levels like "TIME SENSITIVE" (Turkish
/// "ZAMANA DUYARLI"), "<X> CRITICAL", "<X> PRIORITY". They appear in the
/// banner's AXDescription before the app name, so without this catalog the
/// label was taken for the app's name (observed on macOS 27).
///
/// Loaded from macOS's own localization table
/// (`NotificationCenter.app/…/Localizable.loctable`, 43 languages), so no
/// language is hardcoded. English defaults cover the case where the table
/// is missing.
struct BannerLabelCatalog: Sendable, Equatable {
    /// Whole labels, normalized.
    var exact: Set<String>
    /// Labels with a placeholder ("%@ CRITICAL"): normalized prefix/suffix pairs.
    var patterns: [Pattern]

    struct Pattern: Sendable, Equatable {
        let prefix: String
        let suffix: String
    }

    static let keys = ["TIME SENSITIVE", "%@ CRITICAL", "%@ PRIORITY"]

    /// Interruption levels plus the words Notification Center appends to a
    /// banner's description ("…, stacked, from iPhone") and the summary prefix.
    static let englishDefaultValues = ["TIME SENSITIVE", "%@ CRITICAL", "%@ PRIORITY",
                                       "From iPhone", "now", "%@, %@, stacked", "Summary: %@", "Stacked summary: %@"]
    static let englishDefaults = BannerLabelCatalog(values: englishDefaultValues)
    /// Localizable.loctable keys whose values are such labels / formats.
    static let descriptionKeys = ["From iPhone", "now", "%@, %@, stacked", "Summary: %@", "Stacked summary: %@"]

    static let notificationCenterTable = URL(
        fileURLWithPath: "/System/Library/CoreServices/NotificationCenter.app/Contents/Resources/Localizable.loctable"
    )

    /// Catalog for this Mac (all localizations + English defaults).
    static let system: BannerLabelCatalog = load(from: notificationCenterTable) ?? englishDefaults

    init(values: [String]) {
        var exact = Set<String>()
        var patterns: [Pattern] = []
        for value in values {
            let parts = value.components(separatedBy: "%@")
            if parts.count > 2 {
                // A list format ("%@, %@, stacked"): its literal fields are labels.
                for field in value.components(separatedBy: ",") where !field.contains("%@") {
                    let normalized = Self.normalize(field)
                    if !normalized.isEmpty { exact.insert(normalized) }
                }
            } else if parts.count == 2 {
                patterns.append(Pattern(prefix: Self.normalize(parts[0]), suffix: Self.normalize(parts[1])))
            } else {
                exact.insert(Self.normalize(value))
            }
        }
        self.exact = exact
        self.patterns = patterns
    }

    static func load(from url: URL) -> BannerLabelCatalog? {
        guard let table = NSDictionary(contentsOf: url) as? [String: [String: Any]] else { return nil }
        var values = englishDefaultValues
        for localization in table.values {
            for key in keys + descriptionKeys {
                if let value = localization[key] as? String { values.append(value) }
            }
        }
        return BannerLabelCatalog(values: values)
    }

    func isLabel(_ text: String) -> Bool {
        let value = Self.normalize(text)
        guard !value.isEmpty else { return false }
        if exact.contains(value) { return true }
        return patterns.contains { pattern in
            // "%@ CRITICAL": something + " CRITICAL"; require a non-empty placeholder.
            value.count > pattern.prefix.count + pattern.suffix.count
                && value.hasPrefix(pattern.prefix) && value.hasSuffix(pattern.suffix)
                && !(pattern.prefix.isEmpty && pattern.suffix.isEmpty)
        }
    }

    static func normalize(_ text: String) -> String {
        (NotificationTextNormalizer.clean(text) ?? "")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
