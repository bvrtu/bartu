import CoreGraphics

/// Sizes for non-notification activities. The notch always stays centered
/// and the camera area empty.
///
/// - `compactHUD` / `compactMedia`: "wings" left and right of the notch at
///   exactly notch height.
/// - `mediaStrip`: hovered music (or a track change) — the wings plus a
///   slim strip below the notch with title · artist and progress.
/// - `mediaPanel`: expanded music — artwork, metadata, controls, scrubber.
struct ActivityLayout: Equatable {
    enum Style: Equatable { case compactHUD, compactMedia, mediaStrip, mediaPanel, compactStatus, statusStrip, dashboard, compactTimer, timerStrip, textCard, externalCard, idleApproach, idleGlance }

    let style: Style
    /// Shell size including the flares.
    let size: CGSize
    let flareRadius: CGFloat
    let bottomRadius: CGFloat
    let wingWidth: CGFloat
    let notchSize: CGSize

    var heightBelowNotch: CGFloat { size.height - notchSize.height }
    /// Island body width without the flares.
    var bodyWidth: CGFloat { size.width - 2 * flareRadius }

    static func layout(for activity: IslandActivity, interaction: IslandInteractionState, geometry: NotchGeometry,
                       context: DashboardContext = DashboardContext()) -> ActivityLayout? {
        let notch = geometry.notchRect.size
        switch activity.content {
        case .notification:
            return nil
        case .hud:
            return compact(.compactHUD, wing: HUDMetrics.wingWidth, notch: notch)
        case .dashboard(let tab):
            return dashboard(tab, notch: notch, context: context)
        case .timer:
            // Peek-first: hovering the wings reveals pause / +1 min / cancel
            // without opening the Timers dashboard.
            guard interaction == .hovered else { return compact(.compactTimer, wing: TimerMetrics.wingWidth, notch: notch) }
            let body = max(StatusMetrics.stripMinWidth, notch.width + 2 * TimerMetrics.wingWidth)
            return ActivityLayout(
                style: .timerStrip,
                size: CGSize(width: body + 2 * IslandSpacing.flare, height: notch.height + TimerMetrics.stripHeightBelowNotch),
                flareRadius: IslandSpacing.flare, bottomRadius: IslandRadius.stripBottom,
                wingWidth: TimerMetrics.wingWidth, notchSize: notch
            )
        case .stats:
            return compact(.compactTimer, wing: TimerMetrics.wingWidth, notch: notch)
        case .idle(.approach):
            // The notch grows just enough to feel alive.
            return ActivityLayout(
                style: .idleApproach,
                size: CGSize(width: notch.width + 2 * IdleMetrics.approachGrowth.width + 2 * IdleMetrics.flare,
                             height: notch.height + IdleMetrics.approachGrowth.height),
                flareRadius: IdleMetrics.flare, bottomRadius: IdleMetrics.approachRadius,
                wingWidth: 0, notchSize: notch
            )
        case .idle(.glance):
            var layout = compact(.idleGlance, wing: IdleMetrics.glanceWing, notch: notch)
            layout = ActivityLayout(style: .idleGlance, size: layout.size, flareRadius: layout.flareRadius,
                                    bottomRadius: layout.bottomRadius, wingWidth: layout.wingWidth, notchSize: notch)
            return layout
        case .external(let external):
            let showsCard = interaction == .hovered || interaction == .expanded || interaction == .interacting
                || activity.presentation == .peek || external.state?.needsAttention == true
            guard showsCard else { return compact(.compactTimer, wing: TimerMetrics.wingWidth, notch: notch) }
            var below: CGFloat = 60
            if external.subtitle != nil { below += 17 }
            if external.progress != nil { below += 12 }
            if !external.actions.isEmpty || external.app != nil { below += 36 }
            let body = max(380, notch.width + 2 * MediaMetrics.wingWidth)
            return ActivityLayout(
                style: .externalCard,
                size: CGSize(width: body + 2 * IslandSpacing.flare, height: notch.height + below),
                flareRadius: IslandSpacing.flare, bottomRadius: IslandRadius.panelBottom,
                wingWidth: TimerMetrics.wingWidth, notchSize: notch
            )
        case .textResult(let result):
            let body = max(TextResultMetrics.width, notch.width + 2 * MediaMetrics.wingWidth)
            return ActivityLayout(
                style: .textCard,
                size: CGSize(width: body + 2 * IslandSpacing.flare,
                             height: notch.height + TextResultMetrics.heightBelowNotch(for: result)),
                flareRadius: IslandSpacing.flare, bottomRadius: IslandRadius.panelBottom,
                wingWidth: MediaMetrics.wingWidth, notchSize: notch
            )
        case .status(let status):
            guard status.usesStrip else { return compact(.compactStatus, wing: StatusMetrics.wingWidth, notch: notch) }
            if status.kind == .deviceConnected {
                // Room for the name next to every ring (L, R, Case).
                let rings = CGFloat(status.levels.count) * (StatusMetrics.deviceRing + 12)
                let body = max(StatusMetrics.deviceCardMinWidth, notch.width + 2 * StatusMetrics.wingWidth, 270 + rings)
                return ActivityLayout(
                    style: .statusStrip,
                    size: CGSize(width: body + 2 * IslandSpacing.flare, height: notch.height + StatusMetrics.deviceCardHeightBelowNotch),
                    flareRadius: IslandSpacing.flare, bottomRadius: IslandRadius.panelBottom,
                    wingWidth: StatusMetrics.wingWidth, notchSize: notch
                )
            }
            let body = max(StatusMetrics.stripMinWidth, notch.width + 2 * StatusMetrics.wingWidth)
            return ActivityLayout(
                style: .statusStrip,
                size: CGSize(width: body + 2 * IslandSpacing.flare, height: notch.height + (status.levels.isEmpty
                    ? StatusMetrics.stripHeightBelowNotch : StatusMetrics.stripWithLevelsHeightBelowNotch)),
                flareRadius: IslandSpacing.flare, bottomRadius: IslandRadius.stripBottom,
                wingWidth: StatusMetrics.wingWidth, notchSize: notch
            )
        case .nowPlaying:
            switch interaction {
            case .expanded, .interacting:
                return panel(notch: notch, lyrics: context.hasLyrics, fullLyrics: context.hasLyrics && context.lyricsMode)
            case .hovered:
                return strip(notch: notch)
            case .compact, .idle:
                return activity.presentation == .peek ? strip(notch: notch) : compact(.compactMedia, wing: MediaMetrics.wingWidth, notch: notch)
            }
        }
    }

    static func compact(_ style: Style, wing: CGFloat, notch: CGSize) -> ActivityLayout {
        ActivityLayout(
            style: style,
            size: CGSize(width: notch.width + 2 * wing + 2 * IslandSpacing.flare, height: notch.height),
            flareRadius: IslandSpacing.flare, bottomRadius: min(notch.height / 2, IslandRadius.compactBottom),
            wingWidth: wing, notchSize: notch
        )
    }

    static func strip(notch: CGSize) -> ActivityLayout {
        let body = max(MediaMetrics.stripMinWidth, notch.width + 2 * MediaMetrics.wingWidth)
        return ActivityLayout(
            style: .mediaStrip,
            size: CGSize(width: body + 2 * IslandSpacing.flare, height: notch.height + MediaMetrics.stripHeightBelowNotch),
            flareRadius: IslandSpacing.flare, bottomRadius: IslandRadius.stripBottom,
            wingWidth: MediaMetrics.wingWidth, notchSize: notch
        )
    }

    static func panel(notch: CGSize, lyrics: Bool = false, fullLyrics: Bool = false) -> ActivityLayout {
        let body = max(MediaMetrics.panelWidth, notch.width + 2 * MediaMetrics.wingWidth)
        let extra = fullLyrics ? LyricsMetrics.height + 14 : (lyrics ? MediaMetrics.lyricsRow : 0)
        let below = MediaMetrics.panelHeightBelowNotch + extra
        return ActivityLayout(
            style: .mediaPanel,
            size: CGSize(width: body + 2 * IslandSpacing.flare, height: notch.height + below),
            flareRadius: IslandSpacing.flare, bottomRadius: IslandRadius.panelBottom,
            wingWidth: MediaMetrics.wingWidth, notchSize: notch
        )
    }

    /// Content-adaptive dashboard (see `DashboardSizing`).
    static func dashboard(_ tab: DashboardTab, notch: CGSize, context: DashboardContext = DashboardContext()) -> ActivityLayout {
        let size = DashboardSizing.size(for: tab, context: context)
        let body = max(size.width, notch.width + 2 * MediaMetrics.wingWidth)
        return ActivityLayout(
            style: .dashboard,
            size: CGSize(width: body + 2 * IslandSpacing.flare, height: notch.height + size.height),
            flareRadius: IslandSpacing.flare, bottomRadius: IslandRadius.panelBottom,
            wingWidth: MediaMetrics.wingWidth, notchSize: notch
        )
    }

    /// Collapsed state the shell grows out of / shrinks into.
    var collapsedSize: CGSize { notchSize }

    /// Rect inside a panel (AppKit coordinates, origin bottom-left).
    func rect(inPanelOfSize panel: CGSize) -> CGRect {
        CGRect(x: (panel.width - size.width) / 2, y: panel.height - size.height, width: size.width, height: size.height)
    }
}
