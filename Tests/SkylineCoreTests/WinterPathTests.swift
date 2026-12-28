import Foundation
import XCTest
@testable import SkylineCore

final class WinterStoreTests: XCTestCase {
    func testFirstIssuanceWinsAndNWSFillsLater() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = row(issued: Date(timeIntervalSince1970: 1_000), old: 1)
        let second = row(issued: Date(timeIntervalSince1970: 2_000), old: 9, nws: 4)
        await store.upsertDaily(first, expectedGeneration: store.generation.current())
        await store.upsertDaily(second, expectedGeneration: store.generation.current())
        let kept = await store.dailyRows()
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept[0].old7, 1)
        XCTAssertEqual(kept[0].nws, 4)
        XCTAssertEqual(kept[0].issuedAt, first.issuedAt)
    }

    func testHoursElapsedIsStoredAcrossTheSpringForward() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ny = TimeZone(identifier: "America/New_York")!
        let issued = Date(timeIntervalSince1970: 1_772_955_000)
        let elapsed = WinterDates.hoursElapsed(issued: issued, day: "2026-03-08", timeZone: ny)
        var sample = row(issued: issued, old: 1)
        sample.day = "2026-03-08"
        sample.hoursElapsed = elapsed
        await store.upsertDaily(sample, expectedGeneration: store.generation.current())
        let kept = await store.dailyRows()[0]
        XCTAssertEqual(kept.hoursElapsed, 2.5, accuracy: 1e-9)
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(WinterDates.dayString(Date(timeIntervalSince1970: 1_769_356_800), timeZone: tokyo), "2026-01-26")
    }

    func testCapsTrimOldestAndProductionCapsAreTheReviewValues() async throws {
        XCTAssertEqual(WinterConstants.dailyCapBytes, 4 * 1024 * 1024)
        XCTAssertEqual(WinterConstants.hourlyCapBytes, 3 * 1024 * 1024)
        XCTAssertEqual(WinterConstants.obsCapBytes, 1 * 1024 * 1024)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("winter-cap-\(UUID().uuidString)")
        let store = WinterStore(directory: dir, caps: WinterCaps(daily: 900, hourly: 900, obs: 700))
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<30 {
            var sample = row(issued: Date(timeIntervalSince1970: Double(i)), old: 1)
            sample.day = String(format: "2024-06-%02d", (i % 28) + 1)
            sample.lead = i
            sample.key = "40.7100,-74.0100"
            await store.upsertDaily(sample, expectedGeneration: store.generation.current())
        }
        let bytes = await store.fileBytes()
        let kept = await store.testingDailyCount()
        XCTAssertLessThanOrEqual(bytes.daily, 900)
        XCTAssertGreaterThan(kept, 0)
        XCTAssertLessThan(kept, 30)
        let oldest = await store.dailyRows().map(\.issuedAt).min()
        XCTAssertGreaterThan(oldest ?? .distantPast, Date(timeIntervalSince1970: 0))
    }

    func testUnknownVersionFreezesAndCorruptLinesAreSkipped() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("winter-freeze-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(WinterFiles.daily)
        let original = Data("{\"v\":2,\"k\":\"keep\"}\n".utf8)
        try original.write(to: url)
        let store = WinterStore(directory: dir)
        await store.upsertDaily(row(issued: Date(), old: 1), expectedGeneration: store.generation.current())
        XCTAssertEqual(try Data(contentsOf: url), original)
        let mixed = dir.appendingPathComponent("other")
        _ = mixed
        let goodDir = FileManager.default.temporaryDirectory.appendingPathComponent("winter-skip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: goodDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: goodDir) }
        let lines = "{\"v\":1,\"k\":\"40.7100,-74.0100\",\"day\":\"2026-01-02\",\"lead\":0,\"issued\":10,\"hoursElapsed\":1,\"applied\":false,\"old7\":2}\nnot json\n"
        try lines.write(to: goodDir.appendingPathComponent(WinterFiles.daily), atomically: true, encoding: .utf8)
        let reader = WinterStore(directory: goodDir)
        _ = await reader.prepare(expectedGeneration: reader.generation.current())
        let rows = await reader.dailyRows()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].old7, 2)
    }

    func testAllNoneHourlyIsDroppedAndQAIsStored() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let blank = WinterHourlyRow(key: "k", hour: 1, issuedAt: Date(), model: "nnnn", nws: "nnnn", qa: false)
        await store.upsertHourly(blank, expectedGeneration: store.generation.current())
        let hourlyCount = await store.testingHourlyCount()
        XCTAssertEqual(hourlyCount, 0)
        var sample = row(issued: Date(), old: nil)
        sample.qa = true
        await store.upsertDaily(sample, expectedGeneration: store.generation.current())
        let text = try String(contentsOf: dir.appendingPathComponent(WinterFiles.daily), encoding: .utf8)
        XCTAssertTrue(text.contains("\"qa\":true"))
        XCTAssertFalse(text.contains("\"kuchera\""))
        XCTAssertFalse(text.contains("\"nbm\""))
    }

    func testResetDropsALatchedWrite() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("winter-reset-\(UUID().uuidString)")
        let collector = WinterCollector(directory: dir, client: RecordingHTTPClient { _ in Data("[]".utf8) })
        defer { try? FileManager.default.removeItem(at: dir) }
        await collector.store.testingArmLatch()
        let snapshot = sampleSnapshot()
        let task = Task { await collector.collect(snapshot) { _ in nil } }
        await collector.store.testingWaitUntilLatched()
        await collector.reset()
        await collector.store.testingReleaseLatch()
        await task.value
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(names.filter { $0.hasPrefix("winter-") }.isEmpty)
    }

    func testResetRemovesWrittenWinterFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("winter-wipe-\(UUID().uuidString)")
        let collector = WinterCollector(directory: dir, client: RecordingHTTPClient { _ in Data() })
        defer { try? FileManager.default.removeItem(at: dir) }
        await collector.store.upsertDaily(row(issued: Date(timeIntervalSince1970: 50), old: 1),
                                          expectedGeneration: collector.store.generation.current())
        let hourly = WinterHourlyRow(key: "k", hour: 4, issuedAt: Date(timeIntervalSince1970: 50),
                                     model: "s" + String(repeating: "n", count: 47),
                                     nws: "s" + String(repeating: "n", count: 47), qa: false)
        await collector.store.upsertHourly(hourly, expectedGeneration: collector.store.generation.current())
        try Data("score".utf8).write(to: dir.appendingPathComponent(WinterFiles.scorecardText))
        try Data("{}".utf8).write(to: dir.appendingPathComponent(WinterFiles.scorecardJSON))
        await collector.reset()
        for name in WinterFiles.all {
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path), name)
        }
        let left = await collector.store.testingDailyCount()
        XCTAssertEqual(left, 0)
    }

    func testHourlyFirstIssuanceWins() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = WinterHourlyRow(key: "k", hour: 10, issuedAt: Date(timeIntervalSince1970: 10),
                                    model: "s" + String(repeating: "n", count: 47),
                                    nws: "n" + String(repeating: "s", count: 47), qa: false)
        let second = WinterHourlyRow(key: "k", hour: 10, issuedAt: Date(timeIntervalSince1970: 99),
                                     model: "r" + String(repeating: "n", count: 47),
                                     nws: "z" + String(repeating: "n", count: 47), qa: false)
        await store.upsertHourly(first, expectedGeneration: store.generation.current())
        await store.upsertHourly(second, expectedGeneration: store.generation.current())
        let kept = await store.hourlyRows()
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept[0].model.first, "s")
        XCTAssertEqual(kept[0].issuedAt, first.issuedAt)
    }

    func testForeignGridHostIsNotFetched() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("winter-host-\(UUID().uuidString)")
        let client = RecordingHTTPClient { _ in Data("[]".utf8) }
        let collector = WinterCollector(directory: dir, client: client)
        defer { try? FileManager.default.removeItem(at: dir) }
        let day = WinterDayCandidate(day: "2026-01-20", lead: 1, old7: 1, nbm: nil, kuchera: nil, kucheraSfc: nil,
                                    mix: nil, shown: 1, validHours: nil, applied: false)
        let snapshot = WinterSnapshot(key: "40.7100,-74.0100", timeZoneIdentifier: "America/New_York",
                                     issuedAt: Date(timeIntervalSince1970: 1_769_000_000), gate: true, qa: false,
                                     coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                     forecastGridData: URL(string: "https://example.com/gridpoints/OKX/1,1"),
                                     isUSA: true, measurementEnabled: true, days: [day],
                                     modelKinds: String(repeating: "n", count: 48))
        await collector.collect(snapshot) { _ in nil }
        XCTAssertTrue(client.urls.isEmpty)
    }

    func testRetentionDropsOldTargetDays() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("winter-keep-\(UUID().uuidString)")
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let store = WinterStore(directory: dir, now: { clock.now })
        defer { try? FileManager.default.removeItem(at: dir) }
        var old = row(issued: Date(timeIntervalSince1970: 1_500_000_000), old: 1)
        old.day = "2020-01-01"
        var recent = row(issued: clock.now, old: 2)
        recent.day = "2026-12-01"
        recent.lead = 1
        await store.upsertDaily(old, expectedGeneration: store.generation.current())
        await store.upsertDaily(recent, expectedGeneration: store.generation.current())
        let reloaded = WinterStore(directory: dir, now: { clock.now })
        _ = await reloaded.prepare(expectedGeneration: reloaded.generation.current())
        let days = await reloaded.dailyRows().map(\.day)
        XCTAssertFalse(days.contains("2020-01-01"))
        XCTAssertTrue(days.contains("2026-12-01"))
    }

    func testStaleGenerationDoesNotResurrectAResetRow() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let g0 = store.generation.current()
        _ = await store.prepare(expectedGeneration: g0)
        await store.reset()
        let g1 = store.generation.current()
        var stale = row(issued: Date(timeIntervalSince1970: 10), old: 9)
        stale.day = "2026-01-01"
        var fresh = row(issued: Date(timeIntervalSince1970: 20), old: 2)
        fresh.day = "2026-01-02"
        fresh.lead = 1
        await store.upsertDaily(stale, expectedGeneration: g0)
        await store.writeScorecard(json: Data("{}".utf8), text: "stale", at: Date(timeIntervalSince1970: 10),
                                   expectedGeneration: g0)
        await store.upsertDaily(fresh, expectedGeneration: g1)
        let days = await store.dailyRows().map(\.day)
        XCTAssertEqual(days, ["2026-01-02"])
        let text = try String(contentsOf: dir.appendingPathComponent(WinterFiles.daily), encoding: .utf8)
        XCTAssertFalse(text.contains("2026-01-01"))
        XCTAssertTrue(text.contains("2026-01-02"))
        let age = await store.scorecardAge(now: Date())
        XCTAssertNil(age)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(WinterFiles.scorecardJSON).path))
    }

    func testRenameReplacesTheFileAndDropsLeftoverTemps() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stale = dir.appendingPathComponent("winter-daily.jsonl.tmp-stale")
        try Data("orphan".utf8).write(to: stale)
        await store.upsertDaily(row(issued: Date(timeIntervalSince1970: 5), old: 1),
                                expectedGeneration: store.generation.current())
        var replacement = row(issued: Date(timeIntervalSince1970: 6), old: 3)
        replacement.lead = 1
        replacement.day = "2026-01-21"
        await store.upsertDaily(replacement, expectedGeneration: store.generation.current())
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(names.contains { $0.contains(".tmp-") })
        let text = try String(contentsOf: dir.appendingPathComponent(WinterFiles.daily), encoding: .utf8)
        XCTAssertTrue(text.contains("2026-01-20"))
        XCTAssertTrue(text.contains("2026-01-21"))
        XCTAssertFalse(text.contains("orphan"))
    }

    func testCollectWritesEachChangedFileOnceAndSkipsAnIdleGrid() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("winter-once-\(UUID().uuidString)")
        let client = RecordingHTTPClient { _ in Data("[]".utf8) }
        let issued = Date(timeIntervalSince1970: 1_769_450_400)
        let collector = WinterCollector(directory: dir, client: client, now: { issued })
        defer { try? FileManager.default.removeItem(at: dir) }
        let days = (0..<5).map { lead in
            WinterDayCandidate(day: String(format: "2026-01-%02d", 26 + lead), lead: lead, old7: nil, nbm: nil,
                              kuchera: nil, kucheraSfc: nil, mix: nil, shown: nil, validHours: nil, applied: false)
        }
        let snapshot = WinterSnapshot(key: "40.7100,-74.0100", timeZoneIdentifier: "America/New_York",
                                     issuedAt: issued, gate: false, qa: false,
                                     coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                     forecastGridData: URL(string: "https://api.weather.gov/gridpoints/OKX/1,1"),
                                     isUSA: true, measurementEnabled: true, days: days,
                                     modelKinds: String(repeating: "n", count: 48))
        await collector.collect(snapshot) { _ in WinterStationRef(id: "KPHL") }
        let writes = await collector.store.testingWriteCount()
        XCTAssertEqual(writes, 3)
        XCTAssertFalse(client.urls.contains { $0.host == "api.weather.gov" })
        XCTAssertFalse(client.urls.contains { $0.host == "mesonet.agron.iastate.edu" })
        XCTAssertFalse(client.urls.contains { $0.host == "aviationweather.gov" })
    }

    func testSentinelDefaultsSurviveReset() async throws {
        let name = "skyline-winter-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        defer { suite.removePersistentDomain(forName: name) }
        let saved = Data([9, 8, 7, 6])
        suite.set(saved, forKey: "savedLocations.v1")
        suite.set("canary", forKey: "suite-canary")
        let settings = WinterSettings(defaults: suite, arguments: [])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let collector = WinterCollector(directory: dir, client: RecordingHTTPClient { _ in Data() }, settings: settings)
        defer { try? FileManager.default.removeItem(at: dir) }
        await collector.reset()
        await collector.collect(sampleSnapshot()) { _ in nil }
        XCTAssertEqual(suite.data(forKey: "savedLocations.v1"), saved)
        XCTAssertEqual(suite.string(forKey: "suite-canary"), "canary")
        XCTAssertFalse(SyncDocument.syncedSettingKeys.contains(WinterConstants.totalsKey))
        XCTAssertFalse(SyncDocument.syncedSettingKeys.contains(WinterConstants.measurementKey))
        XCTAssertTrue(WinterConstants.totalsEnabled(defaults: suite))
        suite.set("NO", forKey: WinterConstants.totalsKey)
        XCTAssertFalse(WinterConstants.totalsEnabled(defaults: suite))
        XCTAssertEqual(suite.data(forKey: "savedLocations.v1"), saved)
    }

    private func makeStore() throws -> (WinterStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("winter-\(UUID().uuidString)")
        return (WinterStore(directory: dir), dir)
    }

    private func row(issued: Date, old: Double?, nws: Double? = nil) -> WinterDailyRow {
        WinterDailyRow(key: "40.7100,-74.0100", day: "2026-01-20", lead: 0, issuedAt: issued, hoursElapsed: 1,
                       qa: false, old7: old, nbm: nil, kuchera: nil, kucheraSfc: nil, mix: nil, shown: old,
                       nws: nws, nwsQpfMm: nil, nwsIceMm: nil, validHours: nil, applied: false)
    }

    private func sampleSnapshot() -> WinterSnapshot {
        let day = WinterDayCandidate(day: "2026-01-20", lead: 1, old7: 1, nbm: nil, kuchera: nil, kucheraSfc: nil,
                                    mix: nil, shown: 1, validHours: nil, applied: false)
        return WinterSnapshot(key: "40.7100,-74.0100", timeZoneIdentifier: "America/New_York",
                              issuedAt: Date(timeIntervalSince1970: 1_769_000_000), gate: false, qa: false,
                              coordinate: Coordinate(latitude: 40.71, longitude: -74.01), forecastGridData: nil,
                              isUSA: true, measurementEnabled: true, days: [day], modelKinds: String(repeating: "n", count: 48))
    }
}

final class WinterForecastPathTests: XCTestCase {
    private let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                      coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                      timeZoneIdentifier: "America/New_York", countryCode: "US")
    private let clockTime = Date(timeIntervalSince1970: 1_791_725_400)

    func testSwitchesDefaultOnAndTotalsOffMatchesForcedClosed() async throws {
        let suite = freshSuite()
        defer { suite.removePersistentDomain(forName: suiteName(suite)) }
        XCTAssertTrue(WinterConstants.totalsEnabled(defaults: suite))
        XCTAssertTrue(WinterConstants.measurementEnabled(defaults: suite))
        XCTAssertTrue(WinterConstants.gateOverride(arguments: ["-SkylineWinterGateOverride", "YES"]))
        XCTAssertFalse(WinterConstants.gateOverride(arguments: ["-SkylineWinterGateOverride", "NO"]))
        let off = try await snowfall(totals: false, measurement: false, forceClosed: false, snowyCache: true)
        let closed = try await snowfall(totals: true, measurement: false, forceClosed: true, snowyCache: true)
        let plain = try await snowfall(totals: false, measurement: false, forceClosed: false, snowyCache: false)
        XCTAssertEqual(off.values, plain.values)
        XCTAssertEqual(closed.values, plain.values)
        XCTAssertFalse(off.urls.contains { $0.absoluteString.contains("temperature_850hPa") })
        XCTAssertFalse(off.urls.contains { $0.host == "mesonet.agron.iastate.edu" })
        XCTAssertFalse(off.urls.contains { $0.host == "aviationweather.gov" })
        let legacy = try JSONSerialization.jsonObject(with: off.dailyJSON) as? [[String: Any]]
        XCTAssertFalse(legacy?.contains { $0.keys.contains("legacySnowfallSum") } ?? true)
    }

    func testBothSwitchesOffLeaveNoWinterFileAndNeverLoad() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = freshSuite()
        suite.set(false, forKey: WinterConstants.totalsKey)
        suite.set(false, forKey: WinterConstants.measurementKey)
        let settings = WinterSettings(defaults: suite, arguments: [])
        let client = RecordingHTTPClient { url in try await MockHTTPClient().get(url, headers: [:]) }
        let clock = TestClock(clockTime)
        let verifier = ForecastVerifier(directory: dir, client: client, now: { clock.now }, winterSettings: settings)
        let svc = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                                 verifier: verifier, now: { clock.now }, winterSettings: settings)
        _ = try await svc.report(for: nyc)
        await svc.waitForWinterBackgroundForTesting()
        let loads = await verifier.winter.store.testingLoadCount()
        XCTAssertEqual(loads, 0)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(names.filter { $0.hasPrefix("winter-") }.isEmpty)
        XCTAssertFalse(client.urls.contains { $0.absoluteString.contains("temperature_850hPa") })
        XCTAssertFalse(client.urls.contains { $0.absoluteString.contains("daily.json") })
        XCTAssertFalse(client.urls.contains { $0.host == "aviationweather.gov" })
    }

    func testHungRequestCDoesNotBlockTheForecast() async throws {
        let hang = HangClient(inner: MockHTTPClient())
        defer { hang.resume() }
        let suite = freshSuite()
        let settings = WinterSettings(defaults: suite, arguments: ["-SkylineWinterGateOverride", "YES"])
        let clock = TestClock(clockTime)
        let offSettings = WinterSettings(defaults: freshSuite(), arguments: [])
        offSettings.defaults.set(false, forKey: WinterConstants.totalsKey)
        let offClient = MockHTTPClient()
        let off = WeatherService(client: offClient, cache: ResponseCache(directory: nil, now: { clock.now }),
                                 now: { clock.now }, winterSettings: offSettings)
        let legacy = try await off.report(for: nyc)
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
        XCTAssertEqual(report.daily.map(\.snowfallSum), legacy.daily.map(\.snowfallSum))
        XCTAssertTrue(report.daily.allSatisfy { $0.legacySnowfallSum == nil })
        XCTAssertEqual(report.hourly.map(\.snowfall), legacy.hourly.map(\.snowfall))
        XCTAssertEqual(report.hourly.map(\.precipitationProbability), legacy.hourly.map(\.precipitationProbability))
        XCTAssertEqual(report.hourly.map(\.weatherCode), legacy.hourly.map(\.weatherCode))
    }

    func testForecastDoesNotWaitOnTheStore() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(clockTime)
        let settings = WinterSettings()
        let verifier = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now }, winterSettings: settings)
        await verifier.winter.store.testingArmLatch()
        let svc = WeatherService(client: MockHTTPClient(), cache: ResponseCache(directory: nil, now: { clock.now }),
                                 verifier: verifier, now: { clock.now }, winterSettings: settings)
        _ = try await svc.report(for: nyc)
        let before = await verifier.winter.store.testingLoadCount()
        XCTAssertEqual(before, 0)
        await verifier.winter.store.testingWaitUntilLatched()
        let started = Date()
        _ = await verifier.weightsIfLoaded(VerificationKey.key(for: nyc))
        _ = await verifier.correctionIfLoaded(VerificationKey.key(for: nyc))
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
        let during = await verifier.winter.store.testingLoadCount()
        XCTAssertEqual(during, 0)
        await verifier.winter.store.testingReleaseLatch()
    }

    func testUnloadedVerifierDoesNotFetchAStation() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let client = RecordingHTTPClient { _ in Data("[]".utf8) }
        let verifier = ForecastVerifier(directory: dir, client: client, now: { Date(timeIntervalSince1970: 1_769_900_000) })
        let loadedBefore = await verifier.isLoaded
        XCTAssertFalse(loadedBefore)
        let key = "40.7100,-74.0100"
        let station = await verifier.winterStationIfLoaded(for: key)
        XCTAssertNil(station)
        let loadedAfter = await verifier.isLoaded
        XCTAssertFalse(loadedAfter)
        let day = WinterDayCandidate(day: "2026-01-20", lead: 1, old7: 1, nbm: nil, kuchera: nil, kucheraSfc: nil,
                                    mix: nil, shown: 1, validHours: nil, applied: false)
        let snapshot = WinterSnapshot(key: key, timeZoneIdentifier: "America/New_York",
                                     issuedAt: Date(timeIntervalSince1970: 1_769_900_000), gate: true, qa: false,
                                     coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                     forecastGridData: URL(string: "https://api.weather.gov/gridpoints/OKX/1,1"),
                                     isUSA: true, measurementEnabled: true, days: [day],
                                     modelKinds: "s" + String(repeating: "n", count: 47))
        await verifier.winter.collect(snapshot) { await verifier.winterStationIfLoaded(for: $0) }
        let loadedFinally = await verifier.isLoaded
        XCTAssertFalse(loadedFinally)
        XCTAssertFalse(client.urls.contains { $0.absoluteString.contains("/points") })
        XCTAssertFalse(client.urls.contains { $0.host == "mesonet.agron.iastate.edu" })
        XCTAssertFalse(client.urls.contains { $0.host == "aviationweather.gov" })
    }

    func testProductionDaysObserveYesterdayAndThenWaitAnHour() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_769_450_400))
        let root = try JSONSerialization.jsonObject(with: Fixture.data("winter-iem-daily-samples")) as! [String: Any]
        let pending = try JSONSerialization.data(withJSONObject: root["phl_not_yet_20261128"]!)
        let snow = try JSONSerialization.data(withJSONObject: root["phl_20260125"]!)
        let dailyBody = DailyBody(pending)
        let client = RecordingHTTPClient { url in
            let s = url.absoluteString
            if s.contains("/api/1/station/") { return Data(#"{"data":[{"network":"NY_ASOS"}]}"#.utf8) }
            if s.contains("/daily") { return dailyBody.data }
            return Data("[]".utf8)
        }
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let collector = WinterCollector(directory: dir, client: client, now: { clock.now })
        func snapshot(day: Int) -> WinterSnapshot {
            let days = (0..<5).map { lead in
                WinterDayCandidate(day: String(format: "2026-01-%02d", day + lead), lead: lead, old7: 1, nbm: nil,
                                  kuchera: nil, kucheraSfc: nil, mix: nil, shown: 1, validHours: 24, applied: false)
            }
            return WinterSnapshot(key: "40.7100,-74.0100", timeZoneIdentifier: "America/New_York",
                                 issuedAt: clock.now, gate: false, qa: false,
                                 coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                 forecastGridData: nil, isUSA: true, measurementEnabled: true, days: days,
                                 modelKinds: String(repeating: "n", count: 48))
        }
        await collector.collect(snapshot(day: 26)) { _ in WinterStationRef(id: "KPHL") }
        XCTAssertFalse(client.urls.contains { $0.host == "mesonet.agron.iastate.edu" })
        XCTAssertFalse(client.urls.contains { $0.host == "aviationweather.gov" })
        clock.now = Date(timeIntervalSince1970: 1_769_536_800)
        await collector.collect(snapshot(day: 27)) { _ in WinterStationRef(id: "KPHL") }
        let waiting = await collector.store.obsDailyRows()
        XCTAssertEqual(waiting.map(\.day), ["2026-01-26"])
        XCTAssertNil(waiting.first?.snowIn)
        XCTAssertEqual(waiting.first?.final, false)
        XCTAssertTrue(client.urls.contains { $0.host == "mesonet.agron.iastate.edu" })
        XCTAssertTrue(client.urls.contains { $0.host == "aviationweather.gov" })
        let after = client.urls.count
        clock.now = Date(timeIntervalSince1970: 1_769_536_800 + 600)
        await collector.collect(snapshot(day: 27)) { _ in WinterStationRef(id: "KPHL") }
        let extra = client.urls.dropFirst(after)
        XCTAssertFalse(extra.contains { $0.host == "mesonet.agron.iastate.edu" || $0.host == "aviationweather.gov" })
        dailyBody.data = snow
        clock.now = Date(timeIntervalSince1970: 1_769_536_800 + 3600)
        await collector.collect(snapshot(day: 27)) { _ in WinterStationRef(id: "KPHL") }
        let settled = await collector.store.obsDailyRows()
        XCTAssertEqual(settled.first?.snowIn, 15.1)
        XCTAssertEqual(settled.first?.final, true)
    }

    private final class DailyBody: @unchecked Sendable {
        var data: Data
        init(_ data: Data) { self.data = data }
    }

    func testGridTypesOnlyTheCurrentIssuanceHour() async throws {
        let issued = Date(timeIntervalSince1970: 1_769_450_400)
        let grid = Data(#"{"properties":{"snowfallAmount":{"uom":"wmoUnit:mm","values":[]},"iceAccumulation":{"uom":"wmoUnit:mm","values":[]},"quantitativePrecipitation":{"uom":"wmoUnit:mm","values":[]},"weather":{"values":[{"validTime":"2026-01-26T18:00:00+00:00/PT48H","value":[{"weather":"snow"}]}]}}}"#.utf8)
        let client = RecordingHTTPClient { url in
            url.host == "api.weather.gov" ? grid : Data("[]".utf8)
        }
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let collector = WinterCollector(directory: dir, client: client, now: { issued })
        let current = Int(issued.timeIntervalSince1970 / 3600)
        let older = WinterHourlyRow(key: "40.7100,-74.0100", hour: current - 48,
                                   issuedAt: issued.addingTimeInterval(-48 * 3600),
                                   model: "r" + String(repeating: "n", count: 47),
                                   nws: String(repeating: "n", count: 48), qa: false)
        await collector.store.upsertHourly(older, expectedGeneration: collector.store.generation.current())
        let day = WinterDayCandidate(day: "2026-01-26", lead: 0, old7: 1, nbm: nil, kuchera: nil, kucheraSfc: nil,
                                    mix: nil, shown: 1, validHours: 24, applied: false)
        let snapshot = WinterSnapshot(key: "40.7100,-74.0100", timeZoneIdentifier: "America/New_York",
                                     issuedAt: issued, gate: true, qa: false,
                                     coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                     forecastGridData: URL(string: "https://api.weather.gov/gridpoints/OKX/1,1"),
                                     isUSA: true, measurementEnabled: true, days: [day],
                                     modelKinds: "s" + String(repeating: "n", count: 47))
        await collector.collect(snapshot) { _ in nil }
        let rows = await collector.store.hourlyRows()
        let old = try XCTUnwrap(rows.first { $0.hour == current - 48 })
        let now = try XCTUnwrap(rows.first { $0.hour == current })
        XCTAssertTrue(old.nws.allSatisfy { $0 == "n" })
        XCTAssertEqual(now.nws.first, "s")
        XCTAssertEqual(client.urls.filter { $0.host == "api.weather.gov" }.count, 1)
    }

    func testEmptyOrUnparseableIEMFinalizesAndStaysBounded() async throws {
        let ny = TimeZone(identifier: "America/New_York")!
        let clock = TestClock(WinterDates.startOfDay("2026-01-23", timeZone: ny)!.addingTimeInterval(15 * 3600))
        let client = RecordingHTTPClient { url in
            let s = url.absoluteString
            if s.contains("/api/1/station/") { return Data(#"{"data":[{"network":"NY_ASOS"}]}"#.utf8) }
            if s.contains("date=2026-01-19") { return Data(#"{"data":[]}"#.utf8) }
            if s.contains("date=2026-01-20") { return Data("not-json".utf8) }
            return Data(#"{"data":[{"snow":1.0,"precip":0.2}]}"#.utf8)
        }
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let collector = WinterCollector(directory: dir, client: client, now: { clock.now })
        let key = "40.7100,-74.0100"
        func seed(_ day: String) async {
            let row = WinterDailyRow(key: key, day: day, lead: 0, issuedAt: clock.now, hoursElapsed: 1, qa: false,
                                    old7: 1, nbm: nil, kuchera: nil, kucheraSfc: nil, mix: nil, shown: 1,
                                    nws: nil, nwsQpfMm: nil, nwsIceMm: nil, validHours: 24, applied: false)
            await collector.store.upsertDaily(row, expectedGeneration: collector.store.generation.current())
        }
        await seed("2026-01-01")
        await seed("2026-01-19")
        await seed("2026-01-20")
        func snapshot() -> WinterSnapshot {
            let today = WinterDates.dayString(clock.now, timeZone: ny)
            let day = WinterDayCandidate(day: today, lead: 0, old7: nil, nbm: nil, kuchera: nil, kucheraSfc: nil,
                                        mix: nil, shown: nil, validHours: nil, applied: false)
            return WinterSnapshot(key: key, timeZoneIdentifier: "America/New_York", issuedAt: clock.now,
                                 gate: false, qa: false, coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                 forecastGridData: nil, isUSA: true, measurementEnabled: true, days: [day],
                                 modelKinds: String(repeating: "n", count: 48))
        }
        await collector.collect(snapshot()) { _ in WinterStationRef(id: "KPHL") }
        let obs = await collector.store.obsDailyRows()
        for day in ["2026-01-19", "2026-01-20"] {
            let row = try XCTUnwrap(obs.first { $0.day == day })
            XCTAssertNil(row.snowIn)
            XCTAssertTrue(row.final)
        }
        XCTAssertFalse(obs.contains { $0.day == "2026-01-01" })
        XCTAssertFalse(client.urls.contains { $0.absoluteString.contains("date=2026-01-01") })
        let firstDaily = client.urls.filter { $0.absoluteString.contains("daily.json") }.count
        XCTAssertEqual(firstDaily, 4)
        for _ in 0..<48 {
            clock.now = clock.now.addingTimeInterval(3600)
            await collector.collect(snapshot()) { _ in WinterStationRef(id: "KPHL") }
        }
        let daily = client.urls.filter { $0.absoluteString.contains("daily.json") }
        XCTAssertLessThanOrEqual(daily.count, 12)
        let again19 = daily.filter { $0.absoluteString.contains("date=2026-01-19") }.count
        let again20 = daily.filter { $0.absoluteString.contains("date=2026-01-20") }.count
        XCTAssertEqual(again19, 2)
        XCTAssertEqual(again20, 2)
        XCTAssertFalse(daily.contains { $0.absoluteString.contains("date=2026-01-01") })
    }

    func testIceSamplesSkipQARows() async throws {
        let ny = TimeZone(identifier: "America/New_York")!
        let issued = WinterDates.startOfDay("2026-01-23", timeZone: ny)!
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let collector = WinterCollector(directory: dir, client: RecordingHTTPClient { _ in Data("[]".utf8) }, now: { issued })
        let key = "40.7100,-74.0100"
        func daily(day: String, qa: Bool) -> WinterDailyRow {
            WinterDailyRow(key: key, day: day, lead: 0, issuedAt: issued, hoursElapsed: 1, qa: qa,
                          old7: 1, nbm: nil, kuchera: nil, kucheraSfc: nil, mix: nil, shown: 1,
                          nws: nil, nwsQpfMm: nil, nwsIceMm: 4, validHours: 24, applied: false)
        }
        await collector.store.upsertDaily(daily(day: "2026-01-20", qa: true),
                                         expectedGeneration: collector.store.generation.current())
        await collector.store.upsertDaily(daily(day: "2026-01-21", qa: false),
                                         expectedGeneration: collector.store.generation.current())
        let live = WinterDates.startOfDay("2026-01-21", timeZone: ny)!.addingTimeInterval(18 * 3600)
        await collector.store.mergeObsHourly(key: key, issuedAt: issued,
                                             hours: [String(Int(live.timeIntervalSince1970)): "z"],
                                             expectedGeneration: collector.store.generation.current())
        let day = WinterDayCandidate(day: "2026-01-23", lead: 0, old7: nil, nbm: nil, kuchera: nil, kucheraSfc: nil,
                                    mix: nil, shown: nil, validHours: nil, applied: false)
        let snapshot = WinterSnapshot(key: key, timeZoneIdentifier: "America/New_York", issuedAt: issued,
                                     gate: false, qa: false, coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                     forecastGridData: nil, isUSA: true, measurementEnabled: true, days: [day],
                                     modelKinds: String(repeating: "n", count: 48))
        await collector.collect(snapshot) { _ in nil }
        let text = try String(contentsOf: dir.appendingPathComponent(WinterFiles.scorecardText), encoding: .utf8)
        XCTAssertTrue(text.contains("ice hit=1 miss=0 fa=0"))
    }

    func testUSStationUsesNWSIdAndEmptyIEMTriesTheNextId() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try JSONSerialization.jsonObject(with: Fixture.data("winter-iem-daily-samples")) as! [String: Any]
        let empty = try JSONSerialization.data(withJSONObject: root["fai_wrong_id_empty"]!)
        let snow = try JSONSerialization.data(withJSONObject: root["phl_20260125"]!)
        let client = RecordingHTTPClient { url in
            let s = url.absoluteString
            if s.contains("/api/1/station/") { return Data(#"{"data":[{"network":"NY_ASOS"}]}"#.utf8) }
            if s.contains("station=PHL") { return empty }
            if s.contains("station=KPHL") { return snow }
            return Data("[]".utf8)
        }
        let clock = Date(timeIntervalSince1970: 1_769_500_000)
        let verifier = ForecastVerifier(directory: dir, client: client, now: { clock })
        let key = "40.7100,-74.0100"
        await verifier.testingPrepareWinterStation(key: key, stationID: "KPHL", unitedStates: true)
        let day = WinterDayCandidate(day: "2026-01-25", lead: 2, old7: 1, nbm: nil, kuchera: nil, kucheraSfc: nil,
                                    mix: nil, shown: 1, validHours: nil, applied: false)
        let snapshot = WinterSnapshot(key: key, timeZoneIdentifier: "America/New_York", issuedAt: clock,
                                     gate: false, qa: false, coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                     forecastGridData: nil, isUSA: true, measurementEnabled: true, days: [day],
                                     modelKinds: String(repeating: "n", count: 48))
        await verifier.winter.collect(snapshot) { await verifier.winterStationIfLoaded(for: $0) }
        XCTAssertTrue(client.urls.contains { $0.absoluteString.contains("station=PHL") })
        XCTAssertTrue(client.urls.contains { $0.absoluteString.contains("station=KPHL") })
        XCTAssertFalse(client.urls.contains { $0.absoluteString.contains("/points") })
        let obs = await verifier.winter.store.obsDailyRows()
        XCTAssertEqual(obs.first?.snowIn, 15.1)
        XCTAssertEqual(obs.first?.final, true)
    }

    func testNonUSKeyUsesBenchmarkStation() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let verifier = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { Date() })
        let key = "48.8500,2.3500"
        await verifier.testingPrepareWinterStation(key: key, stationID: "LFPB", unitedStates: false,
                                                  coordinate: Coordinate(latitude: 48.85, longitude: 2.35))
        let ref = await verifier.winterStationIfLoaded(for: key)
        XCTAssertEqual(ref?.id, "LFPB")
        XCTAssertEqual(WinterObservations.stationIDCandidates("LFPB"), ["LFPB"])
    }

    func testStaleCachedCAppliesWhileDailyLimitedWithoutAProbe() async throws {
        let clock = TestClock(clockTime)
        let cache = ResponseCache(directory: nil, now: { clock.now })
        let suite = freshSuite()
        let settings = WinterSettings(defaults: suite, arguments: ["-SkylineWinterGateOverride", "YES"])
        let client = RecordingHTTPClient { url in try await MockHTTPClient().get(url, headers: [:]) }
        let primer = WeatherService(client: client, cache: cache, now: { clock.now },
                                    winterSettings: WinterSettings(defaults: freshSuite()))
        let legacy = try await primer.report(for: nyc)
        let body = try snowyC(covering: legacy.daily)
        let url = Endpoints.openMeteoWinter(nyc.coordinate.rounded, inCONUS: nyc.isInCONUS)
        clock.now = clockTime.addingTimeInterval(-2 * 3600)
        await cache.store(body, for: url.absoluteString)
        clock.now = clockTime
        let before = client.urls.count
        let svc = WeatherService(client: client, cache: cache, now: { clock.now }, winterSettings: settings)
        await svc.setDailyLimitForTesting(OpenMeteoQuota.forecastHost, until: clockTime.addingTimeInterval(86400))
        let report = try await svc.report(for: nyc)
        await svc.waitForWinterBackgroundForTesting()
        let winterHits = client.urls.dropFirst(before).filter { $0.absoluteString.contains("temperature_850hPa") }
        XCTAssertTrue(winterHits.isEmpty)
        XCTAssertNotEqual(report.daily.first?.snowfallSum, legacy.daily.first?.snowfallSum)
        XCTAssertEqual(report.daily.first?.legacySnowfallSum, legacy.daily.first?.snowfallSum)
        let caption = HourlyDisplay.dailyCaption(weatherCode: 71, snowfallSum: report.daily.first?.snowfallSum,
                                                 precipitationProbability: 40, units: .imperial)
        let oldCaption = HourlyDisplay.dailyCaption(weatherCode: 71, snowfallSum: legacy.daily.first?.snowfallSum,
                                                    precipitationProbability: 40, units: .imperial)
        XCTAssertNotEqual(caption, oldCaption)
    }

    func testRequestCOlderThanThreeHoursStaysLegacy() async throws {
        let clock = TestClock(clockTime)
        let cache = ResponseCache(directory: nil, now: { clock.now })
        let client = RecordingHTTPClient { url in try await MockHTTPClient().get(url, headers: [:]) }
        let primer = WeatherService(client: client, cache: cache, now: { clock.now })
        let legacy = try await primer.report(for: nyc)
        let body = try snowyC(covering: legacy.daily)
        let url = Endpoints.openMeteoWinter(nyc.coordinate.rounded, inCONUS: nyc.isInCONUS)
        clock.now = clockTime.addingTimeInterval(-4 * 3600)
        await cache.store(body, for: url.absoluteString)
        clock.now = clockTime
        let settings = WinterSettings(defaults: freshSuite(), arguments: ["-SkylineWinterGateOverride", "YES"])
        let svc = WeatherService(client: client, cache: cache, now: { clock.now }, winterSettings: settings)
        let report = try await svc.report(for: nyc)
        XCTAssertEqual(report.daily.first?.snowfallSum, legacy.daily.first?.snowfallSum)
        XCTAssertNil(report.daily.first?.legacySnowfallSum)
    }

    func testBackoffDoesNotSleepAndAScorecardStaysShort() async throws {
        let clock = TestClock(clockTime)
        let suite = freshSuite()
        let settings = WinterSettings(defaults: suite, arguments: ["-SkylineWinterGateOverride", "YES"])
        let client = RecordingHTTPClient { url in try await MockHTTPClient().get(url, headers: [:]) }
        let cache = ResponseCache(directory: nil, now: { clock.now })
        let primer = WeatherService(client: client, cache: cache, now: { clock.now }, winterSettings: settings)
        _ = try await primer.report(for: nyc)
        let svc = WeatherService(client: client, cache: cache, now: { clock.now }, winterSettings: settings)
        let counter = SleepCounter()
        await svc.setBackoffSleep { _ in counter.bump() }
        await svc.setBackoffForTesting("api.open-meteo.com", until: clockTime.addingTimeInterval(3600))
        _ = try await svc.report(for: nyc)
        await svc.waitForWinterBackgroundForTesting()
        XCTAssertEqual(counter.n, 0)
        let report = WinterScorer.report(samples: [])
        XCTAssertLessThanOrEqual(report.text.split(separator: "\n").count, 80)
        XCTAssertTrue(report.text.contains("kucheraSfc"))
    }

    func testAbsorbBumpsTheGeneration() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let verifier = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { Date() })
        let before = verifier.winter.store.generation.current()
        let reset = AccuracyReset(generation: 1, at: Date())
        _ = await verifier.absorb(AccuracyFile(reset: reset, pairs: []))
        XCTAssertGreaterThan(verifier.winter.store.generation.current(), before)
    }

    private struct SnowResult {
        var values: [Double?]
        var urls: [URL]
        var dailyJSON: Data
    }

    private func snowfall(totals: Bool, measurement: Bool, forceClosed: Bool, snowyCache: Bool) async throws -> SnowResult {
        let clock = TestClock(clockTime)
        let suite = freshSuite()
        if !totals { suite.set(false, forKey: WinterConstants.totalsKey) }
        if !measurement { suite.set(false, forKey: WinterConstants.measurementKey) }
        let settings = WinterSettings(defaults: suite, arguments: [])
        let client = RecordingHTTPClient { url in try await MockHTTPClient().get(url, headers: [:]) }
        let cache = ResponseCache(directory: nil, now: { clock.now })
        let dir = tempDir()
        let verifier = ForecastVerifier(directory: dir, client: client, now: { clock.now }, winterSettings: settings)
        let svc = WeatherService(client: client, cache: cache, verifier: verifier, now: { clock.now }, winterSettings: settings)
        if forceClosed { await svc.setValueForTestForceClosed() }
        if snowyCache {
            let primer = try await svc.report(for: nyc)
            let body = try snowyC(covering: primer.daily)
            let url = Endpoints.openMeteoWinter(nyc.coordinate.rounded, inCONUS: true)
            await cache.store(body, for: url.absoluteString)
        }
        let report = try await svc.report(for: nyc)
        await svc.waitForWinterBackgroundForTesting()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SnowResult(values: report.daily.map(\.snowfallSum), urls: client.urls,
                          dailyJSON: try encoder.encode(report.daily))
    }

    private func snowyC(covering daily: [DailyForecast]) throws -> Data {
        let tz = TimeZone(identifier: "America/New_York")!
        var times: [Double] = []
        for day in daily.prefix(5) {
            for hour in 1...24 {
                times.append(day.date.addingTimeInterval(Double(hour) * 3600).timeIntervalSince1970)
            }
        }
        let n = times.count
        let cold = Array(repeating: -12.0, count: n)
        var hourly: [String: [Double]] = [
            "time": times,
            "snowfall_gfs_seamless": Array(repeating: 8, count: n),
            "snowfall_icon_seamless": Array(repeating: 8, count: n),
            "snowfall_ncep_nbm_conus": Array(repeating: 8, count: n),
        ]
        for model in ["gfs_seamless", "icon_seamless", "ecmwf_ifs025"] {
            hourly["temperature_850hPa_\(model)"] = cold
            hourly["temperature_700hPa_\(model)"] = cold
            hourly["temperature_500hPa_\(model)"] = cold
        }
        _ = tz
        let body: [String: Any] = ["latitude": 40.71, "longitude": -74.01, "timezone": "America/New_York",
                                   "utc_offset_seconds": -14400, "hourly": hourly]
        return try JSONSerialization.data(withJSONObject: body)
    }

    private func freshSuite() -> UserDefaults {
        let name = "skyline-winter-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        suite.set(name, forKey: "suite-name-marker")
        return suite
    }

    private func suiteName(_ suite: UserDefaults) -> String {
        suite.string(forKey: "suite-name-marker") ?? ""
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("winter-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private final class SleepCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var n: Int { lock.lock(); defer { lock.unlock() }; return value }
    func bump() { lock.lock(); value += 1; lock.unlock() }
}

private extension WeatherService {
    func setValueForTestForceClosed() {
        testForceWinterGateClosed = true
    }
}

private final class HangClient: HTTPClient, @unchecked Sendable {
    let inner: HTTPClient
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    init(inner: HTTPClient) { self.inner = inner }
    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        if url.absoluteString.contains("temperature_850hPa") {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock()
                continuation = c
                lock.unlock()
            }
            return Data("{}".utf8)
        }
        return try await inner.get(url, headers: headers)
    }
    func resume() {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume()
    }
}
