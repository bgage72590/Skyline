import XCTest
@testable import SkylineCore

/// Review-17 batch B: the headline uses the clock, header fields come from the blend,
/// corrected precipitation follows the new temperature, and a non-force load joins a
/// force fetch's cache instead of issuing a second Open-Meteo pair.
final class Review17CurrentTests: XCTestCase {
    private let fixtureTime = Date(timeIntervalSince1970: 1_791_725_400)
    private let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                      coordinate: Coordinate(latitude: 40.71, longitude: -74.01))

    // MARK: #6 headline clock

    func testHeadlineUsesIssuedNowForStalePair() async throws {
        let clock = TestClock(fixtureTime)
        let cache = ResponseCache(directory: nil, now: { clock.now })
        let svc = service(client: MockHTTPClient(), clock: clock, cache: cache, sourceFallback: false)
        let fresh = try await svc.report(for: nyc)
        clock.now = fixtureTime.addingTimeInterval(3 * 3600)
        let stale = try await svc.report(for: nyc, allowNetwork: false)

        XCTAssertEqual(stale.current.time, fresh.current.time, "current.time stays the Open-Meteo valid time")
        XCTAssertNotEqual(stale.current.time, clock.now)
        let atNow = try XCTUnwrap(ForecastBlender.temperature(at: clock.now, hourly: stale.hourly))
        let atValid = try XCTUnwrap(ForecastBlender.temperature(at: stale.current.time, hourly: stale.hourly))
        XCTAssertEqual(stale.current.temperature, atNow.temperature, accuracy: 1e-9)
        XCTAssertNotEqual(stale.current.temperature, atValid.temperature,
                          "a pair stored 3 h earlier must not headline the valid time")
        XCTAssertNotEqual(stale.hourly.map(\.temperature), fresh.hourly.map(\.temperature),
                          "lead weights move when the clock is ahead of the valid time")

        let snap = WidgetSnapshot(report: stale, locationName: nyc.name, units: .metric, now: clock.now)
        XCTAssertEqual(snap.temperature, stale.current.temperature)
    }

    func testFreshPairHeadlineUnchanged() async throws {
        let clock = TestClock(fixtureTime)
        let report = try await service(client: MockHTTPClient(), clock: clock).report(for: nyc)
        let om = try XCTUnwrap(OpenMeteoResponse.decode(Fixture.data("om_nyc")).currentConditions())
        XCTAssertEqual(report.current.time, om.time)
        XCTAssertEqual(clock.now, report.current.time, "fresh pair: clock and valid time are the same instant")
        let blended = try XCTUnwrap(ForecastBlender.temperature(at: report.current.time, hourly: report.hourly))
        XCTAssertEqual(report.current.temperature, blended.temperature, accuracy: 1e-9)
        let apparent = om.apparentTemperature + (blended.temperature - om.temperature)
        XCTAssertEqual(report.current.apparentTemperature, apparent, accuracy: 1e-9)
    }

    // MARK: #7 header fields

    func testHeaderFieldsMatchFirstHourlyRow() async throws {
        let ten = Date(timeIntervalSince1970: 10 * 3600)
        let eleven = ten.addingTimeInterval(3600)
        let hours = [
            hour(ten, wind: 10, gust: nil, direction: 40, humidity: 40, dew: 1, pressure: 1000, visibility: 10_000),
            hour(eleven, wind: 20, gust: 30, direction: 200, humidity: 80, dew: 7, pressure: nil, visibility: 20_000),
        ]
        let exact = try XCTUnwrap(ForecastBlender.blendedCurrent(at: ten, hourly: hours))
        XCTAssertEqual(exact.windSpeed ?? -1, 10, accuracy: 1e-9)
        XCTAssertEqual(exact.humidity ?? -1, 40, accuracy: 1e-9)
        XCTAssertEqual(exact.dewPoint ?? -1, 1, accuracy: 1e-9)
        XCTAssertEqual(exact.pressure ?? -1, 1000, accuracy: 1e-9)
        XCTAssertEqual(exact.visibility ?? -1, 10_000, accuracy: 1e-9)
        XCTAssertNil(exact.windGust, "a nil hourly field stays nil so the caller keeps the model value")

        let between = try XCTUnwrap(ForecastBlender.blendedCurrent(at: ten.addingTimeInterval(20 * 60), hourly: hours))
        let f = 20.0 / 60.0
        XCTAssertEqual(between.windSpeed ?? -1, 10 + (20 - 10) * f, accuracy: 1e-9)
        XCTAssertEqual(between.humidity ?? -1, 40 + (80 - 40) * f, accuracy: 1e-9)
        XCTAssertEqual(between.dewPoint ?? -1, 1 + (7 - 1) * f, accuracy: 1e-9)
        XCTAssertEqual(between.visibility ?? -1, 10_000 + (20_000 - 10_000) * f, accuracy: 1e-9)
        XCTAssertNil(between.pressure, "one nil endpoint keeps the field nil")
        XCTAssertNil(between.windGust)

        // Same bracket as temperature(at:): inside an hour of the edge, and nil past two hours.
        XCTAssertNotNil(ForecastBlender.blendedCurrent(at: ten.addingTimeInterval(-30 * 60), hourly: hours))
        XCTAssertNil(ForecastBlender.blendedCurrent(at: ten.addingTimeInterval(-90 * 60), hourly: hours))
        XCTAssertNil(ForecastBlender.temperature(at: ten.addingTimeInterval(-90 * 60), hourly: hours))
        XCTAssertNil(ForecastBlender.blendedCurrent(at: eleven.addingTimeInterval(3 * 3600), hourly: hours))

        let om = try OpenMeteoResponse.decode(Fixture.data("om_nyc"))
        let valid = try XCTUnwrap(om.currentConditions()).time
        let onHour = Date(timeIntervalSince1970: (valid.timeIntervalSince1970 / 3600).rounded(.up) * 3600)
        let clock = TestClock(onHour)
        let report = try await service(client: MockHTTPClient(), clock: clock).report(for: nyc)
        let row = try XCTUnwrap(report.hourly.first { $0.time == onHour })
        let raw = try XCTUnwrap(om.currentConditions())
        assertHeader(report.current, matches: row, orKeeps: raw)
        XCTAssertEqual(report.current.cloudCover, raw.cloudCover)
        XCTAssertEqual(report.current.uvIndex, raw.uvIndex)
        XCTAssertEqual(report.current.precipitation, raw.precipitation, accuracy: 1e-9)
        XCTAssertEqual(report.current.isDay, raw.isDay)

        let midClock = TestClock(valid)
        let mid = try await service(client: MockHTTPClient(), clock: midClock).report(for: nyc)
        let blended = try XCTUnwrap(ForecastBlender.blendedCurrent(at: valid, hourly: mid.hourly))
        assertMatchesBlend(mid.current, blended, orKeeps: raw)
    }

    func testWindDirectionNearestHour() throws {
        let ten = Date(timeIntervalSince1970: 10 * 3600)
        let eleven = ten.addingTimeInterval(3600)
        let hours = [
            hour(ten, wind: 10, gust: 12, direction: 10, humidity: 40, dew: 0, pressure: 1000, visibility: 8000),
            hour(eleven, wind: 10, gust: 12, direction: 200, humidity: 40, dew: 0, pressure: 1000, visibility: 8000),
        ]
        let at1020 = try XCTUnwrap(ForecastBlender.blendedCurrent(at: ten.addingTimeInterval(20 * 60), hourly: hours))
        XCTAssertEqual(at1020.windDirection ?? -1, 10, accuracy: 1e-9, "10:20 takes 10:00, not a blend of the angles")
        XCTAssertNotEqual(at1020.windDirection ?? 10, 10 + (200 - 10) * (20.0 / 60.0), accuracy: 1)
        let tie = ForecastBlender.blendedCurrent(at: ten.addingTimeInterval(30 * 60), hourly: hours)
        XCTAssertEqual(tie?.windDirection ?? -1, 10, accuracy: 1e-9, "an equal split keeps the earlier hour")
        let later = ForecastBlender.blendedCurrent(at: ten.addingTimeInterval(40 * 60), hourly: hours)
        XCTAssertEqual(later?.windDirection ?? -1, 200, accuracy: 1e-9)
    }

    // MARK: #8 precip type

    func testCorrectedSnowBecomesRain() throws {
        let issued = Date(timeIntervalSince1970: 1_700_000_000)
        var hourly = [
            hour(issued, wind: 5, gust: nil, direction: nil, humidity: 80, dew: 0, pressure: nil, visibility: nil,
                 temperature: 2.0, code: 71, precipitation: 1.2, snowfall: 1.0),
            hour(issued.addingTimeInterval(3600), wind: 5, gust: nil, direction: nil, humidity: 80, dew: 0,
                 pressure: nil, visibility: nil, temperature: 2.0, code: 3, precipitation: 0, snowfall: 0),
        ]
        var daily = [DailyForecast(date: issued, weatherCode: 3, high: 4, low: 0)]
        var current = sampleCurrent(time: issued, temperature: 2.0, code: 71)
        BiasCorrection.apply(hourly: &hourly, daily: &daily, current: &current, issued: issued, timeZone: .gmt,
                             offsets: [.h0to6: 1.5])
        XCTAssertEqual(hourly[0].temperature, 3.5, accuracy: 1e-9)
        XCTAssertEqual(hourly[0].weatherCode, 61)
        XCTAssertEqual(hourly[1].weatherCode, 3, "a dry code is not retyped")
        XCTAssertEqual(current.weatherCode, 71, "current is not retyped here")

        var untouched = [
            hour(issued, wind: 5, gust: nil, direction: nil, humidity: 80, dew: 0, pressure: nil, visibility: nil,
                 temperature: 4.0, code: 71, precipitation: 1.2, snowfall: 2),
        ]
        var dryDaily = [DailyForecast(date: issued, weatherCode: 71, high: 4, low: 3)]
        var untouchedCurrent = sampleCurrent(time: issued, temperature: 4.0, code: 71)
        let before = try Self.bytes(hourly: untouched, daily: dryDaily, current: untouchedCurrent)
        BiasCorrection.apply(hourly: &untouched, daily: &dryDaily, current: &untouchedCurrent,
                             issued: issued, timeZone: .gmt, offsets: [:])
        XCTAssertEqual(try Self.bytes(hourly: untouched, daily: dryDaily, current: untouchedCurrent), before)
        XCTAssertEqual(untouched[0].weatherCode, 71)
        BiasCorrection.apply(hourly: &untouched, daily: &dryDaily, current: &untouchedCurrent,
                             issued: issued, timeZone: .gmt, offsets: [.h0to6: 0, .dailyHigh: 0, .dailyLow: 0])
        XCTAssertEqual(try Self.bytes(hourly: untouched, daily: dryDaily, current: untouchedCurrent), before)

        // A warm snow hour in a bucket whose offset is zero stays snow, even if another target moved.
        var held = [
            hour(issued, wind: 5, gust: nil, direction: nil, humidity: 80, dew: 0, pressure: nil, visibility: nil,
                 temperature: 4.0, code: 71, precipitation: 1.2, snowfall: 2),
        ]
        var movedDay = [DailyForecast(date: issued, weatherCode: 1, high: 6, low: 1)]
        var heldCurrent = sampleCurrent(time: issued, temperature: 4.0, code: 1)
        BiasCorrection.apply(hourly: &held, daily: &movedDay, current: &heldCurrent, issued: issued, timeZone: .gmt,
                             offsets: [.dailyHigh: 1.0])
        XCTAssertEqual(held[0].weatherCode, 71, "no hourly retype when that hour's offset is zero")
        XCTAssertEqual(held[0].temperature, 4.0, accuracy: 1e-9)
    }

    func testCorrectionNeverMakesRainIntoSnowDaily() {
        let issued = Date(timeIntervalSince1970: 1_700_000_000)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        let day = cal.startOfDay(for: issued)
        var hourly = [
            hour(issued, wind: 5, gust: nil, direction: nil, humidity: 90, dew: 0, pressure: nil, visibility: nil,
                 temperature: 4.0, code: 61, precipitation: 1, snowfall: 5),
        ]
        var daily = [DailyForecast(date: day, weatherCode: 61, high: 4, low: 2)]
        var current = sampleCurrent(time: issued, temperature: 4.0, code: 61)
        BiasCorrection.apply(hourly: &hourly, daily: &daily, current: &current, issued: issued, timeZone: .gmt,
                             offsets: [.h0to6: -1.5, .dailyHigh: -1.5, .dailyLow: -1.5])
        XCTAssertEqual(hourly[0].temperature, 2.5, accuracy: 1e-9)
        XCTAssertEqual(hourly[0].weatherCode, 71, "hourly rain may become snow")
        XCTAssertEqual(daily[0].high, 2.5, accuracy: 1e-9)
        XCTAssertEqual(daily[0].low, 0.5, accuracy: 1e-9)
        XCTAssertEqual(daily[0].weatherCode, 61, "daily rain stays rain")
        let trap = ForecastBlender.precipitationType(61, snowfall: 5, precipitation: 1, temperature: 1.5)
        XCTAssertEqual(trap, 71, "precipitationType would have made this snow; the daily row must not call it")

        var snowDay = [DailyForecast(date: day, weatherCode: 71, high: 3, low: 1)]
        var snowHours: [HourlyForecast] = []
        var snowCurrent = sampleCurrent(time: issued, temperature: 2.0, code: 71)
        BiasCorrection.apply(hourly: &snowHours, daily: &snowDay, current: &snowCurrent, issued: issued,
                             timeZone: .gmt, offsets: [.dailyHigh: 1.5, .dailyLow: 1.5])
        XCTAssertEqual((snowDay[0].high + snowDay[0].low) / 2, 3.5, accuracy: 1e-9)
        XCTAssertEqual(snowDay[0].weatherCode, 61)
        XCTAssertEqual(snowCurrent.weatherCode, 71)

        var dry = [DailyForecast(date: day, weatherCode: 2, high: 3, low: 1)]
        var dryHours: [HourlyForecast] = []
        var dryCurrent = sampleCurrent(time: issued, temperature: 2.0, code: 2)
        BiasCorrection.apply(hourly: &dryHours, daily: &dry, current: &dryCurrent, issued: issued, timeZone: .gmt,
                             offsets: [.dailyHigh: 1.5, .dailyLow: 1.5])
        XCTAssertEqual(dry[0].weatherCode, 2)
    }

    // MARK: #17 one pair fetch

    func testForcedFetchThenNormalJoinsCache() async throws {
        let client = PairGateClient(holdFirstA: true)
        let clock = TestClock(fixtureTime)
        let cache = ResponseCache(directory: nil, now: { clock.now })
        let svc = service(client: client, clock: clock, cache: cache)
        let place = nyc
        async let forced = svc.report(for: place, forceRefresh: true)
        await waitUntil("force GET") { client.pairACount >= 1 }
        async let normal = svc.report(for: place)
        await waitUntil("non-force queued behind the turn") { await svc.openMeteoQueueDepth() >= 1 }
        await client.gate.release()
        let (forcedReport, normalReport) = try await (forced, normal)
        XCTAssertEqual(client.pairACount, 1, "one forecast pair, not a second GET behind the force fetch")
        XCTAssertEqual(client.pairBCount, 1)
        XCTAssertEqual(forcedReport.current.temperature, normalReport.current.temperature, accuracy: 1e-9)
        XCTAssertFalse(normalReport.isOfflineFallback)

        _ = try await svc.report(for: place, forceRefresh: true)
        XCTAssertEqual(client.pairACount, 2, "force still fetches when the cache is fresh")
        XCTAssertEqual(client.pairBCount, 2)
        _ = try await svc.report(for: place)
        XCTAssertEqual(client.pairACount, 2, "a later non-force read hits the cache")

        let backed = PairGateClient(holdFirstA: false)
        let backedClock = TestClock(fixtureTime)
        let backedService = service(client: backed, clock: backedClock)
        await backedService.setBackoffForTesting(OpenMeteoQuota.forecastHost,
                                                 until: backedClock.now.addingTimeInterval(600))
        let duringBackoff = try await backedService.report(for: nyc)
        XCTAssertEqual(backed.pairACount, 0, "non-force during a back-off still does not GET")
        XCTAssertEqual(backed.pairBCount, 0)
        XCTAssertEqual(duringBackoff.forecastMode, .nwsOnly)
    }

    // MARK: Helpers

    private func service(client: HTTPClient, clock: TestClock, cache: ResponseCache? = nil,
                         sourceFallback: Bool = true) -> WeatherService {
        WeatherService(client: client,
                       cache: cache ?? ResponseCache(directory: nil, now: { clock.now }),
                       now: { clock.now },
                       sourceFallbackEnabled: { sourceFallback })
    }

    private func hour(_ time: Date, wind: Double?, gust: Double?, direction: Double?, humidity: Double?,
                      dew: Double?, pressure: Double?, visibility: Double?, temperature: Double = 10,
                      code: Int = 1, precipitation: Double? = nil, snowfall: Double? = nil) -> HourlyForecast {
        var row = HourlyForecast(time: time, temperature: temperature, precipitation: precipitation,
                                 weatherCode: code, isDay: true, windSpeed: wind, windDirection: direction,
                                 humidity: humidity, dewPoint: dew, pressure: pressure, visibility: visibility,
                                 windGust: gust)
        row.snowfall = snowfall
        return row
    }

    private func sampleCurrent(time: Date, temperature: Double, code: Int) -> CurrentConditions {
        CurrentConditions(time: time, temperature: temperature, apparentTemperature: temperature + 1,
                          humidity: 50, dewPoint: temperature - 1, weatherCode: code, isDay: true,
                          precipitation: 0, cloudCover: 10, pressure: 1010, windSpeed: 8,
                          windDirection: 90, windGust: 12, visibility: 16_000, uvIndex: 1)
    }

    private func assertHeader(_ current: CurrentConditions, matches row: HourlyForecast,
                              orKeeps original: CurrentConditions) {
        assertField(row.windSpeed, current.windSpeed, original.windSpeed, "windSpeed")
        assertField(row.windGust, current.windGust, original.windGust, "windGust")
        assertField(row.windDirection, current.windDirection, original.windDirection, "windDirection")
        assertField(row.humidity, current.humidity, original.humidity, "humidity")
        assertField(row.dewPoint, current.dewPoint, original.dewPoint, "dewPoint")
        assertField(row.pressure, current.pressure, original.pressure, "pressure")
        assertField(row.visibility, current.visibility, original.visibility, "visibility")
    }

    private func assertMatchesBlend(_ current: CurrentConditions, _ blended: ForecastBlender.BlendedNow,
                                    orKeeps original: CurrentConditions) {
        assertField(blended.windSpeed, current.windSpeed, original.windSpeed, "windSpeed")
        assertField(blended.windGust, current.windGust, original.windGust, "windGust")
        assertField(blended.windDirection, current.windDirection, original.windDirection, "windDirection")
        assertField(blended.humidity, current.humidity, original.humidity, "humidity")
        assertField(blended.dewPoint, current.dewPoint, original.dewPoint, "dewPoint")
        assertField(blended.pressure, current.pressure, original.pressure, "pressure")
        assertField(blended.visibility, current.visibility, original.visibility, "visibility")
    }

    /// Non-nil blend replaces the header. Nil keeps the Open-Meteo current value, including nil.
    private func assertField(_ blended: Double?, _ shown: Double?, _ kept: Double?, _ name: String) {
        if let blended {
            XCTAssertEqual(shown ?? -.greatestFiniteMagnitude, blended, accuracy: 1e-9, name)
        } else {
            XCTAssertEqual(shown, kept, name)
        }
    }

    private func assertField(_ blended: Double?, _ shown: Double, _ kept: Double, _ name: String) {
        if let blended {
            XCTAssertEqual(shown, blended, accuracy: 1e-9, name)
        } else {
            XCTAssertEqual(shown, kept, accuracy: 1e-9, name)
        }
    }

    private static func bytes(hourly: [HourlyForecast], daily: [DailyForecast],
                              current: CurrentConditions) throws -> Data {
        struct Box: Encodable {
            var hourly: [HourlyForecast]
            var daily: [DailyForecast]
            var current: CurrentConditions
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(Box(hourly: hourly, daily: daily, current: current))
    }

    private func waitUntil(_ what: String, _ condition: () async -> Bool) async {
        for _ in 0..<20_000 {
            if await condition() { return }
            await Task.yield()
        }
        XCTFail("timed out waiting for \(what)")
    }
}

/// Holds the first forecast-A GET so a second caller can queue on the Open-Meteo turn.
private actor PairGate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if open { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        open = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

private final class PairGateClient: HTTPClient, @unchecked Sendable {
    let inner = MockHTTPClient()
    let gate = PairGate()
    let holdFirstA: Bool
    private let lock = NSLock()
    private var a = 0
    private var b = 0

    init(holdFirstA: Bool) { self.holdFirstA = holdFirstA }

    var pairACount: Int { lock.lock(); defer { lock.unlock() }; return a }
    var pairBCount: Int { lock.lock(); defer { lock.unlock() }; return b }

    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        let hold = note(url)
        if hold { await gate.wait() }
        return try await inner.get(url, headers: headers)
    }

    /// Sync so the lock is not taken from an async context.
    private func note(_ url: URL) -> Bool {
        guard url.host == "api.open-meteo.com", url.absoluteString.contains("forecast_days=10") else { return false }
        let isB = url.absoluteString.contains("minutely_15") || url.absoluteString.contains("current=")
        lock.lock()
        defer { lock.unlock() }
        if isB {
            b += 1
            return false
        }
        a += 1
        return holdFirstA && a == 1
    }
}
