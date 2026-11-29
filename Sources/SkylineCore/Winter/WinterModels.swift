import Foundation

/// Gregorian, `en_US_POSIX`, location-zone dates. The factory may carry a device locale, a Buddhist
/// calendar, and a device zone; day strings ignore all three (A15).
public struct WinterCalendarFactory: Sendable, Equatable {
    public var localeIdentifier: String
    public var calendarIdentifier: Calendar.Identifier
    public var deviceTimeZone: TimeZone

    public init(localeIdentifier: String = "en_US_POSIX",
                calendarIdentifier: Calendar.Identifier = .gregorian,
                deviceTimeZone: TimeZone = TimeZone(secondsFromGMT: 0)!) {
        self.localeIdentifier = localeIdentifier
        self.calendarIdentifier = calendarIdentifier
        self.deviceTimeZone = deviceTimeZone
    }

    /// Calendar used for winter day strings. Always Gregorian + en_US_POSIX + the location zone.
    public func locationCalendar(_ timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        cal.timeZone = timeZone
        return cal
    }
}

public enum WinterDates {
    public static func calendar(_ timeZone: TimeZone, factory: WinterCalendarFactory = WinterCalendarFactory()) -> Calendar {
        factory.locationCalendar(timeZone)
    }

    public static func dayString(_ date: Date, timeZone: TimeZone, factory: WinterCalendarFactory = WinterCalendarFactory()) -> String {
        let c = calendar(timeZone, factory: factory).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func startOfDay(_ date: Date, timeZone: TimeZone, factory: WinterCalendarFactory = WinterCalendarFactory()) -> Date {
        calendar(timeZone, factory: factory).startOfDay(for: date)
    }

    /// `YYYY-MM-DD` at local midnight in `timeZone`. Nil when the string is not a real civil day.
    public static func startOfDay(_ ymd: String, timeZone: TimeZone, factory: WinterCalendarFactory = WinterCalendarFactory()) -> Date? {
        let parts = ymd.split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        let cal = calendar(timeZone, factory: factory)
        var dc = DateComponents()
        dc.year = y
        dc.month = m
        dc.day = d
        dc.hour = 0
        dc.minute = 0
        dc.second = 0
        return cal.date(from: dc)
    }

    /// `YYYY-MM-DD` shifted by whole local days. Nil when `ymd` is not a civil day.
    public static func dayByAdding(_ days: Int, to ymd: String, timeZone: TimeZone,
                                  factory: WinterCalendarFactory = WinterCalendarFactory()) -> String? {
        guard let start = startOfDay(ymd, timeZone: timeZone, factory: factory) else { return nil }
        let cal = calendar(timeZone, factory: factory)
        guard let next = cal.date(byAdding: .day, value: days, to: start) else { return nil }
        return dayString(next, timeZone: timeZone, factory: factory)
    }

    /// Local calendar days from `issued` to `day` (the day's start). Negative when the day is in the past.
    public static func lead(from issued: Date, toDayStart day: Date, timeZone: TimeZone,
                            factory: WinterCalendarFactory = WinterCalendarFactory()) -> Int {
        let cal = calendar(timeZone, factory: factory)
        let start = cal.startOfDay(for: issued)
        return cal.dateComponents([.day], from: start, to: cal.startOfDay(for: day)).day ?? 0
    }

    /// Hours of the target local day already past at `issued`. 0 before the day, the civil length
    /// (23, 24, or 25) once the day is over. Unix difference from local midnight, so a DST jump is
    /// the real elapsed time and not a composed clock hour (A6).
    public static func hoursElapsed(issued: Date, day: String, timeZone: TimeZone,
                                   factory: WinterCalendarFactory = WinterCalendarFactory()) -> Double {
        guard let start = startOfDay(day, timeZone: timeZone, factory: factory) else { return 0 }
        let cal = calendar(timeZone, factory: factory)
        guard let next = cal.date(byAdding: .day, value: 1, to: start) else { return 0 }
        let elapsed = issued.timeIntervalSince(start) / 3600
        if elapsed <= 0 { return 0 }
        let length = next.timeIntervalSince(start) / 3600
        return min(elapsed, length)
    }

    /// Local calendar day of the hour that ended at `hourEnding` (Open-Meteo snowfall at t covers (t−1h, t]).
    public static func dayOfHourEnding(_ hourEnding: Date, timeZone: TimeZone,
                                      factory: WinterCalendarFactory = WinterCalendarFactory()) -> String {
        dayString(hourEnding.addingTimeInterval(-3600), timeZone: timeZone, factory: factory)
    }

    /// Proleptic Gregorian day count. Consecutive `YYYY-MM-DD` strings differ by 1; a missing day does not.
    public static func rataDie(_ ymd: String) -> Int? {
        let parts = ymd.split(separator: "-")
        guard parts.count == 3, let y0 = Int(parts[0]), let m0 = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        var y = y0
        let m = m0
        if m <= 2 { y -= 1 }
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /// End of the clock hour containing `date` (exact hours stay put). Observation and type buckets use this.
    public static func hourEnding(_ date: Date) -> Date {
        let t = date.timeIntervalSince1970
        let rem = t.truncatingRemainder(dividingBy: 3600)
        if rem == 0 { return Date(timeIntervalSince1970: t) }
        return Date(timeIntervalSince1970: t + (3600 - rem))
    }
}

/// One character of a precip-type string. Precedence when several apply: z > p > m > s > r > n.
public enum PrecipKind: String, Codable, Sendable, CaseIterable, Equatable {
    case none = "n"
    case rain = "r"
    case snow = "s"
    case mix = "m"
    case freezing = "z"
    case sleet = "p"

    public var character: Character { Character(rawValue) }

    public static func parse(_ character: Character) -> PrecipKind? {
        PrecipKind(rawValue: String(character))
    }

    /// Highest-precedence kind. Snow and rain together, with neither z nor p, is mix.
    public static func worst<S: Sequence>(_ kinds: S) -> PrecipKind where S.Element == PrecipKind {
        let set = Set(kinds)
        if set.contains(.freezing) { return .freezing }
        if set.contains(.sleet) { return .sleet }
        if set.contains(.mix) || (set.contains(.snow) && set.contains(.rain)) { return .mix }
        if set.contains(.snow) { return .snow }
        if set.contains(.rain) { return .rain }
        return .none
    }
}

public enum WinterFiles {
    public static let daily = "winter-daily.jsonl"
    public static let hourly = "winter-hourly.jsonl"
    public static let obsDaily = "winter-obs-daily.jsonl"
    public static let obsHourly = "winter-obs-hourly.jsonl"
    public static let scorecardJSON = "winter-scorecard.json"
    public static let scorecardText = "winter-scorecard.txt"
    public static let all = [daily, hourly, obsDaily, obsHourly, scorecardJSON, scorecardText]
}

/// Bumped on every reset, including the sync-won path, before files are deleted (A9).
public final class WinterGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    public init() {}

    public func current() -> Int {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    @discardableResult
    public func bump() -> Int {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }
}

/// What the forecast path hands the detached collector. No file I/O, no `/points` call (A19).
public struct WinterSnapshot: Sendable, Equatable {
    public var key: String
    public var timeZoneIdentifier: String
    public var issuedAt: Date
    public var gate: Bool
    /// True when `-SkylineWinterGateOverride YES` was on the launch arguments (A7).
    public var qa: Bool
    public var coordinate: Coordinate
    /// Already-fetched `forecastGridData`, and only when its host is `api.weather.gov`.
    public var forecastGridData: URL?
    public var isUSA: Bool
    public var measurementEnabled: Bool
    public var days: [WinterDayCandidate]
    /// 48 hour-ending model precip kinds, `n`/`r`/`s`/`m`.
    public var modelKinds: String

    public init(key: String, timeZoneIdentifier: String, issuedAt: Date, gate: Bool, qa: Bool,
                coordinate: Coordinate, forecastGridData: URL?, isUSA: Bool, measurementEnabled: Bool,
                days: [WinterDayCandidate], modelKinds: String) {
        self.key = key
        self.timeZoneIdentifier = timeZoneIdentifier
        self.issuedAt = issuedAt
        self.gate = gate
        self.qa = qa
        self.coordinate = coordinate
        self.forecastGridData = forecastGridData
        self.isUSA = isUSA
        self.measurementEnabled = measurementEnabled
        self.days = days
        self.modelKinds = modelKinds
    }
}

public struct WinterDayCandidate: Sendable, Equatable {
    public var day: String
    public var lead: Int
    /// Legacy blended snowfall (cm). Nil when the daily total itself was nil.
    public var old7: Double?
    public var nbm: Double?
    public var kuchera: Double?
    /// Column max including blended 2 m T. Measurement only; never displayed (D1).
    public var kucheraSfc: Double?
    public var mix: Double?
    /// Centimetres actually shown (`mix` when it was applied, otherwise the legacy total).
    public var shown: Double?
    public var validHours: Int?
    public var applied: Bool

    public init(day: String, lead: Int, old7: Double?, nbm: Double?, kuchera: Double?, kucheraSfc: Double?,
                mix: Double?, shown: Double?, validHours: Int?, applied: Bool) {
        self.day = day
        self.lead = lead
        self.old7 = old7
        self.nbm = nbm
        self.kuchera = kuchera
        self.kucheraSfc = kucheraSfc
        self.mix = mix
        self.shown = shown
        self.validHours = validHours
        self.applied = applied
    }
}

/// Station the scorecard may score against. Nil from the accessor means skip observations this round (A4).
public struct WinterStationRef: Sendable, Equatable {
    public var id: String
    public var distanceKm: Double?

    public init(id: String, distanceKm: Double? = nil) {
        self.id = id
        self.distanceKm = distanceKm
    }
}
