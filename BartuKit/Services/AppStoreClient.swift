import Foundation

/// One application record from Apple's public iTunes Search / Lookup API.
struct AppStoreApp: Decodable, Equatable, Sendable {
    let bundleId: String
    let trackName: String
    let sellerName: String?
    let artworkUrl60: String?
    let artworkUrl100: String?
    let artworkUrl512: String?

    /// Largest artwork available.
    var bestArtworkURL: URL? {
        [artworkUrl512, artworkUrl100, artworkUrl60].lazy.compactMap { $0 }.compactMap(URL.init(string:)).first
    }
}

/// Minimal HTTP abstraction so the App Store logic is testable offline.
protocol HTTPFetching: Sendable {
    func data(from url: URL) async throws -> Data
}

struct URLSessionFetcher: HTTPFetching {
    /// Ephemeral: no cookies, no disk cache, no credentials.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.httpAdditionalHeaders = ["Accept": "application/json, image/*"]
        return URLSession(configuration: configuration)
    }()

    func data(from url: URL) async throws -> Data {
        let (data, response) = try await Self.session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

/// Apple's public iTunes Search API (no key, no scraping, no third parties).
/// Only a bundle identifier or an app *name* is ever sent — never
/// notification content.
enum AppStoreClient {
    static func lookupURL(bundleIdentifier: String, country: String) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleIdentifier),
            URLQueryItem(name: "entity", value: "software"),
            URLQueryItem(name: "country", value: country),
        ]
        return components?.url
    }

    static func searchURL(term: String, country: String) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "software"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "10"),
        ]
        return components?.url
    }

    static func parse(_ data: Data) -> [AppStoreApp] {
        struct Envelope: Decodable { let results: [AppStoreApp] }
        return (try? JSONDecoder().decode(Envelope.self, from: data))?.results ?? []
    }

    /// The lookup result only counts if its bundle identifier is *exactly*
    /// the one requested.
    static func validatedLookup(_ results: [AppStoreApp], bundleIdentifier: String) -> AppStoreApp? {
        results.first { $0.bundleId == bundleIdentifier }
    }

    enum SearchVerdict: Equatable {
        case accepted(AppStoreApp)
        case ambiguous
        case noMatch
    }

    /// Picks a search result for an app *name* only when there is no doubt:
    /// 1. the bundle id belongs to the known identity for that name;
    /// 2. exactly one app has exactly that (normalized) name;
    /// 3. the *top* result's name before a separator is that name
    ///    ("YouTube" → "YouTube: Watch, Listen, Stream") and no other result
    ///    is named exactly that;
    /// 4. the top result starts with the name as a whole word and its
    ///    developer name contains it too (brand corroboration).
    /// Everything else is rejected — "Drive" (top result "Google Drive") or
    /// two different apps named "Notes" never resolve.
    static func verifySearch(_ results: [AppStoreApp], appName: String) -> SearchVerdict {
        if let known = KnownAppIdentity.match(appName: appName, bundleIdentifier: nil) {
            let matches = results.filter { known.bundleIdentifiers.contains($0.bundleId) }
            if matches.count == 1 { return .accepted(matches[0]) }
        }
        let key = normalizedName(appName)
        guard !key.isEmpty else { return .noMatch }
        let exact = results.filter { normalizedName($0.trackName) == key }
        let exactBundles = Set(exact.map(\.bundleId))
        if exactBundles.count == 1, let app = exact.first { return .accepted(app) }
        if exactBundles.count > 1 { return .ambiguous }
        if let top = results.first, key.count >= 3, normalizedName(namePrefix(top.trackName)) == key {
            return .accepted(top)
        }
        // 4. Top result starts with the name as a whole word *and* its
        //    developer carries the same brand: "Starbucks" → "Starbucks
        //    Türkiye" by "Starbucks Coffee Company".
        if let top = results.first, key.count >= 4,
           normalizedName(top.trackName).hasPrefix(key + " "),
           let seller = top.sellerName, (" " + normalizedName(seller) + " ").contains(" " + key + " ") {
            return .accepted(top)
        }
        // 5. Apple's own iPhone apps: the banner says "Fitness", the store
        //    "Apple Fitness". Accepted only for Apple as the seller, and only
        //    when exactly one Apple app has that name.
        let apple = results.filter { app in
            isApple(app.sellerName) && [key, "apple " + key].contains(normalizedName(namePrefix(app.trackName)))
        }
        if Set(apple.map(\.bundleId)).count == 1, let app = apple.first { return .accepted(app) }
        let loose = results.filter { normalizedName(namePrefix($0.trackName)) == key }
        return loose.isEmpty ? .noMatch : .ambiguous
    }

    static func verifiedSearchResult(_ results: [AppStoreApp], appName: String) -> AppStoreApp? {
        if case .accepted(let app) = verifySearch(results, appName: appName) { return app }
        return nil
    }

    /// Apple as the App Store seller (all storefronts).
    static func isApple(_ seller: String?) -> Bool {
        guard let seller = seller.map(normalizedName) else { return false }
        return seller == "apple" || seller == "apple inc" || seller.hasPrefix("apple distribution international")
    }

    /// The store name up to the first separator: "Trendyol: Online Alışveriş" → "Trendyol".
    static func namePrefix(_ trackName: String) -> String {
        var prefix = trackName
        for separator in [":", " - ", " – ", " — ", " | ", " · "] {
            if let range = prefix.range(of: separator) { prefix = String(prefix[..<range.lowerBound]) }
        }
        return prefix
    }

    /// Case, diacritics, width, trademark symbols and punctuation don't count.
    static func normalizedName(_ name: String) -> String {
        let removed = name.unicodeScalars.filter { !"®™©".unicodeScalars.contains($0) }
        let text = String(String.UnicodeScalarView(removed))
        // Diacritic folding keeps the Turkish dotless ı; treat it as i.
        let folded = ApplicationIndex.normalize(text).replacingOccurrences(of: "ı", with: "i")
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Second storefront for exact bundle-id lookups (the largest catalog).
    /// Exact bundle id is authoritative, so another store can't give a
    /// wrong app; name searches use it only when the user's has no match.
    static let fallbackCountry = "us"

    /// Storefront for lookups: the user's region (apps can be region-only).
    static var defaultCountry: String {
        (Locale.current.region?.identifier ?? "US").lowercased()
    }
}
