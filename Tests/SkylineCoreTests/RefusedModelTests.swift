import Foundation
import XCTest
@testable import SkylineCore

/// Open-Meteo refuses a whole request over one model name it no longer knows. That used to send every US city to the
/// backup source; now the name is found, left out for a while, and the rest of the forecast stays (review section 4).
final class RefusedModelTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_791_725_400)
    private let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                      coordinate: Coordinate(latitude: 40.71, longitude: -74.01), timeZoneIdentifier: "America/New_York")
    private let boston = WeatherLocation(name: "Boston", region: "MA", country: "United States",
                                         coordinate: Coordinate(latitude: 42.36, longitude: -71.06), timeZoneIdentifier: "America/New_York")
    private let paris = WeatherLocation(name: "Paris", country: "France", coordinate: Coordinate(latitude: 48.85, longitude: 2.35),
                                        timeZoneIdentifier: "Europe/Paris")
    private let us = ["best_match", "gfs_hrrr", "ncep_rrfs_conus", "ecmwf_ifs025", "gfs_seamless", "icon_seamless"]
    private let world = ["best_match", "ecmwf_ifs025", "gfs_seamless", "icon_seamless"]

    // MARK: One bad name

    func testAUSCityKeepsItsForecastWithoutTheRefusedModel() async throws {
        let server = Server(refusing: ["ncep_rrfs_conus"])
        let report = try await service(server).report(for: nyc)
        assertBlend(report)
        XCTAssertTrue(report.sources.contains(ForecastModel.ecmwf.displayName), "\(report.sources)")
        XCTAssertEqual(server.asked, [us, without(["ncep_rrfs_conus"], from: us)], "asked in full once, then without the newest model")
    }

    func testAnyModelCanBeTheRefusedOne() async throws {
        for (place, all) in [(nyc, us), (paris, world)] {
            for refused in all.dropFirst() {
                let server = Server(refusing: [refused])
                let report = try await service(server).report(for: place)
                assertBlend(report, "\(place.name) without \(refused)")
                XCTAssertEqual(server.asked.last, without([refused], from: all), "only that one goes")
                XCTAssertLessThanOrEqual(server.asked.count, all.count)
            }
        }
    }

    func testTwoRefusedModels() async throws {
        let regional = Server(refusing: ["ncep_rrfs_conus", "gfs_hrrr"])
        assertBlend(try await service(regional).report(for: nyc))
        XCTAssertEqual(regional.asked.last, without(["ncep_rrfs_conus", "gfs_hrrr"], from: us))
        // An unlikely pair isn't searched for: the forecast then rests on best_match (and on NWS in the US).
        let pair = Server(refusing: ["icon_seamless", "ecmwf_ifs025"])
        assertBlend(try await service(pair).report(for: paris))
        XCTAssertEqual(pair.asked.last, ["best_match"])
    }

    /// A background refresh downloads the other half first, and used to settle for it.
    func testABackgroundRefreshKeepsTheOtherModelsToo() async throws {
        let server = Server(refusing: ["ncep_rrfs_conus"])
        let report = try await service(server).report(for: nyc, role: .background)
        assertBlend(report)
        XCTAssertTrue(report.sources.contains(ForecastModel.ecmwf.displayName), "\(report.sources)")
        XCTAssertEqual(server.asked.last, without(["ncep_rrfs_conus"], from: us))
    }

    // MARK: Remembering it

    func testTheNextCityLeavesItOutAtOnce() async throws {
        let server = Server(refusing: ["ncep_rrfs_conus"])
        let service = service(server)
        _ = try await service.report(for: nyc)
        server.reset()
        assertBlend(try await service.report(for: boston))
        XCTAssertEqual(server.asked, [without(["ncep_rrfs_conus"], from: us)], "one request, no second search")
        server.reset()
        assertBlend(try await service.report(for: paris))
        XCTAssertEqual(server.asked, [world], "a list without that model is untouched")
    }

    func testARelaunchRemembersItAndSixHoursLaterItIsAskedForAgain() async throws {
        let directory = try scratch(), clock = TestClock(t0), server = Server(refusing: ["ncep_rrfs_conus"])
        _ = try await service(server, clock: clock, directory: directory).report(for: nyc)

        server.reset()
        clock.now = t0.addingTimeInterval(5.9 * 3600)
        let relaunched = service(server, clock: clock, directory: directory)
        assertBlend(try await relaunched.report(for: nyc))
        XCTAssertEqual(server.asked, [without(["ncep_rrfs_conus"], from: us)])

        // Open-Meteo knows the name again.
        server.reset(refusing: [])
        clock.now = t0.addingTimeInterval(6.1 * 3600)
        assertBlend(try await relaunched.report(for: nyc))
        XCTAssertEqual(server.asked, [us])
    }

    // MARK: Staying inside the limits

    func testAQuotaReplyEndsTheSearch() async throws {
        let server = Server(refusing: ["icon_seamless"])
        server.failure = (after: 2, error: { .dailyLimit(host: $0.host ?? "") })
        let clock = TestClock(t0), service = service(server, clock: clock)
        let report = try await service.report(for: nyc)
        XCTAssertEqual(report.forecastMode, .nwsOnly)
        XCTAssertEqual(server.asked.count, 3, "nothing is asked after the quota reply")
        let limited = await service.dailyLimit(for: OpenMeteoQuota.forecastHost)
        XCTAssertNotNil(limited, "and it still counts as one")
    }

    func testABusyReplyEndsTheSearch() async throws {
        let server = Server(refusing: ["icon_seamless"])
        server.failure = (after: 2, error: { .throttled(503, $0, retryAfter: 60) })
        let service = service(server)
        let report = try await service.report(for: nyc)
        XCTAssertEqual(report.forecastMode, .nwsOnly)
        XCTAssertEqual(server.asked.count, 3)
        let backoff = await service.backoff(for: OpenMeteoQuota.forecastHost)
        XCTAssertNotNil(backoff)
    }

    func testAnotherKindOfErrorStartsNoSearch() async throws {
        let server = Server(refusing: [])
        server.failure = (after: 0, error: { .status(500, $0) })
        _ = try await service(server).report(for: nyc)
        XCTAssertEqual(Set(server.asked), [us], "a server error says nothing about the names")
    }

    func testWhenEveryRequestIsRefusedTheSearchRestsForAnHour() async throws {
        let server = Server(refusing: Set(us)), clock = TestClock(t0), service = service(server, clock: clock)
        let first = try await service.report(for: nyc)
        XCTAssertEqual(first.forecastMode, .nwsOnly, "the backup source, as before")
        let search = 1 + ForecastModel.smallerRequests(than: ForecastModel.models(inCONUS: true)).count
        XCTAssertEqual(server.asked.count, search)

        server.reset()
        clock.now = t0.addingTimeInterval(20 * 60)
        _ = try await service.report(for: nyc)
        XCTAssertEqual(server.asked, [us], "one request, in case it's over")

        server.reset()
        clock.now = t0.addingTimeInterval(61 * 60)
        _ = try await service.report(for: nyc)
        XCTAssertEqual(server.asked.count, search)
    }

    // MARK: The requests

    func testSmallerRequestsLeaveOutOneModelAtATime() {
        XCTAssertEqual(ForecastModel.smallerRequests(than: ForecastModel.models(inCONUS: true)), [
            [.bestMatch, .hrrr, .ecmwf, .gfs, .icon],
            [.bestMatch, .rrfs, .ecmwf, .gfs, .icon],
            [.bestMatch, .hrrr, .rrfs, .ecmwf, .gfs],
            [.bestMatch, .hrrr, .rrfs, .gfs, .icon],
            [.bestMatch, .hrrr, .rrfs, .ecmwf, .icon],
            [.bestMatch, .ecmwf, .gfs, .icon],
            [.bestMatch],
        ])
        XCTAssertEqual(ForecastModel.smallerRequests(than: ForecastModel.models(inCONUS: false)), [
            [.bestMatch, .ecmwf, .gfs], [.bestMatch, .gfs, .icon], [.bestMatch, .ecmwf, .icon], [.bestMatch],
        ])
        XCTAssertEqual(ForecastModel.smallerRequests(than: [.bestMatch, .icon]), [[.bestMatch]])
        XCTAssertEqual(ForecastModel.smallerRequests(than: [.bestMatch]), [], "nothing left to leave out")
    }

    func testOnlyTheModelsChangeInTheRequest() throws {
        let url = Endpoints.openMeteoForecastA(nyc.coordinate, models: ForecastModel.models(inCONUS: true))
        XCTAssertEqual(Endpoints.models(in: url), ForecastModel.models(inCONUS: true))
        XCTAssertEqual(Endpoints.forecast(url, models: Endpoints.models(in: url)), url, "all of them: the same request, byte for byte")
        let fewer = Endpoints.forecast(url, models: [.bestMatch, .gfs])
        XCTAssertEqual(Endpoints.models(in: fewer), [.bestMatch, .gfs])
        func others(_ url: URL) throws -> [URLQueryItem] {
            try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems).filter { $0.name != "models" }
        }
        XCTAssertEqual(try others(fewer), try others(url))
        XCTAssertEqual(fewer.host, url.host)
        XCTAssertEqual(fewer.path, url.path)
    }

    // MARK: Helpers

    private func assertBlend(_ report: WeatherReport, _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(report.forecastMode, .blend, message, line: line)
        XCTAssertFalse(report.isOfflineFallback, message, line: line)
        XCTAssertNil(report.fallbackCause, message, line: line)
        XCTAssertGreaterThan(report.hourly.count, 48, message, line: line)
        XCTAssertFalse(report.minutely.isEmpty, message, line: line)
    }

    private func without(_ left: Set<String>, from all: [String]) -> [String] { all.filter { !left.contains($0) } }

    private func service(_ server: Server, clock: TestClock? = nil, directory: URL? = nil) -> WeatherService {
        let clock = clock ?? TestClock(t0)
        return WeatherService(client: RecordingHTTPClient { try await server.reply(to: $0) },
                              cache: ResponseCache(directory: directory, now: { clock.now }), now: { clock.now },
                              sourceFallbackEnabled: { true })
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("refused-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

/// Open-Meteo as it answers: 400 for a list with a name it doesn't know, else only the columns of the models asked for,
/// under bare names when there's just one.
private final class Server: @unchecked Sendable {
    private let lock = NSLock()
    private let others = MockHTTPClient()
    private var refused: Set<String>
    private var _asked: [[String]] = []
    /// Fails every multi-model request once `after` of them have been answered.
    var failure: (after: Int, error: (URL) -> HTTPError)?

    init(refusing: Set<String>) { refused = refusing }

    /// The model lists of the multi-model requests, in order.
    var asked: [[String]] { lock.lock(); defer { lock.unlock() }; return _asked }

    func reset(refusing: Set<String>? = nil) {
        lock.lock(); defer { lock.unlock() }
        _asked = []
        if let refusing { refused = refusing }
    }

    func reply(to url: URL) async throws -> Data {
        let text = url.absoluteString
        guard url.host == OpenMeteoQuota.forecastHost, !text.contains("minutely_15"), !text.contains("temperature_850hPa") else {
            return try await others.get(url, headers: [:])
        }
        let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "models" }?.value ?? ""
        let models = names.split(separator: ",").map(String.init)
        try note(models, url)
        var half = try OpenMeteoResponse.decode(Fixture.data(text.contains("latitude=48.") ? "om_paris" : "om_nyc")).splitPairHalves().a
        half.hourly = columns(half.hourly, models)
        half.daily = columns(half.daily, models)
        return try OpenMeteoResponse.encode(half)
    }

    private func note(_ models: [String], _ url: URL) throws {
        lock.lock(); defer { lock.unlock() }
        _asked.append(models)
        if let failure, _asked.count > failure.after { throw failure.error(url) }
        if !refused.isDisjoint(with: models) { throw HTTPError.status(400, url) }
    }

    private func columns(_ table: [String: [Double?]]?, _ models: [String]) -> [String: [Double?]] {
        var kept: [String: [Double?]] = [:]
        for (key, values) in table ?? [:] {
            guard key != "time" else { kept[key] = values; continue }
            guard let model = models.first(where: { key.hasSuffix("_" + $0) }) else { continue }
            kept[models.count == 1 ? String(key.dropLast(model.count + 1)) : key] = values
        }
        return kept
    }
}
