import AppKit
import ApplicationServices
import Observation

/// Tracks whether we are a trusted Accessibility client and helps the user
/// grant it — without nagging.
///
/// - The system prompt (`AXIsProcessTrustedWithOptions(prompt: true)`) is shown
///   at most once automatically; afterwards only when the user asks.
/// - Grant/revoke is noticed without restarting the app: macOS posts the
///   distributed notification `com.apple.accessibility.api` when the list
///   changes. While onboarding is visible we additionally poll once per
///   second (cheap syscall) because that notification is not guaranteed.
/// - A slow watchdog catches revocation while running.
@MainActor
@Observable
final class AccessibilityPermissionManager {
    private(set) var isTrusted: Bool

    @ObservationIgnored private var observers: [(Bool) -> Void] = []
    @ObservationIgnored private var fastPollTask: Task<Void, Never>?
    @ObservationIgnored private var watchdogTask: Task<Void, Never>?
    @ObservationIgnored private var distributedToken: NSObjectProtocol?

    /// Revocation watchdog interval. One syscall; negligible cost.
    private let watchdogInterval: TimeInterval = 15

    init() {
        isTrusted = AXIsProcessTrusted()
        Log.permissions.info("Accessibility trusted at launch: \(self.isTrusted)")

        distributedToken = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            // The TCC database is updated slightly after the notification.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                self?.refresh()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.refresh()
            }
        }
        startWatchdog()
    }

    /// Registers a callback for trust changes (called on the main actor).
    func addObserver(_ observer: @escaping (Bool) -> Void) {
        observers.append(observer)
    }

    func refresh() {
        let trusted = AXIsProcessTrusted()
        guard trusted != isTrusted else { return }
        isTrusted = trusted
        Log.permissions.notice("Accessibility trust changed: \(trusted)")
        if trusted { stopFastPolling() }
        observers.forEach { $0(trusted) }
    }

    /// Shows the system "would like to control this computer" prompt, which
    /// also adds the app to the Accessibility list in System Settings.
    func requestSystemPrompt() {
        // Literal instead of `kAXTrustedCheckOptionPrompt` (a mutable C global,
        // which Swift 6 flags as not concurrency-safe).
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        startFastPolling()
    }

    /// Opens System Settings › Privacy & Security › Accessibility.
    func openSystemSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        ]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { break }
        }
        startFastPolling()
    }

    /// 1 Hz polling while the user is expected to be in System Settings.
    /// Stops by itself once trusted or after two minutes.
    func startFastPolling() {
        guard fastPollTask == nil, !isTrusted else { return }
        fastPollTask = Task { @MainActor [weak self] in
            for _ in 0..<120 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.refresh()
                if self.isTrusted { break }
            }
            self?.fastPollTask = nil
        }
    }

    func stopFastPolling() {
        fastPollTask?.cancel()
        fastPollTask = nil
    }

    private func startWatchdog() {
        let interval = UInt64(watchdogInterval * 1_000_000_000)
        watchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                self?.refresh()
            }
        }
    }
}
