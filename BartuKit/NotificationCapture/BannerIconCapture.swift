import AppKit
import ApplicationServices
import CryptoKit
import ScreenCaptureKit

/// Captures the app icon from a banner on screen (Screen Recording needed;
/// without it this does nothing). Only the 38 pt icon square is captured,
/// kept in memory, checked, and discarded unless it is an app icon.
@MainActor
final class BannerIconCapture {
    /// Off in Settings, or no permission: nothing is captured.
    var isEnabled: () -> Bool = { true }

    /// The banner slides in; captures start once it has had time to settle
    /// and repeat until two in a row agree.
    static let attemptDelays: [TimeInterval] = [0.3, 0.45, 0.65, 0.9, 1.2]

    var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// The icon in this banner, or nil (no permission, not an app icon —
    /// e.g. a sender's photo — or the banner left too early).
    func captureIcon(banner handle: AXElementHandle?, frame initialFrame: CGRect) async -> NSImage? {
        guard isEnabled(), hasPermission, #available(macOS 15.2, *) else { return nil }
        let start = Date()
        var previous: [Double]?
        for delay in Self.attemptDelays {
            let wait = delay - Date().timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            // The banner slides in: read where it is now.
            let bannerFrame = handle.flatMap(Self.liveFrame) ?? initialFrame
            let rect = BannerIconAnalysis.captureRect(forBanner: bannerFrame)
            let image: CGImage
            do {
                image = try await SCScreenshotManager.captureImage(in: rect)
            } catch {
                Log.parsing.debug("[BannerIcon] capture failed: \(error.localizedDescription, privacy: .public)")
                continue
            }
            guard let pixels = BannerIconAnalysis.Pixels(image) else { continue }
            let verdict = BannerIconAnalysis.verdict(for: pixels)
            Log.parsing.debug("[BannerIcon] attempt \(delay, privacy: .public)s \(image.width)px: \(String(describing: verdict), privacy: .public)")
            switch verdict {
            case .notAnAppIcon:
                return nil
            case .notSettled:
                previous = nil
            case .appIcon:
                guard let icon = BannerIconAnalysis.icon(from: image),
                      let cgIcon = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let print = BannerIconAnalysis.fingerprint(of: cgIcon) else { continue }
                if let previous, BannerIconAnalysis.distance(previous, print) <= BannerIconAnalysis.stableCaptureThreshold {
                    return icon
                }
                previous = print
            }
        }
        return nil
    }
}

extension BannerIconCapture {
    /// The banner's current frame (Accessibility, top-left origin).
    nonisolated static func liveFrame(_ handle: AXElementHandle) -> CGRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(handle.element, AXName.position as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(handle.element, AXName.size as CFString, &size) == .success,
              let position, let size else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }
}

/// Icons captured from banners, per app name, on disk
/// (`Application Support/Bartu/BannerIcons`). They show the app's real icon
/// from its second notification on, offline, and let the App Store search
/// pick the right listing by comparing artwork.
@MainActor
final class BannerIconStore {
    private let directory: URL
    private var images: [String: NSImage] = [:]
    private var fingerprints: [String: [Double]] = [:]
    private var loaded = Set<String>()

    init(directory: URL = ProductPaths.standard.applicationSupport.appendingPathComponent("BannerIcons", isDirectory: true)) {
        self.directory = directory
    }

    static func key(_ appName: String) -> String { AppIdentityMappingStore.key(appName) }

    private func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".png")
    }

    func icon(for appName: String) -> NSImage? {
        let key = Self.key(appName)
        load(key)
        return images[key]
    }

    func fingerprint(for appName: String) -> [Double]? {
        let key = Self.key(appName)
        load(key)
        return fingerprints[key]
    }

    /// Returns true when the icon is new or different from the stored one.
    @discardableResult
    func store(_ icon: NSImage, for appName: String) -> Bool {
        let key = Self.key(appName)
        guard !key.isEmpty, let cgImage = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let print = BannerIconAnalysis.fingerprint(of: cgImage) else { return false }
        load(key)
        if let old = fingerprints[key], BannerIconAnalysis.distance(old, print) <= BannerIconAnalysis.stableCaptureThreshold * 2 {
            return false
        }
        images[key] = icon
        fingerprints[key] = print
        if let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? png.write(to: fileURL(for: key), options: .atomic)
        }
        return true
    }

    func removeAll() {
        images = [:]
        fingerprints = [:]
        loaded = []
        try? FileManager.default.removeItem(at: directory)
    }

    private func load(_ key: String) {
        guard !key.isEmpty, loaded.insert(key).inserted,
              let data = try? Data(contentsOf: fileURL(for: key)),
              let rep = NSBitmapImageRep(data: data), let cgImage = rep.cgImage,
              let print = BannerIconAnalysis.fingerprint(of: cgImage) else { return }
        images[key] = NSImage(cgImage: cgImage, size: NSSize(width: BannerIconAnalysis.iconSize, height: BannerIconAnalysis.iconSize))
        fingerprints[key] = print
    }
}
