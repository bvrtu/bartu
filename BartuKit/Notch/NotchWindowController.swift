import AppKit
import Observation
import SwiftUI

/// Owns the single notch panel: creates it lazily, positions it over the
/// notch, shows it only while something is presented and keeps it correct
/// across display changes and sleep/wake.
///
/// When idle the panel is ordered out, so nothing of ours covers the notch
/// and tools like Alcove keep working normally.
@MainActor
final class NotchWindowController {
    let viewModel: IslandViewModel
    private let presentation: NotchPresentationController
    private let settings: AppSettings
    private let coordinator: IslandCoordinator

    private(set) var panel: NotchPanel?
    private var containerView: NotchContainerView?
    private var panelSize: CGSize = .zero
    private var escapeMonitor: Any?
    private var notificationTokens: [NSObjectProtocol] = []

    /// Current geometry, panel frame (both screen coordinates). DEBUG overlay hook.
    var onGeometryChanged: ((NotchGeometry?, CGRect?) -> Void)?

    private(set) var geometry: NotchGeometry? {
        didSet {
            viewModel.geometry = geometry
            if geometry != oldValue { logGeometry() }
        }
    }

    private let nowPlaying: NowPlayingModule?
    private let dashboard: DashboardServices?
    private var outsideClickMonitor: Any?
    /// Screen locked (or otherwise suspended): nothing is shown; notifications
    /// wait in the queue; activities come back on resume.
    private(set) var isSuspended = false
    let dragWatcher = FileDragWatcher()
    /// Idle hover sensor on the notch (shown only while our panel isn't).
    let sentinel = NotchSentinel()
    /// Idle approach: pointer proximity below the notch (passive, no window).
    let proximity = NotchProximityMonitor()

    init(presentation: NotchPresentationController, settings: AppSettings,
         coordinator: IslandCoordinator, artwork: NowPlayingArtworkProvider?, nowPlaying: NowPlayingModule? = nil,
         dashboard: DashboardServices? = nil) {
        self.nowPlaying = nowPlaying
        self.dashboard = dashboard
        self.presentation = presentation
        self.settings = settings
        self.coordinator = coordinator
        self.viewModel = IslandViewModel(
            coordinator: coordinator,
            widthPreference: settings.islandWidth,
            profile: .forIntensity(settings.animationIntensity),
            artwork: artwork,
            nowPlaying: nowPlaying
        )
        viewModel.dashboard = dashboard
        coordinator.needsPanel = { [weak self] in
            self?.showPanelForActivity() ?? false
        }
        coordinator.panelMayHide = { [weak self] in
            self?.orderOutPanel()
        }
        coordinator.layoutChanged = { [weak self] in
            self?.updateHoverRect()
        }
        coordinator.expandedChanged = { [weak self] expanded in
            self?.setOutsideClickMonitor(expanded)
        }
        coordinator.dashboardChanged = { [weak self] tab, keyFocus in
            self?.dashboardChanged(tab, keyFocus: keyFocus)
        }
        // Notifications: the presenter asks the coordinator (engine policy)
        // whether it may present, publishes its state there, and gets input
        // from there. The panel follows the engine, not the presenter.
        coordinator.notifications = presentation
        coordinator.notificationsAllowed = { [weak self] in self?.isSuspended != true }
        presentation.canPresent = { [weak coordinator] in coordinator?.canPresentNotification ?? false }
        presentation.onStateChange = { [weak coordinator] model in coordinator?.notificationStateChanged(model) }
        presentation.onCountdownChange = { [weak model = viewModel] range in model?.dismissCountdown = range }
        dashboard?.close = { [weak coordinator] in coordinator?.closeDashboard() }
        dashboard?.requestKeyFocus = { [weak self] in
            // Key without activating the app (non-activating panel); reset
            // when the dashboard closes.
            guard let panel = self?.panel, self?.coordinator.dashboard != nil else { return }
            panel.allowsKey = true
            panel.makeKey()
        }
        dragWatcher.zone = { [weak self] in self?.dropZone() }
        // One idle state machine: the proximity monitor decides enter /
        // leave (with hysteresis). The sentinel on the physical notch only
        // reports the pointer landing there, clicks and swipes.
        proximity.onChange = { [weak self] inside in
            self?.coordinator.proximityChanged(inside)
            self?.updateActivationRect()
        }
        proximity.islandRect = { [weak self] in self?.islandScreenRect() }
        sentinel.onHover = { [weak self] inside in
            guard inside else { return }
            self?.proximity.pointerMoved(NSEvent.mouseLocation)
        }
        sentinel.onClick = { [weak coordinator] in coordinator?.openDashboard(.home) }
        sentinel.onSwipeDown = { [weak coordinator] in coordinator?.openDashboard(.home) }
        dragWatcher.onNearNotch = { [weak self] near in
            guard let self, self.dashboard != nil else { return }
            if near { self.coordinator.dragEntered() } else { self.coordinator.dragExited() }
        }

        presentation.willPresent = { [weak self] notification in
            self?.prepareToPresent(notification) ?? false
        }
        presentation.hasMoreToShow = { [weak self] notification in
            guard let self, let geometry = self.geometry else { return false }
            return IslandLayoutCalculator.expansionRevealsMore(
                NotificationDisplayModel(notification: notification), geometry: geometry,
                widthPreference: self.viewModel.widthPreference
            )
        }

        observeEnvironment()
        observeLayout()
        refreshGeometry()
    }

    /// Re-reads screens and repositions (or hides) the panel.
    func refreshGeometry() {
        geometry = NotchGeometryResolver.resolve(noNotchBehavior: settings.noNotchBehavior, choice: settings.displayChoice, disabledDisplays: settings.disabledDisplays)
        guard coordinator.engine.displayed != nil || coordinator.shown != nil else {
            updateSentinel()
            reportGeometry()
            return
        }
        if geometry == nil {
            Log.geometry.notice("No usable display while presenting; hiding island")
            presentation.reset()
            coordinator.reset()
            orderOutPanel()
        } else {
            positionPanel()
        }
        updateSentinel()
        reportGeometry()
    }

    // MARK: - Presentation hooks

    private func prepareToPresent(_ notification: CapturedNotification) -> Bool {
        viewModel.widthPreference = settings.islandWidth
        viewModel.profile = .forIntensity(settings.animationIntensity)
        presentation.timing = .forIntensity(settings.animationIntensity)
        geometry = NotchGeometryResolver.resolve(noNotchBehavior: settings.noNotchBehavior, choice: settings.displayChoice, disabledDisplays: settings.disabledDisplays)
        guard geometry != nil else { return false }
        return coordinator.notificationWillPresent()
    }

    /// Screen lock: hide everything now; bring back what is still live
    /// after unlock.
    func setSuspended(_ suspended: Bool) {
        guard suspended != isSuspended else { return }
        isSuspended = suspended
        if suspended {
            coordinator.closeDashboard()
            orderOutPanel()
            sentinel.hide()
        } else {
            updateSentinel()
            if coordinator.shown != nil { _ = showPanelForActivity() }
            coordinator.resumeNotifications()
        }
    }

    /// An activity (HUD, media) wants the island.
    private func showPanelForActivity() -> Bool {
        guard !isSuspended else { return false }
        if panel?.isVisible == true, geometry != nil { return true }
        geometry = NotchGeometryResolver.resolve(noNotchBehavior: settings.noNotchBehavior, choice: settings.displayChoice, disabledDisplays: settings.disabledDisplays)
        guard geometry != nil else { return false }
        orderFrontPanel()
        return true
    }

    /// The sensor lives exactly while nothing of ours covers the notch; the
    /// proximity monitor runs whenever idle hover is on (it also decides
    /// when the pointer has left an idle island that's showing).
    func updateSentinel() {
        updateProximity()
        guard settings.idleNotchHoverEnabled, !isSuspended, panel?.isVisible != true,
              let geometry = geometry ?? NotchGeometryResolver.resolve(noNotchBehavior: settings.noNotchBehavior,
                                                                       choice: settings.displayChoice,
                                                                       disabledDisplays: settings.disabledDisplays)
        else {
            sentinel.hide()
            return
        }
        sentinel.show(for: geometry)
    }

    private func updateProximity() {
        guard settings.idleNotchHoverEnabled, !isSuspended,
              let geometry = geometry ?? NotchGeometryResolver.resolve(noNotchBehavior: settings.noNotchBehavior,
                                                                       choice: settings.displayChoice,
                                                                       disabledDisplays: settings.disabledDisplays)
        else {
            proximity.stop()
            return
        }
        let zone = NotchProximityZone(geometry: geometry, sensitivity: settings.notchHoverSensitivity)
        if !proximity.isRunning || proximity.zone != zone { proximity.start(zone: zone) }
    }

    private func orderFrontPanel() {
        sentinel.hide()
        let panel = panel ?? makePanel()
        positionPanel()
        if !panel.isVisible {
            panel.orderFrontRegardless()
            installEscapeMonitor()
        }
        updateActivationRect()
        reportGeometry()
    }

    private func orderOutPanel() {
        panel?.orderOut(nil)
        defer { updateSentinel() }
        containerView?.hoverRect = .zero
        removeEscapeMonitor()
        reportGeometry()
    }

    // MARK: - Panel

    private func makePanel() -> NotchPanel {
        let panel = NotchPanel()
        let hosting = ClickThroughHostingView(rootView: NotificationIslandView(model: viewModel))
        // The panel frame is driven by us, never by SwiftUI's ideal size.
        hosting.sizingOptions = []
        let container = NotchContainerView(hosting: hosting)
        container.onHoverChanged = { [weak self] inside in
            guard let self else { return }
            // Tracking areas are rebuilt as the island resizes; an "exit"
            // while the pointer is still over the island is spurious.
            if !inside, self.pointerIsOverIsland() { return }
            self.coordinator.hoverChanged(inside)
        }
        container.onPointerMoved = { [weak self] point in
            self?.viewModel.pointer.location = point
        }
        container.onSwipe = { [weak self] swipe in
            self?.handleSwipe(swipe)
        }
        container.onActivationClick = { [weak self] in self?.coordinator.tapped() }
        panel.contentView = container
        self.panel = panel
        self.containerView = container
        return panel
    }

    private func positionPanel() {
        guard let geometry, let panel else { return }
        panelSize = IslandLayoutCalculator.panelSize(for: geometry)
        let frame = CGRect(
            x: geometry.pixelAligned(geometry.centerX - panelSize.width / 2),
            y: geometry.topY - panelSize.height,
            width: panelSize.width,
            height: panelSize.height
        )
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        updateHoverRect()
        updateActivationRect()
    }

    /// Gestures, by what owns the island:
    /// - notification: up = dismiss, down = expand
    /// - media: up = collapse the panel, or hide the track until the next
    ///   one; down = expand; left / right = next / previous
    private func handleSwipe(_ swipe: NotchContainerView.Swipe) {
        guard settings.swipeGesturesEnabled else { return }
        if settings.hapticFeedbackEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        if coordinator.notificationActive {
            switch swipe {
            case .up: coordinator.dismissNotification()
            case .down: coordinator.expandNotification()
            case .left, .right: break
            }
            return
        }
        guard coordinator.isMedia, coordinator.isOpen else { return }
        switch swipe {
        case .up:
            if coordinator.interaction == .expanded || coordinator.interaction == .hovered {
                coordinator.collapse()
            } else {
                nowPlaying?.dismissCurrentTrack()
            }
        case .down: coordinator.expand()
        case .left, .right:
            let forward = swipe == .left
            switch settings.mediaSwipeAction {
            case .tracks: forward ? nowPlaying?.next() : nowPlaying?.previous()
            case .seek: forward ? nowPlaying?.skipForward() : nowPlaying?.skipBackward()
            case .off: break
            }
        }
    }

    /// Keyboard focus only for the keyboard-opened clipboard; notifications
    /// that arrived while a dashboard was open are shown when it closes.
    private func dashboardChanged(_ tab: DashboardTab?, keyFocus: Bool) {
        guard let panel else { return }
        if tab != nil, keyFocus {
            panel.allowsKey = true
            panel.makeKey()
            Log.app.info("[Dashboard] keyboard open key=\(panel.isKeyWindow)")
        } else if panel.allowsKey {
            panel.allowsKey = false
            panel.resignKey()
        }

    }

    /// Screen area where a file drag counts as "at the notch": the zone
    /// around the notch plus the island itself while it is open.
    private func dropZone() -> CGRect? {
        guard let geometry = geometry ?? NotchGeometryResolver.resolve(noNotchBehavior: settings.noNotchBehavior, choice: settings.displayChoice, disabledDisplays: settings.disabledDisplays) else { return nil }
        var zone = FileDragWatcher.zone(for: geometry)
        if let panel, panel.isVisible, let layout = viewModel.activityLayout {
            let rect = layout.rect(inPanelOfSize: panelSize)
            zone = zone.union(CGRect(x: panel.frame.minX + rect.minX, y: panel.frame.minY + rect.minY,
                                     width: rect.width, height: rect.height).insetBy(dx: -24, dy: -24))
        }
        return zone
    }

    /// While a panel is expanded, a click anywhere else collapses it.
    /// (Global monitors never see clicks on our own panel.)
    private func setOutsideClickMonitor(_ enabled: Bool) {
        if enabled, outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.coordinator.collapse() }
            }
        } else if !enabled, let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    /// While the island reacts to the pointer in the approach zone, a click
    /// there counts as a click on the island (never needing the notch band).
    /// Empty whenever the pointer isn't in the zone, or a notification owns
    /// the island: then clicks below the notch reach the app underneath.
    func updateActivationRect() {
        guard let container = containerView else { return }
        guard proximity.isInside, let panel, panel.isVisible, let zone = proximity.zone,
              !coordinator.notificationActive else {
            container.activationRect = .zero
            return
        }
        container.activationRect = zone.exit.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
            .intersection(container.bounds)
    }

    /// The island rect in screen coordinates.
    private func islandScreenRect() -> CGRect? {
        guard let panel, panel.isVisible, let rect = containerView?.hoverRect, !rect.isEmpty else { return nil }
        return rect.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
    }

    private func pointerIsOverIsland() -> Bool {
        islandScreenRect()?.contains(NSEvent.mouseLocation) ?? false
    }

    private func updateHoverRect() {
        defer { updateActivationRect() }
        defer {
            // Hand-off: the island appeared (or grew) under a pointer that
            // was already there — no enter event will come, so report it.
            if !coordinator.notificationActive, coordinator.shown != nil, pointerIsOverIsland() {
                coordinator.hoverChanged(true)
            }
        }
        let inset = geometry?.islandTopInset ?? 0
        if let layout = viewModel.layout {
            containerView?.hoverRect = layout.expandedIslandRect(inPanelOfSize: panelSize).offsetBy(dx: 0, dy: -inset)
        } else if let layout = viewModel.activityLayout {
            containerView?.hoverRect = layout.rect(inPanelOfSize: panelSize).offsetBy(dx: 0, dy: -inset)
        } else {
            containerView?.hoverRect = .zero
        }
    }

    /// Keeps the hover rect in sync with the island size (it changes when a
    /// different notification is shown or a message is merged in).
    private func observeLayout() {
        withObservationTracking {
            _ = viewModel.layout
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateHoverRect()
                self?.observeLayout()
            }
        }
    }

    // MARK: - Escape

    /// Escape dismisses only if our app happens to be active (e.g. the
    /// Settings window is frontmost). We never take focus just for this.
    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event) ? nil : event
        }
    }

    /// Keys that reach our app (only while one of our windows is key):
    /// Escape closes the dashboard / dismisses the notification; in the
    /// clipboard ↑ / ↓ move the highlight and Return pastes it. Everything
    /// else (typing in the search field) passes through.
    private func handleKey(_ event: NSEvent) -> Bool {
        if coordinator.dashboard != nil {
            switch event.keyCode {
            case 53:
                coordinator.closeDashboard()
                return true
            case 49 where coordinator.dashboard == .shelf:
                dashboard?.quickLookSelection()
                return true
            case 16 where coordinator.dashboard == .clipboard && event.modifierFlags.contains(.command):
                // ⌘Y: Quick Look the highlighted entry (Space types into search).
                if let item = dashboard?.clipboard.highlightedItem ?? dashboard?.clipboard.visibleItems.first {
                    dashboard?.quickLook(item.previewURLs())
                }
                return true
            case 125 where coordinator.dashboard == .clipboard, 126 where coordinator.dashboard == .clipboard:
                dashboard?.clipboard.moveHighlight(event.keyCode == 125 ? 1 : -1)
                return true
            case 36 where coordinator.dashboard == .clipboard, 76 where coordinator.dashboard == .clipboard:
                if let item = dashboard?.clipboard.highlightedItem ?? dashboard?.clipboard.visibleItems.first {
                    dashboard?.paste(item)
                }
                return true
            case 51 where coordinator.dashboard == .clipboard:
                if dashboard?.clipboard.query.isEmpty == false { dashboard?.clipboard.query.removeLast() }
                return true
            default:
                // Typing goes straight into the search (the app stays
                // inactive, so the text system isn't involved).
                guard coordinator.dashboard == .clipboard, let clipboard = dashboard?.clipboard,
                      event.modifierFlags.isDisjoint(with: [.command, .control]),
                      let characters = event.characters, !characters.isEmpty,
                      characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return false }
                clipboard.query += characters
                return true
            }
        }
        guard event.keyCode == 53, coordinator.notificationActive else { return false }
        coordinator.dismissNotification()
        return true
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
        escapeMonitor = nil
    }

    // MARK: - Environment

    private func observeEnvironment() {
        let center = NotificationCenter.default
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        notificationTokens.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshGeometry() }
        })
        notificationTokens.append(workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshGeometry() }
        })
        notificationTokens.append(workspaceCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshGeometry() }
        })
    }

    private func reportGeometry() {
        onGeometryChanged?(geometry, panel?.isVisible == true ? panel?.frame : nil)
    }

    private func logGeometry() {
        guard let geometry else {
            Log.geometry.notice("No notch geometry available")
            return
        }
        Log.geometry.info(
            "Geometry \(geometry.kind.rawValue, privacy: .public): notch=\(NSStringFromRect(geometry.notchRect), privacy: .public) screen=\(NSStringFromRect(geometry.screenFrame), privacy: .public) scale=\(geometry.backingScaleFactor)"
        )
    }
}
