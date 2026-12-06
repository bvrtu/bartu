import AppKit

/// Concrete sizes for presenting one notification on one notch in one mode.
struct IslandLayout: Equatable {
    let mode: IslandPresentationMode
    let metrics: IslandMetrics
    /// Exactly the notch: black on black, invisible against the hardware.
    var collapsedSize: CGSize
    /// Island size when open (including the two top flares).
    var expandedSize: CGSize
    var flareRadius: CGFloat
    var collapsedBottomRadius: CGFloat
    var expandedBottomRadius: CGFloat
    /// Distance from the top edge to the content (clears the camera housing).
    var contentTopInset: CGFloat
    /// Size of the icon + text row.
    var contentSize: CGSize
    var iconSize: CGFloat
    var bodyLineLimit: Int
    /// The generic subtitle line is shown (expanded mode only).
    var showsSecondary: Bool
    /// Expanded mode: time · device · links · actions under the text.
    var showsFooter: Bool = false
    /// Expanded mode of a merged group: one row per recent message.
    var showsGroupRows: Bool = false
    /// Width reserved for the source app name (measured, capped so the name
    /// truncates before the sender does).
    var captionWidth: CGFloat = 0
    /// Without a physical notch there is no black hardware to collapse into,
    /// so the shell fades out as it shrinks.
    var fadesWhenCollapsed: Bool

    /// Island body width without the flares (what the design targets refer to).
    var bodyWidth: CGFloat { expandedSize.width - flareRadius * 2 }
    /// Height below the physical notch.
    var heightBelowNotch: CGFloat { expandedSize.height - collapsedSize.height }

    /// Rect of the open island inside a panel of `panelSize`, in AppKit
    /// view coordinates (origin bottom-left). The island hangs from the top
    /// edge, horizontally centered.
    func expandedIslandRect(inPanelOfSize panelSize: CGSize) -> CGRect {
        CGRect(
            x: (panelSize.width - expandedSize.width) / 2,
            y: panelSize.height - expandedSize.height,
            width: expandedSize.width,
            height: expandedSize.height
        )
    }
}

/// Measures text with the same NSFonts the SwiftUI views render with.
protocol TextMeasuring {
    func singleLineWidth(_ text: String, font: NSFont) -> CGFloat
    func lineCount(_ text: String, font: NSFont, width: CGFloat) -> Int
    func lineHeight(_ font: NSFont) -> CGFloat
}

struct AppKitTextMeasurer: TextMeasuring {
    func singleLineWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    func lineCount(_ text: String, font: NSFont, width: CGFloat) -> Int {
        guard !text.isEmpty, width > 0 else { return 0 }
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return max(1, Int((bounds.height / lineHeight(font)).rounded()))
    }

    func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }
}

/// Intrinsic sizing engine: the island uses only the width its content
/// needs, within the bounds of the current presentation mode.
///
///     width = padding + icon + spacing + widest(first line, subtitle, body)
///
/// If the body fits on one line within `oneLineMaxWidth`, that is the
/// width. Otherwise the body wraps and the width aims for two balanced lines,
/// capped at `multiLineMaxWidth`. `hardMaxWidth` and the screen are never
/// exceeded; the notch (plus a side margin) is the floor.
enum IslandLayoutCalculator {
    static func layout(
        for display: NotificationDisplayModel,
        geometry: NotchGeometry,
        widthPreference: IslandWidthPreference,
        mode: IslandPresentationMode = .notificationPeek,
        measurer: TextMeasuring = AppKitTextMeasurer()
    ) -> IslandLayout {
        let metrics = IslandMetrics.forMode(mode)
        let showsSecondary = metrics.showsSubtitle && display.secondary != nil
        let fixedHorizontal = metrics.leadingPadding + metrics.iconSize + metrics.iconTextSpacing + metrics.trailingPadding

        var bodyWidth = geometry.pixelAligned(width(
            for: display, metrics: metrics, showsSecondary: showsSecondary, geometry: geometry,
            widthPreference: widthPreference, fixedHorizontal: fixedHorizontal, measurer: measurer
        ))
        if mode == .expanded, display.hasExtras {
            // Room for the footer's link / action chips.
            let screenCeiling = geometry.screenFrame.width - NotchStyle.screenEdgeMargin * 2 - NotchStyle.topFlareRadius * 2
            bodyWidth = geometry.pixelAligned(max(bodyWidth, min(fixedHorizontal + NotificationFooterMetrics.minTextWidthWithExtras,
                                                                 metrics.hardMaxWidth, screenCeiling)))
        }
        let textWidth = bodyWidth - fixedHorizontal

        // Height from actual line counts.
        let titleHeight = measurer.lineHeight(metrics.titleFont)
        var textHeight = display.badgeCount == nil ? titleHeight : max(titleHeight, metrics.badgeSize)
        if showsSecondary {
            textHeight += metrics.lineSpacing + measurer.lineHeight(metrics.subtitleFont)
        }
        let lineLimit = max(1, metrics.bodyLineLimit - (showsSecondary ? 1 : 0))
        var bodyLines = 0
        let showsGroupRows = mode == .expanded && !display.groupRows.isEmpty
        if showsGroupRows {
            // The stack: each message on its own row, instead of the newest body.
            let rows = CGFloat(display.groupRows.count)
            textHeight += metrics.lineSpacing + rows * (measurer.lineHeight(metrics.bodyFont) + NotificationGroupMetrics.rowGap)
        } else if let body = display.body, !body.isEmpty {
            bodyLines = min(lineLimit, measurer.lineCount(body, font: metrics.bodyFont, width: textWidth))
            textHeight += metrics.lineSpacing + CGFloat(bodyLines) * measurer.lineHeight(metrics.bodyFont)
        }
        let showsFooter = mode == .expanded
        if showsFooter { textHeight += NotificationFooterMetrics.gap + NotificationFooterMetrics.height }
        let contentHeight = ceil(max(metrics.iconSize, textHeight))
        // A pill has no notch to clear: content starts at its top edge.
        let contentTopInset = (geometry.isPill ? 4 : geometry.notchHeight) + metrics.contentTopGap
        let expandedHeight = contentTopInset + contentHeight + metrics.bottomPadding

        let flare = geometry.isPill ? 0 : NotchStyle.topFlareRadius
        return IslandLayout(
            mode: mode,
            metrics: metrics,
            collapsedSize: geometry.notchRect.size,
            expandedSize: CGSize(width: bodyWidth + flare * 2, height: expandedHeight),
            flareRadius: flare,
            collapsedBottomRadius: min(NotchStyle.collapsedBottomRadiusMax, geometry.notchHeight / 3),
            expandedBottomRadius: min(metrics.bottomRadius, (expandedHeight - geometry.notchHeight) * 0.6 + 6),
            contentTopInset: contentTopInset,
            contentSize: CGSize(width: bodyWidth - metrics.leadingPadding - metrics.trailingPadding, height: contentHeight),
            iconSize: metrics.iconSize,
            bodyLineLimit: max(bodyLines, 1),
            showsSecondary: showsSecondary,
            showsFooter: showsFooter,
            showsGroupRows: showsGroupRows,
            captionWidth: display.caption.map {
                min(measurer.singleLineWidth($0, font: metrics.captionFont), metrics.captionMaxWidth, textWidth * 0.38)
            } ?? 0,
            fadesWhenCollapsed: !geometry.hasPhysicalNotch
        )
    }

    /// Island body width (without flares) for this content and mode.
    static func width(
        for display: NotificationDisplayModel,
        metrics: IslandMetrics,
        showsSecondary: Bool,
        geometry: NotchGeometry,
        widthPreference: IslandWidthPreference,
        fixedHorizontal: CGFloat,
        measurer: TextMeasuring
    ) -> CGFloat {
        let floor = max(metrics.minWidth, geometry.notchWidth + metrics.minimumSideExtension * 2)
        let screenCeiling = geometry.screenFrame.width - NotchStyle.screenEdgeMargin * 2 - NotchStyle.topFlareRadius * 2
        var oneLineCap = metrics.oneLineMaxWidth
        var multiLineCap = metrics.multiLineMaxWidth
        switch widthPreference {
        case .compact:
            oneLineCap = min(oneLineCap, floor + 30)
            multiLineCap = min(multiLineCap, floor + 50)
        case .wide:
            return max(floor, min(metrics.hardMaxWidth, screenCeiling))
        case .automatic, .standard:
            break
        }

        let firstLine = firstLineWidth(display, metrics: metrics, measurer: measurer)
        let secondary = showsSecondary ? display.secondary.map { measurer.singleLineWidth($0, font: metrics.subtitleFont) } ?? 0 : 0
        let body = display.body.map { measurer.singleLineWidth($0, font: metrics.bodyFont) } ?? 0

        let oneLine = fixedHorizontal + max(firstLine, secondary, body)
        let bodyWraps = fixedHorizontal + body > oneLineCap
        let target: CGFloat
        if oneLine <= oneLineCap {
            target = oneLine
        } else if !bodyWraps {
            // Only the sender / subtitle is long: truncate it at the one-line
            // cap rather than widening the island for it.
            target = oneLineCap
        } else {
            // The body wraps: aim for two balanced lines (+ slack for word wrapping).
            let balanced = fixedHorizontal + max(firstLine, secondary, body / 2 + 16)
            target = min(balanced, multiLineCap)
        }
        // The notch (plus margins) is a hard floor, even above the mode's ceiling.
        return max(floor, min(target, metrics.hardMaxWidth, screenCeiling))
    }

    /// True if the expanded mode would show more than the peek: a subtitle,
    /// more body lines, or a sender the peek truncates.
    static func expansionRevealsMore(
        _ display: NotificationDisplayModel,
        geometry: NotchGeometry,
        widthPreference: IslandWidthPreference,
        measurer: TextMeasuring = AppKitTextMeasurer()
    ) -> Bool {
        if display.secondary != nil || display.hasExtras || !display.groupRows.isEmpty { return true }
        let peek = layout(for: display, geometry: geometry, widthPreference: widthPreference, mode: .notificationPeek, measurer: measurer)
        let metrics = peek.metrics
        let textWidth = peek.contentSize.width - peek.iconSize - metrics.iconTextSpacing
        if let body = display.body, !body.isEmpty,
           measurer.lineCount(body, font: metrics.bodyFont, width: textWidth) > peek.bodyLineLimit {
            return true
        }
        let senderRoom = textWidth - (firstLineWidth(display, metrics: metrics, measurer: measurer)
            - measurer.singleLineWidth(display.primary, font: metrics.titleFont))
        return measurer.singleLineWidth(display.primary, font: metrics.titleFont) > senderRoom + 0.5
    }

    /// Sender + source label + badge.
    static func firstLineWidth(_ display: NotificationDisplayModel, metrics: IslandMetrics, measurer: TextMeasuring) -> CGFloat {
        var width = measurer.singleLineWidth(display.primary, font: metrics.titleFont)
        if let caption = display.caption {
            width += metrics.captionSpacing + min(metrics.captionMaxWidth, measurer.singleLineWidth(caption, font: metrics.captionFont))
        }
        if display.showsIPhoneGlyph {
            width += metrics.captionSize + 3
        }
        if display.badgeCount != nil {
            width += metrics.captionSpacing + metrics.badgeSize
        }
        return width
    }

    /// Panel size for a geometry: large enough for the biggest island any
    /// mode can produce, plus margins for shadow and spring overshoot.
    /// Depends only on the geometry, so the window never has to be resized
    /// while content or mode changes.
    static func panelSize(for geometry: NotchGeometry, measurer: TextMeasuring = AppKitTextMeasurer()) -> CGSize {
        let metrics = IslandMetrics.expanded
        let flare = NotchStyle.topFlareRadius
        let screenCeiling = geometry.screenFrame.width - NotchStyle.screenEdgeMargin * 2 - flare * 2
        let bodyWidth = min(max(metrics.hardMaxWidth, geometry.notchWidth + metrics.minimumSideExtension * 2), screenCeiling)

        let title = max(measurer.lineHeight(metrics.titleFont), metrics.badgeSize)
        let text = title + metrics.lineSpacing * 2 + measurer.lineHeight(metrics.subtitleFont)
            + measurer.lineHeight(metrics.bodyFont) * CGFloat(metrics.bodyLineLimit)
            + NotificationFooterMetrics.gap + NotificationFooterMetrics.height
        let content = ceil(max(metrics.iconSize, text))
        let notificationHeight = geometry.notchHeight + metrics.contentTopGap + content + metrics.bottomPadding
        // The expanded media panel must fit too.
        let media = ActivityLayout.panel(notch: geometry.notchRect.size, lyrics: true, fullLyrics: true).size
        let textCard = CGSize(width: TextResultMetrics.width + 2 * IslandSpacing.flare,
                              height: geometry.notchHeight + TextResultMetrics.chromeHeight + 16
                                + CGFloat(TextResultMetrics.maxLines) * measurer.lineHeight(TextResultMetrics.textFont))
        let dashboard = (DashboardTab.allCases.map { ActivityLayout.dashboard($0, notch: geometry.notchRect.size, context: .maximum).size } + [textCard])
            .reduce(CGSize.zero) { CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height)) }
        let margin = NotchStyle.panelMargin
        return CGSize(
            width: ceil(max(bodyWidth + flare * 2, media.width, dashboard.width) + margin * 2),
            height: ceil(max(notificationHeight, media.height, dashboard.height) + margin)
        )
    }
}

extension Comparable {
    func clamped(_ lower: Self, _ upper: Self) -> Self {
        min(max(self, lower), upper)
    }
}
