import Foundation

/// What a benchmark case should come out as: good content to keep, junk to remove.
public struct BenchmarkTruth: Codable, Sendable {
    public struct Junk: Codable, Sendable {
        /// retake, pause or filler.
        public var type: String
        public var start: Double
        public var end: Double
    }

    public var keep: [[Double]]
    public var junk: [Junk]
    public var source: String?
}

/// One case's scorecard. Each metric is 0...1; `overall` is 0...100.
public struct CaseScore: Codable, Sendable {
    public var name: String
    /// Good words still in the edit, judged on their voiced part (cutting real content is the worst mistake).
    public var contentKept: Double
    /// Share of false starts / earlier takes removed.
    public var retakesRemoved: Double
    /// Share of um/uh removed.
    public var fillersRemoved: Double
    /// Share of excess dead air removed (pauses up to 0.6 s are fine; viral UGC keeps up to ~0.7 s).
    public var deadAirRemoved: Double
    /// Share of cut points that don't slice through a word (judged where there is sound at the cut).
    public var cleanCuts: Double
    public var overall: Double
    /// Final length / footage length.
    public var lengthRatio: Double
    public var cutsPerMinute: Double
    /// Good words that were cut, for debugging.
    public var lostWords: [String]

    public static let weights = (content: 0.35, retakes: 0.25, fillers: 0.10, deadAir: 0.15, cleanCuts: 0.15)
}

public enum Scorecard {
    static let fillerWords: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "erm", "er", "ah", "hmm", "mm"]
    /// Pauses this long are natural, not dead air. Reference viral edits keep pauses up to 0.68–0.98 s
    /// (Benchmark/targets/ugc-speech.json), so 0.6 s is a conservative ceiling.
    static let allowedPause = 0.6

    /// Seconds of [start, end] that survive in the edit (single-source cases).
    static func kept(_ start: Double, _ end: Double, in clips: [Clip]) -> Double {
        clips.reduce(0) { $0 + max(0, min(end, $1.end) - max(start, $1.start)) }
    }

    /// The voiced part of a word. Recognizer timings often include silence before or after the word;
    /// what a viewer hears is the loud part, so that's what "kept" and "chopped" are judged on.
    static func voiced(_ w: Word, in loud: Loudness?, threshold: Float) -> (Double, Double) {
        guard let loud, loud.frameDuration > 0 else { return (w.start, w.end) }
        let fd = loud.frameDuration
        let lo = max(0, Int(w.start / fd)), hi = min(loud.decibels.count, Int((w.end / fd).rounded(.up)))
        guard lo < hi, let first = (lo..<hi).first(where: { loud.decibels[$0] >= threshold }),
              let last = (lo..<hi).last(where: { loud.decibels[$0] >= threshold }) else { return (w.start, w.end) }
        return (Double(first) * fd, Double(last + 1) * fd)
    }

    /// Speech level for a recording: well above its background noise.
    static func speechThreshold(_ loud: Loudness?) -> Float {
        guard let db = loud?.decibels, !db.isEmpty else { return -38 }
        let floor = db.sorted()[db.count / 10]
        return max(floor + 12, -50)
    }

    public static func score(name: String, source: SourceAnalysis, truth: BenchmarkTruth, edl: EditDecisionList) -> CaseScore {
        let clips = edl.clips.filter { $0.sourceIndex == 0 }
        let threshold = speechThreshold(source.loudness)
        let keepSpans = truth.keep.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
        let junk = truth.junk

        // 1. Good words kept: words inside good spans, not fillers, not inside junk.
        var good = 0, keptGood = 0
        var lost: [String] = []
        for w in source.words {
            let mid = (w.start + w.end) / 2
            guard keepSpans.contains(where: { mid >= $0.0 && mid <= $0.1 }),
                  !fillerWords.contains(w.normalized),
                  !junk.contains(where: { mid >= $0.start && mid <= $0.end }) else { continue }
            good += 1
            let (vs, ve) = voiced(w, in: source.loudness, threshold: threshold)
            let dur = max(0.01, ve - vs)
            if kept(vs, ve, in: clips) / dur >= 0.8 { keptGood += 1 } else { lost.append(w.text) }
        }
        let content = good == 0 ? 1 : Double(keptGood) / Double(good)

        func removedShare(_ type: String) -> Double {
            let items = junk.filter { $0.type == type && $0.end > $0.start }
            guard !items.isEmpty else { return 1 }
            return items.map { 1 - kept($0.start, $0.end, in: clips) / ($0.end - $0.start) }.reduce(0, +) / Double(items.count)
        }

        // 4. Dead air: only time beyond a natural pause counts.
        let pauses = junk.filter { $0.type == "pause" }
        let excessTotal = pauses.map { max(0, $0.end - $0.start - allowedPause) }.reduce(0, +)
        let excessLeft = pauses.map { max(0, kept($0.start, $0.end, in: clips) - allowedPause) }.reduce(0, +)
        let deadAir = excessTotal <= 0 ? 1 : max(0, 1 - excessLeft / excessTotal)

        // 5. A cut while a word is being voiced (more than 30 ms into its sound) is an audible chop.
        // There must be sound at the cut: recognizers sometimes stretch a word over a pause, and a cut
        // in that silence isn't heard.
        var boundaries: [Double] = []
        for c in clips {
            if c.start > 0.05 { boundaries.append(c.start) }
            if c.end < source.duration - 0.05 { boundaries.append(c.end) }
        }
        let voicedSpans = source.words.map { voiced($0, in: source.loudness, threshold: threshold) }
        func audible(_ t: Double) -> Bool {
            guard let loud = source.loudness else { return true }
            return loud.peak(from: t - 0.02, to: t + 0.02) >= threshold
        }
        let chops = boundaries.filter { t in audible(t) && voicedSpans.contains { t > $0.0 + 0.03 && t < $0.1 - 0.03 } }.count
        let clean = boundaries.isEmpty ? 1 : 1 - Double(chops) / Double(boundaries.count)

        let retakes = removedShare("retake")
        let fillers = removedShare("filler")
        let w = CaseScore.weights
        let overall = 100 * (w.content * content + w.retakes * retakes + w.fillers * fillers + w.deadAir * deadAir + w.cleanCuts * clean)
        let final = edl.duration
        return CaseScore(
            name: name, contentKept: content, retakesRemoved: retakes, fillersRemoved: fillers,
            deadAirRemoved: deadAir, cleanCuts: clean, overall: overall,
            lengthRatio: source.duration > 0 ? final / source.duration : 0,
            cutsPerMinute: final > 0 ? Double(max(0, clips.count - 1)) / (final / 60) : 0,
            lostWords: lost
        )
    }

    /// Renders a Markdown scorecard (used in CI job summaries).
    public static func markdown(_ scores: [CaseScore], title: String) -> String {
        func pct(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }
        func avg(_ k: (CaseScore) -> Double) -> Double { scores.isEmpty ? 0 : scores.map(k).reduce(0, +) / Double(scores.count) }
        var out = "## \(title)\n\n"
        out += "**Overall: \(String(format: "%.1f", avg(\.overall))) / 100** across \(scores.count) cases\n\n"
        out += "| Case | Overall | Content kept | Retakes removed | Fillers removed | Dead air removed | Clean cuts | Length | Cuts/min |\n"
        out += "|---|---|---|---|---|---|---|---|---|\n"
        for s in scores {
            out += "| \(s.name) | \(String(format: "%.1f", s.overall)) | \(pct(s.contentKept)) | \(pct(s.retakesRemoved)) | \(pct(s.fillersRemoved)) | \(pct(s.deadAirRemoved)) | \(pct(s.cleanCuts)) | \(pct(s.lengthRatio)) | \(String(format: "%.1f", s.cutsPerMinute)) |\n"
        }
        out += "| **Average** | **\(String(format: "%.1f", avg(\.overall)))** | \(pct(avg(\.contentKept))) | \(pct(avg(\.retakesRemoved))) | \(pct(avg(\.fillersRemoved))) | \(pct(avg(\.deadAirRemoved))) | \(pct(avg(\.cleanCuts))) | \(pct(avg(\.lengthRatio))) | \(String(format: "%.1f", avg(\.cutsPerMinute))) |\n"
        return out
    }
}

// MARK: - Style: how the finished edit moves, compared with great reference videos

/// Pacing of an edit, measured the same way `tools/benchmark/style_stats.py` measures references.
public struct StyleStats: Codable, Sendable {
    public var durationSec: Double
    public var wordsPerMinute: Double
    public var cutsPerMinute: Double
    public var firstWordSec: Double
    public var pauseP90Sec: Double
    public var longestPauseSec: Double
    public var pausesOver0_5PerMinute: Double

    public func value(_ key: String) -> Double? {
        switch key {
        case "durationSec": durationSec
        case "wordsPerMinute": wordsPerMinute
        case "cutsPerMinute": cutsPerMinute
        case "firstWordSec": firstWordSec
        case "pauseP90Sec": pauseP90Sec
        case "longestPauseSec": longestPauseSec
        case "pausesOver0_5PerMinute": pausesOver0_5PerMinute
        default: nil
        }
    }

    /// Words that survive the edit, placed on the output timeline.
    /// A word counts as kept when its voiced part is (recognizers sometimes stretch a word's timing over
    /// seconds of silence; trimming that silence doesn't remove the word). Its timing is clipped to
    /// the clips its sound is in.
    /// `autoZoom`: count punch-in switches as visual cuts, as the app renders them.
    public static func measure(source: SourceAnalysis, edl: EditDecisionList, autoZoom: Bool = true) -> StyleStats {
        var times: [(Double, Double)] = []
        let threshold = Scorecard.speechThreshold(source.loudness)
        let clips = edl.clips.filter { $0.sourceIndex == 0 }
        for w in source.words {
            let (vs, ve) = Scorecard.voiced(w, in: source.loudness, threshold: threshold)
            guard Scorecard.kept(vs, ve, in: clips) / max(0.01, ve - vs) >= 0.8,
                  let first = clips.first(where: { $0.end > vs }), let last = clips.last(where: { $0.start < ve }) else { continue }
            let start = max(w.start, first.start, 0), end = min(w.end, last.end)
            guard let s = edl.outputTime(sourceIndex: 0, sourceTime: start),
                  let e = edl.outputTime(sourceIndex: 0, sourceTime: end) ?? edl.outputTime(sourceIndex: 0, sourceTime: end - 0.02) else { continue }
            times.append((s, max(s, e)))
        }
        times.sort { $0.0 < $1.0 }
        let duration = edl.duration
        let minutes = max(duration, 0.001) / 60
        let gaps = zip(times, times.dropFirst()).map { max(0, $1.0 - $0.1) }.sorted()
        let p90 = gaps.isEmpty ? 0 : gaps[min(gaps.count - 1, Int(Double(gaps.count) * 0.9))]
        return StyleStats(
            durationSec: duration,
            wordsPerMinute: Double(times.count) / minutes,
            cutsPerMinute: Double(autoZoom ? AutoZoom.switchTimes(for: edl).count : max(0, edl.clips.count - 1)) / minutes,
            firstWordSec: times.first?.0 ?? 0,
            pauseP90Sec: p90,
            longestPauseSec: gaps.last ?? 0,
            pausesOver0_5PerMinute: Double(gaps.filter { $0 > 0.5 }.count) / minutes
        )
    }
}

/// Target ranges from reference videos (`Benchmark/targets/*.json`).
public struct StyleTargets: Codable, Sendable {
    public struct Range: Codable, Sendable {
        public var low: Double
        public var high: Double
        public var median: Double
    }

    public var contentType: String
    public var videoCount: Int
    public var targets: [String: Range]
    public var provisional: Bool?

    /// Metrics an edit controls. Words per minute is shown but not graded: it mostly reflects how fast
    /// the speaker talks, and length and fillers depend on the footage.
    public static let graded = ["cutsPerMinute", "firstWordSec", "pauseP90Sec", "longestPauseSec", "pausesOver0_5PerMinute"]

    /// 1 inside the reference range, falling to 0 as the value moves a range-width (or more) outside it.
    public func match(_ stats: StyleStats) -> (score: Double, perMetric: [String: Double]) {
        var per: [String: Double] = [:]
        for key in Self.graded {
            guard let r = targets[key], let v = stats.value(key) else { continue }
            let scale = max(r.high - r.low, abs(r.median) * 0.25, 0.1)
            let distance = v < r.low ? r.low - v : (v > r.high ? v - r.high : 0)
            per[key] = max(0, 1 - distance / scale)
        }
        let score = per.isEmpty ? 0 : per.values.reduce(0, +) / Double(per.count)
        return (score, per)
    }
}
