import Foundation
import Testing
@testable import BartuKit

@MainActor
@Suite("Release gate A")
struct ReleaseGateATests {
    @Test func forgettingOneAppKeepsTheOthersAndPersists() {
        let defaults = UserDefaults(suiteName: "gateA-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        settings.recordObservedApplication(key: "name:whats", displayName: "Whats", bundleIdentifier: nil)
        settings.recordObservedApplication(key: "name:whatsapp", displayName: "WhatsApp", bundleIdentifier: nil)
        settings.setApplication("name:whats", enabled: false)

        settings.forgetObservedApplication("name:whats")
        #expect(settings.observedApplications.map(\.key) == ["name:whatsapp"])
        #expect(settings.isApplicationEnabled("name:whats"))

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.observedApplications.map(\.key) == ["name:whatsapp"])

        // A real notification from it later brings it back.
        reloaded.recordObservedApplication(key: "name:whats", displayName: "Whats", bundleIdentifier: nil)
        #expect(reloaded.observedApplications.count == 2)
    }

    @Test func homeLeavesRoomUnderTheShortcutRow() {
        // Two card rows + gap + shortcut row + air must all fit, unclamped.
        let bounds = DashboardSizing.bounds(for: .home, context: DashboardContext(homeModules: 4))
        let needed = DashboardSizing.chrome + 2 * HomeMetrics.cardHeight + HomeMetrics.cardSpacing
            + HomeMetrics.shortcutsGap + HomeMetrics.shortcutHeight + HomeMetrics.shortcutsBottom
        #expect(bounds.clamped.height == needed)
        #expect(HomeMetrics.shortcutsBottom > 0)
    }

    @Test func scheduledWorkStillFiresAndCancels() async {
        let scheduler = MainActorScheduler()
        var fired = 0
        scheduler.schedule(after: 0.05) { fired += 1 }
        let cancelled = scheduler.schedule(after: 0.05) { fired += 10 }
        cancelled.cancel()
        // Wait for the live one (bounded; robust under a busy machine), then
        // well past the cancelled one's deadline.
        let deadline = ContinuousClock.now + .seconds(2)
        while fired == 0, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        try? await Task.sleep(for: .milliseconds(150))
        #expect(fired == 1)
    }
}
