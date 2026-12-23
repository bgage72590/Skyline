import Foundation
import XCTest
@testable import SkylineCore

/// "Today" is the city's date now, not the first day of the forecast in hand (review section 4). One downloaded before
/// midnight stays up for hours after it, and its first day is then yesterday.
final class CityDayTests: XCTestCase {
    // MARK: The day itself

    func testTodayChangesAtTheCitysMidnight() throws {
        for zone in ["America/New_York", "Pacific/Honolulu", "Asia/Tokyo", "Asia/Kolkata", "Pacific/Auckland", "Pacific/Kiritimati", "UTC"] {
            let report = report(in: zone)
            let before = try time(11, 23, 59, in: zone), after = try time(12, 0, 1, in: zone)
            XCTAssertEqual(report.today(at: before)?.high, 20, zone)
            XCTAssertEqual(report.tomorrow(at: before)?.high, 26, zone)
            XCTAssertEqual(report.today(at: after)?.high, 26, zone)
            XCTAssertEqual(report.today(at: after)?.low, 11, zone)
            XCTAssertEqual(report.today(at: after)?.precipitationProbability, 20, zone)
            XCTAssertEqual(report.tomorrow(at: after)?.high, 21, zone)
            XCTAssertEqual(report.upcomingDays(from: after).map(\.high), [26, 21, 22], zone)
        }
    }

    func testTheCitysDateCountsNotTheMacs() throws {
        // 1 AM on the 12th in Tokyo is noon on the 11th in New York.
        let now = try time(12, 1, 0, in: "Asia/Tokyo")
        XCTAssertEqual(report(in: "Asia/Tokyo").today(at: now)?.high, 26)
        XCTAssertEqual(report(in: "America/New_York").today(at: now)?.high, 20)
    }

    func testDaysTheClocksChange() throws {
        // New York in 2026: 23 hours on March 8, 25 on November 1. Havana starts March 8 at 1 AM.
        for (zone, month, day) in [("America/New_York", 3, 7), ("America/New_York", 10, 31), ("America/Havana", 3, 7)] {
            let report = report(in: zone, month: month, day: day)
            let start = try time(day, 0, 0, month: month, in: zone)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            for hour in 0..<71 {
                let now = start.addingTimeInterval(Double(hour) * 3600 + 60)
                let today = try XCTUnwrap(report.today(at: now), "\(zone) +\(hour) h")
                XCTAssertTrue(calendar.isDate(today.date, inSameDayAs: now), "\(zone) +\(hour) h")
                let tomorrow = try XCTUnwrap(report.tomorrow(at: now), "\(zone) +\(hour) h")
                XCTAssertEqual(report.daily.firstIndex(of: tomorrow), report.daily.firstIndex(of: today).map { $0 + 1 }, "\(zone) +\(hour) h")
                XCTAssertEqual(report.upcomingDays(from: now).first, today, "\(zone) +\(hour) h")
            }
        }
    }

    func testAnotherDaysNumbersNeverPassForTodays() throws {
        let zone = "America/New_York"
        let report = report(in: zone)
        let late = try time(20, 9, 0, in: zone), early = try time(9, 9, 0, in: zone)
        XCTAssertNil(report.today(at: late))
        XCTAssertNil(report.tomorrow(at: late))
        XCTAssertEqual(report.upcomingDays(from: late), report.daily, "a list still shows an old forecast, under its own dates")
        XCTAssertNil(report.today(at: early))
        XCTAssertEqual(report.upcomingDays(from: early), report.daily)
        XCTAssertNil(self.report(in: zone, highs: []).today(at: early))
        XCTAssertEqual(self.report(in: zone, highs: []).upcomingDays(from: early), [])
    }

    // MARK: Everywhere it's said

    func testTheHeadlineComparesTodayWithTomorrow() throws {
        let zone = "America/New_York", report = report(in: "America/New_York")
        func headline(_ now: Date) -> String {
            Briefing.headline(report, now: now, hourLabel: { _ in "" }, delta: { Int($0.rounded()) })
        }
        XCTAssertTrue(try headline(time(11, 23, 30, in: zone)).hasSuffix("Tomorrow is 6° warmer."))
        XCTAssertTrue(try headline(time(12, 0, 30, in: zone)).hasSuffix("Tomorrow is 5° cooler."))
        XCTAssertFalse(try headline(time(14, 9, 0, in: zone)).contains("Tomorrow"), "the last day has nothing after it")
    }

    func testTheSpokenForecastGivesTodaysHighAndLow() throws {
        let zone = "America/New_York", report = report(in: "America/New_York")
        func spoken(_ now: Date) -> String { IntentText.weather(report, name: "NYC", units: .metric, now: now) }
        XCTAssertTrue(try spoken(time(11, 23, 30, in: zone)).contains("High 20°, low 10°."))
        XCTAssertTrue(try spoken(time(12, 0, 30, in: zone)).contains("High 26°, low 11°."))
        XCTAssertFalse(try spoken(time(20, 9, 0, in: zone)).contains("High"))
    }

    func testTheRainTileGivesTodaysChance() throws {
        let zone = "America/New_York", report = report(in: "America/New_York")
        func detail(_ now: Date) -> String {
            DetailReadout.precipitationAhead(report, now: now, units: .metric, hourLabel: { _ in "" }).detail
        }
        XCTAssertEqual(try detail(time(11, 23, 30, in: zone)), "90% chance today.")
        XCTAssertEqual(try detail(time(12, 0, 30, in: zone)), "20% chance today.")
    }

    func testAPanelForTodayFollowsTheDate() throws {
        let zone = "America/New_York"
        var report = report(in: zone)
        report.current.pressure = 1013
        let now = try time(12, 0, 30, in: zone)
        report.current.time = now
        XCTAssertEqual(DetailReadout.pressure(on: report.daily[1], in: report, now: now, units: .metric).detail, "Now")
        XCTAssertNotEqual(DetailReadout.pressure(on: report.daily[0], in: report, now: now, units: .metric).detail, "Now")
    }

    func testTheWidgetGetsTodaysHighAndDays() throws {
        let zone = "America/New_York", report = report(in: "America/New_York")
        let now = try time(12, 0, 30, in: zone)
        let widget = WidgetSnapshot(report: report, locationName: "NYC", units: .metric, now: now)
        XCTAssertEqual(widget.high, 26)
        XCTAssertEqual(widget.low, 11)
        XCTAssertEqual(widget.days.map(\.high), [26, 21, 22])
        XCTAssertNil(WidgetSnapshot(report: report, locationName: "NYC", units: .metric, now: try time(20, 9, 0, in: zone)).high)
    }

    // MARK: From the service

    func testAForecastFromBeforeMidnightRollsOver() async throws {
        let zone = "America/New_York"
        let clock = TestClock(try time(11, 23, 30, in: zone))
        let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                  coordinate: Coordinate(latitude: 40.71, longitude: -74.01), timeZoneIdentifier: zone)
        let service = WeatherService(client: MockHTTPClient(), cache: ResponseCache(directory: nil, now: { clock.now }), now: { clock.now })
        let evening = try await service.report(for: nyc)
        let sunday = try time(11, 0, 0, in: zone), monday = try time(12, 0, 0, in: zone)
        XCTAssertEqual(evening.today(at: clock.now)?.date, sunday)

        clock.now = try time(12, 0, 30, in: zone)
        XCTAssertEqual(evening.daily.first?.date, sunday, "the report on screen still starts with yesterday")
        XCTAssertEqual(evening.today(at: clock.now)?.date, monday)
        let saved = try await service.report(for: nyc, allowNetwork: false)
        XCTAssertEqual(saved.today(at: clock.now)?.date, monday)
        XCTAssertEqual(saved.upcomingDays(from: clock.now).first?.date, monday)
    }

    // MARK: Helpers

    /// October 2026 unless `month` says otherwise. The wall clock in `zone`.
    private func time(_ day: Int, _ hour: Int, _ minute: Int, month: Int = 10, in zone: String) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)))
    }

    /// Four days from the 11th: 20, 26, 21 and 22 °C, with rain certain on the first only.
    private func report(in zone: String, month: Int = 10, day: Int = 11, highs: [Double] = [20, 26, 21, 22]) -> WeatherReport {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        let first = calendar.startOfDay(for: calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!)
        let days = highs.enumerated().map { i, high in
            DailyForecast(date: calendar.startOfDay(for: calendar.date(byAdding: .day, value: i, to: first)!), weatherCode: 3,
                          high: high, low: 10 + Double(i), precipitationProbability: i == 0 ? 90 : 20)
        }
        let hours = (0..<96).map {
            HourlyForecast(time: first.addingTimeInterval(Double($0) * 3600), temperature: 15, precipitationProbability: 5,
                           precipitation: 0, weatherCode: 3, isDay: true)
        }
        let current = CurrentConditions(time: first, temperature: 15, apparentTemperature: 15, humidity: 60, dewPoint: nil, weatherCode: 3,
                                        isDay: true, precipitation: 0, cloudCover: nil, pressure: nil, windSpeed: 5, windDirection: nil,
                                        windGust: nil, visibility: nil, uvIndex: nil)
        return WeatherReport(location: WeatherLocation(name: "City", country: "", coordinate: Coordinate(latitude: 0, longitude: 0)),
                             fetchedAt: first, timeZoneIdentifier: zone, current: current, hourly: hours, daily: days)
    }
}
