import Foundation

/// A column of the hourly card: "Now", an hour ahead, or a sunrise or sunset between two of them.
public enum HourlyColumn: Identifiable, Hashable, Sendable {
    case now(HourlyForecast)
    case hour(HourlyForecast)
    case sunrise(Date)
    case sunset(Date)

    public var time: Date {
        switch self {
        case .now(let hour), .hour(let hour): hour.time
        case .sunrise(let time), .sunset(let time): time
        }
    }

    public var id: String {
        switch self {
        case .now: "now"
        case .hour: "h\(time.timeIntervalSince1970)"
        case .sunrise: "r\(time.timeIntervalSince1970)"
        case .sunset: "s\(time.timeIntervalSince1970)"
        }
    }
}

extension WeatherReport {
    /// The hourly card, from "Now" through the next `hours` hours. "Now" is the current conditions with the chance
    /// for the hour under way; the hour that just ended has no column.
    public func hourlyColumns(at now: Date, hours: Int = 24) -> [HourlyColumn] {
        let ahead = hourly.filter { $0.time > now }.prefix(hours)
        let underWay = hourUnderWay(at: now)
        guard underWay != nil || !ahead.isEmpty else { return [] }
        let current = HourlyForecast(time: now, temperature: current.temperature,
                                     precipitationProbability: underWay?.precipitationProbability,
                                     weatherCode: current.weatherCode, isDay: current.isDay)
        let end = ahead.last?.time ?? now
        let sun = daily.flatMap { [$0.sunrise.map(HourlyColumn.sunrise), $0.sunset.map(HourlyColumn.sunset)] }
            .compactMap { $0 }
            .filter { $0.time > now && $0.time < end }
        return [.now(current)] + (ahead.map(HourlyColumn.hour) + sun).sorted { $0.time < $1.time }
    }
}
