import Foundation
import XCTest
@testable import SkylineCore

/// "Now" is the hour under way. The hourly card's first column showed the hour that just ended, and the Pressure panel's
/// big number was midnight's (review section 4). The blend names hours by their end, the backup sources by their start.
final class HourUnderWayTests: XCTestCase {
    private let midnight = Date(timeIntervalSince1970: 1_791_691_200) // Oct 11 2026 in New York
    private var now: Date { clock(9, 30) }

    // MARK: Which hour it is

    func testTheHourUnderWay() {
        for (hour, minute, blend, backup) in [(9, 0, 10, 9), (9, 1, 10, 9), (9, 30, 10, 9), (9, 59, 10, 9), (10, 0, 11, 10), (0, 0, 1, 0)] {
            let now = clock(hour, minute)
            XCTAssertEqual(report(.blend).hourUnderWay(at: now)?.time, clock(blend), "\(hour):\(minute)")
            XCTAssertEqual(report(.nwsOnly).hourUnderWay(at: now)?.time, clock(backup), "\(hour):\(minute)")
            XCTAssertEqual(report(.metNorwayOnly).hourUnderWay(at: now)?.time, clock(backup), "\(hour):\(minute)")
            XCTAssertEqual(report(.blend).remainingHours(at: now).first?.time, clock(blend))
            XCTAssertEqual(report(.nwsOnly).remainingHours(at: now).first?.time, clock(backup))
        }
        XCTAssertNil(report(.blend).hourUnderWay(at: clock(60)), "the forecast has run out")
        XCTAssertNil(report(.blend).hourUnderWay(at: clock(-5)), "it hasn't started")
    }

    // MARK: The hourly card

    func testNowIsNotTheHourThatJustEnded() throws {
        let columns = report(.blend).hourlyColumns(at: now)
        guard case .now(let first) = try XCTUnwrap(columns.first) else { return XCTFail("\(columns)") }
        XCTAssertEqual(first.temperature, 18.4, "the current conditions, like the big number above it")
        XCTAssertEqual(first.weatherCode, 61)
        XCTAssertEqual(first.precipitationProbability, 10, "9 to 10 AM's chance, not 8 to 9's")
        XCTAssertEqual(hours(columns).map(\.time), (10...33).map { clock($0) }, "then 24 hours, starting with the one under way")
        XCTAssertEqual(Set(columns.map(\.id)).count, columns.count)
    }

    func testNowInABackupForecast() throws {
        let columns = report(.metNorwayOnly).hourlyColumns(at: now)
        guard case .now(let first) = try XCTUnwrap(columns.first) else { return XCTFail("\(columns)") }
        XCTAssertEqual(first.temperature, 18.4)
        XCTAssertEqual(first.precipitationProbability, 9, "the 9 AM entry covers 9 to 10 here")
        XCTAssertEqual(hours(columns).first?.time, clock(10))
    }

    func testSunriseAndSunsetSitBetweenTheirHours() {
        var report = report(.blend)
        report.daily[0].sunrise = clock(7, 2)
        report.daily[0].sunset = clock(18, 21)
        report.daily[1].sunrise = clock(31, 3)
        let columns = report.hourlyColumns(at: now)
        XCTAssertFalse(columns.contains(.sunrise(clock(7, 2))), "this morning's is over")
        let sunset = columns.firstIndex(of: .sunset(clock(18, 21))), sunrise = columns.firstIndex(of: .sunrise(clock(31, 3)))
        XCTAssertEqual(sunset.map { columns[$0 - 1].time }, clock(18))
        XCTAssertEqual(sunset.map { columns[$0 + 1].time }, clock(19))
        XCTAssertEqual(sunrise.map { columns[$0 - 1].time }, clock(31))
        XCTAssertEqual(columns.map(\.time), columns.map(\.time).sorted())
    }

    func testNoHoursNoCard() {
        var report = report(.blend)
        XCTAssertEqual(report.hourlyColumns(at: clock(60)), [])
        XCTAssertEqual(report.hourlyColumns(at: now, hours: 3).count, 4)
        report.hourly = []
        XCTAssertEqual(report.hourlyColumns(at: now), [])
    }

    func testTheWidgetsFirstSlotIsNowToo() {
        for mode in [ForecastMode.blend, .nwsOnly, .metNorwayOnly] {
            let strip = widget(mode).strip(from: now, count: 5)
            XCTAssertEqual(strip.map(\.time), [now, clock(10), clock(11), clock(12), clock(13)], "\(mode)")
            XCTAssertEqual(strip.first?.temperature, 18.4, "\(mode)")
            XCTAssertEqual(strip.first?.weatherCode, 61, "\(mode)")
        }
    }

    /// The app hasn't run for two hours: the forecast for this hour knows better than the old reading.
    func testAnOldWidgetsNowIsTheHourUnderWay() throws {
        let later = clock(11, 30)
        XCTAssertEqual(widget(.blend).strip(from: later, count: 3).map(\.time), [later, clock(12), clock(13)])
        XCTAssertEqual(widget(.blend).strip(from: later, count: 3).map(\.temperature), [12, 12, 13], "the noon entry covers 11 to noon")
        XCTAssertEqual(widget(.nwsOnly).strip(from: later, count: 3).map(\.temperature), [11, 12, 13], "the 11 AM entry does here")
        XCTAssertEqual(widget(.metNorwayOnly).strip(from: later, count: 3).map(\.temperature), [11, 12, 13])
        XCTAssertEqual(widget(.blend).strip(from: clock(60), count: 3), [], "the forecast has run out")
        // The widget reads it from a file, which an older version may have written.
        var saved = try XCTUnwrap(WidgetSnapshot.decode(widget(.nwsOnly).encoded()))
        XCTAssertEqual(saved.strip(from: later, count: 3).map(\.temperature), [11, 12, 13])
        saved.namesHoursByStart = nil
        XCTAssertEqual(try XCTUnwrap(WidgetSnapshot.decode(saved.encoded())).strip(from: later, count: 3).map(\.temperature), [12, 12, 13])
    }

    func testTheDaysAheadTotalStartsWithTheHourUnderWay() {
        var report = report(.blend)
        for i in report.hourly.indices { report.hourly[i].precipitation = 0 }
        report.hourly[9].precipitation = 50 // 8 to 9 AM, over
        report.hourly[10].precipitation = 2 // 9 to 10 AM, under way
        report.hourly[33].precipitation = 3 // the 24th hour
        report.hourly[34].precipitation = 70
        XCTAssertEqual(DetailReadout.precipitationAhead(report, now: now, units: .metric, hourLabel: { _ in "" }).value,
                       DisplayUnits.metric.precipitationString(5))
    }

    // MARK: Pressure

    func testThePressurePanelShowsThePressureNow() {
        let report = report(.blend)
        let units = DisplayUnits.metric
        let today = DetailReadout.pressure(on: report.daily[0], in: report, now: now, units: units)
        XCTAssertEqual(today, DetailReadout(value: units.pressureString(1021.5), detail: "Now"))
        XCTAssertNotEqual(today.value, units.pressureString(report.hourly[0].pressure), "midnight's")
        XCTAssertEqual(today.value, units.pressureString(report.current.pressure), "the same number as the tile's")
        // Another day has no "now".
        let tomorrow = DetailReadout.pressure(on: report.daily[1], in: report, now: now, units: units)
        XCTAssertEqual(tomorrow.detail, "Average")
        let hours = report.daily[1].hours(from: report.hourly, timeZone: report.timeZone).compactMap(\.pressure)
        XCTAssertEqual(tomorrow.value, units.pressureString(hours.reduce(0, +) / Double(hours.count)))
    }

    func testAnOldOrMissingReadingGivesWayToTheHour() {
        var report = report(.blend)
        XCTAssertEqual(report.pressure(at: clock(9, 59)), 1021.5)
        XCTAssertEqual(report.pressure(at: clock(14, 30)), 1015, "five hours later it's the 3 PM entry's, not this morning's reading")
        report.current.pressure = nil
        XCTAssertEqual(report.pressure(at: now), 1010)
        report.hourly = []
        XCTAssertNil(report.pressure(at: now))
        XCTAssertEqual(DetailReadout.pressure(on: report.daily[0], in: report, now: now, units: .metric), DetailReadout(value: "--", detail: "Unavailable"))
    }

    // MARK: Helpers

    /// `hour`:`minute` in New York on October 11, or later days past 24.
    private func clock(_ hour: Int, _ minute: Int = 0) -> Date { midnight.addingTimeInterval(Double(hour) * 3600 + Double(minute) * 60) }

    private func widget(_ mode: ForecastMode) -> WidgetSnapshot {
        WidgetSnapshot(report: report(mode), locationName: "New York", units: .metric, now: now)
    }

    private func hours(_ columns: [HourlyColumn]) -> [HourlyForecast] {
        columns.compactMap { if case .hour(let hour) = $0 { hour } else { nil } }
    }

    /// Two days from midnight. The entry for hour `h` has `h` °C, `h` % and 1000 + `h` hPa; now it's 18.4 °C, light rain and 1021.5 hPa.
    private func report(_ mode: ForecastMode) -> WeatherReport {
        let hours = (0...48).map {
            HourlyForecast(time: clock($0), temperature: Double($0), precipitationProbability: Double($0), precipitation: 0, weatherCode: 3,
                           isDay: true, pressure: 1000 + Double($0))
        }
        let current = CurrentConditions(time: now, temperature: 18.4, apparentTemperature: 18.4, humidity: 60, dewPoint: nil, weatherCode: 61,
                                        isDay: true, precipitation: 0.2, cloudCover: nil, pressure: 1021.5, windSpeed: 5, windDirection: nil,
                                        windGust: nil, visibility: nil, uvIndex: nil)
        var report = WeatherReport(location: WeatherLocation(name: "New York", country: "United States",
                                                             coordinate: Coordinate(latitude: 40.71, longitude: -74.01)),
                                   fetchedAt: now, timeZoneIdentifier: "America/New_York", current: current, hourly: hours,
                                   daily: (0..<2).map { DailyForecast(date: clock($0 * 24), weatherCode: 3, high: 20, low: 10) })
        report.forecastMode = mode
        return report
    }
}
