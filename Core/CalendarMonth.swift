import Foundation

/// Month grid behind the bar clock's calendar popup (stock `shell/plugins/panels/clock`): Monday-first weeks, each led by
/// its ISO week number, with days of the neighbouring months filling the first and last row.
struct CalendarMonth: Equatable {
    struct Day: Equatable { var date: Date; var day: Int; var inMonth: Bool }
    struct Week: Equatable { var isoWeek: Int; var days: [Day] }

    var year: Int
    var month: Int
    var weeks: [Week]

    static func calendar(timeZone: TimeZone = .autoupdatingCurrent) -> Calendar {
        var c = Calendar(identifier: .iso8601)
        c.timeZone = timeZone
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }

    init?(containing date: Date, timeZone: TimeZone = .autoupdatingCurrent) {
        let cal = Self.calendar(timeZone: timeZone)
        let parts = cal.dateComponents([.year, .month], from: date)
        guard let year = parts.year, let month = parts.month, let first = cal.date(from: DateComponents(year: year, month: month, day: 1)),
              let days = cal.range(of: .day, in: .month, for: first) else { return nil }
        self.year = year; self.month = month
        let lead = (cal.component(.weekday, from: first) + 5) % 7   // Monday = 0
        let total = Int((Double(lead + days.count) / 7).rounded(.up)) * 7
        var all: [Day] = []
        for offset in 0..<total {
            guard let d = cal.date(byAdding: .day, value: offset - lead, to: first) else { return nil }
            all.append(Day(date: d, day: cal.component(.day, from: d), inMonth: cal.component(.month, from: d) == month))
        }
        weeks = stride(from: 0, to: all.count, by: 7).map { i in
            let row = Array(all[i..<i + 7])
            return Week(isoWeek: cal.component(.weekOfYear, from: row[0].date), days: row)
        }
    }

    func shifted(by months: Int, timeZone: TimeZone = .autoupdatingCurrent) -> CalendarMonth? {
        let cal = Self.calendar(timeZone: timeZone)
        guard let first = cal.date(from: DateComponents(year: year, month: month, day: 1)),
              let moved = cal.date(byAdding: .month, value: months, to: first) else { return nil }
        return CalendarMonth(containing: moved, timeZone: timeZone)
    }
    var title: String {
        let names = ["January","February","March","April","May","June","July","August","September","October","November","December"]
        return "\(names[month - 1]) \(year)"
    }
}
