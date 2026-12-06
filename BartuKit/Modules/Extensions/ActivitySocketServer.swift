import Darwin
import Foundation

/// Who is talking to us: the peer process and the app it runs inside
/// (Terminal, iTerm, VS Code, Claude …), found by walking parent processes.
/// Used as the trust identity (the declared `source` is display-only).
struct ActivitySender: Equatable, Hashable, Sendable {
    let pid: pid_t
    /// Executable of the peer (e.g. /usr/bin/nc).
    let executable: String
    /// The enclosing .app bundle path, if any (e.g. /System/Applications/Utilities/Terminal.app).
    let appPath: String?

    /// Trust key: the app, else the executable.
    var trustKey: String { appPath ?? executable }

    var displayName: String {
        let path = appPath ?? executable
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    static func identify(pid: pid_t) -> ActivitySender {
        let executable = path(of: pid) ?? "pid \(pid)"
        var current = pid
        var appPath: String?
        for _ in 0..<16 {
            if let path = path(of: current), let range = path.range(of: ".app/Contents/MacOS/") {
                appPath = String(path[..<range.lowerBound]) + ".app"
                break
            }
            guard let parent = parentPID(of: current), parent > 1, parent != current else { break }
            current = parent
        }
        return ActivitySender(pid: pid, executable: executable, appPath: appPath)
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}

/// Local Unix-domain socket (owner-only, 0600) accepting newline-delimited
/// JSON. Data only — no code from clients is ever executed. Each frame is
/// handed to `onLine` on the main actor with the sender's identity; replies
/// go back on the same connection. Authentication happens above this layer
/// (`ExtensionHub` / `IntegrationRegistry`); this layer enforces transport
/// limits:
///
/// - frames are at most `maxFrameBytes`; a longer one gets an error reply
///   and the connection is closed (a stream can't resync safely);
/// - invalid UTF-8 and malformed JSON are rejected per frame;
/// - reads that would block (EAGAIN) are not disconnects;
/// - writes are buffered: partial writes and EAGAIN resume when the socket
///   is writable; a peer that never reads is disconnected at `maxOutgoingBytes`;
/// - at most `maxConnections` connections and `maxLinesPerSecond` frames
///   per second per connection.
final class ActivitySocketServer: @unchecked Sendable {
    let path: String
    /// (connection, sender, line) on the main actor.
    var onLine: (@MainActor (Int32, ActivitySender, Data) -> Void)?
    var onDisconnect: (@MainActor (Int32) -> Void)?

    private struct Connection {
        let readSource: DispatchSourceRead
        var writeSource: DispatchSourceWrite?
        var framer = LineFramer(maxFrameBytes: ActivitySocketServer.maxFrameBytes)
        var outgoing = OutgoingBuffer(maxBytes: ActivitySocketServer.maxOutgoingBytes)
        let sender: ActivitySender
        var recent: [Date] = []
        var closeWhenDrained = false
    }

    private let queue = DispatchQueue(label: ProductIdentity.reverseDNSPrefix + ".activity-socket")
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var connections: [Int32: Connection] = [:]
    static let maxConnections = 16
    static let maxLinesPerSecond = 20
    static let maxFrameBytes = ExternalActivityRequest.maxLineBytes
    static let maxOutgoingBytes = 64 * 1024
    /// Reply key (stripped before sending): close once the reply is written.
    static let closeKey = "_close"
    /// After the peer half-closes, how long replies may still be written.
    static let replyGrace: TimeInterval = 1

    /// Earlier identities' socket paths, answered by this same server via a
    /// symlink during the migration period (hooks installed for the old
    /// name keep working). One server, one state; the target stays 0600.
    let legacyAliases: [String]

    init(path: String, legacyAliases: [String] = []) {
        self.path = path
        self.legacyAliases = legacyAliases
    }

    static var defaultPath: String {
        ProductPaths.standard.activitySocket.path
    }

    static var legacyAliasPaths: [String] {
        ProductIdentity.legacyStorageNamespaces.map {
            ProductPaths.standard.applicationSupport(namespace: $0).appendingPathComponent(ProductIdentity.socketName).path
        }
    }

    /// Points each legacy path at our socket, unless the old app is still
    /// running there (its live socket is left alone) or its folder is gone.
    private func installAliases() {
        for alias in legacyAliases {
            let folder = (alias as NSString).deletingLastPathComponent
            guard FileManager.default.fileExists(atPath: folder) else { continue }
            var info = stat()
            if lstat(alias, &info) == 0 {
                if (info.st_mode & S_IFMT) == S_IFLNK {
                    unlink(alias)
                } else if (info.st_mode & S_IFMT) == S_IFSOCK {
                    guard !Self.isLive(alias) else { continue } // the old app answers there
                    unlink(alias)
                } else {
                    continue // not ours to replace
                }
            }
            _ = symlink(path, alias)
        }
    }

    private func removeAliases() {
        for alias in legacyAliases {
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: alias), target == path else { continue }
            unlink(alias)
        }
    }

    /// A process accepts connections on this socket.
    static func isLive(_ socketPath: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0
    }

    func start() throws {
        try queue.sync {
            guard listenFD < 0 else { return }
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            unlink(path)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EIO) }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); throw POSIXError(.ENAMETOOLONG) }
            withUnsafeMutableBytes(of: &address.sun_path) { raw in
                raw.copyBytes(from: bytes)
                raw[bytes.count] = 0
            }
            let size = socklen_t(MemoryLayout<sockaddr_un>.size)
            // The socket file is created with the process umask; tighten
            // it before anyone can connect.
            let previousMask = umask(0o077)
            let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
            umask(previousMask)
            guard bound == 0 else { close(fd); throw POSIXError(.EADDRINUSE) }
            chmod(path, 0o600) // only this user
            guard listen(fd, 8) == 0 else { close(fd); throw POSIXError(.EIO) }
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            listenFD = fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptConnections() }
            source.resume()
            acceptSource = source
            installAliases()
        }
    }

    func stop() {
        queue.sync {
            acceptSource?.cancel()
            acceptSource = nil
            for fd in Array(connections.keys) { teardown(fd, notify: false) }
            if listenFD >= 0 { close(listenFD) }
            listenFD = -1
            removeAliases()
            unlink(path)
        }
    }

    /// Writes one JSON line back to a connection (if still open).
    func send(_ object: [String: Any], to connection: Int32) {
        var object = object
        let closeAfter = object.removeValue(forKey: Self.closeKey) as? Bool == true
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        queue.async { [weak self] in
            var line = data
            line.append(0x0A)
            self?.enqueue(line, on: connection)
            if closeAfter { self?.closeWhenDrained(connection) }
        }
    }

    /// Closes now if everything was written, else after the last flush.
    private func closeWhenDrained(_ fd: Int32) {
        guard var connection = connections[fd] else { return }
        if connection.outgoing.pending.isEmpty {
            teardown(fd, notify: true)
        } else {
            connection.closeWhenDrained = true
            connections[fd] = connection
        }
    }

    // MARK: - Connections

    private func acceptConnections() {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            guard connections.count < Self.maxConnections else { close(fd); continue }
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var pid: pid_t = 0
            var length = socklen_t(MemoryLayout<pid_t>.size)
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length)
            let sender = ActivitySender.identify(pid: pid)
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.read(fd) }
            connections[fd] = Connection(readSource: source, sender: sender)
            source.resume()
        }
    }

    private func read(_ fd: Int32) {
        guard var connection = connections[fd] else { return }
        var chunk = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(fd, &chunk, chunk.count)
        if count < 0, errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return } // not a disconnect
        if count == 0 {
            // Half-close: the peer finished sending (e.g. `nc` after stdin
            // EOF) but may still read. Stop reading; replies to what it
            // sent get `replyGrace` to go out before the connection closes.
            connection.readSource.cancel()
            queue.asyncAfter(deadline: .now() + Self.replyGrace) { [weak self] in self?.teardown(fd, notify: true) }
            return
        }
        guard count > 0 else {
            teardown(fd, notify: true)
            return
        }
        let outputs = connection.framer.append(Data(chunk[0..<count]))
        connections[fd] = connection
        for output in outputs {
            switch output {
            case .oversized:
                // Reply, then close once the reply is out (or immediately).
                closeAfterReply(fd, IntegrationProtocol.error(.frameTooLarge))
                return
            case .frame(let data):
                guard var current = connections[fd] else { return }
                let now = Date()
                current.recent = current.recent.filter { now.timeIntervalSince($0) < 1 } + [now]
                connections[fd] = current
                guard current.recent.count <= Self.maxLinesPerSecond else {
                    if current.recent.count == Self.maxLinesPerSecond + 1, let reply = Self.encode(IntegrationProtocol.error(.rateLimited)) {
                        enqueue(reply, on: fd)
                    }
                    continue
                }
                let sender = current.sender
                let onLine = onLine
                Task { @MainActor in onLine?(fd, sender, data) }
            }
        }
    }

    private static func encode(_ object: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        data.append(0x0A)
        return data
    }

    private func closeAfterReply(_ fd: Int32, _ object: [String: Any]) {
        if let reply = Self.encode(object) { enqueue(reply, on: fd) }
        teardown(fd, notify: true)
    }

    // MARK: - Writing

    private func enqueue(_ data: Data, on fd: Int32) {
        guard var connection = connections[fd] else { return }
        let state = connection.outgoing.enqueue(data) { Self.write($0, to: fd) }
        connections[fd] = connection
        handle(state, fd: fd)
    }

    private func flush(_ fd: Int32) {
        guard var connection = connections[fd] else { return }
        let state = connection.outgoing.flush { Self.write($0, to: fd) }
        connections[fd] = connection
        handle(state, fd: fd)
    }

    private func handle(_ state: OutgoingBuffer.State, fd: Int32) {
        guard var connection = connections[fd] else { return }
        switch state {
        case .idle:
            connection.writeSource?.cancel()
            connection.writeSource = nil
            connections[fd] = connection
            if connection.closeWhenDrained { teardown(fd, notify: true) }
        case .waitingForWritable:
            guard connection.writeSource == nil else { return }
            let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.flush(fd) }
            source.resume()
            connection.writeSource = source
            connections[fd] = connection
        case .overflow, .closed:
            teardown(fd, notify: true)
        }
    }

    /// One `write`, mapped for `OutgoingBuffer` (partial writes and EAGAIN
    /// are normal on a non-blocking socket).
    private static func write(_ data: Data, to fd: Int32) -> OutgoingBuffer.WriteResult {
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, data.count) }
        if written >= 0 { return .wrote(written) }
        return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ? .wrote(0) : .failed
    }

    private func teardown(_ fd: Int32, notify: Bool) {
        guard let connection = connections.removeValue(forKey: fd) else { return }
        connection.writeSource?.cancel()
        connection.readSource.cancel()
        close(fd)
        guard notify else { return }
        let onDisconnect = onDisconnect
        Task { @MainActor in onDisconnect?(fd) }
    }
}
