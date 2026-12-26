import Foundation
import XCTest
@testable import SkylineCore

/// Which warnings come through during quiet hours (audit item 9). A Severe Thunderstorm Warning at 2 AM used to
/// wait until 7 AM, because only Extreme got through. Severe and Extreme now do. Moderate and Minor still wait.
final class QuietHoursTests: XCTestCase {
    private let ny = TimeZone(identifier: "America/New_York")!
    /// 2:00 AM in New York, October 12 2026: inside the default 10 PM to 7 AM quiet hours.
    private let night = Date(timeIntervalSince1970: 1_791_784_800)
    /// 2:00 PM the same day.
    private var afternoon: Date { night.addingTimeInterval(12 * 3600) }

    private let place = WeatherLocation(name: "New York", region: "New York", country: "United States",
                                        coordinate: Coordinate(latitude: 40.7128, longitude: -74.0060),
                                        timeZoneIdentifier: "America/New_York", countryCode: "US")

    /// Every severity asked for, so only quiet hours can hold one back.
    private var everything: NotificationPrefs {
        var p = NotificationPrefs()
        p.alerts = true
        p.minimumSeverity = .minor
        return p
    }

    private func warning(_ id: String, _ severity: AlertSeverity, urgency: String? = "Immediate", from now: Date) -> WeatherAlert {
        WeatherAlert(id: id, event: "\(id) event", headline: "Headline \(id).", severity: severity, urgency: urgency,
                     areaDescription: nil, description: nil, instruction: nil, effective: nil, expires: nil,
                     ends: now.addingTimeInterval(20 * 3600), senderName: nil)
    }

    private func report(_ alerts: [WeatherAlert], at now: Date) -> WeatherReport {
        let current = CurrentConditions(time: now, temperature: 12, apparentTemperature: 12, humidity: 60, dewPoint: nil,
                                        weatherCode: 3, isDay: false, precipitation: 0, cloudCover: nil, pressure: nil,
                                        windSpeed: 5, windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        return WeatherReport(location: place, fetchedAt: now, timeZoneIdentifier: "America/New_York", current: current,
                             hourly: [], daily: [], minutely: [], alerts: alerts)
    }

    private func sent(_ alerts: [WeatherAlert], at now: Date, prefs: NotificationPrefs? = nil,
                      state: inout NotificationState) -> [PlannedNotification] {
        NotificationPlanner.plan(report(alerts, at: now), locationName: "New York", prefs: prefs ?? everything, state: &state,
                                 now: now, timeZone: ny, timeLabel: { _ in "later" })
    }

    private func all(from now: Date) -> [WeatherAlert] {
        [warning("extreme", .extreme, from: now), warning("severe", .severe, from: now),
         warning("moderate", .moderate, from: now), warning("minor", .minor, from: now)]
    }

    func testTheFixtureTimesAreWhatTheyClaim() {
        XCTAssertTrue(NotificationPlanner.isQuiet(night, prefs: everything, timeZone: ny))
        XCTAssertFalse(NotificationPlanner.isQuiet(afternoon, prefs: everything, timeZone: ny))
    }

    func testSevereAndExtremeComeThroughAtNight() {
        var state = NotificationState()
        let planned: [PlannedNotification] = sent(all(from: night), at: night, state: &state)
        XCTAssertEqual(Set(planned.compactMap(\.alertID)), ["extreme", "severe"])
    }

    func testModerateAndMinorWaitForMorning() {
        var state = NotificationState()
        _ = sent(all(from: night), at: night, state: &state)
        // Still quiet at 6:59 AM: nothing more.
        let early: [PlannedNotification] = sent(all(from: night), at: night.addingTimeInterval(4 * 3600 + 59 * 60), state: &state)
        XCTAssertEqual(early.compactMap(\.alertID), [])
        // 7:30 AM: the two that waited go out, and the two already sent are not repeated.
        let morning: [PlannedNotification] = sent(all(from: night), at: night.addingTimeInterval(5.5 * 3600), state: &state)
        XCTAssertEqual(Set(morning.compactMap(\.alertID)), ["moderate", "minor"])
    }

    func testEverySeverityGoesOutDuringTheDay() {
        var state = NotificationState()
        let planned: [PlannedNotification] = sent(all(from: afternoon), at: afternoon, state: &state)
        XCTAssertEqual(Set(planned.compactMap(\.alertID)), ["extreme", "severe", "moderate", "minor"])
    }

    func testEachSeverityOnItsOwnInAndOutOfQuietHours() {
        let cases: [(AlertSeverity, Bool)] = [(.extreme, true), (.severe, true), (.moderate, false), (.minor, false)]
        for (severity, breaksThrough) in cases {
            var atNight = NotificationState()
            let dark: [PlannedNotification] = sent([warning("w", severity, from: night)], at: night, state: &atNight)
            XCTAssertEqual(dark.count, breaksThrough ? 1 : 0, "\(severity) at 2 AM")
            var byDay = NotificationState()
            let light: [PlannedNotification] = sent([warning("w", severity, from: afternoon)], at: afternoon, state: &byDay)
            XCTAssertEqual(light.count, 1, "\(severity) at 2 PM")
        }
    }

    func testQuietHoursOffHoldsNothingBack() {
        var prefs = everything
        prefs.quietHours = false
        var state = NotificationState()
        let planned: [PlannedNotification] = sent(all(from: night), at: night, prefs: prefs, state: &state)
        XCTAssertEqual(planned.count, 4)
    }

    /// The person's own threshold still decides what is sent at all. Quiet hours only decide when.
    func testTheSeverityThresholdStillApplies() {
        var prefs = everything
        prefs.minimumSeverity = .extreme
        var state = NotificationState()
        let planned: [PlannedNotification] = sent(all(from: night), at: night, prefs: prefs, state: &state)
        XCTAssertEqual(planned.compactMap(\.alertID), ["extreme"])
    }

    /// A Severe message about something a day or more away (a Winter Storm Watch) can wait until morning.
    /// One that asks for action now or soon can't.
    func testASevereWatchForLaterStillWaits() {
        XCTAssertTrue(NotificationPlanner.breaksQuietHours(warning("a", .severe, urgency: "Immediate", from: night)))
        XCTAssertTrue(NotificationPlanner.breaksQuietHours(warning("b", .severe, urgency: "Expected", from: night)))
        XCTAssertTrue(NotificationPlanner.breaksQuietHours(warning("c", .severe, urgency: nil, from: night)), "unknown urgency errs towards telling")
        XCTAssertFalse(NotificationPlanner.breaksQuietHours(warning("d", .severe, urgency: "Future", from: night)))
        XCTAssertFalse(NotificationPlanner.breaksQuietHours(warning("e", .severe, urgency: "Past", from: night)))
        XCTAssertTrue(NotificationPlanner.breaksQuietHours(warning("f", .extreme, urgency: "Future", from: night)), "Extreme always does")
        XCTAssertFalse(NotificationPlanner.breaksQuietHours(warning("g", .moderate, urgency: "Immediate", from: night)))
        XCTAssertFalse(NotificationPlanner.breaksQuietHours(warning("h", .minor, urgency: "Immediate", from: night)))

        var state = NotificationState()
        let watch: WeatherAlert = warning("watch", .severe, urgency: "Future", from: night)
        XCTAssertEqual(sent([watch], at: night, state: &state).count, 0)
        XCTAssertEqual(sent([watch], at: night.addingTimeInterval(5.5 * 3600), state: &state).count, 1, "and goes out in the morning")
    }

    /// Only Extreme asks macOS to treat it as time-sensitive, as before: no entitlement changed.
    func testOnlyExtremeIsMarkedTimeSensitive() {
        var state = NotificationState()
        let planned: [PlannedNotification] = sent(all(from: night), at: night, state: &state)
        let marks: [String: Bool] = Dictionary(uniqueKeysWithValues: planned.compactMap { p in p.alertID.map { ($0, p.timeSensitive) } })
        XCTAssertEqual(marks, ["extreme": true, "severe": false])
    }
}
