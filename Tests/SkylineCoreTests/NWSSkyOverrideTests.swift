import Foundation
import XCTest
@testable import SkylineCore

/// NWS sky override: clear/cloudy codes follow the hourly forecast wording. Precip, snow, thunder and fog stay.
final class NWSSkyOverrideTests: XCTestCase {
    let philadelphia = WeatherLocation(name: "Philadelphia", region: "PA", country: "United States",
                                       coordinate: Coordinate(latitude: 39.9526, longitude: -75.1652),
                                       timeZoneIdentifier: "America/New_York", countryCode: "US")
    let paris = WeatherLocation(name: "Paris", country: "France",
                                coordinate: Coordinate(latitude: 48.85, longitude: 2.35))
    /// 2026-10-11 09:30 ET. NWS fixtures from that morning are still inside the 6 h window.
    let fixtureTime = Date(timeIntervalSince1970: 1_791_725_400)

    // MARK: Wording

    func testMostlyCloudyReplacesClear() {
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 0, nwsShortForecast: "Mostly Cloudy"), 3)
    }

    func testSunnyKeepsClear() {
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 0, nwsShortForecast: "Sunny"), 0)
    }

    func testNWSClearsCloudyBlend() {
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 3, nwsShortForecast: "Sunny"), 0)
    }

    func testWordingTable() {
        let cases: [(String, Int)] = [
            ("Mostly Sunny", 1), ("Mostly Clear", 1),
            ("Partly Sunny", 2), ("Partly Cloudy", 2),
            ("Cloudy", 3), ("Overcast", 3), ("Mostly Cloudy", 3),
            ("Fair", 0), ("Sunny", 0), ("Clear", 0),
            ("mOSTLY cLOUDY", 3)
        ]
        for (text, code) in cases {
            XCTAssertEqual(NWSSkyOverride.skyCode(existing: 0, nwsShortForecast: text), code, text)
        }
    }

    func testCompoundUsesSkyPartOnly() {
        let text = "Chance Showers Likely then Mostly Cloudy"
        XCTAssertEqual(WeatherCondition.nwsCodes(text)?.precipitation, 80)
        XCTAssertEqual(WeatherCondition.nwsCodes(text)?.sky, 3)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 0, nwsShortForecast: text), 3)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 61, nwsShortForecast: text), 61)
    }

    /// "Mostly sunny" is checked before "mostly cloudy", so the later clause wins (F1). Documented, not changed.
    func testMostlyCloudyThenMostlySunnyDocumentsPriority() {
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 3, nwsShortForecast: "Mostly Cloudy then Mostly Sunny"), 1)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 0, nwsShortForecast: "Partly Sunny"), 2)
    }

    /// "Clearing" contains "clear" → 0. "Becoming Cloudy" → 3. "Increasing Clouds" names no sky word (F6).
    func testClearingBecomingCloudyAndIncreasingClouds() {
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 3, nwsShortForecast: "Clearing"), 0)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 0, nwsShortForecast: "Becoming Cloudy"), 3)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 2, nwsShortForecast: "Increasing Clouds"), 2)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 2, nwsShortForecast: "Decreasing Clouds"), 2)
    }

    func testProtectedCodesIgnoreSunny() {
        for code in [61, 71, 95, 45, 48, 51, 80, 66, 85, 99] {
            XCTAssertEqual(NWSSkyOverride.skyCode(existing: code, nwsShortForecast: "Sunny"), code)
        }
    }

    func testPatchyFogDoesNotOverride() {
        XCTAssertEqual(WeatherCondition.nwsCodes("Patchy Fog")?.sky, 45)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 0, nwsShortForecast: "Patchy Fog"), 0)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 3, nwsShortForecast: "Fog"), 3)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 1, nwsShortForecast: nil), 1)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 1, nwsShortForecast: "   "), 1)
    }

    // MARK: Period matching

    func testNWSGapAndEmptyHourlyLeaveCodes() {
        let start = onTheHour(1_700_000_000)
        let now = start.addingTimeInterval(1800)
        let period = nws(start, "Mostly Cloudy", hours: 1)
        let later = nws(start.addingTimeInterval(7200), "Sunny", hours: 1)
        XCTAssertNil(NWSSkyOverride.periodCovering([period, later], now: start.addingTimeInterval(4000)))
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 0, nwsShortForecast: nil), 0)

        var hourly = [hour(start, 0), hour(start.addingTimeInterval(3600), 2)]
        let before = hourly
        ForecastBlender.applyNWSSky(hourly: &hourly, nwsHourly: [])
        XCTAssertEqual(hourly, before)
        ForecastBlender.applyNWSSky(hourly: &hourly, nwsHourly: [later])
        XCTAssertEqual(hourly[0].weatherCode, 0, "no period starts at the first hour")
        XCTAssertEqual(hourly[1].weatherCode, 2, "the only period starts two hours later")
        _ = now
    }

    func testOffHourStartDoesNotMatch() {
        let start = onTheHour(1_700_000_000)
        var hourly = [hour(start, 0, pop: 0, precip: 0)]
        ForecastBlender.applyNWSSky(hourly: &hourly, nwsHourly: [nws(start.addingTimeInterval(1800), "Mostly Cloudy")])
        XCTAssertEqual(hourly[0].weatherCode, 0)
        XCTAssertEqual(hourly[0].precipitationProbability, 0)
    }

    func testNowEqualEndTimeTakesTheNextPeriod() {
        let start = onTheHour(1_700_000_000)
        let boundary = start.addingTimeInterval(3600)
        let ending = nws(start, "Mostly Cloudy", hours: 1)
        let next = nws(boundary, "Sunny", hours: 1)
        let hit = NWSSkyOverride.periodCovering([ending, next], now: boundary)
        XCTAssertEqual(hit?.shortForecast, "Sunny")
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: 3, nwsShortForecast: hit?.shortForecast), 0)
        XCTAssertEqual(NWSSkyOverride.periodCovering([ending], now: boundary)?.shortForecast, nil)
    }

    func testDSTChangeDayMatchesByAbsoluteHour() throws {
        var cal = Calendar(identifier: .gregorian)
        let tz = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        cal.timeZone = tz

        // Spring forward: 01:00 EST and 03:00 EDT are one absolute hour apart (23 h civil day).
        let oneAM = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1)))
        let threeAM = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 3)))
        XCTAssertEqual(threeAM.timeIntervalSince(oneAM), 3600, accuracy: 0.5)
        XCTAssertNotEqual(ForecastBlender.hourKey(oneAM), ForecastBlender.hourKey(threeAM))

        // Fall back: the two 01:00s are different epoch hours (25 h civil day).
        let firstOne = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 1)))
        let secondOne = firstOne.addingTimeInterval(3600)
        XCTAssertEqual(tz.secondsFromGMT(for: firstOne) - tz.secondsFromGMT(for: secondOne), 3600)
        XCTAssertNotEqual(ForecastBlender.hourKey(firstOne), ForecastBlender.hourKey(secondOne))

        var spring = [hour(oneAM, 0), hour(threeAM, 3)]
        ForecastBlender.applyNWSSky(hourly: &spring, nwsHourly: [nws(oneAM, "Mostly Cloudy"), nws(threeAM, "Sunny")])
        XCTAssertEqual(spring.map(\.weatherCode), [3, 0])

        var fall = [hour(firstOne, 0), hour(secondOne, 0)]
        ForecastBlender.applyNWSSky(hourly: &fall, nwsHourly: [nws(firstOne, "Mostly Cloudy"), nws(secondOne, "Sunny")])
        XCTAssertEqual(fall.map(\.weatherCode), [3, 0])
    }

    func testDuplicateHourKeepsTheFirstPeriod() {
        let start = onTheHour(1_700_000_000)
        var hourly = [hour(start, 0)]
        ForecastBlender.applyNWSSky(hourly: &hourly, nwsHourly: [nws(start, "Mostly Cloudy"), nws(start, "Sunny")])
        XCTAssertEqual(hourly[0].weatherCode, 3)
    }

    func testHourlyPerHourKeepsPopPrecipAndTemperature() throws {
        let start = onTheHour(1_700_000_000)
        let texts = ["Mostly Cloudy", "Mostly Cloudy", "Partly Sunny", "Sunny"]
        let codes = [0, 61, 0, 3]
        var hourly: [HourlyForecast] = []
        var periods: [NWSPeriod] = []
        for i in 0..<4 {
            let t = start.addingTimeInterval(Double(i) * 3600)
            hourly.append(hour(t, codes[i], temp: 10 + Double(i), pop: Double(20 + i), precip: Double(i) * 0.1))
            periods.append(nws(t, texts[i]))
        }
        let before = hourly
        ForecastBlender.applyNWSSky(hourly: &hourly, nwsHourly: periods)
        XCTAssertEqual(hourly.map(\.weatherCode), [3, 61, 2, 0])
        for (a, b) in zip(hourly, before) {
            XCTAssertEqual(a.time, b.time)
            XCTAssertEqual(a.temperature, b.temperature, accuracy: 1e-12)
            XCTAssertEqual(a.precipitationProbability, b.precipitationProbability)
            XCTAssertEqual(a.precipitation, b.precipitation)
            XCTAssertEqual(a.isDay, b.isDay)
        }
        let enc = sortedEncoder()
        var restored = hourly
        for i in restored.indices { restored[i].weatherCode = before[i].weatherCode }
        XCTAssertEqual(try enc.encode(restored), try enc.encode(before))
    }

    /// Rain code, dry nowcast → reconcileCurrent returns 3 → NWS "Sunny" → 0.
    func testOrderNowcastDryDemotesRainToCloudyThenNWSSunnyOverridesToClear() {
        let now = onTheHour(1_700_000_000).addingTimeInterval(60)
        let dry = [
            MinutelyPrecipitation(time: now.addingTimeInterval(900), precipitation: 0),
            MinutelyPrecipitation(time: now.addingTimeInterval(1800), precipitation: 0)
        ]
        let afterNowcast = Nowcast.reconcileCurrent(code: 61, minutely: dry, now: now, temperature: 12)
        XCTAssertEqual(afterNowcast, 3)
        XCTAssertEqual(NWSSkyOverride.skyCode(existing: afterNowcast, nwsShortForecast: "Sunny"), 0)
    }

    func testNightSymbolFollowsExistingIsDay() {
        let start = onTheHour(1_700_000_000)
        var rows = [hour(start, 0, day: false), hour(start.addingTimeInterval(3600), 1, day: false)]
        ForecastBlender.applyNWSSky(hourly: &rows, nwsHourly: [
            nws(start, "Mostly Cloudy"), nws(start.addingTimeInterval(3600), "Sunny")
        ])
        XCTAssertEqual(rows.map(\.weatherCode), [3, 0])
        XCTAssertFalse(rows[0].isDay)
        XCTAssertFalse(rows[1].isDay)
        XCTAssertEqual(rows[0].condition.symbolName(isDay: rows[0].isDay), "cloud.fill")
        XCTAssertEqual(rows[1].condition.symbolName(isDay: rows[1].isDay), "moon.stars.fill")
        XCTAssertEqual(WeatherCondition(wmoCode: 3).symbolName(isDay: false), "cloud.fill")
        XCTAssertEqual(WeatherCondition(wmoCode: 0).symbolName(isDay: false), "moon.stars.fill")
    }

    func testWidgetSnapshotMatchesReportCodes() {
        let start = onTheHour(1_700_000_000)
        let now = start.addingTimeInterval(600)
        let hours = [hour(start, 3, day: false), hour(start.addingTimeInterval(3600), 0, day: false)]
        var current = sampleCurrent(time: now, code: 3, day: false)
        current.weatherCode = NWSSkyOverride.skyCode(existing: 0, nwsShortForecast: "Mostly Cloudy")
        let report = WeatherReport(location: philadelphia, fetchedAt: now, timeZoneIdentifier: "America/New_York",
                                   current: current, hourly: hours,
                                   daily: [DailyForecast(date: start, weatherCode: 3, high: 16, low: 8)])
        let snap = WidgetSnapshot(report: report, locationName: "Philadelphia", units: .metric, now: now)
        XCTAssertEqual(snap.weatherCode, report.current.weatherCode)
        XCTAssertEqual(snap.hours.map(\.weatherCode), report.upcomingHours(from: now, count: 26).map(\.weatherCode))
        for slot in snap.hours {
            let row = report.hourly.first { $0.time == slot.time }
            XCTAssertEqual(slot.weatherCode, row?.weatherCode)
        }
    }

    // MARK: Service (Philadelphia fixtures)

    func testMostlyCloudyOverridesClearCurrentAndHour() async throws {
        let built = try skyFixture(hourlyText: "Mostly Cloudy", todayText: "Cloudy", currentCode: 0, dry: true)
        let clock = TestClock(fixtureTime)
        let report = try await report(client: built.client, clock: clock, location: philadelphia)
        XCTAssertEqual(report.forecastMode, .blend)
        XCTAssertEqual(report.current.weatherCode, 3)
        XCTAssertEqual(report.current.condition.description, "Cloudy")
        XCTAssertTrue(report.current.isDay)
        XCTAssertEqual(report.current.condition.symbolName(isDay: report.current.isDay), "cloud.fill")
        XCTAssertEqual(report.daily.first?.weatherCode, 3, "daily icon stays on the 12 h wording")

        let nowRow = try XCTUnwrap(report.upcomingHours(from: clock.now).first)
        XCTAssertEqual(nowRow.weatherCode, 3)
        XCTAssertEqual(report.current.weatherCode, nowRow.weatherCode, "header matches the hour under way")

        let snap = WidgetSnapshot(report: report, locationName: philadelphia.name, units: .metric, now: clock.now)
        XCTAssertEqual(snap.weatherCode, report.current.weatherCode)
        XCTAssertEqual(snap.hours.map(\.weatherCode),
                       report.upcomingHours(from: clock.now, count: 26).map(\.weatherCode))

        let pre = try built.blend(now: clock.now)
        XCTAssertEqual(report.hourly.count, pre.hourly.count)
        let enc = sortedEncoder()
        var overridden = pre.hourly
        ForecastBlender.applyNWSSky(hourly: &overridden, nwsHourly: pre.nwsHourly)
        RainAmountAgreement.apply(hourly: &overridden)
        XCTAssertEqual(try enc.encode(report.hourly), try enc.encode(overridden))
        for (shown, raw) in zip(report.hourly, pre.hourly) {
            XCTAssertEqual(shown.time, raw.time)
            XCTAssertEqual(shown.temperature, raw.temperature, accuracy: 1e-9, "temp \(shown.time)")
            XCTAssertEqual(shown.precipitationProbability ?? -1, raw.precipitationProbability ?? -1, accuracy: 1e-6, "pop \(shown.time)")
            let agreed = RainAmountAgreement.adjusted(amount: raw.precipitation, chancePercent: raw.precipitationProbability)
            XCTAssertEqual(shown.precipitation ?? -1, agreed ?? -1, accuracy: 1e-6, "precip \(shown.time)")
            XCTAssertEqual(shown.isDay, raw.isDay)
            if shown.weatherCode != raw.weatherCode {
                XCTAssertTrue((0...3).contains(raw.weatherCode) && (0...3).contains(shown.weatherCode))
            }
        }
        var daily = pre.daily
        ForecastBlender.raiseDailyChances(&daily, hourly: overridden, timeZone: report.timeZone, now: clock.now)
        XCTAssertEqual(try enc.encode(report.daily), try enc.encode(daily))
        XCTAssertEqual(try enc.encode(report.modelSeries), try enc.encode(pre.modelSeries))
        let issued = report.current.time
        let fromAgreed = ForecastSampler.records(location: "philadelphia", issued: issued, openMeteo: pre.om,
                                                 nwsHourly: pre.nwsHourly, blended: overridden)
        let fromShown = ForecastSampler.records(location: "philadelphia", issued: issued, openMeteo: pre.om,
                                                nwsHourly: pre.nwsHourly, blended: report.hourly)
        XCTAssertEqual(try enc.encode(fromAgreed), try enc.encode(fromShown))
    }

    func testNonUSHourlyAndCurrentMatchBlendWithoutOverride() async throws {
        let clock = TestClock(fixtureTime)
        let client = MockHTTPClient()
        let report = try await report(client: client, clock: clock, location: paris)
        XCTAssertFalse(client.requests.contains { $0.host == "api.weather.gov" })
        let full = try OpenMeteoResponse.decode(Fixture.data("om_paris"))
        let halves = full.splitPairHalves()
        let merged = OpenMeteoResponse.mergePair(
            a: try OpenMeteoResponse.decode(OpenMeteoResponse.encode(halves.a)),
            b: try OpenMeteoResponse.decode(OpenMeteoResponse.encode(halves.b)))
        var current = try XCTUnwrap(merged.currentConditions())
        let blended = ForecastBlender.blendHourly(openMeteo: merged, nwsHourly: [], now: clock.now,
                                                  minutely: merged.minutelyPrecipitation())
        applyIssuedHeadline(&current, at: clock.now, hourly: blended)
        current.weatherCode = Nowcast.reconcileCurrent(code: current.weatherCode,
                                                       minutely: merged.minutelyPrecipitation(),
                                                       now: clock.now, temperature: current.temperature)
        let enc = sortedEncoder()
        XCTAssertEqual(try enc.encode(report.hourly), try enc.encode(blended))
        XCTAssertEqual(try enc.encode(report.current), try enc.encode(current))
    }

    func testStaleNWSLeavesModelSkyCodes() async throws {
        let built = try skyFixture(hourlyText: "Mostly Cloudy", todayText: "Cloudy", currentCode: 0, dry: true)
        let generated = try XCTUnwrap(iso("2026-10-11T13:03:51Z"))
        let clock = TestClock(generated.addingTimeInterval(NWSPeriod.maxForecastAge + 1))
        let report = try await report(client: built.client, clock: clock, location: philadelphia)
        let full = try OpenMeteoResponse.decode(built.omData)
        let halves = full.splitPairHalves()
        let om = OpenMeteoResponse.mergePair(
            a: try OpenMeteoResponse.decode(OpenMeteoResponse.encode(halves.a)),
            b: try OpenMeteoResponse.decode(OpenMeteoResponse.encode(halves.b)))
        var current = try XCTUnwrap(om.currentConditions())
        let blended = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: [], now: current.time,
                                                  minutely: om.minutelyPrecipitation())
        if let headline = ForecastBlender.temperature(at: current.time, hourly: blended) {
            current.apparentTemperature += headline.temperature - current.temperature
            current.temperature = headline.temperature
        }
        current.weatherCode = Nowcast.reconcileCurrent(code: current.weatherCode,
                                                       minutely: om.minutelyPrecipitation(),
                                                       now: clock.now, temperature: current.temperature)
        XCTAssertEqual(report.current.weatherCode, current.weatherCode)
        XCTAssertEqual(report.current.weatherCode, 0)
        XCTAssertEqual(report.hourly.map(\.weatherCode), blended.map(\.weatherCode))
        XCTAssertFalse(report.hourly.contains { $0.weatherCode == 3 }, "stale Mostly Cloudy must not paint the hours")
    }

    func testPrecipitationCodesStayWhenNWSSaysSunny() async throws {
        let built = try protectedFixture()
        let clock = TestClock(fixtureTime)
        let report = try await report(client: built.client, clock: clock, location: philadelphia)
        XCTAssertEqual(report.current.weatherCode, 61)
        let pre = try built.blend(now: clock.now)
        for (shown, raw) in zip(report.hourly, pre.hourly) {
            XCTAssertEqual(shown.time, raw.time)
            XCTAssertEqual(shown.temperature, raw.temperature, accuracy: 1e-6, "temp \(shown.time)")
            XCTAssertEqual(shown.precipitationProbability ?? -1, raw.precipitationProbability ?? -1, accuracy: 1e-6, "pop \(shown.time)")
            let agreed = RainAmountAgreement.adjusted(amount: raw.precipitation, chancePercent: raw.precipitationProbability)
            XCTAssertEqual(shown.precipitation ?? -1, agreed ?? -1, accuracy: 1e-6, "precip \(shown.time)")
            XCTAssertEqual(shown.isDay, raw.isDay)
        }
        for code in [61, 71, 95, 45, 48] {
            let rawTimes = pre.hourly.filter { $0.weatherCode == code }.map(\.time)
            XCTAssertFalse(rawTimes.isEmpty, "fixture hour \(code)")
            for time in rawTimes {
                let shown = try XCTUnwrap(report.hourly.first { $0.time == time })
                XCTAssertEqual(shown.weatherCode, code)
            }
        }
    }

    // MARK: Fixtures

    private struct Built {
        var client: FixtureHTTP
        var omData: Data
        var hourlyData: Data
        var forecastData: Data
        /// `now` is the service clock. The blend lead follows that clock (#6). Model series still
        /// stamps `current.time`, matching WeatherService.
        func blend(now: Date) throws -> (om: OpenMeteoResponse, hourly: [HourlyForecast], daily: [DailyForecast],
                                nwsHourly: [NWSPeriod], modelSeries: [ModelSeries]) {
            // The service merges the encoded A/B halves, not the raw multi-model document.
            let full = try OpenMeteoResponse.decode(omData)
            let halves = full.splitPairHalves()
            let a = try OpenMeteoResponse.decode(OpenMeteoResponse.encode(halves.a))
            let b = try OpenMeteoResponse.decode(OpenMeteoResponse.encode(halves.b))
            let om = OpenMeteoResponse.mergePair(a: a, b: b)
            let current = try XCTUnwrap(om.currentConditions(), "current")
            let nwsHourly = try NWSPeriod.decodeList(hourlyData)
            let nwsDaily = try NWSPeriod.decodeList(forecastData)
            let tz = TimeZone(identifier: om.timezone) ?? TimeZone(secondsFromGMT: 0)!
            let hourly = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: nwsHourly, now: now,
                                                     minutely: om.minutelyPrecipitation())
            let daily = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: nwsDaily, timeZone: tz,
                                                   hourly: hourly, now: now)
            let series = ForecastBlender.modelSeries(openMeteo: om, nwsHourly: nwsHourly, blended: hourly,
                                                     now: current.time)
            return (om, hourly, daily, nwsHourly, series)
        }
    }

    /// OM current/hourly sky cleared, minutely dried, NWS hourly wording replaced, today's 12 h period set.
    private func skyFixture(hourlyText: String, todayText: String, currentCode: Int, dry: Bool) throws -> Built {
        var om = try json("om_philadelphia")
        var current = try dict(om["current"])
        current["weather_code"] = currentCode
        if dry { current["precipitation"] = 0 }
        om["current"] = current
        if dry, var minutes = om["minutely_15"] as? [String: Any] {
            zeroNumbers(&minutes, where: { $0.hasPrefix("precipitation") })
            om["minutely_15"] = minutes
        }
        var hourly = try dict(om["hourly"])
        zeroNumbers(&hourly, where: { $0.hasPrefix("weather_code") || $0.hasPrefix("precipitation") })
        om["hourly"] = hourly
        var daily = try dict(om["daily"])
        setNumbers(&daily, where: { $0.hasPrefix("weather_code") }, value: 3)
        zeroNumbers(&daily, where: {
            $0.hasPrefix("precipitation_probability") || $0.hasPrefix("precipitation_sum")
        })
        om["daily"] = daily

        var hours = try json("nws_hourly")
        try rewritePeriods(&hours) { period in
            period["shortForecast"] = hourlyText
        }
        var forecast = try json("nws_forecast")
        try rewritePeriods(&forecast) { period in
            guard period["name"] as? String == "Today" else { return }
            period["shortForecast"] = todayText
            if var pop = period["probabilityOfPrecipitation"] as? [String: Any] {
                pop["value"] = 0
                period["probabilityOfPrecipitation"] = pop
            }
        }
        return try pack(om: om, hourly: hours, forecast: forecast)
    }

    /// Five on-the-hour rows keep 61/71/95/45/48 under NWS "Sunny". The snow hour is below freezing.
    private func protectedFixture() throws -> Built {
        var om = try json("om_philadelphia")
        var current = try dict(om["current"])
        current["weather_code"] = 61
        om["current"] = current
        var hourly = try dict(om["hourly"])
        let origin = try XCTUnwrap(iso("2026-10-11T09:00:00-04:00"))
        let codes = [61, 71, 95, 45, 48]
        for (offset, code) in codes.enumerated() {
            let when = origin.addingTimeInterval(Double(offset) * 3600)
            let index = try hourIndex(hourly, at: when)
            setColumn(&hourly, variable: "weather_code", index: index, value: Double(code))
            setColumn(&hourly, variable: "precipitation_probability", index: index, value: 90)
            setColumn(&hourly, variable: "precipitation", index: index, value: 1)
            if code == 71 {
                setColumn(&hourly, variable: "temperature_2m", index: index, value: -5)
            }
        }
        om["hourly"] = hourly

        var hours = try json("nws_hourly")
        let stamps: Set<String> = [
            "2026-10-11T09:00:00-04:00", "2026-10-11T10:00:00-04:00", "2026-10-11T11:00:00-04:00",
            "2026-10-11T12:00:00-04:00", "2026-10-11T13:00:00-04:00"
        ]
        try rewritePeriods(&hours) { period in
            if let start = period["startTime"] as? String, stamps.contains(start) {
                period["shortForecast"] = "Sunny"
            }
        }
        return try pack(om: om, hourly: hours, forecast: try json("nws_forecast"))
    }

    private func pack(om: [String: Any], hourly: [String: Any], forecast: [String: Any]) throws -> Built {
        let omData = try JSONSerialization.data(withJSONObject: om)
        let hourlyData = try JSONSerialization.data(withJSONObject: hourly)
        let forecastData = try JSONSerialization.data(withJSONObject: forecast)
        // Round-trip through the same decoder the service uses, so a bad edit fails here.
        _ = try OpenMeteoResponse.decode(omData)
        _ = try NWSPeriod.decodeList(hourlyData)
        _ = try NWSPeriod.decodeList(forecastData)
        let client = FixtureHTTP(om: omData, hourly: hourlyData, forecast: forecastData)
        return Built(client: client, omData: omData, hourlyData: hourlyData, forecastData: forecastData)
    }

    /// Headline temperature and the blended header, the same replacement WeatherService applies.
    private func applyIssuedHeadline(_ current: inout CurrentConditions, at date: Date,
                                     hourly: [HourlyForecast]) {
        if let blended = ForecastBlender.temperature(at: date, hourly: hourly) {
            current.apparentTemperature += blended.temperature - current.temperature
            current.temperature = blended.temperature
        }
        if let header = ForecastBlender.blendedCurrent(at: date, hourly: hourly) {
            if let windSpeed = header.windSpeed { current.windSpeed = windSpeed }
            if let windGust = header.windGust { current.windGust = windGust }
            if let windDirection = header.windDirection { current.windDirection = windDirection }
            if let humidity = header.humidity { current.humidity = humidity }
            if let dewPoint = header.dewPoint { current.dewPoint = dewPoint }
            if let pressure = header.pressure { current.pressure = pressure }
            if let visibility = header.visibility { current.visibility = visibility }
        }
    }

    private func report(client: HTTPClient, clock: TestClock, location: WeatherLocation) async throws -> WeatherReport {
        let name = "nws-sky-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        suite.set(false, forKey: WinterConstants.totalsKey)
        suite.set(false, forKey: WinterConstants.displayKey)
        let service = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                                    now: { clock.now }, winterSettings: WinterSettings(defaults: suite))
        return try await service.report(for: location)
    }

    // MARK: JSON edits

    private func json(_ name: String) throws -> [String: Any] {
        guard let obj = try JSONSerialization.jsonObject(with: Fixture.data(name)) as? [String: Any] else {
            throw NSError(domain: "NWSSky", code: 1)
        }
        return obj
    }

    private func dict(_ value: Any?) throws -> [String: Any] {
        guard let obj = value as? [String: Any] else { throw NSError(domain: "NWSSky", code: 2) }
        return obj
    }

    private func rewritePeriods(_ root: inout [String: Any], _ edit: (inout [String: Any]) -> Void) throws {
        var props = try dict(root["properties"])
        guard var periods = props["periods"] as? [[String: Any]] else { throw NSError(domain: "NWSSky", code: 3) }
        for index in periods.indices {
            edit(&periods[index])
        }
        props["periods"] = periods
        root["properties"] = props
    }

    private func zeroNumbers(_ table: inout [String: Any], where include: (String) -> Bool) {
        setNumbers(&table, where: include, value: 0)
    }

    private func setNumbers(_ table: inout [String: Any], where include: (String) -> Bool, value: Double) {
        for key in table.keys where key != "time" && include(key) {
            guard var column = table[key] as? [Any] else { continue }
            for index in column.indices where !(column[index] is NSNull) {
                column[index] = value
            }
            table[key] = column
        }
    }

    private func setColumn(_ table: inout [String: Any], variable: String, index: Int, value: Double) {
        let models = ["best_match", "gfs_hrrr", "ecmwf_ifs025", "gfs_seamless", "icon_seamless"]
        for key in [variable] + models.map({ variable + "_" + $0 }) {
            guard var column = table[key] as? [Any], column.indices.contains(index), !(column[index] is NSNull) else { continue }
            column[index] = value
            table[key] = column
        }
    }

    private func hourIndex(_ hourly: [String: Any], at date: Date) throws -> Int {
        guard let times = hourly["time"] as? [Any] else { throw NSError(domain: "NWSSky", code: 4) }
        for (index, raw) in times.enumerated() {
            guard let number = raw as? NSNumber else { continue }
            if abs(number.doubleValue - date.timeIntervalSince1970) < 1 { return index }
        }
        throw NSError(domain: "NWSSky", code: 5)
    }

    // MARK: Small builders

    private func onTheHour(_ unix: TimeInterval) -> Date {
        Date(timeIntervalSince1970: TimeInterval((Int(unix) / 3600) * 3600))
    }

    private func hour(_ time: Date, _ code: Int, day: Bool = true, temp: Double = 15,
                      pop: Double = 10, precip: Double = 0) -> HourlyForecast {
        HourlyForecast(time: time, temperature: temp, apparentTemperature: temp,
                       precipitationProbability: pop, precipitation: precip, weatherCode: code, isDay: day)
    }

    private func nws(_ start: Date, _ text: String, hours: Double = 1) -> NWSPeriod {
        NWSPeriod(name: "", startTime: start, endTime: start.addingTimeInterval(hours * 3600), isDaytime: true,
                  temperatureC: 15, probabilityOfPrecipitation: nil, relativeHumidity: nil, windSpeedKmh: nil,
                  windDirection: nil, shortForecast: text, detailedForecast: "")
    }

    private func sampleCurrent(time: Date, code: Int, day: Bool) -> CurrentConditions {
        CurrentConditions(time: time, temperature: 15, apparentTemperature: 14, humidity: 60, dewPoint: 8,
                          weatherCode: code, isDay: day, precipitation: 0, cloudCover: 90, pressure: 1015,
                          windSpeed: 10, windDirection: 180, windGust: 16, visibility: 16000, uvIndex: 1)
    }

    private func iso(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    private func sortedEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

/// Serves Philadelphia Open-Meteo plus edited NWS forecast/hourly. Every other URL uses `MockHTTPClient`.
private final class FixtureHTTP: HTTPClient, @unchecked Sendable {
    let om: Data
    let hourly: Data
    let forecast: Data
    init(om: Data, hourly: Data, forecast: Data) {
        self.om = om
        self.hourly = hourly
        self.forecast = forecast
    }

    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        let host = url.host?.lowercased() ?? ""
        if host == "api.open-meteo.com" {
            let full = try OpenMeteoResponse.decode(om)
            let halves = full.splitPairHalves()
            let s = url.absoluteString
            let isB = s.contains("minutely_15") || s.contains("current=")
                || (s.contains("models=best_match") && !s.contains("models=best_match,"))
            return try OpenMeteoResponse.encode(isB ? halves.b : halves.a)
        }
        if url.absoluteString.contains("forecast/hourly") { return hourly }
        if host == "api.weather.gov", url.absoluteString.contains("/gridpoints/") { return forecast }
        return try await MockHTTPClient().get(url, headers: headers)
    }
}
