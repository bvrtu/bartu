import AppKit
import SwiftUI

/// Hosts `OnboardingView`. Closes itself shortly after access is granted.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let permissions: AccessibilityPermissionManager
    private let settings: AppSettings
    private let onFinish: (_ dismissedWithoutPermission: Bool) -> Void
    private var isClosing = false

    init(permissions: AccessibilityPermissionManager, settings: AppSettings, migration: IdentityMigrationNotice? = nil,
         onFinish: @escaping (Bool) -> Void) {
        self.permissions = permissions
        self.settings = settings
        self.onFinish = onFinish
        window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: OnboardingView(
            permissions: permissions,
            migration: migration,
            onRequest: { [weak self] in self?.requestAccess() },
            onOpenSettings: { [weak self] in self?.permissions.openSystemSettings() },
            onClose: { [weak self] in self?.window.close() }
        ))
    }

    func show() {
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        permissions.startFastPolling()
        // The system prompt is triggered automatically exactly once, ever.
        // It also adds the app to the Accessibility list, so the user only
        // has to flip a switch.
        if !permissions.isTrusted, !settings.hasRequestedAccessibility {
            requestAccess()
        }
    }

    func permissionGranted() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            self?.window.close()
        }
    }

    private func requestAccess() {
        settings.hasRequestedAccessibility = true
        permissions.requestSystemPrompt()
    }

    func windowWillClose(_ notification: Notification) {
        guard !isClosing else { return }
        isClosing = true
        permissions.stopFastPolling()
        onFinish(!permissions.isTrusted)
    }
}

/// Hosts `SettingsView`.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 580),
            // Full-size content: NavigationSplitView puts its toolbar in the
            // titlebar and sets safe areas for that layout. Without it the
            // top of every pane sat under the toolbar.
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "\(ProductIdentity.displayName) Settings"
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: SettingsView(environment: environment))
        window.setContentSize(NSSize(width: 780, height: 580))
        window.contentMinSize = NSSize(width: 720, height: 520)
        window.center()
    }

    #if DEBUG
    var windowNumber: Int { window.windowNumber }
    #endif

    func show() {
        environment.launchAtLogin.refresh()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}
