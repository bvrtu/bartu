import Foundation
import IOKit.ps
import Testing
@testable import BartuKit

private func state(_ charge: Double, plugged: Bool, charging: Bool = false, charged: Bool = false) -> PowerState {
    PowerState(charge: charge, isPluggedIn: plugged, isCharging: charging, isCharged: charged, minutesToFull: nil, minutesToEmpty: nil)
}

private let geometry = NotchGeometry(
    kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
    notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil
)

@Suite("Power")
struct PowerTests {
    @Test func parsesInternalBattery() {
        let description: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: 80, kIOPSMaxCapacityKey: 100,
            kIOPSPowerSourceStateKey: kIOPSACPowerValue, kIOPSIsChargingKey: true, kIOPSIsChargedKey: false,
            kIOPSTimeToFullChargeKey: 65, kIOPSTimeToEmptyKey: -1,
        ]
        let parsed = PowerState.parse(description)
        #expect(parsed?.charge == 0.8)
        #expect(parsed?.isPluggedIn == true)
        #expect(parsed?.minutesToFull == 65)
        #expect(parsed?.minutesToEmpty == nil) // -1 = still calculating
        #expect(PowerState.parse([kIOPSTypeKey: "UPS", kIOPSCurrentCapacityKey: 1, kIOPSMaxCapacityKey: 1]) == nil)
    }

    @Test func firstReadingIsBaseline() {
        #expect(PowerEventDetector.events(from: nil, to: state(0.05, plugged: false)).isEmpty)
    }

    @Test func chargerTransitions() {
        #expect(PowerEventDetector.events(from: state(0.5, plugged: false), to: state(0.5, plugged: true, charging: true))
            == [.chargerConnected(state(0.5, plugged: true, charging: true))])
        #expect(PowerEventDetector.events(from: state(0.5, plugged: true), to: state(0.5, plugged: false))
            == [.chargerDisconnected(state(0.5, plugged: false))])
    }

    @Test func lowAndCriticalFireOnceWhenCrossing() {
        #expect(PowerEventDetector.events(from: state(0.21, plugged: false), to: state(0.20, plugged: false)) == [.lowBattery(state(0.20, plugged: false))])
        #expect(PowerEventDetector.events(from: state(0.20, plugged: false), to: state(0.19, plugged: false)).isEmpty)
        #expect(PowerEventDetector.events(from: state(0.11, plugged: false), to: state(0.10, plugged: false)) == [.criticalBattery(state(0.10, plugged: false))])
        // Jumping past both thresholds reports only the critical one.
        #expect(PowerEventDetector.events(from: state(0.25, plugged: false), to: state(0.08, plugged: false)).count == 1)
        // Not while charging.
        #expect(PowerEventDetector.events(from: state(0.21, plugged: true), to: state(0.20, plugged: true)).isEmpty)
    }

    @Test func fullyChargedOnce() {
        let full = state(1, plugged: true, charged: true)
        #expect(PowerEventDetector.events(from: state(0.99, plugged: true, charging: true), to: full) == [.fullyCharged(full)])
        #expect(PowerEventDetector.events(from: full, to: full).isEmpty)
        // Plugging in an already-full Mac is "connected", not "fully charged".
        #expect(PowerEventDetector.events(from: state(1, plugged: false), to: full) == [.chargerConnected(full)])
    }

    @Test func activitiesUseEnginePriorities() {
        #expect(PowerEventDetector.activity(for: .criticalBattery(state(0.09, plugged: false))).priority == .urgent)
        let charging = PowerEventDetector.activity(for: .chargerConnected(state(0.8, plugged: true, charging: true)))
        #expect(charging.priority == .deviceConnection)
        #expect(charging.content.value == "80%")
        #expect(!charging.content.usesStrip)
        #expect(PowerEventDetector.activity(for: .lowBattery(state(0.19, plugged: false))).content.usesStrip)
    }
}

@Suite("Devices")
struct DeviceTests {
    @Test func bluetoothChangesByName() {
        let speakers = AudioDeviceInfo(name: "MacBook Pro Speakers", isBluetooth: false)
        let airpods = AudioDeviceInfo(name: "AirPods Pro", isBluetooth: true)
        #expect(DeviceRules.changes(from: [speakers], to: [speakers, airpods]) == [.connected(name: "AirPods Pro", batteries: nil)])
        #expect(DeviceRules.changes(from: [speakers, airpods], to: [speakers]) == [.disconnected(name: "AirPods Pro")])
        #expect(DeviceRules.changes(from: [], to: [speakers]).isEmpty) // wired / built-in never announce
    }

    @Test func symbols() {
        #expect(DeviceRules.symbol(for: "Bartu’s AirPods Pro") == "airpods.pro")
        #expect(DeviceRules.symbol(for: "AirPods Max") == "airpods.max")
        #expect(DeviceRules.symbol(for: "Beats Studio Buds") == "beats.headphones")
        #expect(DeviceRules.symbol(for: "WH-1000XM5") == "headphones")
    }

    @Test func parsesSystemProfilerBatteries() throws {
        let json = """
        {"SPBluetoothDataType":[{"device_connected":[
          {"Keyboard":{"device_address":"x"}},
          {"AirPods Pro":{"device_batteryLevelLeft":"80%","device_batteryLevelRight":"75 %","device_batteryLevelCase":"40%"}},
          {"Speaker":{"device_batteryLevelMain":"55%"}}
        ]}]}
        """.data(using: .utf8)!
        let pods = DeviceRules.batteries(named: "AirPods Pro", systemProfilerJSON: json)
        #expect(pods == DeviceBatteries(left: 0.8, right: 0.75, caseLevel: 0.4, main: nil))
        #expect(DeviceRules.batteries(named: "Speaker", systemProfilerJSON: json)?.main == 0.55)
        #expect(DeviceRules.batteries(named: "Keyboard", systemProfilerJSON: json) == nil)
        #expect(DeviceRules.batteries(named: "AirPods Pro", systemProfilerJSON: Data("nope".utf8)) == nil)
    }

    @Test func connectedActivityShowsLevels() {
        let item = DeviceRules.activity(for: .connected(name: "AirPods Pro", batteries: DeviceBatteries(left: 0.8, right: 0.75, caseLevel: 0.4)))
        #expect(item.content.levels.map(\.label) == ["L", "R", "Case"])
        #expect(item.content.accessibilityLabel.contains("L 80%"))
        #expect(item.content.title == "AirPods Pro")
    }

    @MainActor
    @Test func monitorReportsConnectionThenBatteries() async {
        let monitor = AudioDeviceMonitor(scheduler: ManualScheduler())
        monitor.batteryReader = { _, completion in completion(DeviceBatteries(left: 0.5, right: 0.5, caseLevel: nil)) }
        var events: [DeviceEvent] = []
        monitor.onEvent = { events.append($0) }
        monitor.refresh(with: [])
        monitor.refresh(with: [AudioDeviceInfo(name: "AirPods", isBluetooth: true)])
        #expect(events.first == .connected(name: "AirPods", batteries: nil))
        await Task.yield()
        for _ in 0..<5 where events.count < 2 { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(events.last == .connected(name: "AirPods", batteries: DeviceBatteries(left: 0.5, right: 0.5)))
    }
}

@Suite("Focus")
struct FocusTests {
    let modes = """
    {"data":[{"modeConfigurations":{"com.apple.focus.sleep":{"mode":{"name":"Sleep","symbolImageName":"bed.double.fill","modeIdentifier":"com.apple.focus.sleep"}}}}]}
    """.data(using: .utf8)!

    @Test func activeWithName() {
        let assertions = """
        {"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"com.apple.focus.sleep"}}]}],"header":{}}
        """.data(using: .utf8)!
        #expect(FocusParser.parse(assertions: assertions, modes: modes)
            == .active(FocusState(modeIdentifier: "com.apple.focus.sleep", name: "Sleep", symbol: "bed.double.fill")))
    }

    @Test func inactiveAndUnknown() {
        let none = #"{"data":[{"storeInvalidationRecords":[]}],"header":{}}"#.data(using: .utf8)!
        #expect(FocusParser.parse(assertions: none, modes: modes) == .inactive)
        #expect(FocusParser.parse(assertions: Data("[]".utf8), modes: nil) == .unknown)
        let odd = #"{"data":[{"storeAssertionRecords":[{"somethingElse":1}]}]}"#.data(using: .utf8)!
        #expect(FocusParser.parse(assertions: odd, modes: nil) == .unknown)
    }

    @Test func unknownModeFallsBackToGenericName() {
        let assertions = #"{"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"com.apple.donotdisturb.mode.default"}}]}]}"#.data(using: .utf8)!
        guard case .active(let focus) = FocusParser.parse(assertions: assertions, modes: nil) else {
            Issue.record("expected active"); return
        }
        #expect(focus.name == "Do Not Disturb")
        #expect(focus.symbol == "moon.fill")
    }

    @Test func activities() {
        let sleep = FocusState(modeIdentifier: "s", name: "Sleep", symbol: "bed.double.fill")
        #expect(FocusParser.activity(for: nil, new: sleep)?.content.kind == .focusOn)
        #expect(FocusParser.activity(for: sleep, new: nil)?.content.subtitle == "Off")
        #expect(FocusParser.activity(for: nil, new: nil) == nil)
    }

    @MainActor
    @Test func monitorReadsFolderAndReportsChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("focus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try #"{"data":[{}]}"#.write(to: folder.appendingPathComponent("Assertions.json"), atomically: true, encoding: .utf8)
        let monitor = FocusMonitor(scheduler: MainActorScheduler(), directory: folder)
        var changes: [FocusState?] = []
        monitor.onChange = { _, new in changes.append(new) }
        monitor.start()
        #expect(monitor.isReadable)
        #expect(monitor.state == nil)
        try #"{"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"com.apple.donotdisturb.mode.default"}}]}]}"#
            .write(to: folder.appendingPathComponent("Assertions.json"), atomically: true, encoding: .utf8)
        for _ in 0..<40 where changes.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        monitor.stop()
        #expect(changes.first??.name == "Do Not Disturb")
    }
}

@MainActor
@Suite("Privacy")
struct PrivacyTests {
    @Test func baselineSilentFlickerIgnoredTransitionsReported() {
        let scheduler = ManualScheduler()
        let filter = SensorStateFilter(scheduler: scheduler, settle: 0.5)
        var events: [PrivacyEvent] = []
        filter.onEvent = { events.append($0) }
        filter.update(.camera, active: true) // baseline (already on at launch)
        #expect(events.isEmpty)
        filter.update(.camera, active: false)
        scheduler.advance(by: 0.2)
        filter.update(.camera, active: true) // flicker back within settle
        scheduler.advance(by: 1)
        #expect(events.isEmpty)
        filter.update(.camera, active: false)
        scheduler.advance(by: 0.6)
        #expect(events == [.stopped(.camera)])
        filter.update(.microphone, active: false)
        filter.update(.microphone, active: true)
        scheduler.advance(by: 0.6)
        #expect(events.last == .started(.microphone))
    }

    @Test func flappingSensorGoesQuietAfterOneNotice() {
        let scheduler = ManualScheduler()
        let filter = SensorStateFilter(scheduler: scheduler, settle: 0.5, cooldown: 60)
        var events: [PrivacyEvent] = []
        filter.onEvent = { events.append($0) }
        filter.update(.microphone, active: false) // baseline
        filter.update(.microphone, active: true)
        scheduler.advance(by: 1)
        #expect(events == [.started(.microphone)])
        // Something keeps toggling the input (Siri, a headset probing it).
        for _ in 0..<5 {
            filter.update(.microphone, active: false); scheduler.advance(by: 3)
            filter.update(.microphone, active: true); scheduler.advance(by: 3)
        }
        #expect(events == [.started(.microphone)])
        // After the cooldown a real change is announced again.
        filter.update(.microphone, active: false)
        scheduler.advance(by: 61)
        filter.update(.microphone, active: true)
        scheduler.advance(by: 1)
        #expect(events.last == .started(.microphone))
        #expect(events.count == 2)
    }

    @Test func startIsCriticalAndBrief() {
        let item = PrivacyRules.activity(for: .started(.camera))
        #expect(item.priority == .criticalPrivacy)
        #expect(item.duration <= 3)
        #expect(item.content.tint == .green)
        #expect(PrivacyRules.activity(for: .started(.microphone)).content.tint == .orange)
        #expect(PrivacyRules.activity(for: .stopped(.microphone)).priority < .notification)
    }

    @Test func privacyNoticeCoversNotificationThenHandsBack() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let coordinator = IslandCoordinator(engine: engine, scheduler: scheduler, animator: ImmediateIslandAnimator())
        coordinator.notificationWillShow()
        #expect(coordinator.notificationActive)
        let item = PrivacyRules.activity(for: .started(.camera))
        engine.submit(id: item.id, priority: item.priority, presentation: .compact, content: .status(item.content), duration: item.duration)
        #expect(!coordinator.notificationActive)
        scheduler.advance(by: item.duration)
        #expect(coordinator.notificationActive)
    }
}

@Suite("Status layout")
struct StatusLayoutTests {
    private func layout(_ content: StatusContent) -> ActivityLayout? {
        ActivityLayout.layout(
            for: IslandActivity(id: "s", priority: .deviceConnection, presentation: .compact, content: .status(content), expiresAt: nil, updatedAt: Date()),
            interaction: .compact, geometry: geometry)
    }

    @Test func wingsAtNotchHeightStripBelow() {
        let wings = layout(StatusContent(kind: .chargerConnected, symbol: "bolt.fill", value: "80%", level: 0.8, accessibilityLabel: ""))!
        #expect(wings.style == .compactStatus)
        #expect(wings.size.height == 32)
        let strip = layout(StatusContent(kind: .focusOn, symbol: "moon.fill", title: "Do Not Disturb", subtitle: "On", accessibilityLabel: ""))!
        #expect(strip.style == .statusStrip)
        #expect(strip.heightBelowNotch == StatusMetrics.stripHeightBelowNotch)
        let device = layout(StatusContent(kind: .deviceConnected, symbol: "airpods", title: "AirPods",
                                          levels: [.init(label: "L", value: 0.5)], accessibilityLabel: ""))!
        // Headsets connecting get the larger AirPods-style card.
        #expect(device.heightBelowNotch == StatusMetrics.deviceCardHeightBelowNotch)
        #expect(device.size.height <= IslandLayoutCalculator.panelSize(for: geometry).height)
        let threeRings = layout(StatusContent(kind: .deviceConnected, symbol: "airpods", title: "AirPods",
                                              levels: [.init(label: "L", value: 0.5), .init(label: "R", value: 0.5),
                                                       .init(label: "Case", value: 0.5)], accessibilityLabel: ""))!
        #expect(threeRings.size.width > device.size.width || device.size.width >= 270 + 3 * (StatusMetrics.deviceRing + 12))
        #expect(threeRings.size.width <= IslandLayoutCalculator.panelSize(for: geometry).width)
    }

    @Test func formatting() {
        #expect(StatusFormat.percent(0.804) == "80%")
        #expect(StatusFormat.duration(minutes: 65) == "1 h 5 min")
        #expect(StatusFormat.duration(minutes: 45) == "45 min")
    }
}
