import Foundation

/// Produces simulated notifications so the island can be developed and
/// verified without real incoming notifications or Accessibility access.
/// Available in release builds too (menu › Show Test Notification).
@MainActor
final class MockNotificationSource: NotificationSource {
    let name = "Simulation"
    let events: AsyncStream<CapturedNotification>

    private let continuation: AsyncStream<CapturedNotification>.Continuation
    private let resolver: ApplicationResolving
    private var rotationIndex = 0

    init(resolver: ApplicationResolving) {
        self.resolver = resolver
        (events, continuation) = AsyncStream.makeStream(of: CapturedNotification.self, bufferingPolicy: .bufferingNewest(32))
    }

    func start() async throws {}

    func stop() {}

    /// Fires the next fixture in `NotificationFixture.rotation`.
    func fireNext() {
        let fixtures = NotificationFixture.rotation
        fire(fixtures[rotationIndex % fixtures.count])
        rotationIndex += 1
    }

    func fire(_ fixture: NotificationFixture) {
        continuation.yield(makeNotification(from: fixture))
    }

    /// Three different apps in quick succession: exercises the queue.
    func fireBurst() {
        fire(.whatsApp)
        fire(.telegram)
        fire(.mail)
    }

    /// Several messages from the same sender: exercises coalescing.
    func fireSameSenderBurst() {
        let bodies = ["Neredesin?", "Geliyor musun?", "Haber ver 🙏"]
        for body in bodies {
            fire(NotificationFixture(
                appName: "WhatsApp", bundleIdentifier: "net.whatsapp.WhatsApp",
                title: "Ayşe", subtitle: nil, body: body, origin: .unknown
            ))
        }
    }

    private func makeNotification(from fixture: NotificationFixture) -> CapturedNotification {
        let resolved = resolver.resolve(appName: fixture.appName, bundleIdentifier: fixture.bundleIdentifier)
        return CapturedNotification(
            appName: fixture.appName,
            bundleIdentifier: resolved.bundleIdentifier ?? fixture.bundleIdentifier,
            title: fixture.title,
            subtitle: fixture.subtitle,
            body: fixture.body,
            appIcon: resolved.icon,
            source: fixture.origin,
            coalescedCount: fixture.count,
            iconSource: resolved.iconSource,
            remoteBundleIdentifier: resolved.remoteBundleIdentifier,
            identityConfidence: resolved.confidence
        )
    }
}
