import AppKit

/// Menu bar icon and menu.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let environment: AppEnvironment
    private let showSettings: () -> Void
    private let showOnboarding: () -> Void
    private let statusItem: NSStatusItem

    init(environment: AppEnvironment, showSettings: @escaping () -> Void, showOnboarding: @escaping () -> Void) {
        self.environment = environment
        self.showSettings = showSettings
        self.showOnboarding = showOnboarding
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        refresh()
    }

    /// Updates the icon (a slashed bell signals missing permission).
    func refresh() {
        let trusted = environment.permissions.isTrusted
        statusItem.button?.image = AppSymbol.menuBarImage(needsPermission: !trusted)
        statusItem.button?.toolTip = trusted
            ? ProductIdentity.displayName
            : String(localized: "\(ProductIdentity.displayName) — Accessibility access needed")
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(item(String(localized: "Show Test Notification"), key: "t") { [environment] in
            environment.mockSource.fireNext()
        })
        for tab in DashboardTab.allCases {
            menu.addItem(item(String(localized: "Open \(tab.title)"), key: "") { [environment] in
                environment.coordinator.openDashboard(tab, keyFocus: tab == .clipboard)
            })
        }
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Capture Area to Shelf"), key: "") { [environment] in environment.productivity.captureScreenshot(.area) })
        menu.addItem(item(String(localized: "Capture Window to Shelf"), key: "") { [environment] in environment.productivity.captureScreenshot(.window) })
        menu.addItem(item(String(localized: "Copy Text from Screen (⌃⌥⌘O)"), key: "") { [environment] in environment.productivity.recognizeText() })
        menu.addItem(item(String(localized: "Translate Selection (⌃⌥⌘T)"), key: "") { [environment] in environment.productivity.translateSelection() })
        menu.addItem(item(environment.dictation.isActive ? String(localized: "Stop Dictation (⌃⌥⌘D)")
                                                         : String(localized: "Start Dictation (⌃⌥⌘D)"), key: "") { [environment] in
            environment.productivity.toggleDictation()
        })
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Settings…"), key: ",") { [showSettings] in showSettings() })
        if let updater = AppUpdates.updater {
            menu.addItem(item(String(localized: "Check for Updates…"), key: "") { updater.checkForUpdates() })
        }

        let trusted = environment.permissions.isTrusted
        let status = item(
            trusted ? String(localized: "Accessibility: Granted") : String(localized: "Accessibility: Not Granted — Set Up…"),
            key: ""
        ) { [showOnboarding] in showOnboarding() }
        status.image = NSImage(
            systemSymbolName: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            accessibilityDescription: nil
        )
        menu.addItem(status)

        #if DEBUG
        menu.addItem(.separator())
        menu.addItem(debugMenuItem())
        #endif

        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Quit \(ProductIdentity.displayName)"), key: "q") {
            NSApp.terminate(nil)
        })
    }

    // MARK: - Helpers

    private func item(_ title: String, key: String, action: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, keyEquivalent: key, action: action)
        return item
    }

    #if DEBUG
    private func debugMenuItem() -> NSMenuItem {
        let debug = environment.debug
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let fixtures: [(String, NotificationFixture)] = [
            ("WhatsApp — Berrak (iPhone, ×2)", .whatsApp),
            ("Telegram — Berk", .telegram),
            ("Mail — Apple (subject)", .mail),
            ("Unknown app (fallback icon)", .genericFallback),
            ("Messages — long text", .messagesLong),
            ("Instagram (iPhone, no Mac icon)", .instagramFromIPhone),
            ("Calendar — no title", .calendarNoTitle),
        ]
        for (title, fixture) in fixtures {
            submenu.addItem(item("Simulate \(title)", key: "") { debug.simulate(fixture) })
        }
        submenu.addItem(item("Simulate Burst (3 apps)", key: "") { debug.simulateBurst() })
        submenu.addItem(item("Simulate Same-Sender Burst", key: "") { debug.simulateSameSenderBurst() })
        submenu.addItem(.separator())
        submenu.addItem(item("Post Real System Notification (osascript)", key: "") { debug.postRealSystemNotification() })
        submenu.addItem(item("Dump Notification Center AX Tree Now", key: "") { debug.dumpNow() })
        submenu.addItem(item("Dump AX Tree in 5 Seconds", key: "") { debug.dumpAfterDelay() })
        submenu.addItem(item(
            debug.isAutoDumpArmed ? "Auto-Dump Armed (waiting…)" : "Auto-Dump on Next Notification", key: ""
        ) { debug.armAutoDump() })
        submenu.addItem(item("Reveal AX Dumps Folder", key: "") { debug.revealDumpsFolder() })
        submenu.addItem(.separator())
        let overlay = item("Geometry Overlay", key: "") { [environment] in
            debug.setOverlayVisible(!environment.settings.showGeometryOverlay)
        }
        overlay.state = environment.settings.showGeometryOverlay ? .on : .off
        submenu.addItem(overlay)

        let parent = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }
    #endif
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func run() {
        handler()
    }
}
