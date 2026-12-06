import Foundation
import Testing
@testable import BartuKit

// MARK: - Timers

@MainActor
@Suite("Timers")
struct TimerTests {
    final class Clock { var now = Date(timeIntervalSinceReferenceDate: 0) }

    private func make() -> (TimerStore, ManualScheduler, Clock, UserDefaults) {
        let scheduler = ManualScheduler()
        let defaults = UserDefaults(suiteName: "m5-\(UUID().uuidString)")!
        let store = TimerStore(scheduler: scheduler, defaults: defaults)
        let clock = Clock()
        store.now = { clock.now.addingTimeInterval(scheduler.elapsed) }
        return (store, scheduler, clock, defaults)
    }

    @Test func countdownCompletesOnceAndIsRemoved() {
        let (store, scheduler, _, _) = make()
        var finished: [IslandTimer] = []
        store.onCompletion = { finished.append($0) }
        store.startCountdown(300)
        #expect(scheduler.pendingCount == 1) // one wake-up, no ticking
        scheduler.advance(by: 299)
        #expect(finished.isEmpty)
        scheduler.advance(by: 1)
        #expect(finished.count == 1)
        #expect(store.timers.isEmpty)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func pauseFreezesAndResumeContinues() {
        let (store, scheduler, _, _) = make()
        let timer = store.startCountdown(100)
        scheduler.advance(by: 30)
        store.pause(timer.id)
        #expect(scheduler.pendingCount == 0) // paused: nothing scheduled
        scheduler.advance(by: 500)
        #expect(store.timers[0].remaining(at: store.now()) == 70)
        store.resume(timer.id)
        scheduler.advance(by: 69)
        #expect(store.timers.count == 1)
        scheduler.advance(by: 1)
        #expect(store.timers.isEmpty)
    }

    @Test func extendAddsTime() {
        let (store, scheduler, _, _) = make()
        let timer = store.startCountdown(60)
        scheduler.advance(by: 50)
        store.extend(timer.id, by: 60)
        #expect(store.timers[0].remaining(at: store.now()) == 70)
    }

    @Test func pomodoroCyclesWithLongBreakEveryFourth() {
        let (store, scheduler, _, _) = make()
        var done: [Bool] = [] // wasBreak per completion
        store.onCompletion = { timer in
            if case .pomodoro(_, _, _, _, let isBreak) = timer.kind { done.append(isBreak) }
        }
        store.startPomodoro()
        var breaks: [TimeInterval] = []
        for _ in 0..<8 {
            let timer = store.timers[0]
            let segment = timer.segmentDuration!
            if case .pomodoro(_, _, _, _, true) = timer.kind { breaks.append(segment) }
            scheduler.advance(by: segment)
        }
        #expect(done == [false, true, false, true, false, true, false, true])
        #expect(breaks == [300, 300, 300, 900])
        #expect(store.timers.count == 1) // keeps running
    }

    @Test func stopwatchCountsUpAndNeverCompletes() {
        let (store, scheduler, _, _) = make()
        var finished = 0
        store.onCompletion = { _ in finished += 1 }
        store.startStopwatch()
        #expect(scheduler.pendingCount == 0)
        scheduler.advance(by: 3725)
        #expect(TimerFormat.stopwatch(store.timers[0].elapsed(at: store.now())) == "1:02:05")
        #expect(finished == 0)
    }

    @Test func survivesRelaunchAndPrimaryIsSoonest() {
        let (store, _, _, defaults) = make()
        store.startCountdown(600)
        store.startCountdown(120)
        store.startStopwatch()
        #expect(store.primary?.segmentDuration == 120)
        let relaunched = TimerStore(scheduler: ManualScheduler(), defaults: defaults)
        relaunched.restore()
        #expect(relaunched.timers.count == 3)
        store.timers.map(\.id).forEach(store.cancel)
        #expect(defaults.data(forKey: "runningTimers") == nil)
    }

    @Test func formatting() {
        #expect(TimerFormat.clock(59.2) == "1:00")
        #expect(TimerFormat.clock(3600) == "1:00:00")
        #expect(TimerFormat.duration(300) == "5 min")
        #expect(TimerFormat.duration(5400) == "1 h 30 min")
        #expect(TimerFormat.duration(45) == "45 s")
    }
}

// MARK: - Calendar

@MainActor
final class FakeCalendarProvider: CalendarProviding {
    var onChange: (() -> Void)?
    var eventAccess: CalendarAccess = .granted
    var reminderAccess: CalendarAccess = .granted
    var storedEvents: [CalendarEvent] = []
    var storedReminders: [ReminderItem] = []
    var requested = false
    private(set) var completedIDs: [String] = []

    func requestAccess() async { requested = true }
    func events(from: Date, to: Date) -> [CalendarEvent] { storedEvents.filter { $0.end > from && $0.start < to } }
    func reminders(dueBefore: Date) async -> [ReminderItem] { storedReminders }
    func setCompleted(_ id: String, _ completed: Bool) throws { completedIDs.append(id) }
}

@MainActor
@Suite("Calendar")
struct CalendarTests {
    let base = Date(timeIntervalSinceReferenceDate: 800_000_000) // fixed "now"

    private func event(_ id: String, start minutes: Double, length: Double = 30, allDay: Bool = false) -> CalendarEvent {
        CalendarEvent(id: id, title: "E\(id)", start: base.addingTimeInterval(minutes * 60),
                      end: base.addingTimeInterval((minutes + length) * 60), isAllDay: allDay, location: nil, color: [1, 0, 0])
    }

    private func make(_ events: [CalendarEvent]) -> (CalendarModule, FakeCalendarProvider, ManualScheduler) {
        let provider = FakeCalendarProvider()
        provider.storedEvents = events
        let scheduler = ManualScheduler()
        let module = CalendarModule(provider: provider, scheduler: scheduler)
        let base = base
        module.now = { base.addingTimeInterval(scheduler.elapsed) }
        return (module, provider, scheduler)
    }

    @Test func allDayFirstThenByTimeAndNextEvent() {
        let (module, _, _) = make([event("late", start: 120), event("allday", start: -300, length: 1440, allDay: true),
                                   event("past", start: -90), event("soon", start: 30)])
        module.start()
        #expect(module.events.map(\.id).first == "allday")
        #expect(module.nextEvent?.id == "soon")
    }

    @Test func nudgesTenMinutesBeforeAndAtStartOnce() {
        let (module, _, scheduler) = make([event("a", start: 30)])
        var nudges: [TimeInterval] = []
        module.onNudge = { _, startsIn in nudges.append(startsIn) }
        module.start()
        #expect(scheduler.pendingCount == 1)
        scheduler.advance(by: 19 * 60)
        #expect(nudges.isEmpty)
        scheduler.advance(by: 60)
        #expect(nudges == [600])
        scheduler.advance(by: 600)
        #expect(nudges == [600, 0])
        module.fireDueNudges()
        #expect(nudges.count == 2) // never repeated
    }

    @Test func noStaleBurstAfterLaunch() {
        // Event started 20 min ago: no "in 10 min" / "now" nudges now.
        let moments = CalendarModule.nudgeMoments(for: event("x", start: -20, length: 60), now: base)
        #expect(moments.isEmpty)
        // All-day events never nudge.
        #expect(CalendarModule.nudgeMoments(for: event("d", start: 30, allDay: true), now: base).isEmpty)
    }

    @Test func accessAndReminders() async {
        let (module, provider, _) = make([])
        provider.eventAccess = .notDetermined
        provider.reminderAccess = .notDetermined
        module.start()
        #expect(module.access == .notDetermined)
        #expect(!provider.requested) // never asked without a user action
        provider.storedReminders = [ReminderItem(id: "r", title: "Pay", due: nil, isCompleted: false, color: [0, 0, 1])]
        provider.eventAccess = .granted
        provider.reminderAccess = .granted
        await module.requestAccess()
        #expect(provider.requested)
        #expect(module.access == .granted)
        for _ in 0..<20 where module.reminders.isEmpty { await Task.yield() }
        module.toggleReminder("r")
        #expect(module.reminders.first?.isCompleted == true)
        #expect(provider.completedIDs == ["r"])
    }

    @Test func nudgeContent() {
        let soon = CalendarModule.nudgeContent(for: CalendarEvent(id: "1", title: "Standup", start: base, end: base, isAllDay: false,
                                                                  location: "Room 2", color: []), startsIn: 600)
        #expect(soon.subtitle == "Room 2") // the wing says when; the strip says where
        #expect(soon.accessibilityLabel == "Standup, in 10 min, Room 2")
        #expect(soon.value == "10m")
        #expect(soon.usesStrip)
        let now = CalendarModule.nudgeContent(for: CalendarEvent(id: "1", title: "Standup", start: base, end: base, isAllDay: false,
                                                                 location: nil, color: []), startsIn: 0)
        #expect(now.subtitle == "Now")
    }
}

// MARK: - Routing / priorities

@MainActor
@Suite("Milestone 5 routing")
struct Milestone5RoutingTests {
    @Test func tapsOpenTheMatchingDashboard() {
        let timer = IslandTimer(id: UUID(), kind: .stopwatch)
        #expect(IslandCoordinator.dashboardTab(for: .timer(timer)) == .timers)
        #expect(IslandCoordinator.dashboardTab(for: .status(StatusContent(kind: .calendarEvent, symbol: "calendar", accessibilityLabel: ""))) == .calendar)
        #expect(IslandCoordinator.dashboardTab(for: .status(StatusContent(kind: .weather, symbol: "sun.max", accessibilityLabel: ""))) == .today)
        #expect(IslandCoordinator.dashboardTab(for: .status(StatusContent(kind: .cameraOn, symbol: "video", accessibilityLabel: ""))) == nil)
    }

    @Test func timerPriorities() {
        #expect(ActivityPriority.activeTimer > .passiveMedia)
        #expect(ActivityPriority.timerCompletion > .trackChange)
        #expect(ActivityPriority.timerCompletion < .deviceConnection)
    }

    @Test func runningTimerOutranksMusicAndCompletionShows() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact, content: .nowPlaying(NowPlayingContent(
            player: .spotify, title: "t", artist: nil, album: nil, isPlaying: true, duration: 100, position: 1,
            positionUpdatedAt: Date(), trackIdentifier: "x")))
        engine.submit(id: "timer", priority: .activeTimer, presentation: .compact, content: .timer(IslandTimer(id: UUID(), kind: .stopwatch)))
        #expect(engine.displayed?.id == "timer")
        engine.submit(id: "timerDone", priority: .timerCompletion, presentation: .compact,
                      content: .status(StatusContent(kind: .timerDone, symbol: "bell", accessibilityLabel: "")), duration: 8)
        #expect(engine.displayed?.id == "timerDone")
        scheduler.advance(by: 8)
        #expect(engine.displayed?.id == "timer")
    }
}
