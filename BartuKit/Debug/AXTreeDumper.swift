#if DEBUG
import AppKit

/// DEBUG-only: writes Notification Center's accessibility tree to disk so the
/// real hierarchy of *this* macOS version can be inspected and the parser
/// adapted. Each dump produces:
///
/// - `nc-<timestamp>.txt`  — indented, human-readable tree + what the parser found
/// - `nc-<timestamp>.json` — `AXApplicationSnapshot`, loadable as a unit-test fixture
///
/// Files go to `~/Library/Logs/Bartu/AXDumps/`. They contain
/// notification text, never leave the Mac and are never written in release builds.
@MainActor
enum AXTreeDumper {
    struct Dump {
        let textURL: URL
        let jsonURL: URL
        let summary: String
    }

    enum DumpError: LocalizedError {
        case notificationCenterNotRunning
        case capture(AXCaptureError)

        var errorDescription: String? {
            switch self {
            case .notificationCenterNotRunning: "Notification Center is not running."
            case .capture(.apiDisabled): "Accessibility permission is missing."
            case .capture(.unavailable(let code)): "Notification Center did not answer (AX error \(code))."
            }
        }
    }

    static var directory: URL {
        ProductPaths.standard.diagnostics.appendingPathComponent("AXDumps", isDirectory: true)
    }

    /// Captures and writes a full dump of Notification Center right now.
    static func dumpNotificationCenter(snapshotter: AXSnapshotter, reason: String) async throws -> Dump {
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: AccessibilityNotificationSource.notificationCenterBundleIdentifier
        ).first else { throw DumpError.notificationCenterNotRunning }

        let screens = NSScreen.screens
        let primaryMaxY = screens.first?.frame.maxY ?? 0
        let axScreens = screens.map {
            CGRect(x: $0.frame.minX, y: primaryMaxY - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
        }
        let result = await snapshotter.capture(
            pid: app.processIdentifier,
            bundleIdentifier: app.bundleIdentifier,
            screens: axScreens,
            budget: .diagnostics
        )
        switch result {
        case .success(let snapshot):
            return try write(snapshot, parse: NotificationParser().parse(snapshot), reason: reason)
        case .failure(let error):
            throw DumpError.capture(error)
        }
    }

    static func write(_ snapshot: AXApplicationSnapshot, parse: NotificationParseResult, reason: String) throws -> Dump {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = timestampFormatter.string(from: snapshot.capturedAt)
        let textURL = directory.appendingPathComponent("nc-\(stamp).txt")
        let jsonURL = directory.appendingPathComponent("nc-\(stamp).json")

        let summary = "windows=\(snapshot.windows.count) nodes=\(snapshot.nodeCount) "
            + "banners=\(parse.banners.count) history=\(parse.history.count)"
        let text = render(snapshot, parse: parse, reason: reason, summary: summary)
        try text.write(to: textURL, atomically: true, encoding: .utf8)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(snapshot).write(to: jsonURL, options: .atomic)

        Log.accessibility.info("AX dump written: \(textURL.path, privacy: .public) (\(summary, privacy: .public))")
        return Dump(textURL: textURL, jsonURL: jsonURL, summary: summary)
    }

    static func render(_ snapshot: AXApplicationSnapshot, parse: NotificationParseResult, reason: String, summary: String) -> String {
        var lines = [
            "\(ProductIdentity.displayName) — Notification Center AX dump",
            "reason:   \(reason)",
            "captured: \(snapshot.capturedAt)",
            "macOS:    \(snapshot.operatingSystem)",
            "process:  \(snapshot.bundleIdentifier ?? "?") pid \(snapshot.processIdentifier)",
            "screens:  \(snapshot.screens.map { "\(Int($0.width))x\(Int($0.height))" }.joined(separator: ", "))",
            "summary:  \(summary)",
            "",
            "── Parser result ──",
        ]
        if parse.banners.isEmpty && parse.history.isEmpty {
            lines.append("(nothing recognized)")
        }
        for (kind, items) in [("BANNER", parse.banners), ("HISTORY", parse.history)] {
            for item in items {
                lines.append("\(kind) [\(item.strategy.rawValue)] app=\(q(item.appName)) title=\(q(item.title)) subtitle=\(q(item.subtitle)) body=\(q(item.body)) iPhoneEvidence=\(item.hasIPhoneEvidence)")
            }
        }
        lines.append("")
        lines.append("── Tree ──")
        for window in snapshot.windows {
            renderNode(window, depth: 0, into: &lines)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func renderNode(_ node: AXNodeSnapshot, depth: Int, into lines: inout [String]) {
        var parts = [node.role ?? "?"]
        if let subrole = node.subrole { parts.append("[\(subrole)]") }
        if let identifier = node.identifier { parts.append("id=\(q(identifier))") }
        if let title = node.title, !title.isEmpty { parts.append("title=\(q(title))") }
        if let description = node.description, !description.isEmpty { parts.append("desc=\(q(description))") }
        if let value = node.value, !value.isEmpty { parts.append("value=\(q(value))") }
        if let roleDescription = node.roleDescription { parts.append("roleDesc=\(q(roleDescription))") }
        if let frame = node.frame {
            parts.append("frame=(\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height)))")
        }
        if let actions = node.actions, !actions.isEmpty {
            parts.append("actions=[\(actions.map { $0.replacingOccurrences(of: "\n", with: "⏎") }.joined(separator: ", "))]")
        }
        if let count = node.childCount, count > 0 { parts.append("children=\(count)") }
        if let omitted = node.omittedChildren { parts.append("(+\(omitted) children omitted)") }
        lines.append(String(repeating: "  ", count: depth) + parts.joined(separator: " "))
        for child in node.children {
            renderNode(child, depth: depth + 1, into: &lines)
        }
    }

    static func q(_ text: String?) -> String {
        guard let text else { return "nil" }
        return "\"" + text.replacingOccurrences(of: "\n", with: "⏎") + "\""
    }

    static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter
    }()
}
#endif
