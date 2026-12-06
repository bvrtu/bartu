import SwiftUI

/// The source app's icon on the app-icon grid.
///
/// `size` is the icon's canvas. Real macOS icons (and our drawn ones) keep
/// their own shape with transparent padding around it — no extra tile or
/// border is added. The monogram fallback uses the same grid, so every
/// variant has the same optical size.
struct AppIconView: View {
    let icon: NSImage?
    let appName: String
    let size: CGFloat

    var body: some View {
        ZStack {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .aspectRatio(contentMode: .fit)
                    // New artwork (e.g. the official icon arriving late) cross-fades in.
                    .id(ObjectIdentifier(icon))
                    .transition(.opacity)
            } else {
                MonogramIconView(appName: appName, size: size)
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
