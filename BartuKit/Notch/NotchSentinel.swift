import AppKit

/// Always-available hover sensor on the physical notch (or the virtual pill
/// location), active while nothing else of ours is on screen.
///
/// - The smallest possible surface: the notch rect plus a few points of
///   margin — never the menu bar beside it.
/// - A borderless, non-activating panel that can't become key, joins all
///   Spaces and full-screen apps. Its fill is black at 1 % alpha: invisible
///   (it sits on black hardware), yet hit-testable so the window server
///   delivers pointer events to it.
/// - AppKit tracking area (`.activeAlways`), no timers, no polling.
@MainActor
final class NotchSentinel {
    var onHover: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onSwipeDown: (() -> Void)?

    private var panel: SentinelPanel?
    private(set) var frame: CGRect = .zero
    private(set) var isShown = false

    /// Margins around the notch: horizontal stays tiny so menu items beside
    /// the notch are never covered.
    static let horizontalMargin: CGFloat = 4
    static let bottomMargin: CGFloat = 4
    /// Notchless displays: a thin strip at the top center of the menu bar.
    static let pillZoneSize = CGSize(width: 160, height: 10)

    /// Hot-zone rect for a geometry (AppKit screen coordinates).
    static func zone(for geometry: NotchGeometry) -> CGRect {
        if geometry.isPill {
            return CGRect(x: geometry.centerX - pillZoneSize.width / 2, y: geometry.topY - pillZoneSize.height,
                          width: pillZoneSize.width, height: pillZoneSize.height)
        }
        let notch = geometry.notchRect
        return CGRect(x: notch.minX - horizontalMargin, y: notch.minY - bottomMargin,
                      width: notch.width + 2 * horizontalMargin, height: notch.height + bottomMargin)
    }

    func show(for geometry: NotchGeometry) {
        let zone = Self.zone(for: geometry)
        let panel = panel ?? makePanel()
        if frame != zone {
            panel.setFrame(zone, display: false)
            frame = zone
        }
        if !isShown {
            panel.orderFrontRegardless()
            isShown = true
        }
    }

    func hide() {
        guard isShown else { return }
        panel?.orderOut(nil)
        isShown = false
    }

    private func makePanel() -> SentinelPanel {
        let panel = SentinelPanel()
        let view = SentinelView()
        view.onHover = { [weak self] inside in self?.onHover?(inside) }
        view.onClick = { [weak self] in self?.onClick?() }
        view.onSwipeDown = { [weak self] in self?.onSwipeDown?() }
        panel.contentView = view
        self.panel = panel
        return panel
    }
}

private final class SentinelPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = NotchStyle.windowLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = NSColor.black.withAlphaComponent(0.01)
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class SentinelView: NSView {
    var onHover: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onSwipeDown: (() -> Void)?
    private var tracking: NSTrackingArea?
    private var scrolled: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        if event.phase == .began { scrolled = 0 }
        let fingersDown = (event.isDirectionInvertedFromDevice ? 1 : -1) * event.scrollingDeltaY
        scrolled += fingersDown
        if scrolled > NotchStyle.swipeDismissThreshold {
            scrolled = -.infinity // once per gesture
            onSwipeDown?()
        }
    }
}
