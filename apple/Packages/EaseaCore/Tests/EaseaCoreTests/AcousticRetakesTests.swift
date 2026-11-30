import XCTest
@testable import EaseaCore

final class AcousticRetakesTests: XCTestCase {
    /// Same as tools/benchmark/features.py on the same signal (11 frames × 16 bands).
    func testSpectrumMatchesBenchmarkTool() {
        var samples: [Float] = []
        for i in 0..<3300 {
            let n = Double(i)
            let a: Double = 0.3 * sin(2 * Double.pi * 440 * n / 16000)
            let b: Double = 0.1 * sin(2 * Double.pi * 3000 * n / 16000)
            let c: Double = 0.05 * sin(2 * Double.pi * (200 + n * 0.5) * n / 16000)
            samples.append(Float(a + b + c))
        }
        let expected: [Int] = [114,141,140,114,87,58,44,36,30,25,132,130,14,12,11,10,86,141,140,125,124,107,69,47,36,28,132,130,13,11,10,10,87,141,140,93,120,127,117,78,47,33,132,130,15,12,11,10,87,141,140,83,76,115,127,121,83,45,132,130,12,10,10,10,87,141,140,83,61,65,111,127,122,81,132,130,21,16,12,11,87,141,140,83,62,51,60,112,127,121,132,130,21,12,10,10,87,141,140,83,61,50,45,61,116,127,132,130,29,17,12,11,87,141,140,83,61,50,43,43,69,122,133,130,43,25,16,12,87,141,140,83,62,51,43,39,44,87,134,133,75,34,21,13,111,141,140,113,109,106,104,103,101,101,132,132,118,102,101,100,111,119,120,114,110,107,105,104,102,100,110,111,105,103,102,101]
        let spectrum = Spectrum.compute(samples: samples)
        XCTAssertEqual(spectrum.frameCount, 11)
        XCTAssertEqual(spectrum.frameDuration, 0.02, accuracy: 1e-9)
        let got = [UInt8](spectrum.data).map(Int.init)
        XCTAssertEqual(got.count, expected.count)
        for (g, e) in zip(got, expected) { XCTAssertLessThanOrEqual(abs(g - e), 1) }
    }

    /// Streaming in odd-sized chunks gives the same result as all at once.
    func testSpectrumBuilderStreams() {
        let samples: [Float] = (0..<5000).map { Float(sin(Double($0) * 0.05)) * 0.2 }
        var builder = Spectrum.Builder()
        var i = 0
        while i < samples.count { let j = min(samples.count, i + 777); builder.append(samples[i..<j]); i = j }
        XCTAssertEqual(builder.finish(), Spectrum.compute(samples: samples))
    }

    /// "Syllables" of distinct tone pairs: ten unrelated lines, and before line 7 a false start
    /// (its first three syllables, said 10% slower), a pause, then the full line.
    /// Same signal as the check in tools/benchmark (acoustic.py finds 9.60–10.20 s).
    private func syntheticTake() -> (SourceAnalysis, ClosedRange<Double>) {
        let rate = 16_000.0
        var state: UInt64 = 12345
        func rnd() -> Double { state = (state * 1103515245 + 12345) % (1 << 31); return Double(state) / Double(1 << 31) }
        var chords: [(Double, Double)] = []
        for i in 0..<12 {
            let f1: Double = 300 + 97 * Double(i)
            let f2: Double = 1200 + 233 * Double((i * 5) % 12)
            chords.append((f1, f2))
        }
        func syllable(_ c: Int, _ stretch: Double = 1) -> [Double] {
            let n = Int(0.15 * stretch * rate)
            let (f1, f2) = chords[c]
            var out: [Double] = []
            for i in 0..<n {
                let t = Double(i) / rate
                let a: Double = 0.3 * sin(2 * Double.pi * f1 * t)
                let b: Double = 0.15 * sin(2 * Double.pi * f2 * t)
                out.append(a + b)
            }
            return out + [Double](repeating: 0, count: Int(0.05 * rate))
        }
        let lines = (0..<10).map { _ in (0..<6).map { _ in Int(rnd() * 12) } }
        var samples: [Double] = []
        var falseStart = 0.0...0.0
        for (k, line) in lines.enumerated() {
            if k == 6 {
                let start = Double(samples.count) / rate
                for c in line.prefix(3) { samples += syllable(c, 1.1) }
                falseStart = start...(Double(samples.count) / rate)
                samples += Array(repeating: 0, count: Int(0.6 * rate))
            }
            for c in line { samples += syllable(c) }
            samples += Array(repeating: 0, count: Int(0.4 * rate))
        }
        var audio: [Float] = []
        for x in samples { audio.append(Float(x + 0.001 * (rnd() - 0.5))) }
        var db: [Float] = []
        for i in stride(from: 0, to: audio.count, by: 160) {
            let chunk = audio[i..<min(audio.count, i + 160)]
            var sum: Float = 0
            for x in chunk { sum += x * x }
            let rms: Float = (sum / Float(chunk.count)).squareRoot()
            db.append(20 * log10(max(rms, 1e-7)))
        }
        let source = SourceAnalysis(duration: Double(audio.count) / rate, words: [],
                                    loudness: Loudness(frameDuration: 0.01, decibels: db),
                                    spectrum: Spectrum.compute(samples: audio))
        return (source, falseStart)
    }

    func testFindsFalseStartBySound() {
        let (source, falseStart) = syntheticTake()
        let found = AcousticRetakes.detect(source)
        XCTAssertEqual(found.count, 1, "\(found)")
        guard let span = found.first else { return }
        let overlap = min(span.upperBound, falseStart.upperBound) - max(span.lowerBound, falseStart.lowerBound)
        XCTAssertGreaterThan(overlap / (falseStart.upperBound - falseStart.lowerBound), 0.8)
        XCTAssertLessThan(span.lowerBound, falseStart.lowerBound + 0.1)
        XCTAssertGreaterThan(span.lowerBound, falseStart.lowerBound - 0.1, "must not reach into the line before")
    }

    func testEditDropsFalseStartFoundBySound() {
        let (source, falseStart) = syntheticTake()
        let edl = AutoCutEngine().makeCut(sources: [source]).0
        let mid = (falseStart.lowerBound + falseStart.upperBound) / 2
        XCTAssertNil(edl.outputTime(sourceIndex: 0, sourceTime: mid))
        var deaf = AutoCutEngine()
        deaf.listens = false
        XCTAssertNotNil(deaf.makeCut(sources: [source]).0.outputTime(sourceIndex: 0, sourceTime: mid))
    }

    func testNothingWithoutSpectrum() {
        var (source, _) = syntheticTake()
        source.spectrum = nil
        XCTAssertTrue(AcousticRetakes.detect(source).isEmpty)
    }

    func testRetakeOffDisablesListening() {
        let (source, falseStart) = syntheticTake()
        var options = CutOptions()
        options.removeRetakes = false
        let edl = AutoCutEngine(options: options).makeCut(sources: [source]).0
        XCTAssertNotNil(edl.outputTime(sourceIndex: 0, sourceTime: (falseStart.lowerBound + falseStart.upperBound) / 2))
    }
}
