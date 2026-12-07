import Foundation
import Observation

/// User preferences, persisted in `UserDefaults`.
///
/// Launch-at-login is intentionally *not* stored here: its source of truth is
/// `SMAppService` (see `LaunchAtLoginManager`).
@MainActor
@Observable
final class AppSettings {
    private enum Key {
        static let showNotifications = "showNotifications"
        static let displayDuration = "displayDuration"
        static let islandWidth = "islandWidth"
        static let animationIntensity = "animationIntensity"
        static let noNotchBehavior = "noNotchBehavior"
        static let disabledApplications = "disabledApplications"
        static let displayChoice = "islandDisplayChoice"
        static let disabledDisplays = "disabledDisplayUUIDs"
        static let swipeGestures = "swipeGesturesEnabled"
        static let hoverExpandsMedia = "hoverExpandsMedia"
        static let haptics = "hapticFeedbackEnabled"
        static let hideWhenLocked = "hideWhenScreenLocked"
        static let productivityShortcuts = "productivityShortcutsEnabled"
        static let dictationPastes = "dictationPastesText"
        static let activityAPI = "activityAPIEnabled"
        static let idleHover = "idleNotchHoverEnabled"
        static let longDwellHome = "longDwellOpensHome"
        static let hoverSensitivity = "notchHoverSensitivity"
        static let enhancedIPhoneIdentification = "enhancedIPhoneAppIdentification"
        static let interactionFeel = "interactionFeel"
        static let density = "islandDensity"
        static let homeModules = "homeModules"
        static let hiddenHomeModules = "hiddenHomeModules"
        static let observedApplications = "observedApplications"
        static let hideNativeBanner = "experimentalHideNativeBanner"
        static let hasRequestedAccessibility = "hasRequestedAccessibility"
        static let showGeometryOverlay = "debugShowGeometryOverlay"
        static let confirmedBannerOwner = "confirmedBannerOwnerBundleIdentifier"
        static let officialAppIcons = "downloadOfficialAppIcons"
        static let bannerIcons = "captureBannerIcons"
        static let expandOnHover = "expandNotificationOnHover"
        static let volumeHUD = "showVolumeHUD"
        static let brightnessHUD = "showBrightnessHUD"
        static let nowPlaying = "showNowPlaying"
        static let trackPeek = "showTrackChangePeek"
        static let systemWideMedia = "systemWideNowPlaying"
        static let mediaSkipButtons = "mediaSkipButtons"
        static let mediaSwipe = "mediaSwipeAction"
        static let artworkAppearance = "artworkAppearance"
        static let lyrics = "syncedLyricsEnabled"
        static let visualizer = "visualizerStyle"
        static let richLinks = "richLinkPreviews"
        static let replaceVolumeHUD = "experimentalReplaceVolumeHUD"
        static let mirrorCamera = "mirrorCameraID"
        static let appearance = "islandAppearance"
        static let theme = "islandTheme"
        static let mirrorFlipped = "mirrorShowsMirrored"
        static let power = "showPowerActivities"
        static let devices = "showDeviceActivities"
        static let privacy = "showPrivacyActivities"
        static let focus = "showFocusActivities"
        static let fileTransfers = "showFileTransfers"
        static let shelf = "shelfEnabled"
        static let shelfRetention = "shelfRetention"
        static let clipboard = "clipboardHistoryEnabled"
        static let clipboardPersistent = "clipboardHistoryPersistent"
        static let clipboardHotKey = "clipboardHotKeyEnabled"
        static let clipboardPrivate = "clipboardPrivateMode"
        static let clipboardExpiry = "clipboardExpiry"
        static let clipboardMaxItems = "clipboardMaxItems"
        static let clipboardImages = "clipboardCapturesImages"
        static let clipboardFiles = "clipboardCapturesFiles"
        static let clipboardIgnored = "clipboardIgnoredApps"
        static let clipboardEncrypted = "clipboardEncrypted"
        static let calendar = "calendarEnabled"
        static let weather = "weatherEnabled"
        static let weatherPlace = "weatherPlace"
        static let weatherCompact = "showWeatherBesideNotch"
        static let timers = "timersEnabled"
        static let statsCompact = "showStatsBesideNotch"
        static let mirror = "mirrorEnabled"
        static let colorPicker = "colorPickerEnabled"
    }

    /// Opt-in: CPU / memory beside the notch (samples every 3 s while on).
    var showStatsBesideNotch: Bool {
        didSet { defaults.set(showStatsBesideNotch, forKey: Key.statsCompact) }
    }

    /// Camera mirror in Tools (camera only while it is open).
    var mirrorEnabled: Bool {
        didSet { defaults.set(mirrorEnabled, forKey: Key.mirror) }
    }

    var colorPickerEnabled: Bool {
        didSet { defaults.set(colorPickerEnabled, forKey: Key.colorPicker) }
    }

    /// Today: events + reminders (EventKit access is requested only when
    /// the user connects it).
    var calendarEnabled: Bool {
        didSet { defaults.set(calendarEnabled, forKey: Key.calendar) }
    }

    /// Optional weather (Apple Weather / WeatherKit, network). Off by default.
    var weatherEnabled: Bool {
        didSet { defaults.set(weatherEnabled, forKey: Key.weather) }
    }

    var weatherPlace: WeatherPlace? {
        didSet {
            if let weatherPlace, let data = try? JSONEncoder().encode(weatherPlace) {
                defaults.set(data, forKey: Key.weatherPlace)
            } else {
                defaults.removeObject(forKey: Key.weatherPlace)
            }
        }
    }

    /// Temperature + condition beside the notch when nothing else is shown.
    var showWeatherBesideNotch: Bool {
        didSet { defaults.set(showWeatherBesideNotch, forKey: Key.weatherCompact) }
    }

    /// Running timers beside the notch; completion notices.
    var timersEnabled: Bool {
        didSet { defaults.set(timersEnabled, forKey: Key.timers) }
    }

    /// Drag files onto the notch to keep them on a temporary shelf.
    var shelfEnabled: Bool {
        didSet { defaults.set(shelfEnabled, forKey: Key.shelf) }
    }

    var shelfRetention: ShelfRetention {
        didSet { defaults.set(shelfRetention.rawValue, forKey: Key.shelfRetention) }
    }

    /// Clipboard history (memory only unless `clipboardPersistent`).
    var clipboardEnabled: Bool {
        didSet { defaults.set(clipboardEnabled, forKey: Key.clipboard) }
    }

    /// Opt-in: keep clipboard history across relaunches (on this Mac only).
    var clipboardPersistent: Bool {
        didSet { defaults.set(clipboardPersistent, forKey: Key.clipboardPersistent) }
    }

    /// ⌃⌘V opens the clipboard history.
    var clipboardHotKeyEnabled: Bool {
        didSet { defaults.set(clipboardHotKeyEnabled, forKey: Key.clipboardHotKey) }
    }

    /// Pauses recording (the pasteboard isn't read) until turned off.
    var clipboardPrivateMode: Bool {
        didSet { defaults.set(clipboardPrivateMode, forKey: Key.clipboardPrivate) }
    }

    var clipboardExpiry: ClipboardExpiry {
        didSet { defaults.set(clipboardExpiry.rawValue, forKey: Key.clipboardExpiry) }
    }

    var clipboardMaxItems: Int {
        didSet { defaults.set(clipboardMaxItems, forKey: Key.clipboardMaxItems) }
    }

    var clipboardCapturesImages: Bool {
        didSet { defaults.set(clipboardCapturesImages, forKey: Key.clipboardImages) }
    }

    var clipboardCapturesFiles: Bool {
        didSet { defaults.set(clipboardCapturesFiles, forKey: Key.clipboardFiles) }
    }

    /// Bundle identifiers whose copies are never recorded.
    var clipboardIgnoredApps: [String] {
        didSet { defaults.set(clipboardIgnoredApps, forKey: Key.clipboardIgnored) }
    }

    /// Persisted history is encrypted (AES-GCM, key in the Keychain).
    var clipboardEncrypted: Bool {
        didSet { defaults.set(clipboardEncrypted, forKey: Key.clipboardEncrypted) }
    }

    var clipboardPolicy: ClipboardPolicy {
        ClipboardPolicy(ignoredApps: Set(clipboardIgnoredApps), expiry: clipboardExpiry, maxItems: clipboardMaxItems,
                        captureImages: clipboardCapturesImages, captureFiles: clipboardCapturesFiles,
                        encrypted: clipboardEncrypted)
    }

    /// Charger, low battery, fully charged.
    var showPowerActivities: Bool {
        didSet { defaults.set(showPowerActivities, forKey: Key.power) }
    }

    /// Bluetooth audio devices connecting / disconnecting.
    var showDeviceActivities: Bool {
        didSet { defaults.set(showDeviceActivities, forKey: Key.devices) }
    }

    /// Downloads and copies into Downloads / Desktop.
    var showFileTransfers: Bool {
        didSet { defaults.set(showFileTransfers, forKey: Key.fileTransfers) }
    }

    /// Camera / microphone starting and stopping.
    var showPrivacyActivities: Bool {
        didSet { defaults.set(showPrivacyActivities, forKey: Key.privacy) }
    }

    /// EXPERIMENTAL: Focus on / off (reads an undocumented system file).
    var showFocusActivities: Bool {
        didSet { defaults.set(showFocusActivities, forKey: Key.focus) }
    }

    /// Volume / mute changes appear beside the notch.
    var showVolumeHUD: Bool {
        didSet { defaults.set(showVolumeHUD, forKey: Key.volumeHUD) }
    }

    /// Display / keyboard brightness keys appear beside the notch.
    var showBrightnessHUD: Bool {
        didSet { defaults.set(showBrightnessHUD, forKey: Key.brightnessHUD) }
    }

    /// Spotify / Music playback appears beside the notch while playing.
    var showNowPlaying: Bool {
        didSet { defaults.set(showNowPlaying, forKey: Key.nowPlaying) }
    }

    /// Media from any app (browsers, Podcasts, TV, …) through the bundled
    /// MediaRemote adapter. Off = Spotify and Music only.
    var systemWideNowPlaying: Bool {
        didSet { defaults.set(systemWideNowPlaying, forKey: Key.systemWideMedia) }
    }

    /// −10 s / +10 s buttons beside the transport controls.
    var mediaSkipButtons: Bool {
        didSet { defaults.set(mediaSkipButtons, forKey: Key.mediaSkipButtons) }
    }

    var mediaSwipeAction: MediaSwipeAction {
        didSet { defaults.set(mediaSwipeAction.rawValue, forKey: Key.mediaSwipe) }
    }

    var artworkAppearance: ArtworkAppearance {
        didSet { defaults.set(artworkAppearance.rawValue, forKey: Key.artworkAppearance) }
    }

    /// Opt-in synced lyrics. Only usable where a lyrics source exists (development builds; see LyricsProviderAvailability).
    var syncedLyricsEnabled: Bool {
        didSet { defaults.set(syncedLyricsEnabled, forKey: Key.lyrics) }
    }

    /// Real audio visualizer (needs System Audio Recording). Off by default.
    var visualizerStyle: VisualizerStyle {
        didSet { defaults.set(visualizerStyle.rawValue, forKey: Key.visualizer) }
    }

    var islandAppearance: IslandAppearance {
        didSet { defaults.set(islandAppearance.rawValue, forKey: Key.appearance) }
    }

    /// Overall look: Standard, ASCII, Terminal, Neon.
    var islandTheme: IslandTheme {
        didSet { defaults.set(islandTheme.rawValue, forKey: Key.theme) }
    }

    /// The mirror's camera (nil = Automatic, which prefers the built-in one).
    var mirrorCameraID: String? {
        didSet { defaults.set(mirrorCameraID, forKey: Key.mirrorCamera) }
    }

    /// Mirror (selfie) view; false = natural, as others see you.
    var mirrorShowsMirrored: Bool {
        didSet { defaults.set(mirrorShowsMirrored, forKey: Key.mirrorFlipped) }
    }

    /// EXPERIMENTAL: take the volume keys so macOS shows no indicator of its own.
    var replaceSystemVolumeHUD: Bool {
        didSet { defaults.set(replaceSystemVolumeHUD, forKey: Key.replaceVolumeHUD) }
    }

    /// Opt-in: page titles for links in notifications (contacts the site).
    var richLinkPreviews: Bool {
        didSet { defaults.set(richLinkPreviews, forKey: Key.richLinks) }
    }

    /// A new track briefly shows a card below the notch.
    var showTrackChangePeek: Bool {
        didSet { defaults.set(showTrackChangePeek, forKey: Key.trackPeek) }
    }

    /// Resting the pointer on a notification peek expands it (deliberate
    /// interaction). Passive notifications always stay compact.
    var expandNotificationOnHover: Bool {
        didSet { defaults.set(expandNotificationOnHover, forKey: Key.expandOnHover) }
    }

    /// Fetch official App Store icons for apps that aren't installed on this
    /// Mac (sends only bundle ids / app names to Apple, never notification
    /// content). On by default.
    var downloadOfficialAppIcons: Bool {
        didSet { defaults.set(downloadOfficialAppIcons, forKey: Key.officialAppIcons) }
    }

    /// Read the app icon from the macOS banner itself (Screen Recording):
    /// only the icon square is captured, never the text. On by default;
    /// does nothing without the permission.
    var captureBannerIcons: Bool {
        didSet { defaults.set(captureBannerIcons, forKey: Key.bannerIcons) }
    }

    /// Opt-in: read macOS's local catalog of mirrored iPhone apps (needs Full
    /// Disk Access) for exact iOS identities and official icons. Off by
    /// default; notifications themselves never need it.
    var enhancedIPhoneIdentification: Bool {
        didSet { defaults.set(enhancedIPhoneIdentification, forKey: Key.enhancedIPhoneIdentification) }
    }

    /// Bundle identifier of the process that was *observed* owning a banner
    /// window on this Mac (set by the DEBUG banner-owner discovery). Watched
    /// first by the Accessibility source.
    var confirmedBannerOwnerBundleIdentifier: String? {
        didSet { defaults.set(confirmedBannerOwnerBundleIdentifier, forKey: Key.confirmedBannerOwner) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    var showNotifications: Bool {
        didSet { defaults.set(showNotifications, forKey: Key.showNotifications) }
    }

    var displayDuration: DisplayDuration {
        didSet { defaults.set(displayDuration.rawValue, forKey: Key.displayDuration) }
    }

    var islandWidth: IslandWidthPreference {
        didSet { defaults.set(islandWidth.rawValue, forKey: Key.islandWidth) }
    }

    var animationIntensity: AnimationIntensity {
        didSet { defaults.set(animationIntensity.rawValue, forKey: Key.animationIntensity) }
    }

    var noNotchBehavior: NoNotchBehavior {
        didSet { defaults.set(noNotchBehavior.rawValue, forKey: Key.noNotchBehavior) }
    }

    var displayChoice: IslandDisplayChoice {
        didSet { defaults.set(displayChoice.rawValue, forKey: Key.displayChoice) }
    }

    /// Displays (CGDisplay UUID strings) the island never appears on.
    var disabledDisplays: Set<String> {
        didSet { defaults.set(Array(disabledDisplays).sorted(), forKey: Key.disabledDisplays) }
    }

    func setDisplay(_ uuid: String, enabled: Bool) {
        if enabled { disabledDisplays.remove(uuid) } else { disabledDisplays.insert(uuid) }
    }

    /// Two-finger swipes on the island (up / down / left / right).
    var swipeGesturesEnabled: Bool {
        didSet { defaults.set(swipeGesturesEnabled, forKey: Key.swipeGestures) }
    }

    /// Resting on the music wings shows the track strip.
    var hoverExpandsMedia: Bool {
        didSet { defaults.set(hoverExpandsMedia, forKey: Key.hoverExpandsMedia) }
    }

    /// Light trackpad feedback when the island expands / collapses by gesture.
    var hapticFeedbackEnabled: Bool {
        didSet { defaults.set(hapticFeedbackEnabled, forKey: Key.haptics) }
    }

    /// ⌃⌥⌘T translate selection, ⌃⌥⌘D dictation, ⌃⌥⌘O text from screen.
    var productivityShortcutsEnabled: Bool {
        didSet { defaults.set(productivityShortcutsEnabled, forKey: Key.productivityShortcuts) }
    }

    /// The idle notch reacts to the pointer (hot zone on the notch).
    var idleNotchHoverEnabled: Bool {
        didSet { defaults.set(idleNotchHoverEnabled, forKey: Key.idleHover) }
    }

    /// How far below the notch the idle island starts to react.
    var notchHoverSensitivity: NotchHoverSensitivity {
        didSet { defaults.set(notchHoverSensitivity.rawValue, forKey: Key.hoverSensitivity) }
    }

    /// Resting on the idle notch opens Home after about a second.
    var longDwellOpensHome: Bool {
        didSet { defaults.set(longDwellOpensHome, forKey: Key.longDwellHome) }
    }

    var interactionFeel: InteractionFeel {
        didSet { defaults.set(interactionFeel.rawValue, forKey: Key.interactionFeel) }
    }

    var density: IslandDensity {
        didSet { defaults.set(density.rawValue, forKey: Key.density) }
    }

    /// Home modules in order; hidden ones are skipped.
    var homeModuleOrder: [HomeModule] {
        didSet { defaults.set(homeModuleOrder.map(\.rawValue), forKey: Key.homeModules) }
    }

    var hiddenHomeModules: Set<HomeModule> {
        didSet { defaults.set(hiddenHomeModules.map(\.rawValue).sorted(), forKey: Key.hiddenHomeModules) }
    }

    var visibleHomeModules: [HomeModule] { homeModuleOrder.filter { !hiddenHomeModules.contains($0) } }

    func moveHomeModule(_ module: HomeModule, by offset: Int) {
        guard let index = homeModuleOrder.firstIndex(of: module) else { return }
        let target = max(0, min(homeModuleOrder.count - 1, index + offset))
        homeModuleOrder.remove(at: index)
        homeModuleOrder.insert(module, at: target)
    }

    /// Local activity API (agents / tools post status to the notch).
    var activityAPIEnabled: Bool {
        didSet { defaults.set(activityAPIEnabled, forKey: Key.activityAPI) }
    }

    /// Dictated text is pasted into the frontmost app (it is always copied).
    var dictationPastesText: Bool {
        didSet { defaults.set(dictationPastesText, forKey: Key.dictationPastes) }
    }

    /// Nothing is shown while the screen is locked; queued notifications
    /// appear after unlock.
    var hideWhenScreenLocked: Bool {
        didSet { defaults.set(hideWhenScreenLocked, forKey: Key.hideWhenLocked) }
    }

    /// Application keys (see `CapturedNotification.applicationKey`) the user muted.
    private(set) var disabledApplications: Set<String> {
        didSet { defaults.set(Array(disabledApplications).sorted(), forKey: Key.disabledApplications) }
    }

    private(set) var observedApplications: [ObservedApplication] {
        didSet { persistObservedApplications() }
    }

    /// EXPERIMENTAL. Closes the native banner after it has been captured.
    var hideNativeBanner: Bool {
        didSet { defaults.set(hideNativeBanner, forKey: Key.hideNativeBanner) }
    }

    /// Remembers that the one-time system Accessibility prompt was shown so we
    /// don't nag on every launch.
    var hasRequestedAccessibility: Bool {
        didSet { defaults.set(hasRequestedAccessibility, forKey: Key.hasRequestedAccessibility) }
    }

    /// DEBUG only: draws notch / panel frames on screen.
    var showGeometryOverlay: Bool {
        didSet { defaults.set(showGeometryOverlay, forKey: Key.showGeometryOverlay) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showNotifications = defaults.object(forKey: Key.showNotifications) as? Bool ?? true
        displayDuration = Self.enumValue(defaults, Key.displayDuration, default: .five)
        islandWidth = Self.enumValue(defaults, Key.islandWidth, default: .automatic)
        animationIntensity = Self.enumValue(defaults, Key.animationIntensity, default: .standard)
        noNotchBehavior = Self.enumValue(defaults, Key.noNotchBehavior, default: .simulatedIsland)
        disabledApplications = Set(defaults.stringArray(forKey: Key.disabledApplications) ?? [])
        displayChoice = defaults.string(forKey: Key.displayChoice).flatMap(IslandDisplayChoice.init(rawValue:)) ?? .automatic
        disabledDisplays = Set(defaults.stringArray(forKey: Key.disabledDisplays) ?? [])
        swipeGesturesEnabled = defaults.object(forKey: Key.swipeGestures) as? Bool ?? true
        hoverExpandsMedia = defaults.object(forKey: Key.hoverExpandsMedia) as? Bool ?? true
        hapticFeedbackEnabled = defaults.object(forKey: Key.haptics) as? Bool ?? true
        hideWhenScreenLocked = defaults.object(forKey: Key.hideWhenLocked) as? Bool ?? true
        productivityShortcutsEnabled = defaults.object(forKey: Key.productivityShortcuts) as? Bool ?? true
        dictationPastesText = defaults.object(forKey: Key.dictationPastes) as? Bool ?? true
        activityAPIEnabled = defaults.object(forKey: Key.activityAPI) as? Bool ?? true
        idleNotchHoverEnabled = defaults.object(forKey: Key.idleHover) as? Bool ?? true
        longDwellOpensHome = defaults.object(forKey: Key.longDwellHome) as? Bool ?? true
        notchHoverSensitivity = Self.enumValue(defaults, Key.hoverSensitivity, default: .standard)
        interactionFeel = defaults.string(forKey: Key.interactionFeel).flatMap(InteractionFeel.init(rawValue:)) ?? .subtle
        density = defaults.string(forKey: Key.density).flatMap(IslandDensity.init(rawValue:)) ?? .balanced
        let savedOrder = (defaults.stringArray(forKey: Key.homeModules) ?? []).compactMap(HomeModule.init(rawValue:))
        homeModuleOrder = HomeModule.merged(saved: savedOrder)
        hiddenHomeModules = Set((defaults.stringArray(forKey: Key.hiddenHomeModules) ?? []).compactMap(HomeModule.init(rawValue:)))
        hideNativeBanner = defaults.bool(forKey: Key.hideNativeBanner)
        hasRequestedAccessibility = defaults.bool(forKey: Key.hasRequestedAccessibility)
        showGeometryOverlay = defaults.bool(forKey: Key.showGeometryOverlay)
        confirmedBannerOwnerBundleIdentifier = defaults.string(forKey: Key.confirmedBannerOwner)
        downloadOfficialAppIcons = defaults.object(forKey: Key.officialAppIcons) as? Bool ?? true
        captureBannerIcons = defaults.object(forKey: Key.bannerIcons) as? Bool ?? true
        enhancedIPhoneIdentification = defaults.bool(forKey: Key.enhancedIPhoneIdentification)
        expandNotificationOnHover = defaults.object(forKey: Key.expandOnHover) as? Bool ?? true
        showVolumeHUD = defaults.object(forKey: Key.volumeHUD) as? Bool ?? true
        showBrightnessHUD = defaults.object(forKey: Key.brightnessHUD) as? Bool ?? true
        showNowPlaying = defaults.object(forKey: Key.nowPlaying) as? Bool ?? true
        showTrackChangePeek = defaults.object(forKey: Key.trackPeek) as? Bool ?? true
        systemWideNowPlaying = defaults.object(forKey: Key.systemWideMedia) as? Bool ?? true
        mediaSkipButtons = defaults.object(forKey: Key.mediaSkipButtons) as? Bool ?? false
        mediaSwipeAction = defaults.string(forKey: Key.mediaSwipe).flatMap(MediaSwipeAction.init(rawValue:)) ?? .tracks
        islandAppearance = defaults.string(forKey: Key.appearance).flatMap(IslandAppearance.init(rawValue:)) ?? .classicBlack
        islandTheme = defaults.string(forKey: Key.theme).flatMap(IslandTheme.init(rawValue:)) ?? .standard
        mirrorCameraID = defaults.string(forKey: Key.mirrorCamera)
        mirrorShowsMirrored = defaults.object(forKey: Key.mirrorFlipped) as? Bool ?? true
        replaceSystemVolumeHUD = defaults.bool(forKey: Key.replaceVolumeHUD)
        richLinkPreviews = defaults.object(forKey: Key.richLinks) as? Bool ?? false
        visualizerStyle = defaults.string(forKey: Key.visualizer).flatMap(VisualizerStyle.init(rawValue:)) ?? .off
        syncedLyricsEnabled = defaults.object(forKey: Key.lyrics) as? Bool ?? false
        artworkAppearance = defaults.string(forKey: Key.artworkAppearance).flatMap(ArtworkAppearance.init(rawValue:)) ?? .pureBlack
        showPowerActivities = defaults.object(forKey: Key.power) as? Bool ?? true
        showDeviceActivities = defaults.object(forKey: Key.devices) as? Bool ?? true
        showPrivacyActivities = defaults.object(forKey: Key.privacy) as? Bool ?? true
        showFileTransfers = defaults.object(forKey: Key.fileTransfers) as? Bool ?? true
        showFocusActivities = defaults.object(forKey: Key.focus) as? Bool ?? true
        shelfEnabled = defaults.object(forKey: Key.shelf) as? Bool ?? true
        shelfRetention = defaults.string(forKey: Key.shelfRetention).flatMap(ShelfRetention.init(rawValue:)) ?? .untilQuit
        clipboardEnabled = defaults.object(forKey: Key.clipboard) as? Bool ?? true
        clipboardPersistent = defaults.object(forKey: Key.clipboardPersistent) as? Bool ?? false
        clipboardHotKeyEnabled = defaults.object(forKey: Key.clipboardHotKey) as? Bool ?? true
        clipboardPrivateMode = defaults.bool(forKey: Key.clipboardPrivate)
        clipboardExpiry = Self.enumValue(defaults, Key.clipboardExpiry, default: .never)
        let savedMax = defaults.integer(forKey: Key.clipboardMaxItems)
        clipboardMaxItems = ClipboardPolicy.maxItemsOptions.contains(savedMax) ? savedMax : ClipboardPolicy.defaultMaxItems
        clipboardCapturesImages = defaults.object(forKey: Key.clipboardImages) as? Bool ?? true
        clipboardCapturesFiles = defaults.object(forKey: Key.clipboardFiles) as? Bool ?? true
        clipboardIgnoredApps = defaults.stringArray(forKey: Key.clipboardIgnored) ?? []
        clipboardEncrypted = defaults.bool(forKey: Key.clipboardEncrypted)
        calendarEnabled = defaults.object(forKey: Key.calendar) as? Bool ?? false
        weatherEnabled = defaults.object(forKey: Key.weather) as? Bool ?? false
        weatherPlace = defaults.data(forKey: Key.weatherPlace).flatMap { try? JSONDecoder().decode(WeatherPlace.self, from: $0) }
        showWeatherBesideNotch = defaults.object(forKey: Key.weatherCompact) as? Bool ?? false
        timersEnabled = defaults.object(forKey: Key.timers) as? Bool ?? true
        showStatsBesideNotch = defaults.object(forKey: Key.statsCompact) as? Bool ?? false
        mirrorEnabled = defaults.object(forKey: Key.mirror) as? Bool ?? true
        colorPickerEnabled = defaults.object(forKey: Key.colorPicker) as? Bool ?? true

        if let data = defaults.data(forKey: Key.observedApplications),
           let decoded = try? JSONDecoder().decode([ObservedApplication].self, from: data) {
            // Older builds could record a message fragment as an "app"
            // ("👉 Final mücadelesini"); drop those unless the user acted on them.
            let disabled = Set(defaults.stringArray(forKey: Key.disabledApplications) ?? [])
            observedApplications = decoded.filter { !$0.looksLikeMessageFragment || disabled.contains($0.key) }
        } else {
            observedApplications = []
        }
    }

    // MARK: - Applications

    func isApplicationEnabled(_ key: String) -> Bool {
        !disabledApplications.contains(key)
    }

    func setApplication(_ key: String, enabled: Bool) {
        if enabled {
            disabledApplications.remove(key)
        } else {
            disabledApplications.insert(key)
        }
    }

    /// Records that an app posted a notification (identity only, no content).
    func recordObservedApplication(key: String, displayName: String, bundleIdentifier: String?, at date: Date = Date()) {
        if let index = observedApplications.firstIndex(where: { $0.key == key }) {
            // Avoid a UserDefaults write for every single notification.
            let existing = observedApplications[index]
            guard existing.displayName != displayName
                || date.timeIntervalSince(existing.lastSeen) > 3600 else { return }
            observedApplications[index].displayName = displayName
            observedApplications[index].lastSeen = date
        } else {
            observedApplications.append(
                ObservedApplication(key: key, displayName: displayName, bundleIdentifier: bundleIdentifier, lastSeen: date)
            )
        }
    }

    /// Removes one remembered app (e.g. a stale identity from an older
    /// build). It comes back if that app posts a notification again.
    func forgetObservedApplication(_ key: String) {
        observedApplications.removeAll { $0.key == key }
        disabledApplications.remove(key)
    }

    func forgetObservedApplications() {
        observedApplications.removeAll()
        disabledApplications.removeAll()
    }

    // MARK: - Helpers

    private func persistObservedApplications() {
        if let data = try? JSONEncoder().encode(observedApplications) {
            defaults.set(data, forKey: Key.observedApplications)
        }
    }

    private static func enumValue<T: RawRepresentable>(_ defaults: UserDefaults, _ key: String, default value: T) -> T
        where T.RawValue == String {
        guard let raw = defaults.string(forKey: key) else { return value }
        return T(rawValue: raw) ?? value
    }
}
