import XCTest
@testable import SkylineCore

/// Review-17 batch A: today's remaining hours, daily icon from the hourly curve,
/// vector wind direction, and daily high/low reconciled after the icon.
final class Review17BlendTests: XCTestCase {
    private let ny = TimeZone(identifier: "America/New_York")!
    private let paris = TimeZone(identifier: "Europe/Paris")!

    // MARK: #1 today's rain chance and icon

    func testDay0PoPIgnoresPastHours() throws {
        let cal = calendar(ny)
        let day = cal.startOfDay(for: date(cal, 2026, 10, 11))
        let times = hourStarts(on: day, calendar: cal, throughNextMidnight: true)
        var pops = Array(repeating: 10.0, count: times.count)
        let eight = try XCTUnwrap(cal.date(bySettingHour: 8, minute: 0, second: 0, of: day))
        pops[try XCTUnwrap(times.firstIndex(of: eight))] = 90
        let response = try forecast(timezone: ny, offset: -14400, day: day, hourlyTimes: times,
                                    hourlyPop: pops, high: 20, low: 10, code: 3)
        let full = try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: response, nwsPeriods: [], timeZone: ny).first)
        XCTAssertEqual(full.precipitationProbability ?? -1, 90, accuracy: 1e-9, "nil now keeps the 6 AM window")

        let fivePM = try XCTUnwrap(cal.date(bySettingHour: 17, minute: 30, second: 0, of: day))
        let rest = try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: response, nwsPeriods: [], timeZone: ny,
                                                            now: fivePM).first)
        XCTAssertLessThanOrEqual(rest.precipitationProbability ?? 100, 10)
        XCTAssertEqual(rest.precipitationProbability ?? -1, 10, accuracy: 1e-9)
    }

    func testDay0PoPAfterMidnightGuard() throws {
        let cal = calendar(ny)
        let day = cal.startOfDay(for: date(cal, 2026, 10, 11))
        let end = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: day))
        let times = hourStarts(on: day, calendar: cal, throughNextMidnight: true)
        var pops = Array(repeating: 40.0, count: times.count)
        let eleven = try XCTUnwrap(cal.date(bySettingHour: 23, minute: 0, second: 0, of: day))
        pops[try XCTUnwrap(times.firstIndex(of: eleven))] = 80
        pops[try XCTUnwrap(times.firstIndex(of: end))] = 15
        let response = try forecast(timezone: ny, offset: -14400, day: day, hourlyTimes: times,
                                    hourlyPop: pops, high: 18, low: 8, code: 3, dailyPop: 99)
        let now = try XCTUnwrap(cal.date(bySettingHour: 23, minute: 30, second: 0, of: day))
        let day0 = try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: response, nwsPeriods: [], timeZone: ny,
                                                            now: now).first)
        XCTAssertEqual(day0.precipitationProbability ?? -1, 15, accuracy: 1e-9, "23:00–24:00 only")

        // No timestamp in (23:00, midnight]: keep the 6 AM window instead of the daily maximum.
        let noon = try XCTUnwrap(cal.date(byAdding: .hour, value: 12, to: end))
        var gapTimes = times.filter { $0 != end }
        var gapPops = pops.enumerated().filter { times[$0.offset] != end }.map(\.element)
        gapTimes.append(noon)
        gapPops.append(1)
        let gapped = try forecast(timezone: ny, offset: -14400, day: day, hourlyTimes: gapTimes,
                                  hourlyPop: gapPops, high: 18, low: 8, code: 3, dailyPop: 99)
        let kept = try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: gapped, nwsPeriods: [], timeZone: ny,
                                                            now: now).first)
        XCTAssertEqual(kept.precipitationProbability ?? -1, 80, accuracy: 1e-9)
    }

    func testDay0IconEveningUsesRemainingHours() throws {
        let cal = calendar(ny)
        let day = cal.startOfDay(for: date(cal, 2026, 10, 11))
        let times = hourStarts(on: day, calendar: cal, throughNextMidnight: false)
        let hours = times.map { t -> HourlyForecast in
            let hour = cal.component(.hour, from: t)
            let code = (20...23).contains(hour) ? 2 : (7...19).contains(hour) ? 95 : 1
            return HourlyForecast(time: t, temperature: 12, weatherCode: code, isDay: hour >= 7 && hour <= 19)
        }
        let pops = Array(repeating: 32.0, count: times.count + 1)
        var stamps = times
        stamps.append(try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: day)))
        let response = try forecast(timezone: ny, offset: -14400, day: day, hourlyTimes: stamps,
                                    hourlyPop: pops, high: 16, low: 8, code: 61, dailyPop: 32)
        let tonight = period("Tonight", try XCTUnwrap(cal.date(bySettingHour: 18, minute: 0, second: 0, of: day)),
                             hours: 12, day: false)
        let evening = try XCTUnwrap(cal.date(bySettingHour: 20, minute: 0, second: 0, of: day))
        let shown = try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: response, nwsPeriods: [tonight], timeZone: ny,
                                                             hourly: hours, now: evening).first)
        XCTAssertEqual(shown.weatherCode, 2, "8 PM uses 20–23, not rawCode 61 and not the daytime 95s")
        XCTAssertNotEqual(shown.weatherCode, 61)

        let whole = try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: response, nwsPeriods: [tonight], timeZone: ny,
                                                             hourly: hours).first)
        XCTAssertEqual(whole.weatherCode, 95, "nil now still scores the daytime hours")
    }

    func testNonUSDailyIconUsesDominant() throws {
        let cal = calendar(paris)
        let day = cal.startOfDay(for: date(cal, 2026, 10, 14))
        let times = hourStarts(on: day, calendar: cal, throughNextMidnight: false)
        let hours = times.map { t -> HourlyForecast in
            let hour = cal.component(.hour, from: t)
            // 34% stays under the 35% promote floor, so the dominant dry code is what gets shown.
            // The storm hour is still a thunderstorm; rawCode 95 would have survived the 30% daily floor.
            let code = hour == 12 ? 95 : 2
            return HourlyForecast(time: t, temperature: 14, precipitationProbability: hour == 12 ? 34 : 10,
                                  weatherCode: code, isDay: true)
        }
        let response = try forecast(timezone: paris, offset: 7200, day: day,
                                    hourlyTimes: times + [try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: day))],
                                    hourlyPop: Array(repeating: 34.0, count: times.count + 1),
                                    high: 18, low: 9, code: 95, dailyPop: 34, latitude: 48.85, longitude: 2.35)
        let shown = try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: response, nwsPeriods: [], timeZone: paris,
                                                             hourly: hours).first)
        XCTAssertEqual(shown.weatherCode, 2)
        XCTAssertNotEqual(shown.weatherCode, 95)
    }

    func testNonUSFallsBackToRawCodeWithoutHourly() throws {
        let cal = calendar(paris)
        let day = cal.startOfDay(for: date(cal, 2026, 10, 14))
        let times = (0..<5).map { cal.date(byAdding: .hour, value: 8 + $0, to: day)! }
        let hours = times.map { HourlyForecast(time: $0, temperature: 14, weatherCode: 2, isDay: true) }
        let response = try forecast(timezone: paris, offset: 7200, day: day, hourlyTimes: [day],
                                    hourlyPop: [40], high: 18, low: 9, code: 95, dailyPop: 40,
                                    latitude: 48.85, longitude: 2.35)
        let shown = try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: response, nwsPeriods: [], timeZone: paris,
                                                             hourly: hours).first)
        XCTAssertEqual(shown.weatherCode, 95, "fewer than six daytime hours keeps rawCode")
    }

    // MARK: #3 wind direction

    func testWindDirectionVectorMean() throws {
        let eastAndWest = ForecastBlender.vectorWindDirection(
            speeds: [(.gfs, 10, 1), (.icon, 10, 1)],
            directions: [.gfs: 350, .icon: 10],
            bestMatchIsCopy: false, nwsSpeed: nil, nwsDirection: nil, nwsWeight: 0, fallback: 180)
        XCTAssertEqual(eastAndWest ?? -1, 0, accuracy: 1e-6, "350° and 10° meet at north, not 180°")
        XCTAssertNotEqual(eastAndWest ?? 180, 180, accuracy: 1)

        // The live pair stores direction on best_match only (weight 2). NWS weight 2.5 pulls off it.
        let pulled = try blendWind(models: [
            ("best_match", 10, 0),
        ], nwsSpeed: 10, nwsDirection: 90, fallbackDirection: 0)
        let expectedPull = atan2(2.5 * 10, 2.0 * 10) * 180 / .pi
        XCTAssertEqual(pulled, expectedPull, accuracy: 1e-6, "NWS weight 2.5 pulls off the model direction")
        XCTAssertGreaterThan(pulled, 20)
        XCTAssertLessThan(pulled, 90)

        let cancel = ForecastBlender.vectorWindDirection(
            speeds: [(.gfs, 10, 1), (.icon, 10, 1)],
            directions: [.gfs: 0, .icon: 180],
            bestMatchIsCopy: false, nwsSpeed: nil, nwsDirection: nil, nwsWeight: 0, fallback: 45)
        XCTAssertEqual(cancel, 45, "equal opposite winds cancel and keep the fallback")

        let calm = try blendWind(models: [
            ("best_match", 0, 45),
            ("gfs_seamless", 10, 0),
            ("icon_seamless", 10, 180),
        ], nwsSpeed: nil, nwsDirection: nil, fallbackDirection: 45)
        XCTAssertEqual(calm, 45, accuracy: 1e-9, "a calm best_match keeps its direction")

        let west = ForecastBlender.vectorWindDirection(
            speeds: [(.gfs, 10, 1), (.icon, 10, 1)],
            directions: [.gfs: 270, .icon: 270],
            bestMatchIsCopy: false, nwsSpeed: nil, nwsDirection: nil, nwsWeight: 0, fallback: 0)
        XCTAssertEqual(west ?? -1, 270, accuracy: 1e-6)
        for sample in [eastAndWest, west, pulled, calm] {
            XCTAssertTrue((0..<360).contains(sample ?? -1), "\(sample ?? .nan)")
            XCTAssertFalse(sample?.isNaN ?? true)
        }

        let noWeight = ForecastBlender.vectorWindDirection(
            speeds: [(.bestMatch, 10, 0), (.ecmwf, 10, 0)],
            directions: [.bestMatch: .nan, .ecmwf: 12],
            bestMatchIsCopy: false, nwsSpeed: nil, nwsDirection: nil, nwsWeight: 0, fallback: 45)
        XCTAssertEqual(noWeight, 45)
        XCTAssertFalse(noWeight?.isNaN ?? true)

        // Identical NOAA speeds count once, at the heavier model's weight (HRRR 3, not HRRR+GFS).
        // blendHourly reads only the best_match direction column, so this case goes straight to the mean.
        let deduped = ForecastBlender.vectorWindDirection(
            speeds: [(.hrrr, 10, 3), (.ecmwf, 10, 1.5), (.gfs, 10, 1)],
            directions: [.hrrr: 0, .ecmwf: 90, .gfs: 0],
            bestMatchIsCopy: false, nwsSpeed: nil, nwsDirection: nil, nwsWeight: 0, fallback: 0)
        let dedupedAngle = atan2(1.5 * 10, 3.0 * 10) * 180 / .pi
        XCTAssertEqual(deduped ?? -1, dedupedAngle, accuracy: 1e-6)

        // A per-model direction column on the full fixture must not move the hour. The pair split drops it.
        let ignored = try blendWind(models: [
            ("best_match", 10, 0),
            ("gfs_hrrr", 10, 90),
            ("ecmwf_ifs025", 10, 90),
        ], nwsSpeed: nil, nwsDirection: nil, fallbackDirection: 0)
        XCTAssertEqual(ignored, 0, accuracy: 1e-6, "only the best_match direction column is blended")

        // The merged forecast stores direction on best_match only. HRRR takes the weight and must
        // keep that direction, then NWS pulls it.
        let pair = ForecastBlender.vectorWindDirection(
            speeds: [(.bestMatch, 10, 2), (.hrrr, 10, 3), (.ecmwf, 8, 1.5)],
            directions: [.bestMatch: 0, .hrrr: nil, .ecmwf: nil],
            bestMatchIsCopy: true, nwsSpeed: 10, nwsDirection: 90, nwsWeight: 2.5, fallback: 0)
        XCTAssertEqual(pair ?? -1, atan2(25.0, 30.0) * 180 / .pi, accuracy: 1e-6)
    }

    // MARK: #4 daily high/low, after the icon

    func testDailyClampToHourly() throws {
        let om = try OpenMeteoResponse.decode(try Fixture.data("om_nyc"))
        let nws = try NWSPeriod.decodeList(try Fixture.data("nws_forecast"))
        let nwsHourly = try NWSPeriod.decodeList(try Fixture.data("nws_hourly"))
        let now = try XCTUnwrap(om.currentConditions()).time
        let hourly = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: nwsHourly, now: now)
        let daily = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: nws, timeZone: ny,
                                               hourly: hourly, now: now)
        XCTAssertGreaterThanOrEqual(daily[3].high, 26.16 - 1e-9)
        XCTAssertLessThanOrEqual(daily[6].low, 6.03 + 1e-9)
        for day in daily { XCTAssertLessThanOrEqual(day.low, day.high) }

        let cal = calendar(ny)
        let partial = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 10, day: 11)))
        let partialDay = try clamped(day: partial, calendar: cal, timezone: ny, offset: -14400,
                                     hourCount: 20, modelHigh: 10, modelLow: 0, hourlyTemp: 40)
        XCTAssertEqual(partialDay.high, 10, accuracy: 1e-9, "a short day is not pulled up to the hourly max")
        XCTAssertLessThanOrEqual(partialDay.low, partialDay.high)

        try assertDSTClamp(year: 2026, month: 3, day: 8, expectedHours: 23)
        try assertDSTClamp(year: 2026, month: 11, day: 1, expectedHours: 25)
    }

    func testNearFreezingClampKeepsSnowCode() throws {
        let cal = calendar(ny)
        let day = cal.startOfDay(for: date(cal, 2026, 1, 15))
        let times = hourStarts(on: day, calendar: cal, throughNextMidnight: false)
        XCTAssertEqual(times.count, 24)
        let hours = times.enumerated().map { i, t in
            HourlyForecast(time: t, temperature: i == 15 ? 12 : 2, weatherCode: 71, isDay: true)
        }
        let om = try forecast(timezone: ny, offset: -18000, day: day,
                        hourlyTimes: times + [try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: day))],
                        hourlyPop: Array(repeating: 40.0, count: times.count + 1),
                        high: 3, low: 2, code: 71, dailyPop: 40)
        let shown = try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: [], timeZone: ny,
                                                             hourly: hours).first)
        XCTAssertEqual(shown.high, 12, accuracy: 1e-9)
        XCTAssertEqual(shown.low, 2, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(shown.low, shown.high)
        XCTAssertGreaterThan((shown.high + shown.low) / 2, ForecastBlender.snowToRainAbove)
        XCTAssertEqual(shown.weatherCode, 71, "typing used the unclamped mean, which stays at or under 2.8 °C")
    }

    func testNoChangeWhenNowNil() throws {
        let cal = calendar(ny)
        let day = cal.startOfDay(for: date(cal, 2026, 10, 11))
        let times = hourStarts(on: day, calendar: cal, throughNextMidnight: true)
        var pops = Array(repeating: 10.0, count: times.count)
        let eight = try XCTUnwrap(cal.date(bySettingHour: 8, minute: 0, second: 0, of: day))
        pops[try XCTUnwrap(times.firstIndex(of: eight))] = 90
        let om = try forecast(timezone: ny, offset: -14400, day: day, hourlyTimes: times,
                        hourlyPop: pops, high: 20, low: 10, code: 3)
        let omitted = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: [], timeZone: ny)
        let early = try XCTUnwrap(cal.date(bySettingHour: 4, minute: 0, second: 0, of: day))
        let beforeSix = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: [], timeZone: ny, now: early)
        XCTAssertEqual(try encode(omitted), try encode(beforeSix), "4 AM does not move the 6 AM window")
        XCTAssertEqual(omitted.first?.precipitationProbability ?? -1, 90, accuracy: 1e-9)

        let otherDay = day.addingTimeInterval(-3 * 86400)
        let elsewhere = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: [], timeZone: ny, now: otherDay)
        XCTAssertEqual(try encode(omitted), try encode(elsewhere))

        let nyc = try OpenMeteoResponse.decode(try Fixture.data("om_nyc"))
        let nws = try NWSPeriod.decodeList(try Fixture.data("nws_forecast"))
        let hourly = ForecastBlender.blendHourly(openMeteo: nyc, nwsHourly: [], now: nyc.currentConditions()!.time)
        let nilNow = ForecastBlender.blendDaily(openMeteo: nyc, nwsPeriods: nws, timeZone: ny, hourly: hourly)
        let morning = ForecastBlender.blendDaily(openMeteo: nyc, nwsPeriods: nws, timeZone: ny, hourly: hourly,
                                                 now: try XCTUnwrap(cal.date(bySettingHour: 4, minute: 0, second: 0,
                                                                             of: nilNow[0].date)))
        XCTAssertEqual(try encode(nilNow), try encode(morning))
        let dominant = nyc.dailyColumn("wind_direction_10m_dominant", model: .bestMatch)?.compactMap { $0 }.first
        XCTAssertEqual(nilNow[0].windDirectionDominant, dominant)
    }

    // MARK: A-B4 marker, A-B8 widget

    func testHighLowRuleLegacyDecodeAndScoringUnchanged() throws {
        let legacyJSON = #"{"loc":"x","issued":100,"localDay":100,"timeZoneIdentifier":"UTC","highs":{"skyline":10},"lows":{"skyline":1},"rawHourlyMaxC":11,"rawHourlyMinC":0}"#
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let legacy = try dec.decode(DailyForecastIssue.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.highLowRule)
        XCTAssertEqual(legacy.rawHourlyMaxC, 11)

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        enc.outputFormatting = [.sortedKeys]
        let legacyText = String(data: try enc.encode(legacy), encoding: .utf8) ?? ""
        XCTAssertFalse(legacyText.contains("highLowRule"))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let day = date(cal, 2024, 1, 2)
        let hours = (0..<24).map { i in
            HourlyForecast(time: day.addingTimeInterval(Double(i) * 3600), temperature: i == 3 ? 11 : 4,
                           weatherCode: 1, isDay: true)
        }
        let daily = [DailyForecast(date: day, weatherCode: 1, high: 4, low: 1)]
        let om = try forecast(timezone: TimeZone(identifier: "UTC")!, offset: 0, day: day, hourlyTimes: [day],
                        hourlyPop: [0], high: 4, low: 1, code: 1)
        let issues = ForecastSampler.dailyIssues(location: "x", issued: day.addingTimeInterval(-3600),
                                                 daily: daily, openMeteo: om, timeZone: cal.timeZone,
                                                 blendedHourly: hours)
        let issue = try XCTUnwrap(issues.first)
        XCTAssertEqual(issue.highLowRule, DailyForecastIssue.reconciledToHourlyRule)
        XCTAssertEqual(issue.rawHourlyMaxC ?? -1, 11, accuracy: 1e-9)
        XCTAssertEqual(issue.rawHourlyMinC ?? -1, 4, accuracy: 1e-9)
        XCTAssertEqual(issue.highs["skyline"], 4, "learning reads the raw hourly extreme, not the shown high")

        let row = TrainingRow(loc: "x", localDay: day, target: .dailyHigh, sumE: 11 - 8, n: 1)
        let rowText = String(data: try enc.encode(row), encoding: .utf8) ?? ""
        XCTAssertFalse(rowText.contains("highLowRule"))
        XCTAssertEqual(row.sumE, 3, accuracy: 1e-9)
        let again = try dec.decode(TrainingRow.self, from: Data(rowText.utf8))
        XCTAssertEqual(again, row)

        let obs = [DailyObservedExtremes(loc: "x", localDay: day, timeZoneIdentifier: "UTC",
                                         highC: 8, lowC: 1, distinctHours: 24, source: "metar")]
        var marked = issue
        marked.highLowRule = 2
        var unmarked = issue
        unmarked.highLowRule = nil
        let scored = BenchmarkScorer.dailyMAE(issues: [marked], obs: obs, kind: .skyline, high: true)
        let legacyScore = BenchmarkScorer.dailyMAE(issues: [unmarked], obs: obs, kind: .skyline, high: true)
        XCTAssertEqual(scored?.mae ?? -1, legacyScore?.mae ?? -2, accuracy: 1e-12)
        XCTAssertEqual(scored?.n, legacyScore?.n)
        XCTAssertEqual(scored?.mae ?? -1, 4, accuracy: 1e-9, "skyline high 4 vs observed 8; the marker is not an input")
    }

    func testWidgetDailyRowMatchesNYCReport() throws {
        let om = try OpenMeteoResponse.decode(try Fixture.data("om_nyc"))
        let nws = try NWSPeriod.decodeList(try Fixture.data("nws_forecast"))
        let nwsHourly = try NWSPeriod.decodeList(try Fixture.data("nws_hourly"))
        let now = try XCTUnwrap(om.currentConditions()).time
        let current = try XCTUnwrap(om.currentConditions())
        let hourly = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: nwsHourly, now: now)
        let daily = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: nws, timeZone: ny,
                                               hourly: hourly, now: now)
        let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                  coordinate: Coordinate(latitude: 40.71, longitude: -74.01))
        let report = WeatherReport(location: nyc, fetchedAt: now, timeZoneIdentifier: ny.identifier,
                                   current: current, hourly: hourly, daily: daily)
        let snap = WidgetSnapshot(report: report, locationName: nyc.name, units: .metric, now: now)
        XCTAssertEqual(snap.days.count, min(5, daily.count))
        for (row, day) in zip(snap.days, daily.prefix(5)) {
            XCTAssertEqual(row.weatherCode, day.weatherCode)
            XCTAssertEqual(row.high, day.high, accuracy: 0)
            XCTAssertEqual(row.low, day.low, accuracy: 0)
            XCTAssertEqual(row.precipitationProbability, day.precipitationProbability)
        }
    }

    // MARK: Helpers

    private func calendar(_ tz: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c
    }

    private func date(_ cal: Calendar, _ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d))!
    }

    private func hourStarts(on day: Date, calendar cal: Calendar, throughNextMidnight: Bool) -> [Date] {
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        var t = start
        var out: [Date] = []
        while t < end {
            out.append(t)
            guard let next = cal.date(byAdding: .hour, value: 1, to: t), next > t else { break }
            t = next
        }
        if throughNextMidnight { out.append(end) }
        return out
    }

    private func period(_ name: String, _ start: Date, hours: Double, day: Bool) -> NWSPeriod {
        NWSPeriod(name: name, startTime: start, endTime: start.addingTimeInterval(hours * 3600),
                  isDaytime: day, temperatureC: nil, probabilityOfPrecipitation: nil, relativeHumidity: nil,
                  windSpeedKmh: nil, windDirection: nil, shortForecast: "", detailedForecast: "")
    }

    private func forecast(timezone: TimeZone, offset: Int, day: Date, hourlyTimes: [Date], hourlyPop: [Double],
                    high: Double, low: Double, code: Double, dailyPop: Double = 10,
                    latitude: Double = 40.71, longitude: Double = -74.01) throws -> OpenMeteoResponse {
        let body: [String: Any] = [
            "latitude": latitude, "longitude": longitude,
            "timezone": timezone.identifier, "utc_offset_seconds": offset,
            "daily": [
                "time": [day.timeIntervalSince1970],
                "temperature_2m_max_best_match": [high],
                "temperature_2m_min_best_match": [low],
                "weather_code_best_match": [code],
                "precipitation_probability_max_best_match": [dailyPop],
            ],
            "hourly": [
                "time": hourlyTimes.map(\.timeIntervalSince1970),
                "temperature_2m_best_match": Array(repeating: 15.0, count: hourlyTimes.count),
                "precipitation_probability_best_match": hourlyPop,
            ],
        ]
        return try OpenMeteoResponse.decode(JSONSerialization.data(withJSONObject: body))
    }

    /// One hour at `t0`. Each tuple is (model suffix, speed km/h, direction degrees). Temperatures match so the hour blends.
    private func blendWind(models: [(String, Double, Double)], nwsSpeed: Double?, nwsDirection: Double?,
                           fallbackDirection: Double) throws -> Double {
        let t = 1_800_000_000.0
        var hourly: [String: [Double]] = ["time": [t]]
        for (name, speed, direction) in models {
            hourly["temperature_2m_\(name)"] = [15]
            hourly["wind_speed_10m_\(name)"] = [speed]
            hourly["wind_direction_10m_\(name)"] = [direction]
        }
        let body: [String: Any] = [
            "latitude": 40.7, "longitude": -74.0, "timezone": "UTC", "utc_offset_seconds": 0,
            "hourly": hourly,
        ]
        let response = try OpenMeteoResponse.decode(JSONSerialization.data(withJSONObject: body))
        let nws: [NWSPeriod]
        if let nwsSpeed {
            let start = Date(timeIntervalSince1970: t)
            nws = [NWSPeriod(name: "Now", startTime: start, endTime: start.addingTimeInterval(3600),
                             isDaytime: true, temperatureC: 15, probabilityOfPrecipitation: nil,
                             relativeHumidity: nil, windSpeedKmh: nwsSpeed, windDirection: nwsDirection,
                             shortForecast: "", detailedForecast: "")]
        } else {
            nws = []
        }
        let hour = try XCTUnwrap(ForecastBlender.blendHourly(openMeteo: response, nwsHourly: nws,
                                                             now: Date(timeIntervalSince1970: t)).first)
        XCTAssertNotNil(hour.windDirection, "fallback \(fallbackDirection) should still produce a direction")
        return hour.windDirection ?? .nan
    }

    private func clamped(day: Date, calendar cal: Calendar, timezone: TimeZone, offset: Int,
                         hourCount: Int, modelHigh: Double, modelLow: Double, hourlyTemp: Double) throws -> DailyForecast {
        let times = Array(hourStarts(on: day, calendar: cal, throughNextMidnight: false).prefix(hourCount))
        let hours = times.map { HourlyForecast(time: $0, temperature: hourlyTemp, weatherCode: 2, isDay: true) }
        let stamps = times + [try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: day)))]
        let response = try forecast(timezone: timezone, offset: offset, day: cal.startOfDay(for: day),
                              hourlyTimes: stamps, hourlyPop: Array(repeating: 0.0, count: stamps.count),
                              high: modelHigh, low: modelLow, code: 2)
        return try XCTUnwrap(ForecastBlender.blendDaily(openMeteo: response, nwsPeriods: [], timeZone: timezone,
                                                        hourly: hours).first)
    }

    private func assertDSTClamp(year: Int, month: Int, day: Int, expectedHours: Int) throws {
        let cal = calendar(ny)
        let local = cal.startOfDay(for: date(cal, year, month, day))
        let times = hourStarts(on: local, calendar: cal, throughNextMidnight: false)
        XCTAssertEqual(times.count, expectedHours, "\(year)-\(month)-\(day)")
        let full = try clamped(day: local, calendar: cal, timezone: ny, offset: ny.secondsFromGMT(for: local),
                               hourCount: times.count, modelHigh: 1, modelLow: 0, hourlyTemp: 8)
        XCTAssertEqual(full.high, 8, accuracy: 1e-9, "all \(expectedHours) local hours clamp")
        let short = try clamped(day: local, calendar: cal, timezone: ny, offset: ny.secondsFromGMT(for: local),
                                hourCount: times.count - 1, modelHigh: 1, modelLow: 0, hourlyTemp: 8)
        XCTAssertEqual(short.high, 1, accuracy: 1e-9, "one missing hour leaves the daily high alone")
    }

    func testSplitMergeHourlyMatchesFullFixture() throws {
        let nwsH = try NWSPeriod.decodeList(Fixture.data("nws_hourly"))
        let nwsDaily = try NWSPeriod.decodeList(Fixture.data("nws_forecast"))
        let philadelphiaDaily = try NWSPeriod.decodeList(Fixture.data("nws_philadelphia_forecast"))
        for name in ["om_nyc", "om_paris", "om_philadelphia"] {
            let full = try OpenMeteoResponse.decode(Fixture.data(name))
            let halves = full.splitPairHalves()
            let merged = OpenMeteoResponse.mergePair(a: halves.a, b: halves.b)
            let now = try XCTUnwrap(merged.currentConditions()).time
            let hourlyMerged = ForecastBlender.blendHourly(openMeteo: merged, nwsHourly: nwsH, now: now)
            let hourlyFull = ForecastBlender.blendHourly(openMeteo: full, nwsHourly: nwsH, now: now)
            XCTAssertEqual(hourlyMerged.count, hourlyFull.count, name)
            XCTAssertEqual(try encode(hourlyMerged), try encode(hourlyFull), name)
            let tz = try XCTUnwrap(TimeZone(identifier: merged.timezone))
            let periods = name == "om_philadelphia" ? philadelphiaDaily : nwsDaily
            let dailyMerged = ForecastBlender.blendDaily(openMeteo: merged, nwsPeriods: periods, timeZone: tz,
                                                         hourly: hourlyMerged, now: now)
            let dailyFull = ForecastBlender.blendDaily(openMeteo: full, nwsPeriods: periods, timeZone: tz,
                                                       hourly: hourlyFull, now: now)
            XCTAssertEqual(try encode(dailyMerged), try encode(dailyFull), name)
        }
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(value)
    }
}
