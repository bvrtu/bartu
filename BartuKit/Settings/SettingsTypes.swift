import Foundation

/// How long an expanded notification stays on screen.
enum DisplayDuration: String, CaseIterable, Identifiable, Codable, Sendable {
    case three
    case five
    case eight
    /// Stays until the pointer has entered and then left the island.
    case untilHoverExit

    var id: String { rawValue }

    /// `nil` means "no automatic timeout".
    var seconds: TimeInterval? {
        switch self {
        case .three: 3
        case .five: 5
        case .eight: 8
        case .untilHoverExit: nil
        }
    }

    var label: String {
        switch self {
        case .three: "3 seconds"
        case .five: "5 seconds"
        case .eight: "8 seconds"
        case .untilHoverExit: "Until hovered and exited"
        }
    }
}

enum IslandWidthPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic
    case compact
    case standard
    case wide

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: "Automatic"
        case .compact: "Compact"
        case .standard: "Standard"
        case .wide: "Wide"
        }
    }
}

enum AnimationIntensity: String, CaseIterable, Identifiable, Codable, Sendable {
    case subtle
    case standard

    var id: String { rawValue }

    var label: String {
        switch self {
        case .subtle: "Subtle"
        case .standard: "Standard"
        }
    }
}

/// What to do on a display without a physical notch (external monitor,
/// clamshell mode, older MacBook).
enum NoNotchBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Draw a centered island at the top of the main display.
    case simulatedIsland
    /// Don't present anything.
    case disabled

    var id: String { rawValue }

    var label: String {
        switch self {
        case .simulatedIsland: "Show a simulated island"
        case .disabled: "Don't show notifications"
        }
    }
}

/// An application that has been seen posting notifications. Only the app's
/// identity is stored — never any notification content.
/// Which display the island appears on.
enum IslandDisplayChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The built-in notch if there is one, otherwise the main display.
    case automatic
    /// The display with the menu bar / key window.
    case mainDisplay
    /// The display under the mouse pointer when something is shown.
    case pointerDisplay

    var id: String { rawValue }
    var label: String {
        switch self {
        case .automatic: "Automatic (notch first)"
        case .mainDisplay: "Main display"
        case .pointerDisplay: "Display with the pointer"
        }
    }
}

struct ObservedApplication: Codable, Hashable, Identifiable, Sendable {
    let key: String
    var displayName: String
    var bundleIdentifier: String?
    var lastSeen: Date

    var id: String { key }

    /// A name-only entry that reads like message text rather than an app
    /// name: starts with a symbol / emoji, is a Notification Center label,
    /// or runs to four words or more. Installed / system apps (bundle id)
    /// are never considered.
    var looksLikeMessageFragment: Bool {
        guard bundleIdentifier == nil else { return false }
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = name.first else { return true }
        if !(first.isLetter || first.isNumber) { return true }
        if BannerLabelCatalog.system.isLabel(name) { return true }
        return name.split(whereSeparator: \.isWhitespace).count >= 4
    }
}
