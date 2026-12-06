import Foundation
import Testing
@testable import BartuKit

/// The media adapter must never outlive Bartu. The guard script exits when
/// its stdin (the "lifeline" only Bartu writes to) reaches EOF — which the
/// kernel causes however Bartu ends. These run the real guard with a fake
/// adapter that would otherwise sleep for 1000 s.
@Suite("Media helper lifecycle")
struct MediaHelperLifecycleTests {
    private static let guardScript = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Helpers/media-stream-guard.pl")

    /// A temp folder with the guard and a fake adapter beside it.
    private func sandbox() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.guardScript, to: folder.appendingPathComponent("media-stream-guard.pl"))
        try #"$| = 1; print join(" ", @ARGV), "\n"; sleep 1000;"#
            .write(to: folder.appendingPathComponent("mediaremote-adapter.pl"), atomically: true, encoding: .utf8)
        return folder
    }

    private func launch(in folder: URL, stdin: Pipe, stdout: Pipe) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = MediaRemoteAdapterSource.streamArguments(
            script: folder.appendingPathComponent("mediaremote-adapter.pl"), framework: URL(fileURLWithPath: "/X.framework"),
            guardScript: folder.appendingPathComponent("media-stream-guard.pl"))
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        return !process.isRunning
    }

    @Test func streamRunsThroughTheGuardWhenBundled() {
        let script = URL(fileURLWithPath: "/A/mediaremote-adapter.pl"), framework = URL(fileURLWithPath: "/A/F.framework")
        let guarded = MediaRemoteAdapterSource.streamArguments(script: script, framework: framework,
                                                               guardScript: URL(fileURLWithPath: "/A/media-stream-guard.pl"))
        #expect(guarded == ["/A/media-stream-guard.pl", "/A/F.framework", "stream", "--micros", "--debounce=60"])
        #expect(MediaRemoteAdapterSource.streamArguments(script: script, framework: framework, guardScript: nil).first == script.path)
    }

    @Test func guardPassesArgumentsAndStaysWhileTheLifelineIsOpen() async throws {
        let folder = try sandbox()
        defer { try? FileManager.default.removeItem(at: folder) }
        let lifeline = Pipe(), output = Pipe()
        let process = try launch(in: folder, stdin: lifeline, stdout: output)
        defer { if process.isRunning { process.terminate() } }
        let firstLine = output.fileHandleForReading.availableData
        #expect(String(decoding: firstLine, as: UTF8.self) == "/X.framework stream --micros --debounce=60\n")
        #expect(await waitForExit(process, timeout: 0.5) == false)
        try lifeline.fileHandleForWriting.close()
        #expect(await waitForExit(process, timeout: 3))
    }

    @Test func guardExitsWhenTheOwnerDiesAbruptly() async throws {
        // The lifeline's writer is a separate process killed with SIGKILL,
        // like Bartu crashing or being stopped from Xcode.
        let folder = try sandbox()
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/bin/sleep")
        owner.arguments = ["1000"]
        let lifeline = Pipe()
        owner.standardOutput = lifeline
        try owner.run()
        try lifeline.fileHandleForWriting.close() // only the owner holds the write end now
        let process = try launch(in: folder, stdin: lifeline, stdout: Pipe())
        defer { if process.isRunning { process.terminate() } }
        #expect(await waitForExit(process, timeout: 0.5) == false)
        kill(owner.processIdentifier, SIGKILL)
        #expect(await waitForExit(process, timeout: 3))
    }
}
