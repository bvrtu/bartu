#if canImport(Sparkle)
import BartuKit
import Sparkle

/// Sparkle 2, standard user driver. Started only when the build has a feed
/// URL and an EdDSA public key; otherwise the app shows "no updater".
@MainActor
final class SparkleUpdater: AppUpdater {
    private let controller: SPUStandardUpdaterController

    init() {
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() { controller.checkForUpdates(nil) }
}
#endif
