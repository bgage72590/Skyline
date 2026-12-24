import XCTest
@testable import SkylineCore

/// Dropdown review, section 1: numbers that disagreed on screen, the tiles' captions, the alert row, the
/// one-line day label and the other-cities badge. Everything here is the text or the number a view prints, so the
/// views only lay it out. New York, Wednesday 23 December 2026, 6:30 PM EST unless a test says otherwise.
final class DropdownPolishTests: XCTestCase {
    let newYork = TimeZone(identifier: "America/New_York")!
    let enUS = Locale(identifier: "en_US")
    let imperial = DisplayUnits.imperial
    let metric = DisplayUnits.metric

    /// "2026-12-23 18:30" on the wall clock of `zone`.
    func at(_ text: String, in zone: TimeZone? = nil) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone ?? newYork
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: text)!
    }

    var now: Date { at("2026-12-23 18:30") }

    func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = newYork
        f.dateFormat = "h a"
        return f.string(from: date)
    }

    func hour(_ text: String, pop: Double? = nil, code: Int = 3, precip: Double? = nil, pressure: Double? = nil,
              gust: Double? = nil, in zone: TimeZone? = nil) -> HourlyForecast {
        HourlyForecast(time: at(text, in: zone), temperature: 8, precipitationProbability: pop, precipitation: precip,
                       weatherCode: code, isDay: false, pressure: pressure, windGust: gust)
    }

    func day(_ text: String, code: Int = 3, high: Double = 10, low: Double = 2, pop: Double? = nil,
             in zone: TimeZone? = nil) -> DailyForecast {
        DailyForecast(date: at(text + " 00:00", in: zone), weatherCode: code, high: high, low: low,
                      precipitationProbability: pop)
    }

    func current(at time: Date? = nil, isDay: Bool = true, code: Int = 3, humidity: Double? = 89, dewPoint: Double? = 11.1,
                 pressure: Double? = 1013, windSpeed: Double? = 19.3, windDirection: Double? = 135,
                 uvIndex: Double? = 4.4) -> CurrentConditions {
        CurrentConditions(time: time ?? now.addingTimeInterval(-600), temperature: 8, apparentTemperature: 7,
                          humidity: humidity, dewPoint: dewPoint, weatherCode: code, isDay: isDay, precipitation: 0,
                          cloudCover: 80, pressure: pressure, windSpeed: windSpeed, windDirection: windDirection,
                          windGust: nil, visibility: nil, uvIndex: uvIndex)
    }

    func report(current: CurrentConditions? = nil, hourly: [HourlyForecast] = [], daily: [DailyForecast] = [],
                air: AirQuality? = nil, zone: String = "America/New_York", mode: ForecastMode? = nil) -> WeatherReport {
        let place = WeatherLocation(name: "New York", coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                    timeZoneIdentifier: zone)
        var report = WeatherReport(location: place, fetchedAt: now, timeZoneIdentifier: zone,
                                   current: current ?? self.current(), hourly: hourly, daily: daily, airQuality: air)
        report.forecastMode = mode
        return report
    }

    /// The evening of the 23rd: 30% is the most any hour left today has, the stored day says 80%, and the first
    /// hour of tomorrow says 90%.
    func evening(mode: ForecastMode? = nil) -> WeatherReport {
        let hours = [hour("2026-12-23 17:00", pop: 70), hour("2026-12-23 18:00", pop: 60),
                     hour("2026-12-23 19:00", pop: 20), hour("2026-12-23 20:00", pop: 10),
                     hour("2026-12-23 21:00", pop: 30), hour("2026-12-23 22:00", pop: 5),
                     hour("2026-12-23 23:00", pop: 12), hour("2026-12-24 00:00", pop: 25),
                     hour("2026-12-24 01:00", pop: 90), hour("2026-12-24 02:00", pop: 95)]
        return report(hourly: hours, daily: [day("2026-12-23", code: 61, pop: 80), day("2026-12-24", code: 63, pop: 95)],
                      mode: mode)
    }

    // MARK: 1.1 Tomorrow's difference is the difference of the highs on screen

    func testTomorrowIsTheDifferenceOfTheTwoHighsAsPrinted() {
        // 58.6 °F and 63.3 °F print as 59° and 63°. The raw difference, 4.7, rounded to "5° warmer".
        XCTAssertEqual(imperial.temperatureString(fToC(58.6)), "59°")
        XCTAssertEqual(imperial.temperatureString(fToC(63.3)), "63°")
        XCTAssertEqual(Briefing.tomorrowSentence(todayHigh: fToC(58.6), tomorrowHigh: fToC(63.3), units: imperial),
                       "Tomorrow is 4° warmer.")
        XCTAssertEqual(Briefing.tomorrowSentence(todayHigh: fToC(63.3), tomorrowHigh: fToC(58.6), units: imperial),
                       "Tomorrow is 4° cooler.")
    }

    func testTheThreeDegreeCutoffGoesByThePrintedHighsToo() {
        // 60° and 62° on screen: no sentence, though the raw difference (2.9) rounds to 3.
        XCTAssertNil(Briefing.tomorrowSentence(todayHigh: fToC(59.5), tomorrowHigh: fToC(62.4), units: imperial))
        // 60° and 63° on screen: a sentence, though the raw difference is only 2.2.
        XCTAssertEqual(Briefing.tomorrowSentence(todayHigh: fToC(60.4), tomorrowHigh: fToC(62.6), units: imperial),
                       "Tomorrow is 3° warmer.")
        XCTAssertNil(Briefing.tomorrowSentence(todayHigh: fToC(60), tomorrowHigh: fToC(60), units: imperial))
        XCTAssertNil(Briefing.tomorrowSentence(todayHigh: fToC(60), tomorrowHigh: fToC(62), units: imperial))
        XCTAssertNil(Briefing.tomorrowSentence(todayHigh: fToC(60), tomorrowHigh: fToC(58), units: imperial))
        XCTAssertEqual(Briefing.tomorrowSentence(todayHigh: fToC(60), tomorrowHigh: fToC(57), units: imperial),
                       "Tomorrow is 3° cooler.")
        XCTAssertEqual(Briefing.tomorrowMinDifference, 3)
    }

    func testCelsiusAndHighsBelowZero() {
        // -0.5 prints as "-1°" and 2.4 as "2°".
        XCTAssertEqual(metric.temperatureString(-0.5), "-1°")
        XCTAssertEqual(Briefing.tomorrowSentence(todayHigh: -0.5, tomorrowHigh: 2.4, units: metric), "Tomorrow is 3° warmer.")
        XCTAssertNil(Briefing.tomorrowSentence(todayHigh: -0.4, tomorrowHigh: 2.4, units: metric), "0° and 2°")
        XCTAssertEqual(Briefing.tomorrowSentence(todayHigh: 1.4, tomorrowHigh: -12.6, units: metric), "Tomorrow is 14° cooler.")
        // The same two days can differ by 3° in one unit and not in the other.
        XCTAssertNil(Briefing.tomorrowSentence(todayHigh: 14.78, tomorrowHigh: 17.39, units: metric), "15° and 17°")
        XCTAssertEqual(Briefing.tomorrowSentence(todayHigh: 14.78, tomorrowHigh: 17.39, units: imperial), "Tomorrow is 4° warmer.")
    }

    func testTheSentenceNeverDisagreesWithThePrintedHighs() {
        func printed(_ celsius: Double, _ units: DisplayUnits) -> Int {
            Int(units.temperatureString(celsius).dropLast())!
        }
        for units in [imperial, metric] {
            for today in stride(from: -12.0, through: 34.0, by: 0.7) {
                for step in stride(from: -9.0, through: 9.0, by: 0.37) {
                    let tomorrow = today + step
                    let difference = printed(tomorrow, units) - printed(today, units)
                    let sentence = Briefing.tomorrowSentence(todayHigh: today, tomorrowHigh: tomorrow, units: units)
                    if abs(difference) < 3 {
                        XCTAssertNil(sentence, "\(today) → \(tomorrow)")
                    } else {
                        XCTAssertEqual(sentence, "Tomorrow is \(abs(difference))° \(difference > 0 ? "warmer" : "cooler").",
                                       "\(today) → \(tomorrow)")
                    }
                }
            }
        }
        XCTAssertEqual(imperial.temperatureNumber(fToC(58.6)), 59)
        XCTAssertEqual(metric.temperatureNumber(-0.5), -1)
    }

    func testTheHeadlineTheWidgetTextAndTheBriefingAllUseIt() {
        let r = report(hourly: [hour("2026-12-23 19:00", pop: 0), hour("2026-12-23 20:00", pop: 0)],
                       daily: [day("2026-12-23", high: fToC(58.6), pop: 0), day("2026-12-24", high: fToC(63.3), pop: 0)])
        let headline = Briefing.headline(r, now: now, hourLabel: clock, units: imperial)
        XCTAssertTrue(headline.contains("Tomorrow is 4° warmer."), headline)
        XCTAssertFalse(Briefing.headline(r, now: now, hourLabel: clock, units: metric).contains("Tomorrow"), "15° and 17°")
        XCTAssertTrue(IntentText.weather(r, name: "New York", units: imperial, now: now).contains("Tomorrow is 4° warmer."))
        // The dropdown's own call, without the rain and severe sentences.
        XCTAssertTrue(Briefing.headline(r, now: now, hourLabel: clock, units: imperial, includeRain: false, includeSevere: false)
                        .contains("Tomorrow is 4° warmer."))
    }

    // MARK: 1.2 The rain line reads the chance the hourly row prints

    func testAnHourPrintedAsFortyPercentIsALikelyHour() {
        // 12 AM prints "40%" under a rain icon. The line used to skip it (39.6 < 40) and name 1 AM.
        let midnight = hour("2026-12-24 00:00", pop: 39.6, code: 61)
        let one = hour("2026-12-24 01:00", pop: 47, code: 61)
        XCTAssertEqual(HourlyDisplay.popText(midnight), "40%")
        let r = report(current: current(isDay: false),
                       hourly: [hour("2026-12-23 19:00", pop: 5), hour("2026-12-23 20:00", pop: 5),
                                hour("2026-12-23 21:00", pop: 8), hour("2026-12-23 22:00", pop: 10),
                                hour("2026-12-23 23:00", pop: 12), midnight, one],
                       daily: [day("2026-12-23", pop: 40), day("2026-12-24", code: 61, pop: 60)])
        XCTAssertEqual(RainTiming.next(r, now: now)?.kind, .starting(at: midnight.time, pop: 40, kind: "Rain"))
        XCTAssertEqual(RainTiming.text(r, now: now, hourLabel: clock), "Rain likely around 12 AM (40%)")
        XCTAssertEqual(MenuSummary.rainTiming(r, now: now, hourLabel: clock), "Rain likely around 12 AM (40%)")
    }

    func testLikelyAndWetCompareTheWholePercent() {
        func h(_ pop: Double?, code: Int = 3, precip: Double? = nil) -> HourlyForecast {
            hour("2026-12-23 19:00", pop: pop, code: code, precip: precip)
        }
        XCTAssertTrue(RainTiming.isLikely(h(39.5)), "prints 40%")
        XCTAssertFalse(RainTiming.isLikely(h(39.4)), "prints 39%")
        XCTAssertTrue(RainTiming.isLikely(h(40)))
        XCTAssertFalse(RainTiming.isLikely(h(39.4, code: 61)), "a chance decides, whatever the icon")
        XCTAssertTrue(RainTiming.isWet(h(29.5)), "prints 30%")
        XCTAssertFalse(RainTiming.isWet(h(29.4)), "prints 29%")
        XCTAssertTrue(RainTiming.isWet(h(30)))
        XCTAssertTrue(RainTiming.isWet(h(5, code: 61)), "a rain icon is wet")
        // No chance at all (MET Norway): the icon or a measurable amount decides, as before.
        XCTAssertFalse(RainTiming.isLikely(h(nil)))
        XCTAssertTrue(RainTiming.isLikely(h(nil, code: 61)))
        XCTAssertTrue(RainTiming.isLikely(h(nil, precip: 1)))
        XCTAssertFalse(RainTiming.isWet(h(nil)))
        XCTAssertEqual(RainTiming.shownChance(h(39.6)), 40)
        XCTAssertNil(RainTiming.shownChance(h(nil)))
    }

    func testRainEndsAfterTheLastHourPrintedAsThirtyPercent() {
        // Raining now. 8 PM prints "30%" (29.6): it is still a wet hour, so the rain ends around 8 PM, not 7 PM.
        let r = report(current: current(isDay: false, code: 61),
                       hourly: [hour("2026-12-23 19:00", pop: 80, code: 61), hour("2026-12-23 20:00", pop: 29.6),
                                hour("2026-12-23 21:00", pop: 10), hour("2026-12-23 22:00", pop: 10),
                                hour("2026-12-23 23:00", pop: 10)],
                       daily: [day("2026-12-23", code: 61, pop: 80)])
        XCTAssertEqual(RainTiming.next(r, now: now)?.kind, .ending(at: at("2026-12-23 20:00")))
    }

    // MARK: 1.3 Today's row prints the highest chance among the hours left today

    func testTodayPrintsTheHighestChanceStillAhead() {
        let r = evening()
        let today = r.daily[0], tomorrow = r.daily[1]
        // 7 PM (under way) to midnight: 20, 10, 30, 5, 12, 25. Not the 70% and 60% already over, not tomorrow's 90%.
        XCTAssertEqual(r.remainingHoursToday(at: now).map { clock($0.time) }, ["7 PM", "8 PM", "9 PM", "10 PM", "11 PM", "12 AM"])
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: r, now: now), 30)
        XCTAssertEqual(HourlyDisplay.dailyCaption(today, in: r, units: imperial, now: now), .chance("30%"))
        // Every other day keeps its stored chance.
        XCTAssertEqual(HourlyDisplay.rowChance(tomorrow, in: r, now: now), 95)
        XCTAssertEqual(HourlyDisplay.dailyCaption(tomorrow, in: r, units: imperial, now: now), .chance("95%"))
        // The stored day is never changed, and the plain caption still reads it (the widget's rows do).
        XCTAssertEqual(r.daily[0].precipitationProbability, 80)
        XCTAssertEqual(HourlyDisplay.dailyCaption(today, units: imperial), .chance("80%"))
        XCTAssertEqual(HourlyDisplay.popText(today), "80%")
    }

    func testTheChanceFollowsTheClock() {
        let r = evening()
        let today = r.daily[0]
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: r, now: at("2026-12-23 16:30")), 70, "5 PM is under way")
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: r, now: at("2026-12-23 17:00")), 60, "5 PM just ended")
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: r, now: at("2026-12-23 21:00")), 25, "9 PM just ended")
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: r, now: at("2026-12-23 23:59")), 25, "only the hour to midnight is left")
        // Past midnight that row is yesterday's, and the 24th is today: 1 AM and 2 AM are its hours.
        let after = at("2026-12-24 00:00")
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: r, now: after), 80, "yesterday's row keeps its stored chance")
        XCTAssertEqual(HourlyDisplay.rowChance(r.daily[1], in: r, now: after), 95)
        XCTAssertEqual(r.remainingHoursToday(at: after).map { clock($0.time) }, ["1 AM", "2 AM"])
        XCTAssertEqual(HourlyDisplay.rowChance(r.daily[1], in: r, now: at("2026-12-24 01:30")), 95, "2 AM is under way")
    }

    func testTodayWithNoHoursLeftFallsBackToTheStoredChance() {
        let today = day("2026-12-23", code: 61, pop: 80)
        // A forecast that has run out of hours, and one with no hours at all.
        let stale = report(hourly: [hour("2026-12-23 12:00", pop: 90), hour("2026-12-23 13:00", pop: 85)], daily: [today])
        XCTAssertEqual(stale.remainingHoursToday(at: now), [])
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: stale, now: now), 80)
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: report(daily: [today]), now: now), 80)
        XCTAssertEqual(HourlyDisplay.dailyCaption(today, in: stale, units: imperial, now: now), .chance("80%"))
        // Hours without chances (MET Norway): the stored value, or none when the day has none either.
        let noChances = report(hourly: [hour("2026-12-23 19:00"), hour("2026-12-23 20:00", code: 61)], daily: [today],
                               mode: .metNorwayOnly)
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: noChances, now: now), 80)
        let bare = day("2026-12-23", code: 61)
        XCTAssertNil(HourlyDisplay.rowChance(bare, in: report(hourly: noChances.hourly, daily: [bare], mode: .metNorwayOnly), now: now))
        XCTAssertNil(HourlyDisplay.dailyCaption(bare, in: report(daily: [bare]), units: imperial, now: now))
        // Hours whose only chances are tomorrow's don't count for today.
        let tomorrowOnly = report(hourly: [hour("2026-12-24 01:00", pop: 99)], daily: [today])
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: tomorrowOnly, now: now), 80)
        // Some hours with a chance and some without: the ones that have one.
        let mixed = report(hourly: [hour("2026-12-23 19:00"), hour("2026-12-23 20:00", pop: 15)], daily: [today])
        XCTAssertEqual(HourlyDisplay.rowChance(today, in: mixed, now: now), 15)
    }

    func testTheRowCanGoBelowTheStoredChanceAndStillFollowsTheCaptionRules() {
        // A dry evening after a wet day: 12% is under the 20% cutoff, but a rain icon always gets its number.
        let hours = [hour("2026-12-23 19:00", pop: 12), hour("2026-12-23 20:00", pop: 4.4)]
        let rainy = day("2026-12-23", code: 61, pop: 80)
        XCTAssertEqual(HourlyDisplay.dailyCaption(rainy, in: report(hourly: hours, daily: [rainy]), units: imperial, now: now),
                       .chance("12%"))
        // Under a cloud icon a chance below the cutoff isn't printed at all.
        let cloudy = day("2026-12-23", code: 3, pop: 80)
        XCTAssertNil(HourlyDisplay.dailyCaption(cloudy, in: report(hourly: hours, daily: [cloudy]), units: imperial, now: now))
        // The chance is printed as a whole percent: 19.5 is "20%".
        let edge = [hour("2026-12-23 19:00", pop: 19.5)]
        XCTAssertEqual(HourlyDisplay.dailyCaption(cloudy, in: report(hourly: edge, daily: [cloudy]), units: imperial, now: now),
                       .chance("20%"))
        // A zero chance left today under a rain icon prints "0%", never the morning's number.
        let dry = [hour("2026-12-23 19:00", pop: 0)]
        XCTAssertEqual(HourlyDisplay.dailyCaption(rainy, in: report(hourly: dry, daily: [rainy]), units: imperial, now: now),
                       .chance("0%"))
    }

    func testASnowOrIceAmountStillWinsOverTheChance() {
        var snowy = day("2026-12-23", code: 73, pop: 90)
        snowy.snowfallSum = 8.4
        let r = report(hourly: [hour("2026-12-23 19:00", pop: 10)], daily: [snowy])
        let caption = HourlyDisplay.dailyCaption(snowy, in: r, units: imperial, now: now)
        XCTAssertEqual(caption, .snow(imperial.snowString(8.4) + " snow"))
        XCTAssertEqual(caption, HourlyDisplay.dailyCaption(snowy, units: imperial))
        XCTAssertEqual(caption?.isAmount, true)
        XCTAssertEqual(DailyPrecipCaption.chance("30%").isAmount, false)
        XCTAssertEqual(DailyPrecipCaption.mix("2 in mix").isAmount, true)
        XCTAssertEqual(DailyPrecipCaption.ice("0.25 in ice").isAmount, true)

        var icy = day("2026-12-23", code: 67, pop: 90)
        icy.winter = WinterDayDisplay(kind: .freezingRain, iceMm: 6, wetHours: 8, includesSnow: false, iceFromNow: true)
        let ice = HourlyDisplay.dailyCaption(icy, in: report(hourly: [hour("2026-12-23 19:00", pop: 10)], daily: [icy]),
                                             units: imperial, now: now)
        XCTAssertEqual(ice, .ice(WinterDisplay.iceCaption(millimetres: 6, units: imperial)))
    }

    func testBackupSourcesNameHoursByTheirStart() {
        // NWS on its own: the 6 PM entry is 6 to 7 PM, so at 6:30 it is under way, and the 11 PM one ends at midnight.
        let r = evening(mode: .nwsOnly)
        XCTAssertEqual(r.remainingHoursToday(at: now).map { clock($0.time) }, ["6 PM", "7 PM", "8 PM", "9 PM", "10 PM", "11 PM"])
        XCTAssertEqual(HourlyDisplay.rowChance(r.daily[0], in: r, now: now), 60)
        XCTAssertEqual(HourlyDisplay.rowChance(r.daily[0], in: r, now: at("2026-12-23 19:00")), 30, "the 6 PM hour just ended")
        XCTAssertEqual(HourlyDisplay.rowChance(r.daily[0], in: r, now: at("2026-12-23 23:30")), 12, "11 PM to midnight")
        // The entry that starts at midnight is tomorrow's.
        XCTAssertEqual(r.remainingHoursToday(at: at("2026-12-24 00:00")).map { clock($0.time) }, ["12 AM", "1 AM", "2 AM"])
        XCTAssertEqual(HourlyDisplay.rowChance(r.daily[1], in: r, now: at("2026-12-24 00:00")), 95)
    }

    func testTodayIsTheCitysDayNotTheMacs() {
        // 6:30 PM in New York is 12:30 PM on the 24th in Auckland.
        let auckland = TimeZone(identifier: "Pacific/Auckland")!
        let hours = [hour("2026-12-24 13:00", pop: 15, in: auckland), hour("2026-12-24 23:00", pop: 45, in: auckland),
                     hour("2026-12-25 00:00", pop: 55, in: auckland), hour("2026-12-25 01:00", pop: 99, in: auckland)]
        let days = [day("2026-12-23", pop: 11, in: auckland), day("2026-12-24", pop: 70, in: auckland),
                    day("2026-12-25", pop: 99, in: auckland)]
        let r = report(hourly: hours, daily: days, zone: "Pacific/Auckland")
        XCTAssertEqual(now, at("2026-12-24 12:30", in: auckland))
        XCTAssertEqual(r.remainingHoursToday(at: now).count, 3)
        XCTAssertEqual(HourlyDisplay.rowChance(days[0], in: r, now: now), 11, "the 23rd is over there")
        XCTAssertEqual(HourlyDisplay.rowChance(days[1], in: r, now: now), 55, "to midnight in Auckland")
        XCTAssertEqual(HourlyDisplay.rowChance(days[2], in: r, now: now), 99)
        // The same instants read as New York's are a different today, with different hours left in it.
        let asNewYork = report(hourly: hours, daily: [day("2026-12-23", pop: 11)])
        XCTAssertEqual(asNewYork.remainingHoursToday(at: now).count, 1, "only Auckland's 1 PM, which is 7 PM in New York")
        XCTAssertEqual(HourlyDisplay.rowChance(asNewYork.daily[0], in: asNewYork, now: now), 15)
    }

    func testADayWithTwentyFiveOrTwentyThreeHours() {
        // The clocks go back on 1 November 2026 and forward on 8 March 2026: midnight is 25 and 23 hours away.
        for (date, next, count) in [("2026-11-01", "2026-11-02", 25), ("2026-03-08", "2026-03-09", 23)] {
            let start = at(date + " 00:00")
            let hours = (1...30).map { i in
                HourlyForecast(time: start.addingTimeInterval(Double(i) * 3600), temperature: 8,
                               precipitationProbability: Double(i), weatherCode: 3, isDay: false)
            }
            let r = report(hourly: hours, daily: [day(date, pop: 50), day(next, pop: 60)])
            let left = r.remainingHoursToday(at: start.addingTimeInterval(60))
            XCTAssertEqual(left.count, count, date)
            XCTAssertEqual(left.last?.time, at(next + " 00:00"), date)
            XCTAssertEqual(HourlyDisplay.rowChance(r.daily[0], in: r, now: start.addingTimeInterval(60)), Double(count), date)
        }
    }

    // MARK: 1.5 Wind caption

    func testWindCaptionIsShortAndKeepsTheUnitWithItsNumber() {
        XCTAssertEqual(MenuSummary.windCaption(direction: 135, peakGust: 80.5, units: imperial), "SE · 24-h peak 50\u{00A0}mph")
        XCTAssertEqual(MenuSummary.windCaption(direction: 292.5, peakGust: 100, units: metric),
                       "WNW · 24-h peak 100\u{00A0}km/\u{2060}h")
        var units = metric
        units.speed = .metresPerSecond
        XCTAssertEqual(MenuSummary.windCaption(direction: 0, peakGust: 100.8, units: units), "N · 24-h peak 28\u{00A0}m/\u{2060}s")
        units.speed = .knots
        XCTAssertEqual(MenuSummary.windCaption(direction: 180, peakGust: 100, units: units), "S · 24-h peak 54\u{00A0}kn")
        // One half missing.
        XCTAssertEqual(MenuSummary.windCaption(direction: nil, peakGust: 80.5, units: imperial), "24-h peak 50\u{00A0}mph")
        XCTAssertEqual(MenuSummary.windCaption(direction: 135, peakGust: nil, units: imperial), "from SE")
        XCTAssertEqual(MenuSummary.windCaption(direction: nil, peakGust: nil, units: imperial), "")
        XCTAssertEqual(MenuSummary.gustCaption("50 mph"), "24-h peak 50\u{00A0}mph")
    }

    func testTheUnitCanNeverBeLeftAloneOnALine() {
        for speed in SpeedUnit.allCases {
            var units = imperial
            units.speed = speed
            for gust in [3.0, 48, 161, 320] {
                for direction in [0.0, 135, 292.5] {
                    let caption = MenuSummary.windCaption(direction: direction, peakGust: gust, units: units)
                    // A line can only break at a plain space: the last piece must be the whole "50 mph".
                    let last = String(caption.split(separator: " ").last ?? "")
                    XCTAssertEqual(MenuSummary.plain(last), units.speedString(gust), caption)
                    XCTAssertFalse(caption.contains(" \(speed.label)"), caption)
                    // After a slash a line may break too, unless a word joiner follows it.
                    for (i, character) in caption.enumerated() where character == "/" {
                        XCTAssertEqual(Array(caption)[i + 1], "\u{2060}", caption)
                    }
                    XCTAssertEqual(MenuSummary.plain(caption), "\(Compass.abbreviation(direction)), 24-h peak \(units.speedString(gust))")
                    XCTAssertLessThanOrEqual(MenuSummary.plain(caption).count, 25, "two lines of a tile")
                }
            }
        }
        XCTAssertEqual(MenuSummary.unbreakable("100 km/h"), "100\u{00A0}km/\u{2060}h")
        XCTAssertEqual(MenuSummary.unbreakable("29.92 inHg"), "29.92\u{00A0}inHg")
        XCTAssertEqual(MenuSummary.unbreakable("--"), "--")
        XCTAssertEqual(MenuSummary.plain("WNW · 24-h peak 100\u{00A0}km/\u{2060}h"), "WNW, 24-h peak 100 km/h")
        XCTAssertEqual(MenuSummary.plain("Moderate\nmax\u{00A0}7"), "Moderate, max 7")
        XCTAssertEqual(MenuSummary.plain(""), "")
    }

    func testWindIsSpokenInFull() {
        XCTAssertEqual(MenuSummary.windSpoken(direction: 135, peakGust: 80.5, units: imperial), "from SE, 24-hour peak gust 50 mph")
        XCTAssertEqual(MenuSummary.windSpoken(direction: 135, peakGust: nil, units: imperial), "from SE")
        XCTAssertEqual(MenuSummary.windSpoken(direction: nil, peakGust: 100, units: metric), "24-hour peak gust 100 km/h")
        XCTAssertEqual(MenuSummary.windSpoken(direction: nil, peakGust: nil, units: metric), "")
    }

    // MARK: 1.5, 1.10 Humidity and UV captions

    func testHumidityLeadsWithTheDewPoint() {
        // 89% over "Comfortable" read as a contradiction. The dew point comes first now, on its own line.
        XCTAssertEqual(MenuSummary.humidityCaption(dewPointC: 11.1, units: imperial), "Dew\u{00A0}point\u{00A0}52°\ncomfortable")
        XCTAssertEqual(MenuSummary.plain(MenuSummary.humidityCaption(dewPointC: 11.1, units: imperial)), "Dew point 52°, comfortable")
        XCTAssertEqual(MenuSummary.humidityCaption(dewPointC: 11.1, units: metric), "Dew\u{00A0}point\u{00A0}11°\ncomfortable")
        XCTAssertEqual(MenuSummary.humidityCaption(dewPointC: -12.6, units: metric), "Dew\u{00A0}point\u{00A0}-13°\ndry")
        XCTAssertEqual(MenuSummary.humidityCaption(dewPointC: 9.9, units: imperial), "Dew\u{00A0}point\u{00A0}50°\ndry")
        XCTAssertEqual(MenuSummary.humidityCaption(dewPointC: 10, units: imperial), "Dew\u{00A0}point\u{00A0}50°\ncomfortable")
        XCTAssertEqual(MenuSummary.humidityCaption(dewPointC: 16, units: imperial), "Dew\u{00A0}point\u{00A0}61°\nsticky")
        XCTAssertEqual(MenuSummary.humidityCaption(dewPointC: 20, units: imperial), "Dew\u{00A0}point\u{00A0}68°\nmuggy")
        XCTAssertEqual(MenuSummary.humidityCaption(dewPointC: nil, units: imperial), "")
        for dewPoint in stride(from: -30.0, through: 30.0, by: 1.3) {
            for units in [imperial, metric] {
                let caption = MenuSummary.humidityCaption(dewPointC: dewPoint, units: units)
                let lines = caption.components(separatedBy: "\n")
                XCTAssertEqual(lines.count, 2, caption)
                XCTAssertFalse(caption.contains("·"), "no dot to be left at the end of a line")
                XCTAssertFalse(lines[0].contains(" "), "the first line can't wrap")
                XCTAssertTrue(lines[0].hasSuffix("°"), "no unit letter on the dew point")
                XCTAssertEqual(lines[1], MenuSummary.comfort(dewPointC: dewPoint)?.lowercased())
                XCTAssertLessThanOrEqual(lines[0].count, 14)
            }
        }
    }

    func testUVCaptionHasNoDotToLeaveBehind() {
        XCTAssertEqual(MenuSummary.uvCaption(index: 4.4, dayMax: 6.6), "Moderate\nmax\u{00A0}7")
        XCTAssertEqual(MenuSummary.uvCaption(index: 9, dayMax: 10.2), "Very High\nmax\u{00A0}10")
        XCTAssertEqual(MenuSummary.uvCaption(index: 0, dayMax: nil), "Low")
        XCTAssertFalse(MenuSummary.uvCaption(index: 11, dayMax: 12).contains("·"))
    }

    // MARK: 1.8 Pressure trend

    func testPressureTrendWords() {
        XCTAssertNil(PressureTrend(change: nil))
        XCTAssertEqual(PressureTrend(change: 0), .steady)
        XCTAssertEqual(PressureTrend(change: 0.49), .steady)
        XCTAssertEqual(PressureTrend(change: -0.49), .steady)
        XCTAssertEqual(PressureTrend(change: 0.5), .rising)
        XCTAssertEqual(PressureTrend(change: -0.5), .falling)
        XCTAssertEqual(PressureTrend(change: 6), .rising)
        XCTAssertEqual(PressureTrend(change: -6), .falling)
        XCTAssertEqual(PressureTrend.allCases.map(\.rawValue), ["Rising", "Steady", "Falling"])
        XCTAssertEqual(PressureTrend.allCases.map(\.symbol), ["arrow.up", "equal", "arrow.down"])
        XCTAssertEqual(PressureTrend.threshold, 0.5)
    }

    func testPressureChangeIsOverTheNextThreeHours() {
        func hours(_ values: [Double?]) -> [HourlyForecast] {
            values.enumerated().map { i, value in
                HourlyForecast(time: at("2026-12-23 18:00").addingTimeInterval(Double(i) * 3600), temperature: 8,
                               weatherCode: 3, isDay: false, pressure: value)
            }
        }
        // 6 PM (the hour just reached), 7, 8 and 9 PM. 10 PM is past the 3 hours, and 5 PM is over.
        let rising = report(hourly: [hour("2026-12-23 17:00", pressure: 990)] + hours([1010, 1011, 1012, 1013.2, 1030]))
        XCTAssertEqual(PressureTrend.change(rising, now: now) ?? 0, 3.2, accuracy: 0.0001)
        XCTAssertEqual(PressureTrend.next(rising, now: now), .rising)
        XCTAssertEqual(PressureTrend.next(report(hourly: hours([1013, 1012.2, 1011, 1010.4])), now: now), .falling)
        XCTAssertEqual(PressureTrend.next(report(hourly: hours([1013, 1016, 1009, 1013.4])), now: now), .steady, "first to last")
        // Hours without a pressure are skipped. With fewer than two there is no trend.
        XCTAssertEqual(PressureTrend.next(report(hourly: hours([nil, 1010, nil, 1012])), now: now), .rising)
        XCTAssertNil(PressureTrend.next(report(hourly: hours([1010, nil, nil, nil])), now: now))
        XCTAssertNil(PressureTrend.next(report(hourly: hours([nil, nil, nil, nil])), now: now))
        XCTAssertNil(PressureTrend.next(report(), now: now))
        XCTAssertNil(PressureTrend.change(report(hourly: hours([1010])), now: now))
    }

    // MARK: 1.5, 1.8, 1.9, 1.13 The tiles

    func full(isDay: Bool = true, uv: Double? = 4.4, air: AirQuality? = AirQuality(usAQI: 42, pm25: 8, pm10: 12, ozone: 30),
              sun: Bool = true) -> WeatherReport {
        var today = day("2026-12-23", code: 61, pop: 80)
        var tomorrow = day("2026-12-24", code: 3, pop: 20)
        today.uvIndexMax = 6.6
        if sun {
            today.sunrise = at("2026-12-23 07:17"); today.sunset = at("2026-12-23 16:32")
            tomorrow.sunrise = at("2026-12-24 07:18"); tomorrow.sunset = at("2026-12-24 16:33")
        }
        let hours = [hour("2026-12-23 18:00", pop: 60, pressure: 1013, gust: 30),
                     hour("2026-12-23 19:00", pop: 20, pressure: 1012.6, gust: 80.5),
                     hour("2026-12-23 20:00", pop: 35, pressure: 1011.5, gust: 40),
                     hour("2026-12-23 21:00", pop: 10, pressure: 1011, gust: 20),
                     hour("2026-12-24 01:00", pop: 90, pressure: 1009, gust: 60)]
        return report(current: current(isDay: isDay, uvIndex: uv), hourly: hours, daily: [today, tomorrow], air: air)
    }

    func tiles(_ report: WeatherReport, units: DisplayUnits? = nil) -> [MenuTile] {
        MenuSummary.tiles(report, units: units ?? imperial, now: now, timeLabel: { "at " + self.clock($0) })
    }

    func testDaytimeTiles() {
        let all = tiles(full())
        XCTAssertEqual(all.map(\.kind), [.wind, .humidity, .uv, .airQuality, .sun, .pressure])
        XCTAssertEqual(all.map(\.title), ["Wind", "Humidity", "UV", "Air quality", "Sunrise", "Pressure"])
        XCTAssertEqual(all.map(\.symbol), ["wind", "humidity.fill", "sun.max.fill", "aqi.medium", "sunrise.fill",
                                            "gauge.with.dots.needle.50percent"])
        XCTAssertEqual(all.map(\.value), ["12 mph", "89%", "4", "42", "at 7 AM", "29.91 inHg"])
        XCTAssertEqual(all.map(\.caption), ["SE · 24-h peak 50\u{00A0}mph", "Dew\u{00A0}point\u{00A0}52°\ncomfortable",
                                             "Moderate\nmax\u{00A0}7", "Good", "tomorrow", "Falling"])
        XCTAssertEqual(all.map(\.spoken), ["Wind, 12 mph, from SE, 24-hour peak gust 50 mph",
                                            "Humidity, 89%, Dew point 52°, comfortable", "UV, 4, Moderate, max 7",
                                            "Air quality, 42, Good", "Sunrise, at 7 AM, tomorrow", "Pressure, 29.91 inHg, Falling"])
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        let metricTiles = tiles(full(), units: metric)
        XCTAssertEqual(metricTiles[0].value, "19 km/h")
        XCTAssertEqual(metricTiles[0].caption, "SE · 24-h peak 81\u{00A0}km/\u{2060}h")
        XCTAssertEqual(metricTiles[5].value, "1013 hPa")
    }

    func testAfterDarkTheUVTileGivesWayToTheChanceOfRain() {
        let all = tiles(full(isDay: false, uv: 0))
        XCTAssertEqual(all.map(\.kind), [.wind, .humidity, .rainToday, .airQuality, .sun, .pressure])
        let rain = all[2]
        XCTAssertEqual(rain.title, "Rain today")
        XCTAssertEqual(rain.symbol, "drop.fill")
        // The number is the Today row's: the highest of the hours left today (35%), not the stored 80%.
        XCTAssertEqual(rain.value, "35%")
        XCTAssertEqual(rain.value, HourlyDisplay.dailyCaption(full().daily[0], in: full(), units: imperial, now: now)?.text)
        XCTAssertEqual(rain.caption, "")
        XCTAssertEqual(rain.spoken, "Rain today, 35%")
    }

    func testTheSwapNeedsAChanceToShow() {
        // No row for today, so no chance: the UV tile stays.
        var noToday = full(isDay: false, uv: 0)
        noToday.daily.removeFirst()
        XCTAssertEqual(tiles(noToday).map(\.kind), [.wind, .humidity, .uv, .airQuality, .sun, .pressure])
        // A today without any chance, stored or hourly (MET Norway).
        var noChance = full(isDay: false, uv: 0)
        noChance.daily[0].precipitationProbability = nil
        noChance.hourly = noChance.hourly.map { var h = $0; h.precipitationProbability = nil; return h }
        XCTAssertEqual(tiles(noChance).map(\.kind), [.wind, .humidity, .uv, .airQuality, .sun, .pressure])
        // Neither a chance nor a UV index: five tiles.
        noChance.current.uvIndex = nil
        XCTAssertEqual(tiles(noChance).map(\.kind), [.wind, .humidity, .airQuality, .sun, .pressure])
        // No hours left today: the stored chance.
        var noHours = full(isDay: false, uv: 0)
        noHours.hourly = []
        XCTAssertEqual(tiles(noHours).first { $0.kind == .rainToday }?.value, "80%")
        // By day the UV tile stays whatever the chance.
        XCTAssertEqual(tiles(full(isDay: true, uv: 0))[2].kind, .uv)
    }

    func testByDayTheChanceOnlyFillsAGap() {
        // No air quality: pressure moves up and today's chance takes the sixth place, as before.
        let gap = tiles(full(air: nil))
        XCTAssertEqual(gap.map(\.kind), [.wind, .humidity, .uv, .sun, .pressure, .rainToday])
        XCTAssertEqual(gap[5].value, "35%")
        // At night it is already the third tile, and never appears twice.
        XCTAssertEqual(tiles(full(isDay: false, uv: 0, air: nil)).map(\.kind), [.wind, .humidity, .rainToday, .sun, .pressure])
        // No humidity, no UV, no air quality, no sun times.
        var sparse = full(air: nil, sun: false)
        sparse.current.humidity = nil
        sparse.current.uvIndex = nil
        XCTAssertEqual(tiles(sparse).map(\.kind), [.wind, .pressure, .rainToday])
        // Wind is always there, with a dash when the source gave none.
        var calm = report(current: current(pressure: nil, windSpeed: nil, windDirection: nil, uvIndex: nil))
        calm.current.humidity = nil
        XCTAssertEqual(tiles(calm), [MenuTile(kind: .wind, symbol: "wind", title: "Wind", value: "--", caption: "", spokenCaption: "")])
        XCTAssertEqual(tiles(calm)[0].spoken, "Wind, --")
    }

    func testSnowDayTitleSunCaptionAndPressureCaption() {
        var snowy = full(isDay: false, uv: 0)
        snowy.daily[0].weatherCode = 73
        XCTAssertEqual(tiles(snowy)[2].title, "Snow today")
        // Before sunset the next sun event is today's sunset.
        let afternoon = MenuSummary.tiles(full(), units: imperial, now: at("2026-12-23 15:00"), timeLabel: clock)
        let sun = afternoon.first { $0.kind == .sun }
        XCTAssertEqual(sun?.title, "Sunset")
        XCTAssertEqual(sun?.symbol, "sunset.fill")
        XCTAssertEqual(sun?.caption, "today")
        // No hourly pressure: the tile keeps its value and has no trend to name.
        var flat = full()
        flat.hourly = flat.hourly.map { var h = $0; h.pressure = nil; return h }
        let pressure = tiles(flat).first { $0.kind == .pressure }
        XCTAssertEqual(pressure?.value, "29.91 inHg")
        XCTAssertEqual(pressure?.caption, "")
        var steady = full()
        steady.hourly = steady.hourly.map { var h = $0; h.pressure = 1013.2; return h }
        XCTAssertEqual(tiles(steady).first { $0.kind == .pressure }?.caption, "Steady")
        var rising = full()
        rising.hourly = rising.hourly.enumerated().map { i, hour in var h = hour; h.pressure = 1000 + Double(i); return h }
        XCTAssertEqual(tiles(rising).first { $0.kind == .pressure }?.caption, "Rising")
    }

    func testNoCaptionNeedsAThirdLineOrLeavesADotAtTheEndOfOne() {
        var reports = [full(), full(isDay: false, uv: 0), full(air: nil), full(uv: 11.2)]
        var extreme = full()
        extreme.current.windDirection = 292.5
        extreme.current.dewPoint = -28
        extreme.hourly[1].windGust = 322
        reports.append(extreme)
        for report in reports {
            for speed in SpeedUnit.allCases {
                for temperature in TemperatureUnit.allCases {
                    var units = imperial
                    units.speed = speed
                    units.temperature = temperature
                    let all = tiles(report, units: units)
                    XCTAssertLessThanOrEqual(all.count, MenuSummary.tileLimit)
                    for tile in all {
                        let lines = tile.caption.components(separatedBy: "\n")
                        XCTAssertLessThanOrEqual(lines.count, 2, tile.caption)
                        for line in lines {
                            XCTAssertFalse(line.hasSuffix("·"), tile.caption)
                            XCTAssertFalse(line.hasPrefix("·"), tile.caption)
                        }
                        // Only the wind caption wraps by itself, and only once: it has at most 25 characters.
                        if lines.count == 2 { XCTAssertFalse(tile.caption.contains(" "), tile.caption) }
                        XCTAssertLessThanOrEqual(MenuSummary.plain(tile.caption).count, 26, tile.caption)
                        XCTAssertFalse(tile.spoken.contains("\n"))
                        XCTAssertFalse(tile.spoken.contains("\u{2060}"))
                        XCTAssertFalse(tile.spoken.contains("\u{00A0}"))
                        XCTAssertFalse(tile.spoken.contains("·"))
                    }
                }
            }
        }
    }

    func testTilesComeInRowsOfThree() {
        let all = tiles(full())
        XCTAssertEqual(MenuSummary.tileRows(all).map(\.count), [3, 3])
        XCTAssertEqual(MenuSummary.tileRows(all).flatMap { $0 }, all)
        XCTAssertEqual(MenuSummary.tileRows(Array(all.prefix(5))).map(\.count), [3, 2])
        XCTAssertEqual(MenuSummary.tileRows(Array(all.prefix(3))).map(\.count), [3])
        XCTAssertEqual(MenuSummary.tileRows(Array(all.prefix(1))).map(\.count), [1])
        XCTAssertEqual(MenuSummary.tileRows([]).count, 0)
        XCTAssertEqual(MenuSummary.tileRows(all, columns: 4).map(\.count), [4, 2])
        XCTAssertEqual(MenuSummary.tileRows(all, columns: 0).count, 0)
        XCTAssertEqual(MenuSummary.tileColumns, 3)
        XCTAssertEqual(MenuSummary.tileLimit, 6)
    }

    // MARK: 1.7 Alert row

    func testAlertRowSaysHowManyMore() {
        XCTAssertEqual(MenuSummary.alertTitle(event: "Flood Warning", count: 1), "Flood Warning")
        XCTAssertEqual(MenuSummary.alertTitle(event: "Flood Warning", count: 2), "Flood Warning +1\u{00A0}more")
        XCTAssertEqual(MenuSummary.alertTitle(event: "Flood Warning", count: 3), "Flood Warning +2\u{00A0}more")
        XCTAssertEqual(MenuSummary.alertTitle(event: "Flood Warning", count: 0), "Flood Warning")
        XCTAssertEqual(MenuSummary.plain(MenuSummary.alertTitle(event: "Flood Warning", count: 3)), "Flood Warning +2 more")
        XCTAssertEqual(MenuSummary.alertAccessibilityLabel(event: "Flood Warning", count: 1), "Flood Warning")
        XCTAssertEqual(MenuSummary.alertAccessibilityLabel(event: "Flood Warning", count: 2), "Flood Warning, and 1 more alert")
        XCTAssertEqual(MenuSummary.alertAccessibilityLabel(event: "Flood Warning", count: 3), "Flood Warning, and 2 more alerts")
        XCTAssertEqual(MenuSummary.alertAccessibilityLabel(event: "Flood Warning", count: 0), "Flood Warning")
    }

    // MARK: 1.11 Footer

    func testTheUnitItemSaysWhatItWillShow() {
        XCTAssertEqual(MenuSummary.unitToggleTitle(current: .fahrenheit), "Show °C")
        XCTAssertEqual(MenuSummary.unitToggleTitle(current: .celsius), "Show °F")
    }

    // MARK: 1.13 Other cities

    func testOtherCitiesBadgeSaysWhenTheListIsCut() {
        XCTAssertEqual(MenuSummary.otherCitiesLimit, 5)
        XCTAssertEqual(MenuSummary.otherCitiesBadge(total: 1), "1")
        XCTAssertEqual(MenuSummary.otherCitiesBadge(total: 5), "5")
        XCTAssertEqual(MenuSummary.otherCitiesBadge(total: 6), "5 of 6")
        XCTAssertEqual(MenuSummary.otherCitiesBadge(total: 15), "5 of 15")
        XCTAssertEqual(MenuSummary.otherCitiesBadge(total: 0), "0")
        XCTAssertEqual(MenuSummary.otherCitiesBadge(total: 4, limit: 3), "3 of 4")
        XCTAssertEqual(MenuSummary.otherCitiesSpoken(total: 1), "1 other city")
        XCTAssertEqual(MenuSummary.otherCitiesSpoken(total: 5), "5 other cities")
        XCTAssertEqual(MenuSummary.otherCitiesSpoken(total: 15), "15 other cities, the first 5 listed")
    }

    // MARK: 1.6 One-line day label

    func testTheDropdownsDayLabelIsOneLine() {
        func label(_ text: String, zone: TimeZone? = nil) -> DailyDateLabel {
            DailyDateLabel.label(day: at(text, in: zone), now: now, timeZone: zone ?? newYork, locale: enUS)
        }
        XCTAssertEqual(label("2026-12-23 00:00").compactTitle, "Today")
        XCTAssertEqual(label("2026-12-24 00:00").compactTitle, "Thu 24")
        XCTAssertEqual(label("2026-12-27 00:00").compactTitle, "Sun 27")
        XCTAssertEqual(label("2027-01-01 00:00").compactTitle, "Fri 1", "no leading zero, and no year")
        XCTAssertEqual(label("2026-12-22 00:00").compactTitle, "Tue 22", "a stale first row is not today")
        // The main window's two lines are as they were.
        let thursday = label("2026-12-24 00:00")
        XCTAssertEqual(thursday.weekdayTitle, "Thu")
        XCTAssertEqual(thursday.dateLine, "Dec 24")
        XCTAssertEqual(thursday.accessibility, "Thursday, December 24")
        XCTAssertEqual(label("2026-12-23 00:00").accessibility, "Today, Wednesday, December 23")
        // The day is the city's: this instant is still the 23rd in New York and already the 24th in Auckland.
        let auckland = TimeZone(identifier: "Pacific/Auckland")!
        XCTAssertEqual(label("2026-12-24 00:00", zone: auckland).compactTitle, "Today")
        XCTAssertEqual(label("2026-12-25 00:00", zone: auckland).compactTitle, "Fri 25")
        for offset in 0..<10 {
            let row = DailyDateLabel.label(day: at("2026-12-23 00:00").addingTimeInterval(Double(offset) * 86_400 + 3600),
                                           now: now, timeZone: newYork, locale: enUS)
            XCTAssertFalse(row.compactTitle.contains("\n"))
            XCTAssertLessThanOrEqual(row.compactTitle.count, 6, row.compactTitle)
            XCTAssertTrue(row.isToday ? row.compactTitle == "Today" : row.compactTitle.hasPrefix(row.weekdayTitle + " "))
        }
    }

    // MARK: 1.12 What VoiceOver reads for a daily row

    func testDailyRowIsSpokenWithItsCaption() {
        let r = evening()
        let today = r.daily[0]
        let label = DailyDateLabel.label(day: today.date, now: now, timeZone: newYork, locale: enUS)
        let caption = HourlyDisplay.dailyCaption(today, in: r, units: imperial, now: now)
        XCTAssertEqual(MenuSummary.dailyRowSpoken(today, label: label, caption: caption, units: imperial),
                       "Today, Wednesday, December 23, \(today.condition.description), 30%, 36°F, 50°F")
        XCTAssertEqual(MenuSummary.dailyRowSpoken(today, label: label, caption: nil, units: metric),
                       "Today, Wednesday, December 23, \(today.condition.description), 2°C, 10°C")
        // A snow amount is read as an amount, and ice that only counts from now says so.
        var snowy = day("2026-12-24", code: 73, pop: 90)
        snowy.snowfallSum = 8.4
        let thursday = DailyDateLabel.label(day: snowy.date, now: now, timeZone: newYork, locale: enUS)
        XCTAssertEqual(MenuSummary.dailyRowSpoken(snowy, label: thursday, caption: HourlyDisplay.dailyCaption(snowy, units: imperial),
                                                  units: imperial),
                       "Thursday, December 24, \(snowy.condition.description), Snow, \(imperial.snowString(8.4)), 36°F, 50°F")
        var icy = day("2026-12-23", code: 67, pop: 90)
        icy.winter = WinterDayDisplay(kind: .sleet, iceMm: 6, wetHours: 8, includesSnow: false, iceFromNow: true)
        let ice = HourlyDisplay.dailyCaption(icy, units: imperial)
        let spoken = MenuSummary.dailyRowSpoken(icy, label: label, caption: ice, units: imperial)
        XCTAssertTrue(spoken.contains(", Sleet, Ice from now, "), spoken)
        XCTAssertFalse(spoken.contains(icy.condition.description), "the analysed day names what falls")
    }
}
