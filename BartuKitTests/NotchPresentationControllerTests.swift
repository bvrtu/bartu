import Foundation
import Testing
@testable import BartuKit

@MainActor
@Suite("Presentation state machine")
struct NotchPresentationControllerTests {
    let scheduler = ManualScheduler()
    let timing = PresentationTiming(openDelay: 0.03, settleDuration: 0.5, contentOutDuration: 0.1, collapseDuration: 0.4)
    let controller: NotchPresentationController
    let recorder = Recorder()

    @MainActor
    final class Recorder {
        var presented: [String?] = []
        var hideCount = 0
        var activated: [String?] = []
        var allowPresentation = true
    }

    init() {
        controller = NotchPresentationController(scheduler: scheduler, animator: ImmediateIslandAnimator(), timing: timing, queueCapacity: 10)
        let recorder = recorder
        controller.willPresent = { notification in
            recorder.presented.append(notification.title)
            return recorder.allowPresentation
        }
        controller.didHide = { recorder.hideCount += 1 }
        controller.activationHandler = { recorder.activated.append($0.title) }
        controller.displayDuration = { .five }
    }

    // MARK: Basic lifecycle

    @Test func presentsImmediatelyWhenHidden() {
        controller.enqueue(makeNotification(title: "Ayşe"))
        #expect(controller.phase == .appearing)
        #expect(controller.current?.title == "Ayşe")
        #expect(recorder.presented == ["Ayşe"])
        // The collapsed shell is rendered first; expansion starts a frame later.
        #expect(!controller.isShellExpanded)

        scheduler.advance(by: 0.03)
        #expect(controller.isShellExpanded)
        #expect(controller.isContentVisible)

        scheduler.advance(by: 0.5)
        #expect(controller.phase == .expanded)
    }

    @Test func dismissesAfterDisplayDurationAndCollapses() {
        controller.enqueue(makeNotification())
        scheduler.advance(by: 4.9)
        #expect(controller.phase == .expanded)

        scheduler.advance(by: 0.1) // t = 5.0
        #expect(controller.phase == .dismissing)
        #expect(!controller.isContentVisible)
        #expect(controller.isShellExpanded) // content fades first

        scheduler.advance(by: 0.1)
        #expect(!controller.isShellExpanded) // then the shell contracts

        scheduler.advance(by: 0.4)
        #expect(controller.phase == .hidden)
        #expect(controller.current == nil)
        #expect(recorder.hideCount == 1)
    }

    @Test func respectsConfiguredDuration() {
        controller.displayDuration = { .three }
        controller.enqueue(makeNotification())
        scheduler.advance(by: 2.9)
        #expect(controller.phase == .expanded)
        scheduler.advance(by: 0.1)
        #expect(controller.phase == .dismissing)
    }

    // MARK: Queue

    @Test func queuesWhileVisibleAndShowsNextAfterDismissal() {
        controller.enqueue(makeNotification(app: "WhatsApp", bundle: "wa", title: "Ayşe"))
        scheduler.advance(by: 1)
        controller.enqueue(makeNotification(app: "Telegram", bundle: "tg", title: "Berk"))
        #expect(controller.current?.title == "Ayşe")
        #expect(controller.queuedCount == 1)

        scheduler.advance(by: 4.0 + 0.1 + 0.4) // Ayşe fully dismissed at t = 5.5
        #expect(controller.current?.title == "Berk")
        #expect(controller.phase == .appearing)
        #expect(controller.queuedCount == 0)
        #expect(recorder.hideCount == 0) // panel never hidden between items

        scheduler.advance(by: 5.5)
        #expect(controller.phase == .hidden)
        #expect(recorder.hideCount == 1)
        #expect(recorder.presented == ["Ayşe", "Berk"])
    }

    @Test func sameSenderWhileVisibleUpdatesInPlaceAndRestartsTimer() {
        controller.enqueue(makeNotification(title: "Ayşe", body: "Neredesin?"))
        let id = controller.current?.id
        scheduler.advance(by: 3)
        controller.enqueue(makeNotification(title: "Ayşe", body: "Geliyor musun?"))

        #expect(controller.current?.id == id)
        #expect(controller.current?.body == "Geliyor musun?")
        #expect(controller.current?.coalescedCount == 2)
        #expect(controller.queuedCount == 0)

        scheduler.advance(by: 4.9) // t = 7.9: old timer (t = 5) must not fire
        #expect(controller.phase == .expanded)
        scheduler.advance(by: 0.1) // t = 8.0 = 3 + 5
        #expect(controller.phase == .dismissing)
    }

    // MARK: Interruption

    @Test func arrivalWhileDismissingReopensWithoutHiding() {
        controller.enqueue(makeNotification(bundle: "wa", title: "Ayşe"))
        scheduler.advance(by: 5.05)
        #expect(controller.phase == .dismissing)

        controller.enqueue(makeNotification(app: "Mail", bundle: "mail", title: "Apple"))
        #expect(controller.phase == .appearing)
        #expect(controller.current?.title == "Apple")
        #expect(controller.isShellExpanded)
        #expect(controller.isContentVisible)

        // The cancelled collapse must not hide the reopened island.
        scheduler.advance(by: 1)
        #expect(controller.phase == .expanded)
        #expect(recorder.hideCount == 0)
    }

    @Test func arrivalAfterShellStartedCollapsingReopens() {
        controller.enqueue(makeNotification(bundle: "wa", title: "Ayşe"))
        scheduler.advance(by: 5.2) // content gone, shell collapsing
        #expect(!controller.isShellExpanded)

        controller.enqueue(makeNotification(app: "Mail", bundle: "mail", title: "Apple"))
        scheduler.advance(by: 0.03)
        #expect(controller.isShellExpanded)
        #expect(controller.current?.title == "Apple")
        scheduler.advance(by: 1)
        #expect(recorder.hideCount == 0)
    }

    // MARK: Hover

    @Test func hoverPausesAndResumesWithRemainingTime() {
        controller.enqueue(makeNotification())
        scheduler.advance(by: 2)
        controller.hoverChanged(true)
        scheduler.advance(by: 20)
        #expect(controller.phase == .expanded)

        controller.hoverChanged(false) // 3 s were left
        scheduler.advance(by: 2.9)
        #expect(controller.phase == .expanded)
        scheduler.advance(by: 0.1)
        #expect(controller.phase == .dismissing)
    }

    @Test func hoverExitNeverResumesWithLessThanMinimum() {
        controller.enqueue(makeNotification())
        scheduler.advance(by: 4.9)
        controller.hoverChanged(true)
        scheduler.advance(by: 1)
        controller.hoverChanged(false) // only 0.1 s were left
        scheduler.advance(by: NotchStyle.minimumResumeDuration - 0.05)
        #expect(controller.phase == .expanded)
        scheduler.advance(by: 0.05)
        #expect(controller.phase == .dismissing)
    }

    @Test func hoverDuringDismissalBringsIslandBack() {
        controller.enqueue(makeNotification(title: "Ayşe"))
        scheduler.advance(by: 5.05)
        #expect(controller.phase == .dismissing)

        controller.hoverChanged(true)
        #expect(controller.phase == .appearing)
        #expect(controller.current?.title == "Ayşe")
        scheduler.advance(by: 30)
        #expect(controller.phase == .expanded) // paused while hovering
    }

    // MARK: "Until hovered and exited"

    @Test func stickyModeStaysUntilHoverExit() {
        controller.displayDuration = { .untilHoverExit }
        controller.enqueue(makeNotification())
        scheduler.advance(by: 120)
        #expect(controller.phase == .expanded)

        controller.hoverChanged(true)
        controller.hoverChanged(false)
        scheduler.advance(by: NotchStyle.hoverExitGrace)
        #expect(controller.phase == .dismissing)
    }

    @Test func stickyModeAdvancesWhenOthersAreWaiting() {
        controller.displayDuration = { .untilHoverExit }
        controller.enqueue(makeNotification(bundle: "a", title: "A"))
        scheduler.advance(by: 30)
        controller.enqueue(makeNotification(bundle: "b", title: "B"))
        scheduler.advance(by: NotchStyle.stickyFallbackDuration + 0.5)
        #expect(controller.current?.title == "B")
    }

    // MARK: User actions

    @Test func clickActivatesAndDismisses() {
        controller.enqueue(makeNotification(title: "Ayşe"))
        scheduler.advance(by: 1)
        controller.activateCurrent()
        #expect(recorder.activated == ["Ayşe"])
        #expect(controller.phase == .dismissing)
    }

    @Test func swipeDismissesEarly() {
        controller.enqueue(makeNotification())
        scheduler.advance(by: 1)
        controller.dismissCurrent()
        scheduler.advance(by: 0.5)
        #expect(controller.phase == .hidden)
        #expect(recorder.hideCount == 1)
    }

    // MARK: Robustness

    @Test func refusedPresentationDropsEverything() {
        recorder.allowPresentation = false
        controller.enqueue(makeNotification())
        #expect(controller.phase == .hidden)
        #expect(controller.current == nil)
        scheduler.advance(by: 10)
        #expect(controller.phase == .hidden)
    }

    @Test func resetHidesImmediately() {
        controller.enqueue(makeNotification(bundle: "a", title: "A"))
        controller.enqueue(makeNotification(bundle: "b", title: "B"))
        controller.reset()
        #expect(controller.phase == .hidden)
        #expect(controller.queuedCount == 0)
        #expect(recorder.hideCount == 1)
        scheduler.advance(by: 20)
        #expect(controller.phase == .hidden)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func noTimersRemainWhenIdle() {
        controller.enqueue(makeNotification())
        scheduler.advance(by: 10)
        #expect(controller.phase == .hidden)
        #expect(scheduler.pendingCount == 0)
    }
}
