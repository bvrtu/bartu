import Foundation
import Testing
@testable import BartuKit

@Suite("Volume keys")
struct VolumeStepTests {
    @Test func sixteenStepsLikeTheSystem() {
        #expect(VolumeStep.next(from: 0.5, up: true, fine: false) == 0.5625)
        #expect(VolumeStep.next(from: 0.5, up: false, fine: false) == 0.4375)
        // Off-grid levels snap first.
        #expect(VolumeStep.next(from: 0.51, up: true, fine: false) == 0.5625)
    }

    @Test func fineStepsAndClamping() {
        #expect(VolumeStep.next(from: 0.5, up: true, fine: true) == 0.515625)
        #expect(VolumeStep.next(from: 1, up: true, fine: false) == 1)
        #expect(VolumeStep.next(from: 0.02, up: false, fine: false) == 0)
    }

    @MainActor @Test func replacementIsOffByDefault() {
        #expect(!AppSettings(defaults: UserDefaults(suiteName: "hud-\(UUID().uuidString)")!).replaceSystemVolumeHUD)
    }
}
