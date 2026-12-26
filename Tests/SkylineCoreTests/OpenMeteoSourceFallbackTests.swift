import XCTest
@testable import SkylineCore

/// Open-Meteo 503 / backoff must not present a stale pair as a live blend (plan T1–T8, lock A1–A12).
final class OpenMeteoSourceFallbackTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_791_725_400)
    let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                              coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                              timeZoneIdentifier: "America/New_York")
    let paris = WeatherLocation(name: "Paris", country: "France",
                                coordinate: Coordinate(latitude: 48.85, longitude: 2.35),
                                timeZoneIdentifier: "Europe/Paris")

    final class ScriptClient: HTTPClient, @unchecked Sendable {
        let inner = MockHTTPClient()
        private let lock = NSLock()
        private var _forecastGets = 0
        private var _metGets = 0
        private var _aqGets = 0
        private var _winterGets = 0
        private var _urls: [String] = []
        var omDown = false
        var metBody: Data?
        var metFails = false
        var forecastGets: Int { lock.lock(); defer { lock.unlock() }; return _forecastGets }
        var metGets: Int { lock.lock(); defer { lock.unlock() }; return _metGets }
        var aqGets: Int { lock.lock(); defer { lock.unlock() }; return _aqGets }
        var winterGets: Int { lock.lock(); defer { lock.unlock() }; return _winterGets }
        var urls: [String] { lock.lock(); defer { lock.unlock() }; return _urls }

        func get(_ url: URL, headers: [String: String]) async throws -> Data {
            let host = url.host?.lowercased() ?? ""
            let absolute = url.absoluteString
            lock.lock()
            _urls.append(absolute)
            if host == OpenMeteoQuota.forecastHost {
                if absolute.contains("temperature_850hPa") { _winterGets += 1 }
                else { _forecastGets += 1 }
                let down = omDown
                lock.unlock()
                if down { throw HTTPError.throttled(503, url, retryAfter: 60) }
            } else if host == OpenMeteoQuota.airQualityHost {
                _aqGets += 1
                lock.unlock()
            } else if host == "api.met.no" {
                _metGets += 1
                let body = metBody
                let fails = metFails
                lock.unlock()
                if fails { throw URLError(.timedOut) }
                if let body { return body }
            } else {
                lock.unlock()
            }
            return try await inner.get(url, headers: [:])
        }
    }

    func make(client: ScriptClient, clock: TestClock, fallback: Bool = true,
              directory: URL? = nil, historyDir: URL? = nil) -> WeatherService {
        let verifier = directory.map {
            ForecastVerifier(directory: $0, client: client, now: { clock.now },
                             launchArguments: ["-SkylineAccuracyMeasurement", "NO"])
        }
        let history = historyDir.map { ForecastHistory(directory: $0) }
        return WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock.now }),
                              verifier: verifier, history: history, now: { clock.now },
                              sourceFallbackEnabled: { fallback })
    }

    func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("om-fallback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: T1 / A1 / A2 / A5 / A7

    func testT1StaleUSCacheUsesNWSNotTheOpenMeteoBlend() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        let root = try scratch()
        let verify = root.appendingPathComponent("verification")
        let historyDir = root.appendingPathComponent("history")
        let s = make(client: client, clock: clock, directory: verify, historyDir: historyDir)
        let seeded = try await s.report(for: nyc)
        let omTime = try XCTUnwrap(seeded.forecastAsOf)
        clock.now = t0.addingTimeInterval(20 * 60)
        let history = ForecastHistory(directory: historyDir)
        let historyCount = await history.count(VerificationKey.key(for: nyc))
        let before = try await stableDigest(verify)
        let historyBefore = try directoryDigest(historyDir)
        client.omDown = true
        let metBefore = client.metGets
        let r = try await s.report(for: nyc)
        await s.waitForSourceFallbackVerificationForTesting()
        let after = try await stableDigest(verify)

        XCTAssertEqual(r.forecastMode, .nwsOnly)
        XCTAssertEqual(r.fallbackCause, .busy)
        XCTAssertNotEqual(r.fallbackCause, .dailyLimit)
        XCTAssertFalse(r.isOfflineFallback)
        XCTAssertTrue(r.minutely.isEmpty)
        XCTAssertTrue(r.modelSeries.isEmpty)
        XCTAssertEqual(r.openMeteoDegraded, true)
        XCTAssertEqual(client.metGets, metBefore, "a US city does not GET MET Norway")
        XCTAssertFalse(r.daily.contains { $0.snowfallSum != nil })
        XCTAssertFalse(r.hourly.contains { $0.snowfall != nil })
        XCTAssertNil(r.winterStorm)

        let parts = try nwsParts(now: clock.now, storedAt: r.dataAsOf)
        XCTAssertEqual(r.current, parts.current)
        XCTAssertEqual(r.hourly, parts.hourly)
        XCTAssertEqual(r.daily.map(\.date), parts.daily.map(\.date))
        XCTAssertEqual(r.daily.map(\.high), parts.daily.map(\.high))
        XCTAssertEqual(r.daily.map(\.low), parts.daily.map(\.low))
        XCTAssertEqual(r.dataAsOf, r.nwsAsOf)
        XCTAssertNotEqual(r.dataAsOf, omTime)
        XCTAssertEqual(r.forecastAsOf, omTime, "forecastAsOf stays the Open-Meteo download")
        XCTAssertEqual(r.freshnessDate, r.dataAsOf)
        XCTAssertEqual(r.sourceNotice, SourceFallbackCopy.showingNWS(updated: r.dataAsOf, timeZone: r.timeZone, locale: .current))
        XCTAssertFalse(r.sourceNotice?.contains("Offline") ?? true)
        XCTAssertFalse(r.sourceNotice?.hasPrefix(OpenMeteoQuota.messagePrefix) ?? true)
        let historyAfter = await ForecastHistory(directory: historyDir).count(VerificationKey.key(for: nyc))
        XCTAssertEqual(historyAfter, historyCount,
                       "a fallback report records no issuance history")
        XCTAssertEqual(after, before, "verification bytes unchanged aside from the benchmark seed")
        XCTAssertEqual(try directoryDigest(historyDir), historyBefore)

        let snap = WidgetSnapshot(report: r, locationName: nyc.name, units: .metric, now: clock.now)
        XCTAssertEqual(snap.dataTime, r.freshnessDate)
        XCTAssertTrue(snap.minutely.isEmpty)
        XCTAssertEqual(snap.temperature, parts.current.temperature)
        XCTAssertNotEqual(snap.temperature, seeded.current.temperature)
    }

    func testT1NoCacheAndExpiredCacheStillUseLiveNWS() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        client.omDown = true
        let cold = make(client: client, clock: clock)
        let first = try await cold.report(for: nyc)
        XCTAssertEqual(first.forecastMode, .nwsOnly)
        XCTAssertNil(first.forecastAsOf)
        XCTAssertEqual(first.fallbackCause, .busy)
        XCTAssertFalse(first.isOfflineFallback)
        XCTAssertTrue(first.minutely.isEmpty)
        XCTAssertNotNil(first.airQuality, "air quality is a different host")

        // The OM pair is older than 12 h, but `now` stays where the NWS fixture is still recent.
        let seededClient = ScriptClient(), seededClock = TestClock(t0.addingTimeInterval(-WeatherService.MaxStale.forecast - 60))
        let seeded = make(client: seededClient, clock: seededClock)
        _ = try await seeded.report(for: nyc)
        seededClock.now = t0
        seededClient.omDown = true
        let expired = try await seeded.report(for: nyc)
        XCTAssertEqual(expired.forecastMode, .nwsOnly)
        XCTAssertNil(expired.forecastAsOf, "a pair older than 12 h is not reused")
        XCTAssertFalse(expired.isOfflineFallback)
        XCTAssertTrue(expired.minutely.isEmpty)
    }

    func testT2FreshCacheStaysBlendWhileTheHostIsDegraded() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        let s = make(client: client, clock: clock)
        let seeded = try await s.report(for: nyc)
        clock.now = t0.addingTimeInterval(2 * 60)
        let retry = clock.now.addingTimeInterval(90)
        await s.setBackoffForTesting(OpenMeteoQuota.forecastHost, until: retry)
        let gets = client.forecastGets
        let r = try await s.report(for: nyc)
        XCTAssertEqual(r.forecastMode, .blend)
        XCTAssertNotEqual(r.forecastMode, .nwsOnly)
        XCTAssertFalse(r.isOfflineFallback)
        // The cached pair is not refetched, but the headline follows the clock (#6), two minutes on.
        let headline = try XCTUnwrap(ForecastBlender.temperature(at: clock.now, hourly: r.hourly))
        XCTAssertEqual(r.current.temperature, headline.temperature, accuracy: 1e-9)
        XCTAssertEqual(r.openMeteoDegraded, true)
        XCTAssertFalse(r.suppressesOpenMeteoModels)
        XCTAssertEqual(r.sourceNotice, SourceFallbackCopy.busy(until: retry, timeZone: r.timeZone, locale: .current))
        XCTAssertTrue(r.sourceNotice?.hasPrefix(SourceFallbackCopy.busyPrefix) ?? false)
        XCTAssertFalse(r.sourceNotice?.contains("Offline") ?? true)
        XCTAssertEqual(client.forecastGets, gets, "a TTL hit does not GET, but backoff still marks the host down")
        let snap = WidgetSnapshot(report: r, locationName: nyc.name, units: .metric, now: clock.now)
        XCTAssertEqual(snap.dataTime, r.fetchedAt, "a live blend still uses fetchedAt")
    }

    func testT3RecoveryClearsTheIndicator() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        let s = make(client: client, clock: clock)
        _ = try await s.report(for: nyc)
        clock.now = t0.addingTimeInterval(20 * 60)
        client.omDown = true
        let down = try await s.report(for: nyc)
        XCTAssertEqual(down.forecastMode, .nwsOnly)
        let backoff = await s.backoff(for: OpenMeteoQuota.forecastHost)
        let until = try XCTUnwrap(backoff)
        client.omDown = false
        clock.now = until.addingTimeInterval(1)
        let back = try await s.report(for: nyc)
        XCTAssertEqual(back.forecastMode, .blend)
        XCTAssertNil(back.sourceNotice)
        XCTAssertNil(back.openMeteoDegraded)
        XCTAssertFalse(back.isOfflineFallback)
        XCTAssertNotEqual(back.current.temperature, down.current.temperature)
        let cleared = await s.backoff(for: OpenMeteoQuota.forecastHost)
        XCTAssertNil(cleared)
    }

    func testT4KillSwitchRestoresTheStaleBlend() async throws {
        func capture() async throws -> WeatherReport {
            let client = ScriptClient(), clock = TestClock(t0)
            let s = make(client: client, clock: clock, fallback: false)
            _ = try await s.report(for: nyc)
            clock.now = t0.addingTimeInterval(20 * 60)
            client.omDown = true
            return try await s.report(for: nyc)
        }
        let baseline = try await capture()
        let again = try await capture()
        XCTAssertEqual(baseline.forecastMode, .blend)
        XCTAssertTrue(baseline.isOfflineFallback)
        XCTAssertNil(baseline.sourceNotice)
        XCTAssertNil(baseline.openMeteoDegraded)
        XCTAssertNil(baseline.nwsAsOf)
        XCTAssertEqual(baseline.fallbackCause, .busy)
        XCTAssertEqual(again.forecastMode, baseline.forecastMode)
        XCTAssertEqual(again.isOfflineFallback, baseline.isOfflineFallback)
        XCTAssertEqual(again.fallbackCause, baseline.fallbackCause)
        XCTAssertEqual(again.current, baseline.current)
        XCTAssertEqual(again.hourly, baseline.hourly)
        XCTAssertEqual(again.daily, baseline.daily)
        XCTAssertEqual(again.minutely, baseline.minutely)
        XCTAssertEqual(again.modelSeries, baseline.modelSeries)
        XCTAssertEqual(again.forecastAsOf, baseline.forecastAsOf)
        XCTAssertEqual(again.dataAsOf, baseline.dataAsOf)
        XCTAssertFalse(again.minutely.isEmpty)
    }

    func testT5NonUSUsesMETAndDoesNotInventSnowOrMinutely() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        let s = make(client: client, clock: clock)
        let seeded = try await s.report(for: paris)
        clock.now = t0.addingTimeInterval(20 * 60)
        client.omDown = true
        client.metBody = metBody(at: clock.now, symbol: "clearsky_day", temperature: 9.5, windMS: 2, precip: 1.2)
        let r = try await s.report(for: paris)
        XCTAssertEqual(r.forecastMode, .metNorwayOnly)
        XCTAssertEqual(r.current.temperature, 9.5, accuracy: 0.01)
        XCTAssertEqual(r.current.weatherCode, 0)
        XCTAssertEqual(try XCTUnwrap(r.current.windSpeed), 7.2, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(r.current.precipitation), 1.2, accuracy: 0.01)
        XCTAssertNil(r.current.humidity, "MET Norway's compact forecast has none: a gap, not 0 %")
        XCTAssertNil(r.current.dewPoint)
        XCTAssertNil(r.current.pressure)
        XCTAssertNil(r.current.uvIndex)
        XCTAssertNil(r.current.windGust)
        XCTAssertTrue(r.minutely.isEmpty)
        XCTAssertTrue(r.modelSeries.isEmpty)
        XCTAssertTrue(r.hourly.allSatisfy { $0.precipitationProbability == nil && $0.snowfall == nil })
        XCTAssertTrue(r.daily.allSatisfy { $0.snowfallSum == nil && $0.precipitationSum == nil && $0.precipitationProbability == nil })
        XCTAssertEqual(r.freshnessDate, r.dataAsOf)
        XCTAssertEqual(r.metAsOf, r.dataAsOf)
        XCTAssertNotEqual(r.forecastAsOf, seeded.forecastAsOf.map { _ in r.dataAsOf })
        XCTAssertEqual(r.sourceNotice, SourceFallbackCopy.showingMET(updated: r.dataAsOf, timeZone: r.timeZone, locale: .current))
        XCTAssertEqual(SourceLabels.attribution(r), METNorwayClient.attribution)
        XCTAssertFalse(r.sourceNotice?.contains("Offline") ?? true)
        XCTAssertGreaterThan(client.metGets, 0)

        client.metFails = true
        clock.now = clock.now.addingTimeInterval(20 * 60)
        let saved = try await s.report(for: paris)
        XCTAssertEqual(saved.forecastMode, .blend)
        XCTAssertTrue(saved.isOfflineFallback)
        XCTAssertEqual(saved.openMeteoDegraded, true)
        XCTAssertNil(saved.sourceNotice)
        XCTAssertTrue(saved.modelSeries.isEmpty)
        XCTAssertTrue(saved.suppressesOpenMeteoModels)
        XCTAssertTrue(saved.daily.allSatisfy { $0.snowfallSum == nil })
        let route = SourceFallbackRoute.decide(degraded: true, isOfflineFallback: saved.isOfflineFallback,
                                               fallbackCause: saved.fallbackCause, dailyLimitUntil: nil)
        XCTAssertTrue(route.savedData)
        XCTAssertFalse(route.liveSourceFallback)
        let follow = RefreshBookkeeping.afterReport(isOfflineFallback: true, cause: saved.fallbackCause, backoffUntil: nil)
        XCTAssertEqual(follow.message, saved.fallbackCause == .offline
                       ? RefreshBookkeeping.offlineSavedMessage : RefreshBookkeeping.savedDataMessage)
        XCTAssertFalse(follow.message.contains("Offline") && saved.fallbackCause != .offline)
    }

    func testT6FooterUsesEachSourceClock() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        let s = make(client: client, clock: clock)
        let live = try await s.report(for: nyc)
        XCTAssertEqual(SourceLabels.attribution(live), SourceLabels.openMeteoAttribution)
        XCTAssertTrue(SourceLabels.headline(live).hasPrefix("Blended forecast from "))
        clock.now = t0.addingTimeInterval(20 * 60)
        client.omDown = true
        let r = try await s.report(for: nyc)
        let line = SourceLabels.perSourceLine(r, timeZone: r.timeZone, locale: .current)
        let nwsClock = UserFacingError.clockTime(r.dataAsOf, timeZone: r.timeZone, locale: .current)
        let omClock = UserFacingError.clockTime(try XCTUnwrap(r.forecastAsOf), timeZone: r.timeZone, locale: .current)
        XCTAssertNotEqual(nwsClock, omClock)
        XCTAssertTrue(line.contains("NWS \(nwsClock)"))
        XCTAssertTrue(line.contains("Open-Meteo \(omClock) (unavailable)"))
        XCTAssertFalse(line == nwsClock || line == omClock)
        XCTAssertEqual(SourceLabels.attribution(r), SourceLabels.nwsAttribution)
        XCTAssertEqual(SourceLabels.headline(r), "Forecast from the National Weather Service")
        let oldest = min(r.dataAsOf, r.forecastAsOf ?? r.dataAsOf)
        XCTAssertNotEqual(r.freshnessDate, oldest)
    }

    func testT7AirQualityStaysWhenTheForecastHostIsDown() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        client.omDown = true
        let s = make(client: client, clock: clock)
        let r = try await s.report(for: nyc)
        XCTAssertNotNil(r.airQuality)
        XCTAssertGreaterThan(client.aqGets, 0)
        let forecastBackoff = await s.backoff(for: OpenMeteoQuota.forecastHost)
        let airBackoff = await s.backoff(for: OpenMeteoQuota.airQualityHost)
        XCTAssertNotNil(forecastBackoff)
        XCTAssertNil(airBackoff)
    }

    func testT8BackoffBlocksBackgroundGetsAndA200ClearsIt() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        let s = make(client: client, clock: clock)
        _ = try await s.report(for: nyc)
        clock.now = t0.addingTimeInterval(20 * 60)
        client.omDown = true
        _ = try await s.report(for: nyc)
        let backoff = await s.backoff(for: OpenMeteoQuota.forecastHost)
        let until = try XCTUnwrap(backoff)
        XCTAssertGreaterThan(until, clock.now)
        let gets = client.forecastGets
        clock.now = clock.now.addingTimeInterval(30)
        XCTAssertLessThan(clock.now, until)
        _ = try await s.report(for: nyc, priority: .background)
        XCTAssertEqual(client.forecastGets, gets, "background refresh does not GET during backoff")
        client.omDown = false
        clock.now = until.addingTimeInterval(1)
        let recovered = try await s.report(for: nyc, priority: .background)
        XCTAssertEqual(recovered.forecastMode, .blend)
        XCTAssertGreaterThan(client.forecastGets, gets)
        let cleared = await s.backoff(for: OpenMeteoQuota.forecastHost)
        XCTAssertNil(cleared)
    }

    func testA4RouteSchedulesARetryAndSkipsTheStoreGuard() {
        let live = SourceFallbackRoute.decide(degraded: true, isOfflineFallback: false, fallbackCause: .busy, dailyLimitUntil: nil)
        XCTAssertTrue(live.liveSourceFallback)
        XCTAssertFalse(live.quotaBanner)
        XCTAssertFalse(live.savedData)
        let quota = SourceFallbackRoute.decide(degraded: false, isOfflineFallback: false, fallbackCause: .dailyLimit, dailyLimitUntil: nil)
        XCTAssertTrue(quota.quotaBanner)
        XCTAssertFalse(quota.liveSourceFallback)
        let quotaUntil = SourceFallbackRoute.decide(degraded: true, isOfflineFallback: false, fallbackCause: .busy,
                                                   dailyLimitUntil: t0)
        XCTAssertTrue(quotaUntil.quotaBanner, "a real daily-limit marker still wins")
        XCTAssertFalse(SourceFallbackRoute.decide(degraded: false, isOfflineFallback: false, fallbackCause: nil,
                                                  dailyLimitUntil: nil).quotaBanner)
        XCTAssertTrue(SourceFallbackRoute.bypassesStoreGuard(degraded: true, hostBackoff: false))
        XCTAssertTrue(SourceFallbackRoute.bypassesStoreGuard(degraded: false, hostBackoff: true))
        XCTAssertFalse(SourceFallbackRoute.bypassesStoreGuard(degraded: false, hostBackoff: false))
    }

    func testA7DoesNotStartRequestCWhileTheForecastHostIsInBackoff() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        let s = make(client: client, clock: clock)
        _ = try await s.report(for: nyc)
        clock.now = clock.now.addingTimeInterval(20 * 60)
        await s.setBackoffForTesting(OpenMeteoQuota.forecastHost, until: clock.now.addingTimeInterval(120))
        await s.setTestAssumeLastWinterGate(true)
        let winter = client.winterGets
        client.omDown = true
        let r = try await s.report(for: nyc)
        XCTAssertEqual(r.forecastMode, .nwsOnly)
        XCTAssertEqual(client.winterGets, winter, "request C is the forecast host")
        XCTAssertTrue(r.daily.allSatisfy { $0.snowfallSum == nil })
    }

    func testA8SymbolCodesAndMissingFields() {
        XCTAssertEqual(MetNorwayDisplay.weatherCode(symbol: "clearsky_day"), 0)
        XCTAssertEqual(MetNorwayDisplay.weatherCode(symbol: "fair_night"), 1)
        XCTAssertEqual(MetNorwayDisplay.weatherCode(symbol: "partlycloudy_day"), 2)
        XCTAssertEqual(MetNorwayDisplay.weatherCode(symbol: "heavyrainshowers_day"), 65)
        XCTAssertEqual(MetNorwayDisplay.weatherCode(symbol: "snowshowers_night"), 85)
        XCTAssertEqual(MetNorwayDisplay.weatherCode(symbol: nil), 3)
        XCTAssertTrue(MetNorwayDisplay.isDay(symbol: "cloudy_day", time: t0, coordinate: nyc.coordinate))
        XCTAssertFalse(MetNorwayDisplay.isDay(symbol: "cloudy_night", time: t0, coordinate: nyc.coordinate))
        let hours = MetNorwayDisplay.decode(metBody(at: t0, symbol: "lightsnow_day", temperature: 1, windMS: 1, precip: 0.4))
        XCTAssertEqual(hours.first?.symbolCode, "lightsnow_day")
        let parts = MetNorwayDisplay.build(hours: hours, coordinate: paris.coordinate, timeZone: paris.timeZone, now: t0)
        XCTAssertEqual(parts?.current.weatherCode, 71)
        XCTAssertTrue(parts?.hourly.allSatisfy { $0.precipitationProbability == nil && $0.snowfall == nil } ?? false)
        XCTAssertTrue(parts?.daily.allSatisfy { $0.snowfallSum == nil } ?? false)
        XCTAssertEqual(MetNorwayDisplay.weatherCode(symbol: "lightrain_day"), 61)
    }

    func testA10SwitchParsesLaunchArgumentsOnly() throws {
        XCTAssertTrue(SourceFallbackSwitch.isEnabled(arguments: []))
        XCTAssertTrue(SourceFallbackSwitch.isEnabled(arguments: ["-SkylineSourceFallback", "YES"]))
        XCTAssertFalse(SourceFallbackSwitch.isEnabled(arguments: ["-SkylineSourceFallback", "NO"]))
        XCTAssertFalse(SourceFallbackSwitch.isEnabled(arguments: ["-SkylineSourceFallback", "no"]))
        XCTAssertFalse(SourceFallbackSwitch.isEnabled(arguments: ["-SkylineSourceFallback", "0"]))
        XCTAssertFalse(SourceFallbackSwitch.isEnabled(arguments: ["-SkylineSourceFallback", "false"]))
        XCTAssertTrue(SourceFallbackSwitch.isEnabled(arguments: ["-SkylineSourceFallback", "nope"]))
        XCTAssertFalse(SourceFallbackSwitch.simulateDown(arguments: []))
        XCTAssertTrue(SourceFallbackSwitch.simulateDown(arguments: ["-SkylineSimulateOMDown", "YES"]))
        XCTAssertTrue(SourceFallbackSwitch.simulateDown(arguments: ["-SkylineSimulateOMDown", "true"]))
        XCTAssertFalse(SourceFallbackSwitch.simulateDown(arguments: ["-SkylineSimulateOMDown", "NO"]))
        let source = try String(contentsOf: repoRoot().appendingPathComponent("Sources/SkylineCore/Services/SourceFallback.swift"),
                                encoding: .utf8)
        XCTAssertTrue(source.contains("-SkylineSourceFallback"))
        XCTAssertTrue(source.contains("-SkylineSimulateOMDown"))
        var texts: [String] = try ServiceSource.weatherServiceFiles().map(\.text)
        XCTAssertGreaterThan(texts.count, 1, "the service and its extensions were found")
        for rel in ["Sources/SkylineCore/Services/SourceFallback.swift",
                    "Sources/Skyline/Stores/WeatherStore.swift"] {
            texts.append(try String(contentsOf: repoRoot().appendingPathComponent(rel), encoding: .utf8))
        }
        for text in texts {
            for line in text.split(separator: "\n") where line.contains("-SkylineSourceFallback") || line.contains("-SkylineSimulateOMDown") {
                XCTAssertFalse(line.contains("UserDefaults"), String(line))
            }
        }
    }

    func testFallbackPathDoesNotScoreOrCorrect() throws {
        // Whichever service file holds the fallback path: both functions are declared in the same one.
        let text = try ServiceSource.file(declaring: "func assembleLiveAlternate").text
        guard let start = text.range(of: "func assembleLiveAlternate") else {
            return XCTFail("assembleLiveAlternate missing")
        }
        let tail = text[start.lowerBound...]
        guard let end = tail.range(of: "func buildNWSOnlyOrThrow") else {
            return XCTFail("buildNWSOnlyOrThrow missing")
        }
        let body = String(tail[..<end.lowerBound])
        XCTAssertFalse(body.contains("BiasCorrection.apply"))
        XCTAssertFalse(body.contains("PopCalibration.apply"))
        XCTAssertFalse(body.contains("ForecastBlender"))
        XCTAssertFalse(body.contains("history.record"))
        XCTAssertFalse(body.contains("runMeasurement"))
        XCTAssertTrue(body.contains("verifyIfDue"))
    }

    func testCopyStringsArePinned() {
        XCTAssertEqual(SourceFallbackCopy.showingNWSPrefix, "Open-Meteo unavailable · showing NWS · last updated ")
        XCTAssertEqual(SourceFallbackCopy.showingMETPrefix, "Open-Meteo unavailable · showing MET Norway · last updated ")
        XCTAssertEqual(SourceFallbackCopy.unavailablePrefix, "Open-Meteo unavailable · last updated ")
        XCTAssertEqual(SourceFallbackCopy.busyPrefix, "Open-Meteo unavailable · busy, retrying at ")
        XCTAssertEqual(SourceFallbackCopy.modelsUnavailable, "Models unavailable while Open-Meteo is down")
        XCTAssertEqual(SourceLabels.openMeteoAttribution, "Weather data by Open-Meteo.com (CC BY 4.0)")
        XCTAssertFalse(SourceFallbackCopy.showingNWSPrefix.hasPrefix(OpenMeteoQuota.messagePrefix))
    }

    func testFreshnessDateTreatsMETLikeNWS() async throws {
        let client = ScriptClient(), clock = TestClock(t0)
        let s = make(client: client, clock: clock)
        var blend = try await s.report(for: nyc)
        blend.forecastMode = .metNorwayOnly
        blend.forecastAsOf = t0.addingTimeInterval(-3600)
        blend.dataAsOf = t0
        XCTAssertEqual(blend.freshnessDate, blend.dataAsOf)
        blend.forecastMode = .nwsOnly
        XCTAssertEqual(blend.freshnessDate, blend.dataAsOf)
        blend.forecastMode = .blend
        XCTAssertEqual(blend.freshnessDate, blend.forecastAsOf)
        blend.nwsAsOf = nil
        blend.metAsOf = nil
        blend.openMeteoDegraded = nil
        blend.sourceNotice = nil
        let data = try JSONEncoder().encode(blend)
        let back = try JSONDecoder().decode(WeatherReport.self, from: data)
        XCTAssertEqual(back.forecastMode, .blend)
        var encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(encoded["nwsAsOf"])
        XCTAssertNil(encoded["metAsOf"])
        XCTAssertNil(encoded["openMeteoDegraded"])
        XCTAssertNil(encoded["sourceNotice"])
        encoded["forecastMode"] = "metNorwayOnly"
        let legacy = try JSONSerialization.data(withJSONObject: encoded)
        let decoded = try JSONDecoder().decode(WeatherReport.self, from: legacy)
        XCTAssertEqual(decoded.forecastMode, .metNorwayOnly)
    }

    /// Afternoon NWS grid: "Today" 48°F and "Tonight" 30°F. Tonight ends tomorrow morning, so it must
    /// not be dropped and replaced with a copy of the daytime high.
    func testNWSFallbackDailyLowComesFromTheNightPeriod() throws {
        let json = """
        {"properties":{"periods":[
          {"name":"Today","startTime":"2026-12-01T06:00:00-05:00","endTime":"2026-12-01T18:00:00-05:00","isDaytime":true,"temperature":48,"temperatureUnit":"F","shortForecast":"Sunny","detailedForecast":"Sunny"},
          {"name":"Tonight","startTime":"2026-12-01T18:00:00-05:00","endTime":"2026-12-02T06:00:00-05:00","isDaytime":false,"temperature":30,"temperatureUnit":"F","shortForecast":"Clear","detailedForecast":"Clear"},
          {"name":"Wednesday","startTime":"2026-12-02T06:00:00-05:00","endTime":"2026-12-02T18:00:00-05:00","isDaytime":true,"temperature":51,"temperatureUnit":"F","shortForecast":"Sunny","detailedForecast":"Sunny"}
        ]}}
        """
        let periods = try NWSPeriod.decodeList(Data(json.utf8))
        let tz = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-01T15:00:00-05:00"))
        let daily = NWSOnlyForecast.dailyForecasts(periods: periods, hourly: [],
                                                   coordinate: nyc.coordinate, timeZone: tz, now: now)
        let today = try XCTUnwrap(daily.first)
        let shown = DisplayUnits.imperial
        XCTAssertEqual(shown.temperatureString(today.high), "48°")
        XCTAssertEqual(shown.temperatureString(today.low), "30°")
        XCTAssertNotEqual(today.high, today.low)
        XCTAssertEqual(today.sources.first?.low, today.low)
    }

    /// No night period at all: the low is the hourly minimum, including the hours after midnight.
    func testNWSFallbackDailyLowUsesHourlyMinimumWhenTheNightPeriodIsMissing() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let dayStart = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: today)!
        let dayEnd = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: today)!
        let overnight = calendar.date(byAdding: .hour, value: 8, to: dayEnd)!
        let f: (Double) -> Double = { ($0 - 32) * 5 / 9 }
        let periods = [
            NWSPeriod(name: "Today", startTime: dayStart, endTime: dayEnd, isDaytime: true,
                      temperatureC: f(48), probabilityOfPrecipitation: nil, relativeHumidity: nil,
                      windSpeedKmh: nil, windDirection: nil, shortForecast: "Sunny", detailedForecast: "Sunny")
        ]
        let hourly = [
            HourlyForecast(time: dayStart, temperature: f(48), weatherCode: 0, isDay: true),
            HourlyForecast(time: overnight, temperature: f(30), weatherCode: 0, isDay: false)
        ]
        let now = calendar.date(bySettingHour: 15, minute: 0, second: 0, of: today)!
        let daily = NWSOnlyForecast.dailyForecasts(periods: periods, hourly: hourly,
                                                   coordinate: nyc.coordinate, timeZone: tz, now: now)
        let row = try XCTUnwrap(daily.first)
        XCTAssertEqual(DisplayUnits.imperial.temperatureString(row.high), "48°")
        XCTAssertEqual(DisplayUnits.imperial.temperatureString(row.low), "30°")
    }

    /// MET calendar-day extremes miss a low that falls after midnight. The display low must use it.
    func testMETFallbackDailyLowIncludesTheOvernightHour() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let afternoon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15)))
        let overnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 2)))
        let f: (Double) -> Double = { ($0 - 32) * 5 / 9 }
        let hours = [
            MetNorwayDisplay.Hour(time: afternoon, temperatureC: f(48), highC: f(48), lowC: f(48), symbolCode: "clearsky_day"),
            MetNorwayDisplay.Hour(time: overnight, temperatureC: f(30), symbolCode: "clearsky_night")
        ]
        let parts = try XCTUnwrap(MetNorwayDisplay.build(hours: hours, coordinate: paris.coordinate, timeZone: tz, now: afternoon))
        let today = try XCTUnwrap(parts.daily.first)
        XCTAssertEqual(DisplayUnits.imperial.temperatureString(today.high), "48°")
        XCTAssertEqual(DisplayUnits.imperial.temperatureString(today.low), "30°")
        XCTAssertNotEqual(today.high, today.low)
    }

    func testTTLsAndStaleAfterAreUnchanged() {
        XCTAssertEqual(WeatherService.TTL.forecast, 10 * 60)
        XCTAssertEqual(WeatherService.MaxStale.forecast, 12 * 3600)
        XCTAssertEqual(WeatherService.forceWaitCap, 30)
        XCTAssertEqual(WidgetSnapshot.staleAfter, 2 * 3600)
    }

    /// Every Mac's cities are stored under this key, so it is never renamed, moved or rewritten.
    /// Code that works with the list in memory (`store.savedLocations`) may change.
    func testSavedLocationsKeyIsUntouched() throws {
        let key = "savedLocations.v1"
        let changed = try git(["diff", "-U0", "--", "Sources"]).split(separator: "\n")
            .filter { $0.hasPrefix("+") || $0.hasPrefix("-") }
        XCTAssertFalse(changed.contains { $0.contains(key) }, "an edit touches the stored key")
        // The diff only shows edits that aren't committed yet. This part holds afterwards too.
        let store = repoRoot().appendingPathComponent("Sources/Skyline/Stores/WeatherStore.swift")
        XCTAssertTrue(try String(contentsOf: store, encoding: .utf8).contains("static let locations = \"\(key)\""))
    }

    // MARK: Helpers

    func nwsParts(now: Date, storedAt: Date) throws -> NWSOnlyForecast.Parts {
        let forecast = try Fixture.data("nws_forecast")
        let hourly = try Fixture.data("nws_hourly")
        let periods = NWSPeriod.isRecent(NWSPeriod.issuance(forecast), downloadedAt: storedAt, now: now)
            ? try NWSPeriod.decodeList(forecast) : []
        let hours = NWSPeriod.isRecent(NWSPeriod.issuance(hourly), downloadedAt: storedAt, now: now)
            ? try NWSPeriod.decodeList(hourly) : []
        return try XCTUnwrap(NWSOnlyForecast.build(periods: periods, hourlyPeriods: hours,
                                                   coordinate: nyc.coordinate.rounded,
                                                   timeZone: nyc.timeZone, now: now))
    }

    func metBody(at time: Date, symbol: String, temperature: Double, windMS: Double, precip: Double) -> Data {
        let stamp = ISO8601DateFormatter().string(from: time)
        let json = """
        {"properties":{"timeseries":[{"time":"\(stamp)","data":{"instant":{"details":{"air_temperature":\(temperature),"wind_speed":\(windMS)}},"next_1_hours":{"summary":{"symbol_code":"\(symbol)"},"details":{"precipitation_amount":\(precip)}},"next_6_hours":{"details":{"air_temperature_max":\(temperature + 2),"air_temperature_min":\(temperature - 2)}}}}]}}
        """
        return Data(json.utf8)
    }

    func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func git(_ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + args
        process.currentDirectoryURL = repoRoot()
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Read while git runs. Waiting first deadlocks once the diff exceeds the pipe buffer.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// `sha256sum` when it is on PATH, otherwise `shasum -a 256`. Throws when neither runs.
    func sha256Hex(_ data: Data) throws -> String {
        if let hex = try? digestHex(command: "sha256sum", arguments: [], data: data) { return hex }
        if let hex = try? digestHex(command: "shasum", arguments: ["-a", "256"], data: data) { return hex }
        struct NoDigest: Error {}
        throw NoDigest()
    }

    func digestHex(command: String, arguments: [String], data: Data) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [command] + arguments
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        input.fileHandleForWriting.write(data)
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw URLError(.cannotLoadFromNetwork) }
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let hex = text.split(whereSeparator: { $0 == " " || $0.isNewline }).first.map(String.init) ?? ""
        guard hex.count == 64 else { throw URLError(.cannotParseResponse) }
        return hex
    }

    func directoryDigest(_ url: URL) throws -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return "empty" }
        let paths = try fm.subpathsOfDirectory(atPath: url.path).sorted()
        var payload = Data()
        for path in paths {
            // The station seed writes under verification/benchmark. Issuance files stay beside it.
            if path == "benchmark" || path.hasPrefix("benchmark/") { continue }
            let file = url.appendingPathComponent(path)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: file.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            payload.append(Data(path.utf8))
            payload.append(try Data(contentsOf: file))
        }
        if payload.isEmpty { return "empty" }
        return try sha256Hex(payload)
    }

    /// The live blend records issuance on a detached task. Wait until that write settles, without sleeping.
    func stableDigest(_ url: URL) async throws -> String {
        var last = try directoryDigest(url)
        var steady = 0
        for _ in 0..<4_000 {
            await Task.yield()
            let next = try directoryDigest(url)
            if next == last {
                steady += 1
                if steady >= 40 { return next }
            } else {
                steady = 0
                last = next
            }
        }
        return last
    }
}
