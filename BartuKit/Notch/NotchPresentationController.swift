import AppKit
import Observation

/// Notification presenter: the notification *semantics* — current
/// notification, queue, same-sender merging, phase, dismissal timer, hover
/// pause, dwell-to-expand and content animation sequencing.
///
/// It does not own the island. Every change is published as a
/// `NotificationPresentationModel` (`onStateChange`), which the coordinator
/// submits to the `ActivityEngine` like any other activity; the engine
/// decides ownership, and input reaches this type through the coordinator
/// (`NotificationInputHandling`).
///
/// State machine:
///
///     hidden ──enqueue──▶ appearing ──settle──▶ expanded
///       ▲                    │  ▲                  │
///       │                    │  └──hover/arrival───┤ (while dismissing)
///       │                    ▼                     ▼
///       └──collapse done── dismissing ◀──timeout/tap/swipe
///
/// Arrivals while visible are queued (or merged into the visible one when
/// they come from the same sender). Arrivals while dismissing reopen the
/// island immediately with the next notification — the spring simply
/// retargets, so there is never a second window or a visual jump.
@MainActor
@Observable
final class NotchPresentationController {
    enum Phase: String, Sendable {
        case hidden
        case appearing
        case expanded
        case dismissing
    }

    private(set) var phase: Phase = .hidden { didSet { publishIfChanged() } }
    private(set) var current: CapturedNotification? { didSet { publishIfChanged() } }
    /// Drives the shell size (collapsed notch vs. expanded island).
    private(set) var isShellExpanded = false { didSet { publishIfChanged() } }
    /// Drives the content opacity / blur / offset.
    private(set) var isContentVisible = false { didSet { publishIfChanged() } }
    private(set) var isHovering = false { didSet { publishIfChanged() } }
    private(set) var queuedCount = 0 { didSet { publishIfChanged() } }
    /// Size class of the island: `.notificationPeek` while a notification is
    /// passively shown, `.expanded` after a deliberate hover, `.idle` when
    /// hidden. Layout and typography follow it (see `IslandMetrics`).
    private(set) var mode: IslandPresentationMode = .idle { didSet { publishIfChanged() } }

    /// The published presentation state (nil = no notification on screen).
    var model: NotificationPresentationModel? {
        guard let current else { return nil }
        let published: NotificationPresentationModel.Phase
        switch phase {
        case .hidden: return nil
        case .appearing: published = .appearing
        case .expanded: published = .expanded
        case .dismissing: published = .dismissing
        }
        return NotificationPresentationModel(
            notification: current, mode: mode == .idle ? .notificationPeek : mode, phase: published,
            isShellExpanded: isShellExpanded, isContentVisible: isContentVisible, isHovering: isHovering,
            queuedCount: queuedCount)
    }

    /// Every presentation change (inside the change's animation transaction,
    /// so whatever renders the model animates the same way).
    @ObservationIgnored var onStateChange: ((NotificationPresentationModel?) -> Void)?
    @ObservationIgnored private var lastPublished: NotificationPresentationModel?

    private func publishIfChanged() {
        let model = model
        guard model != lastPublished else { return }
        lastPublished = model
        onStateChange?(model)
    }

    // MARK: Hooks (set by the window controller / app environment)

    /// Called before a notification becomes visible. Return `false` if it
    /// cannot be shown (e.g. no usable display); it is then dropped.
    @ObservationIgnored var willPresent: ((CapturedNotification) -> Bool)?
    /// Called once the island has fully collapsed and nothing is waiting.
    @ObservationIgnored var didHide: (() -> Void)?
    /// Called when the user clicks the island.
    @ObservationIgnored var activationHandler: ((CapturedNotification) -> Void)?
    /// Current display-duration preference.
    @ObservationIgnored var displayDuration: () -> DisplayDuration = { .five }
    @ObservationIgnored var timing: PresentationTiming
    /// Hovering the peek for `timing.expandDwell` expands it.
    @ObservationIgnored var expandsOnHover: () -> Bool = { true }
    /// Whether expanding would reveal anything (truncated text, subtitle).
    /// Without it, hover only reveals the close control — no size jump.
    @ObservationIgnored var hasMoreToShow: (CapturedNotification) -> Bool = { _ in true }
    /// False while the user works in a dashboard (shelf, clipboard): new
    /// notifications wait in the queue instead of covering it.
    @ObservationIgnored var canPresent: () -> Bool = { true }

    // MARK: Private state

    @ObservationIgnored private var queue: PresentationQueue
    @ObservationIgnored private let scheduler: PresentationScheduling
    @ObservationIgnored private let animator: IslandAnimating
    @ObservationIgnored private var dismissWork: ScheduledWork?
    @ObservationIgnored private var phaseWork: ScheduledWork?
    @ObservationIgnored private var expandWork: ScheduledWork?
    @ObservationIgnored private var dismissDeadline: Date? {
        didSet {
            guard dismissDeadline != oldValue else { return }
            onCountdownChange?(dismissDeadline.map { scheduler.now...max(scheduler.now, $0) })
        }
    }
    /// The running auto-dismiss window (start…deadline), nil while paused /
    /// sticky. Drives the countdown line under the notification.
    @ObservationIgnored var onCountdownChange: ((ClosedRange<Date>?) -> Void)?
    /// Time left on the dismissal timer when the pointer entered.
    @ObservationIgnored private var pausedRemaining: TimeInterval?

    init(
        scheduler: PresentationScheduling,
        animator: IslandAnimating,
        timing: PresentationTiming,
        queueCapacity: Int = NotchStyle.maxQueueSize
    ) {
        self.scheduler = scheduler
        self.animator = animator
        self.timing = timing
        self.queue = PresentationQueue(capacity: queueCapacity)
    }

    var isVisible: Bool { phase != .hidden }

    // MARK: - Input

    func enqueue(_ notification: CapturedNotification) {
        Log.presentation.info("Enqueue in phase \(self.phase.rawValue, privacy: .public): \(notification.redactedDescription, privacy: .public)")
        switch phase {
        case .hidden:
            guard canPresent() else {
                push(notification)
                return
            }
            present(notification)

        case .appearing, .expanded:
            if let current, current.coalescingKey == notification.coalescingKey {
                // Same sender again: update in place instead of queueing.
                animator.animate(.contentUpdate) { self.current = current.merging(notification) }
                restartDismissTimerIfNeeded()
                return
            }
            push(notification)
            // "Until hovered" mode must not block a growing queue forever.
            if displayDuration().seconds == nil, dismissWork == nil, !isHovering {
                scheduleDismiss(after: NotchStyle.stickyFallbackDuration)
            }

        case .dismissing:
            // Reopen gracefully: the collapsing spring retargets to the new size.
            push(notification)
            if let next = popNext() {
                present(next)
            }
        }
    }

    func hoverChanged(_ inside: Bool) {
        guard inside != isHovering else { return }
        isHovering = inside
        switch phase {
        case .appearing, .expanded:
            if inside {
                pausedRemaining = dismissDeadline.map { max(0, $0.timeIntervalSince(scheduler.now)) }
                cancelDismissTimer()
                scheduleExpandIfNeeded()
            } else {
                collapseToPeek()
                if let seconds = displayDuration().seconds {
                    let remaining = pausedRemaining ?? seconds
                    scheduleDismiss(after: max(remaining, NotchStyle.minimumResumeDuration))
                } else {
                    scheduleDismiss(after: NotchStyle.hoverExitGrace)
                }
                pausedRemaining = nil
            }
        case .dismissing:
            // Pointer caught the island on its way out: bring it back.
            if inside, let current {
                present(current)
            }
        case .hidden:
            break
        }
    }

    /// Better artwork for an app whose notification is on screen or waiting
    /// (e.g. the official App Store icon arrived after presentation
    /// started). Matched by application, since merged notifications keep the
    /// first notification's identity. Only upgrades; never replaces an icon
    /// with a worse one. Timers, phase and queue order are untouched.
    func upgradeIcon(applicationKey: String, icon: NSImage, source: AppIconSource, remoteBundleIdentifier: String?, confidence: IdentityConfidence? = nil) {
        if let current, current.applicationKey == applicationKey, source.rank > current.iconSource.rank {
            animator.animate(.contentUpdate) {
                self.current = current.withIcon(icon, source: source, remoteBundleIdentifier: remoteBundleIdentifier, confidence: confidence)
            }
        }
        queue.upgradeIcon(applicationKey: applicationKey, icon: icon, source: source, remoteBundleIdentifier: remoteBundleIdentifier, confidence: confidence)
    }

    /// The banner's actions went away (it closed): stop offering them.
    func dropActions() {
        guard var current, !current.actions.isEmpty else { return }
        current.actions = []
        animator.animate(.contentUpdate) { self.current = current }
    }

    /// Deliberately expands the visible notification (hover dwell does the
    /// same; also used by the DEBUG tooling and future click-to-expand).
    func expandCurrent() {
        guard phase == .appearing || phase == .expanded, mode == .notificationPeek else { return }
        expandWork?.cancel()
        expandWork = nil
        animator.animate(.modeChange) { self.mode = .expanded }
    }

    /// Click on the island: open the source app and dismiss.
    func activateCurrent() {
        guard let current, phase == .appearing || phase == .expanded else { return }
        activationHandler?(current)
        beginDismiss()
    }

    /// Swipe up, click outside, Escape.
    func dismissCurrent() {
        beginDismiss()
    }

    /// Drops everything and hides without animation (display removed,
    /// feature switched off, ...).
    func reset() {
        cancelAllWork()
        queue.removeAll()
        queuedCount = 0
        let wasVisible = phase != .hidden
        current = nil
        phase = .hidden
        isShellExpanded = false
        isContentVisible = false
        isHovering = false
        pausedRemaining = nil
        mode = .idle
        if wasVisible { didHide?() }
    }

    // MARK: - Transitions

    private func present(_ notification: CapturedNotification) {
        cancelAllWork()
        guard willPresent?(notification) ?? true else {
            Log.presentation.notice("Presentation refused (no usable display); dropping notification and queue")
            reset()
            return
        }
        // From hidden, the shell first appears at notch size (invisible
        // against the hardware) and only then expands; see `openDelay`.
        let isFreshOpen = !isShellExpanded
        if mode == .idle || isFreshOpen {
            mode = .notificationPeek
        } else if mode != .notificationPeek {
            animator.animate(.modeChange) { self.mode = .notificationPeek }
        }
        current = notification
        phase = .appearing
        pausedRemaining = nil

        let expand: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.phase == .appearing else { return }
            self.animator.animate(.shellOpen) { self.isShellExpanded = true }
            self.animator.animate(.contentIn) { self.isContentVisible = true }
            self.phaseWork = self.scheduler.schedule(after: self.timing.settleDuration) { [weak self] in
                guard let self, self.phase == .appearing else { return }
                self.phase = .expanded
            }
        }
        if isFreshOpen, timing.openDelay > 0 {
            phaseWork = scheduler.schedule(after: timing.openDelay, expand)
        } else {
            expand()
        }
        restartDismissTimerIfNeeded()
        if isHovering { scheduleExpandIfNeeded() }
    }

    private func beginDismiss() {
        guard phase == .appearing || phase == .expanded else { return }
        cancelAllWork()
        phase = .dismissing
        animator.animate(.contentOut) { self.isContentVisible = false }
        phaseWork = scheduler.schedule(after: timing.contentOutDuration) { [weak self] in
            guard let self, self.phase == .dismissing else { return }
            self.animator.animate(.shellClose) { self.isShellExpanded = false }
            self.phaseWork = self.scheduler.schedule(after: self.timing.collapseDuration) { [weak self] in
                guard let self, self.phase == .dismissing else { return }
                self.finishDismiss()
            }
        }
    }

    /// The dashboard closed: show what arrived meanwhile.
    func resumeIfPending() {
        guard phase == .hidden, canPresent(), let next = popNext() else { return }
        present(next)
    }

    private func finishDismiss() {
        phaseWork = nil
        current = nil
        phase = .hidden
        pausedRemaining = nil
        if canPresent(), let next = popNext() {
            present(next)
        } else {
            isHovering = false
            mode = .idle
            didHide?()
        }
    }

    // MARK: - Timer

    private func restartDismissTimerIfNeeded() {
        guard !isHovering else { return }
        if let seconds = displayDuration().seconds {
            scheduleDismiss(after: seconds)
        } else if !queue.isEmpty {
            scheduleDismiss(after: NotchStyle.stickyFallbackDuration)
        } else {
            cancelDismissTimer()
        }
    }

    private func scheduleDismiss(after delay: TimeInterval) {
        dismissWork?.cancel()
        dismissDeadline = scheduler.now.addingTimeInterval(delay)
        dismissWork = scheduler.schedule(after: delay) { [weak self] in
            self?.dismissWork = nil
            self?.dismissDeadline = nil
            self?.beginDismiss()
        }
    }

    private func cancelDismissTimer() {
        dismissWork?.cancel()
        dismissWork = nil
        dismissDeadline = nil
    }

    private func cancelAllWork() {
        cancelDismissTimer()
        phaseWork?.cancel()
        phaseWork = nil
        expandWork?.cancel()
        expandWork = nil
    }

    // MARK: - Mode

    /// Deliberate interaction: after the pointer rests on the peek for
    /// `expandDwell`, the island grows into the expanded notification.
    private func scheduleExpandIfNeeded() {
        guard expandsOnHover(), mode == .notificationPeek, expandWork == nil,
              let current, hasMoreToShow(current) else { return }
        expandWork = scheduler.schedule(after: timing.expandDwell) { [weak self] in
            guard let self else { return }
            self.expandWork = nil
            guard self.isHovering, self.phase == .appearing || self.phase == .expanded,
                  self.mode == .notificationPeek else { return }
            self.animator.animate(.modeChange) { self.mode = .expanded }
        }
    }

    private func collapseToPeek() {
        expandWork?.cancel()
        expandWork = nil
        guard mode == .expanded else { return }
        animator.animate(.modeChange) { self.mode = .notificationPeek }
    }

    // MARK: - Queue helpers

    private func push(_ notification: CapturedNotification) {
        if queue.push(notification) == .appendedDroppingOldest {
            Log.presentation.notice("Queue full (\(self.queue.capacity)); dropped oldest notification")
        }
        queuedCount = queue.count
    }

    private func popNext() -> CapturedNotification? {
        let next = queue.popFirst()
        queuedCount = queue.count
        return next
    }
}

extension NotchPresentationController: NotificationInputHandling {}
