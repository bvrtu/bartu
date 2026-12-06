import AppKit
import SwiftUI

/// The macOS accessibility display preferences the island follows, without
/// any setting of its own (System Settings › Accessibility › Display).
struct AccessibilitySnapshot: Hashable, Sendable {
    var reduceMotion = false
    var reduceTransparency = false
    var increaseContrast = false
    var differentiateWithoutColor = false

    static func read(_ workspace: NSWorkspace = .shared) -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            differentiateWithoutColor: workspace.accessibilityDisplayShouldDifferentiateWithoutColor)
    }
}

/// Live system accessibility state. `current` is readable from anywhere
/// (design tokens, animators); changes arrive from AppKit's notification
/// and are forwarded to the island (`onChange`) so it re-renders.
@MainActor
final class SystemAccessibility {
    /// The latest snapshot. Written on the main thread only.
    nonisolated(unsafe) static var current = AccessibilitySnapshot()

    var onChange: ((AccessibilitySnapshot) -> Void)?
    private var token: NSObjectProtocol?

    func start() {
        Self.current = .read()
        onChange?(Self.current)
        guard token == nil else { return }
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                Self.current = .read()
                self?.onChange?(Self.current)
            }
        }
    }
}

// MARK: - Motion

/// Every animation of the island, by meaning. Small changes are fast and
/// firm; large expansions slower and controlled; text never bounces.
/// With Reduce Motion each becomes a short ease (no spring, no overshoot).
enum MotionPreset: String, CaseIterable, Sendable {
    case idleHover, idleLeave, peekIn, peekOut, hoverReveal, panelOpen, panelClose, tabMorph
    case activitySwap, notificationMerge, notificationStack, mediaTrackChange, hudValueChange
    case dragMagnet, dropCommit, attentionPulse

    enum Spec: Equatable, Sendable {
        case spring(response: Double, damping: Double)
        case ease(duration: Double)
    }

    /// The full-motion curve.
    var spec: Spec {
        switch self {
        case .idleHover: .spring(response: 0.24, damping: 0.82)
        case .idleLeave: .spring(response: 0.26, damping: 1.0)
        case .peekIn: .spring(response: 0.4, damping: 0.76)
        case .peekOut: .spring(response: 0.32, damping: 1.0)
        case .hoverReveal: .spring(response: 0.32, damping: 0.8)
        case .panelOpen: .spring(response: 0.44, damping: 0.78)
        case .panelClose: .spring(response: 0.32, damping: 1.0)
        case .tabMorph: .spring(response: 0.36, damping: 0.9)
        case .activitySwap: .spring(response: 0.42, damping: 0.8)
        case .notificationMerge: .spring(response: 0.3, damping: 0.92)
        case .notificationStack: .spring(response: 0.34, damping: 0.94)
        case .mediaTrackChange: .ease(duration: 0.28)
        case .hudValueChange: .ease(duration: 0.12)
        case .dragMagnet: .spring(response: 0.22, damping: 0.78)
        case .dropCommit: .spring(response: 0.3, damping: 0.72)
        case .attentionPulse: .ease(duration: 0.6)
        }
    }

    /// With Reduce Motion: a short ease, never longer than the original.
    var reducedSpec: Spec {
        switch spec {
        case .spring(let response, _): .ease(duration: min(0.18, response * 0.5))
        case .ease(let duration): .ease(duration: min(0.15, duration))
        }
    }

    func spec(reduceMotion: Bool) -> Spec { reduceMotion ? reducedSpec : spec }

    var animation: Animation { Self.animation(for: spec(reduceMotion: SystemAccessibility.current.reduceMotion)) }

    static func animation(for spec: Spec) -> Animation {
        switch spec {
        case .spring(let response, let damping): .spring(response: response, dampingFraction: damping)
        case .ease(let duration): .easeInOut(duration: duration)
        }
    }

    /// Continuous or decorative motion (parallax, visualizer bars, pulses)
    /// is removed or slowed with Reduce Motion.
    static var allowsDecorativeMotion: Bool { !SystemAccessibility.current.reduceMotion }
}
