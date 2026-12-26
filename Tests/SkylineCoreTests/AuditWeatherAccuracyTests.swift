import Foundation
import XCTest
@testable import SkylineCore

/// Audit items 4, 6, 7, 8 and 14: the observation badge caption, the station's other measurements on "now",
/// the gust clamp, the wind scale, humidity after a temperature shift, today's high once the peak has
/// passed, and a full "Reset Accuracy Data". Every place, station and reading here is made up.
final class AuditWeatherAccuracyTests: XCTestCase {
    /// 2026-10-11 13:00 UTC, 9 AM in New York.
    static let nineAM = Date(timeIntervalSince1970: 1_791_723_600)
    static let newYork = TimeZone(identifier: "America/New_York")!
    var now: Date { Self.nineAM }
    var midnight: Date { LocalDayAggregator.window(forDay: now, timeZone: Self.newYork).start }

    private func tempDir(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyline-audit-wa-\(name)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func hours(_ temps: [Double], from start: Date) -> [HourlyForecast] {
        temps.enumerated().map { index, temp in
            HourlyForecast(time: start.addingTimeInterval(Double(index) * 3600), temperature: temp,
                           apparentTemperature: temp - 1, weatherCode: 3, isDay: true, humidity: 70, dewPoint: temp - 5)
        }
    }

    private func current(_ temperature: Double, at time: Date) -> CurrentConditions {
        CurrentConditions(time: time, temperature: temperature, apparentTemperature: temperature - 1, humidity: 50,
                          dewPoint: temperature - 2, weatherCode: 3, isDay: true, precipitation: 0, cloudCover: 50,
                          pressure: 1015, windSpeed: 10, windDirection: 180, windGust: 14, visibility: 10_000, uvIndex: 2)
    }

    private func station(siting: Bool = true, id: String = "KXXX") -> OfficialStation {
        OfficialStation(id: id, name: "Test Field", sitingOK: siting)
    }

    // MARK: Item 6 — badge caption

    func testBadgeCaptionReadsStationAndAge() {
        let badge = OfficialObservationBadge(observedAtStation: "kxxx", stationName: "Test Field",
                                             observedTemperatureC: 11.5,
                                             observedAt: now.addingTimeInterval(-12 * 60), anchorShiftC: -0.4)
        XCTAssertEqual(badge.caption(at: now), "Observed at KXXX, \(DataAge.relative(12 * 60))")
        let spoken = badge.accessibilityText(at: now) ?? ""
        XCTAssertTrue(spoken.contains("K X X X"), spoken)
        XCTAssertTrue(spoken.contains("Test Field"), spoken)
        XCTAssertTrue(spoken.contains("12 minutes ago"), spoken)
        // A reading from hours ago no longer describes "now".
        XCTAssertNil(badge.caption(at: now.addingTimeInterval(4 * 3600)))
        let empty = OfficialObservationBadge(observedAtStation: " ", stationName: nil, observedTemperatureC: 1,
                                             observedAt: now, anchorShiftC: 0)
        XCTAssertNil(empty.caption(at: now))
    }

    // MARK: Item 7 — the station reply, kept whole

    func testNWSReplyKeepsWindGustHumidityDewPointPressureAndVisibility() throws {
        let json = """
        {"features":[
          {"properties":{"timestamp":"2026-10-11T12:51:00+00:00",
            "temperature":{"unitCode":"wmoUnit:degC","value":20.0,"qualityControl":"V"},
            "dewpoint":{"unitCode":"wmoUnit:degC","value":10.0,"qualityControl":"V"},
            "relativeHumidity":{"unitCode":"wmoUnit:percent","value":53.0,"qualityControl":"V"},
            "windSpeed":{"unitCode":"wmoUnit:km_h-1","value":18.5,"qualityControl":"V"},
            "windGust":{"unitCode":"wmoUnit:km_h-1","value":30.0,"qualityControl":"V"},
            "windDirection":{"unitCode":"wmoUnit:degree_(angle)","value":270,"qualityControl":"V"},
            "seaLevelPressure":{"unitCode":"wmoUnit:Pa","value":101320,"qualityControl":"V"},
            "barometricPressure":{"unitCode":"wmoUnit:Pa","value":101000,"qualityControl":"V"},
            "visibility":{"unitCode":"wmoUnit:m","value":16090,"qualityControl":"V"}}},
          {"properties":{"timestamp":"2026-10-11T11:51:00+00:00",
            "temperature":{"unitCode":"wmoUnit:degC","value":19.0,"qualityControl":"V"},
            "windSpeed":{"unitCode":"wmoUnit:km_h-1","value":12.0,"qualityControl":"X"},
            "dewpoint":{"unitCode":"wmoUnit:degC","value":9.0,"qualityControl":"V"}}}
        ]}
        """
        let readings = try OfficialReadingDecoder.nwsReadings(Data(json.utf8))
        XCTAssertEqual(readings.count, 2)
        let newest = try XCTUnwrap(readings.last)
        XCTAssertEqual(newest.temperatureC, 20.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(newest.windKmh), 18.5, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(newest.windGustKmh), 30.0, accuracy: 0.06)
        XCTAssertEqual(newest.windDirection, 270)
        XCTAssertEqual(try XCTUnwrap(newest.dewPointC), 10.0, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(newest.humidity), 53.0, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(newest.pressureHPa), 1013.2, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(newest.altimeterHPa), 1010.0, accuracy: 0.06)
        XCTAssertNotNil(newest.visibilityM)
        // Quality control threw the earlier wind out; the rest of that reading stays.
        let earlier = readings[0]
        XCTAssertNil(earlier.windKmh)
        XCTAssertEqual(try XCTUnwrap(earlier.dewPointC), 9.0, accuracy: 0.06)
        // Saved readings round-trip with the new fields.
        let data = try JSONEncoder().encode(readings)
        XCTAssertEqual(try JSONDecoder().decode([OfficialReading].self, from: data), readings)
        // A saved reading with only a temperature decodes with the other fields nil.
        let old = #"{"t":700000000,"c":5}"#
        let legacy = try JSONDecoder().decode(OfficialReading.self, from: Data(old.utf8))
        XCTAssertNil(legacy.windKmh)
        XCTAssertNil(legacy.pressureHPa)
    }

    func testObservedConditionsMoveNowToTheStationAndLeaveStaleReadingsAlone() throws {
        var hourly = hours((0..<24).map { 15 + Double($0) * 0.2 }, from: midnight)
        for index in hourly.indices {
            hourly[index].windSpeed = 10
            hourly[index].windGust = 14
            hourly[index].pressure = 1015
            // A flat dew point, so carrying the 20-minute-old reading forward adds nothing.
            hourly[index].dewPoint = 10
        }
        let fresh = OfficialReading(time: now.addingTimeInterval(-20 * 60), temperatureC: 16, windKmh: 22,
                                    windGustKmh: 18, windDirection: 300, humidity: 60, dewPointC: 9,
                                    pressureHPa: 1009, visibilityM: 8000)
        var shown = current(16.8, at: now)
        // The headline's dew point is the hourly forecast's, as the report builds it.
        shown.dewPoint = 10
        let obs = OfficialObservations(stationID: "KXXX", readings: [fresh], fetchedAt: now)
        let applied = ObservedConditions.apply(to: &shown, observations: obs, station: station(), hourly: hourly, now: now)
        XCTAssertNotNil(applied)
        XCTAssertEqual(try XCTUnwrap(shown.windSpeed), 22, accuracy: 1e-9)
        // The station's gust (18) was below its wind (22): shown gust is never below the shown wind.
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(shown.windGust), try XCTUnwrap(shown.windSpeed))
        XCTAssertEqual(shown.windDirection, 300)
        XCTAssertEqual(try XCTUnwrap(shown.dewPoint), 9, accuracy: 1e-9)
        let expectedHumidity = try XCTUnwrap(Humidity.relative(temperatureC: shown.temperature, dewPointC: 9))
        XCTAssertEqual(try XCTUnwrap(shown.humidity), expectedHumidity, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(shown.pressure), 1009, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(shown.visibility), 8000, accuracy: 1e-9)

        // Older than 90 minutes: nothing moves.
        let stale = OfficialReading(time: now.addingTimeInterval(-95 * 60), temperatureC: 16, windKmh: 22, dewPointC: 9)
        var untouched = current(16.8, at: now)
        let before = untouched
        let staleObs = OfficialObservations(stationID: "KXXX", readings: [stale], fetchedAt: now)
        XCTAssertNil(ObservedConditions.apply(to: &untouched, observations: staleObs, station: station(), hourly: hourly, now: now))
        XCTAssertEqual(untouched, before)

        // Another station, or one that fails siting, moves nothing.
        var other = current(16.8, at: now)
        let otherObs = OfficialObservations(stationID: "KJFK", readings: [fresh], fetchedAt: now)
        XCTAssertNil(ObservedConditions.apply(to: &other, observations: otherObs, station: station(), hourly: hourly, now: now))
        XCTAssertEqual(other, before)
        var badSiting = current(16.8, at: now)
        XCTAssertNil(ObservedConditions.apply(to: &badSiting, observations: obs, station: station(siting: false), hourly: hourly, now: now))
        XCTAssertEqual(badSiting, before)
    }

    func testPastHoursOfTodayTakeTheStationsTemperature() {
        let hourly = hours((0..<24).map { 10 + Double($0) }, from: midnight)
        // Readings on the hour from midnight through 8 AM, and one at 9 AM.
        let readings: [OfficialReading] = (0...9).map {
            OfficialReading(time: midnight.addingTimeInterval(Double($0) * 3600), temperatureC: 5 + Double($0))
        }
        let past = ObservedConditions.pastTemperatures(readings: readings, hourly: hourly, now: now, timeZone: Self.newYork)
        XCTAssertFalse(past.isEmpty)
        for value in past {
            XCTAssertLessThanOrEqual(value.time, now)
            let hourIndex = Int(value.time.timeIntervalSince(midnight) / 3600)
            XCTAssertEqual(value.value, 5 + Double(hourIndex), accuracy: 1e-9)
        }
        XCTAssertTrue(past.allSatisfy { $0.time >= midnight })
    }

    // MARK: Item 8 — gust clamp and wind scale

    func testGustIsNeverShownBelowTheWind() {
        XCTAssertEqual(ForecastBlender.gustAtLeastWind(15, wind: 18), 18)
        XCTAssertEqual(ForecastBlender.gustAtLeastWind(25, wind: 18), 25)
        XCTAssertEqual(ForecastBlender.gustAtLeastWind(15, wind: nil), 15)
        XCTAssertNil(ForecastBlender.gustAtLeastWind(nil, wind: 18))
    }

    private func windRecords(days: Int, ratio: Double, end: Date) -> [VerifiedRecord] {
        var out: [VerifiedRecord] = []
        for day in 0..<days {
            for hour in stride(from: 0, to: 24, by: 2) {
                let valid = end.addingTimeInterval(-Double(day) * 86400 - Double(hour) * 3600)
                for lead in [2.0, 12.0, 30.0, 60.0] {
                    let forecast: Double = 20
                    let observed: Double = forecast * ratio
                    let record = ForecastRecord(loc: "test", issued: valid.addingTimeInterval(-lead * 3600), valid: valid,
                                                f: [VerificationSource.blend.rawValue: SourceValues(t: 10, w: forecast)])
                    out.append(VerifiedRecord(record, ObservedHour(t: 10, w: observed)))
                }
            }
        }
        return out
    }

    func testWindScaleLearnsASteadyBiasOnlyWhenHeldOutDaysSayItHelps() {
        let utc = TimeZone(identifier: "UTC")!
        // The station measures 20% more wind than the blend, every hour for 30 days.
        let biased = WindCorrection.assess(records: windRecords(days: 30, ratio: 1.2, end: midnight), timeZone: utc, now: now)
        XCTAssertTrue(biased.fitOK)
        XCTAssertGreaterThan(biased.gradedDays, WindCorrection.heldOutMinDays - 1)
        XCTAssertGreaterThan(biased.gain, WindCorrection.onGainKmh)
        for bucket in LeadBucket.allCases {
            let f = biased.fit.factor(for: bucket)
            XCTAssertGreaterThan(f, 1.1, "\(bucket)")
            XCTAssertLessThanOrEqual(f, WindCorrection.factorRange.upperBound)
        }
        let on = WindCorrection.entry(key: "test", previous: nil, assessed: biased, day: "2026-10-11")
        XCTAssertEqual(on.phase, .on)
        // One day moves a factor by at most the step.
        for bucket in LeadBucket.allCases {
            XCTAssertLessThanOrEqual(on.factors.factor(for: bucket) - 1, WindCorrection.maxStepPerDay + 1e-9)
        }

        // No bias: the scale does not help and stays off.
        let unbiased = WindCorrection.assess(records: windRecords(days: 30, ratio: 1.0, end: midnight), timeZone: utc, now: now)
        XCTAssertLessThan(unbiased.gain, WindCorrection.onGainKmh)
        XCTAssertNotEqual(WindCorrection.entry(key: "test", previous: nil, assessed: unbiased, day: "2026-10-11").phase, .on)

        // Too little history: collecting.
        let few = WindCorrection.assess(records: windRecords(days: 3, ratio: 1.2, end: midnight), timeZone: utc, now: now)
        XCTAssertEqual(WindCorrection.entry(key: "test", previous: nil, assessed: few, day: "2026-10-11").phase, .collecting)

        // An extreme bias is held to the bound.
        let extreme = WindCorrection.assess(records: windRecords(days: 30, ratio: 2.0, end: midnight), timeZone: utc, now: now)
        for bucket in LeadBucket.allCases {
            XCTAssertLessThanOrEqual(extreme.fit.factor(for: bucket), WindCorrection.factorRange.upperBound + 1e-12)
        }
    }

    func testWindReplayScoresOnlyWithEarlierDays() {
        let utc = TimeZone(identifier: "UTC")!
        let records = windRecords(days: 30, ratio: 1.2, end: midnight)
        let summary = WindReplay.evaluate(records, timeZone: utc)
        XCTAssertEqual(summary.overall.pairs, records.count)
        XCTAssertGreaterThan(summary.overall.correctedPairs, 0)
        XCTAssertGreaterThan(summary.overall.gain, 0)
        XCTAssertEqual(summary.cities.count, 1)

        let early = WindReplay.evaluate(windRecords(days: 3, ratio: 1.2, end: midnight), timeZone: utc)
        XCTAssertEqual(early.overall.correctedPairs, 0)
        XCTAssertEqual(early.overall.gain, 0, accuracy: 1e-9)

        let unbiased = WindReplay.evaluate(windRecords(days: 30, ratio: 1.0, end: midnight), timeZone: utc)
        XCTAssertEqual(unbiased.overall.correctedPairs, 0)

        let since = midnight.addingTimeInterval(-5 * 86400)
        let window = WindReplay.evaluate(records, options: ForecastReplay.Options(scoreFrom: since), timeZone: utc)
        XCTAssertEqual(window.overall.pairs, records.filter { $0.r.valid >= since }.count)
        XCTAssertGreaterThan(window.overall.correctedPairs, 0)
        XCTAssertEqual(WindReplay.evaluate([], timeZone: utc).overall.pairs, 0)
    }

    func testWindScaleKeepsGustAtOrAboveWind() {
        var hourly = hours((0..<24).map { 10 + Double($0) * 0.1 }, from: midnight)
        for index in hourly.indices {
            hourly[index].windSpeed = 20
            hourly[index].windGust = 20
        }
        var daily: [DailyForecast] = [DailyForecast(date: midnight, weatherCode: 3, high: 20, low: 10)]
        daily[0].windSpeedMax = 20
        daily[0].windGustMax = 20
        let factors = WindCorrection.Factors([.h0to6: 1.2, .h6to24: 1.2, .day2: 1.2, .day3plus: 1.2])
        WindCorrection.apply(hourly: &hourly, daily: &daily, factors: factors, issued: now, timeZone: Self.newYork)
        for hour in hourly {
            XCTAssertGreaterThanOrEqual(hour.windGust ?? 0, hour.windSpeed ?? 0)
        }
        XCTAssertEqual(hourly[12].windSpeed ?? 0, 24, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(daily[0].windGustMax ?? 0, daily[0].windSpeedMax ?? 0)
    }

    // MARK: Item 14 — humidity and today's high

    func testHumidityFollowsATemperatureShiftWithTheDewPointHeld() throws {
        // 20 °C, dew point 10 °C: about 53%.
        let start = try XCTUnwrap(Humidity.relative(temperatureC: 20, dewPointC: 10))
        XCTAssertEqual(start, 52.5, accuracy: 1.0)
        let warmer = try XCTUnwrap(Humidity.rescaled(start, from: 20, to: 23))
        XCTAssertLessThan(warmer, start)
        XCTAssertEqual(warmer, try XCTUnwrap(Humidity.relative(temperatureC: 23, dewPointC: 10)), accuracy: 0.6)
        let cooler = try XCTUnwrap(Humidity.rescaled(start, from: 20, to: 5))
        XCTAssertEqual(cooler, 100, accuracy: 1e-9, "cooled to below the dew point reads saturated, never over 100")
        XCTAssertNil(Humidity.relative(temperatureC: .nan, dewPointC: 10))

        var hourly = hours([20, 21, 22], from: midnight)
        for index in hourly.indices { hourly[index].humidity = start }
        let before = hourly
        hourly[1].temperature += 3
        Humidity.reconcile(&hourly, before: before)
        XCTAssertEqual(hourly[0].humidity, start)
        XCTAssertEqual(hourly[2].humidity, start)
        XCTAssertEqual(try XCTUnwrap(hourly[1].humidity), warmer, accuracy: 0.6)
        XCTAssertEqual(hourly[1].dewPoint, before[1].dewPoint)
    }

    func testEveningHighIsTheMeasuredMaximumOnceThePeakHasPassed() {
        // 8 PM local.
        let evening = midnight.addingTimeInterval(20 * 3600)
        // Station readings every 30 minutes from midnight: peak 25 °C at 3 PM, 21 °C by 8 PM.
        var readings: [OfficialReading] = []
        var t = midnight
        while t <= evening {
            let h = t.timeIntervalSince(midnight) / 3600
            let temp: Double = h <= 15 ? 12 + 13 * (h / 15) : 25 - 4 * ((h - 15) / 5)
            readings.append(OfficialReading(time: t, temperatureC: temp))
            t = t.addingTimeInterval(1800)
        }
        let hourlyTemps: [Double] = (0..<24).map { h in
            let x = Double(h)
            return x <= 15 ? 13 + 15 * (x / 15) : 28 - 7 * ((x - 15) / 9)
        }
        let hourly = hours(hourlyTemps, from: midnight)
        var daily: [DailyForecast] = [DailyForecast(date: midnight, weatherCode: 3, high: 28, low: 11)]
        ObservationAnchor.applyObservedExtremes(daily: &daily, readings: readings, now: evening,
                                                timeZone: Self.newYork, hourly: hourly)
        XCTAssertEqual(daily[0].high, 25, accuracy: 0.3, "the evening high is what the station measured, not 28")

        // Without the hours, the high stays a floor (old behaviour).
        var floorOnly: [DailyForecast] = [DailyForecast(date: midnight, weatherCode: 3, high: 28, low: 11)]
        ObservationAnchor.applyObservedExtremes(daily: &floorOnly, readings: readings, now: evening, timeZone: Self.newYork)
        XCTAssertEqual(floorOnly[0].high, 28, accuracy: 1e-9)

        // Morning: the peak is still ahead, so a higher forecast high stays.
        let morning = now
        var morningDaily: [DailyForecast] = [DailyForecast(date: midnight, weatherCode: 3, high: 28, low: 11)]
        ObservationAnchor.applyObservedExtremes(daily: &morningDaily, readings: readings.filter { $0.time <= morning },
                                                now: morning, timeZone: Self.newYork, hourly: hourly)
        XCTAssertEqual(morningDaily[0].high, 28, accuracy: 1e-9)

        // A hole in the readings hides a possible peak: the high stays a floor.
        let gappy = readings.filter { reading in
            let h = reading.time.timeIntervalSince(midnight) / 3600
            return h < 13 || h > 16.5
        }
        var gappyDaily: [DailyForecast] = [DailyForecast(date: midnight, weatherCode: 3, high: 28, low: 11)]
        ObservationAnchor.applyObservedExtremes(daily: &gappyDaily, readings: gappy, now: evening,
                                                timeZone: Self.newYork, hourly: hourly)
        XCTAssertEqual(gappyDaily[0].high, 28, accuracy: 1e-9)
    }

    // MARK: Item 2 — first forecast after launch

    func testRelaunchReadsSavedStationBeforeHistoryLoads() async throws {
        let dir = tempDir("launch-station")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = now
        let first = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock })
        await first.prepare()
        let good = station()
        let unsuitable = OfficialStation(id: "KJFK", name: "Other Test Field", feed: .metarReport, sitingOK: false)
        await first.noteAnchorStation(good, key: "city-a")
        await first.noteAnchorStation(unsuitable, key: "city-b")

        let relaunched = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock })
        await relaunched.prepare()
        let a = await relaunched.officialStationIfKnown(for: "city-a", cityElevationM: nil)
        let b = await relaunched.officialStationIfKnown(for: "city-b", cityElevationM: nil)
        let loaded = await relaunched.isLoaded
        XCTAssertFalse(loaded)
        XCTAssertEqual(a, good)
        XCTAssertEqual(b, unsuitable)

        await relaunched.reset()
        let afterReset = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock })
        await afterReset.prepare()
        let cleared = await afterReset.officialStationIfKnown(for: "city-a", cityElevationM: nil)
        XCTAssertNil(cleared)
    }

    func testRelaunchReadsSavedReadingsWithoutNetworkAndDropsExpiredOnes() async throws {
        let dir = tempDir("launch-readings")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = now
        let fresh = OfficialReading(time: clock.addingTimeInterval(-12 * 60), temperatureC: 18, windKmh: 12)
        let expired = OfficialReading(time: clock.addingTimeInterval(-31 * 3600), temperatureC: 10)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let readings = try JSONSerialization.jsonObject(with: encoder.encode([expired, fresh]))
        let file: [String: Any] = [
            "version": 1,
            "cities": ["city-a": ["s": "KXXX", "f": clock.timeIntervalSince1970, "r": readings]]
        ]
        let url = dir.appendingPathComponent(OfficialObservationFeed.fileName)
        try JSONSerialization.data(withJSONObject: file).write(to: url)

        let feed = OfficialObservationFeed(now: { clock }, isEnabled: { true }, fetches: { true }, directory: dir)
        let restored = await feed.observations(key: "city-a", station: station(), timeZone: Self.newYork,
                                               client: MockHTTPClient(), allowNetwork: false)
        XCTAssertEqual(restored?.readings, [fresh])
        if case .success(let reading) = ObservationAnchor.usableReading(restored, station: station(), now: clock) {
            XCTAssertEqual(reading, fresh)
        } else {
            XCTFail("a fresh saved reading should anchor the launch forecast")
        }
        if case .failure(.stale) = ObservationAnchor.usableReading(restored, station: station(),
                                                                   now: clock.addingTimeInterval(2 * 3600)) {
        } else {
            XCTFail("a saved reading older than 90 minutes must not anchor now")
        }
        let other = await feed.observations(key: "city-a", station: station(id: "KJFK"), timeZone: Self.newYork,
                                            client: MockHTTPClient(), allowNetwork: false)
        XCTAssertNil(other)

        let relaunched = OfficialObservationFeed(now: { clock }, isEnabled: { true }, fetches: { false }, directory: dir)
        await relaunched.reset()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let afterReset = OfficialObservationFeed(now: { clock }, isEnabled: { true }, fetches: { false }, directory: dir)
        let cleared = await afterReset.snapshot("city-a")
        XCTAssertNil(cleared)
    }

    // MARK: Item 4 — full reset

    func testResetClearsDecayStoreReadingsAndShadowLogs() async throws {
        let dir = tempDir("stores")
        defer { try? FileManager.default.removeItem(at: dir) }
        let decay = ObservationAnchorDecayStore(directory: dir)
        await decay.seed(bands: [], key: "test")
        let feed = OfficialObservationFeed(fetches: { false }, directory: dir)
        await feed.seed(OfficialObservations(stationID: "KXXX", readings: [OfficialReading(time: now, temperatureC: 10)],
                                             fetchedAt: now), key: "test")
        for name in [ObservationAnchorDecayStore.fileName, OfficialObservationFeed.fileName,
                     NearbyStationShadow.file, ShadowRain.nbmFile, ShadowRain.radarFile] {
            try Data("{}".utf8).write(to: dir.appendingPathComponent(name))
        }
        let nearby = NearbyStationShadowLogger(directory: dir, fetches: { false })
        let rain = ShadowRainLogger(directory: dir, fetches: { false })
        await decay.reset()
        await feed.reset()
        await nearby.reset()
        await rain.reset()
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        for name in [ObservationAnchorDecayStore.fileName, OfficialObservationFeed.fileName,
                     NearbyStationShadow.file, ShadowRain.nbmFile, ShadowRain.radarFile] {
            XCTAssertFalse(left.contains(name), "\(name) survived the reset: \(left)")
        }
    }

    func testLocalAndSyncedResetsClearTheSameDisplayStores() async throws {
        for synced in [false, true] {
            let dir = tempDir(synced ? "synced" : "local")
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = now
            let verifier = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock })
            let decay = ObservationAnchorDecayStore(directory: dir)
            let feed = OfficialObservationFeed(fetches: { false }, directory: dir)
            let nearby = NearbyStationShadowLogger(directory: dir, fetches: { false })
            let rain = ShadowRainLogger(directory: dir, fetches: { false })
            let service = WeatherService(client: MockHTTPClient(), cache: ResponseCache(directory: nil),
                                         verifier: verifier, observationFeed: feed, anchorDecay: decay,
                                         nearbyStations: nearby, shadowRain: rain)
            for name in [ObservationAnchorDecayStore.fileName, OfficialObservationFeed.fileName,
                         NearbyStationShadow.file, ShadowRain.nbmFile, ShadowRain.radarFile,
                         WindCorrectionFile.fileName, AppliedTemperatureWeightStore.fileName] {
                try Data("{}".utf8).write(to: dir.appendingPathComponent(name))
            }
            if synced {
                await verifier.absorb(AccuracyFile(reset: AccuracyReset(generation: 1, at: clock)))
            } else {
                await service.resetAccuracyData()
            }
            let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            for name in [ObservationAnchorDecayStore.fileName, OfficialObservationFeed.fileName,
                         NearbyStationShadow.file, ShadowRain.nbmFile, ShadowRain.radarFile,
                         WindCorrectionFile.fileName, AppliedTemperatureWeightStore.fileName] {
                XCTAssertFalse(left.contains(name), "\(synced ? "synced" : "local") reset left \(name): \(left)")
            }
        }
    }
}
