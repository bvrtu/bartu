import AppKit
import EventKit
import Observation

struct CalendarEvent: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let location: String?
    /// Calendar color (sRGB 0…1).
    let color: [Double]
    /// Video-call link found in the event (URL, location or notes).
    var joinURL: URL? = nil
}

/// Finds a video-call link in a calendar event, on this Mac. Only known
/// meeting hosts count, so "Join" never opens an arbitrary web page.
enum MeetingLinks {
    static let hosts = [
        "zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com",
        "whereby.com", "meet.jit.si", "facetime.apple.com", "chime.aws", "gotomeeting.com",
        "bluejeans.com", "around.co", "meet.around.co",
    ]

    static func joinURL(url: URL?, location: String?, notes: String?) -> URL? {
        let candidates = NotificationLinks.detect(in: [url?.absoluteString, location, notes], limit: 8)
        return candidates.first { isMeeting($0) }
    }

    /// Shown on hover so the destination is visible before clicking.
    static func displayHost(_ url: URL) -> String { NotificationLinks.displayDomain(url) }

    static func isMeeting(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

struct ReminderItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let due: Date?
    var isCompleted: Bool
    let color: [Double]
}

enum CalendarAccess: Equatable, Sendable {
    case notDetermined, granted, denied
}

/// EventKit behind a protocol (a fake in tests).
@MainActor
protocol CalendarProviding: AnyObject {
    var eventAccess: CalendarAccess { get }
    var reminderAccess: CalendarAccess { get }
    func requestAccess() async
    func events(from: Date, to: Date) -> [CalendarEvent]
    func reminders(dueBefore: Date) async -> [ReminderItem]
    func setCompleted(_ id: String, _ completed: Bool) throws
    /// Called when the store changes (another app, sync).
    var onChange: (() -> Void)? { get set }
}

/// The real EventKit store. Access is requested only by `requestAccess()`,
/// which the app calls only after a user action (Settings toggle / button).
@MainActor
final class EventKitCalendarProvider: CalendarProviding {
    private let store = EKEventStore()
    var onChange: (() -> Void)?
    private var token: NSObjectProtocol?

    init() {
        token = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }

    private static func access(_ status: EKAuthorizationStatus) -> CalendarAccess {
        switch status {
        case .fullAccess, .authorized: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    var eventAccess: CalendarAccess { Self.access(EKEventStore.authorizationStatus(for: .event)) }
    var reminderAccess: CalendarAccess { Self.access(EKEventStore.authorizationStatus(for: .reminder)) }

    func requestAccess() async {
        if eventAccess == .notDetermined { _ = try? await store.requestFullAccessToEvents() }
        if reminderAccess == .notDetermined { _ = try? await store.requestFullAccessToReminders() }
        onChange?()
    }

    func events(from start: Date, to end: Date) -> [CalendarEvent] {
        guard eventAccess == .granted else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map { event in
            CalendarEvent(
                id: event.eventIdentifier ?? UUID().uuidString, title: event.title ?? "Untitled",
                start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                location: event.location?.isEmpty == false ? event.location : nil,
                color: Self.components(event.calendar?.cgColor),
                joinURL: MeetingLinks.joinURL(url: event.url, location: event.location, notes: event.notes)
            )
        }
    }

    func reminders(dueBefore end: Date) async -> [ReminderItem] {
        guard reminderAccess == .granted else { return [] }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        let store = store
        return await withCheckedContinuation { continuation in
            Self.fetch(predicate, from: store) { continuation.resume(returning: $0) }
        }
    }

    /// EventKit calls back on its own queue: the callback is formed outside
    /// the main actor so it isn't main-actor isolated (Swift 6 would trap).
    nonisolated private static func fetch(_ predicate: NSPredicate, from store: EKEventStore,
                                          completion: @escaping @Sendable ([ReminderItem]) -> Void) {
        store.fetchReminders(matching: predicate) { reminders in
            completion((reminders ?? []).map { reminder in
                ReminderItem(id: reminder.calendarItemIdentifier, title: reminder.title ?? "Untitled",
                             due: reminder.dueDateComponents?.date, isCompleted: reminder.isCompleted,
                             color: components(reminder.calendar?.cgColor))
            })
        }
    }

    func setCompleted(_ id: String, _ completed: Bool) throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        reminder.isCompleted = completed
        try store.save(reminder, commit: true)
    }

    nonisolated private static func components(_ color: CGColor?) -> [Double] {
        guard let color = color.flatMap({ NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }) else { return [0.6, 0.6, 0.6] }
        return [Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent)]
    }
}

/// Today's schedule + reminders, and the two passive nudges per event:
/// "in 10 min" and "now". Event titles are shown on screen only, never
/// logged. One scheduled wake-up for the next nudge; refreshed on store
/// changes and at midnight — no polling.
@MainActor
@Observable
final class CalendarModule {
    private(set) var events: [CalendarEvent] = []
    private(set) var reminders: [ReminderItem] = []
    private(set) var access: CalendarAccess = .notDetermined

    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored var calendar = Calendar.current
    /// Nudge for an upcoming / starting event.
    @ObservationIgnored var onNudge: ((CalendarEvent, _ startsIn: TimeInterval) -> Void)?
    @ObservationIgnored let provider: CalendarProviding
    @ObservationIgnored private let scheduler: PresentationScheduling
    @ObservationIgnored private var wake: ScheduledWork?
    @ObservationIgnored private var nudged: Set<String> = []
    @ObservationIgnored private var dayToken: NSObjectProtocol?
    @ObservationIgnored private(set) var isRunning = false

    static let leadTime: TimeInterval = 10 * 60

    init(provider: CalendarProviding, scheduler: PresentationScheduling) {
        self.provider = provider
        self.scheduler = scheduler
        provider.onChange = { [weak self] in self?.refresh() }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        dayToken = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func stop() {
        isRunning = false
        wake?.cancel()
        wake = nil
        if let dayToken { NotificationCenter.default.removeObserver(dayToken) }
        dayToken = nil
        events = []
        reminders = []
    }

    /// Only after an explicit user action.
    func requestAccess() async {
        await provider.requestAccess()
        refresh()
    }

    func refresh() {
        access = provider.eventAccess == .granted || provider.reminderAccess == .granted
            ? .granted : (provider.eventAccess == .denied ? .denied : .notDetermined)
        guard isRunning else { return }
        let now = now()
        let startOfDay = calendar.startOfDay(for: now)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? now.addingTimeInterval(86_400)
        events = provider.events(from: startOfDay, to: endOfDay).sorted { ($0.isAllDay ? 0 : 1, $0.start) < ($1.isAllDay ? 0 : 1, $1.start) }
        Task { [weak self] in
            guard let self else { return }
            let due = await self.provider.reminders(dueBefore: endOfDay)
            self.reminders = due.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        }
        scheduleNextNudge()
    }

    /// Next timed event that hasn't ended (all-day excluded).
    var nextEvent: CalendarEvent? {
        let now = now()
        return events.filter { !$0.isAllDay && $0.end > now }.min { $0.start < $1.start }
    }

    func toggleReminder(_ id: String) {
        guard let index = reminders.firstIndex(where: { $0.id == id }) else { return }
        let completed = !reminders[index].isCompleted
        do {
            try provider.setCompleted(id, completed)
            reminders[index].isCompleted = completed
        } catch {
            Log.app.error("Reminder not updated: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Nudges

    /// Nudge moments: start − 10 min and start. Past moments are skipped
    /// (no burst of stale nudges after wake / launch), except an event that
    /// started less than a minute ago.
    static func nudgeMoments(for event: CalendarEvent, now: Date) -> [(key: String, at: Date, startsIn: TimeInterval)] {
        guard !event.isAllDay else { return [] }
        return [(Self.leadTime, "lead"), (0, "start")].compactMap { lead, name in
            let at = event.start.addingTimeInterval(-lead)
            guard at > now.addingTimeInterval(-60), event.end > now else { return nil }
            return ("\(event.id)|\(name)|\(event.start.timeIntervalSinceReferenceDate)", at, lead)
        }
    }

    private func scheduleNextNudge() {
        wake?.cancel()
        wake = nil
        let now = now()
        let moments = events.flatMap { event in Self.nudgeMoments(for: event, now: now).map { (event, $0) } }
            .filter { !nudged.contains($0.1.key) }
        guard let next = moments.min(by: { $0.1.at < $1.1.at }) else { return }
        wake = scheduler.schedule(after: max(0, next.1.at.timeIntervalSince(now))) { [weak self] in
            guard let self else { return }
            self.wake = nil
            self.fireDueNudges()
        }
    }

    func fireDueNudges() {
        let now = now()
        for event in events {
            for moment in Self.nudgeMoments(for: event, now: now) where moment.at <= now && !nudged.contains(moment.key) {
                nudged.insert(moment.key)
                onNudge?(event, max(0, event.start.timeIntervalSince(now)))
            }
        }
        scheduleNextNudge()
    }

    static func nudgeContent(for event: CalendarEvent, startsIn: TimeInterval) -> StatusContent {
        let minutes = Int((startsIn / 60).rounded())
        let when = minutes <= 0 ? "Now" : "in \(minutes) min"
        return StatusContent(
            kind: .calendarEvent, symbol: "calendar", tint: .none, value: minutes <= 0 ? "Now" : "\(minutes)m",
            // The wing already says when ("5m"): the strip adds where.
            title: event.title, subtitle: event.location ?? (event.joinURL != nil ? "Video call" : when),
            accessibilityLabel: "\(event.title), \(when)" + (event.location.map { ", \($0)" } ?? ""),
            action: event.joinURL.map { StatusContent.Action(title: "Join", symbol: "video.fill", url: $0) }
        )
    }
}
