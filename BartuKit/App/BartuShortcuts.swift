import Foundation

/// What Shortcuts / Siri can do (the App Intents live in the app target and
/// call these). Each one acts on the running app.
@MainActor
public enum BartuShortcuts {
    weak static var environment: AppEnvironment?

    public enum Failure: Error, CustomLocalizedStringResourceConvertible {
        case notRunning
        case nothingAdded

        public var localizedStringResource: LocalizedStringResource {
            switch self {
            case .notRunning: "Bartu isn't ready yet. Try again in a moment."
            case .nothingAdded: "No files could be added to the shelf."
            }
        }
    }

    /// Dashboard tabs by their stable raw values.
    public static let dashboardTabs: [(id: String, title: String)] = DashboardTab.allCases.map { ($0.rawValue, $0.title) }

    private static func live() throws -> AppEnvironment {
        guard let environment else { throw Failure.notRunning }
        return environment
    }

    /// A short card in the notch: title, optional detail, an SF Symbol.
    public static func show(title: String, detail: String?, symbol: String?, seconds: Double) throws {
        let environment = try live()
        let content = StatusContent(
            kind: .message, symbol: symbol.flatMap { $0.isEmpty ? nil : $0 } ?? "bell.fill", tint: .indigo,
            title: title, subtitle: detail.flatMap { $0.isEmpty ? nil : $0 },
            accessibilityLabel: [title, detail].compactMap { $0 }.joined(separator: ", "))
        environment.activities.submit(id: "shortcuts.message", priority: .deviceConnection, presentation: .peek,
                                      content: .status(content), duration: min(max(seconds, 1), 60))
    }

    public static func startTimer(minutes: Double, label: String?) throws {
        let environment = try live()
        environment.timers.startCountdown(max(1, minutes * 60), label: label.flatMap { $0.isEmpty ? nil : $0 })
    }

    public static func startStopwatch() throws { try live().timers.startStopwatch() }
    public static func startPomodoro() throws { try live().timers.startPomodoro() }

    public static func stopTimers() throws {
        let timers = try live().timers
        for timer in timers.timers { timers.cancel(timer.id) }
    }

    public static func openDashboard(_ id: String) throws {
        let environment = try live()
        let tab = DashboardTab(rawValue: id) ?? .home
        environment.coordinator.openDashboard(tab, keyFocus: tab == .clipboard)
    }

    /// Adds files to the shelf and returns how many were added.
    @discardableResult
    public static func addToShelf(_ urls: [URL]) throws -> Int {
        let environment = try live()
        let added = environment.shelf.add(urls)
        guard added > 0 else { throw Failure.nothingAdded }
        return added
    }
}
