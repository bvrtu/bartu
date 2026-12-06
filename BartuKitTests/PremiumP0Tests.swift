import AppKit
import Foundation
import Testing
@testable import BartuKit

private let notch = NotchGeometry(
    kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
    notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil
)
private let pill = NotchGeometry(
    kind: .simulated, screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
    visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
    notchRect: CGRect(x: 1280, y: 1408, width: 0, height: 32), backingScaleFactor: 2, displayID: nil
)

@Suite("Idle hot zone")
struct IdleHotZoneTests {
    @Test @MainActor func coversOnlyTheNotchPlusASmallMargin() {
        let zone = NotchSentinel.zone(for: notch)
        #expect(zone.contains(CGPoint(x: 756, y: 970))) // camera housing
        #expect(zone.contains(CGPoint(x: 664, y: 947))) // just below the notch edge
        // Menu bar right beside the notch is never covered.
        #expect(!zone.contains(CGPoint(x: 663 - 10, y: 970)))
        #expect(!zone.contains(CGPoint(x: 848 + 10, y: 970)))
        #expect(!zone.contains(CGPoint(x: 756, y: 940))) // app content below
        #expect(zone.width <= notch.notchWidth + 2 * NotchSentinel.horizontalMargin)
        #expect(zone.maxY == notch.topY)
    }

    @Test @MainActor func notchlessPillZoneIsAThinTopStrip() {
        let zone = NotchSentinel.zone(for: pill)
        #expect(zone.midX == 1280)
        #expect(zone.height == NotchSentinel.pillZoneSize.height)
        #expect(zone.maxY == pill.topY)
    }
}

@MainActor
@Suite("Idle presence")
struct IdlePresenceTests {
    private func make() -> (IslandCoordinator, ActivityEngine, ManualScheduler) {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let coordinator = IslandCoordinator(engine: engine, scheduler: scheduler, animator: ImmediateIslandAnimator())
        coordinator.needsPanel = { true }
        coordinator.glanceProvider = { HomeGlance(leadingSymbol: "clock", leadingText: "10:30", trailingSymbol: "battery.75percent", trailingText: "80%") }
        return (coordinator, engine, scheduler)
    }

    @Test func stagedApproachGlanceHome() {
        let (coordinator, engine, scheduler) = make()
        coordinator.idleHover(true)
        #expect(engine.displayed?.content == .idle(.approach)) // stage 1 immediately
        scheduler.advance(by: IslandCoordinator.glanceDwell)
        guard case .idle(.glance(let glance))? = engine.displayed?.content else {
            Issue.record("expected glance"); return
        }
        #expect(glance.trailingText == "80%")
        #expect(coordinator.dashboard == nil) // not the dashboard yet
        scheduler.advance(by: IslandCoordinator.homeDwell)
        #expect(coordinator.dashboard == .home) // stage 3 after a long rest
        #expect(engine.activity(IslandCoordinator.idleActivityID) == nil)
    }

    @Test func leavingRetreatsWithoutOpening() {
        let (coordinator, engine, scheduler) = make()
        coordinator.idleHover(true)
        scheduler.advance(by: 0.1)
        coordinator.idleHover(false) // left the proximity exit zone
        scheduler.advance(by: IslandCoordinator.idleLeaveGrace + 0.01)
        #expect(engine.activity(IslandCoordinator.idleActivityID) == nil)
        scheduler.advance(by: 5)
        #expect(coordinator.dashboard == nil)
    }

    @Test func clickOpensHomeAndLongDwellCanBeOff() {
        let (coordinator, _, scheduler) = make()
        coordinator.longDwellOpensHome = { false }
        coordinator.idleHover(true)
        scheduler.advance(by: 0.1)
        scheduler.advance(by: 5)
        #expect(coordinator.dashboard == nil)
        coordinator.tapped()
        #expect(coordinator.dashboard == .home)
    }

    @Test func notIdleWhenSomethingIsShown() {
        let (coordinator, engine, scheduler) = make()
        engine.submit(id: "hud", priority: .userHUD, presentation: .compact,
                      content: .hud(HUDContent(kind: .volume, level: 0.5, isMuted: false)), duration: 5)
        scheduler.advance(by: 0.1)
        coordinator.idleHover(true)
        #expect(engine.activity(IslandCoordinator.idleActivityID) == nil)
    }

    @Test func idleLayoutsAreTiny() {
        let approach = IslandActivity(id: "idle", priority: .ambient, presentation: .compact, content: .idle(.approach),
                                      expiresAt: nil, updatedAt: Date())
        let layout = ActivityLayout.layout(for: approach, interaction: .compact, geometry: notch)!
        #expect(layout.size.height - notch.notchHeight <= 5)
        #expect(layout.bodyWidth - notch.notchWidth <= 12)
    }
}

@Suite("Adaptive dashboard")
struct AdaptiveDashboardTests {
    @Test func tabsHaveTheirOwnShapes() {
        let context = DashboardContext(shelfCount: 3, clipboardRows: 6, timerCount: 1)
        let shelf = DashboardSizing.size(for: .shelf, context: context)
        let clipboard = DashboardSizing.size(for: .clipboard, context: context)
        let timers = DashboardSizing.size(for: .timers, context: context)
        #expect(shelf.width > clipboard.width) // wide
        #expect(shelf.height < clipboard.height) // shallow
        #expect(timers.height < clipboard.height) // compact
        #expect(Set([shelf.width, clipboard.width, DashboardSizing.size(for: .stats, context: context).width]).count > 1)
    }

    @Test func contentDrivesSizeWithinBounds() {
        let few = DashboardSizing.size(for: .clipboard, context: DashboardContext(clipboardRows: 1))
        let many = DashboardSizing.size(for: .clipboard, context: DashboardContext(clipboardRows: 60))
        #expect(few.height < many.height)
        let bounds = DashboardSizing.bounds(for: .clipboard, context: DashboardContext(clipboardRows: 60))
        #expect(many.height <= bounds.maximum.height)
        #expect(few.height >= DashboardSizing.bounds(for: .clipboard, context: DashboardContext(clipboardRows: 1)).minimum.height)
        let tools = DashboardSizing.size(for: .tools, context: DashboardContext())
        let toolsMirror = DashboardSizing.size(for: .tools, context: DashboardContext(mirrorActive: true))
        #expect(toolsMirror.width > tools.width) // the live mirror gets a wider stage
        #expect(tools.height >= DashboardSizing.chrome + 38 + 176) // never clips the mirror's status row
    }

    @Test func densityScalesGeometry() {
        let compact = DashboardSizing.size(for: .home, context: DashboardContext(density: .compact))
        let comfortable = DashboardSizing.size(for: .home, context: DashboardContext(density: .comfortable))
        #expect(compact.width < comfortable.width)
        #expect(compact.height < comfortable.height)
    }

    @Test func everyTabFitsThePanel() {
        let panel = IslandLayoutCalculator.panelSize(for: notch)
        for tab in DashboardTab.allCases {
            let size = ActivityLayout.dashboard(tab, notch: notch.notchRect.size, context: .maximum).size
            #expect(size.width <= panel.width && size.height <= panel.height)
        }
    }
}

@MainActor
@Suite("Premium settings persistence")
struct PremiumSettingsTests {
    @Test func feelDensityAndHomeModulesPersist() {
        let suite = "p0-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = AppSettings(defaults: defaults)
        #expect(settings.interactionFeel == .subtle)
        #expect(settings.density == .balanced)
        settings.interactionFeel = .responsive
        settings.density = .compact
        settings.moveHomeModule(.weather, by: -10)
        settings.hiddenHomeModules.insert(.battery)
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.interactionFeel == .responsive)
        #expect(reloaded.density == .compact)
        #expect(reloaded.homeModuleOrder.first == .weather)
        #expect(!reloaded.visibleHomeModules.contains(.battery))
        #expect(Set(reloaded.homeModuleOrder) == Set(HomeModule.allCases))
    }
}
