import Foundation

/// A macOS build an adapter was verified on (fixtures, live checks).
struct VerifiedBuild: Equatable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let build: String
    var description: String { "macOS \(major).\(minor) (\(build))" }
}

/// State of an adapter at runtime. Adapters never fake data: when the
/// structure they rely on isn't there, they report it and produce nothing.
enum AdapterState: Equatable, Sendable {
    case working
    /// Running, but on a macOS version it wasn't verified on.
    case untestedOS(String)
    case unavailable(String)
    case off

    var label: String {
        switch self {
        case .working: "Working"
        case .untestedOS(let version): "Running on \(version) (not verified yet)"
        case .unavailable(let reason): "Unavailable — \(reason)"
        case .off: "Off"
        }
    }
}

/// One dependency on macOS internals, isolated behind a named boundary
/// with the builds it was verified on and what it provides.
protocol OSInternalAdapter {
    var name: String { get }
    /// What depends on it, in user terms.
    var provides: String { get }
    /// What it relies on (documented, not public API).
    var relyingOn: String { get }
    var verifiedOn: [VerifiedBuild] { get }
    @MainActor func state() -> AdapterState
}

enum OSInternals {
    static let macOS27 = VerifiedBuild(major: 27, minor: 0, build: "26A428")

    /// The running OS, and whether a list of verified builds covers its major.
    static var current: OperatingSystemVersion { ProcessInfo.processInfo.operatingSystemVersion }

    static func verified(_ builds: [VerifiedBuild], on version: OperatingSystemVersion = current) -> Bool {
        builds.contains { $0.major == version.majorVersion }
    }

    static func versionString(_ version: OperatingSystemVersion = current) -> String {
        "macOS \(version.majorVersion).\(version.minorVersion)"
    }

    /// Working, unless the OS is newer / older than anything verified.
    static func running(_ builds: [VerifiedBuild], on version: OperatingSystemVersion = current) -> AdapterState {
        verified(builds, on: version) ? .working : .untestedOS(versionString(version))
    }
}

/// Notification Center's Accessibility tree (banner windows, their static
/// texts and actions). Parsing is structural with fixtures from real dumps;
/// an unrecognized tree yields no notifications.
struct NotificationCenterAdapter: OSInternalAdapter {
    let source: AccessibilityNotificationSource
    let name = "Notification Center (Accessibility)"
    let provides = "Notifications in the notch"
    let relyingOn = "The AX structure of com.apple.notificationcenterui banners"
    let verifiedOn = [OSInternals.macOS27]

    @MainActor func state() -> AdapterState {
        switch source.state {
        case .running: OSInternals.running(verifiedOn)
        case .stopped: .off
        case .waitingForPermission: .unavailable("Accessibility permission needed")
        case .waitingForNotificationCenter: .unavailable("no Notification Center process yet")
        case .failed(let message): .unavailable(message)
        }
    }
}

/// The iPhone Mirroring notification store (keyed archives in a group
/// container). Read-only; readable only with Full Disk Access, which the app
/// never requests — without it, icons come from other sources.
struct RemoteNotificationStoreAdapter: OSInternalAdapter {
    let provider: RemoteNotificationIdentityProvider
    let name = "iPhone Mirroring notification store"
    let provides = "Exact identities of mirrored iPhone apps"
    let relyingOn = "group.com.apple.UserNotifications Remote/default archives"
    let verifiedOn = [OSInternals.macOS27]

    @MainActor func state() -> AdapterState {
        switch provider.availability {
        case .available: OSInternals.running(verifiedOn)
        case .permissionRequired: .unavailable("protected by macOS (needs Full Disk Access, never requested)")
        case .unavailable(let reason): .unavailable(reason)
        }
    }
}

/// System-wide Now Playing through the bundled MediaRemote adapter.
struct MediaRemoteProvider: OSInternalAdapter {
    let module: NowPlayingModule
    let enabled: Bool
    let name = "System Now Playing (MediaRemote adapter)"
    let provides = "Media from any app"
    let relyingOn = "MediaRemote via ungive/mediaremote-adapter run by /usr/bin/perl"
    let verifiedOn = [OSInternals.macOS27]

    @MainActor func state() -> AdapterState {
        guard enabled else { return .off }
        guard let source = module.systemSource else { return .unavailable("adapter not bundled in this build") }
        guard source.isRunning else { return .unavailable("adapter not running — Spotify and Music still work") }
        return OSInternals.running(verifiedOn)
    }
}
