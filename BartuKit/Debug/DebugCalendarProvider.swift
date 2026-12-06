#if DEBUG
import Foundation

/// Sample schedule for visual tests (never touches the user's calendars).
@MainActor
final class DebugCalendarProvider: CalendarProviding {
    var onChange: (() -> Void)?
    var eventAccess: CalendarAccess { .granted }
    var reminderAccess: CalendarAccess { .granted }
    private var completed: Set<String> = []

    func requestAccess() async {}

    func events(from start: Date, to end: Date) -> [CalendarEvent] {
        let now = Date()
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
        return [
            CalendarEvent(id: "d0", title: "Public holiday", start: Calendar.current.startOfDay(for: now),
                          end: Calendar.current.startOfDay(for: now).addingTimeInterval(86_400), isAllDay: true,
                          location: nil, color: [0.95, 0.35, 0.35]),
            CalendarEvent(id: "d1", title: "Morning standup", start: at(-150), end: at(-135), isAllDay: false,
                          location: nil, color: [0.3, 0.55, 1]),
            CalendarEvent(id: "d2", title: "Design review", start: at(-20), end: at(25), isAllDay: false,
                          location: "Room 4", color: [0.6, 0.4, 0.95], joinURL: URL(string: "https://meet.google.com/demo-demo-demo")),
            CalendarEvent(id: "d3", title: "Lunch with Deniz", start: at(40), end: at(100), isAllDay: false,
                          location: "Kadıköy", color: [0.3, 0.8, 0.5]),
            CalendarEvent(id: "d4", title: "Milestone 5 demo", start: at(180), end: at(210), isAllDay: false,
                          location: nil, color: [0.3, 0.55, 1]),
        ]
    }

    func reminders(dueBefore: Date) async -> [ReminderItem] {
        let now = Date()
        return [
            ReminderItem(id: "r1", title: "Send the quarterly report", due: now.addingTimeInterval(3600),
                         isCompleted: completed.contains("r1"), color: [1, 0.6, 0.2]),
            ReminderItem(id: "r2", title: "Buy coffee beans", due: nil, isCompleted: completed.contains("r2"), color: [0.3, 0.55, 1]),
        ]
    }

    func setCompleted(_ id: String, _ isCompleted: Bool) throws {
        if isCompleted { completed.insert(id) } else { completed.remove(id) }
    }

    static func weatherSnapshot() -> WeatherSnapshot {
        let now = Date()
        let hour = Calendar.current.dateInterval(of: .hour, for: now)?.start ?? now
        let temps: [Double] = [21, 22, 22, 20, 18, 17]
        let kinds: [WeatherKind] = [.mostlyClear, .partlyCloudy, .partlyCloudy, .cloudy, .rain, .rain]
        return WeatherSnapshot(
            temperature: 21.4, kind: .mostlyClear, isDay: true, high: 23.8, low: 12.5, precipitationChance: 40,
            hourly: temps.indices.map { .init(time: hour.addingTimeInterval(Double($0) * 3600), temperature: temps[$0],
                                              precipitationChance: [0, 0, 5, 20, 40, 35][$0], kind: kinds[$0]) },
            fetchedAt: now, unit: "°C"
        )
    }
}
#endif
