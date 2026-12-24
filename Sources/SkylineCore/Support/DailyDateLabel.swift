import Foundation

/// Weekday and calendar date for one daily-forecast row, in the city's time zone.
///
/// `day` is the existing forecast instant (`DailyForecast.date` / `WidgetSnapshot.Day.date`).
/// "Today" is that instant's civil date against `now` on a Gregorian calendar set to `timeZone`.
/// The date line includes the year only when the day's year differs from `now`'s year in that zone.
public struct DailyDateLabel: Equatable, Sendable {
    public var isToday: Bool
    /// "Today", or the localized short weekday.
    public var weekdayTitle: String
    /// Localized short date, with the year when it differs from `now`.
    public var dateLine: String
    /// One line for the dropdown, where a second line per row costs a row of height: "Today", or the weekday
    /// and the day of the month ("Thu 24"). The month and year are in `accessibility`.
    public var compactTitle: String
    /// Spoken date. "Today, " is prefixed when `isToday`. The year is included on the same rows as `dateLine`.
    public var accessibility: String

    /// Civil date of `day` against `now` in `timeZone`. A stale first row that is still yesterday is not today.
    public static func isToday(day: Date, now: Date, timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.isDate(day, inSameDayAs: now)
    }

    public static func label(day: Date, now: Date, timeZone: TimeZone, locale: Locale = .current) -> DailyDateLabel {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let isToday = isToday(day: day, now: now, timeZone: timeZone)
        let includeYear = calendar.component(.year, from: day) != calendar.component(.year, from: now)
        let weekdayTitle = isToday ? "Today" : DailyDateFormatter.string(day, template: "EEE", timeZone: timeZone, locale: locale)
        let dateLine = DailyDateFormatter.string(day, template: includeYear ? "yMMMd" : "MMMd", timeZone: timeZone, locale: locale)
        let spoken = DailyDateFormatter.string(day, template: includeYear ? "EEEEMMMMdy" : "EEEEMMMMd", timeZone: timeZone, locale: locale)
        // Weekday first in every locale: the "EEEd" template gives "24 Thu" in US English.
        let dayOfMonth = DailyDateFormatter.string(day, template: "d", timeZone: timeZone, locale: locale)
        return DailyDateLabel(
            isToday: isToday,
            weekdayTitle: weekdayTitle,
            dateLine: dateLine,
            compactTitle: isToday ? weekdayTitle : "\(weekdayTitle) \(dayOfMonth)",
            accessibility: isToday ? "Today, \(spoken)" : spoken)
    }
}

/// DateFormatter cache keyed by template, time zone identifier, and locale.
/// The lock covers lookup and formatting: DateFormatter is not thread-safe, and this helper is not main-actor isolated.
private enum DailyDateFormatter {
    private static let cache = Cache()

    static func string(_ date: Date, template: String, timeZone: TimeZone, locale: Locale) -> String {
        cache.string(from: date, template: template, timeZone: timeZone, locale: locale)
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var formatters: [String: DateFormatter] = [:]

        func string(from date: Date, template: String, timeZone: TimeZone, locale: Locale) -> String {
            let key = template + "|" + timeZone.identifier + "|" + locale.identifier
            lock.lock()
            defer { lock.unlock() }
            let formatter: DateFormatter
            if let cached = formatters[key] {
                formatter = cached
            } else {
                formatter = DateFormatter()
                // Locale and time zone must be set before the template, or the pattern is resolved for the process locale.
                formatter.locale = locale
                formatter.timeZone = timeZone
                formatter.setLocalizedDateFormatFromTemplate(template)
                formatters[key] = formatter
            }
            return formatter.string(from: date)
        }
    }
}
