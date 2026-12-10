import XCTest

final class CalendarMonthTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    func testNovember2026IsMondayFirstWithIsoWeeks() throws {
        let date = ISO8601DateFormatter().date(from: "2026-11-30T12:00:00Z")!
        let m = try XCTUnwrap(CalendarMonth(containing: date, timeZone: utc))
        XCTAssertEqual(m.title, "November 2026")
        XCTAssertEqual(m.weeks.count, 6)                    // Oct 26 ... Dec 6
        XCTAssertEqual(m.weeks[0].days.map(\.day), [26, 27, 28, 29, 30, 31, 1])
        XCTAssertEqual(m.weeks[0].days.map(\.inMonth), [false, false, false, false, false, false, true])
        XCTAssertEqual(m.weeks[0].isoWeek, 44)
        XCTAssertEqual(m.weeks[5].days.map(\.day), [30, 1, 2, 3, 4, 5, 6])
        XCTAssertTrue(m.weeks.allSatisfy { $0.days.count == 7 })
    }
    func testShiftAcrossYear() throws {
        let m = try XCTUnwrap(CalendarMonth(containing: ISO8601DateFormatter().date(from: "2026-12-15T00:00:00Z")!, timeZone: utc))
        let next = try XCTUnwrap(m.shifted(by: 1, timeZone: utc))
        XCTAssertEqual(next.title, "January 2027")
        XCTAssertEqual(try XCTUnwrap(next.shifted(by: -2, timeZone: utc)).title, "November 2026")
    }
}
