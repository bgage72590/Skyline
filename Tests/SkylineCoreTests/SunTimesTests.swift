import Foundation
import XCTest
@testable import SkylineCore

/// The backup sources have no sunrise or sunset, so the app works them out. Every one belongs to the city's own date and
/// noon is always between them, on both sides of Greenwich and of the date line (review section 4).
final class SunTimesTests: XCTestCase {
    private struct Place: CustomStringConvertible {
        var name: String, latitude: Double, longitude: Double, zone: String
        /// Sunrise and sunset on June 21 and December 21, 2026, by the local clock, from NOAA's full solar equations.
        var june: (String, String), december: (String, String)
        var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }
        var timeZone: TimeZone { TimeZone(identifier: zone)! }
        var description: String { name }
    }

    private let places = [
        Place(name: "New York", latitude: 40.71, longitude: -74.01, zone: "America/New_York", june: ("05:25", "20:30"), december: ("07:16", "16:31")),
        Place(name: "Los Angeles", latitude: 34.05, longitude: -118.24, zone: "America/Los_Angeles", june: ("05:42", "20:07"), december: ("06:54", "16:47")),
        Place(name: "Honolulu", latitude: 21.31, longitude: -157.86, zone: "Pacific/Honolulu", june: ("05:50", "19:16"), december: ("07:04", "17:54")),
        Place(name: "Tokyo", latitude: 35.68, longitude: 139.69, zone: "Asia/Tokyo", june: ("04:25", "19:00"), december: ("06:46", "16:31")),
        Place(name: "Auckland", latitude: -36.85, longitude: 174.76, zone: "Pacific/Auckland", june: ("07:33", "17:11"), december: ("05:58", "20:39")),
        Place(name: "London", latitude: 51.51, longitude: -0.13, zone: "Europe/London", june: ("04:43", "21:21"), december: ("08:03", "15:53")),
        Place(name: "Accra", latitude: 5.60, longitude: -0.19, zone: "UTC", june: ("05:49", "18:15"), december: ("06:04", "17:52")),
        // West of the date line on the map, a day ahead by the clock.
        Place(name: "Kiritimati", latitude: 1.87, longitude: -157.43, zone: "Pacific/Kiritimati", june: ("06:24", "18:38"), december: ("06:27", "18:27")),
        Place(name: "Apia", latitude: -13.83, longitude: -171.76, zone: "Pacific/Apia", june: ("06:49", "18:08"), december: ("05:56", "18:53")),
        // Beijing time, three hours ahead of the sun.
        Place(name: "Kashgar", latitude: 39.47, longitude: 75.99, zone: "Asia/Shanghai", june: ("07:29", "22:26"), december: ("10:12", "19:35")),
    ]
    private let tromso = Coordinate(latitude: 69.65, longitude: 18.96)
    private let oslo = TimeZone(identifier: "Europe/Oslo")!

    func testSunriseAndSunsetMatchTheAlmanac() throws {
        for place in places {
            for (month, expected) in [(6, place.june), (12, place.december)] {
                let day = date(2026, month, 21, 0, place.timeZone)
                let sun = Astronomy.sunTimes(on: day, coordinate: place.coordinate, timeZone: place.timeZone)
                try assertTime(sun.sunrise, day, expected.0, "\(place) sunrise, month \(month)")
                try assertTime(sun.sunset, day, expected.1, "\(place) sunset, month \(month)")
            }
        }
        // Midsummer in Fairbanks: the sun sets at 12:47 AM, and that sunset is still the evening's.
        let fairbanks = Coordinate(latitude: 64.84, longitude: -147.72), alaska = TimeZone(identifier: "America/Anchorage")!
        let day = date(2026, 6, 21, 0, alaska)
        let sun = Astronomy.sunTimes(on: day, coordinate: fairbanks, timeZone: alaska)
        try assertTime(sun.sunrise, day, "02:57", "Fairbanks sunrise")
        try assertTime(sun.sunset, day, "24:47", "Fairbanks sunset")
        XCTAssertTrue(Astronomy.isDaylight(at: date(2026, 6, 22, 0, alaska), coordinate: fairbanks), "midnight is before that sunset")
        XCTAssertFalse(Astronomy.isDaylight(at: date(2026, 6, 22, 2, alaska), coordinate: fairbanks))
    }

    func testEveryDayOfTheYearHasItsOwnSunriseNoonAndSunset() throws {
        for place in places {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = place.timeZone
            var last: Astronomy.SunTimes?
            for offset in 0..<366 {
                let day = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: date(2026, 1, 1, 0, place.timeZone)))
                // Any time of day asks for the same day's.
                let sun = Astronomy.sunTimes(on: day.addingTimeInterval(Double(offset % 23) * 3600), coordinate: place.coordinate, timeZone: place.timeZone)
                let rise = try XCTUnwrap(sun.sunrise, "\(place) \(day)"), set = try XCTUnwrap(sun.sunset, "\(place) \(day)")
                let middle = rise.addingTimeInterval(set.timeIntervalSince(rise) / 2)
                XCTAssertLessThan(rise, set, "\(place) \(day)")
                for event in [rise, middle, set] { XCTAssertTrue(calendar.isDate(event, inSameDayAs: day), "\(place) \(day): \(event)") }
                XCTAssertTrue(Astronomy.isDaylight(at: middle, coordinate: place.coordinate), "\(place) \(day)")
                XCTAssertTrue(Astronomy.isDaylight(at: date(of: day, hour: 12, calendar), coordinate: place.coordinate), "\(place) \(day): noon")
                XCTAssertFalse(Astronomy.isDaylight(at: day, coordinate: place.coordinate), "\(place) \(day): midnight")
                if let before = last?.sunrise {
                    XCTAssertEqual(rise.timeIntervalSince(before), 86_400, accuracy: 240, "\(place) \(day): a day after the last one")
                }
                last = sun
            }
        }
    }

    func testMidnightSunAndPolarNight() {
        for (month, isUp) in [(6, true), (12, false)] {
            let sun = Astronomy.sunTimes(on: date(2026, month, 21, 0, oslo), coordinate: tromso, timeZone: oslo)
            XCTAssertNil(sun.sunrise)
            XCTAssertNil(sun.sunset)
            for hour in [0, 6, 12, 18] {
                XCTAssertEqual(Astronomy.isDaylight(at: date(2026, month, 21, hour, oslo), coordinate: tromso), isUp, "month \(month), \(hour):00")
            }
        }
    }

    /// Open-Meteo's own times, when it's up, are what the app shows. The stand-ins agree with them.
    func testAgreesWithOpenMeteo() throws {
        for fixture in ["om_nyc", "om_paris"] {
            let reply = try OpenMeteoResponse.decode(Fixture.data(fixture))
            let zone = try XCTUnwrap(TimeZone(identifier: reply.timezone))
            let rises = try XCTUnwrap(reply.dailyColumn("sunrise", model: .bestMatch)), sets = try XCTUnwrap(reply.dailyColumn("sunset", model: .bestMatch))
            for (i, day) in reply.dailyTimes.enumerated() {
                let sun = Astronomy.sunTimes(on: day, coordinate: Coordinate(latitude: reply.latitude, longitude: reply.longitude), timeZone: zone)
                XCTAssertEqual(try XCTUnwrap(sun.sunrise).timeIntervalSince1970, try XCTUnwrap(rises[i]), accuracy: 180, "\(fixture) \(day)")
                XCTAssertEqual(try XCTUnwrap(sun.sunset).timeIntervalSince1970, try XCTUnwrap(sets[i]), accuracy: 180, "\(fixture) \(day)")
            }
        }
    }

    // MARK: The backup forecasts

    func testCloudyNoonIsDayInAMETNorwayForecast() throws {
        for place in places {
            // "cloudy" and "rain" say nothing about day or night, so the sun has to.
            for month in [3, 6, 9, 12] {
                for symbol in ["cloudy", "rain"] {
                    let noon = date(2026, month, 21, 12, place.timeZone), night = date(2026, month, 21, 0, place.timeZone)
                    XCTAssertTrue(MetNorwayDisplay.isDay(symbol: symbol, time: noon, coordinate: place.coordinate), "\(place), month \(month)")
                    XCTAssertFalse(MetNorwayDisplay.isDay(symbol: symbol, time: night, coordinate: place.coordinate), "\(place), month \(month)")
                }
            }
        }
        XCTAssertTrue(MetNorwayDisplay.isDay(symbol: "fair_day", time: date(2026, 12, 21, 12, oslo), coordinate: tromso),
                      "the symbol's own word wins")
    }

    func testBackupDaysHaveTheirOwnSunriseAndSunset() throws {
        for place in places {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = place.timeZone
            let now = date(2026, 6, 21, 9, place.timeZone)
            let met = try XCTUnwrap(MetNorwayDisplay.build(hours: (0..<60).map {
                .init(time: now.addingTimeInterval(Double($0) * 3600), temperatureC: 15, symbolCode: "cloudy")
            }, coordinate: place.coordinate, timeZone: place.timeZone, now: now))
            let nws = NWSOnlyForecast.dailyForecasts(periods: (0..<3).map { day in
                NWSPeriod(name: "", startTime: date(2026, 6, 21 + day, 6, place.timeZone), endTime: date(2026, 6, 21 + day, 18, place.timeZone),
                          isDaytime: true, temperatureC: 20, probabilityOfPrecipitation: nil, relativeHumidity: nil, windSpeedKmh: nil,
                          windDirection: nil, shortForecast: "Cloudy", detailedForecast: "")
            }, hourly: [], coordinate: place.coordinate, timeZone: place.timeZone, now: now)
            for (source, days) in [("MET Norway", met.daily), ("NWS", nws)] {
                XCTAssertGreaterThanOrEqual(days.count, 3, "\(place) \(source)")
                for day in days {
                    let rise = try XCTUnwrap(day.sunrise, "\(place) \(source)"), set = try XCTUnwrap(day.sunset, "\(place) \(source)")
                    XCTAssertTrue(calendar.isDate(rise, inSameDayAs: day.date), "\(place) \(source): \(rise) isn't on \(day.date)")
                    XCTAssertTrue(calendar.isDate(set, inSameDayAs: day.date), "\(place) \(source): \(set) isn't on \(day.date)")
                    XCTAssertLessThan(rise, set, "\(place) \(source)")
                }
            }
            for hour in met.hourly {
                let clock = calendar.component(.hour, from: hour.time)
                if (11...16).contains(clock) { XCTAssertTrue(hour.isDay, "\(place) \(clock):00") }
                if clock < 4 { XCTAssertFalse(hour.isDay, "\(place) \(clock):00") }
            }
        }
    }

    // MARK: Helpers

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func date(of day: Date, hour: Int, _ calendar: Calendar) -> Date {
        calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    }

    /// `expected` is "HH:mm" after `day`'s midnight, within the few minutes the short formula is good for.
    private func assertTime(_ time: Date?, _ day: Date, _ expected: String, _ message: String, line: UInt = #line) throws {
        let parts = expected.split(separator: ":").compactMap { Double($0) }
        let minutes = try XCTUnwrap(time, message, line: line).timeIntervalSince(day) / 60
        XCTAssertEqual(minutes, parts[0] * 60 + parts[1], accuracy: 4, message, line: line)
    }
}
