import CoreLocation
import Foundation
import MapKit
import WeatherKit

/// Production weather: Apple Weather through the native WeatherKit API
/// (`WeatherService`). Needs the WeatherKit capability on the App ID
/// (docs/WEATHERKIT_SETUP.md). Sends only the chosen place, rounded to
/// ≈ 1 km — never the Mac's location. Nothing here is logged.
struct WeatherKitProvider: WeatherProviding {
    func forecast(for place: WeatherPlace, fahrenheit: Bool, now: Date) async throws(WeatherFailure) -> WeatherSnapshot {
        let coordinate = place.requestCoordinate
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        do {
            let (current, hourly, daily) = try await WeatherService.shared.weather(for: location, including: .current, .hourly, .daily)
            let today = daily.first
            let reading = WeatherKitMapping.Reading(
                temperature: current.temperature, condition: current.condition, isDaylight: current.isDaylight,
                high: today?.highTemperature, low: today?.lowTemperature, precipitationChance: today?.precipitationChance,
                hours: hourly.map { .init(date: $0.date, temperature: $0.temperature, precipitationChance: $0.precipitationChance,
                                          condition: $0.condition) })
            return WeatherKitMapping.snapshot(reading, fahrenheit: fahrenheit, now: now)
        } catch {
            throw WeatherKitMapping.failure(error)
        }
    }

    func attribution() async throws(WeatherFailure) -> WeatherProviderAttribution {
        do {
            let value = try await WeatherService.shared.attribution
            return WeatherProviderAttribution(
                serviceName: value.serviceName, markForDarkBackgroundURL: value.combinedMarkDarkURL,
                markForLightBackgroundURL: value.combinedMarkLightURL, legalPageURL: value.legalPageURL,
                legalText: value.legalAttributionText)
        } catch {
            throw WeatherKitMapping.failure(error)
        }
    }
}

/// WeatherKit values → Bartu's weather model. Pure (unit-tested with
/// WeatherKit's public enum and Foundation measurements only).
enum WeatherKitMapping {
    struct Reading {
        struct Hour {
            let date: Date
            let temperature: Measurement<UnitTemperature>
            let precipitationChance: Double
            let condition: WeatherKit.WeatherCondition
        }
        let temperature: Measurement<UnitTemperature>
        let condition: WeatherKit.WeatherCondition
        let isDaylight: Bool
        let high: Measurement<UnitTemperature>?
        let low: Measurement<UnitTemperature>?
        let precipitationChance: Double?
        let hours: [Hour]
    }

    static let hourCount = 6

    static func snapshot(_ reading: Reading, fahrenheit: Bool, now: Date) -> WeatherSnapshot {
        func value(_ measurement: Measurement<UnitTemperature>) -> Double {
            measurement.converted(to: fahrenheit ? .fahrenheit : .celsius).value
        }
        let temperature = value(reading.temperature)
        let hours = reading.hours
            .filter { $0.date > now.addingTimeInterval(-3600) } // from the current hour
            .prefix(hourCount)
            .map { WeatherSnapshot.Hour(time: $0.date, temperature: value($0.temperature),
                                        precipitationChance: percent($0.precipitationChance), kind: kind($0.condition)) }
        return WeatherSnapshot(
            temperature: temperature, kind: kind(reading.condition), isDay: reading.isDaylight,
            high: reading.high.map(value) ?? temperature, low: reading.low.map(value) ?? temperature,
            precipitationChance: reading.precipitationChance.map(percent), hourly: Array(hours),
            fetchedAt: now, unit: fahrenheit ? "°F" : "°C")
    }

    static func percent(_ fraction: Double) -> Int {
        Int((min(max(fraction, 0), 1) * 100).rounded())
    }

    static func kind(_ condition: WeatherKit.WeatherCondition) -> WeatherKind {
        switch condition {
        case .clear: .clear
        case .mostlyClear: .mostlyClear
        case .partlyCloudy: .partlyCloudy
        case .mostlyCloudy: .mostlyCloudy
        case .cloudy: .cloudy
        case .foggy: .fog
        case .haze: .haze
        case .smoky: .smoke
        case .blowingDust: .dust
        case .breezy, .windy: .windy
        case .drizzle, .sunShowers: .drizzle
        case .rain: .rain
        case .heavyRain: .heavyRain
        case .freezingDrizzle, .freezingRain: .freezingRain
        case .sleet, .wintryMix: .sleet
        case .flurries, .sunFlurries, .snow, .blowingSnow: .snow
        case .heavySnow, .blizzard: .heavySnow
        case .hail: .hail
        case .isolatedThunderstorms, .scatteredThunderstorms, .thunderstorms, .strongStorms: .thunderstorm
        case .tropicalStorm, .hurricane: .tropicalStorm
        case .hot: .hot
        case .frigid: .frigid
        @unknown default: .unknown
        }
    }

    /// Any WeatherKit / network error → one of Bartu's failure kinds.
    static func failure(_ error: Error) -> WeatherFailure {
        if let failure = error as? WeatherFailure { return failure }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
                return .offline
            default:
                return .serviceUnavailable
            }
        }
        if let weatherError = error as? WeatherError {
            switch weatherError {
            case .permissionDenied: return .notAuthorized
            default: return .serviceUnavailable
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain { return .offline }
        // WeatherKit reports a missing capability / entitlement through its
        // auth daemon (e.g. WDSJWTAuthenticatorServiceListener errors).
        if nsError.domain.contains("WeatherDaemon") || nsError.domain.contains("JWTAuthenticator") { return .notAuthorized }
        return .unexpectedResponse
    }
}

/// City search through Apple's MapKit local search (addresses only).
/// Sends the typed text to Apple Maps; no location permission is used.
struct MapKitPlaceSearch: WeatherPlaceSearching {
    func places(matching query: String) async -> [WeatherPlace] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = .address
        guard let response = try? await MKLocalSearch(request: request).start() else { return [] }
        var seen = Set<String>()
        return response.mapItems.prefix(8).compactMap { item -> WeatherPlace? in
            guard let place = Self.place(from: item), seen.insert(place.displayName).inserted else { return nil }
            return place
        }
    }

    private static func place(from item: MKMapItem) -> WeatherPlace? {
        let coordinate: CLLocationCoordinate2D
        let name: String?
        let region: String?
        if #available(macOS 26.0, *) {
            coordinate = item.location.coordinate
            name = item.name ?? item.addressRepresentations?.cityName
            region = item.addressRepresentations?.regionName
        } else {
            coordinate = item.placemark.coordinate
            name = item.placemark.locality ?? item.name
            region = [item.placemark.administrativeArea, item.placemark.country].compactMap { $0 }.joined(separator: ", ")
        }
        guard let name, CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        return WeatherPlace(name: name, region: region?.isEmpty == false ? region : nil,
                            latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}
