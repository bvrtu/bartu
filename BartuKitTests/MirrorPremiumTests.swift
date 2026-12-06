import AVFoundation
import AppKit
import Foundation
import Testing
@testable import BartuKit

/// A camera rig with several devices and a disconnect switch.
@MainActor
final class MultiCamera: CameraControlling {
    var authorization: AVAuthorizationStatus = .authorized
    var available: [CameraDevice] = [
        CameraDevice(id: "usb", name: "USB Camera", isBuiltIn: false),
        CameraDevice(id: "builtin", name: "FaceTime HD Camera", isBuiltIn: true),
    ]
    private(set) var running: String?
    private(set) var mirrored: Bool?
    var onDisconnect: (() -> Void)?

    func requestAccess() async -> Bool { true }
    func start() -> Bool { start(deviceID: nil) }
    func start(deviceID: String?) -> Bool {
        guard let device = CameraDevice.resolve(preferred: deviceID, in: available) else { return false }
        running = device.id
        return true
    }
    func stop() { running = nil }
    var isRunning: Bool { running != nil }
    var previewLayer: CALayer? { nil }
    func devices() -> [CameraDevice] { available }
    var activeDeviceID: String? { running }
    func setMirrored(_ mirrored: Bool) { self.mirrored = mirrored }

    func unplug(_ id: String) {
        available.removeAll { $0.id == id }
        if running == id { onDisconnect?() }
    }
}

@MainActor
@Suite("Mirror premium")
struct MirrorPremiumTests {
    @Test func automaticPrefersBuiltIn() async {
        let camera = MultiCamera()
        let mirror = MirrorController(camera: camera)
        await mirror.start()
        #expect(camera.running == "builtin")
        #expect(camera.mirrored == true)
    }

    @Test func preferredCameraIsUsedAndPersisted() async {
        let camera = MultiCamera()
        let mirror = MirrorController(camera: camera)
        var saved: String?
        mirror.preferredCamera = { saved }
        mirror.savePreferredCamera = { saved = $0 }
        await mirror.start()
        mirror.select("usb")
        #expect(saved == "usb")
        #expect(camera.running == "usb")
        mirror.stop()
        await mirror.start()
        #expect(camera.running == "usb")
    }

    @Test func disconnectFallsBackThenStops() async {
        let camera = MultiCamera()
        let mirror = MirrorController(camera: camera)
        mirror.preferredCamera = { "usb" }
        await mirror.start()
        camera.unplug("usb")
        #expect(mirror.state == .running)
        #expect(camera.running == "builtin")
        camera.unplug("builtin")
        #expect(mirror.state == .disconnected)
        #expect(!camera.isRunning)
    }

    @Test func orientationTogglesLiveAndPersists() async {
        let camera = MultiCamera()
        let mirror = MirrorController(camera: camera)
        var saved = true
        mirror.saveMirrored = { saved = $0 }
        await mirror.start()
        mirror.toggleMirrored()
        #expect(!mirror.isMirrored && saved == false && camera.mirrored == false)
    }

    @Test func settingsDefaults() {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "mirror-\(UUID().uuidString)")!)
        #expect(settings.mirrorCameraID == nil)
        #expect(settings.mirrorShowsMirrored)
    }
}
