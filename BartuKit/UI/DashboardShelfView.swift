import AppKit
import SwiftUI

// MARK: - Shelf

struct ShelfView: View {
    let coordinator: IslandCoordinator
    let services: DashboardServices

    var body: some View {
        let shelf = services.shelf
        ZStack {
            if shelf.items.isEmpty {
                dropHint
            } else {
                IslandScroll(axis: .horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(shelf.items.enumerated()), id: \.element.id) { index, item in
                            ShelfTile(item: item, isSelected: shelf.selection.contains(item.id), services: services)
                                .islandStagger(min(index, 8), step: 0.035)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            if coordinator.isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .background(IslandCard(radius: 14))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if let message = services.message {
                Text(message)
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .animation(IslandMotion.control, value: coordinator.isDropTargeted)
        .animation(IslandMotion.value, value: shelf.items.map(\.id))
    }

    private var dropHint: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 22, weight: .regular))
            Text("Drop files here to keep them handy")
                .font(IslandTypography.font(IslandTypography.stripSecondary))
        }
        .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct ShelfTile: View {
    let item: ShelfItem
    let isSelected: Bool
    let services: DashboardServices
    @State private var isHovered = false

    var body: some View {
        let url = item.resolvedURL()
        VStack(spacing: 4) {
            Group {
                if let thumbnail = services.thumbnail(for: item) {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: url.map { NSWorkspace.shared.icon(forFile: $0.path) }
                          ?? NSImage(systemSymbolName: "questionmark.folder", accessibilityDescription: nil)!)
                        .resizable()
                }
            }
            .frame(width: DashboardMetrics.fileIcon, height: DashboardMetrics.fileIcon)
            // Hover lifts the file off the shelf.
            .shadow(color: .black.opacity(isHovered ? 0.55 : 0.3), radius: isHovered ? 8 : 3, y: isHovered ? 5 : 2)
            .scaleEffect(isHovered ? 1.08 : 1)
            .offset(y: isHovered ? -2 : 0)
            Text(item.name)
                .font(IslandTypography.font(IslandTypography.metadata))
                .foregroundStyle(.white.opacity(IslandOpacity.body))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(width: DashboardMetrics.fileTile - 8)
        }
        .padding(4)
        .frame(width: DashboardMetrics.fileTile)
        .background {
            let level = isSelected ? 0.16 : (isHovered ? 0.07 : 0)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(level * 1.3), .white.opacity(level * 0.7)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(isSelected ? 0.3 : level), .clear],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 0.7))
        }
        .overlay(alignment: .topTrailing) {
            if isHovered {
                IslandIconButton(symbol: "xmark.circle.fill", glyphSize: 12, label: "Remove \(item.name) from shelf") {
                    services.shelf.remove([item.id])
                }
                .offset(x: 6, y: -6)
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .islandHover { isHovered = $0 }
        .animation(IslandMotion.control, value: isHovered)
        .onTapGesture(count: 2) { services.open(item) }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            services.shelf.select(item.id, extend: flags.contains(.command), range: flags.contains(.shift))
            // Space previews the selection.
            services.requestKeyFocus()
        }
        .onDrag {
            // Drag back out: the original file (a reference, never a copy).
            guard let url else { return NSItemProvider() }
            return NSItemProvider(contentsOf: url) ?? NSItemProvider()
        }
        .contextMenu {
            let urls = services.scope(for: item)
            Button("Open") { services.open(item) }
            Menu("Open With") {
                ForEach(FileActions.applications(toOpen: urls), id: \.self) { app in
                    Button(FileActions.appName(app)) { FileActions.open(urls, with: app) }
                }
            }
            Button("Quick Look") { services.quickLook(urls) }
            if urls.count == 1, let url = urls.first, NSImage(contentsOf: url) != nil {
                Button("Annotate…") { services.annotate(url) }
            }
            Divider()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects(urls as [NSURL])
            }
            Button(urls.count > 1 ? "Copy Paths" : "Copy Path") { FileActions.copyPaths(urls) }
            Button("Share…") { services.share(urls) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            Divider()
            Button("Remove from Shelf") { services.shelf.remove(services.shelf.selection.contains(item.id) ? services.shelf.selection : [item.id]) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(named: "Open") { services.open(item) }
        .accessibilityAction(named: "Quick Look") { services.quickLook(services.scope(for: item)) }
        .accessibilityAction(named: "Remove") { services.shelf.remove([item.id]) }
    }
}

struct ShelfActions: View {
    let services: DashboardServices

    var body: some View {
        let hasItems = !services.shelf.items.isEmpty
        HStack(spacing: 2) {
            if hasItems {
                let conversions = services.conversions
                if !conversions.isEmpty {
                    Menu {
                        ForEach(conversions) { conversion in
                            Button(conversion.title) { services.convert(conversion) }
                        }
                    } label: {
                        Image(systemName: services.isConverting ? "hourglass" : "wand.and.stars")
                            .font(.system(size: IslandControlSize.glyph, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: IslandControlSize.hitTarget, height: IslandControlSize.hitTarget)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Convert")
                }
                IslandIconButton(symbol: "airplayaudio", isEnabled: services.canAirDrop,
                                 label: services.shelf.selection.isEmpty ? "AirDrop all files" : "AirDrop selected files") {
                    services.airDrop()
                }
                IslandIconButton(symbol: "trash", label: "Clear shelf") { services.shelf.clear() }
            }
        }
    }
}
