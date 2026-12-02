import XCTest
@testable import EaseaCore

final class LibrarySearchTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.firstWeekday = 1; return c }()
    // Wednesday, Nov 26 2026, noon UTC.
    let now = Date(timeIntervalSince1970: 1_795_694_400)

    func testWordsAndDates() {
        let q = LibraryQuery.parse("hydration drink last week", now: now, calendar: cal)
        XCTAssertEqual(q.phrase, "hydration drink")
        XCTAssertNotNil(q.dates)
        XCTAssertEqual(q.dates!.duration, 7 * 86_400, accuracy: 1)
        XCTAssertLessThan(q.dates!.end, now)
    }

    func testLengths() {
        XCTAssertEqual(LibraryQuery.parse("under 1 min", now: now, calendar: cal).maxDuration, 60)
        XCTAssertEqual(LibraryQuery.parse("over 30 sec", now: now, calendar: cal).minDuration, 30)
        XCTAssertEqual(LibraryQuery.parse("short", now: now, calendar: cal).maxDuration, 60)
        XCTAssertTrue(LibraryQuery.parse("under 1 min", now: now, calendar: cal).phrase.isEmpty)
    }

    func testTodayAndMonth() {
        let today = LibraryQuery.parse("today", now: now, calendar: cal)
        XCTAssertEqual(today.datesLabel, "Today")
        XCTAssertTrue(today.dates!.contains(now))
        let oct = LibraryQuery.parse("october unboxing", now: now, calendar: cal)
        XCTAssertEqual(oct.datesLabel, "October")
        XCTAssertEqual(oct.phrase, "unboxing")
    }

    func testFindsWhatWasSaid() {
        let words = "okay so this is the best hydration drinks I've tried all year".split(separator: " ").enumerated()
            .map { Word(text: String($1), start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3) }
        let q = LibraryQuery.parse("said hydration drink", now: now, calendar: cal)
        XCTAssertEqual(q.phrase, "hydration drink")
        let i = q.firstMatch(in: words)
        XCTAssertEqual(i, 6)
        let s = q.snippet(in: words, at: i!)
        XCTAssertEqual(s.hit, "hydration drinks")
        XCTAssertEqual(s.before, "this is the best")
        XCTAssertNil(LibraryQuery.parse("protein bar", now: now, calendar: cal).firstMatch(in: words))
    }
}
