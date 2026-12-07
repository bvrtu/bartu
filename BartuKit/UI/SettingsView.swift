import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings: a sidebar of sections, each a grouped form with its own
/// "Reset to Defaults".
/// Which pane Settings shows (so other parts of the app can deep-link).
@MainActor
@Observable
final class SettingsNavigation {
    static let shared = SettingsNavigation()
    var pane: SettingsPane? = .general
}

struct SettingsView: View {
    let environment: AppEnvironment
    @Bindable private var navigation = SettingsNavigation.shared
    #if DEBUG
    @State private var showsDebug = false
    #endif
    @State private var attention: Set<SettingsPane> = []

    var body: some View {
        NavigationSplitView {
            List(selection: $navigation.pane) {
                ForEach(SettingsPane.Group.allCases) { group in
                    Section(group.title) {
                        ForEach(group.panes) { pane in
                            SidebarRow(pane: pane, isOff: pane.isOff(environment.settings), needsAttention: attention.contains(pane))
                                .tag(pane)
                        }
                    }
                }
                #if DEBUG
                // Debug builds only: never part of the product's settings.
                Section("Debug Build") {
                    Button { showsDebug = true } label: { Label("Debug Tools…", systemImage: "ladybug") }
                        .buttonStyle(.plain)
                }
                #endif
            }
            .onAppear(perform: refreshAttention)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshAttention() }
            .onChange(of: navigation.pane) { _, _ in refreshAttention() }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 230)
        } detail: {
            if let pane = navigation.pane {
                SettingsPaneView(pane: pane, environment: environment)
                    .id(pane)
                    .navigationTitle(pane.title)
            }
        }
        .frame(minWidth: 720, minHeight: 520)
        #if DEBUG
        .sheet(isPresented: $showsDebug) {
            VStack(spacing: 0) {
                DebugSettingsView(environment: environment)
                HStack { Spacer(); Button("Done") { showsDebug = false }.keyboardShortcut(.defaultAction) }.padding()
            }
            .frame(minWidth: 640, minHeight: 560)
        }
        #endif
    }
}

extension AppEnvironment {
    /// One permission's live state, for a settings row.
    func permission(_ id: String) -> PermissionItem? {
        PermissionCenter.items(PermissionContext.current(settings, visualizerFailed: visualizer.failed)).first { $0.id == id }
    }
}

extension SettingsView {
    private func refreshAttention() {
        let context = PermissionContext.current(environment.settings, visualizerFailed: environment.visualizer.failed)
        attention = PermissionCenter.panesNeedingAttention(PermissionCenter.items(context))
    }
}

/// Sidebar row: icon, title, and a trailing "Off" or permission warning.
private struct SidebarRow: View {
    let pane: SettingsPane
    let isOff: Bool
    let needsAttention: Bool

    var body: some View {
        HStack(spacing: 6) {
            Label(pane.title, systemImage: pane.symbol)
            Spacer(minLength: 4)
            if needsAttention {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("A permission this section uses isn't granted")
                    .accessibilityLabel("Needs permission")
            } else if isOff {
                Text("Off").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A settings row label with its status: experimental, keyboard shortcut,
/// and the permission it needs (with its live state).
struct SettingLabel: View {
    let title: LocalizedStringKey
    var experimental = false
    var shortcut: String? = nil
    var permission: PermissionItem? = nil

    init(_ title: LocalizedStringKey, experimental: Bool = false, shortcut: String? = nil, permission: PermissionItem? = nil) {
        self.title = title
        self.experimental = experimental
        self.shortcut = shortcut
        self.permission = permission
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            if experimental {
                Text("Experimental").font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(.orange.opacity(0.18)))
                    .foregroundStyle(.orange)
            }
            if let shortcut {
                Text(verbatim: shortcut).font(.caption.monospaced())
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).strokeBorder(.tertiary))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Shortcut \(shortcut)")
            }
            if let permission, permission.status != .notNeeded {
                PermissionChip(item: permission)
            }
        }
    }
}

/// "Camera: Granted" / "Camera: Not Granted" etc.
struct PermissionChip: View {
    let item: PermissionItem

    var body: some View {
        let color: Color = switch item.status {
        case .granted: .green
        case .notGranted: .orange
        case .unavailable, .notNeeded: .secondary
        }
        Label {
            Text(verbatim: "\(item.title.components(separatedBy: " (").first ?? item.title): \(item.status.label)")
        } icon: {
            Image(systemName: PermissionsPane.symbol(item.status))
        }
        .font(.caption2)
        .labelStyle(.titleAndIcon)
        .foregroundStyle(color)
        .help(item.status.detail ?? item.purpose)
    }
}

/// One pane: its form plus the reset footer.
private struct SettingsPaneView: View {
    let pane: SettingsPane
    let environment: AppEnvironment
    @State private var confirmReset = false

    var body: some View {
        Form {
            content
            if !pane.resets.isEmpty {
                Section {
                    HStack {
                        Spacer()
                        Button("Reset \(pane.title) to Defaults…") { confirmReset = true }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset \(pane.title) settings?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { environment.settings.reset(pane) }
        } message: {
            Text("Only the settings in this section go back to their defaults.")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch pane {
        case .general: GeneralPane(environment: environment)
        case .appearance: AppearancePane(environment: environment)
        case .notifications: NotificationsPane(environment: environment)
        case .media: MediaPane(environment: environment)
        case .liveActivities: LiveActivitiesPane(environment: environment)
        case .shelf: ShelfPane(environment: environment)
        case .clipboard: ClipboardPane(environment: environment)
        case .calendar: TodaySettingsSection(environment: environment)
        case .tools: StatsToolsSettingsSection(environment: environment)
        case .gestures: GesturesPane(environment: environment)
        case .displays: DisplaysPane(environment: environment)
        case .extensions: ActivityAPISettingsSection(environment: environment)
        case .permissions: PermissionsPane(environment: environment)
        case .advanced: AdvancedPane(environment: environment)
        case .about: AboutPane()
        }
    }
}

private struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

// MARK: - General

private struct GeneralPane: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        let launchAtLogin = environment.launchAtLogin
        Section {
            Toggle("Launch at Login", isOn: Binding(
                get: { launchAtLogin.isEnabled || launchAtLogin.requiresApproval },
                set: { launchAtLogin.setEnabled($0) }
            ))
            if launchAtLogin.requiresApproval {
                HStack {
                    Text("Approve \(ProductIdentity.displayName) in Login Items to finish.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Login Items") { launchAtLogin.openLoginItemsSettings() }
                }
                .font(.callout)
            }
            if let error = launchAtLogin.lastError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            Toggle("Show notifications in notch", isOn: $settings.showNotifications)
            Picker("Display duration", selection: $settings.displayDuration) {
                ForEach(DisplayDuration.allCases) { Text($0.label).tag($0) }
            }
        }
        Section("Privacy") {
            Toggle("Hide everything while the screen is locked", isOn: $settings.hideWhenScreenLocked)
            Caption("Notifications that arrive while locked appear after you unlock. macOS doesn't let other apps draw on the lock screen without private system APIs, which \(ProductIdentity.displayName) doesn't use.")
        }
        Section {
            HStack {
                Text("Preview")
                Spacer()
                Button("Show Test Notification") { environment.mockSource.fireNext() }
            }
        }
    }
}

// MARK: - Appearance

private struct AppearancePane: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section("Island") {
            Picker("Theme", selection: $settings.islandTheme) {
                ForEach(IslandTheme.allCases) { Text($0.title).tag($0) }
            }
            Caption(settings.islandTheme.detail)
            Picker("Style", selection: $settings.islandAppearance) {
                ForEach(IslandAppearance.allCases) { Text($0.title).tag($0) }
            }
            Caption(settings.islandAppearance.detail + " The part over the notch always stays black.")
            Picker("Island width", selection: $settings.islandWidth) {
                ForEach(IslandWidthPreference.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Caption("Automatic sizes the island to its content (\(Int(IslandMetrics.notificationPeek.minWidth))–\(Int(IslandMetrics.notificationPeek.hardMaxWidth)) pt for a notification).")
            Picker("Animation intensity", selection: $settings.animationIntensity) {
                ForEach(AnimationIntensity.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        HomeSettingsSection(environment: environment)
    }
}

// MARK: - Notifications

private struct NotificationsPane: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section {
            Toggle("Expand notification on hover", isOn: $settings.expandNotificationOnHover)
            Caption("Incoming notifications appear as a compact peek. Resting the pointer on it for a moment shows the full notification: time, device, links and the app's own actions (while the macOS banner is still on screen).")
            Toggle("Show page titles for links", isOn: $settings.richLinkPreviews)
            Caption(settings.richLinkPreviews
                    ? "When a notification with a link is expanded, the linked website is contacted to read its title. The notification's text is never sent anywhere."
                    : "Links show only their domain. Nothing is fetched.")
            Toggle("Official app icons from the App Store", isOn: $settings.downloadOfficialAppIcons)
            Caption("For apps that aren't installed on this Mac (e.g. WhatsApp or Instagram mirrored from your iPhone), the official icon is looked up once with Apple's public App Store API and cached for 30 days. Only the app's bundle identifier or name is sent — never notification content. Off: a drawn placeholder is used.")
            Toggle("Read icons from the macOS banner", isOn: $settings.captureBannerIcons)
            Caption(CGPreflightScreenCaptureAccess()
                    ? "The first time an app's icon is unknown, Bartu reads it from the small icon square of the macOS banner — any app, from iPhone or Mac. Only that square is captured, never the text, and it also tells which App Store listing is the app."
                    : "Needs Screen Recording (Permissions). The first time an app's icon is unknown, Bartu reads it from the small icon square of the macOS banner — only that square, never the text.")
        }
        EnhancedIPhoneIdentificationSection(environment: environment)
        ApplicationsSection(environment: environment)
    }
}

private struct ApplicationsSection: View {
    let environment: AppEnvironment

    var body: some View {
        let settings = environment.settings
        Section {
            if settings.observedApplications.isEmpty {
                Text("Apps appear here after they post their first notification. All apps are enabled by default.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(settings.observedApplications.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }) { app in
                    Toggle(isOn: Binding(
                        get: { settings.isApplicationEnabled(app.key) },
                        set: { settings.setApplication(app.key, enabled: $0) }
                    )) {
                        ApplicationIconRow(environment: environment, app: app)
                    }
                    .contextMenu {
                        Button("Forget \(app.displayName)") { settings.forgetObservedApplication(app.key) }
                    }
                }
            }
        } header: {
            Text("Show in notch")
        } footer: {
            if !settings.observedApplications.isEmpty {
                HStack {
                    Text("Control-click an app to forget it.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Forget All Apps") { settings.forgetObservedApplications() }
                }
            }
        }
    }
}

// MARK: - Media

private struct MediaPane: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section {
            Toggle("Now Playing", isOn: $settings.showNowPlaying)
            Toggle("Media from any app", isOn: $settings.systemWideNowPlaying)
                .disabled(!settings.showNowPlaying)
            Caption(settings.systemWideNowPlaying
                    ? "Browsers, Podcasts, TV and other players, through macOS's Now Playing. Uses the bundled open-source MediaRemote adapter; Spotify and Music keep working if macOS ever blocks it."
                    : "Spotify and Music only. The first time you use a control, macOS asks to let \(ProductIdentity.displayName) control the player.")
            Toggle("Show a card when the track changes", isOn: $settings.showTrackChangePeek)
                .disabled(!settings.showNowPlaying)
        }
        Section("Controls") {
            Toggle("Skip back / forward 10 seconds buttons", isOn: $settings.mediaSkipButtons)
            Picker("Swipe left / right on music", selection: $settings.mediaSwipeAction) {
                ForEach(MediaSwipeAction.allCases) { Text($0.title).tag($0) }
            }
            Caption("Only controls the player supports are shown. Track titles are shown on screen only — never logged, stored or sent anywhere.")
        }
        .disabled(!settings.showNowPlaying)
        Section("Look") {
            Picker("Artwork appearance", selection: $settings.artworkAppearance) {
                ForEach(ArtworkAppearance.allCases) { Text($0.title).tag($0) }
            }
            Picker(selection: $settings.visualizerStyle) {
                ForEach(VisualizerStyle.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingLabel("Visualizer", permission: environment.permission("audio"))
            }
            if settings.visualizerStyle != .off {
                Label(environment.visualizer.failed
                      ? "The visualizer couldn't start. Allow \(ProductIdentity.displayName) under System Settings › Privacy & Security › Screen & System Audio Recording (System Audio Recording Only)."
                      : "Analyses what your Mac is playing, in memory, to move the bars. macOS asks for System Audio Recording the first time. Nothing is recorded, stored or sent.",
                      systemImage: environment.visualizer.failed ? "exclamationmark.triangle" : "waveform")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // Only where a lyrics source exists: never in shipping builds
            // (and the development source's text isn't compiled into them).
            #if DEBUG
            if LyricsProviderAvailability.hasSource(for: .current) {
                Toggle("Synced lyrics (development build)", isOn: $settings.syncedLyricsEnabled)
                if settings.syncedLyricsEnabled {
                    Label("DEVELOPMENT ONLY — not in release builds. Lyrics come from LRCLIB (lrclib.net). For each new track its title, artist, album and duration are sent there — nothing else. Results are kept in memory only.",
                          systemImage: "hammer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            #endif
        }
        .disabled(!settings.showNowPlaying)
    }
}

// MARK: - Live Activities

private struct LiveActivitiesPane: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section("Volume & Brightness") {
            Toggle("Volume", isOn: $settings.showVolumeHUD)
            Toggle("Display and keyboard brightness", isOn: $settings.showBrightnessHUD)
            Caption(settings.replaceSystemVolumeHUD && settings.showVolumeHUD
                    ? "Shown beside the notch when the level changes. Volume replaces the macOS indicator; brightness still shows it."
                    : "Shown beside the notch when the level changes. The macOS system indicator still appears as well.")
            Toggle(isOn: $settings.replaceSystemVolumeHUD) {
                SettingLabel("Replace the macOS volume indicator", experimental: true, permission: environment.permission("accessibility"))
            }
                .disabled(!settings.showVolumeHUD)
            if settings.replaceSystemVolumeHUD {
                Caption("\(ProductIdentity.displayName) takes the volume and mute keys and sets the volume itself, so macOS doesn't show its own indicator. Uses the Accessibility permission. Outputs without software volume are left to macOS. Brightness can't be replaced without private system interfaces.")
            }
        }
        Section("Status") {
            Toggle("Charging and battery", isOn: $settings.showPowerActivities)
            Toggle("Headphones and speakers (Bluetooth)", isOn: $settings.showDeviceActivities)
            Toggle("Downloads and file copies", isOn: $settings.showFileTransfers)
            Toggle("Camera and microphone in use", isOn: $settings.showPrivacyActivities)
            Toggle(isOn: $settings.showFocusActivities) { SettingLabel("Focus", experimental: true) }
            if settings.showFocusActivities, !environment.focus.isReadable {
                Label("Unavailable on this Mac: macOS protects the Focus state from other apps. \(ProductIdentity.displayName) doesn't ask for Full Disk Access to get around that.",
                      systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Caption("Camera and microphone: a brief notice when any app starts or stops using them — no permission is needed and nothing is recorded. Focus reads macOS's own Focus state file (read-only); if a macOS update changes it, Focus notices simply stop. Screen recording can't be detected reliably and isn't shown. Downloads and copies: the progress macOS publishes for files arriving in Downloads or on the Desktop; file contents aren't read.")
        }
    }
}

// MARK: - Shelf & Clipboard

private struct ShelfPane: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section {
            Toggle("File shelf", isOn: $settings.shelfEnabled)
            Picker("Keep files on the shelf", selection: $settings.shelfRetention) {
                ForEach(ShelfRetention.allCases) { Text($0.label).tag($0) }
            }
            .disabled(!settings.shelfEnabled)
            Caption("Drag files, links, text or images onto the notch. Files are kept as references, not copies — originals are never moved or modified. Links, text, images, conversions and annotated screenshots become small files in the app's cache. Space previews the selection with Quick Look.")
        }
    }
}

private struct ClipboardPane: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section {
            Toggle("Clipboard history", isOn: $settings.clipboardEnabled)
            Toggle(isOn: $settings.clipboardHotKeyEnabled) { SettingLabel("Open with a shortcut", shortcut: "⌃⌘V") }
                .disabled(!settings.clipboardEnabled)
            Toggle("Private mode (pause recording)", isOn: $settings.clipboardPrivateMode)
                .disabled(!settings.clipboardEnabled)
            Caption("Click pastes; ⌘-click selects several for Copy Together; type @text, @link, @image or @file to filter; ⌘Y previews. Items that apps mark as concealed or transient (password managers such as 1Password do) are never recorded, and neither is anything copied in Keychain Access or Passwords.")
        }
        Section("What's recorded") {
            Toggle("Images", isOn: $settings.clipboardCapturesImages)
            Toggle("Files", isOn: $settings.clipboardCapturesFiles)
            Picker("Keep up to", selection: $settings.clipboardMaxItems) {
                ForEach(ClipboardPolicy.maxItemsOptions, id: \.self) { Text("\($0) items").tag($0) }
            }
            Picker("Remove items", selection: $settings.clipboardExpiry) {
                ForEach(ClipboardExpiry.allCases) { Text($0.label).tag($0) }
            }
            Caption("Pinned items and items filed in a board are never removed automatically.")
        }
        .disabled(!settings.clipboardEnabled)
        Section("Ignored apps") {
            if settings.clipboardIgnoredApps.isEmpty {
                Text("None").foregroundStyle(.secondary)
            }
            ForEach(settings.clipboardIgnoredApps, id: \.self) { bundle in
                HStack {
                    Text(NowPlayingContent.Player.displayName(for: bundle))
                    Spacer()
                    Button("Remove") { settings.clipboardIgnoredApps.removeAll { $0 == bundle } }
                        .buttonStyle(.borderless)
                }
            }
            Button("Add App…") {
                if let bundle = Self.chooseApp(), !settings.clipboardIgnoredApps.contains(bundle) {
                    settings.clipboardIgnoredApps.append(bundle)
                }
            }
            Caption("Copies made while one of these apps is in front are not recorded.")
        }
        .disabled(!settings.clipboardEnabled)
        ClipboardBoardsSection(clipboard: environment.clipboard)
            .disabled(!settings.clipboardEnabled)
        Section("Storage") {
            Toggle("Keep history after quitting", isOn: $settings.clipboardPersistent)
            Toggle("Encrypt saved history", isOn: $settings.clipboardEncrypted)
                .disabled(!settings.clipboardPersistent)
            Caption(settings.clipboardPersistent
                ? (settings.clipboardEncrypted
                    ? "Saved on this Mac only, encrypted with AES-GCM. The key is kept in your login Keychain on this Mac, so a copied history file can't be read elsewhere. Apps running as you can still ask the Keychain for the key."
                    : "Saved on this Mac only, as a plain file in Application Support. Turn on encryption to protect it at rest.")
                : "Kept in memory only and gone when the app quits.")
            Button("Clear Clipboard History") { environment.clipboard.clear(keepPinned: false) }
        }
        .disabled(!settings.clipboardEnabled)
    }

    /// Picks an app bundle; returns its bundle identifier.
    private static func chooseApp() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Ignore"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }
}

/// Boards: named collections, created from the island (context menu) or here.
private struct ClipboardBoardsSection: View {
    let clipboard: ClipboardStore

    var body: some View {
        Section("Boards") {
            if clipboard.boards.isEmpty {
                Text("No boards yet").foregroundStyle(.secondary)
            }
            ForEach(clipboard.boards) { board in
                HStack {
                    TextField("Name", text: Binding(get: { board.name }, set: { clipboard.renameBoard(board.id, to: $0) }))
                        .labelsHidden()
                    Text("\(clipboard.items.filter { $0.boardID == board.id }.count) items")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Button("Delete") { clipboard.deleteBoard(board.id) }
                        .buttonStyle(.borderless)
                }
            }
            Button("New Board") { clipboard.createBoard() }
            Caption("Deleting a board keeps its items in history.")
        }
    }
}

// MARK: - Gestures & Displays

private struct GesturesPane: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section {
            Toggle("Two-finger swipes on the island", isOn: $settings.swipeGesturesEnabled)
            Caption("Swipe up to dismiss or collapse, down to expand or open Home from the notch, left / right on music as set in Media. Only on the island — the menu bar is never affected.")
            Toggle("Hover over music to show the track", isOn: $settings.hoverExpandsMedia)
            Toggle("Haptic feedback", isOn: $settings.hapticFeedbackEnabled)
            Caption("A light trackpad tap when the island expands or collapses by gesture. Master switch for all haptics.")
        }
    }
}

private struct DisplaysPane: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section {
            LabeledContent("Notch") { Text(notchDescription).foregroundStyle(.secondary) }
            Picker("On displays without a notch", selection: $settings.noNotchBehavior) {
                ForEach(NoNotchBehavior.allCases) { Text($0.label).tag($0) }
            }
            Picker("Show the island on", selection: $settings.displayChoice) {
                ForEach(IslandDisplayChoice.allCases) { Text($0.label).tag($0) }
            }
            ForEach(NSScreen.screens, id: \.self) { screen in
                if let uuid = screen.displayUUID {
                    Toggle(isOn: Binding(
                        get: { !settings.disabledDisplays.contains(uuid) },
                        set: { settings.setDisplay(uuid, enabled: $0) }
                    )) {
                        Text(screen.localizedName)
                        Text(NotchGeometryResolver.physicalGeometry(for: screen) != nil ? "Notch" : "Floating pill")
                    }
                }
            }
            Caption("Displays with a notch merge the island into it; other displays show a floating pill at the top center.")
        }
    }

    private var notchDescription: String {
        guard let geometry = environment.windowController.geometry ?? NotchGeometryResolver.resolve(noNotchBehavior: .disabled) else {
            return "No notch detected"
        }
        let size = "\(Int(geometry.notchWidth)) × \(Int(geometry.notchHeight)) pt"
        return geometry.hasPhysicalNotch ? "Built-in notch, \(size)" : "Simulated island, \(size)"
    }
}

// MARK: - Permissions

struct PermissionsPane: View {
    let environment: AppEnvironment
    @State private var items: [PermissionItem] = []

    var body: some View {
        Section {
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: Self.symbol(item.status))
                        .foregroundStyle(Self.color(item.status))
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.title).font(.headline)
                            if item.isRequired {
                                Text("Required").font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(.quaternary))
                            }
                        }
                        Text(item.purpose).font(.callout).foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Text(item.status.label).fontWeight(.medium).foregroundStyle(Self.color(item.status))
                            if let detail = item.status.detail {
                                Text(verbatim: "· ").foregroundStyle(.secondary)
                                Text(detail).foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                    }
                    Spacer()
                    // Only where System Settings can change or explain something.
                    if let url = item.settingsURL, item.offersSystemSettings {
                        Button("Open…") { NSWorkspace.shared.open(url) }
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
            }
        } footer: {
            Caption("Nothing here asks for access. Each feature asks the first time you turn it on or use it, and works without the others. \"Not Needed\" means the feature that would use it is off.")
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        items = PermissionCenter.items(PermissionContext.current(environment.settings, visualizerFailed: environment.visualizer.failed))
    }

    static func symbol(_ status: PermissionItem.Status) -> String {
        switch status {
        case .granted: "checkmark.circle.fill"
        case .notGranted(let asked): asked ? "xmark.octagon.fill" : "circle.dashed"
        case .unavailable: "questionmark.circle"
        case .notNeeded: "minus.circle"
        }
    }

    static func color(_ status: PermissionItem.Status) -> Color {
        switch status {
        case .granted: .green
        case .notGranted(let asked): asked ? .red : .secondary
        case .unavailable, .notNeeded: .secondary
        }
    }
}

// MARK: - Advanced

private struct AdvancedPane: View {
    let environment: AppEnvironment
    @State private var confirmResetAll = false

    var body: some View {
        @Bindable var settings = environment.settings
        Section {
            ForEach(Array(environment.osAdapters.enumerated()), id: \.offset) { _, adapter in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(adapter.name)
                        Spacer()
                        Text(adapter.state().label).foregroundStyle(.secondary)
                    }
                    Caption("\(adapter.provides). Relies on \(adapter.relyingOn); verified on \(adapter.verifiedOn.map(\.description).joined(separator: ", ")).")
                }
            }
        } header: {
            Text("System integrations")
        } footer: {
            Caption("These use macOS structures that aren't public API. When a macOS update changes them, the feature stops and says so here — it never shows guessed data.")
        }
        Section("Experimental") {
            Toggle(isOn: $settings.hideNativeBanner) { SettingLabel("Hide native notification banner", experimental: true) }
            Caption("After a banner has been shown in the notch, its Close control is pressed through Accessibility. macOS treats that like clicking ×: the notification is also removed from Notification Center. Off by default. App actions (like Reply) aren't offered while this is on.")
        }
        Section {
            HStack {
                Spacer()
                Button("Reset All Settings…", role: .destructive) { confirmResetAll = true }
            }
        }
        .confirmationDialog("Reset every setting?", isPresented: $confirmResetAll) {
            Button("Reset All", role: .destructive) {
                SettingsPane.allCases.forEach(settings.reset)
            }
        } message: {
            Text("Clipboard history, the shelf and remembered apps are kept.")
        }
    }
}

// MARK: - About

private struct AboutPane: View {
    @State private var showsLicense = false

    var body: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ProductIdentity.displayName).font(.title2.weight(.semibold))
                    Text(verbatim: "\(ProductIdentity.platformName) · \(ProductIdentity.version) (\(ProductIdentity.build))")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
        Section {
            LabeledContent("Version", value: ProductIdentity.version)
            LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")
            if let updater = AppUpdates.updater {
                UpdatesRow(updater: updater)
            } else {
                LabeledContent("Updates") {
                    Text("This build doesn't check for updates.").foregroundStyle(.secondary)
                }
            }
        }
        Section("Privacy") {
            row("cpu", "Processed locally", "Notification text and clipboard contents are read and displayed on this Mac only; they are never uploaded.")
            row("chart.bar.xaxis", "No analytics or telemetry", "Nothing about you, your notifications or how you use the app is measured or collected.")
            row("network", "Network only for listed services", "App Store lookups to show apps' official icons (the app's identifier or name only; on by default, Settings › Notifications) and Spotify's own artwork link for the playing track. Only if you turn them on: Apple Weather — the city you chose, rounded to about 1 km, with city search through Apple Maps — and link titles, which contact the linked website.")
            row("hand.raised", "Permissions when needed", "macOS permissions are asked for only when you first use the feature that needs them.")
            row("tray", "No notification database", "Notifications are kept in memory only while on screen. No history is written to disk.")
            row("list.bullet.rectangle", "Remembered apps", "Only the names of apps that posted notifications are stored, so you can turn them off.")
        }
        Section("Acknowledgements") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("mediaremote-adapter")
                    Text("BSD-3-Clause · © 2025 Jonas van den Berg and contributors").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("License") { showsLicense = true }
            }
        }
        .sheet(isPresented: $showsLicense) {
            VStack(alignment: .leading) {
                ScrollView {
                    Text(Self.licenseText).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack { Spacer(); Button("Done") { showsLicense = false }.keyboardShortcut(.defaultAction) }
            }
            .padding()
            .frame(width: 520, height: 420)
        }
    }

    static var licenseText: String {
        Bundle.main.url(forResource: "LICENSE", withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "BSD 3-Clause License. Copyright (c) 2025, Jonas van den Berg and contributors."
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).frame(width: 24).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Settings › About: Sparkle's check and the automatic-check preference.
private struct UpdatesRow: View {
    let updater: AppUpdater
    @State private var automatic = false

    var body: some View {
        LabeledContent("Updates") {
            Button("Check for Updates…") { updater.checkForUpdates() }
        }
        Toggle("Check for updates automatically", isOn: $automatic)
            .onAppear { automatic = updater.automaticallyChecksForUpdates }
            .onChange(of: automatic) { _, value in updater.automaticallyChecksForUpdates = value }
    }
}
