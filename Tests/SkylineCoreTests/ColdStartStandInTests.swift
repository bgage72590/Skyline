import XCTest
@testable import SkylineCore

/// After a cold start a city with nothing recent on disk is filled in from the National Weather Service or MET
/// Norway alone. That stand-in counted as a forecast seconds old, so other cities kept it for up to 3 hours.
final class ColdStartStandInTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_791_725_400)
    private let newYork = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                          coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                          timeZoneIdentifier: "America/New_York")

    private func report(_ mode: ForecastMode?, age: TimeInterval, forecastAsOf: Bool = true) -> WeatherReport {
        let current = CurrentConditions(time: now, temperature: 12, apparentTemperature: 12, humidity: 60, dewPoint: nil,
                                        weatherCode: 3, isDay: true, precipitation: 0, cloudCover: nil, pressure: nil,
                                        windSpeed: 5, windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        var report = WeatherReport(location: newYork, fetchedAt: now, timeZoneIdentifier: "America/New_York",
                                   current: current, hourly: [], daily: [], dataAsOf: now.addingTimeInterval(-age))
        report.forecastAsOf = forecastAsOf ? now.addingTimeInterval(-age) : nil
        report.forecastMode = mode
        return report
    }

    private func isDue(_ report: WeatherReport) -> Bool {
        var ages: [String: TimeInterval] = [:]
        ages[newYork.id] = RefreshPlanner.pairAge(of: report, now: now)
        return RefreshPlanner.due(now: now, cities: [newYork], pairAges: ages, roles: [newYork.id: .background])
            .background == [newYork.id]
    }

    func testAStandInIsDueHoweverFreshItIs() {
        for mode in [ForecastMode.nwsOnly, .metNorwayOnly] {
            XCTAssertNil(RefreshPlanner.pairAge(of: report(mode, age: 5), now: now), "\(mode)")
            XCTAssertTrue(isDue(report(mode, age: 5)), "\(mode)")
        }
    }

    func testAFullForecastKeepsItsThreeHours() {
        XCTAssertEqual(RefreshPlanner.pairAge(of: report(.blend, age: 3600), now: now), 3600)
        XCTAssertFalse(isDue(report(.blend, age: 3600)))
        XCTAssertTrue(isDue(report(.blend, age: WeatherService.TTL.background)))
        // Reports saved by an older build carry neither field.
        XCTAssertEqual(RefreshPlanner.pairAge(of: report(nil, age: 3600, forecastAsOf: false), now: now), 3600)
        XCTAssertFalse(isDue(report(nil, age: 3600, forecastAsOf: false)))
    }

    /// The queue spaces background loads out, and asks again when a city's turn comes and when the window hides.
    func testItKeepsItsPlaceInTheQueue() {
        let standIn = RefreshPlanner.pairAge(of: report(.nwsOnly, age: 5), now: now)
        func stillDue(_ age: TimeInterval?) -> Bool {
            RefreshPlanner.stillDue(id: newYork.id, pairAge: age, role: .background, wantsIssuance: false,
                                    windowVisible: false, dailyLimited: false)
        }
        XCTAssertTrue(stillDue(standIn))
        XCTAssertFalse(stillDue(3600))
        var ages: [String: TimeInterval] = [:]
        ages[newYork.id] = standIn
        XCTAssertEqual(RefreshPlanner.retainOnHide(ids: [newYork.id], pairAges: ages), [newYork.id])
    }

    /// The whole way: the launch warm-up reads only the cache, then the queue loads the city.
    func testAColdStartEndsWithTheFullForecast() async throws {
        let client = OpenMeteoSourceFallbackTests.ScriptClient(), clock = TestClock(now)
        let service = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                                     now: { clock.now })
        let warmUp = try await service.report(for: newYork, allowNetwork: false, role: .background)
        XCTAssertEqual(warmUp.forecastMode, .nwsOnly)
        XCTAssertEqual(client.forecastGets, 0, "the warm-up doesn't ask Open-Meteo")
        XCTAssertLessThan(warmUp.freshnessAge(at: clock.now), WeatherService.TTL.background, "its own data is recent")
        XCTAssertTrue(isDue(warmUp))

        clock.now = now.addingTimeInterval(RefreshPlanner.staggerDelay(for: newYork.id))
        let loaded = try await service.report(for: newYork, allowNetwork: true, role: .background)
        XCTAssertEqual(loaded.forecastMode, .blend)
        XCTAssertGreaterThan(client.forecastGets, 0)
        XCTAssertFalse(isDue(loaded))
    }
}
