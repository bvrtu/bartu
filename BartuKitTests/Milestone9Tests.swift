import Darwin
import Foundation
import Testing
@testable import BartuKit

@Suite("Activity requests")
struct ActivityRequestTests {
    private func parse(_ json: String) -> Result<ExternalActivityRequest, ExternalActivityRequest.ValidationError> {
        ExternalActivityRequest.parse(Data(json.utf8))
    }

    @Test func validAgentRequest() throws {
        let request = try parse(#"{"id":"s1","source":"Claude Code","title":"Refactor","state":"working","progress":1.7,"actions":[{"id":"a","title":"A"},{"id":"b","title":"B"},{"id":"c","title":"C"},{"id":"d","title":"D"}]}"#).get()
        #expect(request.state == .working)
        #expect(request.progress == 1) // clamped
        #expect(request.actions?.count == 3) // capped
    }

    @Test func rejectsBadInput() {
        #expect(parse("not json") == .failure(.malformed))
        #expect(parse(#"{"id":"  ","title":"x"}"#) == .failure(.missingID))
        #expect(parse(#"{"id":"x"}"#) == .failure(.missingTitle))
        #expect(ExternalActivityRequest.parse(Data(repeating: 0x20, count: 20_000)) == .failure(.tooLarge))
        #expect(parse(#"{"id":"x","end":true}"#).map(\.end) == .success(true))
    }

    @Test func sanitizesTextIconAndApp() throws {
        let long = String(repeating: "x", count: 500)
        let request = try parse(#"{"id":"x","title":"\#(long)","icon":"../../etc/passwd","app":"com.apple.Terminal; rm -rf","subtitle":"line1\nline2"}"#).get()
        #expect(request.title?.count == 80)
        #expect(request.icon == nil) // only SF Symbol-like names
        #expect(request.app == nil)
        #expect(request.subtitle == "line1 line2")
    }

    @Test func prioritiesNeverAboveNotifications() {
        for state in AgentState.allCases {
            #expect(ExternalActivity.priority(for: .high, state: state) < .notification)
        }
        #expect(ExternalActivity.priority(for: .high, state: nil) < .notification)
        #expect(ExternalActivity.priority(for: nil, state: .needsAction) == .deviceConnection)
        #expect(ExternalActivity.priority(for: nil, state: .working) == .ambient)
        #expect(ExternalActivity.duration(for: try! parse(#"{"id":"x","title":"t","state":"completed"}"#).get()) == 8)
    }
}

@Suite("Activity socket")
struct ActivitySocketTests {
    @Test func identifiesOwnProcess() {
        let sender = ActivitySender.identify(pid: getpid())
        #expect(sender.executable.hasPrefix("/"))
        #expect(!sender.trustKey.isEmpty)
    }

    @MainActor
    @Test func roundTripOverARealSocket() async throws {
        let path = "/tmp/nn-test-\(getpid()).sock"
        let server = ActivitySocketServer(path: path)
        final class Box: @unchecked Sendable { var lines: [String] = [] }
        let box = Box()
        server.onLine = { connection, sender, data in
            box.lines.append(String(decoding: data, as: UTF8.self))
            server.send(["ok": true, "sender": sender.trustKey.isEmpty ? "?" : "known"], to: connection)
        }
        try server.start()
        defer { server.stop() }
        var attributes = stat()
        #expect(stat(path, &attributes) == 0)
        #expect(attributes.st_mode & 0o777 == 0o600) // owner only

        let reply: String = try await Task.detached {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            defer { close(fd) }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { raw in
                let bytes = Array(path.utf8)
                raw.copyBytes(from: bytes)
                raw[bytes.count] = 0
            }
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
            let message = Array(#"{"id":"t","title":"Hello"}"#.utf8) + [0x0A]
            _ = message.withUnsafeBytes { write(fd, $0.baseAddress, message.count) }
            var buffer = [UInt8](repeating: 0, count: 256)
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let count = read(fd, &buffer, buffer.count)
            return count > 0 ? String(decoding: buffer[0..<count], as: UTF8.self) : ""
        }.value
        #expect(box.lines == [#"{"id":"t","title":"Hello"}"#])
        #expect(reply.contains(#""ok":true"#))
        #expect(reply.contains(#""sender":"known""#))
    }
}
