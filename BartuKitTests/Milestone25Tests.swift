import AppKit
import Foundation
import Testing
@testable import BartuKit

/// Records media commands instead of sending Apple Events.
@MainActor
final class FakeTransport: NowPlayingTransport {
    var access: AutomationAccess = .granted
    var reportedPosition: Double?
    var succeeds = true
    private(set) var commands: [String] = []

    func send(_ command: NowPlayingScript.Command, to player: NowPlayingContent.Player, completion: @escaping @MainActor (Bool) -> Void) {
        commands.append(command.rawValue)
        completion(succeeds)
    }

    func seek(_ player: NowPlayingContent.Player, to seconds: Double, completion: @escaping @MainActor (Bool) -> Void) {
        commands.append("seek \(Int(seconds.rounded()))")
        completion(succeeds)
    }

    func position(of player: NowPlayingContent.Player, completion: @escaping @MainActor (Double?) -> Void) {
        completion(reportedPosition)
    }

    func checkAccess(_ player: NowPlayingContent.Player, completion: @escaping @MainActor (AutomationAccess) -> Void) {
        completion(access)
    }
}

@MainActor
func testModule(_ engine: ActivityEngine, transport: FakeTransport = FakeTransport(), now: Date = Date(timeIntervalSinceReferenceDate: 0)) -> NowPlayingModule {
    let module = NowPlayingModule(engine: engine)
    module.transport = transport
    module.now = { now }
    return module
}

@MainActor
private func song(_ id: String, playing: Bool = true, position: Double? = 10, player: NowPlayingContent.Player = .spotify) -> NowPlayingContent {
    NowPlayingContent(player: player, title: "T\(id)", artist: "A", album: nil, isPlaying: playing,
                      duration: 200, position: position, positionUpdatedAt: Date(timeIntervalSinceReferenceDate: 0),
                      trackIdentifier: id)
}

private let macBookGeometry = NotchGeometry(
    kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
    notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil
)

// MARK: - Interaction model

@MainActor
@Suite("Interaction model")
struct InteractionModelTests {
    final class Recorder {
        var shows = 0, hides = 0
        var engaged: [Bool] = []
        var expanded: [Bool] = []
    }

    private func make() -> (IslandCoordinator, ActivityEngine, ManualScheduler, Recorder) {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let coordinator = IslandCoordinator(engine: engine, scheduler: scheduler, animator: ImmediateIslandAnimator())
        let recorder = Recorder()
        coordinator.needsPanel = { recorder.shows += 1; return true }
        coordinator.panelMayHide = { recorder.hides += 1 }
        coordinator.engagementChanged = { recorder.engaged.append($0) }
        coordinator.expandedChanged = { recorder.expanded.append($0) }
        return (coordinator, engine, scheduler, recorder)
    }

    private func playMusic(_ engine: ActivityEngine, _ scheduler: ManualScheduler) {
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact, content: .nowPlaying(song("1")))
        scheduler.advance(by: IslandTiming.openDelay)
    }

    @Test func activityOpensAfterFirstFrameAndClosesAfterAnimation() {
        let (coordinator, engine, scheduler, recorder) = make()
        engine.submit(id: "hud", priority: .userHUD, presentation: .compact,
                      content: .hud(HUDContent(kind: .volume, level: 0.5, isMuted: false)), duration: 1.6)
        #expect(coordinator.shown?.id == "hud")
        #expect(!coordinator.isOpen)
        scheduler.advance(by: IslandTiming.openDelay)
        #expect(coordinator.isOpen)
        #expect(coordinator.interaction == .compact)
        scheduler.advance(by: 1.6)
        #expect(!coordinator.isOpen)
        #expect(coordinator.shown != nil) // still rendered while closing
        scheduler.advance(by: IslandTiming.collapseDuration)
        #expect(coordinator.shown == nil)
        #expect(recorder.hides == 1)
    }

    @Test func hoverIsProgressiveClickExpands() {
        let (coordinator, engine, scheduler, recorder) = make()
        playMusic(engine, scheduler)
        coordinator.hoverChanged(true)
        #expect(coordinator.interaction == .compact)
        scheduler.advance(by: IslandTiming.hoverDwell)
        #expect(coordinator.interaction == .hovered) // small disclosure, not the panel
        coordinator.tapped()
        #expect(coordinator.interaction == .expanded)
        #expect(recorder.engaged == [true])
        #expect(recorder.expanded == [true])
    }

    @Test func leavingHoverCollapsesAfterGrace() {
        let (coordinator, engine, scheduler, _) = make()
        playMusic(engine, scheduler)
        coordinator.hoverChanged(true)
        scheduler.advance(by: IslandTiming.hoverDwell)
        coordinator.hoverChanged(false)
        scheduler.advance(by: IslandTiming.hoverExitGrace / 2)
        #expect(coordinator.interaction == .hovered)
        scheduler.advance(by: IslandTiming.hoverExitGrace)
        #expect(coordinator.interaction == .compact)
    }

    @Test func expandedCollapsesOnClickOutsideOrAfterLeaving() {
        let (coordinator, engine, scheduler, recorder) = make()
        playMusic(engine, scheduler)
        coordinator.expand()
        coordinator.collapse() // click outside
        #expect(coordinator.interaction == .compact)
        #expect(recorder.expanded == [true, false])

        coordinator.hoverChanged(true)
        coordinator.tapped()
        #expect(coordinator.interaction == .expanded)
        coordinator.hoverChanged(false)
        scheduler.advance(by: IslandTiming.expandedExitGrace - 0.1)
        #expect(coordinator.interaction == .expanded)
        scheduler.advance(by: 0.2)
        #expect(coordinator.interaction == .compact)
    }

    @Test func scrubbingHoldsThePanelOpen() {
        let (coordinator, engine, scheduler, _) = make()
        playMusic(engine, scheduler)
        coordinator.hoverChanged(true)
        coordinator.expand()
        coordinator.setInteracting(true)
        #expect(coordinator.interaction == .interacting)
        coordinator.hoverChanged(false) // dragged outside the island
        scheduler.advance(by: 5)
        #expect(coordinator.interaction == .interacting)
        coordinator.setInteracting(false)
        #expect(coordinator.interaction == .expanded)
        scheduler.advance(by: IslandTiming.expandedExitGrace + 0.01)
        #expect(coordinator.interaction == .compact)
    }

    @Test func hudIsNeverExpanded() {
        let (coordinator, engine, scheduler, _) = make()
        engine.submit(id: "hud", priority: .userHUD, presentation: .compact,
                      content: .hud(HUDContent(kind: .volume, level: 0.5, isMuted: false)), duration: 5)
        scheduler.advance(by: 0.1)
        coordinator.hoverChanged(true)
        scheduler.advance(by: 1)
        coordinator.tapped()
        #expect(coordinator.interaction == .compact)
    }

    /// music → notification → music is ONE island: the music stays shown
    /// (and open) underneath, so the shell morphs instead of closing.
    @Test func notificationMorphsOverMusicAndBack() {
        let (coordinator, engine, scheduler, recorder) = make()
        playMusic(engine, scheduler)
        coordinator.hoverChanged(true)
        coordinator.expand()
        coordinator.hoverChanged(false)

        coordinator.notificationWillShow()
        #expect(coordinator.notificationActive)
        #expect(coordinator.shown?.id == "music")
        #expect(coordinator.isOpen)
        #expect(coordinator.interaction == .compact) // panel folded under the notification
        #expect(coordinator.renderable == nil)
        coordinator.tapped()
        #expect(coordinator.interaction == .compact) // taps belong to the notification

        scheduler.advance(by: 6)
        coordinator.notificationDidHide()
        #expect(!coordinator.notificationActive)
        #expect(coordinator.renderable?.id == "music")
        #expect(recorder.hides == 0)
    }

    @Test func activityEndingUnderNotificationClosesWithoutReopen() {
        let (coordinator, engine, scheduler, _) = make()
        engine.submit(id: "hud", priority: .userHUD, presentation: .compact,
                      content: .hud(HUDContent(kind: .volume, level: 0.5, isMuted: false)), duration: 1)
        scheduler.advance(by: 0.1)
        coordinator.notificationWillShow()
        scheduler.advance(by: 1)
        #expect(!coordinator.isOpen)
        scheduler.advance(by: IslandTiming.collapseDuration)
        coordinator.notificationDidHide()
        #expect(coordinator.shown == nil)
    }

    @Test func engineBestExcludesNotification() {
        let engine = ActivityEngine(scheduler: ManualScheduler())
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact, content: .nowPlaying(song("1")))
        engine.submit(id: "n", priority: .notification, presentation: .peek, content: .notificationFixture)
        #expect(engine.displayed?.id == "n")
        #expect(engine.best(where: { !$0.content.isNotification })?.id == "music")
    }
}

// MARK: - Media layouts

@MainActor
@Suite("Media layouts")
struct MediaLayoutTests {
    private func activity(_ presentation: ActivityPresentation = .compact) -> IslandActivity {
        IslandActivity(id: "m", priority: .passiveMedia, presentation: presentation,
                       content: .nowPlaying(song("1")), expiresAt: nil, updatedAt: Date())
    }

    @Test func threeStatesGrowProgressively() {
        let compact = ActivityLayout.layout(for: activity(), interaction: .compact, geometry: macBookGeometry)!
        let hovered = ActivityLayout.layout(for: activity(), interaction: .hovered, geometry: macBookGeometry)!
        let expanded = ActivityLayout.layout(for: activity(), interaction: .expanded, geometry: macBookGeometry)!
        #expect(compact.style == .compactMedia)
        #expect(hovered.style == .mediaStrip)
        #expect(expanded.style == .mediaPanel)
        #expect(compact.size.height == 32) // passive: notch height only
        #expect(compact.bodyWidth == 185 + 2 * MediaMetrics.wingWidth)
        #expect(hovered.heightBelowNotch == MediaMetrics.stripHeightBelowNotch)
        #expect(hovered.heightBelowNotch < expanded.heightBelowNotch / 1.5) // hover ≠ panel
        #expect(compact.size.width < hovered.size.width && hovered.size.width < expanded.size.width)
        #expect(ActivityLayout.layout(for: activity(), interaction: .interacting, geometry: macBookGeometry)?.style == .mediaPanel)
    }

    @Test func trackChangePeekIsTheSmallStrip() {
        #expect(ActivityLayout.layout(for: activity(.peek), interaction: .compact, geometry: macBookGeometry)?.style == .mediaStrip)
    }

    @Test func hudWingsAtNotchHeightCentered() {
        let hud = IslandActivity(id: "h", priority: .userHUD, presentation: .compact,
                                 content: .hud(HUDContent(kind: .volume, level: 0.5, isMuted: false)), expiresAt: nil, updatedAt: Date())
        let layout = ActivityLayout.layout(for: hud, interaction: .compact, geometry: macBookGeometry)!
        #expect(layout.size.height == 32)
        let rect = layout.rect(inPanelOfSize: CGSize(width: 600, height: 200))
        #expect(rect.midX == 300)
        #expect(rect.maxY == 200)
    }

    @Test func everyStateFitsThePanel() {
        let panel = IslandLayoutCalculator.panelSize(for: macBookGeometry)
        for state in [IslandInteractionState.compact, .hovered, .expanded] {
            let layout = ActivityLayout.layout(for: activity(), interaction: state, geometry: macBookGeometry)!
            #expect(layout.size.width <= panel.width)
            #expect(layout.size.height <= panel.height)
        }
    }
}

// MARK: - Media commands & seeking

@MainActor
@Suite("Now Playing commands")
struct NowPlayingCommandTests {
    @Test func seekIsOptimisticAndSent() {
        let engine = ActivityEngine(scheduler: ManualScheduler())
        let transport = FakeTransport()
        let module = testModule(engine, transport: transport)
        module.handle(.playing(song("1")))
        #expect(module.canSeek)
        module.seek(toFraction: 0.5)
        #expect(transport.commands.last == "seek 100")
        #expect(module.current?.position == 100)
        guard case .nowPlaying(let shown)? = engine.activity(NowPlayingModule.compactID)?.content else {
            Issue.record("no compact activity"); return
        }
        #expect(shown.position == 100)
    }

    @Test func seekClampsToTrack() {
        let transport = FakeTransport()
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()), transport: transport)
        module.handle(.playing(song("1")))
        module.seek(toFraction: 1.4)
        #expect(transport.commands.last == "seek 200")
        module.step(by: -500)
        #expect(transport.commands.last == "seek 0")
    }

    @Test func noFakeSeekWithoutPositionOrAccess() {
        let transport = FakeTransport()
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()), transport: transport)
        // Music reports no position; access not yet granted → can't seek.
        transport.access = .notDetermined
        module.handle(.playing(song("m", position: nil, player: .music)))
        #expect(!module.canSeek)
        module.seek(toFraction: 0.5)
        #expect(!transport.commands.contains { $0.hasPrefix("seek") })

        transport.access = .denied
        module.handle(.playing(song("s")))
        #expect(module.access == .denied)
        #expect(!module.canSeek)
        #expect(!module.canControl)
    }

    @Test func grantedAccessFetchesExactPosition() {
        let transport = FakeTransport()
        transport.reportedPosition = 42
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()), transport: transport)
        module.handle(.playing(song("m", position: nil, player: .music)))
        #expect(module.access == .granted)
        #expect(module.current?.position == 42)
        #expect(module.canSeek)
    }

    @Test func playPauseIsOptimistic() {
        let transport = FakeTransport()
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()), transport: transport)
        module.handle(.playing(song("1")))
        module.togglePlayPause()
        #expect(transport.commands.last == "playpause")
        #expect(module.current?.isPlaying == false)
        module.next()
        module.previous()
        #expect(transport.commands.suffix(2) == ["next track", "previous track"])
    }

    @Test func pausedTrackDoesNotTimeOutWhileEngaged() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let module = testModule(engine)
        module.handle(.playing(song("1")))
        module.setEngaged(true)
        module.handle(.paused(song("1", playing: false)))
        scheduler.advance(by: NowPlayingModule.pausedGrace * 3)
        #expect(engine.activity(NowPlayingModule.compactID) != nil)
        module.setEngaged(false)
        scheduler.advance(by: NowPlayingModule.pausedGrace + 0.1)
        #expect(engine.activity(NowPlayingModule.compactID) == nil)
    }

    @Test func swipeDismissHidesUntilNextTrack() {
        let engine = ActivityEngine(scheduler: ManualScheduler())
        let module = testModule(engine)
        module.handle(.playing(song("1")))
        module.dismissCurrentTrack()
        #expect(engine.displayed == nil)
        module.handle(.paused(song("1", playing: false)))
        module.handle(.playing(song("1")))
        #expect(engine.displayed == nil)
        module.handle(.playing(song("2")))
        #expect(engine.displayed != nil)
    }

    @Test func musicPositionIsCarriedAcrossEventsForSameTrack() {
        let transport = FakeTransport()
        transport.access = .notDetermined
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()), transport: transport)
        module.handle(.playing(song("m", position: 30, player: .music)))
        module.handle(.playing(song("m", position: nil, player: .music)))
        #expect(module.current?.position == 30)
    }
}

// MARK: - Notification sizing (M2.5 targets)

@MainActor
@Suite("Notification size targets")
struct NotificationSizeTargetTests {
    private func layout(_ title: String?, _ body: String?, app: String = "WhatsApp", count: Int = 1) -> IslandLayout {
        var notification = CapturedNotification(
            appName: app, bundleIdentifier: nil, title: title, subtitle: nil, body: body,
            appIcon: nil, source: .iPhoneMirroring
        )
        notification.coalescedCount = count
        return IslandLayoutCalculator.layout(
            for: NotificationDisplayModel(notification: notification),
            geometry: macBookGeometry, widthPreference: .automatic
        )
    }

    @Test func shortIsNarrowAndLow() {
        let l = layout("Melis", "Kahve alıp geliyorum")
        #expect((290...335).contains(l.bodyWidth))
        #expect((60...72).contains(l.heightBelowNotch))
    }

    @Test func twoLineStaysInRange() {
        let l = layout("studio.mira", "hikayende senden bahsetti: bu hafta sonu kampa gidiyoruz, sen de gelsene, yer var!", app: "Instagram")
        #expect(l.bodyLineLimit == 2)
        #expect((340...390).contains(l.bodyWidth))
        #expect((74...86).contains(l.heightBelowNotch))
    }

    @Test func hardMaxAndIconSize() {
        let l = layout(String(repeating: "Very long sender name ", count: 4), String(repeating: "word ", count: 80))
        #expect(l.bodyWidth <= 400)
        #expect(l.iconSize == 36) // ≈29 pt visible tile
    }

    @Test func badgeDoesNotWidenMuch() {
        let single = layout("Kaan", "Tamam, 8'de oradayım")
        let grouped = layout("Kaan", "Tamam, 8'de oradayım", count: 4)
        #expect(grouped.bodyWidth - single.bodyWidth <= 24)
    }

    @Test func hoverExpandsOnlyWhenItRevealsMore() {
        func reveals(_ title: String, _ subtitle: String?, _ body: String) -> Bool {
            let notification = CapturedNotification(appName: "WhatsApp", bundleIdentifier: nil, title: title, subtitle: subtitle,
                                                    body: body, appIcon: nil, source: .iPhoneMirroring)
            return IslandLayoutCalculator.expansionRevealsMore(
                NotificationDisplayModel(notification: notification), geometry: macBookGeometry, widthPreference: .automatic)
        }
        #expect(!reveals("Melis", nil, "Kahve alıp geliyorum"))
        #expect(reveals("Melis", nil, String(repeating: "uzun bir mesaj ", count: 12)))
        #expect(reveals("Melis Aksoy (Üniversite Proje Grubu) ve diğerleri", nil, "Tamam"))
    }

    @Test func accessibilitySummaryHasSourceSenderBody() {
        var notification = CapturedNotification(appName: "Instagram", bundleIdentifier: nil, title: "studio.mira", subtitle: nil,
                                                body: "gönderini beğendi.", appIcon: nil, source: .iPhoneMirroring)
        notification.coalescedCount = 3
        let label = NotificationContentView.accessibilityLabel(NotificationDisplayModel(notification: notification))
        #expect(label.contains("Instagram"))
        #expect(label.contains("studio.mira"))
        #expect(label.contains("gönderini beğendi."))
        #expect(label.contains("3 notifications"))
    }
}

@Suite("Design system")
struct DesignSystemTests {
    @Test func timeFormatting() {
        #expect(IslandMetadataLabel.time(0) == "0:00")
        #expect(IslandMetadataLabel.time(63.9) == "1:03")
        #expect(IslandMetadataLabel.time(3725) == "1:02:05")
        #expect(IslandMetadataLabel.time(-4) == "0:00")
    }

    @Test func progressTokensMatchSpec() {
        // 2026-12 premium pass: thicker, rounded progress (still thinner than its hit area).
        #expect(IslandProgressStyle.passiveHeight == 4)
        #expect(IslandProgressStyle.hoverHeight > IslandProgressStyle.passiveHeight)
        #expect((10...12).contains(IslandProgressStyle.thumbDiameter))
        #expect(IslandProgressStyle.hitHeight >= 14)
        #expect(IslandControlSize.hitTarget >= 28)
    }
}
