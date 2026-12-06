#if DEBUG
import AppKit
import SwiftUI

/// Renders island views offscreen to PNG (`~/Library/Caches/<bundle>/Renders`)
/// so visual reviews never need a screen capture — only our own pixels,
/// never whatever is on the user's screen behind the island.
@MainActor
enum DebugRenderer {
    static var directory: URL {
        ProductPaths.standard.debugRenders
    }

    static func render<V: View>(_ view: V, size: CGSize, name: String) {
        let content = view
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(Color(white: 0.32))
            .environment(\.colorScheme, .dark)
            .environment(\.islandStaticLayout, true)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            Log.app.error("[Render] \(name, privacy: .public) failed")
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(name).png")
        try? png.write(to: url)
        Log.app.info("[Render] \(url.path, privacy: .public)")
    }

    /// A notification as a floating pill (displays without a notch).
    /// ImageRenderer dims the whole view when it contains a multi-
    /// representation icon (NSWorkspace icons); on screen it's fine. Renders
    /// use a single-bitmap copy.
    static func flattened(_ icon: NSImage?) -> NSImage? {
        guard let icon else { return nil }
        let side = 128
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return icon }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(rep)
        return image
    }

    static func renderNotification(_ notification: CapturedNotification, geometry: NotchGeometry, name: String,
                                   mode: IslandPresentationMode = .notificationPeek, queued: Int = 0) {
        let notification = flattened(notification.appIcon).map {
            notification.withIcon($0, source: notification.iconSource, remoteBundleIdentifier: nil, confidence: notification.identityConfidence)
        } ?? notification
        let layout = IslandLayoutCalculator.layout(for: NotificationDisplayModel(notification: notification),
                                                   geometry: geometry, widthPreference: .automatic, mode: mode)
        let shape: AnyShape = geometry.isPill
            ? AnyShape(RoundedRectangle(cornerRadius: min(22, layout.expandedSize.height / 2), style: .continuous))
            : AnyShape(NotchShape(flareRadius: layout.flareRadius, bottomRadius: layout.expandedBottomRadius))
        let view = shape.fill(Color.black)
            .frame(width: layout.expandedSize.width, height: layout.expandedSize.height)
            .overlay(alignment: .top) {
                NotificationContentView(notification: notification, layout: layout, isHovering: false, onClose: {})
                    .padding(.leading, layout.metrics.leadingPadding)
                    .padding(.trailing, layout.metrics.trailingPadding)
                    .padding(.top, layout.contentTopInset)
            }
            .clipShape(shape)
            .background(alignment: .top) {
                if queued > 0 {
                    NotificationStackHint(count: queued, width: layout.expandedSize.width - 2 * layout.flareRadius)
                        .offset(y: layout.expandedSize.height - 1)
                }
            }
            .padding(.top, geometry.islandTopInset)
        render(view, size: CGSize(width: layout.expandedSize.width + 40, height: layout.expandedSize.height + 30), name: name)
    }

    /// Visualizer styles with synthetic levels (no audio capture).
    static func renderVisualizers() {
        for style in [VisualizerStyle.bars, .wave] {
            for (tag, tint) in [("white", Color.white), ("accent", Color(red: 1, green: 0.35, blue: 0.55))] {
                let view = IslandLevelsView(levels: [0.9, 0.7, 0.45, 0.6, 0.25], style: style, tint: tint)
                    .frame(width: 22, height: 16).padding(6).background(Color.black)
                    .scaleEffect(5, anchor: .topLeading).frame(width: 170, height: 140, alignment: .topLeading)
                render(view, size: CGSize(width: 170, height: 140), name: "visualizer-\(style.rawValue)-\(tag)")
            }
        }
    }

    /// The island shell + activity content for `activity`, as on screen.
    static func renderActivity(_ activity: IslandActivity, interaction: IslandInteractionState, geometry: NotchGeometry,
                               coordinator: IslandCoordinator, services: DashboardServices, name: String,
                               context: DashboardContext = DashboardContext(),
                               nowPlaying: NowPlayingModule? = nil, artwork: NowPlayingArtworkProvider? = nil,
                               mediaOptions: MediaDisplayOptions = MediaDisplayOptions(),
                               appearance: IslandAppearance = .classicBlack) {
        guard let layout = ActivityLayout.layout(for: activity, interaction: interaction, geometry: geometry, context: context) else { return }
        let shape: AnyShape = geometry.isPill
            ? AnyShape(RoundedRectangle(cornerRadius: min(22, layout.size.height / 2), style: .continuous))
            : AnyShape(NotchShape(flareRadius: layout.flareRadius, bottomRadius: layout.bottomRadius))
        let accent = appearance == .mediaAccent ? artwork?.accent : nil
        let view = IslandShellFill(appearance: appearance, bridgeHeight: geometry.isPill ? 0 : geometry.notchHeight, accent: accent)
            .clipShape(shape)
            .frame(width: layout.size.width, height: layout.size.height)
            .overlay(alignment: .top) {
                ActivityContentView(activity: activity, layout: layout, coordinator: coordinator,
                                    nowPlaying: nowPlaying, artwork: artwork, dashboard: services)
                    .environment(\.islandMediaOptions, mediaOptions)
            }
            .clipShape(shape)
        render(view, size: CGSize(width: layout.size.width + 40, height: layout.size.height + 20), name: name)
    }
}
#endif
