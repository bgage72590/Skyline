import Foundation

/// The big number and the words beside it on a detail tile or panel, and the panel's sentence. A value the
/// source in use doesn't give reads "--" and "Unavailable": a 0 there is a forecast of its own ("UV 0", "0%").
public struct DetailReadout: Equatable, Sendable {
    public var value: String
    public var detail: String

    static let unavailable = DetailReadout(value: "--", detail: "Unavailable")

    // MARK: Tiles

    /// "7" and "High", now (the tile) or at the day's peak (the panel).
    public static func uv(_ index: Double?) -> DetailReadout {
        guard let index else { return unavailable }
        return DetailReadout(value: whole(index), detail: UVScale.category(index))
    }

    public static func humidity(_ current: CurrentConditions, units: DisplayUnits) -> DetailReadout {
        guard let humidity = current.humidity else { return unavailable }
        return DetailReadout(value: percent(humidity),
                             detail: current.dewPoint.map { "The dew point is \(units.temperatureString($0)) right now." } ?? "")
    }

    /// The next 24 hours' total, from the hour under way on, and the best line there is about it: the 15-minute
    /// forecast, today's chance, or what the hours say.
    public static func precipitationAhead(_ report: WeatherReport, now: Date, units: DisplayUnits,
                                          hourLabel: (Date) -> String) -> DetailReadout {
        let amounts = report.remainingHours(at: now).prefix(24).compactMap(\.precipitation)
        let line = report.nowcastSummary(at: now)
            ?? report.today(at: now)?.precipitationProbability.map { "\(percent($0)) chance today" }
            ?? RainTiming.text(report, now: now, hourLabel: hourLabel)
        return DetailReadout(value: units.precipitationString(amounts.isEmpty ? nil : amounts.reduce(0, +)),
                             detail: line.map { $0 + "." } ?? unavailable.detail)
    }

    // MARK: Panels

    public static func humidity(on day: DailyForecast, in report: WeatherReport) -> DetailReadout {
        average(day.hours(from: report.hourly, timeZone: report.timeZone).compactMap(\.humidity), text: percent)
    }

    public static func wind(on day: DailyForecast, units: DisplayUnits) -> DetailReadout {
        let details = [day.windGustMax.map { "Gusts \(units.speedString($0))" },
                       day.windDirectionDominant.map { Compass.abbreviation($0) }].compactMap { $0 }
        return DetailReadout(value: units.speedString(day.windSpeedMax),
                             detail: details.isEmpty ? unavailable.detail : details.joined(separator: " · "))
    }

    public static func precipitation(on day: DailyForecast, units: DisplayUnits) -> DetailReadout {
        DetailReadout(value: units.precipitationString(day.precipitationSum),
                      detail: day.precipitationProbability.map { "\(percent($0)) chance" } ?? "Chance unavailable")
    }

    /// Today's is the pressure now, like the tile's; the day's first hour would be midnight's. Another day has
    /// no "now", so it gets its average.
    public static func pressure(on day: DailyForecast, in report: WeatherReport, now: Date, units: DisplayUnits) -> DetailReadout {
        guard day.date == report.today(at: now)?.date else {
            return average(day.hours(from: report.hourly, timeZone: report.timeZone).compactMap(\.pressure), text: units.pressureString)
        }
        return report.pressure(at: now).map { DetailReadout(value: units.pressureString($0), detail: "Now") } ?? unavailable
    }

    public static func uvSentence(_ day: DailyForecast) -> String {
        guard let peak = day.uvIndexMax else { return "UV isn’t in this forecast." }
        return "UV index peaks at \(whole(peak)) (\(UVScale.category(peak))). Use sun protection when it is 3 or higher."
    }

    public static func windSentence(_ day: DailyForecast, units: DisplayUnits) -> String {
        guard let speed = day.windSpeedMax else { return "Wind isn’t in this forecast." }
        let direction = day.windDirectionDominant.map { " from the \(Compass.abbreviation($0))" } ?? ""
        let gusts = day.windGustMax.map { ", with gusts to \(units.speedString($0))" } ?? ""
        return "Winds up to \(units.speedString(speed))\(direction)\(gusts)."
    }

    public static func precipitationSentence(_ day: DailyForecast, units: DisplayUnits) -> String {
        let amount = day.precipitationSum.map { "\(units.precipitationString($0)) expected" }
        guard let chance = day.precipitationProbability else {
            return (amount.map { $0 + ". " } ?? "") + "The chance of precipitation isn’t in this forecast."
        }
        return "\(percent(chance)) chance of precipitation\(amount.map { ", " + $0 } ?? ""). The chart shows the hourly chance."
    }

    // MARK: Text

    private static func average(_ values: [Double], text: (Double) -> String) -> DetailReadout {
        guard !values.isEmpty else { return unavailable }
        return DetailReadout(value: text(values.reduce(0, +) / Double(values.count)), detail: "Average")
    }

    private static func whole(_ value: Double) -> String { "\(Int(value.rounded()))" }
    private static func percent(_ value: Double) -> String { whole(value) + "%" }
}
