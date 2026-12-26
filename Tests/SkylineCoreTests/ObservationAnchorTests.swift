import Foundation
import XCTest
@testable import SkylineCore

/// T1 and T3 of the temperature review: the displayed hours, "now" and today's row follow the official
/// station, and nothing that is measured does. Every place and reading here is made up.
final class ObservationAnchorTests: XCTestCase {
    /// 2026-10-11 13:00 UTC, 9 AM in New York.
    static let nineAM = Date(timeIntervalSince1970: 1_791_723_600)
    static let newYork = TimeZone(identifier: "America/New_York")!
    var now: Date { Self.nineAM }

    /// Hours from local midnight on, an hour apart: `temps[0]` is at 00:00.
    private func hours(_ temps: [Double], from start: Date, code: Int = 3) -> [HourlyForecast] {
        temps.enumerated().map { index, temp in
            HourlyForecast(time: start.addingTimeInterval(Double(index) * 3600), temperature: temp,
                           apparentTemperature: temp - 1, weatherCode: code, isDay: true, dewPoint: temp - 2)
        }
    }

    private func current(_ temperature: Double, at time: Date) -> CurrentConditions {
        CurrentConditions(time: time, temperature: temperature, apparentTemperature: temperature - 1, humidity: 50,
                          dewPoint: temperature - 2, weatherCode: 3, isDay: true, precipitation: 0, cloudCover: 50,
                          pressure: 1015, windSpeed: 5, windDirection: 180, windGust: 9, visibility: 10_000, uvIndex: 2)
    }

    private var midnight: Date { LocalDayAggregator.window(forDay: now, timeZone: Self.newYork).start }

    private func day(_ offset: Int, high: Double, low: Double, code: Int = 3) -> DailyForecast {
        DailyForecast(date: midnight.addingTimeInterval(Double(offset) * 86400), weatherCode: code, high: high, low: low)
    }

    private func station(siting: Bool = true, id: String = "KXXX") -> OfficialStation {
        OfficialStation(id: id, name: "Test Field", sitingOK: siting)
    }

    // MARK: Weight

    func testTheWeightDecaysWithLeadAndStopsAtTheHorizon() {
        let standard = ObservationAnchor.Parameters.standard
        XCTAssertEqual(standard.decayHours, 6.0)
        XCTAssertEqual(standard.maxLeadHours, 12.0)
        XCTAssertEqual(ObservationAnchor.weight(leadHours: 0), 1.0)
        XCTAssertEqual(ObservationAnchor.weight(leadHours: -0.5), 1.0, "the hour under way")
        XCTAssertEqual(ObservationAnchor.weight(leadHours: -1), 0.0, "an hour that has ended")
        XCTAssertEqual(ObservationAnchor.weight(leadHours: 6), exp(-1.0), accuracy: 1e-12)
        XCTAssertEqual(ObservationAnchor.weight(leadHours: 12), exp(-2.0), accuracy: 1e-12)
        XCTAssertEqual(ObservationAnchor.weight(leadHours: 12.01), 0.0)
        let short = ObservationAnchor.Parameters(decayHours: 3, maxLeadHours: 6)
        XCTAssertEqual(ObservationAnchor.weight(leadHours: 3, parameters: short), exp(-1.0), accuracy: 1e-12)
        XCTAssertEqual(ObservationAnchor.weight(leadHours: 7, parameters: short), 0.0)
        XCTAssertEqual(ObservationAnchor.maxReadingAge, 90 * 60)
        XCTAssertEqual(ObservationAnchor.maxAdjustmentC, 3.0)
    }

    // MARK: Guardrails

    func testAReadingMustBeFreshFromTheCitysOwnWellSitedStation() {
        func observations(_ minutesAgo: [Double], station id: String = "KXXX") -> OfficialObservations {
            let readings: [OfficialReading] = minutesAgo.map {
                OfficialReading(time: now.addingTimeInterval(-$0 * 60), temperatureC: 10 + $0 / 100)
            }
            return OfficialObservations(stationID: id, readings: readings, fetchedAt: now)
        }
        // The newest reading is the one used.
        let fresh = ObservationAnchor.usableReading(observations([200, 45, 12]), station: station(), now: now)
        XCTAssertEqual(try? fresh.get().time, now.addingTimeInterval(-12 * 60))
        // 90 minutes is the limit.
        let atLimit = ObservationAnchor.usableReading(observations([90]), station: station(), now: now)
        XCTAssertNotNil(try? atLimit.get())
        let stale = ObservationAnchor.usableReading(observations([91]), station: station(), now: now)
        XCTAssertEqual(stale, .failure(.stale))
        // Siting, station, and nothing at all.
        let badSiting = ObservationAnchor.usableReading(observations([5]), station: station(siting: false), now: now)
        XCTAssertEqual(badSiting, .failure(.sitingFailed))
        let other = ObservationAnchor.usableReading(observations([5], station: "KLGA"), station: station(), now: now)
        XCTAssertEqual(other, .failure(.stationMismatch))
        let sameInLowerCase = ObservationAnchor.usableReading(observations([5], station: "kxxx"), station: station(), now: now)
        XCTAssertNotNil(try? sameInLowerCase.get())
        XCTAssertEqual(ObservationAnchor.usableReading(observations([5]), station: nil, now: now), .failure(.noStation))
        XCTAssertEqual(ObservationAnchor.usableReading(nil, station: station(), now: now), .failure(.noReadings))
        XCTAssertEqual(ObservationAnchor.usableReading(observations([]), station: station(), now: now), .failure(.noReadings))
        // A reading stamped well ahead of the clock is not the latest, and a broken sensor is no reading.
        let ahead = ObservationAnchor.usableReading(observations([-30, 20]), station: station(), now: now)
        XCTAssertEqual(try? ahead.get().time, now.addingTimeInterval(-20 * 60))
        let broken = OfficialObservations(stationID: "KXXX", readings: [OfficialReading(time: now, temperatureC: 999)], fetchedAt: now)
        XCTAssertEqual(ObservationAnchor.usableReading(broken, station: station(), now: now), .failure(.noReadings))
    }

    // MARK: T1 on the hours

    /// The forecast runs 10 °C above the station. Only 3 °C comes off, fading with lead, and nothing past 12 hours.
    func testAnAnchorOfTenIsHeldToThreeAndFades() throws {
        let temps: [Double] = (0..<48).map { 20 + Double($0) * 0.25 }
        var hourly = hours(temps, from: midnight)
        let before = hourly
        var daily: [DailyForecast] = [day(0, high: 26, low: 20), day(1, high: 32, low: 26)]
        let obsTime = now.addingTimeInterval(-30 * 60)
        let atReading = try XCTUnwrap(ForecastBlender.temperature(at: obsTime, hourly: hourly)?.temperature)
        let reading = OfficialReading(time: obsTime, temperatureC: atReading - 10)
        let applied = try XCTUnwrap(ObservationAnchor.apply(hourly: &hourly, daily: &daily, current: current(22, at: now),
                                                            reading: reading, now: now, timeZone: Self.newYork))
        XCTAssertEqual(applied.rawAnchorC, 10, accuracy: 1e-9)
        XCTAssertEqual(applied.anchorC, 3, accuracy: 1e-12)
        let displayedNow = try XCTUnwrap(ForecastBlender.temperature(at: now, hourly: before)?.temperature)
        XCTAssertEqual(applied.headlineC, displayedNow - 3, accuracy: 1e-9)
        for (was, shown) in zip(before, hourly) {
            let lead = was.time.timeIntervalSince(now) / 3600
            let expected: Double = (lead > -1 && lead <= 12) ? 3 * exp(-max(0, lead) / 6) : 0
            XCTAssertEqual(was.temperature - shown.temperature, expected, accuracy: 1e-9, "lead \(lead)")
            XCTAssertLessThanOrEqual(abs(was.temperature - shown.temperature), 3 + 1e-9)
            // Feels-like moves with the temperature, and the dew point is never above it.
            XCTAssertEqual((was.apparentTemperature ?? 0) - (shown.apparentTemperature ?? 0), expected, accuracy: 1e-9)
            XCTAssertLessThanOrEqual(shown.dewPoint ?? -.infinity, shown.temperature)
        }
        // Hours already over, and hours more than 12 ahead, are as they were.
        XCTAssertEqual(Array(hourly.prefix(9)), Array(before.prefix(9)))
        XCTAssertEqual(Array(hourly.suffix(26)), Array(before.suffix(26)))
    }

    func testAColdForecastIsRaisedByNoMoreThanThree() throws {
        var hourly = hours([Double](repeating: 10, count: 30), from: midnight)
        var daily: [DailyForecast] = [day(0, high: 10, low: 10)]
        let reading = OfficialReading(time: now.addingTimeInterval(-600), temperatureC: 20)
        let applied = try XCTUnwrap(ObservationAnchor.apply(hourly: &hourly, daily: &daily, current: current(10, at: now),
                                                            reading: reading, now: now, timeZone: Self.newYork))
        XCTAssertEqual(applied.rawAnchorC, -10, accuracy: 1e-9)
        XCTAssertEqual(applied.anchorC, -3, accuracy: 1e-12)
        XCTAssertEqual(hourly.map(\.temperature).max() ?? 0, 13, accuracy: 1e-9)
        XCTAssertEqual(applied.headlineC, 13, accuracy: 1e-9)
    }

    /// Inside the cap the headline is the reading plus the forecast's own change since it.
    func testTheHeadlineIsTheReadingPlusTheForecastsOwnChange() throws {
        let temps: [Double] = (0..<30).map { 8 + Double($0) * 0.5 }
        var hourly = hours(temps, from: midnight)
        let before = hourly
        var daily: [DailyForecast] = [day(0, high: 19.5, low: 8)]
        let obsTime = now.addingTimeInterval(-40 * 60)
        let reading = OfficialReading(time: obsTime, temperatureC: 11.0)
        var shown = current(99, at: now)
        let applied = try XCTUnwrap(ObservationAnchor.apply(hourly: &hourly, daily: &daily, current: shown,
                                                            reading: reading, now: now, timeZone: Self.newYork))
        let atReading = try XCTUnwrap(ForecastBlender.temperature(at: obsTime, hourly: before)?.temperature)
        let displayedNow = try XCTUnwrap(ForecastBlender.temperature(at: now, hourly: before)?.temperature)
        XCTAssertLessThan(abs(applied.rawAnchorC), 3)
        XCTAssertEqual(applied.anchorC, applied.rawAnchorC)
        XCTAssertEqual(applied.headlineC, 11.0 + (displayedNow - atReading), accuracy: 1e-9)
        // Written to the header: feels-like keeps its distance, the dew point stays at or below.
        shown.dewPoint = 50
        ObservationAnchor.applyHeadline(applied, to: &shown)
        XCTAssertEqual(shown.temperature, applied.headlineC)
        XCTAssertEqual(shown.apparentTemperature, applied.headlineC - 1, accuracy: 1e-9)
        XCTAssertEqual(shown.dewPoint, applied.headlineC)
    }

    func testACitysOwnDecayAndHorizonAreUsed() throws {
        var hourly = hours([Double](repeating: 15, count: 30), from: midnight)
        var daily: [DailyForecast] = []
        let reading = OfficialReading(time: now, temperatureC: 13)
        let short = ObservationAnchor.Parameters(decayHours: 3, maxLeadHours: 6)
        let applied = ObservationAnchor.apply(hourly: &hourly, daily: &daily, current: current(15, at: now), reading: reading,
                                              now: now, timeZone: Self.newYork, parameters: short)
        XCTAssertEqual(applied?.anchorC, 2)
        // 9 AM is index 9: lead 3 is index 12, lead 6 index 15, lead 7 index 16.
        XCTAssertEqual(hourly[12].temperature, 15 - 2 * exp(-1.0), accuracy: 1e-9)
        XCTAssertEqual(hourly[15].temperature, 15 - 2 * exp(-2.0), accuracy: 1e-9)
        XCTAssertEqual(hourly[16].temperature, 15)
    }

    func testNothingChangesWhenTheHoursDoNotReachTheReading() {
        var hourly = hours([10, 11, 12], from: now.addingTimeInterval(5 * 3600))
        let before = hourly
        var daily: [DailyForecast] = [day(0, high: 12, low: 10)]
        let reading = OfficialReading(time: now, temperatureC: 0)
        XCTAssertNil(ObservationAnchor.apply(hourly: &hourly, daily: &daily, current: current(10, at: now), reading: reading,
                                             now: now, timeZone: Self.newYork))
        XCTAssertEqual(hourly, before)
        XCTAssertEqual(daily, [day(0, high: 12, low: 10)])
        // A reading that agrees with the forecast changes nothing either, and still reports.
        var flat = hours([Double](repeating: 10, count: 24), from: midnight)
        let same = ObservationAnchor.apply(hourly: &flat, daily: &daily, current: current(10, at: now),
                                           reading: OfficialReading(time: now, temperatureC: 10), now: now, timeZone: Self.newYork)
        XCTAssertEqual(same?.anchorC, 0)
        XCTAssertEqual(flat, hours([Double](repeating: 10, count: 24), from: midnight))
    }

    // MARK: T1 knock-ons

    func testRainOrSnowIsDecidedAgainAtTheNewTemperature() {
        // Snow at 2 °C, and the station says it is 3 °C warmer: rain.
        var warming = hours([Double](repeating: 2, count: 24), from: midnight, code: 71)
        var daily: [DailyForecast] = [day(0, high: 2, low: 2, code: 71)]
        ObservationAnchor.apply(hourly: &warming, daily: &daily, current: current(2, at: now),
                                reading: OfficialReading(time: now, temperatureC: 5), now: now, timeZone: Self.newYork)
        XCTAssertEqual(warming[9].weatherCode, 61, "5 °C is too warm for snow")
        XCTAssertEqual(warming[8].weatherCode, 71, "an hour that has ended is left alone")
        XCTAssertEqual(daily[0].weatherCode, 61, "the day's mean went above the snow line too")
        // Rain at 4 °C with nearly all of it falling as snow, and the station says 3 °C colder: snow.
        var cooling = hours([Double](repeating: 4, count: 24), from: midnight, code: 61)
        for index in cooling.indices {
            cooling[index].precipitation = 1.0
            cooling[index].snowfall = 1.0
        }
        var none: [DailyForecast] = []
        ObservationAnchor.apply(hourly: &cooling, daily: &none, current: current(4, at: now),
                                reading: OfficialReading(time: now, temperatureC: 1), now: now, timeZone: Self.newYork)
        XCTAssertEqual(cooling[9].weatherCode, 71)
        // A dry hour keeps its sky.
        var dry = hours([Double](repeating: 2, count: 24), from: midnight, code: 2)
        ObservationAnchor.apply(hourly: &dry, daily: &none, current: current(2, at: now),
                                reading: OfficialReading(time: now, temperatureC: 5), now: now, timeZone: Self.newYork)
        XCTAssertEqual(Set(dry.map(\.weatherCode)), [2])
    }

    /// Today's row moves by what its hourly maximum and minimum moved, and tomorrow's too where the anchor reaches.
    func testTheDaysFollowTheirHours() {
        // A peak of 20 at 3 PM, six hours ahead, and a station 3 °C below the forecast now.
        var temps = [Double](repeating: 10, count: 48)
        temps[15] = 20
        var hourly = hours(temps, from: midnight)
        var daily: [DailyForecast] = [day(0, high: 20.4, low: 9.5), day(1, high: 14, low: 8)]
        ObservationAnchor.apply(hourly: &hourly, daily: &daily, current: current(10, at: now),
                                reading: OfficialReading(time: now, temperatureC: 7), now: now, timeZone: Self.newYork)
        let peakShift: Double = 3 * exp(-1.0)
        XCTAssertEqual(hourly[15].temperature, 20 - peakShift, accuracy: 1e-9)
        XCTAssertEqual(daily[0].high, 20.4 - peakShift, accuracy: 1e-9, "the high keeps its gap to the curve")
        // The coldest hour is now the one under way, 3 below where it was.
        XCTAssertEqual(daily[0].low, 9.5 - 3, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(daily[0].high, daily[0].low)
        XCTAssertEqual(daily[1], day(1, high: 14, low: 8), "tomorrow's hours are past the horizon")

        // A peak that has passed is not un-forecast: the high stays, only the hours ahead move.
        var passed = [Double](repeating: 10, count: 48)
        passed[7] = 20
        var later = hours(passed, from: midnight)
        var rows: [DailyForecast] = [day(0, high: 20, low: 10)]
        ObservationAnchor.apply(hourly: &later, daily: &rows, current: current(10, at: now),
                                reading: OfficialReading(time: now, temperatureC: 7), now: now, timeZone: Self.newYork)
        XCTAssertEqual(rows[0].high, 20)
        XCTAssertEqual(rows[0].low, 7, accuracy: 1e-9)

        // Late evening: the anchor reaches into tomorrow, whose row follows.
        let evening = midnight.addingTimeInterval(22 * 3600)
        var night = hours([Double](repeating: 10, count: 48), from: midnight)
        var both: [DailyForecast] = [day(0, high: 10, low: 10), day(1, high: 10, low: 10)]
        ObservationAnchor.apply(hourly: &night, daily: &both, current: current(10, at: evening),
                                reading: OfficialReading(time: evening, temperatureC: 12), now: evening, timeZone: Self.newYork)
        XCTAssertEqual(both[0].high, 12, accuracy: 1e-9)
        XCTAssertEqual(both[1].high, 10 + 2 * exp(-2.0 / 6), accuracy: 1e-9, "midnight is two hours ahead")
        XCTAssertEqual(both[1].low, 10, accuracy: 1e-9, "tomorrow afternoon is past the horizon")
        for row in both { XCTAssertGreaterThanOrEqual(row.high, row.low) }
    }

    // MARK: T3

    private func readings(_ pairs: [(hour: Double, temp: Double)], from start: Date) -> [OfficialReading] {
        pairs.map { OfficialReading(time: start.addingTimeInterval($0.hour * 3600), temperatureC: $0.temp) }
    }

    func testMorningTheLowIsCappedAndTheHighIsLeft() {
        var daily: [DailyForecast] = [day(0, high: 15, low: 6), day(1, high: 14, low: 7)]
        let observed = readings([(0.5, 7), (3, 5.5), (6, 5), (8.5, 8)], from: midnight)
        let changed = ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observed, now: now, timeZone: Self.newYork)
        XCTAssertTrue(changed)
        XCTAssertEqual(daily[0].high, 15, "8 so far is no reason to lower a high still ahead")
        XCTAssertEqual(daily[0].low, 5, "it has already been colder than the forecast low")
        XCTAssertEqual(daily[1], day(1, high: 14, low: 7))
    }

    func testAfternoonTheHighIsRaisedToWhatWasMeasured() {
        let afternoon = midnight.addingTimeInterval(16 * 3600)
        var daily: [DailyForecast] = [day(0, high: 15, low: 6)]
        let observed = readings([(5, 7), (13, 16.5), (14, 17.2), (15.5, 16)], from: midnight)
        XCTAssertTrue(ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observed, now: afternoon, timeZone: Self.newYork))
        XCTAssertEqual(daily[0].high, 17.2)
        XCTAssertEqual(daily[0].low, 6, "7 was the coldest so far and the low is below it")
    }

    func testLateEveningBothEndsHoldWhatWasMeasured() {
        let evening = midnight.addingTimeInterval(23.5 * 3600)
        var daily: [DailyForecast] = [day(0, high: 16, low: 6)]
        let observed = readings([(6, 4), (14, 17), (23, 9)], from: midnight)
        XCTAssertTrue(ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observed, now: evening, timeZone: Self.newYork))
        XCTAssertEqual(daily[0].high, 17)
        XCTAssertEqual(daily[0].low, 4)
    }

    /// The day's minimum is often still ahead, so a low below everything measured so far is never raised.
    func testTheLowIsOnlyEverACeiling() {
        for hour in [1.0, 9, 15, 20, 23.9] {
            let clock = midnight.addingTimeInterval(hour * 3600)
            var daily: [DailyForecast] = [day(0, high: 12, low: 2)]
            let observed = readings([(0.2, 8), (hour - 0.1, 9)], from: midnight)
            ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observed, now: clock, timeZone: Self.newYork)
            XCTAssertEqual(daily[0].low, 2, "at \(hour) h the coldest reading is 8 and the forecast low of 2 stands")
            XCTAssertEqual(daily[0].high, 12)
        }
        // And the high is only ever a floor.
        var warm: [DailyForecast] = [day(0, high: 30, low: 2)]
        XCTAssertFalse(ObservationAnchor.applyObservedExtremes(daily: &warm, readings: readings([(5, 10)], from: midnight),
                                                               now: now, timeZone: Self.newYork))
        XCTAssertEqual(warm, [day(0, high: 30, low: 2)])
    }

    func testOnlyTodaysReadingsCountInTheCitysOwnZone() throws {
        // Half past midnight in Los Angeles. Yesterday evening was hot there; today has one reading.
        let la = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let laMidnight = LocalDayAggregator.window(forDay: now.addingTimeInterval(86400), timeZone: la).start
        let clock = laMidnight.addingTimeInterval(30 * 60)
        let observed: [OfficialReading] = [
            OfficialReading(time: laMidnight.addingTimeInterval(-10 * 60), temperatureC: 31),
            OfficialReading(time: laMidnight.addingTimeInterval(-1), temperatureC: 30),
            OfficialReading(time: laMidnight, temperatureC: 19),
            OfficialReading(time: laMidnight.addingTimeInterval(20 * 60), temperatureC: 18),
            OfficialReading(time: clock.addingTimeInterval(3600), temperatureC: 40),
        ]
        let extremes = try XCTUnwrap(ObservationAnchor.observedExtremes(observed, now: clock, timeZone: la))
        XCTAssertEqual(extremes.high, 19, "midnight itself is today; a minute earlier is yesterday")
        XCTAssertEqual(extremes.low, 18)
        var daily: [DailyForecast] = [
            DailyForecast(date: laMidnight.addingTimeInterval(-86400), weatherCode: 3, high: 28, low: 15),
            DailyForecast(date: laMidnight, weatherCode: 3, high: 17, low: 12),
        ]
        XCTAssertTrue(ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observed, now: clock, timeZone: la))
        XCTAssertEqual(daily[0].high, 28, "yesterday's row is not today's")
        XCTAssertEqual(daily[1].high, 19)
        XCTAssertEqual(daily[1].low, 12)

        // The same instant is already tomorrow in Auckland, where those readings are all one day.
        let auckland = try XCTUnwrap(TimeZone(identifier: "Pacific/Auckland"))
        let there = try XCTUnwrap(ObservationAnchor.observedExtremes(Array(observed.prefix(4)), now: clock, timeZone: auckland))
        XCTAssertEqual(there.high, 31)
        XCTAssertEqual(there.low, 18)

        // The 23-hour day: 1:30 standard and 3:30 daylight time are the same New York day.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.newYork
        let springForward = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 3, day: 14)))
        let short: [OfficialReading] = [
            OfficialReading(time: springForward.addingTimeInterval(-60), temperatureC: 20),
            OfficialReading(time: springForward.addingTimeInterval(1.5 * 3600), temperatureC: 3),
            OfficialReading(time: springForward.addingTimeInterval(2.5 * 3600), temperatureC: 4),
        ]
        let dst = try XCTUnwrap(ObservationAnchor.observedExtremes(short, now: springForward.addingTimeInterval(3 * 3600),
                                                                   timeZone: Self.newYork))
        XCTAssertEqual(dst.high, 4)
        XCTAssertEqual(dst.low, 3)
    }

    func testNothingToGoOnChangesNothing() {
        var daily: [DailyForecast] = [day(1, high: 14, low: 7)]
        let observed = readings([(5, 30)], from: midnight)
        XCTAssertFalse(ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observed, now: now, timeZone: Self.newYork),
                       "no row for today")
        XCTAssertEqual(daily, [day(1, high: 14, low: 7)])
        var today: [DailyForecast] = [day(0, high: 14, low: 7)]
        XCTAssertFalse(ObservationAnchor.applyObservedExtremes(daily: &today, readings: [], now: now, timeZone: Self.newYork))
        let yesterdayOnly = readings([(-3, 30)], from: midnight)
        XCTAssertFalse(ObservationAnchor.applyObservedExtremes(daily: &today, readings: yesterdayOnly, now: now, timeZone: Self.newYork))
        XCTAssertNil(ObservationAnchor.observedExtremes(yesterdayOnly, now: now, timeZone: Self.newYork))
        XCTAssertEqual(today, [day(0, high: 14, low: 7)])
    }

    /// Whatever the row and the readings, the high ends at or above the low, the high is never lowered and
    /// the low never raised.
    func testTheRowStaysInOrderForAnyReadings() {
        var seed: UInt64 = 0x5EED
        func next() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33) / Double(1 << 31)
        }
        for _ in 0..<300 {
            let low: Double = -10 + next() * 30
            let high: Double = low + next() * 15
            var daily: [DailyForecast] = [day(0, high: high, low: low)]
            let count = 1 + Int(next() * 6)
            let observed: [OfficialReading] = (0..<count).map { _ in
                OfficialReading(time: midnight.addingTimeInterval(next() * 9 * 3600), temperatureC: -15 + next() * 45)
            }
            ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observed, now: now, timeZone: Self.newYork)
            let temps = observed.map(\.temperatureC)
            XCTAssertGreaterThanOrEqual(daily[0].high, daily[0].low)
            XCTAssertEqual(daily[0].high, max(high, temps.max() ?? high))
            XCTAssertEqual(daily[0].low, min(low, temps.min() ?? low))
            XCTAssertGreaterThanOrEqual(daily[0].high, high)
            XCTAssertLessThanOrEqual(daily[0].low, low)
        }
    }

    // MARK: The badge

    func testTheBadgeIsOptionalOnAReportAndOldReportsStillDecode() throws {
        let place = WeatherLocation(name: "Testville", coordinate: Coordinate(latitude: 40, longitude: -75))
        var report = WeatherReport(location: place, fetchedAt: now, timeZoneIdentifier: "America/New_York",
                                   current: current(10, at: now), hourly: [], daily: [])
        XCTAssertNil(report.officialObservation)
        let encoder = JSONEncoder()
        let plain = try encoder.encode(report)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("officialObservation"),
                       "a report with no reading encodes as it always did")
        XCTAssertNil(try JSONDecoder().decode(WeatherReport.self, from: plain).officialObservation)
        let badge = OfficialObservationBadge(observedAtStation: "KXXX", stationName: "Test Field", observedTemperatureC: 11.5,
                                             observedAt: now.addingTimeInterval(-12 * 60), anchorShiftC: 1.2)
        report.officialObservation = badge
        XCTAssertEqual(try JSONDecoder().decode(WeatherReport.self, from: encoder.encode(report)).officialObservation, badge)
        XCTAssertEqual(badge.ageMinutes(at: now), 12)
        XCTAssertEqual(badge.ageMinutes(at: now.addingTimeInterval(-3600)), 0)
    }
}
