// easea-bench: grades the editor on the benchmark cases.
//
//   swift run -c release easea-bench Benchmark/cases \
//       [--plans Benchmark/plans/<set>]          grade saved Claude cut plans too
//       [--targets Benchmark/targets/x.json]     grade style against reference videos
//       [--summary file.md] [--json file.json] [--min-score 60]
import Foundation
import EaseaCore

let args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
guard let casesPath = args.first, !casesPath.hasPrefix("--") else {
    FileHandle.standardError.write(Data("usage: easea-bench <cases dir> [--plans dir] [--targets file] [--summary file] [--json file] [--min-score n]\n".utf8))
    exit(2)
}

let fm = FileManager.default
let casesURL = URL(fileURLWithPath: casesPath)
let names = (try fm.contentsOfDirectory(atPath: casesPath))
    .filter { $0.hasSuffix(".truth.json") }
    .map { String($0.dropLast(".truth.json".count)) }
    .sorted()

let decoder = JSONDecoder()
let snake = JSONDecoder()
snake.keyDecodingStrategy = .convertFromSnakeCase
// --targets a.json,b.json: style is graded against the first; the others are shown for comparison.
let allTargets: [StyleTargets] = try (option("--targets") ?? "").split(separator: ",").map {
    try decoder.decode(StyleTargets.self, from: Data(contentsOf: URL(fileURLWithPath: String($0))))
}
let targets = allTargets.first
// --plans a,b: grade each saved set of Claude cut plans.
let plansURLs = (option("--plans") ?? "").split(separator: ",").map { URL(fileURLWithPath: String($0)) }

struct EditorResult: Codable {
    var editor: String
    var scores: [CaseScore]
    var style: [String: StyleStats]
    var styleMatch: [String: Double]
    /// The clips each case's edit kept, for diagnosing misses.
    var edls: [String: EditDecisionList]
}

func run(editor: String, edit: (String, SourceAnalysis) throws -> EditDecisionList?) throws -> EditorResult? {
    var scores: [CaseScore] = [], style: [String: StyleStats] = [:], match: [String: Double] = [:]
    var edls: [String: EditDecisionList] = [:]
    for name in names {
        let source = try decoder.decode(SourceAnalysis.self, from: Data(contentsOf: casesURL.appendingPathComponent("\(name).json")))
        let truth = try decoder.decode(BenchmarkTruth.self, from: Data(contentsOf: casesURL.appendingPathComponent("\(name).truth.json")))
        guard let edl = try edit(name, source) else { continue }
        edls[name] = edl
        scores.append(Scorecard.score(name: name, source: source, truth: truth, edl: edl))
        let stats = StyleStats.measure(source: source, edl: edl)
        style[name] = stats
        if let targets { match[name] = targets.match(stats).score }
    }
    return scores.isEmpty ? nil : EditorResult(editor: editor, scores: scores, style: style, styleMatch: match, edls: edls)
}

var results: [EditorResult] = []
if let r = try run(editor: "On-device rules", edit: { _, source in AutoCutEngine().makeCut(sources: [source]).0 }) {
    results.append(r)
}
// The same rules without listening for repeated audio, to show what acoustic retake detection adds.
var wordsOnly = AutoCutEngine()
wordsOnly.listens = false
if let r = try run(editor: "On-device rules, words only", edit: { _, source in wordsOnly.makeCut(sources: [source]).0 }) {
    results.append(r)
}
for plansURL in plansURLs {
    let label = "Claude plans (\(plansURL.lastPathComponent))"
    if let r = try run(editor: label, edit: { name, source in
        let url = plansURL.appendingPathComponent("\(name).plan.json")
        guard fm.fileExists(atPath: url.path) else { return nil }
        let plan = try snake.decode(CutPlan.self, from: Data(contentsOf: url))
        let corrected = plan.applyingCorrections(to: [source])
        return AutoCutEngine().makeCut(sources: corrected, plan: plan).0
    }) { results.append(r) }
    // Hybrid: Claude's plan plus the on-device rules' retake/filler detection.
    if let r = try run(editor: "Claude + rules (\(plansURL.lastPathComponent))", edit: { name, source in
        let url = plansURL.appendingPathComponent("\(name).plan.json")
        guard fm.fileExists(atPath: url.path) else { return nil }
        let plan = try snake.decode(CutPlan.self, from: Data(contentsOf: url))
        let corrected = plan.applyingCorrections(to: [source])
        return AutoCutEngine().makeCut(sources: corrected, plan: plan, alsoRules: true).0
    }) { results.append(r) }
    if let r = try run(editor: "Claude + rules, words only (\(plansURL.lastPathComponent))", edit: { name, source in
        let url = plansURL.appendingPathComponent("\(name).plan.json")
        guard fm.fileExists(atPath: url.path) else { return nil }
        let plan = try snake.decode(CutPlan.self, from: Data(contentsOf: url))
        let corrected = plan.applyingCorrections(to: [source])
        return wordsOnly.makeCut(sources: corrected, plan: plan, alsoRules: true).0
    }) { results.append(r) }
}

func f1(_ x: Double) -> String { String(format: "%.1f", x) }
func average(_ r: EditorResult, _ k: (StyleStats) -> Double) -> Double {
    r.style.values.map(k).reduce(0, +) / Double(max(1, r.style.count))
}
func f2(_ x: Double) -> String { String(format: "%.2f", x) }
var md = "# Easea editing benchmark\n\n\(names.count) cases from real speech with known mistakes added. Scorecard v3: words and chops are judged on the voiced part of each word, and a chop needs sound at the cut.\n\n"
for r in results {
    md += Scorecard.markdown(r.scores, title: "Correctness: \(r.editor)") + "\n"
    md += "### Style: \(r.editor)\n\n| | Words/min | Cuts/min | First word | 90% of pauses under | Longest pause | Pauses >0.5s per min |\n|---|---|---|---|---|---|---|\n"
    md += "| This editor (average) | \(f1(average(r) { $0.wordsPerMinute })) | \(f1(average(r) { $0.cutsPerMinute })) | \(f2(average(r) { $0.firstWordSec }))s | \(f2(average(r) { $0.pauseP90Sec }))s | \(f2(average(r) { $0.longestPauseSec }))s | \(f1(average(r) { $0.pausesOver0_5PerMinute })) |\n"
    for (i, t) in allTargets.enumerated() {
        func range(_ k: String, _ unit: String = "") -> String { t.targets[k].map { "\(f2($0.low))–\(f2($0.high))\(unit)" } ?? "–" }
        md += "| \(i == 0 ? "Target" : "For comparison"): \(t.contentType) (\(t.videoCount) refs\(t.provisional == true ? ", provisional" : "")) | \(range("wordsPerMinute")) | \(range("cutsPerMinute")) | \(range("firstWordSec", "s")) | \(range("pauseP90Sec", "s")) | \(range("longestPauseSec", "s")) | \(range("pausesOver0_5PerMinute")) |\n"
    }
    if targets != nil {
        let m = r.styleMatch.values.reduce(0, +) / Double(max(1, r.styleMatch.count))
        md += "\n**Style match: \(f1(m * 100)) / 100**\n"
    }
    md += "\n"
}
print(md)
if let path = option("--summary") {
    let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    try (existing + md).write(toFile: path, atomically: true, encoding: .utf8)
}
if let path = option("--json") {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try enc.encode(results).write(to: URL(fileURLWithPath: path))
}
if let min = option("--min-score").flatMap(Double.init), let first = results.first {
    let overall = first.scores.map(\.overall).reduce(0, +) / Double(first.scores.count)
    if overall < min {
        FileHandle.standardError.write(Data("Score \(f1(overall)) is below the minimum \(f1(min)).\n".utf8))
        exit(1)
    }
}
