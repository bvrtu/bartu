import Foundation

/// The object table of an `NSKeyedArchiver` archive, read without private
/// types. Binary plists are converted to the documented XML plist format
/// and parsed with `XMLDocument`, where an archive reference (a
/// `CFKeyedArchiverUID`, which has no public API) is simply
/// `<dict><key>CF$UID</key><integer>n</integer></dict>`. References are then
/// plain `["CF$UID": n]` dictionaries resolved against `$objects`.
///
/// Used for private macOS stores whose classes we can't (and don't want to)
/// unarchive. Any unexpected shape yields no data, never a guess.
struct KeyedArchiveTable {
    let objects: [Any]

    init?(data: Data) {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
              let tree = PlistXML.parse(xml) as? [String: Any],
              let objects = tree["$objects"] as? [Any] else { return nil }
        self.objects = objects
    }

    /// The object index of an archive reference, if `value` is one.
    static func referenceIndex(_ value: Any?) -> Int? {
        guard let dictionary = value as? [String: Any], dictionary.count == 1 else { return nil }
        return dictionary["CF$UID"] as? Int
    }

    /// Follows a reference (other values are returned as they are).
    func resolve(_ value: Any?) -> Any? {
        guard let value else { return nil }
        if let index = Self.referenceIndex(value) {
            return objects.indices.contains(index) ? objects[index] : nil
        }
        return value
    }

    /// A string field (plain, or an archived `NSString` object).
    func string(_ value: Any?) -> String? {
        let resolved = resolve(value)
        if let text = resolved as? String, text != "$null" { return text }
        if let dictionary = resolved as? [String: Any], let text = dictionary["NS.string"] as? String { return text }
        return nil
    }

    /// A date field (plain, an archived `NSDate`, or seconds since 2001).
    func date(_ value: Any?) -> Date? {
        let resolved = resolve(value)
        if let date = resolved as? Date { return date }
        if let dictionary = resolved as? [String: Any], let seconds = dictionary["NS.time"] as? Double {
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
        if let seconds = resolved as? Double { return Date(timeIntervalSinceReferenceDate: seconds) }
        return nil
    }
}

/// Minimal reader for the XML property list format (Apple's DTD), keeping
/// `CF$UID` dictionaries as dictionaries.
enum PlistXML {
    static func parse(_ data: Data) -> Any? {
        guard let document = try? XMLDocument(data: data, options: []),
              let root = document.rootElement(), root.name == "plist",
              let top = root.children?.compactMap({ $0 as? XMLElement }).first else { return nil }
        return value(of: top)
    }

    private static func value(of element: XMLElement) -> Any? {
        let children = element.children?.compactMap { $0 as? XMLElement } ?? []
        switch element.name {
        case "dict":
            var result: [String: Any] = [:]
            var index = 0
            while index + 1 < children.count {
                guard children[index].name == "key", let key = children[index].stringValue else { return nil }
                result[key] = value(of: children[index + 1])
                index += 2
            }
            return result
        case "array": return children.compactMap(value(of:))
        case "string": return element.stringValue ?? ""
        case "integer": return element.stringValue.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        case "real": return element.stringValue.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        case "true": return true
        case "false": return false
        case "date": return element.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) }
        case "data": return element.stringValue.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
        default: return nil
        }
    }
}
