import AppKit
import Quartz

/// Quick Look for the island. The notch panel takes Quick Look control
/// while it is key (see `NotchPanel`), and this object feeds the panel.
@MainActor
final class QuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookController()
    private(set) var urls: [URL] = []

    var hasItems: Bool { !urls.isEmpty }

    /// Shows `urls` (toggles off when already showing them).
    func show(_ urls: [URL], makeKey: () -> Void) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, urls == self.urls {
            panel.orderOut(nil)
            return
        }
        self.urls = urls
        makeKey()
        panel.updateController()
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url: URL? = MainActor.assumeIsolated { urls.indices.contains(index) ? urls[index] : nil }
        return url.map { $0 as NSURL }
    }
}

/// Open With / Share / Copy Path, shared by the shelf and the clipboard.
enum FileActions {
    /// Apps that can open all of `urls`, default app first (at most 8).
    static func applications(toOpen urls: [URL]) -> [URL] {
        guard let first = urls.first else { return [] }
        var apps = NSWorkspace.shared.urlsForApplications(toOpen: first)
        for url in urls.dropFirst() {
            let other = Set(NSWorkspace.shared.urlsForApplications(toOpen: url))
            apps = apps.filter(other.contains)
        }
        if let preferred = NSWorkspace.shared.urlForApplication(toOpen: first), let index = apps.firstIndex(of: preferred) {
            apps.insert(apps.remove(at: index), at: 0)
        }
        return Array(apps.prefix(8))
    }

    static func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func copyPaths(_ urls: [URL], to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    static func appName(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    /// The system share menu (AirDrop, Mail, Messages, Notes…) at the
    /// pointer, built by macOS itself (`standardShareMenuItem`). The app is
    /// activated only so the chosen service's sheet can appear.
    @MainActor
    static func showShareMenu(for items: [Any], onPick: @escaping () -> Void) {
        let picker = NSSharingServicePicker(items: items)
        let shareItem = picker.standardShareMenuItem
        guard let submenu = shareItem.submenu, !submenu.items.isEmpty else { return }
        onPick()
        NSApp.activate()
        submenu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

extension ClipboardItem {
    /// Something Quick Look can show: the file itself, or a temporary copy
    /// of the image / text (deleted by the system's temp cleanup; the
    /// content never leaves the Mac).
    func previewURLs() -> [URL] {
        switch kind {
        case .file: return fileURLs
        case .image:
            guard let data = imageData else { return [] }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Clipboard Image \(id.uuidString.prefix(6)).png")
            return (try? data.write(to: url, options: .atomic)).map { [url] } ?? []
        case .text, .link:
            guard let text else { return [] }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Clipboard Text \(id.uuidString.prefix(6)).txt")
            return (try? text.write(to: url, atomically: true, encoding: .utf8)).map { [url] } ?? []
        }
    }
}
