import AppKit
import CoreText

/// Fonts bundled with BartuKit (Resources/Fonts), registered on first use
/// for this process only.
///
/// Pixelify Sans — SIL Open Font License 1.1, see PixelifySans-OFL.txt.
enum IslandFonts {
    private final class BundleToken {}

    nonisolated(unsafe) private static var registered = false

    static func registerIfNeeded() {
        guard !registered else { return }
        registered = true
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: BundleToken.self)
        #endif
        for name in ["PixelifySans"] {
            guard let url = bundle.url(forResource: name, withExtension: "ttf") else {
                Log.app.error("[Fonts] \(name, privacy: .public).ttf missing from \(bundle.bundlePath, privacy: .public)")
                continue
            }
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                Log.app.error("[Fonts] \(name, privacy: .public) not registered: \(String(describing: error?.takeRetainedValue()), privacy: .public)")
            }
        }
    }

    /// Pixelify Sans at a weight (named instances of the variable font).
    static func pixel(size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        registerIfNeeded()
        let name = weight >= .bold ? "PixelifySans-Regular_Bold"
            : weight >= .semibold ? "PixelifySans-Regular_SemiBold"
            : weight >= .medium ? "PixelifySans-Regular_Medium" : "PixelifySans-Regular"
        return NSFont(name: name, size: size) ?? NSFont(name: "PixelifySans-Regular", size: size)
    }
}
