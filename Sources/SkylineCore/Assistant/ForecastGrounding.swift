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
public struct ForecastGroundingSnapshot: Sendable {
    public var report: WeatherReport
    public var units: DisplayUnits
    public var now: Date
    public var accuracy: AccuracyReport?

    public init(report: WeatherReport, units: DisplayUnits, now: Date, accuracy: AccuracyReport? = nil) {
        self.report = report
        self.units = units
        self.now = now
        self.accuracy = accuracy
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
