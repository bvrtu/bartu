import SwiftUI

/// Content row inside the island, for any presentation mode.
///
///     [icon]  Melis                        [iPhone] WhatsApp  2
///             Kahve alıp geliyorum
///
/// Hierarchy: sender → message → source metadata → count. The close control
/// is an overlay on the icon's corner: invisible until the pointer is on the
/// island, soft then, full when pointed at directly. It never takes a
/// layout column, so nothing moves when it appears. Sizes come from
/// `layout.metrics`, styles from `IslandDesign`.
struct NotificationContentView: View {
    let notification: CapturedNotification
    let layout: IslandLayout
    let isHovering: Bool
    let onClose: () -> Void
    var previews: LinkPreviewProvider? = nil
    var onAction: (NotificationAction) -> Void = { _ in }
    var onLink: (URL) -> Void = { _ in }

    private var metrics: IslandMetrics { layout.metrics }

    @Environment(\.islandStaticLayout) private var isStatic
    @State private var iconArrived = false

    /// The app icon's own colour, lighting the card from behind the icon.
    private var accent: Color? {
        notification.appIcon.flatMap(ArtworkPalette.accent(of:)).map { Color(nsColor: $0) }
    }

    var body: some View {
        let display = NotificationDisplayModel(notification: notification)
        // A tall group reads top-down: the icon sits beside the sender, not
        // in the middle of the rows.
        HStack(alignment: layout.showsGroupRows ? .top : .center, spacing: 0) {
            AppIconView(icon: notification.appIcon, appName: notification.appName, size: layout.iconSize)
                .shadow(color: (accent ?? .clear).opacity(0.55), radius: layout.iconSize * 0.28)
                // The icon lands first: a quick spring from small, slightly turned.
                .scaleEffect(iconArrived || isStatic ? 1 : 0.55)
                .rotationEffect(.degrees(iconArrived || isStatic ? 0 : -14))
                .background {
                    if let accent {
                        RadialGradient(colors: [accent.opacity(0.2), accent.opacity(0.06), .clear],
                                       center: .center, startRadius: 2, endRadius: layout.iconSize * 4.2)
                            .frame(width: layout.iconSize * 9, height: layout.iconSize * 9)
                            .allowsHitTesting(false)
                    }
                }
                .onAppear {
                    guard !isStatic else { return }
                    withAnimation(IslandMotion.iconLand) { iconArrived = true }
                }
                .overlay(alignment: .topLeading) {
                    CloseControl(isIslandHovered: isHovering, action: onClose)
                        // Sit on the visible tile's corner, not the canvas corner.
                        .offset(x: -layout.iconSize * 0.04, y: -layout.iconSize * 0.04)
                }
                .padding(.trailing, metrics.iconTextSpacing)
                .accessibilityHidden(true)

            textStack(display)
        }
        .frame(width: layout.contentSize.width, height: layout.contentSize.height, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(display))
        .accessibilityHint("Opens \(display.caption ?? "the app")")
        .accessibilityAction(named: "Dismiss", onClose)
        .accessibilityActions {
            ForEach(notification.actions) { action in
                Button(action.title) { onAction(action) }
            }
            ForEach(notification.links, id: \.self) { url in
                Button("Open \(NotificationLinks.displayDomain(url))") { onLink(url) }
            }
        }
    }

    private func textStack(_ display: NotificationDisplayModel) -> some View {
        VStack(alignment: .leading, spacing: metrics.lineSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: metrics.captionSpacing) {
                IslandDecodingText(text: display.primary)
                    .font(IslandTypography.font(metrics.titleFont))
                    .foregroundStyle(.white.opacity(IslandOpacity.primary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(2)

                Spacer(minLength: 0)

                if display.caption != nil || display.showsIPhoneGlyph {
                    IslandSourceLabel(
                        name: display.caption, showsIPhoneGlyph: display.showsIPhoneGlyph,
                        isEmphasized: isHovering, width: display.caption == nil ? nil : layout.captionWidth
                    )
                    .layoutPriority(1)
                }
                if let badge = display.badgeCount {
                    let capHeight = metrics.titleFont.capHeight
                    IslandCountBadge(count: badge)
                        .alignmentGuide(.firstTextBaseline) { dimensions in
                            dimensions[VerticalAlignment.center] + capHeight / 2
                        }
                }
            }

            if layout.showsSecondary, let secondary = display.secondary {
                Text(secondary)
                    .font(IslandTypography.font(metrics.subtitleFont))
                    .foregroundStyle(.white.opacity(IslandOpacity.body))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            if layout.showsGroupRows {
                NotificationGroupRows(rows: display.groupRows, metrics: metrics)
                    .transition(.opacity)
            } else if let body = display.body, !body.isEmpty {
                IslandDecodingText(text: body, duration: 0.8)
                    .font(IslandTypography.font(metrics.bodyFont))
                    .foregroundStyle(.white.opacity(IslandOpacity.body))
                    .lineLimit(layout.bodyLineLimit)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if layout.showsFooter {
                NotificationFooterView(notification: notification, previews: previews, showsTime: !layout.showsGroupRows,
                                       onAction: onAction, onLink: onLink)
                    .padding(.top, NotificationFooterMetrics.gap - metrics.lineSpacing)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func accessibilityLabel(_ display: NotificationDisplayModel) -> String {
        var parts: [String] = []
        if let caption = display.caption {
            parts.append(display.showsIPhoneGlyph ? "\(caption), from iPhone" : caption)
        }
        parts.append(display.primary)
        if let secondary = display.secondary { parts.append(secondary) }
        if let body = display.body, !body.isEmpty { parts.append(body) }
        if let badge = display.badgeCount { parts.append("\(badge) notifications") }
        return parts.joined(separator: ". ")
    }
}

/// Dismiss control on the icon's corner: hidden → soft (pointer on the
/// island) → full (pointer on the control).
private struct CloseControl: View {
    let isIslandHovered: Bool
    let action: () -> Void
    @State private var isDirectlyHovered = false

    var body: some View {
        let size = IslandControlSize.closeDisc
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(.white.opacity(isDirectlyHovered ? 1 : 0.85))
                .frame(width: size, height: size)
                .background(
                    Circle().fill(Color(white: isDirectlyHovered ? 0.36 : 0.24))
                        .overlay(Circle().strokeBorder(.black.opacity(0.7), lineWidth: 1))
                )
                .contentShape(Circle().inset(by: -5))
        }
        .buttonStyle(IslandPressStyle())
        .opacity(isDirectlyHovered ? 1 : (isIslandHovered ? 0.6 : 0))
        .allowsHitTesting(isIslandHovered)
        .islandHover(inset: 5) { isDirectlyHovered = $0 && isIslandHovered }
        .animation(IslandMotion.control, value: isIslandHovered)
        .animation(IslandMotion.control, value: isDirectlyHovered)
        .accessibilityLabel("Dismiss notification")
    }
}

/// The expanded view of a merged group: each recent message on its own
/// row, newest last, with its relative time. The compact peek keeps
/// showing only the newest message and a count.
private struct NotificationGroupRows: View {
    let rows: [GroupedMessage]
    let metrics: IslandMetrics

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: NotificationGroupMetrics.rowGap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(row.body ?? row.title ?? "")
                            .font(IslandTypography.font(metrics.bodyFont))
                            .foregroundStyle(.white.opacity(index == rows.count - 1 ? IslandOpacity.body : IslandOpacity.secondary))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(NotificationFooterView.relative(row.receivedAt, now: context.date))
                            .font(IslandTypography.font(IslandTypography.metadata))
                            .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(rows.count) messages")
    }
}
