import AppKit
import Observation

/// Deterministic arbitration order (higher wins). Mirrors the roadmap:
/// privacy › urgent › notification › user HUD › device › track change ›
/// passive media › ambient.
enum ActivityPriority: Int, Comparable, Sendable, CaseIterable {
    case ambient = 0
    case passiveMedia = 10
    /// A running timer beside the notch (more time-critical than music).
    case activeTimer = 12
    case trackChange = 20
    /// A timer / Pomodoro segment just finished.
    case timerCompletion = 25
    case deviceConnection = 30
    case userHUD = 40
    case notification = 50
    case urgent = 60
    case criticalPrivacy = 70

    static func < (lhs: ActivityPriority, rhs: ActivityPriority) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// How an activity wants to occupy the island.
enum ActivityPresentation: Sendable, Equatable {
    /// Beside the notch, at notch height (left / right "wings").
    case compact
    /// Temporary content below the notch (notification-sized).
    case peek
}

/// Level feedback (volume, brightness).
struct HUDContent: Equatable, Sendable {
    enum Kind: String, Sendable { case volume, displayBrightness, keyboardBrightness }
    let kind: Kind
    /// 0…1, or `nil` when the level can't be read (the HUD still shows the key).
    let level: Double?
    let isMuted: Bool

    var symbolName: String {
        switch kind {
        case .volume:
            guard !isMuted, let level, level > 0 else { return "speaker.slash.fill" }
            return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        case .displayBrightness:
            return (level ?? 1) < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .keyboardBrightness:
            return "keyboard"
        }
    }
}

/// Track shown by the Now Playing module.
struct NowPlayingContent: Equatable, Sendable {
    /// The app playing the media, identified by bundle identifier. Spotify
    /// and Music are scriptable; any other app is reached through the
    /// system-wide source only.
    struct Player: Hashable, Sendable, Codable {
        let bundleIdentifier: String
        init(bundleIdentifier: String) { self.bundleIdentifier = bundleIdentifier }
        static let spotify = Player(bundleIdentifier: "com.spotify.client")
        static let music = Player(bundleIdentifier: "com.apple.Music")
    }

    /// Where the track information came from (decides how commands are sent).
    enum Source: String, Equatable, Sendable {
        /// The player's own distributed notifications; commands via Apple Events.
        case playerNotifications
        /// System-wide Now Playing (MediaRemote adapter); commands via the adapter.
        case systemNowPlaying
    }

    enum ShuffleMode: Int, Equatable, Sendable { case off = 1, albums = 2, tracks = 3 }
    enum RepeatMode: Int, Equatable, Sendable { case off = 1, one = 2, all = 3 }

    let player: Player
    let title: String
    let artist: String?
    let album: String?
    let isPlaying: Bool
    /// Seconds.
    let duration: Double?
    let position: Double?
    let positionUpdatedAt: Date
    let trackIdentifier: String?
    var source: Source = .playerNotifications
    /// nil = the source doesn't report it (the control is then hidden).
    var shuffle: ShuffleMode?
    var repeatMode: RepeatMode?
    /// 1-based position in the player's queue, when reported.
    var queueIndex: Int?
    var queueCount: Int?
    /// The player refuses skipping (e.g. an advertisement).
    var prohibitsSkip = false

    /// What the source can do for this track. Views show only these
    /// controls — never a dead button.
    var capabilities: MediaCapabilities {
        let known = (duration ?? 0) > 0 && position != nil
        let scriptable = player == .spotify || player == .music
        switch source {
        case .systemNowPlaying:
            return MediaCapabilities(
                canPlayPause: true, canSkipNext: !prohibitsSkip, canSkipPrevious: !prohibitsSkip,
                canSeek: known, canSkipForward: known, canSkipBackward: known,
                canShuffle: shuffle != nil, canRepeat: repeatMode != nil,
                hasQueue: (queueCount ?? 0) > 1 && queueIndex != nil
            )
        case .playerNotifications:
            return MediaCapabilities(
                canPlayPause: scriptable, canSkipNext: scriptable, canSkipPrevious: scriptable,
                canSeek: scriptable && known, canSkipForward: scriptable && known, canSkipBackward: scriptable && known,
                canShuffle: scriptable && shuffle != nil, canRepeat: scriptable && repeatMode != nil,
                hasQueue: false
            )
        }
    }

    /// What the source can say about what plays next. A real Up Next list
    /// (and picking a future track) appears only for a source that reports
    /// the list reliably — none does today: MediaRemote reports only the
    /// position, Spotify's AppleScript has no queue, and Music's "current
    /// playlist" ignores Up Next and shuffle, so it would be wrong exactly
    /// when it matters.
    enum QueueCapability: Equatable, Sendable {
        case none
        /// "3 of 12".
        case positionOnly
        /// Upcoming items; `canSelect` = jumping to one is supported.
        case list(canSelect: Bool)
    }

    var queueCapability: QueueCapability {
        switch source {
        case .systemNowPlaying:
            return (queueCount ?? 0) > 1 && queueIndex != nil ? .positionOnly : .none
        case .playerNotifications:
            return .none
        }
    }

    /// Same song, even when two sources name it differently.
    func isSameTrack(as other: NowPlayingContent) -> Bool {
        guard player == other.player else { return false }
        if trackIdentifier == other.trackIdentifier { return true }
        return title == other.title && artist == other.artist
    }

    /// Elapsed time now, extrapolated while playing.
    func elapsed(at date: Date) -> Double? {
        guard let position else { return nil }
        let elapsed = isPlaying ? position + date.timeIntervalSince(positionUpdatedAt) : position
        return duration.map { min(elapsed, $0) } ?? elapsed
    }
}

/// Controls a media source offers for the current track.
struct MediaCapabilities: Equatable, Sendable {
    var canPlayPause = false
    var canSkipNext = false
    var canSkipPrevious = false
    var canSeek = false
    /// ±N seconds (a relative seek).
    var canSkipForward = false
    var canSkipBackward = false
    var canShuffle = false
    var canRepeat = false
    var hasQueue = false

    static let none = MediaCapabilities()
}

/// Staged response of the idle notch to the pointer.
enum IdleStage: Equatable, Sendable {
    /// Stage 1: the shell grows a few points ("the notch noticed me").
    case approach
    /// Stage 2: a tiny home affordance with glanceable info.
    case glance(HomeGlance)
}

/// Two glanceable facts for the idle affordance.
struct HomeGlance: Equatable, Sendable {
    var leadingSymbol: String
    var leadingText: String
    var trailingSymbol: String?
    var trailingText: String
}

/// Tabs of the user-opened dashboard.
enum DashboardTab: String, Sendable, CaseIterable, Identifiable {
    case home, calendar, today, timers, shelf, clipboard, stats, tools
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "Home"
        case .calendar: "Calendar"
        case .today: "Weather"
        case .timers: "Timers"
        case .shelf: "Shelf"
        case .clipboard: "Clipboard"
        case .stats: "Stats"
        case .tools: "Tools"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .calendar: "calendar"
        case .today: "cloud.sun"
        case .timers: "timer"
        case .shelf: "tray.full"
        case .clipboard: "doc.on.clipboard"
        case .stats: "gauge.with.dots.needle.33percent"
        case .tools: "eyedropper.halffull"
        }
    }
}

enum ActivityContent: Equatable, Sendable {
    case hud(HUDContent)
    case nowPlaying(NowPlayingContent)
    /// Power, device, privacy and Focus state changes.
    case status(StatusContent)
    /// User-opened panel (shelf, clipboard, today, timers).
    case dashboard(DashboardTab)
    /// A running / paused timer beside the notch.
    case timer(IslandTimer)
    /// Opt-in compact CPU / memory beside the notch.
    case stats(SystemStatsSample)
    /// Recognized text, a translation or dictation (user-invoked).
    case textResult(TextResult)
    /// Submitted through the activity API (agents, other tools).
    case external(ExternalActivity)
    /// The idle notch noticed the pointer (stage 1 approach, stage 2 glance).
    case idle(IdleStage)
    /// A notification with its full presentation state (see
    /// `NotificationPresentationModel`).
    case notification(NotificationPresentationModel)
}

/// One thing that wants to be on the island.
struct IslandActivity: Identifiable, Equatable, Sendable {
    /// Stable per source: submitting the same id again updates (coalesces).
    let id: String
    var priority: ActivityPriority
    var presentation: ActivityPresentation
    var content: ActivityContent
    /// `nil` = until ended.
    var expiresAt: Date?
    /// Arbitration tie-break: the most recently updated wins.
    var updatedAt: Date
    /// Arbitration semantics beyond priority (defaults per priority).
    var policy: ActivityPolicy

    init(id: String, priority: ActivityPriority, presentation: ActivityPresentation, content: ActivityContent,
         expiresAt: Date?, updatedAt: Date, policy: ActivityPolicy? = nil) {
        self.id = id
        self.priority = priority
        self.presentation = presentation
        self.content = content
        self.expiresAt = expiresAt
        self.updatedAt = updatedAt
        self.policy = policy ?? .standard(for: priority)
    }
}

/// Owns every live activity — notifications included — and decides which
/// one the island shows. Deterministic: the same set of activities, locks
/// and clock always gives the same winner.
///
/// - **Order:** priority, then recency (`updatedAt`).
/// - **Policy:** the shown activity may refuse a takeover
///   (`ActivityPolicy.allowsTakeover`), e.g. while the user scrubs music or
///   works in a dashboard. Refused arrivals stay live and *wait*; they take
///   over when the interaction ends.
/// - **Coalescing:** submitting an existing id replaces it (`refresh` also
///   moves it forward among equals; `keepPosition` doesn't).
/// - **Restoration:** a covered activity comes back when the cover ends,
///   unless its policy discards it when covered.
/// - **TTL:** activities with `expiresAt` end on their own; one scheduled
///   work item for the earliest expiry, nothing when idle.
@MainActor
@Observable
final class ActivityEngine {
    /// The activity currently shown, if any.
    private(set) var displayed: IslandActivity?

    @ObservationIgnored private(set) var activities: [String: IslandActivity] = [:]
    @ObservationIgnored private let scheduler: PresentationScheduling
    @ObservationIgnored private var expiryWork: ScheduledWork?
    /// Called synchronously after every change to the set of activities
    /// (submit, end, expiry), so observers can follow background ones too.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Activities the user is interacting with (their interaction lock applies).
    @ObservationIgnored private(set) var interacting: Set<String> = []

    init(scheduler: PresentationScheduling) {
        self.scheduler = scheduler
    }

    #if DEBUG
    /// While set, only ids it admits can be submitted (the demo tour keeps
    /// real activities, such as a calendar heads-up, off a recording).
    @ObservationIgnored var admits: ((String) -> Bool)?
    #endif

    var now: Date { scheduler.now }

    /// Adds or updates an activity. `duration` sets a TTL from now.
    func submit(
        id: String, priority: ActivityPriority, presentation: ActivityPresentation,
        content: ActivityContent, duration: TimeInterval? = nil, policy: ActivityPolicy? = nil
    ) {
        #if DEBUG
        if let admits, !admits(id) { return }
        #endif
        let now = scheduler.now
        let policy = policy ?? .standard(for: priority)
        let existing = activities[id]
        let updatedAt = policy.coalescing == .keepPosition ? (existing?.updatedAt ?? now) : now
        let expiresAt = policy.dismissal == .userOrSource ? nil : duration.map { now.addingTimeInterval($0) }
        activities[id] = IslandActivity(
            id: id, priority: priority, presentation: presentation, content: content,
            expiresAt: expiresAt, updatedAt: updatedAt, policy: policy
        )
        arbitrate()
    }

    /// The user started / stopped interacting with an activity (scrubbing,
    /// an open dashboard, a hovered notification). Its interaction lock
    /// applies while set; releasing lets waiting activities through.
    func setInteracting(_ id: String, _ active: Bool) {
        let changed = active ? interacting.insert(id).inserted : interacting.remove(id) != nil
        if changed { arbitrate() }
    }

    /// Would an activity at `priority` be shown if submitted now?
    func wouldDisplay(priority: ActivityPriority) -> Bool {
        guard let displayed else { return true }
        return displayed.policy.allowsTakeover(by: priority, interacting: interacting.contains(displayed.id))
    }

    /// Live activities that are waiting for the shown one to allow them in.
    var waiting: [IslandActivity] {
        guard let displayed else { return [] }
        return activities.values.filter { $0.id != displayed.id && ($0.priority, $0.updatedAt) > (displayed.priority, displayed.updatedAt) }
    }

    func end(_ id: String) {
        guard activities.removeValue(forKey: id) != nil else { return }
        arbitrate()
    }

    func activity(_ id: String) -> IslandActivity? { activities[id] }

    /// Best live activity matching `predicate` (same ordering as `displayed`).
    func best(where predicate: (IslandActivity) -> Bool) -> IslandActivity? {
        activities.values.filter(predicate).max { ($0.priority, $0.updatedAt) < ($1.priority, $1.updatedAt) }
    }

    /// Picks the winner, drops expired activities, schedules the next expiry.
    private func arbitrate() {
        let now = scheduler.now
        activities = activities.filter { $0.value.expiresAt.map { $0 > now } ?? true }
        interacting.formIntersection(activities.keys)

        let winner = Self.winner(among: Array(activities.values), current: displayed.flatMap { activities[$0.id] },
                                 interacting: interacting)
        // Covered and not worth restoring: it ends now.
        if let previous = displayed, let winner, previous.id != winner.id,
           let live = activities[previous.id], live.policy.restoration == .discardWhenCovered {
            activities.removeValue(forKey: previous.id)
        }
        if winner != displayed { displayed = winner }

        expiryWork?.cancel()
        expiryWork = nil
        if let next = activities.values.compactMap(\.expiresAt).min() {
            expiryWork = scheduler.schedule(after: max(0, next.timeIntervalSince(now))) { [weak self] in
                self?.expiryWork = nil
                self?.arbitrate()
            }
        }
        onChange?()
    }

    /// The deterministic arbitration rule (pure, tested directly).
    ///
    /// 1. Order candidates by (priority, recency).
    /// 2. If the current activity is live, the best candidate that its
    ///    policy lets in takes over; if none is allowed, it stays.
    /// 3. Otherwise the best candidate wins.
    nonisolated static func winner(among candidates: [IslandActivity], current: IslandActivity?,
                       interacting: Set<String>) -> IslandActivity? {
        let ordered = candidates.sorted { ($0.priority, $0.updatedAt) > ($1.priority, $1.updatedAt) }
        guard let current else { return ordered.first }
        let locked = interacting.contains(current.id)
        for candidate in ordered {
            if candidate.id == current.id { return current }
            if (candidate.priority, candidate.updatedAt) > (current.priority, current.updatedAt),
               current.policy.allowsTakeover(by: candidate.priority, interacting: locked) {
                return candidate
            }
        }
        return current
    }
}
