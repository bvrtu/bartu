import Foundation
import Observation

/// Time-synced lyrics for one track.
struct SyncedLyrics: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        /// Seconds from the start of the track.
        let time: Double
        let text: String
    }

    let lines: [Line]
    /// Where they came from, shown next to the lyrics.
    let provider: String

    /// The line being sung at `elapsed` (nil before the first line and in
    /// instrumental gaps, which LRC marks with empty lines).
    func line(at elapsed: Double) -> Line? {
        guard let index = lines.lastIndex(where: { $0.time <= elapsed }) else { return nil }
        return lines[index].text.isEmpty ? nil : lines[index]
    }
}

/// LRC (`[mm:ss.xx] text`) parser. Pure, unit-tested.
enum LRCParser {
    static func parse(_ source: String) -> [SyncedLyrics.Line] {
        var lines: [SyncedLyrics.Line] = []
        for raw in source.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw)
            var times: [Double] = []
            // A line can carry several timestamps: "[00:12.00][01:30.00] text".
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                guard let time = seconds(tag) else { break }
                times.append(time)
                rest = rest[rest.index(after: close)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            lines += times.map { SyncedLyrics.Line(time: $0, text: text) }
        }
        return lines.sorted { $0.time < $1.time }
    }

    private static func seconds(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2, let minutes = Double(parts[0]),
              let seconds = Double(parts[1].replacingOccurrences(of: ",", with: ".")) else { return nil }
        return minutes * 60 + seconds
    }
}

/// A synced-lyrics service. Network providers must be disclosed in
/// Settings before use; none is contacted unless the user turns lyrics on.
protocol LyricsProvider: Sendable {
    var name: String { get }
    func lyrics(title: String, artist: String, album: String?, duration: Double?) async -> SyncedLyrics?
}

/// Which kind of build is running. Shipping = every non-DEBUG build.
enum BuildChannel: Sendable {
    case development, shipping

    static var current: BuildChannel {
        #if DEBUG
        .development
        #else
        .shipping
        #endif
    }
}

/// Which lyrics sources a build may use (docs/LYRICS_PROVIDER_POLICY.md).
///
/// Shipping builds have **no** lyrics source: no remote provider is
/// licensed for commercial use, and Bartu has no local/embedded lyrics
/// source. The lyrics setting and UI are hidden there. Development builds
/// may use LRCLIB to work on the lyrics UI; that code is not even compiled
/// into non-DEBUG builds, so a configuration mistake can't enable it.
enum LyricsProviderAvailability {
    static func remoteProvider(for channel: BuildChannel) -> LyricsProvider? {
        switch channel {
        case .shipping:
            return nil
        case .development:
            #if DEBUG
            return LRCLibDevelopmentProvider()
            #else
            return nil
            #endif
        }
    }

    /// Any usable lyrics source (remote or local) exists for this build.
    static func hasSource(for channel: BuildChannel) -> Bool {
        remoteProvider(for: channel) != nil
    }
}

#if DEBUG
/// DEVELOPMENT / NON-SHIPPING. LRCLIB (https://lrclib.net), a free, open
/// lyrics database with a public API — used only to develop the lyrics UI.
/// Its content isn't licensed for Bartu's commercial release, so this type
/// exists only in DEBUG builds. Sends title, artist, album and duration;
/// nothing else. Ephemeral session: no cookies or cache on disk.
struct LRCLibDevelopmentProvider: LyricsProvider {
    let name = "LRCLIB (development)"

    func lyrics(title: String, artist: String, album: String?, duration: Double?) async -> SyncedLyrics? {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        components.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
            + (album.map { [URLQueryItem(name: "album_name", value: $0)] } ?? [])
            + (duration.map { [URLQueryItem(name: "duration", value: String(Int($0.rounded())))] } ?? [])
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(ProductIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let synced = object["syncedLyrics"] as? String else { return nil }
        let lines = LRCParser.parse(synced)
        return lines.isEmpty ? nil : SyncedLyrics(lines: lines, provider: name)
    }
}
#endif

/// Fetches lyrics for the playing track when the user has turned lyrics on.
/// Results are kept in memory for a few recent tracks, never on disk.
@MainActor
@Observable
final class LyricsModule {
    private(set) var lyrics: SyncedLyrics?
    private(set) var trackIdentifier: String?

    @ObservationIgnored var isEnabled: () -> Bool = { false }
    /// nil when this build has no lyrics source (shipping builds).
    @ObservationIgnored var provider: LyricsProvider? = LyricsProviderAvailability.remoteProvider(for: .current)
    @ObservationIgnored private var cache: [String: SyncedLyrics?] = [:]
    @ObservationIgnored private var order: [String] = []
    /// The fetch in flight (awaited by tests).
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    static let cacheSize = 12

    func lyrics(for content: NowPlayingContent) -> SyncedLyrics? {
        content.trackIdentifier == trackIdentifier ? lyrics : nil
    }

    /// Called on every track change.
    func trackChanged(_ content: NowPlayingContent?) {
        guard let content, isEnabled(), let provider, let identifier = content.trackIdentifier, let artist = content.artist else {
            task?.cancel()
            lyrics = nil
            trackIdentifier = nil
            return
        }
        guard identifier != trackIdentifier else { return }
        trackIdentifier = identifier
        task?.cancel()
        if let cached = cache[identifier] {
            lyrics = cached
            return
        }
        lyrics = nil
        let title = content.title, album = content.album, duration = content.duration
        task = Task { [weak self] in
            let result = await provider.lyrics(title: title, artist: artist, album: album, duration: duration)
            guard !Task.isCancelled, let self else { return }
            self.remember(result, for: identifier)
            if self.trackIdentifier == identifier { self.lyrics = result }
        }
    }

    #if DEBUG
    func setDebugLyrics(_ lyrics: SyncedLyrics?, for content: NowPlayingContent) {
        task?.cancel()
        trackIdentifier = content.trackIdentifier
        self.lyrics = lyrics
    }
    #endif

    func clear() {
        task?.cancel()
        lyrics = nil
        trackIdentifier = nil
        cache = [:]
        order = []
    }

    private func remember(_ result: SyncedLyrics?, for identifier: String) {
        cache[identifier] = result
        order.append(identifier)
        if order.count > Self.cacheSize { cache[order.removeFirst()] = nil }
    }
}
