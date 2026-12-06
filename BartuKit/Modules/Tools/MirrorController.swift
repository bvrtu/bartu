import AVFoundation
import AppKit
import Observation
import SwiftUI

/// Camera access + session, behind a protocol (a fake in tests; the real
/// camera is never touched by tests).
@MainActor
protocol CameraControlling: AnyObject {
    var authorization: AVAuthorizationStatus { get }
    func requestAccess() async -> Bool
    func start() -> Bool
    func stop()
    var isRunning: Bool { get }
    /// Preview layer for the running session (nil when stopped).
    var previewLayer: CALayer? { get }
    /// Cameras that can be used right now.
    func devices() -> [CameraDevice]
    /// Starts a specific camera (nil = automatic).
    func start(deviceID: String?) -> Bool
    /// The camera in use (nil when stopped).
    var activeDeviceID: String? { get }
    /// Mirror (selfie) or natural orientation, applied live.
    func setMirrored(_ mirrored: Bool)
    /// Called when the camera in use disappears.
    var onDisconnect: (() -> Void)? { get set }
}

extension CameraControlling {
    func devices() -> [CameraDevice] { [] }
    func start(deviceID: String?) -> Bool { start() }
    var activeDeviceID: String? { nil }
    func setMirrored(_ mirrored: Bool) {}
    var onDisconnect: (() -> Void)? {
        get { nil }
        set {}
    }
}

/// A camera the user can pick.
struct CameraDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let isBuiltIn: Bool

    /// Automatic: the built-in camera if there is one, else the first.
    static func automatic(in devices: [CameraDevice]) -> CameraDevice? {
        devices.first(where: \.isBuiltIn) ?? devices.first
    }

    /// The preferred camera if it is connected, otherwise automatic.
    static func resolve(preferred: String?, in devices: [CameraDevice]) -> CameraDevice? {
        devices.first { $0.id == preferred } ?? automatic(in: devices)
    }
}

/// The quick mirror. The camera runs **only** while the mirror is visible:
/// `start()` needs an explicit click, and `stop()` is called when the tab
/// changes, the dashboard closes, the display sleeps or the app quits.
@MainActor
@Observable
final class MirrorController {
    enum State: Equatable { case off, needsPermission, denied, starting, running, unavailable, disconnected }

    private(set) var state: State = .off
    /// Stopped within the last moment (the privacy notice for our own
    /// camera use is suppressed in that window too).
    private(set) var lastStoppedAt: Date?
    @ObservationIgnored let camera: CameraControlling
    @ObservationIgnored var now: () -> Date = Date.init
    /// Persisted choice (nil = Automatic).
    @ObservationIgnored var preferredCamera: () -> String? = { nil }
    @ObservationIgnored var savePreferredCamera: (String?) -> Void = { _ in }
    /// Persisted orientation (true = mirror / selfie view).
    private(set) var isMirrored = true
    @ObservationIgnored var saveMirrored: (Bool) -> Void = { _ in }
    private(set) var cameras: [CameraDevice] = []

    init(camera: CameraControlling) {
        self.camera = camera
        self.camera.onDisconnect = { [weak self] in self?.cameraDisconnected() }
    }

    func restore(mirrored: Bool) {
        isMirrored = mirrored
    }

    /// The camera in use, or the one Start would use.
    var currentCamera: CameraDevice? {
        if let active = camera.activeDeviceID { return cameras.first { $0.id == active } }
        return CameraDevice.resolve(preferred: preferredCamera(), in: cameras)
    }

    /// Re-reads connected cameras (on hover / open; never polled).
    func refreshCameras() {
        cameras = camera.devices()
    }

    /// The user picked a camera (nil = Automatic); switches live.
    func select(_ id: String?) {
        savePreferredCamera(id)
        guard isActive else { return }
        camera.stop()
        state = .starting
        state = camera.start(deviceID: CameraDevice.resolve(preferred: id, in: cameras)?.id) ? .running : .unavailable
        camera.setMirrored(isMirrored)
    }

    func toggleMirrored() {
        isMirrored.toggle()
        saveMirrored(isMirrored)
        camera.setMirrored(isMirrored)
    }

    /// The camera in use went away: fall back to Automatic, or stop and say so.
    func cameraDisconnected() {
        guard isActive else { return }
        camera.stop()
        refreshCameras()
        if let fallback = CameraDevice.automatic(in: cameras), camera.start(deviceID: fallback.id) {
            camera.setMirrored(isMirrored)
            state = .running
        } else {
            lastStoppedAt = now()
            state = .disconnected
        }
    }

    var isActive: Bool { state == .running || state == .starting }

    /// True while our own mirror explains the camera use.
    func ownsCameraUse(at date: Date) -> Bool {
        isActive || lastStoppedAt.map { date.timeIntervalSince($0) < 3 } ?? false
    }

    /// Only from a user click ("Start Mirror").
    func start() async {
        guard !isActive else { return }
        switch camera.authorization {
        case .authorized:
            break
        case .notDetermined:
            state = .needsPermission
            guard await camera.requestAccess() else {
                state = .denied
                return
            }
        default:
            state = .denied
            return
        }
        state = .starting
        refreshCameras()
        let device = CameraDevice.resolve(preferred: preferredCamera(), in: cameras)
        state = camera.start(deviceID: device?.id) ? .running : .unavailable
        if state == .running { camera.setMirrored(isMirrored) }
    }

    /// Always safe to call; stops the session immediately.
    func stop() {
        guard state != .off else { return }
        if camera.isRunning || isActive { lastStoppedAt = now() }
        camera.stop()
        if state != .denied, state != .disconnected { state = .off }
    }
}

/// AVFoundation implementation: front / built-in camera, preview only (no
/// frames are read, stored or sent anywhere).
@MainActor
final class AVCameraController: CameraControlling {
    private var session: AVCaptureSession?
    private var layer: AVCaptureVideoPreviewLayer?
    private var device: AVCaptureDevice?
    private var disconnectObserver: NSObjectProtocol?
    var onDisconnect: (() -> Void)?

    private static let deviceTypes: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera]

    func devices() -> [CameraDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: Self.deviceTypes, mediaType: .video, position: .unspecified).devices
            .map { CameraDevice(id: $0.uniqueID, name: $0.localizedName, isBuiltIn: $0.deviceType == .builtInWideAngleCamera) }
    }

    var activeDeviceID: String? { session?.isRunning == true ? device?.uniqueID : nil }

    func setMirrored(_ mirrored: Bool) {
        layer?.connection?.automaticallyAdjustsVideoMirroring = false
        layer?.connection?.isVideoMirrored = mirrored
    }

    var authorization: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .video) }

    func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    var isRunning: Bool { session?.isRunning ?? false }
    var previewLayer: CALayer? { layer }

    func start() -> Bool { start(deviceID: nil) }

    func start(deviceID: String?) -> Bool {
        let available = AVCaptureDevice.DiscoverySession(deviceTypes: Self.deviceTypes, mediaType: .video, position: .unspecified).devices
        guard let device = available.first(where: { $0.uniqueID == deviceID })
                ?? available.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? available.first,
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        let session = AVCaptureSession()
        session.sessionPreset = .medium
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.connection?.automaticallyAdjustsVideoMirroring = false
        layer.connection?.isVideoMirrored = true
        session.startRunning()
        self.session = session
        self.layer = layer
        self.device = device
        disconnectObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onDisconnect?() }
        }
        return session.isRunning
    }

    func stop() {
        disconnectObserver.map(NotificationCenter.default.removeObserver)
        disconnectObserver = nil
        device = nil
        session?.stopRunning()
        if let session {
            session.inputs.forEach(session.removeInput)
        }
        session = nil
        layer?.removeFromSuperlayer()
        layer = nil
    }
}

/// Hosts the preview layer.
struct MirrorPreview: NSViewRepresentable {
    let layer: CALayer?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer, layer.superlayer !== view.layer else { return }
        view.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        layer.frame = view.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(layer)
    }
}
