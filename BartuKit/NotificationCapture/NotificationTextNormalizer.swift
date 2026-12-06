import Foundation

/// Cleans strings read from accessibility elements.
enum NotificationTextNormalizer {
    /// Invisible formatting characters Notification Center and chat apps
    /// insert around names (bidi isolates, zero-width joiners/spaces, BOM).
    private static let invisibleScalars: Set<Unicode.Scalar> = {
        var set = Set<Unicode.Scalar>()
        for range in [0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069] {
            for value in range {
                if let scalar = Unicode.Scalar(value) { set.insert(scalar) }
            }
        }
        set.insert("\u{FEFF}")
        return set
    }()

    /// Removes invisible characters, normalizes to NFC, collapses runs of
    /// spaces / blank lines and trims. Returns `nil` for empty results.
    static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { !invisibleScalars.contains($0) })
        let composed = String(scalars).precomposedStringWithCanonicalMapping

        let lines = composed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { line in
                line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" })
                    .joined(separator: " ")
            }
            .filter { !$0.isEmpty }
        let result = lines.joined(separator: "\n")
        return result.isEmpty ? nil : result
    }

    /// Canonical form used for fingerprints: cleaned, case-folded, single line.
    static func fingerprintComponent(_ text: String?) -> String {
        guard let cleaned = clean(text) else { return "" }
        return cleaned
            .replacingOccurrences(of: "\n", with: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}
