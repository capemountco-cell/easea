import XCTest
@testable import EaseaCore

final class StillTrimmerTests: XCTestCase {
    /// 10 samples a second: `pattern` is a string of "m" (moving) and "s" (still), one per sample.
    private func motion(_ pattern: String) -> Motion {
        Motion(frameDuration: 0.1, values: pattern.map { $0 == "m" ? 8 : 0.1 })
    }

    func testShortensWaitsButKeepsAllMotion() {
        // title card 3 s, action 1 s, wait 4 s, action 1 s, end card 3 s
        let m = motion(String(repeating: "s", count: 30) + String(repeating: "m", count: 10) + String(repeating: "s", count: 40)
                       + String(repeating: "m", count: 10) + String(repeating: "s", count: 30))
        let ranges = StillTrimmer.keepRanges(m, hold: 1.0, cardHold: 2.0)
        let kept = ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        // 2 (title) + 1 + 1 (wait) + 1 + 2 (end card)
        XCTAssertEqual(kept, 7, accuracy: 0.11)
        for t in stride(from: 3.0, to: 4.0, by: 0.1) { XCTAssertTrue(ranges.contains { $0.contains(t) }, "motion at \(t) kept") }
        for t in stride(from: 8.0, to: 9.0, by: 0.1) { XCTAssertTrue(ranges.contains { $0.contains(t) }, "motion at \(t) kept") }
        XCTAssertEqual(ranges.last?.upperBound ?? 0, 12, accuracy: 0.01, "ends on the closing card")
        XCTAssertEqual(ranges.first?.lowerBound ?? 1, 0, accuracy: 0.01, "opens on the title card")
    }

    func testBriefStillsArePartOfTheAction() {
        let m = motion("mmmmsssmmmm")
        XCTAssertEqual(StillTrimmer.keepRanges(m, hold: 0.1).count, 1, "a 0.3 s still isn't a wait")
    }

    func testEngineTrimsSilentFootage() {
        let m = motion(String(repeating: "m", count: 10) + String(repeating: "s", count: 50) + String(repeating: "m", count: 10))
        let source = SourceAnalysis(duration: 7, words: [], loudness: Loudness(frameDuration: 0.01, decibels: Array(repeating: -70, count: 700)))
        var withMotion = source
        withMotion.motion = m
        let edl = AutoCutEngine().makeCut(sources: [withMotion]).0
        XCTAssertLessThan(edl.duration, 4.5, "the 5 s wait is shortened")
        XCTAssertGreaterThan(edl.duration, 2.4, "both moving parts stay")
        // Without speech or motion data, silent footage falls back to loudness as before (nothing loud: nothing kept).
        XCTAssertEqual(AutoCutEngine().makeCut(sources: [source]).0.clips.count, 0)
    }

    func testSmallActionsAreNotFrozen() {
        // A cursor moving changes a few pixels per 10,000: still motion, never trimmed.
        let m = Motion(frameDuration: 0.1, values: Array(repeating: 0, count: 10) + Array(repeating: 3, count: 40) + Array(repeating: 0, count: 10))
        let kept = StillTrimmer.keepRanges(m, hold: 0.5).reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        XCTAssertGreaterThanOrEqual(kept, 4.0, "the 4 s of cursor movement stays")
    }

    func testSpeechTakesPriorityOverMotion() {
        var source = SourceAnalysis(duration: 3, words: [Word(text: "hello", start: 0.5, end: 0.9), Word(text: "there", start: 1.0, end: 1.4)])
        source.motion = motion(String(repeating: "s", count: 30))
        let edl = AutoCutEngine().makeCut(sources: [source]).0
        XCTAssertNotNil(edl.outputTime(sourceIndex: 0, sourceTime: 0.7), "speech is edited as speech")
    }
}
