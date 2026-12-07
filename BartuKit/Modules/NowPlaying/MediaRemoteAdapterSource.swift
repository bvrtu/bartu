import Foundation
import os

/// Parses the MediaRemote adapter's JSON. Pure, so it is unit-tested.
///
/// `stream --micros` prints one object per line:
/// `{"type":"data","diff":Bool,"payload":{…}}`. A non-diff payload is the
/// whole state (empty = nothing playing); a diff payload updates keys, and
/// a `null` value removes one.
enum MediaRemotePayload {
    /// Applies one stream line to `state`. Returns nil for a malformed line.
    static func merge(_ state: [String: Any], line: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "data",
              let payload = object["payload"] as? [String: Any] else { return nil }
        guard object["diff"] as? Bool == true else { return payload.filter { !($0.value is NSNull) } }
        var merged = state
        for (key, value) in payload {
            merged[key] = value is NSNull ? nil : value
        }
        return merged
    }

    /// The event the state describes (`stopped` when nothing is playing).
    static func event(from state: [String: Any], previous: NowPlayingContent.Player?) -> NowPlayingPayload.Event? {
        guard let content = content(from: state) else {
            return previous.map { .stopped($0) }
        }
        return content.isPlaying ? .playing(content) : .paused(content)
    }

    static func content(from state: [String: Any]) -> NowPlayingContent? {
        // Web media reports the browser's helper; name the browser instead.
        guard let bundle = (state["parentApplicationBundleIdentifier"] as? String) ?? (state["bundleIdentifier"] as? String),
              let rawTitle = state["title"] as? String else { return nil }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let micros = { (key: String) in (state[key] as? NSNumber)?.doubleValue }
        let duration = micros("durationMicros").map { $0 / 1_000_000 }
        let elapsed = micros("elapsedTimeMicros").map { $0 / 1_000_000 }
        let timestamp = micros("timestampEpochMicros").map { Date(timeIntervalSince1970: $0 / 1_000_000) } ?? Date()
        let playing = (state["playing"] as? Bool) ?? false
        let artist = (state["artist"] as? String).flatMap(nonEmpty)
        let identifier = (state["contentItemIdentifier"] as? String)
            ?? (state["uniqueIdentifier"] as? NSNumber)?.stringValue
            ?? "\(title)|\(artist ?? "")"
        let queueIndex = (state["queueIndex"] as? NSNumber)?.intValue
        return NowPlayingContent(
            player: NowPlayingContent.Player(bundleIdentifier: bundle),
            title: title,
            artist: artist,
            album: (state["album"] as? String).flatMap(nonEmpty),
            isPlaying: playing,
            duration: duration.flatMap { $0 > 0 ? $0 : nil },
            position: elapsed,
            positionUpdatedAt: timestamp,
            trackIdentifier: identifier,
            source: .systemNowPlaying,
            shuffle: (state["shuffleMode"] as? NSNumber).flatMap { NowPlayingContent.ShuffleMode(rawValue: $0.intValue) },
            repeatMode: (state["repeatMode"] as? NSNumber).flatMap { NowPlayingContent.RepeatMode(rawValue: $0.intValue) },
            // MediaRemote's queue index is 0-based.
            queueIndex: queueIndex.map { $0 + 1 },
            queueCount: (state["totalQueueCount"] as? NSNumber)?.intValue,
            prohibitsSkip: (state["prohibitsSkip"] as? Bool) ?? false
        )
    }

    static func artwork(from state: [String: Any]) -> Data? {
        (state["artworkData"] as? String).flatMap { Data(base64Encoded: $0) }
    }

    /// Adapter arguments for a command.
    static func arguments(for command: MediaCommand) -> [String] {
        switch command {
        case .playPause: ["send", "2"]
        case .next: ["send", "4"]
        case .previous: ["send", "5"]
        case .seek(let seconds): ["seek", String(Int64(max(0, seconds) * 1_000_000))]
        case .shuffle(let mode): ["shuffle", String(mode.rawValue)]
        case .repeatMode(let mode): ["repeat", String(mode.rawValue)]
        }
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// System-wide Now Playing through `ungive/mediaremote-adapter` (BSD-3,
/// see THIRD_PARTY_NOTICES.md): the bundled `MediaRemoteAdapter.framework`
/// is loaded by the system `/usr/bin/perl`, which macOS still entitles to
/// read MediaRemote. Nothing is injected into other apps.
///
/// One long-lived `stream` process delivers events (it blocks in a run
/// loop: no polling). Commands run short one-shot processes. If the
/// process dies it is restarted with backoff, and never more than a few
/// times — after that the player notifications carry on alone.
///
/// Track metadata stays in memory; nothing is logged or sent anywhere.
@MainActor
final class MediaRemoteAdapterSource: NowPlayingSource {
    let name = "System Now Playing"
    var onEvent: ((NowPlayingPayload.Event) -> Void)?
    /// Artwork bytes for a track identifier.
    var onArtwork: ((Data, NowPlayingContent) -> Void)?
    /// The stream has reported at least one track: the adapter works.
    private(set) var isDelivering = false

    private static let log = Logger(subsystem: Log.subsystem, category: "Media")
    static let maxRestarts = 3

    private let script: URL
    private let framework: URL
    /// `media-stream-guard.pl`: runs the stream and exits when `lifeline`
    /// closes, so the helper never outlives this app.
    private let guardScript: URL?
    private var process: Process?
    /// Stdin of the stream process. Only this app holds the write end; the
    /// kernel closes it however the app ends (quit, kill, crash).
    private var lifeline: Pipe?
    private var state: [String: Any] = [:]
    private var buffer = Data()
    private var lastPlayer: NowPlayingContent.Player?
    private var lastArtworkTrack: String?
    /// The artwork last delivered (a new track's diff can arrive before its
    /// artwork: the state still holds the previous one until it does).
    private var lastArtworkData: Data?
    private var restarts = 0
    private var wantsRunning = false

    /// The bundled adapter, or nil if it isn't in this build.
    static func bundled() -> MediaRemoteAdapterSource? {
        guard let script = Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl"),
              let frameworks = Bundle.main.privateFrameworksURL else { return nil }
        let framework = frameworks.appendingPathComponent("MediaRemoteAdapter.framework")
        guard FileManager.default.fileExists(atPath: framework.path) else { return nil }
        let guardScript = Bundle.main.url(forResource: "media-stream-guard", withExtension: "pl")
        return MediaRemoteAdapterSource(script: script, framework: framework, guardScript: guardScript)
    }

    init(script: URL, framework: URL, guardScript: URL? = nil) {
        self.script = script
        self.framework = framework
        self.guardScript = guardScript
    }

    /// The long-lived stream's perl arguments (through the guard when bundled).
    nonisolated static func streamArguments(script: URL, framework: URL, guardScript: URL?) -> [String] {
        [(guardScript ?? script).path, framework.path, "stream", "--micros", "--debounce=60"]
    }

    var isRunning: Bool { process?.isRunning == true }

    func start() {
        wantsRunning = true
        guard process == nil else { return }
        restarts = 0
        terminateStrays()
        launch()
    }

    func stop() {
        wantsRunning = false
        process?.terminate()
        process = nil
        try? lifeline?.fileHandleForWriting.close()
        lifeline = nil
        state = [:]
        buffer = Data()
        isDelivering = false
        lastPlayer = nil
        lastArtworkTrack = nil
        lastArtworkData = nil
    }

    /// Runs a command; completion reports whether the adapter accepted it.
    func perform(_ command: MediaCommand, completion: @escaping @MainActor (Bool) -> Void) {
        let arguments = [script.path, framework.path] + MediaRemotePayload.arguments(for: command)
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            var ok = false
            do {
                try process.run()
                process.waitUntilExit()
                ok = process.terminationStatus == 0
            } catch {}
            Task { @MainActor in completion(ok) }
        }
    }

    // MARK: - Stream

    private func launch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = Self.streamArguments(script: script, framework: framework, guardScript: guardScript)
        let output = Pipe()
        let lifeline = Pipe()
        process.standardInput = lifeline
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            Task { @MainActor in self?.receive(data) }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor in self?.terminated(finished, status: status) }
        }
        do {
            try process.run()
            self.process = process
            self.lifeline = lifeline
        } catch {
            Self.log.error("Media adapter failed to launch")
            output.fileHandleForReading.readabilityHandler = nil
        }
    }

    private func receive(_ data: Data) {
        guard !data.isEmpty, process != nil else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty, let merged = MediaRemotePayload.merge(state, line: Data(line)) else { continue }
            state = merged
            deliver()
        }
    }

    private func deliver() {
        guard let event = MediaRemotePayload.event(from: state, previous: lastPlayer) else { return }
        switch event {
        case .playing(let content), .paused(let content):
            isDelivering = true
            lastPlayer = content.player
            onEvent?(event)
            // Delivered whenever the track *or* the artwork changes: the real
            // artwork of a new song often lands after the song itself.
            if let identifier = content.trackIdentifier, let data = MediaRemotePayload.artwork(from: state),
               identifier != lastArtworkTrack || data != lastArtworkData {
                lastArtworkTrack = identifier
                lastArtworkData = data
                onArtwork?(data, content)
            }
        case .stopped:
            lastPlayer = nil
            lastArtworkTrack = nil
            lastArtworkData = nil
            onEvent?(event)
        }
    }

    private func terminated(_ finished: Process, status: Int32) {
        guard finished === process else { return }
        (finished.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
        try? lifeline?.fileHandleForWriting.close()
        lifeline = nil
        guard wantsRunning else { return }
        Self.log.error("Media adapter exited (\(status, privacy: .public))")
        guard restarts < Self.maxRestarts else { return }
        restarts += 1
        let delay = Double(1 << restarts) // 2, 4, 8 s
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.wantsRunning, self.process == nil else { return }
                self.launch()
            }
        }
    }

    /// Builds without the guard (or before it existed) could leave a stream
    /// process behind after a crash: it only noticed when it next wrote.
    /// Ends those — matched by this bundle's exact framework path, so no
    /// other app's adapter is touched.
    private func terminateStrays() {
        let pattern = NSRegularExpression.escapedPattern(for: framework.path) + " stream"
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", pattern]
        pkill.standardOutput = FileHandle.nullDevice
        pkill.standardError = FileHandle.nullDevice
        try? pkill.run()
        pkill.waitUntilExit()
    }
}
