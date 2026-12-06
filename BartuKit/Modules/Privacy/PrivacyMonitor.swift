import CoreAudio
import CoreMediaIO
import Foundation

enum PrivacySensor: String, Sendable { case camera, microphone }

enum PrivacyEvent: Equatable, Sendable {
    case started(PrivacySensor)
    case stopped(PrivacySensor)
}

enum PrivacyRules {
    /// Start: a brief notice at the highest priority (it may preempt a
    /// notification — it is short). Stop: a quieter, shorter notice.
    static func activity(for event: PrivacyEvent) -> (id: String, priority: ActivityPriority, duration: TimeInterval, content: StatusContent) {
        switch event {
        case .started(.camera):
            return ("privacy.camera", .criticalPrivacy, 2.5, StatusContent(
                kind: .cameraOn, symbol: "video.fill", tint: .green, value: "On", accessibilityLabel: "Camera in use"))
        case .stopped(.camera):
            return ("privacy.camera", .deviceConnection, 1.5, StatusContent(
                kind: .cameraOff, symbol: "video.slash.fill", value: "Off", accessibilityLabel: "Camera off"))
        case .started(.microphone):
            return ("privacy.microphone", .criticalPrivacy, 2.5, StatusContent(
                kind: .microphoneOn, symbol: "mic.fill", tint: .orange, value: "On", accessibilityLabel: "Microphone in use"))
        case .stopped(.microphone):
            return ("privacy.microphone", .deviceConnection, 1.5, StatusContent(
                kind: .microphoneOff, symbol: "mic.slash.fill", value: "Off", accessibilityLabel: "Microphone off"))
        }
    }
}

/// Debounced on/off state per sensor: brief flickers (a device probing its
/// input for a few ms) never produce a notice, and only real transitions
/// are reported.
@MainActor
final class SensorStateFilter {
    private let scheduler: PresentationScheduling
    private let settle: TimeInterval
    /// After a notice, further changes of that sensor within this window
    /// are tracked silently: a flapping input (Siri, a headset probing its
    /// microphone) shows one notice, not a stream of On / Off.
    private let cooldown: TimeInterval
    private(set) var reported: [PrivacySensor: Bool] = [:]
    private var pending: [PrivacySensor: ScheduledWork] = [:]
    private var lastAnnounced: [PrivacySensor: Date] = [:]
    var onEvent: ((PrivacyEvent) -> Void)?

    init(scheduler: PresentationScheduling, settle: TimeInterval = 0.5, cooldown: TimeInterval = 0) {
        self.scheduler = scheduler
        self.settle = settle
        self.cooldown = cooldown
    }

    /// Current raw state; the first call per sensor is a silent baseline.
    func update(_ sensor: PrivacySensor, active: Bool) {
        guard let last = reported[sensor] else {
            reported[sensor] = active
            return
        }
        pending[sensor]?.cancel()
        pending[sensor] = nil
        guard active != last else { return }
        pending[sensor] = scheduler.schedule(after: settle) { [weak self] in
            guard let self else { return }
            self.pending[sensor] = nil
            self.reported[sensor] = active
            let now = self.scheduler.now
            if let last = self.lastAnnounced[sensor], now.timeIntervalSince(last) < self.cooldown { return }
            self.lastAnnounced[sensor] = now
            self.onEvent?(active ? .started(sensor) : .stopped(sensor))
        }
    }
}

/// Camera and microphone "in use by any app" via public APIs, event-driven:
///
/// - microphone: CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere`
///   on every device with input streams
/// - camera: CoreMediaIO `kCMIODevicePropertyDeviceIsRunningSomewhere`
///
/// No camera / microphone permission is needed: we never open a device,
/// only read whether some process has. Which app uses it is not public.
@MainActor
final class PrivacyMonitor {
    let filter: SensorStateFilter
    private var audioListeners: [(AudioObjectID, AudioObjectPropertyListenerBlock)] = []
    private var audioListListener: AudioObjectPropertyListenerBlock?
    private var cameraListeners: [(CMIOObjectID, CMIOObjectPropertyListenerBlock)] = []
    private var isRunning = false

    init(scheduler: PresentationScheduling) {
        // 1.5 s settle and a 60 s quiet window: brief probes and flapping
        // inputs never become a stream of notices.
        filter = SensorStateFilter(scheduler: scheduler, settle: 1.5, cooldown: 60)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        attachMicrophones()
        attachCameras()
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.attachMicrophones()
                self?.attachCameras()
            }
        }
        audioListListener = block
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        detachMicrophones()
        detachCameras()
        if let audioListListener {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, audioListListener)
        }
        audioListListener = nil
    }

    // MARK: Microphone

    private static var runningAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    private func attachMicrophones() {
        detachMicrophones()
        for device in Self.inputDevices() {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.readMicrophone() }
            }
            var address = Self.runningAddress
            if AudioObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr {
                audioListeners.append((device, block))
            }
        }
        readMicrophone()
    }

    private func detachMicrophones() {
        for (device, block) in audioListeners {
            var address = Self.runningAddress
            AudioObjectRemovePropertyListenerBlock(device, &address, .main, block)
        }
        audioListeners = []
    }

    private func readMicrophone() {
        let active = audioListeners.contains { device, _ in
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var address = Self.runningAddress
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
        }
        filter.update(.microphone, active: active)
    }

    static func inputDevices() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return false }
            return !isOutputTap(name: deviceName(id), tapCount: tapCount(id))
        }
    }

    /// An aggregate built on a process tap (our visualizer's, or another
    /// app's) "inputs" what the Mac is *playing*, not a microphone: it must
    /// never raise the microphone notice.
    nonisolated static func isOutputTap(name: String?, tapCount: Int) -> Bool {
        if tapCount > 0 { return true }
        return name == ProductIdentity.displayName + " Visualizer"
    }

    private static func tapCount(_ id: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioAggregateDevicePropertyTapList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(id, &address), AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<CFString>.size
    }

    private static func deviceName(_ id: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    // MARK: Camera

    private static var cameraRunningAddress = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))

    private func attachCameras() {
        detachCameras()
        for device in Self.cameras() {
            let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.readCamera() }
            }
            var address = Self.cameraRunningAddress
            if CMIOObjectAddPropertyListenerBlock(device, &address, DispatchQueue.main, block) == noErr {
                cameraListeners.append((device, block))
            }
        }
        readCamera()
    }

    private func detachCameras() {
        for (device, block) in cameraListeners {
            var address = Self.cameraRunningAddress
            CMIOObjectRemovePropertyListenerBlock(device, &address, DispatchQueue.main, block)
        }
        cameraListeners = []
    }

    private func readCamera() {
        let active = cameraListeners.contains { device, _ in
            var running: UInt32 = 0
            var used: UInt32 = 0
            var address = Self.cameraRunningAddress
            return CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &running) == noErr
                && running != 0
        }
        filter.update(.camera, active: active)
    }

    static func cameras() -> [CMIOObjectID] {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &ids) == noErr else { return [] }
        return ids
    }
}
