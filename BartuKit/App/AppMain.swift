import AppKit

/// Public entry point used by the thin app target (`main.swift`).
public enum BartuApp {
    @MainActor
    public static func run() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        // NSApplication.delegate is weak; keep ours alive for the app's lifetime.
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
