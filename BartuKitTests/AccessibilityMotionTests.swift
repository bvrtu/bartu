import Foundation
import Testing
@testable import BartuKit

@Suite("Motion presets")
struct MotionPresetTests {
    @Test func everySemanticPresetExists() {
        let names = Set(MotionPreset.allCases.map(\.rawValue))
        for required in ["idleHover", "idleLeave", "peekIn", "peekOut", "hoverReveal", "panelOpen", "panelClose", "tabMorph",
                         "activitySwap", "notificationMerge", "notificationStack", "mediaTrackChange", "hudValueChange",
                         "dragMagnet", "dropCommit", "attentionPulse"] {
            #expect(names.contains(required), "\(required)")
        }
    }

    @Test func smallChangesAreFasterThanPanels() {
        func response(_ preset: MotionPreset) -> Double {
            switch preset.spec {
            case .spring(let response, _): response
            case .ease(let duration): duration
            }
        }
        #expect(response(.hoverReveal) < response(.panelOpen))
        #expect(response(.idleHover) < response(.panelOpen))
        #expect(response(.hudValueChange) < response(.mediaTrackChange))
        // Closing never overshoots into the bezel.
        #expect(MotionPreset.panelClose.spec == .spring(response: 0.32, damping: 1.0))
        #expect(MotionPreset.peekOut.spec == .spring(response: 0.32, damping: 1.0))
    }

    @Test func reduceMotionRemovesSpringsAndNeverSlowsDown() {
        for preset in MotionPreset.allCases {
            guard case .ease(let reduced) = preset.spec(reduceMotion: true) else {
                Issue.record("\(preset) still springs with Reduce Motion")
                continue
            }
            #expect(reduced <= 0.18)
            #expect(preset.spec(reduceMotion: false) == preset.spec)
        }
    }

    @Test func reduceMotionContentOnlyFades() {
        let reduced = IslandAnimationProfile.forIntensity(.standard, reduceMotion: true)
        #expect(reduced.contentStartScale == 1 && reduced.contentStartBlur == 0 && reduced.contentStartOffset == 0)
        let full = IslandAnimationProfile.forIntensity(.standard, reduceMotion: false)
        #expect(full.contentStartScale < 1) // subtle, not rubbery
        #expect(full.contentStartScale >= 0.98)
    }
}

@Suite("System accessibility adaptation")
struct AccessibilityAdaptationTests {
    @Test func reduceTransparencyMakesGlassOpaque() {
        #expect(IslandAppearance.liquidGlass.effective(reduceTransparency: true) == .softBlack)
        #expect(IslandAppearance.liquidGlass.effective(reduceTransparency: false) == .liquidGlass)
        #expect(IslandAppearance.mediaAccent.effective(reduceTransparency: true) == .mediaAccent)
    }

    @Test func increaseContrastRaisesSecondaryText() {
        #expect(IslandOpacity.secondary(increaseContrast: true) > IslandOpacity.secondary(increaseContrast: false))
        #expect(IslandOpacity.tertiary(increaseContrast: true) > IslandOpacity.tertiary(increaseContrast: false))
        // Still a hierarchy: secondary above tertiary in both modes.
        for contrast in [true, false] {
            #expect(IslandOpacity.secondary(increaseContrast: contrast) > IslandOpacity.tertiary(increaseContrast: contrast))
        }
    }

    @Test func hitTargetsGrowWithoutGrowingVisuals() {
        #expect(IslandControlSize.hitTarget + 2 * IslandControlSize.iconHitSlop >= 32)
        #expect(IslandControlSize.auxHitTarget + 2 * IslandControlSize.auxHitSlop >= 28)
        #expect(IslandControlSize.hitTarget == 28) // the visual size is unchanged
    }
}
