import Foundation

/// Pure date math behind the bar clock's calendar panel — a line-for-line port of stock
/// `shell/plugins/panels/clock/Model.js`. Months are 0-based and weekdays 0 = Sunday, as in the upstream script; everything is
/// civil (UTC) arithmetic so no time zone or DST rule can repeat or skip a day of the grid.
enum CalendarGrid {
    struct Cell: Equatable {
        var key: String
        var year: Int
        var month: Int
        var day: Int
        var weekday: Int
        var inMonth: Bool
        var weekend: Bool
        var today: Bool
    }
    struct Row: Equatable { var week: Int; var days: [Cell] }

    static let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    static let shortWeekdays = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
    static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    static let defaultLifeExpectancy = 90

    // MARK: civil days

    /// Days since 1970-01-01 for a civil date (month 0-based, any overflow rolls like `Date.UTC`).
    static func epochDay(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y0 = year + Int((Double(month) / 12).rounded(.down))
        let m = ((month % 12) + 12) % 12 + 1
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468 + (day - 1)
    }
    static func civil(fromEpochDay z0: Int) -> (year: Int, month: Int, day: Int) {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m - 1, d)
    }
    static func weekday(ofEpochDay z: Int) -> Int { ((z % 7) + 11) % 7 }   // 1970-01-01 was a Thursday (4)

    static func pad2(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
    static func dateKey(_ year: Int, _ month: Int, _ day: Int) -> String { "\(year)-\(pad2(month + 1))-\(pad2(day))" }

    // MARK: week start

    static func normalizedWeekStart(_ value: Int?, fallback: Int = 1) -> Int {
        let v = value ?? fallback
        return ((v % 7) + 7) % 7
    }
    /// Flips between the two conventions people switch between; anything else lands on Monday.
    static func toggledWeekStart(_ index: Int) -> Int { normalizedWeekStart(index) == 1 ? 0 : 1 }
    static func weekdayOrder(_ weekStart: Int) -> [Int] {
        let s = normalizedWeekStart(weekStart)
        return (0..<7).map { (s + $0) % 7 }
    }
    static func weekdayLabel(_ weekday: Int) -> String { shortWeekdays[((weekday % 7) + 7) % 7] }
    static func weekdayLongName(_ weekday: Int) -> String { weekdayNames[((weekday % 7) + 7) % 7].capitalized }

    // MARK: ISO week and year progress

    /// ISO-8601 week: the week that owns the Thursday of the date's Monday-based week.
    static func isoWeek(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let z = epochDay(year, month, day)
        let wd = weekday(ofEpochDay: z) == 0 ? 7 : weekday(ofEpochDay: z)
        let thursday = z + 4 - wd
        let ty = civil(fromEpochDay: thursday).year
        let yearStart = epochDay(ty, 0, 1)
        return Int((Double(thursday - yearStart + 1) / 7).rounded(.up))
    }
    static func dayOfYear(_ year: Int, _ month: Int, _ day: Int) -> Int { epochDay(year, month, day) - epochDay(year, 0, 1) + 1 }
    static func daysInYear(_ year: Int) -> Int { dayOfYear(year, 11, 31) }
    /// Whole days completed over days in the year: 1 January reads 0 %, 31 December ends just short of 100 %.
    static func yearProgress(_ year: Int, _ month: Int, _ day: Int) -> Double {
        let total = daysInYear(year)
        guard total > 0 else { return 0 }
        return max(0, min(1, Double(dayOfYear(year, month, day) - 1) / Double(total)))
    }
    static func yearProgressPercent(_ year: Int, _ month: Int, _ day: Int) -> Int { Int((yearProgress(year, month, day) * 100).rounded()) }

    // MARK: memento mori

    private static func digits(_ text: String, count: ClosedRange<Int>) -> Int? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard count.contains(t.count), t.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(t)
    }
    /// 0 = not set: blank, malformed, future or implausibly distant years all mean "no life bar".
    static func parseBirthYear(_ text: String, currentYear: Int) -> Int {
        guard let t = digits(text, count: 4...4), t <= currentYear, t >= currentYear - 120 else { return 0 }
        return t
    }
    static func ageFromBirthYear(_ birthYear: Int, currentYear: Int) -> Int {
        let born = parseBirthYear(String(birthYear), currentYear: currentYear)
        return born <= 0 ? 0 : currentYear - born
    }
    static func parseAge(_ text: String) -> Int {
        guard let y = digits(text, count: 1...9), y > 0, y <= 120 else { return 0 }
        return y
    }
    static func parseLifeExpectancy(_ text: String) -> Int {
        guard let y = digits(text, count: 1...9), y > 0, y <= 150 else { return defaultLifeExpectancy }
        return y
    }
    static func lifeProgress(age: Int, expectancy: Int) -> Double {
        let years = parseAge(String(age)), span = parseLifeExpectancy(String(expectancy))
        guard years > 0, span > 0 else { return 0 }
        return max(0, min(1, Double(years) / Double(span)))
    }
    static func lifeProgressPercent(age: Int, expectancy: Int) -> Int { Int((lifeProgress(age: age, expectancy: expectancy) * 100).rounded()) }

    // MARK: grid

    /// Always six rows of seven days, so the popup is the same height in every month. Rows are numbered by the ISO week that owns
    /// their Thursday (the definition itself for Monday starts, and the only stable answer for the others).
    static func monthGrid(year: Int, month: Int, weekStart: Int, todayKey: String) -> [Row] {
        let start = normalizedWeekStart(weekStart)
        let first = epochDay(year, month, 1)
        let leading = (weekday(ofEpochDay: first) - start + 7) % 7
        var cursor = first - leading
        var rows: [Row] = []
        for _ in 0..<6 {
            var days: [Cell] = []
            var anchor: Cell?
            for _ in 0..<7 {
                let c = civil(fromEpochDay: cursor), wd = weekday(ofEpochDay: cursor), key = dateKey(c.year, c.month, c.day)
                let cell = Cell(key: key, year: c.year, month: c.month, day: c.day, weekday: wd,
                                inMonth: c.month == month && c.year == year, weekend: wd == 0 || wd == 6, today: key == todayKey)
                if wd == 4 { anchor = cell }
                days.append(cell)
                cursor += 1
            }
            let a = anchor ?? days[0]
            rows.append(Row(week: isoWeek(a.year, a.month, a.day), days: days))
        }
        return rows
    }
    static func stepMonth(year: Int, month: Int, delta: Int) -> (year: Int, month: Int) {
        let total = year * 12 + month + delta
        let y = Int((Double(total) / 12).rounded(.down))
        return (y, total - y * 12)
    }
    static func monthYearTitle(year: Int, month: Int) -> String { "\(monthNames[((month % 12) + 12) % 12]) \(year)".uppercased() }
}
