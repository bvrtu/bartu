import SwiftUI

/// The distinct animated transitions of the island.
enum IslandAnimationKind: Sendable {
    /// Shell grows out of the notch.
    case shellOpen
    /// Content fades / slides in, slightly after the shell starts moving.
    case contentIn
    /// Content fades out before the shell contracts.
    case contentOut
    /// Shell contracts back into the notch.
    case shellClose
    /// The visible notification's text changed (coalesced message).
    case contentUpdate
    /// Presentation mode changed (peek ⇄ expanded): the shell morphs.
    case modeChange
    /// Hover disclosure on a compact activity.
    case compactHover
    /// Deliberate expansion to a full panel.
    case expandPanel
    /// Panel back to compact.
    case collapsePanel
    /// One activity replacing another in the same shell.
    case activitySwitch
    /// Volume / brightness wings appearing.
    case hudPeek
}

/// Applies state changes with (or without) animation. The presentation
/// controller owns *when* things change; the animator owns *how*.
@MainActor
protocol IslandAnimating {
    func animate(_ kind: IslandAnimationKind, _ changes: () -> Void)
}

/// Durations the controller waits for, matched to the SwiftUI animations.
struct PresentationTiming: Equatable, Sendable {
    /// When opening from hidden, the collapsed (notch-sized) shell must be
    /// rendered for at least one frame before the spring starts; otherwise
    /// SwiftUI has no "from" state and the island pops in fully expanded.
    /// Two frames at 60 Hz.
    var openDelay: TimeInterval = 0.034
    /// Hover this long on a peek to expand it.
    var expandDwell: TimeInterval = 0.45
    /// From "appear" until the spring has visually settled.
    var settleDuration: TimeInterval
    /// Content fade-out lead before the shell starts contracting.
    var contentOutDuration: TimeInterval
    /// Shell contraction until the panel can be removed.
    var collapseDuration: TimeInterval

    static func forIntensity(_ intensity: AnimationIntensity) -> PresentationTiming {
        switch intensity {
        case .subtle:
            PresentationTiming(settleDuration: 0.42, contentOutDuration: 0.12, collapseDuration: 0.40)
        case .standard:
            PresentationTiming(settleDuration: 0.48, contentOutDuration: 0.14, collapseDuration: 0.42)
        }
    }

    /// Used by tests: everything instantaneous except what the test advances.
    static let immediate = PresentationTiming(openDelay: 0, expandDwell: 0, settleDuration: 0, contentOutDuration: 0, collapseDuration: 0)
}

/// Spring parameters per intensity. Springs are critically damped or close
/// to it: the island should "settle", never wobble.
struct IslandAnimationProfile: Equatable, Sendable {
    var openResponse: Double
    var openDamping: Double
    var closeResponse: Double
    var contentInDuration: Double
    var contentInDelay: Double
    var contentOutDuration: Double
    /// Scale the content starts from when appearing.
    var contentStartScale: CGFloat
    var contentStartBlur: CGFloat
    var contentStartOffset: CGFloat

    static func forIntensity(_ intensity: AnimationIntensity,
                             reduceMotion: Bool = SystemAccessibility.current.reduceMotion) -> IslandAnimationProfile {
        var profile = base(intensity)
        if reduceMotion {
            // Content just fades: no scale, blur or drop.
            profile.contentStartScale = 1
            profile.contentStartBlur = 0
            profile.contentStartOffset = 0
        }
        return profile
    }

    private static func base(_ intensity: AnimationIntensity) -> IslandAnimationProfile {
        switch intensity {
        // Shell ~0.4 s with a barely-there settle; content fades in ~0.07 s
        // after the shell starts, with a small drop and almost no scale so
        // text and icons never look rubbery.
        case .subtle:
            IslandAnimationProfile(
                openResponse: 0.36, openDamping: 0.92, closeResponse: 0.32,
                contentInDuration: 0.20, contentInDelay: 0.06, contentOutDuration: 0.12,
                contentStartScale: 0.99, contentStartBlur: 3, contentStartOffset: -3
            )
        case .standard:
            IslandAnimationProfile(
                openResponse: 0.36, openDamping: 0.86, closeResponse: 0.32,
                contentInDuration: 0.22, contentInDelay: 0.07, contentOutDuration: 0.14,
                contentStartScale: 0.98, contentStartBlur: 4, contentStartOffset: -5
            )
        }
    }
}

/// Production animator backed by SwiftUI transactions.
@MainActor
struct SwiftUIIslandAnimator: IslandAnimating {
    var profile: () -> IslandAnimationProfile

    func animate(_ kind: IslandAnimationKind, _ changes: () -> Void) {
        let p = profile()
        if SystemAccessibility.current.reduceMotion {
            // Reduce Motion: short fades and eases; nothing springs.
            let duration = kind == .contentOut ? 0.1 : 0.16
            withAnimation(.easeInOut(duration: duration), changes)
            return
        }
        let animation: Animation
        switch kind {
        case .shellOpen:
            animation = .spring(response: p.openResponse, dampingFraction: p.openDamping)
        case .contentIn:
            animation = .easeOut(duration: p.contentInDuration).delay(p.contentInDelay)
        case .contentOut:
            animation = .easeIn(duration: p.contentOutDuration)
        case .shellClose:
            animation = .spring(response: p.closeResponse, dampingFraction: 1.0)
        case .contentUpdate:
            animation = .smooth(duration: 0.25)
        case .modeChange:
            // Deliberate, slightly slower than the peek; no bounce on text.
            animation = .spring(response: 0.38, dampingFraction: 0.88)
        case .compactHover: animation = IslandMotion.compactHover
        case .expandPanel: animation = IslandMotion.expandPanel
        case .collapsePanel: animation = IslandMotion.collapsePanel
        case .activitySwitch: animation = IslandMotion.activitySwitch
        case .hudPeek: animation = IslandMotion.hudPeek
        }
        withAnimation(animation, changes)
    }
}

/// Applies changes without animation (tests, reduced motion).
struct ImmediateIslandAnimator: IslandAnimating {
    func animate(_ kind: IslandAnimationKind, _ changes: () -> Void) {
        changes()
    }
}
