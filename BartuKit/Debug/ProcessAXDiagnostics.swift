#if DEBUG
import ApplicationServices
import Foundation

/// Everything the Accessibility API exposes about one process, captured for
/// diagnosis. Works even when the process lists nothing in `AXWindows`:
/// application children, focused window / element and hit tests at the
/// position of a newly appeared window are captured too.
struct ProcessAXDump: Codable, Sendable {
    struct HitTest: Codable, Sendable {
        /// "application" (hit test inside this process) or "systemWide".
        let scope: String
        let point: CGPoint
        let error: Int32?
        /// Owner of the hit element (system-wide hit tests may land elsewhere).
        let hitPID: Int32?
        /// Hit element first, application last: "role [subrole] id=… desc=…".
        let ancestorChain: [String]
        /// Subtree of the top-most ancestor below the application element.
        let subtree: AXNodeSnapshot?
    }

    struct GeometryMatch: Codable, Sendable {
        let targetBounds: CGRect
        let section: String
        let path: String
        let frame: CGRect
    }

    let label: String
    let process: NotificationProcesses.ProcessDescription
    let capturedAt: Date
    let offsetMilliseconds: Int
    let operatingSystem: String
    let screens: [CGRect]
    /// Target rects (CGWindow bounds, top-left global coordinates = AX coordinates).
    let targetBounds: [CGRect]
    /// AX error per section, when a section failed.
    var errors: [String: Int32] = [:]
    var windows: [AXNodeSnapshot] = []
    /// AXChildren of the application that are not in AXWindows. The menu
    /// bar is recorded without descendants.
    var applicationChildren: [AXNodeSnapshot] = []
    var focusedWindow: AXNodeSnapshot?
    var focusedElement: AXNodeSnapshot?
    var hitTests: [HitTest] = []
    var geometryMatches: [GeometryMatch] = []

    /// Parser-compatible view (also usable as a unit-test fixture). Hit-test
    /// subtrees are only included when nothing else was exposed; otherwise
    /// they repeat the windows and would count every banner twice.
    var applicationSnapshot: AXApplicationSnapshot {
        let exposed = windows + applicationChildren.filter { $0.role != AXName.menuBarRole }
        return AXApplicationSnapshot(
            processIdentifier: process.pid,
            bundleIdentifier: process.bundleIdentifier,
            capturedAt: capturedAt,
            operatingSystem: operatingSystem,
            screens: screens,
            windows: exposed.isEmpty ? hitTests.compactMap(\.subtree) : exposed
        )
    }
}

enum ProcessAXDiagnostics {
    /// Blocking; call on the snapshot queue (`AXSnapshotter.run`).
    static func capture(
        label: String,
        process: NotificationProcesses.ProcessDescription,
        offsetMilliseconds: Int,
        screens: [CGRect],
        targetBounds: [CGRect]
    ) -> ProcessAXDump {
        let budget = AXSnapshotter.Budget.diagnostics
        let app = AXUIElementCreateApplication(process.pid)
        AXUIElementSetMessagingTimeout(app, AXSnapshotter.messagingTimeout)

        var dump = ProcessAXDump(
            label: label,
            process: process,
            capturedAt: Date(),
            offsetMilliseconds: offsetMilliseconds,
            operatingSystem: Foundation.ProcessInfo.processInfo.operatingSystemVersionString,
            screens: screens,
            targetBounds: targetBounds
        )

        // AXWindows
        let (windowsValue, windowsError) = AXQuery.value(app, AXName.windows)
        if windowsError != .success { dump.errors["AXWindows"] = windowsError.rawValue }
        let windows = (windowsValue as? [AXUIElement]) ?? []
        dump.windows = windows.map { AXSnapshotter.snapshot(of: $0, budget: budget) }

        // AXChildren not already covered by AXWindows
        let (childrenValue, childrenError) = AXQuery.value(app, AXName.children)
        if childrenError != .success { dump.errors["AXChildren"] = childrenError.rawValue }
        for child in (childrenValue as? [AXUIElement]) ?? [] where !windows.contains(where: { CFEqual($0, child) }) {
            let role = AXQuery.string(AXQuery.value(child, AXName.role).0)
            let childBudget = role == AXName.menuBarRole
                ? AXSnapshotter.Budget(maxDepth: 0, maxNodes: 1, includeActions: false)
                : budget
            dump.applicationChildren.append(AXSnapshotter.snapshot(of: child, budget: childBudget))
        }

        // Focus
        let (focusedWindow, focusedWindowError) = AXQuery.value(app, AXName.focusedWindow)
        if let element = axElement(focusedWindow) {
            dump.focusedWindow = AXSnapshotter.snapshot(of: element, budget: budget)
        } else if focusedWindowError != .success {
            dump.errors["AXFocusedWindow"] = focusedWindowError.rawValue
        }
        let (focusedElement, focusedElementError) = AXQuery.value(app, AXName.focusedUIElement)
        if let element = axElement(focusedElement) {
            dump.focusedElement = AXSnapshotter.snapshot(of: element, budget: AXSnapshotter.Budget(maxDepth: 4, maxNodes: 200, includeActions: true))
        } else if focusedElementError != .success {
            dump.errors["AXFocusedUIElement"] = focusedElementError.rawValue
        }

        // Hit tests where the new window(s) appeared.
        let systemWide = AXUIElementCreateSystemWide()
        for point in probePoints(for: targetBounds) {
            dump.hitTests.append(hitTest(scope: "application", root: app, point: point, budget: budget))
            dump.hitTests.append(hitTest(scope: "systemWide", root: systemWide, point: point, budget: budget))
        }

        // Which captured elements have the geometry of the new window(s)?
        var sections: [(String, [AXNodeSnapshot])] = [("AXWindows", dump.windows), ("AXChildren", dump.applicationChildren)]
        if let focusedWindow = dump.focusedWindow { sections.append(("AXFocusedWindow", [focusedWindow])) }
        for (index, test) in dump.hitTests.enumerated() {
            if let subtree = test.subtree { sections.append(("hitTest[\(index)] \(test.scope)", [subtree])) }
        }
        for target in targetBounds {
            for (section, roots) in sections {
                for root in roots {
                    collectMatches(root, path: [], target: target, section: section, into: &dump.geometryMatches)
                }
            }
        }
        return dump
    }

    /// Center of each rect plus the banner area of a full-screen rect
    /// (Notification Center's banner window spans the whole screen).
    static func probePoints(for rects: [CGRect]) -> [CGPoint] {
        var points: [CGPoint] = []
        for rect in rects where !rect.isEmpty {
            let candidates = [
                CGPoint(x: rect.midX, y: rect.midY),
                CGPoint(x: rect.maxX - 180, y: rect.minY + 85),
            ]
            for point in candidates where rect.contains(point) && !points.contains(point) {
                points.append(point)
            }
        }
        return points
    }

    private static func hitTest(scope: String, root: AXUIElement, point: CGPoint, budget: AXSnapshotter.Budget) -> ProcessAXDump.HitTest {
        var hit: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit)
        guard error == .success, let hit else {
            return .init(scope: scope, point: point, error: error.rawValue, hitPID: nil, ancestorChain: [], subtree: nil)
        }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)

        var chain: [String] = []
        var elements: [AXUIElement] = []
        var current: AXUIElement? = hit
        while let element = current, elements.count < 40 {
            elements.append(element)
            chain.append(describe(element))
            current = axElement(AXQuery.value(element, AXName.parent).0)
        }
        // Top-most ancestor that is not the application element itself.
        let top = elements.last(where: { AXQuery.string(AXQuery.value($0, AXName.role).0) != "AXApplication" }) ?? hit
        return .init(
            scope: scope, point: point, error: nil, hitPID: pid, ancestorChain: chain,
            subtree: AXSnapshotter.snapshot(of: top, budget: budget)
        )
    }

    private static func describe(_ element: AXUIElement) -> String {
        let values = AXQuery.attributes(element, [AXName.role, AXName.subrole, AXName.identifier, AXName.description, AXName.title])
        var parts = [AXQuery.string(values[AXName.role]) ?? "?"]
        if let subrole = AXQuery.string(values[AXName.subrole]) { parts.append("[\(subrole)]") }
        if let identifier = AXQuery.string(values[AXName.identifier]) { parts.append("id=\(identifier)") }
        if let title = AXQuery.string(values[AXName.title]), !title.isEmpty { parts.append("title=\(title)") }
        if let description = AXQuery.string(values[AXName.description]), !description.isEmpty { parts.append("desc=\(description.prefix(80))") }
        return parts.joined(separator: " ")
    }

    private static func collectMatches(
        _ node: AXNodeSnapshot, path: [String], target: CGRect, section: String,
        into matches: inout [ProcessAXDump.GeometryMatch]
    ) {
        let label = (node.role ?? "?") + (node.subrole.map { "[\($0)]" } ?? "") + (node.identifier.map { "#\($0)" } ?? "")
        let currentPath = path + [label]
        if let frame = node.frame,
           abs(frame.minX - target.minX) <= 6, abs(frame.minY - target.minY) <= 6,
           abs(frame.width - target.width) <= 6, abs(frame.height - target.height) <= 6 {
            matches.append(.init(targetBounds: target, section: section, path: currentPath.joined(separator: " › "), frame: frame))
        }
        for child in node.children {
            collectMatches(child, path: currentPath, target: target, section: section, into: &matches)
        }
    }

    private static func axElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
#endif
