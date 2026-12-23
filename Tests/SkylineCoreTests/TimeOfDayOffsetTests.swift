import XCTest
@testable import SkylineCore

/// Each six-hour part of the day learns its own temperature correction. It used to hold right up to the edge of
/// its part, so the hourly temperatures jumped at 6 AM, noon, 6 PM and midnight.
final class TimeOfDayOffsetTests: XCTestCase {
    private let newYork = TimeZone(identifier: "America/New_York")!
    /// °C by the hour each part starts: forecasts that run warm overnight and cold in the afternoon.
    private let learned: [Int: Double] = [0: -0.8, 6: 0.2, 12: 1.2, 18: 0.4]
    /// The steepest line between two of those runs from 0.4 at 9 PM to −0.8 at 3 AM.
    private let steepestPerHour = 1.2 / 6

    private func time(_ hour: Int, _ minute: Int = 0, zone: TimeZone? = nil) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? newYork
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: hour, minute: minute))!
    }

    /// 12 h ahead, clear of the ramps where one lead bucket hands over to the next.
    private func offset(at date: Date, parts: [Int: Double]? = nil, zone: TimeZone? = nil) -> Double {
        BiasCorrection.displayedHourlyOffset(leadHours: 12, valid: date, timeZone: zone ?? newYork,
                                             offsets: [.h6to24: 0.3], tod: [.h6to24: parts ?? learned])
    }

    func testNoJumpWhereTwoPartsMeet() {
        for hour in [0, 6, 12, 18] {
            let edge = time(hour)
            XCTAssertEqual(offset(at: edge.addingTimeInterval(-60)), offset(at: edge), accuracy: 0.01, "at \(hour):00")
        }
    }

    func testTheWholeDayMovesGently() {
        for quarter in 0..<96 {
            let start = time(0).addingTimeInterval(Double(quarter) * 900)
            let step = abs(offset(at: start.addingTimeInterval(900)) - offset(at: start))
            XCTAssertLessThanOrEqual(step, steepestPerHour / 4 + 1e-9, "quarter hour \(quarter)")
        }
    }

    func testWhatWasLearnedHoldsInTheMiddleOfItsPart() {
        for (start, value) in learned {
            XCTAssertEqual(offset(at: time(start + 3)), value, accuracy: 1e-9, "at \(start + 3):00")
        }
    }

    func testBetweenTwoMiddlesItIsAStraightLine() {
        XCTAssertEqual(offset(at: time(6)), -0.3, accuracy: 1e-9)
        XCTAssertEqual(offset(at: time(12)), 0.7, accuracy: 1e-9)
        XCTAssertEqual(offset(at: time(18)), 0.8, accuracy: 1e-9)
        XCTAssertEqual(offset(at: time(0)), -0.2, accuracy: 1e-9, "around midnight too")
        XCTAssertEqual(offset(at: time(1, 30)), -0.5, accuracy: 1e-9, "three quarters of the way to 3 AM")
    }

    func testAPartWithNothingLearnedStandsAtTheLeadOffset() {
        let afternoonOnly = [12: 1.2]
        for hour in [3, 9, 21] {
            XCTAssertEqual(offset(at: time(hour), parts: afternoonOnly), 0.3, accuracy: 1e-9, "at \(hour):00")
        }
        XCTAssertEqual(offset(at: time(15), parts: afternoonOnly), 1.2, accuracy: 1e-9)
        XCTAssertEqual(offset(at: time(12), parts: afternoonOnly), 0.75, accuracy: 1e-9)
        XCTAssertEqual(offset(at: time(18), parts: [:]), 0.3, accuracy: 1e-9)
    }

    /// The same jump came back where a lead bucket ends: its time-of-day part stopped at 6, 24 and 48 hours ahead.
    func testItEasesFromOneLeadBucketToTheNext() {
        func ahead(_ hours: Double) -> Double {
            BiasCorrection.displayedHourlyOffset(leadHours: hours, valid: time(15), timeZone: newYork,
                                                 offsets: [.h0to6: 0, .h6to24: 0], tod: [.h0to6: [12: 1]])
        }
        XCTAssertEqual(ahead(3), 1, accuracy: 1e-9)
        XCTAssertEqual(ahead(6), 0.5, accuracy: 1e-9)
        XCTAssertEqual(ahead(9), 0, accuracy: 1e-9)
        XCTAssertEqual(ahead(5.99), ahead(6.01), accuracy: 0.01)
    }

    func testATimeZoneOffTheHour() {
        let kolkata = TimeZone(identifier: "Asia/Kolkata")!
        XCTAssertEqual(offset(at: time(15, zone: kolkata), zone: kolkata), 1.2, accuracy: 1e-9)
        XCTAssertEqual(offset(at: time(18, zone: kolkata), zone: kolkata), 0.8, accuracy: 1e-9)
    }

    /// The report itself: two days of a flat 10 °C forecast, corrected the way the app corrects it.
    func testTheHourlyForecastHasNoStep() {
        let start = time(0)
        var hourly = (0..<48).map {
            HourlyForecast(time: start.addingTimeInterval(Double($0) * 3600), temperature: 10, weatherCode: 1, isDay: true)
        }
        var daily = [DailyForecast(date: start, weatherCode: 1, high: 12, low: 8)]
        var current = CurrentConditions(time: start, temperature: 10, apparentTemperature: 10, humidity: 50,
                                        dewPoint: nil, weatherCode: 1, isDay: true, precipitation: 0, cloudCover: nil,
                                        pressure: nil, windSpeed: 5, windDirection: nil, windGust: nil,
                                        visibility: nil, uvIndex: nil)
        let targets = CorrectionTarget.allCases.filter(\.isHourly)
        BiasCorrection.apply(hourly: &hourly, daily: &daily, current: &current, issued: start, timeZone: newYork,
                             offsets: Dictionary(uniqueKeysWithValues: targets.map { ($0, 0.3) }),
                             todOffsets: Dictionary(uniqueKeysWithValues: targets.map { ($0, learned) }))
        for (before, after) in zip(hourly, hourly.dropFirst()) {
            XCTAssertLessThanOrEqual(abs(after.temperature - before.temperature), steepestPerHour + 1e-9, "\(after.time)")
        }
        XCTAssertEqual(hourly[15].temperature, 11.2, accuracy: 1e-9, "3 PM keeps all of what was learned")
        XCTAssertEqual(hourly[27].temperature, 9.2, accuracy: 1e-9, "and so does 3 AM the next day")
        XCTAssertEqual(current.temperature, hourly[0].temperature, accuracy: 1e-9, "the headline agrees with its hour")
    }
}
