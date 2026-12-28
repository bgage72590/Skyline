import Foundation
import XCTest
@testable import SkylineCore

/// Three services changed what they accept or answer, and each change left part of the accuracy record
/// empty without an error anyone saw: AWC refuses `hours=6.0`, IEM moved its station lookup, and
/// api.weather.gov sends an empty station list for some gridpoints. Every reply here is made up.
final class AccuracyAPIRegressionTests: XCTestCase {
    // MARK: AWC METAR hours

    private func hoursSent(_ url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "hours" }?.value
    }

    func testMETARHoursAreSentAsAWholeNumber() {
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["LFPG"])), "3")
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["PAMR"], hours: 6)), "6")
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["KPHL"], hours: 36)), "36")
        for hours in [1.0, 3, 6, 36] {
            let text = Endpoints.awcMetar(ids: ["KPHL", "KLGA"], hours: hours).absoluteString
            XCTAssertTrue(text.contains("hours=\(Int(hours))"), text)
            XCTAssertFalse(text.contains(".0"), "AWC answers 400 to \(text)")
        }
    }

    func testAFractionOfAnHourIsRoundedUp() {
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["KPHL"], hours: 2.2)), "3", "never a shorter window than asked for")
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["KPHL"], hours: 35.01)), "36")
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["KPHL"], hours: 0.25)), "1")
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["KPHL"], hours: 0)), "1")
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["KPHL"], hours: -4)), "1")
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["KPHL"], hours: .nan)), "1")
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["KPHL"], hours: .infinity)), "1")
        XCTAssertEqual(hoursSent(Endpoints.awcMetar(ids: ["KPHL"], hours: 1e300)), "720")
    }

    // MARK: IEM station lookup

    func testTheIEMStationLookupPutsTheIDInThePath() {
        XCTAssertEqual(Endpoints.iemStation("PANC")?.absoluteString, "https://mesonet.agron.iastate.edu/api/1/station/PANC.json")
        XCTAssertEqual(Endpoints.iemStation("PHL")?.absoluteString, "https://mesonet.agron.iastate.edu/api/1/station/PHL.json")
        XCTAssertNil(Endpoints.iemStation(""))
        XCTAssertNil(Endpoints.iemStation("PA/NC"))
        XCTAssertNil(Endpoints.iemStation("PANC.json?x=1"))
        XCTAssertNil(Endpoints.iemStation("PA NC"))
        // The daily endpoint did not move.
        XCTAssertEqual(Endpoints.iemDaily(station: "PANC", network: "AK_ASOS", date: "2026-01-25")?.path, "/api/1/daily.json")
    }

    /// `/api/1/station/<id>.json` as IEM sends it: a table schema, then one row per network the id is in.
    private func stationAnswer(id: String, networks: [String]) -> Data {
        let rows: [String] = networks.enumerated().map { index, network in
            #"{"index":\#(index),"id":"\#(id)","synop":null,"name":"MADE-UP FIELD","state":"AK","country":"US","#
                + #""elevation":40.0,"network":"\#(network)","online":true,"params":null,"tzname":"America/Anchorage","#
                + #""longitude":-150.0,"latitude":61.2}"#
        }
        let schema = #"{"fields":[{"name":"index","type":"integer"},{"name":"id","type":"string"},"#
            + #"{"name":"network","type":"string"}],"primaryKey":["index"],"pandas_version":"1.4.0"}"#
        return Data(#"{"schema":\#(schema),"data":[\#(rows.joined(separator: ","))]}"#.utf8)
    }

    func testTheStationAnswerGivesTheASOSNetwork() {
        let alaska = stationAnswer(id: "PANC", networks: ["NWSCLI", "NWSCF6", "RAOB", "AK_ASOS"])
        XCTAssertEqual(WinterObservations.asosNetwork(alaska), "AK_ASOS")
        XCTAssertEqual(WinterObservations.asosNetwork(stationAnswer(id: "PHL", networks: ["TWDR", "PA_ASOS"])), "PA_ASOS")
        XCTAssertNil(WinterObservations.asosNetwork(stationAnswer(id: "PANC", networks: ["NWSCLI", "RAOB"])))
        XCTAssertNil(WinterObservations.asosNetwork(stationAnswer(id: "PANC", networks: [])))
        XCTAssertNil(WinterObservations.asosNetwork(Data(#"{"detail":"No stations found."}"#.utf8)), "IEM's 404 body")
        XCTAssertNil(WinterObservations.asosNetwork(Data(#"{"detail":"Not Found"}"#.utf8)), "the old address's 404 body")
    }

    // MARK: The winter collector says what failed

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }

    private let winterKey = "40.7100,-74.0100"
    /// Noon in New York on 2026-01-24, before any of the days asked about is over.
    private let firstNoon = WinterDates.startOfDay("2026-01-24", timeZone: TimeZone(identifier: "America/New_York")!)!
        .addingTimeInterval(12 * 3600)

    private func snapshot(days: [String], issued: Date) -> WinterSnapshot {
        let candidates = days.enumerated().map { lead, day in
            WinterDayCandidate(day: day, lead: lead, old7: nil, nbm: nil, kuchera: nil, kucheraSfc: nil,
                               mix: nil, shown: nil, validHours: nil, applied: false)
        }
        return WinterSnapshot(key: winterKey, timeZoneIdentifier: "America/New_York", issuedAt: issued, gate: false,
                              qa: false, coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                              forecastGridData: nil, isUSA: true, measurementEnabled: true, days: candidates,
                              modelKinds: String(repeating: "n", count: 48))
    }

    /// Forecasts for `days` (the 24th, the 25th) are stored at noon on the 24th. At noon on the 26th their
    /// observations are asked for.
    private func collectObservations(for days: [String], client: RecordingHTTPClient) async -> (rows: [WinterObsDailyRow], log: [String]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-winter-obs-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(firstNoon)
        let lines = Lines()
        let collector = WinterCollector(directory: dir, client: client, now: { clock.now }, log: { lines.add($0) })
        await collector.collect(snapshot(days: days, issued: clock.now)) { _ in WinterStationRef(id: "KPHL") }
        XCTAssertTrue(client.urls.isEmpty, "nothing is asked for a day that is not over")
        clock.now = firstNoon.addingTimeInterval(2 * 86400)
        await collector.collect(snapshot(days: ["2026-01-26"], issued: clock.now)) { _ in WinterStationRef(id: "KPHL") }
        return (await collector.store.obsDailyRows(), lines.all)
    }

    func testTheCollectorAsksIEMAtTheNewAddressAndAWCForWholeHours() async {
        let station = stationAnswer(id: "PHL", networks: ["TWDR", "PA_ASOS"])
        let client = RecordingHTTPClient { url in
            switch url.path {
            case "/api/1/station/PHL.json": return station
            case "/api/1/daily.json": return Data(#"{"data":[{"snow":2.5,"precip":0.3}]}"#.utf8)
            case "/api/data/metar": return Data("[]".utf8)
            default: throw HTTPError.status(404, url)
            }
        }
        let result = await collectObservations(for: ["2026-01-25"], client: client)
        let asked = client.urls.map(\.absoluteString)
        XCTAssertEqual(asked.first, "https://mesonet.agron.iastate.edu/api/1/station/PHL.json")
        XCTAssertFalse(asked.contains { $0.contains("/api/1/stations") }, "the address that now answers 404")
        XCTAssertTrue(asked.contains { $0.contains("/api/1/daily.json") && $0.contains("network=PA_ASOS") && $0.contains("date=2026-01-25") })
        let metar = asked.first { $0.contains("/api/data/metar") }
        XCTAssertEqual(metar.map { $0.contains("hours=36") && !$0.contains("36.0") }, true, metar ?? "no METAR request")
        XCTAssertEqual(result.rows.map(\.day), ["2026-01-25"])
        XCTAssertEqual(result.rows.first?.snowIn, 2.5)
        XCTAssertEqual(result.log, [], "nothing failed")
    }

    func testAFailedNetworkLookupIsLoggedOnceForTheStation() async {
        let client = RecordingHTTPClient { url in throw HTTPError.status(404, url) }
        let result = await collectObservations(for: ["2026-01-24", "2026-01-25"], client: client)
        XCTAssertEqual(result.log, ["winter observations KPHL incomplete: IEM station PHL: HTTP 404; IEM station KPHL: HTTP 404"])
        XCTAssertEqual(client.urls.map(\.path), ["/api/1/station/PHL.json", "/api/1/station/KPHL.json"],
                       "as before, nothing else is asked without a network")
        XCTAssertEqual(result.rows, [])
    }

    func testAnAnswerWithNoASOSNetworkIsLogged() async {
        let answer = stationAnswer(id: "PHL", networks: ["NWSCLI"])
        let client = RecordingHTTPClient { url in
            if url.path == "/api/1/station/PHL.json" { return answer }
            if url.path == "/api/1/station/KPHL.json" { return Data("<html>".utf8) }
            throw URLError(.timedOut)
        }
        let result = await collectObservations(for: ["2026-01-25"], client: client)
        XCTAssertEqual(result.log.count, 1)
        XCTAssertEqual(result.log.first, "winter observations KPHL incomplete: IEM station PHL: no _ASOS network in the answer; "
            + "IEM station KPHL: no _ASOS network in the answer")
    }

    func testFailedDaysAndMETARsShareOneLine() async {
        let station = stationAnswer(id: "PHL", networks: ["PA_ASOS"])
        let client = RecordingHTTPClient { url in
            switch url.path {
            case "/api/1/station/PHL.json": return station
            case "/api/1/daily.json": return Data("oops".utf8)
            default: throw URLError(.timedOut)
            }
        }
        let result = await collectObservations(for: ["2026-01-24", "2026-01-25"], client: client)
        // Two days, two ids each, and the METARs: five failures, one line.
        XCTAssertEqual(result.log, ["winter observations KPHL incomplete: IEM daily PHL 2026-01-24: answer not readable; "
            + "IEM daily KPHL 2026-01-24: answer not readable; IEM daily PHL 2026-01-25: answer not readable; and 2 more"])
        XCTAssertEqual(result.rows, [], "an answer that can't be read is not an observation, as before")
    }

    func testFailureLines() {
        XCTAssertNil(WinterCollector.failureLine(station: "PAFA", failures: []))
        XCTAssertEqual(WinterCollector.failureLine(station: "PAFA", failures: ["METARs: HTTP 400"]),
                       "winter observations PAFA incomplete: METARs: HTTP 400")
        let url = URL(string: "https://aviationweather.gov/api/data/metar")!
        XCTAssertEqual(WinterCollector.failureReason(HTTPError.status(400, url)), "HTTP 400")
        XCTAssertEqual(WinterCollector.failureReason(HTTPError.throttled(429, url, retryAfter: 60)), "HTTP 429")
        XCTAssertEqual(WinterCollector.failureReason(HTTPError.invalidResponse), "no usable answer in time")
        XCTAssertEqual(WinterCollector.failureReason(URLError(.timedOut)), "network error -1001")
        XCTAssertEqual(WinterCollector.failureReason(CancellationError()), "request failed")
        XCTAssertFalse(WinterCollector.failureReason(HTTPError.status(400, url)).contains("aviationweather"), "no address in the log")
    }
}

/// A gridpoint whose station list comes back empty is not a place with no airport. The place keeps, or
/// gets, a nearby airport that passes the siting rule, and is only left unchecked when there is none.
final class StationFallbackTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let newYork = ForecastReplay.newYorkKey
    private let midtown = Coordinate(latitude: 40.75, longitude: -73.99)
    private let listURL = URL(string: "https://api.weather.gov/gridpoints/OKX/33,42/stations")!

    private struct Airport {
        var id: String
        var site: String
        var latitude: Double
        var longitude: Double
        var elevationM: Double
        var types = ["METAR"]

        var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }
    }

    /// About 10 km from the point.
    private let laGuardia = Airport(id: "KLGA", site: "New York/La Guardia", latitude: 40.78, longitude: -73.88, elevationM: 6,
                                    types: ["METAR", "TAF"])
    /// About 23 km: inside the siting rule's 25 km, past the 15 km allowed while the city's elevation isn't known.
    private let kennedy = Airport(id: "KJFK", site: "New York/Kennedy Intl", latitude: 40.64, longitude: -73.76, elevationM: 4,
                                  types: ["METAR", "TAF"])
    /// About 28 km: inside the 50 km a truth station may be at, outside the 25 km of the siting rule.
    private let outlying = Airport(id: "KXXX", site: "Made-Up Field", latitude: 41.0, longitude: -74.0, elevationM: 20)
    /// Next door, and 390 m above a city at 10 m.
    private let hilltop = Airport(id: "K12N", site: "Made-Up Hilltop", latitude: 40.76, longitude: -74.03, elevationM: 400)
    /// Nearest of all, and it sends no METARs.
    private let silent = Airport(id: "K99Z", site: "Made-Up Heliport", latitude: 40.75, longitude: -73.98, elevationM: 8, types: [])

    private static let emptyList = Data(#"{"type":"FeatureCollection","features":[],"observationStations":[]}"#.utf8)

    /// AWC `stationinfo` rows.
    private static func stationInfo(_ airports: [Airport]) -> Data {
        let rows: [String] = airports.map { airport in
            let types = airport.types.map { "\"\($0)\"" }.joined(separator: ",")
            return #"{"icaoId":"\#(airport.id)","id":"\#(airport.id)","site":"\#(airport.site)","lat":\#(airport.latitude),"#
                + #""lon":\#(airport.longitude),"elev":\#(airport.elevationM),"siteType":[\#(types)]}"#
        }
        return Data("[\(rows.joined(separator: ","))]".utf8)
    }

    /// One AWC METAR row for each id, half an hour old.
    private static func metars(_ ids: [String], at now: Date) -> Data {
        let stamp = Int(now.timeIntervalSince1970) - 1800
        let rows = ids.map { #"{"icaoId":"\#($0)","obsTime":\#(stamp),"rawOb":"\#($0) 010000Z 27010KT 10SM FEW050 02/M03 A3001"}"# }
        return Data("[\(rows.joined(separator: ","))]".utf8)
    }

    /// The station list is always empty. `airports` nil: AWC's station search fails. `reporting` nil: its
    /// METAR request fails. Readings come for whatever station is asked.
    private func replies(_ clock: TestClock, airports: [Airport]?,
                         reporting: [String]? = nil) -> @Sendable (URL) async throws -> Data {
        { url in
            if url.host == "aviationweather.gov" {
                if url.path.hasSuffix("/stationinfo") {
                    guard let airports else { throw URLError(.timedOut) }
                    return StationFallbackTests.stationInfo(airports)
                }
                guard let reporting else { throw URLError(.timedOut) }
                return StationFallbackTests.metars(reporting, at: clock.now)
            }
            let text = url.absoluteString
            if text.contains("/observations") {
                let start = clock.now.addingTimeInterval(-4 * 3600)
                let features: [String] = (0..<36).map { i in
                    let stamp = ISO8601DateFormatter().string(from: start.addingTimeInterval(Double(i) * 600))
                    return #"{"properties":{"timestamp":"\#(stamp)","temperature":{"unitCode":"wmoUnit:degC","value":10,"qualityControl":"V"}}}"#
                }
                return Data(#"{"features":[\#(features.joined(separator: ","))]}"#.utf8)
            }
            if text.hasSuffix("/stations") { return StationFallbackTests.emptyList }
            throw URLError(.badURL)
        }
    }

    private func scratch(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-station-fallback-\(name)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Two forecasts that came due before `now`, so the next look goes for readings.
    private func due(_ now: Date) -> [ForecastRecord] {
        let values: [String: SourceValues] = [VerificationSource.blend.rawValue: SourceValues(t: 11)]
        return [ForecastRecord(loc: newYork, issued: now.addingTimeInterval(-6 * 3600), valid: now.addingTimeInterval(-2 * 3600), f: values),
                ForecastRecord(loc: newYork, issued: now.addingTimeInterval(-6 * 3600), valid: now.addingTimeInterval(-3600), f: values)]
    }

    /// Thirty checked hours at `station`, which makes it the city's truth station.
    private func checked(at station: String) -> [VerifiedRecord] {
        let values: [String: SourceValues] = [VerificationSource.blend.rawValue: SourceValues(t: 11)]
        return (1...30).map { h in
            let valid = t0.addingTimeInterval(-Double(h + 2) * 3600)
            return VerifiedRecord(ForecastRecord(loc: newYork, issued: valid.addingTimeInterval(-3 * 3600), valid: valid, f: values),
                                  ObservedHour(t: 10, stationID: station))
        }
    }

    private func awcRequests(_ http: RecordingHTTPClient) -> [URL] {
        http.urls.filter { $0.host == "aviationweather.gov" }
    }

    private func readingsAsked(_ http: RecordingHTTPClient) -> [String] {
        http.urls.map(\.absoluteString).filter { $0.contains("/observations") }
    }

    // MARK: (1) the city's own truth station

    func testAnEmptyListKeepsTheStationTheCitysPairsUse() async throws {
        let clock = TestClock(t0)
        // AWC is down, and is not needed: the station is already known with its place and height.
        let http = RecordingHTTPClient(handler: replies(clock, airports: nil))
        let verifier = ForecastVerifier(directory: scratch("kept"), client: http, now: { clock.now })
        // Fetched eight days ago, so the list is asked again, and this time it comes back empty.
        await verifier.seedVerificationStationMeta(key: newYork, stationID: "KJFK",
                                                   stationName: "New York, Kennedy International Airport",
                                                   fetched: t0.addingTimeInterval(-8 * 86400))
        let seeded = MetarStationPick(stationID: "KJFK", name: "New York, Kennedy International Airport",
                                      coordinate: kennedy.coordinate, elevationM: 4,
                                      distanceKm: NexradStation.distanceKm(midtown, kennedy.coordinate),
                                      elevationDeltaM: -6, pickedAt: t0.addingTimeInterval(-8 * 86400))
        await verifier.seedBenchmark(station: seeded, key: newYork, cityElevationM: 10)
        await verifier.testingSeedVerified(checked(at: "KJFK"))
        await verifier.record(due(t0), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: midtown, cityElevationM: 10)

        XCTAssertTrue(http.urls.contains { $0.absoluteString.hasSuffix("/stations") }, "the list was asked")
        let station = await verifier.verificationStationID(for: newYork)
        XCTAssertEqual(station, "KJFK", "an empty list used to erase it")
        let report = await verifier.report(newYork)
        XCTAssertEqual(report.stationName, "New York, Kennedy International Airport")
        XCTAssertFalse(readingsAsked(http).isEmpty)
        XCTAssertTrue(readingsAsked(http).allSatisfy { $0.contains("api.weather.gov/stations/KJFK/observations") })
        XCTAssertEqual(awcRequests(http), [], "nothing new to find out")
        let benchmark = await verifier.benchmarkStation(for: newYork)
        XCTAssertEqual(benchmark, seeded)
        let backingOff = await verifier.shouldSkipUSStationSeed(key: newYork, now: clock.now)
        XCTAssertFalse(backingOff)
        let siting = await verifier.usStationSitingOK(for: newYork)
        XCTAssertEqual(siting, true)

        // The station is fresh again: the list is not asked on the next refresh.
        let lists = http.urls.filter { $0.absoluteString.hasSuffix("/stations") }.count
        clock.now = t0.addingTimeInterval(2 * 3600)
        await verifier.record(due(clock.now), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: midtown, cityElevationM: 10)
        XCTAssertEqual(http.urls.filter { $0.absoluteString.hasSuffix("/stations") }.count, lists)
    }

    /// The state an earlier build left a place in: no station, a failed siting verdict, no benchmark
    /// station and a day's back-off. This also covers (4), the back-off being cleared.
    func testAPlaceForgottenEarlierComesBackOnItsTruthStation() async throws {
        let clock = TestClock(t0)
        let http = RecordingHTTPClient(handler: replies(clock, airports: nil))
        let verifier = ForecastVerifier(directory: scratch("forgotten"), client: http, now: { clock.now })
        await verifier.testingSeedVerified(checked(at: "KJFK"))
        await verifier.record(due(t0), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: midtown, cityElevationM: 10)
        // The list is empty and AWC can't be asked: the place is forgotten, as before.
        var station = await verifier.verificationStationID(for: newYork)
        XCTAssertNil(station)
        var siting = await verifier.usStationSitingOK(for: newYork)
        XCTAssertEqual(siting, false)
        var backingOff = await verifier.shouldSkipUSStationSeed(key: newYork, now: clock.now)
        XCTAssertTrue(backingOff)
        XCTAssertEqual(readingsAsked(http), [])

        // Inside the day's back-off nothing is asked, of the list or of AWC.
        let asked = http.urls.count
        clock.now = t0.addingTimeInterval(2 * 3600)
        http.handler = replies(clock, airports: [laGuardia, kennedy])
        await verifier.record(due(clock.now), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: midtown, cityElevationM: 10)
        XCTAssertEqual(http.urls.count, asked)

        // A day later the list is read again, still empty, and AWC answers.
        clock.now = t0.addingTimeInterval(25 * 3600)
        http.resetURLs()
        await verifier.record(due(clock.now), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: midtown, cityElevationM: 10)

        station = await verifier.verificationStationID(for: newYork)
        XCTAssertEqual(station, "KJFK", "La Guardia is nearer; the city's pairs are Kennedy's")
        XCTAssertFalse(readingsAsked(http).isEmpty)
        XCTAssertTrue(readingsAsked(http).allSatisfy { $0.contains("api.weather.gov/stations/KJFK/observations") })
        XCTAssertEqual(awcRequests(http).map(\.path), ["/api/data/stationinfo"], "one request: no choice to make between airports")
        let seeded = await verifier.benchmarkStation(for: newYork)
        let benchmark = try XCTUnwrap(seeded)
        XCTAssertEqual(benchmark.stationID, "KJFK")
        XCTAssertEqual(benchmark.name, "New York/Kennedy Intl")
        XCTAssertEqual(benchmark.coordinate, kennedy.coordinate)
        XCTAssertEqual(benchmark.elevationM, 4)
        XCTAssertEqual(benchmark.elevationDeltaM, -6)
        XCTAssertEqual(benchmark.distanceKm, NexradStation.distanceKm(midtown, kennedy.coordinate), accuracy: 0.01)
        XCTAssertEqual(benchmark.distanceKm, 23, accuracy: 1)
        siting = await verifier.usStationSitingOK(for: newYork)
        XCTAssertEqual(siting, true, "the verdict the forgetting left is undone")
        // Asked for an hour that was inside the old back-off: it is gone, not merely over.
        backingOff = await verifier.shouldSkipUSStationSeed(key: newYork, now: t0.addingTimeInterval(3600))
        XCTAssertFalse(backingOff)
        let pairs = await verifier.syncFile().pairs.filter { $0.r.issued > t0 }
        XCTAssertFalse(pairs.isEmpty, "new hours are checked again")
        XCTAssertEqual(Set(pairs.map(\.o.stationID)), ["KJFK"])
    }

    // MARK: (2) a nearby airport from AWC

    func testAnEmptyListFallsBackToTheNearestAirportThatPasses() async throws {
        let clock = TestClock(t0)
        let nearby = [outlying, kennedy, hilltop, silent, laGuardia]
        let http = RecordingHTTPClient(handler: replies(clock, airports: nearby, reporting: ["KJFK", "KLGA"]))
        let verifier = ForecastVerifier(directory: scratch("nearest"), client: http, now: { clock.now })
        await verifier.record(due(t0), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: midtown, cityElevationM: 10)

        let station = await verifier.verificationStationID(for: newYork)
        XCTAssertEqual(station, "KLGA")
        let report = await verifier.report(newYork)
        XCTAssertEqual(report.stationName, "New York/La Guardia")
        XCTAssertFalse(readingsAsked(http).isEmpty)
        XCTAssertTrue(readingsAsked(http).allSatisfy { $0.contains("api.weather.gov/stations/KLGA/observations") })
        let seeded = await verifier.benchmarkStation(for: newYork)
        let benchmark = try XCTUnwrap(seeded)
        XCTAssertEqual(benchmark.stationID, "KLGA")
        XCTAssertEqual(benchmark.coordinate, laGuardia.coordinate)
        XCTAssertEqual(benchmark.elevationM, 6)
        XCTAssertEqual(benchmark.elevationDeltaM, -4)
        XCTAssertEqual(benchmark.distanceKm, 10, accuracy: 1)
        XCTAssertEqual(benchmark.pickedAt, t0)
        let siting = await verifier.usStationSitingOK(for: newYork)
        XCTAssertEqual(siting, true)
        let backingOff = await verifier.shouldSkipUSStationSeed(key: newYork, now: clock.now)
        XCTAssertFalse(backingOff)

        // Two requests to AWC: the airports around the point, then the METARs of the two that pass.
        let awc = awcRequests(http)
        XCTAssertEqual(awc.map(\.path), ["/api/data/stationinfo", "/api/data/metar"])
        let query = URLComponents(url: try XCTUnwrap(awc.last), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "ids" }?.value, "KLGA,KJFK")
        XCTAssertEqual(query.first { $0.name == "hours" }?.value, "6")
        let pairs = await verifier.syncFile().pairs
        XCTAssertEqual(pairs.count, 2)
        XCTAssertEqual(Set(pairs.map(\.o.stationID)), ["KLGA"])
    }

    func testAnAirportThatHasGoneQuietIsPassedOver() async {
        for (reporting, expected) in [(["KJFK"], "KJFK"), ([], "KLGA"), (nil, "KLGA")] as [([String]?, String)] {
            let clock = TestClock(t0)
            let http = RecordingHTTPClient(handler: replies(clock, airports: [laGuardia, kennedy], reporting: reporting))
            let verifier = ForecastVerifier(directory: scratch("quiet"), client: http, now: { clock.now })
            await verifier.record(due(t0), key: newYork)
            await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: midtown, cityElevationM: 10)
            let station = await verifier.verificationStationID(for: newYork)
            XCTAssertEqual(station, expected, "reporting: \(reporting.map { "\($0)" } ?? "AWC can't say"); the nearest when none is known to report")
        }
    }

    // MARK: (3) the siting limits

    func testAnAirportOutsideTheSitingLimitsIsNotTaken() async {
        let clock = TestClock(t0)
        // 28 km away, 390 m up, and one that sends no METARs.
        let http = RecordingHTTPClient(handler: replies(clock, airports: [outlying, hilltop, silent], reporting: ["KXXX", "K12N"]))
        let verifier = ForecastVerifier(directory: scratch("limits"), client: http, now: { clock.now })
        // An earlier build's station and what it taught, so there is something to let go of.
        await verifier.seedVerificationStationMeta(key: newYork, stationID: "SFOC1", fetched: t0.addingTimeInterval(-3600))
        let stoodIn = MetarStationPick(stationID: "SFOC1", coordinate: midtown, elevationM: 10, distanceKm: 1,
                                       elevationDeltaM: 0, pickedAt: t0)
        await verifier.seedBenchmark(station: stoodIn, key: newYork, cityElevationM: 10)
        await verifier.record(due(t0), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: midtown, cityElevationM: 10)

        let station = await verifier.verificationStationID(for: newYork)
        XCTAssertNil(station)
        XCTAssertEqual(readingsAsked(http), [], "no readings are asked of anyone")
        let benchmark = await verifier.benchmarkStation(for: newYork)
        XCTAssertNil(benchmark)
        let siting = await verifier.usStationSitingOK(for: newYork)
        XCTAssertEqual(siting, false)
        let backingOff = await verifier.shouldSkipUSStationSeed(key: newYork, now: clock.now.addingTimeInterval(23 * 3600))
        XCTAssertTrue(backingOff, "the day's back-off still follows a place with no station")
        XCTAssertEqual(awcRequests(http).map(\.path), ["/api/data/stationinfo"], "no METARs are asked for when none passes")
    }

    func testWithoutTheCitysElevationOnlyFifteenKilometresPass() async {
        for (elevation, expected) in [(nil, nil), (10, "KJFK")] as [(Double?, String?)] {
            let clock = TestClock(t0)
            let http = RecordingHTTPClient(handler: replies(clock, airports: [kennedy], reporting: ["KJFK"]))
            let verifier = ForecastVerifier(directory: scratch("unknown-height"), client: http, now: { clock.now })
            await verifier.record(due(t0), key: newYork)
            await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: midtown, cityElevationM: elevation)
            let station = await verifier.verificationStationID(for: newYork)
            XCTAssertEqual(station, expected, "23 km away, city elevation \(elevation.map { "\($0)" } ?? "unknown")")
        }
    }

    /// The fallback needs the place's coordinates. Without them the place is forgotten as before.
    func testWithoutAPointNothingIsLookedFor() async {
        let clock = TestClock(t0)
        let http = RecordingHTTPClient(handler: replies(clock, airports: [laGuardia], reporting: ["KLGA"]))
        let verifier = ForecastVerifier(directory: scratch("no-point"), client: http, now: { clock.now })
        await verifier.record(due(t0), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: listURL, near: nil, cityElevationM: 10)
        let station = await verifier.verificationStationID(for: newYork)
        XCTAssertNil(station)
        XCTAssertEqual(awcRequests(http), [])
    }

    // MARK: (4) the back-off

    func testTheSeedBackOffCanBeCleared() async {
        let dir = scratch("back-off")
        let store = BenchmarkStore(directory: dir, client: PR1HTTPClient(), now: { [t0] in t0 })
        await store.noteUSStationSeedFailure(key: newYork, until: t0.addingTimeInterval(86400))
        var backingOff = await store.shouldSkipUSStationSeed(key: newYork, now: t0)
        XCTAssertTrue(backingOff)
        await store.clearUSStationSeedFailure(key: newYork)
        backingOff = await store.shouldSkipUSStationSeed(key: newYork, now: t0)
        XCTAssertFalse(backingOff)
        // It is gone from the file as well.
        let reopened = BenchmarkStore(directory: dir, client: PR1HTTPClient(), now: { [t0] in t0 })
        backingOff = await reopened.shouldSkipUSStationSeed(key: newYork, now: t0)
        XCTAssertFalse(backingOff)
    }

    /// The store's own answer, without a verifier: what it returns, and that it saves nothing itself.
    func testTheStoreOffersAStationAndSavesNothing() async {
        let clock = TestClock(t0)
        let http = RecordingHTTPClient(handler: replies(clock, airports: [kennedy, laGuardia], reporting: ["KLGA", "KJFK"]))
        let store = BenchmarkStore(directory: scratch("store"), client: http, now: { clock.now })
        let nearest = await store.usFallbackStation(key: newYork, near: midtown, cityElevationM: 10, preferring: nil)
        XCTAssertEqual(nearest?.stationID, "KLGA")
        let preferred = await store.usFallbackStation(key: newYork, near: midtown, cityElevationM: 10, preferring: " kjfk")
        XCTAssertEqual(preferred?.stationID, "KJFK")
        let notNearby = await store.usFallbackStation(key: newYork, near: midtown, cityElevationM: 10, preferring: "KPHL")
        XCTAssertEqual(notNearby?.stationID, "KLGA", "a preferred station that is not among them changes nothing")
        let saved = await store.station(for: newYork)
        XCTAssertNil(saved)
    }
}
