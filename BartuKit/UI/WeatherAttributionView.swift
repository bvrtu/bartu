import SwiftUI

/// The weather provider's required attribution: its combined mark (image
/// URL from the provider's attribution API, light or dark variant for the
/// background) and a link to its legal / data-sources page. Nothing is
/// drawn locally in place of the mark; until the attribution has loaded,
/// the service name is shown as text.
struct WeatherAttributionView: View {
    let attribution: WeatherProviderAttribution?
    /// The surface behind it is dark (the island is always dark).
    let onDarkBackground: Bool
    var markHeight: CGFloat = 11
    var textOpacity: Double = 0.55

    var body: some View {
        HStack(spacing: 6) {
            if let attribution {
                AsyncImage(url: onDarkBackground ? attribution.markForDarkBackgroundURL : attribution.markForLightBackgroundURL) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Text(attribution.serviceName)
                    }
                }
                .frame(height: markHeight)
                .accessibilityLabel(attribution.serviceName)
                Link("Legal", destination: attribution.legalPageURL)
                    .accessibilityLabel("\(attribution.serviceName) legal attribution and data sources")
                    .help(attribution.legalPageURL.absoluteString)
            } else {
                Text("Apple Weather")
            }
        }
        .font(.system(size: 9))
        .foregroundStyle(onDarkBackground ? Color.white.opacity(textOpacity) : Color.secondary)
        .tint(onDarkBackground ? Color.white.opacity(textOpacity + 0.15) : Color.accentColor)
    }
}
