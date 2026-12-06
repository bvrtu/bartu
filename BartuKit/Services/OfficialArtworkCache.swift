import AppKit

/// Disk + memory cache of official App Store artwork, keyed by bundle id:
///
///     ~/Library/Application Support/Bartu/AppIcons/
///       <bundleId>.png    icon, already masked and on the app-icon grid
///       <bundleId>.json   metadata (name, seller, artwork URL, fetch date)
///
/// Entries older than `ttl` are still returned (a stale icon beats a
/// delayed notification); callers refresh them in the background.
@MainActor
final class OfficialArtworkCache {
    struct Metadata: Codable, Equatable, Sendable {
        let bundleIdentifier: String
        let trackName: String
        let sellerName: String?
        let artworkURL: String?
        let fetchedAt: Date
    }

    struct Entry {
        let image: NSImage
        let metadata: Metadata
        let isStale: Bool
    }

    static let defaultTTL: TimeInterval = 30 * 24 * 3600

    static var defaultDirectory: URL {
        ProductPaths.standard.iconCache
    }

    let directory: URL
    let ttl: TimeInterval
    private let now: () -> Date
    private var memory: [String: Entry] = [:]

    init(directory: URL = defaultDirectory, ttl: TimeInterval = defaultTTL, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.ttl = ttl
        self.now = now
    }

    func entry(for bundleIdentifier: String) -> Entry? {
        if let cached = memory[bundleIdentifier] {
            return Entry(image: cached.image, metadata: cached.metadata, isStale: isStale(cached.metadata))
        }
        let (imageURL, metadataURL) = urls(for: bundleIdentifier)
        guard let data = try? Data(contentsOf: metadataURL),
              let metadata = try? JSONDecoder.iso8601.decode(Metadata.self, from: data),
              metadata.bundleIdentifier == bundleIdentifier,
              let image = NSImage(contentsOf: imageURL) else { return nil }
        image.size = NSSize(width: 128, height: 128)
        let entry = Entry(image: image, metadata: metadata, isStale: isStale(metadata))
        memory[bundleIdentifier] = entry
        return entry
    }

    func store(pngData: Data, metadata: Metadata) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (imageURL, metadataURL) = urls(for: metadata.bundleIdentifier)
        try pngData.write(to: imageURL, options: .atomic)
        try JSONEncoder.iso8601.encode(metadata).write(to: metadataURL, options: .atomic)
        memory[metadata.bundleIdentifier] = nil
    }

    func removeAll() {
        memory.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    func cachedBundleIdentifiers() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .map { String($0.dropLast(5)) }
    }

    private func isStale(_ metadata: Metadata) -> Bool {
        now().timeIntervalSince(metadata.fetchedAt) > ttl
    }

    private func urls(for bundleIdentifier: String) -> (URL, URL) {
        // Bundle ids are [A-Za-z0-9.-]; anything else is replaced to stay a plain file name.
        let safe = String(bundleIdentifier.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" })
        return (directory.appendingPathComponent("\(safe).png"), directory.appendingPathComponent("\(safe).json"))
    }
}

extension JSONEncoder {
    static var iso8601: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
