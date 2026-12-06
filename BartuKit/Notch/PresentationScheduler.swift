import Foundation

/// A cancellable, one-shot piece of scheduled work.
@MainActor
final class ScheduledWork {
    private(set) var isCancelled = false
    private var onCancel: (() -> Void)?

    init(onCancel: (() -> Void)? = nil) {
        self.onCancel = onCancel
    }

    func setCancelHandler(_ handler: @escaping () -> Void) {
        onCancel = handler
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        onCancel?()
        onCancel = nil
    }
}

/// Time source + delayed execution for the presentation state machine.
/// Injected so tests can drive time deterministically.
@MainActor
protocol PresentationScheduling: AnyObject {
    var now: Date { get }
    @discardableResult
    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> ScheduledWork
}

/// Production scheduler: one sleeping task per pending timer, nothing at all
/// when idle (no polling, no display link).
@MainActor
final class MainActorScheduler: PresentationScheduling {
    var now: Date { Date() }

    @discardableResult
    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> ScheduledWork {
        let work = ScheduledWork()
        let task = Task { @MainActor in
            // Continuous clock: time asleep counts. `sleep(nanoseconds:)`
            // runs on uptime, which stops while the Mac sleeps, so a timer
            // or calendar nudge due during sleep fired late by the whole
            // sleep. Now it fires at wake.
            try? await Task.sleep(for: .seconds(max(0, delay)), clock: .continuous)
            guard !Task.isCancelled, !work.isCancelled else { return }
            action()
        }
        work.setCancelHandler { task.cancel() }
        return work
    }
}
