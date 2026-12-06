import CoreGraphics
import Foundation

/// A notification extracted from Notification Center's accessibility tree.
struct ParsedNotification: Equatable, Sendable {
    enum Strategy: String, Sendable {
        /// Found via an AX subrole mentioning "notification"
        /// (e.g. `AXNotificationCenterBanner` on macOS 13–15).
        case subrole
        /// Found via the structural fallback (banner-sized group with text).
        case structure
    }

    var appName: String?
    var title: String?
    var subtitle: String?
    var body: String?
    /// Notification Center exposed something explicitly mentioning an iPhone.
    var hasIPhoneEvidence: Bool
    var strategy: Strategy
    var frame: CGRect?
    var handle: AXElementHandle?

    var fingerprint: NotificationFingerprint {
        NotificationFingerprint(appName: appName, title: title, subtitle: subtitle, body: body)
    }

    static func == (lhs: ParsedNotification, rhs: ParsedNotification) -> Bool {
        lhs.appName == rhs.appName && lhs.title == rhs.title && lhs.subtitle == rhs.subtitle
            && lhs.body == rhs.body && lhs.hasIPhoneEvidence == rhs.hasIPhoneEvidence
            && lhs.strategy == rhs.strategy && lhs.frame == rhs.frame
    }
}

struct NotificationParseResult: Equatable, Sendable {
    /// Banners that are candidates for presentation.
    var banners: [ParsedNotification] = []
    /// Notifications found in the open Notification Center panel (history).
    /// Never presented, but marked as seen.
    var history: [ParsedNotification] = []
    var isNotificationCenterPanelOpen: Bool { !history.isEmpty || panelWindowCount > 0 }
    var panelWindowCount = 0
    var windowCount = 0
}

/// Turns an `AXApplicationSnapshot` of Notification Center into notifications.
///
/// Pure and heuristic by design. It never relies on child indices; instead it
/// looks at roles, subroles, identifiers, descriptions and frames, in order
/// of reliability:
///
/// 1. **Candidates.** Deepest elements whose subrole mentions
///    "notification" and that contain text. If none exist (Apple renamed
///    subroles), a structural fallback finds banner-sized groups with text.
/// 2. **Fields.** Static texts whose AXIdentifier names their role
///    ("title", "subtitle", "body", ...) are mapped directly. Otherwise
///    texts are mapped by order: title, [subtitle], body.
/// 3. **App name.** Identifier "app…"/"header…", the element's AXTitle, the
///    part of its AXDescription that isn't one of the texts, an icon's
///    description, then nearby ancestors.
/// 4. **Widgets are never notifications.** Desktop / Notification Center
///    widgets live in the same process (`widget-local:…` identifiers,
///    role description "widget" / "araç takımı"). Their subtrees are pruned
///    before anything else. Widgets say nothing about whether the
///    Notification Center panel is open: on macOS 27 the *banner* window
///    itself contains an empty `widgets-overlay-view` group.
/// 5. **Panel detection.** Only explicit history-list subroles mark a window
///    as the open Notification Center panel. (Unverified on macOS 27 — the
///    source additionally treats large bursts of unseen notifications as a
///    history reveal.)
///
/// Real macOS 27 (26A428) banner, from a dump on the development Mac:
///
///     AXWindow [AXSystemDialog] "Notification Center"   (0,0 1512×982, full screen)
///       AXGroup [AXHostingView]
///         AXGroup › AXScrollArea
///           AXGroup [AXNotificationCenterBanner] id=<UUID>
///               desc="Betik Düzenleyici, Ayşe, <subtitle>, Neredesin?"
///               actions=[AXPress, Name:Ayrıntıları Göster, Name:Göster, Name:Kapat]
///             AXStaticText id="title" / id="subtitle" / id="body"
///         AXGroup id="widgets-overlay-view" (0×0)
///
/// Configuration keywords are lowercased substrings; subroles and
/// identifiers are not localized, which keeps this language-independent.
struct NotificationParser: Sendable {
    struct Configuration: Sendable {
        var notificationSubroleKeywords = ["notification"]
        /// Identifier prefixes of widget hosts (`widget-local:com.apple.clock:…`).
        var widgetIdentifierPrefixes = ["widget-local:"]
        /// Localized AXRoleDescription values of widget hosts (en, tr).
        var widgetRoleDescriptions: Set<String> = ["widget", "araç takımı"]
        /// Subroles that only exist in the open Notification Center list.
        var historyListSubroles: Set<String> = ["AXNotificationListItems", "AXShowHistoryButton"]
        /// The structural fallback needs at least this many texts (title + body);
        /// a lone text (a clock, a battery label) is not a notification.
        var structuralMinimumTexts = 2
        var titleIdentifierKeywords = ["title"]
        var subtitleIdentifierKeywords = ["subtitle"]
        var bodyIdentifierKeywords = ["body", "message", "informative"]
        var appIdentifierKeywords = ["appname", "app-name", "app_name", "application", "header"]
        var ignoredIdentifierKeywords = ["date", "time"]
        var textRoles: Set<String> = [AXName.staticTextRole, AXName.headingRole]
        /// Subtrees of these roles are controls (Close, Options, Reply...).
        var controlRoles: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXTextField", "AXTextArea", "AXCheckBox"]
        var minimumBannerSize = CGSize(width: 150, height: 24)
        var maximumBannerSize = CGSize(width: 1200, height: 700)
        var maximumAppNameLength = 48
        var iPhoneKeyword = "iphone"
        /// Interruption-level labels that are never app names or content.
        var bannerLabels: BannerLabelCatalog = .system
    }

    var configuration = Configuration()

    func parse(_ snapshot: AXApplicationSnapshot) -> NotificationParseResult {
        var result = NotificationParseResult()
        for window in snapshot.windows {
            result.windowCount += 1
            // Widget windows prune to nothing; banner windows lose only their
            // (empty) widget overlay.
            guard let content = prunedOfWidgets(window) else { continue }
            let notifications = candidates(in: content).compactMap {
                extract(from: $0.node, ancestors: $0.ancestors, strategy: $0.strategy)
            }
            if isHistoryPanel(content) {
                result.panelWindowCount += 1
                result.history.append(contentsOf: notifications)
            } else {
                result.banners.append(contentsOf: notifications)
            }
        }
        return result
    }

    // MARK: - Widgets

    /// True for the host element of a desktop / Notification Center widget.
    func isWidget(_ node: AXNodeSnapshot) -> Bool {
        if let identifier = node.identifier,
           configuration.widgetIdentifierPrefixes.contains(where: { identifier.hasPrefix($0) }) {
            return true
        }
        if let roleDescription = node.roleDescription?.lowercased(),
           configuration.widgetRoleDescriptions.contains(roleDescription) {
            return true
        }
        return false
    }

    /// The node without any widget subtrees; `nil` if nothing else remains
    /// (e.g. a window that only hosts a widget).
    func prunedOfWidgets(_ node: AXNodeSnapshot) -> AXNodeSnapshot? {
        if isWidget(node) { return nil }
        guard !node.children.isEmpty else { return node }
        var copy = node
        copy.children = node.children.compactMap(prunedOfWidgets)
        // A container whose only content was widgets (e.g. the AXHostingView
        // wrapping a widget) is dropped too.
        if copy.children.isEmpty, containsWidget(node) { return nil }
        return copy
    }

    private func containsWidget(_ node: AXNodeSnapshot) -> Bool {
        var found = false
        node.forEachNode { if !found, isWidget($0) { found = true } }
        return found
    }

    // MARK: - Panel detection

    func isHistoryPanel(_ window: AXNodeSnapshot) -> Bool {
        var found = false
        window.forEachNode { node in
            if !found, let subrole = node.subrole, configuration.historyListSubroles.contains(subrole) {
                found = true
            }
        }
        return found
    }

    // MARK: - Candidates

    struct Candidate {
        let node: AXNodeSnapshot
        let ancestors: [AXNodeSnapshot]
        let strategy: ParsedNotification.Strategy
    }

    func candidates(in window: AXNodeSnapshot) -> [Candidate] {
        let bySubrole = subroleCandidates(window, ancestors: [])
        if !bySubrole.isEmpty { return bySubrole }
        return structuralCandidates(window, ancestors: [])
    }

    private func isNotificationSubrole(_ node: AXNodeSnapshot) -> Bool {
        guard let subrole = node.subrole?.lowercased() else { return false }
        return configuration.notificationSubroleKeywords.contains { subrole.contains($0) }
    }

    /// Deepest nodes with a notification subrole that contain text.
    private func subroleCandidates(_ node: AXNodeSnapshot, ancestors: [AXNodeSnapshot]) -> [Candidate] {
        let path = ancestors + [node]
        let inner = node.children.flatMap { subroleCandidates($0, ancestors: path) }
        if !inner.isEmpty { return inner }
        if isNotificationSubrole(node), !textNodes(in: node).isEmpty {
            return [Candidate(node: node, ancestors: ancestors, strategy: .subrole)]
        }
        return []
    }

    /// Fallback when no subrole matches: walk down through wrappers and lists
    /// to the outermost banner-sized group that isn't itself a list.
    private func structuralCandidates(_ node: AXNodeSnapshot, ancestors: [AXNodeSnapshot]) -> [Candidate] {
        let path = ancestors + [node]
        let isWindow = node.role == AXName.windowRole
        let minimumTexts = configuration.structuralMinimumTexts
        if !isWindow, isBannerShaped(node), textNodes(in: node).count >= minimumTexts {
            let bannerChildren = node.children.filter { isBannerShaped($0) && textNodes(in: $0).count >= minimumTexts }
            if bannerChildren.count >= 2 {
                // A list of banners (stack).
                return node.children.flatMap { structuralCandidates($0, ancestors: path) }
            }
            if bannerChildren.count == 1, let only = bannerChildren.first, sameSize(only.frame, node.frame) {
                // A wrapper around the real banner.
                return structuralCandidates(only, ancestors: path)
            }
            return [Candidate(node: node, ancestors: ancestors, strategy: .structure)]
        }
        return node.children.flatMap { structuralCandidates($0, ancestors: path) }
    }

    private func isBannerShaped(_ node: AXNodeSnapshot) -> Bool {
        guard node.role == AXName.groupRole || node.role == nil else { return false }
        guard let frame = node.frame else { return true }
        return frame.width >= configuration.minimumBannerSize.width
            && frame.height >= configuration.minimumBannerSize.height
            && frame.width <= configuration.maximumBannerSize.width
            && frame.height <= configuration.maximumBannerSize.height
    }

    private func sameSize(_ a: CGRect?, _ b: CGRect?) -> Bool {
        guard let a, let b else { return true }
        return abs(a.width - b.width) <= 4 && abs(a.height - b.height) <= 4
    }

    // MARK: - Extraction

    struct TextNode {
        let text: String
        let identifier: String?
    }

    /// Visible texts of an element in reading order, skipping controls.
    func textNodes(in node: AXNodeSnapshot) -> [TextNode] {
        var result: [TextNode] = []
        collectTexts(node, into: &result)
        return result
    }

    private func collectTexts(_ node: AXNodeSnapshot, into result: inout [TextNode]) {
        if let role = node.role, configuration.controlRoles.contains(role) { return }
        if let role = node.role, configuration.textRoles.contains(role) {
            let raw = node.value ?? node.title ?? node.description
            if let text = NotificationTextNormalizer.clean(raw), result.last?.text != text,
               !configuration.bannerLabels.isLabel(text) {
                result.append(TextNode(text: text, identifier: node.identifier))
            }
        }
        for child in node.children {
            collectTexts(child, into: &result)
        }
    }

    func extract(from node: AXNodeSnapshot, ancestors: [AXNodeSnapshot], strategy: ParsedNotification.Strategy) -> ParsedNotification? {
        var texts = textNodes(in: node)
        var title: String?
        var subtitle: String?
        var bodyParts: [String] = []
        var identifiedAppName: String?
        var unassigned: [String] = []
        var usedIdentifiers = false

        for text in texts {
            guard let identifier = text.identifier?.lowercased(), !identifier.isEmpty else {
                unassigned.append(text.text)
                continue
            }
            if matches(identifier, configuration.subtitleIdentifierKeywords) {
                subtitle = subtitle ?? text.text
                usedIdentifiers = true
            } else if matches(identifier, configuration.appIdentifierKeywords) {
                identifiedAppName = identifiedAppName ?? text.text
                usedIdentifiers = true
            } else if matches(identifier, configuration.titleIdentifierKeywords) {
                title = title ?? text.text
                usedIdentifiers = true
            } else if matches(identifier, configuration.bodyIdentifierKeywords) {
                bodyParts.append(text.text)
                usedIdentifiers = true
            } else if matches(identifier, configuration.ignoredIdentifierKeywords) {
                usedIdentifiers = true
            } else {
                unassigned.append(text.text)
            }
        }

        let allTexts = texts.map(\.text)
        var appName = identifiedAppName ?? inferAppName(for: node, ancestors: ancestors, texts: allTexts)

        if usedIdentifiers {
            // Trust identifiers; leftovers are body text if there is none.
            if bodyParts.isEmpty { bodyParts = unassigned.filter { $0 != title && $0 != subtitle } }
        } else {
            // Positional mapping. If the banner's own AXTitle repeats the first
            // text, that text is an app-name header, not the title.
            if texts.count > 1, let groupTitle = NotificationTextNormalizer.clean(node.title),
               groupTitle.caseInsensitiveCompare(texts[0].text) == .orderedSame {
                appName = groupTitle
                texts.removeFirst()
            }
            let ordered = texts.map(\.text)
            switch ordered.count {
            case 0:
                break
            case 1:
                bodyParts = ordered
            case 2:
                title = ordered[0]
                bodyParts = [ordered[1]]
            default:
                title = ordered[0]
                subtitle = ordered[1]
                bodyParts = Array(ordered[2...])
            }
        }

        let body = bodyParts.isEmpty ? nil : bodyParts.joined(separator: "\n")
        guard title != nil || body != nil else { return nil }

        // An app name identical to the title is ambiguous (e.g. an app that
        // titles its notifications with its own name) — keep it, it is still
        // the best information we have.
        if let name = appName, name.count > configuration.maximumAppNameLength { appName = nil }

        return ParsedNotification(
            appName: appName,
            title: title,
            subtitle: subtitle,
            body: body,
            hasIPhoneEvidence: hasIPhoneEvidence(in: node, texts: allTexts),
            strategy: strategy,
            frame: node.frame,
            handle: node.handle
        )
    }

    private func matches(_ identifier: String, _ keywords: [String]) -> Bool {
        keywords.contains { identifier.contains($0) }
    }

    // MARK: - App name

    func inferAppName(for node: AXNodeSnapshot, ancestors: [AXNodeSnapshot], texts: [String]) -> String? {
        if let title = usableName(node.title, texts: texts) { return title }
        // Notification Center's combined description is "App, Title, Body":
        // whatever precedes the visible texts is the app — even when it
        // equals the title (apps that title notifications with their own
        // name, e.g. "Mackolik, Mackolik, Gol!").
        if let name = leadingName(in: node.description, texts: texts) { return name }
        if let name = leadingToken(in: node.description, texts: texts) { return name }

        // Icon description (some versions label the app icon with the app name).
        var iconName: String?
        node.forEachNode { child in
            guard iconName == nil, child.role == AXName.imageRole else { return }
            iconName = usableName(child.description, texts: texts) ?? usableName(child.title, texts: texts)
        }
        if let iconName { return iconName }

        // Nearby ancestors (a stack/group header), never the window itself.
        for ancestor in ancestors.reversed().prefix(2) where ancestor.role != AXName.windowRole {
            if let name = usableName(ancestor.title, texts: texts)
                ?? firstForeignToken(in: ancestor.description, texts: texts) {
                return name
            }
        }
        return nil
    }

    /// Separators Notification Center uses when it concatenates fields into
    /// one AXDescription ("WhatsApp, Ayşe, Neredesin?").
    private static let descriptionSeparators = CharacterSet(charactersIn: ",،，、\n")

    /// Tokens of a combined description after removing every visible text
    /// from it. "WhatsApp, Ayşe, Merhaba, nasılsın" with texts
    /// ["Ayşe", "Merhaba, nasılsın"] → ["WhatsApp"].
    func foreignTokens(in description: String?, texts: [String]) -> [String] {
        guard var remainder = NotificationTextNormalizer.clean(description) else { return [] }
        // Longest first, so a title that also occurs inside the body can't
        // break the body's match.
        for text in texts.sorted(by: { $0.count > $1.count }) {
            remainder = remainder.replacingOccurrences(of: text, with: "\n")
            let singleLine = text.replacingOccurrences(of: "\n", with: " ")
            if singleLine != text {
                remainder = remainder.replacingOccurrences(of: singleLine, with: "\n")
            }
        }
        let lowercasedTexts = Set(texts.map { $0.lowercased() })
        return remainder.components(separatedBy: Self.descriptionSeparators)
            .compactMap { NotificationTextNormalizer.clean($0) }
            .filter { !lowercasedTexts.contains($0.lowercased()) }
    }

    /// The part of a combined description before the visible texts begin:
    /// "Mackolik, Mackolik, Gol!" with texts ["Mackolik", "Gol!"] →
    /// "Mackolik". nil when the description starts with the texts (no app
    /// name in it). Leading interruption labels are skipped.
    func leadingName(in description: String?, texts: [String]) -> String? {
        guard let description = NotificationTextNormalizer.clean(description), let first = texts.first else { return nil }
        let separators = Self.descriptionSeparators.union(.whitespaces)
        var searchStart = description.startIndex
        while let range = description.range(of: first, range: searchStart..<description.endIndex) {
            defer { searchStart = range.upperBound }
            guard range.lowerBound > description.startIndex else { continue }
            // Must follow a separator: the text starts a new field.
            let before = description[description.index(before: range.lowerBound)]
            guard before.unicodeScalars.allSatisfy(separators.contains) else { continue }
            let prefix = String(description[..<range.lowerBound])
            let tokens = prefix.components(separatedBy: Self.descriptionSeparators)
                .compactMap { NotificationTextNormalizer.clean($0) }
                .filter { !configuration.bannerLabels.isLabel($0) }
            // Only a label before this occurrence: the name comes later.
            guard let name = tokens.last else { continue }
            return appNameCandidate(name)
        }
        return nil
    }

    /// Notification Center's description always starts with the app
    /// ("App, content…, stacked, from iPhone"). When the visible texts can't
    /// be located in it (truncated on screen, summarised), only that first
    /// field may be the app — never a later one, which would be a fragment
    /// of the message. It may equal the title (apps titling notifications
    /// with their own name) only when the description holds more than the
    /// visible texts; "Ayşe, Neredesin?" names no app.
    func leadingToken(in description: String?, texts: [String]) -> String? {
        guard let cleaned = NotificationTextNormalizer.clean(description) else { return nil }
        let fields = cleaned.components(separatedBy: Self.descriptionSeparators)
            .compactMap { NotificationTextNormalizer.clean($0) }
            .filter { !configuration.bannerLabels.isLabel($0) }
        guard let first = fields.first else { return nil }
        if let name = usableName(first, texts: texts) {
            // A field that merely starts a visible text is the message itself.
            let isFragment = texts.contains { $0.count > first.count && $0.hasPrefix(first) }
            return isFragment ? nil : name
        }
        let leftovers = foreignTokens(in: cleaned, texts: texts).filter { !configuration.bannerLabels.isLabel($0) }
        guard texts.first?.caseInsensitiveCompare(first) == .orderedSame, !leftovers.isEmpty else { return nil }
        return appNameCandidate(first)
    }

    /// Like `usableName`, but the name may equal a visible text.
    private func appNameCandidate(_ candidate: String) -> String? {
        guard let name = NotificationTextNormalizer.clean(candidate),
              name.count <= configuration.maximumAppNameLength,
              !name.contains("\n"),
              !name.lowercased().contains(configuration.iPhoneKeyword),
              !configuration.bannerLabels.isLabel(name) else { return nil }
        return name
    }

    private func firstForeignToken(in description: String?, texts: [String]) -> String? {
        foreignTokens(in: description, texts: texts).lazy.compactMap { usableName($0, texts: texts) }.first
    }

    private func usableName(_ candidate: String?, texts: [String]) -> String? {
        guard let name = NotificationTextNormalizer.clean(candidate),
              name.count <= configuration.maximumAppNameLength,
              !name.contains("\n"),
              !name.lowercased().contains(configuration.iPhoneKeyword),
              // "TIME SENSITIVE" / "ZAMANA DUYARLI" etc. precede the app name.
              !configuration.bannerLabels.isLabel(name),
              !texts.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return name
    }

    // MARK: - Origin

    /// True only when an element *other than the notification's own text*
    /// mentions an iPhone (e.g. an "iPhone" badge on the icon, or a
    /// description token). Message text mentioning an iPhone doesn't count.
    func hasIPhoneEvidence(in node: AXNodeSnapshot, texts: [String]) -> Bool {
        let keyword = configuration.iPhoneKeyword
        let lowercasedTexts = Set(texts.map { $0.lowercased() })
        var found = false
        node.forEachNode { child in
            guard !found else { return }
            if let role = child.role, configuration.textRoles.contains(role) { return }
            var fields = [child.identifier, child.roleDescription, child.title]
                .compactMap { NotificationTextNormalizer.clean($0)?.lowercased() }
                .filter { !lowercasedTexts.contains($0) }
            fields += foreignTokens(in: child.description, texts: texts).map { $0.lowercased() }
            found = fields.contains { $0.contains(keyword) }
        }
        return found
    }
}
