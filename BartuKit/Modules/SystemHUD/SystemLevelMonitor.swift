import AppKit
import AudioToolbox
import CoreAudio

/// Watches output volume / mute and display / keyboard brightness keys and
/// reports level changes for the notch HUD. Event-driven only:
///
/// - **Volume & mute:** CoreAudio property listeners on the default output
///   device (public API, no permission). Catches every source — keys,
///   Control Center, other apps.
/// - **Display brightness:** brightness keys (`NSEvent` system-defined
///   media-key events, available with the Accessibility permission we
///   already hold), then the level is read from DisplayServices — a private
///   framework, read-only, loaded with `dlsym` and skipped if missing.
///   Changes made with the Control Center slider are not observed.
/// - **Keyboard brightness:** keys only; no level is readable publicly.
///
/// The macOS system HUD is *not* suppressed (no stable public way), so the
/// notch HUD appears in addition to it.
@MainActor
final class SystemLevelMonitor {
    var onChange: ((HUDContent) -> Void)?
    static let hudDuration: TimeInterval = 1.6

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var levelListener: AudioObjectPropertyListenerBlock?
    private var keyMonitor: Any?
    private var lastVolume: (level: Double, muted: Bool)?
    private(set) var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        observeDefaultDevice()
        attach(to: Self.defaultOutputDevice())
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak self] event in
            // Global monitors deliver on the main thread.
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        detachFromDevice()
        if let deviceListener {
            var address = Self.defaultDeviceAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, deviceListener)
        }
        deviceListener = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: - Volume (CoreAudio)

    private static var defaultDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
    )
    private static var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain
    )
    private static var muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain
    )

    static func defaultOutputDevice() -> AudioObjectID {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = defaultDeviceAddress
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }

    private func observeDefaultDevice() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.attach(to: Self.defaultOutputDevice())
            }
        }
        deviceListener = listener
        var address = Self.defaultDeviceAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
    }

    private func attach(to newDevice: AudioObjectID) {
        guard newDevice != device else { return }
        detachFromDevice()
        device = newDevice
        guard device != kAudioObjectUnknown else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.volumeChanged() }
        }
        levelListener = listener
        var volume = Self.volumeAddress
        var mute = Self.muteAddress
        AudioObjectAddPropertyListenerBlock(device, &volume, .main, listener)
        AudioObjectAddPropertyListenerBlock(device, &mute, .main, listener)
        // Baseline only: switching devices is not a volume change.
        lastVolume = readVolume()
    }

    private func detachFromDevice() {
        guard device != kAudioObjectUnknown, let levelListener else { return }
        var volume = Self.volumeAddress
        var mute = Self.muteAddress
        AudioObjectRemovePropertyListenerBlock(device, &volume, .main, levelListener)
        AudioObjectRemovePropertyListenerBlock(device, &mute, .main, levelListener)
        self.levelListener = nil
        device = AudioObjectID(kAudioObjectUnknown)
    }

    private func readVolume() -> (level: Double, muted: Bool)? {
        guard device != kAudioObjectUnknown else { return nil }
        var level = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = Self.volumeAddress
        guard AudioObjectHasProperty(device, &address),
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &level) == noErr else { return nil }
        var muted = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        address = Self.muteAddress
        if AudioObjectHasProperty(device, &address) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted)
        }
        return (Double(level), muted != 0)
    }

    private func volumeChanged() {
        guard let current = readVolume() else { return }
        defer { lastVolume = current }
        if let lastVolume, abs(lastVolume.level - current.level) < 0.001, lastVolume.muted == current.muted { return }
        onChange?(HUDContent(kind: .volume, level: current.level, isMuted: current.muted))
    }

    // MARK: - Brightness keys

    /// NX key types carried by system-defined (subtype 8) events.
    enum MediaKey: Int {
        case soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
        case illuminationUp = 21, illuminationDown = 22, illuminationToggle = 23
    }

    /// Decodes a media-key event's `data1` into (key, isKeyDown).
    nonisolated static func decodeMediaKey(data1: Int) -> (key: MediaKey, isDown: Bool)? {
        let code = (data1 & 0xFFFF0000) >> 16
        let state = (data1 & 0xFF00) >> 8
        guard let key = MediaKey(rawValue: code) else { return nil }
        return (key, state == 0xA)
    }

    private func handle(_ event: NSEvent) {
        guard event.subtype.rawValue == 8, let (key, isDown) = Self.decodeMediaKey(data1: event.data1), isDown else { return }
        switch key {
        case .brightnessUp, .brightnessDown:
            // The system applies the change asynchronously; read it a moment later.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000)
                self?.onChange?(HUDContent(kind: .displayBrightness, level: DisplayBrightness.builtIn(), isMuted: false))
            }
        case .illuminationUp, .illuminationDown, .illuminationToggle:
            onChange?(HUDContent(kind: .keyboardBrightness, level: nil, isMuted: false))
        case .soundUp, .soundDown, .mute:
            break // CoreAudio reports these (with the resulting level).
        }
    }
}

/// Read-only built-in display brightness via the private DisplayServices
/// framework. Returns `nil` if the symbol or display isn't available.
enum DisplayBrightness {
    private typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32

    private static let getter: GetBrightness? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let symbol = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: GetBrightness.self)
    }()

    static func builtIn() -> Double? {
        guard let getter else { return nil }
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 8)
        guard CGGetOnlineDisplayList(8, &displays, &count) == .success else { return nil }
        for display in displays.prefix(Int(count)) where CGDisplayIsBuiltin(display) != 0 {
            var value: Float = 0
            if getter(display, &value) == 0 { return Double(value) }
        }
        return nil
    }
}
