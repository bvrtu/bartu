import AppKit
import ApplicationServices

/// EXPERIMENTAL: pick a UI element (button, sidebar, text area, window…)
/// under the pointer via Accessibility, then capture exactly its frame.
///
/// - An overlay (click-through, never key) outlines the element under the
///   pointer; a session event tap takes the one click that chooses it (and
///   Escape), so the app underneath doesn't receive that click.
/// - Needs Accessibility (already granted for notifications). Screen
///   Recording is still asked by macOS on the first capture.
/// - Only frames are read — never element titles, values or text.
@MainActor
final class ElementPicker {
    /// Smallest element worth capturing (points); smaller hits walk up to
    /// their container.
    nonisolated static let minimumSize = CGSize(width: 32, height: 20)

    private static var current: ElementPicker?

    private var overlays: [NSWindow] = []
    private var highlight: CGRect?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var moveMonitor: Any?
    private let completion: @MainActor (CGRect?) -> Void

    /// Shows the picker; `completion` gets the element frame in global
    /// top-left coordinates (as `screencapture -R` expects), or nil.
    static func pick(completion: @escaping @MainActor (CGRect?) -> Void) {
        guard AXIsProcessTrusted() else { return completion(nil) }
        current?.finish(nil)
        let picker = ElementPicker(completion: completion)
        guard picker.begin() else { return completion(nil) }
        current = picker
    }

    private init(completion: @escaping @MainActor (CGRect?) -> Void) {
        self.completion = completion
    }

    // MARK: Pure selection (tested)

    /// The deepest frame in `chain` (deepest first) that is big enough,
    /// clipped to `screen`; the outermost frame if none is.
    nonisolated static func choose(chain: [CGRect], screen: CGRect) -> CGRect? {
        let usable = chain.map { $0.intersection(screen) }.filter { !$0.isNull && $0.width >= 1 && $0.height >= 1 }
        let pick = usable.first { $0.width >= minimumSize.width && $0.height >= minimumSize.height } ?? usable.last
        return pick?.integral
    }

    /// Global top-left rect (primary display) → Cocoa screen coordinates.
    nonisolated static func cocoaRect(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: Session

    private func begin() -> Bool {
        let mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: CGEventMask(mask), callback: elementPickerTapCallback,
                                          userInfo: nil) else { return false }
        self.tap = tap
        tapSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.ignoresMouseEvents = true
            window.hasShadow = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.contentView = HighlightView(frame: CGRect(origin: .zero, size: screen.frame.size))
            window.orderFrontRegardless()
            overlays.append(window)
        }
        moveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { _ in
            MainActor.assumeIsolated { ElementPicker.current?.update() }
        }
        NSCursor.crosshair.push()
        update()
        return true
    }

    /// Re-hit-tests at the pointer and moves the outline.
    fileprivate func update() {
        let location = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let point = CGPoint(x: location.x, y: primaryHeight - location.y)
        let screen = NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main
        let screenRect = screen.map { Self.globalRect(of: $0, primaryHeight: primaryHeight) } ?? .infinite
        highlight = Self.choose(chain: Self.frameChain(at: point), screen: screenRect)
        for window in overlays {
            guard let view = window.contentView as? HighlightView else { continue }
            view.outline = highlight.map { rect in
                let cocoa = Self.cocoaRect(rect, primaryHeight: primaryHeight)
                return CGRect(x: cocoa.minX - window.frame.minX, y: cocoa.minY - window.frame.minY,
                              width: cocoa.width, height: cocoa.height)
            }
        }
    }

    fileprivate func clicked() {
        update()
        finish(highlight)
    }

    fileprivate func finish(_ rect: CGRect?) {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor) }
        moveMonitor = nil
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
        NSCursor.pop()
        if Self.current === self { Self.current = nil }
        // Let the overlay leave the screen before capturing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [completion] in completion(rect) }
    }

    fileprivate func reenableTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    fileprivate static var active: ElementPicker? { current }

    #if DEBUG
    /// Checks that hit-testing sees through the click-through overlay: shows
    /// the overlay, hit-tests `point` (global, top-left) and reports only
    /// the process / role / frame count — never element content.
    static func probe(at point: CGPoint, completion: @escaping @MainActor (String) -> Void) {
        let windows = NSScreen.screens.map { screen -> NSWindow in
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
            return window
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            var hit: AXUIElement?
            let status = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
            var pid: pid_t = 0
            var role: CFTypeRef?
            if let hit {
                AXUIElementGetPid(hit, &pid)
                AXUIElementCopyAttributeValue(hit, kAXRoleAttribute as CFString, &role)
            }
            let chain = frameChain(at: point)
            let chosen = choose(chain: chain, screen: .infinite)
            windows.forEach { $0.orderOut(nil) }
            // The consuming tap can be created (then dropped at once).
            let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(1 << CGEventType.leftMouseDown.rawValue),
                                        callback: elementPickerTapCallback, userInfo: nil)
            if let tap { CFMachPortInvalidate(tap) }
            completion("tap=\(tap != nil) status=\(status.rawValue) ownHit=\(pid == ProcessInfo.processInfo.processIdentifier) role=\(role as? String ?? "-") frames=\(chain.count) chosen=\(chosen.map { "\(Int($0.width))x\(Int($0.height))" } ?? "-")")
        }
    }
    #endif

    private static func globalRect(of screen: NSScreen, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
    }

    /// Frames from the element under `point` up through its ancestors
    /// (deepest first), skipping our own windows.
    private static func frameChain(at point: CGPoint) -> [CGRect] {
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return [] }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid != ProcessInfo.processInfo.processIdentifier else { return [] }
        var frames: [CGRect] = []
        for _ in 0..<12 {
            if let frame = frame(of: element) { frames.append(frame) }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
                  let next = parent, CFGetTypeID(next) == AXUIElementGetTypeID() else { break }
            element = next as! AXUIElement
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            if (role as? String) == kAXApplicationRole as String { break }
        }
        return frames
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionValue = positionRef, let sizeValue = sizeRef,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }
}

/// Consumes the choosing click and Escape; everything else passes through.
private func elementPickerTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                      userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let isEscape = type == .keyDown && event.getIntegerValueField(.keyboardEventKeycode) == 53
    let consume: Bool = MainActor.assumeIsolated {
        guard let picker = ElementPicker.active else { return false }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            picker.reenableTap()
            return false
        case .leftMouseDown:
            picker.clicked()
            return true
        case .leftMouseUp:
            return true
        case .rightMouseDown:
            picker.finish(nil)
            return true
        case .keyDown where isEscape:
            picker.finish(nil)
            return true
        default:
            return false
        }
    }
    return consume ? nil : Unmanaged.passUnretained(event)
}

/// The outline: accent stroke plus a faint fill.
private final class HighlightView: NSView {
    var outline: CGRect? { didSet { if outline != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        guard let outline else { return }
        let path = NSBezierPath(roundedRect: outline.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
        AccentPolicy.systemAccent.withAlphaComponent(0.14).setFill()
        path.fill()
        AccentPolicy.systemAccent.setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}
