import XCTest
@testable import EaseaCore

/// Builds words from a script; each word lasts 0.3 s with 0.1 s between words.
/// A "|" in the script inserts a long pause (new phrase).
private func words(_ script: String, startingAt t0: Double = 0, pause: Double = 1.5) -> [Word] {
    var t = t0
    var result: [Word] = []
    for token in script.split(separator: " ") {
        if token == "|" { t += pause; continue }
        result.append(Word(text: String(token), start: t, end: t + 0.3))
        t += 0.4
    }
    return result
}

final class AutoCutEngineTests: XCTestCase {
    func testKeepsLastTakeOfRepeatedLine() {
        let w = words("hey guys today I | hey guys today I want to show you this | it is great")
        let source = SourceAnalysis(duration: (w.last?.end ?? 0) + 1, words: w)
        let (edl, report) = AutoCutEngine().makeCut(sources: [source])

        let kept = keptText(edl, [source])
        XCTAssertEqual(kept, "hey guys today I want to show you this it is great")
        XCTAssertEqual(report.retakesRemoved, 1)
        XCTAssertLessThan(report.finalDuration, report.footageDuration)
    }

    func testRemovesRestartInsidePhrase() {
        let w = words("so today I'm so today I'm going to show you")
        let source = SourceAnalysis(duration: 6, words: w)
        let (edl, _) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(keptText(edl, [source]), "so today I'm going to show you")
    }

    func testDropsFillers() {
        let w = words("this um product uh rocks")
        let source = SourceAnalysis(duration: 3, words: w)
        let (edl, report) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(keptText(edl, [source]), "this product rocks")
        XCTAssertEqual(report.fillersRemoved, 2)
    }

    func testDistinctLinesAreKept() {
        let w = words("first I mix it | then I drink it | it tastes great")
        let source = SourceAnalysis(duration: 10, words: w)
        let (edl, _) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(keptText(edl, [source]), "first I mix it then I drink it it tastes great")
    }

    func testLongPausesAreCut() {
        let w = words("one two | three four", pause: 3)
        let source = SourceAnalysis(duration: 6, words: w)
        let (edl, report) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(edl.clips.count, 2)
        XCTAssertLessThan(edl.duration, 2.5)
        XCTAssertGreaterThanOrEqual(report.trimCount, 2)
    }

    func testRetakeAcrossSessionSegments() {
        // User paused recording, then re-did the line in a second segment.
        let a = SourceAnalysis(duration: 3, words: words("check out this new"))
        let b = SourceAnalysis(duration: 4, words: words("check out this new drink mix"))
        let (edl, _) = AutoCutEngine().makeCut(sources: [a, b])
        XCTAssertTrue(edl.clips.allSatisfy { $0.sourceIndex == 1 })
    }

    func testSilentSourceFallsBackToLoudness() {
        var db = [Float](repeating: -60, count: 300)
        for i in 100..<200 { db[i] = -10 }
        let source = SourceAnalysis(duration: 3, words: [], loudness: Loudness(frameDuration: 0.01, decibels: db))
        let (edl, _) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(edl.clips.count, 1)
        let pad = CutOptions().padding
        XCTAssertEqual(edl.clips[0].start, 1.0 - pad, accuracy: 0.02)
        XCTAssertEqual(edl.clips[0].end, 2.0 + pad, accuracy: 0.02)
    }

    func testTimelineEditing() {
        var edl = EditDecisionList(clips: [Clip(sourceIndex: 0, start: 0, end: 4), Clip(sourceIndex: 0, start: 6, end: 8)])
        XCTAssertTrue(edl.split(at: 1))
        XCTAssertEqual(edl.clips.map(\.duration), [1, 3, 2])
        edl.move(clipID: edl.clips[2].id, by: -2)
        XCTAssertEqual(edl.clips.map(\.start), [6, 0, 1])
        edl.delete(clipID: edl.clips[0].id)
        XCTAssertEqual(edl.duration, 4)
        edl.trim(clipID: edl.clips[0].id, start: -1, sourceDuration: 8)
        XCTAssertEqual(edl.clips[0].start, 0)
    }

    func testCaptionsFollowEdit() {
        let w = words("hello there friends | goodbye now")
        let source = SourceAnalysis(duration: 5, words: w)
        let captions = CaptionBuilder.build(sources: [source], maxWords: 3)
        XCTAssertEqual(captions.map(\.text), ["hello there friends", "goodbye now"])

        // Keep only the second phrase: its caption should start at output time ~0.
        let edl = EditDecisionList(clips: [Clip(sourceIndex: 0, start: captions[1].start, end: captions[1].end)])
        let timed = CaptionBuilder.layout(captions, on: edl)
        XCTAssertEqual(timed.count, 1)
        XCTAssertEqual(timed[0].text, "goodbye now")
        XCTAssertEqual(timed[0].start, 0, accuracy: 0.001)
    }

    func testKeepsDeliberateRepetition() {
        // Parallel phrasing is a style choice, not a restart.
        let w = words("it is part of the exchange part of the smiles part of the yum")
        let source = SourceAnalysis(duration: 6, words: w)
        let (edl, _) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(keptText(edl, [source]), "it is part of the exchange part of the smiles part of the yum")
    }

    func testRetakeWhenRecognizerDropsFirstWord() {
        let w = words("I went to the table and looked at everything | went to the table and looked at everything and smiled")
        let source = SourceAnalysis(duration: 10, words: w)
        let (edl, report) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(keptText(edl, [source]), "went to the table and looked at everything and smiled")
        XCTAssertEqual(report.retakesRemoved, 1)
    }

    func testRetakeThatRunsIntoNextLine() {
        // The redo is split over two lines; the abandoned take matches them joined.
        let w = words("now we are after that time came for cake | now we are after that. | That time came for cake and tea")
        let source = SourceAnalysis(duration: 12, words: w)
        let (edl, _) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(keptText(edl, [source]), "now we are after that. That time came for cake and tea")
    }

    func testCutsKeepBreathingRoom() {
        let w = words("one two | three four", pause: 3)
        var db = [Float](repeating: -70, count: 600)
        for word in w { for i in Int(word.start * 100)..<Int(word.end * 100) { db[i] = -10 } }
        let source = SourceAnalysis(duration: 6, words: w, loudness: Loudness(frameDuration: 0.01, decibels: db))
        let (edl, _) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(edl.clips.count, 2)
        // Silence is kept either side of the cut instead of being trimmed to nothing.
        XCTAssertGreaterThanOrEqual(edl.clips[0].end - w[1].end, CutOptions().breath - 0.02)
    }

    func testAutoZoomRhythm() {
        let edl = EditDecisionList(clips: [Clip(sourceIndex: 0, start: 0, end: 1.5), Clip(sourceIndex: 0, start: 3, end: 9)])
        let times = AutoZoom.switchTimes(for: edl)
        // A switch at the jump cut (1.5) plus switches inside the 6 s shot, none more than 2.4 s apart.
        XCTAssertEqual(times.first ?? -1, 1.5, accuracy: 0.001)
        let shots = zip([0.0] + times, times + [edl.duration]).map { $1 - $0 }
        XCTAssertTrue(shots.allSatisfy { $0 <= 2.4 + 0.001 }, "\(shots)")
        XCTAssertTrue(AutoZoom.isZoomed(at: 2, switches: times))
        XCTAssertFalse(AutoZoom.isZoomed(at: 1, switches: times))
    }

    func testRetakeAtTheEndOfALongerLine() {
        let w = words("you just do not feel hungry but I have been trying to get her to eat. | But I have been trying to get her to eat making her tea")
        let source = SourceAnalysis(duration: (w.last?.end ?? 0) + 1, words: w)
        let (edl, _) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(keptText(edl, [source]), "you just do not feel hungry But I have been trying to get her to eat making her tea")
    }

    func testRestartAcrossADash() {
        let w = words("anyway lots of us - anyway lots of us good students")
        let source = SourceAnalysis(duration: 6, words: w)
        let (edl, _) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(keptText(edl, [source]), "anyway lots of us good students")
    }

    func testPartialWordFalseStart() {
        let w = words("G rock. | rock. | G rockin around town doing stuff")
        let source = SourceAnalysis(duration: 9, words: w)
        let (edl, _) = AutoCutEngine().makeCut(sources: [source])
        XCTAssertEqual(keptText(edl, [source]), "G rockin around town doing stuff")
    }

    func testRetakeCutNeverRemovesUnrepeatedWords() {
        // The editor marked 0-9 as a retake, but words 5-9 are never said again: they're content.
        let w = words("I went to the store and bought fresh bread | I went to the store yesterday")
        let source = SourceAnalysis(duration: 9, words: w)
        let plan = CutPlan(cuts: [CutPlan.Cut(source: 0, firstWord: 0, lastWord: 8, reason: "retake")])
        let (edl, _) = AutoCutEngine().makeCut(sources: [source], plan: plan)
        XCTAssertEqual(keptText(edl, [source]), "and bought fresh bread I went to the store yesterday")
    }

    func testRetakeCutsNeverRemoveEveryCopy() {
        // The editor marked both takes of the line as retakes. One must survive: the later take.
        let w = words("keep a small passage of peace | keep a small passage of peace | the end")
        let source = SourceAnalysis(duration: 9, words: w)
        let plan = CutPlan(cuts: [CutPlan.Cut(source: 0, firstWord: 0, lastWord: 5, reason: "retake"),
                                  CutPlan.Cut(source: 0, firstWord: 6, lastWord: 11, reason: "retake")])
        let (edl, _) = AutoCutEngine().makeCut(sources: [source], plan: plan)
        XCTAssertEqual(keptText(edl, [source]), "keep a small passage of peace the end")
    }

    func testTrimsSilenceHiddenInsideWordTimings() {
        // The recognizer stretched "about" over a 1 s pause before it.
        var w = words("plus about this")
        w[1].start = w[0].end
        w[1].end = w[0].end + 1.3
        w[2].start = w[1].end + 0.1; w[2].end = w[2].start + 0.3
        var db = [Float](repeating: -60, count: 400)
        for (i, word) in w.enumerated() {
            let voicedStart = i == 1 ? word.end - 0.3 : word.start
            for f in Int(voicedStart * 100)..<Int(word.end * 100) { db[f] = -10 }
        }
        let source = SourceAnalysis(duration: 4, words: w, loudness: Loudness(frameDuration: 0.01, decibels: db))
        let (edl, _) = AutoCutEngine().makeCut(sources: [source], plan: CutPlan(cuts: []))
        // Most of the hidden 1 s pause is gone.
        XCTAssertLessThan(edl.duration, w[2].end - w[0].start - 0.5)
    }

    func testHybridAddsRuleRetakesToPlan() {
        // Claude missed the retake; the rules catch it when combined.
        let w = words("hey guys today I | hey guys today I want to show you this")
        let source = SourceAnalysis(duration: 8, words: w)
        let (edl, _) = AutoCutEngine().makeCut(sources: [source], plan: CutPlan(cuts: []), alsoRules: true)
        XCTAssertEqual(keptText(edl, [source]), "hey guys today I want to show you this")
    }

    func testAppliesClaudePlan() {
        // Claude decided: drop the first take (words 0-3) and the filler "um" (word 8).
        let w = words("hey guys today I | hey guys today I um want this")
        let source = SourceAnalysis(duration: 9, words: w)
        let plan = CutPlan(cuts: [
            CutPlan.Cut(source: 0, firstWord: 0, lastWord: 3, reason: "retake"),
            CutPlan.Cut(source: 0, firstWord: 8, lastWord: 8, reason: "filler"),
        ], summary: "Kept the second take.")
        let (edl, report) = AutoCutEngine().makeCut(sources: [source], plan: plan)
        XCTAssertEqual(keptText(edl, [source]), "hey guys today I want this")
        XCTAssertEqual(report.retakesRemoved, 1)
        XCTAssertEqual(report.fillersRemoved, 1)
        XCTAssertEqual(report.ramblingRemoved, 0)
        XCTAssertEqual(report.summary, "Kept the second take.")
    }

    func testPlanIgnoresOutOfRangeCutsAndAppliesCorrections() {
        let source = SourceAnalysis(duration: 3, words: words("try brain tree today"))
        let plan = CutPlan(cuts: [CutPlan.Cut(source: 2, firstWord: 0, lastWord: 5, reason: "rambling")],
                           corrections: [CutPlan.Correction(source: 0, word: 1, text: "BrainTree")])
        let corrected = plan.applyingCorrections(to: [source])
        XCTAssertEqual(corrected[0].words[1].text, "BrainTree")
        let (edl, _) = AutoCutEngine().makeCut(sources: corrected, plan: plan)
        XCTAssertEqual(edl.clips.count, 1)
    }

    private func keptText(_ edl: EditDecisionList, _ sources: [SourceAnalysis]) -> String {
        edl.clips.flatMap { clip in
            sources[clip.sourceIndex].words.filter { $0.start >= clip.start - 0.001 && $0.end <= clip.end + 0.001 }.map(\.text)
        }.joined(separator: " ")
    }
}
