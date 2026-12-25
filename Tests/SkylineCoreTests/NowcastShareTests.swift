import Foundation
import XCTest
@testable import SkylineCore

/// The 15-minute nowcast in the hourly blend. It counted 0.6 in the hour under way, everywhere. Against
/// what fell that was about twice too much, and outside the lower 48 the quarters are hourly model output
/// cut in four: in Alaska leaning on them made the first hours worse. So the peak is 0.3, and there is no
/// share at all outside the lower 48.
final class NowcastShareTests: XCTestCase {
    private let start = SyntheticReply.midnight
    /// Half past one: the hour under way ends at 2:00.
    private var now: Date { start.addingTimeInterval(1.5 * 3600) }

    // MARK: The share

    func testPeakIsHalvedAndFadesToNothingByThreeHours() {
        func share(_ lead: Double) -> Double { ForecastBlender.nowcastShare(leadHours: lead, inCONUS: true) }
        XCTAssertEqual(ForecastBlender.nowcastPeakShare, 0.3)
        XCTAssertEqual(share(0), 0.3, accuracy: 1e-12)
        XCTAssertEqual(share(0.75), 0.225, accuracy: 1e-12)
        XCTAssertEqual(share(1.5), 0.15, accuracy: 1e-12)
        XCTAssertEqual(share(2.25), 0.075, accuracy: 1e-12)
        XCTAssertEqual(share(3), 0)
        XCTAssertEqual(share(48), 0)
        XCTAssertEqual(share(-0.25), 0, "an hour that has ended has no nowcast")
        XCTAssertEqual(share(.nan), 0)
        XCTAssertEqual(share(.infinity), 0)

        // A straight line from the peak: never rising, and never a step.
        var previous = share(0)
        for step in 1...300 {
            let next = share(Double(step) / 100)
            XCTAssertLessThanOrEqual(next, previous)
            XCTAssertEqual(previous - next, 0.001, accuracy: 1e-9)
            previous = next
        }
    }

    func testNoShareOutsideTheLower48AtAnyLead() {
        for lead in [0.0, 0.25, 1, 2, 2.99, 3, 12] {
            XCTAssertEqual(ForecastBlender.nowcastShare(leadHours: lead, inCONUS: false), 0, "\(lead) h")
        }
    }

    // MARK: The blend

    func testLower48HoursLeanOnTheNowcastByTheirLead() throws {
        for place in [RainTestPlace.newYork, RainTestPlace.denver] {
            XCTAssertTrue(place.isInCONUS)
            let reply = scene(at: place)
            let dry = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now)
            let wet = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now, minutely: nowcast())
            // An hour's nowcast lead runs from its start: the hour under way is 0, the next 0.5 h ahead here.
            let shares: [(hour: Int, share: Double)] = [(2, 0.3), (3, 0.25), (4, 0.15), (5, 0.05), (6, 0), (9, 0)]
            for (hour, share) in shares {
                let time = start.addingTimeInterval(Double(hour) * 3600)
                let models = try XCTUnwrap(dry.first { $0.time == time })
                let blended = try XCTUnwrap(wet.first { $0.time == time })
                // Four quarters of 2 mm: 8 mm in the hour, and every quarter wet is a 95% nowcast chance.
                XCTAssertEqual(try XCTUnwrap(blended.precipitation),
                               try XCTUnwrap(models.precipitation) * (1 - share) + 8 * share, accuracy: 1e-9, "hour \(hour)")
                XCTAssertEqual(try XCTUnwrap(blended.precipitationProbability),
                               try XCTUnwrap(models.precipitationProbability) * (1 - share) + 95 * share,
                               accuracy: 1e-9, "hour \(hour)")
            }
            // Hours already over are the models' alone.
            XCTAssertEqual(wet.first { $0.time == start }, dry.first { $0.time == start })
        }
    }

    func testTheOldShareWouldHaveMovedTheHourTwiceAsFar() throws {
        let reply = scene(at: RainTestPlace.newYork)
        let time = start.addingTimeInterval(2 * 3600)
        let dry = try XCTUnwrap(ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now).first { $0.time == time })
        let wet = try XCTUnwrap(ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now, minutely: nowcast())
            .first { $0.time == time })
        let moved = try XCTUnwrap(wet.precipitation) - XCTUnwrap(dry.precipitation)
        let oldMove = (8 - (try XCTUnwrap(dry.precipitation))) * 0.6
        XCTAssertEqual(moved, oldMove / 2, accuracy: 1e-9)
    }

    func testPlacesOutsideTheLower48IgnoreTheNowcast() {
        for place in [RainTestPlace.anchorage, RainTestPlace.fairbanks, RainTestPlace.honolulu, RainTestPlace.london] {
            XCTAssertFalse(place.isInCONUS)
            let reply = scene(at: place)
            let dry = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now)
            let wet = ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now, minutely: nowcast())
            XCTAssertFalse(dry.isEmpty)
            XCTAssertEqual(wet, dry, "\(place.latitude), \(place.longitude)")
        }
    }

    func testTheCallersAnswerWinsOverTheRepliesCoordinate() throws {
        let time = start.addingTimeInterval(2 * 3600)
        func amount(_ place: Coordinate, inCONUS: Bool?, nowcast minutely: [MinutelyPrecipitation]) throws -> Double {
            let hours = ForecastBlender.blendHourly(openMeteo: scene(at: place), nwsHourly: [], now: now,
                                                    minutely: minutely, inCONUS: inCONUS)
            return try XCTUnwrap(hours.first { $0.time == time }?.precipitation)
        }
        let models = try amount(RainTestPlace.newYork, inCONUS: nil, nowcast: [])
        // A reply inside the outline for a place its saved city knows is abroad: no nowcast.
        XCTAssertEqual(try amount(RainTestPlace.newYork, inCONUS: false, nowcast: nowcast()), models, accuracy: 1e-12)
        // The other way round: told the place is in the lower 48, the blend takes the nowcast whatever the coordinate.
        XCTAssertEqual(try amount(RainTestPlace.anchorage, inCONUS: true, nowcast: nowcast()),
                       try amount(RainTestPlace.anchorage, inCONUS: nil, nowcast: []) * 0.7 + 8 * 0.3, accuracy: 1e-9)
    }

    func testFewerThanThreeQuartersIsNoNowcast() throws {
        let reply = scene(at: RainTestPlace.newYork)
        let time = start.addingTimeInterval(2 * 3600)
        let two = Array(nowcast().filter { $0.time > time.addingTimeInterval(-3600) && $0.time <= time }.prefix(2))
        XCTAssertEqual(ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now, minutely: two),
                       ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now))
    }

    // MARK: The forecast path

    /// The service hands the blend the saved place's own answer. Windsor, Ontario lies inside the lower 48's
    /// outline, across the river from Detroit, and its city knows it is in Canada.
    func testTheServiceGatesTheNowcastOnTheSavedPlace() async throws {
        let windsor = Coordinate(latitude: 42.3149, longitude: -83.0364)
        XCTAssertTrue(windsor.isInCONUS, "the case needs a coordinate the outline takes for the lower 48")
        let abroad = WeatherLocation(name: "Windsor", region: "Ontario", country: "Canada", coordinate: windsor,
                                     countryCode: "CA")
        let home = WeatherLocation(name: "Detroit", region: "Michigan", country: "United States", coordinate: windsor,
                                   countryCode: "US")
        XCTAssertFalse(abroad.isInCONUS)
        XCTAssertTrue(home.isInCONUS)

        var built = builder(at: windsor)
        built.current = OpenMeteoResponse.Current(time: now.timeIntervalSince1970, temperature_2m: 12)
        built.addDays(1, models: [.bestMatch, .ecmwf])
        let quarters = nowcast()
        built.minutely = ["time": quarters.map { $0.time.timeIntervalSince1970 }, "precipitation": quarters.map(\.precipitation)]
        let reply = built.response
        let time = start.addingTimeInterval(2 * 3600)
        let models = try XCTUnwrap(ForecastBlender.blendHourly(openMeteo: reply, nwsHourly: [], now: now, inCONUS: false)
            .first { $0.time == time }?.precipitationProbability)

        func chance(_ place: WeatherLocation) async throws -> Double {
            let clock = now
            let service = WeatherService(client: SyntheticOpenMeteoHTTP(reply),
                                         cache: ResponseCache(directory: nil, now: { clock }), now: { clock })
            let report = try await service.report(for: place)
            return try XCTUnwrap(report.hourly.first { $0.time == time }?.precipitationProbability)
        }
        let abroadChance = try await chance(abroad)
        let homeChance = try await chance(home)
        XCTAssertEqual(abroadChance, models, accuracy: 1e-9)
        XCTAssertEqual(homeChance, models * 0.7 + 95 * 0.3, accuracy: 1e-9)
    }

    // MARK: Fixtures

    /// Two models that differ, each steady: a 20% and a 40% chance, 0.5 and 1.5 mm in every hour.
    private func builder(at place: Coordinate) -> SyntheticReply {
        var reply = SyntheticReply(start: start, hours: 12, at: place)
        reply.add(.bestMatch, chance: Array(repeating: 20, count: 12), amount: Array(repeating: 0.5, count: 12))
        reply.add(.ecmwf, temperature: 11, chance: Array(repeating: 40, count: 12), amount: Array(repeating: 1.5, count: 12))
        return reply
    }

    private func scene(at place: Coordinate) -> OpenMeteoResponse { builder(at: place).response }

    /// 2 mm in every quarter of the first eight hours.
    private func nowcast() -> [MinutelyPrecipitation] {
        (1...32).map { MinutelyPrecipitation(time: start.addingTimeInterval(Double($0) * 900), precipitation: 2) }
    }
}
