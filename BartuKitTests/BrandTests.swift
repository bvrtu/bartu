import AppKit
import Foundation
import Testing
@testable import BartuKit

@Suite("Brand")
struct BrandTests {
    private static let infoPlist = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Bartu/Info.plist")

    @Test func privacyLineMatchesInfoPlist() throws {
        let plist = try #require(NSDictionary(contentsOf: Self.infoPlist))
        #expect(plist["NSHumanReadableCopyright"] as? String == BrandAssets.privacyLine)
    }

    @Test func semanticColorsAreReadableOnTheIsland() {
        for tint in [StatusContent.Tint.green, .orange, .red, .indigo] {
            let color = AccentPolicy.semanticComponents(tint)!
            #expect(color.contrast(with: .black) >= ArtworkPalette.minimumContrast, "\(tint)")
        }
        #expect(AccentPolicy.semanticComponents(.none) == nil) // chrome stays white
    }

    @Test func artworkAccentFallsBackToAccessible() {
        let dark = PaletteColor(red: 0.1, green: 0.05, blue: 0.3)
        #expect(ArtworkPalette.accessible(dark).contrast(with: .black) >= ArtworkPalette.minimumContrast)
    }

    @MainActor @Test func menuBarSymbolsExist() {
        #expect(NSImage(systemSymbolName: AppSymbol.menuBar, accessibilityDescription: nil) != nil)
        #expect(NSImage(systemSymbolName: AppSymbol.menuBarNeedsPermission, accessibilityDescription: nil) != nil)
        #expect(AppSymbol.menuBarImage(needsPermission: false)?.isTemplate == true)
    }

    @Test func noPlaceholderLinks() {
        // Links appear only once real pages exist.
        for url in [BrandAssets.websiteURL, BrandAssets.supportURL].compactMap({ $0 }) {
            #expect(url.scheme == "https")
            #expect(!(url.host ?? "").contains("example"))
        }
    }
}
