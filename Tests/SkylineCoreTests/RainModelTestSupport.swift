import Foundation
import XCTest
@testable import SkylineCore

/// A made-up Open-Meteo reply for the rain tests: a column a model, a row an hour, on the hour from `start`.
/// Nothing in it is a real forecast.
struct SyntheticReply {
    /// A UTC midnight.
    static let midnight = Date(timeIntervalSince1970: 1_791_676_800)

    let start: Date
    let hours: Int
    let place: Coordinate
    var current: OpenMeteoResponse.Current?
    var minutely: [String: [Double?]]?
    private var hourly: [String: [Double?]] = [:]
    private var daily: [String: [Double?]] = [:]

    init(start: Date = SyntheticReply.midnight, hours: Int, at place: Coordinate) {
        self.start = start
        self.hours = hours
        self.place = place
        hourly["time"] = (0..<hours).map { start.timeIntervalSince1970 + Double($0) * 3600 }
    }

    /// The time of row `hour`.
    func time(_ hour: Int) -> Date { start.addingTimeInterval(Double(hour) * 3600) }

    /// A model with a temperature in every hour (without one it has no data) and the rain columns given.
    mutating func add(_ model: ForecastModel, temperature: Double = 12, chance: [Double?]? = nil,
                      amount: [Double?]? = nil, code: [Double?]? = nil) {
        set("temperature_2m", model, Array(repeating: temperature, count: hours))
        if let chance { set("precipitation_probability", model, chance) }
        if let amount { set("precipitation", model, amount) }
        if let code { set("weather_code", model, code) }
    }

    mutating func set(_ variable: String, _ model: ForecastModel, _ column: [Double?]) {
        hourly["\(variable)_\(model.rawValue)"] = column
    }

    /// One daily row for each whole UTC day from `start`, the same high, low and icon for every model.
    mutating func addDays(_ count: Int, models: [ForecastModel], high: Double = 15, low: Double = 9, code: Double = 2) {
        daily["time"] = (0..<count).map { start.timeIntervalSince1970 + Double($0) * 86400 }
        for model in models {
            setDaily("temperature_2m_max", model, Array(repeating: high, count: count))
            setDaily("temperature_2m_min", model, Array(repeating: low, count: count))
        }
        setDaily("weather_code", .bestMatch, Array(repeating: code, count: count))
    }

    mutating func setDaily(_ variable: String, _ model: ForecastModel, _ column: [Double?]) {
        daily["\(variable)_\(model.rawValue)"] = column
    }

    var response: OpenMeteoResponse {
        OpenMeteoResponse(latitude: place.latitude, longitude: place.longitude, timezone: "UTC", utcOffsetSeconds: 0,
                          current: current, hourly: hourly, daily: daily.isEmpty ? nil : daily, minutely15: minutely)
    }
}

/// Serves one Open-Meteo reply as the two requests the service makes for it. Everything else is a 404,
/// so a test with this client has no National Weather Service forecast and no saved fixture behind it.
final class SyntheticOpenMeteoHTTP: HTTPClient, @unchecked Sendable {
    private let reply: OpenMeteoResponse

    init(_ reply: OpenMeteoResponse) { self.reply = reply }

    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        guard url.host?.lowercased() == "api.open-meteo.com" else { throw HTTPError.status(404, url) }
        let halves = reply.splitPairHalves()
        let text = url.absoluteString
        let isB = text.contains("minutely_15") || text.contains("current=")
            || (text.contains("models=best_match") && !text.contains("models=best_match,"))
        return try OpenMeteoResponse.encode(isB ? halves.b : halves.a)
    }
}

enum RainTestPlace {
    static let newYork = Coordinate(latitude: 40.71, longitude: -74.01)
    static let denver = Coordinate(latitude: 39.74, longitude: -104.99)
    static let anchorage = Coordinate(latitude: 61.22, longitude: -149.90)
    static let fairbanks = Coordinate(latitude: 64.84, longitude: -147.72)
    static let honolulu = Coordinate(latitude: 21.31, longitude: -157.86)
    static let london = Coordinate(latitude: 51.51, longitude: -0.13)
    static let paris = Coordinate(latitude: 48.86, longitude: 2.35)
}

/// One checked forecast: the sources' rain chances (and amounts) for an hour, and what the station then saw.
func rainRecord(loc: String = "61.2200,-149.9000", valid: Date, lead: Double,
                chances: [VerificationSource: Double] = [:], amounts: [VerificationSource: Double] = [:],
                temperature: Double? = nil, wet: Bool?, measuredMM: Double? = nil) -> VerifiedRecord {
    var f: [String: SourceValues] = [:]
    for source in Set(chances.keys).union(amounts.keys) {
        f[source.rawValue] = SourceValues(t: temperature, pop: chances[source], p: amounts[source])
    }
    return VerifiedRecord(ForecastRecord(loc: loc, issued: valid.addingTimeInterval(-lead * 3600), valid: valid, f: f),
                          ObservedHour(t: temperature, wet: wet, p: measuredMM))
}
