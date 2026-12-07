import Testing
@testable import BartuKit

@MainActor
@Suite("Themes")
struct IslandThemeTests {
    @Test func decodingKeepsLengthAndSpacesAndEndsOnTheText() {
        let text = "Yarın görüşürüz, unutma"
        let frame = IslandDecodingText.frame(text, progress: 0.3, seed: 7)
        #expect(frame.count == text.count)
        #expect(zip(frame, text).allSatisfy { !$1.isWhitespace || $0 == $1 })
        #expect(frame.hasPrefix(String(text.prefix(6))))
        #expect(IslandDecodingText.frame(text, progress: 1, seed: 7) == text)
    }

    @Test func plasmaStaysInRange() {
        for column in 0..<60 {
            for row in 0..<20 {
                let (index, level) = AsciiField.plasma(column: column, row: row, time: Double(column), count: AsciiField.ramp.count)
                #expect((0..<AsciiField.ramp.count).contains(index))
                #expect((0...1).contains(level))
            }
        }
    }

    @Test func rainStaysInRange() {
        for column in 0..<40 {
            let (index, level) = AsciiField.rain(column: column, row: 5, rows: 20, time: 3.3, count: AsciiField.rainGlyphs.count)
            #expect((0..<AsciiField.rainGlyphs.count).contains(index))
            #expect((0...1).contains(level))
        }
    }

    @Test func monospacedThemes() {
        #expect(IslandTheme.ascii.isMonospaced && IslandTheme.terminal.isMonospaced)
        #expect(!IslandTheme.standard.isMonospaced && !IslandTheme.neon.isMonospaced)
        #expect(IslandTheme.terminal.tint != nil && IslandTheme.ascii.tint == nil)
    }
}
