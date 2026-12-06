import Foundation

/// One file being downloaded or copied, as macOS publishes it
/// (`NSProgress` with a file URL: Safari downloads, Finder copies, AirDrop…).
struct FileTransfer: Equatable, Sendable {
    enum Operation: String, Sendable {
        case downloading, copying, receiving, uploading, other

        init(_ kind: Progress.FileOperationKind?) {
            switch kind {
            case .downloading?: self = .downloading
            case .copying?, .duplicating?: self = .copying
            case .receiving?: self = .receiving
            case .uploading?: self = .uploading
            default: self = .other
            }
        }

        var symbol: String {
            switch self {
            case .downloading, .receiving, .other: "arrow.down.circle.fill"
            case .copying: "doc.on.doc.fill"
            case .uploading: "arrow.up.circle.fill"
            }
        }

        var doneLabel: String {
            switch self {
            case .downloading, .other: "Downloaded"
            case .copying: "Copied"
            case .receiving: "Received"
            case .uploading: "Uploaded"
            }
        }
    }

    let id: UUID
    var name: String
    var url: URL?
    var operation: Operation
    var fraction: Double
    let startedAt: Date
}

/// What the island should show for the transfers in flight. Pure logic,
/// so arbitration of several files, flicker and completion is testable.
struct FileTransferBoard: Equatable {
    /// Transfers that finish faster than this never show (instant copies).
    static let minimumVisibleAge: TimeInterval = 0.8

    private(set) var active: [UUID: FileTransfer] = [:]

    enum Event: Equatable {
        /// Show / update the live indicator.
        case progress(StatusContent)
        /// The last transfer finished: a short "Downloaded · Open" card.
        case finished(StatusContent)
        /// Nothing left to show (cancelled, or finished unseen).
        case clear
        case none
    }

    mutating func began(_ transfer: FileTransfer) { active[transfer.id] = transfer }

    mutating func update(_ id: UUID, fraction: Double) {
        active[id]?.fraction = max(0, min(1, fraction))
    }

    /// The transfer's progress was unpublished (finished or cancelled).
    mutating func ended(_ id: UUID, at now: Date) -> Event {
        guard let transfer = active.removeValue(forKey: id) else { return .none }
        if !active.isEmpty { return snapshot(at: now) }
        let wasVisible = now.timeIntervalSince(transfer.startedAt) >= Self.minimumVisibleAge
        guard transfer.fraction >= 0.999 else { return .clear }
        return wasVisible || transfer.operation == .downloading ? .finished(Self.done(transfer)) : .clear
    }

    /// The live indicator for what's in flight (aggregate fraction).
    func snapshot(at now: Date) -> Event {
        let visible = active.values.filter { now.timeIntervalSince($0.startedAt) >= Self.minimumVisibleAge }
        guard let newest = visible.max(by: { $0.startedAt < $1.startedAt }) else { return .none }
        let fraction = visible.map(\.fraction).reduce(0, +) / Double(visible.count)
        let percent = StatusFormat.percent(fraction)
        let what = visible.count == 1 ? newest.name : "\(visible.count) files"
        return .progress(StatusContent(
            kind: .fileTransfer, symbol: newest.operation.symbol, tint: .indigo, value: percent,
            accessibilityLabel: "\(newest.operation.rawValue.capitalized) \(what), \(percent)",
            progress: fraction))
    }

    static func done(_ transfer: FileTransfer) -> StatusContent {
        StatusContent(
            kind: .fileTransfer, symbol: "checkmark.circle.fill", tint: .green, value: nil,
            title: transfer.name, subtitle: transfer.operation.doneLabel,
            accessibilityLabel: "\(transfer.operation.doneLabel) \(transfer.name)",
            action: transfer.url.map { .init(title: "Open", symbol: "arrow.up.forward.app", url: $0) },
            progress: 1)
    }
}

/// Listens to file progress macOS publishes for files in a few folders
/// (Downloads, Desktop). Reads no file content and needs no permission;
/// `Progress.addSubscriber` only sees transfers into these folders' top level.
@MainActor
final class FileTransferMonitor {
    var onEvent: ((FileTransferBoard.Event) -> Void)?

    private var board = FileTransferBoard()
    private var tokens: [Any] = []
    private var observations: [UUID: NSKeyValueObservation] = [:]
    private var pendingFlush: DispatchWorkItem?
    private let folders: [URL]

    init(folders: [URL] = FileTransferMonitor.defaultFolders) {
        self.folders = folders
    }

    static var defaultFolders: [URL] {
        [.downloadsDirectory, .desktopDirectory]
    }

    var isRunning: Bool { !tokens.isEmpty }

    /// Hands subscriber callbacks (any thread) back to the main actor.
    private final class Relay: @unchecked Sendable {
        weak var monitor: FileTransferMonitor?
    }

    func start() {
        guard tokens.isEmpty else { return }
        let relay = Relay()
        relay.monitor = self
        tokens = folders.map { folder in
            Progress.addSubscriber(forFileURL: folder) { progress in
                Self.subscribe(progress, relay: relay)
            }
        }
    }

    private nonisolated static func subscribe(_ progress: Progress, relay: Relay) -> Progress.UnpublishingHandler? {
        let id = UUID()
        let url = progress.fileURL ?? progress.userInfo[.fileURLKey] as? URL
        let kind = progress.fileOperationKind ?? progress.userInfo[.fileOperationKindKey] as? Progress.FileOperationKind
        let transfer = FileTransfer(id: id, name: url?.lastPathComponent ?? "File", url: url, operation: .init(kind),
                                    fraction: progress.fractionCompleted, startedAt: Date())
        let observation = progress.observe(\.fractionCompleted) { progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor in relay.monitor?.progressed(id, fraction: fraction) }
        }
        nonisolated(unsafe) let unsafeObservation = observation
        Task { @MainActor in relay.monitor?.began(transfer, observation: unsafeObservation) }
        return {
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                relay.monitor?.progressed(id, fraction: fraction)
                relay.monitor?.ended(id)
            }
        }
    }

    func stop() {
        tokens.forEach(Progress.removeSubscriber)
        tokens = []
        observations.values.forEach { $0.invalidate() }
        observations = [:]
        board = FileTransferBoard()
        pendingFlush?.cancel()
        onEvent?(.clear)
    }

    private func began(_ transfer: FileTransfer, observation: NSKeyValueObservation) {
        guard isRunning else { observation.invalidate(); return }
        board.began(transfer)
        observations[transfer.id] = observation
        // Shows once it has lasted long enough not to flicker.
        DispatchQueue.main.asyncAfter(deadline: .now() + FileTransferBoard.minimumVisibleAge + 0.05) { [weak self] in
            self?.flush()
        }
    }

    private func progressed(_ id: UUID, fraction: Double) {
        board.update(id, fraction: fraction)
        scheduleFlush()
    }

    private func ended(_ id: UUID) {
        observations.removeValue(forKey: id)?.invalidate()
        let event = board.ended(id, at: Date())
        if event != .none { onEvent?(event) }
    }

    /// At most a few updates a second, however fast the bytes arrive.
    private func scheduleFlush() {
        guard pendingFlush == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingFlush = nil
            self?.flush()
        }
        pendingFlush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func flush() {
        let event = board.snapshot(at: Date())
        if event != .none { onEvent?(event) }
    }
}
