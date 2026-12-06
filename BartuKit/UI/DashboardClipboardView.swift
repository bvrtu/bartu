import AppKit
import SwiftUI

// MARK: - Clipboard

struct ClipboardView: View {
    let services: DashboardServices
    let hasKeyFocus: Bool

    var body: some View {
        @Bindable var clipboard = services.clipboard
        let items = clipboard.visibleItems
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    SearchText(query: clipboard.query, showsCaret: hasKeyFocus)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(Capsule().fill(.white.opacity(0.1)))
                IslandIconButton(symbol: clipboard.privateMode ? "eye.slash.fill" : "eye", glyphSize: 11,
                                 label: clipboard.privateMode ? "Resume recording" : "Private mode (pause recording)") {
                    clipboard.privateMode.toggle()
                }
            }
            if clipboard.privateMode {
                Label("Private mode — new copies aren't recorded", systemImage: "eye.slash")
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                    .transition(.opacity)
            }
            chips
            if clipboard.selection.count > 1 {
                HStack(spacing: 8) {
                    Text("\(clipboard.selection.count) selected")
                        .font(IslandTypography.font(IslandTypography.metadata))
                        .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                    Spacer(minLength: 0)
                    Button("Copy Together") {
                        clipboard.copyTogether(clipboard.selection)
                        clipboard.selection = []
                    }
                    .buttonStyle(IslandSurfaceStyle(kind: .prominent))
                    .font(IslandTypography.font(IslandTypography.metadata))
                    Button("Clear") { clipboard.selection = [] }
                        .buttonStyle(IslandSurfaceStyle(kind: .capsule))
                        .font(IslandTypography.font(IslandTypography.metadata))
                }
                .controlSize(.small)
                .transition(.opacity)
            }
            if items.isEmpty {
                Text(clipboard.items.isEmpty ? "Copied text, links, images and files appear here." : "No matches")
                    .font(IslandTypography.font(IslandTypography.stripSecondary))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    IslandScroll {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { item in
                                ClipboardRow(item: item, isHighlighted: clipboard.highlighted == item.id, services: services)
                                    .id(item.id)
                            }
                        }
                    }
                    .onChange(of: clipboard.highlighted) { _, id in
                        if let id { withAnimation(IslandMotion.control) { proxy.scrollTo(id, anchor: .center) } }
                    }
                }
            }
        }
    }

    /// Kind filters, then boards, on their own row: labels keep their full
    /// width (they were squeezed to "…" beside the search field) and the row
    /// scrolls sideways when there are many boards.
    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                filterChips
                if !services.clipboard.boards.isEmpty {
                    Rectangle().fill(.white.opacity(0.15)).frame(width: 1, height: 14).padding(.horizontal, 6)
                    boardChips
                }
            }
        }
    }

    private var boardChips: some View {
        let clipboard = services.clipboard
        let options: [(String, UUID?)] = [("All items", nil)] + clipboard.boards.map { ($0.name, $0.id) }
        return HStack(spacing: 2) {
            ForEach(options, id: \.1) { title, id in
                Button {
                    clipboard.boardFilter = id
                } label: {
                    Label(title, systemImage: id == nil ? "tray.full" : "folder")
                        .font(IslandTypography.font(IslandTypography.metadata))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                }
                .buttonStyle(IslandSurfaceStyle(kind: .tab(selected: clipboard.boardFilter == id)))
                .accessibilityAddTraits(clipboard.boardFilter == id ? .isSelected : [])
            }
        }
        .transition(.opacity)
    }

    private var filterChips: some View {
        let clipboard = services.clipboard
        let options: [(String, ClipboardItem.Kind?)] = [("All", nil), ("Text", .text), ("Links", .link), ("Images", .image), ("Files", .file)]
        return HStack(spacing: 2) {
            ForEach(options, id: \.0) { title, kind in
                Button {
                    clipboard.filter = kind
                } label: {
                    Text(title)
                        .font(IslandTypography.font(IslandTypography.metadata))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                }
                .buttonStyle(IslandSurfaceStyle(kind: .tab(selected: clipboard.filter == kind)))
                .accessibilityAddTraits(clipboard.filter == kind ? .isSelected : [])
            }
        }
    }
}

/// Search text typed through the panel's key handling (the app stays
/// inactive, so this is a label + caret rather than a text field).
private struct SearchText: View {
    let query: String
    let showsCaret: Bool

    var body: some View {
        HStack(spacing: 1) {
            Text(query.isEmpty ? "" : query)
                .foregroundStyle(.white)
            if showsCaret {
                TimelineView(.periodic(from: .now, by: 0.55)) { context in
                    Rectangle()
                        .fill(.white.opacity(Int(context.date.timeIntervalSinceReferenceDate / 0.55) % 2 == 0 ? 0.9 : 0))
                        .frame(width: 1.5, height: 15)
                }
            }
            if query.isEmpty {
                Text("Type to search")
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
            }
            Spacer(minLength: 0)
        }
        .font(IslandTypography.font(IslandTypography.stripSecondary))
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Search clipboard history")
        .accessibilityValue(query)
    }
}

struct ClipboardRow: View {
    let item: ClipboardItem
    let isHighlighted: Bool
    let services: DashboardServices
    @State private var isHovered = false

    private var isSelected: Bool { services.clipboard.selection.contains(item.id) }

    var body: some View {
        HStack(spacing: 10) {
            thumbnail
                .overlay(alignment: .bottomTrailing) { sourceBadge }
            Text(item.preview)
                .font(IslandTypography.font(IslandTypography.stripSecondary))
                .foregroundStyle(.white.opacity(IslandOpacity.body))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isHovered || item.isPinned {
                IslandIconButton(symbol: item.isPinned ? "pin.fill" : "pin", glyphSize: 11,
                                 label: item.isPinned ? "Unpin" : "Pin") { services.clipboard.togglePin(item.id) }
            }
            if isHovered {
                IslandIconButton(symbol: "xmark", glyphSize: 10, label: "Delete from history") { services.clipboard.delete(item.id) }
            } else {
                Text(Self.age(of: item.capturedAt))
                    .font(IslandTypography.font(IslandTypography.time))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    .lineLimit(1)
                    .frame(width: 34, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: DashboardMetrics.rowHeight)
        .background {
            let level = isSelected ? 0.18 : (isHighlighted ? 0.14 : (isHovered ? 0.08 : 0))
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(level * 1.3), .white.opacity(level * 0.7)], startPoint: .top, endPoint: .bottom))
        }
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(LinearGradient(colors: [.white.opacity(isSelected ? 0.4 : (isHighlighted || isHovered ? 0.12 : 0)),
                                                  .white.opacity(isSelected ? 0.2 : 0)], startPoint: .top, endPoint: .bottom),
                          lineWidth: isSelected ? 1 : 0.7))
        .contentShape(Rectangle())
        .islandHover { isHovered = $0 }
        .animation(IslandMotion.control, value: isHovered)
        .animation(IslandMotion.control, value: isSelected)
        .onTapGesture {
            // ⌘-click collects entries for Copy Together; a plain click pastes.
            if NSEvent.modifierFlags.contains(.command) {
                services.clipboard.toggleSelection(item.id)
            } else {
                services.paste(item)
            }
        }
        .contextMenu {
            Button("Paste") { services.paste(item) }
            Button("Copy") { services.copy(item) }
            if services.clipboard.selection.count > 1 {
                Button("Copy \(services.clipboard.selection.count) Together") {
                    services.clipboard.copyTogether(services.clipboard.selection)
                    services.clipboard.selection = []
                }
            }
            Button("Quick Look") { services.quickLook(item.previewURLs()) }
            Button("Add to Shelf") { services.addToShelf(item) }
            Menu("File in Board") {
                ForEach(services.clipboard.boards) { board in
                    Button {
                        services.clipboard.file(item.id, in: board.id)
                    } label: {
                        if item.boardID == board.id { Label(board.name, systemImage: "checkmark") } else { Text(board.name) }
                    }
                }
                if !services.clipboard.boards.isEmpty { Divider() }
                Button("New Board") {
                    let board = services.clipboard.createBoard()
                    services.clipboard.file(item.id, in: board.id)
                }
                if item.boardID != nil {
                    Button("Remove from Board") { services.clipboard.file(item.id, in: nil) }
                }
            }
            Divider()
            Button(item.isPinned ? "Unpin" : "Pin") { services.clipboard.togglePin(item.id) }
            Button("Delete") { services.clipboard.delete(item.id) }
        }
        .help(sourceName.map { "Copied from \($0)" } ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.kind.rawValue): \(item.preview)")
        .accessibilityHint("Pastes into the frontmost app")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: item.isPinned ? "Unpin" : "Pin") { services.clipboard.togglePin(item.id) }
    }

    /// "now", "5m", "2h", "3d".
    static func age(of date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86_400: return "\(seconds / 3600)h"
        default: return "\(seconds / 86_400)d"
        }
    }

    private var sourceName: String? {
        item.sourceBundleIdentifier.map { NowPlayingContent.Player.displayName(for: $0) }
    }

    /// The app it was copied from, as a small badge (never a "go to" action:
    /// that can't be done reliably).
    @ViewBuilder
    private var sourceBadge: some View {
        if let bundle = item.sourceBundleIdentifier,
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                .resizable()
                .frame(width: 11, height: 11)
                .offset(x: 3, y: 3)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        let size: CGFloat = 22
        if item.kind == .image, let data = item.imageData, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else if item.kind == .file, let url = item.fileURLs.first {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: size, height: size)
        } else {
            let tint = item.kind == .link ? Color(red: 0.35, green: 0.7, blue: 1) : Color.white
            Image(systemName: item.kind == .link ? "link" : "text.alignleft")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(item.kind == .link ? tint : .white.opacity(IslandOpacity.secondary))
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.2), tint.opacity(0.08)], startPoint: .top, endPoint: .bottom)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [tint.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom), lineWidth: 0.6))
        }
    }
}
