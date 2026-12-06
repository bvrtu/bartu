#if DEBUG
import AppKit
import CoreGraphics

/// DEBUG only: end-to-end check of the approach zone in a real macOS
/// full-screen Space. Opens our own test window full screen (menu bar
/// auto-hidden, like any full-screen app), drives the real pointer, and logs:
/// - where the island reacts (depth below the top edge)
/// - whether the macOS menu bar was revealed
/// - whether clicks / scrolls in the zone still reach the window underneath
/// - enter / leave counts while grazing the boundary
/// The pointer is restored and the window closed at the end.
///
/// `scripts/debug-command.sh proximityTest`
@MainActor
final class DebugProximityTest {
    private static var running: DebugProximityTest?

    private let window: NSWindow
    private let target = CountingView()
    private let isIdlePresence: () -> Bool
    nonisolated(unsafe) static var describeIsland: () -> String = { "-" }
    private func islandState() -> String { (isIdlePresence() ? "idle-approach " : "") + Self.describeIsland() }
    private let proximityInside: () -> Bool
    private(set) var transitions = 0

    /// `fullScreen: false` runs the same script over a normal window (desktop).
    nonisolated(unsafe) static var fullScreen = true

    static func run(isIdlePresence: @escaping () -> Bool, proximityInside: @escaping () -> Bool,
                    observeTransitions: (@escaping () -> Void) -> Void) {
        guard running == nil else { return }
        let test = DebugProximityTest(isIdlePresence: isIdlePresence, proximityInside: proximityInside)
        observeTransitions { [weak test] in test?.transitions += 1 }
        running = test
        test.start()
    }

    private init(isIdlePresence: @escaping () -> Bool, proximityInside: @escaping () -> Bool) {
        self.isIdlePresence = isIdlePresence
        self.proximityInside = proximityInside
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main!
        // Desktop: borderless over the whole area under the menu bar, so the
        // test click / scroll in the zone lands on our window, never on the
        // user's own windows.
        window = Self.fullScreen
            ? NSWindow(contentRect: screen.frame.insetBy(dx: 200, dy: 150), styleMask: [.titled, .closable, .resizable],
                       backing: .buffered, defer: false)
            : NSWindow(contentRect: screen.visibleFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.title = "Proximity Test"
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentView = target
        window.isReleasedWhenClosed = false
    }

    private var savedMenu: NSMenu?

    private func start() {
        // A regular app with real menus, like Safari / Xcode: an accessory
        // app has no menu bar to reveal. Restored in `finish`.
        savedMenu = NSApp.mainMenu
        NSApp.setActivationPolicy(.regular)
        let menu = NSMenu()
        for title in [ProductIdentity.displayName, "File", "Edit", "View", "Window", "Help"] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            submenu.addItem(withTitle: "Test", action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
        }
        NSApp.mainMenu = menu
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if Self.fullScreen { window.toggleFullScreen(nil) }
        let geometry = Geometry()
        Log.app.notice("[ProximityTest] start; notch bottom at \(geometry.notchBottom) pt from top")
        Task.detached(priority: .userInitiated) { await Self.script(geometry) }
    }

    /// Points measured from the top-center of the built-in display.
    struct Geometry: Sendable {
        let notchBottom: CGFloat
        init() {
            let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main!
            notchBottom = screen.safeAreaInsets.top
        }
    }

    nonisolated private static func script(_ geometry: Geometry) async {
        let driver = PointerScript()
        let saved = driver.current
        func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func report(_ step: String) async {
            await MainActor.run { running?.report(step) }
        }
        await wait(2.0) // full-screen transition
        await report("fullscreen: before any move")

        // 1. Slow approach from mid-screen, stopping 8 pt inside the zone.
        let entryDepth = geometry.notchBottom + NotchInteractionMetrics.approachDepth
        driver.glide(dx: 0, dy: 420, steps: 10)
        await wait(0.5)
        await MainActor.run { running?.transitions = 0 }
        driver.glide(dx: 0, dy: entryDepth - 8, steps: 60) // slow: ~1 s
        await wait(0.6)
        await report("slow approach, stopped \(Int(entryDepth - 8)) pt from top")

        // 2. Click and scroll inside the zone, outside the island: must reach the window below.
        driver.click()
        driver.scroll()
        await wait(0.4)
        await report("clicked + scrolled at \(Int(entryDepth - 8)) pt from top")

        // 3. Graze the boundary 10 times: one enter at most, no flicker.
        driver.glide(dx: 0, dy: entryDepth + 30, steps: 6)
        await wait(1.0)
        await MainActor.run { running?.transitions = 0 }
        for _ in 0..<10 {
            driver.glide(dx: 0, dy: entryDepth - 2, steps: 2)
            driver.glide(dx: 0, dy: entryDepth + 4, steps: 2)
        }
        await wait(0.5)
        await report("grazed entry boundary ×10")

        // 4. Move away: leaves.
        driver.glide(dx: 0, dy: 400, steps: 12)
        await wait(1.2)
        await report("moved away")

        // 5. Fast approach.
        await MainActor.run { running?.transitions = 0 }
        driver.glide(dx: 0, dy: entryDepth - 6, steps: 3)
        await wait(0.6)
        await report("fast approach, stopped \(Int(entryDepth - 6)) pt from top")
        driver.glide(dx: 0, dy: 400, steps: 6)
        await wait(1.2)

        // 6. Positive control: the very top edge away from the notch must reveal the menu bar.
        driver.glide(dx: -450, dy: 400, steps: 6)
        driver.glide(dx: -450, dy: 0, steps: 20)
        for step in 0..<40 { // keep moving along the edge (~2.5 s)
            driver.glide(dx: -450 + CGFloat(step % 2 == 0 ? 6 : -6), dy: 0, steps: 4)
        }
        await report("CONTROL: pointer at the top edge, 450 pt left of the notch")
        driver.glide(dx: -450, dy: 400, steps: 10)
        await wait(1.5)

        driver.warp(to: saved)
        await MainActor.run { running?.finish() }
    }

    private func report(_ step: String) {
        Log.app.notice("[ProximityTest] \(step, privacy: .public): island=\(self.islandState(), privacy: .public) proximityInside=\(self.proximityInside()) transitions=\(self.transitions) menuBar=\(Self.menuBarState(), privacy: .public) windowClicks=\(self.target.clicks) windowScrolls=\(self.target.scrolls)")
    }

    private func finish() {
        if Self.fullScreen { window.toggleFullScreen(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [window, savedMenu] in
            window.close()
            NSApp.mainMenu = savedMenu
            NSApp.setActivationPolicy(.accessory)
            Log.app.notice("[ProximityTest] done")
            Self.running = nil
        }
    }

    /// Every "Menubar" window touching the built-in display: y, alpha,
    /// on-screen — the full-screen menu bar slides in from above, so a
    /// revealed one sits at the top with alpha > 0.
    static func menuBarState() -> String {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main!
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        var parts: [String] = []
        for window in list where (window[kCGWindowName as String] as? String) == "Menubar" {
            guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"] else { continue }
            guard x < screen.frame.maxX && x + width > screen.frame.minX else { continue }
            let alpha = window[kCGWindowAlpha as String] as? CGFloat ?? -1
            let onscreen = window[kCGWindowIsOnscreen as String] as? Bool ?? false
            let number = window[kCGWindowNumber as String] as? Int ?? 0
            parts.append("#\(number) x=\(Int(x)) y=\(Int(y)) a=\(String(format: "%.2f", alpha)) on=\(onscreen)")
        }
        let fullScreen = running?.window.styleMask.contains(.fullScreen) == true
        return "fullScreen=\(fullScreen) [\(parts.joined(separator: "; "))]"
    }
}

/// Counts what reaches the window under the zone.
private final class CountingView: NSView {
    var clicks = 0
    var scrolls = 0
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { clicks += 1 }
    override func scrollWheel(with event: NSEvent) { scrolls += 1 }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.18, alpha: 1).setFill()
        dirtyRect.fill()
    }
}

/// Real pointer events (the app is an Accessibility client).
private final class PointerScript: @unchecked Sendable {
    private let source = CGEventSource(stateID: .hidSystemState)
    private let origin: CGPoint
    private(set) var current: CGPoint

    init() {
        let screens = NSScreen.screens
        let primary = screens[0]
        let builtIn = screens.first { $0.safeAreaInsets.top > 0 } ?? primary
        origin = CGPoint(x: builtIn.frame.midX, y: primary.frame.maxY - builtIn.frame.maxY)
        current = CGEvent(source: nil)?.location ?? .zero
    }

    func glide(dx: CGFloat, dy: CGFloat, steps: Int) {
        let target = CGPoint(x: origin.x + dx, y: origin.y + dy)
        let start = current
        for i in 1...max(steps, 1) {
            let t = CGFloat(i) / CGFloat(max(steps, 1))
            post(.mouseMoved, CGPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t))
            usleep(16_000)
        }
    }

    func click() {
        post(.leftMouseDown, current)
        usleep(40_000)
        post(.leftMouseUp, current)
    }

    func scroll() {
        let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: -2, wheel2: 0, wheel3: 0)
        event?.location = current
        event?.post(tap: .cghidEventTap)
    }

    func warp(to point: CGPoint) {
        post(.mouseMoved, point)
    }

    private func post(_ type: CGEventType, _ point: CGPoint) {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        current = point
    }
}
#endif
