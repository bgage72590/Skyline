import Foundation

/// The part of the forecast a question is about. `QuestionSketchParser` picks the hours or days to go with it.
public enum ForecastToolName: String, Sendable, Equatable, CaseIterable {
    case hourlyWindow
    case dailySummary
    case rainTiming
    case confidence
    case overnightLow
    case sky
    case wind
    case snowIce
    case humidity
    case daylight
    case uv
    /// Not one of the forecast topics.
    case unsupported
}

/// The forecast slice Ask Skyline is allowed to read. Built by the app for the selected location.
///
/// Skyline's own rules read all of it. The on-device model never sees any of it: it is shown the question and
/// nothing else (`AskReading`, `AskRisk`).
public struct ForecastGroundingSnapshot: Sendable {
    /// Another saved city, with the forecast the app already holds for it.
    public struct City: Sendable {
        public var name: String
        public var report: WeatherReport

        public init(name: String, report: WeatherReport) {
            self.name = name
            self.report = report
        }
    }

    public var report: WeatherReport
    public var units: DisplayUnits
    public var now: Date
    public var accuracy: AccuracyReport?
    /// What this city's station measured lately, for a question about the weather so far ("how cold was it this
    /// morning?"). Nil when there are no readings on this Mac, and then such a question is turned down as before.
    public var observed: ObservedWeather?
    /// The other saved cities, for a question across them ("which of my cities is warmest today?"). Forecasts the
    /// app has already loaded: nothing is fetched for a question.
    public var others: [City]

    public init(report: WeatherReport, units: DisplayUnits, now: Date, accuracy: AccuracyReport? = nil,
                observed: ObservedWeather? = nil, others: [City] = []) {
        self.report = report
        self.units = units
        self.now = now
        self.accuracy = accuracy
        self.observed = observed
        self.others = others
    }
}

/// What a city's official station measured over the last day or two, as far as this Mac has it: the readings the
/// "now" temperature is anchored to (`OfficialObservationFeed`) and the ones saved for checking forecasts
/// (`BenchmarkStore`). Ask Skyline answers questions about the weather so far from these, by rule.
public struct ObservedWeather: Sendable, Equatable {
    public struct Reading: Sendable, Equatable {
        public var time: Date
        public var temperatureC: Double?
        public var windKmh: Double?
        /// Rain or snow was falling at the station. Nil when the reading doesn't say either way.
        public var wet: Bool?
        /// Precipitation in the hour before the reading (mm), from the reports that carry it.
        public var precipMM: Double?

        public init(time: Date, temperatureC: Double? = nil, windKmh: Double? = nil, wet: Bool? = nil, precipMM: Double? = nil) {
            self.time = time
            self.temperatureC = temperatureC.flatMap { $0.isFinite ? $0 : nil }
            self.windKmh = windKmh.flatMap { $0.isFinite ? $0 : nil }
            self.wet = wet
            self.precipMM = precipMM.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
    }

    /// "KNYC".
    public var stationID: String?
    /// "New York City, Central Park".
    public var stationName: String?
    /// Oldest first, one per moment.
    public var readings: [Reading]

    public init(stationID: String?, stationName: String? = nil, readings: [Reading]) {
        func clean(_ text: String?) -> String? {
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        self.stationID = clean(stationID)
        self.stationName = clean(stationName)
        var seen = Set<Date>()
        self.readings = readings.sorted { $0.time < $1.time }.filter { seen.insert($0.time).inserted }
    }

    /// How an answer names where the numbers came from: "Central Park (KNYC)", "station KNYC".
    public var source: String {
        switch (stationName, stationID) {
        case let (name?, id?): "\(name) (\(id))"
        case let (name?, nil): name
        case let (nil, id?): "station \(id)"
        case (nil, nil): "the nearest official station"
        }
    }

    /// Both kinds of readings for one station, put together. Nil when there are none since `since`.
    ///
    /// - Parameters:
    ///   - official: today's temperatures from the feed behind the "now" reading.
    ///   - stored: the saved readings, which also carry wind and whether it was raining.
    ///   - station: the city's station, when it is known by name.
    /// A reading from any other station is left out, so one answer never mixes two.
    public static func merged(official: OfficialObservations?, stored: [StationObservation],
                              station: OfficialStation?, since: Date) -> ObservedWeather? {
        let id = station?.id ?? official?.stationID ?? stored.compactMap(\.stationID).last
        func isSame(_ other: String?) -> Bool {
            guard let id, let other else { return true }
            return id.caseInsensitiveCompare(other) == .orderedSame
        }
        var byTime: [Date: Reading] = [:]
        for o in stored where o.time >= since && isSame(o.stationID) {
            // An hourly report can leave its weather out and still carry the hour's rain.
            let measured = (o.precipLastHourMM ?? 0) >= ObservedHour.measurableMM
            byTime[o.time] = Reading(time: o.time, temperatureC: o.temperatureC, windKmh: o.windKmh,
                                     wet: o.weatherObserved ? (o.precipitating || measured) : (measured ? true : nil),
                                     precipMM: o.precipLastHourMM)
        }
        if let official, isSame(official.stationID) {
            for r in official.readings where r.time >= since {
                if byTime[r.time] == nil {
                    byTime[r.time] = Reading(time: r.time, temperatureC: r.temperatureC)
                } else if byTime[r.time]?.temperatureC == nil {
                    byTime[r.time]?.temperatureC = r.temperatureC
                }
            }
        }
        guard !byTime.isEmpty else { return nil }
        let named = station.flatMap { isSame($0.id) ? $0.name : nil }
        return ObservedWeather(stationID: id, stationName: named, readings: Array(byTime.values))
    }

    /// How far back Ask Skyline looks: yesterday and today.
    public static let lookBack: TimeInterval = 48 * 3600

    /// Whether a question could be about the weather so far, so the app only reads the saved readings when one is.
    /// Wide on purpose: the rules decide what is really asked (`ForecastReplies.observed`).
    public static func mayBeAsked(_ question: String) -> Bool {
        question.range(of: #"(?i)\b(was|were|did|has|have|had|earlier|yesterday|last night|overnight|so far|since|this morning|got|been|fell|fallen)\b"#,
                       options: .regularExpression) != nil
    }
}

public enum ForecastRainRules {
    /// An hour with this much rain is a wet one, whatever its chance.
    public static let amountMillimetres = 0.2
}

public enum ForecastGrounding {
    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    /// An hour on the clock: 9 is 9 AM, even on a day the clocks change, when it isn't nine hours after midnight.
    /// Hours past 23 run into the next day, so 30 is 6 AM, and -6 is 6 PM the day before.
    static func time(_ hour: Int, on day: Date, _ cal: Calendar) -> Date? {
        let clock = (hour % 24 + 24) % 24
        return cal.date(byAdding: .day, value: (hour - clock) / 24, to: day).flatMap { cal.date(bySettingHour: clock, minute: 0, second: 0, of: $0) }
    }
}

/// Hour and weekday labels with a fixed English clock, so an answer does not depend on the Mac's locale.
enum ForecastClock {
    static func hour(_ date: Date, _ timeZone: TimeZone) -> String {
        let parts = parts(date, timeZone)
        return "\(clockHour(parts.hour)) \(parts.hour < 12 ? "AM" : "PM")"
    }

    static func time(_ date: Date, _ timeZone: TimeZone) -> String {
        let parts = parts(date, timeZone)
        return String(format: "%d:%02d %@", clockHour(parts.hour), parts.minute, parts.hour < 12 ? "AM" : "PM")
    }

    static func weekdayLong(_ date: Date, _ timeZone: TimeZone) -> String {
        let symbols = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let index = ForecastGrounding.calendar(timeZone).component(.weekday, from: date) - 1
        guard symbols.indices.contains(index) else { return "that day" }
        return symbols[index]
    }

    private static func parts(_ date: Date, _ timeZone: TimeZone) -> (hour: Int, minute: Int) {
        let cal = ForecastGrounding.calendar(timeZone)
        return (cal.component(.hour, from: date), cal.component(.minute, from: date))
    }

    private static func clockHour(_ hour: Int) -> Int { hour % 12 == 0 ? 12 : hour % 12 }
}
