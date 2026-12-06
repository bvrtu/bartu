#if DEBUG
import AppKit
@preconcurrency import ApplicationServices
import Foundation

/// DEBUG only: "Inspect Native Notification Identity".
///
/// When armed, the next captured banners are walked exhaustively:
/// - every AX attribute name
/// - every parameterized attribute name
/// - every action
///
/// Values are recorded only when they can identify the *source app*: bundle-
/// id-like strings, URLs, file paths, identifier attributes, numbers and
/// booleans. All other strings are recorded by length only, and the
/// banner's visible texts (title, subtitle, body) are redacted wherever they
/// appear. Image elements are listed with their size, which is where an icon
/// token would live.
///
/// Output: `~/Library/Logs/<product>/BannerIdentity.md`.
enum DebugBannerIdentityInspector {
    nonisolated(unsafe) static var remaining = 0

    static func arm(count: Int) {
        remaining = count
        Log.app.notice("[Identity] armed for \(count) banner(s)")
    }

    /// Called from the capture queue context with the live banner element.
    static func inspect(_ handle: AXElementHandle, appName: String?, visibleTexts: [String]) {
        guard remaining > 0 else { return }
        remaining -= 1
        DispatchQueue.global(qos: .utility).async {
            let element = handle.element
            var lines = ["## Banner — app name parsed: \(appName ?? "(none)")", ""]
            var visited = 0
            walk(element, depth: 0, lines: &lines, visited: &visited, redact: visibleTexts.filter { $0.count >= 2 })
            // Parents too: the source identity might live on a container.
            var parent = element
            for level in 1...4 {
                guard let value = AXQuery.value(parent, kAXParentAttribute).0,
                      CFGetTypeID(value) == AXUIElementGetTypeID() else { break }
                parent = value as! AXUIElement
                lines.append("")
                lines.append("### Ancestor \(level)")
                describe(parent, depth: 0, lines: &lines, redact: visibleTexts)
            }
            write(lines)
        }
    }

    private static func walk(_ element: AXUIElement, depth: Int, lines: inout [String], visited: inout Int, redact: [String]) {
        guard depth < 10, visited < 300 else { return }
        visited += 1
        describe(element, depth: depth, lines: &lines, redact: redact)
        for child in AXQuery.elements(element, kAXChildrenAttribute) {
            walk(child, depth: depth + 1, lines: &lines, visited: &visited, redact: redact)
        }
    }

    private static func describe(_ element: AXUIElement, depth: Int, lines: inout [String], redact: [String]) {
        let indent = String(repeating: "  ", count: depth)
        var names: CFArray?
        AXUIElementCopyAttributeNames(element, &names)
        let attributes = (names as? [String]) ?? []
        var parameterized: CFArray?
        AXUIElementCopyParameterizedAttributeNames(element, &parameterized)
        var actions: CFArray?
        AXUIElementCopyActionNames(element, &actions)
        let role = AXQuery.string(AXQuery.value(element, kAXRoleAttribute).0) ?? "?"
        let subrole = AXQuery.string(AXQuery.value(element, kAXSubroleAttribute).0) ?? "-"
        lines.append("\(indent)- **\(role)** / \(subrole)")
        lines.append("\(indent)  attributes: \(attributes.sorted().joined(separator: ", "))")
        if let parameterized = parameterized as? [String], !parameterized.isEmpty {
            lines.append("\(indent)  parameterized: \(parameterized.sorted().joined(separator: ", "))")
        }
        if let actions = actions as? [String], !actions.isEmpty {
            lines.append("\(indent)  actions: \(actions.map { redacted($0, redact) }.joined(separator: " | "))")
        }
        for name in attributes.sorted() where ![kAXChildrenAttribute, kAXParentAttribute, kAXWindowAttribute,
                                                 kAXTopLevelUIElementAttribute, "AXChildrenInNavigationOrder"].contains(name) {
            let (value, _) = AXQuery.value(element, name)
            guard let value else { continue }
            lines.append("\(indent)  · \(name) = \(render(value, attribute: name, redact: redact))")
        }
    }

    private static func render(_ value: CFTypeRef, attribute: String, redact: [String]) -> String {
        let type = CFGetTypeID(value)
        if type == CFStringGetTypeID(), let string = value as? String {
            let identifying = attribute.lowercased().contains("identifier") || attribute.contains("URL")
                || attribute.contains("Document") || attribute.contains("Filename") || attribute.contains("Path")
                || looksLikeIdentity(string)
            let clean = redacted(string, redact)
            if identifying || clean != string && clean.count < 80 { return "\"\(clean)\"" }
            return "<string, \(string.count) chars>"
        }
        if type == CFURLGetTypeID(), let url = value as? URL { return "URL \(url.absoluteString)" }
        if type == CFAttributedStringGetTypeID(), let attributed = value as? NSAttributedString {
            var keys = Set<String>()
            var attachments = 0
            attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attrs, _, _ in
                for (key, value) in attrs {
                    keys.insert(key.rawValue)
                    if value is NSTextAttachment { attachments += 1 }
                }
            }
            return "attributed \"\(redacted(attributed.string, redact))\" keys=[\(keys.sorted().joined(separator: ","))] attachments=\(attachments)"
        }
        if type == CFDataGetTypeID(), let data = value as? Data {
            let head = data.prefix(8).map { String(format: "%02x", $0) }.joined()
            return "<data \(data.count) bytes, head \(head)>"
        }
        if type == CFBooleanGetTypeID() { return "\(value as? Bool ?? false)" }
        if type == CFNumberGetTypeID() { return "\(value)" }
        if type == AXValueGetTypeID() {
            let axValue = value as! AXValue
            var rect = CGRect.zero, point = CGPoint.zero, size = CGSize.zero
            switch AXValueGetType(axValue) {
            case .cgPoint: AXValueGetValue(axValue, .cgPoint, &point); return "point \(Int(point.x)),\(Int(point.y))"
            case .cgSize: AXValueGetValue(axValue, .cgSize, &size); return "size \(Int(size.width))×\(Int(size.height))"
            case .cgRect: AXValueGetValue(axValue, .cgRect, &rect); return "rect \(rect)"
            default: return "AXValue"
            }
        }
        if type == AXUIElementGetTypeID() { return "<element>" }
        if type == CFArrayGetTypeID(), let array = value as? [Any] { return "<array, \(array.count)>" }
        return "<\(CFCopyTypeIDDescription(type) as String? ?? "?")>"
    }

    /// Bundle ids, URLs, paths.
    static func looksLikeIdentity(_ string: String) -> Bool {
        if string.hasPrefix("/") || string.contains("://") { return true }
        let parts = string.split(separator: ".")
        return parts.count >= 2 && !string.contains(" ") && string.count <= 155
            && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
    }

    static func redacted(_ string: String, _ texts: [String]) -> String {
        texts.reduce(string) { $0.replacingOccurrences(of: $1, with: "⟨visible text⟩") }
    }

    private static func write(_ lines: [String]) {
        let url = ProductPaths.standard.diagnostics.appendingPathComponent("BannerIdentity.md")
        try? FileManager.default.createDirectory(at: ProductPaths.standard.diagnostics, withIntermediateDirectories: true)
        let text = lines.joined(separator: "\n") + "\n\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
        Log.app.notice("[Identity] banner inspected → \(url.path, privacy: .public)")
    }
}
#endif
