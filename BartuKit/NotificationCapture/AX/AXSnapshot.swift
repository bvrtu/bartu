import CoreGraphics
import Foundation

/// A plain-value copy of one accessibility element and its subtree.
///
/// The parser works exclusively on snapshots, never on live AXUIElements:
/// - parsing is pure and unit-testable,
/// - DEBUG dumps from a real Mac (JSON) can be dropped into tests as fixtures,
/// - AX IPC happens in one place (`AXSnapshotter`).
struct AXNodeSnapshot: Codable, Equatable, Sendable {
    var role: String?
    var subrole: String?
    var roleDescription: String?
    var title: String?
    var description: String?
    /// Only string values are captured.
    var value: String?
    var identifier: String?
    /// AX coordinates: global, origin at the top-left of the primary display.
    var frame: CGRect?
    /// Only captured for diagnostics dumps.
    var actions: [String]?
    var children: [AXNodeSnapshot]
    /// Total number of AX children (captured or not).
    var childCount: Int?
    /// Children not captured because a depth / node budget was hit.
    var omittedChildren: Int?
    /// Live element reference (not encoded). Used to act on a banner later,
    /// e.g. by the experimental banner suppressor.
    var handle: AXElementHandle?

    private enum CodingKeys: String, CodingKey {
        case role, subrole, roleDescription, title, description, value, identifier, frame, actions, children, childCount, omittedChildren
    }

    init(
        role: String? = nil,
        subrole: String? = nil,
        roleDescription: String? = nil,
        title: String? = nil,
        description: String? = nil,
        value: String? = nil,
        identifier: String? = nil,
        frame: CGRect? = nil,
        actions: [String]? = nil,
        children: [AXNodeSnapshot] = [],
        childCount: Int? = nil,
        omittedChildren: Int? = nil,
        handle: AXElementHandle? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.roleDescription = roleDescription
        self.title = title
        self.description = description
        self.value = value
        self.identifier = identifier
        self.frame = frame
        self.actions = actions
        self.children = children
        self.childCount = childCount
        self.omittedChildren = omittedChildren
        self.handle = handle
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decodeIfPresent(String.self, forKey: .role)
        subrole = try container.decodeIfPresent(String.self, forKey: .subrole)
        roleDescription = try container.decodeIfPresent(String.self, forKey: .roleDescription)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        value = try container.decodeIfPresent(String.self, forKey: .value)
        identifier = try container.decodeIfPresent(String.self, forKey: .identifier)
        frame = try container.decodeIfPresent(CGRect.self, forKey: .frame)
        actions = try container.decodeIfPresent([String].self, forKey: .actions)
        children = try container.decodeIfPresent([AXNodeSnapshot].self, forKey: .children) ?? []
        childCount = try container.decodeIfPresent(Int.self, forKey: .childCount)
        omittedChildren = try container.decodeIfPresent(Int.self, forKey: .omittedChildren)
        handle = nil
    }

    static func == (lhs: AXNodeSnapshot, rhs: AXNodeSnapshot) -> Bool {
        lhs.role == rhs.role && lhs.subrole == rhs.subrole && lhs.roleDescription == rhs.roleDescription
            && lhs.title == rhs.title && lhs.description == rhs.description && lhs.value == rhs.value
            && lhs.identifier == rhs.identifier && lhs.frame == rhs.frame && lhs.actions == rhs.actions
            && lhs.children == rhs.children && lhs.childCount == rhs.childCount && lhs.omittedChildren == rhs.omittedChildren
    }

    /// Depth-first walk (pre-order).
    func forEachNode(_ body: (AXNodeSnapshot) -> Void) {
        body(self)
        for child in children {
            child.forEachNode(body)
        }
    }

    var nodeCount: Int {
        children.reduce(1) { $0 + $1.nodeCount }
    }
}

/// Snapshot of an application's accessibility tree.
struct AXApplicationSnapshot: Codable, Equatable, Sendable {
    var processIdentifier: Int32
    var bundleIdentifier: String?
    var capturedAt: Date
    var operatingSystem: String
    /// Screen frames in AX coordinates (top-left origin), for size heuristics.
    var screens: [CGRect]
    var windows: [AXNodeSnapshot]

    var nodeCount: Int {
        windows.reduce(0) { $0 + $1.nodeCount }
    }
}
