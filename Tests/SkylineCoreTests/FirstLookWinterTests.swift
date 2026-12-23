import Foundation
import XCTest
@testable import SkylineCore

/// The first forecast after a launch or a long sleep already has its snow and ice totals. They come from two requests of
/// their own, and it used to be drawn without waiting for either; the next refresh can be hours away (review section 4).
final class FirstLookWinterTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_791_725_400)) // 9:30 AM in New York, Oct 11 2026
    private let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                      coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                      timeZoneIdentifier: "America/New_York", countryCode: "US")
    private let server = Server()

    override func tearDown() {
        server.winter = .fails // lets go of anything still hanging
        super.tearDown()
    }

    func testTheFirstForecastAfterALaunchHasSnowAndIce() async throws {
        server.winter = .answers(after: 0.3)
        let service = try service()
        let first = try await service.report(for: nyc)
        assertSnow(first, perHour: 1)
        assertIce(first)
        // Nothing was left for the next look.
        await service.waitForWinterBackgroundForTesting()
        let next = try await service.report(for: nyc)
        XCTAssertEqual(first.daily.map(\.snowfallSum), next.daily.map(\.snowfallSum))
        XCTAssertEqual(first.daily.map(\.winter), next.daily.map(\.winter))
        XCTAssertEqual(first.winterStorm, next.winterStorm)
    }

    func testSoDoesTheFirstOneAfterALongSleep() async throws {
        let service = try service()
        _ = try await service.report(for: nyc)
        await service.waitForWinterBackgroundForTesting()
        // Five hours on, both copies are too old to show.
        clock.now = clock.now.addingTimeInterval(5 * 3600)
        server.winter = .answers(after: 0.3)
        server.snowPerHour = 2
        let report = try await service.report(for: nyc)
        assertSnow(report, perHour: 2)
        assertIce(report)
    }

    func testAnUnansweredRequestDoesNotHoldTheForecastForLong() async throws {
        let plain = try await service(arguments: ["-SkylineWinterTotals", "NO"], gate: false).report(for: nyc)
        server.winter = .hangs
        let service = try service()
        var report: WeatherReport?
        let elapsed = try await ContinuousClock().measure { report = try await service.report(for: nyc) }
        XCTAssertLessThan(elapsed, .seconds(WinterConstants.firstLookWait + 2))
        let shown = try XCTUnwrap(report)
        XCTAssertEqual(shown.daily.map(\.snowfallSum), plain.daily.map(\.snowfallSum), "the blend's own totals stand in")
        XCTAssertTrue(shown.daily.allSatisfy { $0.winter?.iceMm == nil })

        // The late replies are there for the next one.
        server.winter = .answers(after: 0)
        await service.waitForWinterBackgroundForTesting()
        let next = try await service.report(for: nyc)
        assertSnow(next, perHour: 1)
        assertIce(next)
    }

    /// A launch paints the saved forecast first, and that never waits for the network.
    func testTheSavedForecastDoesNotWait() async throws {
        let directory = try scratch()
        server.winter = .fails
        _ = try await service(directory: directory).report(for: nyc)
        server.winter = .hangs
        let relaunched = try service(directory: directory)
        let elapsed = try await ContinuousClock().measure { _ = try await relaunched.report(for: nyc, allowNetwork: false, role: .background) }
        XCTAssertLessThan(elapsed, .seconds(WinterConstants.firstLookWait / 2))
    }

    func testTheSavedForecastKeepsItsSnowAndIce() async throws {
        let directory = try scratch()
        let before = try service(directory: directory)
        let shown = try await before.report(for: nyc)
        await before.waitForWinterBackgroundForTesting()

        server.winter = .fails
        clock.now = clock.now.addingTimeInterval(2.5 * 3600)
        let relaunched = try await service(directory: directory).report(for: nyc, allowNetwork: false, role: .background)
        assertSnow(relaunched, perHour: 1)
        assertIce(relaunched)
        XCTAssertEqual(relaunched.daily.map { $0.winter?.iceMm }, shown.daily.map { $0.winter?.iceMm })

        // Past three hours they are too old to stand behind, as they always were in a running app, however new the rest is.
        _ = try await service(directory: directory).report(for: nyc)
        clock.now = clock.now.addingTimeInterval(0.6 * 3600)
        let stale = try await service(directory: directory).report(for: nyc, allowNetwork: false, role: .background)
        XCTAssertEqual(stale.forecastMode, .blend)
        XCTAssertTrue(stale.daily.allSatisfy { $0.winter?.iceMm == nil && $0.snowfallSum ?? 0 < 1 })
    }

    func testCopiesInHandAreNotAskedForAgain() async throws {
        let service = try service()
        _ = try await service.report(for: nyc)
        await service.waitForWinterBackgroundForTesting()
        XCTAssertEqual(server.winterRequests, 2, "one for the snow, one for the ice")
        clock.now = clock.now.addingTimeInterval(20 * 60)
        server.winter = .hangs
        let elapsed = try await ContinuousClock().measure { assertIce(try await service.report(for: nyc)) }
        XCTAssertLessThan(elapsed, .seconds(WinterConstants.firstLookWait / 2))
        XCTAssertEqual(server.winterRequests, 2)
    }

    // MARK: Helpers

    /// Request C's totals: a day of `perHour` cm an hour in the models is 49.7 cm for each of them in air as cold as this.
    private func assertSnow(_ report: WeatherReport, perHour: Double, line: UInt = #line) {
        let totals = report.daily.prefix(5).map { $0.snowfallSum ?? 0 }
        XCTAssertEqual(totals.count, 5, line: line)
        for total in totals { XCTAssertEqual(total, 49.7 * perHour, accuracy: 0.1, "\(totals)", line: line) }
    }

    /// The grid's 12 mm a day, on the days with something falling.
    private func assertIce(_ report: WeatherReport, line: UInt = #line) {
        let icy = report.daily.compactMap(\.winter).filter { $0.iceMm != nil }
        XCTAssertGreaterThan(icy.count, 2, "\(report.daily.map(\.winter))", line: line)
        for day in icy {
            XCTAssertEqual(day.kind, .freezingRain, line: line)
            XCTAssertEqual(day.iceMm ?? 0, 12, accuracy: 0.1, line: line)
        }
    }

    private func service(directory: URL? = nil, arguments: [String] = [], gate: Bool = true) throws -> WeatherService {
        let name = "skyline-first-look-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        defaults.set(false, forKey: WinterConstants.measurementKey)
        let settings = WinterSettings(defaults: defaults, arguments: (gate ? ["-SkylineWinterGateOverride", "YES"] : []) + arguments)
        let clock = clock, server = server
        return WeatherService(client: RecordingHTTPClient { try await server.reply(to: $0) },
                              cache: ResponseCache(directory: directory, now: { clock.now }), now: { clock.now }, winterSettings: settings)
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("first-look-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

/// The usual replies, and the two winter ones: request C's snow, and the ice in the NWS grid.
private final class Server: @unchecked Sendable {
    enum Winter: Sendable { case answers(after: TimeInterval), hangs, fails }

    private let lock = NSLock()
    private let others = MockHTTPClient()
    private var _winter = Winter.answers(after: 0)
    private var _snowPerHour = 1.0
    private var _winterRequests = 0

    var winter: Winter {
        get { lock.withLock { _winter } }
        set { lock.withLock { _winter = newValue } }
    }
    var snowPerHour: Double {
        get { lock.withLock { _snowPerHour } }
        set { lock.withLock { _snowPerHour = newValue } }
    }
    var winterRequests: Int { lock.withLock { _winterRequests } }

    func reply(to url: URL) async throws -> Data {
        let isSnow = url.absoluteString.contains("temperature_850hPa")
        guard isSnow || (url.host == "api.weather.gov" && url.path.hasSuffix("/33,42")) else {
            return try await others.get(url, headers: [:])
        }
        lock.withLock { _winterRequests += 1 }
        while true {
            switch winter {
            case .answers(let delay):
                try await Task.sleep(for: .seconds(delay))
                return isSnow ? try snow() : ice
            case .hangs: try await Task.sleep(for: .milliseconds(20))
            case .fails: throw HTTPError.status(500, url)
            }
        }
    }

    private func snow() throws -> Data {
        let hours = 120, midnight = 1_791_691_200.0 // Oct 11 in New York
        var hourly: [String: [Double]] = ["time": (1...hours).map { midnight + Double($0) * 3600 }]
        for model in ["gfs_seamless", "icon_seamless", "ncep_nbm_conus"] {
            hourly["snowfall_\(model)"] = Array(repeating: snowPerHour, count: hours)
        }
        for model in ["gfs_seamless", "icon_seamless", "ecmwf_ifs025"] {
            for level in ["850hPa", "700hPa", "500hPa"] { hourly["temperature_\(level)_\(model)"] = Array(repeating: -12, count: hours) }
        }
        return try JSONSerialization.data(withJSONObject: [
            "latitude": 40.71, "longitude": -74.01, "timezone": "America/New_York", "utc_offset_seconds": -14_400, "hourly": hourly,
        ] as [String: Any])
    }

    /// 12 mm of ice a day.
    private let ice = Data("""
    {"properties":{"snowfallAmount":{"uom":"wmoUnit:mm","values":[]},"quantitativePrecipitation":{"uom":"wmoUnit:mm","values":[]},
    "iceAccumulation":{"uom":"wmoUnit:mm","values":[{"validTime":"2026-10-11T04:00:00+00:00/PT120H","value":60}]},
    "weather":{"values":[{"validTime":"2026-10-11T04:00:00+00:00/PT120H","value":[{"weather":"freezing_rain"}]}]}}}
    """.utf8)
}
