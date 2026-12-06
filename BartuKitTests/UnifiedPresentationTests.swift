import Foundation
import Testing
@testable import BartuKit

private func activity(_ id: String, _ priority: ActivityPriority, at seconds: TimeInterval = 0,
                      policy: ActivityPolicy? = nil) -> IslandActivity {
    IslandActivity(id: id, priority: priority, presentation: .compact, content: .idle(.approach),
                   expiresAt: nil, updatedAt: Date(timeIntervalSinceReferenceDate: seconds), policy: policy)
}

@Suite("Activity policy (pure arbitration)")
struct ActivityPolicyTests {
    @Test func priorityThenRecency() {
        let winner = ActivityEngine.winner(among: [activity("a", .userHUD, at: 1), activity("b", .userHUD, at: 2),
                                                   activity("c", .passiveMedia, at: 3)], current: nil, interacting: [])
        #expect(winner?.id == "b")
    }

    @Test func scrubbingDefersNotificationButNotPrivacy() {
        let music = activity("music", .passiveMedia)
        let note = activity("note", .notification, at: 1)
        let privacy = activity("camera", .criticalPrivacy, at: 2)
        #expect(ActivityEngine.winner(among: [music, note], current: music, interacting: ["music"])?.id == "music")
        #expect(ActivityEngine.winner(among: [music, note], current: music, interacting: [])?.id == "note")
        #expect(ActivityEngine.winner(among: [music, note, privacy], current: music, interacting: ["music"])?.id == "camera")
    }

    @Test func dashboardOnlyYieldsToPrivacy() {
        let dashboard = activity("dashboard", .urgent)
        let note = activity("note", .notification, at: 1)
        let approval = activity("agent", .urgent, at: 2)
        let privacy = activity("mic", .criticalPrivacy, at: 3)
        #expect(ActivityEngine.winner(among: [dashboard, note], current: dashboard, interacting: [])?.id == "dashboard")
        // Another urgent item doesn't cover a dashboard the user works in.
        #expect(ActivityEngine.winner(among: [dashboard, approval], current: dashboard, interacting: ["dashboard"])?.id == "dashboard")
        #expect(ActivityEngine.winner(among: [dashboard, privacy], current: dashboard, interacting: ["dashboard"])?.id == "mic")
    }

    @Test func standardPoliciesDescribeTheProduct() {
        #expect(ActivityPolicy.standard(for: .trackChange).restoration == .discardWhenCovered)
        #expect(ActivityPolicy.standard(for: .passiveMedia).interactionLock == .deferBelow(.urgent))
        #expect(ActivityPolicy.standard(for: .urgent).interruptibility == .onlyAtOrAbove(.criticalPrivacy))
        #expect(ActivityPolicy.standard(for: .userHUD) == ActivityPolicy(priority: .userHUD))
    }
}

@MainActor
@Suite("Activity engine policy")
struct ActivityEnginePolicyTests {
    @Test func waitingActivityTakesOverWhenInteractionEnds() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact, content: .idle(.approach))
        engine.setInteracting("music", true)
        scheduler.advance(by: 1)
        engine.submit(id: "notification", priority: .notification, presentation: .peek, content: .notificationFixture)
        #expect(engine.displayed?.id == "music")
        #expect(engine.waiting.map(\.id) == ["notification"])
        #expect(!engine.wouldDisplay(priority: .notification))
        engine.setInteracting("music", false)
        #expect(engine.displayed?.id == "notification")
    }

    @Test func coveredTrackPeekIsNotRestored() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact, content: .idle(.approach))
        engine.submit(id: "peek", priority: .trackChange, presentation: .peek, content: .idle(.approach), duration: 4)
        engine.submit(id: "hud", priority: .userHUD, presentation: .compact, content: .idle(.approach), duration: 1)
        #expect(engine.activity("peek") == nil)
        scheduler.advance(by: 1.1)
        #expect(engine.displayed?.id == "music")
    }

    @Test func keepPositionAndUserDismissal() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        var keep = ActivityPolicy(priority: .ambient)
        keep.coalescing = .keepPosition
        engine.submit(id: "a", priority: .ambient, presentation: .compact, content: .idle(.approach), policy: keep)
        scheduler.advance(by: 1)
        engine.submit(id: "b", priority: .ambient, presentation: .compact, content: .idle(.approach))
        scheduler.advance(by: 1)
        engine.submit(id: "a", priority: .ambient, presentation: .compact, content: .idle(.approach), policy: keep)
        #expect(engine.displayed?.id == "b") // "a" updated but kept its older place

        var sticky = ActivityPolicy(priority: .userHUD)
        sticky.dismissal = .userOrSource
        engine.submit(id: "sticky", priority: .userHUD, presentation: .compact, content: .idle(.approach), duration: 1, policy: sticky)
        scheduler.advance(by: 5)
        #expect(engine.displayed?.id == "sticky")
    }
}

/// Records what the coordinator forwards to the notification presenter.
@MainActor
final class NotificationInputRecorder: NotificationInputHandling {
    var events: [String] = []
    func hoverChanged(_ inside: Bool) { events.append("hover:\(inside)") }
    func activateCurrent() { events.append("activate") }
    func dismissCurrent() { events.append("dismiss") }
    func expandCurrent() { events.append("expand") }
    func dropActions() { events.append("dropActions") }
    func resumeIfPending() { events.append("resume") }
}

@MainActor
@Suite("Unified notification presentation")
struct UnifiedNotificationPresentationTests {
    private func make() -> (IslandCoordinator, ActivityEngine, ManualScheduler, NotificationInputRecorder) {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let coordinator = IslandCoordinator(engine: engine, scheduler: scheduler, animator: ImmediateIslandAnimator())
        coordinator.needsPanel = { true }
        let recorder = NotificationInputRecorder()
        coordinator.notifications = recorder
        return (coordinator, engine, scheduler, recorder)
    }

    @Test func theEngineCarriesTheWholePresentation() {
        let (coordinator, engine, _, _) = make()
        coordinator.notificationStateChanged(.fixture(title: "Ada", queued: 2))
        let model = engine.displayed?.content.notificationModel
        #expect(model?.notification.title == "Ada")
        #expect(model?.queuedCount == 2)
        #expect(coordinator.notificationActive)
        #expect(coordinator.notificationPresentation == model)
        coordinator.notificationStateChanged(nil)
        #expect(engine.displayed == nil)
        #expect(!coordinator.notificationActive)
    }

    @Test func inputGoesToTheOwner() {
        let (coordinator, _, _, recorder) = make()
        coordinator.notificationStateChanged(.fixture())
        coordinator.hoverChanged(true)
        coordinator.tapped()
        coordinator.dismissNotification()
        coordinator.expandNotification()
        #expect(recorder.events == ["hover:true", "activate", "dismiss", "expand"])
    }

    @Test func dashboardMakesNotificationsWaitAndReleasesThem() {
        let (coordinator, _, _, recorder) = make()
        coordinator.openDashboard(.clipboard)
        #expect(!coordinator.canPresentNotification)
        coordinator.closeDashboard()
        #expect(coordinator.canPresentNotification)
        #expect(recorder.events.contains("resume"))
    }

    @Test func lockScreenGateIsSeparate() {
        let (coordinator, _, _, _) = make()
        var locked = true
        coordinator.notificationsAllowed = { !locked }
        #expect(!coordinator.canPresentNotification)
        locked = false
        #expect(coordinator.canPresentNotification)
    }

    @Test func phaseUpdatesKeepTheNotificationsPlace() {
        let (coordinator, engine, scheduler, _) = make()
        coordinator.notificationStateChanged(.fixture(phase: .appearing))
        let first = engine.displayed?.updatedAt
        scheduler.advance(by: 1)
        coordinator.notificationStateChanged(.fixture(phase: .expanded))
        #expect(engine.displayed?.updatedAt == first)
        coordinator.notificationStateChanged(.fixture(title: "New", id: UUID()))
        #expect(engine.displayed?.updatedAt != first)
    }
}

@MainActor
@Suite("Presenter publishes its state")
struct PresenterPublishingTests {
    @Test func appearingExpandedDismissingThenNil() {
        let scheduler = ManualScheduler()
        let controller = NotchPresentationController(scheduler: scheduler, animator: ImmediateIslandAnimator(),
                                                     timing: PresentationTiming(openDelay: 0.03, settleDuration: 0.5, contentOutDuration: 0.1, collapseDuration: 0.4))
        controller.displayDuration = { .three }
        var phases: [String] = []
        controller.onStateChange = { model in phases.append(model?.phase.rawValue ?? "nil") }
        controller.enqueue(NotificationPresentationModel.fixture().notification)
        scheduler.advance(by: 1)
        scheduler.advance(by: 3)
        scheduler.advance(by: 1)
        #expect(phases.first == "appearing")
        #expect(phases.contains("expanded"))
        #expect(phases.contains("dismissing"))
        #expect(phases.last == "nil")
    }
}
