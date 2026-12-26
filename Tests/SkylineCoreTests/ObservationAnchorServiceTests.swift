import Foundation
import XCTest
@testable import SkylineCore

/// The observation anchor end to end: through `WeatherService`, the readings feed, the station lookup and the
/// per-city decay. The network is faked and every station, reading and place is made up.
final class ObservationAnchorServiceTests: XCTestCase {
    /// The New York fixture's local midnight, 2026-10-11 04:00 UTC.
    static let midnight = Date(timeIntervalSince1970: 1_791_691_200)
    /// 10 PM that day: late enough for a 12-hour anchor to reach tomorrow's hours and low.
    static let evening = midnight.addingTimeInterval(22 * 3600)
    static let nycTimeZone = TimeZone(identifier: "America/New_York")!
    let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                              coordinate: Coordinate(latitude: 40.71, longitude: -74.01))
    var key: String { VerificationKey.key(for: nyc) }

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: ObservationAnchor.defaultsKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: ObservationAnchor.defaultsKey)
        super.tearDown()
    }

    // MARK: Rig

    private struct Rig {
        var service: WeatherService
        var verifier: ForecastVerifier
        var feed: OfficialObservationFeed
        var decay: ObservationAnchorDecayStore
        var client: MockHTTPClient
        var directory: URL
    }

    /// A service whose verifier already knows the city's station, and whose feed holds `readings`.
    private func rig(readings: [OfficialReading]?, at clock: Date = ObservationAnchorServiceTests.evening,
                     verifyingID: String = "KXXX", pickID: String = "KXXX", distanceKm: Double = 8,
                     feedStation: String = "KXXX") async -> Rig {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyline-anchor-\(UUID().uuidString)", isDirectory: true)
        let client = MockHTTPClient()
        let verifier = ForecastVerifier(directory: directory, client: client, now: { clock })
        await verifier.seedVerificationStationMeta(key: key, stationID: verifyingID, stationName: "Test Field", fetched: clock)
        let pick = MetarStationPick(stationID: pickID, name: "Test Field",
                                    coordinate: Coordinate(latitude: 40.7, longitude: -74.0), elevationM: 20,
                                    distanceKm: distanceKm, elevationDeltaM: -7, pickedAt: clock)
        await verifier.seedBenchmark(station: pick, key: key, cityElevationM: 27)
        _ = await verifier.pendingCount(for: key) // the history is in memory
        let feed = OfficialObservationFeed(now: { clock }, isEnabled: { true }, fetches: { false })
        if let readings {
            await feed.seed(OfficialObservations(stationID: feedStation, readings: readings, fetchedAt: clock), key: key)
        }
        let decay = ObservationAnchorDecayStore(directory: nil)
        let service = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock }),
                                     verifier: verifier, now: { clock }, observationFeed: feed, anchorDecay: decay,
                                     nearbyStations: NearbyStationShadowLogger(directory: nil, fetches: { false }))
        return Rig(service: service, verifier: verifier, feed: feed, decay: decay, client: client, directory: directory)
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 30, _ condition: () async -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for \(what)")
    }

    /// What the verifier wrote down for scoring: the hourly records, and the daily rows of the benchmark store.
    private func recorded(_ rig: Rig) async -> (hourly: Set<ForecastRecord>, daily: [NSDictionary]) {
        let dailyURL = await rig.verifier.benchmarkStoreDirectory().appendingPathComponent("daily-issues.jsonl")
        await waitUntil("the measurement of \(rig.directory.lastPathComponent)") {
            let size = (try? Data(contentsOf: dailyURL))?.count ?? 0
            let pending = await rig.verifier.pendingCount(for: self.key)
            return size > 0 && pending > 0
        }
        let records = await rig.verifier.testingPendingRecords()
        let lines = ((try? Data(contentsOf: dailyURL)) ?? Data()).split(separator: 0x0A)
        let daily = lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? NSDictionary }
        return (Set(records), daily)
    }

    // MARK: T1 through the service

    /// The required proof. The displayed forecast runs 10 °C above the official station: what is shown
    /// moves by 3 °C at most, and every forecast written down for scoring is the one a service with no
    /// reading at all writes down.
    func testATenDegreeAnchorIsCappedOnDisplayAndLeavesTheRecordedBlendUntouched() async throws {
        let plainRig = await rig(readings: nil)
        defer { try? FileManager.default.removeItem(at: plainRig.directory) }
        let plain = try await plainRig.service.report(for: nyc)
        XCTAssertNil(plain.officialObservation)

        let obsTime = Self.evening.addingTimeInterval(-20 * 60)
        let atReading = try XCTUnwrap(ForecastBlender.temperature(at: obsTime, hourly: plain.hourly)?.temperature)
        let reading = OfficialReading(time: obsTime, temperatureC: atReading - 10)
        let anchoredRig = await rig(readings: [reading])
        defer { try? FileManager.default.removeItem(at: anchoredRig.directory) }
        let anchored = try await anchoredRig.service.report(for: nyc)

        // On display: 3 °C at most, fading with lead, nothing past 12 hours.
        XCTAssertEqual(anchored.hourly.count, plain.hourly.count)
        var moved = 0
        for (was, shown) in zip(plain.hourly, anchored.hourly) {
            XCTAssertEqual(was.time, shown.time)
            let lead = was.time.timeIntervalSince(Self.evening) / 3600
            let expected: Double = (lead > -1 && lead <= 12) ? 3 * exp(-max(0, lead) / 6) : 0
            XCTAssertEqual(was.temperature - shown.temperature, expected, accuracy: 1e-9, "lead \(lead)")
            XCTAssertLessThanOrEqual(abs(was.temperature - shown.temperature), ObservationAnchor.maxAdjustmentC + 1e-9)
            if expected > 0 { moved += 1 }
        }
        XCTAssertEqual(moved, 13, "the hour under way and the twelve after it")
        XCTAssertEqual(plain.current.temperature - anchored.current.temperature, 3, accuracy: 1e-9)
        XCTAssertEqual(plain.current.apparentTemperature - anchored.current.apparentTemperature, 3, accuracy: 1e-9)
        if let dew = anchored.current.dewPoint { XCTAssertLessThanOrEqual(dew, anchored.current.temperature) }
        let badge = try XCTUnwrap(anchored.officialObservation)
        XCTAssertEqual(badge.observedAtStation, "KXXX")
        XCTAssertEqual(badge.stationName, "Test Field")
        XCTAssertEqual(badge.observedTemperatureC, reading.temperatureC)
        XCTAssertEqual(badge.observedAt, obsTime)
        XCTAssertEqual(badge.anchorShiftC, 3, accuracy: 1e-12)

        // Tomorrow's low is inside the 12 hours, so its row moved on display.
        let tomorrowShown = try XCTUnwrap(anchored.tomorrow(at: Self.evening))
        let tomorrowWas = try XCTUnwrap(plain.tomorrow(at: Self.evening))
        XCTAssertLessThan(tomorrowShown.low, tomorrowWas.low - 0.1)
        // T3 on top: today's low can't stay above a reading already taken today.
        let todayShown = try XCTUnwrap(anchored.today(at: Self.evening))
        XCTAssertLessThanOrEqual(todayShown.low, reading.temperatureC)
        for row in anchored.daily { XCTAssertGreaterThanOrEqual(row.high, row.low) }

        // In the records: identical to the service that never saw a reading.
        let plainRecords = await recorded(plainRig)
        let anchoredRecords = await recorded(anchoredRig)
        XCTAssertFalse(plainRecords.hourly.isEmpty)
        XCTAssertFalse(plainRecords.daily.isEmpty)
        XCTAssertEqual(anchoredRecords.hourly, plainRecords.hourly, "rawHourly went to the verifier, not the anchored hours")
        XCTAssertEqual(anchoredRecords.daily, plainRecords.daily, "rawDaily went to the benchmark, not the anchored days")
        // The recorded blend at the first leads is the un-anchored one: the displayed hour is 2 °C or more away.
        let nearest = try XCTUnwrap(anchoredRecords.hourly.filter { $0.leadHours > 0 && $0.leadHours <= 3 }
            .min { $0.leadHours < $1.leadHours })
        let recordedBlend = try XCTUnwrap(nearest.values(.blend)?.t)
        let shownThen = try XCTUnwrap(anchored.hourly.first { $0.time == nearest.valid }?.temperature)
        XCTAssertGreaterThan(recordedBlend - shownThen, 1.5)
    }

    /// Inside the cap, "now" is the reading plus the forecast's own change since it was taken.
    func testTheHeadlineIsTheReadingCarriedForward() async throws {
        let plainRig = await rig(readings: nil)
        defer { try? FileManager.default.removeItem(at: plainRig.directory) }
        let plain = try await plainRig.service.report(for: nyc)
        let obsTime = Self.evening.addingTimeInterval(-50 * 60)
        let atReading = try XCTUnwrap(ForecastBlender.temperature(at: obsTime, hourly: plain.hourly)?.temperature)
        let reading = OfficialReading(time: obsTime, temperatureC: atReading + 1.25)
        let anchoredRig = await rig(readings: [reading])
        defer { try? FileManager.default.removeItem(at: anchoredRig.directory) }
        let anchored = try await anchoredRig.service.report(for: nyc)
        let change: Double = plain.current.temperature - atReading
        XCTAssertEqual(anchored.current.temperature, reading.temperatureC + change, accuracy: 1e-9)
        XCTAssertEqual(anchored.officialObservation?.anchorShiftC ?? 0, -1.25, accuracy: 1e-9)
        // The anchored report was written down for the decay to learn from; the plain one was not.
        let waiting = await anchoredRig.decay.waitingIssues(for: key)
        XCTAssertEqual(waiting, 1)
        let none = await plainRig.decay.waitingIssues(for: key)
        XCTAssertEqual(none, 0)
    }

    /// Each guardrail leaves the report exactly as a service with no reading builds it.
    func testAReadingThatFailsAGuardrailChangesNothing() async throws {
        let plainRig = await rig(readings: nil)
        defer { try? FileManager.default.removeItem(at: plainRig.directory) }
        let plain = try await plainRig.service.report(for: nyc)
        let cold = OfficialReading(time: Self.evening.addingTimeInterval(-10 * 60), temperatureC: -40)

        // The station is 40 km away: the siting rule the bias correction uses fails.
        let farRig = await rig(readings: [cold], distanceKm: 40)
        defer { try? FileManager.default.removeItem(at: farRig.directory) }
        // The saved siting describes another station than the one being verified against.
        let mixedRig = await rig(readings: [cold], pickID: "KLGA")
        defer { try? FileManager.default.removeItem(at: mixedRig.directory) }
        // The readings in hand are another station's.
        let otherRig = await rig(readings: [cold], feedStation: "KLGA")
        defer { try? FileManager.default.removeItem(at: otherRig.directory) }
        for (name, each) in [("far", farRig), ("mixed", mixedRig), ("other", otherRig)] {
            let report = try await each.service.report(for: nyc)
            XCTAssertEqual(report.hourly, plain.hourly, name)
            XCTAssertEqual(report.daily, plain.daily, name)
            XCTAssertEqual(report.current, plain.current, name)
            XCTAssertNil(report.officialObservation, name)
        }

        // The kill switch.
        UserDefaults.standard.set("NO", forKey: ObservationAnchor.defaultsKey)
        let offRig = await rig(readings: [cold])
        defer { try? FileManager.default.removeItem(at: offRig.directory) }
        let off = try await offRig.service.report(for: nyc)
        UserDefaults.standard.removeObject(forKey: ObservationAnchor.defaultsKey)
        XCTAssertEqual(off.hourly, plain.hourly)
        XCTAssertEqual(off.daily, plain.daily)
        XCTAssertEqual(off.current, plain.current)
        XCTAssertNil(off.officialObservation)
    }

    /// A reading two hours old anchors nothing, and is still a temperature that was measured today.
    func testAnOldReadingStillFloorsTodaysHigh() async throws {
        let plainRig = await rig(readings: nil)
        defer { try? FileManager.default.removeItem(at: plainRig.directory) }
        let plain = try await plainRig.service.report(for: nyc)
        let today = try XCTUnwrap(plain.today(at: Self.evening))
        let hot = OfficialReading(time: Self.evening.addingTimeInterval(-2 * 3600), temperatureC: today.high + 4)
        let oldRig = await rig(readings: [hot])
        defer { try? FileManager.default.removeItem(at: oldRig.directory) }
        let report = try await oldRig.service.report(for: nyc)
        XCTAssertEqual(report.hourly, plain.hourly)
        XCTAssertEqual(report.current, plain.current)
        XCTAssertNil(report.officialObservation)
        let shown = try XCTUnwrap(report.today(at: Self.evening))
        XCTAssertEqual(shown.high, today.high + 4, accuracy: 1e-9)
        XCTAssertEqual(shown.low, today.low, "the low is only capped, and 4 above the high caps nothing")
        XCTAssertEqual(report.daily.filter { $0.date != shown.date }, plain.daily.filter { $0.date != today.date })
    }

    // MARK: The station

    func testTheStationIsTheVerifiedOneWithTheBiasLayersSitingVerdict() async {
        let good = await rig(readings: nil)
        defer { try? FileManager.default.removeItem(at: good.directory) }
        let station = await good.verifier.officialStationIfKnown(for: key, cityElevationM: 27)
        XCTAssertEqual(station, OfficialStation(id: "KXXX", name: "Test Field", feed: .nwsStation, sitingOK: true))
        // 120 m above the station: outside the 100 m the bias correction allows.
        let high = await good.verifier.officialStationIfKnown(for: key, cityElevationM: 140)
        XCTAssertEqual(high?.sitingOK, false)
        let far = await rig(readings: nil, distanceKm: 26)
        defer { try? FileManager.default.removeItem(at: far.directory) }
        let farStation = await far.verifier.officialStationIfKnown(for: key, cityElevationM: 27)
        XCTAssertEqual(farStation?.sitingOK, false)
        let mixed = await rig(readings: nil, pickID: "KLGA")
        defer { try? FileManager.default.removeItem(at: mixed.directory) }
        let mixedStation = await mixed.verifier.officialStationIfKnown(for: key, cityElevationM: 27)
        XCTAssertEqual(mixedStation?.id, "KXXX")
        XCTAssertEqual(mixedStation?.sitingOK, false, "the saved distance belongs to another station")
        // A verifier that has read nothing yet, and a city with no station, have none.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-anchor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fresh = ForecastVerifier(directory: directory, client: MockHTTPClient(), now: { Self.evening })
        let unread = await fresh.officialStationIfKnown(for: key, cityElevationM: 27)
        XCTAssertNil(unread)
        let unknown = await good.verifier.officialStationIfKnown(for: "39.9526,-75.1652", cityElevationM: 27)
        XCTAssertNil(unknown)
    }

    // MARK: The feed

    /// Answers with NWS observation GeoJSON or AWC METAR JSON, and keeps what it was asked.
    private final class StationStub: HTTPClient, @unchecked Sendable {
        private let lock = NSLock()
        private var _urls: [URL] = []
        private var _readings: [OfficialReading] = []
        private var _fails = false
        private var _delay: Duration = .zero

        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return _urls }
        func set(_ readings: [OfficialReading]) { lock.lock(); _readings = readings; lock.unlock() }
        func fail(_ on: Bool) { lock.lock(); _fails = on; lock.unlock() }
        func delay(_ duration: Duration) { lock.lock(); _delay = duration; lock.unlock() }

        private func next(_ url: URL) -> (readings: [OfficialReading], fails: Bool, delay: Duration) {
            lock.lock(); defer { lock.unlock() }
            _urls.append(url)
            return (_readings, _fails, _delay)
        }

        func get(_ url: URL, headers: [String: String]) async throws -> Data {
            let state = next(url)
            if state.delay > .zero { try? await Task.sleep(for: state.delay) }
            if state.fails { throw URLError(.timedOut) }
            let stamp = ISO8601DateFormatter()
            if url.host == "aviationweather.gov" {
                let rows: [[String: Any]] = state.readings.map {
                    ["icaoId": "EGZZ", "obsTime": Int($0.time.timeIntervalSince1970), "temp": $0.temperatureC]
                }
                return try JSONSerialization.data(withJSONObject: rows)
            }
            let features: [[String: Any]] = state.readings.map {
                ["properties": ["timestamp": stamp.string(from: $0.time),
                                "temperature": ["value": $0.temperatureC, "unitCode": "wmoUnit:degC"]]]
            }
            // One more with no temperature, as the feed sends when a sensor is out.
            let empty: [String: Any] = ["properties": ["timestamp": stamp.string(from: Date(timeIntervalSince1970: 0)),
                                                       "temperature": ["value": NSNull(), "unitCode": "wmoUnit:degC"]]]
            return try JSONSerialization.data(withJSONObject: ["features": features + [empty]])
        }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var _now: Date
        init(_ now: Date) { _now = now }
        var now: Date { lock.lock(); defer { lock.unlock() }; return _now }
        func advance(_ seconds: TimeInterval) { lock.lock(); _now += seconds; lock.unlock() }
    }

    private func start(of url: URL) -> Date? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        return items?.first { $0.name == "start" }?.value.flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    func testTheFeedAsksOncePerTenMinutesAndOnlyForWhatIsNew() async throws {
        let nineAM = Self.midnight.addingTimeInterval(9 * 3600)
        let clock = Clock(nineAM), stub = StationStub()
        let feed = OfficialObservationFeed(now: { clock.now }, isEnabled: { true }, fetches: { true })
        let station = OfficialStation(id: "KXXX", sitingOK: true)
        let morning: [OfficialReading] = [
            OfficialReading(time: Self.midnight.addingTimeInterval(1800), temperatureC: 9.4),
            OfficialReading(time: nineAM.addingTimeInterval(-15 * 60), temperatureC: 12.2),
        ]
        stub.set(morning)
        let first = await feed.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub)
        XCTAssertEqual(first?.stationID, "KXXX")
        XCTAssertEqual(first?.readings, morning, "the reading with no temperature is left out")
        XCTAssertEqual(stub.urls.count, 1)
        let asked = try XCTUnwrap(stub.urls.first)
        XCTAssertEqual(asked.host, "api.weather.gov")
        XCTAssertEqual(asked.path, "/stations/KXXX/observations")
        XCTAssertEqual(start(of: asked), Self.midnight, "today's high and low need the readings since local midnight")

        // Every refresh of the next ten minutes answers from memory.
        for minutes in [1.0, 5, 9.9] {
            clock.advance(minutes * 60 - clock.now.timeIntervalSince(nineAM))
            let again = await feed.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub)
            XCTAssertEqual(again?.readings, morning)
        }
        XCTAssertEqual(stub.urls.count, 1)

        // At ten minutes it asks again, from just before the newest reading it has. The reading in hand is
        // young enough to anchor on, so nothing waits for the answer.
        clock.advance(10 * 60 - clock.now.timeIntervalSince(nineAM))
        let newer = OfficialReading(time: nineAM.addingTimeInterval(5 * 60), temperatureC: 12.9)
        stub.set([morning[1], newer])
        _ = await feed.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub)
        await feed.waitForRefresh("a")
        XCTAssertEqual(stub.urls.count, 2)
        XCTAssertEqual(start(of: stub.urls[1]), morning[1].time.addingTimeInterval(-OfficialObservationFeed.overlap))
        let merged = await feed.snapshot("a")
        XCTAssertEqual(merged?.readings, morning + [newer], "merged by time, oldest first, none twice")

        // Another city is its own.
        _ = await feed.observations(key: "b", station: OfficialStation(id: "KLGA", sitingOK: true), timeZone: Self.nycTimeZone, client: stub)
        XCTAssertEqual(stub.urls.count, 3)
        XCTAssertEqual(stub.urls[2].path, "/stations/KLGA/observations")
        // A city whose station changed starts over: the old station's readings are not the new one's.
        clock.advance(60)
        stub.set([newer])
        let changed = await feed.observations(key: "a", station: OfficialStation(id: "KJFK", sitingOK: true), timeZone: Self.nycTimeZone, client: stub)
        XCTAssertEqual(changed?.stationID, "KJFK")
        XCTAssertEqual(changed?.readings, [newer])
        XCTAssertEqual(OfficialObservationFeed.refreshInterval, 10 * 60)
    }

    func testAFailureIsSwallowedAndNothingIsAskedWhenItShouldNotBe() async {
        let nineAM = Self.midnight.addingTimeInterval(9 * 3600)
        let clock = Clock(nineAM), stub = StationStub()
        let station = OfficialStation(id: "KXXX", sitingOK: true)
        stub.set([OfficialReading(time: nineAM.addingTimeInterval(-600), temperatureC: 10)])

        // Switched off, in a unit test by default, and on a cache-only load.
        let off = OfficialObservationFeed(now: { clock.now }, isEnabled: { false }, fetches: { true })
        let none = await off.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub)
        XCTAssertNil(none)
        let quiet = OfficialObservationFeed(now: { clock.now }, isEnabled: { true }, fetches: { false })
        let silent = await quiet.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub)
        XCTAssertNil(silent)
        let feed = OfficialObservationFeed(now: { clock.now }, isEnabled: { true }, fetches: { true })
        let cached = await feed.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub, allowNetwork: false)
        XCTAssertNil(cached)
        XCTAssertEqual(stub.urls.count, 0)

        // A failed request: no readings, nothing thrown, and no second try for ten minutes.
        stub.fail(true)
        let failed = await feed.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub)
        XCTAssertNil(failed)
        XCTAssertEqual(stub.urls.count, 1)
        stub.fail(false)
        clock.advance(9 * 60)
        let early = await feed.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub)
        XCTAssertNil(early)
        XCTAssertEqual(stub.urls.count, 1, "not hammered after a failure")
        clock.advance(60)
        let retried = await feed.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub)
        XCTAssertEqual(retried?.readings.count, 1)
        XCTAssertEqual(stub.urls.count, 2)
    }

    /// A station that doesn't answer costs a refresh the short wait and no more.
    func testASlowStationDoesNotHoldTheRefresh() async {
        let nineAM = Self.midnight.addingTimeInterval(9 * 3600)
        let stub = StationStub()
        stub.set([OfficialReading(time: nineAM.addingTimeInterval(-600), temperatureC: 10)])
        stub.delay(.milliseconds(600))
        let feed = OfficialObservationFeed(now: { nineAM }, isEnabled: { true }, fetches: { true })
        let station = OfficialStation(id: "KXXX", sitingOK: true)
        let began = Date()
        let first = await feed.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub, waitAtMost: 0.05)
        XCTAssertNil(first)
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.5)
        // The request carried on by itself, and the next refresh has its answer.
        await feed.waitForRefresh("a")
        let second = await feed.observations(key: "a", station: station, timeZone: Self.nycTimeZone, client: stub, waitAtMost: 0.05)
        XCTAssertEqual(second?.readings.count, 1)
        XCTAssertEqual(stub.urls.count, 1)
    }

    func testAMETARStationIsAskedAtAviationWeather() async throws {
        let nineAM = Self.midnight.addingTimeInterval(9 * 3600)
        let stub = StationStub()
        let reports: [OfficialReading] = [
            OfficialReading(time: nineAM.addingTimeInterval(-80 * 60), temperatureC: 11),
            OfficialReading(time: nineAM.addingTimeInterval(-20 * 60), temperatureC: 12),
        ]
        stub.set(reports)
        let feed = OfficialObservationFeed(now: { nineAM }, isEnabled: { true }, fetches: { true })
        let station = OfficialStation(id: "EGZZ", feed: .metarReport, sitingOK: true)
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let got = await feed.observations(key: "london", station: station, timeZone: london, client: stub)
        XCTAssertEqual(got?.readings, reports)
        let asked = try XCTUnwrap(stub.urls.first)
        XCTAssertEqual(asked.host, "aviationweather.gov")
        XCTAssertTrue(asked.absoluteString.contains("ids=EGZZ"))
        XCTAssertTrue(KnownHosts.isAllowed(asked))
        XCTAssertEqual(OfficialObservationFeed.metarRefreshInterval, 20 * 60)
    }

    // MARK: The per-city decay

    func testACityWithNothingMeasuredKeepsTheDefaultsExactly() async {
        let empty: [ObservationAnchorDecay.Band] = []
        XCTAssertEqual(ObservationAnchorDecay.parameters(bands: empty), .standard)
        let thin: [ObservationAnchorDecay.Band] = [
            ObservationAnchorDecay.Band(sae: -40, saa: 100, n: 149), ObservationAnchorDecay.Band(sae: -40, saa: 100, n: 149),
            ObservationAnchorDecay.Band(sae: -40, saa: 100, n: 149),
        ]
        XCTAssertEqual(ObservationAnchorDecay.parameters(bands: thin), .standard, "149 samples say nothing yet")
        let store = ObservationAnchorDecayStore(directory: nil)
        let unknown = await store.parameters(for: "nowhere", now: Self.evening)
        XCTAssertEqual(unknown, ObservationAnchor.Parameters(decayHours: 6.0, maxLeadHours: 12.0))
    }

    func testTheHorizonStopsWhereTheAnchorStopsHelping() {
        func band(share: Double, n: Double = 600) -> ObservationAnchorDecay.Band {
            ObservationAnchorDecay.Band(sae: share * 1000, saa: 1000, n: n)
        }
        // Error that fades the way the default assumes: the default, to within the fit.
        let typical = ObservationAnchorDecay.parameters(bands: [band(share: exp(-1.5 / 6)), band(share: exp(-4.5 / 6)), band(share: exp(-9.0 / 6))])
        XCTAssertEqual(typical.maxLeadHours, 12)
        XCTAssertEqual(typical.decayHours, 6, accuracy: 1e-6)
        // San Francisco's shape: fine to 3 hours, worse from 4 to 12. The anchor stops early.
        let coastal = ObservationAnchorDecay.parameters(bands: [band(share: 0.7), band(share: -0.1), band(share: -0.2)])
        XCTAssertEqual(coastal.maxLeadHours, 3)
        // Worse only from 7 hours on: it stops at 6.
        let halfDay = ObservationAnchorDecay.parameters(bands: [band(share: 0.78), band(share: 0.45), band(share: -0.2)])
        XCTAssertEqual(halfDay.maxLeadHours, 6)
        XCTAssertEqual(halfDay.decayHours, 6, accuracy: 0.6)
        // Error that fades fast: a shorter decay, inside its bounds.
        let quick = ObservationAnchorDecay.parameters(bands: [band(share: 0.3), band(share: 0.1), band(share: 0.06)])
        XCTAssertLessThan(quick.decayHours, 4)
        XCTAssertGreaterThanOrEqual(quick.decayHours, 2)
        // And one that lasts: longer, and never past 12.
        let slow = ObservationAnchorDecay.parameters(bands: [band(share: 0.95), band(share: 0.9), band(share: 0.85)])
        XCTAssertGreaterThan(slow.decayHours, 8)
        XCTAssertLessThanOrEqual(slow.decayHours, 12)
        XCTAssertEqual(slow.maxLeadHours, 12)
        // The first three hours are always anchored, whatever was measured there.
        let odd = ObservationAnchorDecay.parameters(bands: [band(share: -0.5), band(share: -0.5), band(share: -0.5)])
        XCTAssertEqual(odd.maxLeadHours, 3)
        XCTAssertEqual(odd.decayHours, 2)
    }

    /// Hours an hour apart from `start`, all at `temperature`.
    private func flat(_ temperature: Double, from start: Date, count: Int) -> [HourlyForecast] {
        (0..<count).map {
            HourlyForecast(time: start.addingTimeInterval(Double($0) * 3600), temperature: temperature, weatherCode: 3, isDay: true)
        }
    }

    /// Two made-up cities over a month. In one the forecast's error fades as the default assumes. In the
    /// other it is gone after three hours and turns the other way. Each learns its own horizon.
    func testACityLearnsItsOwnHorizonFromWhatTheStationLaterReports() async {
        func learn(share: @Sendable (Double) -> Double) async -> ObservationAnchor.Parameters {
            let store = ObservationAnchorDecayStore(directory: nil)
            var parameters = ObservationAnchor.Parameters.standard
            for round in 0..<70 {
                let issued = Self.midnight.addingTimeInterval(Double(round) * 13 * 3600 + 1800)
                let anchor: Double = round % 2 == 0 ? 2 : -1.5
                let firstHour = issued.addingTimeInterval(1800)
                await store.note(key: "city", issued: issued, anchorC: anchor, unanchored: flat(10, from: firstHour, count: 20))
                // The station then reports each hour: the forecast's error is `share(lead)` of the anchor.
                let readings: [OfficialReading] = (0..<13).map { hour in
                    let valid = firstHour.addingTimeInterval(Double(hour) * 3600)
                    let lead = valid.timeIntervalSince(issued) / 3600
                    return OfficialReading(time: valid, temperatureC: 10 - anchor * share(lead))
                }
                parameters = await store.parameters(for: "city", resolvingWith: readings, now: issued.addingTimeInterval(13 * 3600))
            }
            let waiting = await store.waitingIssues(for: "city")
            XCTAssertEqual(waiting, 0, "every hour was scored")
            return parameters
        }
        let typical = await learn { exp(-$0 / 6) }
        XCTAssertEqual(typical.maxLeadHours, 12)
        XCTAssertEqual(typical.decayHours, 6, accuracy: 0.5)
        let coastal = await learn { $0 <= 3 ? exp(-$0 / 6) : -0.15 }
        XCTAssertEqual(coastal.maxLeadHours, 3)
        let halfDay = await learn { $0 <= 6 ? exp(-$0 / 6) : -0.15 }
        XCTAssertEqual(halfDay.maxLeadHours, 6)
    }

    func testTheDecayStoreIsBoundedAndKeepsItsOwnSmallFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-decay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ObservationAnchorDecayStore(directory: directory)
        let start = Self.midnight
        await store.note(key: "city", issued: start, anchorC: 2, unanchored: flat(10, from: start.addingTimeInterval(3600), count: 30))
        // A second report inside the hour, and an anchor too small to learn from, are not written down.
        await store.note(key: "city", issued: start.addingTimeInterval(1800), anchorC: 2, unanchored: flat(10, from: start.addingTimeInterval(3600), count: 30))
        await store.note(key: "calm", issued: start, anchorC: 0.1, unanchored: flat(10, from: start.addingTimeInterval(3600), count: 30))
        let waiting = await store.waitingIssues(for: "city")
        XCTAssertEqual(waiting, 1)
        let calm = await store.waitingIssues(for: "calm")
        XCTAssertEqual(calm, 0)

        // On disk: one file, beside nothing that is synced, and it survives a relaunch.
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(names, [ObservationAnchorDecayStore.fileName])
        let reopened = ObservationAnchorDecayStore(directory: directory)
        let kept = await reopened.waitingIssues(for: "city")
        XCTAssertEqual(kept, 1)
        // Four hours of readings score the first three hours (the fourth is still within reach of a later one).
        let readings: [OfficialReading] = (1...4).map { OfficialReading(time: start.addingTimeInterval(Double($0) * 3600), temperatureC: 9) }
        _ = await reopened.parameters(for: "city", resolvingWith: readings, now: start.addingTimeInterval(4 * 3600))
        let bands = await reopened.bands(for: "city")
        XCTAssertEqual(bands.map { $0.n.rounded() }, [3, 0, 0])
        XCTAssertEqual(bands[0].sae, 2 * 1 * (1 + 0.999 + 0.999 * 0.999), accuracy: 1e-9)
        // A report the station never answered is dropped after a day and a half.
        _ = await reopened.parameters(for: "city", resolvingWith: [], now: start.addingTimeInterval(37 * 3600))
        let dropped = await reopened.waitingIssues(for: "city")
        XCTAssertEqual(dropped, 0)
        // The default folder is beside the verification log, not in the preferences or the sync file.
        XCTAssertEqual(ObservationAnchorDecayStore.defaultDirectory().lastPathComponent, "anchor")
        XCTAssertEqual(ObservationAnchorDecayStore.defaultDirectory().deletingLastPathComponent().lastPathComponent, "verification")
    }
}
