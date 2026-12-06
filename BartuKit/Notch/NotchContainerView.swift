import AppKit
import SwiftUI

/// NSHostingView that reacts to the first click even though its window is
/// never key (otherwise the first click would be swallowed).
final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Content view of the notch panel. Hosts the SwiftUI island and adds the
/// two AppKit-level interactions SwiftUI can't do reliably in a
/// non-activating panel of an inactive app:
///
/// - hover + pointer tracking limited to the island rect (`.activeAlways`
///   tracking area; SwiftUI hover is unreliable in an inactive app)
/// - two-finger trackpad swipes (up / down / left / right)
final class NotchContainerView: NSView {
    enum Swipe { case up, down, left, right }

    var onHoverChanged: ((Bool) -> Void)?
    /// Pointer in top-left coordinates (SwiftUI `.global`), nil when outside.
    var onPointerMoved: ((CGPoint?) -> Void)?
    var onSwipe: ((Swipe) -> Void)?
    /// A click in the activation area (outside the island shape).
    var onActivationClick: (() -> Void)?

    /// The approach zone in this view's coordinates, clickable only while
    /// the island is reacting to the pointer there (empty otherwise: then
    /// every click below the notch reaches the app underneath). A nearly
    /// transparent layer makes the window server deliver those clicks here.
    var activationRect: CGRect = .zero {
        didSet {
            guard activationRect != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            activationLayer.frame = activationRect
            activationLayer.isHidden = activationRect.isEmpty
            CATransaction.commit()
        }
    }
    private let activationLayer: CALayer = {
        let layer = CALayer()
        layer.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor
        layer.isHidden = true
        return layer
    }()

    /// Island rect in this view's coordinates; tracking follows it.
    var hoverRect: CGRect = .zero {
        didSet {
            guard hoverRect != oldValue else { return }
            updateTrackingAreas()
        }
    }

    private var trackingArea: NSTrackingArea?
    private var accumulated = CGSize.zero
    private var swipeFired = false

    init(hosting: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .clear
        layer?.insertSublayer(activationLayer, at: 0)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !activationRect.isEmpty, activationRect.contains(local), !hoverRect.contains(local) { return self }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if !activationRect.isEmpty, activationRect.contains(local), !hoverRect.contains(local) {
            onActivationClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        guard !hoverRect.isEmpty else {
            trackingArea = nil
            return
        }
        // `.activeAlways`: our app is an inactive accessory app, so the
        // default "active app only" tracking would never fire.
        let area = NSTrackingArea(
            rect: hoverRect,
            // assumeInside: when the island appears under a pointer that is
            // already there (idle hand-off), leaving still reports an exit.
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .assumeInside],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
        reportPointer(event)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
        onPointerMoved?(nil)
    }

    override func mouseMoved(with event: NSEvent) {
        reportPointer(event)
    }

    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        reportPointer(event)
    }

    private func reportPointer(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onPointerMoved?(CGPoint(x: point.x, y: bounds.height - point.y))
    }

    override func scrollWheel(with event: NSEvent) {
        // Only precise (trackpad / Magic Mouse) gestures; ignore wheel notches.
        guard event.hasPreciseScrollingDeltas else { return }
        switch event.phase {
        case .began:
            accumulated = .zero
            swipeFired = false
        case .ended, .cancelled:
            accumulated = .zero
            swipeFired = false
            return
        default:
            break
        }
        // Normalize to finger movement regardless of natural scrolling.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        accumulated.width += sign * event.scrollingDeltaX
        accumulated.height += sign * event.scrollingDeltaY
        guard !swipeFired else { return }
        let threshold = NotchStyle.swipeDismissThreshold
        // One dominant axis, clearly past the threshold: not overly sensitive.
        if abs(accumulated.height) > threshold, abs(accumulated.height) > abs(accumulated.width) * 1.5 {
            swipeFired = true
            onSwipe?(accumulated.height > 0 ? .up : .down)
        } else if abs(accumulated.width) > threshold * 1.5, abs(accumulated.width) > abs(accumulated.height) * 2 {
            swipeFired = true
            onSwipe?(accumulated.width > 0 ? .left : .right)
        }
    }
}
