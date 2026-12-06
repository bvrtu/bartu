import Foundation
import Testing

/// The string catalog is the single source of user-facing text. These
/// checks keep it valid and in step with the source (sync-strings.sh).
@Suite("Localization")
struct LocalizationTests {
    private static let catalogURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Bartu/Localizable.xcstrings")

    private func catalog() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.catalogURL)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func catalogIsValidEnglishSource() throws {
        let catalog = try catalog()
        #expect(catalog["sourceLanguage"] as? String == "en")
        let strings = try #require(catalog["strings"] as? [String: Any])
        #expect(strings.count > 250)
    }

    @Test func userFacingStringsAreExtracted() throws {
        let strings = try #require(try catalog()["strings"] as? [String: Any])
        // Settings, island, menu bar (interpolations become format keys).
        for key in ["Clipboard history", "Save to Shelf", "Keep history after quitting", "Open %@", "Quit %@", "Settings…"] {
            #expect(strings[key] != nil, "missing \(key)")
        }
    }

    @Test func nothingIsStale() throws {
        let strings = try #require(try catalog()["strings"] as? [String: [String: Any]])
        let stale = strings.filter { $0.value["extractionState"] as? String == "stale" }.map(\.key)
        #expect(stale.isEmpty, "stale: \(stale.prefix(10))")
    }
}
