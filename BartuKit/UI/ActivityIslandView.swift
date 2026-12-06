import SwiftUI

/// Content of a non-notification activity, laid out at its final size
/// (`layout.size`) and clipped by the shared island shell while it morphs.
struct ActivityContentView: View {
    let activity: IslandActivity
    let layout: ActivityLayout
    let coordinator: IslandCoordinator
    let nowPlaying: NowPlayingModule?
    let artwork: NowPlayingArtworkProvider?
    var dashboard: DashboardServices? = nil

    var body: some View {
        switch activity.content {
        case .dashboard(let tab):
            if let dashboard {
                DashboardView(tab: tab, layout: layout, coordinator: coordinator, services: dashboard)
            }
        case .hud(let hud):
            HUDContentView(hud: hud, layout: layout, pressedAt: activity.updatedAt)
        case .nowPlaying(let media):
            // Prefer the module's live copy (optimistic play/pause, seek).
            let live = nowPlaying?.current.flatMap { $0.trackIdentifier == media.trackIdentifier ? $0 : nil } ?? media
            let image = artwork?.image(for: live)
            MediaContentView(media: live, layout: layout, coordinator: coordinator, module: nowPlaying,
                             image: image, accent: image == nil ? nil : artwork?.accent,
                             lyrics: dashboard?.lyrics?.lyrics(for: live),
                             visualizer: dashboard?.visualizer)
        case .status(let status):
            StatusContentView(status: status, layout: layout)
        case .timer(let timer):
            TimerCompactView(timer: timer, layout: layout, store: dashboard?.timers)
        case .textResult(let result):
            TextResultView(result: result, layout: layout)
        case .external(let external):
            ExternalActivityView(activity: external, layout: layout, hub: dashboard?.extensions)
        case .idle(.approach):
            IdleApproachGlow(layout: layout)
        case .idle(.glance(let glance)):
            IslandCompactRow(wingWidth: layout.wingWidth, notchSize: layout.notchSize) {
                HStack(spacing: 4) {
                    Image(systemName: glance.leadingSymbol).font(.system(size: 10, weight: .semibold))
                    Text(glance.leadingText).monospacedDigit()
                }
            } trailing: {
                HStack(spacing: 4) {
                    Text(glance.trailingText).monospacedDigit()
                    if let symbol = glance.trailingSymbol {
                        Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                    }
                }
            }
            .font(IslandTypography.font(IslandTypography.metadata))
            .foregroundStyle(.white.opacity(IslandOpacity.body))
            .lineLimit(1)
            .padding(.horizontal, layout.flareRadius)
            .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Click to open Home")
        case .stats(let sample):
            IslandCompactRow(wingWidth: layout.wingWidth, notchSize: layout.notchSize) {
                Label(StatsFormat.percent(sample.cpu), systemImage: "cpu")
            } trailing: {
                Label(StatsFormat.percent(sample.memory), systemImage: "memorychip")
            }
            .labelStyle(.titleAndIcon)
            .font(IslandTypography.font(IslandTypography.metadata).monospacedDigit())
            .foregroundStyle(.white.opacity(IslandOpacity.body))
            .padding(.horizontal, layout.flareRadius)
            .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("CPU \(StatsFormat.percent(sample.cpu)), memory \(StatsFormat.percent(sample.memory))")
        case .notification:
            EmptyView()
        }
    }
}

// MARK: - HUD

private struct HUDContentView: View {
    let hud: HUDContent
    let layout: ActivityLayout
    /// Every key press re-submits the HUD; a press at a limit stretches the bar.
    var pressedAt: Date = .distantPast

    @State private var stretch: CGFloat = 1

    private var isMuted: Bool { hud.isMuted || (hud.kind == .volume && (hud.level ?? 1) <= 0) }
    private var atLimit: Bool { guard let level = hud.level else { return false }; return level >= 0.999 || level <= 0.001 || hud.isMuted }

    var body: some View {
        IslandCompactRow(wingWidth: layout.wingWidth, notchSize: layout.notchSize) {
            HStack(spacing: 5) {
                glyph
                if let level = hud.level, hud.kind != .keyboardBrightness {
                    Text(isMuted ? "0" : StatusFormat.percentNumber(level))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(isMuted ? IslandOpacity.tertiary : IslandOpacity.secondary))
                        .contentTransition(.numericText(value: level))
                        .animation(IslandMotion.levelFill, value: level)
                        .frame(width: 24, alignment: .leading)
                }
            }
        } trailing: {
            if let level = hud.level {
                IslandLevelCapsule(level: hud.isMuted ? 0 : level, isDimmed: isMuted)
                    .frame(width: GaugeMetrics.levelWidth, height: GaugeMetrics.levelHeight)
                    .scaleEffect(x: stretch, y: 2 - stretch, anchor: (hud.level ?? 0) >= 0.5 ? .leading : .trailing)
            }
        }
        .padding(.horizontal, layout.flareRadius)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .onChange(of: pressedAt) { _, _ in
            guard atLimit, !SystemAccessibility.current.reduceMotion else { return }
            // Rubber band: pushing past the end gives a little, then settles.
            withAnimation(.easeOut(duration: 0.08)) { stretch = 1.1 }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.45).delay(0.08)) { stretch = 1 }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(hud))
    }

    /// The glyph follows the level (speaker waves / sun rays fill in).
    @ViewBuilder
    private var glyph: some View {
        let image: Image = switch hud.kind {
        case .volume where isMuted: Image(systemName: "speaker.slash.fill")
        case .volume: Image(systemName: "speaker.wave.3.fill", variableValue: hud.level ?? 1)
        case .displayBrightness: Image(systemName: "sun.max.fill", variableValue: hud.level ?? 1)
        case .keyboardBrightness: Image(systemName: "light.max", variableValue: hud.level ?? 1)
        }
        image
            .font(.system(size: HUDMetrics.glyph, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.white.opacity(isMuted ? IslandOpacity.secondary : IslandOpacity.primary))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 20)
            .animation(IslandMotion.levelFill, value: hud.level)
    }

    static func label(_ hud: HUDContent) -> String {
        let percent = hud.level.map { " \(Int(($0 * 100).rounded())) percent" } ?? ""
        switch hud.kind {
        case .volume: return hud.isMuted ? "Volume muted" : "Volume\(percent)"
        case .displayBrightness: return "Display brightness\(percent)"
        case .keyboardBrightness: return "Keyboard brightness"
        }
    }
}

// MARK: - Privacy

/// Camera / microphone in use: the system's coloured dot, alive.
private struct PrivacyDot: View {
    let tint: Color
    @Environment(\.islandStaticLayout) private var isStatic
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().fill(tint.opacity(0.35))
                .frame(width: 16, height: 16)
                .scaleEffect(pulse ? 1 : 0.4)
                .opacity(pulse ? 0 : 0.9)
            Circle().fill(tint)
                .frame(width: 8, height: 8)
                .shadow(color: tint.opacity(0.9), radius: 4)
        }
        .frame(width: 18, height: 18)
        .onAppear {
            guard !isStatic, !SystemAccessibility.current.reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) { pulse = true }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Idle

/// Pointer approaching the notch: a soft light line along the island's lower
/// edge that breathes, so the island feels awake before it opens.
private struct IdleApproachGlow: View {
    let layout: ActivityLayout
    @Environment(\.islandStaticLayout) private var isStatic
    @State private var breathe = false

    var body: some View {
        let inset = layout.flareRadius + layout.bottomRadius
        LinearGradient(colors: [.clear, .white.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: max(0, layout.size.width - 2 * inset), height: 1.2)
            .blur(radius: 0.4)
            .shadow(color: .white.opacity(0.6), radius: 4)
            .opacity(breathe ? 0.55 : 0.2)
            .frame(width: layout.size.width, height: layout.size.height, alignment: .bottom)
            .padding(.bottom, 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                guard !isStatic, !SystemAccessibility.current.reduceMotion else { breathe = true; return }
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { breathe = true }
            }
    }
}

// MARK: - External / agent activity

private struct ExternalActivityView: View {
    let activity: ExternalActivity
    let layout: ActivityLayout
    let hub: ExtensionHub?

    private var stateColor: Color {
        switch activity.state {
        case .completed?: IslandTint.color(.green)
        case .failed?: IslandTint.color(.red)
        case .needsAction?, .waiting?: IslandTint.color(.orange)
        default: .white.opacity(IslandOpacity.secondary)
        }
    }

    /// The card's light: state colour, or indigo while working.
    private var glow: Color {
        switch activity.state {
        case .completed?, .failed?, .needsAction?, .waiting?: stateColor
        default: IslandTint.color(.indigo)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            IslandCompactRow(wingWidth: layout.wingWidth, notchSize: layout.notchSize) {
                Image(systemName: activity.icon)
                    .font(.system(size: HUDMetrics.glyph, weight: .semibold))
                    .foregroundStyle(layout.style == .externalCard ? glow : .white.opacity(IslandOpacity.primary))
                    .shadow(color: layout.style == .externalCard ? glow.opacity(0.7) : .clear, radius: 5)
                    .symbolEffect(.pulse, isActive: activity.state == .working)
            } trailing: {
                HStack(spacing: 4) {
                    Image(systemName: activity.displaySymbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(stateColor)
                        .symbolEffect(.variableColor.iterative, isActive: activity.state == .working)
                    TimelineView(.periodic(from: .now, by: activity.state?.isFinished == true ? 3600 : 30)) { context in
                        Text(Self.elapsed(from: activity.startedAt, to: context.date))
                            .font(IslandTypography.font(IslandTypography.metadata).monospacedDigit())
                            .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                    }
                }
            }
            .padding(.horizontal, layout.flareRadius)
            if layout.style == .externalCard {
                RadialGradient(colors: [glow.opacity(0.26), glow.opacity(0.07), .clear],
                               center: UnitPoint(x: 0.12, y: 1.05), startRadius: 2, endRadius: layout.size.width * 0.65)
                    .allowsHitTesting(false)
                    .animation(IslandMotion.value, value: activity.state)
                card
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(activity.source): \(activity.title), \(activity.state?.label ?? "")")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(activity.title)
                .font(IslandTypography.font(IslandTypography.stripTitle))
                .foregroundStyle(.white.opacity(IslandOpacity.primary))
                .lineLimit(1)
            if let subtitle = activity.subtitle {
                Text(subtitle)
                    .font(IslandTypography.font(IslandTypography.stripSecondary))
                    .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                    .lineLimit(1)
            }
            Text([activity.source, activity.state?.label].compactMap { $0 }.joined(separator: " · "))
                .font(IslandTypography.font(IslandTypography.metadata))
                .foregroundStyle(stateColor)
            if let progress = activity.progress {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(IslandOpacity.trackHover))
                        Capsule()
                            .fill(LinearGradient(colors: [glow.opacity(0.75), glow], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(0, min(1, progress)) * proxy.size.width)
                            .shadow(color: glow.opacity(0.7), radius: 4)
                    }
                }
                .frame(height: 4)
                .padding(.top, 4)
                .animation(IslandMotion.value, value: progress)
            }
            if !activity.actions.isEmpty || activity.app != nil {
                HStack(spacing: 6) {
                    ForEach(activity.actions, id: \.id) { action in
                        Button(action.title) { hub?.perform(action: action.id, on: activity.key) }
                            .buttonStyle(CapsuleActionStyle(prominent: action.id == activity.actions.first?.id))
                    }
                    if activity.app != nil {
                        Button("Open") { hub?.perform(action: "open", on: activity.key) }
                            .buttonStyle(CapsuleActionStyle(prominent: false))
                    }
                    Spacer(minLength: 0)
                    IslandIconButton(symbol: "xmark", glyphSize: 10, label: "Dismiss") { hub?.dismiss(activity.key) }
                }
                .padding(.top, 6)
            }
        }
        .padding(.horizontal, layout.flareRadius + IslandSpacing.panelHorizontal)
        .padding(.top, layout.notchSize.height + 6)
    }

    static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        return "\(seconds / 3600)h \((seconds / 60) % 60)m"
    }
}

/// Small capsule button for activity actions.
private struct CapsuleActionStyle: ButtonStyle {
    let prominent: Bool

    /// The shared surface language (hover / pressed / disabled).
    func makeBody(configuration: Configuration) -> some View {
        IslandSurfaceStyle(kind: prominent ? .prominent : .capsule, horizontalPadding: 12, height: 26)
            .makeBody(configuration: configuration)
            .font(IslandTypography.font(IslandTypography.stripTitle))
    }
}

// MARK: - Text result (OCR, translation, dictation)

private struct TextResultView: View {
    let result: TextResult
    let layout: ActivityLayout
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: result.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(result.isLive ? IslandTint.color(.orange) : .white.opacity(IslandOpacity.secondary))
                    .symbolEffect(.pulse, isActive: result.isLive)
                Text(result.title)
                    .font(IslandTypography.font(IslandTypography.stripTitle))
                    .foregroundStyle(.white.opacity(IslandOpacity.primary))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !result.text.isEmpty, result.kind != .message {
                    IslandIconButton(symbol: copied ? "checkmark" : "doc.on.doc", glyphSize: 11, label: "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.text, forType: .string)
                        copied = true
                    }
                }
            }
            if let detail = result.detail {
                Text(detail)
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    .lineLimit(1)
            }
            Text(result.text.isEmpty ? (result.isLive ? "Speak now…" : "") : result.text)
                .font(Font(TextResultMetrics.textFont as CTFont))
                .foregroundStyle(.white.opacity(result.text.isEmpty ? IslandOpacity.tertiary : IslandOpacity.primary))
                .lineLimit(TextResultMetrics.maxLines)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, layout.flareRadius + IslandSpacing.panelHorizontal)
        .padding(.top, layout.notchSize.height + IslandSpacing.belowNotch)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(result.title): \(result.text)")
    }
}

// MARK: - Timer

/// glyph | remaining (or elapsed) time. The clock ticks once per second
/// only while running and visible.
private struct TimerCompactView: View {
    let timer: IslandTimer
    let layout: ActivityLayout
    var store: TimerStore?

    private var stripInset: CGFloat { layout.flareRadius + IslandSpacing.panelHorizontal + 2 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            wings
            if layout.style == .timerStrip, let store {
                controls(store)
                    .transition(.opacity)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    /// Hovered: name on the left, pause / +1 min / cancel on the right.
    private func controls(_ store: TimerStore) -> some View {
        HStack(spacing: 6) {
            Text(timer.title)
                .font(IslandTypography.font(IslandTypography.stripTitle))
                .foregroundStyle(.white.opacity(IslandOpacity.primary))
                .lineLimit(1)
            Spacer(minLength: 8)
            control(timer.isRunning ? "Pause" : "Resume", symbol: timer.isRunning ? "pause.fill" : "play.fill") {
                store.toggle(timer.id)
            }
            if case .countdown = timer.kind {
                control("Add 1 minute", symbol: "plus", text: "1 min") { store.extend(timer.id, by: 60) }
            }
            control("Cancel timer", symbol: "xmark") { store.cancel(timer.id) }
        }
        .padding(.horizontal, stripInset)
        .padding(.top, layout.notchSize.height + 6)
        .frame(width: layout.size.width, alignment: .topLeading)
    }

    private func control(_ label: String, symbol: String, text: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                if let text { Text(text).font(IslandTypography.font(IslandTypography.metadata)) }
            }
            .frame(minWidth: TimerMetrics.controlHeight)
        }
        .buttonStyle(IslandSurfaceStyle(kind: .capsule, horizontalPadding: 8, height: TimerMetrics.controlHeight))
        .contentShape(Capsule().inset(by: -IslandControlSize.chipHitSlop))
        .help(label)
        .accessibilityLabel(label)
    }

    private var wings: some View {
        IslandCompactRow(wingWidth: layout.wingWidth, notchSize: layout.notchSize) {
            TimelineView(.periodic(from: .now, by: timer.isRunning ? 1 : 3600)) { context in
                TimerRing(timer: timer, now: context.date)
            }
            .id(timer.isRunning)
        } trailing: {
            TimelineView(.periodic(from: .now, by: timer.isRunning ? 1 : 3600)) { context in
                Text(Self.text(timer, at: context.date))
                    .font(IslandTypography.font(IslandTypography.stripTitle).monospacedDigit())
                    .foregroundStyle(.white.opacity(timer.isRunning ? IslandOpacity.primary : IslandOpacity.secondary))
                    .contentTransition(.numericText(countsDown: timer.segmentDuration != nil))
            }
            .id(timer.isRunning)
        }
        .padding(.horizontal, layout.flareRadius)
        .frame(width: layout.size.width, height: layout.notchSize.height, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(timer.title), \(Self.text(timer, at: Date()))\(timer.isRunning ? "" : ", paused")")
    }

    static func text(_ timer: IslandTimer, at date: Date) -> String {
        if let remaining = timer.remaining(at: date) { return TimerFormat.clock(remaining) }
        return TimerFormat.stopwatch(timer.elapsed(at: date))
    }
}

/// Countdown: an orange ring draining around the timer glyph (a stopwatch
/// shows the glyph alone). Paused: grey, still.
private struct TimerRing: View {
    let timer: IslandTimer
    let now: Date

    private var fraction: Double? {
        guard let total = timer.segmentDuration, total > 0, let left = timer.remaining(at: now) else { return nil }
        return max(0, min(1, left / total))
    }

    var body: some View {
        let tint = timer.isRunning ? IslandTint.color(.orange) : Color.white.opacity(IslandOpacity.secondary)
        ZStack {
            if let fraction {
                Circle().stroke(.white.opacity(0.14), lineWidth: 2.4)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: timer.isRunning ? tint.opacity(0.6) : .clear, radius: 3)
                    .animation(.linear(duration: 1), value: fraction)
                Image(systemName: timer.isRunning ? "play.fill" : "pause.fill")
                    .font(.system(size: 7, weight: .black))
                    .foregroundStyle(tint)
            } else {
                Image(systemName: timer.symbol)
                    .font(.system(size: HUDMetrics.glyph, weight: .semibold))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: 19, height: 19)
    }
}

// MARK: - Status (power, devices, privacy, Focus)

/// Wings: lit glyph | value (+ battery). Strip: the same wings plus a
/// title line and, for devices, ring gauges below the notch.
/// A small ring that fills as a file arrives.
private struct TransferRing: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.16), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.03, fraction))
                .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: tint.opacity(0.6), radius: 3)
        }
        .frame(width: 15, height: 15)
        .animation(IslandMotion.value, value: fraction)
        .accessibilityHidden(true)
    }
}

private struct StatusContentView: View {
    let status: StatusContent
    let layout: ActivityLayout
    @Environment(\.openURL) private var openURL
    @Environment(\.islandStaticLayout) private var isStatic
    @State private var arrived = false

    private var tint: Color { IslandTint.color(status.tint) }
    private var isTinted: Bool { status.tint != .none }
    private var stripInset: CGFloat { layout.flareRadius + IslandSpacing.panelHorizontal + 2 }
    private var isCharging: Bool { status.kind == .chargerConnected }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if layout.style == .statusStrip, isTinted {
                // Coloured states light the card from below, like music does.
                RadialGradient(colors: [tint.opacity(0.24), tint.opacity(0.07), .clear],
                               center: UnitPoint(x: 0.18, y: 1.05), startRadius: 2, endRadius: layout.size.width * 0.6)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if layout.style == .statusStrip, status.kind == .deviceConnected {
                DeviceCard(status: status, inset: stripInset, top: layout.notchSize.height)
                    .frame(width: layout.size.width, alignment: .topLeading)
            } else if layout.style == .statusStrip {
                HStack(spacing: 0) {
                    glyph.frame(width: 30, alignment: .leading)
                    Spacer(minLength: 0)
                    trailing
                }
                .frame(height: layout.notchSize.height)
                .padding(.horizontal, stripInset)
                strip
            } else {
                IslandCompactRow(wingWidth: layout.wingWidth, notchSize: layout.notchSize) {
                    glyph
                } trailing: {
                    trailing
                }
                .padding(.horizontal, layout.flareRadius)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .overlay {
            // Plugging in: one pass of green light across the island.
            if isCharging { IslandEnergySweep(tint: tint) }
        }
        .onAppear { arrived = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.accessibilityLabel)
        .accessibilityActions {
            if let action = status.action {
                Button(action.title) { openURL(action.url) }
            }
        }
    }

    /// Battery states draw the battery itself as the glyph.
    private var batteryIsGlyph: Bool {
        status.level != nil && [.lowBattery, .criticalBattery, .fullyCharged].contains(status.kind)
    }

    /// Tinted states get a soft halo in their colour and land with a bounce.
    @ViewBuilder
    private var glyph: some View {
        if batteryIsGlyph, let level = status.level {
            IslandBatteryIcon(level: max(level, 0.06), tint: tint, isCharging: status.kind == .fullyCharged)
                .shadow(color: tint.opacity(0.5), radius: 4)
        } else {
            symbolGlyph
        }
    }

    private var symbolGlyph: some View {
        Image(systemName: status.symbol)
            .font(.system(size: HUDMetrics.glyph + 1, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(isTinted ? tint : .white.opacity(status.kind == .deviceDisconnected || isSensorOff ? IslandOpacity.tertiary : IslandOpacity.primary))
            .shadow(color: isTinted ? tint.opacity(0.65) : .clear, radius: 5)
            .symbolEffect(.bounce.up.byLayer, value: isStatic ? false : arrived)
            .symbolEffect(.wiggle.byLayer, options: .repeat(.periodic(3, delay: 0.4)),
                          isActive: !isStatic && status.kind == .timerDone)
            .contentTransition(.symbolEffect(.replace))
    }

    private var isSensorOn: Bool { status.kind == .cameraOn || status.kind == .microphoneOn }
    private var isSensorOff: Bool { status.kind == .cameraOff || status.kind == .microphoneOff }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: 6) {
            if isSensorOn {
                PrivacyDot(tint: tint)
            } else if let value = status.value {
                Text(value)
                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(isSensorOff ? IslandOpacity.tertiary : IslandOpacity.primary))
                    .contentTransition(.numericText())
            }
            if let level = status.level, !batteryIsGlyph {
                IslandBatteryIcon(level: level, tint: isTinted ? tint : GaugeTint.battery(level), isCharging: isCharging)
            }
            if let progress = status.progress, progress < 1 {
                TransferRing(fraction: progress, tint: tint)
            }
        }
        .fixedSize()
    }

    private var strip: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(status.title ?? "")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(IslandOpacity.primary))
                if let subtitle = status.subtitle {
                    Text(subtitle)
                        .font(IslandTypography.font(IslandTypography.stripSecondary))
                        .foregroundStyle(isTinted ? tint.opacity(0.9) : .white.opacity(IslandOpacity.secondary))
                }
            }
            .lineLimit(1)
            .layoutPriority(1)
            Spacer(minLength: 8)
            if let action = status.action {
                Button { openURL(action.url) } label: {
                    Label(action.title, systemImage: action.symbol)
                        .font(IslandTypography.font(IslandTypography.metadata))
                }
                .buttonStyle(IslandSurfaceStyle(kind: .prominent, horizontalPadding: 10, height: 22))
                .contentShape(Capsule().inset(by: -IslandControlSize.chipHitSlop))
                .help(MeetingLinks.displayHost(action.url))
            }
            if !status.levels.isEmpty {
                HStack(spacing: 10) {
                    ForEach(Array(status.levels.enumerated()), id: \.offset) { _, level in
                        IslandRingGauge(level: level.value, label: level.label)
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, stripInset)
        .padding(.top, layout.notchSize.height + 4)
        .frame(width: layout.size.width, alignment: .topLeading)
    }
}

/// A headset connecting, AirPods-style: the device lands big and lit,
/// "Connected" with a live dot, then each battery ring fills in turn.
private struct DeviceCard: View {
    let status: StatusContent
    let inset: CGFloat
    let top: CGFloat
    @Environment(\.islandStaticLayout) private var isStatic
    @State private var landed = false

    private var settled: Bool { landed || isStatic || SystemAccessibility.current.reduceMotion }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [.white.opacity(0.2), .white.opacity(0.04), .clear],
                                         center: .center, startRadius: 2, endRadius: StatusMetrics.deviceGlyph * 0.62))
                    .scaleEffect(settled ? 1 : 0.4)
                Image(systemName: status.symbol)
                    .font(.system(size: StatusMetrics.deviceGlyph * 0.5, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .shadow(color: .white.opacity(0.35), radius: 8)
                    .scaleEffect(settled ? 1 : 0.5)
                    .rotationEffect(.degrees(settled ? 0 : -18))
                    .blur(radius: settled ? 0 : 4)
                    .offset(y: settled ? 0 : -10)
            }
            .frame(width: StatusMetrics.deviceGlyph, height: StatusMetrics.deviceGlyph)

            VStack(alignment: .leading, spacing: 3) {
                Text(status.title ?? "")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(IslandOpacity.primary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 5) {
                    Circle().fill(IslandTint.color(.green)).frame(width: 6, height: 6)
                        .shadow(color: IslandTint.color(.green), radius: 3)
                    Text("Connected")
                        .font(IslandTypography.font(IslandTypography.stripSecondary))
                        .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                }
            }
            .opacity(settled ? 1 : 0)
            .offset(x: settled ? 0 : -8)
            .layoutPriority(1)

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                ForEach(Array(status.levels.enumerated()), id: \.offset) { index, level in
                    IslandRingGauge(level: level.value, label: level.label, size: StatusMetrics.deviceRing)
                        .islandStagger(index, step: 0.09)
                }
            }
        }
        .padding(.horizontal, inset)
        .padding(.top, top + 6)
        .onAppear {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.68).delay(0.05)) { landed = true }
        }
    }
}
