import AppIntents
import BartuKit
import Foundation

// Shortcuts and Siri actions. They run inside the running app (no window
// opens) and call `BartuShortcuts` in BartuKit.

struct ShowInNotchIntent: AppIntent {
    static let title: LocalizedStringResource = "Show in Notch"
    static let description = IntentDescription("Shows a short message in the notch.")

    @Parameter(title: "Title")
    var messageTitle: String

    @Parameter(title: "Detail")
    var detail: String?

    @Parameter(title: "SF Symbol", default: "bell.fill")
    var symbol: String?

    @Parameter(title: "Seconds", default: 4, inclusiveRange: (1, 60))
    var seconds: Double

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$messageTitle) in the notch") {
            \.$detail
            \.$symbol
            \.$seconds
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try BartuShortcuts.show(title: messageTitle, detail: detail, symbol: symbol, seconds: seconds)
        return .result()
    }
}

struct StartTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Notch Timer"
    static let description = IntentDescription("Starts a countdown beside the notch.")

    @Parameter(title: "Minutes", default: 5, inclusiveRange: (1, 1440))
    var minutes: Double

    @Parameter(title: "Label")
    var label: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Start a \(\.$minutes) minute timer") { \.$label }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try BartuShortcuts.startTimer(minutes: minutes, label: label)
        return .result()
    }
}

enum TimerKindOption: String, AppEnum {
    case stopwatch, pomodoro

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Timer Kind"
    static let caseDisplayRepresentations: [TimerKindOption: DisplayRepresentation] = [
        .stopwatch: "Stopwatch",
        .pomodoro: "Pomodoro",
    ]
}

struct StartStopwatchIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Stopwatch or Pomodoro"
    static let description = IntentDescription("Starts a stopwatch or a Pomodoro session beside the notch.")

    @Parameter(title: "Kind", default: .stopwatch)
    var kind: TimerKindOption

    static var parameterSummary: some ParameterSummary { Summary("Start \(\.$kind)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        switch kind {
        case .stopwatch: try BartuShortcuts.startStopwatch()
        case .pomodoro: try BartuShortcuts.startPomodoro()
        }
        return .result()
    }
}

struct StopTimersIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Notch Timers"
    static let description = IntentDescription("Cancels every running timer, stopwatch and Pomodoro.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try BartuShortcuts.stopTimers()
        return .result()
    }
}

enum DashboardOption: String, AppEnum {
    case home, calendar, today, timers, shelf, clipboard, stats, tools

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Dashboard"
    static let caseDisplayRepresentations: [DashboardOption: DisplayRepresentation] = [
        .home: DisplayRepresentation(title: "Home", image: .init(systemName: "house")),
        .calendar: DisplayRepresentation(title: "Calendar", image: .init(systemName: "calendar")),
        .today: DisplayRepresentation(title: "Weather", image: .init(systemName: "cloud.sun")),
        .timers: DisplayRepresentation(title: "Timers", image: .init(systemName: "timer")),
        .shelf: DisplayRepresentation(title: "Shelf", image: .init(systemName: "tray.full")),
        .clipboard: DisplayRepresentation(title: "Clipboard", image: .init(systemName: "doc.on.clipboard")),
        .stats: DisplayRepresentation(title: "Stats", image: .init(systemName: "gauge.with.dots.needle.33percent")),
        .tools: DisplayRepresentation(title: "Tools", image: .init(systemName: "eyedropper.halffull")),
    ]
}

struct OpenDashboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Notch Dashboard"
    static let description = IntentDescription("Opens the notch on a dashboard tab.")

    @Parameter(title: "Tab", default: .home)
    var tab: DashboardOption

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$tab) in the notch") }

    @MainActor
    func perform() async throws -> some IntentResult {
        try BartuShortcuts.openDashboard(tab.rawValue)
        return .result()
    }
}

struct AddToShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Notch Shelf"
    static let description = IntentDescription("Keeps files on the notch shelf (references, not copies).")

    @Parameter(title: "Files", supportedContentTypes: [.item])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$files) to the notch shelf") }

    @MainActor
    func perform() async throws -> some ReturnsValue<Int> {
        let added = try BartuShortcuts.addToShelf(files.compactMap(\.fileURL))
        return .result(value: added)
    }
}

struct BartuShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartTimerIntent(), phrases: [
            "Start a timer in \(.applicationName)",
            "Start a \(.applicationName) timer",
        ], shortTitle: "Start Timer", systemImageName: "timer")
        AppShortcut(intent: StartStopwatchIntent(), phrases: [
            "Start a stopwatch in \(.applicationName)",
            "Start \(\.$kind) in \(.applicationName)",
        ], shortTitle: "Stopwatch", systemImageName: "stopwatch")
        AppShortcut(intent: StopTimersIntent(), phrases: [
            "Stop \(.applicationName) timers",
        ], shortTitle: "Stop Timers", systemImageName: "stop.circle")
        AppShortcut(intent: OpenDashboardIntent(), phrases: [
            "Open \(\.$tab) in \(.applicationName)",
            "Open \(.applicationName)",
        ], shortTitle: "Open Dashboard", systemImageName: "rectangle.topthird.inset.filled")
    }
}
