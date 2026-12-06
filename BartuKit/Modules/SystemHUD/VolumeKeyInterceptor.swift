import AppKit
import AudioToolbox
import CoreAudio
import CoreGraphics

/// Volume arithmetic for the intercepted keys. Pure, unit-tested.
enum VolumeStep {
    /// macOS's own steps: 16 per full range, 64 with ⌥⇧ held.
    static func next(from level: Double, up: Bool, fine: Bool) -> Double {
        let step = fine ? 1.0 / 64 : 1.0 / 16
        // Snap to the grid first so repeated presses land on the same steps
        // the system uses.
        let snapped = (level / step).rounded() * step
        let target = up ? snapped + step : snapped - step
        return max(0, min(1, target))
    }
}

/// EXPERIMENTAL, off by default: replaces the macOS volume indicator.
///
/// macOS offers no public way to hide its on-screen display (hiding the
/// OSD process needs System Integrity Protection disabled — not an option).
/// Instead, an event tap takes the volume / mute *keys* before the system
/// sees them and applies the change itself through Core Audio, the same
/// property the Sound menu sets. The system never gets the key, so it
/// shows no indicator; our CoreAudio listener shows the notch HUD.
///
/// Safety: only volume / mute keys are touched; every other event passes
/// through unchanged. Outputs without software volume (some HDMI / USB
/// devices) are left to the system. If this app stalls, macOS disables the
/// tap after its timeout and the keys work normally again.
@MainActor
final class VolumeKeyInterceptor {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private(set) var isRunning = false
    /// Volume keys handled here (diagnostics).
    private(set) var consumedCount = 0

    /// Starts the tap. Needs Accessibility; returns false without it.
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        let mask = CGEventMask(1) << CGEventMask(NX_SYSDEFINED)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let interceptor = Unmanaged<VolumeKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
            let consumed = MainActor.assumeIsolated { interceptor.consumes(type: type, event: event) }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        isRunning = true
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        isRunning = false
    }

    /// True if the event was a volume key we applied ourselves.
    private func consumes(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard let nsEvent = NSEvent(cgEvent: event), nsEvent.type == .systemDefined, nsEvent.subtype.rawValue == 8,
              let (key, isDown) = SystemLevelMonitor.decodeMediaKey(data1: nsEvent.data1),
              key == .soundUp || key == .soundDown || key == .mute else {
            return false
        }
        let device = SystemLevelMonitor.defaultOutputDevice()
        guard VolumeControl.isSettable(device) else { return false }
        if isDown {
            let fine = nsEvent.modifierFlags.contains(.option) && nsEvent.modifierFlags.contains(.shift)
            switch key {
            case .mute:
                VolumeControl.setMuted(device, !(VolumeControl.isMuted(device) ?? false))
            default:
                let level = VolumeControl.level(device) ?? 0
                let target = VolumeStep.next(from: level, up: key == .soundUp, fine: fine)
                VolumeControl.setLevel(device, target)
                // Like the system: changing the level unmutes (down to 0 stays muted-looking via level 0).
                if VolumeControl.isMuted(device) == true { VolumeControl.setMuted(device, false) }
            }
        }
        consumedCount += 1
        // Key down and up are both swallowed, so the system never reacts.
        return true
    }
}

/// Default-output volume through public Core Audio properties.
enum VolumeControl {
    private static var volume: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    private static var mute: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func isSettable(_ device: AudioObjectID) -> Bool {
        var volumeAddress = volume
        guard device != kAudioObjectUnknown, AudioObjectHasProperty(device, &volumeAddress) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &volumeAddress, &settable) == noErr && settable.boolValue
    }

    static func level(_ device: AudioObjectID) -> Double? {
        var volumeAddress = volume
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &volumeAddress, 0, nil, &size, &value) == noErr else { return nil }
        return Double(value)
    }

    static func setLevel(_ device: AudioObjectID, _ level: Double) {
        var volumeAddress = volume
        var value = Float32(level)
        AudioObjectSetPropertyData(device, &volumeAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    static func isMuted(_ device: AudioObjectID) -> Bool? {
        var muteAddress = mute
        guard AudioObjectHasProperty(device, &muteAddress) else { return nil }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &muteAddress, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    static func setMuted(_ device: AudioObjectID, _ muted: Bool) {
        var muteAddress = mute
        guard AudioObjectHasProperty(device, &muteAddress) else {
            // No mute control: mute means level 0.
            if muted { setLevel(device, 0) }
            return
        }
        var value = UInt32(muted ? 1 : 0)
        AudioObjectSetPropertyData(device, &muteAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}
