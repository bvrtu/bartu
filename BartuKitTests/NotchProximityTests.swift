import AppKit
import Foundation
import Testing
@testable import BartuKit

/// 14" MacBook Pro: 1512 × 982 pt, 185 × 32 pt notch.
private let notch = NotchGeometry(
    kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
    notchRect: CGRect(x: 663.5, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil
)

/// An external display above-right of the built-in one, no notch.
private let external = NotchGeometry(
    kind: .simulated, screenFrame: CGRect(x: 1512, y: 200, width: 1920, height: 1080),
    visibleFrame: CGRect(x: 1512, y: 200, width: 1920, height: 1055),
    notchRect: CGRect(x: 2372, y: 1280 - 24, width: 200, height: 24), backingScaleFactor: 1, displayID: nil
)

@MainActor
@Suite("Notch proximity")
struct NotchProximityTests {
    @Test func entryReachesBelowThePhysicalNotch() {
        let zone = NotchProximityZone(geometry: notch)
        #expect(zone.entryDepth(below: notch) == 16)
        #expect(zone.entry.maxY == notch.topY) // hangs from the top edge
        #expect(abs(zone.entry.minY - 934) < 0.001)
        // Only a little wider than the notch: menu items beside it stay usable.
        #expect(zone.entry.minX == 663.5 - NotchInteractionMetrics.horizontalReach)
        #expect(zone.entry.width == 185 + 2 * NotchInteractionMetrics.horizontalReach)
        // The old sentinel reached only 4 pt below.
        #expect(zone.entry.minY < NotchSentinel.zone(for: notch).minY - 10)
    }

    @Test func exitIsLargerThanEntry() {
        let zone = NotchProximityZone(geometry: notch)
        #expect(zone.exit.contains(zone.entry))
        #expect(zone.entry.minY - zone.exit.minY == NotchInteractionMetrics.exitExtraDepth)
        #expect(zone.exit.width > zone.entry.width)
    }

    @Test func sensitivityChangesDepth() {
        let depths = NotchHoverSensitivity.allCases.map { NotchProximityZone(geometry: notch, sensitivity: $0).entryDepth(below: notch) }
        #expect(depths == [8, 16, 22])
    }

    @Test func depthFollowsNotchHeightWithinBounds() {
        let tall = NotchGeometry(kind: .physical, screenFrame: notch.screenFrame, visibleFrame: notch.visibleFrame,
                                 notchRect: CGRect(x: 663.5, y: 942, width: 185, height: 40), backingScaleFactor: 2, displayID: nil)
        #expect(NotchProximityZone(geometry: tall).entryDepth(below: tall) == 20) // 16 × 40/32
        let tiny = NotchGeometry(kind: .physical, screenFrame: notch.screenFrame, visibleFrame: notch.visibleFrame,
                                 notchRect: CGRect(x: 663.5, y: 972, width: 185, height: 10), backingScaleFactor: 2, displayID: nil)
        #expect(NotchProximityZone(geometry: tiny).entryDepth(below: tiny) == 12) // clamped at 0.75
    }

    @Test func pillZoneOnNotchlessDisplay() {
        let zone = NotchProximityZone(geometry: external)
        #expect(zone.entry.maxY == external.topY)
        #expect(zone.entry.midX == external.centerX)
        #expect(zone.entryDepth(below: external) == 16)
        #expect(zone.entry.width == NotchInteractionMetrics.pillWidth + 2 * NotchInteractionMetrics.horizontalReach)
    }

    @Test func zonesStayOnTheirOwnDisplay() {
        let built = NotchProximityZone(geometry: notch)
        let other = NotchProximityZone(geometry: external)
        #expect(!built.exit.intersects(other.exit))
        #expect(built.exit.maxX <= notch.screenFrame.maxX)
        var tracker = NotchProximityTracker()
        // Same x/y offset on the other screen doesn't count for the built-in zone.
        #expect(tracker.update(point: CGPoint(x: 2472, y: 1270), zone: built) == nil)
        #expect(tracker.update(point: CGPoint(x: 2472, y: 1270), zone: other) == true)
    }

    @Test func hysteresisAvoidsFlicker() {
        let zone = NotchProximityZone(geometry: notch)
        var tracker = NotchProximityTracker()
        let x = notch.centerX
        #expect(tracker.update(point: CGPoint(x: x, y: 930), zone: zone) == nil)   // 20 pt below: not yet
        #expect(tracker.update(point: CGPoint(x: x, y: 936), zone: zone) == true)  // 14 pt below: enter
        #expect(tracker.update(point: CGPoint(x: x, y: 930), zone: zone) == nil)   // grazes back out: stays
        #expect(tracker.update(point: CGPoint(x: x, y: 936), zone: zone) == nil)   // no duplicate enter
        #expect(tracker.update(point: CGPoint(x: x, y: 922), zone: zone) == false) // 28 pt below: leave
        #expect(tracker.update(point: CGPoint(x: x, y: 900), zone: zone) == nil)   // no duplicate leave
    }

    @Test func topEdgeAndPhysicalNotchCount() {
        let zone = NotchProximityZone(geometry: notch)
        var tracker = NotchProximityTracker()
        #expect(tracker.update(point: CGPoint(x: notch.centerX, y: 982), zone: zone) == true)
    }

    @Test func shownIslandKeepsThePointerInside() {
        let zone = NotchProximityZone(geometry: notch)
        var tracker = NotchProximityTracker()
        _ = tracker.update(point: CGPoint(x: notch.centerX, y: 940), zone: zone)
        let island = CGRect(x: 560, y: 700, width: 392, height: 282) // e.g. Home
        #expect(tracker.update(point: CGPoint(x: 600, y: 750), zone: zone, island: island) == nil)
        #expect(tracker.update(point: CGPoint(x: 600, y: 650), zone: zone, island: island) == false)
        // Entering still needs the entry zone, not the island.
        #expect(tracker.update(point: CGPoint(x: 600, y: 750), zone: zone, island: island) == nil)
    }

    @Test func resetReportsLeaveOnce() {
        var tracker = NotchProximityTracker()
        #expect(tracker.reset() == nil)
        _ = tracker.update(point: CGPoint(x: notch.centerX, y: 960), zone: NotchProximityZone(geometry: notch))
        #expect(tracker.reset() == false)
        #expect(tracker.reset() == nil)
    }

    @Test func edgesSnapToDevicePixels() {
        let rect = NotchProximityZone.aligned(CGRect(x: 10.3, y: 20.26, width: 5, height: 5), scale: 2)
        #expect(rect.minX == 10.5 && rect.minY == 20.5)
    }
}

@MainActor
@Suite("Idle approach ownership")
struct IdleApproachOwnershipTests {
    private func make() -> (IslandCoordinator, ActivityEngine, ManualScheduler) {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let coordinator = IslandCoordinator(engine: engine, scheduler: scheduler, animator: ImmediateIslandAnimator())
        coordinator.needsPanel = { true }
        coordinator.longDwellOpensHome = { false }
        return (coordinator, engine, scheduler)
    }

    @Test func islandTrackingDoesNotCloseTheIdleIsland() {
        let (coordinator, engine, scheduler) = make()
        coordinator.idleHover(true)
        scheduler.advance(by: IslandTiming.openDelay)
        #expect(coordinator.isIdlePresence)
        // The pointer is in the approach zone but below the small island:
        // the island's own tracking reports an exit. It must not close.
        coordinator.hoverChanged(false)
        scheduler.advance(by: 5)
        #expect(coordinator.isIdlePresence)
        // Leaving the proximity exit zone closes it.
        coordinator.idleHover(false)
        scheduler.advance(by: 5)
        #expect(engine.displayed == nil)
    }

    @Test func approachZoneHoversMediaWithoutReachingTheNotch() {
        let (coordinator, engine, scheduler) = make()
        coordinator.hoverExpandsMedia = { true }
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact,
                      content: .nowPlaying(NowPlayingContent(player: .init(bundleIdentifier: "com.apple.Music"), title: "Song",
                                                             artist: "Artist", album: nil, isPlaying: true, duration: 200, position: 10,
                                                             positionUpdatedAt: Date(), trackIdentifier: "demo:1", source: .systemNowPlaying)))
        scheduler.advance(by: IslandTiming.openDelay)
        coordinator.proximityChanged(true)            // 40 pt from the top, below the island
        scheduler.advance(by: IslandTiming.hoverDwell)
        #expect(coordinator.interaction == .hovered)
        coordinator.hoverChanged(true)                // the strip grows under the pointer
        coordinator.hoverChanged(false)               // …and it moves off the strip, still in the zone
        scheduler.advance(by: IslandTiming.hoverExitGrace + 0.1)
        #expect(coordinator.interaction == .hovered)  // stays: still near the notch
        coordinator.proximityChanged(false)
        scheduler.advance(by: IslandTiming.hoverExitGrace + 0.1)
        #expect(coordinator.interaction == .compact)
    }

    @Test func approachZoneLeavesNotificationsAlone() {
        let (coordinator, _, scheduler) = make()
        let recorder = NotificationInputRecorder()
        coordinator.notifications = recorder
        coordinator.notificationWillPresent()
        scheduler.advance(by: IslandTiming.openDelay)
        coordinator.proximityChanged(true)
        #expect(!recorder.events.contains { $0.hasPrefix("hover") }) // only the notification's own shape counts
    }

    @Test func approachDoesNotOpenHome() {
        let (coordinator, _, scheduler) = make()
        coordinator.idleHover(true)
        scheduler.advance(by: 10)
        #expect(coordinator.dashboard == nil) // glance at most; Home needs a click / long dwell
    }
}
