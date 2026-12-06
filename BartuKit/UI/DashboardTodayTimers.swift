import SwiftUI

// MARK: - Weather

struct TodayView: View {
    let services: DashboardServices

    var body: some View {
        IslandScroll {
            VStack(alignment: .leading, spacing: 12) {
                if services.weatherEnabled(), let weather = services.weather {
                    WeatherCard(weather: weather)
                } else {
                    EmptyTab(symbol: "cloud.sun", text: "Turn on Weather in Settings to see the forecast here.", services: services)
                }
            }
            .padding(.bottom, 4)
        }
        .task {
            if services.weatherEnabled() { await services.weather?.refreshIfNeeded() }
        }
    }
}

// MARK: - Calendar (schedule, reminders)

struct CalendarView: View {
    let services: DashboardServices

    var body: some View {
        IslandScroll {
            VStack(alignment: .leading, spacing: 12) {
                if services.calendarEnabled(), let calendar = services.calendar {
                    if calendar.access == .granted {
                        ScheduleSection(calendar: calendar)
                        RemindersSection(calendar: calendar)
                    } else {
                        ConnectCalendar(calendar: calendar, services: services)
                    }
                } else {
                    EmptyTab(symbol: "calendar.badge.clock",
                             text: "Turn on Calendar in Settings to see your events and reminders here.", services: services)
                }
            }
            .padding(.bottom, 4)
        }
        .task { services.calendar?.refresh() }
    }
}

private struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(IslandTypography.font(IslandTypography.metadata))
            .tracking(0.6)
            .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
    }
}

private struct WeatherCard: View {
    let weather: WeatherModule

    var body: some View {
        if let snapshot = weather.snapshot {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: snapshot.condition.symbol)
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 26))
                            .frame(width: 34)
                            .shadow(color: WeatherMood.tint(snapshot.kind, isDay: snapshot.isDay).opacity(0.7), radius: 10)
                            .symbolEffect(.breathe.pulse.byLayer, options: .repeat(.periodic(delay: 4)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(snapshot.temperatureText)
                                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(IslandOpacity.primary))
                            Text(snapshot.condition.text)
                                .font(IslandTypography.font(IslandTypography.secondary))
                                .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                        }
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("H \(Int(snapshot.high.rounded()))°  L \(Int(snapshot.low.rounded()))°")
                            if let chance = snapshot.precipitationChance {
                                Label("\(chance)%", systemImage: "drop.fill")
                            }
                        }
                        .font(IslandTypography.font(IslandTypography.stripSecondary).monospacedDigit())
                        .foregroundStyle(.white.opacity(IslandOpacity.body))
                    }
                    HStack(spacing: 0) {
                        ForEach(snapshot.hourly, id: \.time) { hour in
                            VStack(spacing: 3) {
                                Text(hour.time, format: .dateTime.hour())
                                    .font(IslandTypography.font(IslandTypography.time))
                                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                                Image(systemName: WeatherCondition(kind: hour.kind).symbol)
                                    .symbolRenderingMode(.multicolor)
                                    .font(.system(size: 12))
                                    .frame(height: 15)
                                Text("\(Int(hour.temperature.rounded()))°")
                                    .font(IslandTypography.font(IslandTypography.time))
                                    .foregroundStyle(.white.opacity(IslandOpacity.body))
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 6) {
                    if weather.isShowingStaleData {
                        Text("Updated \(snapshot.fetchedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    }
                    Spacer(minLength: 0)
                    WeatherAttributionView(attribution: weather.attribution, onDarkBackground: true)
                }
                .padding(.top, 6)
            }
            .padding(10)
            .background(IslandCard(radius: 14, tint: WeatherMood.tint(snapshot.kind, isDay: snapshot.isDay)))
            .task { if weather.attribution == nil { await weather.refreshAttribution() } }
        } else {
            HStack {
                if weather.isLoading { ProgressView().controlSize(.small) }
                Text(weather.lastError ?? (weather.isLoading ? "Loading weather…" : "Choose a city in Settings › Appearance › Today"))
                    .font(IslandTypography.font(IslandTypography.stripSecondary))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
            }
        }
    }
}

private struct ScheduleSection: View {
    let calendar: CalendarModule

    var body: some View {
        let allDay = calendar.events.filter(\.isAllDay)
        let timed = calendar.events.filter { !$0.isAllDay }
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(text: "Today")
            if calendar.events.isEmpty {
                Text("No events today")
                    .font(IslandTypography.font(IslandTypography.stripSecondary))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
            }
            if !allDay.isEmpty {
                HStack(spacing: 6) {
                    ForEach(allDay) { event in
                        Text(event.title)
                            .font(IslandTypography.font(IslandTypography.metadata))
                            .foregroundStyle(.white.opacity(IslandOpacity.body))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .frame(height: 20)
                            .background(Capsule().fill(Color(rgb: event.color).opacity(0.3)))
                    }
                }
            }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(timed) { event in
                        EventRow(event: event, now: context.date, isNext: event.id == calendar.nextEvent?.id)
                    }
                }
            }
        }
    }
}

private struct EventRow: View {
    let event: CalendarEvent
    let now: Date
    let isNext: Bool

    var body: some View {
        let isPast = event.end <= now
        let isNow = event.start <= now && event.end > now
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5).fill(Color(rgb: event.color)).frame(width: 3, height: 26)
                .shadow(color: Color(rgb: event.color).opacity(isPast ? 0 : 0.7), radius: isNow ? 5 : 2)
                .opacity(isPast ? 0.45 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(IslandTypography.font(isNext ? IslandTypography.stripTitle : IslandTypography.stripSecondary))
                    .foregroundStyle(.white.opacity(isPast ? IslandOpacity.tertiary : IslandOpacity.primary))
                    .lineLimit(1)
                Text([event.start.formatted(date: .omitted, time: .shortened) + "–" + event.end.formatted(date: .omitted, time: .shortened),
                      event.location].compactMap { $0 }.joined(separator: " · "))
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isNow {
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 4) {
                        Circle().fill(IslandTint.color(.green)).frame(width: 5, height: 5)
                            .shadow(color: IslandTint.color(.green), radius: 3)
                        Text("Now")
                    }
                    .font(IslandTypography.font(IslandTypography.metadata)).foregroundStyle(IslandTint.color(.green))
                    // How far through the event we are.
                    Capsule().fill(.white.opacity(0.12)).frame(width: 46, height: 3)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color(rgb: event.color))
                                .frame(width: 46 * max(0.04, min(1, now.timeIntervalSince(event.start) / event.end.timeIntervalSince(event.start))))
                        }
                }
            } else if isNext {
                Text(Self.countdown(to: event.start, from: now))
                    .font(IslandTypography.font(IslandTypography.metadata).monospacedDigit())
                    .foregroundStyle(.white.opacity(IslandOpacity.secondary))
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, isNow ? 8 : 0)
        .background {
            if isNow { IslandCard(radius: 10, tint: Color(rgb: event.color)) }
        }
        .accessibilityElement(children: .combine)
    }

    static func countdown(to date: Date, from now: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        return minutes >= 60 ? "in \(minutes / 60) h \(minutes % 60) min" : "in \(minutes) min"
    }
}

private struct RemindersSection: View {
    let calendar: CalendarModule

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(text: "Reminders")
            if calendar.reminders.isEmpty {
                Text("No reminders due today")
                    .font(IslandTypography.font(IslandTypography.stripSecondary))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
            }
            ForEach(calendar.reminders) { reminder in
                Button {
                    calendar.toggleReminder(reminder.id)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: reminder.isCompleted ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 14))
                            .foregroundStyle(reminder.isCompleted ? Color(rgb: reminder.color) : .white.opacity(IslandOpacity.secondary))
                        Text(reminder.title)
                            .font(IslandTypography.font(IslandTypography.stripSecondary))
                            .foregroundStyle(.white.opacity(reminder.isCompleted ? IslandOpacity.tertiary : IslandOpacity.body))
                            .strikethrough(reminder.isCompleted)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if let due = reminder.due {
                            Text(due, format: .dateTime.hour().minute())
                                .font(IslandTypography.font(IslandTypography.time))
                                .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(reminder.title)
                .accessibilityValue(reminder.isCompleted ? "Completed" : "Not completed")
                .accessibilityHint("Toggles completion")
            }
        }
    }
}

private struct ConnectCalendar: View {
    let calendar: CalendarModule
    let services: DashboardServices

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(text: "Calendar")
            if calendar.access == .denied {
                Text("Calendar access is off for \(ProductIdentity.displayName).")
                    .font(IslandTypography.font(IslandTypography.stripSecondary))
                    .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                Button("Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.plain)
                .font(IslandTypography.font(IslandTypography.stripTitle))
                .foregroundStyle(.white)
            } else {
                Text("Show today's events and reminders here. macOS will ask for access.")
                    .font(IslandTypography.font(IslandTypography.stripSecondary))
                    .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                Button("Connect Calendar & Reminders") {
                    Task { await calendar.requestAccess() }
                }
                .buttonStyle(.plain)
                .font(IslandTypography.font(IslandTypography.stripTitle))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .islandLitCapsule(0.12)
            }
        }
    }
}

private struct EmptyTab: View {
    let symbol: String
    let text: String
    let services: DashboardServices

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
            Text(text)
                .font(IslandTypography.font(IslandTypography.stripSecondary))
                .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                .multilineTextAlignment(.center)
            Button("Open Settings") { services.openSettings() }
                .buttonStyle(.plain)
                .font(IslandTypography.font(IslandTypography.stripTitle))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
    }
}

// MARK: - Timers

struct TimersView: View {
    let timers: TimerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(TimerStore.presets, id: \.self) { preset in
                    Button {
                        timers.startCountdown(preset)
                    } label: {
                        Text(TimerFormat.duration(preset).replacingOccurrences(of: " min", with: "m"))
                            .font(IslandTypography.font(IslandTypography.stripTitle).monospacedDigit())
                            .foregroundStyle(.white.opacity(IslandOpacity.primary))
                            .frame(minWidth: 38, minHeight: 28)
                            .islandLitCapsule()
                            .contentShape(Capsule())
                    }
                    .buttonStyle(IslandPressStyle())
                    .accessibilityLabel("Start \(TimerFormat.duration(preset)) timer")
                }
                Spacer(minLength: 0)
                IslandIconButton(symbol: "stopwatch", label: "Start stopwatch") { timers.startStopwatch() }
                IslandIconButton(symbol: "brain.head.profile", label: "Start Pomodoro focus session") { timers.startPomodoro() }
                IslandIconButton(symbol: "clock", label: "Open Clock") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Clock.app"))
                }
            }
            if timers.timers.isEmpty {
                Text("Pick a duration, or start a stopwatch or a 25-minute focus session.")
                    .font(IslandTypography.font(IslandTypography.stripSecondary))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
            } else {
                IslandScroll {
                    VStack(spacing: 4) {
                        ForEach(timers.timers.reversed()) { timer in
                            TimerRow(timer: timer, timers: timers)
                        }
                    }
                }
            }
        }
    }
}

private struct TimerRow: View {
    let timer: IslandTimer
    let timers: TimerStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: timer.isRunning ? 1 : 3600)) { context in
            let now = context.date
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(tint.opacity(timer.isRunning ? 0.14 : 0.05))
                    Circle().stroke(.white.opacity(0.12), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: ringFraction(at: now))
                        .stroke(tint.opacity(timer.isRunning ? 1 : 0.45), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: tint.opacity(timer.isRunning ? 0.7 : 0), radius: 4)
                        .animation(.linear(duration: 1), value: ringFraction(at: now))
                    Image(systemName: timer.symbol).font(.system(size: 12, weight: .bold))
                        .foregroundStyle(timer.isRunning ? tint : .white.opacity(IslandOpacity.secondary))
                }
                .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(timer.remaining(at: now).map(TimerFormat.clock) ?? TimerFormat.stopwatch(timer.elapsed(at: now)))
                        .font(.system(size: 20, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(timer.isRunning ? IslandOpacity.primary : IslandOpacity.secondary))
                        .contentTransition(.numericText(countsDown: timer.segmentDuration != nil))
                    Text(subtitle)
                        .font(IslandTypography.font(IslandTypography.metadata))
                        .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                }
                Spacer(minLength: 0)
                if case .countdown = timer.kind {
                    IslandIconButton(symbol: "goforward.plus", label: "Add one minute") { timers.extend(timer.id, by: 60) }
                }
                if case .pomodoro = timer.kind {
                    IslandIconButton(symbol: "forward.end.fill", label: "Skip to next session") { timers.skipSegment(timer.id) }
                }
                IslandIconButton(symbol: timer.isRunning ? "pause.fill" : "play.fill",
                                 glyphSize: IslandControlSize.primaryGlyph, label: timer.isRunning ? "Pause" : "Resume") {
                    timers.toggle(timer.id)
                }
                IslandIconButton(symbol: "xmark", label: "Cancel") { timers.cancel(timer.id) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(IslandCard(radius: 12, tint: timer.isRunning ? tint : nil))
        }
        .id(timer.isRunning)
        .accessibilityElement(children: .contain)
    }

    /// Countdowns / Pomodoro: orange. Stopwatch: cyan.
    private var tint: Color {
        timer.segmentDuration == nil ? Color(red: 0.35, green: 0.85, blue: 1) : IslandTint.color(.orange)
    }

    /// Remaining share of a countdown; a stopwatch sweeps once a minute.
    private func ringFraction(at now: Date) -> CGFloat {
        if let duration = timer.segmentDuration, duration > 0 {
            return max(0, min(1, (timer.remaining(at: now) ?? 0) / duration))
        }
        let seconds = timer.elapsed(at: now).truncatingRemainder(dividingBy: 60)
        return max(0.02, seconds / 60)
    }

    private var subtitle: String {
        var parts = [timer.title]
        if case .pomodoro(_, _, _, let phase, _) = timer.kind { parts.append("Session \(phase % 4 + 1) of 4") }
        if !timer.isRunning { parts.append("Paused") }
        return parts.joined(separator: " · ")
    }
}

extension Color {
    /// sRGB components 0…1.
    init(rgb: [Double]) {
        self.init(.sRGB, red: rgb.count > 0 ? rgb[0] : 0.6, green: rgb.count > 1 ? rgb[1] : 0.6, blue: rgb.count > 2 ? rgb[2] : 0.6)
    }
}

/// A colour mood per weather condition, washed into the weather card.
enum WeatherMood {
    static func tint(_ kind: WeatherKind, isDay: Bool) -> Color {
        guard isDay else { return Color(red: 0.45, green: 0.45, blue: 1) }
        switch kind {
        case .clear, .mostlyClear, .hot: return Color(red: 1, green: 0.72, blue: 0.2)
        case .partlyCloudy, .mostlyCloudy: return Color(red: 0.55, green: 0.75, blue: 1)
        case .drizzle, .rain, .heavyRain, .freezingRain, .thunderstorm, .tropicalStorm: return Color(red: 0.3, green: 0.55, blue: 1)
        case .snow, .heavySnow, .sleet, .hail, .frigid: return Color(red: 0.75, green: 0.9, blue: 1)
        default: return Color(white: 0.7)
        }
    }
}
