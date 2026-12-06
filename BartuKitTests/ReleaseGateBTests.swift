import Foundation
import Testing
import WeatherKit
@testable import BartuKit

// MARK: - Weather (provider-agnostic module + WeatherKit mapping)

private final class StubWeatherProvider: WeatherProviding, @unchecked Sendable {
    var result: Result<WeatherSnapshot, WeatherFailure>
    var attributionResult: Result<WeatherProviderAttribution, WeatherFailure> = .success(StubWeatherProvider.attribution)
    private(set) var forecastCalls = 0
    private(set) var requestedPlaces: [WeatherPlace] = []

    static let attribution = WeatherProviderAttribution(
        serviceName: "Weather", markForDarkBackgroundURL: URL(string: "https://example.com/dark.png")!,
        markForLightBackgroundURL: URL(string: "https://example.com/light.png")!,
        legalPageURL: URL(string: "https://example.com/legal")!, legalText: "Other data sources")

    init(_ result: Result<WeatherSnapshot, WeatherFailure>) { self.result = result }

    func forecast(for place: WeatherPlace, fahrenheit: Bool, now: Date) async throws(WeatherFailure) -> WeatherSnapshot {
        forecastCalls += 1
        requestedPlaces.append(place)
        return try result.get()
    }

    func attribution() async throws(WeatherFailure) -> WeatherProviderAttribution {
        try attributionResult.get()
    }
}

private struct NoPlaceSearch: WeatherPlaceSearching {
    func places(matching query: String) async -> [WeatherPlace] { [] }
}

@MainActor
@Suite("Weather (Gate B)")
struct WeatherGateBTests {
    let berlin = WeatherPlace(name: "Berlin", region: "Germany", latitude: 52.524374, longitude: 13.410531)
    static func snapshot(at date: Date, temperature: Double = 22.3) -> WeatherSnapshot {
        WeatherSnapshot(temperature: temperature, kind: .partlyCloudy, isDay: true, high: 23.8, low: 12.5,
                        precipitationChance: 40, hourly: [], fetchedAt: date, unit: "°C")
    }

    private func module(_ provider: StubWeatherProvider, defaults: UserDefaults, now: @escaping () -> Date) -> WeatherModule {
        let module = WeatherModule(scheduler: ManualScheduler(), defaults: defaults, provider: provider, placeSearch: NoPlaceSearch())
        module.now = now
        return module
    }

    @Test func requestsCarryOnlyTheRoundedChosenPlace() {
        #expect(berlin.requestCoordinate.latitude == 52.52)
        #expect(berlin.requestCoordinate.longitude == 13.41)
    }

    @Test func fetchesOnlyWhenStaleAndConfiguredAndCachesAcrossRelaunch() async {
        let defaults = UserDefaults(suiteName: "gb-w-\(UUID().uuidString)")!
        defaults.set(Data("old".utf8), forKey: "weatherSnapshot") // Open-Meteo-era cache
        var now = Date(timeIntervalSince1970: 1_790_526_600)
        let provider = StubWeatherProvider(.success(Self.snapshot(at: now)))
        let weather = module(provider, defaults: defaults, now: { now })
        #expect(defaults.object(forKey: "weatherSnapshot") == nil) // legacy cache dropped
        await weather.refreshIfNeeded()
        #expect(provider.forecastCalls == 0) // no place chosen: nothing sent
        let place = berlin
        weather.place = { place }
        await weather.refreshIfNeeded()
        #expect(provider.forecastCalls == 1)
        #expect(weather.snapshot?.temperatureText == "22°")
        #expect(weather.attribution == StubWeatherProvider.attribution)
        now = now.addingTimeInterval(20 * 60)
        await weather.refreshIfNeeded()
        #expect(provider.forecastCalls == 1) // fresh (< 30 min)
        let relaunched = module(provider, defaults: defaults, now: { now })
        #expect(relaunched.snapshot?.temperatureText == "22°")
        #expect(relaunched.attribution == StubWeatherProvider.attribution) // shown offline too
    }

    @Test func failureKeepsTheLastSnapshotAsStaleAndBacksOff() async {
        let defaults = UserDefaults(suiteName: "gb-f-\(UUID().uuidString)")!
        var now = Date(timeIntervalSince1970: 1_790_526_600)
        let provider = StubWeatherProvider(.success(Self.snapshot(at: now)))
        let weather = module(provider, defaults: defaults, now: { now })
        let place = berlin
        weather.place = { place }
        await weather.refreshIfNeeded()
        provider.result = .failure(.offline)
        now = now.addingTimeInterval(WeatherModule.maxAge + 60)
        await weather.refreshIfNeeded()
        #expect(provider.forecastCalls == 2)
        #expect(weather.snapshot != nil)
        #expect(weather.lastError == WeatherFailure.offline.message)
        #expect(weather.isShowingStaleData)
        // Within the backoff: no automatic retry (no loop).
        now = now.addingTimeInterval(WeatherModule.firstRetryDelay - 1)
        await weather.refreshIfNeeded()
        #expect(provider.forecastCalls == 2)
        // A user action may always try.
        await weather.refreshIfNeeded(force: true)
        #expect(provider.forecastCalls == 3)
        // Recovery clears the error and the backoff.
        provider.result = .success(Self.snapshot(at: now, temperature: 25))
        now = now.addingTimeInterval(WeatherModule.maxRetryDelay)
        await weather.refreshIfNeeded()
        #expect(weather.lastError == nil)
        #expect(weather.snapshot?.temperatureText == "25°")
        #expect(!weather.isShowingStaleData)
    }

    @Test func backoffDoublesAndIsCapped() {
        #expect(WeatherModule.retryDelay(afterFailures: 1) == 5 * 60)
        #expect(WeatherModule.retryDelay(afterFailures: 2) == 10 * 60)
        #expect(WeatherModule.retryDelay(afterFailures: 3) == 20 * 60)
        #expect(WeatherModule.retryDelay(afterFailures: 10) == 60 * 60)
    }

    @Test func attributionFailureDoesNotBreakWeather() async {
        let provider = StubWeatherProvider(.success(Self.snapshot(at: Date())))
        provider.attributionResult = .failure(.serviceUnavailable)
        let weather = module(provider, defaults: UserDefaults(suiteName: "gb-a-\(UUID().uuidString)")!, now: Date.init)
        let place = berlin
        weather.place = { place }
        await weather.refreshIfNeeded()
        #expect(weather.snapshot != nil)
        #expect(weather.attribution == nil) // the view then shows the service name as text
    }

    @Test func weatherKitConditionsAllMapToKnownKinds() {
        for condition in WeatherKit.WeatherCondition.allCases {
            #expect(WeatherKitMapping.kind(condition) != .unknown, "\(condition)")
        }
        #expect(WeatherKitMapping.kind(.foggy) == .fog)
        #expect(WeatherKitMapping.kind(.hurricane) == .tropicalStorm)
        #expect(WeatherCondition(kind: .clear, isDay: false).symbol == "moon.stars.fill")
        #expect(WeatherCondition(kind: .rain).text == "Rain")
    }

    @Test func weatherKitReadingMapsUnitsHoursAndChances() {
        let now = Date(timeIntervalSince1970: 1_790_526_600)
        func c(_ value: Double) -> Measurement<UnitTemperature> { Measurement(value: value, unit: .celsius) }
        let hours = (-2...8).map { offset in
            WeatherKitMapping.Reading.Hour(date: now.addingTimeInterval(Double(offset) * 3600), temperature: c(20 + Double(offset)),
                                           precipitationChance: 0.123, condition: .rain)
        }
        let reading = WeatherKitMapping.Reading(temperature: c(22.3), condition: .partlyCloudy, isDaylight: false,
                                                high: c(23.8), low: c(12.5), precipitationChance: 0.4, hours: hours)
        let celsius = WeatherKitMapping.snapshot(reading, fahrenheit: false, now: now)
        #expect(celsius.temperatureText == "22°")
        #expect(celsius.kind == .partlyCloudy && !celsius.isDay)
        #expect(celsius.high == 23.8 && celsius.low == 12.5)
        #expect(celsius.precipitationChance == 40)
        #expect(celsius.hourly.count == WeatherKitMapping.hourCount)
        #expect(celsius.hourly.first?.time == now) // from the current hour, past hours dropped
        #expect(celsius.hourly.first?.precipitationChance == 12)
        #expect(celsius.unit == "°C")
        let fahrenheit = WeatherKitMapping.snapshot(reading, fahrenheit: true, now: now)
        #expect(Int(fahrenheit.temperature.rounded()) == 72)
        #expect(fahrenheit.unit == "°F")
    }

    @Test func failuresMapToBoundedKinds() {
        #expect(WeatherKitMapping.failure(URLError(.notConnectedToInternet)) == .offline)
        #expect(WeatherKitMapping.failure(URLError(.badServerResponse)) == .serviceUnavailable)
        #expect(WeatherKitMapping.failure(WeatherError.permissionDenied) == .notAuthorized)
        #expect(WeatherKitMapping.failure(NSError(domain: "WeatherDaemon.WDSJWTAuthenticatorServiceListener.Errors", code: 2)) == .notAuthorized)
        #expect(WeatherKitMapping.failure(NSError(domain: "Other", code: 1)) == .unexpectedResponse)
    }
}

// MARK: - Shipping path guards (source-level)

@Suite("Shipping path (Gate B)")
struct ShippingPathTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    private func productSources() throws -> [(String, String)] {
        let base = Self.root.appendingPathComponent("BartuKit")
        let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        return try files.map { ($0.path, try String(contentsOf: $0, encoding: .utf8)) }
    }

    @Test func noOpenMeteoEndpointInProductCode() throws {
        for (path, text) in try productSources() {
            #expect(!text.lowercased().contains("open-meteo"), "\(path)")
            #expect(!text.contains("OpenMeteo"), "\(path)")
        }
    }

    @Test func lrclibCodeOnlyExistsInsideDebugBlocks() throws {
        for (path, text) in try productSources() where text.contains("lrclib.net") {
            // Every line mentioning lrclib.net sits inside `#if DEBUG … #endif`.
            var depth = 0
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed == "#if DEBUG" { depth += 1 } else if trimmed == "#endif", depth > 0 { depth -= 1 }
                if line.contains("lrclib.net") && !trimmed.hasPrefix("///") && !trimmed.hasPrefix("//") {
                    #expect(depth > 0, "\(path): \(trimmed)")
                }
            }
        }
    }
}

// MARK: - Lyrics gating

private struct CountingLyricsProvider: LyricsProvider {
    final class Calls: @unchecked Sendable { var count = 0 }
    let calls: Calls
    let name = "Local test source"
    func lyrics(title: String, artist: String, album: String?, duration: Double?) async -> SyncedLyrics? {
        calls.count += 1
        return SyncedLyrics(lines: LRCParser.parse("[00:01.00]\(title)"), provider: name)
    }
}

@MainActor
@Suite("Lyrics availability (Gate B)")
struct LyricsGateBTests {
    let track = NowPlayingContent(player: .spotify, title: "Song", artist: "Artist", album: "Album", isPlaying: true,
                                  duration: 200, position: 0, positionUpdatedAt: Date(), trackIdentifier: "t1")

    @Test func shippingBuildsHaveNoRemoteLyricsProvider() {
        #expect(LyricsProviderAvailability.remoteProvider(for: .shipping) == nil)
        #expect(!LyricsProviderAvailability.hasSource(for: .shipping))
    }

    @Test func developmentProviderIsLabelledAsSuch() {
        // Test builds are DEBUG builds.
        let provider = LyricsProviderAvailability.remoteProvider(for: .development)
        #expect(provider?.name.contains("development") == true)
        #expect(BuildChannel.current == .development)
    }

    @Test func aModuleWithoutSourceNeverFetchesOrShowsLyrics() async {
        let module = LyricsModule()
        module.provider = LyricsProviderAvailability.remoteProvider(for: .shipping)
        module.isEnabled = { true } // even if an old setting says on
        module.trackChanged(track)
        await module.task?.value
        #expect(module.task == nil)
        #expect(module.lyrics(for: track) == nil) // → no Lyrics button, no lyrics row
    }

    @Test func anAvailableSourceStillWorksEndToEnd() async {
        // The abstraction stays usable for a future licensed or local source.
        let calls = CountingLyricsProvider.Calls()
        let module = LyricsModule()
        module.provider = CountingLyricsProvider(calls: calls)
        module.isEnabled = { true }
        module.trackChanged(track)
        await module.task?.value
        #expect(calls.count == 1)
        #expect(module.lyrics(for: track)?.line(at: 2)?.text == "Song")
    }
}
