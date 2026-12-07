import Foundation

/// Restores one setting to its default. Defaults come from a fresh
/// `AppSettings` on an empty store, so they can never drift from `init`.
@MainActor
struct SettingReset {
    let apply: (_ target: AppSettings, _ defaults: AppSettings) -> Void

    static func key<Value>(_ path: ReferenceWritableKeyPath<AppSettings, Value>) -> SettingReset {
        SettingReset { target, defaults in target[keyPath: path] = defaults[keyPath: path] }
    }
}

/// Sidebar sections of Settings, in sidebar order (grouped by `group`).
enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general, appearance, displays, gestures
    case notifications, media, liveActivities, calendar
    case shelf, clipboard, tools
    case extensions
    case permissions, advanced, about

    var id: String { rawValue }

    /// Sidebar groups.
    enum Group: String, CaseIterable, Identifiable, Sendable {
        case app, activities, productivity, integrations, privacy
        var id: String { rawValue }
        var title: String {
            switch self {
            case .app: "App"
            case .activities: "Activities"
            case .productivity: "Productivity"
            case .integrations: "Integrations"
            case .privacy: "Privacy & Info"
            }
        }
        var panes: [SettingsPane] { SettingsPane.allCases.filter { $0.group == self } }
    }

    var group: Group {
        switch self {
        case .general, .appearance, .displays, .gestures: .app
        case .notifications, .media, .liveActivities, .calendar: .activities
        case .shelf, .clipboard, .tools: .productivity
        case .extensions: .integrations
        case .permissions, .advanced, .about: .privacy
        }
    }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .notifications: "Notifications"
        case .media: "Media"
        case .liveActivities: "Live Activities"
        case .shelf: "Shelf"
        case .clipboard: "Clipboard"
        case .calendar: "Calendar & Timers"
        case .tools: "Tools"
        case .gestures: "Gestures"
        case .displays: "Displays"
        case .extensions: "Agents & Apps"
        case .permissions: "Permissions"
        case .advanced: "Advanced"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .notifications: "bell.badge"
        case .media: "music.note"
        case .liveActivities: "dot.radiowaves.left.and.right"
        case .shelf: "tray.full"
        case .clipboard: "doc.on.clipboard"
        case .calendar: "calendar"
        case .tools: "wrench.and.screwdriver"
        case .gestures: "hand.draw"
        case .displays: "display"
        case .extensions: "puzzlepiece.extension"
        case .permissions: "lock.shield"
        case .advanced: "slider.horizontal.3"
        case .about: "info.circle"
        }
    }

    /// What "Reset" restores in this pane (empty = nothing to reset).
    @MainActor
    var resets: [SettingReset] {
        switch self {
        case .general:
            [.key(\.showNotifications), .key(\.displayDuration), .key(\.hideWhenScreenLocked)]
        case .appearance:
            [.key(\.islandTheme), .key(\.islandAppearance), .key(\.islandWidth), .key(\.animationIntensity), .key(\.interactionFeel), .key(\.density),
             .key(\.homeModuleOrder), .key(\.hiddenHomeModules), .key(\.idleNotchHoverEnabled), .key(\.notchHoverSensitivity), .key(\.longDwellOpensHome)]
        case .notifications:
            [.key(\.expandNotificationOnHover), .key(\.richLinkPreviews), .key(\.downloadOfficialAppIcons), .key(\.captureBannerIcons),
             .key(\.enhancedIPhoneIdentification)]
        case .media:
            [.key(\.showNowPlaying), .key(\.systemWideNowPlaying), .key(\.showTrackChangePeek), .key(\.mediaSkipButtons),
             .key(\.mediaSwipeAction), .key(\.artworkAppearance), .key(\.visualizerStyle), .key(\.syncedLyricsEnabled)]
        case .liveActivities:
            [.key(\.showVolumeHUD), .key(\.showBrightnessHUD), .key(\.replaceSystemVolumeHUD), .key(\.showPowerActivities),
             .key(\.showDeviceActivities), .key(\.showFileTransfers), .key(\.showPrivacyActivities), .key(\.showFocusActivities)]
        case .shelf:
            [.key(\.shelfEnabled), .key(\.shelfRetention)]
        case .clipboard:
            [.key(\.clipboardEnabled), .key(\.clipboardHotKeyEnabled), .key(\.clipboardPersistent), .key(\.clipboardPrivateMode),
             .key(\.clipboardExpiry), .key(\.clipboardMaxItems), .key(\.clipboardCapturesImages), .key(\.clipboardCapturesFiles),
             .key(\.clipboardIgnoredApps), .key(\.clipboardEncrypted)]
        case .calendar:
            [.key(\.timersEnabled), .key(\.calendarEnabled), .key(\.weatherEnabled), .key(\.showWeatherBesideNotch)]
        case .tools:
            [.key(\.productivityShortcutsEnabled), .key(\.dictationPastesText), .key(\.colorPickerEnabled), .key(\.mirrorEnabled),
             .key(\.mirrorCameraID), .key(\.mirrorShowsMirrored), .key(\.showStatsBesideNotch)]
        case .gestures:
            [.key(\.swipeGesturesEnabled), .key(\.hoverExpandsMedia), .key(\.hapticFeedbackEnabled)]
        case .displays:
            [.key(\.noNotchBehavior), .key(\.displayChoice), .key(\.disabledDisplays)]
        case .extensions:
            [.key(\.activityAPIEnabled)]
        case .advanced:
            [.key(\.hideNativeBanner)]
        case .permissions, .about:
            []
        }
    }
}

extension SettingsPane {
    /// The pane's master switch is off (sidebar shows "Off"); nil = no
    /// single switch.
    @MainActor
    func isOff(_ settings: AppSettings) -> Bool {
        switch self {
        case .notifications: !settings.showNotifications
        case .media: !settings.showNowPlaying
        case .shelf: !settings.shelfEnabled
        case .clipboard: !settings.clipboardEnabled
        case .calendar: !settings.calendarEnabled && !settings.timersEnabled
        case .extensions: !settings.activityAPIEnabled
        default: false
        }
    }
}

extension AppSettings {
    /// Restores `pane`'s settings to their defaults.
    func reset(_ pane: SettingsPane) {
        let suite = "reset-\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName: suite) else { return }
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let defaults = AppSettings(defaults: store)
        pane.resets.forEach { $0.apply(self, defaults) }
    }
}
