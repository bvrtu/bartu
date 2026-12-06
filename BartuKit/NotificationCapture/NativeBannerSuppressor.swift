import ApplicationServices
import Foundation

/// Hides the native macOS banner after we have captured it.
///
/// EXPERIMENTAL, off by default. The only non-private mechanism available is
/// pressing the banner's own "Close" control through Accessibility. That is
/// not a pure "hide": closing a banner this way also clears it from
/// Notification Center's history, exactly as if the user had clicked ×.
/// Settings explains this next to the toggle.
protocol NativeBannerSuppressing: Sendable {
    func suppress(_ banner: AXElementHandle)
}

struct AccessibilityBannerCloser: NativeBannerSuppressing {
    let snapshotter: AXSnapshotter

    /// Localized names of the Close action / button. Action names are
    /// localized on macOS ("Name:Kapat\nTarget:0x0\nSelector:(null)" in Turkish).
    static let closeWords: Set<String> = [
        "close", "kapat", "schließen", "fermer", "cerrar", "chiudi", "fechar", "sluiten",
        "stäng", "luk", "lukk", "sulje", "zamknij", "zavřít", "закрыть", "закрити",
        "閉じる", "关闭", "關閉", "닫기", "إغلاق", "סגור", "κλείσιμο", "bezárás", "închide",
    ]

    func suppress(_ banner: AXElementHandle) {
        snapshotter.perform {
            let closed = Self.close(banner.element)
            Log.accessibility.info("Native banner close attempted: \(closed ? "closed" : "no close control found", privacy: .public)")
        }
    }

    /// Runs on the snapshot queue.
    static func close(_ element: AXUIElement) -> Bool {
        if let action = AXQuery.actionNames(element).first(where: isCloseAction),
           AXUIElementPerformAction(element, action as CFString) == .success {
            return true
        }
        if let button = findCloseButton(in: element, depth: 0),
           AXUIElementPerformAction(button, AXName.pressAction as CFString) == .success {
            return true
        }
        return false
    }

    /// Custom actions look like "Name:Close\nTarget:0x0\nSelector:(null)".
    static func isCloseAction(_ action: String) -> Bool {
        let firstLine = action.split(separator: "\n").first.map(String.init) ?? action
        let name = firstLine.hasPrefix("Name:") ? String(firstLine.dropFirst(5)) : firstLine
        return closeWords.contains(name.trimmingCharacters(in: .whitespaces).lowercased())
    }

    private static func findCloseButton(in element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth < 5 else { return nil }
        for child in AXQuery.elements(element, AXName.children) {
            let values = AXQuery.attributes(child, [AXName.role, AXName.subrole, AXName.identifier, AXName.title, AXName.description])
            if AXQuery.string(values[AXName.role]) == AXName.buttonRole {
                let subrole = AXQuery.string(values[AXName.subrole]) ?? ""
                let identifier = AXQuery.string(values[AXName.identifier])?.lowercased() ?? ""
                let labels = [values[AXName.title], values[AXName.description]]
                    .compactMap { AXQuery.string($0)?.lowercased() }
                if subrole == "AXCloseButton" || identifier.contains("close") || labels.contains(where: closeWords.contains) {
                    return child
                }
            }
            if let found = findCloseButton(in: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }
}
