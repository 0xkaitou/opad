import Foundation

/// The lock screen's clock, as Hyprlock draws it on Omarchy: the time (`HH:mm`, as the bar shows it) large over the
/// weekday and date.
enum LockClock {
    struct Metrics: Equatable { let timeSize: CGFloat; let dateSize: CGFloat; let topInset: CGFloat }
    /// Large over a lone field; smaller and higher over the touch keypad, so it always clears the keypad's top
    /// (the field and keypad stand 403 pt tall, centred, on screens from 744 pt).
    static func metrics(keypad: Bool) -> Metrics {
        keypad ? Metrics(timeSize: 48, dateSize: 15, topInset: 32) : Metrics(timeSize: 96, dateSize: 20, topInset: 96)
    }

    static func time(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        formatter("HH:mm", timeZone).string(from: date)
    }

    static func date(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        formatter("EEEE, d MMMM", timeZone).string(from: date)
    }

    private static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}
