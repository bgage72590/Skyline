import Foundation
import XCTest
@testable import SkylineCore

/// A value the source in use doesn't have reads as missing, never as a real 0, and the rain card never says "No rain
/// expected" without a chance or an amount to go by (review section 4). A 0 that a source does report still shows.
final class MissingValuesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_791_725_400) // 9:30 AM in New York, 3:30 PM in Paris, Oct 11 2026
    private let paris = WeatherLocation(name: "Paris", country: "France", coordinate: Coordinate(latitude: 48.85, longitude: 2.35),
                                        timeZoneIdentifier: "Europe/Paris")

    // MARK: What the sources hand over

    func testMETNorwayKeepsItsGapsAndItsZeros() throws {
        let gaps = try metParts([.init(time: now, temperatureC: 9, symbolCode: "cloudy")])
        XCTAssertNil(gaps.current.humidity)
        XCTAssertNil(gaps.current.uvIndex)
        XCTAssertNil(gaps.current.precipitation)
        XCTAssertNil(gaps.current.windSpeed)
        XCTAssertNil(gaps.hourly.first?.precipitationProbability)
        XCTAssertNil(gaps.hourly.first?.precipitation)
        XCTAssertNil(gaps.daily.first?.uvIndexMax)

        let zeros = try metParts([.init(time: now, temperatureC: 9, windKmh: 0, precipMM: 0, symbolCode: "cloudy")])
        XCTAssertEqual(zeros.current.precipitation, 0)
        XCTAssertEqual(zeros.current.windSpeed, 0)
        XCTAssertEqual(zeros.hourly.first?.precipitation, 0)
    }

    func testTheWeatherServiceKeepsItsGapsAndItsZeros() throws {
        func current(humidity: Double?, wind: Double?) throws -> CurrentConditions {
            let hour = NWSPeriod(name: "", startTime: now.addingTimeInterval(-1800), endTime: now.addingTimeInterval(1800), isDaytime: true,
                                 temperatureC: 12, probabilityOfPrecipitation: nil, relativeHumidity: humidity, windSpeedKmh: wind,
                                 windDirection: nil, shortForecast: "Cloudy", detailedForecast: "")
            return try XCTUnwrap(NWSOnlyForecast.currentConditions(from: [hour], now: now))
        }
        let gaps = try current(humidity: nil, wind: nil)
        XCTAssertNil(gaps.humidity)
        XCTAssertNil(gaps.windSpeed)
        XCTAssertNil(gaps.precipitation, "it has no amount at all")
        let zeros = try current(humidity: 0, wind: 0)
        XCTAssertEqual(zeros.humidity, 0)
        XCTAssertEqual(zeros.windSpeed, 0)
    }

    func testOpenMeteoGapsStayGaps() throws {
        let json = #"{"latitude":48.85,"longitude":2.35,"timezone":"Europe/Paris","utc_offset_seconds":7200,"current":{"time":1791725400,"temperature_2m":9}}"#
        let current = try XCTUnwrap(OpenMeteoResponse.decode(Data(json.utf8)).currentConditions())
        XCTAssertEqual(current.temperature, 9)
        XCTAssertNil(current.humidity)
        XCTAssertNil(current.precipitation)
        XCTAssertNil(current.windSpeed)
    }

    // MARK: Tiles and panels

    func testTilesAndPanelsSayUnavailable() {
        let report = self.report([hour(1), hour(2)])
        let missing = DetailReadout(value: "--", detail: "Unavailable")
        XCTAssertEqual(DetailReadout.uv(report.current.uvIndex), missing)
        XCTAssertEqual(DetailReadout.humidity(report.current, units: .imperial), missing)

        let day = report.daily[0]
        XCTAssertEqual(DetailReadout.uv(day.uvIndexMax), missing)
        XCTAssertEqual(DetailReadout.humidity(on: day, in: report), missing)
        XCTAssertEqual(DetailReadout.wind(on: day, units: .imperial), missing)
        XCTAssertEqual(DetailReadout.pressure(on: day, in: report, now: now, units: .imperial), missing)
        XCTAssertEqual(DetailReadout.pressure(on: report.daily[1], in: report, now: now, units: .imperial), missing)
        XCTAssertEqual(DetailReadout.precipitation(on: day, units: .imperial), DetailReadout(value: "--", detail: "Chance unavailable"))
        XCTAssertEqual(DetailReadout.uvSentence(day), "UV isn’t in this forecast.")
        XCTAssertEqual(DetailReadout.windSentence(day, units: .imperial), "Wind isn’t in this forecast.")
        XCTAssertEqual(DetailReadout.precipitationSentence(day, units: .imperial), "The chance of precipitation isn’t in this forecast.")
    }

    func testZerosFromASourceStillShow() {
        var report = self.report([hour(1, chance: 0, amount: 0), hour(2, chance: 0, amount: 0)])
        report.current.humidity = 0
        report.daily[0].uvIndexMax = 0
        report.daily[0].windSpeedMax = 0
        report.daily[0].precipitationProbability = 0
        report.daily[0].precipitationSum = 0
        let day = report.daily[0]
        XCTAssertEqual(DetailReadout.uv(0), DetailReadout(value: "0", detail: "Low"))
        XCTAssertEqual(DetailReadout.humidity(report.current, units: .imperial).value, "0%")
        XCTAssertEqual(DetailReadout.wind(on: day, units: .imperial).value, DisplayUnits.imperial.speedString(0))
        XCTAssertEqual(DetailReadout.precipitation(on: day, units: .imperial), DetailReadout(value: "0.00\"", detail: "0% chance"))
        XCTAssertEqual(DetailReadout.precipitationSentence(day, units: .imperial),
                       "0% chance of precipitation, 0.00\" expected. The chart shows the hourly chance.")
        XCTAssertEqual(DetailReadout.uvSentence(day), "UV index peaks at 0 (Low). Use sun protection when it is 3 or higher.")
        XCTAssertEqual(tile(report), DetailReadout(value: "0.00\"", detail: "0% chance today."))
    }

    func testThePrecipitationTileHasNoTotalWithoutAmounts() {
        XCTAssertEqual(tile(report([hour(1), hour(2)])), DetailReadout(value: "--", detail: "Chance of rain unavailable right now."))
        XCTAssertEqual(tile(report([hour(1, amount: 0), hour(2, amount: 2.54)])).value, "0.10\"")
        XCTAssertEqual(tile(report([])), DetailReadout(value: "--", detail: "Unavailable"), "no hours at all")
    }

    // MARK: The rain card

    func testTheRainCardAgreesWithAWetHeadline() {
        // MET Norway has no chances. The card used to read that as 0% in every hour: "No rain expected" under "Heavy Rain".
        let pouring = report((0..<13).map { hour($0, amount: 6, code: 65) }, current: 65)
        XCTAssertEqual(card(pouring), "Heavy Rain continuing for the next 12 hours")

        let later = report((0..<13).map { hour($0, amount: $0 < 5 ? 0 : 3, code: $0 < 5 ? 3 : 63) })
        XCTAssertEqual(card(later), "Rain likely around 8 PM", "no chance to print")

        let iconOnly = report((0..<13).map { hour($0, code: $0 < 5 ? 3 : 63) })
        XCTAssertEqual(card(iconOnly), "Rain likely around 8 PM")

        let amountOnly = report((0..<13).map { hour($0, amount: $0 == 5 ? 1.5 : 0) })
        XCTAssertEqual(card(amountOnly), "Rain likely around 8 PM", "a measurable amount under a cloud is still rain")
    }

    func testNothingToGoByIsNotADryForecast() {
        let gaps = report((0..<13).map { hour($0) })
        XCTAssertEqual(card(gaps), "Chance of rain unavailable right now")
        XCTAssertEqual(RainTiming.next(gaps, now: now)?.isRain, false, "the headline keeps its sky sentence")
        // One hour without a number is enough: "No rain expected" speaks for all 12.
        let oneGap = report((0..<13).map { hour($0, amount: $0 == 7 ? nil : 0) })
        XCTAssertEqual(card(oneGap), "Chance of rain unavailable right now")
    }

    func testADryForecastStillSaysSo() {
        XCTAssertEqual(card(report((0..<13).map { hour($0, amount: 0) })), "No rain expected in the next 12 hours")
        XCTAssertEqual(card(report((0..<13).map { hour($0, chance: 5) })), "No rain expected in the next 12 hours")
        XCTAssertEqual(card(report((0..<13).map { hour($0, chance: 0, amount: 0) })), "No rain expected in the next 12 hours")
    }

    func testShortcutsAnswerWithoutAChance() {
        func answer(_ report: WeatherReport) -> String { IntentText.rain(report, name: "Paris", now: now) }
        XCTAssertEqual(answer(report([hour(1), hour(2)])), "Paris: the rain forecast isn't available right now.")
        XCTAssertEqual(answer(report([hour(1, amount: 0), hour(2, amount: 0)])), "Paris: no rain expected in the next 2 hours.")
        XCTAssertEqual(answer(report([hour(1, amount: 0), hour(2, amount: 3, code: 63)])), "Paris: rain likely in the next 2 hours.")
        XCTAssertEqual(answer(report([hour(1, chance: 0), hour(2, chance: 0)])), "Paris: 0% chance of rain in the next 2 hours.",
                       "a real 0 is an answer")
    }

    // MARK: From the wire to the screen

    func testHeavyRainFromMETNorwayReadsTheSameEverywhere() async throws {
        let now = now
        let body = metReply(hours: 14, symbol: "heavyrain", temperature: 9, precip: 6.2)
        let client = RecordingHTTPClient { url in
            if url.host == "api.met.no" { return body }
            throw HTTPError.throttled(503, url, retryAfter: 60)
        }
        let service = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { now }), now: { now },
                                     sourceFallbackEnabled: { true })
        let report = try await service.report(for: paris)
        XCTAssertEqual(report.forecastMode, .metNorwayOnly)
        XCTAssertEqual(report.current.condition.description, "Heavy Rain")
        XCTAssertEqual(card(report), "Heavy Rain continuing for the next 12 hours")
        XCTAssertEqual(DetailReadout.uv(report.current.uvIndex).value, "--")
        XCTAssertEqual(DetailReadout.humidity(report.current, units: .metric).value, "--")
        XCTAssertNotEqual(tile(report).value, "--", "it does give amounts")
        XCTAssertFalse(IntentText.rain(report, name: "Paris", now: now).contains("0%"))
    }

    // MARK: Helpers

    private func hour(_ offset: Int, chance: Double? = nil, amount: Double? = nil, code: Int = 3) -> HourlyForecast {
        HourlyForecast(time: Date(timeIntervalSince1970: 1_791_723_600 + Double(offset) * 3600), temperature: 9,
                       precipitationProbability: chance, precipitation: amount, weatherCode: code, isDay: true)
    }

    /// A MET Norway report, as the app shows it while Open-Meteo is down: hours named by their start.
    private func report(_ hours: [HourlyForecast], current code: Int = 3) -> WeatherReport {
        let current = CurrentConditions(time: now, temperature: 9, apparentTemperature: 9, humidity: nil, dewPoint: nil, weatherCode: code,
                                        isDay: true, precipitation: nil, cloudCover: nil, pressure: nil, windSpeed: nil, windDirection: nil,
                                        windGust: nil, visibility: nil, uvIndex: nil)
        let midnight = Date(timeIntervalSince1970: 1_791_669_600) // in Paris
        let days = (0..<3).map { DailyForecast(date: midnight.addingTimeInterval(Double($0) * 86_400), weatherCode: code, high: 12, low: 6) }
        var report = WeatherReport(location: paris, fetchedAt: now, timeZoneIdentifier: "Europe/Paris", current: current, hourly: hours, daily: days)
        report.forecastMode = .metNorwayOnly
        return report
    }

    private func label(_ time: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = paris.timeZone
        f.dateFormat = "h a"
        return f.string(from: time)
    }

    private func card(_ report: WeatherReport) -> String? { MenuSummary.rainTiming(report, now: now, hourLabel: label) }

    private func tile(_ report: WeatherReport) -> DetailReadout {
        DetailReadout.precipitationAhead(report, now: now, units: .imperial, hourLabel: label)
    }

    private func metParts(_ hours: [MetNorwayDisplay.Hour]) throws -> MetNorwayDisplay.Parts {
        try XCTUnwrap(MetNorwayDisplay.build(hours: hours, coordinate: paris.coordinate, timeZone: paris.timeZone, now: now))
    }

    private func metReply(hours: Int, symbol: String, temperature: Double, precip: Double) -> Data {
        let iso = ISO8601DateFormatter()
        let series = (0..<hours).map { offset in
            let time = iso.string(from: Date(timeIntervalSince1970: 1_791_723_600 + Double(offset) * 3600))
            return """
            {"time":"\(time)","data":{"instant":{"details":{"air_temperature":\(temperature),"wind_speed":3}},\
            "next_1_hours":{"summary":{"symbol_code":"\(symbol)"},"details":{"precipitation_amount":\(precip)}}}}
            """
        }
        return Data(#"{"properties":{"timeseries":[\#(series.joined(separator: ","))]}}"#.utf8)
    }
}
