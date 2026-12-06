import AppKit

/// System lifecycle around the island: sleep, screen lock, the local
/// activity server, the clipboard shortcut and modules that follow the open
/// dashboard tab.
@MainActor
final class AppLifecycleCoordinator {
    private let settings: AppSettings
    private let coordinator: IslandCoordinator
    private let windowController: NotchWindowController
    private let mirror: MirrorController
    private let stats: StatsModule
    let activityServer: ActivitySocketServer
    private var activityServerRunning = false
    private var clipboardHotKey: GlobalHotKey?
    private var tokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []

    init(settings: AppSettings, coordinator: IslandCoordinator, windowController: NotchWindowController,
         mirror: MirrorController, stats: StatsModule, activityServer: ActivitySocketServer) {
        self.settings = settings
        self.coordinator = coordinator
        self.windowController = windowController
        self.mirror = mirror
        self.stats = stats
        self.activityServer = activityServer
    }

    func connect() {
        // Never keep the camera on while the Mac sleeps or the session ends.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            tokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.mirror.stop() }
            })
        }
        observeScreenLock()
        observeDashboard()
    }

    func settingsChanged() {
        updateClipboardHotKey()
        updateActivityServer()
    }

    func stop() {
        stopActivityServer()
        mirror.stop()
    }

    // MARK: - Screen lock

    /// macOS offers no public way to draw on the lock screen (only private
    /// SkyLight space APIs, which we don't use). The safe behavior: show
    /// nothing while locked, keep notifications queued, stop the camera.
    private func observeScreenLock() {
        let center = DistributedNotificationCenter.default()
        distributedTokens.append(center.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenLockChanged(true) }
        })
        distributedTokens.append(center.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenLockChanged(false) }
        })
    }

    func screenLockChanged(_ locked: Bool) {
        if locked { mirror.stop() }
        guard settings.hideWhenScreenLocked || !locked else { return }
        windowController.setSuspended(locked)
    }

    // MARK: - Dashboard-driven modules

    /// Stats sample while the Stats tab is open; the mirror stops the
    /// moment the Tools tab is left or the dashboard closes.
    private func observeDashboard() {
        withObservationTracking {
            _ = coordinator.dashboard
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.dashboardTabChanged()
                self?.observeDashboard()
            }
        }
        dashboardTabChanged()
    }

    private func dashboardTabChanged() {
        let tab = coordinator.dashboard
        stats.setConsumer(.dashboard, active: tab == .stats)
        if tab != .tools { mirror.stop() }
    }

    // MARK: - Activity API

    private func updateActivityServer() {
        if settings.activityAPIEnabled, !activityServerRunning {
            do {
                try activityServer.start()
                activityServerRunning = true
                Log.app.info("[Activity API] listening on \(self.activityServer.path, privacy: .public)")
            } catch {
                Log.app.error("[Activity API] not started: \(error.localizedDescription, privacy: .public)")
            }
        } else if !settings.activityAPIEnabled, activityServerRunning {
            stopActivityServer()
        }
    }

    func stopActivityServer() {
        activityServer.stop()
        activityServerRunning = false
    }

    // MARK: - Clipboard shortcut

    private func updateClipboardHotKey() {
        let wanted = settings.clipboardEnabled && settings.clipboardHotKeyEnabled
        if wanted, clipboardHotKey == nil {
            clipboardHotKey = GlobalHotKey(keyCode: 9 /* V */, modifiers: 0x1000 | 0x0100 /* control | cmd */, id: 1) { [weak self] in
                self?.coordinator.toggleDashboard(.clipboard, keyFocus: true)
            }
            if clipboardHotKey == nil { Log.app.notice("Clipboard shortcut ⌃⌘V unavailable (already taken)") }
        } else if !wanted {
            clipboardHotKey?.unregister()
            clipboardHotKey = nil
        }
    }
}
