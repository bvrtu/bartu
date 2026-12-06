import Foundation
import Testing
@testable import BartuKit

private let geometry = NotchGeometry(
    kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
    notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil
)

@MainActor
@Suite("Peek-first actions")
struct PeekFirstTests {
    private func make() -> (IslandCoordinator, ActivityEngine, ManualScheduler) {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let coordinator = IslandCoordinator(engine: engine, scheduler: scheduler, animator: ImmediateIslandAnimator())
        coordinator.needsPanel = { true }
        coordinator.hoverExpandsMedia = { false } // timers hover regardless
        return (coordinator, engine, scheduler)
    }

    @Test func hoveringATimerRevealsControlsWithoutTheDashboard() {
        let (coordinator, engine, scheduler) = make()
        engine.submit(id: "timer", priority: .activeTimer, presentation: .compact,
                      content: .timer(IslandTimer(id: UUID(), kind: .countdown(duration: 300))))
        scheduler.advance(by: IslandTiming.openDelay)
        coordinator.hoverChanged(true)
        scheduler.advance(by: IslandTiming.hoverDwell)
        #expect(coordinator.interaction == .hovered)
        #expect(coordinator.dashboard == nil)
        coordinator.expand() // swipe down doesn't turn a timer into a panel
        #expect(coordinator.interaction == .hovered)
        coordinator.tapped() // a click still opens the Timers tab
        #expect(coordinator.dashboard == .timers)
    }

    @Test func timerLayoutGrowsOnlyWhenHovered() throws {
        let activity = IslandActivity(id: "t", priority: .activeTimer, presentation: .compact,
                                      content: .timer(IslandTimer(id: UUID(), kind: .stopwatch)), expiresAt: nil, updatedAt: Date())
        let compact = try #require(ActivityLayout.layout(for: activity, interaction: .compact, geometry: geometry))
        let hovered = try #require(ActivityLayout.layout(for: activity, interaction: .hovered, geometry: geometry))
        #expect(compact.style == .compactTimer)
        #expect(compact.size.height == geometry.notchRect.height)
        #expect(hovered.style == .timerStrip)
        #expect(hovered.heightBelowNotch >= TimerMetrics.controlHeight)
    }

    @Test func meetingLinksOnlyFromKnownHosts() {
        let zoom = MeetingLinks.joinURL(url: nil, location: "https://acme.zoom.us/j/123", notes: nil)
        #expect(zoom?.host == "acme.zoom.us")
        let meet = MeetingLinks.joinURL(url: nil, location: "Room 4",
                                        notes: "Agenda https://docs.example.com/x\nJoin: https://meet.google.com/abc-defg-hij")
        #expect(meet?.absoluteString == "https://meet.google.com/abc-defg-hij")
        #expect(MeetingLinks.joinURL(url: URL(string: "https://example.com/zoom.us"), location: nil, notes: nil) == nil)
        #expect(MeetingLinks.joinURL(url: nil, location: "https://zoom.us.evil.example/j/1", notes: nil) == nil)
        #expect(MeetingLinks.joinURL(url: nil, location: "http://zoom.us/j/1", notes: nil) == nil) // https only
    }

    @Test func calendarNudgeOffersJoinOnlyForMeetings() {
        let start = Date()
        let meeting = CalendarEvent(id: "1", title: "Sync", start: start, end: start + 1800, isAllDay: false,
                                    location: nil, color: [1, 1, 1], joinURL: URL(string: "https://meet.google.com/a-b-c"))
        let lunch = CalendarEvent(id: "2", title: "Lunch", start: start, end: start + 1800, isAllDay: false,
                                  location: "Kadıköy", color: [1, 1, 1])
        #expect(CalendarModule.nudgeContent(for: meeting, startsIn: 300).action?.title == "Join")
        #expect(CalendarModule.nudgeContent(for: lunch, startsIn: 300).action == nil)
    }
}
