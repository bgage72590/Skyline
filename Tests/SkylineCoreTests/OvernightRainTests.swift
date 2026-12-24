import Foundation
import XCTest
@testable import SkylineCore

/// The evening notice for rain or snow likely before morning: what it says, when it may be sent, and that a city
/// gets it once an evening at most.
final class OvernightRainTests: XCTestCase {
    private let morning = Date(timeIntervalSince1970: 1_791_725_400) // 9:30 AM in New York, October 11 2026
    private var evening: Date { morning.addingTimeInterval(9 * 3600) } // 6:30 PM
    private let ny = TimeZone(identifier: "America/New_York")!
    private let nyc = WeatherLocation(name: "New York", region: "New York", country: "United States",
                                      coordinate: Coordinate(latitude: 40.7128, longitude: -74.0060),
                                      timeZoneIdentifier: "America/New_York", countryCode: "US")
    private let chicago = WeatherLocation(name: "Chicago", region: "Illinois", country: "United States",
                                          coordinate: Coordinate(latitude: 41.8781, longitude: -87.6298),
                                          timeZoneIdentifier: "America/Chicago", countryCode: "US")

    private var on: NotificationPrefs { var p = NotificationPrefs(); p.rainOvernight = true; return p }

    private func hourLabel(_ zone: TimeZone) -> (Date) -> String {
        { date in
            let f = DateFormatter(); f.timeZone = zone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h a"
            return f.string(from: date)
        }
    }

    /// Hours named by their end, the first being the hour under way. `wet` maps an hour's place in the list to
    /// its chance: at 6:30 PM place 0 is the 7 PM column and place 7 the 2 AM one.
    private func hours(from now: Date, wet: [Int: Double] = [:], code: Int = 3, temperature: Double = 12, count: Int = 16) -> [HourlyForecast] {
        let first = (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600 + 3600
        return (0..<count).map { i in
            HourlyForecast(time: Date(timeIntervalSince1970: first + Double(i) * 3600), temperature: temperature,
                           precipitationProbability: wet[i] ?? 5, precipitation: wet[i] == nil ? 0 : 1.2,
                           weatherCode: wet[i] == nil ? 3 : code, isDay: false)
        }
    }

    private func report(_ location: WeatherLocation? = nil, at now: Date, wet: [Int: Double] = [:], code: Int = 3,
                        temperature: Double = 12, currentCode: Int = 3, minutely: [MinutelyPrecipitation] = []) -> WeatherReport {
        let location = location ?? nyc
        let current = CurrentConditions(time: now, temperature: temperature, apparentTemperature: temperature, humidity: 60,
                                        dewPoint: nil, weatherCode: currentCode, isDay: false, precipitation: 0, cloudCover: nil,
                                        pressure: nil, windSpeed: 5, windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        return WeatherReport(location: location, fetchedAt: now, timeZoneIdentifier: location.timeZoneIdentifier ?? "UTC",
                             current: current, hourly: hours(from: now, wet: wet, code: code, temperature: temperature),
                             daily: [], minutely: minutely)
    }

    private func notice(_ report: WeatherReport, prefs: NotificationPrefs? = nil, state: inout NotificationState, at now: Date,
                        mac: TimeZone? = nil) -> PlannedNotification? {
        NotificationPlanner.overnight(report, locationName: report.location.name, prefs: prefs ?? on, state: &state, now: now,
                                      timeZone: mac ?? ny, hourLabel: hourLabel(report.timeZone))
    }

    // MARK: What it says

    func testRainLikelyOvernightIsAnnouncedInTheEvening() throws {
        var state = NotificationState()
        let r = report(at: evening, wet: [7: 70, 8: 80, 9: 60], code: 61)
        let n = try XCTUnwrap(notice(r, state: &state, at: evening))
        XCTAssertEqual(n.kind, .rainOvernight)
        XCTAssertEqual(n.title, "Rain overnight · New York")
        XCTAssertEqual(n.body, "Rain likely around 2 AM (70%).")
        XCTAssertEqual(n.id, "rain-overnight-\(nyc.id)-2026-10-11")
        XCTAssertEqual(n.locationID, nyc.id)
        XCTAssertNil(n.alertID)
        XCTAssertFalse(n.timeSensitive, "it waits for a Focus like any other notice")
        // The same sentence the city page and the menu bar print for this forecast.
        let timing = try XCTUnwrap(RainTiming.next(r, now: evening))
        XCTAssertEqual(n.body, RainTiming.sentence(timing, hourLabel: hourLabel(ny)) + ".")
        XCTAssertEqual(n.body, RainTiming.text(r, now: evening, hourLabel: hourLabel(ny)).map { $0 + "." })
        XCTAssertEqual(state.overnightDay, [nyc.id: "2026-10-11"])
        XCTAssertEqual(PlannedNotification.Kind.rainOvernight.rawValue, "rainOvernight")
    }

    /// An hour is named by its end, so the one that ends at midnight belongs to this evening.
    func testBeforeMidnightItSaysTonight() {
        for (place, title, body) in [(2, "Rain tonight · New York", "Rain likely around 9 PM (55%)."),
                                     (5, "Rain tonight · New York", "Rain likely around 12 AM (55%)."),
                                     (6, "Rain overnight · New York", "Rain likely around 1 AM (55%)."),
                                     (11, "Rain overnight · New York", "Rain likely around 6 AM (55%).")] {
            var state = NotificationState()
            let n = notice(report(at: evening, wet: [place: 55], code: 61), state: &state, at: evening)
            XCTAssertEqual(n?.title, title, "place \(place)")
            XCTAssertEqual(n?.body, body, "place \(place)")
        }
    }

    func testSnowIsCalledSnow() {
        var state = NotificationState()
        let snow = notice(report(at: evening, wet: [8: 80], code: 73, temperature: -3), state: &state, at: evening)
        XCTAssertEqual(snow?.title, "Snow overnight · New York")
        XCTAssertEqual(snow?.body, "Snow likely around 3 AM (80%).")
        // A chance beside a dry icon goes by the temperature, as everywhere else.
        var other = NotificationState()
        let either = notice(report(at: evening, wet: [8: 60], code: 3, temperature: 1), state: &other, at: evening)
        XCTAssertEqual(either?.title, "Rain or snow overnight · New York")
        XCTAssertEqual(either?.body, "Rain or snow likely around 3 AM (60%).")
    }

    // MARK: When

    func testOnlyBetweenSixAndTenInTheEvening() {
        func sent(_ hoursAfterMorning: Double) -> Bool {
            var state = NotificationState()
            let now = morning.addingTimeInterval(hoursAfterMorning * 3600)
            return notice(report(at: now, wet: [8: 70], code: 61), state: &state, at: now) != nil
        }
        XCTAssertFalse(sent(0), "9:30 AM")
        XCTAssertFalse(sent(6), "3:30 PM")
        XCTAssertFalse(sent(8.5 - 1.0 / 60), "5:59 PM")
        XCTAssertTrue(sent(8.5), "6:00 PM")
        XCTAssertTrue(sent(10), "7:30 PM")
        XCTAssertTrue(sent(12.5 - 1.0 / 60), "9:59 PM")
        XCTAssertFalse(sent(12.5), "10:00 PM")
        XCTAssertFalse(sent(15), "12:30 AM")
        XCTAssertFalse(sent(21), "6:30 AM")
        XCTAssertFalse(NotificationPlanner.isEvening(morning, timeZone: ny))
        XCTAssertTrue(NotificationPlanner.isEvening(evening, timeZone: ny))
        XCTAssertFalse(NotificationPlanner.isEvening(evening, timeZone: TimeZone(identifier: "Europe/London")!), "11:30 PM there")
        XCTAssertEqual(NotificationPlanner.eveningStartMinutes, 18 * 60)
        XCTAssertEqual(NotificationPlanner.eveningEndMinutes, 22 * 60)
    }

    /// From 9:30 PM the sentence can name hours up to 9:30 AM. The night ends with the 7 AM column.
    func testRainAfterSevenIsLeftToTheMorning() {
        let late = morning.addingTimeInterval(12 * 3600) // 9:30 PM; place 0 is the 10 PM column
        var state = NotificationState()
        XCTAssertNil(notice(report(at: late, wet: [10: 70], code: 61), state: &state, at: late), "likely around 8 AM")
        XCTAssertEqual(state.overnightDay, [:], "and nothing is marked as sent")
        let seven = notice(report(at: late, wet: [9: 70], code: 61), state: &state, at: late)
        XCTAssertEqual(seven?.title, "Rain overnight · New York")
        XCTAssertEqual(seven?.body, "Rain likely around 7 AM (70%).")
    }

    func testNothingWhenTheEveningsRainIsNotStillToCome() {
        var state = NotificationState()
        // Nothing likely: a small chance isn't a heads-up.
        XCTAssertNil(notice(report(at: evening), state: &state, at: evening))
        XCTAssertNil(notice(report(at: evening, wet: [7: 30], code: 3), state: &state, at: evening))
        // Raining already.
        XCTAssertNil(notice(report(at: evening, wet: [0: 90, 1: 90, 2: 90, 7: 80], code: 61, currentCode: 61), state: &state, at: evening))
        // The hour under way is the likely one: that's "likely now", and the rain notice's business.
        XCTAssertNil(notice(report(at: evening, wet: [0: 80], code: 61), state: &state, at: evening))
        // The 15-minute forecast has rain starting within the hour: again the rain notice's.
        let first = (evening.timeIntervalSince1970 / 900).rounded(.down) * 900 + 900
        let soon = [0, 0, 0.3, 0.6, 0.5, 0.2].enumerated().map {
            MinutelyPrecipitation(time: Date(timeIntervalSince1970: first + Double($0.offset) * 900), precipitation: $0.element)
        }
        let nowcast = report(at: evening, wet: [7: 80], code: 61, minutely: soon)
        XCTAssertNotNil(nowcast.nowcastSummary(at: evening))
        XCTAssertNil(notice(nowcast, state: &state, at: evening))
        // No hourly forecast at all.
        var empty = report(at: evening)
        empty.hourly = []
        XCTAssertNil(notice(empty, state: &state, at: evening))
        XCTAssertEqual(state, NotificationState(), "none of these counts as the evening's notice")
    }

    func testOffQuietHoursAndASavedForecastSendNothing() {
        let wet = report(at: evening, wet: [7: 70], code: 61)
        var state = NotificationState()
        XCTAssertNil(notice(wet, prefs: NotificationPrefs(), state: &state, at: evening), "off unless it's switched on")
        var others = NotificationPrefs(); others.alerts = true; others.rain = true; others.morningBriefing = true
        XCTAssertNil(notice(wet, prefs: others, state: &state, at: evening), "the other switches don't turn it on")
        // Quiet hours from 6 PM hold it back and leave it unsent. The default ones start as the window closes.
        var early = on; early.quietStartMinutes = 18 * 60
        XCTAssertNil(notice(wet, prefs: early, state: &state, at: evening))
        XCTAssertEqual(state.overnightDay, [:])
        // A forecast from the saved copy, after a refresh that failed, may be hours old.
        var saved = wet; saved.isOfflineFallback = true
        XCTAssertNil(notice(saved, state: &state, at: evening))
        XCTAssertEqual(state.overnightDay, [:])
        XCTAssertNotNil(notice(wet, state: &state, at: evening))
        XCTAssertTrue(on.anyOn, "it asks for permission like the others")
        XCTAssertFalse(NotificationPrefs().anyOn)
    }

    // MARK: Once

    func testOncePerCityAndEvening() {
        var state = NotificationState()
        XCTAssertNotNil(notice(report(at: evening, wet: [7: 70], code: 61), state: &state, at: evening))
        // Later refreshes that evening, with the forecast as it was or changed: nothing more.
        for minutes in [10.0, 15, 90, 209] {
            let now = evening.addingTimeInterval(minutes * 60)
            XCTAssertNil(notice(report(at: now, wet: [5: 90], code: 61), state: &state, at: now), "\(minutes) min later")
        }
        // Another city that evening is its own notice.
        let second = notice(report(chicago, at: evening.addingTimeInterval(3600), wet: [6: 60], code: 61), state: &state,
                            at: evening.addingTimeInterval(3600))
        XCTAssertEqual(second?.title, "Rain overnight · Chicago")
        XCTAssertNil(notice(report(chicago, at: evening.addingTimeInterval(2 * 3600), wet: [6: 60], code: 61), state: &state,
                            at: evening.addingTimeInterval(2 * 3600)))
        XCTAssertEqual(state.overnightDay, [nyc.id: "2026-10-11", chicago.id: "2026-10-11"])
        // The next evening it may come again, under a new id so macOS shows it as a new notice.
        let tomorrow = evening.addingTimeInterval(24 * 3600)
        let again = notice(report(at: tomorrow, wet: [7: 70], code: 61), state: &state, at: tomorrow)
        XCTAssertEqual(again?.id, "rain-overnight-\(nyc.id)-2026-10-12")
        XCTAssertEqual(state.overnightDay[nyc.id], "2026-10-12")
        // What was sent survives a relaunch.
        let restored = try? JSONDecoder().decode(NotificationState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored, state)
        var relaunched = restored ?? NotificationState()
        XCTAssertNil(notice(report(at: tomorrow, wet: [7: 70], code: 61), state: &relaunched, at: tomorrow.addingTimeInterval(600)))
    }

    func testAnEveningThatStartsDryCanStillGetItLater() {
        var state = NotificationState()
        XCTAssertNil(notice(report(at: evening), state: &state, at: evening))
        let later = evening.addingTimeInterval(2 * 3600) // 8:30 PM, and the forecast has changed
        XCTAssertEqual(notice(report(at: later, wet: [5: 65], code: 61), state: &state, at: later)?.body,
                       "Rain likely around 2 AM (65%).")
    }

    // MARK: Whose evening

    /// The evening and the night are the city's. Quiet hours are the Mac's.
    func testTheEveningIsTheCitysOwn() {
        var state = NotificationState()
        // 6:30 PM in New York is 5:30 PM in Chicago: too early there.
        XCTAssertNil(notice(report(chicago, at: evening, wet: [7: 70], code: 61), state: &state, at: evening))
        let hourOn = evening.addingTimeInterval(3600)
        let n = notice(report(chicago, at: hourOn, wet: [7: 70], code: 61), state: &state, at: hourOn)
        XCTAssertEqual(n?.title, "Rain overnight · Chicago")
        XCTAssertEqual(n?.body, "Rain likely around 2 AM (70%).", "2 AM by Chicago's clock")
        // Tokyo's evening of the 12th is 5:30 AM in New York: inside the Mac's quiet hours, so it's held.
        let tokyo = WeatherLocation(name: "Tokyo", region: nil, country: "Japan", coordinate: Coordinate(latitude: 35.6762, longitude: 139.6503),
                                    timeZoneIdentifier: "Asia/Tokyo", countryCode: "JP")
        let tokyoEvening = morning.addingTimeInterval(20 * 3600) // 5:30 AM in New York, 6:30 PM in Tokyo
        XCTAssertNil(notice(report(tokyo, at: tokyoEvening, wet: [7: 70], code: 61), state: &state, at: tokyoEvening))
        var awake = on; awake.quietHours = false
        let far = notice(report(tokyo, at: tokyoEvening, wet: [7: 70], code: 61), prefs: awake, state: &state, at: tokyoEvening)
        XCTAssertEqual(far?.id, "rain-overnight-\(tokyo.id)-2026-10-12", "the day is Tokyo's")
        XCTAssertEqual(far?.title, "Rain overnight · Tokyo")
    }

    func testTheNextEvening() {
        let six = morning.addingTimeInterval(8.5 * 3600)
        XCTAssertEqual(NotificationPlanner.nextEvening(after: morning, timeZone: ny), six)
        XCTAssertEqual(NotificationPlanner.nextEvening(after: six.addingTimeInterval(-1), timeZone: ny), six)
        XCTAssertEqual(NotificationPlanner.nextEvening(after: six, timeZone: ny), six.addingTimeInterval(24 * 3600),
                       "at six the window is open; the next one is tomorrow's")
        XCTAssertEqual(NotificationPlanner.nextEvening(after: evening, timeZone: ny), six.addingTimeInterval(24 * 3600))
        XCTAssertEqual(NotificationPlanner.nextEvening(after: morning, timeZone: TimeZone(identifier: "America/Chicago")!),
                       six.addingTimeInterval(3600))
        // The clocks go back on November 1: 6 PM is still 6 PM, 25 hours after the 6 PM before.
        let oct31noon = Date(timeIntervalSince1970: 1_793_462_400)
        let oct31six = oct31noon.addingTimeInterval(6 * 3600)
        XCTAssertEqual(NotificationPlanner.nextEvening(after: oct31noon, timeZone: ny), oct31six)
        XCTAssertEqual(NotificationPlanner.nextEvening(after: oct31six, timeZone: ny), oct31six.addingTimeInterval(25 * 3600))
    }

    // MARK: Saved settings

    func testSettingsAndStateSavedByAnOlderBuildStillLoad() throws {
        let oldPrefs = Data(#"{"alerts":true,"rain":true,"minimumSeverity":"Severe","quietHours":false}"#.utf8)
        let prefs = try JSONDecoder().decode(NotificationPrefs.self, from: oldPrefs)
        XCTAssertTrue(prefs.alerts)
        XCTAssertTrue(prefs.rain)
        XCTAssertFalse(prefs.quietHours)
        XCTAssertFalse(prefs.rainOvernight, "new, and off until it's switched on")
        var changed = prefs; changed.rainOvernight = true
        XCTAssertEqual(try JSONDecoder().decode(NotificationPrefs.self, from: JSONEncoder().encode(changed)), changed)
        XCTAssertNotEqual(changed, prefs)

        let oldState = Data(#"{"alerts":{},"rain":{},"briefingDay":{"a":"2026-10-11"},"alertSeverity":{}}"#.utf8)
        let state = try JSONDecoder().decode(NotificationState.self, from: oldState)
        XCTAssertEqual(state.briefingDay, ["a": "2026-10-11"])
        XCTAssertEqual(state.overnightDay, [:])
        // A value of the wrong kind costs that one record, not the rest.
        let odd = Data(#"{"briefingDay":{"a":"2026-10-11"},"overnightDay":7}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(NotificationState.self, from: odd).briefingDay, ["a": "2026-10-11"])
    }
}
