import Foundation

/// A short system-state activity (power, device, privacy, Focus), rendered
/// with one shared view:
///
/// - no `title`: compact wings — glyph | value (e.g. ⚡ | 80 %)
/// - with `title`: wings + a slim strip below the notch — name, subtitle
///   and level chips (e.g. AirPods Pro · L 80 % R 75 % Case 40 %)
struct StatusContent: Equatable, Sendable {
    enum Kind: String, Sendable {
        case chargerConnected, chargerDisconnected, lowBattery, criticalBattery, fullyCharged
        case deviceConnected, deviceDisconnected
        case cameraOn, cameraOff, microphoneOn, microphoneOff
        case focusOn, focusOff
        /// Files waiting on the shelf (ambient, persistent while non-empty).
        case shelf
        /// Upcoming / starting calendar event.
        case calendarEvent
        /// A countdown or Pomodoro segment finished.
        case timerDone
        /// Current weather (optional ambient).
        case weather
        /// A download / copy in progress or just finished.
        case fileTransfer
        /// Posted from Shortcuts ("Show in Notch").
        case message
    }

    /// Semantic accents only (the island is otherwise monochrome).
    enum Tint: String, Sendable { case none, green, orange, red, indigo }

    /// One labelled level ("L" 0.8).
    struct Level: Equatable, Sendable {
        let label: String
        let value: Double
    }

    var kind: Kind
    var symbol: String
    var tint: Tint = .none
    /// Right-wing text ("80%", "On").
    var value: String?
    /// Right-wing battery glyph fill (0…1).
    var level: Double?
    /// Strip: primary line (device / Focus name).
    var title: String?
    /// Strip: secondary text ("Connected", "1 h 5 min until full").
    var subtitle: String?
    /// Strip: level chips (earbuds / case).
    var levels: [Level] = []
    var accessibilityLabel: String
    /// One peek-first action on the strip ("Join" a meeting).
    var action: Action? = nil
    /// A ring beside the value (file transfers), 0…1.
    var progress: Double? = nil

    struct Action: Equatable, Sendable {
        let title: String
        let symbol: String
        let url: URL
    }

    var usesStrip: Bool { title != nil }
}

enum StatusFormat {
    static func percent(_ value: Double) -> String {
        "\(Int((max(0, min(1, value)) * 100).rounded()))%"
    }

    /// "1 h 5 min" / "45 min" (minutes).
    static func duration(minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}

extension StatusFormat {
    /// "80" (no percent sign), for gauges that show the unit elsewhere.
    static func percentNumber(_ value: Double) -> String {
        "\(Int((max(0, min(1, value)) * 100).rounded()))"
    }
}
