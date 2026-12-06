import AppKit

/// Which processes may own notification banners, and what else is running
/// that looks notification-related (diagnostics only).
///
/// Evidence so far (macOS 27.0, 26A428, development Mac): banners live in
/// `com.apple.notificationcenterui` in a full-screen `AXSystemDialog`
/// window titled "Notification Center". `com.apple.UserNotificationCenter`
/// (classic modal CFUserNotification alerts) is observed as well, and a
/// banner owner confirmed by the DEBUG discovery takes precedence.
enum NotificationProcesses {
    static let notificationCenter = "com.apple.notificationcenterui"
    static let userNotificationCenter = "com.apple.UserNotificationCenter"
    static let defaultCandidates = [notificationCenter, userNotificationCenter]

    struct ProcessDescription: Codable, Equatable, Sendable {
        let pid: Int32
        let bundleIdentifier: String?
        let localizedName: String?
        let executablePath: String?

        var label: String {
            "\(bundleIdentifier ?? localizedName ?? "unknown") pid \(pid)"
        }
    }

    /// Ordered, de-duplicated candidate list: confirmed owner first.
    static func candidates(confirmedOwner: String?) -> [String] {
        var result: [String] = []
        for identifier in [confirmedOwner].compactMap({ $0 }) + defaultCandidates where !result.contains(identifier) {
            result.append(identifier)
        }
        return result
    }

    @MainActor
    static func info(for pid: pid_t) -> ProcessDescription {
        let app = NSRunningApplication(processIdentifier: pid)
        return ProcessDescription(
            pid: pid,
            bundleIdentifier: app?.bundleIdentifier,
            localizedName: app?.localizedName,
            executablePath: app?.executableURL?.path
        )
    }

    /// Running processes whose bundle identifier or name mentions
    /// "notification". Logged for diagnosis, never observed blindly.
    @MainActor
    static func relatedRunningProcesses() -> [ProcessDescription] {
        let ownPID = Foundation.ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { app in
                app.processIdentifier != ownPID
                    && [app.bundleIdentifier, app.localizedName, app.executableURL?.lastPathComponent]
                    .compactMap { $0?.lowercased() }
                    .contains { $0.contains("notification") }
            }
            .map { info(for: $0.processIdentifier) }
            .sorted { $0.pid < $1.pid }
    }
}
