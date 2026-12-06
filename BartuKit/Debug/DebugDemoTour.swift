#if DEBUG
import AppKit

/// A scripted ~45 s tour of the island with synthetic content only, for
/// recording the README / launch video. Real notifications are muted while
/// it runs. `scripts/debug-command.sh demoTour` (and `demoStop`).
@MainActor
final class DebugDemoTour {
    private unowned let env: AppEnvironment
    private let command: (String) -> Void
    private let simulate: (NotificationFixture) -> Void
    private var task: Task<Void, Never>?

    init(env: AppEnvironment, command: @escaping (String) -> Void, simulate: @escaping (NotificationFixture) -> Void) {
        self.env = env
        self.command = command
        self.simulate = simulate
    }

    func start(delay: Double = 3) {
        stop()
        task = Task { [weak self] in
            guard let self else { return }
            await self.play(delay: delay)
            self.finish()
        }
    }

    func stop() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        finish()
    }

    private func finish() {
        env.activities.end(Self.agentID)
        env.activities.end("file.transfer")
        env.activities.end("shortcuts.message")
        if let demoTimer { env.timers.cancel(demoTimer) }
        demoTimer = nil
        env.coordinator.closeDashboard()
        command("hoverOff")
        command("mediaStop")
        env.router.demoMuted = false
        Log.app.notice("[DemoTour] finished")
    }

    private static let agentID = "demo.agent"
    private var demoTimer: UUID?

    private func wait(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return !Task.isCancelled
    }

    private func play(delay: Double) async {
        env.router.demoMuted = true
        Log.app.notice("[DemoTour] starting in \(delay, privacy: .public) s")
        guard await wait(delay) else { return }

        // 1. Music: wings, hover strip, full panel.
        command("mediaNext")
        guard await wait(2.8) else { return }
        command("hoverOn")
        guard await wait(2.2) else { return }
        command("hoverOff")
        guard await wait(0.6) else { return }
        command("mediaExpand")
        guard await wait(3.6) else { return }
        command("mediaCollapse")
        guard await wait(1.2) else { return }

        // 2. Volume sweep (synthetic; the real volume isn't touched).
        for step in 0...9 {
            let level = 0.3 + Double(step) * 0.055
            env.activities.submit(id: "hud.volume", priority: .userHUD, presentation: .compact,
                                  content: .hud(HUDContent(kind: .volume, level: level, isMuted: false)),
                                  duration: SystemLevelMonitor.hudDuration)
            guard await wait(0.09) else { return }
        }
        guard await wait(1.8) else { return }

        // 3. Charging, then AirPods.
        command("statusCharging")
        guard await wait(3) else { return }
        command("statusAirPodsBattery")
        guard await wait(3.6) else { return }

        // 4. A notification (made up).
        simulate(NotificationFixture(appName: "Messages", bundleIdentifier: "com.apple.MobileSMS",
                                     title: "Alex", subtitle: nil, body: "Dinner at 8? I booked the place by the river 🍝",
                                     origin: .macApplication))
        guard await wait(4.8) else { return }

        // 5. A coding agent: working, asks for approval, done.
        let started = Date()
        func agent(_ state: AgentState, _ title: String, progress: Double?, actions: [ExternalActivityRequest.Action] = []) {
            let activity = ExternalActivity(
                key: Self.agentID, clientID: "demo", senderName: "Claude Code", source: "Claude Code", title: title,
                subtitle: "bartu · main", icon: "sparkles", state: state, progress: progress, app: nil, actions: actions,
                startedAt: started, updatedAt: Date())
            env.activities.submit(id: Self.agentID, priority: .deviceConnection, presentation: .peek, content: .external(activity))
        }
        agent(.working, "Refactoring the parser", progress: 0.35)
        guard await wait(1.6) else { return }
        agent(.working, "Refactoring the parser", progress: 0.72)
        guard await wait(1.4) else { return }
        agent(.needsAction, "Run the test suite?", progress: nil,
              actions: [.init(id: "approve", title: "Approve"), .init(id: "deny", title: "Deny")])
        guard await wait(3.2) else { return }
        agent(.completed, "All 589 tests passed", progress: 1)
        guard await wait(2.6) else { return }
        env.activities.end(Self.agentID)
        guard await wait(0.6) else { return }

        // 6. A download: live ring, then Open.
        var board = FileTransferBoard()
        let file = FileTransfer(id: UUID(), name: "Bartu-1.1.0.dmg", url: URL(fileURLWithPath: "/Applications"),
                                operation: .downloading, fraction: 0, startedAt: Date(timeIntervalSinceNow: -1))
        board.began(file)
        for step in 1...14 {
            board.update(file.id, fraction: min(1, Double(step) / 14 + 0.02))
            if case .progress(let content) = board.snapshot(at: Date()) {
                env.activities.submit(id: "file.transfer", priority: .activeTimer, presentation: .compact, content: .status(content))
            }
            guard await wait(0.22) else { return }
        }
        board.update(file.id, fraction: 1)
        if case .finished(let content) = board.ended(file.id, at: Date()) {
            env.activities.submit(id: "file.transfer", priority: .trackChange, presentation: .peek, content: .status(content), duration: 3.2)
        }
        guard await wait(3.4) else { return }

        // 7. A Shortcuts message.
        try? BartuShortcuts.show(title: "Stand up and stretch", detail: "From your Shortcuts automation",
                                 symbol: "figure.walk", seconds: 3)
        guard await wait(3.4) else { return }

        // 8. Dashboards that hold no personal data: Timers, Stats.
        demoTimer = env.timers.startPomodoro().id
        guard await wait(0.8) else { return }
        env.coordinator.openDashboard(.timers)
        guard await wait(3) else { return }
        env.coordinator.openDashboard(.stats)
        guard await wait(3) else { return }
        env.coordinator.closeDashboard()
        guard await wait(1.5) else { return }
    }
}
#endif
