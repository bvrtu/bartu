import Foundation

/// A mirrored iPhone app known to this Mac's notification system.
struct RemoteAppIdentity: Equatable, Sendable {
    /// iOS bundle identifier, e.g. `net.whatsapp.WhatsApp`.
    let bundleIdentifier: String
    /// Per-app storage directory name (UUID) inside the remote store.
    let storageIdentifier: String?
    let displayName: String?
}

/// One delivered notification from a mirrored app's store. Content is only
/// used in memory for matching and never persisted or logged in release.
struct RemoteDeliveredRecord: Equatable, Sendable {
    let title: String?
    let subtitle: String?
    let body: String?
    let date: Date?
}

/// READ-ONLY access to the iPhone Mirroring notification store:
///
///     ~/Library/Group Containers/group.com.apple.UserNotifications/
///       Library/UserNotifications/Remote/default/
///         Library.plist                 NSKeyedArchiver [iOS bundle id: UUID]
///         <UUID>/DeliveredNotifications.plist
///         <UUID>/Categories.plist, AttachmentsList.plist, Attachments/ (sender avatars)
///
/// Observed on macOS 27.0 (26A428). Undocumented: every read is defensive
/// and failures simply mean "no identity from here". Nothing is ever written.
enum RemoteNotificationStore {
    enum Availability: Equatable, Sendable {
        case available
        /// The directory exists but this process may not read it (TCC).
        case permissionRequired(String)
        /// No store (never mirrored, different macOS layout, ...).
        case unavailable(String)

        var label: String {
            switch self {
            case .available: "available"
            case .permissionRequired(let error): "permission required (\(error))"
            case .unavailable(let reason): "unavailable (\(reason))"
            }
        }
    }

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.UserNotifications", isDirectory: true)
            .appendingPathComponent("Library/UserNotifications/Remote/default", isDirectory: true)
    }

    static var libraryURL: URL { directory.appendingPathComponent("Library.plist") }

    static func deliveredURL(storageIdentifier: String, in directory: URL = directory) -> URL {
        directory.appendingPathComponent(storageIdentifier).appendingPathComponent("DeliveredNotifications.plist")
    }

    /// Tries to read `Library.plist` and reports why it failed, if it did.
    static func probe(directory: URL = directory) -> Availability {
        let url = directory.appendingPathComponent("Library.plist")
        do {
            _ = try Data(contentsOf: url)
            return .available
        } catch let error as NSError {
            let underlying = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { " / \($0.domain) \($0.code)" } ?? ""
            let description = "\(error.domain) \(error.code)\(underlying)"
            let posix = (error.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
            if error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError || posix == Int(ENOENT) {
                return .unavailable(description)
            }
            return .permissionRequired(description)
        }
    }

    // MARK: - Library.plist

    /// Decodes `Library.plist` (a keyed archive of a `[String: String]`
    /// dictionary: iOS bundle id → storage UUID).
    static func loadLibrary(from data: Data) throws -> [RemoteAppIdentity] {
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
        unarchiver.requiresSecureCoding = false
        defer { unarchiver.finishDecoding() }
        let root = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey)
        guard let dictionary = root as? [String: Any] else { return [] }
        return dictionary.compactMap { key, value in
            guard isPlausibleBundleIdentifier(key) else { return nil }
            let storage = (value as? String) ?? (value as? UUID)?.uuidString ?? (value as? NSUUID)?.uuidString
            return RemoteAppIdentity(bundleIdentifier: key, storageIdentifier: storage, displayName: nil)
        }
        .sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }

    static func loadLibrary(directory: URL = directory) throws -> [RemoteAppIdentity] {
        try loadLibrary(from: Data(contentsOf: directory.appendingPathComponent("Library.plist")))
    }

    static func isPlausibleBundleIdentifier(_ value: String) -> Bool {
        value.contains(".") && !value.contains(" ") && value.count <= 155
    }

    // MARK: - Delivered notifications

    static func deliveredModificationDate(storageIdentifier: String, in directory: URL = directory) -> Date? {
        let path = deliveredURL(storageIdentifier: storageIdentifier, in: directory).path
        return (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// Delivered records of one app. The archive format is private, so this
    /// walks the raw `$objects` table and extracts the string fields of any
    /// object that looks like a notification (has a title and/or body key).
    static func deliveredRecords(storageIdentifier: String, in directory: URL = directory) -> [RemoteDeliveredRecord] {
        guard let data = try? Data(contentsOf: deliveredURL(storageIdentifier: storageIdentifier, in: directory)) else { return [] }
        return deliveredRecords(fromArchiveData: data)
    }

    static func deliveredRecords(fromArchiveData data: Data) -> [RemoteDeliveredRecord] {
        // Archive references are resolved through the public XML form
        // (`KeyedArchiveTable`), never through private UID types.
        guard let table = KeyedArchiveTable(data: data) else { return [] }
        let objects = table.objects
        func string(_ value: Any?) -> String? { table.string(value).flatMap(NotificationTextNormalizer.clean) }
        func date(_ value: Any?) -> Date? { table.date(value) }

        var records: [RemoteDeliveredRecord] = []
        for object in objects {
            guard let fields = object as? [String: Any] else { continue }
            let keys = Dictionary(uniqueKeysWithValues: fields.keys.map { ($0.lowercased(), $0) })
            func field(_ names: [String]) -> Any? {
                for name in names { if let key = keys[name] { return fields[key] } }
                return nil
            }
            let title = string(field(["title", "apstitle", "alerttitle"]))
            let body = string(field(["body", "message", "alertbody", "apsbody"]))
            guard title != nil || body != nil else { continue }
            records.append(RemoteDeliveredRecord(
                title: title,
                subtitle: string(field(["subtitle", "alertsubtitle"])),
                body: body,
                date: date(field(["date", "deliverydate", "timestamp"]))
            ))
        }
        return records
    }
}
