import AppKit
import Observation

/// Parses the player-state distributed notifications Spotify and Music post
/// on every play / pause / track change. Pure, so it is unit-tested.
///
/// - Spotify `com.spotify.client.PlaybackStateChanged`: `Name`, `Artist`,
///   `Album`, `Duration` (ms), `Playback Position` (s), `Player State`,
///   `Track ID`.
/// - Music `com.apple.Music.playerInfo`: `Name`, `Artist`, `Album`,
///   `Total Time` (ms), `Player State`, `PersistentID`. No position.
enum NowPlayingPayload {
    static let spotifyNotification = Notification.Name("com.spotify.client.PlaybackStateChanged")
    static let musicNotification = Notification.Name("com.apple.Music.playerInfo")

    enum Event: Equatable, Sendable {
        case playing(NowPlayingContent)
        case paused(NowPlayingContent)
        case stopped(NowPlayingContent.Player)
    }

    static func parse(player: NowPlayingContent.Player, userInfo: [AnyHashable: Any], receivedAt: Date) -> Event? {
        guard let state = userInfo["Player State"] as? String else { return nil }
        if state == "Stopped" { return .stopped(player) }
        guard let title = (userInfo["Name"] as? String).flatMap(nonEmpty) else { return nil }

        let durationMs: Double? = player == .spotify ? number(userInfo["Duration"]) : number(userInfo["Total Time"])
        let identifier: String? = player == .spotify
            ? userInfo["Track ID"] as? String
            : number(userInfo["PersistentID"]).map { String(Int64($0)) } ?? userInfo["PersistentID"] as? String
        let content = NowPlayingContent(
            player: player,
            title: title,
            artist: (userInfo["Artist"] as? String).flatMap(nonEmpty),
            album: (userInfo["Album"] as? String).flatMap(nonEmpty),
            isPlaying: state == "Playing",
            duration: durationMs.map { $0 / 1000 },
            position: number(userInfo["Playback Position"]),
            positionUpdatedAt: receivedAt,
            trackIdentifier: identifier ?? "\(title)|\(userInfo["Artist"] as? String ?? "")"
        )
        return state == "Playing" ? .playing(content) : .paused(content)
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: number.doubleValue
        case let string as String: Double(string)
        default: nil
        }
    }
}

/// Turns player events into island activities and executes the user's
/// media commands:
///
/// - new track while playing → a short *peek* (`trackChange`, 4 s) and a
///   persistent compact activity (`passiveMedia`) while playing;
/// - pause → the compact activity stays for a short grace period, then
///   ends (not while the user is engaged with the panel);
/// - stop / quit → ends immediately;
/// - swipe up on the compact activity → hidden until the next track.
///
/// Sources: the system-wide adapter (any app) is preferred; the Spotify /
/// Music notifications carry on alone when it is off, missing, or hasn't
/// reported anything yet. Once the adapter delivers, player notifications
/// are ignored (the adapter reports the same players with more detail).
///
/// Commands go to whichever source reported the track (the adapter, or
/// Apple Events for Spotify / Music) and are applied optimistically, so
/// the UI responds at once; the source then confirms the state.
///
/// Track titles are shown on screen only; they are never logged or stored.
@MainActor
@Observable
final class NowPlayingModule {
    static let compactID = "media.nowPlaying"
    static let peekID = "media.trackPeek"
    static let peekDuration: TimeInterval = 4
    static let pausedGrace: TimeInterval = 6

    @ObservationIgnored private let engine: ActivityEngine
    @ObservationIgnored var isEnabled: () -> Bool = { true }
    @ObservationIgnored var showsTrackPeek: () -> Bool = { true }
    @ObservationIgnored var artwork: NowPlayingArtworkProvider?
    /// Sends commands / queries to players. Replaced in tests.
    @ObservationIgnored var transport: NowPlayingTransport = AppleScriptTransport()
    /// System-wide source (nil = not bundled).
    @ObservationIgnored var systemSource: MediaRemoteAdapterSource?
    @ObservationIgnored var prefersSystemSource: () -> Bool = { true }
    /// A different track (or none) is now current.
    @ObservationIgnored var onTrackChange: ((NowPlayingContent?) -> Void)?
    /// Seconds for the skip-back / skip-forward controls.
    static let skipInterval: Double = 10
    #if DEBUG
    /// Demo tracks: live sources must not replace them.
    @ObservationIgnored var ignoresSources = false
    #endif
    @ObservationIgnored var now: () -> Date = Date.init

    private(set) var current: NowPlayingContent?
    /// Apple Events access to the current player (nil = not checked yet).
    private(set) var access: AutomationAccess?

    @ObservationIgnored private var playerSources: [PlayerNotificationSource] = []
    @ObservationIgnored private var dismissedTrack: String?
    @ObservationIgnored private var isEngaged = false

    init(engine: ActivityEngine) {
        self.engine = engine
    }

    func start() {
        if playerSources.isEmpty {
            playerSources = [.spotify(), .appleMusic()]
            for source in playerSources {
                source.onEvent = { [weak self] event in self?.handle(event) }
                source.start()
            }
        }
        updateSystemSource()
    }

    func stop() {
        playerSources.forEach { $0.stop() }
        playerSources = []
        systemSource?.stop()
        clear()
    }

    /// Starts or stops the system-wide source to match the setting.
    func updateSystemSource() {
        guard let systemSource else { return }
        if prefersSystemSource(), !playerSources.isEmpty {
            systemSource.onEvent = { [weak self] event in self?.handleSystem(event) }
            systemSource.onArtwork = { [weak self] data, identifier in
                #if DEBUG
                if self?.ignoresSources == true { return }
                #endif
                self?.artwork?.provide(data, for: identifier)
            }
            systemSource.start()
        } else {
            let wasShowing = current?.source == .systemNowPlaying
            systemSource.stop()
            if wasShowing { clear() }
        }
    }

    /// The adapter is running and has proven itself: it owns the state.
    private var systemSourceIsAuthoritative: Bool {
        systemSource?.isRunning == true && systemSource?.isDelivering == true
    }

    /// An event from the system-wide source.
    func handleSystem(_ event: NowPlayingPayload.Event) {
        #if DEBUG
        if ignoresSources { return }
        #endif
        // "Nothing playing" from the adapter only clears what it reported.
        if case .stopped = event, current?.source != .systemNowPlaying { return }
        apply(event)
    }

    func clear() {
        if current != nil { onTrackChange?(nil) }
        current = nil
        engine.end(Self.compactID)
        engine.end(Self.peekID)
    }

    // MARK: - Player events

    #if DEBUG
    /// Demo tracks bypass source arbitration.
    func handleDemo(_ event: NowPlayingPayload.Event) { apply(event) }
    #endif

    /// An event from a player's own notifications.
    func handle(_ event: NowPlayingPayload.Event) {
        if systemSourceIsAuthoritative { return }
        apply(event)
    }

    private func apply(_ event: NowPlayingPayload.Event) {
        guard isEnabled() else {
            clear()
            return
        }
        switch event {
        case .playing(let content):
            let isNewTrack = current.map { !$0.isSameTrack(as: content) } ?? true
            if isNewTrack { dismissedTrack = nil }
            if current?.player != content.player { access = nil }
            // Music doesn't report a position: keep our extrapolation for the same track.
            var merged = content.position == nil && !isNewTrack ? content.with(position: current?.elapsed(at: now()), at: now()) : content
            merged = merged.keepingModes(of: isNewTrack ? nil : current)
            current = merged
            guard dismissedTrack != merged.trackIdentifier else { return }
            publishCompact()
            if isNewTrack, showsTrackPeek(), !isEngaged {
                engine.submit(id: Self.peekID, priority: .trackChange, presentation: .peek,
                              content: .nowPlaying(merged), duration: Self.peekDuration)
            } else if engine.activity(Self.peekID) != nil {
                engine.submit(id: Self.peekID, priority: .trackChange, presentation: .peek,
                              content: .nowPlaying(merged), duration: Self.peekDuration)
            }
            if !isNewTrack { artwork?.adopt(merged) }
            if isNewTrack {
                onTrackChange?(merged)
                if merged.source == .systemNowPlaying {
                    artwork?.expect(merged)
                } else {
                    artwork?.requestArtwork(for: merged)
                }
                refreshPlayerState()
            }
        case .paused(let content):
            // Only the player we are showing may pause it away.
            guard current == nil || current?.player == content.player else { return }
            let sameTrack = current.map { $0.isSameTrack(as: content) } ?? false
            if !sameTrack, content.source == .systemNowPlaying { artwork?.expect(content) }
            if sameTrack { artwork?.adopt(content) }
            let positioned = content.position == nil && sameTrack ? content.with(position: current?.elapsed(at: now()), at: now()) : content
            current = positioned.keepingModes(of: sameTrack ? current : nil)
            engine.end(Self.peekID)
            guard dismissedTrack != content.trackIdentifier else { return }
            publishCompact()
        case .stopped(let player):
            guard current?.player == player else { return }
            clear()
        }
    }

    /// Compact activity: persistent while playing or engaged, otherwise a
    /// short grace period after pausing.
    private func publishCompact() {
        guard let current else { return }
        engine.submit(id: Self.compactID, priority: .passiveMedia, presentation: .compact,
                      content: .nowPlaying(current),
                      duration: current.isPlaying || isEngaged ? nil : Self.pausedGrace)
    }

    /// The pointer is on the media UI (hovered / expanded / scrubbing): a
    /// paused track must not time out under the user's hand.
    func setEngaged(_ engaged: Bool) {
        guard engaged != isEngaged else { return }
        isEngaged = engaged
        if engaged { refreshPlayerState() }
        if current != nil, engine.activity(Self.compactID) != nil { publishCompact() }
    }

    /// Swipe up on the compact activity: hide until the next track.
    func dismissCurrentTrack() {
        dismissedTrack = current?.trackIdentifier
        engine.end(Self.compactID)
        engine.end(Self.peekID)
    }

    // MARK: - Commands

    /// What the current track's source can do right now. Views show only
    /// these controls.
    var capabilities: MediaCapabilities {
        guard let current else { return .none }
        if current.source == .playerNotifications, access == .denied { return .none }
        if current.source == .systemNowPlaying, systemSource?.isRunning != true { return .none }
        return current.capabilities
    }

    var canSeek: Bool { capabilities.canSeek }

    var canControl: Bool { capabilities.canPlayPause }

    func togglePlayPause() {
        guard let current, capabilities.canPlayPause else { return }
        perform(.playPause)
        self.current = current.with(position: current.elapsed(at: now()), at: now()).with(isPlaying: !current.isPlaying)
        publishCompact()
    }

    func next() {
        guard capabilities.canSkipNext else { return }
        perform(.next)
    }

    func previous() {
        guard capabilities.canSkipPrevious else { return }
        perform(.previous)
    }

    /// Seeks to `fraction` of the track (0…1). Applied optimistically.
    func seek(toFraction fraction: Double) {
        guard canSeek, let current, let duration = current.duration else { return }
        let target = max(0, min(duration, fraction * duration))
        perform(.seek(target))
        self.current = current.with(position: target, at: now())
        publishCompact()
    }

    /// Relative seek (the ±10 s controls, gestures, accessibility).
    func step(by seconds: Double) {
        guard let current, let duration = current.duration, duration > 0,
              let elapsed = current.elapsed(at: now()) else { return }
        seek(toFraction: (elapsed + seconds) / duration)
    }

    func skipForward() {
        guard capabilities.canSkipForward else { return }
        step(by: Self.skipInterval)
    }

    func skipBackward() {
        guard capabilities.canSkipBackward else { return }
        step(by: -Self.skipInterval)
    }

    /// Off ↔ on (tracks).
    func toggleShuffle() {
        guard capabilities.canShuffle, var current else { return }
        let mode: NowPlayingContent.ShuffleMode = current.shuffle == .off ? .tracks : .off
        perform(.shuffle(mode))
        current.shuffle = mode
        self.current = current
        publishCompact()
    }

    /// Off → all → one → off (Spotify's AppleScript knows only on / off).
    func cycleRepeat() {
        guard capabilities.canRepeat, var current else { return }
        let onOffOnly = current.source == .playerNotifications && current.player == .spotify
        let mode: NowPlayingContent.RepeatMode = switch current.repeatMode {
        case .off?: .all
        case .all?: onOffOnly ? .off : .one
        default: .off
        }
        perform(.repeatMode(mode))
        current.repeatMode = mode
        self.current = current
        publishCompact()
    }

    /// Routes a command to the source that reported the track.
    private func perform(_ command: MediaCommand) {
        guard let current else { return }
        if current.source == .systemNowPlaying, let systemSource {
            systemSource.perform(command) { _ in }
            return
        }
        let player = current.player
        let done: @MainActor (Bool) -> Void = { [weak self] ok in self?.commandFinished(ok) }
        switch command {
        case .playPause: transport.send(.playPause, to: player, completion: done)
        case .next: transport.send(.next, to: player, completion: done)
        case .previous: transport.send(.previous, to: player, completion: done)
        case .seek(let seconds): transport.seek(player, to: seconds, completion: done)
        case .shuffle(let mode): transport.setShuffle(mode, for: player, completion: done)
        case .repeatMode(let mode): transport.setRepeat(mode, for: player, completion: done)
        }
    }

    private func commandFinished(_ ok: Bool) {
        // A failed Apple Event usually means access was denied: re-check.
        if !ok { refreshPlayerState() }
    }

    /// Re-reads access (no prompt) and, if granted, the exact position and
    /// shuffle / repeat. Only for scriptable players reported by their own
    /// notifications; the system source reports all of this itself.
    func refreshPlayerState() {
        guard let current, current.source == .playerNotifications, current.player.isScriptable else { return }
        let player = current.player
        transport.checkAccess(player) { [weak self] access in
            guard let self, self.current?.player == player else { return }
            self.access = access
            guard access == .granted else { return }
            self.transport.position(of: player) { [weak self] position in
                guard let self, let position, let current = self.current, current.player == player else { return }
                self.current = current.with(position: position, at: self.now())
                self.publishCompact()
            }
            self.transport.modes(of: player) { [weak self] shuffle, repeatMode in
                guard let self, var current = self.current, current.player == player,
                      shuffle != nil || repeatMode != nil else { return }
                current.shuffle = shuffle
                current.repeatMode = repeatMode
                self.current = current
                self.publishCompact()
            }
        }
    }
}

extension NowPlayingContent {
    func with(position: Double?, at date: Date) -> NowPlayingContent {
        NowPlayingContent(player: player, title: title, artist: artist, album: album, isPlaying: isPlaying,
                          duration: duration, position: position, positionUpdatedAt: date, trackIdentifier: trackIdentifier,
                          source: source, shuffle: shuffle, repeatMode: repeatMode, queueIndex: queueIndex,
                          queueCount: queueCount, prohibitsSkip: prohibitsSkip)
    }

    func with(isPlaying: Bool) -> NowPlayingContent {
        NowPlayingContent(player: player, title: title, artist: artist, album: album, isPlaying: isPlaying,
                          duration: duration, position: position, positionUpdatedAt: positionUpdatedAt, trackIdentifier: trackIdentifier,
                          source: source, shuffle: shuffle, repeatMode: repeatMode, queueIndex: queueIndex,
                          queueCount: queueCount, prohibitsSkip: prohibitsSkip)
    }

    /// Player notifications don't carry shuffle / repeat: keep the modes
    /// last read for the same track instead of hiding the controls.
    func keepingModes(of previous: NowPlayingContent?) -> NowPlayingContent {
        guard let previous, source == .playerNotifications else { return self }
        var copy = self
        copy.shuffle = shuffle ?? previous.shuffle
        copy.repeatMode = repeatMode ?? previous.repeatMode
        return copy
    }
}
