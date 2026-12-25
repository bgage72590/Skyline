import Foundation
import XCTest
@testable import SkylineCore

/// The evening notice when the hour under way is already the likely one (rain-model review 5.6). It is for a night
/// whose main rain is still to come, and not for an evening that is simply wet.
final class OvernightSurgeTests: XCTestCase {
    /// 6:30 PM in New York, October 11 2026.
    private let evening = Date(timeIntervalSince1970: 1_791_725_400 + 9 * 3600)
    private let ny = TimeZone(identifier: "America/New_York")!
    private let nyc = WeatherLocation(name: "New York", region: "New York", country: "United States",
                                      coordinate: Coordinate(latitude: 40.7128, longitude: -74.0060),
                                      timeZoneIdentifier: "America/New_York", countryCode: "US")

    private var on: NotificationPrefs { var p = NotificationPrefs(); p.rainOvernight = true; return p }

    private func label(_ date: Date) -> String {
        let f = DateFormatter(); f.timeZone = ny; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h a"
        return f.string(from: date)
    }

    private struct Hour {
        var chance: Double?
        var code = 61
        var millimetres = 1.0
        var snow: Double?
    }

    private func light(_ chance: Double?) -> Hour { Hour(chance: chance) }
    private func heavy(_ chance: Double?) -> Hour { Hour(chance: chance, code: 65, millimetres: 6) }

    /// Hours named by their end. Place 0 is the hour under way: at 6:30 PM the 7 PM column, and place 8 the 3 AM
    /// one. An hour that isn't listed is dry at 5%.
    private func report(at now: Date? = nil, _ wet: [Int: Hour], temperature: Double = 12,
                        minutely: [MinutelyPrecipitation] = [], currentCode: Int = 3) -> WeatherReport {
        let now = now ?? evening
        let first = (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600 + 3600
        let hourly = (0..<16).map { place -> HourlyForecast in
            let hour = wet[place]
            var item = HourlyForecast(time: Date(timeIntervalSince1970: first + Double(place) * 3600), temperature: temperature,
                                      precipitationProbability: hour == nil ? 5 : hour?.chance, precipitation: hour?.millimetres ?? 0,
                                      weatherCode: hour?.code ?? 3, isDay: false)
            item.snowfall = hour?.snow
            return item
        }
        let current = CurrentConditions(time: now, temperature: temperature, apparentTemperature: temperature, humidity: 60,
                                        dewPoint: nil, weatherCode: currentCode, isDay: false, precipitation: 0, cloudCover: nil,
                                        pressure: nil, windSpeed: 5, windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        return WeatherReport(location: nyc, fetchedAt: now, timeZoneIdentifier: "America/New_York", current: current,
                             hourly: hourly, daily: [], minutely: minutely)
    }

    private func notice(_ report: WeatherReport, prefs: NotificationPrefs? = nil, state: inout NotificationState,
                        at now: Date? = nil) -> PlannedNotification? {
        NotificationPlanner.overnight(report, locationName: "New York", prefs: prefs ?? on, state: &state, now: now ?? evening,
                                      timeZone: ny, hourLabel: label)
    }

    private func notice(_ report: WeatherReport, at now: Date? = nil) -> PlannedNotification? {
        var state = NotificationState()
        return notice(report, state: &state, at: now)
    }

    /// 45% and light from the hour under way until `until`.
    private func eveningRain(_ chance: Double = 45, until last: Int = 7) -> [Int: Hour] {
        Dictionary(uniqueKeysWithValues: (0...last).map { ($0, light(chance)) })
    }

    // MARK: What it says

    /// The review's case: likely from 7 PM on, and the main rain at 3 AM. Nothing was sent.
    func testTheNightsHeavierRainIsAnnounced() throws {
        var wet = eveningRain()
        wet[8] = heavy(90)
        wet[9] = heavy(85)
        let r = report(wet)
        XCTAssertEqual(MenuSummary.rainTiming(r, now: evening, hourLabel: label), "Rain likely now (45%)")
        var state = NotificationState()
        let n = try XCTUnwrap(notice(r, state: &state))
        XCTAssertEqual(n.kind, .rainOvernight)
        XCTAssertEqual(n.title, "Rain overnight · New York")
        XCTAssertEqual(n.body, "Rain likely now (45%), heavier around 3 AM (90%).")
        XCTAssertEqual(n.id, "rain-overnight-\(nyc.id)-2026-10-11")
        XCTAssertEqual(n.locationID, nyc.id)
        XCTAssertFalse(n.timeSensitive)
        XCTAssertEqual(state.overnightDay, [nyc.id: "2026-10-11"])
        // It opens with the sentence the city page prints for this forecast.
        let timing = try XCTUnwrap(RainTiming.next(r, now: evening))
        XCTAssertEqual(timing.kind, .likelyNow(pop: 45, kind: "Rain"))
        XCTAssertTrue(n.body.hasPrefix(RainTiming.sentence(timing, hourLabel: label) + ", "))
    }

    /// Heavy is the forecast's own heavy: the icon, 4 mm of rain in the hour or 2.5 cm of snow.
    func testWhatCountsAsHeavier() {
        for later in [Hour(chance: 50, code: 65, millimetres: 1), Hour(chance: 50, code: 82, millimetres: 1),
                      Hour(chance: 50, code: 63, millimetres: 4), Hour(chance: 50, code: 73, millimetres: 2, snow: 2.5)] {
            var wet = eveningRain()
            wet[8] = later
            XCTAssertNotNil(notice(report(wet)), "code \(later.code), \(later.millimetres) mm")
        }
        for later in [Hour(chance: 50, code: 63, millimetres: 3.9), Hour(chance: 50, code: 73, millimetres: 2, snow: 2.4)] {
            var wet = eveningRain()
            wet[8] = later
            XCTAssertNil(notice(report(wet)), "code \(later.code), \(later.millimetres) mm")
        }
        // A heavy hour that isn't likely is no surge.
        var wet = eveningRain()
        wet[8] = heavy(35)
        XCTAssertNil(notice(report(wet)))
    }

    func testClearlyMoreLikelyLaterCounts() {
        XCTAssertEqual(NotificationPlanner.overnightSurgePoints, 25)
        var wet = eveningRain()
        wet[8] = light(70)
        let n = notice(report(wet))
        XCTAssertEqual(n?.title, "Rain overnight · New York")
        XCTAssertEqual(n?.body, "Rain likely now (45%), more likely around 3 AM (70%).")
        wet[8] = light(69)
        XCTAssertNil(notice(report(wet)), "24 points")
        // The numbers compared are the ones on screen.
        wet[0] = light(44.6)
        wet[8] = light(69.5)
        XCTAssertEqual(notice(report(wet))?.body, "Rain likely now (45%), more likely around 3 AM (70%).")
        // The first hour that is clearly more is the one named.
        wet = eveningRain()
        wet[4] = light(75)
        wet[8] = heavy(95)
        XCTAssertEqual(notice(report(wet))?.body, "Rain likely now (45%), more likely around 11 PM (75%).")
    }

    /// An hour is named by its end, so the one that ends at midnight is still this evening's.
    func testTonightOrOvernight() {
        for (place, title, hour) in [(1, "Rain tonight · New York", "8 PM"), (5, "Rain tonight · New York", "12 AM"),
                                     (6, "Rain overnight · New York", "1 AM"), (11, "Rain overnight · New York", "6 AM")] {
            var wet = eveningRain(until: 11)
            wet[place] = heavy(90)
            let n = notice(report(wet))
            XCTAssertEqual(n?.title, title, "place \(place)")
            XCTAssertEqual(n?.body, "Rain likely now (45%), heavier around \(hour) (90%).", "place \(place)")
        }
    }

    /// What falls later is named when it isn't what the evening has.
    func testWhatFallsLaterIsNamed() {
        var wet = eveningRain()
        wet[8] = Hour(chance: 90, code: 75, millimetres: 3, snow: 4)
        var n = notice(report(wet, temperature: 1))
        XCTAssertEqual(n?.title, "Snow overnight · New York")
        XCTAssertEqual(n?.body, "Rain likely now (45%), heavier snow around 3 AM (90%).")
        wet[8] = Hour(chance: 80, code: 73, millimetres: 1, snow: 1)
        n = notice(report(wet, temperature: 1))
        XCTAssertEqual(n?.title, "Snow overnight · New York")
        XCTAssertEqual(n?.body, "Rain likely now (45%), snow more likely around 3 AM (80%).")
        wet[8] = Hour(chance: 80, code: 66, millimetres: 1)
        n = notice(report(wet, temperature: 1))
        XCTAssertEqual(n?.title, "Freezing rain overnight · New York")
        XCTAssertEqual(n?.body, "Rain likely now (45%), freezing rain more likely around 3 AM (80%).")
        // Snow all evening and heavier snow later: the word isn't said twice.
        let snow = Dictionary(uniqueKeysWithValues: (0...7).map { ($0, Hour(chance: 50, code: 71, millimetres: 0.5, snow: 0.5)) })
            .merging([8: Hour(chance: 90, code: 75, millimetres: 3, snow: 4)]) { $1 }
        n = notice(report(snow, temperature: -3))
        XCTAssertEqual(n?.title, "Snow overnight · New York")
        XCTAssertEqual(n?.body, "Snow likely now (50%), heavier around 3 AM (90%).")
    }

    /// A forecast without chances: an hour with a rain icon is a likely one, and heavier is all that can be told.
    func testWithoutChances() {
        var wet = Dictionary(uniqueKeysWithValues: (0...7).map { ($0, light(nil)) })
        wet[8] = heavy(nil)
        let r = report(wet)
        XCTAssertEqual(MenuSummary.rainTiming(r, now: evening, hourLabel: label), "Rain likely now")
        XCTAssertEqual(notice(r)?.body, "Rain likely now, heavier around 3 AM.")
        wet[8] = light(nil)
        XCTAssertNil(notice(report(wet)), "no chance to compare, and no heavier hour")
    }

    // MARK: When it stays quiet

    func testAnEveningThatIsSimplyWetSendsNothing() {
        var state = NotificationState()
        // Likely now and much the same all night.
        XCTAssertNil(notice(report(eveningRain(60, until: 12)), state: &state))
        // A little more likely later.
        var wet = eveningRain(45, until: 12)
        wet[8] = light(65)
        XCTAssertNil(notice(report(wet), state: &state))
        // Heavy from the start: the hours to come are no heavier.
        let pouring = Dictionary(uniqueKeysWithValues: (0...12).map { ($0, heavy(80)) })
        XCTAssertNil(notice(report(pouring), state: &state))
        // Likely now and drying out.
        XCTAssertNil(notice(report([0: light(80), 1: light(60), 2: light(40)]), state: &state))
        // Raining by the header: the city page says "continuing", and the night's rain is no news.
        var falling = eveningRain(90, until: 12)
        falling[8] = heavy(95)
        XCTAssertEqual(MenuSummary.rainTiming(report(falling, currentCode: 61), now: evening, hourLabel: label),
                       "Light Rain continuing for the next 12 hours")
        XCTAssertNil(notice(report(falling, currentCode: 61), state: &state))
        XCTAssertEqual(state, NotificationState(), "none of these counts as the evening's notice")
    }

    /// The night ends with the 7 AM column.
    func testASurgeAfterSevenIsTheMornings() {
        let late = evening.addingTimeInterval(3 * 3600) // 9:30 PM; place 0 is the 10 PM column, place 9 the 7 AM one
        var wet = eveningRain(until: 12)
        wet[10] = heavy(90)
        var state = NotificationState()
        XCTAssertNil(notice(report(at: late, wet), state: &state, at: late), "heavier around 8 AM")
        XCTAssertEqual(state.overnightDay, [:])
        wet[9] = heavy(90)
        XCTAssertEqual(notice(report(at: late, wet), state: &state, at: late)?.body, "Rain likely now (45%), heavier around 7 AM (90%).")
    }

    func testOncePerEveningAndTheUsualRules() {
        var wet = eveningRain()
        wet[8] = heavy(90)
        let r = report(wet)
        var state = NotificationState()
        XCTAssertNil(notice(r, prefs: NotificationPrefs(), state: &state), "off unless it's switched on")
        var early = on; early.quietStartMinutes = 18 * 60
        XCTAssertNil(notice(r, prefs: early, state: &state), "quiet hours hold it back")
        var saved = r; saved.isOfflineFallback = true
        XCTAssertNil(notice(saved, state: &state), "a saved forecast sends nothing")
        for (offset, name) in [(-31.0, "5:59 PM"), (210, "10:00 PM")] {
            let now = evening.addingTimeInterval(offset * 60)
            XCTAssertNil(notice(report(at: now, wet), state: &state, at: now), name)
        }
        XCTAssertEqual(state.overnightDay, [:], "and none of them uses up the evening")
        XCTAssertNotNil(notice(r, state: &state))
        // Later refreshes that evening: nothing more, whichever sentence the forecast now gives.
        let later = evening.addingTimeInterval(1800)
        XCTAssertNil(notice(report(at: later, wet), state: &state, at: later))
        XCTAssertNil(notice(report(at: later, [6: light(80)]), state: &state, at: later))
        // And the other way round: an evening that had the usual notice doesn't get this one too.
        var other = NotificationState()
        XCTAssertEqual(notice(report([6: light(80)]), state: &other)?.body, "Rain likely around 1 AM (80%).")
        XCTAssertNil(notice(r, state: &other))
        // The next evening it may come again.
        let tomorrow = evening.addingTimeInterval(24 * 3600)
        XCTAssertEqual(notice(report(at: tomorrow, wet), state: &state, at: tomorrow)?.id, "rain-overnight-\(nyc.id)-2026-10-12")
    }

    // MARK: With a 15-minute forecast

    /// A dry 15-minute forecast settles the hours it covers, so the sentence is no longer "likely now": it names the
    /// first hour past the nowcast, and the notice is the usual one.
    func testADryNowcastGivesTheUsualNotice() {
        var wet = eveningRain()
        wet[8] = heavy(90)
        let first = (evening.timeIntervalSince1970 / 900).rounded(.down) * 900
        let dry = (0..<Endpoints.nowcastQuarters).map { MinutelyPrecipitation(time: Date(timeIntervalSince1970: first + Double($0) * 900), precipitation: 0) }
        let r = report(wet, minutely: dry) // quarters to 8:15 PM: the 7 PM and 8 PM columns
        XCTAssertEqual(MenuSummary.rainTiming(r, now: evening, hourLabel: label), "Rain likely around 9 PM (45%)")
        let n = notice(r)
        XCTAssertEqual(n?.title, "Rain tonight · New York")
        XCTAssertEqual(n?.body, "Rain likely around 9 PM (45%).")
        // Rain starting within the nowcast is the rain notice's, as before.
        let soon = dry.enumerated().map { MinutelyPrecipitation(time: $0.element.time, precipitation: $0.offset >= 3 ? 0.5 : 0) }
        XCTAssertNotNil(report(wet, minutely: soon).nowcastSummary(at: evening))
        XCTAssertNil(notice(report(wet, minutely: soon)))
    }

    // MARK: The rule itself

    func testTheSurge() throws {
        let morning = evening.addingTimeInterval(12.5 * 3600) // 7 AM
        var wet = eveningRain()
        wet[8] = heavy(90)
        let surge = try XCTUnwrap(NotificationPlanner.overnightSurge(report(wet), now: evening, by: morning))
        XCTAssertEqual(label(surge.hour.time), "3 AM")
        XCTAssertTrue(surge.isHeavier)
        wet[8] = light(75)
        XCTAssertEqual(NotificationPlanner.overnightSurge(report(wet), now: evening, by: morning)?.isHeavier, false)
        // The 7 AM column is the last of the night.
        wet = eveningRain(until: 13)
        wet[12] = heavy(90)
        XCTAssertEqual(NotificationPlanner.overnightSurge(report(wet), now: evening, by: morning).map { label($0.hour.time) }, "7 AM")
        wet[12] = light(45)
        wet[13] = heavy(90)
        XCTAssertNil(NotificationPlanner.overnightSurge(report(wet), now: evening, by: morning))
        // No hour under way, nothing to compare with.
        var empty = report(wet)
        empty.hourly = []
        XCTAssertNil(NotificationPlanner.overnightSurge(empty, now: evening, by: morning))
    }
}
