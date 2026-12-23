import XCTest
@testable import SkylineCore

/// The menu bar icon faded as if its data were old while everything refreshed on schedule. With the window closed
/// the loop waits twice the setting, and the age allowed was worked out from the setting.
final class RefreshCadenceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_791_725_400)
    /// "Refresh every" in Settings.
    private let settings = [10, 15, 30, 60]
    private let newYork = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                          coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                          timeZoneIdentifier: "America/New_York")

    private func minutes(_ count: Double) -> TimeInterval { count * 60 }

    private func report(made: TimeInterval, forecast: TimeInterval) -> WeatherReport {
        let current = CurrentConditions(time: now, temperature: 12, apparentTemperature: 12, humidity: 60, dewPoint: nil,
                                        weatherCode: 3, isDay: true, precipitation: 0, cloudCover: nil, pressure: nil,
                                        windSpeed: 5, windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        var report = WeatherReport(location: newYork, fetchedAt: now.addingTimeInterval(-made),
                                   timeZoneIdentifier: "America/New_York", current: current, hourly: [], daily: [],
                                   dataAsOf: now.addingTimeInterval(-forecast))
        report.forecastAsOf = now.addingTimeInterval(-forecast)
        report.forecastMode = .blend
        return report
    }

    // MARK: The loop's pace

    func testTheLoopSlowsDownOnlyWithTheWindowClosed() {
        for setting in settings {
            XCTAssertEqual(RefreshPlanner.loopMinutes(refreshMinutes: setting, windowOpen: true, notifying: false), setting)
            XCTAssertEqual(RefreshPlanner.loopMinutes(refreshMinutes: setting, windowOpen: false, notifying: true), setting,
                           "a warning can't wait")
        }
        let closed = settings.map { RefreshPlanner.loopMinutes(refreshMinutes: $0, windowOpen: false, notifying: false) }
        XCTAssertEqual(closed, [30, 30, 60, 120])
    }

    // MARK: The age that counts as old

    /// Runs a day of refreshes and returns the oldest the forecast on screen gets. Each wake-up keeps a forecast
    /// younger than `reuse`. The timer may run late, and a download takes a while to land.
    private func oldestForecast(every loop: Int, reuse: TimeInterval) -> TimeInterval {
        let late = 60.0, download = 45.0
        var fetched = 0.0, oldest = 0.0
        for wake in stride(from: minutes(Double(loop)), through: 86_400, by: minutes(Double(loop))) {
            let asked = wake + late
            oldest = max(oldest, asked + download - fetched)
            if asked - fetched >= reuse { fetched = asked }
        }
        return oldest
    }

    func testNothingLooksOldOnSchedule() {
        for setting in settings {
            for (open, visible, notifies) in [(true, true, false), (true, true, true), (true, false, false),
                                              (false, false, false), (false, false, true)] {
                let loop = RefreshPlanner.loopMinutes(refreshMinutes: setting, windowOpen: open, notifying: notifies)
                let reuse = RefreshPlanner.forecastReuse(windowVisible: visible, isNotifyCity: notifies)
                XCTAssertLessThan(oldestForecast(every: loop, reuse: reuse), DataAge.staleAfter(refreshMinutes: loop, reuse: reuse),
                                  "every \(setting) min, window open \(open), visible \(visible), notifies \(notifies)")
            }
        }
    }

    /// A refresh that fails has to show soon, so the allowance stays under two cycles and the grace of one.
    func testAMissedRefreshStillShows() {
        for loop in [10, 15, 30, 60, 120] {
            let allowed = DataAge.staleAfter(refreshMinutes: loop)
            XCTAssertGreaterThanOrEqual(allowed, minutes(30))
            XCTAssertLessThanOrEqual(allowed, max(minutes(30), minutes(Double(loop) + 15)), "every \(loop) min")
        }
    }

    /// Fetched on the slow schedule of a closed window, then the window opens: the allowance drops at once, but what
    /// is on screen was on time. It keeps its own allowance until the refresh that opening starts has been tried.
    func testOpeningTheWindowFadesNothingThatWasOnTime() {
        let closed = DataAge.staleAfter(refreshMinutes: 60), open = DataAge.staleAfter(refreshMinutes: 30)
        XCTAssertGreaterThan(closed, open)
        var book = FreshAttemptBook()
        book.recordAttempt(id: "city", role: .freshCadence, staleAfter: closed)
        XCTAssertEqual(book.displayStaleAfter(id: "city", currentRole: .freshCadence, refreshMinutes: 30), closed)
        book.recordAttempt(id: "city", role: .freshCadence, staleAfter: open)
        XCTAssertEqual(book.displayStaleAfter(id: "city", currentRole: .freshCadence, refreshMinutes: 30), open)
        XCTAssertEqual(book.displayStaleAfter(id: "city", currentRole: .freshCadence, refreshMinutes: 60), closed,
                       "closing it allows more at once")
        book.recordAttempt(id: "city", role: .background)
        XCTAssertEqual(book.lastStaleAfter, [:], "a background load leaves nothing behind")
    }

    /// What the sidebar and the dropdown both show beside a city that isn't open.
    func testAnotherCitySaysHowOldItIs() {
        let allowed = DataAge.staleAfter(refreshMinutes: 15, role: .background)
        func age(_ minutesOld: Double) -> String? {
            MenuSummary.rowAge(report(made: 0, forecast: minutes(minutesOld)), now: now, staleAfter: allowed)
        }
        XCTAssertNil(age(170), "refreshed every 3 hours")
        XCTAssertNil(age(190), "and its turn takes a few minutes to come")
        XCTAssertEqual(age(200), "3 h")
        XCTAssertEqual(age(26 * 60), "1 d")
    }

    // MARK: Refreshing a report that is already there

    func testARecentReportIsNotLoadedAgain() {
        let recent = report(made: 60, forecast: 60)
        XCTAssertTrue(RefreshPlanner.storeGuardHolds(recent, now: now, windowVisible: true, isNotifyCity: false))
        let older = report(made: minutes(11), forecast: minutes(11))
        XCTAssertFalse(RefreshPlanner.storeGuardHolds(older, now: now, windowVisible: true, isNotifyCity: false))
    }

    /// Made a minute ago from a cached forecast: going by the report's own time, the refresh that was due waited a
    /// whole cycle, and the icon faded.
    func testARecentReportWithAnOldForecastIs() {
        let warmedUp = report(made: 60, forecast: minutes(40))
        XCTAssertFalse(RefreshPlanner.storeGuardHolds(warmedUp, now: now, windowVisible: true, isNotifyCity: false))
        XCTAssertFalse(RefreshPlanner.storeGuardHolds(warmedUp, now: now, windowVisible: true, isNotifyCity: true))
    }

    /// Hidden, a city that notifies is loaded for its warnings, so only the report's own time counts.
    func testAHiddenCityThatNotifiesChecksItsWarnings() {
        func holds(made: Double, forecast: Double) -> Bool {
            RefreshPlanner.storeGuardHolds(report(made: minutes(made), forecast: minutes(forecast)), now: now,
                                           windowVisible: false, isNotifyCity: true)
        }
        XCTAssertTrue(holds(made: 4, forecast: 25))
        XCTAssertFalse(holds(made: 6, forecast: 6))
    }

    /// The planner's rule for how old a forecast may be is the service's own, so the two are checked together.
    func testTheServiceKeepsAForecastAsLongAsThePlannerSays() async throws {
        for (visible, notifies) in [(true, false), (true, true), (false, false), (false, true)] {
            let reuse = RefreshPlanner.forecastReuse(windowVisible: visible, isNotifyCity: notifies)
            let client = OpenMeteoSourceFallbackTests.ScriptClient(), clock = TestClock(now)
            let service = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                                         now: { clock.now })
            func requests(after age: TimeInterval) async throws -> Int {
                clock.now = now.addingTimeInterval(age)
                _ = try await service.report(for: newYork, role: .freshCadence, windowVisible: visible, isNotifyCity: notifies)
                return client.forecastGets
            }
            let first = try await requests(after: 0)
            let kept = try await requests(after: reuse - 1)
            XCTAssertEqual(kept, first, "visible \(visible), notifies \(notifies)")
            let renewed = try await requests(after: reuse + 1)
            XCTAssertGreaterThan(renewed, kept, "visible \(visible), notifies \(notifies)")
        }
    }
}
