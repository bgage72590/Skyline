import Foundation
import XCTest
@testable import SkylineCore

/// One model's broken number counts as a missing one instead of being averaged into the forecast, while ordinary
/// disagreement between the models stays in (review section 4).
final class AbsurdValueTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_699_952_400) // 9 AM UTC, Nov 14 2023
    private let elsewhere = Coordinate(latitude: 48.85, longitude: 2.35)
    private let utc = TimeZone(identifier: "UTC")!

    // MARK: Hours and days

    func testAnImpossibleHourlyValueCountsAsMissing() throws {
        let broken: [(variable: String, values: [Double])] = [
            ("temperature_2m", [999, -273.15, 288.15]), // °C, and a value left in kelvin
            ("apparent_temperature", [500, -300]),
            ("dew_point_2m", [120, -999]),
            ("precipitation", [5000, -9999]),
            ("precipitation_probability", [900, -1]),
            ("snowfall", [999, -99]),
            ("wind_speed_10m", [2000, -5]),
            ("wind_gusts_10m", [5000, -5]),
            ("relative_humidity_2m", [400, -999]),
            ("pressure_msl", [101_500, 0]), // Pa for hPa
            ("visibility", [-999]),
            ("uv_index", [900, -999]),
            ("weather_code", [9999, -999, 1e300]),
        ]
        for (variable, values) in broken {
            for model in ["icon_seamless", "best_match"] {
                let without = blend(["\(variable)_\(model)": nil])
                XCTAssertEqual(without.hourly.count, 2)
                for value in values {
                    let with = blend(["\(variable)_\(model)": value])
                    XCTAssertEqual(with.hourly, without.hourly, "\(variable) \(value) from \(model)")
                    XCTAssertEqual(with.daily, without.daily, "\(variable) \(value) from \(model)")
                }
            }
        }
    }

    func testAnImpossibleDailyValueCountsAsMissing() throws {
        let broken: [(variable: String, value: Double)] = [
            ("temperature_2m_max", 999), ("temperature_2m_min", -999), ("precipitation_sum", 99_999), ("snowfall_sum", 9999),
            ("wind_speed_10m_max", 2000), ("wind_gusts_10m_max", 5000),
        ]
        for (variable, value) in broken {
            for model in ["icon_seamless", "best_match"] {
                XCTAssertEqual(blend(["daily:\(variable)_\(model)": value]).daily, blend(["daily:\(variable)_\(model)": nil]).daily,
                               "\(variable) \(value) from \(model)")
            }
        }
        // A model's daily chance counts only where it has no hourly ones.
        func chance(_ value: Double?) -> Double? {
            var reply = reply(["daily:precipitation_probability_max_icon_seamless": value])
            reply.hourly = reply.hourly?.filter { !$0.key.hasPrefix("precipitation_probability") }
            return ForecastBlender.blendDaily(openMeteo: reply, nwsPeriods: [], timeZone: utc).first?.precipitationProbability
        }
        XCTAssertEqual(chance(900), chance(nil))
        XCTAssertNotEqual(chance(90), chance(nil))

        let day = try XCTUnwrap(blend(["daily:temperature_2m_max_icon_seamless": 999]).daily.first)
        XCTAssertEqual(day.high, 24, accuracy: 1.5)
        XCTAssertNil(day.sources.first { $0.name == ForecastModel.icon.displayName }?.high, "the source list doesn't show it either")
        XCTAssertLessThan(try XCTUnwrap(day.highSpread), 5, "nor does the spread between the models")
    }

    /// 55 °C is a temperature that exists, but not in a place where the other three say 20.
    func testAValueFarFromAllTheOthersIsLeftOut() {
        XCTAssertEqual(blend(["temperature_2m_icon_seamless": 55]).hourly, blend(["temperature_2m_icon_seamless": nil]).hourly)
        XCTAssertEqual(blend(["wind_speed_10m_icon_seamless": 190]).hourly, blend(["wind_speed_10m_icon_seamless": nil]).hourly)
        XCTAssertEqual(blend(["precipitation_icon_seamless": 180]).hourly, blend(["precipitation_icon_seamless": nil]).hourly)
        XCTAssertEqual(blend(["daily:temperature_2m_max_icon_seamless": 55]).daily, blend(["daily:temperature_2m_max_icon_seamless": nil]).daily)
    }

    func testOrdinaryDisagreementStaysIn() throws {
        func weight(_ model: ForecastModel, _ variable: String) -> Double {
            ForecastBlender.weight(.model(model), variable: variable, leadHours: 2, coordinate: elsewhere)
        }
        // A cold front one model has early, one model's thunderstorm, and its gusts.
        let cases: [(variable: String, field: KeyPath<HourlyForecast, Double?>, value: Double, others: [Double])] = [
            ("temperature_2m", \.temperature.optional, 8, [20, 21, 19]),
            ("precipitation", \.precipitation, 45, [0.4, 0.3, 0.6]),
            ("wind_gusts_10m", \.windGust, 130, [30, 32, 28]),
        ]
        for (variable, field, value, others) in cases {
            let shown = try XCTUnwrap(blend(["\(variable)_icon_seamless": value]).hourly.last)[keyPath: field]
            let expected = wmean([(others[0], weight(.bestMatch, variable)), (others[1], weight(.ecmwf, variable)),
                                  (others[2], weight(.gfs, variable)), (value, weight(.icon, variable))])
            XCTAssertEqual(try XCTUnwrap(shown), expected, accuracy: 1e-9, variable)
        }
    }

    // MARK: Who is right

    func testNobodyIsLeftOutWithoutAMajority() {
        func kept(_ values: [ForecastModel: Double], nws: Double? = nil) -> (Set<ForecastModel>, Double?) {
            let result = ForecastBlender.believable("temperature_2m", ForecastModel.allCases.map { ($0, values[$0]) }, nws: nws)
            return (Set(result.models.keys), result.nws)
        }
        XCTAssertEqual(kept([.ecmwf: 20, .icon: 58]).0, [.ecmwf, .icon], "two: either could be the wrong one")
        XCTAssertEqual(kept([.bestMatch: 0, .ecmwf: 1, .gfs: 58, .icon: 59]).0, [.bestMatch, .ecmwf, .gfs, .icon], "two against two")
        XCTAssertEqual(kept([.bestMatch: -10, .ecmwf: 20, .icon: 50]).0, [.bestMatch, .ecmwf, .icon], "three answers, none alike")
        XCTAssertEqual(kept([.bestMatch: 20, .ecmwf: 21, .icon: 56]).0, [.bestMatch, .ecmwf])
        // NWS has a vote, and can be the wrong one.
        XCTAssertEqual(kept([.ecmwf: 20, .icon: 58], nws: 21).0, [.ecmwf])
        XCTAssertNil(kept([.bestMatch: 20, .ecmwf: 21, .icon: 19], nws: 58).1)
        XCTAssertEqual(kept([.bestMatch: 20, .ecmwf: 21, .icon: 19], nws: 24).1, 24)
    }

    func testACopyIsNotASecondOpinion() {
        // In the US best_match, HRRR and GFS are one forecast. Repeating a number three times doesn't make it the majority.
        let noaa: [(model: ForecastModel, value: Double?)] = [(.bestMatch, 58), (.hrrr, 58), (.gfs, 58), (.ecmwf, 20), (.icon, 21)]
        XCTAssertEqual(Set(ForecastBlender.believable("temperature_2m", noaa).models.keys), [.ecmwf, .icon])
        // Elsewhere best_match repeats whichever model it picked, here the broken one.
        let icon: [(model: ForecastModel, value: Double?)] = [(.bestMatch, 58), (.ecmwf, 20), (.gfs, 21), (.icon, 58)]
        XCTAssertEqual(Set(ForecastBlender.believable("temperature_2m", icon).models.keys), [.ecmwf, .gfs])
    }

    func testTheWeatherServicesBrokenNumberIsLeftOut() throws {
        func hour(_ temperature: Double?) throws -> HourlyForecast {
            let time = now.addingTimeInterval(3600)
            let period = NWSPeriod(name: "", startTime: time, endTime: time.addingTimeInterval(3600), isDaytime: true, temperatureC: temperature,
                                   probabilityOfPrecipitation: nil, relativeHumidity: 60, windSpeedKmh: 12, windDirection: nil,
                                   shortForecast: "Cloudy", detailedForecast: "")
            return try XCTUnwrap(ForecastBlender.blendHourly(openMeteo: reply(), nwsHourly: [period], now: now).first)
        }
        XCTAssertEqual(try hour(537.8), try hour(nil), "1000 °F")
        XCTAssertNotEqual(try hour(25), try hour(nil))
    }

    // MARK: Now, the next two hours, and the chart

    func testABrokenCurrentTemperatureTakesTheNearestHours() throws {
        for temperature in ["999", "null"] {
            let current = try XCTUnwrap(decode(current: #""temperature_2m":\#(temperature)"#).currentConditions(), temperature)
            XCTAssertEqual(current.temperature, 11, "10:00's, a quarter of an hour away")
            XCTAssertEqual(current.apparentTemperature, 11)
        }
        XCTAssertEqual(try decode(current: #""temperature_2m":9.5"#).currentConditions()?.temperature, 9.5)
        XCTAssertNil(try decode(current: #""temperature_2m":999"#, hoursAway: 5).currentConditions(), "nothing near enough to stand in")
    }

    func testBrokenCurrentValuesAreGapsAndNeverACrash() throws {
        let current = try XCTUnwrap(decode(current: """
        "temperature_2m":10,"apparent_temperature":-999,"relative_humidity_2m":400,"dew_point_2m":-999,"weather_code":1e300,"precipitation":9999,\
        "cloud_cover":-1,"pressure_msl":101500,"wind_speed_10m":-5,"wind_direction_10m":720,"wind_gusts_10m":9000,"visibility":-1,"uv_index":900
        """).currentConditions())
        XCTAssertEqual(current.apparentTemperature, 10)
        XCTAssertEqual(current.weatherCode, 3)
        for value in [current.humidity, current.dewPoint, current.precipitation, current.cloudCover, current.pressure, current.windSpeed,
                      current.windDirection, current.windGust, current.visibility, current.uvIndex] { XCTAssertNil(value) }
    }

    func testABrokenQuarterHourIsNotADownpour() throws {
        var reply = reply()
        reply.minutely15 = ["time": [900, 1800, 2700], "precipitation": [0, 9999, 0.4]]
        XCTAssertEqual(reply.minutelyPrecipitation().map(\.precipitation), [0, 0.4])
    }

    func testTheModelChartIsNotStretched() throws {
        let hours = 6
        func column(_ value: Double) -> [Double?] { (0..<hours).map { value + Double($0) } }
        var icon = column(20.5)
        icon[2] = 999
        icon[3] = 57
        var reply = reply()
        reply.hourly = ["time": (0..<hours).map { now.timeIntervalSince1970 + 3600 * Double($0 + 1) },
                        "temperature_2m_best_match": column(20), "temperature_2m_ecmwf_ifs025": column(21),
                        "temperature_2m_gfs_seamless": column(19), "temperature_2m_icon_seamless": icon]
        let blended = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now)
        let series = ForecastBlender.modelSeries(openMeteo: reply, nwsHourly: [], blended: blended, now: now)
        XCTAssertEqual(series.first { $0.name == ForecastModel.icon.displayName }?.temperatures, [20.5, 21.5, 24.5, 25.5])
        XCTAssertLessThan(series.flatMap(\.temperatures).max() ?? 999, 30)
    }

    // MARK: From the wire to the screen

    func testABrokenModelInAUSReplyNeverShows() async throws {
        let time = Date(timeIntervalSince1970: 1_791_725_400)
        let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                  coordinate: Coordinate(latitude: 40.71, longitude: -74.01), timeZoneIdentifier: "America/New_York")
        func report(icon value: Double?) async throws -> WeatherReport {
            let client = RecordingHTTPClient { url in
                let data = try await MockHTTPClient().get(url, headers: [:])
                guard url.host == OpenMeteoQuota.forecastHost, url.absoluteString.contains("icon_seamless") else { return data }
                var half = try OpenMeteoResponse.decode(data)
                for hour in 0..<100 { half.hourly?["temperature_2m_icon_seamless"]?[hour] = value }
                for day in 0..<4 { half.daily?["temperature_2m_max_icon_seamless"]?[day] = value }
                return try OpenMeteoResponse.encode(half)
            }
            return try await WeatherService(client: client, cache: ResponseCache(directory: nil, now: { time }), now: { time }).report(for: nyc)
        }
        let without = try await report(icon: nil), broken = try await report(icon: 999)
        XCTAssertEqual(broken.hourly.map(\.temperature), without.hourly.map(\.temperature))
        XCTAssertEqual(broken.daily.map(\.high), without.daily.map(\.high))
        XCTAssertEqual(broken.current, without.current)
        XCTAssertLessThan(broken.hourly.map(\.temperature).max() ?? 999, 35)
    }

    // MARK: Helpers

    /// Two hours and their day outside the US, from four models that roughly agree. `changes` replaces a model's
    /// second hour, or its day ("daily:…"). The first hour stays good, so the model always has data.
    private func reply(_ changes: [String: Double?] = [:]) -> OpenMeteoResponse {
        let start = now.timeIntervalSince1970
        var hourly: [String: [Double?]] = ["time": [start + 3600, start + 7200]], daily: [String: [Double?]] = ["time": [start - 9 * 3600]]
        for (id, offset, rain) in [("best_match", 0.0, 0.4), ("ecmwf_ifs025", 1, 0.3), ("gfs_seamless", -1, 0.6), ("icon_seamless", 0.5, 0.5)] {
            let hour: [String: Double] = [
                "temperature_2m": 20 + offset, "apparent_temperature": 19 + offset, "dew_point_2m": 12 + offset,
                "precipitation_probability": 40 + offset, "precipitation": rain, "snowfall": 0, "weather_code": 61,
                "wind_speed_10m": 15 + offset, "wind_gusts_10m": 30 + 2 * offset, "relative_humidity_2m": 60 + offset,
                "pressure_msl": 1015 + offset, "visibility": 20_000 + offset, "uv_index": 2 + offset,
            ]
            let day: [String: Double] = [
                "temperature_2m_max": 24 + offset, "temperature_2m_min": 12 + offset, "precipitation_probability_max": 50 + offset,
                "precipitation_sum": 4 + offset, "snowfall_sum": 0, "wind_speed_10m_max": 22 + offset, "wind_gusts_10m_max": 40 + offset,
            ]
            for (variable, value) in hour { hourly["\(variable)_\(id)"] = [value, value] }
            for (variable, value) in day { daily["\(variable)_\(id)"] = [value] }
        }
        for (key, value) in changes {
            if key.hasPrefix("daily:") { daily[String(key.dropFirst(6))] = [value] } else { hourly[key]?[1] = value }
        }
        return OpenMeteoResponse(latitude: elsewhere.latitude, longitude: elsewhere.longitude, timezone: "UTC", utcOffsetSeconds: 0,
                                 hourly: hourly, daily: daily)
    }

    private func blend(_ changes: [String: Double?]) -> (hourly: [HourlyForecast], daily: [DailyForecast]) {
        let reply = reply(changes)
        let hourly = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now)
        return (hourly, ForecastBlender.blendDaily(openMeteo: reply, nwsPeriods: [], timeZone: utc, hourly: hourly))
    }

    /// A best_match reply at 9:45 with 10, 11 and 12 °C at 9, 10 and 11 o'clock, or that many hours later.
    private func decode(current: String, hoursAway: Int = 0) throws -> OpenMeteoResponse {
        let nine = 1_791_709_200 + hoursAway * 3600
        let json = """
        {"latitude":48.85,"longitude":2.35,"timezone":"UTC","utc_offset_seconds":0,"current":{"time":\(1_791_709_200 + 2700),\(current)},\
        "hourly":{"time":[\(nine),\(nine + 3600),\(nine + 7200)],"temperature_2m":[10,11,12]}}
        """
        return try OpenMeteoResponse.decode(Data(json.utf8))
    }
}

private extension Double {
    var optional: Double? { self }
}
