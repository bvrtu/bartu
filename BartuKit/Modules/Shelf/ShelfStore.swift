import AppKit
import Observation

/// How long files stay on the shelf.
enum ShelfRetention: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Memory only; cleared when the app quits (default).
    case untilQuit
    case oneHour
    case oneDay
    case oneWeek

    var id: String { rawValue }

    var label: String {
        switch self {
        case .untilQuit: "Until \(ProductIdentity.displayName) quits"
        case .oneHour: "1 hour"
        case .oneDay: "1 day"
        case .oneWeek: "1 week"
        }
    }

    /// nil = no time limit (until quit).
    var interval: TimeInterval? {
        switch self {
        case .untilQuit: nil
        case .oneHour: 3600
        case .oneDay: 86_400
        case .oneWeek: 604_800
        }
    }

    /// Only timed retention survives relaunch (references are persisted).
    var persists: Bool { self != .untilQuit }
}

/// One file on the shelf: a *reference* (bookmark), never a copy.
struct ShelfItem: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    /// Bookmark data: follows the file if it is moved or renamed.
    let bookmark: Data
    var name: String
    let addedAt: Date
    /// Created by a shelf conversion (lives in the shelf's own cache folder).
    var isGenerated: Bool = false

    /// Resolves the bookmark (nil if the file is gone).
    func resolvedURL() -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale)
        else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// The temporary file shelf.
///
/// - Files are kept as bookmarks (plain, not security-scoped: the app is
///   not sandboxed, so scoped bookmarks would add nothing). Bytes are
///   never duplicated, except for files the user converts on the shelf.
/// - Retention: memory-only by default; timed retention persists the
///   references (not the files) in UserDefaults and prunes on launch / use.
@MainActor
@Observable
final class ShelfStore {
    private(set) var items: [ShelfItem] = []
    var selection: Set<UUID> = []

    @ObservationIgnored var retention: () -> ShelfRetention = { .untilQuit }
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let persistenceKey = "shelfItems"
    /// Where conversions are written (inside the app's caches).
    @ObservationIgnored let generatedDirectory: URL
    static let maxItems = 50

    init(defaults: UserDefaults = .standard,
         generatedDirectory: URL = ProductPaths.standard.shelfFiles) {
        self.defaults = defaults
        self.generatedDirectory = generatedDirectory
    }

    /// Loads persisted references when retention allows it.
    func restore() {
        guard retention().persists,
              let data = defaults.data(forKey: persistenceKey),
              let saved = try? JSONDecoder().decode([ShelfItem].self, from: data) else {
            defaults.removeObject(forKey: persistenceKey)
            return
        }
        items = saved
        prune()
    }

    /// Adds file URLs (directories too). Duplicates (same file) are moved
    /// to the front instead of added twice. Returns the added count.
    @discardableResult
    func add(_ urls: [URL], generated: Bool = false) -> Int {
        var added = 0
        for url in urls where url.isFileURL {
            guard let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { continue }
            let standardized = url.standardizedFileURL
            items.removeAll { $0.resolvedURL()?.standardizedFileURL == standardized }
            items.insert(ShelfItem(id: UUID(), bookmark: bookmark, name: url.lastPathComponent,
                                   addedAt: now(), isGenerated: generated), at: 0)
            added += 1
        }
        if items.count > Self.maxItems { items.removeLast(items.count - Self.maxItems) }
        save()
        return added
    }

    func remove(_ ids: Set<UUID>) {
        let removed = items.filter { ids.contains($0.id) }
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        deleteGenerated(removed)
        save()
    }

    func clear() {
        deleteGenerated(items)
        items = []
        selection = []
        save()
    }

    /// Drops items whose file is gone or whose retention expired.
    func prune() {
        let limit = retention().interval
        let expired = items.filter { item in
            if let limit, now().timeIntervalSince(item.addedAt) > limit { return true }
            return item.resolvedURL() == nil
        }
        guard !expired.isEmpty else { return }
        remove(Set(expired.map(\.id)))
    }

    func urls(for ids: Set<UUID>) -> [URL] {
        items.filter { ids.contains($0.id) }.compactMap { $0.resolvedURL() }
    }

    /// Click / ⌘-click / ⇧-click selection.
    func select(_ id: UUID, extend: Bool, range: Bool) {
        if range, let anchor = items.firstIndex(where: { selection.contains($0.id) }),
           let target = items.firstIndex(where: { $0.id == id }) {
            selection = Set(items[min(anchor, target)...max(anchor, target)].map(\.id))
        } else if extend {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = selection == [id] ? [] : [id]
        }
    }

    /// Retention changed: persist or forget the references.
    func retentionChanged() {
        save()
        prune()
    }

    private func save() {
        if retention().persists, let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: persistenceKey)
        } else {
            defaults.removeObject(forKey: persistenceKey)
        }
    }

    /// Converted files are ours; originals are never touched.
    private func deleteGenerated(_ removed: [ShelfItem]) {
        for item in removed where item.isGenerated {
            if let url = item.resolvedURL(),
               url.resolvingSymlinksInPath().path.hasPrefix(generatedDirectory.resolvingSymlinksInPath().path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
