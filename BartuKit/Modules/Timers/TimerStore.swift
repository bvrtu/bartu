import AppKit
import Observation

/// One running (or paused) countdown, stopwatch or Pomodoro session.
///
/// Time is derived from dates (`startedAt` + accumulated), never from a
/// ticking counter, so it stays exact across sleep, relaunch and UI refresh
/// rates.
struct IslandTimer: Identifiable, Equatable, Codable, Sendable {
    enum Kind: Equatable, Codable, Sendable {
        case countdown(duration: TimeInterval)
        case stopwatch
        /// Work / break cycles; `phase` counts work sessions completed.
        case pomodoro(work: TimeInterval, shortBreak: TimeInterval, longBreak: TimeInterval, phase: Int, isBreak: Bool)
    }

    let id: UUID
    var kind: Kind
    var label: String?
    /// Accumulated running time before the current run segment.
    var elapsedBeforeRun: TimeInterval = 0
    /// Start of the current run segment; nil = paused.
    var runningSince: Date?

    var isRunning: Bool { runningSince != nil }

    func elapsed(at now: Date) -> TimeInterval {
        elapsedBeforeRun + (runningSince.map { now.timeIntervalSince($0) } ?? 0)
    }

    /// Length of the current segment (nil for a stopwatch).
    var segmentDuration: TimeInterval? {
        switch kind {
        case .countdown(let duration): duration
        case .stopwatch: nil
        case .pomodoro(let work, let shortBreak, let longBreak, let phase, let isBreak):
            isBreak ? (phase % 4 == 0 ? longBreak : shortBreak) : work
        }
    }

    func remaining(at now: Date) -> TimeInterval? {
        segmentDuration.map { max(0, $0 - elapsed(at: now)) }
    }

    /// Absolute end of the current segment while running.
    func endDate(at now: Date) -> Date? {
        guard isRunning, let remaining = remaining(at: now) else { return nil }
        return now.addingTimeInterval(remaining)
    }

    var title: String {
        if let label { return label }
        switch kind {
        case .countdown(let duration): return "\(TimerFormat.duration(duration)) timer"
        case .stopwatch: return "Stopwatch"
        case .pomodoro(_, _, _, _, let isBreak): return isBreak ? "Break" : "Focus"
        }
    }

    var symbol: String {
        switch kind {
        case .countdown: "timer"
        case .stopwatch: "stopwatch"
        case .pomodoro(_, _, _, _, let isBreak): isBreak ? "cup.and.saucer.fill" : "brain.head.profile"
        }
    }
}

enum TimerFormat {
    /// 12:34, 1:02:03 — for clocks.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Stopwatch: counts up, rounded down.
    static func stopwatch(_ seconds: TimeInterval) -> String {
        clock(max(0, seconds.rounded(.down)))
    }

    /// "5 min", "1 h 30 min", "45 s" — for labels.
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        return minutes >= 60 ? (minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min") : "\(minutes) min"
    }
}

/// Timers, stopwatch and Pomodoro. Schedules exactly one wake-up for the
/// earliest end (no ticking while nothing is running); the UI refreshes
/// its own clock only while visible.
@MainActor
@Observable
final class TimerStore {
    private(set) var timers: [IslandTimer] = []

    @ObservationIgnored var now: () -> Date = Date.init
    /// A countdown (or Pomodoro segment) finished.
    @ObservationIgnored var onCompletion: ((IslandTimer) -> Void)?
    @ObservationIgnored private let scheduler: PresentationScheduling
    @ObservationIgnored private var wake: ScheduledWork?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key = "runningTimers"

    static let presets: [TimeInterval] = [60, 180, 300, 600, 900, 1500]
    static let pomodoroWork: TimeInterval = 25 * 60
    static let pomodoroShortBreak: TimeInterval = 5 * 60
    static let pomodoroLongBreak: TimeInterval = 15 * 60

    init(scheduler: PresentationScheduling, defaults: UserDefaults = .standard) {
        self.scheduler = scheduler
        self.defaults = defaults
    }

    // MARK: Lifecycle

    /// Timers survive relaunch (they are date-based).
    func restore() {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode([IslandTimer].self, from: data) else { return }
        timers = saved
        reschedule()
    }

    @discardableResult
    func startCountdown(_ duration: TimeInterval, label: String? = nil) -> IslandTimer {
        add(IslandTimer(id: UUID(), kind: .countdown(duration: duration), label: label, runningSince: now()))
    }

    @discardableResult
    func startStopwatch() -> IslandTimer {
        add(IslandTimer(id: UUID(), kind: .stopwatch, runningSince: now()))
    }

    @discardableResult
    func startPomodoro() -> IslandTimer {
        add(IslandTimer(id: UUID(), kind: .pomodoro(work: Self.pomodoroWork, shortBreak: Self.pomodoroShortBreak,
                                                    longBreak: Self.pomodoroLongBreak, phase: 0, isBreak: false),
                        runningSince: now()))
    }

    private func add(_ timer: IslandTimer) -> IslandTimer {
        timers.append(timer)
        changed()
        return timer
    }

    func pause(_ id: UUID) {
        update(id) { timer in
            guard let since = timer.runningSince else { return }
            timer.elapsedBeforeRun += now().timeIntervalSince(since)
            timer.runningSince = nil
        }
    }

    func resume(_ id: UUID) {
        update(id) { timer in
            guard timer.runningSince == nil else { return }
            timer.runningSince = now()
        }
    }

    func toggle(_ id: UUID) {
        guard let timer = timers.first(where: { $0.id == id }) else { return }
        timer.isRunning ? pause(id) : resume(id)
    }

    func cancel(_ id: UUID) {
        timers.removeAll { $0.id == id }
        changed()
    }

    /// "+1 min" on a countdown (also revives a just-finished one).
    func extend(_ id: UUID, by seconds: TimeInterval) {
        update(id) { timer in
            if case .countdown(let duration) = timer.kind { timer.kind = .countdown(duration: duration + seconds) }
        }
    }

    /// Skips to the next Pomodoro segment.
    func skipSegment(_ id: UUID) {
        update(id) { advancePomodoro(&$0) }
    }

    private func update(_ id: UUID, _ change: (inout IslandTimer) -> Void) {
        guard let index = timers.firstIndex(where: { $0.id == id }) else { return }
        change(&timers[index])
        changed()
    }

    private func changed() {
        save()
        reschedule()
    }

    // MARK: Completion

    /// One wake-up at the earliest end; nothing scheduled when idle.
    private func reschedule() {
        wake?.cancel()
        wake = nil
        let now = now()
        guard let next = timers.compactMap({ $0.endDate(at: now) }).min() else { return }
        wake = scheduler.schedule(after: max(0, next.timeIntervalSince(now))) { [weak self] in
            self?.wake = nil
            self?.fireDue()
        }
    }

    /// Completes every due countdown / Pomodoro segment.
    func fireDue() {
        let now = now()
        var finished: [IslandTimer] = []
        for index in timers.indices.reversed() {
            let timer = timers[index]
            guard timer.isRunning, let remaining = timer.remaining(at: now), remaining <= 0.001 else { continue }
            finished.append(timer)
            switch timer.kind {
            case .countdown:
                timers.remove(at: index)
            case .pomodoro:
                advancePomodoro(&timers[index])
            case .stopwatch:
                break
            }
        }
        changed()
        finished.reversed().forEach { onCompletion?($0) }
    }

    /// Work → break → work …; every 4th break is long. Runs on.
    private func advancePomodoro(_ timer: inout IslandTimer) {
        guard case .pomodoro(let work, let shortBreak, let longBreak, let phase, let isBreak) = timer.kind else { return }
        let nextPhase = isBreak ? phase : phase + 1
        timer.kind = .pomodoro(work: work, shortBreak: shortBreak, longBreak: longBreak, phase: nextPhase, isBreak: !isBreak)
        timer.elapsedBeforeRun = 0
        timer.runningSince = now()
    }

    /// The timer shown beside the notch: the one ending soonest, else the
    /// most recent (stopwatch / paused).
    var primary: IslandTimer? {
        let now = now()
        return timers.filter(\.isRunning).min { ($0.remaining(at: now) ?? .infinity) < ($1.remaining(at: now) ?? .infinity) }
            ?? timers.last
    }

    private func save() {
        if timers.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(timers) {
            defaults.set(data, forKey: key)
        }
    }
}
