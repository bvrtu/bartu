import Foundation
import Testing
@testable import BartuKit

@MainActor
@Suite("Calendar tab and Home reminders")
struct CalendarTabTests {
    @Test func calendarHasItsOwnTab() {
        #expect(DashboardTab.allCases.contains(.calendar))
        #expect(DashboardTab.calendar.title == "Calendar")
        #expect(DashboardTab.today.title == "Weather")
        #expect(IslandCoordinator.dashboardTab(for: .status(StatusContent(kind: .weather, symbol: "sun.max", accessibilityLabel: ""))) == .today)
    }

    @Test func newHomeModulesJoinBesideTheirNeighbour() {
        // An order saved before Reminders existed: Reminders lands after
        // Next Event, not at the end behind the four-card limit.
        let saved: [HomeModule] = [.nowPlaying, .nextEvent, .timer, .weather, .battery, .agent]
        #expect(HomeModule.merged(saved: saved) == HomeModule.defaults)
        let custom: [HomeModule] = [.weather, .battery, .nextEvent]
        #expect(HomeModule.merged(saved: custom) == [.nowPlaying, .weather, .battery, .agent, .nextEvent, .reminders, .timer])
        #expect(HomeModule.merged(saved: []) == HomeModule.defaults)
        #expect(HomeModule.merged(saved: HomeModule.defaults.reversed()) == HomeModule.defaults.reversed())
    }

    @Test func statsShowTheFirstSampleAlmostAtOnce() {
        let scheduler = ManualScheduler()
        let module = StatsModule(scheduler: scheduler)
        var reads = 0
        module.read = {
            reads += 1
            return SystemCounters(cpuUser: UInt64(reads * 10), cpuIdle: UInt64(reads * 30), memoryUsed: 4, memoryTotal: 8, time: Double(reads))
        }
        module.setConsumer(.dashboard, active: true)
        #expect(module.latest == nil)
        scheduler.advance(by: StatsModule.primingWindow)
        #expect(module.latest != nil)
        #expect(module.interval == 1)
    }
}
