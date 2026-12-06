import SwiftUI

// MARK: - Stats

struct StatsView: View {
    let stats: StatsModule

    var body: some View {
        // Laid out at once; values fill in with the first sample (a fraction
        // of a second, or the last one if Stats was open before).
        let sample = stats.latest
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                StatTile(title: "CPU", value: sample.map { StatsFormat.percent($0.cpu) } ?? "—", history: stats.cpuHistory,
                         detail: "\(ProcessInfo.processInfo.activeProcessorCount) cores", symbol: "cpu",
                         tint: StatsTint.load(sample?.cpu ?? 0))
                    .islandStagger(0)
                StatTile(title: "Memory", value: sample.map { StatsFormat.percent($0.memory) } ?? "—", history: stats.memoryHistory,
                         detail: sample.map { "\(StatsFormat.bytes(Double($0.memoryUsed))) of \(StatsFormat.bytes(Double($0.memoryTotal)))" } ?? " ",
                         symbol: "memorychip", tint: Color(red: 0.72, green: 0.5, blue: 1))
                    .islandStagger(1)
            }
            HStack(spacing: 10) {
                StatTile(title: "Network", value: "↓ \(sample.map { StatsFormat.rate($0.networkIn) } ?? "—")",
                         history: normalized(stats.networkHistory),
                         detail: "↑ \(sample.map { StatsFormat.rate($0.networkOut) } ?? "—")", symbol: "network",
                         tint: Color(red: 0.35, green: 0.75, blue: 1))
                    .islandStagger(2)
                VStack(spacing: 10) {
                    if let gpu = sample?.gpu {
                        MiniStat(symbol: "cube.transparent", title: "GPU", value: StatsFormat.percent(gpu), level: gpu)
                    }
                    if let free = sample?.diskFree, let total = sample?.diskTotal, total > 0 {
                        MiniStat(symbol: "internaldrive", title: "Disk",
                                 value: "\(StatsFormat.bytes(Double(free))) free",
                                 level: 1 - Double(free) / Double(total))
                    }
                }
            }
        }
        .animation(IslandMotion.contentIn, value: sample == nil)
    }

    private func normalized(_ values: [Double]) -> [Double] {
        let peak = max(values.max() ?? 1, 1)
        return values.map { $0 / peak }
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let history: [Double]
    var detail: String? = nil
    let symbol: String
    var tint: Color = .white

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                Text(title.uppercased()).tracking(0.5)
            }
            .font(IslandTypography.font(IslandTypography.metadata))
            .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
            Text(value)
                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(IslandOpacity.primary))
                .contentTransition(.numericText())
            if let detail {
                Text(detail)
                    .font(IslandTypography.font(IslandTypography.time))
                    .foregroundStyle(.white.opacity(IslandOpacity.secondary))
            }
            Sparkline(values: history, tint: tint)
                .frame(height: 22)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(IslandCard(radius: 12, tint: tint))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value)" + (detail.map { ", \($0)" } ?? ""))
    }
}

private struct MiniStat: View {
    let symbol: String
    let title: String
    let value: String
    let level: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                Text(title.uppercased()).tracking(0.5)
                Spacer(minLength: 0)
                Text(value).foregroundStyle(.white.opacity(IslandOpacity.body)).monospacedDigit()
            }
            .font(IslandTypography.font(IslandTypography.metadata))
            .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
            IslandLevelBar(level: level).frame(height: 4)
                .colorMultiply(level >= 0.85 ? IslandTint.color(.red) : level >= 0.6 ? IslandTint.color(.orange) : .white)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(IslandCard(radius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value)")
    }
}

/// 0…1 values as a thin line; drawn once per sample (no animation loop).
struct Sparkline: View {
    let values: [Double]
    var tint: Color = .white

    var body: some View {
        GeometryReader { proxy in
            let points = Self.points(values.suffix(StatsModule.historyLength), in: proxy.size)
            ZStack(alignment: .topLeading) {
                // Area under the line, fading down.
                Path { path in
                    guard let first = points.first, let last = points.last, points.count > 1 else { return }
                    path.move(to: CGPoint(x: first.x, y: proxy.size.height))
                    points.forEach { path.addLine(to: $0) }
                    path.addLine(to: CGPoint(x: last.x, y: proxy.size.height))
                    path.closeSubpath()
                }
                .fill(LinearGradient(colors: [tint.opacity(0.32), tint.opacity(0)], startPoint: .top, endPoint: .bottom))
                Path { path in
                    guard points.count > 1 else { return }
                    path.addLines(points)
                }
                .stroke(tint.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .shadow(color: tint.opacity(0.6), radius: 3)
                // The latest value: a lit dot.
                if let last = points.last, points.count > 1 {
                    Circle().fill(.white).frame(width: 4, height: 4)
                        .shadow(color: tint, radius: 3)
                        .position(last)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private static func points(_ values: ArraySlice<Double>, in size: CGSize) -> [CGPoint] {
        let step = size.width / CGFloat(StatsModule.historyLength - 1)
        let offset = CGFloat(StatsModule.historyLength - values.count) * step
        return values.enumerated().map { index, value in
            CGPoint(x: offset + CGFloat(index) * step, y: size.height * (1 - CGFloat(max(0, min(1, value)))))
        }
    }
}

/// Load colour: calm green, busy amber, saturated red.
enum StatsTint {
    static func load(_ value: Double) -> Color {
        value >= 0.85 ? IslandTint.color(.red) : value >= 0.6 ? IslandTint.color(.orange) : IslandTint.color(.green)
    }
}

// MARK: - Tools (color picker, mirror)

struct ToolsView: View {
    let services: DashboardServices

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                // Capture modes: icons (with tooltips) keep the row on one line.
                ToolButton(symbol: "rectangle.dashed", title: nil, help: "Screenshot an area") { services.captureArea() }
                ToolButton(symbol: "macwindow", title: nil, help: "Screenshot a window") { services.captureWindow() }
                ToolButton(symbol: "display", title: nil, help: "Screenshot the screen") { services.captureFullScreen() }
                ToolButton(symbol: "cursorarrow.rays", title: nil,
                           help: "Screenshot a UI element — point at it and click; Esc cancels (experimental)") { services.captureElement() }
                if let again = services.captureAgain {
                    ToolButton(symbol: "arrow.clockwise", title: nil, help: "Capture again", action: again)
                }
                if let annotate = services.annotateLast {
                    ToolButton(symbol: "pencil.tip.crop.circle", title: nil, help: "Annotate last screenshot", action: annotate)
                }
                ToolButton(symbol: "text.viewfinder", title: "Text") { services.recognizeText() }
                ToolButton(symbol: services.dictation?.isActive == true ? "stop.circle.fill" : "mic",
                           title: services.dictation?.isActive == true ? "Stop" : "Dictate") { services.toggleDictation() }
            }
            HStack(alignment: .top, spacing: 12) {
                if let colors = services.colors { ColorPickerPanel(colors: colors) }
                if let mirror = services.mirror { MirrorPanel(mirror: mirror) }
            }
        }
    }
}

/// Capsule button for a tool action.
private struct ToolButton: View {
    let symbol: String
    /// nil = icon only (with a tooltip).
    let title: String?
    var help: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let title {
                    Label(title, systemImage: symbol)
                } else {
                    Image(systemName: symbol)
                }
            }
            .font(IslandTypography.font(IslandTypography.stripTitle))
            .padding(.horizontal, title == nil ? 8 : 10)
            .frame(height: 26)
        }
        .buttonStyle(IslandSurfaceStyle(kind: .chip))
        .help(help ?? title ?? "")
        .accessibilityLabel(help ?? title ?? "")
    }
}

private struct ColorPickerPanel: View {
    let colors: ColorPickerModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                colors.pick()
            } label: {
                Label(colors.isPicking ? "Click anywhere…" : "Pick a Color", systemImage: "eyedropper")
                    .font(IslandTypography.font(IslandTypography.stripTitle))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .islandLitCapsule(0.12)
                    .contentShape(Capsule())
            }
            .buttonStyle(IslandPressStyle())
            .disabled(colors.isPicking)
            if let color = colors.history.first {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom)))
                        .frame(width: 44, height: 44)
                        .shadow(color: Color(.sRGB, red: color.red, green: color.green, blue: color.blue).opacity(0.55), radius: 10)
                        .id(color.hex)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(PickedColor.Format.allCases, id: \.self) { format in
                            Button {
                                colors.copy(color, format)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(color.string(format))
                                        .font(IslandTypography.font(IslandTypography.time).monospaced())
                                        .foregroundStyle(.white.opacity(IslandOpacity.body))
                                    if colors.lastCopied == color.string(format) {
                                        Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
                                            .foregroundStyle(IslandTint.color(.green))
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Copy \(color.string(format))")
                        }
                    }
                }
                HStack(spacing: 5) {
                    ForEach(colors.history.dropFirst()) { previous in
                        Button {
                            colors.add(previous)
                        } label: {
                            Circle().fill(Color(.sRGB, red: previous.red, green: previous.green, blue: previous.blue))
                                .overlay(Circle().strokeBorder(.white.opacity(0.2)))
                                .frame(width: 16, height: 16)
                                .shadow(color: Color(.sRGB, red: previous.red, green: previous.green, blue: previous.blue).opacity(0.5), radius: 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(previous.hex)
                    }
                }
            } else {
                Text("Picks any pixel on screen with the system loupe and copies it as HEX (click a format to copy RGB or HSL).")
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct MirrorPanel: View {
    let mirror: MirrorController
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                IslandCard(radius: 12)
                if mirror.state == .running {
                    MirrorPreview(layer: mirror.camera.previewLayer)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    if isHovered {
                        overlay
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: mirror.state == .disconnected ? "web.camera.fill" : "web.camera").font(.system(size: 20))
                        Text(message).multilineTextAlignment(.center)
                            .font(IslandTypography.font(IslandTypography.metadata))
                    }
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    .padding(8)
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 190, height: 142)
            .islandHover { inside in
                if inside { mirror.refreshCameras() }
                withAnimation(IslandMotion.control) { isHovered = inside }
            }
            HStack(spacing: 6) {
                // Camera status is always explicit.
                Circle().fill(mirror.state == .running ? IslandTint.color(.green) : .white.opacity(0.25)).frame(width: 7, height: 7)
                Text(mirror.state == .running ? (mirror.currentCamera?.name ?? "Camera on") : "Camera off")
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(mirror.isActive ? "Stop" : "Start Mirror") {
                    if mirror.isActive { mirror.stop() } else { Task { await mirror.start() } }
                }
                .buttonStyle(.plain)
                .font(IslandTypography.font(IslandTypography.stripTitle))
                .foregroundStyle(.white)
            }
            .frame(width: 190)
        }
        .onDisappear { mirror.stop() } // never keep the camera on in the background
    }

    /// Hover controls on the live preview: camera, orientation, stop.
    private var overlay: some View {
        HStack(spacing: 4) {
            if mirror.cameras.count > 1 {
                MediaAuxButton(symbol: "arrow.triangle.2.circlepath.camera", isActive: false,
                               label: "Choose camera") { showCameraMenu() }
            }
            MediaAuxButton(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", isActive: !mirror.isMirrored,
                           label: mirror.isMirrored ? "Show natural view" : "Show mirrored view") { mirror.toggleMirrored() }
            Spacer(minLength: 0)
            MediaAuxButton(symbol: "stop.fill", isActive: false, label: "Stop camera") { mirror.stop() }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12, style: .continuous))
    }

    private func showCameraMenu() {
        mirror.refreshCameras()
        let menu = NSMenu()
        menu.autoenablesItems = false
        var targets: [MenuAction] = []
        let preferred = mirror.preferredCamera()
        let automatic = MenuAction { mirror.select(nil) }
        targets.append(automatic)
        let automaticItem = NSMenuItem(title: String(localized: "Automatic"), action: #selector(MenuAction.run), keyEquivalent: "")
        automaticItem.target = automatic
        automaticItem.state = preferred == nil ? .on : .off
        menu.addItem(automaticItem)
        menu.addItem(.separator())
        for camera in mirror.cameras {
            let target = MenuAction { mirror.select(camera.id) }
            targets.append(target)
            let item = NSMenuItem(title: camera.name, action: #selector(MenuAction.run), keyEquivalent: "")
            item.target = target
            item.state = preferred == camera.id ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        withExtendedLifetime(targets) {}
    }

    private var message: String {
        switch mirror.state {
        case .denied: "Camera access is off. Allow it in System Settings › Privacy › Camera."
        case .unavailable: "No camera available."
        case .disconnected: "The camera was disconnected."
        case .needsPermission: "Waiting for camera permission…"
        default: "A quick mirror. The camera turns off as soon as you leave this tab."
        }
    }
}

