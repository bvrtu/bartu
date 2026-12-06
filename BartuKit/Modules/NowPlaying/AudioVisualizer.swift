import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import Observation
import os

/// Music visualizer style (Settings). Off shows the plain playing indicator,
/// which needs no audio access.
enum VisualizerStyle: String, CaseIterable, Identifiable, Sendable {
    case off, bars, wave
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Off"
        case .bars: "Bars"
        case .wave: "Wave"
        }
    }
}

/// Spectrum analysis. Pure, unit-tested.
enum SpectrumAnalyzer {
    static let bandCount = 5
    static let frameSize = 1024

    /// Log-spaced band levels (0…1) of a mono frame of `frameSize` samples.
    static func bands(_ samples: [Float], sampleRate: Double, count: Int = bandCount) -> [Float] {
        let n = frameSize
        guard samples.count >= n, let setup = vDSP.FFT(log2n: vDSP_Length(log2(Double(n))), radix: .radix2, ofType: DSPSplitComplex.self) else {
            return Array(repeating: 0, count: count)
        }
        var windowed = [Float](repeating: 0, count: n)
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        vDSP.multiply(samples.prefix(n), window, result: &windowed)
        var real = [Float](repeating: 0, count: n / 2)
        var imaginary = [Float](repeating: 0, count: n / 2)
        var magnitudes = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBytes { raw in
                    vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2))
                }
                setup.forward(input: split, output: &split)
                vDSP.absolute(split, result: &magnitudes)
            }
        }
        // 60 Hz … 12 kHz, log-spaced.
        let binWidth = sampleRate / Double(n)
        let low = 60.0, high = min(12_000, sampleRate / 2)
        return (0..<count).map { band in
            let from = low * pow(high / low, Double(band) / Double(count))
            let to = low * pow(high / low, Double(band + 1) / Double(count))
            let first = max(1, Int(from / binWidth)), last = max(first + 1, min(n / 2, Int(to / binWidth)))
            let peak = magnitudes[first..<last].max() ?? 0
            // dB → 0…1 (−60 dB floor).
            let decibels = 20 * log10(max(peak / Float(n / 4), 1e-6))
            return max(0, min(1, (decibels + 60) / 60))
        }
    }
}

/// Per-band automatic gain: tracks each band's recent floor and peak and
/// stretches the level between them, so mastered (loud, compressed) music
/// moves the bars through their whole height instead of sitting near the
/// top. Silence (below an absolute floor) stays 0. Pure, unit-tested.
struct LevelDynamics {
    private var floor: [Float]
    private var peak: [Float]
    /// Share of the gap the peak / floor close per frame (≈ 1.5 s at 30 fps).
    private let follow: Float = 0.02
    /// Minimum window, so a steady tone doesn't amplify noise.
    private let minimumSpan: Float = 0.12

    init(count: Int) {
        floor = Array(repeating: 1, count: count)
        peak = Array(repeating: 0, count: count)
    }

    mutating func process(_ levels: [Float]) -> [Float] {
        levels.indices.map { index in
            let value = levels[index]
            guard index < floor.count, value > 0.05 else { return 0 }
            peak[index] = max(value, peak[index] - (peak[index] - value) * follow)
            floor[index] = min(value, floor[index] + (value - floor[index]) * follow)
            let span = max(minimumSpan, peak[index] - floor[index])
            let normalized = max(0, min(1, (value - (peak[index] - span)) / span))
            // A gentle curve: quiet parts stay low, hits reach the top.
            return pow(normalized, 1.25)
        }
    }
}

/// Real levels from what the Mac is playing, through a Core Audio process
/// tap (macOS 14.2+, public API). macOS asks the user for "System Audio
/// Recording" the first time; it runs only while the visualizer setting is
/// on and music is on screen. Audio is analysed in memory — nothing is
/// recorded, stored or sent.
@MainActor
@Observable
final class AudioVisualizer {
    private(set) var levels: [Float] = Array(repeating: 0, count: SpectrumAnalyzer.bandCount)
    private(set) var isRunning = false
    /// The last start failed (permission denied or no audio device).
    private(set) var failed = false

    @ObservationIgnored private var tapID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var procID: AudioDeviceIOProcID?
    @ObservationIgnored private let queue = DispatchQueue(label: ProductIdentity.reverseDNSPrefix + ".visualizer", qos: .userInteractive)
    private static let log = Logger(subsystem: Log.subsystem, category: "Media")
    /// At most 30 updates a second.
    nonisolated static let frameInterval: Double = 1.0 / 30

    func start() {
        guard !isRunning else { return }
        failed = false
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        description.name = ProductIdentity.displayName + " Visualizer"
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else { return fail("tap") }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: ProductIdentity.displayName + " Visualizer",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr else { return fail("aggregate") }
        let sampleRate = Self.sampleRate(of: tapID)
        let sink = Self.makeSink(sampleRate: sampleRate) { [weak self] levels in self?.levels = levels }
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue, Self.ioBlock(sink))
        guard status == noErr, AudioDeviceStart(aggregateID, procID) == noErr else { return fail("start") }
        isRunning = true
    }

    func stop() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        isRunning = false
        levels = Array(repeating: 0, count: SpectrumAnalyzer.bandCount)
    }

    private func fail(_ step: String) {
        Self.log.error("Visualizer unavailable (\(step, privacy: .public))")
        stop()
        failed = true
    }

    /// Formed outside the main actor: a closure made inside a @MainActor
    /// method inherits that isolation, and Swift 6 traps when CoreAudio
    /// calls it on its IO thread.
    private nonisolated static func ioBlock(_ sink: LevelSink) -> AudioDeviceIOBlock {
        { _, input, _, _, _ in sink.consume(input) }
    }

    /// Same reason as `ioBlock`: the publish closure runs on the audio queue.
    private nonisolated static func makeSink(sampleRate: Double, apply: @escaping @MainActor ([Float]) -> Void) -> LevelSink {
        LevelSink(sampleRate: sampleRate) { levels in
            Task { @MainActor in apply(levels) }
        }
    }

    private static func sampleRate(of tap: AudioObjectID) -> Double {
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr, format.mSampleRate > 0 else { return 48_000 }
        return format.mSampleRate
    }
}

/// Collects samples on the audio queue and publishes bands ≤30 times a second.
private final class LevelSink: @unchecked Sendable {
    private let sampleRate: Double
    private let publish: @Sendable ([Float]) -> Void
    private var buffer: [Float] = []
    private var lastPublish: Double = 0
    private var smoothed = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
    private var dynamics = LevelDynamics(count: SpectrumAnalyzer.bandCount)

    init(sampleRate: Double, publish: @escaping @Sendable ([Float]) -> Void) {
        self.sampleRate = sampleRate
        self.publish = publish
    }

    func consume(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, let data = first.mData else { return }
        let channels = Int(max(1, first.mNumberChannels))
        let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
        let samples = data.bindMemory(to: Float.self, capacity: count)
        // Interleaved: take the first channel.
        for index in stride(from: 0, to: count, by: channels) { buffer.append(samples[index]) }
        if buffer.count > SpectrumAnalyzer.frameSize * 2 { buffer.removeFirst(buffer.count - SpectrumAnalyzer.frameSize) }
        let now = CFAbsoluteTimeGetCurrent()
        // Reduce Motion: a calmer 10 updates a second.
        let interval = SystemAccessibility.current.reduceMotion ? 0.1 : AudioVisualizer.frameInterval
        guard now - lastPublish >= interval, buffer.count >= SpectrumAnalyzer.frameSize else { return }
        lastPublish = now
        let bands = dynamics.process(SpectrumAnalyzer.bands(Array(buffer.suffix(SpectrumAnalyzer.frameSize)), sampleRate: sampleRate))
        // Fast attack, quick-but-soft release — punchy, not flicker.
        for index in bands.indices {
            smoothed[index] = bands[index] > smoothed[index]
                ? smoothed[index] * 0.25 + bands[index] * 0.75
                : smoothed[index] * 0.7 + bands[index] * 0.3
        }
        publish(smoothed)
    }
}
