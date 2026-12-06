import CoreGraphics

/// Spacing density (Settings › Appearance). Affects padding and dashboard
/// geometry — never typography.
enum IslandDensity: String, CaseIterable, Identifiable, Codable, Sendable {
    case compact, balanced, comfortable

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Scale for dashboard geometry and padding.
    var scale: CGFloat {
        switch self {
        case .compact: 0.9
        case .balanced: 1
        case .comfortable: 1.1
        }
    }
}

/// What a dashboard currently shows (drives its size).
struct DashboardContext: Equatable, Sendable {
    var shelfCount = 0
    var clipboardRows = 0
    var timerCount = 0
    var eventRows = 0
    var reminderRows = 0
    var hasWeather = false
    var mirrorActive = false
    var homeModules = 3
    var density: IslandDensity = .balanced
    /// The expanded music panel has a lyrics row.
    var hasLyrics = false
    /// The expanded music panel shows the full Lyrics view.
    var lyricsMode = false

    /// Largest plausible content (for the panel's fixed window size).
    static let maximum = DashboardContext(shelfCount: 50, clipboardRows: 60, timerCount: 10, eventRows: 20, reminderRows: 20,
                                          hasWeather: true, mirrorActive: true, homeModules: 6, density: .comfortable,
                                          hasLyrics: true, lyricsMode: true)
}

/// Content-adaptive dashboard sizes. Each tab has its own shape — Shelf
/// wide and shallow, Clipboard taller, Timers compact — sized from what it
/// shows and clamped to a minimum / maximum; the shell morphs between them.
enum DashboardSizing {
    struct Bounds: Equatable {
        let preferred: CGSize
        let minimum: CGSize
        let maximum: CGSize

        var clamped: CGSize {
            CGSize(width: min(max(preferred.width, minimum.width), maximum.width),
                   height: min(max(preferred.height, minimum.height), maximum.height))
        }
    }

    /// Tab bar + gaps above the content, and padding below.
    static let chrome: CGFloat = DashboardMetrics.tabBarHeight + 10 + 12

    /// Body width (without flares) and height below the notch.
    static func bounds(for tab: DashboardTab, context: DashboardContext) -> Bounds {
        let s = context.density.scale
        func size(_ width: CGFloat, _ height: CGFloat) -> CGSize { CGSize(width: width * s, height: height * s) }
        switch tab {
        case .home:
            let rows: CGFloat = context.homeModules > 2 ? 2 : 1
            return Bounds(preferred: size(440, chrome + HomeMetrics.contentHeight(rows: rows)),
                          minimum: size(400, 150), maximum: size(460, 280))
        case .shelf:
            let content: CGFloat = context.shelfCount == 0 ? 74 : 98
            return Bounds(preferred: size(context.shelfCount > 5 ? 560 : 500, chrome + content),
                          minimum: size(440, 130), maximum: size(580, 170))
        case .clipboard:
            let rows = CGFloat(max(2, min(6, context.clipboardRows)))
            return Bounds(preferred: size(420, chrome + 34 + 30 + rows * (DashboardMetrics.rowHeight + 2)),
                          minimum: size(400, 200), maximum: size(440, 360))
        case .calendar:
            // Schedule + reminders; each section shows an empty line when empty.
            let content = 22 + CGFloat(max(1, min(context.eventRows, 5))) * 36
                + 22 + CGFloat(max(1, min(context.reminderRows, 5))) * 24
            return Bounds(preferred: size(420, chrome + content), minimum: size(400, 170), maximum: size(440, 380))
        case .today:
            let content: CGFloat = context.hasWeather ? 152 : 110 // weather card (incl. attribution row) / empty state
            return Bounds(preferred: size(420, chrome + content), minimum: size(400, 150), maximum: size(440, 220))
        case .timers:
            let rows = CGFloat(min(context.timerCount, 4))
            let content: CGFloat = 30 + (rows == 0 ? 36 : 12 + rows * 54)
            return Bounds(preferred: size(420, chrome + content), minimum: size(400, 130), maximum: size(440, 320))
        case .stats:
            return Bounds(preferred: size(440, chrome + 216), minimum: size(420, 250), maximum: size(460, 300))
        case .tools:
            // Tool row + the colour / mirror panels (preview 142 + status row).
            let content: CGFloat = 38 + 176
            return Bounds(preferred: size(context.mirrorActive ? 460 : 420, chrome + content),
                          minimum: size(400, 200), maximum: size(480, 300))
        }
    }

    static func size(for tab: DashboardTab, context: DashboardContext) -> CGSize {
        bounds(for: tab, context: context).clamped
    }
}
