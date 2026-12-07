import AppKit
import ApplicationServices
import Observation

/// One process whose accessibility tree is watched for banners.
struct AXObservedProcess {
    let pid: pid_t
    let bundleIdentifier: String
    let applicationElement: AXUIElement
    /// `nil` if the observer could not be created; the process is then
    /// covered by the fallback poll only.
    let observerSession: AXObserverSession?
}

/// Captures banners from macOS Notification Center through the
/// Accessibility API.
///
/// How it works:
/// 1. Attach an `AXObserver` to every candidate banner-owning process
///    (`NotificationProcesses.candidates`: a DEBUG-confirmed owner first,
///    then `com.apple.notificationcenterui` and
///    `com.apple.UserNotificationCenter`). Callbacks are only triggers.
/// 2. On a trigger, snapshot those processes' windows off the main thread
///    (`AXSnapshotter`) and parse them (`NotificationParser`).
/// 3. Deduplicate (`NotificationDeduplicator`), enrich with bundle id / icon
///    (`ApplicationResolving`) and emit new notifications on `events`.
///
/// A low-frequency fallback poll (a few AX calls every couple of seconds,
/// full scan only when a watched process's window list changes) covers
/// cases where the observer doesn't fire. Idle cost is negligible.
///
/// Notifications already on screen when capture starts are recorded as seen
/// and never presented.
@MainActor
@Observable
final class AccessibilityNotificationSource: NotificationSource {
    enum State: Equatable {
        case stopped
        case waitingForPermission
        case waitingForNotificationCenter
        case running
        case failed(String)

        var label: String {
            switch self {
            case .stopped: "Stopped"
            case .waitingForPermission: "Waiting for Accessibility permission"
            case .waitingForNotificationCenter: "Waiting for a notification process"
            case .running: "Running"
            case .failed(let message): "Failed: \(message)"
            }
        }
    }

    nonisolated static let notificationCenterBundleIdentifier = NotificationProcesses.notificationCenter

    let name = "Accessibility (Notification Center)"
    @ObservationIgnored let events: AsyncStream<CapturedNotification>

    // MARK: Diagnostics (observable)

    private(set) var state: State = .stopped
    /// "com.apple.notificationcenterui pid 774 — observer 10/10" per process.
    private(set) var observedProcessSummaries: [String] = []
    private(set) var observerRegistrations: [String] = []
    private(set) var observerEventCount = 0
    private(set) var scanCount = 0
    private(set) var pollTriggeredScanCount = 0
    private(set) var lastScanNodeCount = 0
    private(set) var lastScanDuration: TimeInterval = 0
    private(set) var lastScanSummary = "—"
    private(set) var emittedCount = 0

    // MARK: Configuration

    @ObservationIgnored var fallbackPollInterval: TimeInterval = 2.0
    /// When this many unseen notifications show up in a single scan, it is a
    /// history reveal (e.g. Notification Center opened), not new banners.
    @ObservationIgnored var bulkRevealThreshold = 5
    @ObservationIgnored var shouldSuppressNativeBanner: () -> Bool = { false }
    /// Reads the app icon from the banner itself (nil: never).
    @ObservationIgnored var bannerIconCapture: BannerIconCapture?
    /// A banner's own icon, captured after the notification was emitted.
    @ObservationIgnored var onBannerIcon: ((CapturedNotification, NSImage) -> Void)?
    /// Bundle identifiers to watch, most likely owner first.
    @ObservationIgnored var candidateBundleIdentifiers: () -> [String] = { NotificationProcesses.defaultCandidates }

    // MARK: Dependencies & private state

    @ObservationIgnored private let continuation: AsyncStream<CapturedNotification>.Continuation
    @ObservationIgnored private let resolver: ApplicationResolving
    @ObservationIgnored private let snapshotter: AXSnapshotter
    @ObservationIgnored private let parser: NotificationParser
    @ObservationIgnored private let suppressor: NativeBannerSuppressing
    @ObservationIgnored private var deduplicator = NotificationDeduplicator()

    @ObservationIgnored private var processes: [AXObservedProcess] = []
    @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var trailingScanTask: Task<Void, Never>?
    @ObservationIgnored private var isScanScheduled = false
    @ObservationIgnored private var isScanning = false
    @ObservationIgnored private var rescanRequested = false
    @ObservationIgnored private var needsSeed = true
    @ObservationIgnored private var lastWindowSignature: String?

    init(
        resolver: ApplicationResolving,
        snapshotter: AXSnapshotter = AXSnapshotter(),
        parser: NotificationParser = NotificationParser()
    ) {
        self.resolver = resolver
        self.snapshotter = snapshotter
        self.parser = parser
        self.suppressor = AccessibilityBannerCloser(snapshotter: snapshotter)
        (events, continuation) = AsyncStream.makeStream(of: CapturedNotification.self, bufferingPolicy: .bufferingNewest(32))
    }

    var observedProcessIdentifiers: [pid_t] { processes.map(\.pid) }

    // MARK: - NotificationSource

    func start() async throws {
        guard AXIsProcessTrusted() else {
            state = .waitingForPermission
            throw NotificationSourceError.accessibilityPermissionMissing
        }
        guard state != .running, state != .waitingForNotificationCenter else { return }
        // Shorter global AX timeout (default is 6 s).
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), AXSnapshotter.messagingTimeout)
        logRelatedProcesses()
        observeWorkspace()
        attach()
        startPolling()
        if state == .running { LaunchTimeline.mark(.captureArmed) }
        if state == .waitingForNotificationCenter {
            throw NotificationSourceError.notificationCenterNotRunning
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        trailingScanTask?.cancel()
        trailingScanTask = nil
        detachAll()
        workspaceTokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceTokens.removeAll()
        state = .stopped
        Log.accessibility.info("Accessibility source stopped")
    }

    /// Forces a scan now (diagnostics).
    func scanNow() {
        requestScan(reason: "manual")
    }

    /// Re-reads the candidate list (e.g. after the DEBUG discovery confirmed
    /// a banner owner) and re-attaches.
    func refreshObservedProcesses() {
        guard state == .running || state == .waitingForNotificationCenter else { return }
        attach()
    }

    // MARK: - Attaching

    private func attach() {
        detachAll()
        var attached: [AXObservedProcess] = []
        var summaries: [String] = []
        var registrations: [String] = []

        for bundleIdentifier in candidateBundleIdentifiers() {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
                .first(where: { !$0.isTerminated }) else {
                summaries.append("\(bundleIdentifier) — not running")
                continue
            }
            let pid = app.processIdentifier
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, AXSnapshotter.messagingTimeout)
            let session = AXObserverSession(processIdentifier: pid) { [weak self] name in
                self?.handleObserverEvent(name)
            }
            session?.start()
            let results = session?.registrations ?? [:]
            let succeeded = results.values.filter { $0 == .success }.count
            summaries.append("\(bundleIdentifier) pid \(pid) — observer \(session == nil ? "unavailable (poll only)" : "\(succeeded)/\(results.count)")")
            registrations += results
                .map { "\(bundleIdentifier) \($0.key): \($0.value == .success ? "ok" : "error \($0.value.rawValue)")" }
                .sorted()
            attached.append(AXObservedProcess(pid: pid, bundleIdentifier: bundleIdentifier, applicationElement: element, observerSession: session))
        }

        processes = attached
        observedProcessSummaries = summaries
        observerRegistrations = registrations
        lastWindowSignature = nil
        needsSeed = true

        guard !attached.isEmpty else {
            state = .waitingForNotificationCenter
            Log.accessibility.notice("No candidate notification process running; waiting")
            return
        }
        state = .running
        Log.accessibility.info("Observing: \(summaries.joined(separator: "; "), privacy: .public)")
        requestScan(reason: "attach")
    }

    private func detachAll() {
        processes.forEach { $0.observerSession?.invalidate() }
        processes = []
        observedProcessSummaries = []
        observerRegistrations = []
    }

    private func logRelatedProcesses() {
        let related = NotificationProcesses.relatedRunningProcesses()
        Log.accessibility.info("Notification-related processes: \(related.map(\.label).joined(separator: ", "), privacy: .public)")
    }

    private func observeWorkspace() {
        guard workspaceTokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let bundleIdentifier = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated {
                    guard let self, let bundleIdentifier,
                          self.candidateBundleIdentifiers().contains(bundleIdentifier),
                          self.state == .running || self.state == .waitingForNotificationCenter else { return }
                    Log.accessibility.notice("\(bundleIdentifier, privacy: .public) launched/terminated; re-attaching")
                    self.attach()
                }
            })
        }
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Observers can go stale across sleep; start fresh.
                guard let self, self.state == .running || self.state == .waitingForNotificationCenter else { return }
                Log.accessibility.info("Woke from sleep; re-attaching")
                self.attach()
            }
        })
    }

    // MARK: - Triggers

    private func handleObserverEvent(_ name: String) {
        observerEventCount += 1
        requestScan(reason: name)
    }

    /// Coalesces bursts of triggers into one scan ~60 ms later, plus one
    /// trailing scan after the burst for text that is filled in late.
    private func requestScan(reason: String) {
        guard state == .running else { return }
        if isScanning {
            rescanRequested = true
        } else if !isScanScheduled {
            isScanScheduled = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard let self else { return }
                self.isScanScheduled = false
                await self.performScan()
            }
        }
        trailingScanTask?.cancel()
        trailingScanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await self?.performScan()
        }
    }

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let interval = self?.fallbackPollInterval ?? 2
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.pollTick()
            }
        }
    }

    private func pollTick() async {
        guard state == .running else {
            if state == .waitingForNotificationCenter { attach() }
            return
        }
        var parts: [String] = []
        var hasWindows = false
        for process in processes {
            switch await snapshotter.windowSignature(pid: process.pid) {
            case .success(let signature):
                parts.append("\(process.pid):\(signature)")
                hasWindows = hasWindows || !signature.hasPrefix("n=0")
            case .failure(let error):
                handleCaptureFailure(error, pid: process.pid)
                return
            }
        }
        let signature = parts.joined(separator: " ")
        guard signature != lastWindowSignature else { return }
        lastWindowSignature = signature
        if hasWindows {
            pollTriggeredScanCount += 1
            requestScan(reason: "poll")
        }
    }

    // MARK: - Scanning

    private func performScan() async {
        guard state == .running, !processes.isEmpty else { return }
        guard !isScanning else {
            rescanRequested = true
            return
        }
        isScanning = true
        let started = Date()
        let screens = Self.screenFramesInAXCoordinates()
        var snapshots: [AXApplicationSnapshot] = []
        var failure: (AXCaptureError, pid_t)?
        for process in processes {
            let result = await snapshotter.capture(
                pid: process.pid, bundleIdentifier: process.bundleIdentifier, screens: screens, budget: .scan
            )
            switch result {
            case .success(let snapshot): snapshots.append(snapshot)
            case .failure(let error): failure = (error, process.pid)
            }
        }
        isScanning = false
        scanCount += 1
        lastScanDuration = Date().timeIntervalSince(started)

        handle(snapshots)
        if let failure {
            handleCaptureFailure(failure.0, pid: failure.1)
        }

        if rescanRequested {
            rescanRequested = false
            requestScan(reason: "coalesced")
        }
    }

    private func handle(_ snapshots: [AXApplicationSnapshot]) {
        var parsed = NotificationParseResult()
        for snapshot in snapshots {
            let result = parser.parse(snapshot)
            parsed.banners += result.banners
            parsed.history += result.history
            parsed.windowCount += result.windowCount
            parsed.panelWindowCount += result.panelWindowCount
        }
        let nodeCount = snapshots.reduce(0) { $0 + $1.nodeCount }
        lastScanNodeCount = nodeCount
        let now = Date()

        for notification in parsed.history {
            _ = deduplicator.observe(notification.fingerprint, at: now)
        }
        let fresh = parsed.banners.filter { deduplicator.observe($0.fingerprint, at: now) }
        deduplicator.prune(now: now)

        lastScanSummary = "processes=\(snapshots.count) windows=\(parsed.windowCount) panel=\(parsed.panelWindowCount) "
            + "banners=\(parsed.banners.count) history=\(parsed.history.count) new=\(fresh.count) nodes=\(nodeCount)"
        Log.parsing.debug("Scan: \(self.lastScanSummary, privacy: .public)")

        if needsSeed {
            needsSeed = false
            if !fresh.isEmpty {
                Log.parsing.info("Seeded \(fresh.count) notification(s) already on screen; not presenting them")
            }
            return
        }
        guard fresh.count < bulkRevealThreshold else {
            Log.parsing.notice("\(fresh.count) unseen notifications at once — treating as history, not presenting")
            return
        }
        fresh.forEach(emit)
    }

    private func emit(_ parsed: ParsedNotification) {
        let resolved = resolver.resolve(appName: parsed.appName, bundleIdentifier: nil)
        let origin: NotificationOrigin
        if parsed.hasIPhoneEvidence {
            origin = .iPhoneMirroring
        } else if resolved.bundleIdentifier != nil, resolved.isRunningLocally {
            // Heuristic, documented: the named app is running on this Mac.
            origin = .macApplication
        } else {
            origin = .unknown
        }

        var notification = CapturedNotification(
            appName: parsed.appName ?? resolved.displayName ?? CapturedNotification.unnamedSourceName,
            bundleIdentifier: resolved.bundleIdentifier,
            title: parsed.title,
            subtitle: parsed.subtitle,
            body: parsed.body,
            appIcon: resolved.icon,
            source: origin,
            iconSource: resolved.iconSource,
            remoteBundleIdentifier: resolved.remoteBundleIdentifier,
            identityConfidence: resolved.confidence
        )
        // App actions only while the banner stays on screen (not when we close it).
        if !shouldSuppressNativeBanner(), let handle = parsed.handle {
            notification.actions = NotificationActionCatalog.appActions(from: NotificationActionPerformer.actionNames(of: handle), banner: handle)
        }
        emittedCount += 1
        #if DEBUG
        if let handle = parsed.handle {
            DebugBannerIdentityInspector.inspect(handle, appName: parsed.appName,
                                                 visibleTexts: [parsed.title, parsed.subtitle, parsed.body].compactMap { $0 })
        }
        #endif
        Log.parsing.info("Captured (\(parsed.strategy.rawValue, privacy: .public)): \(notification.redactedDescription, privacy: .public)")
        Log.content(Log.parsing, "Captured content: title=\(parsed.title ?? "-") subtitle=\(parsed.subtitle ?? "-") body=\(parsed.body ?? "-")")
        continuation.yield(notification)

        let suppress = shouldSuppressNativeBanner()
        // Without real artwork yet, the banner on screen shows the app's
        // icon: read it before the banner goes away (it's closed only after).
        var wantsIcon = !notification.iconSource.isOfficialArtwork && notification.iconSource != .bannerCapture
        #if DEBUG
        // Exercises the capture on any banner (e.g. Script Editor's).
        if UserDefaults.standard.bool(forKey: "debugForceBannerIconCapture") { wantsIcon = true }
        #endif
        if wantsIcon, let frame = parsed.frame, let capture = bannerIconCapture, capture.isEnabled(), capture.hasPermission {
            let handle = parsed.handle
            Task { @MainActor [weak self] in
                let icon = await capture.captureIcon(banner: handle, frame: frame)
                guard let self else { return }
                if let icon {
                    Log.parsing.info("Banner icon captured for \(notification.appName, privacy: .public)")
                    self.onBannerIcon?(notification, icon)
                } else {
                    Log.parsing.info("Banner icon not captured for \(notification.appName, privacy: .public)")
                }
                if suppress, let handle { self.suppressor.suppress(handle) }
            }
            return
        }
        if suppress, let handle = parsed.handle {
            suppressor.suppress(handle)
        }
    }

    private func handleCaptureFailure(_ error: AXCaptureError, pid: pid_t) {
        switch error {
        case .apiDisabled:
            Log.accessibility.error("Accessibility access lost; pausing capture")
            detachAll()
            state = .waitingForPermission
        case .unavailable(let code):
            Log.accessibility.notice("Process \(pid) unavailable (AX error \(code))")
            let stillRunning = NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
            if !stillRunning { attach() }
        }
    }

    /// Screen frames converted to AX coordinates (origin top-left of the
    /// primary display).
    static func screenFramesInAXCoordinates() -> [CGRect] {
        let screens = NSScreen.screens
        let primaryMaxY = screens.first?.frame.maxY ?? 0
        return screens.map { screen in
            CGRect(x: screen.frame.minX, y: primaryMaxY - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        }
    }
}
