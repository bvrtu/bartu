import Foundation
import Testing
@testable import BartuKit

@Suite("Visualizer analysis")
struct SpectrumTests {
    @Test func sineLightsItsOwnBand() {
        let rate = 48_000.0
        let tone = (0..<SpectrumAnalyzer.frameSize).map { Float(sin(2 * Double.pi * 1_000 * Double($0) / rate)) * 0.5 }
        let bands = SpectrumAnalyzer.bands(tone, sampleRate: rate)
        #expect(bands.count == SpectrumAnalyzer.bandCount)
        let loudest = bands.indices.max { bands[$0] < bands[$1] }!
        // 60 Hz…12 kHz in 5 log bands: 1 kHz falls in band 2.
        #expect(loudest == 2)
        #expect(bands.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    @Test func silenceIsFlat() {
        let bands = SpectrumAnalyzer.bands([Float](repeating: 0, count: SpectrumAnalyzer.frameSize), sampleRate: 48_000)
        #expect(bands.allSatisfy { $0 == 0 })
    }

    @MainActor @Test func offByDefault() {
        #expect(AppSettings(defaults: UserDefaults(suiteName: "viz-\(UUID().uuidString)")!).visualizerStyle == .off)
    }
}

@Suite("Visualizer dynamics")
struct LevelDynamicsTests {
    @Test func narrowLoudSignalIsExpandedToTheFullRange() {
        // Mastered music sits at 0.7…0.85 in dB terms: bars barely move.
        var gain = LevelDynamics(count: 1)
        var outputs: [Float] = []
        for i in 0..<300 {
            let raw: Float = 0.7 + 0.15 * Float(sin(Double(i) / 4) * 0.5 + 0.5)
            outputs.append(gain.process([raw])[0])
        }
        let settled = outputs.suffix(100)
        #expect(settled.max()! > 0.85)
        #expect(settled.min()! < 0.2)
        #expect(outputs.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    @Test func silenceStaysQuiet() {
        var gain = LevelDynamics(count: 3)
        var last: [Float] = []
        for _ in 0..<100 { last = gain.process([0, 0, 0]) }
        #expect(last.allSatisfy { $0 == 0 })
    }
}

@Suite("Visualizer shape")
struct VisualizerShapeTests {
    @Test func barsAreSymmetricWithBassInTheMiddle() {
        let bars = IslandLevelsView.mirrored([0.9, 0.2, 0.5, 0.5, 0.1, 0.1])
        #expect(bars.count == 5)
        #expect(bars[0] == bars[4] && bars[1] == bars[3])
        #expect(abs(bars[2] - 0.55) < 0.001)
    }
}
