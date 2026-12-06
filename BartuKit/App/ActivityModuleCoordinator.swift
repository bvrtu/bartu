import AppKit
import ApplicationServices

/// Turns system events and module state into island activities, and keeps
/// every module running only while a setting needs it (a disabled module
/// is stopped: zero cost).
///
/// Sources: volume / brightness, power, Bluetooth audio, camera /
/// microphone, Focus, timers, calendar heads-ups, weather, stats, the shelf
/// tray, Now Playing (with lyrics and the visualizer).
@MainActor
final class ActivityModuleCoordinator {
    typealias StatusItem = (id: String, priority: ActivityPriority, duration: TimeInterval, content: StatusContent)

    struct Modules {
        let levels: SystemLevelMonitor
        let volumeKeys: VolumeKeyInterceptor
        let power: PowerMonitor
        let devices: AudioDeviceMonitor
        let privacy: PrivacyMonitor
        let focus: FocusMonitor
        let timers: TimerStore
        let calendar: CalendarModule
        let weather: WeatherModule
        let stats: StatsModule
        let shelf: ShelfStore
        let clipboard: ClipboardStore
        let nowPlaying: NowPlayingModule
        let lyrics: LyricsModule
        let visualizer: AudioVisualizer
        let colors: ColorPickerModule
        let mirror: MirrorController
    }

    private let settings: AppSettings
    private let activities: ActivityEngine
    private let coordinator: IslandCoordinator
    private let dashboard: DashboardServices
    private let windowController: NotchWindowController
    let modules: Modules
    /// Downloads / copies into Downloads and Desktop.
    let transfers = FileTransferMonitor()
    /// Our own mic / camera users (their notices are suppressed).
    var ownsMicrophoneUse: (Date) -> Bool = { _ in false }

    init(settings: AppSettings, activities: ActivityEngine, coordinator: IslandCoordinator, dashboard: DashboardServices,
         windowController: NotchWindowController, modules: Modules) {
        self.settings = settings
        self.activities = activities
        self.coordinator = coordinator
        self.dashboard = dashboard
        self.windowController = windowController
        self.modules = modules
    }

    /// Connects every source to the engine (once, at start).
    func connect() {
        let m = modules
        m.shelf.restore()
        updateShelfIndicator()
        observeShelf()
        m.timers.onCompletion = { [weak self] timer in self?.timerFinished(timer) }
        m.timers.restore()
        observeTimers()
        m.calendar.onNudge = { [weak self] event, startsIn in
            guard let self, self.settings.calendarEnabled, self.settings.showNotifications else { return }
            self.activities.submit(id: "calendar", priority: .deviceConnection, presentation: .compact,
                                   content: .status(CalendarModule.nudgeContent(for: event, startsIn: startsIn)), duration: 6)
        }
        m.weather.onUpdate = { [weak self] _ in self?.updateWeatherIndicator() }
        m.stats.onSample = { [weak self] sample in
            guard let self, self.settings.showStatsBesideNotch else { return }
            self.activities.submit(id: "stats", priority: .ambient, presentation: .compact, content: .stats(sample))
        }
        m.levels.onChange = { [weak self] hud in self?.levelChanged(hud) }
        m.power.onEvent = { [weak self] event in
            guard self?.settings.showPowerActivities == true else { return }
            self?.showStatus(PowerEventDetector.activity(for: event))
        }
        transfers.onEvent = { [weak self] event in
            guard let self else { return }
            if event != .none { Log.app.debug("[Transfer] \(String(describing: event).prefix(while: { $0 != "(" }), privacy: .public)") }
            switch event {
            case .progress(let content):
                guard self.settings.showNotifications else { return }
                self.activities.submit(id: "file.transfer", priority: .activeTimer, presentation: .compact, content: .status(content))
            case .finished(let content):
                guard self.settings.showNotifications else { return }
                self.activities.submit(id: "file.transfer", priority: .trackChange, presentation: .peek,
                                       content: .status(content), duration: 5)
            case .clear:
                self.activities.end("file.transfer")
            case .none:
                break
            }
        }
        m.devices.onEvent = { [weak self] event in
            guard self?.settings.showDeviceActivities == true else { return }
            self?.showStatus(DeviceRules.activity(for: event))
        }
        m.privacy.filter.onEvent = { [weak self] event in
            guard let self, self.settings.showPrivacyActivities else { return }
            // Our own dictation / mirror explain their mic / camera use themselves.
            if case .started(.microphone) = event, self.ownsMicrophoneUse(Date()) { return }
            if case .stopped(.microphone) = event, self.ownsMicrophoneUse(Date()) { return }
            if case .started(.camera) = event, m.mirror.ownsCameraUse(at: Date()) { return }
            if case .stopped(.camera) = event, m.mirror.ownsCameraUse(at: Date()) { return }
            self.showStatus(PrivacyRules.activity(for: event))
        }
        m.focus.onChange = { [weak self] old, new in
            guard self?.settings.showFocusActivities == true, let item = FocusParser.activity(for: old, new: new) else { return }
            self?.showStatus(item)
        }
        observeVisualizer()
    }

    /// Power / device / privacy / Focus / capture notices share one path
    /// (and the global "show on the island" switch).
    func showStatus(_ item: StatusItem) {
        guard settings.showNotifications else { return }
        activities.submit(id: item.id, priority: item.priority, presentation: .compact,
                          content: .status(item.content), duration: item.duration)
    }

    // MARK: - Settings → modules

    /// Starts exactly the modules the settings need; stops the rest.
    func settingsChanged() {
        let m = modules
        func toggle(_ enabled: Bool, start: () -> Void, stop: () -> Void, ids: [String]) {
            if enabled { start() } else { stop(); ids.forEach(activities.end) }
        }
        toggle(settings.showPowerActivities, start: m.power.start, stop: m.power.stop, ids: ["power"])
        toggle(settings.showDeviceActivities, start: m.devices.start, stop: m.devices.stop, ids: ["device"])
        toggle(settings.showPrivacyActivities, start: m.privacy.start, stop: m.privacy.stop, ids: ["privacy.camera", "privacy.microphone"])
        toggle(settings.showFocusActivities, start: m.focus.start, stop: m.focus.stop, ids: ["focus"])
        toggle(settings.showFileTransfers, start: transfers.start, stop: transfers.stop, ids: ["file.transfer"])
        if settings.shelfEnabled {
            windowController.dragWatcher.start()
        } else {
            windowController.dragWatcher.stop()
            m.shelf.clear()
        }
        if settings.clipboardEnabled { m.clipboard.start() } else { m.clipboard.stop() }
        if settings.calendarEnabled { m.calendar.start() } else { m.calendar.stop(); activities.end("calendar") }
        if !settings.weatherEnabled { m.weather.clear() }
        m.weather.setPeriodicRefresh(settings.weatherEnabled && settings.showWeatherBesideNotch && settings.weatherPlace != nil)
        updateWeatherIndicator()
        updateTimerActivity()
        m.stats.setConsumer(.compact, active: settings.showStatsBesideNotch)
        if !settings.showStatsBesideNotch { activities.end("stats") }
        dashboard.colors = settings.colorPickerEnabled ? m.colors : nil
        dashboard.mirror = settings.mirrorEnabled ? m.mirror : nil
        if !settings.mirrorEnabled { m.mirror.stop() }
        if m.clipboard.privateMode != settings.clipboardPrivateMode { m.clipboard.privateMode = settings.clipboardPrivateMode }
        m.clipboard.policyChanged()
        m.clipboard.persistenceChanged()
        m.shelf.retentionChanged()
        if settings.showVolumeHUD || settings.showBrightnessHUD {
            m.levels.start()
            if settings.showVolumeHUD, settings.replaceSystemVolumeHUD, AXIsProcessTrusted() {
                m.volumeKeys.start()
            } else {
                m.volumeKeys.stop()
            }
        } else {
            m.levels.stop()
            m.volumeKeys.stop()
            activities.end("hud.level")
        }
        if settings.showNowPlaying {
            m.nowPlaying.start()
            m.nowPlaying.updateSystemSource()
            if settings.syncedLyricsEnabled { m.lyrics.trackChanged(m.nowPlaying.current) } else { m.lyrics.clear() }
        } else {
            m.nowPlaying.stop()
        }
        let powerSummary = m.power.state.map { StatusFormat.percent($0.charge) + ($0.isPluggedIn ? " AC" : " battery") } ?? "none"
        Log.app.info("[Status] power=\(powerSummary, privacy: .public) cameras=\(PrivacyMonitor.cameras().count) inputs=\(PrivacyMonitor.inputDevices().count) focusReadable=\(m.focus.isReadable) focusActive=\(m.focus.state != nil)")
    }

    // MARK: - HUD

    private func levelChanged(_ hud: HUDContent) {
        let enabled = hud.kind == .volume ? settings.showVolumeHUD : settings.showBrightnessHUD
        guard enabled, settings.showNotifications else { return }
        // Volume and brightness share one slot: the latest key wins.
        activities.submit(id: "hud.level", priority: .userHUD, presentation: .compact,
                          content: .hud(hud), duration: SystemLevelMonitor.hudDuration)
    }

    // MARK: - Shelf tray

    /// A small tray beside the notch while files wait on the shelf
    /// (ambient: anything else outranks it). Click opens the shelf.
    private func observeShelf() {
        withObservationTracking {
            _ = modules.shelf.items.count
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateShelfIndicator()
                self?.observeShelf()
            }
        }
    }

    private func updateShelfIndicator() {
        let count = modules.shelf.items.count
        guard count > 0, settings.shelfEnabled else {
            activities.end("shelf")
            return
        }
        activities.submit(id: "shelf", priority: .ambient, presentation: .compact, content: .status(StatusContent(
            kind: .shelf, symbol: "tray.full.fill", value: "\(count)",
            accessibilityLabel: "\(count) file\(count == 1 ? "" : "s") on the shelf")))
    }

    // MARK: - Timers

    private func observeTimers() {
        withObservationTracking {
            _ = modules.timers.timers
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateTimerActivity()
                self?.observeTimers()
            }
        }
        updateTimerActivity()
    }

    /// The soonest-ending timer beside the notch (above passive music).
    private func updateTimerActivity() {
        guard settings.timersEnabled, let primary = modules.timers.primary else {
            activities.end("timer")
            return
        }
        activities.submit(id: "timer", priority: .activeTimer, presentation: .compact, content: .timer(primary))
    }

    private func timerFinished(_ timer: IslandTimer) {
        guard settings.timersEnabled else { return }
        let title: String
        let subtitle: String
        switch timer.kind {
        case .pomodoro(_, _, _, _, let wasBreak):
            title = wasBreak ? "Break over" : "Focus session done"
            subtitle = wasBreak ? "Time to focus" : "Take a break"
        default:
            title = "Timer done"
            subtitle = timer.label ?? timer.title
        }
        NSSound(named: "Glass")?.play()
        activities.submit(id: "timerDone", priority: .timerCompletion, presentation: .compact, content: .status(StatusContent(
            kind: .timerDone, symbol: "bell.fill", tint: .orange, title: title, subtitle: subtitle,
            accessibilityLabel: "\(title). \(subtitle)")), duration: 8)
    }

    // MARK: - Weather

    /// Optional ambient temperature + condition beside the notch.
    private func updateWeatherIndicator() {
        guard settings.weatherEnabled, settings.showWeatherBesideNotch, let snapshot = modules.weather.snapshot else {
            activities.end("weather")
            return
        }
        activities.submit(id: "weather", priority: .ambient, presentation: .compact, content: .status(StatusContent(
            kind: .weather, symbol: snapshot.condition.symbol, value: snapshot.temperatureText,
            accessibilityLabel: "\(snapshot.temperatureText), \(snapshot.condition.text)")))
    }

    // MARK: - Idle glance

    /// Two facts for the idle affordance: next event or the time on the
    /// left; battery (or weather) on the right.
    func homeGlance() -> HomeGlance {
        var glance = HomeGlance(leadingSymbol: "clock", leadingText: Date().formatted(date: .omitted, time: .shortened),
                                trailingSymbol: nil, trailingText: "")
        if settings.calendarEnabled, let event = modules.calendar.nextEvent, event.start.timeIntervalSinceNow < 3 * 3600 {
            let minutes = max(0, Int(event.start.timeIntervalSinceNow / 60))
            glance.leadingSymbol = "calendar"
            glance.leadingText = minutes == 0 ? "Now" : minutes < 60 ? "\(minutes)m" : event.start.formatted(date: .omitted, time: .shortened)
        }
        if let power = modules.power.state {
            glance.trailingText = StatusFormat.percent(power.charge)
            glance.trailingSymbol = power.isCharging ? "bolt.fill" : "battery.75percent"
        } else if settings.weatherEnabled, let weather = modules.weather.snapshot {
            glance.trailingText = weather.temperatureText
            glance.trailingSymbol = weather.condition.symbol
        }
        return glance
    }

    // MARK: - Visualizer

    /// The visualizer taps audio only while it is on and playing music is
    /// what the island shows.
    private func observeVisualizer() {
        let wanted = withObservationTracking {
            settings.visualizerStyle != .off && settings.showNowPlaying
                && modules.nowPlaying.current?.isPlaying == true && coordinator.isMedia
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeVisualizer() }
        }
        if wanted { modules.visualizer.start() } else if modules.visualizer.isRunning { modules.visualizer.stop() }
    }
}
