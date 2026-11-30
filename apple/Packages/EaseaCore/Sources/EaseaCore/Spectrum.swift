import Foundation

/// A compact spectrogram used to recognize when the same words are said twice.
/// 16 mel bands every 20 ms from 16 kHz mono audio, one byte per band (whole decibels + 110).
/// Must match `tools/benchmark/features.py`, which builds the benchmark cases.
public struct Spectrum: Codable, Hashable, Sendable {
    public static let sampleRate = 16_000
    public static let hop = 320
    public static let window = 512
    public static let bandCount = 16

    public var frameDuration: Double
    public var bands: Int
    /// frames × bands bytes, row-major.
    public var data: Data

    public init(frameDuration: Double = Double(Spectrum.hop) / Double(Spectrum.sampleRate), bands: Int = Spectrum.bandCount, data: Data) {
        self.frameDuration = frameDuration
        self.bands = bands
        self.data = data
    }

    public var frameCount: Int { bands > 0 ? data.count / bands : 0 }

    /// Decibels for each frame.
    public func decibels() -> [[Double]] {
        let bytes = [UInt8](data)
        return (0..<frameCount).map { f in (0..<bands).map { Double(bytes[f * bands + $0]) - 110 } }
    }

    /// One-shot computation (tests, short clips). The app streams with `Builder`.
    public static func compute(samples: [Float]) -> Spectrum {
        var b = Builder()
        b.append(samples)
        return b.finish()
    }

    /// Streams samples in, so long recordings never have to sit in memory.
    public struct Builder: Sendable {
        private var pending: [Double] = []
        private var total = 0
        private var emitted = 0
        private var bytes: [UInt8] = []

        public init() {}

        public mutating func append<S: Sequence>(_ samples: S) where S.Element == Float {
            for s in samples { pending.append(Double(s)); total += 1 }
            while pending.count >= Spectrum.window {
                emit(pending[0..<Spectrum.window])
                pending.removeFirst(Spectrum.hop)
            }
        }

        public mutating func finish() -> Spectrum {
            let frames = (total + Spectrum.hop - 1) / Spectrum.hop
            while emitted < frames {
                var frame = Array(pending.prefix(Spectrum.window))
                frame += Array(repeating: 0, count: Spectrum.window - frame.count)
                emit(frame[...])
                pending.removeFirst(min(Spectrum.hop, pending.count))
            }
            return Spectrum(data: Data(bytes))
        }

        private mutating func emit(_ frame: ArraySlice<Double>) {
            let power = SpectrumMath.shared.power(frame)
            for band in SpectrumMath.shared.filters {
                var e = 0.0
                for (k, w) in band { e += w * power[k] }
                let db = 10 * log10(e + 1e-10)
                bytes.append(UInt8(max(0, min(255, (db + 110).rounded(.toNearestOrEven)))))
            }
            emitted += 1
        }
    }
}

/// Window, FFT and mel filters, computed once.
final class SpectrumMath: Sendable {
    static let shared = SpectrumMath()

    let hann: [Double]
    /// Per band: (bin, weight) pairs with non-zero weight.
    let filters: [[(Int, Double)]]
    private let cosTable: [Double]
    private let sinTable: [Double]
    private let reversed: [Int]

    private init() {
        let n = Spectrum.window
        hann = (0..<n).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n)) }
        cosTable = (0..<(n / 2)).map { cos(-2 * Double.pi * Double($0) / Double(n)) }
        sinTable = (0..<(n / 2)).map { sin(-2 * Double.pi * Double($0) / Double(n)) }
        let bits = Int(log2(Double(n)))
        reversed = (0..<n).map { i in
            var r = 0, x = i
            for _ in 0..<bits { r = (r << 1) | (x & 1); x >>= 1 }
            return r
        }
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        func hz(_ m: Double) -> Double { 700 * (pow(10, m / 2595) - 1) }
        let lo = mel(125), hi = mel(7000), count = Spectrum.bandCount
        let edges = (0..<(count + 2)).map { hz(lo + (hi - lo) * Double($0) / Double(count + 1)) }
        filters = (0..<count).map { b in
            let (l, m, h) = (edges[b], edges[b + 1], edges[b + 2])
            return (0...(n / 2)).compactMap { k in
                let f = Double(k) * Double(Spectrum.sampleRate) / Double(n)
                guard f > l, f < h else { return nil }
                return (k, f <= m ? (f - l) / (m - l) : (h - f) / (h - m))
            }
        }
    }

    /// |FFT|² of one windowed frame, bins 0...n/2.
    func power(_ frame: ArraySlice<Double>) -> [Double] {
        let n = Spectrum.window
        var re = [Double](repeating: 0, count: n), im = [Double](repeating: 0, count: n)
        for (i, x) in frame.enumerated() { re[reversed[i]] = x * hann[i] }
        var size = 2
        while size <= n {
            let half = size / 2, step = n / size
            for start in stride(from: 0, to: n, by: size) {
                for j in 0..<half {
                    let c = cosTable[j * step], s = sinTable[j * step]
                    let a = start + j, b = a + half
                    let tr = re[b] * c - im[b] * s
                    let ti = re[b] * s + im[b] * c
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                }
            }
            size *= 2
        }
        return (0...(n / 2)).map { re[$0] * re[$0] + im[$0] * im[$0] }
    }
}
