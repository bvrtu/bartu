import Foundation

/// Vendor-neutral status of a developer agent (Claude Code, Codex, …) or
/// any long-running task.
enum AgentState: String, Codable, Sendable, CaseIterable {
    case working, waiting, completed, failed, needsAction

    var symbol: String {
        switch self {
        case .working: "ellipsis"
        case .waiting: "questionmark.bubble.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .needsAction: "hand.raised.fill"
        }
    }

    var label: String {
        switch self {
        case .working: "Working"
        case .waiting: "Waiting for input"
        case .completed: "Done"
        case .failed: "Failed"
        case .needsAction: "Needs your approval"
        }
    }

    /// States that want the user's attention.
    var needsAttention: Bool { self == .waiting || self == .needsAction }
    var isFinished: Bool { self == .completed || self == .failed }
}

/// Wire format (one JSON object per line on the activity socket).
///
///     {"id":"session-1","source":"Claude Code","title":"Refactor parser",
///      "subtitle":"notch-app","state":"working","progress":0.4,
///      "priority":"normal","duration":30,"icon":"sparkles",
///      "app":"com.apple.Terminal","actions":[{"id":"approve","title":"Approve"}]}
///     {"id":"session-1","end":true}
struct ExternalActivityRequest: Codable, Equatable, Sendable {
    struct Action: Codable, Equatable, Sendable {
        let id: String
        let title: String
    }

    enum Priority: String, Codable, Sendable { case low, normal, high }

    var id: String
    var source: String?
    var title: String?
    var subtitle: String?
    var icon: String?
    var state: AgentState?
    var progress: Double?
    var priority: Priority?
    var duration: TimeInterval?
    var app: String?
    var actions: [Action]?
    var end: Bool?

    enum ValidationError: Error, Equatable {
        case malformed, missingID, missingTitle, tooLarge
    }

    static let maxLineBytes = 16 * 1024

    /// Parses and sanitizes one line: lengths clipped, progress clamped,
    /// at most 3 actions, SF Symbol names only (no paths / URLs).
    static func parse(_ data: Data) -> Result<ExternalActivityRequest, ValidationError> {
        guard data.count <= maxLineBytes else { return .failure(.tooLarge) }
        guard var request = try? JSONDecoder().decode(ExternalActivityRequest.self, from: data) else { return .failure(.malformed) }
        request.id = String(request.id.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !request.id.isEmpty else { return .failure(.missingID) }
        if request.end == true { return .success(request) }
        request.title = request.title.map { clip($0, 80) }
        guard let title = request.title, !title.isEmpty else { return .failure(.missingTitle) }
        request.source = request.source.map { clip($0, 40) }
        request.subtitle = request.subtitle.map { clip($0, 140) }
        request.progress = request.progress.map { max(0, min(1, $0)) }
        request.duration = request.duration.map { max(1, min(3600, $0)) }
        request.actions = request.actions.map { Array($0.prefix(3)).map { Action(id: clip($0.id, 40), title: clip($0.title, 24)) } }
        if let icon = request.icon, !icon.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." }) { request.icon = nil }
        if let app = request.app, !app.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) { request.app = nil }
        return .success(request)
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        String(text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces).prefix(limit))
    }
}

/// An external activity as shown on the island.
struct ExternalActivity: Equatable, Sendable {
    /// Unique across senders: trust key + client id.
    let key: String
    let clientID: String
    let senderName: String
    var source: String
    var title: String
    var subtitle: String?
    var icon: String
    var state: AgentState?
    var progress: Double?
    var app: String?
    var actions: [ExternalActivityRequest.Action]
    var startedAt: Date
    var updatedAt: Date

    var displaySymbol: String { state?.symbol ?? icon }

    /// External activities never outrank notifications (trust model).
    static func priority(for request: ExternalActivityRequest.Priority?, state: AgentState?) -> ActivityPriority {
        if let state {
            if state.needsAttention { return .deviceConnection }
            if state.isFinished { return .trackChange }
            return .ambient
        }
        switch request ?? .normal {
        case .low: return .ambient
        case .normal: return .trackChange
        case .high: return .deviceConnection
        }
    }

    /// How long it stays: explicit duration; finished agents 8 s; others
    /// until ended (refreshed by the sender).
    static func duration(for request: ExternalActivityRequest) -> TimeInterval? {
        if let duration = request.duration { return duration }
        if request.state?.isFinished == true { return 8 }
        return nil
    }
}
