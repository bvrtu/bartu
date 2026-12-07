#if DEBUG
import AppKit
import ScreenCaptureKit
import ApplicationServices
import Quartz
import SwiftUI

/// DEBUG tooling wired into the running app: the `DebugController`
/// (AX dumps, simulation, overlays) and every `scripts/debug-command.sh`
/// command (fixtures, renders, live checks). Nothing here exists in
/// Release builds. See `docs/DEBUGGING.md`.
@MainActor
final class DebugEnvironment {
    unowned let env: AppEnvironment
    let controller: DebugController
    private lazy var demoTour = DebugDemoTour(
        env: env, command: { [controller] in controller.run(command: $0) }, simulate: { [controller] in controller.simulate($0) })

    init(env: AppEnvironment) {
        self.env = env
        controller = DebugController(settings: env.settings, source: env.accessibilitySource, mockSource: env.mockSource,
                                     snapshotter: env.snapshotter)
        controller.clearIconCache = { [officialIcons = env.officialIcons] in officialIcons.clearCache() }
        controller.expandCurrent = { [coordinator = env.coordinator] in coordinator.expandNotification() }
        controller.submitStatus = { [unowned env] item in env.modules.showStatus(item) }
        controller.submitHUD = { [activities = env.activities] hud in
            activities.submit(id: "hud.\(hud.kind.rawValue)", priority: .userHUD, presentation: .compact,
                              content: .hud(hud), duration: SystemLevelMonitor.hudDuration)
        }
        let mediaDriver = DebugMediaDriver(module: env.nowPlaying, artwork: env.artwork, coordinator: env.coordinator)
        controller.mediaCommand = { mediaDriver.run($0) }
        controller.dashboardCommand = { [weak self] command in self?.run(command) ?? false }
        controller.runIconCoverage = { [weak self] in
            Task { @MainActor in _ = await self?.writeIconCoverageReport() }
        }
        env.windowController.onGeometryChanged = { [controller] geometry, frame in
            controller.geometryChanged(geometry, panelFrame: frame)
        }
    }

    /// App-level debug commands. Returns false if `command` isn't one.
    private func run(_ command: String) -> Bool {
        let env = env
        switch command {
        case "fontProbe":
            let font = IslandTypography.system(16, .semibold)
            Log.app.notice("[Fonts] theme=\(IslandTheme.current.rawValue, privacy: .public) title=\(font.fontName, privacy: .public) pixel=\(IslandFonts.pixel(size: 16, weight: .semibold)?.fontName ?? "nil", privacy: .public)")
            return true
        case "muteReal":
            // Visual checks: real notifications are dropped (fixtures still show).
            env.router.demoMuted = true
            return true
        case "unmuteReal":
            env.router.demoMuted = false
            return true
        case let c where c.hasPrefix("theme:"):
            if let theme = IslandTheme(rawValue: String(c.dropFirst("theme:".count))) { env.settings.islandTheme = theme }
            return true
        case let c where c.hasPrefix("snapshotIsland:"):
            // Captures only Bartu's own island window (never other apps).
            let path = String(c.dropFirst("snapshotIsland:".count))
            guard let window = env.windowController.panel else { return true }
            let windowID = CGWindowID(window.windowNumber)
            Task { @MainActor in
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    guard let target = content.windows.first(where: { $0.windowID == windowID }) else { return }
                    let filter = SCContentFilter(desktopIndependentWindow: target)
                    let config = SCStreamConfiguration()
                    config.width = Int(target.frame.width * 2)
                    config.height = Int(target.frame.height * 2)
                    config.showsCursor = false
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: path))
                } catch {
                    Log.app.error("[Debug] snapshotIsland failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            return true
        case let c where c.hasPrefix("learnBannerIcon:"):
            // learnBannerIcon:<app name>=<png path> — as if a banner showed it.
            let parts = String(c.dropFirst("learnBannerIcon:".count)).split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let image = NSImage(contentsOfFile: parts[1]) else { return true }
            let learned = env.officialIcons.learnBannerIcon(image, appName: parts[0])
            Log.app.notice("[Debug] learnBannerIcon \(parts[0], privacy: .public): \(learned, privacy: .public)")
            return true
        case let c where c.hasPrefix("resolveIcon:"):
            // Resolves an app name through the full v2 pipeline (identity only).
            let name = String(c.dropFirst("resolveIcon:".count))
            Task { @MainActor in
                let outcome = await env.officialIcons.resolveOfficial(appName: name, title: nil, body: nil, capturedAt: Date())
                let sync = env.resolver.resolve(appName: name, bundleIdentifier: nil)
                Log.app.notice("[ResolveIcon] \(name, privacy: .public) → \(outcome.artwork?.source.rawValue ?? "none", privacy: .public) \(outcome.artwork?.bundleIdentifier ?? outcome.failure?.rawValue ?? "-", privacy: .public); next notification: \(sync.iconSource.rawValue, privacy: .public)")
            }
        case "migrationState":
            // Counts only — never contents.
            let defaults = UserDefaults.standard
            let mappings = env.officialIcons.mappings.mappings
            Log.app.notice("[MigrationState] completed=\(defaults.bool(forKey: StorageMigrator.Marker.completed)) attempts=\(defaults.integer(forKey: StorageMigrator.Marker.attempts)) from=\(defaults.string(forKey: StorageMigrator.Marker.migratedFrom) ?? "-", privacy: .public) noticePending=\(defaults.bool(forKey: StorageMigrator.Marker.noticePending)) clipboardItems=\(env.clipboard.items.count) boards=\(env.clipboard.boards.count) observedApps=\(env.settings.observedApplications.count) mappings=\(mappings.count) userMappings=\(mappings.values.filter { $0.source.isUserChoice }.count) integrations=\(env.extensions.registry.integrations.count) persistent=\(env.settings.clipboardPersistent) encrypted=\(env.settings.clipboardEncrypted)")
        case "keychainQA":
            // Real Keychain, dedicated QA services (created by the test harness
            // with `security add-generic-password -A`, removed afterwards).
            let legacy = KeychainClipboardKeyStore(service: "com.bartuerdem.NotchNotifications.clipboard.qa")
            let current = KeychainClipboardKeyStore(service: "com.bartuerdem.Bartu.clipboard.qa")
            current.delete()
            let store = MigratingClipboardKeyStore(current: current, legacy: [legacy])
            let before = (current: current.exists(), legacy: legacy.exists())
            let key = store.load()
            let copied = current.load()
            let same = key.flatMap { k in copied.map { MigratingClipboardKeyStore.same(k, $0) } } == true
            let legacyKept = legacy.exists()
            let again = store.load().flatMap { k in key.map { MigratingClipboardKeyStore.same(k, $0) } } == true
            current.delete()
            Log.app.notice("[KeychainQA] before current=\(before.current) legacy=\(before.legacy) loaded=\(key != nil) copiedAndVerified=\(same) legacyKept=\(legacyKept) secondLoadSame=\(again) unreadableLegacy=\(store.hasUnreadableLegacyKey)")
        case "inspectIdentity":
            DebugBannerIdentityInspector.arm(count: 6)
        case "proximityTest", "proximityTestDesktop":
            DebugProximityTest.fullScreen = command == "proximityTest"
            DebugProximityTest.describeIsland = { [coordinator = env.coordinator] in
                "\(coordinator.shown?.id ?? "none")/\(coordinator.interaction)"
            }
            let proximity = env.windowController.proximity
            DebugProximityTest.run(
                isIdlePresence: { [coordinator = env.coordinator] in coordinator.isIdlePresence },
                proximityInside: { proximity.isInside },
                observeTransitions: { count in
                    let original = proximity.onChange
                    proximity.onChange = { inside in
                        count()
                        let top = NSScreen.screens.first?.frame.maxY ?? 0
                        Log.app.notice("[ProximityTest] \(inside ? "enter" : "leave") at \(Int(top - NSEvent.mouseLocation.y)) pt from top")
                        original?(inside)
                    }
                })
        case "proximityWatch":
            // Manual full-screen QA: moves nothing, only logs what the REAL
            // pointer does. "from top" > 0 at enter means the island reacted
            // before the pointer reached the menu-bar reveal edge.
            let proximity = env.windowController.proximity
            let original = proximity.onChange
            proximity.onChange = { inside in
                let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.screens.first
                let point = NSEvent.mouseLocation
                let fromTop = Int(((screen?.frame.maxY ?? 0) - point.y).rounded())
                let fromCenter = Int((point.x - (screen?.frame.midX ?? 0)).rounded())
                Log.app.notice("[ProximityWatch] \(inside ? "enter" : "leave") at \(fromTop) pt from top, \(fromCenter) pt from notch center; zone entry=\(String(describing: proximity.zone?.entry), privacy: .public) exit=\(String(describing: proximity.zone?.exit), privacy: .public)")
                original?(inside)
            }
            Log.app.notice("[ProximityWatch] armed until relaunch; screen=\(String(describing: NSScreen.screens.first?.frame), privacy: .public) notch=\(String(describing: env.windowController.geometry?.notchRect), privacy: .public) entry=\(String(describing: proximity.zone?.entry), privacy: .public) exit=\(String(describing: proximity.zone?.exit), privacy: .public)")
        case "elementProbe":
            // The menu bar's right end (clock / Control Center): system UI, no user content.
            let width = NSScreen.screens.first?.frame.width ?? 0
            ElementPicker.probe(at: CGPoint(x: width - 40, y: 10)) { Log.app.notice("[ElementProbe] \($0, privacy: .public)") }
        case "demoTour": demoTour.start()
        case "demoTourNow": demoTour.start(delay: 0.5)
        case "demoStop": demoTour.stop()
        case "shelfFill": env.shelf.add(DebugDashboardFixtures.demoFiles())
        // Same path as ⌘Q / the menu's Quit (applicationWillTerminate).
        case "quit": NSApp.terminate(nil)
        case "shelfClear": env.shelf.clear()
        case "shelfSelect": env.shelf.selection = Set(env.shelf.items.prefix(2).map(\.id))
        case "shelfSelectImage": env.shelf.selection = Set(env.shelf.items.filter { $0.name.hasSuffix(".png") }.map(\.id))
        case "shelfOpen": env.coordinator.openDashboard(.shelf)
        case "dropZone": env.coordinator.dragEntered()
        case "dropZoneOff": env.coordinator.dragExited()
        case "clipFill": DebugDashboardFixtures.clipboardItems().forEach(env.clipboard.insert)
        case "clipOpen": env.coordinator.openDashboard(.clipboard, keyFocus: true)
        case "clipSearch": env.clipboard.query = "apple"
        case "clipSearchOff": env.clipboard.query = ""
        case "dashClose": env.coordinator.closeDashboard()
        case "timer5s": env.timers.startCountdown(5)
        case "timer25": env.timers.startCountdown(25 * 60)
        case "stopwatch": env.timers.startStopwatch()
        case "pomodoro": env.timers.startPomodoro()
        case "timersClear": env.timers.timers.map(\.id).forEach(env.timers.cancel)
        case "timersOpen": env.coordinator.openDashboard(.timers)
        case "todayOpen": env.coordinator.openDashboard(.today)
        case "calendarOpen": env.coordinator.openDashboard(.calendar)
        case "todayFixtures":
            let module = CalendarModule(provider: DebugCalendarProvider(), scheduler: MainActorScheduler())
            module.start()
            env.dashboard.calendar = module
            env.dashboard.calendarEnabled = { true }
            env.dashboard.weatherEnabled = { true }
            env.weather.setDebugSnapshot(DebugCalendarProvider.weatherSnapshot())
        case "calendarNudge":
            let event = CalendarEvent(id: "demo", title: "Design review", start: Date().addingTimeInterval(600),
                                      end: Date().addingTimeInterval(4200), isAllDay: false, location: "Room 4", color: [0.3, 0.5, 1],
                                      joinURL: URL(string: "https://meet.google.com/demo-demo-demo"))
            env.activities.submit(id: "calendar", priority: .deviceConnection, presentation: .compact,
                                   content: .status(CalendarModule.nudgeContent(for: event, startsIn: 600)), duration: 6)
        case "annotateDemo":
            // A drawn demo image (no user content) with sample marks.
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-demo.png")
            let image = DebugMediaDriver.artwork(.colorful)
            guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
                  (try? png.write(to: url)) != nil,
                  let document = AnnotationWindowController.show(url, save: { _, _ in }) else { return true }
            for (tool, from, to) in [(AnnotationMark.Tool.arrow, CGPoint(x: 40, y: 250), CGPoint(x: 150, y: 150)),
                                     (.rectangle, CGPoint(x: 170, y: 40), CGPoint(x: 280, y: 120)),
                                     (.redact, CGPoint(x: 20, y: 30), CGPoint(x: 120, y: 90)),
                                     (.blur, CGPoint(x: 180, y: 180), CGPoint(x: 280, y: 280)),
                                     (.step, CGPoint(x: 60, y: 160), CGPoint(x: 60, y: 160)),
                                     (.step, CGPoint(x: 230, y: 150), CGPoint(x: 230, y: 150))] {
                document.tool = tool
                document.begin(at: from)
                document.extend(to: to)
                document.end()
            }
            document.tool = .text
            document.color = .white
            document.begin(at: CGPoint(x: 30, y: 200))
            document.placeText("Click here")
            document.frame = ExportFrame(background: .ocean, padding: .medium)
            Log.app.info("[Annotate] window=\(AnnotationWindowController.lastWindowNumber ?? -1)")
        case let pane where pane.hasPrefix("settings:"):
            let name = String(pane.dropFirst("settings:".count))
            let number = env.debugShowSettings?(SettingsPane(rawValue: name))
            Log.app.info("[Settings] window=\(number ?? -1) pane=\(name, privacy: .public)")
        case "annotateClose":
            AnnotationWindowController.closeAll()
        case "quickLookTest":
            // Fixture shelf files only (shelfFill); previews the first, logs, closes.
            guard let first = env.shelf.items.first else { return true }
            env.coordinator.openDashboard(.shelf)
            env.shelf.selection = [first.id]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                env.dashboard.quickLookSelection()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    let panel = QLPreviewPanel.shared()
                    Log.app.info("[QuickLook] visible=\(panel?.isVisible ?? false) items=\(QuickLookController.shared.urls.count) controlled=\(panel?.dataSource != nil)")
                    panel?.orderOut(nil)
                    env.coordinator.closeDashboard()
                }
            }
        case "volumeKeyTest":
            // One synthetic volume-up, then volume-down: net zero change.
            @MainActor func key(_ code: Int, down: Bool) {
                let data1 = (code << 16) | ((down ? 0xA : 0xB) << 8)
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
                                   timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)?
                    .cgEvent?.post(tap: .cghidEventTap)
            }
            let device = SystemLevelMonitor.defaultOutputDevice()
            let before = VolumeControl.level(device) ?? -1
            key(0, down: true); key(0, down: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let after = VolumeControl.level(device) ?? -1
                key(1, down: true); key(1, down: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    let restored = VolumeControl.level(device) ?? -1
                    Log.app.info("[VolumeKeys] tap=\(env.volumeKeys.isRunning) consumed=\(env.volumeKeys.consumedCount) before=\(before) afterUp=\(after) afterDown=\(restored)")
                }
            }
        case "renderExpanded":
            // Fixture text written for the render; the action is inert here.
            guard let geometry = env.windowController.geometry else { return true }
            var sample = CapturedNotification(appName: "Messages", bundleIdentifier: "com.apple.MobileSMS",
                title: "Sample Sender", subtitle: nil,
                body: "The build is green — notes are at https://www.example.com/release-notes", appIcon:
                    NSWorkspace.shared.icon(forFile: "/System/Applications/Messages.app"),
                receivedAt: Date().addingTimeInterval(-120), source: .iPhoneMirroring, coalescedCount: 2)
            sample.actions = [NotificationAction(title: "Reply", rawName: "Name:Reply",
                                                 banner: AXElementHandle(element: AXUIElementCreateApplication(getpid())))]
            DebugRenderer.renderNotification(sample, geometry: geometry, name: "notification-expanded", mode: .expanded)
            DebugRenderer.renderNotification(sample, geometry: geometry, name: "notification-peek-stack", queued: 3)
            // A merged group of three (fixture text).
            var group = CapturedNotification(appName: "WhatsApp", bundleIdentifier: nil, title: "Sample Sender", subtitle: nil,
                                             body: "Are you coming tonight?", appIcon: sample.appIcon,
                                             receivedAt: Date().addingTimeInterval(-600), source: .iPhoneMirroring)
            for (body, ago) in [("I'm at the café by the station", -240.0), ("Bring the charger please", -30.0)] {
                group = group.merging(CapturedNotification(appName: "WhatsApp", bundleIdentifier: nil, title: "Sample Sender",
                                                           subtitle: nil, body: body, appIcon: sample.appIcon,
                                                           receivedAt: Date().addingTimeInterval(ago), source: .iPhoneMirroring))
            }
            DebugRenderer.renderNotification(group, geometry: geometry, name: "notification-group-expanded", mode: .expanded)
            DebugRenderer.renderNotification(group, geometry: geometry, name: "notification-group-peek")
        case "renderPill":
            let screen = NSScreen.main ?? NSScreen.screens[0]
            let pill = NotchGeometryResolver.simulatedGeometry(for: screen)
            let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Mail.app")
            DebugRenderer.renderNotification(CapturedNotification(appName: "Mail", bundleIdentifier: "com.apple.mail",
                title: "Apple", subtitle: nil, body: "Your receipt is ready.", appIcon: icon, source: .macApplication),
                geometry: pill, name: "pill-notification")
            @MainActor func render(_ id: String, _ content: ActivityContent, _ interaction: IslandInteractionState = .compact) {
                DebugRenderer.renderActivity(
                    IslandActivity(id: id, priority: .ambient, presentation: .compact, content: content, expiresAt: nil, updatedAt: Date()),
                    interaction: interaction, geometry: pill, coordinator: env.coordinator, services: env.dashboard, name: id)
            }
            render("pill-hud", .hud(HUDContent(kind: .volume, level: 0.6, isMuted: false)))
            render("pill-timer", .timer(IslandTimer(id: UUID(), kind: .countdown(duration: 300), runningSince: Date())))
            render("pill-status", .status(DeviceRules.activity(for: .connected(name: "AirPods Pro",
                batteries: DeviceBatteries(left: 0.8, right: 0.75, caseLevel: 0.4))).content))
        case "ocrDemo":
            // OCR on a rendered sample (no screen capture).
            let image = NSImage(size: NSSize(width: 520, height: 120), flipped: false) { rect in
                NSColor.white.setFill(); rect.fill()
                ("Invoice 2026-0917\nTotal due: 1.250,00 TL" as NSString).draw(at: NSPoint(x: 20, y: 30),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
                return true
            }
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let text = CaptureService.recognizeText(in: cg) {
                env.productivity.showText(TextResult(kind: .ocr, title: "Text copied · demo", text: text), duration: 10)
            }
        case "translateDemo":
            Task { @MainActor in
                switch await env.productivity.translation.translateSelection("The meeting moved to tomorrow at 10:30. Please bring the final slides.") {
                case .success(let result): env.productivity.showText(result, duration: 14)
                case .failure(let failure): env.productivity.showText(TranslationService.message(for: failure), duration: 5)
                }
            }
        case let c where c.hasPrefix("extClick:"):
            // extClick:<client id>:<action id> — as if the user clicked it.
            let parts = c.split(separator: ":").map(String.init)
            if parts.count == 3, let key = env.extensions.activities.keys.first(where: { $0.hasSuffix("#" + parts[1]) }) {
                env.extensions.perform(action: parts[2], on: key)
            }
        case "extForgetAll":
            for id in env.extensions.registry.integrations.keys { env.extensions.forget(id) }
        case "extApproveAll":
            for key in env.extensions.pendingRegistrationKeys {
                env.extensions.perform(action: "allow", on: key)
            }
        case "extState":
            let summary = env.extensions.activities.values.map { "\($0.senderName)|\($0.title)|\($0.state?.rawValue ?? "-")" }.sorted()
            Log.app.info("[Ext] integrations=\(env.extensions.registry.integrations.values.map { "\($0.name)=\($0.isRevoked ? "revoked" : "active")" }.sorted(), privacy: .public) activities=\(summary, privacy: .public)")
        case "lockSim": env.lifecycle.screenLockChanged(true)
        case "unlockSim": env.lifecycle.screenLockChanged(false)
        case "statsOpen": env.coordinator.openDashboard(.stats)
        case "toolsOpen": env.coordinator.openDashboard(.tools)
        case "colorFixtures":
            [PickedColor(red: 0.22, green: 0.47, blue: 0.96), PickedColor(red: 1, green: 0.62, blue: 0.2),
             PickedColor(red: 0.3, green: 0.85, blue: 0.45), PickedColor(red: 0.93, green: 0.3, blue: 0.45)]
                .reversed().forEach(env.colors.add)
        case "renderRC":
            // Deterministic release-candidate states: fixtures only, no live
            // stores (no dashboards), fixed times, so renders compare 1:1.
            guard let geometry = env.windowController.geometry else { return true }
            @MainActor func render(_ id: String, _ content: ActivityContent, _ interaction: IslandInteractionState = .compact) {
                DebugRenderer.renderActivity(
                    IslandActivity(id: id, priority: .ambient, presentation: .compact, content: content, expiresAt: nil, updatedAt: Date()),
                    interaction: interaction, geometry: geometry, coordinator: env.coordinator, services: env.dashboard, name: "rc-" + id,
                    context: env.windowController.viewModel.dashboardContext)
            }
            let countdown = IslandTimer(id: UUID(), kind: .countdown(duration: 25 * 60), label: "Focus", elapsedBeforeRun: 7 * 60)
            render("timer-wings", .timer(countdown))
            render("timer-strip", .timer(countdown), .hovered)
            var running = countdown
            running.runningSince = Date()
            render("timer-strip-running", .timer(running), .hovered)
            let meeting = CalendarEvent(id: "rc", title: "Design review", start: Date().addingTimeInterval(300),
                                        end: Date().addingTimeInterval(3900), isAllDay: false, location: nil, color: [0.3, 0.5, 1],
                                        joinURL: URL(string: "https://meet.google.com/demo-demo-demo"))
            render("calendar-join", .status(CalendarModule.nudgeContent(for: meeting, startsIn: 300)))
            let lunch = CalendarEvent(id: "rc2", title: "Lunch", start: Date().addingTimeInterval(600),
                                      end: Date().addingTimeInterval(4200), isAllDay: false, location: "Café", color: [0.3, 0.8, 0.5])
            render("calendar-plain", .status(CalendarModule.nudgeContent(for: lunch, startsIn: 600)))
            render("timer-done", .status(StatusContent(kind: .timerDone, symbol: "bell.fill", tint: .orange,
                                                       title: "Timer done", subtitle: "Focus · 25 min", accessibilityLabel: "")))
            render("airpods", .status(DeviceRules.activity(for: .connected(name: "AirPods Pro",
                batteries: DeviceBatteries(left: 0.8, right: 0.75, caseLevel: 0.4))).content))
            _ = run("renderExpanded")
        case "renderHUD":
            // Compact HUD / power / device states from fixtures (no live data).
            guard let geometry = env.windowController.geometry else { return true }
            @MainActor func render(_ id: String, _ content: ActivityContent, _ interaction: IslandInteractionState = .compact) {
                DebugRenderer.renderActivity(
                    IslandActivity(id: id, priority: .ambient, presentation: .compact, content: content, expiresAt: nil, updatedAt: Date()),
                    interaction: interaction, geometry: geometry, coordinator: env.coordinator, services: env.dashboard, name: "hud-" + id,
                    context: env.windowController.viewModel.dashboardContext)
            }
            render("volume", .hud(HUDContent(kind: .volume, level: 0.62, isMuted: false)))
            render("volume-low", .hud(HUDContent(kind: .volume, level: 0.18, isMuted: false)))
            render("volume-muted", .hud(HUDContent(kind: .volume, level: 0.62, isMuted: true)))
            render("brightness", .hud(HUDContent(kind: .displayBrightness, level: 0.45, isMuted: false)))
            func power(_ id: String, _ event: PowerEvent) { render(id, .status(PowerEventDetector.activity(for: event).content)) }
            let state = { (charge: Double, plugged: Bool) in
                PowerState(charge: charge, isPluggedIn: plugged, isCharging: plugged, isCharged: charge >= 1,
                           minutesToFull: plugged ? 48 : nil, minutesToEmpty: plugged ? nil : 25)
            }
            power("charging", .chargerConnected(state(0.72, true)))
            power("unplugged", .chargerDisconnected(state(0.72, false)))
            power("low", .lowBattery(state(0.15, false)))
            power("critical", .criticalBattery(state(0.05, false)))
            power("full", .fullyCharged(state(1, true)))
            render("airpods", .status(DeviceRules.activity(for: .connected(name: "AirPods Pro",
                batteries: DeviceBatteries(left: 0.8, right: 0.75, caseLevel: 0.4))).content))
            render("airpods-low", .status(DeviceRules.activity(for: .connected(name: "AirPods Pro",
                batteries: DeviceBatteries(left: 0.12, right: 0.64, caseLevel: nil))).content))
            render("headphones-off", .status(DeviceRules.activity(for: .disconnected(name: "AirPods Pro")).content))
            render("camera", .status(PrivacyRules.activity(for: .started(.camera)).content))
            render("mic", .status(PrivacyRules.activity(for: .started(.microphone)).content))
            render("mic-off", .status(PrivacyRules.activity(for: .stopped(.microphone)).content))
            if let focus = FocusParser.activity(for: nil, new: FocusState(modeIdentifier: "com.apple.donotdisturb.mode.default", name: "Do Not Disturb", symbol: "moon.fill")) {
                render("focus", .status(focus.content))
            }
            // File transfers: live percent + ring, then the finished card.
            var transfers = FileTransferBoard()
            let download = FileTransfer(id: UUID(), name: "Xcode_27.xip", url: URL(fileURLWithPath: "/tmp/Xcode_27.xip"),
                                        operation: .downloading, fraction: 0, startedAt: Date(timeIntervalSinceNow: -5))
            transfers.began(download)
            transfers.update(download.id, fraction: 0.64)
            if case .progress(let content) = transfers.snapshot(at: Date()) { render("download", .status(content)) }
            transfers.update(download.id, fraction: 1)
            if case .finished(let content) = transfers.ended(download.id, at: Date()) { render("download-done", .status(content)) }
            func agent(_ name: String, _ state: AgentState, _ title: String, _ progress: Double?, _ actions: [ExternalActivityRequest.Action] = [],
                       app: String? = nil, source: String = "Claude Code") {
                render(name, .external(ExternalActivity(key: "demo", clientID: "demo", senderName: source, source: source,
                    title: title, subtitle: "bartu · main", icon: source == "Claude Code" ? "sparkles" : "terminal", state: state, progress: progress, app: app,
                    actions: actions, startedAt: Date(timeIntervalSinceNow: -240), updatedAt: Date())), .hovered)
            }
            agent("agent-working", .working, "Refactoring the parser", 0.72)
            agent("agent-approve", .needsAction, "Claude needs your permission to use Bash", nil, app: "com.apple.Terminal")
            agent("script-approve", .needsAction, "Deploy to production?", nil, [.init(id: "approve", title: "Approve"), .init(id: "deny", title: "Deny")], source: "deploy.sh")
            agent("agent-done", .completed, "All 589 tests passed", 1)
            render("shortcut-message", .status(StatusContent(kind: .message, symbol: "cup.and.saucer.fill", tint: .indigo,
                                                             title: "Coffee break", subtitle: "Back in 10 minutes",
                                                             accessibilityLabel: "Coffee break")))
            if let track = env.nowPlaying.current, track.trackIdentifier?.hasPrefix("demo:") == true {
                DebugRenderer.renderActivity(
                    IslandActivity(id: "media", priority: .passiveMedia, presentation: .compact, content: .nowPlaying(track),
                                   expiresAt: nil, updatedAt: Date()),
                    interaction: .compact, geometry: geometry, coordinator: env.coordinator, services: env.dashboard,
                    name: "hud-media-wings", nowPlaying: env.nowPlaying, artwork: env.artwork)
            }
        case "renderDashFixtures":
            // Every dashboard tab from an isolated, fixture-only set of stores:
            // never the user's shelf, clipboard, calendar, weather or timers.
            guard let geometry = env.windowController.geometry else { return true }
            let suite = "com.bartuerdem.Bartu.fixtures"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("bartu-fixtures", isDirectory: true)
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let shelf = ShelfStore(defaults: defaults, generatedDirectory: scratch)
            shelf.add(DebugDashboardFixtures.demoFiles())
            shelf.selection = Set(shelf.items.prefix(1).map(\.id))
            let clipboard = ClipboardStore(pasteboard: NSPasteboard(name: NSPasteboard.Name(suite)),
                                           fileURL: scratch.appendingPathComponent("clipboard.json"))
            DebugDashboardFixtures.clipboardItems().forEach(clipboard.insert)
            let fixtures = DashboardServices(shelf: shelf, clipboard: clipboard)
            let timers = TimerStore(scheduler: MainActorScheduler(), defaults: defaults)
            _ = timers.startCountdown(25 * 60, label: "Focus")
            _ = timers.startStopwatch()
            fixtures.timers = timers
            let calendar = CalendarModule(provider: DebugCalendarProvider(), scheduler: MainActorScheduler())
            calendar.start()
            fixtures.calendar = calendar
            fixtures.calendarEnabled = { true }
            let weather = WeatherModule(scheduler: MainActorScheduler(), defaults: defaults,
                                        provider: WeatherKitProvider(), placeSearch: MapKitPlaceSearch())
            weather.setDebugSnapshot(DebugCalendarProvider.weatherSnapshot())
            fixtures.weather = weather
            fixtures.weatherEnabled = { true }
            let stats = StatsModule(scheduler: MainActorScheduler())
            stats.debugSeed((0..<60).map { i in
                let t = Double(i)
                return SystemStatsSample(cpu: 0.28 + 0.22 * sin(t / 5) + 0.08 * sin(t * 1.7), memory: 0.62 + 0.04 * sin(t / 11),
                                         memoryUsed: 22_000_000_000, memoryTotal: 36_000_000_000,
                                         networkIn: 400_000 + 300_000 * max(0, sin(t / 3)), networkOut: 60_000,
                                         diskFree: 380_000_000_000, diskTotal: 994_000_000_000, gpu: 0.18)
            })
            fixtures.stats = stats
            let colors = ColorPickerModule()
            [PickedColor(red: 0.98, green: 0.36, blue: 0.48), PickedColor(red: 0.35, green: 0.6, blue: 1),
             PickedColor(red: 1, green: 0.78, blue: 0.3), PickedColor(red: 0.3, green: 0.85, blue: 0.6)].reversed().forEach(colors.add)
            fixtures.colors = colors
            fixtures.homeModules = env.dashboard.homeModules
            fixtures.power = { PowerState(charge: 0.72, isPluggedIn: false, isCharging: false, isCharged: false,
                                          minutesToFull: nil, minutesToEmpty: 190) }
            if env.nowPlaying.current?.trackIdentifier?.hasPrefix("demo:") == true { fixtures.nowPlaying = env.nowPlaying }
            var fixtureContext = env.windowController.viewModel.dashboardContext
            fixtureContext.shelfCount = shelf.items.count
            fixtureContext.clipboardRows = clipboard.items.count
            fixtureContext.timerCount = timers.timers.count
            fixtureContext.eventRows = 4
            fixtureContext.reminderRows = 2
            fixtureContext.hasWeather = true
            fixtureContext.mirrorActive = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                for tab in DashboardTab.allCases {
                    DebugRenderer.renderActivity(
                        IslandActivity(id: "dash", priority: .ambient, presentation: .compact, content: .dashboard(tab),
                                       expiresAt: nil, updatedAt: Date()),
                        interaction: .expanded, geometry: geometry, coordinator: env.coordinator, services: fixtures,
                        name: "fixture-dashboard-\(tab.rawValue)", context: fixtureContext,
                        nowPlaying: fixtures.nowPlaying, artwork: env.artwork)
                }
                _ = timers
                defaults.removePersistentDomain(forName: suite)
            }
        case "renderAll":
            guard let geometry = env.windowController.geometry else { return true }
            @MainActor func render(_ id: String, _ content: ActivityContent, _ interaction: IslandInteractionState = .compact) {
                DebugRenderer.renderActivity(
                    IslandActivity(id: id, priority: .ambient, presentation: .compact, content: content, expiresAt: nil, updatedAt: Date()),
                    interaction: interaction, geometry: geometry, coordinator: env.coordinator, services: env.dashboard, name: id,
                    context: env.windowController.viewModel.dashboardContext)
            }
            for tab in DashboardTab.allCases { render("dashboard-\(tab.rawValue)", .dashboard(tab), .expanded) }
            if let primary = env.timers.primary { render("timer-wings", .timer(primary)) }
            render("timer-done", .status(StatusContent(kind: .timerDone, symbol: "bell.fill", tint: .orange,
                                                       title: "Timer done", subtitle: "5 min timer", accessibilityLabel: "")))
            let event = CalendarEvent(id: "demo", title: "Design review", start: Date().addingTimeInterval(600),
                                      end: Date().addingTimeInterval(4200), isAllDay: false, location: "Room 4", color: [0.3, 0.5, 1],
                                      joinURL: URL(string: "https://meet.google.com/demo-demo-demo"))
            render("calendar-nudge", .status(CalendarModule.nudgeContent(for: event, startsIn: 600)))
            if let text = env.activities.activity("text") { render("text-card", text.content) }
            for (index, key) in env.extensions.activities.keys.sorted().enumerated() {
                if let activity = env.activities.activity(key) {
                    render("external-\(index)", activity.content, activity.presentation == .peek ? .compact : .compact)
                    render("external-\(index)-card", activity.content, .expanded)
                }
            }
            if let snapshot = env.weather.snapshot {
                render("weather-wings", .status(StatusContent(kind: .weather, symbol: snapshot.condition.symbol,
                                                              value: snapshot.temperatureText, accessibilityLabel: "")))
            }
        case "renderMedia":
            // Demo tracks only: never render the user's real media.
            guard let geometry = env.windowController.geometry, let track = env.nowPlaying.current,
                  track.trackIdentifier?.hasPrefix("demo:") == true else { return true }
            let activity = IslandActivity(id: "media", priority: .passiveMedia, presentation: .compact,
                                          content: .nowPlaying(track), expiresAt: nil, updatedAt: Date())
            for appearance in ArtworkAppearance.allCases {
                DebugRenderer.renderActivity(activity, interaction: .expanded, geometry: geometry, coordinator: env.coordinator,
                                             services: env.dashboard, name: "media-panel-\(appearance.rawValue)",
                                             nowPlaying: env.nowPlaying, artwork: env.artwork,
                                             mediaOptions: MediaDisplayOptions(skipButtons: appearance != .pureBlack, appearance: appearance))
            }
            DebugRenderer.renderActivity(activity, interaction: .hovered, geometry: geometry, coordinator: env.coordinator,
                                         services: env.dashboard, name: "media-strip",
                                         nowPlaying: env.nowPlaying, artwork: env.artwork)
            // Placeholder text written for the render (no real lyrics).
            env.lyrics.setDebugLyrics(SyncedLyrics(lines: [.init(time: 0, text: "Placeholder lyric line for the demo track")],
                                                    provider: "Demo lyrics"), for: track)
            var context = env.windowController.viewModel.dashboardContext
            context.hasLyrics = true
            DebugRenderer.renderActivity(activity, interaction: .expanded, geometry: geometry, coordinator: env.coordinator,
                                         services: env.dashboard, name: "media-panel-lyrics", context: context,
                                         nowPlaying: env.nowPlaying, artwork: env.artwork,
                                         mediaOptions: MediaDisplayOptions(skipButtons: false, appearance: .accent))
            // Full lyrics mode (placeholder lines written for the render).
            env.lyrics.setDebugLyrics(SyncedLyrics(lines: LRCParser.parse(
                "[00:00.00]First placeholder line\n[00:30.00]Second line of the demo\n[01:00.00]The current placeholder line\n[01:30.00]A line that comes next\n[02:00.00]And one after that"),
                provider: "Demo lyrics"), for: track)
            env.coordinator.setMediaPanelMode(.lyrics)
            var full = env.windowController.viewModel.dashboardContext
            full.hasLyrics = true
            full.lyricsMode = true
            DebugRenderer.renderActivity(activity, interaction: .expanded, geometry: geometry, coordinator: env.coordinator,
                                         services: env.dashboard, name: "media-panel-lyrics-full", context: full,
                                         nowPlaying: env.nowPlaying, artwork: env.artwork,
                                         mediaOptions: MediaDisplayOptions(skipButtons: false, appearance: .accent))
            env.coordinator.setMediaPanelMode(.nowPlaying)
            env.lyrics.clear()
            DebugRenderer.renderVisualizers()
            for appearance in [IslandAppearance.softBlack, .mediaAccent] {
                DebugRenderer.renderActivity(activity, interaction: .expanded, geometry: geometry, coordinator: env.coordinator,
                                             services: env.dashboard, name: "appearance-\(appearance.rawValue)",
                                             nowPlaying: env.nowPlaying, artwork: env.artwork, appearance: appearance)
            }
        case "state":
            let shown = env.coordinator.shown.map { "\($0.id)/\($0.priority)" } ?? "none"
            let activities = env.activities.activities.keys.sorted().joined(separator: ",")
            Log.app.info("[State] shown=\(shown, privacy: .public) open=\(env.coordinator.isOpen) interaction=\(env.coordinator.interaction.rawValue, privacy: .public) dashboard=\(env.coordinator.dashboard?.rawValue ?? "-", privacy: .public) notification=\((env.coordinator.notificationPresentation != nil)) activities=\(activities, privacy: .public)")
        default: return false
        }
        return true
    }

    /// Runs the full identity/icon pipeline over every real app this Mac has
    /// seen (Settings › Applications list), plus the live session, and
    /// writes `~/Library/Logs/Bartu/IconCoverageReport.md`.
    /// Identity metadata only — no notification content.
    @discardableResult
    func writeIconCoverageReport() async -> URL? {
        let harness = IconCoverageRecorder()
        var skipped: [String] = []
        for app in env.settings.observedApplications {
            let name = app.displayName
            if name == CapturedNotification.unnamedSourceName && app.bundleIdentifier == nil {
                skipped.append("\"\(name)\" — placeholder for banners that expose no app name (no longer recorded)")
                continue
            }
            if BannerLabelCatalog.system.isLabel(name) {
                skipped.append("\"\(name)\" — a Notification Center interruption label mis-parsed as an app name by an older build (fixed)")
                continue
            }
            let resolved = env.resolver.resolve(appName: name, bundleIdentifier: app.bundleIdentifier)
            let origin: NotificationOrigin = resolved.iconSource == .installedBundle || resolved.iconSource == .systemBundle
                ? .macApplication : (resolved.bundleIdentifier == nil ? .iPhoneMirroring : .unknown)
            let probe = CapturedNotification(
                appName: name, bundleIdentifier: resolved.bundleIdentifier, title: nil, subtitle: nil, body: nil,
                appIcon: resolved.icon, source: origin, iconSource: resolved.iconSource,
                remoteBundleIdentifier: resolved.remoteBundleIdentifier, identityConfidence: resolved.confidence
            )
            harness.record(probe)
            guard !resolved.iconSource.isOfficialArtwork else { continue }
            if resolved.bundleIdentifier != nil {
                harness.recordFailure(applicationKey: probe.applicationKey, reason: .privateSystemNotification)
                continue
            }
            let outcome = await env.officialIcons.resolveOfficial(appName: name, title: nil, body: nil, capturedAt: Date())
            if let artwork = outcome.artwork {
                harness.recordUpgrade(applicationKey: probe.applicationKey, source: artwork.source,
                                      iosBundleIdentifier: artwork.bundleIdentifier, confidence: artwork.confidence)
            } else if let failure = outcome.failure {
                harness.recordFailure(applicationKey: probe.applicationKey, reason: failure)
            }
        }
        let context = [
            "Mirrored-notification store: \(env.remoteIdentity.availability.label)",
            "Installed app names indexed: \(env.resolver.indexedNameCount); system notification bundles: \(env.resolver.indexedSystemBundleCount)",
            "App Store lookups: \(env.settings.downloadOfficialAppIcons ? "on" : "off"); storefront: \(env.officialIcons.country)",
        ] + skipped.map { "Skipped \($0)" }
        var report = harness.markdownReport(title: "Icon Coverage Report — apps seen on this Mac", context: context)
        if !env.iconCoverage.entries.isEmpty {
            report += "\n" + env.iconCoverage.markdownReport(title: "Live session (notifications since launch)")
        }
        let url = ProductPaths.standard.diagnostics.appendingPathComponent("IconCoverageReport.md")
        do {
            try FileManager.default.createDirectory(at: ProductPaths.standard.diagnostics, withIntermediateDirectories: true)
            try report.write(to: url, atomically: true, encoding: .utf8)
            Log.app.notice("[AppIcons] Coverage report: \(harness.officialCount)/\(harness.entries.count) official → \(url.path, privacy: .public)")
            return url
        } catch {
            Log.app.error("Coverage report failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
#endif
