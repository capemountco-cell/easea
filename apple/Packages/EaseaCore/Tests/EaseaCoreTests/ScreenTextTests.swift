import XCTest
@testable import EaseaCore

final class ScreenTextTests: XCTestCase {
    private func obs(_ t: Double, _ text: String, x: Double = 0.2, y: Double = 0.1, h: Double = 0.03,
                     confidence: Double = 0.98, noise: Double = 2) -> ScreenTextObservation {
        ScreenTextObservation(time: t, text: text, x: x, y: y, width: 0.6, height: h, confidence: confidence,
                              backgroundNoise: noise, ink: [0.06, 0.07, 0.07], background: [0.93, 0.95, 0.94], inkCoverage: 0.25)
    }

    func testCaptionBecomesOnePlainBlock() {
        let o = stride(from: 0.0, through: 3.0, by: 0.5).map { obs($0, "Mark one email as spam") }
        let blocks = ScreenTextTracker.track(o, step: 0.5)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0].text, "Mark one email as spam")
        XCTAssertEqual(blocks[0].start, 0, accuracy: 0.01)
        XCTAssertEqual(blocks[0].end, 3.5, accuracy: 0.01)
        XCTAssertFalse(blocks[0].custom)
        XCTAssertTrue(blocks[0].bold)
    }

    func testCaptionChangeStartsANewBlock() {
        let o = stride(from: 0.0, through: 2.0, by: 0.5).map { obs($0, "Mark one email as spam") }
            + stride(from: 2.5, through: 4.5, by: 0.5).map { obs($0, "Promos wait in Noise") }
        let blocks = ScreenTextTracker.track(o, step: 0.5)
        XCTAssertEqual(blocks.map(\.text), ["Mark one email as spam", "Promos wait in Noise"])
        XCTAssertEqual(blocks[0].end, blocks[1].start, accuracy: 0.01)
    }

    func testRecognizerTyposStayOneBlock() {
        let o = [obs(0, "Mark one email as spam"), obs(0.5, "Mark one emaiI as spam"), obs(1, "Mark one email as spam"), obs(1.5, "Mark one email as spam")]
        let blocks = ScreenTextTracker.track(o, step: 0.5)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0].text, "Mark one email as spam", "most common spelling wins")
    }

    func testCustomTypographyIsLeftAlone() {
        // Decorative lettering reads poorly.
        let fancy = stride(from: 0.0, through: 2.0, by: 0.5).map { obs($0, "Summer Sale", confidence: 0.55) }
        XCTAssertTrue(ScreenTextTracker.track(fancy, step: 0.5)[0].custom)
        // Animated text grows or moves.
        let animated = stride(from: 0.0, through: 2.0, by: 0.5).map { obs($0, "Big News", y: 0.1 + $0 * 0.02, h: 0.03 + $0 * 0.01) }
        XCTAssertTrue(ScreenTextTracker.track(animated, step: 0.5)[0].custom)
        // Text over busy footage can't be covered cleanly.
        let busy = stride(from: 0.0, through: 2.0, by: 0.5).map { obs($0, "Hello", noise: 30) }
        XCTAssertTrue(ScreenTextTracker.track(busy, step: 0.5)[0].custom)
    }

    func testFlickersAreIgnored() {
        XCTAssertTrue(ScreenTextTracker.track([obs(0, "Loading")], step: 0.5).isEmpty)
    }

    func testLayoutFollowsTheEdit() {
        let block = ScreenTextBlock(text: "Hi", x: 0, y: 0, width: 0.5, height: 0.1, start: 1, end: 5,
                                    ink: [0, 0, 0], background: [1, 1, 1], bold: false, custom: false)
        let edl = EditDecisionList(clips: [Clip(sourceIndex: 0, start: 0, end: 2), Clip(sourceIndex: 0, start: 4, end: 6)])
        let placed = ScreenTextTracker.layout([block], sourceIndex: 0, on: edl)
        XCTAssertEqual(placed.count, 2)
        XCTAssertEqual(placed[0].start, 1, accuracy: 1e-9); XCTAssertEqual(placed[0].end, 2, accuracy: 1e-9)
        XCTAssertEqual(placed[1].start, 2, accuracy: 1e-9); XCTAssertEqual(placed[1].end, 3, accuracy: 1e-9)
    }
}
