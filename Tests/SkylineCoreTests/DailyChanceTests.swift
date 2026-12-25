import Foundation
import XCTest
@testable import SkylineCore

/// A day's rain chance is never below its wettest hour's. The review saw 50% on a day with an hour at 82% (section 4):
/// what the app has learned about a city's rain changed the hours but not the day.
final class DailyChanceTests: XCTestCase {
    private let zone = "America/New_York"

    func testADayIsAtLeastAsWetAsItsWettestHour() throws {
        let day = try raised(50, hours: [(12, 14, 40), (12, 15, 82), (12, 16, 60)])
        XCTAssertEqual(day.precipitationProbability, 82)
    }

    func testAHigherChanceForTheDayStays() throws {
        XCTAssertEqual(try raised(90, hours: [(12, 14, 40), (12, 15, 82)]).precipitationProbability, 90)
        XCTAssertEqual(try raised(50, hours: []).precipitationProbability, 50)
        XCTAssertEqual(try raised(50, hours: [(12, 15, nil)]).precipitationProbability, 50)
    }

    func testADayWithoutAChanceTakesItsHours() throws {
        XCTAssertEqual(try raised(nil, hours: [(12, 15, 30)]).precipitationProbability, 30)
        XCTAssertNil(try raised(nil, hours: [(12, 15, nil)]).precipitationProbability)
    }

    /// The same day as in the rest of the blend, 6 AM to midnight: a storm at 3 AM on Monday is Sunday night's.
    func testTheSmallHoursBelongToTheNightBefore() throws {
        XCTAssertEqual(try raised(10, hours: [(12, 3, 82), (12, 6, 82)]).precipitationProbability, 10, "6 AM is the hour from 5 to 6")
        XCTAssertEqual(try raised(10, hours: [(12, 7, 82)]).precipitationProbability, 82)
        XCTAssertEqual(try raised(10, hours: [(13, 0, 82)]).precipitationProbability, 82, "midnight's is the day's last hour")
        XCTAssertEqual(try raised(10, hours: [(13, 1, 82)]).precipitationProbability, 10)
    }

    func testTodayCountsEveryHourStillAhead() throws {
        let one = try time(12, 1, 0), four = try time(12, 16, 0)
        XCTAssertEqual(try raised(10, hours: [(12, 3, 82)], now: one).precipitationProbability, 82, "at 1 AM the hours ahead include 3 AM")
        XCTAssertEqual(try raised(10, hours: [(12, 15, 82), (12, 16, 82), (12, 18, 35)], now: four).precipitationProbability, 35,
                       "at 4 PM an hour that's over doesn't count")
    }

    func testOnlyTheChanceChanges() throws {
        for code in [2, 3, 61, 73] {
            var before = DailyForecast(date: try time(12, 0, 0), weatherCode: code, high: 12, low: 4, precipitationProbability: 50,
                                       precipitationSum: 1.2, summary: "Partly sunny")
            before.sources = [SourceReading(name: "NOAA GFS", high: 12, low: 4, weight: 1)]
            var days = [before]
            ForecastBlender.raiseDailyChances(&days, hourly: try hourly([(12, 15, 82)], zone), timeZone: try timeZone(zone), now: try time(11, 9, 0))
            before.precipitationProbability = 82
            XCTAssertEqual(days, [before])
        }
    }

    func testEachDayTakesItsOwnHoursByTheCitysClock() throws {
        for zone in ["America/New_York", "Asia/Tokyo", "Pacific/Honolulu", "Asia/Kolkata", "Pacific/Auckland", "UTC"] {
            var days = try (11...13).map { DailyForecast(date: try time($0, 0, 0, zone), weatherCode: 3, high: 12, low: 4, precipitationProbability: 5) }
            let hours = try hourly([(11, 23, 20), (12, 8, 40), (12, 23, 60), (13, 7, 80)], zone)
            ForecastBlender.raiseDailyChances(&days, hourly: hours, timeZone: try timeZone(zone), now: try time(10, 9, 0, zone))
            XCTAssertEqual(days.map(\.precipitationProbability), [20, 60, 80], zone)
        }
    }

    func testDaysTheClocksChange() throws {
        // 25 hours on November 1: its last one still ends at midnight.
        let midnight = try time(2, 0, 0, month: 11)
        var days = [DailyForecast(date: try time(1, 0, 0, month: 11), weatherCode: 3, high: 12, low: 4, precipitationProbability: 5)]
        let last = HourlyForecast(time: midnight, temperature: 8, precipitationProbability: 70, weatherCode: 3, isDay: false)
        let next = HourlyForecast(time: midnight.addingTimeInterval(3600), temperature: 8, precipitationProbability: 90, weatherCode: 3, isDay: false)
        ForecastBlender.raiseDailyChances(&days, hourly: [last, next], timeZone: try timeZone(zone), now: try time(31, 9, 0))
        XCTAssertEqual(days.first?.precipitationProbability, 70)
    }

    // MARK: From the service

    /// The review's numbers: learned rain correction turns an hour's 50% into 82%, and the day has to follow.
    func testLearnedRainMovesTheDayWithItsHours() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_791_725_400))
        let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                  coordinate: Coordinate(latitude: 40.71, longitude: -74.01), timeZoneIdentifier: zone)
        XCTAssertEqual(PopCalibration.apply(50, a: 1.5, b: 1), 82, accuracy: 0.5)
        func report(learned: Bool) async throws -> WeatherReport {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("daily-chance-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
            let verifier = ForecastVerifier(directory: directory, client: MockHTTPClient(), now: { clock.now })
            if learned { await verifier.testingInstallPopCalibration(key: VerificationKey.key(for: nyc), a: 1.5, b: 1, phase: .on) }
            return try await WeatherService(client: MockHTTPClient(), cache: ResponseCache(directory: nil, now: { clock.now }),
                                            verifier: verifier, now: { clock.now }).report(for: nyc)
        }
        let plain = try await report(learned: false), learned = try await report(learned: true)
        let calendar = try calendar(zone)
        for report in [plain, learned] {
            for (i, day) in report.daily.enumerated() {
                let start = i == 0 ? clock.now : try XCTUnwrap(calendar.date(bySettingHour: 6, minute: 0, second: 0, of: day.date))
                let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day.date))
                let wettest = report.hourly.filter { $0.time > start && $0.time <= end }.compactMap(\.precipitationProbability).max()
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(day.precipitationProbability), wettest ?? 0, "day \(i)")
            }
        }
        let raised = zip(plain.daily, learned.daily).filter { ($0.precipitationProbability ?? 0) + 20 < ($1.precipitationProbability ?? 0) }
        XCTAssertFalse(raised.isEmpty, "the fixture has days the correction makes much wetter")
        // The days' icons go by the chance the row shows (rain blending R3), so a day the correction makes
        // wetter can gain a rain icon. A rain icon needs the daily cutoff; a dry one (not fog) stays under
        // the hourly promote cutoff.
        XCTAssertNotEqual(plain.daily.map(\.weatherCode), learned.daily.map(\.weatherCode),
                          "the fixture has days whose icon follows the corrected chance")
        for day in learned.daily {
            let chance = day.precipitationProbability ?? 0
            let icon = WeatherCondition(wmoCode: day.weatherCode)
            if icon.isPrecipitation {
                XCTAssertGreaterThanOrEqual(chance, ForecastBlender.dailyPrecipitationIconMinPoP, "\(day.date)")
            } else if icon.category != .fog {
                XCTAssertLessThan(chance, ForecastBlender.hourlyPrecipitationIconMinPoP, "\(day.date)")
            }
        }
    }

    // MARK: Helpers

    private func timeZone(_ zone: String) throws -> TimeZone { try XCTUnwrap(TimeZone(identifier: zone)) }

    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try timeZone(zone)
        return calendar
    }

    /// October 2026 unless `month` says otherwise.
    private func time(_ day: Int, _ hour: Int, _ minute: Int, _ zone: String = "America/New_York", month: Int = 10) throws -> Date {
        try XCTUnwrap(calendar(zone).date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)))
    }

    private func hourly(_ hours: [(day: Int, hour: Int, chance: Double?)], _ zone: String) throws -> [HourlyForecast] {
        try hours.map { HourlyForecast(time: try time($0.day, $0.hour, 0, zone), temperature: 8, precipitationProbability: $0.chance, weatherCode: 3, isDay: true) }
    }

    /// October 12 with `chance`, seen from the morning before unless `now` says otherwise.
    private func raised(_ chance: Double?, hours: [(day: Int, hour: Int, chance: Double?)], now: Date? = nil) throws -> DailyForecast {
        var days = [DailyForecast(date: try time(12, 0, 0), weatherCode: 3, high: 12, low: 4, precipitationProbability: chance)]
        ForecastBlender.raiseDailyChances(&days, hourly: try hourly(hours, zone), timeZone: try timeZone(zone), now: try now ?? time(11, 9, 0))
        return days[0]
    }
}
