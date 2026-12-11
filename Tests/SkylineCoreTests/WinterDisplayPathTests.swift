import Foundation
import XCTest
@testable import SkylineCore

/// Forecast-path and grid-provider behaviour. Clocks are injected. No git and no live network.
final class WinterDisplayPathTests: XCTestCase {
    private let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                     coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                     timeZoneIdentifier: "America/New_York", countryCode: "US")
    private let clockTime = Date(timeIntervalSince1970: 1_791_725_400)
    private let gridURL = URL(string: "https://api.weather.gov/gridpoints/OKX/33,42")!

    func testDisplayOffReportAndWidgetMatchThePreDisplayShape() async throws {
        let off = try await forecast(arguments: ["-SkylineWinterDisplay", "NO"], measurement: true)
        let text = String(data: try JSONEncoder().encode(off.report), encoding: .utf8)!
        for key in ["winterStorm", "winterAnalysed", "\"winter\"", "winterKind", "iceFromNow"] {
            XCTAssertFalse(text.contains(key), key)
        }
        for day in off.report.daily {
            let dayText = String(data: try JSONEncoder().encode(day), encoding: .utf8)!
            XCTAssertFalse(dayText.contains("\"winter\""))
            XCTAssertFalse(dayText.contains("winterAnalysed"))
        }
        let snap = WidgetSnapshot(report: off.report, locationName: "New York", units: .imperial, now: clockTime)
        let snapText = String(data: try snap.encoded(), encoding: .utf8)!
        XCTAssertFalse(snapText.contains("\"storm\""))
        XCTAssertFalse(snapText.contains("winterKind"))
        XCTAssertEqual(snap.version, 1)
        XCTAssertFalse(off.client.urls.contains(where: isGridData))
    }

    func testAClosedGateMatchesDisplayOff() async throws {
        let closed = try await forecast(arguments: [], measurement: false, forceClosed: true)
        let off = try await forecast(arguments: ["-SkylineWinterDisplay", "NO"], measurement: false, forceClosed: true)
        XCTAssertNil(closed.report.winterStorm)
        XCTAssertNil(off.report.winterStorm)
        XCTAssertEqual(closed.report.daily.map(\.snowfallSum), off.report.daily.map(\.snowfallSum))
        XCTAssertEqual(closed.report.daily.map(\.winterAnalysed), off.report.daily.map(\.winterAnalysed))
        XCTAssertEqual(closed.report.daily, off.report.daily)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try encoder.encode(closed.report.daily), try encoder.encode(off.report.daily))
    }

    func testHungGridDoesNotDelayTheForecast() async throws {
        let hang = GridHangClient(inner: MockHTTPClient())
        defer { hang.resume() }
        let suite = freshSuite()
        suite.set(false, forKey: WinterConstants.measurementKey)
        let settings = WinterSettings(defaults: suite, arguments: ["-SkylineWinterGateOverride", "YES"])
        let clock = TestClock(clockTime)
        let svc = WeatherService(client: hang, cache: ResponseCache(directory: nil, now: { clock.now }),
                                 now: { clock.now }, winterSettings: settings)
        let city = nyc
        let report = try await withThrowingTaskGroup(of: WeatherReport.self) { group in
            group.addTask { try await svc.report(for: city) }
            group.addTask {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                throw URLError(.timedOut)
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
        XCTAssertNotNil(report.current.temperature)
        XCTAssertFalse(hang.urls.isEmpty)
    }

    func testWaitForWinterBackgroundAwaitsTheDisplayRefresh() async throws {
        let hang = GridHangClient(inner: MockHTTPClient())
        defer { hang.resume() }
        let suite = freshSuite()
        suite.set(false, forKey: WinterConstants.measurementKey)
        let settings = WinterSettings(defaults: suite, arguments: ["-SkylineWinterGateOverride", "YES"])
        let clock = TestClock(clockTime)
        let svc = WeatherService(client: hang, cache: ResponseCache(directory: nil, now: { clock.now }),
                                 now: { clock.now }, winterSettings: settings)
        _ = try await svc.report(for: nyc)
        let finished = Finished()
        let waiting = Task {
            await svc.waitForWinterBackgroundForTesting()
            finished.mark()
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(finished.value)
        hang.resume()
        await waiting.value
        XCTAssertTrue(finished.value)
    }

    func testDisplayOffDoesNotFetchTheGridWhenTheScorecardIsOff() async throws {
        let client = RecordingHTTPClient { url in try await MockHTTPClient().get(url, headers: [:]) }
        let suite = freshSuite()
        suite.set(false, forKey: WinterConstants.measurementKey)
        let settings = WinterSettings(defaults: suite, arguments: ["-SkylineWinterGateOverride", "YES", "-SkylineWinterDisplay", "NO"])
        let clock = TestClock(clockTime)
        let svc = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                                 now: { clock.now }, winterSettings: settings)
        _ = try await svc.report(for: nyc)
        await svc.waitForWinterBackgroundForTesting()
        XCTAssertFalse(client.urls.contains(where: isGridData))
    }

    func testDisplayOnFetchesTheGridWhenTheScorecardIsOff() async throws {
        let client = RecordingHTTPClient { url in try await MockHTTPClient().get(url, headers: [:]) }
        let suite = freshSuite()
        suite.set(false, forKey: WinterConstants.measurementKey)
        let settings = WinterSettings(defaults: suite, arguments: ["-SkylineWinterGateOverride", "YES"])
        let clock = TestClock(clockTime)
        let svc = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                                 now: { clock.now }, winterSettings: settings)
        _ = try await svc.report(for: nyc)
        await svc.waitForWinterBackgroundForTesting()
        XCTAssertTrue(client.urls.contains(where: isGridData))
    }

    func testQALeavesHistoryAndWinterRowsUntouched() async throws {
        let plain = try await scoredForecast(arguments: ["-SkylineWinterGateOverride", "YES"])
        let qa = try await scoredForecast(arguments: ["-SkylineWinterGateOverride", "YES", "-SkylineWinterDisplayQA", "YES"])
        XCTAssertNotNil(qa.report.winterStorm)
        XCTAssertEqual(qa.report.daily.prefix(3).map(\.snowfallSum), [6, 6, 6])
        XCTAssertNotEqual(plain.report.daily.map(\.snowfallSum), qa.report.daily.map(\.snowfallSum))
        XCTAssertEqual(plain.report.hourly.map(\.snowfall), qa.report.hourly.map(\.snowfall))
        XCTAssertEqual(plain.report.hourly.map(\.weatherCode), qa.report.hourly.map(\.weatherCode))
        let plainRows = await plain.verifier.winter.store.dailyRows().map(\.shown).sorted { ($0 ?? -1) < ($1 ?? -1) }
        let qaRows = await qa.verifier.winter.store.dailyRows().map(\.shown).sorted { ($0 ?? -1) < ($1 ?? -1) }
        XCTAssertEqual(plainRows, qaRows)
        let plainHistoryURL = plain.directory.appendingPathComponent("forecast-history.json")
        let qaHistoryURL = qa.directory.appendingPathComponent("forecast-history.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: plainHistoryURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: qaHistoryURL.path))
        let plainHistory = try Data(contentsOf: plainHistoryURL)
        let qaHistory = try Data(contentsOf: qaHistoryURL)
        XCTAssertEqual(try canonicalJSON(plainHistory), try canonicalJSON(qaHistory))
        let names = try FileManager.default.contentsOfDirectory(atPath: qa.directory.path)
        XCTAssertFalse(names.contains("widget-snapshot.json"))
    }

    func testInFlightFetchesCollapseToOne() async {
        let url = gridURL
        let hang = GridHangClient(inner: ScriptClient(body: snowGrid()))
        let clock = TestClock(clockTime)
        let provider = WinterGridProvider(client: hang, now: { clock.now })
        let zone = TimeZone(identifier: "America/New_York")!
        async let first = provider.ensure(url: url, key: "k", timeZone: zone)
        async let second = provider.ensure(url: url, key: "k", timeZone: zone)
        for _ in 0..<50 where hang.urls.isEmpty {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        hang.resume()
        let parsed = await (first, second)
        XCTAssertNotNil(parsed.0)
        XCTAssertNotNil(parsed.1)
        XCTAssertEqual(hang.urls.filter(isGridData).count, 1)
    }

    func testCadenceNegativeCacheAndStaleReuse() async throws {
        let client = ScriptClient(body: snowGrid())
        let clock = TestClock(clockTime)
        let provider = WinterGridProvider(client: client, now: { clock.now })
        let zone = TimeZone(identifier: "America/New_York")!
        let first = await provider.ensure(url: gridURL, key: "k", timeZone: zone)
        XCTAssertNotNil(first)
        let fetchedAt = provider.overlayIfFresh(key: "k", now: clock.now)?.fetchedAt
        clock.now = clockTime.addingTimeInterval(1800)
        let skipped = await provider.ensure(url: gridURL, key: "k", timeZone: zone)
        XCTAssertNotNil(skipped)
        XCTAssertEqual(client.urls.count, 1)
        clock.now = clockTime.addingTimeInterval(3700)
        client.failNext = NSError(domain: "grid", code: 1)
        let reused = await provider.ensure(url: gridURL, key: "k", timeZone: zone)
        XCTAssertNotNil(reused)
        XCTAssertEqual(provider.overlayIfFresh(key: "k", now: clockTime)?.fetchedAt, fetchedAt)
        clock.now = clockTime.addingTimeInterval(7 * 3600)
        client.failNext = NSError(domain: "grid", code: 1)
        let expired = await provider.ensure(url: gridURL, key: "k", timeZone: zone)
        XCTAssertNil(expired)
        client.failNext = HTTPError.status(404, gridURL)
        clock.now = clockTime.addingTimeInterval(8 * 3600)
        let negative = await provider.ensure(url: gridURL, key: "k2", timeZone: zone)
        XCTAssertNil(negative)
        let after404 = client.urls.count
        clock.now = clock.now.addingTimeInterval(60)
        let stillNegative = await provider.ensure(url: gridURL, key: "k2", timeZone: zone)
        XCTAssertNil(stillNegative)
        XCTAssertEqual(client.urls.count, after404)
    }

    func testOtherHostsAreNotFetched() async {
        let client = ScriptClient(body: snowGrid())
        let now = clockTime
        let provider = WinterGridProvider(client: client, now: { now })
        let other = URL(string: "https://example.com/gridpoints/OKX/1,1")!
        let parsed = await provider.ensure(url: other, key: "k", timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertNil(parsed)
        XCTAssertTrue(client.urls.isEmpty)
    }

    func testHungEnsureReturnsWithinTheCap() async {
        let hang = GridHangClient(inner: ScriptClient(body: snowGrid()))
        defer { hang.resume() }
        let now = clockTime
        let provider = WinterGridProvider(client: hang, now: { now })
        let started = Date()
        let parsed = await provider.ensure(url: gridURL, key: "k", timeZone: TimeZone(identifier: "UTC")!)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertNil(parsed)
        XCTAssertGreaterThanOrEqual(elapsed, 14)
        XCTAssertLessThan(elapsed, 20)
    }

    func testResetClearsCadenceAndTheOverlay() async {
        let client = ScriptClient(body: snowGrid())
        let clock = TestClock(clockTime)
        let provider = WinterGridProvider(client: client, now: { clock.now })
        let zone = TimeZone(identifier: "UTC")!
        let first = await provider.ensure(url: gridURL, key: "k", timeZone: zone)
        XCTAssertNotNil(first)
        await provider.reset()
        XCTAssertNil(provider.overlayIfFresh(key: "k", now: clock.now))
        let second = await provider.ensure(url: gridURL, key: "k", timeZone: zone)
        XCTAssertNotNil(second)
        XCTAssertEqual(client.urls.count, 2)
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let collector = WinterCollector(directory: dir, client: client, now: { clock.now }, settings: onSettings())
        let collected = await collector.gridProvider.ensure(url: gridURL, key: "collector", timeZone: zone)
        XCTAssertNotNil(collected)
        XCTAssertNotNil(collector.gridProvider.overlayIfFresh(key: "collector", now: clock.now))
        await collector.reset()
        XCTAssertNil(collector.gridProvider.overlayIfFresh(key: "collector", now: clock.now))
    }

    func testOldNonZeroRowsDoNotFetchAndFutureRowsDo() async {
        let zone = TimeZone(identifier: "America/New_York")!
        let july = WinterDates.startOfDay("2026-07-15", timeZone: zone)!.addingTimeInterval(12 * 3600)
        let quiet = await gridFetches(now: july, seededDay: "2026-01-15")
        XCTAssertEqual(quiet, 0)
        let future = await gridFetches(now: july, seededDay: "2026-08-01")
        XCTAssertEqual(future, 1)
    }

    func testSkipInsideTheHourStillFillsUncoveredHours() async {
        let client = ScriptClient(body: snowGrid())
        let issued = Date(timeIntervalSince1970: 1_769_450_400 + 3500)
        let clock = TestClock(issued)
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let collector = WinterCollector(directory: dir, client: client, now: { clock.now }, settings: onSettings())
        await collector.collect(snapshot(issued: issued, gate: true), station: { _ in nil })
        clock.now = issued.addingTimeInterval(200)
        await collector.collect(snapshot(issued: issued.addingTimeInterval(200), gate: true), station: { _ in nil })
        XCTAssertEqual(client.urls.filter(isGridData).count, 1)
        let rows = await collector.store.hourlyRows()
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.nws.contains("?") || $0.nws.contains("s") })
        XCTAssertTrue(rows.allSatisfy { !$0.nws.allSatisfy { $0 == "n" } })
        await collector.reset()
        clock.now = clock.now.addingTimeInterval(10)
        await collector.collect(snapshot(issued: issued.addingTimeInterval(400), gate: true), station: { _ in nil })
        XCTAssertEqual(client.urls.filter(isGridData).count, 2)
    }

    func testQuestionMarksAreStoredAndSkippedByTheScorer() async {
        let client = ScriptClient(body: emptyWeatherGrid())
        let issued = Date(timeIntervalSince1970: 1_769_450_400 + 3500)
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let collector = WinterCollector(directory: dir, client: client, now: { issued }, settings: onSettings())
        await collector.collect(snapshot(issued: issued, gate: true), station: { _ in nil })
        let row = await collector.store.hourlyRows()[0]
        XCTAssertTrue(row.nws.allSatisfy { $0 == "?" })
        let first = WinterTotals.nextHourEnding(issued)
        let obs = WinterObsHourlyRow(key: row.key, issuedAt: issued,
                                     hours: [String(Int(first.timeIntervalSince1970)): "r"])
        let hours = WinterScorer.typeHours(forecasts: [row], observations: [obs])
        XCTAssertEqual(hours.count, 1)
        XCTAssertNil(hours[0].nws)
        XCTAssertEqual(PrecipKind.parse("?"), nil)
    }

    func testAParseFailureDoesNotBlockTheNextRefresh() async {
        let client = ScriptClient(body: Data("[]".utf8))
        let clock = TestClock(clockTime)
        let provider = WinterGridProvider(client: client, now: { clock.now })
        let zone = TimeZone(identifier: "UTC")!
        let missed = await provider.ensure(url: gridURL, key: "k", timeZone: zone)
        XCTAssertNil(missed)
        client.body = snowGrid()
        clock.now = clockTime.addingTimeInterval(30)
        let retried = await provider.ensure(url: gridURL, key: "k", timeZone: zone)
        XCTAssertNotNil(retried)
        XCTAssertEqual(client.urls.count, 2)
    }

    func testSavedLocationsSurviveADisplayReport() async throws {
        let name = "skyline-display-path-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        defer { suite.removePersistentDomain(forName: name) }
        let saved = Data([1, 2, 3, 4])
        suite.set(saved, forKey: "savedLocations.v1")
        let settings = WinterSettings(defaults: suite, arguments: ["-SkylineWinterDisplayQA", "YES"])
        let clock = TestClock(clockTime)
        let svc = WeatherService(client: MockHTTPClient(), cache: ResponseCache(directory: nil, now: { clock.now }),
                                 now: { clock.now }, winterSettings: settings)
        _ = try await svc.report(for: nyc)
        XCTAssertEqual(suite.data(forKey: "savedLocations.v1"), saved)
        XCTAssertNil(suite.object(forKey: WinterConstants.displayKey))
        XCTAssertNil(suite.object(forKey: WinterConstants.displayQAArgument))
    }

    func testProviderPublishesTheNextHourEnding() async {
        let client = ScriptClient(body: snowGrid())
        let issued = Date(timeIntervalSince1970: 1_769_450_400)
        let provider = WinterGridProvider(client: client, now: { issued })
        let zone = TimeZone(identifier: "America/New_York")!
        let parsed = await provider.ensure(url: gridURL, key: "city", timeZone: zone)
        XCTAssertNotNil(parsed)
        let overlay = provider.overlayIfFresh(key: "city", now: issued)
        XCTAssertEqual(overlay?.firstHourEnding, WinterTotals.nextHourEnding(issued))
        XCTAssertNil(overlay?.kind(atHourEnding: issued))
        let hash = WinterGridProvider.digest("city")
        XCTAssertFalse(hash.isEmpty)
        XCTAssertNotEqual(hash, WinterGridProvider.digest("other"))
    }

    func testOverlayLockSurvivesConcurrentReaders() async {
        let box = WinterOverlayBox()
        let now = clockTime
        let overlay = WinterGridOverlay(key: "k", fetchedAt: now, firstHourEnding: now,
                                        iceMmByDay: ["2026-01-16": 1], kinds: "s", iceFromNowDay: nil)
        await withTaskGroup(of: Int.self) { group in
            for _ in 0..<40 {
                group.addTask {
                    box.set(overlay)
                    _ = box.get("k")?.kind(atHourEnding: now)
                    return 1
                }
            }
            var n = 0
            for await value in group { n += value }
            XCTAssertEqual(n, 40)
        }
        XCTAssertEqual(box.get("k")?.iceMmByDay["2026-01-16"], 1)
    }

    // MARK: Helpers

    private func forecast(arguments: [String], measurement: Bool, forceClosed: Bool = false) async throws -> (report: WeatherReport, client: RecordingHTTPClient) {
        let client = RecordingHTTPClient { url in try await MockHTTPClient().get(url, headers: [:]) }
        let suite = freshSuite()
        if !measurement { suite.set(false, forKey: WinterConstants.measurementKey) }
        let settings = WinterSettings(defaults: suite, arguments: arguments)
        let clock = TestClock(clockTime)
        let svc = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                                 now: { clock.now }, winterSettings: settings)
        if forceClosed { await svc.closeWinterGateForTesting() }
        let report = try await svc.report(for: nyc)
        await svc.waitForWinterBackgroundForTesting()
        return (report, client)
    }

    private func scoredForecast(arguments: [String]) async throws -> (report: WeatherReport, verifier: ForecastVerifier, directory: URL) {
        let dir = tempDir()
        let history = tempDir()
        let client = RecordingHTTPClient { url in try await MockHTTPClient().get(url, headers: [:]) }
        let suite = freshSuite()
        let settings = WinterSettings(defaults: suite, arguments: arguments)
        let clock = TestClock(clockTime)
        let verifier = ForecastVerifier(directory: dir, client: client, now: { clock.now }, winterSettings: settings)
        // #12a stores history only after this city's offsets are loaded. Switches stay on
        // (their default); the load is what makes correctionsSettled true.
        let switchKey = BiasCorrection.Switch.defaultsKey
        let measureKey = AccuracyMeasurement.defaultsKey
        let priorSwitch = UserDefaults.standard.object(forKey: switchKey)
        let priorMeasure = UserDefaults.standard.object(forKey: measureKey)
        UserDefaults.standard.removeObject(forKey: switchKey)
        UserDefaults.standard.removeObject(forKey: measureKey)
        defer {
            if let priorSwitch {
                UserDefaults.standard.set(priorSwitch, forKey: switchKey)
            } else {
                UserDefaults.standard.removeObject(forKey: switchKey)
            }
            if let priorMeasure {
                UserDefaults.standard.set(priorMeasure, forKey: measureKey)
            } else {
                UserDefaults.standard.removeObject(forKey: measureKey)
            }
        }
        let key = VerificationKey.key(for: nyc)
        _ = await verifier.corrections(key, timeZoneIdentifier: nyc.timeZoneIdentifier ?? "America/New_York")
        XCTAssertTrue(BiasCorrection.Switch.isEnabled())
        XCTAssertTrue(AccuracyMeasurement.isEnabled())
        let settled = await verifier.correctionsSettled(key)
        XCTAssertTrue(settled)
        let svc = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                                 verifier: verifier, history: ForecastHistory(directory: history),
                                 now: { clock.now }, winterSettings: settings)
        let report = try await svc.report(for: nyc)
        await svc.waitForWinterBackgroundForTesting()
        return (report, verifier, history)
    }

    private func gridFetches(now: Date, seededDay: String) async -> Int {
        let client = ScriptClient(body: snowGrid())
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let collector = WinterCollector(directory: dir, client: client, now: { now }, settings: onSettings())
        let row = WinterDailyRow(key: "40.7100,-74.0100", day: seededDay, lead: 9, issuedAt: now, hoursElapsed: 1,
                                qa: false, old7: 4, nbm: nil, kuchera: nil, kucheraSfc: nil, mix: nil, shown: 4,
                                nws: nil, nwsQpfMm: nil, nwsIceMm: nil, validHours: 24, applied: true)
        await collector.store.upsertDaily(row, expectedGeneration: collector.store.generation.current())
        await collector.collect(snapshot(issued: now, gate: false), station: { _ in nil })
        return client.urls.filter(isGridData).count
    }

    private func onSettings() -> WinterSettings {
        WinterSettings(defaults: freshSuite(), arguments: [])
    }

    private func snapshot(issued: Date, gate: Bool) -> WinterSnapshot {
        let day = WinterDayCandidate(day: "2026-01-26", lead: 0, old7: nil, nbm: nil, kuchera: nil, kucheraSfc: nil,
                                    mix: nil, shown: nil, validHours: nil, applied: false)
        return WinterSnapshot(key: "40.7100,-74.0100", timeZoneIdentifier: "America/New_York", issuedAt: issued,
                             gate: gate, qa: false, coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                             forecastGridData: gridURL, isUSA: true, measurementEnabled: true, days: [day],
                             modelKinds: "s" + String(repeating: "n", count: 47))
    }

    private func snowGrid() -> Data {
        Data("""
        {"properties":{"snowfallAmount":{"uom":"wmoUnit:mm","values":[]},"iceAccumulation":{"uom":"wmoUnit:mm","values":[]},
        "quantitativePrecipitation":{"uom":"wmoUnit:mm","values":[]},
        "weather":{"values":[{"validTime":"2020-01-01T00:00:00+00:00/PT240H","value":[{"weather":"snow"}]}]}}}
        """.utf8)
    }

    private func emptyWeatherGrid() -> Data {
        Data("""
        {"properties":{"snowfallAmount":{"uom":"wmoUnit:mm","values":[]},"iceAccumulation":{"uom":"wmoUnit:mm","values":[]},
        "quantitativePrecipitation":{"uom":"wmoUnit:mm","values":[]},"weather":{"values":[]}}}
        """.utf8)
    }

    private func freshSuite() -> UserDefaults {
        let name = "skyline-display-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        return suite
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("winter-display-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private extension WeatherService {
    func closeWinterGateForTesting() {
        testForceWinterGateClosed = true
    }
}

private func canonicalJSON(_ data: Data) throws -> Data {
    let object = try JSONSerialization.jsonObject(with: data)
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func isGridData(_ url: URL) -> Bool {
    url.host == "api.weather.gov" && url.path.hasSuffix("/33,42")
}

private final class Finished: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return done }
    func mark() { lock.lock(); done = true; lock.unlock() }
}

private final class ScriptClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    var body: Data
    var failNext: Error?
    var urls: [URL] = []
    init(body: Data) { self.body = body }
    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        let (error, data) = next(url)
        if let error { throw error }
        return data
    }
    private func next(_ url: URL) -> (Error?, Data) {
        lock.lock()
        defer { lock.unlock() }
        urls.append(url)
        let error = failNext
        failNext = nil
        return (error, body)
    }
}

private final class GridHangClient: HTTPClient, @unchecked Sendable {
    let inner: HTTPClient
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var cancelled = false
    private var _urls: [URL] = []
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return _urls }
    init(inner: HTTPClient) { self.inner = inner }
    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        note(url)
        if isGridData(url) {
            // The 15 s cap cancels the fetch. Honour that so a client that never answers still unblocks.
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    self.park(c)
                }
            } onCancel: {
                self.failWait()
            }
        }
        return try await inner.get(url, headers: headers)
    }
    private func note(_ url: URL) {
        lock.lock(); _urls.append(url); lock.unlock()
    }
    private func park(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        if cancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        lock.unlock()
    }
    private func failWait() {
        lock.lock()
        cancelled = true
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(throwing: CancellationError())
    }
    func resume() {
        lock.lock()
        cancelled = false
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
    }
}
