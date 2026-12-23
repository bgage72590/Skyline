import Foundation
import XCTest
@testable import SkylineCore

/// Place names in the golden files are only labels: their amounts aren't that place's record.
final class WinterTotalsTests: XCTestCase {
    func testGoldenHourlyAndDailyMatch() throws {
        let file = try JSONDecoder().decode(TotalsGolden.self, from: Fixture.data("winter-totals-golden"))
        for item in file.cases {
            let tz = TimeZone(identifier: item.timeZone)!
            let conus = item.name != "fairbanks_dec2025_no_nbm"
            var hours: [WinterHour] = []
            for i in item.times.indices {
                var profiles: [String: [Double?]] = [:]
                for (model, rows) in item.profileC where i < rows.count {
                    profiles[model] = rows[i]
                }
                hours.append(WinterTotals.hour(
                    time: Date(timeIntervalSince1970: item.times[i]),
                    gfsSnow: item.gfsSnowCm[i], iconSnow: item.iconSnowCm[i], nbmSnow: item.nbmSnowCm[i],
                    profiles: profiles, blendT2m: item.blendT2mC[i], inCONUS: conus))
            }
            for i in hours.indices {
                XCTAssertEqual(hours[i].kucheraCm ?? -1, item.expectedHourlyKucheraCm[i] ?? -1, accuracy: 1e-9, item.name)
                XCTAssertEqual(hours[i].mixCm ?? -1, item.expectedHourlyMixCm[i] ?? -1, accuracy: 1e-9, item.name)
            }
            let daily = WinterTotals.daily(hours: hours, timeZone: tz)
            for (day, expected) in item.expectedDaily {
                switch (daily[day], expected) {
                case (.insufficient?, nil): break
                case (.ready(let got)?, let want?):
                    XCTAssertEqual(got.kuchera, want.kuchera, accuracy: 1e-9, "\(item.name) \(day) kuchera")
                    XCTAssertEqual(got.mix, want.mix, accuracy: 1e-9, "\(item.name) \(day) mix")
                    XCTAssertEqual(got.eq7, want.eq7, accuracy: 1e-9, "\(item.name) \(day) eq7")
                    XCTAssertEqual(got.nbm ?? -1, want.nbm ?? -1, accuracy: 1e-9, "\(item.name) \(day) nbm")
                    XCTAssertEqual(got.validHours, want.validHours, "\(item.name) \(day) hours")
                default:
                    XCTFail("\(item.name) \(day) outcome \(String(describing: daily[day])) expected \(String(describing: expected))")
                }
            }
        }
    }

    func testKucheraSfcUsesSurfaceAndIsNotShown() {
        let warm = WinterTotals.hour(time: Date(timeIntervalSince1970: 1_700_000_000),
                                     gfsSnow: 1, iconSnow: 1, nbmSnow: nil,
                                     profiles: ["gfs_seamless": [-12, -18, -30],
                                                "icon_seamless": [-12, -18, -30],
                                                "ecmwf_ifs025": [-12, -18, -30]],
                                     blendT2m: 3, inCONUS: false)
        let cold = WinterTotals.hour(time: Date(timeIntervalSince1970: 1_700_000_000),
                                     gfsSnow: 1, iconSnow: 1, nbmSnow: nil,
                                     profiles: ["gfs_seamless": [-12, -18, -30],
                                                "icon_seamless": [-12, -18, -30],
                                                "ecmwf_ifs025": [-12, -18, -30]],
                                     blendT2m: -20, inCONUS: false)
        XCTAssertLessThan(warm.kucheraSfcCm ?? 0, warm.kucheraCm ?? 0)
        XCTAssertEqual(cold.kucheraSfcCm ?? -1, cold.kucheraCm ?? -2, accuracy: 1e-9)
        let tz = TimeZone(identifier: "America/New_York")!
        var repeated: [WinterHour] = []
        for time in hourEndings("2026-01-15", tz, count: 24) {
            var h = warm
            h.time = time
            repeated.append(h)
        }
        let outcomes = WinterTotals.daily(hours: repeated, timeZone: tz)
        guard case .ready(let total) = outcomes.values.first! else { return XCTFail("day") }
        XCTAssertLessThan(total.kucheraSfc, total.kuchera)
        var day = DailyForecast(date: WinterDates.startOfDay("2026-01-15", timeZone: tz)!, weatherCode: 71, high: 0, low: -2)
        day.snowfallSum = 1
        let applied = WinterTotals.apply(daily: [day], outcomes: outcomes, timeZone: tz,
                                         issued: day.date, gate: true)
        XCTAssertEqual(applied.daily[0].snowfallSum ?? 0, total.mix, accuracy: 1e-9)
        XCTAssertNotEqual(applied.daily[0].snowfallSum ?? 0, total.kucheraSfc, accuracy: 1e-6)
        XCTAssertEqual(applied.candidates[0].kucheraSfc ?? 0, total.kucheraSfc, accuracy: 1e-9)
    }

    func testSLRClampMatchesGoldenRange() {
        XCTAssertEqual(WinterTotals.slr(tmaxC: 40), WinterConstants.slrMin, accuracy: 1e-9)
        XCTAssertEqual(WinterTotals.slr(tmaxC: -40), WinterConstants.slrMax, accuracy: 1e-9)
        XCTAssertEqual(WinterConstants.slrMin, 5)
        XCTAssertEqual(WinterConstants.slrMax, 25)
        let pivot = WinterTotals.slr(tmaxC: WinterConstants.kucheraPivotK - 273.15)
        XCTAssertEqual(pivot, 12, accuracy: 1e-6)
    }

    func testECMWFSnowAndPartialProfilesAreIgnored() {
        let hour = WinterTotals.hour(time: Date(timeIntervalSince1970: 1_700_000_000),
                                     gfsSnow: 2, iconSnow: nil, nbmSnow: nil,
                                     profiles: ["gfs_seamless": [-5, nil, -20],
                                                "icon_seamless": [-4, -10, -20],
                                                "ecmwf_ifs025": [nil, nil, nil]],
                                     blendT2m: 1, inCONUS: true)
        XCTAssertEqual(hour.eq7Cm ?? 0, 2, accuracy: 1e-9)
        XCTAssertTrue(hour.valid)
        let none = WinterTotals.hour(time: Date(timeIntervalSince1970: 1_700_000_000),
                                     gfsSnow: nil, iconSnow: nil, nbmSnow: 3,
                                     profiles: ["gfs_seamless": [-5, -10, -20]],
                                     blendT2m: 0, inCONUS: true)
        XCTAssertFalse(none.valid)
        let noTemp = WinterTotals.hour(time: Date(timeIntervalSince1970: 1_700_000_000),
                                       gfsSnow: 1, iconSnow: 1, nbmSnow: nil,
                                       profiles: [:], blendT2m: nil, inCONUS: false)
        XCTAssertFalse(noTemp.valid)
    }

    func testAllNilProfilesFallBackToTwoMetreMinusThree() {
        let fallen = WinterTotals.hour(time: Date(timeIntervalSince1970: 1_700_000_000),
                                       gfsSnow: 1, iconSnow: 1, nbmSnow: nil,
                                       profiles: ["gfs_seamless": [nil, nil, nil]],
                                       blendT2m: 1, inCONUS: false)
        let direct = WinterTotals.hour(time: Date(timeIntervalSince1970: 1_700_000_000),
                                       gfsSnow: 1, iconSnow: 1, nbmSnow: nil,
                                       profiles: ["gfs_seamless": [-2, -2, -2],
                                                  "icon_seamless": [-2, -2, -2],
                                                  "ecmwf_ifs025": [-2, -2, -2]],
                                       blendT2m: 1, inCONUS: false)
        XCTAssertEqual(fallen.kucheraCm ?? -1, direct.kucheraCm ?? -2, accuracy: 1e-9)
    }

    func testDailyNBMNilOnlyWhenEveryHourIsNil() {
        let tz = TimeZone(identifier: "America/New_York")!
        let endings = hourEndings("2026-01-15", tz, count: 24)
        var hours: [WinterHour] = []
        for (i, time) in endings.enumerated() {
            let nbm: Double? = i < 10 ? nil : 1
            hours.append(WinterTotals.hour(time: time,
                                           gfsSnow: 1, iconSnow: 1, nbmSnow: nbm,
                                           profiles: fullProfile(-8), blendT2m: -8, inCONUS: true))
        }
        guard case .ready(let mixed) = WinterTotals.daily(hours: hours, timeZone: tz).values.first! else { return XCTFail() }
        XCTAssertNotNil(mixed.nbm)
        var allNil: [WinterHour] = []
        for time in endings {
            allNil.append(WinterTotals.hour(time: time,
                                            gfsSnow: 1, iconSnow: 1, nbmSnow: nil,
                                            profiles: fullProfile(-8), blendT2m: -8, inCONUS: true))
        }
        guard case .ready(let bare) = WinterTotals.daily(hours: allNil, timeZone: tz).values.first! else { return XCTFail() }
        XCTAssertNil(bare.nbm)
        XCTAssertEqual(bare.mix, bare.kuchera, accuracy: 1e-9)
    }

    func testShortDayDoesNotReplaceLegacy() {
        let tz = TimeZone(identifier: "America/Chicago")!
        let hours = hourEndings("2026-01-15", tz, count: 18).map { time in
            WinterTotals.hour(time: time,
                              gfsSnow: 2, iconSnow: 2, nbmSnow: 2,
                              profiles: fullProfile(-6), blendT2m: -6, inCONUS: true)
        }
        let outcomes = WinterTotals.daily(hours: hours, timeZone: tz)
        XCTAssertEqual(outcomes.count, 1)
        guard case .insufficient(let n) = outcomes.values.first! else { return XCTFail() }
        XCTAssertEqual(n, 18)
        var day = DailyForecast(date: WinterDates.startOfDay(outcomes.keys.first!, timeZone: tz)!, weatherCode: 71, high: 1, low: -1)
        day.snowfallSum = 4
        let applied = WinterTotals.apply(daily: [day], outcomes: outcomes, timeZone: tz, issued: day.date, gate: true)
        XCTAssertEqual(applied.daily[0].snowfallSum, 4)
        XCTAssertNil(applied.daily[0].legacySnowfallSum)
        XCTAssertNil(applied.candidates[0].mix)
        XCTAssertEqual(applied.candidates[0].shown, 4)
        XCTAssertFalse(applied.candidates[0].applied)
    }

    func testApplyMatchesDatesNotIndexesAcrossMidnight() {
        let tz = TimeZone(identifier: "America/New_York")!
        let jan24 = WinterDates.startOfDay("2026-01-24", timeZone: tz)!
        let jan25 = WinterDates.startOfDay("2026-01-25", timeZone: tz)!
        func block(_ start: Date, snow: Double) -> [WinterHour] {
            (0..<24).map { i in
                WinterTotals.hour(time: start.addingTimeInterval(Double(i + 1) * 3600),
                                  gfsSnow: snow, iconSnow: snow, nbmSnow: nil,
                                  profiles: fullProfile(-10), blendT2m: -10, inCONUS: false)
            }
        }
        let outcomes = WinterTotals.daily(hours: block(jan24, snow: 1) + block(jan25, snow: 3), timeZone: tz)
        var first = DailyForecast(date: jan25, weatherCode: 71, high: 0, low: -1)
        first.snowfallSum = 0.2
        var second = DailyForecast(date: jan25.addingTimeInterval(24 * 3600), weatherCode: 3, high: 2, low: 0)
        second.snowfallSum = 0.1
        let issued = jan25.addingTimeInterval(30 * 60)
        let applied = WinterTotals.apply(daily: [first, second], outcomes: outcomes, timeZone: tz, issued: issued, gate: true)
        guard case .ready(let day25) = outcomes["2026-01-25"]! else { return XCTFail() }
        XCTAssertEqual(applied.daily[0].snowfallSum ?? 0, day25.mix, accuracy: 1e-6)
        XCTAssertNotEqual(applied.daily[0].snowfallSum ?? 0, (outcomes["2026-01-24"]!).mixValue, accuracy: 0.1)
        XCTAssertEqual(applied.daily[0].legacySnowfallSum, 0.2)
        XCTAssertFalse(applied.candidates[1].applied)
        XCTAssertEqual(applied.candidates[0].lead, 0)
    }

    func testGateClosedKeepsNilCandidates() {
        let tz = TimeZone(identifier: "UTC")!
        let start = WinterDates.startOfDay("2026-02-01", timeZone: tz)!
        let hours = (0..<24).map { i in
            WinterTotals.hour(time: start.addingTimeInterval(Double(i + 1) * 3600),
                              gfsSnow: 1, iconSnow: 1, nbmSnow: 1,
                              profiles: fullProfile(-5), blendT2m: -5, inCONUS: true)
        }
        let outcomes = WinterTotals.daily(hours: hours, timeZone: tz)
        var day = DailyForecast(date: start, weatherCode: 3, high: 8, low: 2)
        day.snowfallSum = nil
        let applied = WinterTotals.apply(daily: [day], outcomes: outcomes, timeZone: tz, issued: start, gate: false)
        XCTAssertNil(applied.daily[0].snowfallSum)
        XCTAssertNil(applied.daily[0].legacySnowfallSum)
        XCTAssertNil(applied.candidates[0].kuchera)
        XCTAssertNil(applied.candidates[0].shown)
        let data = try? JSONEncoder().encode(applied.daily)
        let text = String(data: data ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(text.contains("legacySnowfallSum"))
    }

    func testLegacyKeyRoundTripsOnlyWhenPresent() throws {
        let tz = TimeZone(identifier: "UTC")!
        var day = DailyForecast(date: WinterDates.startOfDay("2026-02-02", timeZone: tz)!, weatherCode: 71, high: 0, low: -1)
        day.snowfallSum = 8
        day.legacySnowfallSum = 3
        let data = try JSONEncoder().encode(day)
        XCTAssertTrue(String(data: data, encoding: .utf8)!.contains("legacySnowfallSum"))
        let back = try JSONDecoder().decode(DailyForecast.self, from: data)
        XCTAssertEqual(back.legacySnowfallSum, 3)
        XCTAssertEqual(back.snowfallSum, 8)
    }

    func testGateNeedsColdAndWetInsideTheWindow() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let inside = now.addingTimeInterval(3600).timeIntervalSince1970
        let outside = now.addingTimeInterval(121 * 3600).timeIntervalSince1970
        let coldWet = try openMeteo(times: [inside], temp: [3], precip: [1], snow: [0])
        XCTAssertTrue(WinterTotals.gate(openMeteo: coldWet, now: now))
        let warm = try openMeteo(times: [inside], temp: [6], precip: [1], snow: [0])
        XCTAssertFalse(WinterTotals.gate(openMeteo: warm, now: now))
        let dry = try openMeteo(times: [inside], temp: [0], precip: [0], snow: [0])
        XCTAssertFalse(WinterTotals.gate(openMeteo: dry, now: now))
        let late = try openMeteo(times: [outside], temp: [-2], precip: [2], snow: [1])
        XCTAssertFalse(WinterTotals.gate(openMeteo: late, now: now))
        let hrrr = try openMeteo(times: [inside], temp: [10], precip: [0], snow: [0], hrrrTemp: 1, hrrrSnow: 0.2)
        XCTAssertTrue(WinterTotals.gate(openMeteo: hrrr, now: now))
    }

    func testGatePrecipAtTheThresholdStaysClosed() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let inside = now.addingTimeInterval(3600).timeIntervalSince1970
        let edge = try openMeteo(times: [inside], temp: [0], precip: [WinterConstants.gatePrecipMm], snow: [0])
        XCTAssertFalse(WinterTotals.gate(openMeteo: edge, now: now))
        let over = try openMeteo(times: [inside], temp: [0], precip: [WinterConstants.gatePrecipMm + 0.01], snow: [0])
        XCTAssertTrue(WinterTotals.gate(openMeteo: over, now: now))
    }

    func testKucheraSlopeChangesAtThePivot() {
        let above = WinterTotals.slr(tmaxC: 271.17 - 273.15)
        let below = WinterTotals.slr(tmaxC: 271.15 - 273.15)
        XCTAssertEqual(above, 12 + 2 * (271.16 - 271.17), accuracy: 1e-9)
        XCTAssertEqual(below, 12 + (271.16 - 271.15), accuracy: 1e-9)
        XCTAssertLessThan(above, 12)
        XCTAssertGreaterThan(below, 12)
    }

    func testSpringForwardDayCapsAtTwentyThreeHours() {
        let ny = TimeZone(identifier: "America/New_York")!
        let end = WinterDates.startOfDay("2026-03-09", timeZone: ny)!
        XCTAssertEqual(WinterDates.hoursElapsed(issued: end, day: "2026-03-08", timeZone: ny), 23, accuracy: 1e-6)
        let before = WinterDates.startOfDay("2026-03-08", timeZone: ny)!.addingTimeInterval(-60)
        XCTAssertEqual(WinterDates.hoursElapsed(issued: before, day: "2026-03-08", timeZone: ny), 0, accuracy: 1e-9)
    }

    func testLeadCountsLocalMidnights() {
        let tz = TimeZone(identifier: "America/Chicago")!
        let issued = WinterDates.startOfDay("2026-01-15", timeZone: tz)!
        let target = WinterDates.startOfDay("2026-01-17", timeZone: tz)!
        XCTAssertEqual(WinterDates.lead(from: issued, toDayStart: target, timeZone: tz), 2)
        XCTAssertEqual(WinterDates.lead(from: issued, toDayStart: issued, timeZone: tz), 0)
    }

    func testGateOpensOnSnowfallWhenPrecipitationIsMissing() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let inside = now.addingTimeInterval(3600).timeIntervalSince1970
        let hourly: [String: [Double]] = ["time": [inside], "temperature_2m_gfs_seamless": [0],
                                          "snowfall_gfs_seamless": [0.2]]
        let body: [String: Any] = ["latitude": 40.0, "longitude": -74.0, "timezone": "America/New_York",
                                   "utc_offset_seconds": -18000, "hourly": hourly]
        let decoded = try OpenMeteoResponse.decode(JSONSerialization.data(withJSONObject: body))
        XCTAssertTrue(WinterTotals.gate(openMeteo: decoded, now: now))
    }

    func testNBMProfileDoesNotVoteInTheColumn() {
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let voted = WinterTotals.hour(time: time, gfsSnow: 1, iconSnow: 1, nbmSnow: nil,
                                      profiles: ["gfs_seamless": [-20, -20, -20], "ncep_nbm_conus": [20, 20, 20]],
                                      blendT2m: -20, inCONUS: true)
        let alone = WinterTotals.hour(time: time, gfsSnow: 1, iconSnow: 1, nbmSnow: nil,
                                      profiles: ["gfs_seamless": [-20, -20, -20]],
                                      blendT2m: -20, inCONUS: true)
        XCTAssertEqual(voted.kucheraCm ?? -1, alone.kucheraCm ?? -2, accuracy: 1e-9)
    }

    func testApplyStopsAtTheFiveDayWindow() {
        let tz = TimeZone(identifier: "UTC")!
        let first = WinterDates.startOfDay("2026-01-10", timeZone: tz)!
        var forecasts: [DailyForecast] = []
        var hours: [WinterHour] = []
        for offset in 0..<6 {
            let start = first.addingTimeInterval(Double(offset) * 86400)
            var day = DailyForecast(date: start, weatherCode: 71, high: 0, low: -1)
            day.snowfallSum = 1
            forecasts.append(day)
            for ending in 1...24 {
                hours.append(WinterTotals.hour(time: start.addingTimeInterval(Double(ending) * 3600),
                                               gfsSnow: 2, iconSnow: 2, nbmSnow: nil,
                                               profiles: fullProfile(-8), blendT2m: -8, inCONUS: false))
            }
        }
        let applied = WinterTotals.apply(daily: forecasts, outcomes: WinterTotals.daily(hours: hours, timeZone: tz),
                                         timeZone: tz, issued: first, gate: true)
        XCTAssertEqual(applied.candidates.count, 5)
        XCTAssertEqual(forecasts[5].snowfallSum, applied.daily[5].snowfallSum)
        XCTAssertNotEqual(applied.daily[0].snowfallSum ?? 0, 1, accuracy: 1e-6)
        XCTAssertNil(applied.daily[5].legacySnowfallSum)
    }

    func testEmptyScorecardNamesEveryCandidateAndTheClimateDay() {
        let report = WinterScorer.report(samples: [])
        XCTAssertLessThanOrEqual(report.text.split(separator: "\n").count, 80)
        XCTAssertTrue(report.text.contains("1 AM-1 AM"))
        for name in WinterScorer.candidates {
            XCTAssertTrue(report.text.contains(name), name)
        }
    }

    func testHourEndingSurvivesDenverSpringForward() {
        let tz = TimeZone(identifier: "America/Denver")!
        let gap = Date(timeIntervalSince1970: 1_772_960_400) // 2026-03-08 09:00 UTC, the missing 02:00 MST
        let day = WinterDates.dayOfHourEnding(gap, timeZone: tz)
        XCTAssertEqual(day, "2026-03-08")
        let factory = WinterCalendarFactory(localeIdentifier: "th_TH", calendarIdentifier: .buddhist,
                                            deviceTimeZone: TimeZone(identifier: "Asia/Tokyo")!)
        XCTAssertEqual(WinterDates.dayString(gap, timeZone: tz, factory: factory), "2026-03-08")
    }

    func testHoursElapsedUsesUnixAcrossDST() {
        let ny = TimeZone(identifier: "America/New_York")!
        let spring = Date(timeIntervalSince1970: 1_772_955_000) // 2026-03-08 07:30 UTC
        XCTAssertEqual(WinterDates.hoursElapsed(issued: spring, day: "2026-03-08", timeZone: ny), 2.5, accuracy: 1e-9)
        let afterFall = Date(timeIntervalSince1970: 1_762_149_600) // 2025-11-03 06:00 UTC, after the 25 h day
        XCTAssertEqual(WinterDates.hoursElapsed(issued: afterFall, day: "2025-11-02", timeZone: ny), 25, accuracy: 1e-6)
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let utcAfternoon = Date(timeIntervalSince1970: 1_769_353_200) // 2026-01-25 15:00 UTC = Jan 26 00:00 JST
        XCTAssertEqual(WinterDates.dayString(utcAfternoon, timeZone: tokyo), "2026-01-26")
        XCTAssertEqual(WinterDates.dayOfHourEnding(utcAfternoon, timeZone: tokyo), "2026-01-25")
    }

    func testRataDieBreaksOnAMissingDay() {
        let a = WinterDates.rataDie("2026-01-24")!
        let b = WinterDates.rataDie("2026-01-25")!
        let c = WinterDates.rataDie("2026-01-26")!
        XCTAssertEqual(b - a, 1)
        XCTAssertEqual(c - a, 2)
    }

    func testModelKindBoundaries() {
        XCTAssertEqual(WinterTotals.modelKind(precipMM: 0, snowCm: 1, tempC: -1), PrecipKind.none)
        XCTAssertEqual(WinterTotals.modelKind(precipMM: 1, snowCm: 0.7, tempC: 0), .snow)
        XCTAssertEqual(WinterTotals.modelKind(precipMM: 1, snowCm: 0, tempC: 0), .rain)
        XCTAssertEqual(WinterTotals.modelKind(precipMM: 1, snowCm: 0.3, tempC: 0), .mix)
        XCTAssertEqual(WinterTotals.modelKind(precipMM: 1, snowCm: 0.7, tempC: nil), .mix)
        XCTAssertEqual(WinterTotals.modelKind(precipMM: 1, snowCm: 0.7, tempC: 4), .rain)
    }

    func testWholeRequestCParses() throws {
        let parsed = try XCTUnwrap(OpenMeteoWinter.parse(Fixture.data("winter-request-c-philadelphia-20261128")))
        XCTAssertEqual(parsed.timezone, "America/New_York")
        XCTAssertEqual(parsed.times.count, 120)
        XCTAssertTrue(parsed.hasNBM)
        XCTAssertEqual(parsed.t850["ncep_nbm_conus"]?.count, 120)
        XCTAssertEqual(parsed.t850["ncep_nbm_conus"]?.allSatisfy { $0 == nil }, true)
        XCTAssertEqual(parsed.t700["ncep_nbm_conus"]?.allSatisfy { $0 == nil }, true)
        XCTAssertEqual(parsed.t500["ncep_nbm_conus"]?.allSatisfy { $0 == nil }, true)
        let hours = WinterTotals.hours(from: parsed, blendHourly: [], inCONUS: true)
        let days = WinterTotals.daily(hours: hours, timeZone: TimeZone(identifier: "America/New_York")!)
        var ready: [Int] = []
        var short: [Int] = []
        for outcome in days.values {
            switch outcome {
            case .ready(let total): ready.append(total.validHours)
            case .insufficient(let n): short.append(n)
            }
        }
        // The first local day has 23 valid hours and still counts as ready (the floor is 20). The last hour lands on a following day.
        XCTAssertEqual(ready.sorted(), [23, 24, 24, 24, 24])
        XCTAssertEqual(short, [1])
    }

    func testTypeHoursJoinTheIssuanceToTheObservedHour() {
        let issued = Date(timeIntervalSince1970: 1_769_450_400)
        let end = WinterTotals.nextHourEnding(issued)
        let stamp = String(Int(end.timeIntervalSince1970))
        let forecast = WinterHourlyRow(key: "k", hour: Int(issued.timeIntervalSince1970 / 3600), issuedAt: issued,
                                      model: "s" + String(repeating: "n", count: 47),
                                      nws: "z" + String(repeating: "n", count: 47), qa: false)
        let obs = WinterObsHourlyRow(key: "k", issuedAt: issued, hours: [stamp: "s"])
        let report = WinterScorer.report(samples: [], types: WinterScorer.typeHours(forecasts: [forecast], observations: [obs]))
        XCTAssertEqual(report.typeModel["0-6:ss"], 1)
        XCTAssertEqual(report.typeNWS["0-6:zs"], 1)
        XCTAssertTrue(report.text.contains("type model n=1"))
        XCTAssertTrue(report.text.contains("type nws n=1"))
    }

    func testTypeHoursSkipQARows() {
        let issued = Date(timeIntervalSince1970: 1_769_450_400)
        let end = WinterTotals.nextHourEnding(issued)
        let stamp = String(Int(end.timeIntervalSince1970))
        let hour = Int(issued.timeIntervalSince1970 / 3600)
        let qa = WinterHourlyRow(key: "qa", hour: hour, issuedAt: issued,
                                model: "s" + String(repeating: "n", count: 47),
                                nws: "z" + String(repeating: "n", count: 47), qa: true)
        let live = WinterHourlyRow(key: "live", hour: hour, issuedAt: issued,
                                  model: "r" + String(repeating: "n", count: 47),
                                  nws: "r" + String(repeating: "n", count: 47), qa: false)
        let obs = [
            WinterObsHourlyRow(key: "qa", issuedAt: issued, hours: [stamp: "s"]),
            WinterObsHourlyRow(key: "live", issuedAt: issued, hours: [stamp: "r"]),
        ]
        let report = WinterScorer.report(samples: [], types: WinterScorer.typeHours(forecasts: [qa, live], observations: obs))
        XCTAssertNil(report.typeModel["0-6:ss"])
        XCTAssertNil(report.typeNWS["0-6:zs"])
        XCTAssertEqual(report.typeModel["0-6:rr"], 1)
        XCTAssertEqual(report.typeNWS["0-6:rr"], 1)
    }

    func testRequestCParserKeepsNBMNullProfilesOutOfTheColumn() throws {
        let withNBM = try XCTUnwrap(OpenMeteoWinter.parse(Fixture.data("winter-open-meteo-c-nbm")))
        XCTAssertTrue(withNBM.hasNBM)
        XCTAssertEqual(withNBM.t850["ncep_nbm_conus"]?.count, 3)
        XCTAssertTrue(withNBM.snow["ecmwf_ifs025"] != nil)
        let hours = WinterTotals.hours(from: withNBM, blendHourly: [], inCONUS: true)
        XCTAssertEqual(hours.count, 3)
        XCTAssertNotNil(hours[0].kucheraCm)
        XCTAssertNil(hours[1].nbmCm)
        let without = try XCTUnwrap(OpenMeteoWinter.parse(Fixture.data("winter-open-meteo-c-no-nbm")))
        XCTAssertFalse(without.hasNBM)
        XCTAssertNil(without.snow["ncep_nbm_conus"])
    }

    func testCONUSModelsFollowTheExistingOutline() {
        func url(_ name: String, _ c: Coordinate, country: String?, code: String? = nil) -> String {
            let place = WeatherLocation(name: name, country: country, coordinate: c, countryCode: code)
            return Endpoints.openMeteoWinter(c, inCONUS: place.isInCONUS).absoluteString
        }
        let inside = [
            url("Philadelphia", Coordinate(latitude: 39.95, longitude: -75.17), country: "United States", code: "US"),
            url("Key West", Coordinate(latitude: 24.55, longitude: -81.78), country: "United States", code: "US"),
            url("Seattle", Coordinate(latitude: 47.61, longitude: -122.33), country: "United States", code: "US"),
            url("Eastport", Coordinate(latitude: 44.91, longitude: -66.99), country: "United States", code: "US"),
            url("My Location", Coordinate(latitude: 40.0, longitude: -75.2), country: nil),
        ]
        let outside = [
            url("Fairbanks", Coordinate(latitude: 64.84, longitude: -147.72), country: "United States", code: "US"),
            url("Anchorage", Coordinate(latitude: 61.22, longitude: -149.90), country: "United States", code: "US"),
            url("Honolulu", Coordinate(latitude: 21.31, longitude: -157.86), country: "United States", code: "US"),
            url("San Juan", Coordinate(latitude: 18.47, longitude: -66.11), country: "United States", code: "US"),
            url("Vancouver", Coordinate(latitude: 49.28, longitude: -123.12), country: "Canada", code: "CA"),
            url("Toronto", Coordinate(latitude: 43.65, longitude: -79.38), country: "Canada", code: "CA"),
            url("Tijuana", Coordinate(latitude: 32.51, longitude: -117.04), country: "Mexico", code: "MX"),
        ]
        for u in inside { XCTAssertTrue(u.contains("ncep_nbm_conus"), u) }
        for u in outside { XCTAssertFalse(u.contains("ncep_nbm_conus"), u) }
        XCTAssertFalse(ForecastModel.allCases.contains { $0.rawValue == "ncep_nbm_conus" })
    }

    private func hourEndings(_ day: String, _ timeZone: TimeZone, count: Int) -> [Date] {
        let start = WinterDates.startOfDay(day, timeZone: timeZone)!
        return (1...count).map { start.addingTimeInterval(Double($0) * 3600) }
    }

    private func fullProfile(_ t: Double) -> [String: [Double?]] {
        let row: [Double?] = [t, t - 4, t - 16]
        return ["gfs_seamless": row, "icon_seamless": row, "ecmwf_ifs025": row]
    }

    private func openMeteo(times: [Double], temp: [Double?], precip: [Double?], snow: [Double?],
                           hrrrTemp: Double? = nil, hrrrSnow: Double? = nil) throws -> OpenMeteoResponse {
        var hourly: [String: [Double?]] = ["time": times, "temperature_2m_gfs_seamless": temp,
                                           "precipitation_gfs_seamless": precip, "snowfall_gfs_seamless": snow]
        if let hrrrTemp { hourly["temperature_2m_gfs_hrrr"] = [hrrrTemp] }
        if let hrrrSnow { hourly["snowfall_gfs_hrrr"] = [hrrrSnow] }
        let body: [String: Any] = ["latitude": 40.0, "longitude": -74.0, "timezone": "America/New_York",
                                   "utc_offset_seconds": -18000, "hourly": hourly]
        let data = try JSONSerialization.data(withJSONObject: body)
        return try OpenMeteoResponse.decode(data)
    }
}

private extension WinterDayOutcome {
    var mixValue: Double {
        if case .ready(let total) = self { return total.mix }
        return -999
    }
}

private struct TotalsGolden: Decodable {
    struct Day: Decodable {
        var kuchera: Double
        var mix: Double
        var eq7: Double
        var nbm: Double?
        var validHours: Int
    }
    struct Case: Decodable {
        var name: String
        var timeZone: String
        var times: [Double]
        var gfsSnowCm: [Double?]
        var iconSnowCm: [Double?]
        var nbmSnowCm: [Double?]
        var profileC: [String: [[Double?]]]
        var blendT2mC: [Double?]
        var expectedHourlyKucheraCm: [Double?]
        var expectedHourlyMixCm: [Double?]
        var expectedDaily: [String: Day?]
    }
    var cases: [Case]
}

final class NWSGridTests: XCTestCase {
    func testSyntheticRawSumsMatchTheExpectedFile() throws {
        let tz = TimeZone(identifier: "America/New_York")!
        let grid = try XCTUnwrap(NWSGrid.parse(Fixture.data("winter-nws-grid-synthetic"), timeZone: tz))
        let expected = try JSONDecoder().decode(GridExpected.self, from: Fixture.data("winter-nws-grid-synthetic-expected"))
        for (day, cm) in expected.snowfallCmByLocalDay {
            XCTAssertEqual(grid.snow.rawByDay[day] ?? -1, cm, accuracy: 1e-6, day)
        }
        for (day, mm) in expected.iceMmByLocalDay {
            XCTAssertEqual(grid.ice.rawByDay[day] ?? -1, mm, accuracy: 1e-6, day)
        }
        for (day, mm) in expected.qpfMmByLocalDay {
            XCTAssertEqual(grid.qpf.rawByDay[day] ?? -1, mm, accuracy: 1e-6, day)
        }
        XCTAssertLessThan(grid.snow.coveredHours["2026-01-24"] ?? 99, 20)
        XCTAssertNil(grid.snow.qualified()["2026-01-24"])
        XCTAssertNotNil(grid.snow.qualified()["2026-01-25"])
        XCTAssertLessThan(grid.ice.coveredHours["2026-01-25"] ?? 99, 20)
        XCTAssertNil(grid.ice.qualified()["2026-01-25"])
        for (stamp, name) in expected.hourlyTypeSamples {
            let date = try XCTUnwrap(NWSDate.parse(stamp))
            XCTAssertEqual(grid.kind(at: date).rawValue, kind(name).rawValue, stamp)
        }
    }

    func testWrongUnitAndNilIntervalsDoNotCount() {
        let tz = TimeZone(identifier: "UTC")!
        let bad = """
        {"properties":{"snowfallAmount":{"uom":"wmoUnit:inch","values":[{"validTime":"2026-01-25T00:00:00+00:00/PT24H","value":10}]}}}
        """
        let parsed = NWSGrid.parse(Data(bad.utf8), timeZone: tz)
        XCTAssertEqual(parsed?.snow.qualified().isEmpty, true)
        XCTAssertEqual(parsed?.snow.rawByDay.isEmpty, true)
        let nilValue = """
        {"properties":{"snowfallAmount":{"uom":"wmoUnit:mm","values":[{"validTime":"2026-01-25T00:00:00+00:00/PT24H","value":null},{"validTime":"2026-01-26T00:00:00+00:00/PT24H","value":0}]}}}
        """
        let zeros = NWSGrid.parse(Data(nilValue.utf8), timeZone: tz)!
        XCTAssertNil(zeros.snow.coveredHours["2026-01-25"])
        XCTAssertEqual(zeros.snow.coveredHours["2026-01-26"] ?? 0, 24, accuracy: 1e-6)
        XCTAssertEqual(zeros.snow.qualified()["2026-01-26"] ?? -1, 0, accuracy: 1e-9)
    }

    func testDurations() {
        XCTAssertEqual(NWSGrid.duration("PT6H"), 6 * 3600)
        XCTAssertEqual(NWSGrid.duration("PT30M"), 1800)
        XCTAssertEqual(NWSGrid.duration("P1DT12H"), 36 * 3600)
        XCTAssertNil(NWSGrid.duration("nope"))
    }

    private func kind(_ name: String) -> PrecipKind {
        switch name {
        case "snow": .snow
        case "mix": .mix
        case "freezing": .freezing
        case "sleet": .sleet
        default: PrecipKind.none
        }
    }
}

private struct GridExpected: Decodable {
    var snowfallCmByLocalDay: [String: Double]
    var iceMmByLocalDay: [String: Double]
    var qpfMmByLocalDay: [String: Double]
    var hourlyTypeSamples: [String: String]
}

final class WinterObservationTests: XCTestCase {
    func testMetarFixtureTokens() throws {
        struct File: Decodable { struct Row: Decodable { var raw: String; var expect: String }; var samples: [Row] }
        let file = try JSONDecoder().decode(File.self, from: Fixture.data("winter-metar-samples"))
        for row in file.samples {
            XCTAssertEqual(WinterObservations.precipKind(rawOb: row.raw)?.rawValue, row.expect, row.raw)
        }
    }

    func testMetarIgnoresVicinityRecentAndFreezingFogAlone() {
        XCTAssertEqual(WinterObservations.precipKind(rawOb: "-SN"), .snow)
        XCTAssertEqual(WinterObservations.precipKind(rawOb: "+SN"), .snow)
        XCTAssertEqual(WinterObservations.precipKind(rawOb: "FZFG"), nil)
        XCTAssertEqual(WinterObservations.precipKind(rawOb: "VCSH"), nil)
        XCTAssertEqual(WinterObservations.precipKind(rawOb: "NSW"), PrecipKind.none)
        XCTAssertEqual(PrecipKind.worst([.rain, .snow]), .mix)
        XCTAssertEqual(PrecipKind.worst([.freezing, .snow]), .freezing)
        XCTAssertEqual(PrecipKind.worst([.sleet, .mix]), .sleet)
    }

    func testHourEndingKeepsTheExactHour() {
        let exact = Date(timeIntervalSince1970: 3_600 * 100)
        XCTAssertEqual(WinterDates.hourEnding(exact), exact)
        let mid = exact.addingTimeInterval(10)
        XCTAssertEqual(WinterDates.hourEnding(mid), exact.addingTimeInterval(3600))
        let obs = [WinterMetarOb(stationID: "KPHL", time: mid, raw: "-SN", kind: .snow),
                   WinterMetarOb(stationID: "KPHL", time: mid.addingTimeInterval(20), raw: "FZRA", kind: .freezing)]
        XCTAssertEqual(WinterObservations.hourlyKinds(obs)[exact.addingTimeInterval(3600)], .freezing)
    }

    func testStationIDCandidates() {
        XCTAssertEqual(WinterObservations.stationIDCandidates("KPHL"), ["PHL", "KPHL"])
        XCTAssertEqual(WinterObservations.stationIDCandidates("kphl"), ["PHL", "KPHL"])
        XCTAssertEqual(WinterObservations.stationIDCandidates("PAFA"), ["PAFA"])
        XCTAssertEqual(WinterObservations.stationIDCandidates("PHNL"), ["PHNL"])
        XCTAssertEqual(WinterObservations.stationIDCandidates("TJSJ"), ["TJSJ"])
        XCTAssertNil(WinterObservations.stationIDCandidates("FAI"))
        XCTAssertNil(WinterObservations.stationIDCandidates("PHL"))
        XCTAssertNil(WinterObservations.stationIDCandidates(""))
    }

    /// The shape of live answers from the Iowa archive. The amounts aren't Philadelphia's record.
    func testIEMSamples() throws {
        let root = try JSONSerialization.jsonObject(with: Fixture.data("winter-iem-daily-samples")) as! [String: Any]
        let phl = try JSONSerialization.data(withJSONObject: root["phl_20260125"]!)
        guard case .row(let snow, let precip) = WinterObservations.parseDaily(phl)! else { return XCTFail() }
        XCTAssertEqual(snow, 15.1)
        XCTAssertEqual(precip, 1.26)
        let pending = try JSONSerialization.data(withJSONObject: root["phl_not_yet_20261128"]!)
        guard case .row(let later, _) = WinterObservations.parseDaily(pending)! else { return XCTFail() }
        XCTAssertNil(later)
        let trace = try JSONSerialization.data(withJSONObject: root["pafa_trace_20261127"]!)
        guard case .row(let marker, _) = WinterObservations.parseDaily(trace)! else { return XCTFail() }
        XCTAssertEqual(marker, 0.0001)
        let empty = try JSONSerialization.data(withJSONObject: root["fai_wrong_id_empty"]!)
        guard case .empty = WinterObservations.parseDaily(empty)! else { return XCTFail() }
        let station = """
        {"data":[{"network":"NY_ASOS"},{"network":"NY_COOP"}]}
        """.data(using: .utf8)!
        XCTAssertEqual(WinterObservations.asosNetwork(station), "NY_ASOS")
        let bare = #"{"network":"AK_ASOS"}"#.data(using: .utf8)!
        XCTAssertEqual(WinterObservations.asosNetwork(bare), "AK_ASOS")
    }

    func testObservationTiming() {
        let tz = TimeZone(identifier: "America/New_York")!
        let tooSoon = Date(timeIntervalSince1970: 1_769_316_000) // 2026-01-25 12:00 UTC, still on D
        XCTAssertEqual(WinterObservations.timing(day: "2026-01-25", timeZone: tz, now: tooSoon), .tooSoon)
        let retry = WinterDates.startOfDay("2026-01-26", timeZone: tz)!.addingTimeInterval(7 * 3600)
        XCTAssertEqual(WinterObservations.timing(day: "2026-01-25", timeZone: tz, now: retry), .retry)
        let deadline = WinterDates.startOfDay("2026-01-28", timeZone: tz)!
        XCTAssertEqual(WinterObservations.timing(day: "2026-01-25", timeZone: tz, now: deadline), .deadline)
    }

    func testAWCMetarUnixAndISO() throws {
        let body = """
        [{"icaoId":"KPHL","obsTime":1769000000,"rawOb":"METAR KPHL 251200Z 01010KT 1SM -SN OVC010"},
         {"icaoId":"KPHL","obsTime":"2026-01-25T13:10:00Z","rawOb":"SPECI KPHL 251310Z 02010KT 1SM FZRA"}]
        """.data(using: .utf8)!
        let obs = WinterObservations.parseMetars(body)
        XCTAssertEqual(obs.count, 2)
        XCTAssertEqual(obs[0].kind, .snow)
        XCTAssertEqual(obs[1].kind, .freezing)
        XCTAssertEqual(obs[1].time, NWSDate.parse("2026-01-25T13:10:00Z"))
    }
}

final class WinterScorerTests: XCTestCase {
    private let asserted = ["MAE", "RMSE", "bias", "n_event_days", "n_storms", "storm_MAE", "storm_bias"]
    private let thresholds = [1, 3, 6]

    func testGoldenLeadMetrics() throws {
        let file = try JSONDecoder().decode(ScorerGolden.self, from: Fixture.data("winter-scorer-golden"))
        let map = ["cur7_blend": "old7", "kuchera": "kuchera", "nbm": "nbm", "nbm_kuch_50_50": "mix"]
        let samples = file.rows.map { row in
            WinterScoreSample(lead: row.lead, key: row.city, day: row.date, obsIn: row.obsIn,
                              values: ["old7": row.cur7_blend, "kuchera": row.kuchera, "nbm": row.nbm, "mix": row.nbm_kuch_50_50])
        }
        let report = WinterScorer.report(samples: samples, candidates: ["old7", "kuchera", "nbm", "mix"])
        for (leadName, table) in [("0", file.expected.lead0), ("1", file.expected.lead1)] {
            let lead = Int(leadName)!
            for (goldenName, metrics) in table {
                let ours = report.byLead[lead]?[map[goldenName]!] ?? [:]
                for key in keys(in: metrics) {
                    XCTAssertEqual(ours[key] ?? .nan, metrics[key] ?? .nan, accuracy: 1e-6, "lead \(lead) \(goldenName) \(key)")
                }
            }
        }
        XCTAssertTrue(report.lead0Early["old7"] == nil || (report.lead0Early["old7"]?["n_event_days"] ?? 0) == 0)
        XCTAssertTrue(report.lead0Partly["old7"] == nil || (report.lead0Partly["old7"]?["n_event_days"] ?? 0) == 0)
    }

    func testTraceQAStormGapAndThinText() {
        let quiet = WinterScoreSample(lead: 0, key: "a", day: "2026-01-01", obsIn: 0.04,
                                      values: ["old7": 0.1, "mix": 0.1])
        let event = WinterScoreSample(lead: 0, key: "a", day: "2026-01-02", obsIn: 2,
                                      hoursElapsed: 8, values: ["old7": 1, "mix": 1])
        let gap = WinterScoreSample(lead: 0, key: "a", day: "2026-01-04", obsIn: 2,
                                    values: ["old7": 1])
        let qa = WinterScoreSample(lead: 0, key: "a", day: "2026-01-05", obsIn: 9, qa: true, values: ["old7": 9, "mix": 9])
        let unscored = WinterScoreSample(lead: 0, key: "a", day: "2026-01-06", obsIn: nil, values: ["old7": 1, "mix": 1])
        let report = WinterScorer.report(samples: [quiet, event, gap, qa, unscored],
                                         candidates: ["old7", "mix", "kucheraSfc"])
        XCTAssertEqual(report.nQA, 1)
        XCTAssertEqual(report.nUnscoreable, 1)
        XCTAssertEqual(report.byLead[0]?["old7"]?["n_event_days"], 2)
        XCTAssertGreaterThan(report.stormsExcluded["0.mix"] ?? 0, 0)
        XCTAssertEqual(report.byLead[0]?["mix"]?["n_storms"], 1)
        XCTAssertEqual(report.lead0Partly["old7"]?["n_event_days"], 1)
        XCTAssertLessThanOrEqual(report.text.split(separator: "\n").count, 80)
        XCTAssertTrue(report.text.contains("1 AM-1 AM"))
        XCTAssertTrue(report.text.contains("(partly observed)"))
        XCTAssertTrue(report.text.contains("(thin)"))
        XCTAssertTrue(report.text.contains("kucheraSfc"))
    }

    func testTypeAndIceCounts() {
        let hours = [
            WinterTypeHour(leadHours: 2, model: .snow, nws: .freezing, observed: .snow),
            WinterTypeHour(leadHours: 10, model: .rain, nws: PrecipKind.none, observed: .rain),
        ]
        let report = WinterScorer.report(samples: [], ice: [WinterIceSample(nwsIceMm: 1, observedFreezing: true),
                                                            WinterIceSample(nwsIceMm: 0, observedFreezing: true),
                                                            WinterIceSample(nwsIceMm: 2, observedFreezing: false)],
                                        types: hours)
        XCTAssertEqual(report.iceHit, 1)
        XCTAssertEqual(report.iceMiss, 1)
        XCTAssertEqual(report.iceFA, 1)
        XCTAssertEqual(report.typeModel["0-6:ss"], 1)
        XCTAssertEqual(report.typeNWS["0-6:zs"], 1)
        XCTAssertEqual(report.typeModel["6-24:rr"], 1)
    }

    private func keys(in metrics: [String: Double]) -> [String] {
        var keys = asserted
        for t in thresholds {
            keys += ["n_obs>=\(t)", "capture>=\(t)", "hit>=\(t)", "miss>=\(t)", "fa>=\(t)", "miss_rate>=\(t)", "far>=\(t)"]
        }
        keys += ["n_storms>=3", "n_storms>=6", "storm_capture>=3", "storm_capture>=6"]
        return keys.filter { metrics[$0] != nil }
    }
}

private struct ScorerGolden: Decodable {
    struct Row: Decodable {
        var lead: Int
        var city: String
        var date: String
        var obsIn: Double
        var cur7_blend: Double
        var kuchera: Double
        var nbm: Double
        var nbm_kuch_50_50: Double
    }
    struct Expected: Decodable {
        var lead0: [String: [String: Double]]
        var lead1: [String: [String: Double]]
    }
    var rows: [Row]
    var expected: Expected
}
