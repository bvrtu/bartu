import Foundation
import Observation

/// System stats, sampled only while someone looks:
///
/// - the Stats dashboard is open → every 1 s (with history for sparklines)
/// - the opt-in compact stats beside the notch → every 3 s
/// - otherwise → nothing runs (no timer, no reads)
@MainActor
@Observable
final class StatsModule {
    enum Consumer: Hashable { case dashboard, compact }

    private(set) var latest: SystemStatsSample?
    private(set) var cpuHistory: [Double] = []
    private(set) var memoryHistory: [Double] = []
    private(set) var networkHistory: [Double] = []

    @ObservationIgnored var read: () -> SystemCounters = { SystemCounterReader.read() }
    @ObservationIgnored var onSample: ((SystemStatsSample) -> Void)?
    @ObservationIgnored private let scheduler: PresentationScheduling
    @ObservationIgnored private var consumers: Set<Consumer> = []
    @ObservationIgnored private var previous: SystemCounters?
    @ObservationIgnored private var work: ScheduledWork?
    @ObservationIgnored private(set) var sampleCount = 0
    static let historyLength = 60
    /// Rates need two reads. The first sample after (re)starting comes from a
    /// short window, so the dashboard shows numbers almost at once instead of
    /// after a full interval.
    static let primingWindow: TimeInterval = 0.15

    init(scheduler: PresentationScheduling) {
        self.scheduler = scheduler
    }

    var isSampling: Bool { work != nil }

    /// Interval for the current consumers (nil = stopped).
    var interval: TimeInterval? {
        if consumers.contains(.dashboard) { return 1 }
        if consumers.contains(.compact) { return 3 }
        return nil
    }

    func setConsumer(_ consumer: Consumer, active: Bool) {
        let before = interval
        if active { consumers.insert(consumer) } else { consumers.remove(consumer) }
        guard interval != before else { return }
        work?.cancel()
        work = nil
        if interval == nil {
            previous = nil // stale deltas must not be used when restarting
        } else {
            tick()
        }
    }

    private func tick() {
        work = nil
        guard let interval else { return }
        let current = read()
        sampleCount += 1
        if let previous {
            let sample = SystemStatsSample.derive(previous: previous, current: current)
            latest = sample
            append(sample)
            onSample?(sample)
        }
        let isPriming = previous == nil
        previous = current
        work = scheduler.schedule(after: isPriming ? Self.primingWindow : interval) { [weak self] in self?.tick() }
    }

    #if DEBUG
    /// Fixture renders: fills history with given samples, no reads.
    func debugSeed(_ samples: [SystemStatsSample]) {
        samples.forEach(append)
        latest = samples.last
    }
    #endif

    private func append(_ sample: SystemStatsSample) {
        func push(_ value: Double, to array: inout [Double]) {
            array.append(value)
            if array.count > Self.historyLength { array.removeFirst(array.count - Self.historyLength) }
        }
        push(sample.cpu, to: &cpuHistory)
        push(sample.memory, to: &memoryHistory)
        push(sample.networkIn + sample.networkOut, to: &networkHistory)
    }
}
