import Foundation
import Testing
@testable import BartuKit

@MainActor
@Suite("Settings panes")
struct SettingsPaneTests {
    private func fresh() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "panes-\(UUID().uuidString)")!)
    }

    @Test func requestedSectionsExistInOrder() {
        #expect(SettingsPane.allCases.map(\.title) == [
            "General", "Appearance", "Displays", "Gestures",
            "Notifications", "Media", "Live Activities", "Calendar & Timers",
            "Shelf", "Clipboard", "Tools",
            "Agents & Apps",
            "Permissions", "Advanced", "About",
        ])
    }

    @Test func sidebarGroupsCoverEveryPaneOnce() {
        #expect(SettingsPane.Group.allCases.map(\.title) == ["App", "Activities", "Productivity", "Integrations", "Privacy & Info"])
        let grouped = SettingsPane.Group.allCases.flatMap(\.panes)
        #expect(grouped == SettingsPane.allCases)
        #expect(SettingsPane.extensions.group == .integrations)
    }

    @Test func offStateFollowsMasterSwitches() {
        let settings = fresh()
        #expect(!SettingsPane.clipboard.isOff(settings))
        settings.clipboardEnabled = false
        settings.activityAPIEnabled = false
        #expect(SettingsPane.clipboard.isOff(settings))
        #expect(SettingsPane.extensions.isOff(settings))
        #expect(!SettingsPane.appearance.isOff(settings))
    }

    @Test func clipboardResetCoversTheNewOptions() {
        let settings = fresh()
        settings.clipboardExpiry = .day
        settings.clipboardMaxItems = 200
        settings.clipboardIgnoredApps = ["com.example.a"]
        settings.clipboardEncrypted = true
        settings.clipboardPrivateMode = true
        settings.reset(.clipboard)
        #expect(settings.clipboardExpiry == .never && settings.clipboardMaxItems == 60)
        #expect(settings.clipboardIgnoredApps.isEmpty && !settings.clipboardEncrypted && !settings.clipboardPrivateMode)
    }

    @Test func resetRestoresOnlyThatPane() {
        let settings = fresh()
        settings.showNowPlaying = false
        settings.mediaSkipButtons = true
        settings.visualizerStyle = .bars
        settings.islandAppearance = .liquidGlass
        settings.reset(.media)
        #expect(settings.showNowPlaying && !settings.mediaSkipButtons && settings.visualizerStyle == .off)
        #expect(settings.islandAppearance == .liquidGlass) // another pane: untouched
        settings.reset(.appearance)
        #expect(settings.islandAppearance == .classicBlack)
    }

    @Test func resetPersists() {
        let suite = "panes-\(UUID().uuidString)"
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.clipboardPersistent = true
        settings.reset(.clipboard)
        #expect(!AppSettings(defaults: UserDefaults(suiteName: suite)!).clipboardPersistent)
    }

    @Test func everyPaneResetsToFreshDefaults() {
        let settings = fresh()
        // Flip a representative setting everywhere.
        settings.displayDuration = .eight
        settings.density = .compact
        settings.richLinkPreviews = true
        settings.replaceSystemVolumeHUD = true
        settings.shelfRetention = .oneDay
        settings.clipboardHotKeyEnabled = false
        settings.weatherEnabled = true
        settings.mirrorShowsMirrored = false
        settings.hapticFeedbackEnabled = false
        settings.noNotchBehavior = .disabled
        settings.activityAPIEnabled = false
        settings.hideNativeBanner = true
        SettingsPane.allCases.forEach(settings.reset)
        let defaults = fresh()
        #expect(settings.displayDuration == defaults.displayDuration)
        #expect(settings.density == defaults.density)
        #expect(settings.richLinkPreviews == defaults.richLinkPreviews)
        #expect(settings.replaceSystemVolumeHUD == defaults.replaceSystemVolumeHUD)
        #expect(settings.shelfRetention == defaults.shelfRetention)
        #expect(settings.clipboardHotKeyEnabled == defaults.clipboardHotKeyEnabled)
        #expect(settings.weatherEnabled == defaults.weatherEnabled)
        #expect(settings.mirrorShowsMirrored == defaults.mirrorShowsMirrored)
        #expect(settings.hapticFeedbackEnabled == defaults.hapticFeedbackEnabled)
        #expect(settings.noNotchBehavior == defaults.noNotchBehavior)
        #expect(settings.activityAPIEnabled == defaults.activityAPIEnabled)
        #expect(settings.hideNativeBanner == defaults.hideNativeBanner)
    }

    @Test func infoPanesHaveNoReset() {
        #expect(SettingsPane.permissions.resets.isEmpty)
        #expect(SettingsPane.about.resets.isEmpty)
    }

    @Test func appearanceDefaultsToClassicBlack() {
        #expect(fresh().islandAppearance == .classicBlack)
    }
}

@MainActor
@Suite("Permission center")
struct PermissionCenterTests {
    @Test func listsEveryPermissionWithAPurposeAndLink() {
        let items = PermissionCenter.items()
        #expect(Set(items.map(\.id)) == ["accessibility", "automation", "calendars", "reminders", "camera", "microphone", "speech", "screen", "audio"])
        #expect(items.allSatisfy { !$0.purpose.isEmpty && $0.settingsURL != nil && !$0.usedBy.isEmpty })
        #expect(items.filter(\.isRequired).map(\.id) == ["accessibility"])
    }

    @Test func fourStates() {
        #expect(PermissionCenter.resolve(.granted, needed: false) == .granted) // granted always shows
        #expect(PermissionCenter.resolve(.denied, needed: false) == .notNeeded)
        #expect(PermissionCenter.resolve(.denied, needed: true) == .notGranted(asked: true))
        #expect(PermissionCenter.resolve(.notDetermined, needed: true) == .notGranted(asked: false))
        #expect(PermissionCenter.resolve(.unknown("why"), needed: true) == .unavailable("why"))
        #expect([PermissionItem.Status.granted, .notGranted(asked: false), .unavailable(""), .notNeeded].map(\.label)
                == ["Granted", "Not Granted", "Unavailable", "Not Needed"])
    }

    @Test func unusedFeaturesAreNotNeeded() {
        let off = PermissionCenter.items(PermissionContext(calendar: false, mirror: false, visualizer: false))
        let audio = off.first { $0.id == "audio" }!
        #expect(audio.status == .notNeeded)
        let calendars = off.first { $0.id == "calendars" }!
        #expect(calendars.status == .notNeeded || calendars.status == .granted)
    }

    @Test func visualizerStates() {
        let failed = PermissionCenter.items(PermissionContext(visualizer: true, visualizerFailed: true))
        #expect(failed.first { $0.id == "audio" }?.status == .notGranted(asked: true))
        let unknown = PermissionCenter.items(PermissionContext(visualizer: true))
        if case .unavailable = unknown.first(where: { $0.id == "audio" })!.status {} else { Issue.record("expected unavailable") }
    }

    @Test func automationReadsWithoutAsking() {
        #expect(PermissionCenter.automationRaw([noErr, OSStatus(errAEEventNotPermitted)]) == .granted)
        #expect(PermissionCenter.automationRaw([OSStatus(errAEEventNotPermitted)]) == .denied)
        #expect(PermissionCenter.automationRaw([OSStatus(errAEEventWouldRequireUserConsent)]) == .notDetermined)
        if case .unknown = PermissionCenter.automationRaw([]) {} else { Issue.record("no running target is unknown") }
    }

    @Test func onlyFixableProblemsFlagTheSidebar() {
        let notAsked = PermissionItem(id: "camera", title: "Camera", purpose: "p", status: .notGranted(asked: false),
                                      anchor: "a", usedBy: [.tools])
        let denied = PermissionItem(id: "calendars", title: "Calendars", purpose: "p", status: .notGranted(asked: true),
                                    anchor: "a", usedBy: [.calendar])
        let required = PermissionItem(id: "accessibility", title: "Accessibility", purpose: "p", status: .notGranted(asked: false),
                                      isRequired: true, anchor: "a", usedBy: [.notifications])
        #expect(PermissionCenter.panesNeedingAttention([notAsked]).isEmpty)
        #expect(PermissionCenter.panesNeedingAttention([notAsked, denied]) == [.calendar, .permissions])
        #expect(PermissionCenter.panesNeedingAttention([required]) == [.notifications, .permissions])
    }
}
