import AppKit

/// A text shown in a card below the notch: recognized text (OCR), a
/// translation, or live dictation. Copy is always one click away.
struct TextResult: Equatable, Sendable {
    enum Kind: String, Sendable { case ocr, translation, dictation, message }

    var kind: Kind
    var title: String
    var text: String
    /// Secondary line: source text, language pair, hint.
    var detail: String?
    /// Dictation in progress (text updates live).
    var isLive = false

    var symbol: String {
        switch kind {
        case .ocr: "text.viewfinder"
        case .translation: "translate"
        case .dictation: isLive ? "mic.fill" : "waveform"
        case .message: "info.circle"
        }
    }
}

enum TextResultMetrics {
    static let width: CGFloat = 420
    static var textFont: NSFont { NSFont.systemFont(ofSize: 14) }
    static let maxLines = 6
    static let chromeHeight: CGFloat = 62

    /// Height below the notch for `result`, from real line counts.
    static func heightBelowNotch(for result: TextResult, measurer: TextMeasuring = AppKitTextMeasurer()) -> CGFloat {
        let textWidth = width - 2 * (IslandSpacing.flare + IslandSpacing.panelHorizontal)
        let lines = max(1, min(maxLines, measurer.lineCount(result.text.isEmpty ? " " : result.text, font: textFont, width: textWidth)))
        let detail: CGFloat = result.detail == nil ? 0 : 16
        return chromeHeight + detail + CGFloat(lines) * measurer.lineHeight(textFont)
    }
}
