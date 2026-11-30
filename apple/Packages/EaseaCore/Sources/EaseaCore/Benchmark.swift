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
    /// Good words still in the edit (cutting real content is the worst mistake).
    public var contentKept: Double
    /// Share of false starts / earlier takes removed.
    public var retakesRemoved: Double
    /// Share of um/uh removed.
    public var fillersRemoved: Double
    /// Share of excess dead air removed (pauses up to 0.4 s are fine).
    public var deadAirRemoved: Double
    /// Share of cut points that don't slice through a word.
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
    static let allowedPause = 0.4

    /// Seconds of [start, end] that survive in the edit (single-source cases).
    static func kept(_ start: Double, _ end: Double, in clips: [Clip]) -> Double {
        clips.reduce(0) { $0 + max(0, min(end, $1.end) - max(start, $1.start)) }
    }

    public static func score(name: String, source: SourceAnalysis, truth: BenchmarkTruth, edl: EditDecisionList) -> CaseScore {
        let clips = edl.clips.filter { $0.sourceIndex == 0 }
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
            let dur = max(0.01, w.end - w.start)
            if kept(w.start, w.end, in: clips) / dur >= 0.8 { keptGood += 1 } else { lost.append(w.text) }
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

        // 5. Cut points inside a word (more than 30 ms in) are audible chops.
        var boundaries: [Double] = []
        for c in clips {
            if c.start > 0.05 { boundaries.append(c.start) }
            if c.end < source.duration - 0.05 { boundaries.append(c.end) }
        }
        let chops = boundaries.filter { t in source.words.contains { t > $0.start + 0.03 && t < $0.end - 0.03 } }.count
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
