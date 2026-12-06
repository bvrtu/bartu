#if DEBUG
import AppKit
import Observation

/// DEBUG-only: answers "which process owns the notification banner on this
/// Mac?" with facts instead of assumptions.
///
/// When armed it records the on-screen window list (`CGWindowListCopyWindowInfo`,
/// which needs no Screen Recording permission for owner / bounds / layer),
/// then polls every 100 ms for at most 10 s. The first new window that looks
/// like a banner triggers AX dumps of its owner process, Notification Center
/// and UserNotificationCenter at +0, +100, +300 and +700 ms. Everything is
/// written to one session folder with a summary.
///
/// The geometry scoring below is *only* used to pick the window to
/// investigate. It is not, and must not become, part of the parser.
@MainActor
@Observable
final class BannerOwnerDiscovery {
    struct CGWindowRecord: Codable, Sendable {
        let number: Int
        let ownerPID: Int32
        let ownerName: String?
        let name: String?
        let bounds: CGRect
        let layer: Int
        let alpha: Double
        let isOnscreen: Bool
        let sharingState: Int?
        var bundleIdentifier: String?
        var localizedName: String?
        var executablePath: String?
        /// Milliseconds after arming when the window was first seen.
        var firstSeenMilliseconds: Int?
        var bannerScore = 0
        var scoreReasons: [String] = []
    }

    struct CGWindowReport: Codable, Sendable {
        let armedAt: Date
        let operatingSystem: String
        let primaryScreen: CGRect
        let pollIntervalMilliseconds: Int
        let timeoutMilliseconds: Int
        let relatedProcesses: [NotificationProcesses.ProcessDescription]
        let baseline: [CGWindowRecord]
        var newWindows: [CGWindowRecord] = []
        var likelyBannerWindowNumber: Int?
        var triggeredAtMilliseconds: Int?
        var finishedAtMilliseconds: Int?
    }

    private(set) var isArmed = false
    private(set) var status = "Idle"
    private(set) var lastSessionDirectory: URL?
    private(set) var lastSummaryURL: URL?
    /// Called with the confirmed banner owner's bundle identifier.
    @ObservationIgnored var onOwnerConfirmed: ((String) -> Void)?

    @ObservationIgnored private let snapshotter: AXSnapshotter
    @ObservationIgnored private let pollInterval: UInt64 = 100_000_000
    @ObservationIgnored private let timeout: TimeInterval = 10
    @ObservationIgnored private let repeatOffsets = [0, 100, 300, 700]

    init(snapshotter: AXSnapshotter) {
        self.snapshotter = snapshotter
    }

    // MARK: - Session

    func arm() {
        guard !isArmed else { return }
        isArmed = true
        status = "Armed — post a notification now (10 s)…"
        Task { await runSession() }
    }

    private func runSession() async {
        let armedAt = Date()
        let directory = AXTreeDumper.directory
            .appendingPathComponent("autodump-\(AXTreeDumper.timestampFormatter.string(from: armedAt))", isDirectory: true)
        let screen = Self.primaryScreenInCGCoordinates()
        let related = NotificationProcesses.relatedRunningProcesses()
        let baseline = Self.onScreenWindows().map { enrich($0) }
        let baselineByNumber = Dictionary(baseline.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        var report = CGWindowReport(
            armedAt: armedAt,
            operatingSystem: Foundation.ProcessInfo.processInfo.operatingSystemVersionString,
            primaryScreen: screen,
            pollIntervalMilliseconds: Int(pollInterval / 1_000_000),
            timeoutMilliseconds: Int(timeout * 1000),
            relatedProcesses: related,
            baseline: baseline
        )
        Log.accessibility.info("Banner discovery armed: baseline \(baseline.count) windows; related: \(related.map(\.label).joined(separator: ", "), privacy: .public)")

        var dumps: [String] = []
        let ownPID = Foundation.ProcessInfo.processInfo.processIdentifier
        func elapsed() -> Int { Int(Date().timeIntervalSince(armedAt) * 1000) }
        func recordNewWindows() {
            for window in Self.onScreenWindows()
            where window.ownerPID != ownPID && !report.newWindows.contains(where: { $0.number == window.number }) {
                // New window, or a baseline window that moved / resized / became visible.
                let before = baselineByNumber[window.number]
                let changed = before.map { $0.bounds != window.bounds || $0.alpha != window.alpha } ?? false
                guard before == nil || changed else { continue }
                var record = enrich(window)
                record.firstSeenMilliseconds = elapsed()
                (record.bannerScore, record.scoreReasons) = Self.score(record, screen: screen, related: related)
                if let before, changed {
                    record.scoreReasons.append("existing window changed (was \(NSStringFromRect(before.bounds)), alpha \(before.alpha))")
                }
                report.newWindows.append(record)
                Log.accessibility.info("New window #\(record.number) pid \(record.ownerPID) \(record.bundleIdentifier ?? record.ownerName ?? "?", privacy: .public) \(NSStringFromRect(record.bounds), privacy: .public) layer \(record.layer) score \(record.bannerScore)")
            }
        }

        // Poll until a likely banner shows up (or time runs out).
        var likely: CGWindowRecord?
        while Date().timeIntervalSince(armedAt) < timeout {
            try? await Task.sleep(nanoseconds: pollInterval)
            recordNewWindows()
            if let best = report.newWindows.filter({ $0.bannerScore >= 3 }).max(by: { $0.bannerScore < $1.bannerScore }) {
                likely = best
                break
            }
        }

        if let likely {
            report.likelyBannerWindowNumber = likely.number
            report.triggeredAtMilliseconds = elapsed()
            status = "Banner window found (pid \(likely.ownerPID)); dumping…"
            var previous = 0
            for offset in repeatOffsets {
                if offset > previous {
                    try? await Task.sleep(nanoseconds: UInt64(offset - previous) * 1_000_000)
                    previous = offset
                }
                recordNewWindows()
                dumps += await dumpRound(offset: offset, owner: likely, report: report, directory: directory)
            }
            if let owner = likely.bundleIdentifier, likely.ownerPID != ownPID {
                onOwnerConfirmed?(owner)
            }
        } else {
            status = "No banner-shaped window within \(Int(timeout)) s; dumping anyway…"
            dumps += await dumpRound(offset: elapsed(), owner: nil, report: report, directory: directory)
        }
        report.finishedAtMilliseconds = elapsed()

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.encoder.encode(report).write(to: directory.appendingPathComponent("cgwindows.json"), options: .atomic)
            let summaryURL = directory.appendingPathComponent("summary.txt")
            try Self.summary(report: report, likely: likely, dumps: dumps, directory: directory)
                .write(to: summaryURL, atomically: true, encoding: .utf8)
            lastSummaryURL = summaryURL
            lastSessionDirectory = directory
            status = likely == nil
                ? "Done — no banner window seen. See summary."
                : "Done — owner pid \(likely!.ownerPID) \(likely!.bundleIdentifier ?? "?")"
            NSWorkspace.shared.activateFileViewerSelecting([summaryURL])
        } catch {
            status = "Writing results failed: \(error.localizedDescription)"
        }
        isArmed = false
    }

    // MARK: - Dumps

    /// Dumps the banner owner, Notification Center, UserNotificationCenter
    /// and any other notification-related owner of a new window.
    private func dumpRound(offset: Int, owner: CGWindowRecord?, report: CGWindowReport, directory: URL) async -> [String] {
        struct Target {
            let label: String
            let fileStem: String
            let process: NotificationProcesses.ProcessDescription
            let bounds: [CGRect]
        }
        var targets: [Target] = []
        var seen = Set<Int32>()
        let likelyBounds = owner.map { [$0.bounds] } ?? []

        if let owner {
            let bounds = report.newWindows.filter { $0.ownerPID == owner.ownerPID }.map(\.bounds)
            targets.append(Target(
                label: "banner-owner",
                fileStem: "banner-owner-\(owner.ownerPID)-\(owner.bundleIdentifier ?? owner.ownerName ?? "unknown")",
                process: NotificationProcesses.info(for: owner.ownerPID),
                bounds: bounds
            ))
            seen.insert(owner.ownerPID)
        }
        var notes: [String] = []
        for (bundle, stem) in [(NotificationProcesses.notificationCenter, "notificationcenterui"), (NotificationProcesses.userNotificationCenter, "usernotificationcenter")] {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
                notes.append("\(stem): not running — nothing to dump")
                continue
            }
            guard !seen.contains(app.processIdentifier) else {
                notes.append("\(stem)-\(app.processIdentifier): same process as the banner owner (not dumped twice)")
                continue
            }
            seen.insert(app.processIdentifier)
            targets.append(Target(label: stem, fileStem: "\(stem)-\(app.processIdentifier)",
                                  process: NotificationProcesses.info(for: app.processIdentifier), bounds: likelyBounds))
        }
        let relatedPIDs = Set(report.relatedProcesses.map(\.pid))
        for window in report.newWindows where !seen.contains(window.ownerPID)
            && (relatedPIDs.contains(window.ownerPID) || owner == nil) {
            seen.insert(window.ownerPID)
            targets.append(Target(
                label: "new-window-owner",
                fileStem: "other-\(window.ownerPID)-\(window.bundleIdentifier ?? window.ownerName ?? "unknown")",
                process: NotificationProcesses.info(for: window.ownerPID),
                bounds: report.newWindows.filter { $0.ownerPID == window.ownerPID }.map(\.bounds)
            ))
        }

        let screens = AccessibilityNotificationSource.screenFramesInAXCoordinates()
        // Notes only once (first round), not for every repeat offset.
        var written: [String] = offset == repeatOffsets.first || owner == nil ? notes : []
        for target in targets {
            let dump = await snapshotter.run {
                ProcessAXDiagnostics.capture(
                    label: target.label, process: target.process, offsetMilliseconds: offset,
                    screens: screens, targetBounds: target.bounds
                )
            }
            let stem = "\(target.fileStem)-t\(offset)".replacingOccurrences(of: "/", with: "_")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Self.encoder.encode(dump).write(to: directory.appendingPathComponent("\(stem).json"), options: .atomic)
                let parse = NotificationParser().parse(dump.applicationSnapshot)
                try Self.render(dump, parse: parse).write(to: directory.appendingPathComponent("\(stem).txt"), atomically: true, encoding: .utf8)
                let nodes = dump.applicationSnapshot.nodeCount
                written.append("\(stem).json  (\(target.process.label); AXWindows=\(dump.windows.count) nodes=\(nodes) "
                    + "geometryMatches=\(dump.geometryMatches.count) parser banners=\(parse.banners.count) history=\(parse.history.count))")
            } catch {
                written.append("\(stem): write failed — \(error.localizedDescription)")
            }
        }
        return written
    }

    // MARK: - CGWindowList

    /// On-screen windows. Owner, bounds, layer and alpha are available
    /// without Screen Recording permission; window names are not.
    static func onScreenWindows() -> [CGWindowRecord] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { info in
            guard let number = info["kCGWindowNumber"] as? Int,
                  let pid = info["kCGWindowOwnerPID"] as? Int32,
                  let boundsDictionary = info["kCGWindowBounds"] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary) else { return nil }
            return CGWindowRecord(
                number: number,
                ownerPID: pid,
                ownerName: info["kCGWindowOwnerName"] as? String,
                name: info["kCGWindowName"] as? String,
                bounds: bounds,
                layer: info["kCGWindowLayer"] as? Int ?? 0,
                alpha: info["kCGWindowAlpha"] as? Double ?? 1,
                isOnscreen: info["kCGWindowIsOnscreen"] as? Bool ?? true,
                sharingState: info["kCGWindowSharingState"] as? Int
            )
        }
    }

    private func enrich(_ window: CGWindowRecord) -> CGWindowRecord {
        var record = window
        let app = NSRunningApplication(processIdentifier: window.ownerPID)
        record.bundleIdentifier = app?.bundleIdentifier
        record.localizedName = app?.localizedName
        record.executablePath = app?.executableURL?.path
        return record
    }

    /// Discovery-only heuristic (CG coordinates: origin top-left).
    nonisolated static func score(
        _ window: CGWindowRecord, screen: CGRect, related: [NotificationProcesses.ProcessDescription]
    ) -> (Int, [String]) {
        guard window.isOnscreen, window.alpha > 0, window.bounds.width > 1, window.bounds.height > 1 else {
            return (0, ["not visible"])
        }
        var score = 0
        var reasons: [String] = []
        let bundle = window.bundleIdentifier ?? ""
        if NotificationProcesses.defaultCandidates.contains(bundle) || related.contains(where: { $0.pid == window.ownerPID }) {
            score += 3
            reasons.append("notification-related owner")
        }
        let b = window.bounds
        if (200...700).contains(b.width), (40...400).contains(b.height),
           b.minX >= screen.midX, b.maxX >= screen.maxX - 80, b.minY <= screen.minY + 250 {
            score += 3
            reasons.append("banner-shaped, upper-right")
        } else if b.minY <= screen.minY + 250, b.maxX >= screen.minX + screen.width * 0.6 {
            score += 1
            reasons.append("touches upper-right area")
        }
        if b.width >= screen.width - 1, b.height >= screen.height - 1 {
            reasons.append("full-screen (Notification Center uses a full-screen banner window)")
        }
        return (score, reasons)
    }

    static func primaryScreenInCGCoordinates() -> CGRect {
        let frame = NSScreen.screens.first?.frame ?? .zero
        return CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
    }

    // MARK: - Output

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static func describe(_ w: CGWindowRecord) -> String {
        "#\(w.number) pid \(w.ownerPID) \(w.bundleIdentifier ?? "-") (\(w.localizedName ?? w.ownerName ?? "-")) "
            + "bounds=(\(Int(w.bounds.minX)),\(Int(w.bounds.minY)) \(Int(w.bounds.width))x\(Int(w.bounds.height))) "
            + "layer=\(w.layer) alpha=\(w.alpha) sharing=\(w.sharingState.map(String.init) ?? "-") "
            + "t=\(w.firstSeenMilliseconds.map { "\($0) ms" } ?? "-") score=\(w.bannerScore) [\(w.scoreReasons.joined(separator: "; "))]"
    }

    private static func summary(report: CGWindowReport, likely: CGWindowRecord?, dumps: [String], directory: URL) -> String {
        var lines = [
            "Auto-Dump Diagnostic Summary",
            "armed:    \(report.armedAt)",
            "macOS:    \(report.operatingSystem)",
            "screen:   \(Int(report.primaryScreen.width))x\(Int(report.primaryScreen.height)) (CG points, top-left origin)",
            "folder:   \(directory.path)",
            "baseline: \(report.baseline.count) on-screen windows",
            "",
            "Notification-related processes:",
        ]
        lines += report.relatedProcesses.isEmpty ? ["  (none)"] : report.relatedProcesses.map {
            "  \($0.label) — \($0.localizedName ?? "-") — \($0.executablePath ?? "-")"
        }
        lines += ["", "New CG windows:"]
        lines += report.newWindows.isEmpty ? ["  (none appeared)"] : report.newWindows.map { "  " + describe($0) }
        lines += ["", "Likely banner:"]
        if let likely {
            lines += [
                "  window number:     \(likely.number)",
                "  PID:               \(likely.ownerPID)",
                "  owner:             \(likely.ownerName ?? "-") / \(likely.localizedName ?? "-")",
                "  bundle identifier: \(likely.bundleIdentifier ?? "-")",
                "  executable:        \(likely.executablePath ?? "-")",
                "  bounds:            \(NSStringFromRect(likely.bounds))",
                "  layer / alpha:     \(likely.layer) / \(likely.alpha)",
                "  first seen:        \(likely.firstSeenMilliseconds.map { "\($0) ms after arming" } ?? "-")",
            ]
        } else {
            lines.append("  none — no new window scored as a banner within \(report.timeoutMilliseconds / 1000) s")
        }
        lines += ["", "AX trees dumped:"]
        lines += dumps.isEmpty ? ["  (none)"] : dumps.map { "  " + $0 }
        lines += ["", "Files: cgwindows.json (all windows), *.json (ProcessAXDump), *.txt (readable trees + parser result)."]
        return lines.joined(separator: "\n") + "\n"
    }

    private static func render(_ dump: ProcessAXDump, parse: NotificationParseResult) -> String {
        var lines = [
            "\(dump.label): \(dump.process.label) — \(dump.process.localizedName ?? "-")",
            "executable: \(dump.process.executablePath ?? "-")",
            "captured:   \(dump.capturedAt) (+\(dump.offsetMilliseconds) ms)",
            "macOS:      \(dump.operatingSystem)",
            "targets:    \(dump.targetBounds.map { NSStringFromRect($0) }.joined(separator: ", "))",
            "errors:     \(dump.errors.isEmpty ? "none" : dump.errors.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", "))",
            "",
            "── Parser result ──",
        ]
        if parse.banners.isEmpty && parse.history.isEmpty { lines.append("(nothing recognized)") }
        for (kind, items) in [("BANNER", parse.banners), ("HISTORY", parse.history)] {
            for item in items {
                lines.append("\(kind) [\(item.strategy.rawValue)] app=\(AXTreeDumper.q(item.appName)) title=\(AXTreeDumper.q(item.title)) subtitle=\(AXTreeDumper.q(item.subtitle)) body=\(AXTreeDumper.q(item.body))")
            }
        }
        lines += ["", "── Geometry matches (elements with the new window's bounds) ──"]
        lines += dump.geometryMatches.isEmpty ? ["(none)"] : dump.geometryMatches.map { "\($0.section): \($0.path)" }
        func section(_ title: String, _ nodes: [AXNodeSnapshot]) {
            lines += ["", "── \(title) ──"]
            if nodes.isEmpty { lines.append("(empty)") }
            for node in nodes { AXTreeDumper.renderNode(node, depth: 0, into: &lines) }
        }
        section("AXWindows (\(dump.windows.count))", dump.windows)
        section("AXChildren not in AXWindows", dump.applicationChildren)
        section("AXFocusedWindow", dump.focusedWindow.map { [$0] } ?? [])
        section("AXFocusedUIElement", dump.focusedElement.map { [$0] } ?? [])
        for (index, test) in dump.hitTests.enumerated() {
            lines += ["", "── Hit test \(index) (\(test.scope)) at (\(Int(test.point.x)),\(Int(test.point.y))) — "
                + (test.error.map { "AX error \($0)" } ?? "hit pid \(test.hitPID ?? 0)") + " ──"]
            lines += test.ancestorChain.enumerated().map { "  ↑\($0.offset) \($0.element)" }
            if let subtree = test.subtree { AXTreeDumper.renderNode(subtree, depth: 1, into: &lines) }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
#endif
