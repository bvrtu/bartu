import AVFoundation
import AppKit
import ApplicationServices
import EventKit
import Speech

/// Every permission the app can use, why, and its current state. Reading
/// a state never prompts; nothing here asks for access. Each feature asks
/// the first time the user turns it on or uses it.
struct PermissionItem: Identifiable, Equatable, Sendable {
    /// What the system reports, before considering whether it's needed.
    enum Raw: Equatable, Sendable {
        case granted, denied, notDetermined
        /// macOS offers no way to read it (or the hardware is missing).
        case unknown(String)
    }

    /// What Settings shows.
    enum Status: Equatable, Sendable {
        case granted
        /// `asked`: the user said no (vs. never asked yet).
        case notGranted(asked: Bool)
        /// The state can't be known on this Mac; `reason` says why.
        case unavailable(String)
        /// The feature that uses it is off.
        case notNeeded

        var label: String {
            switch self {
            case .granted: "Granted"
            case .notGranted: "Not Granted"
            case .unavailable: "Unavailable"
            case .notNeeded: "Not Needed"
            }
        }

        var detail: String? {
            switch self {
            case .granted, .notNeeded: nil
            case .notGranted(let asked): asked ? "Turned off in System Settings." : "Asked the first time you use the feature."
            case .unavailable(let reason): reason
            }
        }

        var isNotGranted: Bool {
            if case .notGranted = self { return true }
            return false
        }
    }

    /// Something the user should fix (sidebar badge): a required permission
    /// that's missing, or one they turned off while its feature is on. A
    /// feature that simply hasn't asked yet isn't flagged.
    var needsAttention: Bool {
        status == .notGranted(asked: true) || (isRequired && status.isNotGranted)
    }

    let id: String
    let title: String
    let purpose: String
    let status: Status
    /// Needed for the core feature (notifications in the notch).
    var isRequired = false
    /// System Settings › Privacy & Security pane.
    let anchor: String
    /// Settings panes whose features use it.
    var usedBy: [SettingsPane] = []

    var settingsURL: URL? {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }

    /// System Settings can change something: the app is listed there once
    /// it has asked (or, for Accessibility, can be added by hand).
    var offersSystemSettings: Bool {
        status == .notGranted(asked: true) || (isRequired && status.isNotGranted)
    }
}

/// Which features are on, so unused permissions read "Not Needed".
struct PermissionContext: Equatable, Sendable {
    var calendar = false
    var mirror = true
    /// Music / Spotify through Apple Events (system-wide media off).
    var automationMedia = false
    var visualizer = false
    var visualizerFailed = false
    var hasCamera = true
    var askedForAccessibility = false

    @MainActor
    static func current(_ settings: AppSettings, visualizerFailed: Bool) -> PermissionContext {
        PermissionContext(
            calendar: settings.calendarEnabled, mirror: settings.mirrorEnabled,
            automationMedia: settings.showNowPlaying && !settings.systemWideNowPlaying,
            visualizer: settings.visualizerStyle != .off, visualizerFailed: visualizerFailed,
            hasCamera: AVCaptureDevice.default(for: .video) != nil,
            askedForAccessibility: settings.hasRequestedAccessibility
        )
    }
}

enum PermissionCenter {
    /// Granted always shows; otherwise an unneeded permission is "Not Needed".
    static func resolve(_ raw: PermissionItem.Raw, needed: Bool) -> PermissionItem.Status {
        switch raw {
        case .granted: return .granted
        case _ where !needed: return .notNeeded
        case .denied: return .notGranted(asked: true)
        case .notDetermined: return .notGranted(asked: false)
        case .unknown(let reason): return .unavailable(reason)
        }
    }

    static func raw(_ authorization: AVAuthorizationStatus) -> PermissionItem.Raw {
        switch authorization {
        case .authorized: .granted
        case .denied, .restricted: .denied
        default: .notDetermined
        }
    }

    static func raw(_ authorization: EKAuthorizationStatus) -> PermissionItem.Raw {
        switch authorization {
        case .fullAccess, .writeOnly: .granted
        case .denied, .restricted: .denied
        default: .notDetermined
        }
    }

    static func raw(_ authorization: SFSpeechRecognizerAuthorizationStatus) -> PermissionItem.Raw {
        switch authorization {
        case .authorized: .granted
        case .denied, .restricted: .denied
        default: .notDetermined
        }
    }

    /// Apple Events consent for running Music / Spotify, read without asking.
    /// Any granted wins, then any denied; neither running = unknown.
    static func automationRaw(targets: [String] = ["com.apple.Music", "com.spotify.client"]) -> PermissionItem.Raw {
        var results: [OSStatus] = []
        for bundle in targets where !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
            var address = AEAddressDesc()
            let status = bundle.withCString { pointer in
                AECreateDesc(DescType(typeApplicationBundleID), pointer, strlen(pointer), &address)
            }
            guard status == noErr else { continue }
            results.append(AEDeterminePermissionToAutomateTarget(&address, typeWildCard, typeWildCard, false))
            AEDisposeDesc(&address)
        }
        return automationRaw(results)
    }

    static func automationRaw(_ results: [OSStatus]) -> PermissionItem.Raw {
        if results.contains(noErr) { return .granted }
        if results.contains(OSStatus(errAEEventNotPermitted)) { return .denied }
        if results.contains(OSStatus(errAEEventWouldRequireUserConsent)) { return .notDetermined }
        return .unknown("Open Music or Spotify to see this; macOS reports it only for running apps.")
    }

    /// Current states (cheap reads; call when the pane appears).
    @MainActor
    static func items(_ context: PermissionContext = PermissionContext()) -> [PermissionItem] {
        let accessibility: PermissionItem.Raw = AXIsProcessTrusted() ? .granted : (context.askedForAccessibility ? .denied : .notDetermined)
        let camera: PermissionItem.Raw = !context.hasCamera && AVCaptureDevice.authorizationStatus(for: .video) != .authorized
            ? .unknown("No camera is connected.") : raw(AVCaptureDevice.authorizationStatus(for: .video))
        let audio: PermissionItem.Raw = context.visualizerFailed
            ? .denied : .unknown("macOS doesn't report this; it's asked when the visualizer starts.")
        return [
            PermissionItem(id: "accessibility", title: "Accessibility",
                           purpose: "Reads Notification Center banners so they can appear in the notch; also used for paste, swipe gestures, element capture and the optional volume keys.",
                           status: resolve(accessibility, needed: true), isRequired: true, anchor: "Privacy_Accessibility",
                           usedBy: [.notifications, .gestures, .tools]),
            PermissionItem(id: "automation", title: "Automation (Music, Spotify)",
                           purpose: "Play / pause / skip and artwork for Music and Spotify when system-wide media is off.",
                           status: resolve(context.automationMedia ? automationRaw() : .notDetermined, needed: context.automationMedia),
                           anchor: "Privacy_Automation", usedBy: [.media]),
            PermissionItem(id: "calendars", title: "Calendars",
                           purpose: "Upcoming events in Today and Home, and event heads-ups, if you connect Calendar.",
                           status: resolve(raw(EKEventStore.authorizationStatus(for: .event)), needed: context.calendar),
                           anchor: "Privacy_Calendars", usedBy: [.calendar]),
            PermissionItem(id: "reminders", title: "Reminders",
                           purpose: "Due reminders in Today, if you connect Calendar.",
                           status: resolve(raw(EKEventStore.authorizationStatus(for: .reminder)), needed: context.calendar),
                           anchor: "Privacy_Reminders", usedBy: [.calendar]),
            PermissionItem(id: "camera", title: "Camera",
                           purpose: "The Tools mirror, only while it is open.",
                           status: resolve(camera, needed: context.mirror), anchor: "Privacy_Camera", usedBy: [.tools]),
            PermissionItem(id: "microphone", title: "Microphone",
                           purpose: "Dictation, only while you dictate.",
                           status: resolve(raw(AVCaptureDevice.authorizationStatus(for: .audio)), needed: true),
                           anchor: "Privacy_Microphone", usedBy: [.tools]),
            PermissionItem(id: "speech", title: "Speech Recognition",
                           purpose: "Turns dictation into text on this Mac.",
                           status: resolve(raw(SFSpeechRecognizer.authorizationStatus()), needed: true),
                           anchor: "Privacy_SpeechRecognition", usedBy: [.tools]),
            PermissionItem(id: "screen", title: "Screen Recording",
                           purpose: "Screenshots, text-from-screen, and reading app icons from banners.",
                           // macOS can't tell "denied" from "not asked" here.
                           status: resolve(CGPreflightScreenCaptureAccess() ? .granted : .notDetermined, needed: true),
                           anchor: "Privacy_ScreenCapture", usedBy: [.notifications, .tools]),
            PermissionItem(id: "audio", title: "System Audio Recording",
                           purpose: "The optional music visualizer (off by default). Audio is analysed in memory, never recorded.",
                           status: resolve(audio, needed: context.visualizer), anchor: "Privacy_AudioCapture", usedBy: [.media]),
        ]
    }

    /// Panes with a permission the user can fix (sidebar badge).
    static func panesNeedingAttention(_ items: [PermissionItem]) -> Set<SettingsPane> {
        let flagged = items.filter(\.needsAttention)
        return Set(flagged.flatMap(\.usedBy) + (flagged.isEmpty ? [] : [.permissions]))
    }
}
