import ApplicationServices
import Foundation

enum AXCaptureError: Error, Equatable, Sendable {
    /// Accessibility permission missing or revoked.
    case apiDisabled
    /// Process gone, busy or not answering (e.g. Notification Center restarting).
    case unavailable(Int32)
}

/// Copies accessibility trees into `AXNodeSnapshot`s on a private serial
/// queue. AX calls are synchronous IPC into the target process; keeping them
/// off the main thread means a hung Notification Center can never stall our UI.
final class AXSnapshotter: Sendable {
    struct Budget: Sendable {
        var maxDepth: Int
        var maxNodes: Int
        var includeActions: Bool

        /// Live scanning: banners are shallow; keep IPC low.
        static let scan = Budget(maxDepth: 16, maxNodes: 800, includeActions: false)
        /// DEBUG dumps: everything, including action names.
        static let diagnostics = Budget(maxDepth: 48, maxNodes: 6000, includeActions: true)
    }

    /// Timeout for each AX message. The system default is 6 s, far too long
    /// for something that runs whenever a banner appears.
    static let messagingTimeout: Float = 1.0

    private let queue = DispatchQueue(label: "\(ProductIdentity.bundleIdentifier).ax-snapshot", qos: .userInitiated)

    private static let nodeAttributes = [
        AXName.role, AXName.subrole, AXName.roleDescription, AXName.title, AXName.description,
        AXName.value, AXName.identifier, AXName.position, AXName.size, AXName.children, AXName.attributedDescription,
    ]

    func capture(
        pid: pid_t,
        bundleIdentifier: String?,
        screens: [CGRect],
        budget: Budget
    ) async -> Result<AXApplicationSnapshot, AXCaptureError> {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.captureSync(
                    pid: pid, bundleIdentifier: bundleIdentifier, screens: screens, budget: budget
                ))
            }
        }
    }

    /// Cheap probe used by the fallback poll: window count, frames and
    /// first-level child counts. A handful of IPC calls.
    func windowSignature(pid: pid_t) async -> Result<String, AXCaptureError> {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.windowSignatureSync(pid: pid))
            }
        }
    }

    /// Runs arbitrary AX work on the snapshot queue (e.g. performing an action).
    func perform(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    // MARK: - Synchronous implementation (snapshot queue only)

    private static func applicationElement(pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        return app
    }

    private static func topLevelElements(of app: AXUIElement) -> Result<[AXUIElement], AXCaptureError> {
        let (value, error) = AXQuery.value(app, AXName.windows)
        switch error {
        case .success, .noValue, .attributeUnsupported:
            break
        case .apiDisabled:
            return .failure(.apiDisabled)
        default:
            return .failure(.unavailable(error.rawValue))
        }
        let windows = (value as? [AXUIElement]) ?? []
        if !windows.isEmpty { return .success(windows) }
        // Some system UI processes don't list their panels in AXWindows but
        // do expose them as children of the application element. The menu
        // bar is always among those children and never holds a banner
        // (Notification Center's menu bar alone is ~200 nodes), so skip it.
        let children = AXQuery.elements(app, AXName.children).filter { child in
            AXQuery.string(AXQuery.value(child, AXName.role).0) != AXName.menuBarRole
        }
        return .success(children)
    }

    /// Captures one element's subtree. Snapshot queue only (or any thread
    /// that is allowed to block on AX IPC).
    static func snapshot(of element: AXUIElement, budget: Budget) -> AXNodeSnapshot {
        var remaining = budget.maxNodes
        return captureNode(element, depth: 0, budget: budget, remaining: &remaining)
    }

    /// Runs blocking AX work on the snapshot queue and returns its result.
    func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    private static func captureSync(
        pid: pid_t,
        bundleIdentifier: String?,
        screens: [CGRect],
        budget: Budget
    ) -> Result<AXApplicationSnapshot, AXCaptureError> {
        let app = applicationElement(pid: pid)
        let windows: [AXUIElement]
        switch topLevelElements(of: app) {
        case .success(let elements): windows = elements
        case .failure(let error): return .failure(error)
        }

        var remaining = budget.maxNodes
        let nodes = windows.map { captureNode($0, depth: 0, budget: budget, remaining: &remaining) }
        return .success(AXApplicationSnapshot(
            processIdentifier: pid,
            bundleIdentifier: bundleIdentifier,
            capturedAt: Date(),
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            screens: screens,
            windows: nodes
        ))
    }

    private static func captureNode(_ element: AXUIElement, depth: Int, budget: Budget, remaining: inout Int) -> AXNodeSnapshot {
        remaining -= 1
        let values = AXQuery.attributes(element, nodeAttributes)
        var node = AXNodeSnapshot(
            role: AXQuery.string(values[AXName.role]),
            subrole: AXQuery.string(values[AXName.subrole]),
            roleDescription: AXQuery.string(values[AXName.roleDescription]),
            title: AXQuery.string(values[AXName.title]),
            description: AXQuery.string(values[AXName.description]) ?? AXQuery.string(values[AXName.attributedDescription]),
            value: AXQuery.string(values[AXName.value]),
            identifier: AXQuery.string(values[AXName.identifier]),
            frame: AXQuery.frame(position: values[AXName.position], size: values[AXName.size]),
            actions: budget.includeActions ? AXQuery.actionNames(element) : nil,
            handle: AXElementHandle(element: element)
        )

        let children = (values[AXName.children] as? [AXUIElement]) ?? []
        node.childCount = children.count
        guard !children.isEmpty else { return node }
        guard depth < budget.maxDepth else {
            node.omittedChildren = children.count
            return node
        }
        var captured: [AXNodeSnapshot] = []
        captured.reserveCapacity(children.count)
        for (index, child) in children.enumerated() {
            guard remaining > 0 else {
                node.omittedChildren = children.count - index
                break
            }
            captured.append(captureNode(child, depth: depth + 1, budget: budget, remaining: &remaining))
        }
        node.children = captured
        return node
    }

    private static func windowSignatureSync(pid: pid_t) -> Result<String, AXCaptureError> {
        let app = applicationElement(pid: pid)
        let windows: [AXUIElement]
        switch topLevelElements(of: app) {
        case .success(let elements): windows = elements
        case .failure(let error): return .failure(error)
        }
        var parts = ["n=\(windows.count)"]
        for window in windows.prefix(6) {
            let values = AXQuery.attributes(window, [AXName.role, AXName.subrole, AXName.position, AXName.size])
            let frame = AXQuery.frame(position: values[AXName.position], size: values[AXName.size]) ?? .zero
            var childCount: CFIndex = 0
            AXUIElementGetAttributeValueCount(window, AXName.children as CFString, &childCount)
            parts.append("\(AXQuery.string(values[AXName.subrole]) ?? "-")@\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width))x\(Int(frame.height))#\(childCount)")
        }
        return .success(parts.joined(separator: "|"))
    }
}
