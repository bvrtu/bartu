import Observation
import SwiftUI

/// Interaction states shared by every module (progressive disclosure):
///
///     idle ─▶ compact ─(hover)─▶ hovered ─(click / swipe down)─▶ expanded ─(drag)─▶ interacting
///
/// Hover only ever reveals a little more; a full panel needs a deliberate
/// click or swipe.
extension ActivityContent {
    var isDashboard: Bool {
        if case .dashboard = self { return true }
        return false
    }
}

enum IslandInteractionState: String, Sendable {
    case idle, compact, hovered, expanded, interacting
}

/// The single owner of the island: which activity the shell shows, where
/// pointer / swipe / key input goes, and when the panel is on screen.
///
/// Every activity — notifications included — lives in the `ActivityEngine`,
/// which picks the winner by priority and policy. A notification arrives
/// here as a `NotificationPresentationModel` from its presenter
/// (`notificationStateChanged`), is submitted like any other activity, and
/// receives input through `NotificationInputHandling` while it owns the
/// island.
///
/// The coordinator also tracks the best *other* activity (music, HUD) —
/// including while a notification covers it — so the shell morphs straight
/// from music into the notification and back instead of closing and
/// reopening.
@MainActor
@Observable
final class IslandCoordinator {
    static let notificationActivityID = "notification"
    static let dashboardActivityID = "dashboard"

    /// Activity being rendered (kept during the close animation).
    private(set) var shown: IslandActivity?
    /// Shell grown out of the notch for `shown`.
    private(set) var isOpen = false
    /// A notification currently owns the island (shown is underneath).
    private(set) var notificationActive = false
    /// The notification being presented (also while covered or dismissing).
    private(set) var notificationPresentation: NotificationPresentationModel?
    /// Receives input while a notification owns the island.
    @ObservationIgnored weak var notifications: NotificationInputHandling?
    /// Extra conditions for presenting notifications (screen locked, …).
    @ObservationIgnored var notificationsAllowed: () -> Bool = { true }
    @ObservationIgnored private var notificationsWereAllowed = true
    private(set) var interaction: IslandInteractionState = .idle
    /// Expanded player: Now Playing or the full Lyrics view.
    enum MediaPanelMode: String, Sendable { case nowPlaying, lyrics }
    private(set) var mediaPanelMode: MediaPanelMode = .nowPlaying

    func setMediaPanelMode(_ mode: MediaPanelMode) {
        guard mode != mediaPanelMode else { return }
        animator.animate(.modeChange) { mediaPanelMode = mode }
        layoutChanged?()
    }
    /// Open dashboard tab (shelf / clipboard), if any.
    private(set) var dashboard: DashboardTab?
    /// A file drag is over / near the island (shelf drop zone highlighted).
    private(set) var isDropTargeted = false
    /// Opened by a drag that hasn't dropped yet: closes if the drag leaves.
    @ObservationIgnored private var openedByDrag = false
    /// Opened from the keyboard: needs key focus (search field, arrows).
    @ObservationIgnored private(set) var wantsKeyFocus = false

    @ObservationIgnored let engine: ActivityEngine
    @ObservationIgnored private let scheduler: PresentationScheduling
    @ObservationIgnored private let animator: IslandAnimating
    @ObservationIgnored private var closeWork: ScheduledWork?
    @ObservationIgnored private var hoverWork: ScheduledWork?
    @ObservationIgnored private var isPointerInside = false
    /// Pointer in the approach zone below the notch (proximity monitor).
    @ObservationIgnored private var proximityInside = false
    /// Pointer over the island shape (its tracking area).
    @ObservationIgnored private var islandPointerInside = false

    /// The panel must be on screen (return false if it can't be shown).
    @ObservationIgnored var needsPanel: (() -> Bool)?
    /// Nothing of ours is visible any more.
    @ObservationIgnored var panelMayHide: (() -> Void)?
    /// Rendered size changed (hover tracking follows it).
    @ObservationIgnored var layoutChanged: (() -> Void)?
    /// The user is engaged with the media UI (hovered / expanded / scrubbing).
    @ObservationIgnored var engagementChanged: ((Bool) -> Void)?
    /// Expanded panel opened / closed (click-outside monitor).
    @ObservationIgnored var expandedChanged: ((Bool) -> Void)?
    /// Glanceable facts for the idle affordance (stage 2).
    @ObservationIgnored var glanceProvider: () -> HomeGlance = {
        HomeGlance(leadingSymbol: "clock", leadingText: Date().formatted(date: .omitted, time: .shortened), trailingSymbol: nil, trailingText: "")
    }
    /// Long dwell on the idle notch opens Home (Settings › Gestures).
    @ObservationIgnored var longDwellOpensHome: () -> Bool = { true }
    @ObservationIgnored private var idleWork: ScheduledWork?
    static let idleActivityID = "idle"
    /// Stage 1 → 2 and stage 2 → Home dwell times.
    static let glanceDwell: TimeInterval = 0.2
    static let homeDwell: TimeInterval = 1.1
    static let idleLeaveGrace: TimeInterval = 0.18

    /// Hover on music shows the track strip (Settings › Gestures).
    @ObservationIgnored var hoverExpandsMedia: () -> Bool = { true }
    /// Dashboard opened / closed: (tab, wants keyboard focus).
    @ObservationIgnored var dashboardChanged: ((DashboardTab?, Bool) -> Void)?

    init(engine: ActivityEngine, scheduler: PresentationScheduling, animator: IslandAnimating) {
        self.engine = engine
        self.scheduler = scheduler
        self.animator = animator
        engine.onChange = { [weak self] in
            self?.engineChanged()
        }
    }

    /// Visible activity other than a notification.
    var renderable: IslandActivity? { notificationActive ? nil : (isOpen ? shown : nil) }

    var isMedia: Bool {
        if case .nowPlaying? = shown?.content { return true }
        return false
    }

    // MARK: - Notifications

    /// May a notification start presenting now? The engine's policy decides
    /// (an open dashboard, scrubbing or an urgent activity make it wait),
    /// plus `notificationsAllowed` (screen locked, no display).
    var canPresentNotification: Bool {
        notificationsAllowed() && engine.wouldDisplay(priority: .notification)
    }

    /// A notification is about to appear: the panel must be on screen.
    /// Returns false if it can't be (no usable display).
    func notificationWillPresent() -> Bool {
        needsPanel?() ?? true
    }

    /// The presenter's state changed (nil: no notification on screen).
    func notificationStateChanged(_ model: NotificationPresentationModel?) {
        let previous = notificationPresentation
        notificationPresentation = model
        guard let model else {
            engine.end(Self.notificationActivityID)
            return
        }
        // A different notification counts as new; phase changes of the same
        // one keep its place.
        var policy = ActivityPolicy.standard(for: .notification)
        if previous?.notification.id == model.notification.id { policy.coalescing = .keepPosition }
        engine.submit(id: Self.notificationActivityID, priority: .notification, presentation: .peek,
                      content: .notification(model), policy: policy)
    }

    func dismissNotification() { notifications?.dismissCurrent() }
    func expandNotification() { notifications?.expandCurrent() }
    func notificationActionsExpired() { notifications?.dropActions() }

    /// Screen unlocked / display back: show notifications that waited.
    func resumeNotifications() {
        guard canPresentNotification else { return }
        notifications?.resumeIfPending()
    }

    // MARK: - Engine

    private func engineChanged() {
        let wasNotification = notificationActive
        notificationActive = engine.displayed?.content.isNotification == true
        if notificationActive, !wasNotification, interaction != .compact, interaction != .idle {
            // A notification takes over: drop any disclosure underneath.
            setInteraction(.compact, animation: .collapsePanel)
        }
        if let background = engine.best(where: { !$0.content.isNotification }) {
            show(background)
        } else {
            close()
        }
        // An interaction / dashboard ended: notifications that waited come in.
        let allowed = canPresentNotification
        if allowed, !notificationsWereAllowed { notifications?.resumeIfPending() }
        notificationsWereAllowed = allowed
    }

    private func show(_ activity: IslandActivity) {
        closeWork?.cancel()
        closeWork = nil
        if shown == nil || !isOpen {
            guard needsPanel?() ?? true else { return }
            let wasShown = shown != nil
            shown = activity
            interaction = activity.content.isDashboard ? .expanded : .compact
            layoutChanged?()
            if wasShown || notificationActive {
                // Reopening mid-close, or growing underneath a notification:
                // morph from the current shape.
                animator.animate(.activitySwitch) { isOpen = true }
            } else {
                // Let the notch-sized shell render once, then grow.
                scheduler.schedule(after: IslandTiming.openDelay) { [weak self] in
                    guard let self, self.shown != nil, self.closeWork == nil else { return }
                    self.animator.animate(Self.openKind(for: self.shown)) { self.isOpen = true }
                    self.layoutChanged?()
                }
            }
        } else if shown != activity {
            let switchesKind = !Self.sameKind(shown, activity)
            animator.animate(switchesKind ? (activity.content.isDashboard ? .expandPanel : .activitySwitch) : .contentUpdate) {
                shown = activity
                if activity.content.isDashboard {
                    interaction = .expanded
                } else if !isMedia, interaction != .compact {
                    interaction = .compact
                }
            }
            layoutChanged?()
        }
    }

    private func close() {
        hoverWork?.cancel()
        hoverWork = nil
        guard shown != nil else {
            // The panel goes only when nothing at all is shown.
            if engine.displayed == nil { panelMayHide?() }
            return
        }
        guard closeWork == nil else { return }
        let wasEngaged = isEngaged
        animator.animate(.shellClose) {
            isOpen = false
            interaction = .idle
        }
        if wasEngaged { engagementChanged?(false) }
        expandedChanged?(false)
        closeWork = scheduler.schedule(after: IslandTiming.collapseDuration) { [weak self] in
            guard let self else { return }
            self.closeWork = nil
            guard !self.isOpen else { return }
            self.shown = nil
            self.layoutChanged?()
            if self.engine.displayed == nil { self.panelMayHide?() }
        }
    }

    private static func openKind(for activity: IslandActivity?) -> IslandAnimationKind {
        if case .hud? = activity?.content { return .hudPeek }
        return .shellOpen
    }

    private static func sameKind(_ lhs: IslandActivity?, _ rhs: IslandActivity) -> Bool {
        switch (lhs?.content, rhs.content) {
        case (.hud?, .hud), (.nowPlaying?, .nowPlaying): lhs?.presentation == rhs.presentation
        default: false
        }
    }

    // MARK: - Interaction

    private var isEngaged: Bool {
        interaction == .hovered || interaction == .expanded || interaction == .interacting
    }

    private var canInteract: Bool { (isMedia || isExternal || isTimer) && isOpen && !notificationActive }

    /// Timers hover to a control strip; a click opens the Timers dashboard.
    var isTimer: Bool {
        if case .timer? = shown?.content { return true }
        return false
    }

    var isExternal: Bool {
        if case .external? = shown?.content { return true }
        return false
    }

    var isDashboard: Bool {
        if case .dashboard? = shown?.content { return true }
        return false
    }

    private func setInteraction(_ state: IslandInteractionState, animation kind: IslandAnimationKind) {
        guard state != interaction else { return }
        let wasEngaged = isEngaged
        let wasExpanded = interaction == .expanded || interaction == .interacting
        animator.animate(kind) { interaction = state }
        layoutChanged?()
        if wasEngaged != isEngaged { engagementChanged?(isEngaged) }
        let isExpanded = interaction == .expanded || interaction == .interacting
        if wasExpanded != isExpanded {
            expandedChanged?(isExpanded)
            // The player always reopens on Now Playing.
            if !isExpanded { mediaPanelMode = .nowPlaying }
        }
        // Scrubbing is an interaction: the activity's lock makes lower
        // arrivals (a notification) wait until the drag ends. An open but
        // idle player still folds under a notification.
        if let shown, !shown.content.isDashboard { engine.setInteracting(shown.id, state == .interacting) }
    }

    /// The pointer entered / left the approach zone below the notch
    /// (`NotchProximityMonitor`, with hysteresis). The zone counts as being
    /// on the island for whatever it shows, so nobody has to push the
    /// pointer into the notch band (where a full-screen app's hidden menu
    /// bar appears):
    /// - nothing shown / idle presence → the idle approach (`idleHover`)
    /// - media, timer, agent card, dashboard → the normal hover logic
    /// - notifications keep their own pointer handling (island only)
    func proximityChanged(_ inside: Bool) {
        proximityInside = inside
        if notificationActive { return }
        if engine.displayed == nil || isIdlePresence {
            idleHover(inside)
            return
        }
        pointerChanged(proximityInside || islandPointerInside)
    }

    /// The island's own tracking area (pointer over the island shape).
    func hoverChanged(_ inside: Bool) {
        if notificationActive {
            // The notification owns the island: its presenter handles the
            // pointer (timer pause, dwell-to-expand).
            isPointerInside = inside
            notifications?.hoverChanged(inside)
            return
        }
        islandPointerInside = inside
        // Idle presence is owned by the proximity monitor (`idleHover`): the
        // approach zone reaches below the small idle island, so the island's
        // own enter / exit would close it while the pointer is still near.
        if isIdlePresence { return }
        pointerChanged(proximityInside || islandPointerInside)
    }

    /// Pointer on the island (its shape or the approach zone).
    private func pointerChanged(_ inside: Bool) {
        guard inside != isPointerInside else { return }
        isPointerInside = inside
        hoverWork?.cancel()
        hoverWork = nil
        if dashboard != nil {
            // Pointer-opened dashboards close after the pointer leaves;
            // keyboard-opened ones stay until Esc / click outside.
            if !inside, !wantsKeyFocus, !openedByDrag, !isDropTargeted {
                hoverWork = scheduler.schedule(after: IslandTiming.expandedExitGrace) { [weak self] in
                    self?.hoverWork = nil
                    self?.closeDashboard()
                }
            }
            return
        }
        guard canInteract else { return }
        switch (interaction, inside) {
        case (.compact, true) where isTimer || hoverExpandsMedia():
            hoverWork = scheduler.schedule(after: IslandTiming.hoverDwell) { [weak self] in
                self?.hoverWork = nil
                self?.setInteraction(.hovered, animation: .compactHover)
            }
        case (.hovered, false):
            hoverWork = scheduler.schedule(after: IslandTiming.hoverExitGrace) { [weak self] in
                self?.hoverWork = nil
                self?.setInteraction(.compact, animation: .compactHover)
            }
        case (.expanded, false):
            scheduleExpandedExit()
        default:
            break
        }
    }

    /// Leaving an expanded panel collapses it after a grace period.
    private func scheduleExpandedExit() {
        hoverWork?.cancel()
        hoverWork = scheduler.schedule(after: IslandTiming.expandedExitGrace) { [weak self] in
            self?.hoverWork = nil
            guard self?.interaction == .expanded else { return }
            self?.setInteraction(.compact, animation: .collapsePanel)
        }
    }

    /// Single click on the island (not on a control).
    func tapped() {
        if notificationActive {
            notifications?.activateCurrent()
            return
        }
        if isIdlePresence {
            openDashboard(.home)
            return
        }
        if !notificationActive, let tab = Self.dashboardTab(for: shown?.content) {
            openDashboard(tab)
            return
        }
        guard canInteract else { return }
        switch interaction {
        case .compact, .hovered: expand()
        default: break
        }
    }

    func expand() {
        guard canInteract, !isTimer else { return }
        hoverWork?.cancel()
        hoverWork = nil
        setInteraction(.expanded, animation: .expandPanel)
    }

    /// Click outside, swipe up on a panel, Escape.
    func collapse() {
        if dashboard != nil {
            closeDashboard()
            return
        }
        guard interaction != .idle, interaction != .compact else { return }
        hoverWork?.cancel()
        hoverWork = nil
        setInteraction(isPointerInside ? .hovered : .compact, animation: .collapsePanel)
    }

    /// Scrubber drag began / ended.
    func setInteracting(_ active: Bool) {
        if active {
            guard interaction == .expanded else { return }
            setInteraction(.interacting, animation: .contentUpdate)
        } else if interaction == .interacting {
            setInteraction(.expanded, animation: .contentUpdate)
            if !isPointerInside { scheduleExpandedExit() }
        }
    }

    // MARK: - Idle notch presence

    var isIdlePresence: Bool {
        if case .idle? = shown?.content { return true }
        return false
    }

    /// The pointer entered / left the approach zone below the notch
    /// (`NotchProximityMonitor`, with hysteresis).
    func idleHover(_ inside: Bool) {
        if !inside {
            if isIdlePresence { isPointerInside = false; leaveIdleSoon() }
            return
        }
        // Only when truly idle: nothing else owns the island.
        guard engine.displayed == nil, dashboard == nil else { return }
        isPointerInside = true
        idleWork?.cancel()
        engine.submit(id: Self.idleActivityID, priority: .ambient, presentation: .compact, content: .idle(.approach))
        idleWork = scheduler.schedule(after: Self.glanceDwell) { [weak self] in
            guard let self, self.isIdlePresence, self.isPointerInside else { return }
            self.engine.submit(id: Self.idleActivityID, priority: .ambient, presentation: .compact,
                               content: .idle(.glance(self.glanceProvider())))
            guard self.longDwellOpensHome() else { self.idleWork = nil; return }
            self.idleWork = self.scheduler.schedule(after: Self.homeDwell) { [weak self] in
                guard let self, self.isIdlePresence, self.isPointerInside else { return }
                self.idleWork = nil
                self.openDashboard(.home)
            }
        }
    }

    private func leaveIdleSoon() {
        idleWork?.cancel()
        idleWork = scheduler.schedule(after: Self.idleLeaveGrace) { [weak self] in
            guard let self, !self.isPointerInside else { return }
            self.idleWork = nil
            self.engine.end(Self.idleActivityID)
        }
    }

    // MARK: - Dashboard

    /// Which dashboard a tap on a compact activity opens.
    static func dashboardTab(for content: ActivityContent?) -> DashboardTab? {
        switch content {
        case .timer?: return .timers
        case .stats?: return .stats
        case .status(let status)?:
            switch status.kind {
            case .shelf: return .shelf
            case .calendarEvent: return .calendar
            case .weather: return .today
            case .timerDone: return .timers
            default: return nil
            }
        default: return nil
        }
    }

    func openDashboard(_ tab: DashboardTab, keyFocus: Bool = false) {
        hoverWork?.cancel()
        hoverWork = nil
        idleWork?.cancel()
        idleWork = nil
        engine.end(Self.idleActivityID)
        let changed = dashboard != tab || wantsKeyFocus != keyFocus
        dashboard = tab
        wantsKeyFocus = keyFocus
        if !keyFocus { openedByDrag = false }
        engine.submit(id: Self.dashboardActivityID, priority: .urgent, presentation: .peek, content: .dashboard(tab))
        // Working in a dashboard is an interaction (notifications wait).
        engine.setInteracting(Self.dashboardActivityID, true)
        expandedChanged?(true)
        if changed { dashboardChanged?(tab, keyFocus) }
    }

    func toggleDashboard(_ tab: DashboardTab, keyFocus: Bool) {
        if dashboard == tab { closeDashboard() } else { openDashboard(tab, keyFocus: keyFocus) }
    }

    func closeDashboard() {
        guard dashboard != nil else { return }
        dashboard = nil
        wantsKeyFocus = false
        openedByDrag = false
        isDropTargeted = false
        hoverWork?.cancel()
        hoverWork = nil
        expandedChanged?(false)
        dashboardChanged?(nil, false)
        engine.end(Self.dashboardActivityID)
        if case .dashboard? = shown?.content {} else if interaction != .compact, isOpen {
            interaction = .compact
        }
    }

    /// A file drag entered / left the notch area.
    func dragEntered() {
        isDropTargeted = true
        if dashboard == nil {
            openedByDrag = true
            openDashboard(.shelf)
            openedByDrag = true
        } else if dashboard != .shelf {
            openDashboard(.shelf, keyFocus: false)
        }
    }

    func dragExited() {
        isDropTargeted = false
        guard openedByDrag else { return }
        hoverWork?.cancel()
        hoverWork = scheduler.schedule(after: IslandTiming.hoverExitGrace) { [weak self] in
            self?.hoverWork = nil
            guard let self, self.openedByDrag, !self.isDropTargeted else { return }
            self.closeDashboard()
        }
    }

    /// Files were dropped: the shelf stays open for the pointer.
    func dropCompleted() {
        isDropTargeted = false
        openedByDrag = false
        hoverWork?.cancel()
        hoverWork = scheduler.schedule(after: 2.0) { [weak self] in
            self?.hoverWork = nil
            guard let self, !self.isPointerInside, !self.wantsKeyFocus else { return }
            self.closeDashboard()
        }
    }

    /// Clears everything (display lost, app quitting).
    func reset() {
        closeWork?.cancel()
        hoverWork?.cancel()
        closeWork = nil
        hoverWork = nil
        shown = nil
        isOpen = false
        interaction = .idle
        isPointerInside = false
        dashboard = nil
        isDropTargeted = false
        openedByDrag = false
        wantsKeyFocus = false
    }
}
