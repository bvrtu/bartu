#if DEBUG
import AppKit
import Observation

/// DEBUG-only diagnostics: AX dumps, simulated / real test notifications,
/// geometry overlay and the ⌃⌥⌘N hotkey.
@MainActor
@Observable
final class DebugController {
    private(set) var lastDumpSummary: String?
    private(set) var lastDumpURL: URL?
    private(set) var isDelayedDumpPending = false
    let discovery: BannerOwnerDiscovery

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let source: AccessibilityNotificationSource
    @ObservationIgnored private let mockSource: MockNotificationSource
    @ObservationIgnored private let snapshotter: AXSnapshotter
    @ObservationIgnored private let overlay = GeometryDebugOverlay()
    @ObservationIgnored private var hotKey: DebugHotKey?
    @ObservationIgnored private var lastGeometry: (NotchGeometry?, CGRect?) = (nil, nil)

    init(settings: AppSettings, source: AccessibilityNotificationSource, mockSource: MockNotificationSource, snapshotter: AXSnapshotter) {
        self.settings = settings
        self.source = source
        self.mockSource = mockSource
        self.snapshotter = snapshotter
        self.discovery = BannerOwnerDiscovery(snapshotter: snapshotter)

        // A confirmed owner is watched first from now on (persisted, so
        // release builds on this Mac benefit too).
        discovery.onOwnerConfirmed = { [weak settings, weak source] bundleIdentifier in
            Log.accessibility.notice("Banner owner confirmed: \(bundleIdentifier, privacy: .public)")
            settings?.confirmedBannerOwnerBundleIdentifier = bundleIdentifier
            source?.refreshObservedProcesses()
        }
        hotKey = DebugHotKey { [weak mockSource] in mockSource?.fireNext() }
        if hotKey == nil {
            Log.app.notice("DEBUG hotkey ⌃⌥⌘N could not be registered")
        }
        listenForScriptedCommands()
    }

    /// Lets scripts drive the app without UI automation, e.g.
    /// `scripts/debug-command.sh simulate whatsApp`. DEBUG builds only.
    /// Object = command, userInfo is ignored (sandboxed senders can't attach it).
    static let commandNotification = Notification.Name("\(ProductIdentity.bundleIdentifier).debug-command")

    private func listenForScriptedCommands() {
        DistributedNotificationCenter.default().addObserver(
            forName: Self.commandNotification, object: nil, queue: .main
        ) { [weak self] note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated { self?.run(command: command) }
        }
    }

    private func run(command: String) {
        Log.app.info("DEBUG command: \(command, privacy: .public)")
        let fixtures: [String: NotificationFixture] = [
            "whatsApp": .whatsApp, "telegram": .telegram, "mail": .mail, "generic": .genericFallback,
            "messagesLong": .messagesLong, "instagram": .instagramFromIPhone, "calendar": .calendarNoTitle,
            "longSender": .longSender, "short": .shortPeek, "instagramLong": .instagramLong, "grouped": .grouped,
        ]
        switch command {
        case "next": mockSource.fireNext()
        case "burst": simulateBurst()
        case "sameSender": simulateSameSenderBurst()
        case "dump": dumpNow()
        case "autodump": armAutoDump()
        case "overlayOn": setOverlayVisible(true)
        case "overlayOff": setOverlayVisible(false)
        case "postReal": postRealSystemNotification()
        case "probeRemote": probeRemoteStore()
        case "clearIconCache": clearIconCache?()
        case "coverage": runIconCoverage?()
        case "expand": expandCurrent?()
        // Activities (Milestone 2). Synthetic data; never touches the real
        // volume, brightness or player.
        // Status activities (Milestone 3), synthetic states.
        case "statusCharging", "statusUnplug", "statusLow", "statusCritical", "statusFull":
            let base = PowerState(charge: 0.8, isPluggedIn: true, isCharging: true, isCharged: false, minutesToFull: 65, minutesToEmpty: nil)
            let event: PowerEvent = switch command {
            case "statusUnplug": .chargerDisconnected(PowerState(charge: 0.8, isPluggedIn: false, isCharging: false, isCharged: false, minutesToFull: nil, minutesToEmpty: 312))
            case "statusLow": .lowBattery(PowerState(charge: 0.19, isPluggedIn: false, isCharging: false, isCharged: false, minutesToFull: nil, minutesToEmpty: 48))
            case "statusCritical": .criticalBattery(PowerState(charge: 0.09, isPluggedIn: false, isCharging: false, isCharged: false, minutesToFull: nil, minutesToEmpty: 17))
            case "statusFull": .fullyCharged(PowerState(charge: 1, isPluggedIn: true, isCharging: false, isCharged: true, minutesToFull: nil, minutesToEmpty: nil))
            default: .chargerConnected(base)
            }
            submitStatus?(PowerEventDetector.activity(for: event))
        case "statusAirPods":
            submitStatus?(DeviceRules.activity(for: .connected(name: "AirPods Pro", batteries: nil)))
        case "statusAirPodsBattery":
            submitStatus?(DeviceRules.activity(for: .connected(name: "AirPods Pro", batteries: DeviceBatteries(left: 0.8, right: 0.75, caseLevel: 0.4, main: nil))))
        case "statusHeadphonesOff":
            submitStatus?(DeviceRules.activity(for: .disconnected(name: "Studio Headphones")))
        case "statusCamera": submitStatus?(PrivacyRules.activity(for: .started(.camera)))
        case "statusCameraOff": submitStatus?(PrivacyRules.activity(for: .stopped(.camera)))
        case "statusMic": submitStatus?(PrivacyRules.activity(for: .started(.microphone)))
        case "statusFocusOn", "statusFocusOff":
            let dnd = FocusState(modeIdentifier: "com.apple.donotdisturb.mode.default", name: "Do Not Disturb", symbol: "moon.fill")
            if let item = command == "statusFocusOn" ? FocusParser.activity(for: nil, new: dnd) : FocusParser.activity(for: dnd, new: nil) {
                submitStatus?(item)
            }
        case "hudVolume": submitHUD?(HUDContent(kind: .volume, level: 0.56, isMuted: false))
        case "hudMute": submitHUD?(HUDContent(kind: .volume, level: 0.56, isMuted: true))
        case "hudBrightness": submitHUD?(HUDContent(kind: .displayBrightness, level: 0.75, isMuted: false))
        case "hudKeyboard": submitHUD?(HUDContent(kind: .keyboardBrightness, level: nil, isMuted: false))
        default:
            if command.hasPrefix("pointer:") {
                DebugPointerDriver.run(String(command.dropFirst("pointer:".count)))
                return
            }
            if mediaCommand?(command) == true { return }
            if dashboardCommand?(command) == true { return }
            if let fixture = fixtures[command] { simulate(fixture) }
        }
    }

    // MARK: Geometry overlay

    func geometryChanged(_ geometry: NotchGeometry?, panelFrame: CGRect?) {
        lastGeometry = (geometry, panelFrame)
        if settings.showGeometryOverlay {
            overlay.update(geometry: geometry ?? NotchGeometryResolver.resolve(noNotchBehavior: .simulatedIsland), panelFrame: panelFrame)
        }
    }

    func setOverlayVisible(_ visible: Bool) {
        settings.showGeometryOverlay = visible
        if visible {
            let geometry = lastGeometry.0 ?? NotchGeometryResolver.resolve(noNotchBehavior: .simulatedIsland)
            overlay.update(geometry: geometry, panelFrame: lastGeometry.1)
        } else {
            overlay.hide()
        }
    }

    // MARK: AX dumps

    func dumpNow() {
        Task { await dump(reason: "manual") }
    }

    /// Waits so the user can make a notification appear first.
    func dumpAfterDelay(seconds: Double = 5) {
        guard !isDelayedDumpPending else { return }
        isDelayedDumpPending = true
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            isDelayedDumpPending = false
            await dump(reason: "delayed \(Int(seconds)) s")
        }
    }

    /// Arms the CGWindowList banner-owner discovery (see `BannerOwnerDiscovery`):
    /// the next banner that appears within 10 s is traced to its owner
    /// process, which is AX-dumped together with Notification Center and
    /// UserNotificationCenter while the banner is on screen.
    func armAutoDump() {
        discovery.arm()
    }

    var isAutoDumpArmed: Bool { discovery.isArmed }

    func forgetConfirmedOwner() {
        settings.confirmedBannerOwnerBundleIdentifier = nil
        source.refreshObservedProcesses()
    }

    func revealDumpsFolder() {
        let directory = AXTreeDumper.directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([lastDumpURL ?? directory])
    }

    private func dump(reason: String) async {
        do {
            let dump = try await AXTreeDumper.dumpNotificationCenter(snapshotter: snapshotter, reason: reason)
            record(dump)
        } catch {
            lastDumpSummary = "Dump failed: \(error.localizedDescription)"
        }
    }

    private func record(_ dump: AXTreeDumper.Dump) {
        lastDumpSummary = dump.summary
        lastDumpURL = dump.textURL
        revealDumpsFolder()
    }

    // MARK: Remote (iPhone Mirroring) notification store

    private(set) var remoteStoreStatus: String?
    /// Set by the environment (the icon service lives there).
    @ObservationIgnored var clearIconCache: (() -> Void)?
    @ObservationIgnored var runIconCoverage: (() -> Void)?
    @ObservationIgnored var expandCurrent: (() -> Void)?
    @ObservationIgnored var submitHUD: ((HUDContent) -> Void)?
    @ObservationIgnored var submitStatus: (((id: String, priority: ActivityPriority, duration: TimeInterval, content: StatusContent)) -> Void)?
    /// Dashboard commands (shelf / clipboard fixtures, open / close).
    @ObservationIgnored var dashboardCommand: ((String) -> Bool)?
    /// Media commands (`DebugMediaDriver`); returns false if not handled.
    @ObservationIgnored var mediaCommand: ((String) -> Bool)?

    /// Reads the mirrored-notification store from *this* process (its own
    /// permissions, not the terminal's) and logs identifiers only.
    func probeRemoteStore() {
        Task.detached(priority: .utility) {
            let availability = RemoteNotificationStore.probe()
            var summary = "[RemoteNotifications] readable=\(availability == .available) \(availability.label)"
            if availability == .available {
                do {
                    let apps = try RemoteNotificationStore.loadLibrary()
                    let interesting = apps.filter { ["net.whatsapp.WhatsApp", "com.burbn.instagram"].contains($0.bundleIdentifier) }
                    summary += " apps=\(apps.count) " + interesting.map { "\($0.bundleIdentifier)→\($0.storageIdentifier ?? "-")" }.joined(separator: " ")
                } catch {
                    summary += " Library.plist decode failed: \(error.localizedDescription)"
                }
            }
            Log.accessibility.notice("\(summary, privacy: .public)")
            await MainActor.run { [summary] in self.remoteStoreStatus = summary }
        }
    }

    // MARK: Test notifications

    func simulate(_ fixture: NotificationFixture) { mockSource.fire(fixture) }
    func simulateBurst() { mockSource.fireBurst() }
    func simulateSameSenderBurst() { mockSource.fireSameSenderBurst() }

    /// Posts a *real* macOS notification (attributed to Script Editor /
    /// osascript) to exercise the whole Accessibility capture path.
    func postRealSystemNotification() {
        let script = #"display notification "Neredesin?" with title "Ayşe" subtitle "Bartu capture test""#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        do {
            try process.run()
        } catch {
            Log.app.error("osascript failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
