import XCTest
@testable import SkylineCore

/// RRFS joins the existing CONUS Open-Meteo request at a low weight. Missing or null
/// columns leave the blend unchanged. Stored accuracy rows that predate the model still decode.
final class RRFSTests: XCTestCase {
    private let t0 = 1_700_000_000.0
    private var now: Date { Date(timeIntervalSince1970: t0) }
    private let baseIDs = ["best_match", "gfs_hrrr", "ecmwf_ifs025", "gfs_seamless", "icon_seamless"]

    func testWeightsStayBelowHRRR() {
        for lead in [1.0, 12.0, 24.0, 40.0] {
            let hrrrTemp = ForecastBlender.weight(.model(.hrrr), variable: "temperature_2m", leadHours: lead)
            let rrfsTemp = ForecastBlender.weight(.model(.rrfs), variable: "temperature_2m", leadHours: lead)
            XCTAssertEqual(rrfsTemp, ForecastBlender.rrfsWeight, accuracy: 1e-9, "lead \(lead)")
            XCTAssertLessThan(rrfsTemp, hrrrTemp, "temperature lead \(lead)")

            let hrrrWind = ForecastBlender.weight(.model(.hrrr), variable: "wind_speed_10m", leadHours: lead)
            let rrfsWind = ForecastBlender.weight(.model(.rrfs), variable: "wind_speed_10m", leadHours: lead)
            XCTAssertEqual(rrfsWind, ForecastBlender.rrfsWeight, accuracy: 1e-9)
            XCTAssertLessThan(rrfsWind, hrrrWind, "wind lead \(lead)")

            let hrrrRain = ForecastBlender.weight(.model(.hrrr), variable: "precipitation", leadHours: lead)
            let rrfsRain = ForecastBlender.weight(.model(.rrfs), variable: "precipitation", leadHours: lead)
            XCTAssertEqual(rrfsRain, ForecastBlender.rrfsPrecipitationWeight, accuracy: 1e-9, "lead \(lead)")
            XCTAssertLessThan(rrfsRain, hrrrRain, "precip lead \(lead)")
            XCTAssertEqual(ForecastBlender.weight(.model(.rrfs), variable: "precipitation_probability", leadHours: lead),
                           ForecastBlender.rrfsPrecipitationWeight, accuracy: 1e-9)
        }
        XCTAssertEqual(ForecastBlender.rrfsWeight, 0.4, accuracy: 1e-9)
        XCTAssertEqual(ForecastBlender.rrfsPrecipitationWeight, 0.25, accuracy: 1e-9)
        XCTAssertFalse(ForecastBlender.noaaFamily.contains(.rrfs))
        XCTAssertTrue(ForecastBlender.ignores(.rrfs, "precipitation_probability"))
        XCTAssertTrue(ForecastBlender.ignores(.rrfs, "precipitation_probability_max"))
        XCTAssertFalse(ForecastBlender.ignores(.rrfs, "precipitation"))
    }

    func testCONUSRequestsRRFSInTheSameModelList() {
        XCTAssertEqual(ForecastModel.models(inCONUS: true),
                       [.bestMatch, .hrrr, .rrfs, .ecmwf, .gfs, .icon])
        XCTAssertEqual(ForecastModel.models(inCONUS: false),
                       [.bestMatch, .ecmwf, .gfs, .icon])
        XCTAssertEqual(ForecastModel.rrfs.displayName, "NOAA RRFS")
        XCTAssertEqual(VerificationSource.rrfs.displayName, "RRFS")
        XCTAssertEqual(VerificationSource(.rrfs), .rrfs)
        XCTAssertEqual(VerificationSource.rrfs.rawValue, "ncep_rrfs_conus")

        let nyc = Coordinate(latitude: 40.71, longitude: -74.01)
        let url = Endpoints.openMeteoForecastA(nyc, models: ForecastModel.models(inCONUS: true))
        let models = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "models" }?.value
        XCTAssertEqual(models, "best_match,gfs_hrrr,ncep_rrfs_conus,ecmwf_ifs025,gfs_seamless,icon_seamless")
        XCTAssertEqual(models?.split(separator: ",").filter { $0 == "ncep_rrfs_conus" }.count, 1)
        let world = Endpoints.openMeteoForecastA(nyc, models: ForecastModel.models(inCONUS: false))
        XCTAssertFalse(world.absoluteString.contains("ncep_rrfs"))
        XCTAssertFalse(Endpoints.openMeteoWinter(nyc, inCONUS: true).absoluteString.contains("ncep_rrfs"))
        XCTAssertTrue(DataSourceCopy.settingsSentence.contains("NOAA RRFS"))
    }

    func testNullOrMissingRRFSLeavesTheForecastUnchanged() {
        let baseline = response()
        let missing = blendPair(baseline)
        let nulled = blendPair(response(extra: nullColumns()))
        XCTAssertEqual(missing.hourly, nulled.hourly)
        XCTAssertEqual(missing.daily, nulled.daily)
        XCTAssertFalse(baseline.modelsWithData.contains(.rrfs))
        XCTAssertFalse(response(extra: nullColumns()).modelsWithData.contains(.rrfs))

        // Surface temperature null, other RRFS fields filled (the known empty-server shape).
        var stray = nullColumns()
        stray["weather_code_ncep_rrfs_conus"] = [95]
        stray["precipitation_ncep_rrfs_conus"] = [40]
        stray["precipitation_probability_ncep_rrfs_conus"] = [100]
        stray["daily:precipitation_sum_ncep_rrfs_conus"] = [80]
        let strayBlend = blendPair(response(extra: stray))
        XCTAssertEqual(missing.hourly, strayBlend.hourly)
        XCTAssertEqual(missing.daily, strayBlend.daily)
    }

    func testPresentRRFSIsLowWeightAndExcludedFromCodeAndDailySums() {
        let baseline = blendPair(response())
        let with = blendPair(response(extra: [
            "temperature_2m_ncep_rrfs_conus": [0],
            "precipitation_ncep_rrfs_conus": [4],
            "precipitation_probability_ncep_rrfs_conus": [100],
            "wind_speed_10m_ncep_rrfs_conus": [80],
            "weather_code_ncep_rrfs_conus": [95],
            "daily:temperature_2m_max_ncep_rrfs_conus": [0],
            "daily:temperature_2m_min_ncep_rrfs_conus": [0],
            "daily:precipitation_sum_ncep_rrfs_conus": [80],
            "daily:snowfall_sum_ncep_rrfs_conus": [40],
            "daily:weather_code_ncep_rrfs_conus": [95],
        ]))
        let hour = try! XCTUnwrap(with.hourly.first)
        let baseHour = try! XCTUnwrap(baseline.hourly.first)
        XCTAssertLessThan(hour.temperature, baseHour.temperature)
        XCTAssertGreaterThan(hour.temperature, 18, "0.4 must not drag 20 °C down to RRFS's 0")
        XCTAssertEqual(hour.precipitationProbability ?? -1, baseHour.precipitationProbability ?? -1, accuracy: 1e-9,
                       "null-in-production RRFS probability is ignored")
        XCTAssertEqual(hour.weatherCode, baseHour.weatherCode)
        XCTAssertNotEqual(hour.weatherCode, 95)
        XCTAssertGreaterThan(hour.precipitation ?? 0, baseHour.precipitation ?? 0)
        XCTAssertLessThan(hour.precipitation ?? 0, 1, "0.25 must not chase a 4 mm outlier")
        XCTAssertGreaterThan(hour.windSpeed ?? 0, baseHour.windSpeed ?? 0)
        XCTAssertLessThan(hour.windSpeed ?? 0, 30)

        let day = try! XCTUnwrap(with.daily.first)
        let baseDay = try! XCTUnwrap(baseline.daily.first)
        XCTAssertEqual(day.precipitationSum ?? -1, baseDay.precipitationSum ?? -1, accuracy: 1e-9)
        XCTAssertEqual(day.snowfallSum ?? -1, baseDay.snowfallSum ?? -1, accuracy: 1e-9)
        XCTAssertEqual(day.weatherCode, baseDay.weatherCode)
        XCTAssertTrue(day.sources.contains { $0.name == "NOAA RRFS" })
        XCTAssertLessThan(day.high, baseDay.high)
        XCTAssertGreaterThan(day.high, 18)
    }

    func testRRFSWeatherCodeIsNotAFallback() {
        var extra: [String: [Double?]] = [
            "temperature_2m_ncep_rrfs_conus": [20],
            "weather_code_ncep_rrfs_conus": [95],
            "daily:temperature_2m_max_ncep_rrfs_conus": [21],
            "daily:temperature_2m_min_ncep_rrfs_conus": [11],
            "daily:weather_code_ncep_rrfs_conus": [95],
        ]
        for id in baseIDs {
            extra["weather_code_\(id)"] = [nil]
            extra["daily:weather_code_\(id)"] = [nil]
        }
        let blended = blendPair(response(extra: extra))
        XCTAssertEqual(blended.hourly.first?.weatherCode, 3)
        XCTAssertEqual(blended.daily.first?.weatherCode, 3)
    }

    func testRRFSIsScoredAndOldAccuracyRowsStillDecode() throws {
        let om = response(extra: [
            "temperature_2m_ncep_rrfs_conus": [8],
            "precipitation_ncep_rrfs_conus": [1.5],
            "precipitation_probability_ncep_rrfs_conus": [90],
            "wind_speed_10m_ncep_rrfs_conus": [22],
        ])
        let records = ForecastSampler.records(location: "40.71,-74.01", issued: now, openMeteo: om,
                                              nwsHourly: [], blended: blendPair(om).hourly)
        let rrfs = try XCTUnwrap(records.first { $0.values(.rrfs) != nil }?.values(.rrfs))
        XCTAssertEqual(rrfs.t ?? -1, 8, accuracy: 1e-9)
        XCTAssertEqual(rrfs.p ?? -1, 1.5, accuracy: 1e-9)
        XCTAssertEqual(rrfs.w ?? -1, 22, accuracy: 1e-9)
        XCTAssertNil(rrfs.pop, "an unfilled RRFS probability is not scored")

        let stripped = ForecastRecord(loc: "x", issued: now, valid: now.addingTimeInterval(3600), f: [
            VerificationSource.rrfs.rawValue: SourceValues(t: 8, pop: 90, p: 1, w: 4),
            VerificationSource.hrrr.rawValue: SourceValues(t: 9, pop: 80),
        ]).dedupingNOAAFamily(dropDuplicates: false)
        XCTAssertNil(stripped.values(.rrfs)?.pop)
        XCTAssertEqual(stripped.values(.rrfs)?.t, 8)
        XCTAssertNil(stripped.values(.hrrr)?.pop)

        let old = #"{"r":{"loc":"40.7,-74.0","issued":1700000000,"valid":1700036000,"f":{"blend":{"t":11},"gfs_hrrr":{"t":10,"pop":80},"gfs_seamless":{"t":12}}},"o":{"t":11,"wet":true}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(VerifiedRecord.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.r.values(.hrrr)?.t, 10)
        XCTAssertEqual(decoded.r.values(.hrrr)?.pop, 80)
        XCTAssertNil(decoded.r.values(.rrfs))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let again = try decoder.decode(VerifiedRecord.self, from: try encoder.encode(decoded))
        XCTAssertEqual(again.r.f.keys.sorted(), decoded.r.f.keys.sorted())
    }

    func testRRFSAloneDoesNotOpenTheWinterGate() {
        func grid(rrfs: Bool, hrrr: Bool) -> OpenMeteoResponse {
            var hourly: [String: [Double?]] = [
                "time": [t0 + 3600],
                "temperature_2m_gfs_seamless": [10],
                "precipitation_gfs_seamless": [0],
            ]
            if rrfs {
                hourly["temperature_2m_ncep_rrfs_conus"] = [0]
                hourly["precipitation_ncep_rrfs_conus"] = [5]
            }
            if hrrr {
                hourly["temperature_2m_gfs_hrrr"] = [0]
                hourly["precipitation_gfs_hrrr"] = [1]
            }
            return OpenMeteoResponse(latitude: 40.71, longitude: -74.01, timezone: "UTC",
                                     utcOffsetSeconds: 0, hourly: hourly)
        }
        XCTAssertFalse(WinterTotals.gate(openMeteo: grid(rrfs: false, hrrr: false), now: now))
        XCTAssertFalse(WinterTotals.gate(openMeteo: grid(rrfs: true, hrrr: false), now: now))
        XCTAssertTrue(WinterTotals.gate(openMeteo: grid(rrfs: true, hrrr: true), now: now))
    }

    func testLiveReportAsksForRRFSOnce() async throws {
        let client = MockHTTPClient()
        let clock = TestClock(Date(timeIntervalSince1970: 1_791_725_400))
        let service = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                                     now: { clock.now })
        let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                  coordinate: Coordinate(latitude: 40.71, longitude: -74.01))
        _ = try await service.report(for: nyc)
        let hits = client.requests.filter { $0.absoluteString.contains("ncep_rrfs_conus") }
        XCTAssertEqual(hits.count, 1, "\(client.requests)")
        XCTAssertTrue(hits[0].absoluteString.contains("models=best_match,gfs_hrrr,ncep_rrfs_conus,"))
        XCTAssertFalse(hits[0].absoluteString.contains("minutely_15"))
    }

    // MARK: Fixtures

    private struct Blend {
        var hourly: [HourlyForecast]
        var daily: [DailyForecast]
    }

    private func blendPair(_ om: OpenMeteoResponse) -> Blend {
        let hourly = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: [], now: now)
        let daily = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: [], timeZone: TimeZone(identifier: "UTC")!,
                                               hourly: hourly, now: now)
        return Blend(hourly: hourly, daily: daily)
    }

    private func nullColumns() -> [String: [Double?]] {
        var extra: [String: [Double?]] = [:]
        for name in hourlyNames { extra["\(name)_ncep_rrfs_conus"] = [nil] }
        for name in dailyNames { extra["daily:\(name)_ncep_rrfs_conus"] = [nil] }
        return extra
    }

    private let hourlyNames = [
        "temperature_2m", "apparent_temperature", "precipitation_probability", "precipitation",
        "weather_code", "wind_speed_10m", "wind_gusts_10m", "relative_humidity_2m", "dew_point_2m",
        "pressure_msl", "visibility", "uv_index", "snowfall",
    ]
    private let dailyNames = [
        "temperature_2m_max", "temperature_2m_min", "precipitation_probability_max",
        "precipitation_sum", "snowfall_sum", "wind_speed_10m_max", "wind_gusts_10m_max", "weather_code",
    ]

    /// Paris coordinates so the US ICON temperature bump stays off. One hour at lead 1 h, one day.
    private func response(extra: [String: [Double?]] = [:]) -> OpenMeteoResponse {
        var hourly: [String: [Double?]] = ["time": [t0 + 3600]]
        var daily: [String: [Double?]] = ["time": [t0]]
        for id in baseIDs {
            hourly["temperature_2m_\(id)"] = [20]
            hourly["apparent_temperature_\(id)"] = [19]
            hourly["precipitation_probability_\(id)"] = [20]
            hourly["precipitation_\(id)"] = [0.4]
            hourly["weather_code_\(id)"] = [1]
            hourly["wind_speed_10m_\(id)"] = [12]
            hourly["wind_gusts_10m_\(id)"] = [18]
            hourly["relative_humidity_2m_\(id)"] = [60]
            hourly["dew_point_2m_\(id)"] = [10]
            hourly["pressure_msl_\(id)"] = [1015]
            hourly["visibility_\(id)"] = [20000]
            hourly["uv_index_\(id)"] = [1]
            hourly["snowfall_\(id)"] = [0]
            daily["temperature_2m_max_\(id)"] = [21]
            daily["temperature_2m_min_\(id)"] = [11]
            daily["precipitation_probability_max_\(id)"] = [30]
            daily["precipitation_sum_\(id)"] = [2]
            daily["snowfall_sum_\(id)"] = [0]
            daily["wind_speed_10m_max_\(id)"] = [20]
            daily["wind_gusts_10m_max_\(id)"] = [30]
            daily["weather_code_\(id)"] = [2]
        }
        for (key, value) in extra {
            if key.hasPrefix("daily:") { daily[String(key.dropFirst(6))] = value }
            else { hourly[key] = value }
        }
        return OpenMeteoResponse(latitude: 48.85, longitude: 2.35, timezone: "UTC",
                                 utcOffsetSeconds: 0, hourly: hourly, daily: daily)
    }
}
