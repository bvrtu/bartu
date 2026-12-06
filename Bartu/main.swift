import BartuKit

// All app code lives in BartuKit so it can be unit tested and
// built by both Xcode and SwiftPM. This target only provides the bundle
// and the updater (Sparkle is linked into the app target only).
#if canImport(Sparkle)
MainActor.assumeIsolated {
    if AppUpdates.isConfigured() { AppUpdates.updater = SparkleUpdater() }
}
#endif
BartuApp.run()
