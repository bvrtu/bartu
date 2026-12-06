import Foundation

/// The active Focus, if any.
struct FocusState: Equatable, Sendable {
    let modeIdentifier: String
    let name: String
    let symbol: String
}

/// EXPERIMENTAL: macOS has no public API for the current Focus. The
/// Do Not Disturb daemon keeps its state in
/// `~/Library/DoNotDisturb/DB/Assertions.json` (active assertions) and
/// `ModeConfigurations.json` (mode names / symbols). Both are undocumented;
/// the parser is defensive and any format change simply yields "unknown"
/// (no activity) rather than wrong information. Read-only, never written.
enum FocusParser {
    enum Result: Equatable {
        case active(FocusState)
        case inactive
        /// File missing / unreadable / unknown format.
        case unknown
    }

    static func parse(assertions: Data, modes: Data?) -> Result {
        guard let root = try? JSONSerialization.jsonObject(with: assertions) as? [String: Any],
              let data = root["data"] as? [[String: Any]] else { return .unknown }
        let records = data.flatMap { $0["storeAssertionRecords"] as? [[String: Any]] ?? [] }
        guard let record = records.last else { return .inactive }
        guard let details = (record["assertionDetails"] as? [String: Any]),
              let modeID = details["assertionDetailsModeIdentifier"] as? String else { return .unknown }
        let mode = modes.flatMap { modeInfo(modeID, in: $0) }
        return .active(FocusState(
            modeIdentifier: modeID,
            name: mode?.name ?? fallbackName(modeID),
            symbol: mode?.symbol ?? "moon.fill"
        ))
    }

    private static func modeInfo(_ id: String, in data: Data) -> (name: String, symbol: String?)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else { return nil }
        for entry in list {
            guard let configurations = entry["modeConfigurations"] as? [String: Any],
                  let configuration = configurations[id] as? [String: Any],
                  let mode = configuration["mode"] as? [String: Any],
                  let name = mode["name"] as? String else { continue }
            return (name, mode["symbolImageName"] as? String)
        }
        return nil
    }

    private static func fallbackName(_ id: String) -> String {
        id.contains("donotdisturb") ? "Do Not Disturb" : "Focus"
    }

    static func activity(for old: FocusState?, new: FocusState?) -> (id: String, priority: ActivityPriority, duration: TimeInterval, content: StatusContent)? {
        if let new {
            return ("focus", .deviceConnection, 2.5, StatusContent(
                kind: .focusOn, symbol: new.symbol, tint: .indigo, title: new.name, subtitle: "On",
                accessibilityLabel: "\(new.name) on"))
        }
        guard let old else { return nil }
        return ("focus", .deviceConnection, 2, StatusContent(
            kind: .focusOff, symbol: old.symbol, title: old.name, subtitle: "Off",
            accessibilityLabel: "\(old.name) off"))
    }
}

/// Watches the Do Not Disturb database folder with a kqueue source
/// (event-driven, no polling) and reports Focus on / off transitions.
@MainActor
final class FocusMonitor {
    var onChange: ((_ old: FocusState?, _ new: FocusState?) -> Void)?
    private(set) var state: FocusState?
    /// Last read succeeded (DEBUG / Settings diagnostics).
    private(set) var isReadable = false

    private let directory: URL
    private let scheduler: PresentationScheduling
    private var source: DispatchSourceFileSystemObject?
    private var pending: ScheduledWork?

    init(scheduler: PresentationScheduling,
         directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/DoNotDisturb/DB")) {
        self.scheduler = scheduler
        self.directory = directory
    }

    func start() {
        guard source == nil else { return }
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else {
            isReadable = false
            Log.app.notice("[Focus] database folder not readable; Focus activities unavailable")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRead() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        state = read(baseline: true)
    }

    func stop() {
        source?.cancel()
        source = nil
        pending?.cancel()
        pending = nil
    }

    /// The daemon rewrites several files per change: settle first.
    private func scheduleRead() {
        pending?.cancel()
        pending = scheduler.schedule(after: 0.3) { [weak self] in
            guard let self else { return }
            self.pending = nil
            let old = self.state
            let new = self.read(baseline: false)
            guard new != old else { return }
            self.state = new
            self.onChange?(old, new)
        }
    }

    private func read(baseline: Bool) -> FocusState? {
        guard let assertions = try? Data(contentsOf: directory.appendingPathComponent("Assertions.json")) else {
            isReadable = false
            return state
        }
        isReadable = true
        let modes = try? Data(contentsOf: directory.appendingPathComponent("ModeConfigurations.json"))
        switch FocusParser.parse(assertions: assertions, modes: modes) {
        case .active(let focus): return focus
        case .inactive: return nil
        case .unknown:
            if baseline { Log.app.notice("[Focus] unrecognized database format; Focus activities unavailable") }
            return state
        }
    }
}
