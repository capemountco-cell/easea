import Foundation

/// Finds false starts by sound rather than by words: a stretch of speech, then a pause, then a
/// new take that opens the same way. Catches retakes the transcript misses (misheard or
/// unrecognized words), because the two takes sound alike even when the recognizer wrote
/// different words for them. Mirrored in `tools/benchmark/acoustic.py` for tuning.
public enum AcousticRetakes {
    /// A pause at least this long can separate a false start from the retake.
    static let minGap = 0.35
    /// False starts this long are considered.
    static let minTake = 0.25, maxTake = 8.0
    /// How many other moments in the recording each candidate is compared against.
    static let referenceCount = 25
    /// Frames the retake may start late.
    static let slack = 5
    /// Match must stand out from the rest of the recording (robust z-score) and be close in absolute terms.
    static let minScoreToChoose = 3.0, minScore = 4.0, maxCost = 13.0
    /// Silence left between a cut and the sound next to it (runs are separated by at least 60 ms).
    static let edgeMargin = 0.04

    struct Run { var start: Double; var end: Double }

    /// Time spans of the source to remove as false starts.
    public static func detect(_ source: SourceAnalysis) -> [ClosedRange<Double>] {
        guard let spectrum = source.spectrum, let loud = source.loudness, spectrum.frameCount > 0, spectrum.bands > 0 else { return [] }
        let fd = spectrum.frameDuration
        let features = normalized(spectrum)
        let dims = spectrum.bands
        let frameCount = features.count / dims
        func frames(_ a: Double, _ b: Double) -> Range<Int> {
            let lo = min(frameCount, max(0, Int((a / fd).rounded(.toNearestOrEven))))
            let hi = min(frameCount, max(lo + 1, Int((b / fd).rounded(.toNearestOrEven))))
            return lo..<max(lo, hi)
        }
        let runs = voicedRuns(loud)
        guard runs.count > 1 else { return [] }
        let referenceStarts = (1..<runs.count).filter { runs[$0].start - runs[$0 - 1].end >= 0.15 }.map { runs[$0].start }

        var found: [ClosedRange<Double>] = []
        for k in 1..<runs.count {
            let a1 = runs[k - 1].end, b0 = runs[k].start
            guard b0 - a1 >= minGap else { continue }
            struct Candidate { var start: Double; var cost: Double; var length: Double }
            var candidates: [Candidate] = []
            for run in runs where a1 - run.start >= minTake && a1 - run.start <= maxTake {
                let length = 2 * (a1 - run.start) + 0.3
                let cost = dtw(features, dims, frames(run.start, a1), frames(b0, b0 + length))
                candidates.append(Candidate(start: run.start, cost: cost, length: length))
            }
            // The best candidate is the closest match that also stands out from the rest of the recording.
            for c in candidates.sorted(by: { $0.cost < $1.cost }).prefix(6) {
                let query = frames(c.start, a1)
                var others = referenceStarts.filter { $0 + c.length < c.start - 1 || $0 > b0 + c.length + 0.5 }
                if others.count > referenceCount {
                    let n = others.count
                    others = (0..<referenceCount).map { others[$0 * n / referenceCount] }
                }
                guard others.count >= 5 else { break }
                let costs = others.map { dtw(features, dims, query, frames($0, $0 + c.length)) }
                let med = median(costs)
                let mad = 1.4826 * median(costs.map { abs($0 - med) }) + 1e-6
                let z = (med - c.cost) / mad
                guard z >= minScoreToChoose else { continue }
                if z >= minScore && c.cost <= maxCost, let start = startAtWordBoundary(c.start, before: a1, words: source.words) {
                    // Cut a little into the silence either side, so the attack and decay of the words around it survive.
                    found.append((start - edgeMargin)...(a1 + edgeMargin))
                }
                break
            }
        }
        return merge(found)
    }

    /// A false start begins at a word. If the sound match starts partway through a recognized word
    /// that is mostly before it (a short dip in level inside the word), that word belongs to the line
    /// before: start after it. A word mostly after the start is the false start's own first word,
    /// with loose timing.
    static func startAtWordBoundary(_ start: Double, before end: Double, words: [Word]) -> Double? {
        var start = start
        for w in words where w.end - w.start <= 1.0 && w.start < start - 0.03 && w.end > start + 0.03
            && start - w.start > w.end - start {
            start = w.end
        }
        return end - start >= minTake ? start : nil
    }

    /// Per-band mean removed over the recording (microphone/room), then per-frame mean (loudness),
    /// leaving the spectral shape of the voice.
    static func normalized(_ spectrum: Spectrum) -> [Float] {
        let dims = spectrum.bands, n = spectrum.frameCount
        let bytes = [UInt8](spectrum.data)
        var mean = [Double](repeating: 0, count: dims)
        for f in 0..<n { for b in 0..<dims { mean[b] += Double(bytes[f * dims + b]) } }
        for b in 0..<dims { mean[b] /= Double(max(1, n)) }
        var out = [Float](repeating: 0, count: n * dims)
        for f in 0..<n {
            var row = (0..<dims).map { Double(bytes[f * dims + $0]) - mean[$0] }
            let m = row.reduce(0, +) / Double(dims)
            for b in 0..<dims { row[b] -= m; out[f * dims + b] = Float(row[b]) }
        }
        return out
    }

    /// Mean distance per query frame of the best alignment of `query` onto the start of `target`.
    /// Each query frame advances the target by 0, 1 or 2 frames, so the takes may differ in speed up to 2×.
    static func dtw(_ x: [Float], _ dims: Int, _ query: Range<Int>, _ target: Range<Int>) -> Double {
        let n = query.count, m = target.count
        guard n > 0, m > 0 else { return .infinity }
        func dist(_ i: Int, _ j: Int) -> Double {
            let a = (query.lowerBound + i) * dims, b = (target.lowerBound + j) * dims
            var s: Float = 0
            for d in 0..<dims { let v = x[a + d] - x[b + d]; s += v * v }
            return Double(s.squareRoot())
        }
        var prev = [Double](repeating: .infinity, count: m)
        for j in 0..<min(slack + 1, m) { prev[j] = dist(0, j) }
        var cur = prev
        for i in 1..<max(1, n) {
            for j in 0..<m {
                var best = prev[j]
                if j >= 1 { best = min(best, prev[j - 1]) }
                if j >= 2 { best = min(best, prev[j - 2]) }
                cur[j] = best.isFinite ? best + dist(i, j) : .infinity
            }
            swap(&prev, &cur)
        }
        return (prev.min() ?? .infinity) / Double(n)
    }

    /// Voiced stretches (same level as the cut engine), joining gaps under 60 ms.
    static func voicedRuns(_ loud: Loudness) -> [Run] {
        let level = AutoCutEngine.voicedLevel(loud)
        let fd = loud.frameDuration
        var runs: [Run] = []
        var i = 0
        let db = loud.decibels
        while i < db.count {
            guard db[i] >= level else { i += 1; continue }
            var j = i
            while j < db.count, db[j] >= level { j += 1 }
            let run = Run(start: Double(i) * fd, end: Double(j) * fd)
            if let last = runs.last, run.start - last.end < 0.06 { runs[runs.count - 1].end = run.end } else { runs.append(run) }
            i = j
        }
        return runs.filter { $0.end - $0.start >= 0.04 }
    }

    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func merge(_ spans: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for s in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, s.lowerBound <= last.upperBound {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, s.upperBound)
            } else {
                out.append(s)
            }
        }
        return out
    }
}
