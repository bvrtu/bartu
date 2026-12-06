import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var environment: AppEnvironment?
    private var statusItem: StatusItemController?
    private var settingsWindow: SettingsWindowController?
    private var onboardingWindow: OnboardingWindowController?

    private static let onboardingDismissedKey = "onboardingDismissed"

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchTimeline.mark(.didFinishLaunching)
        defer { LaunchTimeline.mark(.appReady) }
        // Menu bar utility: no Dock icon, no main window (LSUIElement also set in Info.plist).
        NSApp.setActivationPolicy(.accessory)

        // Before any store opens: carry data over from earlier product
        // identities (one time; logs its own summary).
        StorageMigrator.runAtLaunch()
        let environment = AppEnvironment()
        self.environment = environment
        environment.start()
        environment.dashboard.openSettings = { [weak self] in self?.showSettings() }
        #if DEBUG
        environment.debugShowSettings = { [weak self] pane in
            SettingsNavigation.shared.pane = pane
            self?.showSettings()
            return self?.settingsWindow?.windowNumber
        }
        #endif

        statusItem = StatusItemController(
            environment: environment,
            showSettings: { [weak self] in self?.showSettings() },
            showOnboarding: { [weak self] in self?.showOnboarding(force: true) }
        )

        environment.permissions.addObserver { [weak self] trusted in
            self?.statusItem?.refresh()
            if trusted { self?.onboardingWindow?.permissionGranted() }
        }

        showOnboarding(force: Self.identityMigrationNotice() != nil)
        Log.app.info("Launched \(ProductIdentity.displayName, privacy: .public)")
    }

    /// The one-time "new application identity" notice, if due.
    private static func identityMigrationNotice() -> IdentityMigrationNotice? {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: StorageMigrator.Marker.noticePending),
              let legacyName = defaults.string(forKey: StorageMigrator.Marker.migratedFrom) else { return nil }
        let running = ProductIdentity.legacyBundleIdentifiers.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        return IdentityMigrationNotice(legacyName: legacyName, legacyAppRunning: !running.isEmpty) {
            // Only on the user's explicit click.
            running.forEach { $0.terminate() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Double-clicking the app in Finder while it runs opens Settings.
        showSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        environment?.stop()
    }

    // MARK: - Windows

    func showSettings() {
        guard let environment else { return }
        let controller = settingsWindow ?? SettingsWindowController(environment: environment)
        settingsWindow = controller
        controller.show()
    }

    /// Shown automatically at launch only while permission is missing and the
    /// user hasn't dismissed it before; always when requested from the menu.
    private func showOnboarding(force: Bool) {
        guard let environment else { return }
        let permissions = environment.permissions
        if !force {
            guard !permissions.isTrusted,
                  !UserDefaults.standard.bool(forKey: Self.onboardingDismissedKey) else { return }
            #if DEBUG
            // `open Bartu.app --args -NNSkipOnboarding YES` for scripted UI checks.
            if UserDefaults.standard.bool(forKey: "NNSkipOnboarding") { return }
            #endif
        }

        let notice = Self.identityMigrationNotice()
        if notice != nil { UserDefaults.standard.set(false, forKey: StorageMigrator.Marker.noticePending) }
        let controller = onboardingWindow ?? OnboardingWindowController(
            permissions: permissions,
            settings: environment.settings,
            migration: notice,
            onFinish: { [weak self] dismissedWithoutPermission in
                if dismissedWithoutPermission {
                    UserDefaults.standard.set(true, forKey: Self.onboardingDismissedKey)
                }
                self?.onboardingWindow = nil
            }
        )
        onboardingWindow = controller
        controller.show()
    }
}
