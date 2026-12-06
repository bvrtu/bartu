import CoreAudio
import Foundation

/// A Bluetooth audio device as CoreAudio sees it.
struct AudioDeviceInfo: Equatable, Sendable, Hashable {
    let name: String
    let isBluetooth: Bool
}

/// Per-device batteries (0…1), where macOS exposes them.
struct DeviceBatteries: Equatable, Sendable {
    var left: Double?
    var right: Double?
    var caseLevel: Double?
    /// Single-battery devices (headphones, speakers).
    var main: Double?

    var isEmpty: Bool { left == nil && right == nil && caseLevel == nil && main == nil }
}

enum DeviceEvent: Equatable, Sendable {
    case connected(name: String, batteries: DeviceBatteries?)
    case disconnected(name: String)
}

/// Pure pieces of the device module (unit-tested).
enum DeviceRules {
    /// Connected / disconnected Bluetooth audio devices between two device
    /// lists (by name: one AirPods pair can appear as input + output).
    static func changes(from old: Set<AudioDeviceInfo>, to new: Set<AudioDeviceInfo>) -> [DeviceEvent] {
        let before = Set(old.filter(\.isBluetooth).map(\.name))
        let after = Set(new.filter(\.isBluetooth).map(\.name))
        return after.subtracting(before).sorted().map { .connected(name: $0, batteries: nil) }
            + before.subtracting(after).sorted().map { .disconnected(name: $0) }
    }

    /// SF Symbol for a device name.
    static func symbol(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpods.max" }
        if lower.contains("airpods pro") { return "airpods.pro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") { return "beats.headphones" }
        if lower.contains("speaker") || lower.contains("homepod") || lower.contains("sound") { return "hifispeaker.fill" }
        return "headphones"
    }

    /// Batteries for `name` from `system_profiler SPBluetoothDataType -json`
    /// output (device_batteryLevelLeft / Right / Case / Main: "80%").
    static func batteries(named name: String, systemProfilerJSON data: Data) -> DeviceBatteries? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
        for controller in controllers {
            for entry in controller["device_connected"] as? [[String: Any]] ?? [] {
                guard let properties = entry[name] as? [String: Any] else { continue }
                func level(_ key: String) -> Double? {
                    guard let text = properties[key] as? String,
                          let value = Double(text.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) else { return nil }
                    return value / 100
                }
                let batteries = DeviceBatteries(
                    left: level("device_batteryLevelLeft"), right: level("device_batteryLevelRight"),
                    caseLevel: level("device_batteryLevelCase"), main: level("device_batteryLevelMain")
                )
                return batteries.isEmpty ? nil : batteries
            }
        }
        return nil
    }

    static func activity(for event: DeviceEvent) -> (id: String, priority: ActivityPriority, duration: TimeInterval, content: StatusContent) {
        switch event {
        case .connected(let name, let batteries):
            var levels: [StatusContent.Level] = []
            if let b = batteries {
                if let left = b.left { levels.append(.init(label: "L", value: left)) }
                if let right = b.right { levels.append(.init(label: "R", value: right)) }
                if let main = b.main { levels.append(.init(label: "", value: main)) }
                if let caseLevel = b.caseLevel { levels.append(.init(label: "Case", value: caseLevel)) }
            }
            let summary = levels.map { "\($0.label.isEmpty ? "Battery" : $0.label) \(StatusFormat.percent($0.value))" }
                .joined(separator: ", ")
            return ("device", .deviceConnection, 4, StatusContent(
                kind: .deviceConnected, symbol: symbol(for: name), title: name, subtitle: levels.isEmpty ? "Connected" : nil, levels: levels,
                accessibilityLabel: "\(name) connected" + (summary.isEmpty ? "" : ", \(summary)")))
        case .disconnected(let name):
            return ("device", .deviceConnection, 2.5, StatusContent(
                kind: .deviceDisconnected, symbol: symbol(for: name), title: name, subtitle: "Disconnected",
                accessibilityLabel: "\(name) disconnected"))
        }
    }
}

/// Watches CoreAudio's device list (public, no permission) for Bluetooth
/// audio devices appearing / disappearing. Batteries are read once per
/// connection with `system_profiler` off the main thread (no polling).
@MainActor
final class AudioDeviceMonitor {
    var onEvent: ((DeviceEvent) -> Void)?
    /// Replaced in tests.
    var batteryReader: (String, @escaping @Sendable (DeviceBatteries?) -> Void) -> Void = AudioDeviceMonitor.readBatteries

    private var devices: Set<AudioDeviceInfo> = []
    private var listener: AudioObjectPropertyListenerBlock?
    private var pending: ScheduledWork?
    private let scheduler: PresentationScheduling

    init(scheduler: PresentationScheduling) {
        self.scheduler = scheduler
    }

    private static var devicesAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
    )

    func start() {
        guard listener == nil else { return }
        devices = Self.currentDevices() // baseline: already-connected devices don't announce
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        listener = block
        var address = Self.devicesAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
    }

    func stop() {
        if let listener {
            var address = Self.devicesAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        }
        listener = nil
        pending?.cancel()
        pending = nil
    }

    /// Device lists change in bursts (input + output); settle first.
    private func scheduleRefresh() {
        pending?.cancel()
        pending = scheduler.schedule(after: 0.4) { [weak self] in
            self?.pending = nil
            self?.refresh()
        }
    }

    func refresh(with new: Set<AudioDeviceInfo>? = nil) {
        let new = new ?? Self.currentDevices()
        let events = DeviceRules.changes(from: devices, to: new)
        devices = new
        for event in events {
            onEvent?(event)
            if case .connected(let name, _) = event {
                // Batteries arrive a moment after the connection settles.
                batteryReader(name) { [weak self] batteries in
                    guard let batteries else { return }
                    Task { @MainActor in self?.onEvent?(.connected(name: name, batteries: batteries)) }
                }
            }
        }
    }

    static func currentDevices() -> Set<AudioDeviceInfo> {
        var size: UInt32 = 0
        var address = devicesAddress
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Set(ids.compactMap { id in
            guard let name = string(id, kAudioObjectPropertyName) else { return nil }
            var transport: UInt32 = 0
            var transportSize = UInt32(MemoryLayout<UInt32>.size)
            var transportAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyData(id, &transportAddress, 0, nil, &transportSize, &transport)
            let bluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
            return AudioDeviceInfo(name: name, isBluetooth: bluetooth)
        })
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// One `system_profiler` run (≈1 s, background) per connection.
    nonisolated static func readBatteries(name: String, completion: @escaping @Sendable (DeviceBatteries?) -> Void) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            process.arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "basic"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                completion(DeviceRules.batteries(named: name, systemProfilerJSON: data))
            } catch {
                completion(nil)
            }
        }
    }
}
