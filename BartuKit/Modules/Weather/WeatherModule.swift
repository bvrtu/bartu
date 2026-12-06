import Foundation
import Observation

/// A place chosen by the user (no location permission involved).
struct WeatherPlace: Codable, Equatable, Sendable, Identifiable {
    let name: String
    let region: String?
    let latitude: Double
    let longitude: Double
    var id: String { "\(latitude),\(longitude)" }
    var displayName: String { [name, region].compactMap { $0 }.joined(separator: ", ") }

    /// What a weather request may carry: the chosen place rounded to two
    /// decimals (≈ 1 km). Never the Mac's own location.
    var requestCoordinate: (latitude: Double, longitude: Double) {
        ((latitude * 100).rounded() / 100, (longitude * 100).rounded() / 100)
    }
}

/// Bartu's own condition vocabulary: the UI never sees a provider's types.
enum WeatherKind: String, Codable, Sendable, CaseIterable {
    case clear, mostlyClear, partlyCloudy, mostlyCloudy, cloudy
    case fog, haze, smoke, dust, windy
    case drizzle, rain, heavyRain, freezingRain, sleet, snow, heavySnow, hail
    case thunderstorm, tropicalStorm, hot, frigid, unknown
}

struct WeatherSnapshot: Codable, Equatable, Sendable {
    struct Hour: Codable, Equatable, Sendable {
        let time: Date
        let temperature: Double
        let precipitationChance: Int?
        let kind: WeatherKind
    }

    let temperature: Double
    let kind: WeatherKind
    let isDay: Bool
    let high: Double
    let low: Double
    let precipitationChance: Int?
    let hourly: [Hour]
    let fetchedAt: Date
    let unit: String

    var condition: WeatherCondition { WeatherCondition(kind: kind, isDay: isDay) }
    var temperatureText: String { "\(Int(temperature.rounded()))°" }
}

/// Condition → SF Symbol + short description.
struct WeatherCondition: Equatable, Sendable {
    let symbol: String
    let text: String

    init(kind: WeatherKind, isDay: Bool = true) {
        switch kind {
        case .clear: (symbol, text) = (isDay ? "sun.max.fill" : "moon.stars.fill", "Clear")
        case .mostlyClear: (symbol, text) = (isDay ? "sun.max.fill" : "moon.fill", "Mostly clear")
        case .partlyCloudy: (symbol, text) = (isDay ? "cloud.sun.fill" : "cloud.moon.fill", "Partly cloudy")
        case .mostlyCloudy: (symbol, text) = (isDay ? "cloud.sun.fill" : "cloud.moon.fill", "Mostly cloudy")
        case .cloudy: (symbol, text) = ("cloud.fill", "Cloudy")
        case .fog: (symbol, text) = ("cloud.fog.fill", "Fog")
        case .haze: (symbol, text) = (isDay ? "sun.haze.fill" : "moon.haze.fill", "Haze")
        case .smoke: (symbol, text) = ("smoke.fill", "Smoke")
        case .dust: (symbol, text) = ("sun.dust.fill", "Dust")
        case .windy: (symbol, text) = ("wind", "Windy")
        case .drizzle: (symbol, text) = ("cloud.drizzle.fill", "Drizzle")
        case .rain: (symbol, text) = ("cloud.rain.fill", "Rain")
        case .heavyRain: (symbol, text) = ("cloud.heavyrain.fill", "Heavy rain")
        case .freezingRain: (symbol, text) = ("cloud.sleet.fill", "Freezing rain")
        case .sleet: (symbol, text) = ("cloud.sleet.fill", "Sleet")
        case .snow: (symbol, text) = ("cloud.snow.fill", "Snow")
        case .heavySnow: (symbol, text) = ("cloud.snow.fill", "Heavy snow")
        case .hail: (symbol, text) = ("cloud.hail.fill", "Hail")
        case .thunderstorm: (symbol, text) = ("cloud.bolt.rain.fill", "Thunderstorm")
        case .tropicalStorm: (symbol, text) = ("tropicalstorm", "Tropical storm")
        case .hot: (symbol, text) = ("thermometer.sun.fill", "Hot")
        case .frigid: (symbol, text) = ("thermometer.snowflake", "Frigid")
        case .unknown: (symbol, text) = ("cloud.fill", "—")
        }
    }
}

/// The weather provider's required attribution (its mark and legal link),
/// kept as plain values so it can be cached and shown offline.
struct WeatherProviderAttribution: Codable, Equatable, Sendable {
    let serviceName: String
    /// Combined mark for dark backgrounds (the island) and light ones.
    let markForDarkBackgroundURL: URL
    let markForLightBackgroundURL: URL
    let legalPageURL: URL
    let legalText: String?
}

/// Why a weather request failed (shown briefly; never retried in a loop).
enum WeatherFailure: Error, Equatable, Sendable {
    case offline
    case serviceUnavailable
    case notAuthorized
    case unexpectedResponse

    var message: String {
        switch self {
        case .offline: "Weather unavailable (offline?)"
        case .serviceUnavailable: "Weather service unavailable right now"
        case .notAuthorized: "Weather isn't available in this build"
        case .unexpectedResponse: "Weather data unavailable"
        }
    }
}

/// A forecast backend. Production: `WeatherKitProvider` (Apple Weather).
protocol WeatherProviding: Sendable {
    func forecast(for place: WeatherPlace, fahrenheit: Bool, now: Date) async throws(WeatherFailure) -> WeatherSnapshot
    func attribution() async throws(WeatherFailure) -> WeatherProviderAttribution
}

/// City search for the weather place (production: Apple's MapKit search).
protocol WeatherPlaceSearching: Sendable {
    func places(matching query: String) async -> [WeatherPlace]
}

/// Optional weather: off by default. Fetches only when enabled and the
/// cached snapshot is older than `maxAge` — when the Weather tab opens, and
/// (if the compact weather is enabled) at most hourly. No constant polling.
/// After a failure it waits (`retryDelay`, doubling up to an hour) before
/// trying again on its own; a user action (choosing a city) always may.
@MainActor
@Observable
final class WeatherModule {
    private(set) var snapshot: WeatherSnapshot?
    private(set) var attribution: WeatherProviderAttribution?
    private(set) var isLoading = false
    private(set) var lastError: String?
    private(set) var searchResults: [WeatherPlace] = []

    @ObservationIgnored var place: () -> WeatherPlace? = { nil }
    @ObservationIgnored var fahrenheit: () -> Bool = { Locale.current.measurementSystem == .us }
    @ObservationIgnored var provider: WeatherProviding
    @ObservationIgnored var placeSearch: WeatherPlaceSearching
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored var onUpdate: ((WeatherSnapshot) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let scheduler: PresentationScheduling
    @ObservationIgnored private var hourly: ScheduledWork?
    @ObservationIgnored private(set) var nextAttempt: Date?
    @ObservationIgnored private var failures = 0

    static let maxAge: TimeInterval = 30 * 60
    static let firstRetryDelay: TimeInterval = 5 * 60
    static let maxRetryDelay: TimeInterval = 60 * 60
    private static let snapshotKey = "weatherSnapshot.v2"
    private static let attributionKey = "weatherAttribution"
    /// The cache written by builds before WeatherKit (other model); dropped, never read.
    private static let legacySnapshotKey = "weatherSnapshot"

    init(scheduler: PresentationScheduling, defaults: UserDefaults = .standard,
         provider: WeatherProviding, placeSearch: WeatherPlaceSearching) {
        self.scheduler = scheduler
        self.defaults = defaults
        self.provider = provider
        self.placeSearch = placeSearch
        defaults.removeObject(forKey: Self.legacySnapshotKey)
        snapshot = defaults.data(forKey: Self.snapshotKey).flatMap { try? JSONDecoder().decode(WeatherSnapshot.self, from: $0) }
        attribution = defaults.data(forKey: Self.attributionKey)
            .flatMap { try? JSONDecoder().decode(WeatherProviderAttribution.self, from: $0) }
    }

    var isStale: Bool {
        guard let snapshot else { return true }
        return now().timeIntervalSince(snapshot.fetchedAt) > Self.maxAge
    }

    /// The shown snapshot is older than a refresh should have made it.
    var isShowingStaleData: Bool { snapshot != nil && isStale && lastError != nil }

    static func retryDelay(afterFailures count: Int) -> TimeInterval {
        min(maxRetryDelay, firstRetryDelay * pow(2, Double(max(0, count - 1))))
    }

    /// Fetches if stale (or forced). Never more than one request at a time;
    /// after a failure, not again on its own until the backoff has passed.
    func refreshIfNeeded(force: Bool = false) async {
        guard let place = place(), !isLoading, force || isStale else { return }
        if !force, let nextAttempt, now() < nextAttempt { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fresh = try await provider.forecast(for: place, fahrenheit: fahrenheit(), now: now())
            snapshot = fresh
            lastError = nil
            failures = 0
            nextAttempt = nil
            if let encoded = try? JSONEncoder().encode(fresh) { defaults.set(encoded, forKey: Self.snapshotKey) }
            onUpdate?(fresh)
            if attribution == nil { await refreshAttribution() }
        } catch {
            failures += 1
            nextAttempt = now().addingTimeInterval(Self.retryDelay(afterFailures: failures))
            lastError = error.message
            Log.app.notice("[Weather] request failed: \(String(describing: error), privacy: .public); next automatic try in \(Int(Self.retryDelay(afterFailures: self.failures)), privacy: .public) s")
        }
    }

    /// The provider's attribution (mark + legal link). Cached: it rarely
    /// changes, and weather shown from the cache still needs it.
    func refreshAttribution() async {
        guard let value = try? await provider.attribution() else { return }
        attribution = value
        if let encoded = try? JSONEncoder().encode(value) { defaults.set(encoded, forKey: Self.attributionKey) }
    }

    /// Hourly refresh while the compact weather is shown.
    func setPeriodicRefresh(_ enabled: Bool) {
        hourly?.cancel()
        hourly = nil
        guard enabled else { return }
        Task { await refreshIfNeeded() }
        hourly = scheduler.schedule(after: 3600) { [weak self] in
            self?.setPeriodicRefresh(true)
        }
    }

    func search(_ query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else {
            searchResults = []
            return
        }
        searchResults = await placeSearch.places(matching: trimmed)
    }

    #if DEBUG
    func setDebugSnapshot(_ value: WeatherSnapshot) {
        snapshot = value
        onUpdate?(value)
    }
    #endif

    func clear() {
        snapshot = nil
        lastError = nil
        failures = 0
        nextAttempt = nil
        defaults.removeObject(forKey: Self.snapshotKey)
        setPeriodicRefresh(false)
    }
}
