import SwiftUI
import UniformTypeIdentifiers
import Observation

/// Everything the island view needs. Notifications are rendered from the
/// coordinator's published `NotificationPresentationModel`, like every
/// other activity — the view never reads the presenter.
@MainActor
@Observable
final class IslandViewModel {
    var geometry: NotchGeometry?
    var widthPreference: IslandWidthPreference
    var profile: IslandAnimationProfile
    /// The island's single owner (activities and notifications).
    let coordinator: IslandCoordinator
    let artwork: NowPlayingArtworkProvider?
    let nowPlaying: NowPlayingModule?
    var dashboard: DashboardServices?
    let pointer = IslandPointer()
    /// Settings › Appearance › Density.
    @ObservationIgnored var density: () -> IslandDensity = { .balanced }
    /// Settings › Appearance › Interaction feel.
    var interactionFeel: InteractionFeel = .subtle
    var mediaOptions = MediaDisplayOptions()
    /// Opt-in link titles.
    var linkPreviews: LinkPreviewProvider?
    /// Settings › Appearance › Island.
    var appearance: IslandAppearance = .classicBlack
    /// Settings › Appearance › Theme.
    var theme: IslandTheme = .standard {
        didSet { IslandTheme.current = theme }
    }
    /// System accessibility display preferences (re-renders the island).
    var accessibility = AccessibilitySnapshot()
    /// Auto-dismiss window of the notification on screen (nil: paused).
    var dismissCountdown: ClosedRange<Date>?

    init(coordinator: IslandCoordinator, widthPreference: IslandWidthPreference, profile: IslandAnimationProfile,
         artwork: NowPlayingArtworkProvider? = nil, nowPlaying: NowPlayingModule? = nil) {
        self.coordinator = coordinator
        self.artwork = artwork
        self.nowPlaying = nowPlaying
        self.widthPreference = widthPreference
        self.profile = profile
    }

    /// The notification being presented, if any.
    var notification: NotificationPresentationModel? { coordinator.notificationPresentation }

    /// Layout for the notification currently on the island. Recomputed when
    /// the published model changes, inside the presenter's animation
    /// transaction, so size changes animate too.
    var layout: IslandLayout? {
        guard let geometry, let notification else { return nil }
        return IslandLayoutCalculator.layout(
            for: NotificationDisplayModel(notification: notification.notification),
            geometry: geometry,
            widthPreference: widthPreference,
            mode: notification.mode
        )
    }

    /// Layout of the activity under / instead of a notification.
    var activityLayout: ActivityLayout? {
        guard let geometry, let shown = coordinator.shown else { return nil }
        return ActivityLayout.layout(for: shown, interaction: coordinator.interaction, geometry: geometry,
                                     context: dashboardContext)
    }

    /// What the open dashboard shows (it sizes itself from this).
    var dashboardContext: DashboardContext {
        guard let services = dashboard else { return DashboardContext(density: density()) }
        return DashboardContext(
            shelfCount: services.shelf.items.count,
            clipboardRows: services.clipboard.visibleItems.count,
            timerCount: services.timers?.timers.count ?? 0,
            eventRows: services.calendarEnabled() ? services.calendar?.events.count ?? 0 : 0,
            reminderRows: services.calendarEnabled() ? services.calendar?.reminders.count ?? 0 : 0,
            hasWeather: services.weatherEnabled(),
            mirrorActive: services.mirror?.isActive ?? false,
            homeModules: services.homeModules.count,
            density: density(),
            hasLyrics: services.nowPlaying?.current.flatMap { services.lyrics?.lyrics(for: $0) } != nil,
            lyricsMode: coordinator.mediaPanelMode == .lyrics
        )
    }
}

/// Root view of the notch panel: ONE black shell for everything.
///
/// The shell's size is whichever owner is visible — the notification (while
/// its shell is expanded), otherwise the current activity (music wings,
/// HUD, media panel), otherwise the physical notch. Because it is a single
/// shape, music → notification → music morphs the same island instead of
/// closing one window and opening another. Contents are laid out at their
/// final size and crossfade inside the clip.
struct NotificationIslandView: View {
    let model: IslandViewModel

    var body: some View {
        ZStack(alignment: .top) {
            if let geometry = model.geometry, model.layout != nil || model.coordinator.shown != nil {
                island(geometry: geometry)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.islandPointer, model.pointer)
        .environment(\.islandInteractionFeel, model.interactionFeel)
        .environment(\.islandMediaOptions, model.mediaOptions)
        // Design tokens read the system preferences; rebuild on change.
        .id(model.accessibility)
    }

    /// Resolves dropped file URLs (async per provider), then calls back on
    /// the main actor with all of them.
    static func loadFileURLs(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var urls: [URL] = []
            func add(_ url: URL) { lock.withLock { urls.append(url) } }
            var all: [URL] { lock.withLock { urls } }
        }
        let group = DispatchGroup()
        let collector = Collector()
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { collector.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = collector.all
            MainActor.assumeIsolated { completion(urls) }
        }
    }

    enum Clipping: Sendable { case link(URL), text(String), image(Data) }

    /// A dropped link, text or image (not a file).
    static func loadClipping(_ provider: NSItemProvider, completion: @escaping @MainActor (Clipping?) -> Void) {
        let finish: @Sendable (Clipping?) -> Void = { clipping in Task { @MainActor in completion(clipping) } }
        if provider.canLoadObject(ofClass: URL.self), !provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                finish(url.flatMap { $0.isFileURL ? nil : .link($0) })
            }
        } else if provider.canLoadObject(ofClass: String.self) {
            _ = provider.loadObject(ofClass: String.self) { text, _ in
                guard let text else { return finish(nil) }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if ClipboardReader.isLink(trimmed), let url = URL(string: trimmed) { finish(.link(url)) } else { finish(.text(text)) }
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data, let rep = NSBitmapImageRep(data: data), let png = rep.representation(using: .png, properties: [:]) else {
                    return finish(nil)
                }
                finish(.image(png))
            }
        } else {
            finish(nil)
        }
    }

    private struct ShellState {
        var size: CGSize
        var flare: CGFloat
        var radius: CGFloat
        var shadow: Bool
    }

    private func island(geometry: NotchGeometry) -> some View {
        let coordinator = model.coordinator
        let presented = model.notification
        let notification = model.layout
        let activity = model.activityLayout
        // The engine decides ownership (`notificationActive`); the
        // notification's own phase decides whether its shell has grown yet.
        // A higher-priority activity (camera / microphone notice) briefly
        // takes the shell even over a notification; it comes back after.
        let notificationOwns = notification != nil && presented?.isShellExpanded == true && coordinator.notificationActive
        let activityOpen = coordinator.isOpen && activity != nil
        let collapsedRadius = min(NotchStyle.collapsedBottomRadiusMax, geometry.notchHeight / 3)

        let shell: ShellState
        if let notification, notificationOwns {
            shell = ShellState(size: notification.expandedSize, flare: notification.flareRadius,
                               radius: notification.expandedBottomRadius, shadow: true)
        } else if let activity, activityOpen {
            shell = ShellState(size: activity.size, flare: activity.flareRadius, radius: activity.bottomRadius,
                               shadow: activity.heightBelowNotch > 0)
        } else {
            shell = ShellState(size: geometry.notchRect.size, flare: 0, radius: collapsedRadius, shadow: false)
        }
        // Notch displays: flush with the bezel, concave flares. Other
        // displays: a floating, fully rounded pill.
        let shape: AnyShape = geometry.isPill
            ? AnyShape(RoundedRectangle(cornerRadius: min(22, shell.size.height / 2), style: .continuous))
            : AnyShape(NotchShape(flareRadius: shell.flare, bottomRadius: shell.radius))
        let profile = model.profile
        let contentVisible = presented?.isContentVisible == true && coordinator.notificationActive
        let collapsed = !notificationOwns && !activityOpen

        let accent = model.appearance == .mediaAccent && coordinator.isMedia && activityOpen && !notificationOwns
            ? model.artwork?.accent : nil
        return IslandShellFill(appearance: model.appearance, bridgeHeight: geometry.isPill ? 0 : geometry.notchHeight, accent: accent)
            .clipShape(shape)
            .frame(width: shell.size.width, height: shell.size.height)
            // The theme's living layer, behind the content, only while open.
            .overlay {
                IslandThemeLayer(theme: model.theme, shape: shape, topInset: geometry.isPill ? 0 : geometry.notchHeight)
                    .opacity(collapsed ? 0 : 1)
                    .animation(IslandMotion.contentIn, value: collapsed)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    if let activity, let shown = coordinator.shown {
                        ActivityContentView(activity: shown, layout: activity, coordinator: coordinator,
                                            nowPlaying: model.nowPlaying, artwork: model.artwork, dashboard: model.dashboard)
                            // A new activity resolves out of a soft blur while the shell
                            // springs open: one motion, not a cut.
                            .id(shown.id)
                            .transition(.islandContent)
                            .opacity(activityOpen && !notificationOwns ? 1 : 0)
                            .blur(radius: activityOpen && !notificationOwns ? 0 : 6)
                            .scaleEffect(activityOpen && !notificationOwns ? 1 : 0.96, anchor: .top)
                            // Out quickly when a notification takes the shell; back in
                            // after it has shrunk most of the way.
                            .animation(notificationOwns ? IslandMotion.contentOut : IslandMotion.contentIn, value: notificationOwns)
                            .animation(IslandMotion.contentIn, value: activityOpen)
                            .allowsHitTesting(activityOpen && !notificationOwns)
                    }
                    if let notification, let presented {
                        let current = presented.notification
                        NotificationContentView(
                            notification: current,
                            layout: notification,
                            isHovering: presented.isHovering,
                            onClose: { coordinator.dismissNotification() },
                            previews: model.linkPreviews,
                            onAction: { action in
                                NotificationActionPerformer.perform(action) { ok in
                                    // Gone with its banner: stop offering it (never fake success).
                                    if ok { coordinator.dismissNotification() } else { coordinator.notificationActionsExpired() }
                                }
                            },
                            onLink: { url in
                                NSWorkspace.shared.open(url)
                                coordinator.dismissNotification()
                            }
                        )
                        .id(current.id)
                        .transition(.opacity)
                        .padding(.leading, notification.metrics.leadingPadding)
                        .padding(.trailing, notification.metrics.trailingPadding)
                        .padding(.top, notification.contentTopInset)
                        .opacity(contentVisible ? 1 : 0)
                        .blur(radius: contentVisible ? 0 : profile.contentStartBlur)
                        .scaleEffect(contentVisible ? 1 : profile.contentStartScale, anchor: .top)
                        .offset(y: contentVisible ? 0 : profile.contentStartOffset)
                    }
                    if notificationOwns, contentVisible, let countdown = model.dismissCountdown {
                        IslandCountdownLine(window: countdown,
                                            tint: (presented?.notification.appIcon).flatMap(ArtworkPalette.accent(of:)).map { Color(nsColor: $0) } ?? .white)
                            .frame(width: max(0, shell.size.width - 2 * shell.flare - 2 * shell.radius - 8), height: 2)
                            .frame(width: shell.size.width, height: shell.size.height, alignment: .bottom)
                            .padding(.bottom, 5)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
            }
            // Rim light: a hairline catching light along the lower edge of an
            // open island, fading out well before the bezel.
            .overlay {
                shape
                    .stroke(LinearGradient(stops: [.init(color: .clear, location: 0),
                                                   .init(color: .clear, location: min(0.9, geometry.notchHeight / max(shell.size.height, 1) + 0.15)),
                                                   .init(color: .white.opacity(0.16), location: 1)],
                                           startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
                    .opacity(shell.shadow ? 1 : 0)
                    .animation(IslandMotion.contentIn, value: shell.shadow)
                    .allowsHitTesting(false)
            }
            .clipShape(shape)
            .modifier(IslandThemeContent(theme: model.theme))
            .compositingGroup()
            .shadow(color: .black.opacity(shell.shadow ? IslandOpacity.shadow : 0),
                    radius: NotchStyle.shadowRadius, y: NotchStyle.shadowYOffset)
            .background(alignment: .top) {
                if notificationOwns, let queued = presented?.queuedCount, queued > 0, !geometry.isPill {
                    NotificationStackHint(count: queued, width: shell.size.width - 2 * shell.flare)
                        .offset(y: shell.size.height - 1)
                }
            }
            .animation(IslandMotion.contentIn, value: presented?.queuedCount)
            // A notification landing knocks once (swell + app-colour flash).
            .modifier(IslandArrivalPulse(
                trigger: notificationOwns && contentVisible ? presented?.notification.id : nil,
                tint: (presented?.notification.appIcon).flatMap(ArtworkPalette.accent(of:)).map { Color(nsColor: $0) } ?? .white))
            .opacity(!geometry.hasPhysicalNotch && collapsed ? 0 : 1)
            .contentShape(shape)
            .padding(.top, geometry.islandTopInset)
            // One entry point: the coordinator routes it to the owner.
            .onTapGesture { coordinator.tapped() }
            // Files dropped anywhere on the island go to the shelf. (SwiftUI's
            // hosting view is the drag destination, so the drop lives here.)
            .onDrop(of: [.fileURL, .url, .image, .utf8PlainText], isTargeted: Binding(
                get: { coordinator.isDropTargeted },
                set: { targeted in
                    guard model.dashboard != nil else { return }
                    if targeted { coordinator.dragEntered() } else { coordinator.dragExited() }
                }
            )) { providers in
                guard let dashboard = model.dashboard else { return false }
                let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
                if !fileProviders.isEmpty {
                    Self.loadFileURLs(fileProviders) { urls in
                        dashboard.shelf.add(urls)
                        coordinator.dropCompleted()
                    }
                } else if let provider = providers.first {
                    Self.loadClipping(provider) { clipping in
                        switch clipping {
                        case .link(let url): dashboard.shelf.addLink(url)
                        case .text(let text): dashboard.shelf.addText(text)
                        case .image(let png): dashboard.shelf.addImage(png)
                        case nil: break
                        }
                        coordinator.dropCompleted()
                    }
                }
                return true
            }
            .gesture(
                DragGesture(minimumDistance: 6).onEnded { value in
                    if value.translation.height < -NotchStyle.swipeDismissThreshold / 2, coordinator.notificationActive {
                        coordinator.dismissNotification()
                    }
                },
                // Only a notification is dismissed by dragging; activities
                // keep drags for their own controls (scrubber).
                including: notification != nil ? .all : .subviews
            )
    }
}
