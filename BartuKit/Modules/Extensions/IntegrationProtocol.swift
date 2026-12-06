import Foundation

/// Wire protocol of the local activity socket (newline-delimited JSON).
/// See `docs/INTEGRATION_SECURITY.md`.
enum IntegrationProtocol {
    /// Major.minor; a different major is rejected.
    static let version = "2.0"
    static let supportedMajor = 2
    /// Schema of the activity fields (additive changes bump it).
    static let schemaVersion = 1

    enum ErrorCode: String, Error, Equatable, Sendable {
        case malformed, invalidUTF8 = "invalid_utf8", frameTooLarge = "frame_too_large"
        case unsupportedProtocol = "unsupported_protocol"
        case unauthenticated, unknownIntegration = "unknown_integration", revoked
        case identityMismatch = "identity_mismatch", replayed
        case tooManyPending = "too_many_pending", rateLimited = "rate_limited"
        case denied, missingID = "missing_id", missingTitle = "missing_title"
    }

    /// The fields every frame may carry besides the activity itself.
    struct Envelope: Decodable, Equatable, Sendable {
        enum Kind: String, Decodable, Sendable { case register, activity, rotate }

        var protocolVersion: String?
        var schemaVersion: Int?
        var type: Kind?
        /// Integration id (from registration).
        var integration: String?
        var token: String?
        /// Optional strictly increasing number per connection (replay guard).
        var seq: Int?
        /// Registration: the name shown in the approval prompt.
        var name: String?
        /// Close the connection after the reply (fire-and-forget clients).
        var close: Bool?
    }

    /// Protocol-level checks of one frame (before trust).
    static func envelope(from line: Data) -> Result<Envelope, ErrorCode> {
        guard String(data: line, encoding: .utf8) != nil else { return .failure(.invalidUTF8) }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: line) else { return .failure(.malformed) }
        guard let version = envelope.protocolVersion,
              let major = version.split(separator: ".").first.flatMap({ Int($0) }),
              major == supportedMajor else { return .failure(.unsupportedProtocol) }
        return .success(envelope)
    }

    /// An error reply.
    static func error(_ code: ErrorCode, _ extra: [String: Any] = [:]) -> [String: Any] {
        var object: [String: Any] = ["ok": false, "error": code.rawValue, "protocolVersion": version]
        if code == .unsupportedProtocol { object["supported"] = "\(supportedMajor).x" }
        extra.forEach { object[$0] = $1 }
        return object
    }
}

/// Splits a byte stream into newline-terminated frames, with a hard size
/// limit. Pure (tested with arbitrary chunking).
struct LineFramer: Sendable {
    enum Output: Equatable, Sendable {
        case frame(Data)
        /// A frame grew past the limit without a newline: the connection
        /// must be closed (its remaining bytes can't be trusted to resync).
        case oversized
    }

    let maxFrameBytes: Int
    private var buffer = Data()

    init(maxFrameBytes: Int) {
        self.maxFrameBytes = maxFrameBytes
    }

    mutating func append(_ bytes: Data) -> [Output] {
        buffer.append(bytes)
        var outputs: [Output] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let frame = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if frame.count > maxFrameBytes { return outputs + [.oversized] }
            if !frame.isEmpty { outputs.append(.frame(Data(frame))) }
        }
        if buffer.count > maxFrameBytes { outputs.append(.oversized) }
        return outputs
    }

    /// Bytes of an unfinished frame (a truncated frame at disconnect is dropped).
    var pendingBytes: Int { buffer.count }
}

/// Outgoing bytes for one connection. `write` may accept only part of the
/// data or none at all (EAGAIN); the rest waits for the socket to become
/// writable again. Bounded: a peer that never reads is disconnected.
struct OutgoingBuffer: Sendable {
    enum WriteResult: Equatable, Sendable {
        /// Bytes accepted (0 = would block).
        case wrote(Int)
        /// The peer is gone or the socket failed.
        case failed
    }

    enum State: Equatable, Sendable { case idle, waitingForWritable, overflow, closed }

    let maxBytes: Int
    private(set) var pending = Data()

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    /// Queues `data` and writes as much as possible.
    mutating func enqueue(_ data: Data, write: (Data) -> WriteResult) -> State {
        guard pending.count + data.count <= maxBytes else { return .overflow }
        pending.append(data)
        return flush(write: write)
    }

    /// Writes queued bytes until done, blocked or failed.
    mutating func flush(write: (Data) -> WriteResult) -> State {
        while !pending.isEmpty {
            switch write(pending) {
            case .failed:
                pending.removeAll()
                return .closed
            case .wrote(0):
                return .waitingForWritable
            case .wrote(let count):
                pending.removeFirst(min(count, pending.count))
            }
        }
        return .idle
    }
}

/// Token bucket per key (integration / sender): `capacity` requests, refilled
/// at `perSecond`. Pure; the clock is passed in.
struct RateLimiter: Sendable {
    let capacity: Double
    let perSecond: Double
    private var buckets: [String: (tokens: Double, at: Date)] = [:]

    init(capacity: Double, perSecond: Double) {
        self.capacity = capacity
        self.perSecond = perSecond
    }

    mutating func allow(_ key: String, now: Date) -> Bool {
        var bucket = buckets[key] ?? (capacity, now)
        bucket.tokens = min(capacity, bucket.tokens + now.timeIntervalSince(bucket.at) * perSecond)
        bucket.at = now
        guard bucket.tokens >= 1 else {
            buckets[key] = bucket
            return false
        }
        bucket.tokens -= 1
        buckets[key] = bucket
        return true
    }
}
