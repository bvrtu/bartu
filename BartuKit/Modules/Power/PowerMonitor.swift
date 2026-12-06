import Foundation
import IOKit.ps

/// Snapshot of the internal battery / power source.
struct PowerState: Equatable, Sendable {
    /// 0…1
    var charge: Double
    var isPluggedIn: Bool
    var isCharging: Bool
    var isCharged: Bool
    /// Minutes, when macOS has an estimate.
    var minutesToFull: Int?
    var minutesToEmpty: Int?

    /// Parses one `IOPSGetPowerSourceDescription` dictionary. Nil for
    /// sources that aren't an internal battery (UPS, accessories).
    static func parse(_ description: [String: Any]) -> PowerState? {
        guard (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
              let current = description[kIOPSCurrentCapacityKey] as? Int,
              let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { return nil }
        func minutes(_ key: String) -> Int? {
            guard let value = description[key] as? Int, value > 0 else { return nil } // -1 = calculating
            return value
        }
        return PowerState(
            charge: Double(current) / Double(max),
            isPluggedIn: (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue,
            isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
            isCharged: description[kIOPSIsChargedKey] as? Bool ?? false,
            minutesToFull: minutes(kIOPSTimeToFullChargeKey),
            minutesToEmpty: minutes(kIOPSTimeToEmptyKey)
        )
    }
}

enum PowerEvent: Equatable, Sendable {
    case chargerConnected(PowerState)
    case chargerDisconnected(PowerState)
    /// Crossed 20 % on battery.
    case lowBattery(PowerState)
    /// Crossed 10 % on battery.
    case criticalBattery(PowerState)
    case fullyCharged(PowerState)
}

/// Pure transition rules (unit-tested). The first reading is a baseline.
enum PowerEventDetector {
    static let lowThreshold = 0.20
    static let criticalThreshold = 0.10

    static func events(from old: PowerState?, to new: PowerState) -> [PowerEvent] {
        guard let old else { return [] }
        var events: [PowerEvent] = []
        if !old.isPluggedIn, new.isPluggedIn { events.append(.chargerConnected(new)) }
        if old.isPluggedIn, !new.isPluggedIn { events.append(.chargerDisconnected(new)) }
        if !new.isPluggedIn {
            if old.charge > criticalThreshold, new.charge <= criticalThreshold {
                events.append(.criticalBattery(new))
            } else if old.charge > lowThreshold, new.charge <= lowThreshold {
                events.append(.lowBattery(new))
            }
        }
        let wasFull = old.isCharged || (old.isPluggedIn && old.charge >= 0.995)
        let isFull = new.isPluggedIn && (new.isCharged || new.charge >= 0.995)
        if isFull, !wasFull, old.isPluggedIn { events.append(.fullyCharged(new)) }
        return events
    }

    /// Activity for an event: (id, priority, duration, content).
    static func activity(for event: PowerEvent) -> (id: String, priority: ActivityPriority, duration: TimeInterval, content: StatusContent) {
        switch event {
        case .chargerConnected(let state):
            var content = StatusContent(kind: .chargerConnected, symbol: "bolt.fill", tint: .green,
                                        value: StatusFormat.percent(state.charge), level: state.charge,
                                        accessibilityLabel: "Charging, \(StatusFormat.percent(state.charge))")
            if let minutes = state.minutesToFull {
                content.accessibilityLabel += ", \(StatusFormat.duration(minutes: minutes)) until full"
            }
            return ("power", .deviceConnection, 2.5, content)
        case .chargerDisconnected(let state):
            return ("power", .deviceConnection, 2.5, StatusContent(
                kind: .chargerDisconnected, symbol: "powerplug", value: StatusFormat.percent(state.charge),
                level: state.charge, accessibilityLabel: "On battery, \(StatusFormat.percent(state.charge))"))
        case .lowBattery(let state):
            return ("power", .deviceConnection, 4, StatusContent(
                kind: .lowBattery, symbol: "battery.25percent", tint: .orange,
                value: StatusFormat.percent(state.charge), level: state.charge,
                title: "Low Battery", subtitle: remaining(state),
                accessibilityLabel: "Low battery, \(StatusFormat.percent(state.charge)) remaining"))
        case .criticalBattery(let state):
            return ("power", .urgent, 5, StatusContent(
                kind: .criticalBattery, symbol: "battery.0percent", tint: .red,
                value: StatusFormat.percent(state.charge), level: state.charge,
                title: "Battery Critically Low", subtitle: remaining(state),
                accessibilityLabel: "Battery critically low, \(StatusFormat.percent(state.charge)) remaining"))
        case .fullyCharged(let state):
            return ("power", .deviceConnection, 3, StatusContent(
                kind: .fullyCharged, symbol: "battery.100percent.bolt", tint: .green,
                value: StatusFormat.percent(state.charge), level: state.charge,
                accessibilityLabel: "Fully charged"))
        }
    }

    /// The percentage is already in the wing: the strip adds time left.
    private static func remaining(_ state: PowerState) -> String {
        guard let minutes = state.minutesToEmpty else { return "Connect to power" }
        return "\(StatusFormat.duration(minutes: minutes)) left"
    }
}

/// Event-driven power monitoring: `IOPSNotificationCreateRunLoopSource`
/// fires on every power-source change (no polling). Macs without a battery
/// simply never produce a state.
@MainActor
final class PowerMonitor {
    var onEvent: ((PowerEvent) -> Void)?
    private(set) var state: PowerState?
    private var source: CFRunLoopSource?

    func start() {
        guard source == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let created = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh() }
        }, context)?.takeRetainedValue() else { return }
        source = created
        CFRunLoopAddSource(CFRunLoopGetMain(), created, .defaultMode)
        state = Self.read() // baseline
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
        source = nil
        state = nil
    }

    private func refresh() {
        guard let new = Self.read() else { return }
        let events = PowerEventDetector.events(from: state, to: new)
        state = new
        events.forEach { onEvent?($0) }
    }

    static func read() -> PowerState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            if let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
               let state = PowerState.parse(description) {
                return state
            }
        }
        return nil
    }
}
