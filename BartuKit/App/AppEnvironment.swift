import AppKit
import Observation

/// The composition root: constructs the services, connects them, starts
/// and stops them. Behavior lives in the coordinators it owns:
///
/// - `IslandCoordinator` (+ `ActivityEngine`): what the island shows.
/// - `ActivityModuleCoordinator`: system events and modules → activities.
/// - `ProductivityCoordinator`: screenshots, OCR, translation, dictation.
/// - `AppLifecycleCoordinator`: sleep, lock, activity server, shortcuts.
/// - `PermissionCoordinator`: Accessibility → notification capture.
/// - `DebugEnvironment` (DEBUG only): debug commands and diagnostics.
@MainActor
final class AppEnvironment {
    // MARK: Core
    let settings: AppSettings
    let permissions: AccessibilityPermissionManager
    let launchAtLogin: LaunchAtLoginManager
    let activities: ActivityEngine
    let coordinator: IslandCoordinator
    let windowController: NotchWindowController

    // MARK: Notifications
    let snapshotter: AXSnapshotter
    let resolver: ApplicationIconResolver
    let remoteIdentity: RemoteNotificationIdentityProvider
    let officialIcons: OfficialAppIconService
    let iconCoverage = IconCoverageRecorder()
    let presentation: NotchPresentationController
    let router: NotificationRouter
    let mockSource: MockNotificationSource
    let accessibilitySource: AccessibilityNotificationSource
    let activator: NotificationActivating
    let linkPreviews = LinkPreviewProvider()
    let systemAccessibility = SystemAccessibility()

    // MARK: Modules
    let levels = SystemLevelMonitor()
    let volumeKeys = VolumeKeyInterceptor()
    let nowPlaying: NowPlayingModule
    let artwork = NowPlayingArtworkProvider()
    let lyrics = LyricsModule()
    let visualizer = AudioVisualizer()
    let power = PowerMonitor()
    let devices: AudioDeviceMonitor
    let privacy: PrivacyMonitor
    let focus: FocusMonitor
    let shelf = ShelfStore()
    let clipboard = ClipboardStore()
    let dashboard: DashboardServices
    let timers: TimerStore
    let calendarModule: CalendarModule
    let weather: WeatherModule
    let stats: StatsModule
    let colors = ColorPickerModule()
    let mirror = MirrorController(camera: AVCameraController())
    let extensions: ExtensionHub
    let activityServer = ActivitySocketServer(path: ActivitySocketServer.defaultPath,
                                              legacyAliases: ActivitySocketServer.legacyAliasPaths)

    // MARK: Coordinators
    let modules: ActivityModuleCoordinator
    let productivity: ProductivityCoordinator
    let lifecycle: AppLifecycleCoordinator
    let permissionFlow: PermissionCoordinator
    #if DEBUG
    private(set) var debugEnvironment: DebugEnvironment!
    var debug: DebugController { debugEnvironment.controller }
    /// Opens Settings on a pane; returns its window number (visual checks).
    var debugShowSettings: ((SettingsPane?) -> Int?)?
    #endif

    var dictation: DictationService { productivity.dictation }

    /// Dependencies on macOS internals, for Settings › Advanced.
    var osAdapters: [any OSInternalAdapter] {
        [NotificationCenterAdapter(source: accessibilitySource),
         RemoteNotificationStoreAdapter(provider: remoteIdentity),
         MediaRemoteProvider(module: nowPlaying, enabled: settings.showNowPlaying && settings.systemWideNowPlaying)]
    }

    // MARK: - Construct

    init() {
        let settings = AppSettings()
        self.settings = settings
        permissions = AccessibilityPermissionManager()
        launchAtLogin = LaunchAtLoginManager()
        resolver = ApplicationIconResolver()
        remoteIdentity = RemoteNotificationIdentityProvider()
        officialIcons = OfficialAppIconService(remote: remoteIdentity)
        snapshotter = AXSnapshotter()
        activator = OpenSourceApplicationActivator()

        let scheduler = MainActorScheduler()
        let animator = { SwiftUIIslandAnimator(profile: { .forIntensity(settings.animationIntensity) }) }
        presentation = NotchPresentationController(scheduler: MainActorScheduler(), animator: animator(),
                                                   timing: .forIntensity(settings.animationIntensity))
        activities = ActivityEngine(scheduler: scheduler)
        coordinator = IslandCoordinator(engine: activities, scheduler: scheduler, animator: animator())
        nowPlaying = NowPlayingModule(engine: activities)
        devices = AudioDeviceMonitor(scheduler: scheduler)
        privacy = PrivacyMonitor(scheduler: scheduler)
        focus = FocusMonitor(scheduler: scheduler)
        dashboard = DashboardServices(shelf: shelf, clipboard: clipboard)
        timers = TimerStore(scheduler: scheduler)
        calendarModule = CalendarModule(provider: EventKitCalendarProvider(), scheduler: scheduler)
        weather = WeatherModule(scheduler: scheduler, provider: WeatherKitProvider(), placeSearch: MapKitPlaceSearch())
        stats = StatsModule(scheduler: scheduler)
        extensions = ExtensionHub(engine: activities, registry: IntegrationRegistry(store: MigratingCredentialStore.keychain()))

        windowController = NotchWindowController(presentation: presentation, settings: settings,
                                                 coordinator: coordinator, artwork: artwork, nowPlaying: nowPlaying,
                                                 dashboard: dashboard)
        router = NotificationRouter(settings: settings, presentation: presentation)
        mockSource = MockNotificationSource(resolver: resolver)
        accessibilitySource = AccessibilityNotificationSource(resolver: resolver, snapshotter: snapshotter)

        modules = ActivityModuleCoordinator(
            settings: settings, activities: activities, coordinator: coordinator, dashboard: dashboard,
            windowController: windowController,
            modules: .init(levels: levels, volumeKeys: volumeKeys, power: power, devices: devices, privacy: privacy,
                           focus: focus, timers: timers, calendar: calendarModule, weather: weather, stats: stats,
                           shelf: shelf, clipboard: clipboard, nowPlaying: nowPlaying, lyrics: lyrics,
                           visualizer: visualizer, colors: colors, mirror: mirror))
        let statusSink = modules
        productivity = ProductivityCoordinator(settings: settings, activities: activities, coordinator: coordinator,
                                               shelf: shelf, dashboard: dashboard, showStatus: { statusSink.showStatus($0) })
        lifecycle = AppLifecycleCoordinator(settings: settings, coordinator: coordinator, windowController: windowController,
                                            mirror: mirror, stats: stats, activityServer: activityServer)
        permissionFlow = PermissionCoordinator(settings: settings, permissions: permissions, source: accessibilitySource,
                                               remoteIdentity: remoteIdentity, officialIcons: officialIcons, resolver: resolver)
        connect()
        #if DEBUG
        debugEnvironment = DebugEnvironment(env: self)
        #endif
    }

    // MARK: - Connect

    /// Settings-backed closures and cross-service links. No behavior.
    private func connect() {
        let settings = settings
        officialIcons.isEnabled = { settings.downloadOfficialAppIcons }
        remoteIdentity.isEnabled = { settings.enhancedIPhoneIdentification }
        resolver.officialIcons = officialIcons
        presentation.displayDuration = { settings.displayDuration }
        presentation.expandsOnHover = { settings.expandNotificationOnHover }
        let activator = activator
        presentation.activationHandler = { activator.activate($0) }
        router.officialIcons = officialIcons
        router.coverage = iconCoverage
        accessibilitySource.shouldSuppressNativeBanner = { settings.hideNativeBanner }
        let bannerCapture = BannerIconCapture()
        bannerCapture.isEnabled = { settings.captureBannerIcons }
        accessibilitySource.bannerIconCapture = bannerCapture
        accessibilitySource.onBannerIcon = { [weak router] notification, icon in
            router?.bannerIconCaptured(notification, icon: icon)
        }
        accessibilitySource.candidateBundleIdentifiers = {
            NotificationProcesses.candidates(confirmedOwner: settings.confirmedBannerOwnerBundleIdentifier)
        }

        shelf.retention = { settings.shelfRetention }
        clipboard.persists = { settings.clipboardPersistent }
        clipboard.policy = { settings.clipboardPolicy }
        clipboard.privateMode = settings.clipboardPrivateMode
        clipboard.onPrivateModeChange = { settings.clipboardPrivateMode = $0 }
        weather.place = { settings.weatherPlace }
        dashboard.stats = stats
        dashboard.timers = timers
        dashboard.calendar = calendarModule
        dashboard.weather = weather
        dashboard.calendarEnabled = { settings.calendarEnabled }
        dashboard.weatherEnabled = { settings.weatherEnabled }
        dashboard.lyrics = lyrics
        dashboard.visualizer = visualizer
        dashboard.extensions = extensions
        dashboard.nowPlaying = nowPlaying
        dashboard.power = { [power] in power.state }

        nowPlaying.isEnabled = { settings.showNowPlaying }
        nowPlaying.showsTrackPeek = { settings.showTrackChangePeek }
        nowPlaying.artwork = artwork
        nowPlaying.systemSource = MediaRemoteAdapterSource.bundled()
        nowPlaying.prefersSystemSource = { settings.systemWideNowPlaying }
        nowPlaying.onTrackChange = { [lyrics] track in lyrics.trackChanged(track) }
        lyrics.isEnabled = { [weak lyrics] in lyrics?.provider != nil && settings.syncedLyricsEnabled && settings.showNowPlaying }
        linkPreviews.isEnabled = { settings.richLinkPreviews }
        mirror.preferredCamera = { settings.mirrorCameraID }
        mirror.savePreferredCamera = { settings.mirrorCameraID = $0 }
        mirror.restore(mirrored: settings.mirrorShowsMirrored)
        mirror.saveMirrored = { settings.mirrorShowsMirrored = $0 }

        coordinator.engagementChanged = { [nowPlaying] engaged in nowPlaying.setEngaged(engaged) }
        coordinator.hoverExpandsMedia = { settings.hoverExpandsMedia }
        coordinator.longDwellOpensHome = { settings.longDwellOpensHome }
        coordinator.glanceProvider = { [unowned modules] in modules.homeGlance() }
        windowController.viewModel.density = { settings.density }
        windowController.viewModel.linkPreviews = linkPreviews

        extensions.reply = { [activityServer] connection, object in activityServer.send(object, to: connection) }
        activityServer.onLine = { [weak extensions] connection, sender, line in
            extensions?.handle(connection: connection, sender: sender, line: line)
        }
        activityServer.onDisconnect = { [weak extensions] connection in extensions?.disconnected(connection) }
        modules.ownsMicrophoneUse = { [unowned productivity] date in productivity.dictation.ownsMicrophoneUse(at: date) }
    }

    // MARK: - Start / stop

    func start() {
        BartuShortcuts.environment = self
        systemAccessibility.onChange = { [weak windowController] snapshot in
            windowController?.viewModel.accessibility = snapshot
            Log.app.info("[Accessibility] reduceMotion=\(snapshot.reduceMotion) reduceTransparency=\(snapshot.reduceTransparency) increaseContrast=\(snapshot.increaseContrast) differentiate=\(snapshot.differentiateWithoutColor)")
        }
        systemAccessibility.start()
        router.attach(mockSource, recordsApplications: false)
        router.attach(accessibilitySource)
        modules.connect()
        productivity.connect()
        lifecycle.connect()
        applySettings()
        permissionFlow.connect()
        observeSettings()
    }

    func stop() {
        permissionFlow.stop()
        lifecycle.stop()
        volumeKeys.stop()
        nowPlaying.systemSource?.stop()
    }

    /// Settings → every coordinator and the island's presentation options.
    private func applySettings() {
        modules.settingsChanged()
        productivity.updateHotKeys()
        lifecycle.settingsChanged()
        dashboard.homeModules = settings.visibleHomeModules
        let model = windowController.viewModel
        model.interactionFeel = settings.interactionFeel
        model.appearance = settings.islandAppearance
        model.theme = settings.islandTheme
        model.mediaOptions = MediaDisplayOptions(skipButtons: settings.mediaSkipButtons, appearance: settings.artworkAppearance,
                                                 visualizer: settings.visualizerStyle)
        windowController.updateSentinel()
    }

    /// Reacts to settings that affect what is running or on screen.
    private func observeSettings() {
        withObservationTracking {
            settings.observedForRuntime()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.settings.showNotifications { self.presentation.reset() }
                self.applySettings()
                self.windowController.viewModel.widthPreference = self.settings.islandWidth
                self.windowController.refreshGeometry()
                self.observeSettings()
            }
        }
    }
}

extension AppSettings {
    /// Reads every setting that changes what runs or shows (for observation).
    func observedForRuntime() {
        _ = (showNotifications, noNotchBehavior, displayChoice, disabledDisplays, islandWidth)
        _ = (showVolumeHUD, showBrightnessHUD, replaceSystemVolumeHUD)
        _ = (showNowPlaying, systemWideNowPlaying, mediaSkipButtons, artworkAppearance, syncedLyricsEnabled, visualizerStyle)
        _ = (islandAppearance, islandTheme, interactionFeel, density, homeModuleOrder, hiddenHomeModules, idleNotchHoverEnabled, notchHoverSensitivity)
        _ = (showPowerActivities, showDeviceActivities, showPrivacyActivities, showFocusActivities, showFileTransfers)
        _ = (shelfEnabled, shelfRetention, clipboardEnabled, clipboardPersistent, clipboardHotKeyEnabled)
        _ = (clipboardPrivateMode, clipboardExpiry, clipboardMaxItems, clipboardCapturesImages, clipboardCapturesFiles,
             clipboardIgnoredApps, clipboardEncrypted)
        _ = (calendarEnabled, weatherEnabled, weatherPlace, showWeatherBesideNotch, timersEnabled, showStatsBesideNotch)
        _ = (productivityShortcutsEnabled, activityAPIEnabled, mirrorEnabled, colorPickerEnabled)
    }
}
