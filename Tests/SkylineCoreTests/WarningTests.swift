import Foundation
import XCTest
@testable import SkylineCore

/// Turned on part way through a test.
private final class Switch: @unchecked Sendable { var isOn = false }

/// Storm warnings: seen on every tick, never hidden by something else going wrong, and never "none" when nobody could check.
final class WarningTests: XCTestCase {
    private let nyc = WeatherLocation(name: "New York", region: "New York", country: "United States",
                                      coordinate: Coordinate(latitude: 40.7128, longitude: -74.0060), timeZoneIdentifier: "America/New_York", countryCode: "US")
    private let chicago = WeatherLocation(name: "Chicago", region: "Illinois", country: "United States",
                                          coordinate: Coordinate(latitude: 41.8781, longitude: -87.6298), timeZoneIdentifier: "America/Chicago", countryCode: "US")
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func feature(_ event: String, onset: Double = -60, ends: Double = 120, extra: String = "") -> String {
        func at(_ minutes: Double) -> String { ISO8601DateFormatter().string(from: start.addingTimeInterval(minutes * 60)) }
        return #"{"properties":{"id":"\#(event)","event":"\#(event)","severity":"Extreme","status":"Actual","effective":"\#(at(-90))","onset":"\#(at(onset))","ends":"\#(at(ends))"\#(extra)}}"#
    }

    private func feed(_ features: String...) -> Data { Data(#"{"features":[\#(features.joined(separator: ","))]}"#.utf8) }

    /// The ordinary answers, with the warnings and the troubles a test asks for.
    private func client(_ warnings: @escaping @Sendable () throws -> Data, forecastFails: Bool = false) -> RecordingHTTPClient {
        RecordingHTTPClient { url in
            if url.path.hasPrefix("/alerts") { return try warnings() }
            if forecastFails, url.host == "api.weather.gov" { throw HTTPError.throttled(503, url, retryAfter: 3600) }
            return try await MockHTTPClient().get(url, headers: [:])
        }
    }

    // MARK: Getting them

    /// One forecast that fails used to pause the whole weather service, and every city's warnings with it.
    func testAForecastOutageDoesNotHideWarnings() async throws {
        let clock = TestClock(start), tornado = feed(feature("Tornado Warning"))
        let http = client({ tornado }, forecastFails: true)
        let service = WeatherService(client: http, cache: ResponseCache(directory: nil, now: { clock.now }), now: { clock.now })
        for city in [nyc, chicago] {
            let report = try await service.report(for: city)
            XCTAssertEqual(report.activeAlerts(at: clock.now).map(\.event), ["Tornado Warning"], city.name)
            XCTAssertEqual(report.alertCheck, .checked(clock.now), city.name)
        }
        // And the Refresh button doesn't empty the list.
        clock.now = clock.now.addingTimeInterval(11 * 60)
        let forced = try await service.report(for: nyc, forceRefresh: true)
        XCTAssertEqual(forced.activeAlerts(at: clock.now).map(\.event), ["Tornado Warning"])
    }

    /// When the warnings themselves can't be had, the last ones stay until they end, and an empty list is marked as unknown.
    func testAFailedCheckKeepsTheLastWarningsAndSaysSo() async throws {
        let clock = TestClock(start), isDown = Switch(), both = feed(feature("Tornado Warning", ends: 45), feature("Flood Warning", ends: 300))
        let http = client { if isDown.isOn { throw URLError(.timedOut) }; return both }
        let service = WeatherService(client: http, cache: ResponseCache(directory: nil, now: { clock.now }), now: { clock.now })
        let first = try await service.report(for: nyc)
        XCTAssertEqual(Set(first.activeAlerts(at: clock.now).map(\.event)), ["Tornado Warning", "Flood Warning"])
        XCTAssertNil(AlertCheckText.note(first))

        isDown.isOn = true
        for force in [false, true] {
            clock.now = start.addingTimeInterval(force ? 95 * 60 : 90 * 60)
            let later = try await service.report(for: nyc, forceRefresh: force)
            XCTAssertEqual(later.activeAlerts(at: clock.now).map(\.event), ["Flood Warning"], "the tornado warning ended, the flood warning didn't")
            XCTAssertEqual(later.alertCheck, .failed(start))
            XCTAssertFalse(later.knowsAlerts)
            XCTAssertEqual(AlertCheckText.note(later)?.hasPrefix("Couldn't check for weather warnings since "), true)
        }
        // Another city, never checked.
        let other = try await service.report(for: chicago)
        XCTAssertEqual(other.alertCheck, .failed(nil))
        XCTAssertEqual(AlertCheckText.note(other), "Couldn't check for weather warnings.")
    }

    func testAPlaceWithNoWarningServiceIsNotCalledClear() async throws {
        let paris = WeatherLocation(name: "Paris", region: nil, country: "France", coordinate: Coordinate(latitude: 48.8566, longitude: 2.3522), timeZoneIdentifier: "Europe/Paris", countryCode: "FR")
        let clock = TestClock(start), empty = feed()
        let service = WeatherService(client: client { empty }, cache: ResponseCache(directory: nil, now: { clock.now }), now: { clock.now })
        let report = try await service.report(for: paris)
        XCTAssertEqual(report.alertCheck, .notCovered)
        XCTAssertFalse(report.knowsAlerts)
        XCTAssertNil(AlertCheckText.note(report), "nothing failed, so nothing on screen")
    }

    // MARK: Reading them

    func testOneOddRecordHidesNothing() throws {
        let odd = [#"{"properties":{"id":"x","event":null,"severity":"Severe"}}"#, #"{"properties":7}"#, #"{"geometry":{"type":"Nonsense"},"properties":{"id":"y","event":"Wind Advisory","affectedZones":4}}"#,
                   feature("Flash Flood Warning", extra: #","parameters":[],"references":"none""#), feature("High Wind Warning", extra: #","parameters":{"VTEC":"text"}"#)]
        let data = Data(#"{"features":[\#(([feature("Tornado Warning")] + odd).joined(separator: ","))]}"#.utf8)
        let events = Set(try NWSAlertParser.decode(data, now: start).map(\.event))
        XCTAssertTrue(events.isSuperset(of: ["Tornado Warning", "Flash Flood Warning", "High Wind Warning", "Wind Advisory", "Weather Alert"]), "\(events)")
    }

    func testAWarningForTomorrowIsNotInEffectYet() throws {
        let alert = try XCTUnwrap(NWSAlertParser.decode(feed(feature("Winter Storm Warning", onset: 24 * 60, ends: 40 * 60)), now: start).first)
        XCTAssertTrue(alert.startsLater(at: start))
        XCTAssertFalse(alert.startsLater(at: start.addingTimeInterval(25 * 3600)))
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(IntentText.alertPhrase(alert, now: start, timeZone: utc), "Winter Storm Warning from Wednesday 10 PM.")
        XCTAssertEqual(IntentText.alertPhrase(alert, now: start.addingTimeInterval(25 * 3600), timeZone: utc), "Winter Storm Warning in effect.")
        // It survives a save, and an alert saved by an older build still loads.
        let saved = try JSONEncoder().encode(alert)
        XCTAssertEqual(try JSONDecoder().decode(WeatherAlert.self, from: saved).onset, alert.onset)
        var older = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        older["onset"] = nil
        XCTAssertNil(try JSONDecoder().decode(WeatherAlert.self, from: JSONSerialization.data(withJSONObject: older)).onset)
    }

    // MARK: Saying so

    private func answer(_ question: String, _ check: AlertCheck?, _ alerts: [WeatherAlert] = []) async throws -> String {
        let clock = TestClock(start), empty = feed()
        let service = WeatherService(client: client { empty }, cache: ResponseCache(directory: nil, now: { clock.now }), now: { clock.now })
        var report = try await service.report(for: nyc)
        (report.alertCheck, report.alerts) = (check, alerts)
        return ForecastAnswers.draft(question: question, snapshot: ForecastGroundingSnapshot(report: report, units: .imperial, now: start)).spoken
    }

    func testAskSkylineDoesNotSayNoneWhenItCouldNotCheck() async throws {
        for question in ["is there a tornado warning", "any weather alerts?", "is there a flood watch", "is the winter storm watch still on"] {
            let failed = try await answer(question, .failed(start.addingTimeInterval(-7200)))
            XCTAssertTrue(failed.contains("couldn't check"), "\(question): \(failed)")
            let abroad = try await answer(question, .notCovered)
            XCTAssertTrue(abroad.contains("don't get weather warnings"), "\(question): \(abroad)")
            for text in [failed, abroad] { XCTAssertFalse(text.hasPrefix("No") || text.hasPrefix("Yes") || text.contains("There's no") || text.contains("There are no"), "\(question): \(text)") }
            let known = try await answer(question, .checked(start))
            XCTAssertTrue(known.hasPrefix("No."), "\(question): \(known)")
        }
    }

    func testAskSkylineSaysWhenAWarningStarts() async throws {
        let alert = try XCTUnwrap(NWSAlertParser.decode(feed(feature("Winter Storm Warning", onset: 24 * 60, ends: 40 * 60)), now: start).first)
        let text = try await answer("is there a winter storm warning", .checked(start), [alert])
        XCTAssertTrue(text.contains("starts at") && text.contains("runs until") && !text.contains("in effect"), text)
    }

    // MARK: The widget

    func testTheWidgetDropsAWarningWhenItEnds() async throws {
        let clock = TestClock(start), tornado = feed(feature("Tornado Warning", ends: 40))
        let service = WeatherService(client: client { tornado }, cache: ResponseCache(directory: nil, now: { clock.now }), now: { clock.now })
        let snapshot = WidgetSnapshot(report: try await service.report(for: nyc), locationName: "New York", units: .imperial, now: start)
        let ends = start.addingTimeInterval(40 * 60)
        XCTAssertEqual(snapshot.alertEnds, ends)
        XCTAssertEqual(snapshot.alert(at: ends.addingTimeInterval(-1)), "Tornado Warning")
        XCTAssertNil(snapshot.alert(at: ends))
        let dates = WidgetSnapshot.entryDates(from: start, alertEnds: snapshot.alertEnds)
        XCTAssertTrue(dates.contains(ends))
        XCTAssertEqual(dates, dates.sorted())
        XCTAssertEqual(WidgetSnapshot.entryDates(from: start), WidgetSnapshot.entryDates(from: start, alertEnds: start.addingTimeInterval(9 * 3600)))
    }
}
