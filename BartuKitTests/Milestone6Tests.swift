import AVFoundation
import AppKit
import Foundation
import Testing
@testable import BartuKit

@Suite("System stats")
struct SystemStatsTests {
    @Test func derivesPercentagesAndRates() {
        let a = SystemCounters(cpuUser: 100, cpuSystem: 50, cpuIdle: 850, cpuNice: 0, memoryUsed: 8, memoryTotal: 16,
                               networkIn: 1000, networkOut: 500, time: 10)
        let b = SystemCounters(cpuUser: 160, cpuSystem: 90, cpuIdle: 1000, cpuNice: 0, memoryUsed: 12, memoryTotal: 16,
                               networkIn: 3000, networkOut: 1500, time: 12)
        let sample = SystemStatsSample.derive(previous: a, current: b)
        #expect(sample.cpu == 0.4) // 100 busy of 250
        #expect(sample.memory == 0.75)
        #expect(sample.networkIn == 1000) // 2000 B over 2 s
        #expect(sample.networkOut == 500)
    }

    @Test func counterResetIsNotANegativeSpike() {
        let a = SystemCounters(networkIn: 5000, time: 1)
        let b = SystemCounters(networkIn: 100, time: 2)
        #expect(SystemStatsSample.derive(previous: a, current: b).networkIn == 0)
    }

    @Test func realCountersOnThisMac() {
        let counters = SystemCounterReader.read()
        #expect(counters.memoryTotal > 1_000_000_000)
        #expect(counters.memoryUsed > 0 && counters.memoryUsed <= counters.memoryTotal)
        #expect(counters.cpuIdle > 0)
        #expect((counters.diskTotal ?? 0) > 0)
        if let gpu = counters.gpuUtilization { #expect((0...1).contains(gpu)) }
    }

    @Test func formatting() {
        #expect(StatsFormat.percent(0.423) == "42%")
        #expect(StatsFormat.rate(0).hasSuffix("/s"))
    }
}

@MainActor
@Suite("Stats sampling")
struct StatsSamplingTests {
    final class Reads { var count = 0 }

    private func make() -> (StatsModule, ManualScheduler, Reads) {
        let scheduler = ManualScheduler()
        let module = StatsModule(scheduler: scheduler)
        let reads = Reads()
        module.read = {
            reads.count += 1
            return SystemCounters(cpuUser: UInt64(reads.count * 10), cpuIdle: UInt64(reads.count * 30),
                                  memoryUsed: 4, memoryTotal: 8, time: Double(reads.count))
        }
        return (module, scheduler, reads)
    }

    @Test func nothingRunsWithoutAConsumer() {
        let (module, scheduler, reads) = make()
        scheduler.advance(by: 60)
        #expect(reads.count == 0)
        #expect(!module.isSampling)
    }

    @Test func dashboardSamplesEverySecondThenStops() {
        let (module, scheduler, reads) = make()
        module.setConsumer(.dashboard, active: true)
        scheduler.advance(by: 5)
        #expect(reads.count == 6)
        #expect(module.latest?.cpu == 0.25)
        #expect(module.cpuHistory.count == 5)
        module.setConsumer(.dashboard, active: false)
        scheduler.advance(by: 60)
        #expect(reads.count == 6)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func compactSamplesSlowerAndDashboardWins() {
        let (module, scheduler, reads) = make()
        module.setConsumer(.compact, active: true)
        #expect(module.interval == 3)
        scheduler.advance(by: 9)
        #expect(reads.count == 4)
        module.setConsumer(.dashboard, active: true)
        #expect(module.interval == 1)
        module.setConsumer(.dashboard, active: false)
        #expect(module.interval == 3)
        module.setConsumer(.compact, active: false)
        #expect(module.interval == nil)
        #expect(!module.isSampling)
    }

    @Test func historyIsBounded() {
        let (module, scheduler, _) = make()
        module.setConsumer(.dashboard, active: true)
        scheduler.advance(by: 200)
        #expect(module.cpuHistory.count == StatsModule.historyLength)
    }
}

@Suite("Color formats")
struct ColorFormatTests {
    @Test func hexRgbHsl() {
        let orange = PickedColor(red: 1, green: 0.5, blue: 0)
        #expect(orange.hex == "#FF8000")
        #expect(orange.rgb == "rgb(255, 128, 0)")
        #expect(orange.hsl == "hsl(30, 100%, 50%)")
        #expect(PickedColor(red: 0.5, green: 0.5, blue: 0.5).hsl == "hsl(0, 0%, 50%)")
        #expect(PickedColor(red: 0, green: 0, blue: 1).hsl == "hsl(240, 100%, 50%)")
        #expect(PickedColor(red: 1, green: 0, blue: 1).hsl == "hsl(300, 100%, 50%)")
        #expect(PickedColor(red: 2, green: -1, blue: 0).hex == "#FF0000") // clamped
    }

    @MainActor
    @Test func copyAndHistory() {
        let module = ColorPickerModule()
        module.pasteboard = NSPasteboard(name: NSPasteboard.Name("m6-\(UUID().uuidString)"))
        let a = PickedColor(red: 1, green: 0, blue: 0), b = PickedColor(red: 0, green: 1, blue: 0)
        module.add(a)
        module.add(b)
        module.add(a)
        #expect(module.history == [a, b])
        module.copy(a, .rgb)
        #expect(module.pasteboard.string(forType: .string) == "rgb(255, 0, 0)")
        for index in 0..<20 { module.add(PickedColor(red: Double(index) / 20, green: 0, blue: 0)) }
        #expect(module.history.count == ColorPickerModule.historyLimit)
    }
}

@MainActor
final class FakeCamera: CameraControlling {
    var authorization: AVAuthorizationStatus = .authorized
    var grants = true
    var startSucceeds = true
    private(set) var isRunning = false
    private(set) var starts = 0
    private(set) var stops = 0
    var previewLayer: CALayer? { isRunning ? CALayer() : nil }

    func requestAccess() async -> Bool {
        authorization = grants ? .authorized : .denied
        return grants
    }
    func start() -> Bool {
        starts += 1
        isRunning = startSucceeds
        return startSucceeds
    }
    func stop() {
        stops += 1
        isRunning = false
    }
}

@MainActor
@Suite("Mirror")
struct MirrorTests {
    @Test func startsOnlyWhenAskedAndStopsImmediately() async {
        let camera = FakeCamera()
        let mirror = MirrorController(camera: camera)
        #expect(camera.starts == 0) // nothing at creation
        await mirror.start()
        #expect(mirror.state == .running)
        #expect(camera.isRunning)
        mirror.stop()
        #expect(!camera.isRunning)
        #expect(mirror.state == .off)
    }

    @Test func permissionFlow() async {
        let camera = FakeCamera()
        camera.authorization = .notDetermined
        camera.grants = false
        let mirror = MirrorController(camera: camera)
        await mirror.start()
        #expect(mirror.state == .denied)
        #expect(camera.starts == 0)
        camera.authorization = .denied
        await mirror.start()
        #expect(mirror.state == .denied)
    }

    @Test func noCameraIsReported() async {
        let camera = FakeCamera()
        camera.startSucceeds = false
        let mirror = MirrorController(camera: camera)
        await mirror.start()
        #expect(mirror.state == .unavailable)
    }

    @Test func ownCameraUseWindowSuppressesPrivacyNotice() async {
        let camera = FakeCamera()
        let mirror = MirrorController(camera: camera)
        var now = Date(timeIntervalSinceReferenceDate: 0)
        mirror.now = { now }
        #expect(!mirror.ownsCameraUse(at: now))
        await mirror.start()
        #expect(mirror.ownsCameraUse(at: now))
        mirror.stop()
        #expect(mirror.ownsCameraUse(at: now.addingTimeInterval(1)))
        now = now.addingTimeInterval(10)
        #expect(!mirror.ownsCameraUse(at: now))
    }

    @Test func stopIsSafeWhenOff() {
        let camera = FakeCamera()
        let mirror = MirrorController(camera: camera)
        mirror.stop()
        #expect(camera.stops == 0)
    }
}

@MainActor
@Suite("Milestone 6 dashboard")
struct Milestone6DashboardTests {
    @Test func tabsFitPanelAndStatsTapRoutes() {
        let geometry = NotchGeometry(kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
                                     notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil)
        let panel = IslandLayoutCalculator.panelSize(for: geometry)
        for tab in [DashboardTab.stats, .tools] {
            let size = ActivityLayout.dashboard(tab, notch: geometry.notchRect.size, context: .maximum).size
            #expect(size.height <= panel.height && size.width <= panel.width)
        }
        let sample = SystemStatsSample(cpu: 0.1, memory: 0.5, memoryUsed: 1, memoryTotal: 2, networkIn: 0, networkOut: 0)
        #expect(IslandCoordinator.dashboardTab(for: .stats(sample)) == .stats)
    }
}
