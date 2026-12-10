import XCTest

final class CalendarGridTests: XCTestCase {
    func testIsoWeekMatchesModelJsAnchors() {
        XCTAssertEqual(CalendarGrid.isoWeek(2026, 11, 1), 49)      // 1 Dec 2026 is a Tuesday in week 49
        XCTAssertEqual(CalendarGrid.isoWeek(2026, 0, 1), 1)
        XCTAssertEqual(CalendarGrid.isoWeek(2021, 0, 1), 53)       // Friday belongs to the previous ISO year
        XCTAssertEqual(CalendarGrid.isoWeek(2024, 11, 30), 1)      // Monday 30 Dec 2024 is week 1 of 2025
        XCTAssertEqual(CalendarGrid.isoWeek(2020, 11, 31), 53)
    }
    func testCivilRoundTripAndWeekday() {
        XCTAssertEqual(CalendarGrid.weekday(ofEpochDay: CalendarGrid.epochDay(1970, 0, 1)), 4)
        XCTAssertEqual(CalendarGrid.weekday(ofEpochDay: CalendarGrid.epochDay(2026, 11, 1)), 2)   // Tuesday
        for z in stride(from: -800, to: 30000, by: 37) {
            let c = CalendarGrid.civil(fromEpochDay: z)
            XCTAssertEqual(CalendarGrid.epochDay(c.year, c.month, c.day), z)
        }
    }
    func testYearProgress() {
        XCTAssertEqual(CalendarGrid.yearProgressPercent(2026, 0, 1), 0)
        XCTAssertEqual(CalendarGrid.dayOfYear(2026, 11, 1), 335)
        XCTAssertEqual(CalendarGrid.yearProgressPercent(2026, 11, 1), 92)    // 334 / 365
        XCTAssertEqual(CalendarGrid.daysInYear(2028), 366)
        XCTAssertLessThan(CalendarGrid.yearProgress(2026, 11, 31), 1)
    }
    func testWeekStartToggleAndOrder() {
        XCTAssertEqual(CalendarGrid.toggledWeekStart(1), 0)
        XCTAssertEqual(CalendarGrid.toggledWeekStart(0), 1)
        XCTAssertEqual(CalendarGrid.toggledWeekStart(6), 1)
        XCTAssertEqual(CalendarGrid.weekdayOrder(1), [1, 2, 3, 4, 5, 6, 0])
        XCTAssertEqual(CalendarGrid.weekdayOrder(0).map(CalendarGrid.weekdayLabel), ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"])
    }
    func testGridIsAlwaysSixRowsAndNumbersMondayWeeks() {
        for (y, m) in [(2026, 1), (2026, 11), (2027, 0), (2024, 1), (2021, 2)] {
            for ws in [0, 1] {
                let g = CalendarGrid.monthGrid(year: y, month: m, weekStart: ws, todayKey: "")
                XCTAssertEqual(g.count, 6)
                XCTAssertTrue(g.allSatisfy { $0.days.count == 7 })
                XCTAssertEqual(g[0].days[0].weekday, ws)
            }
        }
        let dec = CalendarGrid.monthGrid(year: 2026, month: 11, weekStart: 1, todayKey: "2026-12-01")
        XCTAssertEqual(dec.map(\.week), [49, 50, 51, 52, 53, 1])
        XCTAssertEqual(dec[0].days.map(\.day), [30, 1, 2, 3, 4, 5, 6])
        XCTAssertEqual(dec[0].days.map(\.inMonth), [false, true, true, true, true, true, true])
        XCTAssertEqual(dec[0].days.filter(\.today).map(\.day), [1])
        XCTAssertEqual(dec[5].days.map(\.day), [4, 5, 6, 7, 8, 9, 10])
        XCTAssertEqual(dec[0].days.filter(\.weekend).map(\.day), [5, 6])
    }
    func testSundayStartNumbersRowsByTheirThursday() {
        let g = CalendarGrid.monthGrid(year: 2026, month: 11, weekStart: 0, todayKey: "")
        XCTAssertEqual(g[0].days.map(\.day), [29, 30, 1, 2, 3, 4, 5])
        XCTAssertEqual(g[0].week, 49)
    }
    func testStepMonthWrapsYears() {
        XCTAssertTrue(CalendarGrid.stepMonth(year: 2026, month: 11, delta: 1) == (2027, 0))
        XCTAssertTrue(CalendarGrid.stepMonth(year: 2026, month: 0, delta: -1) == (2025, 11))
        XCTAssertTrue(CalendarGrid.stepMonth(year: 2026, month: 5, delta: -12) == (2025, 5))
        XCTAssertEqual(CalendarGrid.monthYearTitle(year: 2026, month: 11), "DECEMBER 2026")
    }
    func testMementoMoriParsing() {
        XCTAssertEqual(CalendarGrid.parseBirthYear("1979", currentYear: 2026), 1979)
        XCTAssertEqual(CalendarGrid.parseBirthYear(" 1979 ", currentYear: 2026), 1979)
        for bad in ["", "79", "2027", "1890", "abcd", "19790"] { XCTAssertEqual(CalendarGrid.parseBirthYear(bad, currentYear: 2026), 0, bad) }
        XCTAssertEqual(CalendarGrid.ageFromBirthYear(1979, currentYear: 2026), 47)
        XCTAssertEqual(CalendarGrid.ageFromBirthYear(0, currentYear: 2026), 0)
        XCTAssertEqual(CalendarGrid.parseLifeExpectancy(""), 90)
        XCTAssertEqual(CalendarGrid.parseLifeExpectancy("0"), 90)
        XCTAssertEqual(CalendarGrid.parseLifeExpectancy("151"), 90)
        XCTAssertEqual(CalendarGrid.parseLifeExpectancy("80"), 80)
        XCTAssertEqual(CalendarGrid.lifeProgressPercent(age: 45, expectancy: 90), 50)
        XCTAssertEqual(CalendarGrid.lifeProgressPercent(age: 0, expectancy: 90), 0)
        XCTAssertEqual(CalendarGrid.lifeProgress(age: 120, expectancy: 90), 1)
    }
}
