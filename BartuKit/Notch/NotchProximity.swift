import AppKit

/// How far below the notch the island starts to react (Settings ›
/// Appearance › Notch hover sensitivity).
enum NotchHoverSensitivity: String, CaseIterable, Identifiable, Sendable {
    case precise, standard, easy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .precise: "Precise"
        case .standard: "Standard"
        case .easy: "Easy"
        }
    }

    /// Entry depth below the notch's bottom edge, for a 32 pt notch.
    var approachDepth: CGFloat {
        switch self {
        case .precise: 8
        case .standard: 16
        case .easy: 22
        }
    }
}

/// Tuning for approaching the notch. One place, so feel changes are one edit.
enum NotchInteractionMetrics {
    /// Entry depth for the default sensitivity (points below the notch).
    static var approachDepth: CGFloat { NotchHoverSensitivity.standard.approachDepth }
    /// The notch height the depths are tuned for (14" / 16" MacBook Pro).
    static let referenceNotchHeight: CGFloat = 32
    /// Depth scales with the physical notch, within these bounds.
    static let depthScaleRange: ClosedRange<CGFloat> = 0.75...1.25
    /// Extra width on each side of the notch (entry). Small: the menu bar
    /// items beside the notch stay usable.
    static let horizontalReach: CGFloat = 12
    /// Hysteresis: the exit zone is this much larger than the entry zone,
    /// so grazing the boundary never flickers.
    static let exitExtraDepth: CGFloat = 10
    static let exitExtraReach: CGFloat = 8
    /// Notchless displays: the virtual pill's zone at the top center.
    static let pillWidth: CGFloat = 160
    static let pillHeight: CGFloat = 10
}

/// Where approaching the notch counts, in global AppKit screen coordinates.
///
/// The zone hangs from the top edge of the display: the notch (or the pill
/// strip) plus `depth` below it. It is only a *geometry* — nothing on screen
/// covers it, so clicks and scrolls underneath reach the app below.
struct NotchProximityZone: Equatable, Sendable {
    let entry: CGRect
    let exit: CGRect

    init(entry: CGRect, exit: CGRect) {
        self.entry = entry
        self.exit = exit
    }

    init(geometry: NotchGeometry, sensitivity: NotchHoverSensitivity = .standard) {
        let screen = geometry.screenFrame
        let base: CGRect
        let depth: CGFloat
        if geometry.isPill {
            base = CGRect(x: geometry.centerX - NotchInteractionMetrics.pillWidth / 2,
                          y: geometry.topY - NotchInteractionMetrics.pillHeight,
                          width: NotchInteractionMetrics.pillWidth, height: NotchInteractionMetrics.pillHeight)
            depth = sensitivity.approachDepth
        } else {
            base = geometry.notchRect
            let scale = (base.height / NotchInteractionMetrics.referenceNotchHeight)
                .clamped(to: NotchInteractionMetrics.depthScaleRange)
            depth = sensitivity.approachDepth * scale
        }
        func zone(reach: CGFloat, depth: CGFloat) -> CGRect {
            let rect = CGRect(x: base.minX - reach, y: base.minY - depth,
                              width: base.width + 2 * reach, height: geometry.topY - (base.minY - depth))
            return Self.aligned(rect.intersection(screen), scale: geometry.backingScaleFactor)
        }
        entry = zone(reach: NotchInteractionMetrics.horizontalReach, depth: depth)
        exit = zone(reach: NotchInteractionMetrics.horizontalReach + NotchInteractionMetrics.exitExtraReach,
                    depth: depth + NotchInteractionMetrics.exitExtraDepth)
    }

    /// Depth of the entry zone below the notch / pill bottom (for tests and docs).
    func entryDepth(below geometry: NotchGeometry) -> CGFloat {
        let bottom = geometry.isPill ? geometry.topY - NotchInteractionMetrics.pillHeight : geometry.notchRect.minY
        return bottom - entry.minY
    }

    /// Snaps to device pixels so the edge is identical on every move.
    static func aligned(_ rect: CGRect, scale: CGFloat) -> CGRect {
        guard !rect.isNull, scale > 0 else { return rect }
        func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let minX = snap(rect.minX), minY = snap(rect.minY)
        return CGRect(x: minX, y: minY, width: snap(rect.maxX) - minX, height: snap(rect.maxY) - minY)
    }
}

/// Pointer inside / outside with hysteresis: enter through `entry`, leave
/// only outside `exit` (and outside the island while it's shown). Pure.
struct NotchProximityTracker: Equatable, Sendable {
    private(set) var isInside = false

    /// Returns the new state when it changed, else nil (no duplicate events).
    mutating func update(point: CGPoint, zone: NotchProximityZone, island: CGRect? = nil) -> Bool? {
        let inside: Bool
        if isInside {
            inside = Self.contains(zone.exit, point) || island.map { Self.contains($0, point) } == true
        } else {
            inside = Self.contains(zone.entry, point)
        }
        guard inside != isInside else { return nil }
        isInside = inside
        return inside
    }

    /// Forgets the state (zone removed); returns false if it was inside.
    mutating func reset() -> Bool? {
        guard isInside else { return nil }
        isInside = false
        return false
    }

    /// Closed on the top edge (the pointer can sit at y = screen maxY).
    static func contains(_ rect: CGRect, _ point: CGPoint) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }
}

/// Watches the pointer approach the notch without owning any screen area.
///
/// - Event driven: `NSEvent` global + local monitors for `.mouseMoved`.
///   Nothing runs while the pointer is still: no timer, no polling, no
///   display link.
/// - Passive: monitors observe copies of events; the local monitor returns
///   every event unchanged. Nothing is consumed, the pointer isn't touched,
///   and no window covers the zone, so clicks and scrolls below the notch
///   reach the app underneath.
/// - Global mouse-move monitoring needs no extra permission.
@MainActor
final class NotchProximityMonitor {
    /// Enter (true) / leave (false), once per transition.
    var onChange: ((Bool) -> Void)?
    /// The island's current on-screen rect (global), counted as "inside"
    /// for leaving while it's shown, so a larger island never closes itself.
    var islandRect: () -> CGRect? = { nil }

    private(set) var zone: NotchProximityZone?
    private var tracker = NotchProximityTracker()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    var isInside: Bool { tracker.isInside }
    var isRunning: Bool { globalMonitor != nil }

    /// Starts (or retargets) watching for `zone`.
    func start(zone: NotchProximityZone) {
        self.zone = zone
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerMoved(NSEvent.mouseLocation) }
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerMoved(NSEvent.mouseLocation) }
                return event // never consumed
            }
            LaunchTimeline.mark(.idleInteractionReady)
        }
        pointerMoved(NSEvent.mouseLocation) // the pointer may already be there
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        zone = nil
        if let change = tracker.reset() { onChange?(change) }
    }

    /// Also fed by the notch sentinel (the pointer can land on the physical
    /// notch without a global move event in between).
    func pointerMoved(_ point: CGPoint) {
        guard let zone else { return }
        if let change = tracker.update(point: point, zone: zone, island: islandRect()) {
            onChange?(change)
        }
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
