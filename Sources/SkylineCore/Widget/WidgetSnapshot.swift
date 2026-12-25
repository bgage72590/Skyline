import Foundation

/// What the desktop / Notification Center widgets show (T22): a small, self-contained copy of the
/// menu-bar city's latest report, written by the app and read by the sandboxed widget extension, which
/// has no network access of its own. Temperatures stay in °C; the widget formats with `units`.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public static let version = 1
    public static let fileName = "widget-snapshot.json"
    /// Under the real home directory (the widget's sandbox has a read-only exception for exactly this).
    public static var relativeDirectory: String {
        SkylineIdentity.widgetRelativeDirectory(identity: SkylineIdentity.bundleID)
    }

    public struct Hour: Codable, Equatable, Sendable {
        public var time: Date
        public var temperature: Double
        public var weatherCode: Int
        public var isDay: Bool
        public var precipitationProbability: Double?
    }
    public struct Day: Codable, Equatable, Sendable {
        public var date: Date
        public var weatherCode: Int
        public var high: Double
        public var low: Double
        public var precipitationProbability: Double?
        public var snowfallSum: Double?
        public var winterKind: String? = nil
        public var iceMm: Double? = nil
        public var includesSnow: Bool? = nil
        public var iceFromNow: Bool? = nil
        /// Set when hours were classified and the kind is nil, so a code 66 day can say "Rain".
        public var winterAnalysed: Bool? = nil

        public var winterDisplay: WinterDayDisplay? {
            guard let winterKind, let kind = WinterDayKind(rawValue: winterKind) else { return nil }
            return WinterDayDisplay(kind: kind, iceMm: iceMm, wetHours: 0,
                                   includesSnow: includesSnow == true, iceFromNow: iceFromNow == true)
        }
    }

    public var version = WidgetSnapshot.version
    public var writtenAt: Date
    /// When the weather data itself was fetched (an offline fallback can be older than `writtenAt`).
    public var dataTime: Date
    public var locationName: String
    public var timeZoneIdentifier: String
    public var temperature: Double
    public var weatherCode: Int
    public var isDay: Bool
    public var high: Double?
    public var low: Double?
    public var hours: [Hour]
    /// `WeatherReport.namesHoursByStart`. Missing in older snapshots.
    public var namesHoursByStart: Bool? = nil
    public var days: [Day]
    public var minutely: [MinutelyPrecipitation]
    /// "Tornado Warning" etc., most severe active alert (Moderate and up).
    public var alert: String?
    /// When it ends. The widget draws two hours ahead, and an ended warning can't stay up. Missing in older snapshots.
    public var alertEnds: Date? = nil
    public var storm: WinterStormTotal? = nil
    public var units: DisplayUnits

    public var timeZone: TimeZone { TimeZone(identifier: timeZoneIdentifier) ?? .current }
    public var condition: WeatherCondition { WeatherCondition(wmoCode: weatherCode) }

    /// Older than this, the widget says how old its data is.
    public static let staleAfter: TimeInterval = 2 * 3600

    public init(report: WeatherReport, locationName: String, units: DisplayUnits, now: Date = Date()) {
        writtenAt = now
        // A live blend is stamped when the report was assembled. A fallback or saved pair uses the
        // shown source's time, so a stale Open-Meteo stand-in does not look freshly downloaded.
        let liveBlend = (report.forecastMode == nil || report.forecastMode == .blend) && !report.isOfflineFallback
        dataTime = liveBlend ? report.fetchedAt : report.freshnessDate
        self.locationName = locationName
        timeZoneIdentifier = report.timeZoneIdentifier
        temperature = report.current.temperature
        weatherCode = report.current.weatherCode
        isDay = report.current.isDay
        let today = report.today(at: now)
        high = today?.high
        low = today?.low
        // A day's worth, so a widget the app hasn't refreshed for a while still has hours to show (QA batch 6 W2).
        // `strip` picks the one under way.
        hours = report.upcomingHours(from: now, count: 26).map {
            Hour(time: $0.time, temperature: $0.temperature, weatherCode: $0.weatherCode, isDay: $0.isDay,
                 precipitationProbability: $0.precipitationProbability)
        }
        namesHoursByStart = report.namesHoursByStart
        days = report.upcomingDays(from: now).prefix(5).map {
            Day(date: $0.date, weatherCode: $0.weatherCode, high: $0.high, low: $0.low,
                precipitationProbability: $0.precipitationProbability, snowfallSum: $0.snowfallSum,
                winterKind: $0.winter?.kind.rawValue, iceMm: $0.winter?.iceMm,
                includesSnow: $0.winter?.includesSnow == true ? true : nil,
                iceFromNow: $0.winter?.iceFromNow == true ? true : nil,
                winterAnalysed: $0.winterAnalysed)
        }
        let horizon = now.addingTimeInterval(2.5 * 3600)
        minutely = report.minutely.filter { $0.time > now.addingTimeInterval(-900) && $0.time <= horizon }
        let worst = report.activeAlerts(at: now).filter { $0.severity >= .moderate && !$0.isCancellation }.max(by: { $0.severity < $1.severity })
        alert = worst?.event
        alertEnds = worst?.endTime
        storm = report.winterStorm
        self.units = units
    }

    public func isStale(at now: Date) -> Bool { now.timeIntervalSince(dataTime) > Self.staleAfter }

    /// The same 15-minute line the app shows ("Rain starting in about 20 min"), at `now`, or a calm default when
    /// no rain is due. The default speaks for as far as the 15-minute forecast still reaches at `now` and no further
    /// (`RainTiming.nowcastWindow`): it said "2 hours" of 8 quarters that end 90 to 105 minutes out, and went on
    /// saying it as the snapshot aged.
    public func rainLine(at now: Date) -> String {
        let code = Nowcast.wetCode(current: weatherCode, hours: hours.map { ($0.time, $0.weatherCode) },
                                   temperature: temperature, now: now)
        if let s = RainTiming.nowcastLine(minutely, now: now, temperature: temperature, kind: Nowcast.kind(code)) { return s }
        guard minutely.contains(where: { $0.time > now }) else { return "" }
        return "No \(RainTiming.word(temperatures: [temperature])) in the next \(RainTiming.nowcastWindow(minutely, now: now))"
    }

    /// The warning, while it's still in effect.
    public func alert(at now: Date) -> String? { alertEnds.map { $0 <= now } == true ? nil : alert }

    /// Hours named less than an hour ago or later, like the app's `upcomingHours`. The first is the hour under way
    /// from a backup source, and the one that just ended from the blend.
    public func hours(from now: Date, count: Int) -> [Hour] {
        Array(hours.filter { $0.time > now.addingTimeInterval(-3600) }.prefix(count))
    }

    /// The hourly strip, "Now" first. Like the app's, "Now" is the current conditions, not the hour that just
    /// ended. Once they're an hour old, the forecast for the hour under way knows better.
    public func strip(from now: Date, count: Int) -> [Hour] {
        let ahead = hours.filter { $0.time > now }
        guard var first = namesHoursByStart == true ? hours(from: now, count: 1).first : ahead.first else { return [] }
        first.time = now
        if now.timeIntervalSince(dataTime) < 3600 {
            first = Hour(time: now, temperature: temperature, weatherCode: weatherCode, isDay: isDay)
        }
        return [first] + ahead.prefix(count - 1)
    }

    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = timeZone; return c }

    /// Days from the city's current date on: after midnight a snapshot from yesterday rolls forward
    /// instead of calling yesterday "Today" (QA batch 6 W2).
    public func days(from now: Date) -> [Day] {
        let today = calendar.startOfDay(for: now)
        return days.filter { calendar.startOfDay(for: $0.date) >= today }
    }

    /// "Today", "Tomorrow" or nil (use the weekday), by date in the city's zone, not by position.
    public func dayLabel(_ day: Day, now: Date) -> String? {
        let c = calendar
        let diff = c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: day.date)).day ?? 99
        return diff == 0 ? "Today" : diff == 1 ? "Tomorrow" : nil
    }

    /// Today's high/low at `now`: the snapshot's own while it's still the same date, else that date's row.
    public func highLow(at now: Date) -> (high: Double, low: Double)? {
        if calendar.isDate(now, inSameDayAs: dataTime) || calendar.isDate(now, inSameDayAs: writtenAt),
           let high, let low { return (high, low) }
        guard let d = days(from: now).first, calendar.isDate(d.date, inSameDayAs: now) else { return nil }
        return (d.high, d.low)
    }

    /// Timeline entries: now, then every 15 min for 2 h, so "starting in about 20 min" counts down
    /// without waking the app.
    /// One more the moment a warning ends.
    public static func entryDates(from now: Date, alertEnds: Date? = nil) -> [Date] {
        let quarter = (now.timeIntervalSince1970 / 900).rounded(.down) * 900
        let dates = [now] + (1...8).map { Date(timeIntervalSince1970: quarter + Double($0) * 900) }
        guard let alertEnds, let last = dates.last, alertEnds > now, alertEnds < last, !dates.contains(alertEnds) else { return dates }
        return (dates + [alertEnds]).sorted()
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    /// nil for a missing, unreadable or newer-format file (the widget then shows its placeholder).
    public static func decode(_ data: Data) -> WidgetSnapshot? {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        guard let s = try? d.decode(WidgetSnapshot.self, from: data), s.version <= version else { return nil }
        return s
    }

    public static func fileURL(home: URL) -> URL {
        home.appendingPathComponent(relativeDirectory, isDirectory: true).appendingPathComponent(fileName)
    }
}

/// What "quit" means where (Brian, Oct 13): ⌘Q and closing the window only close the window, and Skyline
/// stays in the menu bar; the dropdown's "Quit Skyline", the app menu's "Quit Skyline Completely", the
/// Dock's Quit and logout/restart really exit.
public enum QuitPolicy {
    public enum Source: Sendable { case commandQ, closeButton, menuBarQuit, quitCompletely, dockOrSystem }
    public enum Action: Equatable, Sendable { case closeWindow, terminate }

    public static func action(for source: Source) -> Action {
        switch source {
        case .commandQ, .closeButton: .closeWindow
        case .menuBarQuit, .quitCompletely, .dockOrSystem: .terminate
        }
    }
}
