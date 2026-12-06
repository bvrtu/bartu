import Foundation

/// In-app updates, provided by the app target (Sparkle) so BartuKit and
/// its tests don't depend on the updater. `nil` = this build has no updater
/// (no feed URL or key configured) and the UI says so instead of faking one.
@MainActor
public protocol AppUpdater: AnyObject {
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    func checkForUpdates()
}

@MainActor
public enum AppUpdates {
    /// Set by the app target before `BartuApp.run()`.
    public static var updater: AppUpdater?

    /// A feed and key are both configured (Info.plist, from build settings).
    public static func isConfigured(_ info: [String: Any]? = Bundle.main.infoDictionary) -> Bool {
        guard let feed = info?["SUFeedURL"] as? String, let key = info?["SUPublicEDKey"] as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil else { return false }
        return !key.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
