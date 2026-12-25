import Foundation
import XCTest
@testable import SkylineCore

/// A rain icon goes by the chance printed under it. Where a city's chance is calibrated, that is the
/// calibrated one: the icons used to be settled on the blend's chance and the number then moved without them.
final class RainIconCalibrationTests: XCTestCase {
    private let start = SyntheticReply.midnight
    private let utc = TimeZone(secondsFromGMT: 0)!
    /// A city whose rain comes more often than the blend says: 25% shows as 53%.
    private let raising = PopCurve(a: 1.2, b: 1)
    /// A city whose blend cries rain: 50% shows as 18%.
    private let lowering = PopCurve(a: -1.5, b: 1)

    // MARK: One cutoff

    func testOneCutoffForTheBlendedAndTheCalibratedChance() {
        XCTAssertEqual(ForecastBlender.hourlyPrecipitationIconMinPoP, 35)
        XCTAssertEqual(ForecastBlender.dailyPrecipitationIconMinPoP, 30)
        XCTAssertEqual(HourlyDisplay.popCutoff, 20)
        // The line itself: a dry sky a day ahead turns to rain at the cutoff and not a point under it.
        func icon(_ chance: Double) -> Int {
            ForecastBlender.hourlyIcon(modelCode: 2, precipitationProbability: chance, precipitation: 0, snowfall: nil,
                                       temperature: 12, leadHours: 24, iconMinPoP: ForecastBlender.hourlyPrecipitationIconMinPoP)
        }
        XCTAssertEqual(icon(34.9), 2)
        XCTAssertEqual(icon(35), 61)
    }

    // MARK: Hour by hour

    /// One hour of a scene: what the model said, the icon the blend settles on, and the icon once the chance
    /// has been calibrated.
    private struct Hour {
        var index: Int
        var code: Double
        var chance: Double
        var amount: Double = 0
        var temperature: Double = 12
        var blended: Int
        var shown: Int
        var why: String
    }

    /// The scene as one model's reply, blended at its first hour, then calibrated and re-decided as the
    /// forecast path does.
    private func check(_ scene: [Hour], curve: PopCurve, file: StaticString = #filePath, line: UInt = #line) throws {
        let count = (scene.map(\.index).max() ?? 0) + 2
        var built = SyntheticReply(start: start, hours: count, at: RainTestPlace.fairbanks)
        var codes = [Double?](repeating: 3, count: count)
        var chances = [Double?](repeating: 0, count: count)
        var amounts = [Double?](repeating: 0, count: count)
        var temperatures = [Double?](repeating: 12, count: count)
        for hour in scene {
            codes[hour.index] = hour.code
            chances[hour.index] = hour.chance
            amounts[hour.index] = hour.amount
            temperatures[hour.index] = hour.temperature
        }
        built.add(.bestMatch, chance: chances, amount: amounts, code: codes)
        built.set("temperature_2m", .bestMatch, temperatures)
        let reply = built.response

        let blended = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: start)
        XCTAssertEqual(blended.count, count, file: file, line: line)
        var shown = blended
        PopCalibration.apply(hourly: &shown, curve: curve, issued: start)
        ForecastBlender.reconcileIcons(&shown, openMeteo: reply, now: start)

        for hour in scene {
            let before = blended[hour.index], after = shown[hour.index]
            XCTAssertEqual(try XCTUnwrap(before.precipitationProbability), hour.chance, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(before.weatherCode, hour.blended, "blended, hour \(hour.index): \(hour.why)", file: file, line: line)
            XCTAssertEqual(after.weatherCode, hour.shown, "shown, hour \(hour.index): \(hour.why)", file: file, line: line)
            XCTAssertEqual(try XCTUnwrap(after.precipitationProbability),
                           PopCalibration.apply(hour.chance, curve: curve, leadHours: Double(hour.index)),
                           accuracy: 1e-9, file: file, line: line)
        }
        // Nothing but the chance and the icon has moved.
        var rest = shown
        for i in rest.indices {
            rest[i].precipitationProbability = blended[i].precipitationProbability
            rest[i].weatherCode = blended[i].weatherCode
        }
        XCTAssertEqual(rest, blended, file: file, line: line)
    }

    func testAChanceRaisedOverTheCutoffShowsRain() throws {
        XCTAssertEqual(PopCalibration.apply(25, curve: raising, leadHours: 24), 52.5, accuracy: 0.1)
        XCTAssertEqual(PopCalibration.apply(15, curve: raising, leadHours: 24), 36.9, accuracy: 0.1)
        XCTAssertEqual(PopCalibration.apply(10, curve: raising, leadHours: 24), 27.0, accuracy: 0.1)
        try check([
            Hour(index: 6, code: 2, chance: 25, blended: 2, shown: 61, why: "a dry sky under a chance now over the cutoff"),
            Hour(index: 7, code: 2, chance: 10, blended: 2, shown: 2, why: "raised, and still under the cutoff"),
            Hour(index: 8, code: 61, chance: 15, amount: 0.3, blended: 3, shown: 61, why: "the model's own rain comes back"),
            Hour(index: 9, code: 80, chance: 15, amount: 0.3, blended: 3, shown: 80, why: "as the kind of rain the model named"),
            Hour(index: 10, code: 2, chance: 25, amount: 1.2, blended: 2, shown: 63, why: "moderate by the amount"),
            Hour(index: 11, code: 2, chance: 25, amount: 4.5, blended: 2, shown: 65, why: "heavy by the amount"),
            Hour(index: 12, code: 2, chance: 25, temperature: -5, blended: 2, shown: 71, why: "snow when it is freezing"),
            Hour(index: 13, code: 2, chance: 25, amount: 1.5, temperature: -5, blended: 2, shown: 73, why: "and more of it by the amount"),
        ], curve: raising)
    }

    func testAChanceLoweredUnderTheCutoffGetsItsOwnSkyBack() throws {
        XCTAssertEqual(PopCalibration.apply(50, curve: lowering, leadHours: 24), 18.2, accuracy: 0.1)
        XCTAssertEqual(PopCalibration.apply(90, curve: lowering, leadHours: 24), 66.8, accuracy: 0.1)
        try check([
            Hour(index: 6, code: 2, chance: 50, blended: 61, shown: 2, why: "the rain the blend drew is taken back"),
            Hour(index: 7, code: 1, chance: 50, blended: 61, shown: 1, why: "to the sky the model named, not to plain cloud"),
            Hour(index: 8, code: 0, chance: 40, blended: 61, shown: 0, why: "a clear hour is clear again"),
            Hour(index: 9, code: 2, chance: 90, blended: 61, shown: 61, why: "lowered, and still over the cutoff"),
            Hour(index: 10, code: 2, chance: 50, temperature: -5, blended: 71, shown: 2, why: "snow the blend drew goes the same way"),
            Hour(index: 3, code: 2, chance: 50, amount: 0.3, blended: 61, shown: 2, why: "in the next three hours too"),
        ], curve: lowering)
    }

    /// A model's rain code needs a chance the row prints (20%), and more than a hint of rain behind it.
    func testAModelsRainNeedsAChanceTheRowPrints() throws {
        XCTAssertEqual(PopCalibration.apply(40, curve: lowering, leadHours: 24), 12.9, accuracy: 0.1)
        XCTAssertEqual(PopCalibration.apply(62, curve: lowering, leadHours: 24), 26.7, accuracy: 0.1)
        XCTAssertEqual(PopCalibration.apply(55, curve: lowering, leadHours: 24), 21.4, accuracy: 0.1)
        try check([
            Hour(index: 6, code: 61, chance: 40, amount: 0.3, blended: 61, shown: 3, why: "13% prints nothing, so no rain is drawn over it"),
            Hour(index: 7, code: 63, chance: 62, amount: 0.01, blended: 63, shown: 63, why: "27% is printed and keeps the model's rain"),
            Hour(index: 8, code: 61, chance: 55, amount: 0.01, blended: 61, shown: 3, why: "21% over an empty amount is unlikely and dry"),
            Hour(index: 9, code: 61, chance: 55, amount: 0.3, blended: 61, shown: 61, why: "21% over a real amount stays"),
            Hour(index: 10, code: 95, chance: 62, amount: 2, blended: 95, shown: 95, why: "a thunderstorm is still a thunderstorm"),
        ], curve: lowering)
    }

    func testSkiesThatAreNotRainAreLeftAlone() throws {
        try check([
            Hour(index: 6, code: 45, chance: 25, blended: 45, shown: 45, why: "fog under a high chance is fog"),
            Hour(index: 7, code: 48, chance: 30, blended: 48, shown: 48, why: "and so is freezing fog"),
            Hour(index: 8, code: 0, chance: 5, blended: 0, shown: 0, why: "a clear hour under a low chance"),
            Hour(index: 9, code: 3, chance: 10, blended: 3, shown: 3, why: "an overcast one"),
            Hour(index: 10, code: 71, chance: 30, amount: 0.5, temperature: 8, blended: 61, shown: 61, why: "snow in the warm is rain, before and after"),
            Hour(index: 11, code: 95, chance: 30, amount: 2, blended: 95, shown: 95, why: "a thunderstorm keeps its own icon"),
        ], curve: raising)
        try check([
            Hour(index: 6, code: 45, chance: 50, blended: 45, shown: 45, why: "fog was never turned to rain"),
            Hour(index: 7, code: 0, chance: 5, blended: 0, shown: 0, why: "clear stays clear"),
            Hour(index: 8, code: 2, chance: 20, blended: 2, shown: 2, why: "partly cloudy stays partly cloudy"),
        ], curve: lowering)
    }

    /// The next three hours don't show rain on a chance alone: the amount has to agree. That holds for a
    /// calibrated chance as it does for the blend's.
    func testTheNextThreeHoursStillNeedRainInTheAmount() throws {
        try check([
            Hour(index: 1, code: 2, chance: 25, blended: 2, shown: 2, why: "53% and an empty amount an hour ahead"),
            Hour(index: 3, code: 2, chance: 25, blended: 2, shown: 2, why: "the same three hours ahead"),
            Hour(index: 2, code: 2, chance: 25, amount: 0.3, blended: 2, shown: 61, why: "rain in the amount affirms it"),
            Hour(index: 4, code: 2, chance: 25, blended: 2, shown: 61, why: "past three hours the chance is enough"),
        ], curve: raising)
    }

    func testTheIdentityCurveChangesNoIcon() throws {
        try check([
            Hour(index: 6, code: 2, chance: 50, blended: 61, shown: 61, why: "over the cutoff"),
            Hour(index: 7, code: 2, chance: 34, blended: 2, shown: 2, why: "under it"),
            Hour(index: 8, code: 61, chance: 15, amount: 0.3, blended: 3, shown: 3, why: "a rain code under a chance that isn't printed"),
            Hour(index: 9, code: 61, chance: 22, amount: 0.3, blended: 61, shown: 61, why: "a rain code under one that is"),
        ], curve: .identity)
    }

    /// The lead term moves the far hours and the near ones apart, and each icon follows its own hour.
    func testEachHourGoesByItsOwnLead() throws {
        let curve = PopCurve(a: 0, b: 1, lead: 0.6)
        let near = PopCalibration.apply(30, curve: curve, leadHours: 5)
        let far = PopCalibration.apply(30, curve: curve, leadHours: 60)
        XCTAssertLessThan(near, 20)
        XCTAssertGreaterThan(far, 45)
        try check([
            Hour(index: 5, code: 61, chance: 30, amount: 0.3, blended: 61, shown: 3, why: "five hours ahead the chance falls under what is printed"),
            Hour(index: 16, code: 2, chance: 30, blended: 2, shown: 2, why: "at the pivot it is the blend's"),
            Hour(index: 60, code: 2, chance: 30, blended: 2, shown: 61, why: "sixty hours ahead it rises over the cutoff"),
        ], curve: curve)
    }

    // MARK: Deciding again

    /// With the numbers as the blend left them, deciding again changes nothing. So a city with no curve, or a
    /// reply read twice, shows what it always showed.
    func testDecidingAgainOnTheBlendsOwnNumbersChangesNothing() throws {
        let nyc = try OpenMeteoResponse.decode(Fixture.data("om_nyc"))
        let nycHours = try NWSPeriod.decodeList(Fixture.data("nws_hourly"))
        let paris = try OpenMeteoResponse.decode(Fixture.data("om_paris"))
        let scenes: [(name: String, reply: OpenMeteoResponse, nws: [NWSPeriod])] =
            [("New York", nyc, nycHours), ("New York, models only", nyc, []), ("Paris", paris, [])]
        for (name, reply, nws) in scenes {
            // The reply's own clock, so its 15-minute nowcast is in play where it has one.
            let now = Date(timeIntervalSince1970: try XCTUnwrap(reply.current, name).time)
            let blended = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: nws, now: now,
                                                      minutely: reply.minutelyPrecipitation())
            XCTAssertGreaterThan(blended.count, 100, name)
            var again = blended
            ForecastBlender.reconcileIcons(&again, openMeteo: reply, now: now)
            XCTAssertEqual(again, blended, name)
            // And once more after a calibration: the second pass finds nothing left to change.
            var shown = blended
            PopCalibration.apply(hourly: &shown, curve: raising, issued: now)
            ForecastBlender.reconcileIcons(&shown, openMeteo: reply, now: now)
            let once = shown
            ForecastBlender.reconcileIcons(&shown, openMeteo: reply, now: now)
            XCTAssertEqual(shown, once, name)
            XCTAssertNotEqual(once.map(\.weatherCode), blended.map(\.weatherCode), "\(name): the curve moves some icon")
        }
    }

    /// Whatever the curve, the icons of a real reply end up agreeing with the chances under them.
    func testEveryIconAgreesWithTheChanceUnderIt() throws {
        let reply = try OpenMeteoResponse.decode(Fixture.data("om_nyc"))
        let now = try XCTUnwrap(reply.hourlyTimes.first).addingTimeInterval(9 * 3600)
        let blended = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now)
        for curve in [raising, lowering, PopCurve(a: 0.17, b: 0.6, lead: 0.4), PopCurve(a: -0.4, b: 1.6, lead: -0.5)] {
            var shown = blended
            PopCalibration.apply(hourly: &shown, curve: curve, issued: now)
            ForecastBlender.reconcileIcons(&shown, openMeteo: reply, now: now)
            var rain = 0
            for (hour, before) in zip(shown, blended) {
                let lead = max(0, hour.time.timeIntervalSince(now) / 3600)
                XCTAssertEqual(hour.temperature, before.temperature)
                XCTAssertEqual(hour.precipitation, before.precipitation)
                guard let chance = hour.precipitationProbability else {
                    XCTAssertEqual(hour.weatherCode, before.weatherCode, "no chance, nothing to decide again: \(hour.time)")
                    continue
                }
                let icon = WeatherCondition(wmoCode: hour.weatherCode)
                if icon.isPrecipitation {
                    rain += 1
                    XCTAssertGreaterThanOrEqual(chance.rounded(), Double(HourlyDisplay.popCutoff), "\(curve) \(hour.time)")
                } else if icon.category != .fog, lead > ForecastBlender.nearTermPrecipIconMaxLeadHours {
                    XCTAssertLessThan(chance, ForecastBlender.hourlyPrecipitationIconMinPoP, "\(curve) \(hour.time)")
                }
            }
            if curve == raising { XCTAssertGreaterThan(rain, 0, "a raised week shows rain somewhere") }
        }
    }

    func testAnHourTheReplyDoesNotHaveKeepsItsIcon() {
        var built = SyntheticReply(start: start, hours: 12, at: RainTestPlace.fairbanks)
        built.add(.bestMatch, chance: Array(repeating: 50, count: 12), amount: Array(repeating: 0, count: 12),
                  code: Array(repeating: 2, count: 12))
        let reply = built.response
        var hours = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: start)
        let stranger = HourlyForecast(time: start.addingTimeInterval(40 * 3600), temperature: 9, precipitationProbability: 90,
                                      precipitation: 0, weatherCode: 2, isDay: true)
        hours.append(stranger)
        let before = hours
        ForecastBlender.reconcileIcons(&hours, openMeteo: reply, now: start)
        XCTAssertEqual(hours, before)
        XCTAssertEqual(hours.last, stranger)
    }

    /// The code is the first model's that has one, as in the blend: HRRR's in its first 18 hours, then
    /// best_match's, and RRFS's never.
    func testTheStartingCodeIsTheOneTheBlendStartsFrom() {
        var built = SyntheticReply(start: start, hours: 30, at: RainTestPlace.denver)
        let quiet = Array(repeating: 10.0 as Double?, count: 30), empty = Array(repeating: 0.0 as Double?, count: 30)
        built.add(.bestMatch, chance: quiet, amount: empty, code: Array(repeating: 1, count: 30))
        built.add(.hrrr, amount: empty, code: Array(repeating: 3, count: 30))
        built.add(.rrfs, amount: empty, code: Array(repeating: 61, count: 30))
        let reply = built.response
        var hours = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: start)
        XCTAssertEqual(hours.map(\.weatherCode), Array(repeating: 3, count: 19) + Array(repeating: 1, count: 11))
        let before = hours
        for i in hours.indices { hours[i].weatherCode = 99 }
        ForecastBlender.reconcileIcons(&hours, openMeteo: reply, now: start)
        XCTAssertEqual(hours, before, "the icon is decided from the model's code, not from the one that was there")
    }

    // MARK: The day

    /// Two whole days, every hour the same, and a daily row for each.
    private func days(chance: Double, code: Double = 2) -> OpenMeteoResponse {
        var built = SyntheticReply(start: start, hours: 49, at: RainTestPlace.fairbanks)
        let chances = Array(repeating: chance as Double?, count: 49), empty = Array(repeating: 0.0 as Double?, count: 49)
        built.add(.bestMatch, chance: chances, amount: empty, code: Array(repeating: code, count: 49))
        built.add(.ecmwf, temperature: 11, chance: chances, amount: empty)
        built.addDays(2, models: [.bestMatch, .ecmwf], code: code)
        return built.response
    }

    private func calibrated(_ reply: OpenMeteoResponse, _ curve: PopCurve?) -> [HourlyForecast] {
        var hours = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: start)
        if let curve {
            PopCalibration.apply(hourly: &hours, curve: curve, issued: start)
            ForecastBlender.reconcileIcons(&hours, openMeteo: reply, now: start)
        }
        return hours
    }

    /// A day whose hours all show rain mustn't lose its own rain icon to the blend's lower daily chance.
    func testADayOfRainIconsKeepsARainIcon() throws {
        let reply = days(chance: 25)
        let hours = calibrated(reply, raising)
        let tomorrow = hours.filter { $0.time > start.addingTimeInterval(30 * 3600) }
        XCTAssertFalse(tomorrow.isEmpty)
        XCTAssertTrue(tomorrow.allSatisfy { $0.weatherCode == 61 })

        // Decided on the blend's own daily chance (25%), the day's rain is struck out over 24 hours of it.
        let onBlend = ForecastBlender.blendDaily(openMeteo: reply, nwsPeriods: [], timeZone: utc, hourly: hours, now: start)
        XCTAssertEqual(onBlend.map(\.weatherCode), [2, 2])
        // Decided on the chance the row shows, it stays.
        var shown = ForecastBlender.blendDaily(openMeteo: reply, nwsPeriods: [], timeZone: utc, hourly: hours, now: start,
                                               iconOnShownChance: true)
        XCTAssertEqual(shown.map(\.weatherCode), [61, 61])
        // Only the icon differs, and the chance in the row is still the blend's until the hours raise it.
        for day in shown { XCTAssertEqual(try XCTUnwrap(day.precipitationProbability), 25, accuracy: 1e-9) }
        var bare = shown
        for i in bare.indices { bare[i].weatherCode = onBlend[i].weatherCode }
        XCTAssertEqual(bare, onBlend)
        ForecastBlender.raiseDailyChances(&shown, hourly: hours, timeZone: utc, now: start)
        let wettest = PopCalibration.apply(25, curve: raising, leadHours: 24)
        for day in shown {
            XCTAssertEqual(try XCTUnwrap(day.precipitationProbability), wettest, accuracy: 1e-9)
            XCTAssertEqual(day.weatherCode, 61)
        }
    }

    /// Without calibrated hours nothing asks for the shown chance, and the default is the old rule.
    func testTheDayGoesByTheBlendUnlessAsked() {
        for chance in [10.0, 25, 32, 50] {
            let reply = days(chance: chance)
            let hours = calibrated(reply, nil)
            let plain = ForecastBlender.blendDaily(openMeteo: reply, nwsPeriods: [], timeZone: utc, hourly: hours, now: start)
            let explicit = ForecastBlender.blendDaily(openMeteo: reply, nwsPeriods: [], timeZone: utc, hourly: hours, now: start,
                                                      iconOnShownChance: false)
            XCTAssertEqual(plain, explicit)
            // Hours that are the blend's own never show more than the day's blend here, so asking changes nothing.
            let asked = ForecastBlender.blendDaily(openMeteo: reply, nwsPeriods: [], timeZone: utc, hourly: hours, now: start,
                                                   iconOnShownChance: true)
            XCTAssertEqual(asked, plain, "\(chance)")
            XCTAssertEqual(plain.map(\.weatherCode), chance >= 35 ? [61, 61] : [2, 2], "\(chance)")
        }
    }

    /// A day's icon goes by the number on the day's row. Where the hours are lowered that number is still
    /// the blend's (the day's chance isn't calibrated), so the row keeps the rain its own 50% calls for.
    func testADayGoesByTheChanceOnItsOwnRow() throws {
        let reply = days(chance: 50)
        let hours = calibrated(reply, lowering)
        XCTAssertTrue(hours.allSatisfy { $0.weatherCode == 2 }, "18% draws no rain on any hour")
        var shown = ForecastBlender.blendDaily(openMeteo: reply, nwsPeriods: [], timeZone: utc, hourly: hours, now: start,
                                               iconOnShownChance: true)
        ForecastBlender.raiseDailyChances(&shown, hourly: hours, timeZone: utc, now: start)
        for day in shown {
            XCTAssertEqual(try XCTUnwrap(day.precipitationProbability), 50, accuracy: 1e-9)
            XCTAssertEqual(day.weatherCode, 61)
        }
    }

    /// A raised chance that stays under the daily cutoff draws nothing, and one just over the hourly cutoff does.
    func testTheDaysCutoffsAreTheOnesItAlwaysHad() {
        // 10% shows as 27%: under the cutoff, and the hours and the day stay dry.
        let low = days(chance: 10)
        let lowDays = ForecastBlender.blendDaily(openMeteo: low, nwsPeriods: [], timeZone: utc, hourly: calibrated(low, raising),
                                                 now: start, iconOnShownChance: true)
        XCTAssertEqual(lowDays.map(\.weatherCode), [2, 2])
        // 15% shows as 37%: over 35, the hours show rain and so does the day.
        let mid = days(chance: 15)
        let midDays = ForecastBlender.blendDaily(openMeteo: mid, nwsPeriods: [], timeZone: utc, hourly: calibrated(mid, raising),
                                                 now: start, iconOnShownChance: true)
        XCTAssertEqual(midDays.map(\.weatherCode), [61, 61])
        // Fog is not rain at any chance.
        let fog = days(chance: 25, code: 45)
        let fogDays = ForecastBlender.blendDaily(openMeteo: fog, nwsPeriods: [], timeZone: utc, hourly: calibrated(fog, raising),
                                                 now: start, iconOnShownChance: true)
        XCTAssertEqual(fogDays.map(\.weatherCode), [45, 45])
    }

    func testTheWettestHourOfADay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        func hour(_ offset: Double, _ chance: Double?) -> HourlyForecast {
            HourlyForecast(time: start.addingTimeInterval(offset * 3600), temperature: 8, precipitationProbability: chance,
                           weatherCode: 3, isDay: true)
        }
        let tomorrow = start.addingTimeInterval(86400)
        // A day is 6 AM to midnight: the small hours belong to the night before, and midnight's hour ends the day.
        let hours = [hour(3, 90), hour(6, 80), hour(7, 20), hour(15, nil), hour(23, 40), hour(24, 60), hour(25, 95),
                     hour(30, 70), hour(31, 10), hour(48, 30), hour(49, 99)]
        XCTAssertEqual(ForecastBlender.wettestHourChance(of: start, hourly: hours, calendar: calendar, now: nil), 60)
        XCTAssertEqual(ForecastBlender.wettestHourChance(of: tomorrow, hourly: hours, calendar: calendar, now: nil), 30)
        // Today is every hour still ahead, the small hours too.
        XCTAssertEqual(ForecastBlender.wettestHourChance(of: start, hourly: hours, calendar: calendar,
                                                         now: start.addingTimeInterval(2 * 3600)), 90)
        XCTAssertEqual(ForecastBlender.wettestHourChance(of: start, hourly: hours, calendar: calendar,
                                                         now: start.addingTimeInterval(7 * 3600)), 60)
        // A clock on another day leaves the day whole.
        XCTAssertEqual(ForecastBlender.wettestHourChance(of: tomorrow, hourly: hours, calendar: calendar,
                                                         now: start.addingTimeInterval(7 * 3600)), 30)
        XCTAssertNil(ForecastBlender.wettestHourChance(of: start.addingTimeInterval(5 * 86400), hourly: hours, calendar: calendar, now: nil))
        XCTAssertNil(ForecastBlender.wettestHourChance(of: start, hourly: [hour(12, nil)], calendar: calendar, now: nil))
        XCTAssertNil(ForecastBlender.wettestHourChance(of: start, hourly: [], calendar: calendar, now: nil))
    }

    // MARK: The forecast path

    /// The same reply for a city with a curve and for one without, through the service.
    private func reports(chance: Double, curve: PopCurve) async throws -> (plain: WeatherReport, shown: WeatherReport) {
        let place = WeatherLocation(name: "Fairbanks", region: "Alaska", country: "United States",
                                    coordinate: RainTestPlace.fairbanks, timeZoneIdentifier: "UTC", countryCode: "US")
        let key = VerificationKey.key(for: place)
        let now = start
        var built = SyntheticReply(start: now, hours: 49, at: RainTestPlace.fairbanks)
        let chances = Array(repeating: chance as Double?, count: 49), empty = Array(repeating: 0.0 as Double?, count: 49)
        built.add(.bestMatch, chance: chances, amount: empty, code: Array(repeating: 2, count: 49))
        built.add(.ecmwf, temperature: 11, chance: chances, amount: empty)
        built.addDays(2, models: [.bestMatch, .ecmwf])
        built.current = OpenMeteoResponse.Current(time: now.timeIntervalSince1970, temperature_2m: 12)
        let reply = built.response

        func report(calibrated: Bool) async throws -> WeatherReport {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rain-icon-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if calibrated {
                var file = PopCalibrationFile()
                file.upsert(PopCalibration.Entry(loc: key, a: curve.a, b: curve.b, appliedOn: "2026-10-11", phase: .on,
                                                 heldOutDays: 9, trainWetHours: 40, trainPairs: 400, lead: curve.lead))
                file.save(to: directory, readOnly: false)
            }
            let client = SyntheticOpenMeteoHTTP(reply)
            let verifier = ForecastVerifier(directory: directory, client: client, now: { now })
            return try await WeatherService(client: client, cache: ResponseCache(directory: nil, now: { now }),
                                            verifier: verifier, now: { now }).report(for: place)
        }
        return (try await report(calibrated: false), try await report(calibrated: true))
    }

    func testTheForecastShowsRainWhereTheCalibratedChanceCallsForIt() async throws {
        let curve = PopCurve(a: 1.2, b: 1, lead: 0.2)
        let (plain, shown) = try await reports(chance: 25, curve: curve)
        XCTAssertEqual(plain.hourly.map(\.time), shown.hourly.map(\.time))
        XCTAssertGreaterThan(shown.hourly.count, 40)
        for (before, after) in zip(plain.hourly, shown.hourly) {
            let lead = max(0, after.time.timeIntervalSince(start) / 3600)
            XCTAssertEqual(try XCTUnwrap(before.precipitationProbability), 25, accuracy: 1e-9)
            XCTAssertEqual(before.weatherCode, 2, "under the cutoff the blend draws no rain")
            let chance = try XCTUnwrap(after.precipitationProbability)
            XCTAssertEqual(chance, PopCalibration.apply(25, curve: curve, leadHours: lead), accuracy: 1e-9)
            XCTAssertGreaterThan(chance, 35)
            XCTAssertEqual(after.weatherCode, lead > 3 ? 61 : 2, "hour \(lead)")
            XCTAssertEqual(after.temperature, before.temperature)
        }
        // The days follow their hours: rain, and the chance of the wettest hour.
        XCTAssertEqual(plain.daily.map(\.weatherCode), [2, 2])
        XCTAssertEqual(shown.daily.map(\.weatherCode), [61, 61])
        for (i, day) in shown.daily.enumerated() {
            let wettest = shown.hourly.filter { $0.time > start.addingTimeInterval(Double(i) * 86400 + (i == 0 ? 0 : 6 * 3600))
                && $0.time <= start.addingTimeInterval(Double(i + 1) * 86400) }.compactMap(\.precipitationProbability).max()
            XCTAssertEqual(try XCTUnwrap(day.precipitationProbability), try XCTUnwrap(wettest), accuracy: 1e-9)
            XCTAssertEqual(day.high, plain.daily[i].high)
            XCTAssertEqual(day.low, plain.daily[i].low)
        }
    }

    func testTheForecastDrawsNoRainOverAChanceCalibratedAway() async throws {
        let (plain, shown) = try await reports(chance: 50, curve: lowering)
        XCTAssertGreaterThan(shown.hourly.count, 40)
        for (before, after) in zip(plain.hourly, shown.hourly) {
            let lead = max(0, after.time.timeIntervalSince(start) / 3600)
            XCTAssertEqual(before.weatherCode, lead > 3 ? 61 : 2, "the blend's 50% draws rain past three hours")
            XCTAssertEqual(try XCTUnwrap(after.precipitationProbability), PopCalibration.apply(50, curve: lowering, leadHours: lead),
                           accuracy: 1e-9)
            XCTAssertEqual(after.weatherCode, 2, "18% draws none, hour \(lead)")
        }
    }
}
