import AppKit
import Foundation
import Testing
@testable import BartuKit

private let notchGeometry = NotchGeometry(
    kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
    notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil
)

private let pillGeometry = NotchGeometry(
    kind: .simulated, screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
    visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
    notchRect: CGRect(x: 1280, y: 1408, width: 0, height: NotchStyle.pillHeaderHeight), backingScaleFactor: 2, displayID: nil
)

@MainActor
@Suite("Displays and pill")
struct DisplayPillTests {
    private func notification(_ body: String) -> NotificationDisplayModel {
        NotificationDisplayModel(notification: CapturedNotification(appName: "Mail", bundleIdentifier: nil, title: "Apple",
                                                                   subtitle: nil, body: body, appIcon: nil, source: .macApplication))
    }

    @Test func pillVersusNotch() {
        #expect(!notchGeometry.isPill)
        #expect(notchGeometry.islandTopInset == 0)
        #expect(pillGeometry.isPill)
        #expect(pillGeometry.islandTopInset == NotchStyle.pillTopInset)
    }

    @Test func pillNotificationStartsAtTheTopWithoutFlares() {
        let pill = IslandLayoutCalculator.layout(for: notification("Your receipt is ready."), geometry: pillGeometry, widthPreference: .automatic)
        let notch = IslandLayoutCalculator.layout(for: notification("Your receipt is ready."), geometry: notchGeometry, widthPreference: .automatic)
        #expect(pill.flareRadius == 0)
        #expect(pill.contentTopInset < notch.contentTopInset)
        #expect(pill.expandedSize.height < notch.expandedSize.height)
        #expect(pill.bodyWidth >= IslandMetrics.notificationPeek.minWidth)
        #expect(pill.fadesWhenCollapsed) // nothing to collapse into
    }

    @Test func pillWingsJoin() {
        let hud = IslandActivity(id: "h", priority: .userHUD, presentation: .compact,
                                 content: .hud(HUDContent(kind: .volume, level: 0.5, isMuted: false)), expiresAt: nil, updatedAt: Date())
        let layout = ActivityLayout.layout(for: hud, interaction: .compact, geometry: pillGeometry)!
        #expect(layout.notchSize.width == 0)
        #expect(layout.size.height == NotchStyle.pillHeaderHeight)
        #expect(layout.bodyWidth == 2 * HUDMetrics.wingWidth)
    }

    @Test func realScreensResolve() {
        // On any Mac: the built-in notch (physical) or a pill on the chosen display.
        let geometry = NotchGeometryResolver.resolve(noNotchBehavior: .simulatedIsland)
        #expect(geometry != nil)
        if let screen = NSScreen.screens.first {
            #expect(screen.displayUUID?.count == 36)
            let all = Set(NSScreen.screens.compactMap(\.displayUUID))
            #expect(NotchGeometryResolver.resolve(noNotchBehavior: .simulatedIsland, disabledDisplays: all) == nil)
        }
    }
}

@MainActor
@Suite("Gestures and lock")
struct GestureLockTests {
    @Test func hoverExpandCanBeTurnedOff() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let coordinator = IslandCoordinator(engine: engine, scheduler: scheduler, animator: ImmediateIslandAnimator())
        coordinator.needsPanel = { true }
        coordinator.hoverExpandsMedia = { false }
        engine.submit(id: "m", priority: .passiveMedia, presentation: .compact, content: .nowPlaying(NowPlayingContent(
            player: .spotify, title: "t", artist: nil, album: nil, isPlaying: true, duration: 100, position: 1,
            positionUpdatedAt: Date(), trackIdentifier: "x")))
        scheduler.advance(by: 0.1)
        coordinator.hoverChanged(true)
        scheduler.advance(by: 2)
        #expect(coordinator.interaction == .compact)
        coordinator.tapped() // clicking still works
        #expect(coordinator.interaction == .expanded)
    }

    @Test func notificationsQueueWhileSuspended() {
        let scheduler = ManualScheduler()
        let controller = NotchPresentationController(scheduler: scheduler, animator: ImmediateIslandAnimator(), timing: .immediate)
        var locked = true
        controller.canPresent = { !locked }
        controller.enqueue(CapturedNotification(appName: "Mail", bundleIdentifier: nil, title: "A", subtitle: nil, body: "b",
                                                appIcon: nil, source: .macApplication))
        #expect(!controller.isVisible)
        locked = false
        controller.resumeIfPending()
        #expect(controller.current?.title == "A")
    }
}
