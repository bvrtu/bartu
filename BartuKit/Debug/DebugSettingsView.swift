import SwiftUI

// MARK: - Debug

#if DEBUG
struct DebugSettingsView: View {
    let environment: AppEnvironment

    var body: some View {
        let source = environment.accessibilitySource
        let debug = environment.debug
        Form {
            Section("Capture") {
                LabeledContent("Accessibility", value: environment.permissions.isTrusted ? "Granted" : "Not granted")
                LabeledContent("Active source", value: source.name)
                LabeledContent("State", value: source.state.label)
                LabeledContent("Confirmed banner owner", value: environment.settings.confirmedBannerOwnerBundleIdentifier ?? "— (not discovered yet)")
                DisclosureGroup("Observed processes (\(source.observedProcessSummaries.count))") {
                    ForEach(source.observedProcessSummaries, id: \.self) { Text($0).font(.caption.monospaced()) }
                }
                LabeledContent("Observer events", value: "\(source.observerEventCount)")
                LabeledContent("Scans (poll-triggered)", value: "\(source.scanCount) (\(source.pollTriggeredScanCount))")
                LabeledContent("Last scan", value: String(format: "%@ · %.1f ms", source.lastScanSummary, source.lastScanDuration * 1000))
                LabeledContent("Captured", value: "\(source.emittedCount)")
                DisclosureGroup("Observer registrations") {
                    ForEach(source.observerRegistrations, id: \.self) { Text($0).font(.caption.monospaced()) }
                }
                Button("Scan Now") { source.scanNow() }
            }

            Section("Last captured notification") {
                if let last = environment.router.lastCaptured {
                    LabeledContent("App", value: "\(last.appName) (\(last.bundleIdentifier ?? "no bundle id"))")
                    LabeledContent("Title", value: last.title ?? "—")
                    LabeledContent("Subtitle", value: last.subtitle ?? "—")
                    LabeledContent("Body", value: last.body ?? "—")
                    LabeledContent("Origin", value: last.source == .iPhoneMirroring ? "iPhone mirrored" : last.source.rawValue)
                    LabeledContent("Bundle ID", value: last.bundleIdentifier ?? last.remoteBundleIdentifier.map { "\($0) (not installed)" } ?? "—")
                    LabeledContent("Icon source", value: last.iconSource.rawValue)
                } else {
                    Text("None yet").foregroundStyle(.secondary)
                }
            }

            Section("Notification Center AX tree") {
                HStack {
                    Button("Dump Now") { debug.dumpNow() }
                    Button(debug.isDelayedDumpPending ? "Dumping in 5 s…" : "Dump in 5 s") { debug.dumpAfterDelay() }
                    Button(debug.isAutoDumpArmed ? "Armed…" : "Dump on Next Notification") { debug.armAutoDump() }
                }
                HStack {
                    Button("Post Real System Notification") { debug.postRealSystemNotification() }
                    Button("Reveal Dumps") { debug.revealDumpsFolder() }
                }
                if let summary = debug.lastDumpSummary {
                    Text(summary).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                LabeledContent("Banner-owner discovery", value: debug.discovery.status)
                if let summary = debug.discovery.lastSummaryURL {
                    Text(summary.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if environment.settings.confirmedBannerOwnerBundleIdentifier != nil {
                    Button("Forget Confirmed Banner Owner") { debug.forgetConfirmedOwner() }
                }
            }

            Section("Simulation") {
                HStack {
                    Button("WhatsApp") { debug.simulate(.whatsApp) }
                    Button("Telegram") { debug.simulate(.telegram) }
                    Button("Mail") { debug.simulate(.mail) }
                    Button("Long") { debug.simulate(.messagesLong) }
                    Button("iPhone") { debug.simulate(.instagramFromIPhone) }
                }
                HStack {
                    Button("Burst") { debug.simulateBurst() }
                    Button("Same-Sender Burst") { debug.simulateSameSenderBurst() }
                }
                Text("Global shortcut: ⌃⌥⌘N fires the next test notification.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Official app icons") {
                LabeledContent("Remote notification store", value: environment.remoteIdentity.availability.label)
                if let match = environment.remoteIdentity.lastMatchSummary {
                    Text(match).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                LabeledContent("Last event", value: environment.officialIcons.lastEvent ?? "—")
                LabeledContent("Cached icons", value: "\(environment.officialIcons.cache.cachedBundleIdentifiers().count)")
                HStack {
                    Button("Probe Remote Store") { Task { await environment.remoteIdentity.refreshAvailability(force: true) } }
                    Button("Clear Icon Cache") { environment.officialIcons.clearCache() }
                    Button("Reveal Cache") {
                        NSWorkspace.shared.activateFileViewerSelecting([environment.officialIcons.cache.directory])
                    }
                }
            }

            Section("Geometry") {
                Toggle("Show geometry overlay", isOn: Binding(
                    get: { environment.settings.showGeometryOverlay },
                    set: { debug.setOverlayVisible($0) }
                ))
                LabeledContent("Presentation", value: "\(environment.presentation.phase.rawValue), queued \(environment.presentation.queuedCount)")
            }
        }
        .formStyle(.grouped)
    }
}
#endif
