import AppKit

/// The product's own symbols (menu bar, onboarding, About). Swapping the
/// brand mark means changing these, not hunting through views.
///
/// Feature symbols inside the island (play, battery, calendar…) are not
/// brand: they stay next to the feature.
enum AppSymbol {
    /// Menu bar icon while everything works: a screen with its top band —
    /// the island — filled. Product-neutral (Bartu is more than
    /// notifications), monochrome, template.
    static let menuBar = "rectangle.topthird.inset.filled"
    /// Menu bar icon when Accessibility isn't granted (the core can't run).
    static let menuBarNeedsPermission = "exclamationmark.triangle"
    /// Fallback if a symbol is missing on this macOS.
    static let menuBarFallback = "rectangle.topthird.inset"

    /// Template image for the status item.
    @MainActor
    static func menuBarImage(needsPermission: Bool) -> NSImage? {
        let name = needsPermission ? menuBarNeedsPermission : menuBar
        let image = NSImage(systemSymbolName: name, accessibilityDescription: ProductIdentity.displayName)
            ?? NSImage(systemSymbolName: menuBarFallback, accessibilityDescription: ProductIdentity.displayName)
        image?.isTemplate = true
        return image
    }
}
