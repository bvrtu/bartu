import AppKit
import Observation
import SwiftUI

/// Official artwork for apps that aren't installed on this Mac (typically
/// iPhone apps whose notifications are mirrored). Universal icon resolution
/// v2 — identity sources, most reliable first:
///
/// 1. the user's own choice for this name (Settings › Applications)
/// 2. the mirrored-notification store: this notification's exact record
/// 3. the local mirrored-app catalog: exactly one mirrored app has this name
/// 4. a verified mapping learned earlier (name → bundle id, with provenance)
/// 5. a known identity's bundle ids (WhatsApp → net.whatsapp.WhatsApp)
/// 6. App Store *search* by name, accepted only when unambiguous
///
/// Every bundle id is confirmed by an exact-match Lookup API result (current
/// storefront, then the US storefront). Requests carry only a bundle id or
/// an app name — never a sender, title or message.
///
/// Never on the critical path: `cachedIcon` is synchronous and reads only
/// local data; everything else runs after the notification is on screen.
@MainActor
@Observable
final class OfficialAppIconService {
    struct Artwork {
        let icon: NSImage
        /// iOS / App Store bundle id (nil for a user's custom icon).
        let bundleIdentifier: String?
        let source: AppIconSource
        var confidence: IdentityConfidence = .high
    }

    /// Result of a resolution attempt, for presentation, Settings and the coverage report.
    struct Outcome {
        let artwork: Artwork?
        let failure: IconResolutionFailure?

        static func found(_ artwork: Artwork) -> Outcome { Outcome(artwork: artwork, failure: nil) }
        static func failed(_ failure: IconResolutionFailure) -> Outcome { Outcome(artwork: nil, failure: failure) }
    }

    private(set) var lastEvent: String?
    /// Bumped whenever a mapping or icon changes (Settings refreshes on it).
    private(set) var revision = 0

    @ObservationIgnored var isEnabled: () -> Bool = { true }
    @ObservationIgnored var country: String = AppStoreClient.defaultCountry
    /// Storefronts for exact bundle-id lookups: the user's, then the US store.
    var storefronts: [String] { Array(NSOrderedSet(array: [country, AppStoreClient.fallbackCountry])) as? [String] ?? [country] }

    @ObservationIgnored let cache: OfficialArtworkCache
    /// Icons captured from banners (any app, offline; see `BannerIconCapture`).
    @ObservationIgnored let bannerIcons: BannerIconStore
    @ObservationIgnored let mappings: AppIdentityMappingStore
    @ObservationIgnored private let fetcher: HTTPFetching
    @ObservationIgnored private let remote: RemoteNotificationIdentityProvider?
    @ObservationIgnored private var inFlight: [String: Task<Outcome, Never>] = [:]
    @ObservationIgnored private var refreshing: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var retryAfter: [String: Date] = [:]
    @ObservationIgnored private var lookupFailures: [String: IconResolutionFailure] = [:]
    @ObservationIgnored private var searchFailures: [String: IconResolutionFailure] = [:]
    /// Last failure per app name (Settings › Applications status).
    @ObservationIgnored private(set) var nameFailures: [String: IconResolutionFailure] = [:]
    @ObservationIgnored private var isPrewarming = false
    @ObservationIgnored private let now: () -> Date
    /// Pause between background requests (never a burst).
    @ObservationIgnored var prewarmSpacing: UInt64 = 1_500_000_000

    /// After a failed lookup, don't ask again for this long.
    static let retryInterval: TimeInterval = 6 * 3600
    /// After a network error, retry sooner.
    static let networkRetryInterval: TimeInterval = 600

    init(
        cache: OfficialArtworkCache = OfficialArtworkCache(),
        fetcher: HTTPFetching = URLSessionFetcher(),
        remote: RemoteNotificationIdentityProvider? = nil,
        defaults: UserDefaults = .standard,
        mappings: AppIdentityMappingStore? = nil,
        bannerIcons: BannerIconStore? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.cache = cache
        self.bannerIcons = bannerIcons ?? BannerIconStore()
        self.fetcher = fetcher
        self.remote = remote
        self.mappings = mappings ?? AppIdentityMappingStore(defaults: defaults, now: now)
        self.now = now
    }

    // MARK: - Synchronous (presentation path)

    /// Official artwork already on disk for this app, if any. No I/O beyond
    /// local files; stale entries are returned and refreshed later.
    func cachedIcon(appName: String?, remoteBundleIdentifier: String? = nil) -> Artwork? {
        guard isEnabled() else { return nil }
        for (bundle, source) in cacheCandidates(appName: appName, remoteBundleIdentifier: remoteBundleIdentifier) {
            if let entry = cache.entry(for: bundle) {
                if entry.isStale { scheduleRefresh(bundle) }
                return Artwork(icon: entry.image, bundleIdentifier: bundle, source: source,
                               confidence: source == .userVerifiedMapping || source.rank >= 6 ? .exact : .high)
            }
        }
        return nil
    }

    /// The user's custom icon for this name (offline, local).
    func customIcon(appName: String) -> NSImage? { mappings.customIcon(for: appName) }

    /// The icon a banner from this app showed (offline, local).
    func bannerIcon(appName: String) -> NSImage? { bannerIcons.icon(for: appName) }

    /// A banner showed this app's icon. Kept for the next notifications, and
    /// — when new — a reason to try the App Store again: the artwork now
    /// tells which search result is the app.
    @discardableResult
    func learnBannerIcon(_ icon: NSImage, appName: String) -> Bool {
        guard bannerIcons.store(icon, for: appName) else { return false }
        let normalized = AppStoreClient.normalizedName(appName)
        for storefront in storefronts {
            let key = "search:\(storefront):" + normalized
            retryAfter[key] = nil
            searchFailures[key] = nil
        }
        revision += 1
        record("Banner icon learned for \"\(appName)\"")
        return true
    }

    /// Mirrored iOS bundle ids (the provider's; replaceable in tests).
    @ObservationIgnored lazy var catalogBundleIdentifiers: () -> Set<String> = { [weak remote] in
        remote?.catalogBundleIdentifiers ?? []
    }

    /// The local mirrored-app catalog (names from cached lookups).
    var catalog: MirroredAppCatalog {
        let bundles = catalogBundleIdentifiers()
        guard !bundles.isEmpty else { return .empty }
        var names: [String: String] = [:]
        for bundle in bundles {
            if let entry = cache.entry(for: bundle) { names[bundle] = entry.metadata.trackName }
        }
        return MirroredAppCatalog(bundleIdentifiers: bundles, names: names)
    }

    /// Why this app still has no official artwork (last attempt), if known.
    func failure(for appName: String) -> IconResolutionFailure? { nameFailures[AppIdentityMappingStore.key(appName)] }

    // MARK: - Asynchronous (after presentation)

    /// Official artwork for a notification whose app isn't installed, or `nil`.
    func officialIcon(appName: String, title: String?, body: String?, capturedAt: Date) async -> Artwork? {
        await resolveOfficial(appName: appName, title: title, body: body, capturedAt: capturedAt).artwork
    }

    /// Like `officialIcon`, but also says *why* nothing was found. `title` /
    /// `body` are only used locally to correlate with the mirrored store —
    /// they are never sent anywhere.
    func resolveOfficial(appName: String, title: String?, body: String?, capturedAt: Date) async -> Outcome {
        guard isEnabled() else { return .failed(.lookupsDisabled) }
        let key = AppIdentityMappingStore.key(appName)
        if let running = inFlight[key] { return await running.value }
        let task = Task { @MainActor [weak self] () -> Outcome in
            guard let self else { return .failed(.identityUnavailable) }
            return await self.resolve(appName: appName, title: title, body: body, capturedAt: capturedAt)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        nameFailures[key] = result.artwork == nil ? result.failure : nil
        return result
    }

    /// Fetches missing icons for bundle ids, one at a time, spaced out.
    func prewarm(bundleIdentifiers: [String], limit: Int = 12) async {
        guard isEnabled() else { return }
        var fetched = 0
        for bundle in bundleIdentifiers where fetched < limit {
            if let entry = cache.entry(for: bundle), !entry.isStale { continue }
            _ = await artwork(for: bundle, verifyingName: nil, appName: nil, mappingSource: nil)
            fetched += 1
            try? await Task.sleep(nanoseconds: prewarmSpacing)
        }
        if fetched > 0 { record("Prewarm: \(fetched) lookup(s)") }
    }

    /// Resolves observed apps that still lack real artwork, gradually and in
    /// the background (one request at a time), so the next notification finds
    /// its icon already cached. Also names the mirrored catalog first.
    /// Returns how many apps got artwork.
    @discardableResult
    func prewarmObserved(_ apps: [(name: String, needsArtwork: Bool)], limit: Int = 24) async -> Int {
        guard isEnabled(), !isPrewarming else { return 0 }
        isPrewarming = true
        defer { isPrewarming = false }
        await remote?.refreshAvailability()
        await prewarm(bundleIdentifiers: catalog.unnamed, limit: 40)
        var resolved = 0, attempted = 0
        for app in apps where app.needsArtwork && attempted < limit {
            if cachedIcon(appName: app.name) != nil || mappings.customIcon(for: app.name) != nil { continue }
            attempted += 1
            let outcome = await resolveOfficial(appName: app.name, title: nil, body: nil, capturedAt: now())
            if outcome.artwork != nil { resolved += 1 }
            try? await Task.sleep(nanoseconds: prewarmSpacing)
        }
        if attempted > 0 { record("Prewarm observed apps: \(resolved)/\(attempted) resolved") }
        revision += 1
        return resolved
    }

    /// Bundle ids known so far (for prewarming).
    var learnedBundleIdentifiers: [String] { mappings.bundleIdentifiers }

    /// Bundle id mapped to a display name, if any (coverage report).
    func learnedBundleIdentifier(for appName: String) -> String? { mappings.mapping(for: appName)?.bundleIdentifier }

    func clearCache() {
        cache.removeAll()
        bannerIcons.removeAll()
        mappings.removeAll()
        retryAfter.removeAll()
        lookupFailures.removeAll()
        searchFailures.removeAll()
        nameFailures.removeAll()
        revision += 1
        record("Icon cache cleared")
    }

    // MARK: - User resolution (Settings › Applications)

    /// App Store candidates for an ambiguous or unknown name (current
    /// storefront, then US), without any automatic acceptance.
    func searchCandidates(for term: String) async -> [AppStoreApp] {
        var seen = Set<String>()
        var result: [AppStoreApp] = []
        for storefront in storefronts {
            guard let url = AppStoreClient.searchURL(term: term, country: storefront),
                  let data = try? await fetcher.data(from: url) else { continue }
            for app in AppStoreClient.parse(data) where seen.insert(app.bundleId).inserted {
                result.append(app)
            }
        }
        return result
    }

    /// The user picked `app` for `appName`: persist and fetch its artwork.
    func adoptUserChoice(_ app: AppStoreApp, for appName: String) async -> Artwork? {
        mappings.setUserMapping(name: appName, bundleIdentifier: app.bundleId)
        retryAfter[app.bundleId] = nil
        let (found, failure) = await artwork(for: app.bundleId, verifyingName: nil, appName: nil, mappingSource: nil)
        nameFailures[AppIdentityMappingStore.key(appName)] = found == nil ? failure : nil
        revision += 1
        record("User mapping: \"\(appName)\" → \(app.bundleId)")
        return found.map { Artwork(icon: $0.icon, bundleIdentifier: app.bundleId, source: .userVerifiedMapping, confidence: .exact) }
    }

    /// A custom icon for an app without public artwork (PNG / JPEG / ICNS /
    /// an app bundle's icon), stored in Application Support.
    func setCustomIcon(_ image: NSImage, for appName: String) throws {
        guard let png = OfficialArtworkRenderer.pngData(fromIcon: image) else { throw CocoaError(.fileWriteUnknown) }
        try mappings.setCustomIcon(name: appName, pngData: png)
        nameFailures[AppIdentityMappingStore.key(appName)] = nil
        revision += 1
        record("Custom icon set for \"\(appName)\"")
    }

    /// Forgets the user's choice (mapping or custom icon) for this name.
    func resetUserChoice(for appName: String) {
        mappings.remove(name: appName)
        revision += 1
    }

    // MARK: - Resolution

    private func resolve(appName: String, title: String?, body: String?, capturedAt: Date) async -> Outcome {
        var lastFailure: IconResolutionFailure?
        let stored = mappings.mapping(for: appName)

        // 1. The user's decision.
        if let stored, stored.source == .user, let bundle = stored.bundleIdentifier {
            let (found, failure) = await artwork(for: bundle, verifyingName: nil, appName: nil, mappingSource: nil)
            if let found { return .found(Artwork(icon: found.icon, bundleIdentifier: bundle, source: .userVerifiedMapping, confidence: .exact)) }
            lastFailure = failure
        }
        if let stored, stored.source == .userCustomIcon, let icon = mappings.customIcon(for: appName) {
            return .found(Artwork(icon: icon, bundleIdentifier: stored.bundleIdentifier, source: .userCustomIcon, confidence: .exact))
        }

        // 2. This notification's record in the mirrored store (opt-in, FDA).
        if let remote, let match = await remote.identify(appName: appName, title: title, body: body, capturedAt: capturedAt) {
            let verify = match.confidence == .timing ? appName : nil
            let (found, failure) = await artwork(for: match.bundleIdentifier, verifyingName: verify, appName: nil, mappingSource: nil)
            if let found {
                let confidence: IdentityConfidence = match.confidence == .exact ? .exact : .high
                mappings.record(name: appName, bundleIdentifier: match.bundleIdentifier, confidence: confidence, source: .remoteStoreMatch)
                return .found(Artwork(icon: found.icon, bundleIdentifier: match.bundleIdentifier, source: .mirroredLocalMetadata, confidence: confidence))
            }
            lastFailure = failure ?? lastFailure
        }

        // 3. The local mirrored-app catalog: exact iOS identity by name.
        if let bundle = catalog.match(appName: appName) {
            let (found, failure) = await artwork(for: bundle, verifyingName: nil, appName: nil, mappingSource: nil)
            if let found {
                mappings.record(name: appName, bundleIdentifier: bundle, confidence: .exact, source: .mirroredCatalog)
                return .found(Artwork(icon: found.icon, bundleIdentifier: bundle, source: .mirroredLocalCatalog, confidence: .exact))
            }
            lastFailure = failure ?? lastFailure
        }

        // 4–5. Verified mapping, then known identity bundle ids.
        for (bundle, source) in bundleCandidates(appName: appName) {
            let (found, failure) = await artwork(for: bundle, verifyingName: nil, appName: appName, mappingSource: source)
            if let found { return .found(found) }
            lastFailure = failure ?? lastFailure
        }

        // 6. Search by name, strictly verified; the US store only when the
        //    user's store has no match at all.
        var sawAmbiguous = false
        for storefront in storefronts {
            let searchKey = "search:\(storefront):" + AppStoreClient.normalizedName(appName)
            guard canRetry(searchKey), let url = AppStoreClient.searchURL(term: appName, country: storefront) else {
                if let failure = searchFailures[searchKey] { lastFailure = failure; sawAmbiguous = sawAmbiguous || failure == .ambiguousAppName }
                continue
            }
            do {
                let results = AppStoreClient.parse(try await fetcher.data(from: url))
                var verdict = AppStoreClient.verifySearch(results, appName: appName)
                if case .accepted = verdict {} else if let app = await artworkMatch(results, appName: appName) {
                    let (found, failure) = await artwork(for: app.bundleId, verifyingName: nil, appName: nil, mappingSource: nil)
                    guard let found else { return .failed(failure ?? .networkLookupFailed) }
                    mappings.record(name: appName, bundleIdentifier: app.bundleId, confidence: .high, source: .bannerArtworkMatch)
                    record("Search \"\(appName)\" [\(storefront)]: \(app.bundleId) matched by the banner's icon")
                    return .found(Artwork(icon: found.icon, bundleIdentifier: app.bundleId, source: .appStoreSearch))
                }
                if case .accepted(let app) = verdict, !(await artworkAgrees(app, appName: appName)) {
                    record("Search \"\(appName)\" [\(storefront)]: \(app.bundleId) rejected, its artwork isn't the banner's icon")
                    verdict = .noMatch
                }
                switch verdict {
                case .accepted(let app):
                    let (found, failure) = await artwork(for: app.bundleId, verifyingName: nil, appName: nil, mappingSource: nil)
                    guard let found else { return .failed(failure ?? .networkLookupFailed) }
                    mappings.record(name: appName, bundleIdentifier: app.bundleId, confidence: .high, source: .verifiedSearch)
                    return .found(Artwork(icon: found.icon, bundleIdentifier: app.bundleId, source: .appStoreSearch))
                case .ambiguous:
                    sawAmbiguous = true
                    markSearch(searchKey, .ambiguousAppName, "Search \"\(appName)\" [\(storefront)]: ambiguous (\(results.count) results)")
                case .noMatch:
                    markSearch(searchKey, .identityUnavailable, "Search \"\(appName)\" [\(storefront)]: no unambiguous match (\(results.count) results)")
                }
            } catch {
                retryAfter[searchKey] = now().addingTimeInterval(Self.networkRetryInterval)
                searchFailures[searchKey] = .networkLookupFailed
                record("Search \"\(appName)\" [\(storefront)] failed (\(error.localizedDescription))")
                return .failed(.networkLookupFailed)
            }
            // An ambiguous name stays ambiguous: never retried elsewhere.
            if sawAmbiguous { break }
        }
        if sawAmbiguous { return .failed(.ambiguousAppName) }
        return .failed(lastFailure ?? .identityUnavailable)
    }

    /// Most App Store results checked against the banner's icon.
    static let artworkCandidateLimit = 8

    /// The search result whose artwork is the icon the banner showed, if
    /// one clearly is (needs a captured icon for this name).
    private func artworkMatch(_ results: [AppStoreApp], appName: String) async -> AppStoreApp? {
        guard let captured = bannerIcons.fingerprint(for: appName) else { return nil }
        var candidates: [(id: Int, fingerprint: [Double])] = []
        for (index, app) in results.prefix(Self.artworkCandidateLimit).enumerated() {
            if let print = await thumbnailFingerprint(app) { candidates.append((index, print)) }
        }
        return BannerIconAnalysis.bestMatch(for: captured, among: candidates).map { results[$0] }
    }

    /// A name-verified result whose artwork is plainly another icon than the
    /// banner's is the wrong app ("Drive" isn't Google Drive). No captured
    /// icon, no thumbnail: agree (nothing says otherwise).
    private func artworkAgrees(_ app: AppStoreApp, appName: String) async -> Bool {
        guard let captured = bannerIcons.fingerprint(for: appName),
              let print = await thumbnailFingerprint(app) else { return true }
        return BannerIconAnalysis.distance(captured, print) <= BannerIconAnalysis.sameIconThreshold * 2.5
    }

    private func thumbnailFingerprint(_ app: AppStoreApp) async -> [Double]? {
        guard let string = app.artworkUrl100 ?? app.artworkUrl60, let url = URL(string: string),
              let data = try? await fetcher.data(from: url),
              let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return BannerIconAnalysis.fingerprint(of: image)
    }

    private func markSearch(_ key: String, _ failure: IconResolutionFailure, _ message: String) {
        retryAfter[key] = now().addingTimeInterval(Self.retryInterval)
        searchFailures[key] = failure
        record(message)
    }

    /// Cache → exact-bundle Lookup (each storefront) → artwork → cache.
    private func artwork(for bundle: String, verifyingName: String?, appName: String?,
                         mappingSource: AppIdentityMapping.Source?) async -> (Artwork?, IconResolutionFailure?) {
        let displaySource = Self.displaySource(for: mappingSource)
        let stale = cache.entry(for: bundle)
        let staleArtwork = stale.map { Artwork(icon: $0.image, bundleIdentifier: bundle, source: displaySource ?? .officialCache) }
        if let stale, !stale.isStale {
            if let appName, mappingSource == nil { mappings.record(name: appName, bundleIdentifier: bundle, confidence: .high, source: .exactLookup) }
            return (staleArtwork, nil)
        }
        guard canRetry(bundle) else {
            return (staleArtwork, staleArtwork == nil ? lookupFailures[bundle] ?? .identityUnavailable : nil)
        }
        do {
            var match: AppStoreApp?
            for storefront in storefronts {
                guard let lookup = AppStoreClient.lookupURL(bundleIdentifier: bundle, country: storefront) else { continue }
                if let app = AppStoreClient.validatedLookup(AppStoreClient.parse(try await fetcher.data(from: lookup)), bundleIdentifier: bundle) {
                    match = app
                    if storefront != country { record("Lookup \(bundle): found in the \(storefront.uppercased()) storefront") }
                    break
                }
            }
            guard let app = match else {
                retryAfter[bundle] = now().addingTimeInterval(Self.retryInterval)
                lookupFailures[bundle] = .notOnAppStore
                record("Lookup \(bundle): no listing in \(storefronts.joined(separator: "/")) → not on the App Store")
                return (staleArtwork, staleArtwork == nil ? .notOnAppStore : nil)
            }
            if let name = verifyingName, !Self.name(name, matches: app) {
                record("Lookup \(bundle): \"\(app.trackName)\" doesn't match \"\(name)\" → rejected")
                return (nil, .ambiguousAppName)
            }
            guard let artworkURL = app.bestArtworkURL,
                  let source = NSImage(data: try await fetcher.data(from: artworkURL)),
                  let png = OfficialArtworkRenderer.pngData(from: source) else {
                retryAfter[bundle] = now().addingTimeInterval(Self.networkRetryInterval)
                lookupFailures[bundle] = .networkLookupFailed
                return (staleArtwork, staleArtwork == nil ? .networkLookupFailed : nil)
            }
            try cache.store(pngData: png, metadata: .init(
                bundleIdentifier: bundle, trackName: app.trackName, sellerName: app.sellerName,
                artworkURL: artworkURL.absoluteString, fetchedAt: now()
            ))
            if let appName, mappingSource == nil { mappings.record(name: appName, bundleIdentifier: bundle, confidence: .high, source: .exactLookup) }
            lookupFailures[bundle] = nil
            record("Fetched official icon: \(bundle) (\(app.trackName))")
            guard let entry = cache.entry(for: bundle) else { return (nil, .networkLookupFailed) }
            return (Artwork(icon: entry.image, bundleIdentifier: bundle, source: displaySource ?? .appStoreLookup), nil)
        } catch {
            // Offline or server trouble: keep whatever we had.
            retryAfter[bundle] = now().addingTimeInterval(Self.networkRetryInterval)
            lookupFailures[bundle] = .networkLookupFailed
            record("Lookup \(bundle) failed (\(error.localizedDescription)) → \(stale == nil ? "fallback" : "stale cache")")
            return (staleArtwork, staleArtwork == nil ? .networkLookupFailed : nil)
        }
    }

    // MARK: - Helpers

    /// How an icon found through a stored mapping is labelled.
    private static func displaySource(for mappingSource: AppIdentityMapping.Source?) -> AppIconSource? {
        switch mappingSource {
        case .user?: .userVerifiedMapping
        case .mirroredCatalog?: .mirroredLocalCatalog
        case .remoteStoreMatch?: .mirroredLocalMetadata
        default: nil
        }
    }

    /// Cached-artwork candidates, most trusted first.
    private func cacheCandidates(appName: String?, remoteBundleIdentifier: String?) -> [(String, AppIconSource)] {
        var result: [(String, AppIconSource)] = []
        func add(_ bundle: String, _ source: AppIconSource) {
            if !result.contains(where: { $0.0 == bundle }) { result.append((bundle, source)) }
        }
        if let appName, let stored = mappings.mapping(for: appName), stored.source == .user, let bundle = stored.bundleIdentifier {
            add(bundle, .userVerifiedMapping)
        }
        if let remoteBundleIdentifier { add(remoteBundleIdentifier, .officialCache) }
        if let appName {
            if let bundle = catalog.match(appName: appName) { add(bundle, .mirroredLocalCatalog) }
            for (bundle, source) in bundleCandidates(appName: appName) {
                add(bundle, Self.displaySource(for: source) ?? .officialCache)
            }
        }
        return result
    }

    /// Automatic mapping, then known identity bundle ids.
    private func bundleCandidates(appName: String) -> [(String, AppIdentityMapping.Source?)] {
        var result: [(String, AppIdentityMapping.Source?)] = []
        if let stored = mappings.mapping(for: appName), !stored.source.isUserChoice, let bundle = stored.bundleIdentifier {
            result.append((bundle, stored.source))
        }
        if let known = KnownAppIdentity.match(appName: appName, bundleIdentifier: nil) {
            for bundle in known.bundleIdentifiers where !result.contains(where: { $0.0 == bundle }) {
                result.append((bundle, nil))
            }
        }
        return result
    }

    /// App Store names are often longer than the banner's ("WhatsApp
    /// Messenger" vs "WhatsApp"): accept equal or "name + separator" prefix.
    nonisolated static func name(_ appName: String, matches app: AppStoreApp) -> Bool {
        let wanted = ApplicationIndex.normalize(appName)
        let actual = ApplicationIndex.normalize(app.trackName)
        guard !wanted.isEmpty else { return false }
        if actual == wanted { return true }
        return [" ", ":", " -", " –", " —"].contains { actual.hasPrefix(wanted + $0) }
    }

    private func canRetry(_ key: String) -> Bool {
        guard let until = retryAfter[key] else { return true }
        return now() >= until
    }

    private func scheduleRefresh(_ bundle: String) {
        guard refreshing[bundle] == nil else { return }
        refreshing[bundle] = Task { @MainActor [weak self] in
            _ = await self?.artwork(for: bundle, verifyingName: nil, appName: nil, mappingSource: nil)
            self?.refreshing[bundle] = nil
        }
    }

    private func record(_ event: String) {
        lastEvent = event
        Log.app.info("[AppIcons] \(event, privacy: .public)")
    }
}

/// Turns full-bleed App Store artwork into an icon on the macOS app-icon
/// grid: the official image, masked with the standard continuous corner and
/// centered on a transparent canvas, so it sits at the same optical size as
/// installed apps' icons. The artwork itself is not altered.
@MainActor
enum OfficialArtworkRenderer {
    static let canvas: CGFloat = 256

    static func pngData(from artwork: NSImage) -> Data? {
        let side = AppIconGrid.tileSide(canvas: canvas)
        let view = Image(nsImage: artwork)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: AppIconGrid.cornerRadius(tile: side), style: .continuous))
            .frame(width: canvas, height: canvas)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let cgImage = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }

    /// A user's icon as-is (already shaped, e.g. an app's .icns), on the
    /// canvas without masking. Single bitmap representation.
    static func pngData(fromIcon icon: NSImage) -> Data? {
        let side = Int(canvas)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
