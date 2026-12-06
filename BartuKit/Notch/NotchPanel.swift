import AppKit
import Quartz

/// Borderless, transparent, non-activating panel that hosts the island.
///
/// - `.nonactivatingPanel` + `canBecomeKey == false`: showing or clicking it
///   never activates the app or steals keyboard focus from the frontmost app.
/// - `.canJoinAllSpaces` + `.stationary`: visible on every Space, not moved
///   by Mission Control and not shown there as a normal window.
/// - `.fullScreenAuxiliary`: allowed on top of full-screen apps.
/// - `.ignoresCycle`: excluded from ⌘` window cycling.
final class NotchPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = NotchStyle.windowLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false // the island draws its own shape-accurate shadow
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        // Note: `ignoresMouseEvents` is deliberately left untouched. Setting
        // it (even to false) disables the window server's per-pixel hit
        // testing; left alone, clicks on fully transparent pixels fall
        // through to whatever is underneath (menu bar, Alcove, ...).
    }

    /// Only while a keyboard-driven dashboard (clipboard search) is open.
    /// A non-activating panel can be key without activating the app, so
    /// the frontmost app stays frontmost.
    var allowsKey = false

    override var canBecomeKey: Bool { allowsKey }

    // Quick Look (shelf / clipboard): the island feeds the preview panel.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { QuickLookController.shared.hasItems }
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = QuickLookController.shared
            panel.delegate = QuickLookController.shared
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
    override var canBecomeMain: Bool { false }

    /// AppKit normally pushes windows below the menu bar. The island must
    /// hang from the very top edge of the screen, so keep frames as given.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
