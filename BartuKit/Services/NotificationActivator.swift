import AppKit

/// What happens when the user clicks the island.
///
/// v1 opens the source application. A future implementation could press the
/// original banner through Accessibility (to open the exact chat), which is
/// why this is a protocol.
@MainActor
protocol NotificationActivating {
    func activate(_ notification: CapturedNotification)
}

@MainActor
struct OpenSourceApplicationActivator: NotificationActivating {
    func activate(_ notification: CapturedNotification) {
        guard let identifier = notification.bundleIdentifier,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            // Unknown or uninstalled app (e.g. iPhone-only): nothing to open.
            Log.app.info("Click: no installed app for \(notification.appName, privacy: .public)")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error {
                Log.app.error("Could not open \(identifier, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
