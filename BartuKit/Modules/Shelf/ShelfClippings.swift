import AppKit
import Foundation

/// Text, links and images put on the shelf become small files in the
/// shelf's own cache folder (so they drag, share and Quick Look like any
/// file). They are deleted with the shelf item; originals are never
/// involved.
enum ShelfClippings {
    /// A readable, safe file name from free text ("Meeting notes for….txt").
    static func fileName(for text: String, fallback: String, ext: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let cleaned = firstLine.unicodeScalars
            .map { CharacterSet(charactersIn: "/:\\?%*|\"<>").contains($0) || CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
            .joined()
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let base = cleaned.isEmpty ? fallback : String(cleaned.prefix(40))
        return base + "." + ext
    }

    /// A unique URL in `directory` (adds " 2", " 3"… when taken).
    static func uniqueURL(in directory: URL, name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) \(index).\(ext)")
            index += 1
        }
        return candidate
    }

    static func writeText(_ text: String, into directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = uniqueURL(in: directory, name: fileName(for: text, fallback: "Text", ext: "txt"))
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// A `.webloc`, the Finder's own link file (opens in the browser).
    static func writeLink(_ link: URL, into directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = fileName(for: link.host ?? link.absoluteString, fallback: "Link", ext: "webloc")
        let url = uniqueURL(in: directory, name: name)
        let data = try PropertyListSerialization.data(fromPropertyList: ["URL": link.absoluteString], format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func writeImage(_ png: Data, into directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = uniqueURL(in: directory, name: "Image.png")
        try png.write(to: url, options: .atomic)
        return url
    }
}

extension ShelfStore {
    /// Puts free text on the shelf as a text file.
    @discardableResult
    func addText(_ text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = try? ShelfClippings.writeText(text, into: generatedDirectory) else { return false }
        return add([url], generated: true) > 0
    }

    @discardableResult
    func addLink(_ link: URL) -> Bool {
        guard let url = try? ShelfClippings.writeLink(link, into: generatedDirectory) else { return false }
        return add([url], generated: true) > 0
    }

    @discardableResult
    func addImage(_ png: Data) -> Bool {
        guard let url = try? ShelfClippings.writeImage(png, into: generatedDirectory) else { return false }
        return add([url], generated: true) > 0
    }

    /// A clipboard entry, as the closest shelf item.
    @discardableResult
    func add(_ item: ClipboardItem) -> Bool {
        switch item.kind {
        case .file: return add(item.fileURLs) > 0
        case .image: return item.imageData.map(addImage) ?? false
        case .link: return (item.text.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }).map(addLink) ?? false
        case .text: return item.text.map(addText) ?? false
        }
    }
}

/// `@image cat`, `@link`, `@text`, `@file` narrow clipboard search by kind.
enum ClipboardQuery {
    static let tokens: [String: ClipboardItem.Kind] = [
        "@text": .text, "@txt": .text,
        "@link": .link, "@url": .link, "@links": .link,
        "@image": .image, "@img": .image, "@images": .image,
        "@file": .file, "@files": .file,
    ]

    static func parse(_ query: String) -> (kind: ClipboardItem.Kind?, needle: String) {
        var kind: ClipboardItem.Kind?
        var words: [Substring] = []
        for word in query.split(separator: " ") {
            if let token = tokens[word.lowercased()] { kind = token } else { words.append(word) }
        }
        return (kind, words.joined(separator: " ").lowercased())
    }
}

extension ClipboardStore {
    /// Several entries on the pasteboard as one: files together, text and
    /// links joined by new lines. Images can't be combined and are skipped.
    /// Returns how many entries were combined.
    @discardableResult
    func copyTogether(_ ids: [UUID]) -> Int {
        let chosen = ids.compactMap { id in items.first { $0.id == id } }
        let files = chosen.filter { $0.kind == .file }
        let texts = chosen.filter { $0.kind == .text || $0.kind == .link }
        if files.count == chosen.count, !files.isEmpty {
            let urls = files.flatMap(\.fileURLs)
            copyToPasteboard(ClipboardItem(id: UUID(), kind: .file, text: urls.map(\.path).joined(separator: "\n"),
                                           imageData: nil, capturedAt: now(), sourceBundleIdentifier: nil))
            return files.count
        }
        guard !texts.isEmpty else { return 0 }
        let joined = texts.compactMap(\.text).joined(separator: "\n")
        copyToPasteboard(ClipboardItem(id: UUID(), kind: .text, text: joined, imageData: nil, capturedAt: now(), sourceBundleIdentifier: nil))
        return texts.count
    }
}
