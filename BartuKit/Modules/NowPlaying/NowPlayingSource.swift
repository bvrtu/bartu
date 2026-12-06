import AppKit

/// A provider of now-playing events.
///
/// - `MediaRemoteAdapterSource`: system-wide (any app: browsers, Podcasts,
///   TV, VLC, …) through the bundled MediaRemote adapter. Preferred.
/// - `PlayerNotificationSource.appleMusic` / `.spotify`: the players' own
///   distributed notifications. Always available; used whenever the
///   system-wide source is off, unavailable, or hasn't reported anything.
@MainActor
protocol NowPlayingSource: AnyObject {
    var name: String { get }
    var onEvent: ((NowPlayingPayload.Event) -> Void)? { get set }
    func start()
    func stop()
}

/// A command to the current player.
enum MediaCommand: Equatable, Sendable {
    case playPause, next, previous
    /// Absolute position, seconds.
    case seek(Double)
    case shuffle(NowPlayingContent.ShuffleMode)
    case repeatMode(NowPlayingContent.RepeatMode)
}

/// Spotify / Music player-state notifications (no permission needed).
@MainActor
final class PlayerNotificationSource: NowPlayingSource {
    let name: String
    let player: NowPlayingContent.Player
    private let notification: Notification.Name
    var onEvent: ((NowPlayingPayload.Event) -> Void)?
    private var token: NSObjectProtocol?

    static func appleMusic() -> PlayerNotificationSource {
        PlayerNotificationSource(name: "Music", player: .music, notification: NowPlayingPayload.musicNotification)
    }

    static func spotify() -> PlayerNotificationSource {
        PlayerNotificationSource(name: "Spotify", player: .spotify, notification: NowPlayingPayload.spotifyNotification)
    }

    private init(name: String, player: NowPlayingContent.Player, notification: Notification.Name) {
        self.name = name
        self.player = player
        self.notification = notification
    }

    func start() {
        guard token == nil else { return }
        let player = player
        token = DistributedNotificationCenter.default().addObserver(forName: notification, object: nil, queue: .main) { [weak self] note in
            guard let event = NowPlayingPayload.parse(player: player, userInfo: note.userInfo ?? [:], receivedAt: Date()) else { return }
            MainActor.assumeIsolated { self?.onEvent?(event) }
        }
    }

    func stop() {
        token.map { DistributedNotificationCenter.default().removeObserver($0) }
        token = nil
    }
}

extension NowPlayingContent.Player {
    /// Players with an AppleScript dictionary (transport, seek, modes, artwork).
    var isScriptable: Bool { self == .spotify || self == .music }

    var applicationName: String {
        switch self {
        case .spotify: "Spotify"
        case .music: "Music"
        default: Self.displayName(for: bundleIdentifier)
        }
    }

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    var applicationIcon: NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    private nonisolated(unsafe) static var names: [String: String] = [:]
    private static let namesLock = NSLock()

    /// The app's display name ("Google Chrome"), cached per bundle identifier.
    nonisolated static func displayName(for bundleIdentifier: String) -> String {
        namesLock.lock()
        defer { namesLock.unlock() }
        if let name = names[bundleIdentifier] { return name }
        var name = bundleIdentifier.split(separator: ".").last.map(String.init)?.capitalized ?? bundleIdentifier
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            let display = FileManager.default.displayName(atPath: url.path)
            name = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
        }
        names[bundleIdentifier] = name
        return name
    }
}
