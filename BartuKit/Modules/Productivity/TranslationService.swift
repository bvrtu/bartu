import AppKit
import ApplicationServices
import NaturalLanguage
import Translation

/// Selected text → translation, on-device only (Apple Translation with
/// installed languages). Nothing is sent anywhere; there is no network
/// provider.
@MainActor
final class TranslationService {
    enum Failure: Error, Equatable {
        case noSelection
        case sameLanguage
        case languageNotInstalled(String)
        case failed
    }

    /// Target language (default: the user's first preferred language).
    var target: () -> Locale.Language = { Locale.Language(identifier: Locale.preferredLanguages.first ?? "en") }
    /// Replaced in tests.
    var translate: (_ text: String, _ source: Locale.Language, _ target: Locale.Language) async throws -> String = TranslationService.appleTranslate

    /// Selected text of the focused element in the frontmost app, via the
    /// Accessibility API (read-only; the clipboard is not touched).
    static func selectedText() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(4000))
    }

    static func detectLanguage(_ text: String) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
    }

    /// Picks the target: the preferred language, or English when the text
    /// already is in the preferred language.
    static func targetLanguage(for source: Locale.Language?, preferred: Locale.Language) -> Locale.Language {
        guard let source, source.languageCode == preferred.languageCode else { return preferred }
        return Locale.Language(identifier: preferred.languageCode?.identifier == "en" ? "es" : "en")
    }

    func translateSelection(_ text: String?) async -> Result<TextResult, Failure> {
        guard let text, !text.isEmpty else { return .failure(.noSelection) }
        let source = Self.detectLanguage(text)
        let target = Self.targetLanguage(for: source, preferred: target())
        guard let source else { return .failure(.failed) }
        do {
            let translated = try await translate(text, source, target)
            let pair = "\(Self.name(source)) → \(Self.name(target))"
            return .success(TextResult(kind: .translation, title: "Translation · \(pair)", text: translated,
                                       detail: String(text.prefix(140))))
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(.failed)
        }
    }

    static func name(_ language: Locale.Language) -> String {
        let code = language.languageCode?.identifier ?? "?"
        return Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code
    }

    /// Apple Translation with installed languages only.
    static func appleTranslate(_ text: String, source: Locale.Language, target: Locale.Language) async throws -> String {
        guard #available(macOS 26.0, *) else { throw Failure.failed }
        let status = await LanguageAvailability().status(from: source, to: target)
        switch status {
        case .installed: break
        case .supported: throw Failure.languageNotInstalled("\(name(source)) → \(name(target))")
        default: throw Failure.failed
        }
        let session = TranslationSession(installedSource: source, target: target)
        return try await session.translate(text).targetText
    }

    static func message(for failure: Failure) -> TextResult {
        let text: String = switch failure {
        case .noSelection: "Select some text first, then press ⌃⌥⌘T."
        case .sameLanguage: "The text is already in the target language."
        case .languageNotInstalled(let pair): "\(pair) isn't downloaded. Add it in System Settings › General › Language & Region › Translation Languages."
        case .failed: "This text couldn't be translated on this Mac."
        }
        return TextResult(kind: .message, title: "Translation", text: text)
    }
}
