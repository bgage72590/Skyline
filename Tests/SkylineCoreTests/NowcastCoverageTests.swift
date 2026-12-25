import Foundation
import XCTest
@testable import SkylineCore

/// How far the 15-minute forecast reaches, what a dry one settles, and that nothing says more than it has
/// (rain-model review 5.2 and 5.3).
///
/// The reports here are shaped like the ones the app gets: Open-Meteo answers a request made at 9:07 with the
/// quarters 9:00, 9:15 … 10:45, the first of which has already ended. Everything is made up; no place's real
/// forecast is in this file.
final class NowcastCoverageTests: XCTestCase {
    private let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                      coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                      timeZoneIdentifier: "America/New_York")
    /// 9:00 AM in New York, October 11 2026.
    private let nine = Date(timeIntervalSince1970: 1_791_723_600)

    private func clock(_ hour: Int, _ minute: Int = 0) -> Date {
        nine.addingTimeInterval(Double(hour - 9) * 3600 + Double(minute) * 60)
    }

    private func label(_ time: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = nyc.timeZone
        f.dateFormat = "h a"
        return f.string(from: time)
    }

    /// What Open-Meteo returns to a request made at `fetched`: `count` values from the quarter hour the request
    /// falls in. `wet` maps a value's place in the list to its amount.
    private func quarters(_ count: Int = Endpoints.nowcastQuarters, fetched: Date, wet: [Int: Double] = [:]) -> [MinutelyPrecipitation] {
        let first = (fetched.timeIntervalSince1970 / 900).rounded(.down) * 900
        return (0..<count).map {
            MinutelyPrecipitation(time: Date(timeIntervalSince1970: first + Double($0) * 900), precipitation: wet[$0] ?? 0)
        }
    }

    /// Hours named by their end, from the 8 AM column to 11 PM. `chances` maps a column (10 is 10 AM) to its
    /// chance; the others get 5%.
    private func hours(_ chances: [Int: Double] = [:], codes: [Int: Int] = [:], temperature: Double = 12) -> [HourlyForecast] {
        (8...23).map { column in
            HourlyForecast(time: clock(column), temperature: temperature, precipitationProbability: chances[column] ?? 5,
                           precipitation: (chances[column] ?? 0) >= 30 ? 1 : 0, weatherCode: codes[column] ?? 3, isDay: true)
        }
    }

    private func report(at now: Date, hourly: [HourlyForecast], minutely: [MinutelyPrecipitation], code: Int = 3,
                        temperature: Double = 12) -> WeatherReport {
        let current = CurrentConditions(time: now, temperature: temperature, apparentTemperature: temperature, humidity: 60,
                                        dewPoint: nil, weatherCode: code, isDay: true, precipitation: 0, cloudCover: nil,
                                        pressure: nil, windSpeed: 5, windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        return WeatherReport(location: nyc, fetchedAt: now, timeZoneIdentifier: "America/New_York", current: current,
                             hourly: hourly, daily: [], minutely: minutely)
    }

    private func card(_ report: WeatherReport, at now: Date) -> String? {
        MenuSummary.rainTiming(report, now: now, hourLabel: label)
    }

    private func siri(_ report: WeatherReport, at now: Date) -> String {
        IntentText.rain(report, name: "NYC", now: now)
    }

    // MARK: How far it reaches

    func testTheRequestAsksForEightQuarters() throws {
        XCTAssertEqual(Endpoints.nowcastQuarters, 8)
        let url = Endpoints.openMeteoForecastB(nyc.coordinate)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "forecast_minutely_15" }?.value, "8")
        XCTAssertEqual(items.first { $0.name == "minutely_15" }?.value, "precipitation")
    }

    /// The arithmetic behind "8 quarters are not 2 hours": the first value is the quarter that has just ended.
    func testHowFarEachCountReaches() {
        for minute in 0..<60 {
            let now = clock(9, minute)
            for (count, least, most) in [(8, 90.0, 105.0), (9, 105, 120), (10, 120, 135), (12, 150, 165)] {
                let until = RainTiming.nowcastCoveredUntil(quarters(count, fetched: now), now: now)
                let reach = until.map { $0.timeIntervalSince(now) / 60 } ?? 0
                XCTAssertGreaterThan(reach, least, "\(count) quarters at 9:\(minute)")
                XCTAssertLessThanOrEqual(reach, most, "\(count) quarters at 9:\(minute)")
            }
            // So 8 never reach 2 hours, 9 do only on the quarter hour itself, and 10 are the fewest that always do.
            XCTAssertEqual(RainTiming.nowcastWindow(quarters(8, fetched: now), now: now), "90 minutes")
            XCTAssertEqual(RainTiming.nowcastWindow(quarters(9, fetched: now), now: now), minute % 15 == 0 ? "2 hours" : "90 minutes")
            XCTAssertEqual(RainTiming.nowcastWindow(quarters(10, fetched: now), now: now), "2 hours")
        }
    }

    func testAnOlderNowcastReachesLess() {
        let fetched = clock(9, 7) // quarters 9:00 … 10:45
        let list = quarters(fetched: fetched)
        func window(_ minutesLater: Double) -> String { RainTiming.nowcastWindow(list, now: fetched.addingTimeInterval(minutesLater * 60)) }
        XCTAssertEqual(window(0), "90 minutes")
        XCTAssertEqual(window(8), "90 minutes", "9:15, and 10:45 is 90 minutes off")
        XCTAssertEqual(window(9), "hour")
        XCTAssertEqual(window(38), "hour", "9:45")
        XCTAssertEqual(window(39), "30 minutes")
        XCTAssertEqual(window(68), "30 minutes", "10:15")
        XCTAssertEqual(window(69), "few minutes")
        XCTAssertEqual(window(97), "few minutes", "10:44")
        XCTAssertNil(RainTiming.nowcastCoveredUntil(list, now: clock(10, 45)), "its last quarter has ended")
        XCTAssertNil(RainTiming.nowcastCoveredUntil([], now: fetched))
    }

    /// A quarter the answer left out (a null in the column) ends what the nowcast speaks for.
    func testAGapEndsTheStretch() {
        let now = clock(9, 7)
        var list = quarters(fetched: now)
        list.remove(at: 4) // 10:00
        XCTAssertEqual(RainTiming.nowcastCoveredUntil(list, now: now), clock(9, 45))
        list.remove(at: 1) // 9:15, the quarter under way
        XCTAssertNil(RainTiming.nowcastCoveredUntil(list, now: now), "it says nothing about now")
        // Out of order makes no difference.
        XCTAssertEqual(RainTiming.nowcastCoveredUntil(quarters(fetched: now).reversed(), now: now), clock(10, 45))
    }

    /// With the 8 quarters of a fresh answer: always the hour under way, the next one from a quarter past, and
    /// never the one after that.
    func testWhichHoursEightQuartersCover() throws {
        for minute in 0..<60 {
            let now = clock(9, minute)
            let until = try XCTUnwrap(RainTiming.nowcastCoveredUntil(quarters(fetched: now), now: now))
            XCTAssertGreaterThanOrEqual(until, clock(10), "9:\(minute)")
            XCTAssertEqual(until >= clock(11), minute >= 15, "9:\(minute)")
            XCTAssertLessThan(until, clock(12), "9:\(minute)")
        }
    }

    // MARK: What a dry one settles

    /// The rule ran only for a nowcast of 2 hours, which a request for 8 quarters never returns. It runs now for
    /// whatever the nowcast covers.
    func testADryNowcastSettlesTheHoursItCovers() {
        let now = clock(9, 20) // quarters 9:15 … 11:00: the 10 AM and 11 AM columns
        let dry = quarters(fetched: now)
        let hourly = hours([10: 80, 11: 70])
        XCTAssertNil(report(at: now, hourly: hourly, minutely: dry).nowcastSummary(at: now))
        XCTAssertEqual(card(report(at: now, hourly: hourly, minutely: dry), at: now), "No rain expected in the next 12 hours")
        XCTAssertEqual(card(report(at: now, hourly: hourly, minutely: []), at: now), "Rain likely now (80%)",
                       "without a nowcast the hourly forecast speaks, as before")
        // The first likely hour it doesn't cover is the one named.
        let later = hours([10: 80, 11: 70, 12: 60])
        XCTAssertEqual(card(report(at: now, hourly: later, minutely: dry), at: now), "Rain likely around 12 PM (60%)")
        XCTAssertEqual(RainTiming.next(report(at: now, hourly: later, minutely: dry), now: now)?.kind,
                       .starting(at: clock(12), pop: 60, kind: "Rain"))
        // A lesser chance in the hours it covers isn't a "small chance" either.
        XCTAssertEqual(card(report(at: now, hourly: hours([10: 35, 14: 25]), minutely: dry), at: now),
                       "Small chance of rain (25%) in the next 12 hours")
    }

    func testASingleBlipIsStillNoLine() {
        let now = clock(9, 20)
        let blip = quarters(fetched: now, wet: [3: 0.12])
        let r = report(at: now, hourly: hours([10: 80]), minutely: blip)
        XCTAssertNil(r.nowcastSummary(at: now))
        XCTAssertEqual(card(r, at: now), "No rain expected in the next 12 hours")
    }

    /// An hour that runs past the last quarter is the hourly forecast's. The rule as written skipped every hour
    /// that started inside the covered stretch, however little of it the nowcast had seen.
    func testAnHourThatRunsPastTheNowcastKeepsItsChance() {
        let early = clock(9, 7) // quarters 9:00 … 10:45: the 11 AM column runs a quarter hour past them
        XCTAssertEqual(card(report(at: early, hourly: hours([11: 80]), minutely: quarters(fetched: early)), at: early),
                       "Rain likely around 11 AM (80%)")
        // A nowcast of 2 hours and a little: 10 quarters at 9:07 end at 11:15, a quarter hour into the noon column.
        let ten = quarters(10, fetched: early)
        XCTAssertEqual(RainTiming.nowcastCoveredUntil(ten, now: early), clock(11, 15))
        XCTAssertEqual(card(report(at: early, hourly: hours([10: 80, 11: 80, 12: 80]), minutely: ten), at: early),
                       "Rain likely around 12 PM (80%)")
        // And the hour under way is the nowcast's for as long as a quarter of it is left.
        let late = clock(9, 50) // quarters 9:45 … 11:30
        XCTAssertEqual(card(report(at: late, hourly: hours([10: 90, 12: 55]), minutely: quarters(fetched: late)), at: late),
                       "Rain likely around 12 PM (55%)")
    }

    func testAnOldNowcastSettlesLess() {
        let fetched = clock(9, 7)
        let list = quarters(fetched: fetched) // ends 10:45
        let hourly = hours([10: 80, 11: 70])
        // At 9:50 it still covers the hour under way.
        XCTAssertEqual(card(report(at: clock(9, 50), hourly: hourly, minutely: list), at: clock(9, 50)), "Rain likely around 11 AM (70%)")
        // At 10:50 it has run out, and the hourly forecast is all there is.
        XCTAssertEqual(card(report(at: clock(10, 50), hourly: hourly, minutely: list), at: clock(10, 50)), "Rain likely now (70%)")
    }

    func testRainInTheHeaderOverADryNowcast() {
        // Both hours ahead are the nowcast's, and it is dry: easing, whatever their hourly chance.
        let now = clock(9, 20)
        let wetHours = hours([10: 80, 11: 80])
        let r = report(at: now, hourly: wetHours, minutely: quarters(fetched: now), code: 63)
        XCTAssertEqual(card(r, at: now), "Rain ending soon")
        XCTAssertEqual(RainTiming.next(r, now: now)?.kind, .endingSoon)
        XCTAssertEqual(card(report(at: now, hourly: wetHours, minutely: [], code: 63), at: now), "Rain ending around 11 AM",
                       "without a nowcast: the hourly rule, as before")
        // At 9:07 the nowcast stops at 10:45, and the 11 AM column is still wet by the hourly forecast.
        let early = clock(9, 7)
        XCTAssertEqual(card(report(at: early, hourly: wetHours, minutely: quarters(fetched: early), code: 63), at: early),
                       "Rain ending around 11 AM")
        // Rain all day by the hourly forecast: two dry hours by the nowcast are still "ending soon".
        let allDay = hours(Dictionary(uniqueKeysWithValues: (10...23).map { ($0, 80.0) }))
        XCTAssertEqual(card(report(at: now, hourly: allDay, minutely: quarters(fetched: now), code: 63), at: now), "Rain ending soon")
        XCTAssertEqual(card(report(at: early, hourly: allDay, minutely: quarters(fetched: early), code: 63), at: early),
                       "Rain continuing for the next 12 hours")
    }

    /// The nowcast's own lines are untouched.
    func testALineFromTheNowcastStillWins() {
        let now = clock(9, 20)
        let starting = report(at: now, hourly: hours([10: 80]), minutely: quarters(fetched: now, wet: [3: 0.4, 4: 0.5]))
        XCTAssertEqual(card(starting, at: now), "Rain starting in about 25 min")
        let raining = report(at: now, hourly: hours([10: 80]), minutely: quarters(fetched: now, wet: [1: 0.4, 2: 0.5]), code: 63)
        XCTAssertEqual(card(raining, at: now), "Rain stopping in about 25 min")
    }

    // MARK: Siri

    /// Review 5.2: dry quarters, and 70% in the 4 PM column. Siri said "no rain expected in the next 2 hours".
    func testSiriNoLongerIgnoresTheHourlyChance() {
        let now = clock(9, 20)
        let r = report(at: now, hourly: hours([16: 70]), minutely: quarters(fetched: now))
        XCTAssertEqual(siri(r, at: now), "NYC: Rain likely around 4 PM (70%).")
        XCTAssertTrue(Briefing.headline(r, now: now, hourLabel: label, units: .metric).hasPrefix("Rain likely around 4 PM (70%)."))
        // An hour the nowcast has seen only part of counts too: at 9:07 that is the 11 AM column.
        let early = clock(9, 7)
        XCTAssertEqual(siri(report(at: early, hourly: hours([11: 70]), minutely: quarters(fetched: early)), at: early),
                       "NYC: Rain likely around 11 AM (70%).")
        XCTAssertEqual(siri(report(at: now, hourly: hours(), minutely: quarters(fetched: now)), at: now),
                       "NYC: No rain expected in the next 12 hours.")
        XCTAssertEqual(siri(report(at: now, hourly: hours([15: 25]), minutely: quarters(fetched: now)), at: now),
                       "NYC: Small chance of rain (25%) in the next 12 hours.")
        XCTAssertEqual(siri(report(at: now, hourly: hours([10: 80, 11: 80]), minutely: quarters(fetched: now), code: 63), at: now),
                       "NYC: Rain ending soon.")
    }

    func testSiriSaysWhatTheCardSays() throws {
        let forecasts: [[HourlyForecast]] = [hours(), hours([10: 80]), hours([10: 80, 11: 70, 12: 60]), hours([16: 70]),
                                             hours([13: 25]), hours([11: 45, 12: 45, 13: 90])]
        for (index, hourly) in forecasts.enumerated() {
            for minute in stride(from: 0, to: 60, by: 4) {
                for code in [3, 63] {
                    let now = clock(9, minute)
                    let r = report(at: now, hourly: hourly, minutely: quarters(fetched: now), code: code)
                    let line = try XCTUnwrap(card(r, at: now))
                    XCTAssertEqual(siri(r, at: now), "NYC: \(line).", "forecast \(index) at 9:\(minute), code \(code)")
                }
            }
        }
    }

    func testSiriNamesWhatFalls() {
        let now = clock(9, 20)
        func answer(_ temperature: Double, _ chances: [Int: Double] = [:], codes: [Int: Int] = [:]) -> String {
            siri(report(at: now, hourly: hours(chances, codes: codes, temperature: temperature), minutely: quarters(fetched: now),
                        temperature: temperature), at: now)
        }
        XCTAssertEqual(answer(-3), "NYC: No snow expected in the next 12 hours.")
        XCTAssertEqual(answer(1), "NYC: No rain or snow expected in the next 12 hours.")
        XCTAssertEqual(answer(-3, [15: 80], codes: [15: 73]), "NYC: Snow likely around 3 PM (80%).")
        XCTAssertEqual(answer(1, [15: 80], codes: [15: 68]), "NYC: Sleet likely around 3 PM (80%).")
        XCTAssertEqual(answer(-1, [15: 80], codes: [15: 66]), "NYC: Freezing rain likely around 3 PM (80%).")
        XCTAssertEqual(answer(-3, [15: 25]), "NYC: Small chance of snow (25%) in the next 12 hours.")
        XCTAssertFalse(answer(-3, [15: 80], codes: [15: 73]).lowercased().contains("rain"))
    }

    /// With no hourly forecast to go by, the 15-minute one answers alone, for as far as it reaches.
    func testSiriWithoutAnHourlyForecast() {
        let now = clock(9, 20)
        XCTAssertEqual(siri(report(at: now, hourly: [], minutely: quarters(fetched: now)), at: now),
                       "NYC: no rain expected in the next 90 minutes.")
        XCTAssertEqual(siri(report(at: now, hourly: [], minutely: quarters(10, fetched: now)), at: now),
                       "NYC: no rain expected in the next 2 hours.")
        XCTAssertEqual(siri(report(at: now, hourly: [], minutely: quarters(fetched: now), temperature: -4), at: now),
                       "NYC: no snow expected in the next 90 minutes.")
        // A header that still says rain over one light quarter.
        XCTAssertEqual(siri(report(at: now, hourly: [], minutely: quarters(fetched: now, wet: [3: 0.12]), code: 63), at: now),
                       "NYC: Rain continuing for the next 90 minutes.")
        // Hours that give neither a chance nor an amount are no forecast of rain either.
        let bare = (8...23).map { HourlyForecast(time: clock($0), temperature: 12, weatherCode: 3, isDay: true) }
        let unknown = report(at: now, hourly: bare, minutely: quarters(fetched: now))
        XCTAssertEqual(card(unknown, at: now), "Chance of rain unavailable right now")
        XCTAssertEqual(siri(unknown, at: now), "NYC: no rain expected in the next 90 minutes.")
        // And an old nowcast says so.
        let old = report(at: clock(10, 20), hourly: [], minutely: quarters(fetched: clock(9, 20)))
        XCTAssertEqual(siri(old, at: clock(10, 20)), "NYC: no rain expected in the next 30 minutes.")
    }

    /// No 15-minute data at all (a backup source): the hourly sentences, unchanged.
    func testSiriWithoutANowcastIsUnchanged() {
        let now = clock(9, 20)
        XCTAssertEqual(siri(report(at: now, hourly: hours([11: 70]), minutely: []), at: now), "NYC: 70% chance of rain in the next 2 hours.")
        XCTAssertEqual(siri(report(at: now, hourly: hours(), minutely: []), at: now), "NYC: 5% chance of rain in the next 2 hours.")
        XCTAssertEqual(siri(report(at: now, hourly: [], minutely: []), at: now), "NYC: the rain forecast isn't available right now.")
        // Quarters that have all ended are no nowcast.
        let stale = quarters(fetched: clock(7))
        XCTAssertEqual(siri(report(at: now, hourly: hours([11: 70]), minutely: stale), at: now), "NYC: 70% chance of rain in the next 2 hours.")
    }

    // MARK: The widget

    /// It said "2 hours" of 8 quarters, and went on saying it as the snapshot aged.
    func testTheWidgetSpeaksForWhatItHas() {
        let fetched = clock(9, 20) // quarters 9:15 … 11:00
        let snapshot = WidgetSnapshot(report: report(at: fetched, hourly: hours(), minutely: quarters(fetched: fetched)),
                                      locationName: "NYC", units: .metric, now: fetched)
        XCTAssertEqual(snapshot.rainLine(at: fetched), "No rain in the next 90 minutes")
        XCTAssertEqual(snapshot.rainLine(at: clock(9, 45)), "No rain in the next hour")
        XCTAssertEqual(snapshot.rainLine(at: clock(10, 15)), "No rain in the next 30 minutes")
        XCTAssertEqual(snapshot.rainLine(at: clock(10, 45)), "No rain in the next few minutes")
        XCTAssertEqual(snapshot.rainLine(at: clock(11)), "", "nothing left to go by")
        let cold = WidgetSnapshot(report: report(at: fetched, hourly: hours(temperature: -6), minutely: quarters(fetched: fetched), temperature: -6),
                                  locationName: "NYC", units: .metric, now: fetched)
        XCTAssertEqual(cold.rainLine(at: fetched), "No snow in the next 90 minutes")
        // A nowcast that does reach 2 hours says so.
        let long = WidgetSnapshot(report: report(at: fetched, hourly: hours(), minutely: quarters(10, fetched: fetched)),
                                  locationName: "NYC", units: .metric, now: fetched)
        XCTAssertEqual(long.rainLine(at: fetched), "No rain in the next 2 hours")
        // Its lines from the nowcast are as they were.
        let wet = WidgetSnapshot(report: report(at: fetched, hourly: hours(), minutely: quarters(fetched: fetched, wet: [3: 0.4, 4: 0.5])),
                                 locationName: "NYC", units: .metric, now: fetched)
        XCTAssertEqual(wet.rainLine(at: fetched), "Rain starting in about 25 min")
    }

    // MARK: Why not 12 quarters

    /// The list of quarters is also the hourly blend's. It leans on the nowcast for any clock hour with 3 or more of
    /// its quarters, so a longer list reaches an hour the blend has never touched.
    func testMoreQuartersWouldReachAThirdHourOfTheBlend() throws {
        let om = try OpenMeteoResponse.decode(try Fixture.data("om_nyc"))
        func chance(_ hours: [HourlyForecast], _ column: Int) -> Double? { hours.first { $0.time == clock(column) }?.precipitationProbability }
        func amount(_ hours: [HourlyForecast], _ column: Int) -> Double? { hours.first { $0.time == clock(column) }?.precipitation }
        for minute in stride(from: 0, to: 60, by: 5) {
            let now = clock(9, minute)
            // Every quarter soaking wet, so that wherever the blend leans on the nowcast it shows.
            func blend(_ count: Int) -> [HourlyForecast] {
                ForecastBlender.blendHourly(openMeteo: om, nwsHourly: [], now: now, minutely: quarters(count, fetched: now, wet: Dictionary(uniqueKeysWithValues: (0..<count).map { ($0, 2.0) })))
            }
            let models = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: [], now: now)
            let eight = blend(8), ten = blend(10), twelve = blend(12)
            let noon = try XCTUnwrap(chance(models, 12))
            XCTAssertLessThan(noon, 90, "the fixture's models are dry enough for a wet nowcast to show")
            // 8: the noon column, which ends 2 to 3 hours ahead, is the models' alone at every minute of the hour.
            XCTAssertEqual(chance(eight, 12), noon, "9:\(minute)")
            XCTAssertEqual(amount(eight, 12), amount(models, 12), "9:\(minute)")
            // 12: it always follows the nowcast, at a share of 10% on the hour rising to 20%.
            let share = ForecastBlender.nowcastShare(leadHours: clock(12).timeIntervalSince(now) / 3600 - 1, inCONUS: true)
            XCTAssertEqual(share, 0.1 + 0.1 * Double(minute) / 60, accuracy: 1e-9)
            XCTAssertEqual(try XCTUnwrap(chance(twelve, 12)), noon * (1 - share) + 95 * share, accuracy: 1e-6, "9:\(minute)")
            XCTAssertNotEqual(amount(twelve, 12), amount(models, 12), "9:\(minute)")
            // 10: the same in the second half of each clock hour.
            XCTAssertEqual(chance(ten, 12) == noon, minute < 30, "9:\(minute)")
            // None of them reaches the hour after.
            XCTAssertEqual(chance(twelve, 13), chance(models, 13), "9:\(minute)")
            // The two hours the blend already leans on come out the same from 8 and from 12, but for the first
            // quarter of each clock hour: there 8 give the second hour three quarters of its four.
            XCTAssertEqual(chance(eight, 10), chance(twelve, 10), "9:\(minute)")
            if minute >= 15 { XCTAssertEqual(chance(eight, 11), chance(twelve, 11), "9:\(minute)") }
        }
    }
}
