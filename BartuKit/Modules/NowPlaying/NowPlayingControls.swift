import AppKit
import CoreServices
import Observation

/// Automation (Apple Events) access to one player.
///
/// The permission is requested lazily: only a user click on a media
/// control may trigger the system prompt. Background work (artwork) runs
/// only if access was already granted.
enum AutomationAccess: Equatable, Sendable {
    case granted, notDetermined, denied, playerNotRunning

    /// Must not run on the main thread (it can block on the target).
    static func check(_ bundleIdentifier: String, askUserIfNeeded: Bool) -> AutomationAccess {
        var target = AEAddressDesc()
        let status: OSStatus = bundleIdentifier.withCString { pointer in
            guard AECreateDesc(typeApplicationBundleID, pointer, strlen(pointer), &target) == noErr else { return OSStatus(procNotFound) }
            defer { AEDisposeDesc(&target) }
            return AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, askUserIfNeeded)
        }
        switch Int(status) {
        case Int(noErr): return .granted
        case -1744: return .notDetermined // errAEEventWouldRequireUserConsent
        case -1743: return .denied // errAEEventNotPermitted
        default: return .playerNotRunning
        }
    }
}

/// Transport controls and artwork through each player's AppleScript
/// dictionary, run with `osascript` off the main thread so a pending
/// permission prompt never blocks the UI.
enum NowPlayingScript {
    enum Command: String, Sendable { case playPause = "playpause", next = "next track", previous = "previous track" }

    static func send(_ command: Command, to player: NowPlayingContent.Player, completion: @escaping @Sendable (Bool) -> Void) {
        run("tell application \"\(player.applicationName)\" to \(command.rawValue)") { completion($0 != nil) }
    }

    /// Both Spotify and Music expose a settable `player position` (seconds).
    static func seek(_ player: NowPlayingContent.Player, to seconds: Double, completion: @escaping @Sendable (Bool) -> Void) {
        // Script source always uses "." as the decimal separator.
        let value = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), seconds)
        run("tell application \"\(player.applicationName)\" to set player position to \(value)") { completion($0 != nil) }
    }

    /// Shuffle / repeat as each player's dictionary names them. Spotify's
    /// `repeating` is a boolean (maps to repeat-all).
    static func modes(of player: NowPlayingContent.Player,
                      completion: @escaping @Sendable (NowPlayingContent.ShuffleMode?, NowPlayingContent.RepeatMode?) -> Void) {
        let query = player == .spotify ? "get {shuffling, repeating}" : "get {shuffle enabled, song repeat}"
        run("tell application \"\(player.applicationName)\" to \(query)") { output in
            guard let parts = output?.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }), parts.count == 2 else {
                return completion(nil, nil)
            }
            let shuffle: NowPlayingContent.ShuffleMode = parts[0] == "true" ? .tracks : .off
            let repeatMode: NowPlayingContent.RepeatMode? = switch parts[1] {
            case "true", "all": .all
            case "one": .one
            case "false", "off": .off
            default: nil
            }
            completion(shuffle, repeatMode)
        }
    }

    static func setShuffle(_ mode: NowPlayingContent.ShuffleMode, for player: NowPlayingContent.Player,
                           completion: @escaping @Sendable (Bool) -> Void) {
        let on = mode == .off ? "false" : "true"
        let property = player == .spotify ? "shuffling" : "shuffle enabled"
        run("tell application \"\(player.applicationName)\" to set \(property) to \(on)") { completion($0 != nil) }
    }

    static func setRepeat(_ mode: NowPlayingContent.RepeatMode, for player: NowPlayingContent.Player,
                          completion: @escaping @Sendable (Bool) -> Void) {
        let statement = if player == .spotify {
            "set repeating to \(mode == .off ? "false" : "true")"
        } else {
            "set song repeat to \(mode == .off ? "off" : mode == .one ? "one" : "all")"
        }
        run("tell application \"\(player.applicationName)\" to \(statement)") { completion($0 != nil) }
    }

    static func position(of player: NowPlayingContent.Player, completion: @escaping @Sendable (Double?) -> Void) {
        run("tell application \"\(player.applicationName)\" to get player position") { output in
            completion(output.flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) })
        }
    }

    /// Runs `source`; the completion receives stdout (nil on failure) on a background queue.
    static func run(_ source: String, completion: @escaping @Sendable (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { return completion(nil) }
                completion(String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines))
            } catch {
                completion(nil)
            }
        }
    }
}

/// Media commands and queries; `AppleScriptTransport` in the app, a fake in tests.
@MainActor
protocol NowPlayingTransport {
    func send(_ command: NowPlayingScript.Command, to player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void)
    func seek(_ player: NowPlayingContent.Player, to seconds: Double, completion: @escaping @MainActor (Bool) -> Void)
    func position(of player: NowPlayingContent.Player, completion: @escaping @MainActor (Double?) -> Void)
    func checkAccess(_ player: NowPlayingContent.Player, completion: @escaping @MainActor (AutomationAccess) -> Void)
    func modes(of player: NowPlayingContent.Player,
               completion: @escaping @MainActor (NowPlayingContent.ShuffleMode?, NowPlayingContent.RepeatMode?) -> Void)
    func setShuffle(_ mode: NowPlayingContent.ShuffleMode, for player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void)
    func setRepeat(_ mode: NowPlayingContent.RepeatMode, for player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void)
}

extension NowPlayingTransport {
    /// Transports without shuffle / repeat report neither (controls stay hidden).
    func modes(of player: NowPlayingContent.Player,
               completion: @escaping @MainActor (NowPlayingContent.ShuffleMode?, NowPlayingContent.RepeatMode?) -> Void) {
        completion(nil, nil)
    }

    func setShuffle(_ mode: NowPlayingContent.ShuffleMode, for player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void) {
        completion(false)
    }

    func setRepeat(_ mode: NowPlayingContent.RepeatMode, for player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void) {
        completion(false)
    }
}

struct AppleScriptTransport: NowPlayingTransport {
    func send(_ command: NowPlayingScript.Command, to player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void) {
        NowPlayingScript.send(command, to: player) { ok in Task { @MainActor in completion(ok) } }
    }

    func seek(_ player: NowPlayingContent.Player, to seconds: Double, completion: @escaping @MainActor (Bool) -> Void) {
        NowPlayingScript.seek(player, to: seconds) { ok in Task { @MainActor in completion(ok) } }
    }

    func position(of player: NowPlayingContent.Player, completion: @escaping @MainActor (Double?) -> Void) {
        NowPlayingScript.position(of: player) { value in Task { @MainActor in completion(value) } }
    }

    func modes(of player: NowPlayingContent.Player,
               completion: @escaping @MainActor (NowPlayingContent.ShuffleMode?, NowPlayingContent.RepeatMode?) -> Void) {
        NowPlayingScript.modes(of: player) { shuffle, repeatMode in Task { @MainActor in completion(shuffle, repeatMode) } }
    }

    func setShuffle(_ mode: NowPlayingContent.ShuffleMode, for player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void) {
        NowPlayingScript.setShuffle(mode, for: player) { ok in Task { @MainActor in completion(ok) } }
    }

    func setRepeat(_ mode: NowPlayingContent.RepeatMode, for player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void) {
        NowPlayingScript.setRepeat(mode, for: player) { ok in Task { @MainActor in completion(ok) } }
    }

    func checkAccess(_ player: NowPlayingContent.Player, completion: @escaping @MainActor (AutomationAccess) -> Void) {
        let bundleIdentifier = player.bundleIdentifier
        DispatchQueue.global(qos: .utility).async {
            let access = AutomationAccess.check(bundleIdentifier, askUserIfNeeded: false)
            Task { @MainActor in completion(access) }
        }
    }
}

/// Album artwork for the current track, fetched only when Automation access
/// to the player was already granted (never prompts). Falls back to the
/// player's app icon.
///
/// - Spotify: `artwork url` (Spotify's CDN) downloaded with an ephemeral
///   session — the same request Spotify itself makes; nothing else is sent.
/// - Music: `raw data of artwork 1`, written to a temporary file by the
///   script, read, deleted. Stays on the Mac.
@MainActor
@Observable
final class NowPlayingArtworkProvider {
    private(set) var trackIdentifier: String?
    private(set) var image: NSImage? {
        didSet { accent = image.flatMap(ArtworkPalette.accent(of:)) }
    }
    /// A legible-on-black colour from the artwork (Accent / Glow appearances).
    private(set) var accent: NSColor?

    @ObservationIgnored private var generation = 0

    /// The song the image belongs to, independent of identifier changes
    /// ("title|artist" first, the content-item id later).
    private(set) var songKey: String?

    func image(for content: NowPlayingContent) -> NSImage? {
        guard image != nil else { return nil }
        if content.trackIdentifier == trackIdentifier { return image }
        return songKey != nil && Self.songKey(content) == songKey ? image : nil
    }

    nonisolated static func songKey(_ content: NowPlayingContent) -> String {
        "\(content.player.bundleIdentifier)\u{1F}\(content.title)\u{1F}\(content.artist ?? "")"
    }

    #if DEBUG
    /// Synthetic artwork for visual tests.
    func setDebugArtwork(_ image: NSImage?, for content: NowPlayingContent) {
        generation += 1
        trackIdentifier = content.trackIdentifier
        songKey = Self.songKey(content)
        self.image = image
    }
    #endif

    /// Artwork delivered by the system-wide source (no Apple Events).
    func expect(_ content: NowPlayingContent) {
        guard content.trackIdentifier != trackIdentifier else { return }
        // Same song under a new identifier: keep its artwork.
        if Self.songKey(content) == songKey { return adopt(content) }
        generation += 1
        trackIdentifier = content.trackIdentifier
        songKey = Self.songKey(content)
        image = nil
    }

    /// The same song got a new identifier (MediaRemote reports "title|artist"
    /// first, the real content-item id later; browsers re-key when metadata
    /// settles). Keep its artwork: it's only fetched once per song.
    func adopt(_ content: NowPlayingContent) {
        guard let identifier = content.trackIdentifier, identifier != trackIdentifier else { return }
        trackIdentifier = identifier
        songKey = Self.songKey(content)
    }

    func provide(_ data: Data, for trackIdentifier: String) {
        guard trackIdentifier == self.trackIdentifier else { return }
        generation += 1
        image = NSImage(data: data)
    }

    /// Artwork for a song, accepted when it is the song on screen — by
    /// identifier or, when the identifier changed meanwhile, by song.
    func provide(_ data: Data, for content: NowPlayingContent) {
        guard content.trackIdentifier == trackIdentifier || Self.songKey(content) == songKey,
              let image = NSImage(data: data) else { return }
        generation += 1
        if let identifier = content.trackIdentifier { trackIdentifier = identifier }
        songKey = Self.songKey(content)
        self.image = image
    }

    func requestArtwork(for content: NowPlayingContent) {
        generation += 1
        let generation = generation
        trackIdentifier = content.trackIdentifier
        songKey = Self.songKey(content)
        image = nil
        let player = content.player
        guard player.isScriptable else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard AutomationAccess.check(player.bundleIdentifier, askUserIfNeeded: false) == .granted else { return }
            Self.fetch(player) { [weak self] data in
                guard let data, let image = NSImage(data: data) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.generation == generation else { return }
                    self.image = image
                }
            }
        }
    }

    nonisolated private static func fetch(_ player: NowPlayingContent.Player, completion: @escaping @Sendable (Data?) -> Void) {
        switch player {
        case .spotify:
            NowPlayingScript.run("tell application \"Spotify\" to get artwork url of current track") { output in
                guard let output, let url = URL(string: output), url.scheme == "https" else { return completion(nil) }
                let session = URLSession(configuration: .ephemeral)
                session.dataTask(with: url) { data, response, _ in
                    let ok = (response as? HTTPURLResponse)?.statusCode == 200
                    completion(ok ? data : nil)
                    session.finishTasksAndInvalidate()
                }.resume()
            }
        default:
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("nn-artwork-\(UUID().uuidString)")
            let script = """
            tell application "Music"
                if (count of artworks of current track) is 0 then error "none"
                set artData to raw data of artwork 1 of current track
            end tell
            set f to open for access (POSIX file "\(file.path)") with write permission
            try
                write artData to f
            end try
            close access f
            """
            NowPlayingScript.run(script) { output in
                defer { try? FileManager.default.removeItem(at: file) }
                completion(output == nil ? nil : try? Data(contentsOf: file))
            }
        }
    }
}
