#if DEBUG
import AppKit

/// Synthetic media for visual tests. Demo tracks use `SimulatedTransport`,
/// so no control or seek ever reaches the user's real Spotify / Music.
@MainActor
final class DebugMediaDriver {
    private let module: NowPlayingModule
    private let artwork: NowPlayingArtworkProvider
    private let coordinator: IslandCoordinator
    private let realTransport: NowPlayingTransport

    init(module: NowPlayingModule, artwork: NowPlayingArtworkProvider, coordinator: IslandCoordinator) {
        self.module = module
        self.artwork = artwork
        self.coordinator = coordinator
        self.realTransport = module.transport
    }

    /// Returns false if `command` isn't a media command.
    func run(_ command: String) -> Bool {
        switch command {
        case "mediaPlay": play(Self.track(1, playing: true), art: Self.artwork(.bright))
        case "mediaDark": play(Self.track(3, playing: true), art: Self.artwork(.dark))
        case "mediaNoArt": play(Self.track(4, playing: true), art: nil)
        case "mediaNext": play(Self.track(2, playing: true), art: Self.artwork(.colorful))
        case "mediaMusic": play(Self.track(5, playing: true, player: .music, position: nil), art: Self.artwork(.colorful))
        case "mediaPause":
            if let current = module.current {
                module.handleDemo(.paused(current.with(position: current.elapsed(at: Date()), at: Date()).paused()))
            }
        case "mediaStop":
            if let player = module.current?.player { module.handleDemo(.stopped(player)) }
            module.transport = realTransport
            module.ignoresSources = false
            // Restart the stream: its first payload is the full live state.
            module.systemSource?.stop()
            module.updateSystemSource()
        case "mediaExpand": coordinator.expand()
        case "mediaCollapse": coordinator.collapse()
        case "mediaSeek": module.seek(toFraction: 0.72)
        case "mediaToggle": module.togglePlayPause()
        case "mediaShuffle": module.toggleShuffle()
        case "mediaRepeat": module.cycleRepeat()
        case "mediaSkip": module.skipForward()
        case "hoverOn": coordinator.hoverChanged(true)
        case "hoverOff": coordinator.hoverChanged(false)
        default: return false
        }
        return true
    }

    private func play(_ track: NowPlayingContent, art: NSImage?) {
        module.transport = SimulatedTransport()
        module.ignoresSources = true
        module.handleDemo(.playing(track))
        module.refreshPlayerState()
        artwork.setDebugArtwork(art, for: track)
    }

    static func track(_ number: Int, playing: Bool, player: NowPlayingContent.Player = .spotify, position: Double? = 63) -> NowPlayingContent {
        let titles = ["", "Demo Track One", "Another Demo Song With a Longer Title", "Night Drive", "Untitled Sketch", "Morning Light"]
        return NowPlayingContent(
            player: player, title: titles[number], artist: number == 2 ? "Sample Artist feat. Someone Else" : "Sample Artist",
            album: "Sample Album", isPlaying: playing, duration: 214, position: position,
            positionUpdatedAt: Date(), trackIdentifier: "demo:\(number)"
        )
    }

    enum ArtStyle { case bright, dark, colorful }

    /// Drawn cover art (no third-party imagery).
    static func artwork(_ style: ArtStyle) -> NSImage {
        let size = NSSize(width: 300, height: 300)
        return NSImage(size: size, flipped: false) { rect in
            let colors: [NSColor] = switch style {
            case .bright: [NSColor(calibratedRed: 1, green: 0.97, blue: 0.86, alpha: 1), NSColor(calibratedRed: 1, green: 0.84, blue: 0.55, alpha: 1)]
            case .dark: [NSColor(calibratedRed: 0.03, green: 0.04, blue: 0.08, alpha: 1), NSColor(calibratedRed: 0.1, green: 0.12, blue: 0.2, alpha: 1)]
            case .colorful: [NSColor(calibratedRed: 0.93, green: 0.3, blue: 0.45, alpha: 1), NSColor(calibratedRed: 0.35, green: 0.25, blue: 0.85, alpha: 1)]
            }
            NSGradient(colors: colors)?.draw(in: rect, angle: -60)
            NSColor.white.withAlphaComponent(style == .dark ? 0.12 : 0.35).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 90, dy: 90).offsetBy(dx: 40, dy: -30)).fill()
            return true
        }
    }
}

/// Synthetic shelf / clipboard content for visual tests (files are
/// generated in a demo folder inside the app's caches).
@MainActor
enum DebugDashboardFixtures {
    static func demoFiles() -> [URL] {
        let folder = ProductPaths.standard.debugDemoShelf
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("Sunset Photo.png")
        if !FileManager.default.fileExists(atPath: image.path),
           let tiff = DebugMediaDriver.artwork(.colorful).tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: image)
        }
        let notes = folder.appendingPathComponent("Meeting Notes.txt")
        if !FileManager.default.fileExists(atPath: notes.path) {
            try? "Agenda\n- Roadmap\n- Milestone 4 review".write(to: notes, atomically: true, encoding: .utf8)
        }
        let pdf = folder.appendingPathComponent("Quarterly Report.pdf")
        if !FileManager.default.fileExists(atPath: pdf.path) {
            let data = NSMutableData()
            if let consumer = CGDataConsumer(data: data as CFMutableData) {
                var box = CGRect(x: 0, y: 0, width: 612, height: 792)
                if let context = CGContext(consumer: consumer, mediaBox: &box, nil) {
                    context.beginPDFPage(nil)
                    context.setFillColor(NSColor.systemIndigo.cgColor)
                    context.fill(CGRect(x: 72, y: 600, width: 468, height: 120))
                    context.endPDFPage()
                    context.closePDF()
                }
            }
            try? (data as Data).write(to: pdf)
        }
        let folderItem = folder.appendingPathComponent("Design Assets", isDirectory: true)
        try? FileManager.default.createDirectory(at: folderItem, withIntermediateDirectories: true)
        return [image, notes, pdf, folderItem]
    }

    static func clipboardItems() -> [ClipboardItem] {
        let now = Date()
        let image = DebugMediaDriver.artwork(.bright).tiffRepresentation.flatMap {
            NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
        }
        return [
            ClipboardItem(id: UUID(), kind: .text, text: "Toplantı yarın 10:30'da, sunumu unutma", imageData: nil,
                          capturedAt: now.addingTimeInterval(-3600), sourceBundleIdentifier: nil, isPinned: true),
            ClipboardItem(id: UUID(), kind: .file, text: demoFiles()[2].path, imageData: nil,
                          capturedAt: now.addingTimeInterval(-900), sourceBundleIdentifier: nil),
            ClipboardItem(id: UUID(), kind: .image, text: nil, imageData: image,
                          capturedAt: now.addingTimeInterval(-300), sourceBundleIdentifier: nil),
            ClipboardItem(id: UUID(), kind: .link, text: "https://developer.apple.com/documentation/appkit", imageData: nil,
                          capturedAt: now.addingTimeInterval(-120), sourceBundleIdentifier: nil),
            ClipboardItem(id: UUID(), kind: .text, text: "let island = IslandCoordinator(engine: engine)", imageData: nil,
                          capturedAt: now.addingTimeInterval(-20), sourceBundleIdentifier: nil),
        ]
    }
}

/// No-op player for demo tracks: every command "succeeds", access granted.
@MainActor
struct SimulatedTransport: NowPlayingTransport {
    func send(_ command: NowPlayingScript.Command, to player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func seek(_ player: NowPlayingContent.Player, to seconds: Double, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func position(of player: NowPlayingContent.Player, completion: @escaping @MainActor (Double?) -> Void) { completion(nil) }
    func checkAccess(_ player: NowPlayingContent.Player, completion: @escaping @MainActor (AutomationAccess) -> Void) { completion(.granted) }
    func modes(of player: NowPlayingContent.Player,
               completion: @escaping @MainActor (NowPlayingContent.ShuffleMode?, NowPlayingContent.RepeatMode?) -> Void) {
        completion(.off, .off)
    }
    func setShuffle(_ mode: NowPlayingContent.ShuffleMode, for player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func setRepeat(_ mode: NowPlayingContent.RepeatMode, for player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
}

private extension NowPlayingContent {
    func paused() -> NowPlayingContent { with(isPlaying: false) }
}
#endif
