import SwiftUI

/// Brand assets that aren't names (see `ProductIdentity`) or symbols (see
/// `AppSymbol`). The app icon itself lives in the app target's asset
/// catalog; everything drawn in code is here, so a rebrand touches one file
/// plus the icon set.
enum BrandAssets {
    /// Asset catalog name of the app icon (`ASSETCATALOG_COMPILER_APPICON_NAME`).
    static let appIconName = "AppIcon"

    /// The privacy line shown in Finder's Get Info / About. It must match
    /// `NSHumanReadableCopyright` in Info.plist (tests compare them).
    static let privacyLine = "No analytics or telemetry. Notification and clipboard content stay on this Mac."

    /// Product website / support pages: none published yet. Views show these
    /// links only when set, so nothing points at a placeholder.
    static let websiteURL: URL? = nil
    static let supportURL: URL? = nil

    /// Onboarding / About mark: a MacBook lid with its notch, drawn (no
    /// bitmap, adapts to any size).
    struct NotchMark: View {
        var width: CGFloat = 72

        var body: some View {
            let height = width * 56 / 72
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: width * 0.22, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.1)], startPoint: .top, endPoint: .bottom))
                    .frame(width: width, height: height)
                NotchShape(flareRadius: width * 0.07, bottomRadius: width * 0.14)
                    .fill(.black)
                    .frame(width: width * 0.61, height: width * 0.25)
            }
            .accessibilityHidden(true)
        }
    }
}
