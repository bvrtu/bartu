import SwiftUI

/// Home's vertical rhythm (also used by `DashboardSizing`).
enum HomeMetrics {
    static let cardHeight: CGFloat = 86
    static let cardSpacing: CGFloat = 8
    /// Cards → shortcut row.
    static let shortcutsGap: CGFloat = 12
    static let shortcutHeight: CGFloat = 26
    /// Extra air under the shortcut row, on top of the panel's bottom
    /// padding, so the pills don't crowd the shell's rounded bottom edge.
    static let shortcutsBottom: CGFloat = 8

    static func contentHeight(rows: CGFloat) -> CGFloat {
        rows * cardHeight + (rows - 1) * cardSpacing + shortcutsGap + shortcutHeight + shortcutsBottom
    }
}

/// Glanceable modules on Home (show / hide / reorder in Settings).
enum HomeModule: String, CaseIterable, Identifiable, Codable, Sendable {
    case nowPlaying, nextEvent, reminders, timer, weather, battery, agent

    var id: String { rawValue }
    var title: String {
        switch self {
        case .nowPlaying: "Now Playing"
        case .nextEvent: "Next Event"
        case .reminders: "Reminders"
        case .timer: "Timer"
        case .weather: "Weather"
        case .battery: "Battery"
        case .agent: "Agents"
        }
    }

    static let defaults: [HomeModule] = [.nowPlaying, .nextEvent, .reminders, .timer, .weather, .battery, .agent]

    /// A saved order plus modules added since it was saved, each inserted
    /// after its predecessor in `defaults` (not at the end, where the
    /// four-card limit would hide it).
    static func merged(saved: [HomeModule]) -> [HomeModule] {
        var order = saved
        for (index, module) in defaults.enumerated() where !order.contains(module) {
            let anchor = defaults[..<index].last { order.contains($0) }
            let position = anchor.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            order.insert(module, at: position)
        }
        return order
    }
}

/// Home: the default deliberate expansion of the idle notch. A few
/// adaptive cards — only those with something to say — and a row of
/// shortcuts into the other tabs. Not a grid of settings panels.
struct HomeView: View {
    let services: DashboardServices
    let coordinator: IslandCoordinator
    let nowPlaying: NowPlayingModule?
    let power: () -> PowerState?

    private struct Card: Identifiable {
        let id: HomeModule
        let symbol: String
        let title: String
        let detail: String
        var tint: Color = .white
        var tab: DashboardTab?
    }

    /// Cards with content, in the user's order; at most four.
    private var cards: [Card] {
        var result: [Card] = []
        for module in services.homeModules {
            switch module {
            case .nowPlaying:
                if let media = nowPlaying?.current {
                    result.append(Card(id: module, symbol: media.isPlaying ? "waveform" : "pause.fill", title: media.title,
                                       detail: media.artist ?? media.player.applicationName,
                                       tint: Color(red: 1, green: 0.3, blue: 0.48)))
                }
            case .nextEvent:
                if services.calendarEnabled(), let calendar = services.calendar {
                    if calendar.access != .granted {
                        result.append(Card(id: module, symbol: "calendar", title: "Calendar", detail: "Connect Calendar & Reminders", tab: .calendar))
                    } else if let event = calendar.nextEvent {
                        let minutes = Int(event.start.timeIntervalSinceNow / 60)
                        let when = minutes <= 0 ? "Now" : minutes < 60 ? "in \(minutes) min" : event.start.formatted(date: .omitted, time: .shortened)
                        let color = event.color.count >= 3 ? Color(red: event.color[0], green: event.color[1], blue: event.color[2])
                            : IslandTint.color(.red)
                        result.append(Card(id: module, symbol: "calendar", title: event.title, detail: when, tint: color, tab: .calendar))
                    } else {
                        result.append(Card(id: module, symbol: "calendar", title: "No more events", detail: "Today", tab: .calendar))
                    }
                }
            case .reminders:
                if services.calendarEnabled(), let calendar = services.calendar, calendar.access == .granted {
                    let open = calendar.reminders.filter { !$0.isCompleted }
                    result.append(Card(id: module, symbol: "checklist", title: open.first?.title ?? "All done",
                                       detail: open.isEmpty ? "No reminders due today" : open.count == 1 ? "1 reminder due today" : "\(open.count) reminders due today",
                                       tint: IslandTint.color(.orange), tab: .calendar))
                }
            case .timer:
                if let timer = services.timers?.primary {
                    let now = Date()
                    let text = timer.remaining(at: now).map(TimerFormat.clock) ?? TimerFormat.stopwatch(timer.elapsed(at: now))
                    result.append(Card(id: module, symbol: timer.symbol, title: text, detail: timer.title,
                                       tint: IslandTint.color(.orange), tab: .timers))
                }
            case .weather:
                if services.weatherEnabled(), let weather = services.weather?.snapshot {
                    result.append(Card(id: module, symbol: weather.condition.symbol, title: weather.temperatureText,
                                       detail: "\(weather.condition.text) · H \(Int(weather.high.rounded()))° L \(Int(weather.low.rounded()))°",
                                       tint: Color(red: 0.4, green: 0.72, blue: 1), tab: .today))
                }
            case .battery:
                if let power = power() {
                    result.append(Card(id: module, symbol: power.isCharging ? "bolt.fill" : "battery.75percent",
                                       title: StatusFormat.percent(power.charge),
                                       detail: power.isPluggedIn ? (power.isCharged ? "Charged" : "Charging") : "On battery",
                                       tint: power.isCharging ? IslandTint.color(.green) : .white))
                }
            case .agent:
                if let agent = services.extensions?.activities.values
                    .filter({ $0.state != nil && !$0.key.hasPrefix(ExtensionHub.registrationPrefix) })
                    .max(by: { $0.updatedAt < $1.updatedAt }) {
                    result.append(Card(id: module, symbol: agent.displaySymbol, title: agent.title,
                                       detail: "\(agent.source) · \(agent.state?.label ?? "")"))
                }
            }
        }
        return Array(result.prefix(4))
    }

    var body: some View {
        let cards = cards
        VStack(alignment: .leading, spacing: HomeMetrics.shortcutsGap) {
            if cards.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles").foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    Text(Date(), format: .dateTime.weekday(.wide).day().month())
                        .font(IslandTypography.font(IslandTypography.title))
                        .foregroundStyle(.white.opacity(IslandOpacity.primary))
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: HomeMetrics.cardSpacing), GridItem(.flexible(), spacing: HomeMetrics.cardSpacing)], spacing: HomeMetrics.cardSpacing) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                        HomeCard(symbol: card.symbol, title: card.title, detail: card.detail, tint: card.tint) {
                            if let tab = card.tab { coordinator.openDashboard(tab) }
                        }
                        .islandStagger(index)
                    }
                }
            }
            shortcuts
                .padding(.bottom, HomeMetrics.shortcutsBottom)
                .islandStagger(cards.count)
        }
    }

    private var shortcuts: some View {
        HStack(spacing: 6) {
            HomeShortcut(symbol: "tray.full", label: services.shelf.items.isEmpty ? "Shelf" : "Shelf · \(services.shelf.items.count)") {
                coordinator.openDashboard(.shelf)
            }
            HomeShortcut(symbol: "doc.on.clipboard", label: "Clipboard") { coordinator.openDashboard(.clipboard, keyFocus: true) }
            HomeShortcut(symbol: "timer", label: "Timer") { coordinator.openDashboard(.timers) }
            HomeShortcut(symbol: "eyedropper.halffull", label: "Tools") { coordinator.openDashboard(.tools) }
            Spacer(minLength: 0)
        }
    }
}

/// A glanceable card: symbol, one strong line, one quiet line.
private struct HomeCard: View {
    let symbol: String
    let title: String
    let detail: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(tint.opacity(0.18)))
                    .shadow(color: tint.opacity(0.45), radius: 6)
                    .islandParallax(1)
                Spacer(minLength: 0)
                Text(title)
                    .font(IslandTypography.font(IslandTypography.stripTitle).monospacedDigit())
                    .foregroundStyle(.white.opacity(IslandOpacity.primary))
                    .lineLimit(1)
                Text(detail)
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: HomeMetrics.cardHeight, maxHeight: HomeMetrics.cardHeight, alignment: .topLeading)
            .background {
                // The card's own colour, glowing from behind its symbol.
                RadialGradient(colors: [tint.opacity(0.2), tint.opacity(0.05), .clear],
                               center: UnitPoint(x: 0.12, y: 0.15), startRadius: 2, endRadius: 170)
                    .clipShape(RoundedRectangle(cornerRadius: IslandRadius.tile, style: .continuous))
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(IslandSurfaceStyle(kind: .tile))
        .accessibilityLabel("\(title), \(detail)")
    }
}

private struct HomeShortcut: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .font(IslandTypography.font(IslandTypography.metadata))
                .padding(.horizontal, 9)
                .frame(height: HomeMetrics.shortcutHeight)
        }
        .buttonStyle(IslandSurfaceStyle(kind: .chip))
    }
}
