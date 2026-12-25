import Foundation
import XCTest
@testable import SkylineCore

/// The shadow records (rain-model review R10): the NBM's chance and the radar echo over the pin are written down,
/// within fixed bounds, and nothing else is done with them. Everything here is made up: the station, the pins and
/// the answers.
final class ShadowRainTests: XCTestCase {
    private let nyc = Coordinate(latitude: 40.7128, longitude: -74.0060)
    /// On the hour.
    private let hour0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var start: Date { hour0.addingTimeInterval(20 * 60) }
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("shadow-rain-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    // MARK: Stand-ins

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ start: Date) { value = start }
        var now: Date { lock.lock(); defer { lock.unlock() }; return value }
        func advance(_ seconds: TimeInterval) { lock.lock(); value = value.addingTimeInterval(seconds); lock.unlock() }
    }

    private struct Refused: Error {}

    /// Answers every request the same way, and can hold one in flight.
    private final class Stub: HTTPClient, @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [(url: URL, headers: [String: String])] = []
        private var reply: Result<Data, Error>
        private var isHolding = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        init(_ reply: Result<Data, Error>) { self.reply = reply }

        private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

        var urls: [URL] { locked { seen.map(\.url) } }
        var headers: [[String: String]] { locked { seen.map(\.headers) } }
        func answer(_ reply: Result<Data, Error>) { locked { self.reply = reply } }
        func hold() { locked { isHolding = true } }

        func release() {
            let resumed = locked { () -> [CheckedContinuation<Void, Never>] in
                isHolding = false
                defer { waiting = [] }
                return waiting
            }
            resumed.forEach { $0.resume() }
        }

        func get(_ url: URL, headers: [String: String]) async throws -> Data {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let holds = locked { () -> Bool in
                    seen.append((url, headers))
                    if isHolding { waiting.append(continuation) }
                    return isHolding
                }
                if !holds { continuation.resume() }
            }
            return try locked { reply }.get()
        }
    }

    private func logger(_ clock: Clock, enabled: Bool = true, fetches: Bool = true, maxFileBytes: Int = ShadowRain.maxFileBytes,
                        in directory: URL? = nil) -> ShadowRainLogger {
        ShadowRainLogger(directory: directory ?? self.directory, now: { clock.now }, isEnabled: { enabled }, fetches: { fetches },
                         maxFileBytes: maxFileBytes)
    }

    /// Open-Meteo's answer to the shadow request, in its shape: hours from `first`, the chance in percent or null.
    private func answer(first: Date, chances: [Double?], column: String = "precipitation_probability") -> Data {
        let times = chances.indices.map { String(Int(first.timeIntervalSince1970) + $0 * 3600) }.joined(separator: ",")
        let values = chances.map { $0.map { String($0) } ?? "null" }.joined(separator: ",")
        let text = #"{"latitude":40.75,"longitude":-74.0,"generationtime_ms":0.04,"utc_offset_seconds":0,"timezone":"GMT","#
            + #""timezone_abbreviation":"GMT","elevation":10.0,"hourly_units":{"time":"unixtime","\#(column)":"%"},"#
            + #""hourly":{"time":[\#(times)],"\#(column)":[\#(values)]}}"#
        return Data(text.utf8)
    }

    /// Two days of chances from the hour the request falls in, as `forecast_hours=48` gives them.
    private var twoDays: Data { answer(first: hour0, chances: (0..<48).map { Double($0 % 10) * 10 }) }

    private func lines(_ name: String, in directory: URL? = nil) -> [[String: Any]] {
        let url = (directory ?? self.directory).appendingPathComponent(name)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    private func size(_ name: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)[.size]) as? NSNumber)?.intValue ?? 0
    }

    // MARK: The NBM request

    func testTheRequestIsItsOwn() throws {
        let url = try XCTUnwrap(Endpoints.openMeteoNBMChance(nyc))
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, OpenMeteoQuota.forecastHost, "the host the forecast already uses: no new one")
        XCTAssertEqual(url.path, "/v1/forecast")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }),
                       ["latitude": "40.7128", "longitude": "-74.0060", "hourly": "precipitation_probability",
                        "models": "ncep_nbm_conus", "forecast_hours": "48", "timezone": "GMT", "timeformat": "unixtime"],
                       "one variable of one model: the least a request can cost")
        XCTAssertEqual(Endpoints.nbmModel, "ncep_nbm_conus")
        XCTAssertEqual(Endpoints.nbmChanceHours, 48)
    }

    /// The model has no data outside the lower 48, and Open-Meteo answers 400 there.
    func testOnlyInTheLower48() {
        for (name, place) in [("Paris", Coordinate(latitude: 48.8566, longitude: 2.3522)),
                              ("Honolulu", Coordinate(latitude: 21.3069, longitude: -157.8583)),
                              ("Anchorage", Coordinate(latitude: 61.2181, longitude: -149.9003)),
                              ("San Juan", Coordinate(latitude: 18.4655, longitude: -66.1057))] {
            XCTAssertNil(Endpoints.openMeteoNBMChance(place), name)
        }
        for place in [nyc, Coordinate(latitude: 47.6062, longitude: -122.3321), Coordinate(latitude: 25.7617, longitude: -80.1918)] {
            XCTAssertNotNil(Endpoints.openMeteoNBMChance(place))
        }
    }

    /// The forecast's own requests are retried with fewer models when Open-Meteo refuses one. The NBM is in none of
    /// them, so a refusal of it can't cost the forecast a model, and it can't be blended.
    func testTheForecastNeverAsksForIt() throws {
        XCTAssertNil(ForecastModel(rawValue: Endpoints.nbmModel))
        XCTAssertFalse(ForecastModel.allCases.contains { $0.rawValue.contains("nbm") })
        for inCONUS in [true, false] {
            let models = ForecastModel.models(inCONUS: inCONUS)
            let a = Endpoints.openMeteoForecastA(nyc, models: models)
            XCTAssertFalse(a.absoluteString.contains("nbm"))
            for fewer in ForecastModel.smallerRequests(than: models) {
                XCTAssertFalse(Endpoints.forecast(a, models: fewer).absoluteString.contains("nbm"))
            }
        }
        XCTAssertFalse(Endpoints.openMeteoForecastB(nyc).absoluteString.contains("nbm"))
        // And the shadow request has no model the retry could keep or drop.
        XCTAssertEqual(Endpoints.models(in: try XCTUnwrap(Endpoints.openMeteoNBMChance(nyc))), [])
    }

    func testReadingTheAnswer() throws {
        let bare = try OpenMeteoResponse.decode(answer(first: hour0, chances: [10, 20, nil, 45, 100, 0]))
        XCTAssertEqual(bare.nbmChance().map(\.chance), [10, 20, 45, 100, 0])
        XCTAssertEqual(bare.nbmChance().map(\.time), [0, 1, 3, 4, 5].map { hour0.addingTimeInterval($0 * 3600) })
        // Asked for beside another model, the column would carry the model's name.
        let named = try OpenMeteoResponse.decode(answer(first: hour0, chances: [30, 60], column: "precipitation_probability_ncep_nbm_conus"))
        XCTAssertEqual(named.nbmChance().map(\.chance), [30, 60])
        // A chance that can't be one is a missing one.
        let broken = try OpenMeteoResponse.decode(answer(first: hour0, chances: [-5, 101, 50, 100.5]))
        XCTAssertEqual(broken.nbmChance().map(\.chance), [50])
        XCTAssertEqual(broken.nbmChance().map(\.time), [hour0.addingTimeInterval(2 * 3600)])
        // An answer without the column, and one without hours.
        let other = try OpenMeteoResponse.decode(answer(first: hour0, chances: [1, 2], column: "temperature_2m"))
        XCTAssertTrue(other.nbmChance().isEmpty)
        let none = try OpenMeteoResponse.decode(Data(#"{"latitude":40.75,"longitude":-74.0,"utc_offset_seconds":0,"timezone":"GMT"}"#.utf8))
        XCTAssertTrue(none.nbmChance().isEmpty)
    }

    // MARK: The NBM record

    func testTheRecordKeepsTheHoursAhead() throws {
        let series = [(0, 10.0), (1, 20), (2, 30.4), (4, 44.6), (5, 60)].map { (time: hour0.addingTimeInterval(Double($0.0) * 3600), chance: $0.1) }
        let record = try XCTUnwrap(NBMChanceRecord(key: "a", issued: start, series: series))
        XCTAssertEqual(record.key, "a")
        XCTAssertEqual(record.issued, start)
        XCTAssertEqual(record.first, hour0.addingTimeInterval(3600), "the hour that ended before the request is left out")
        XCTAssertEqual(record.chances, [20, 30, nil, 45, 60], "whole percents, and a gap stays a gap")
        XCTAssertEqual(record.chance(endingAt: hour0.addingTimeInterval(3600)), 20)
        XCTAssertEqual(record.chance(endingAt: hour0.addingTimeInterval(4 * 3600)), 45)
        XCTAssertNil(record.chance(endingAt: hour0.addingTimeInterval(3 * 3600)), "the NBM gave none")
        XCTAssertNil(record.chance(endingAt: hour0), "before the record")
        XCTAssertNil(record.chance(endingAt: hour0.addingTimeInterval(6 * 3600)), "after it")
        XCTAssertNil(record.chance(endingAt: hour0.addingTimeInterval(5400)), "not on the hour")
        // Out of order, and with a value off the hour: the same record.
        let shuffled = series.reversed() + [(time: hour0.addingTimeInterval(2.5 * 3600), chance: 99.0)]
        XCTAssertEqual(NBMChanceRecord(key: "a", issued: start, series: Array(shuffled)), record)
        // Nothing ahead is no record.
        XCTAssertNil(NBMChanceRecord(key: "a", issued: hour0.addingTimeInterval(9 * 3600), series: series))
        XCTAssertNil(NBMChanceRecord(key: "a", issued: start, series: []))
        // No more than the hours asked for.
        let long = (0..<80).map { (time: hour0.addingTimeInterval(Double($0) * 3600), chance: 50.0) }
        XCTAssertEqual(NBMChanceRecord(key: "a", issued: start, series: long)?.chances.count, Endpoints.nbmChanceHours)
    }

    func testTheRecordIsCompactOnDisk() throws {
        let record = NBMChanceRecord(key: "40.7128,-74.0060", issued: start, first: hour0.addingTimeInterval(3600), chances: [20, nil, 45])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(record)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["k", "i", "f", "p"])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        XCTAssertEqual(try decoder.decode(NBMChanceRecord.self, from: encoder.encode(record)), record)
    }

    // MARK: Recording the NBM

    func testOneDownloadPerPlaceInThreeHours() async throws {
        let clock = Clock(start), stub = Stub(.success(twoDays))
        let log = logger(clock)
        let first = await log.recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        let record = try XCTUnwrap(first)
        XCTAssertEqual(record.key, "a")
        XCTAssertEqual(record.issued, start)
        XCTAssertEqual(record.first, hour0.addingTimeInterval(3600))
        XCTAssertEqual(record.chances.count, 47)
        XCTAssertEqual(record.chances.prefix(4), [10, 20, 30, 40])
        XCTAssertEqual(stub.urls, [try XCTUnwrap(Endpoints.openMeteoNBMChance(nyc))])
        XCTAssertEqual(stub.headers, [[:]])
        let onDisk = await log.nbmRecords()
        XCTAssertEqual(onDisk, [record])
        XCTAssertEqual(Set(lines(ShadowRain.nbmFile).first?.keys.map { $0 } ?? []), ["k", "i", "f", "p"])

        // Every refresh of the next 3 hours asks for nothing.
        for minutes in [1.0, 30, 90, 179] {
            clock.advance(minutes * 60 - clock.now.timeIntervalSince(start))
            let again = await log.recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
            XCTAssertNil(again, "\(minutes) min")
        }
        XCTAssertEqual(stub.urls.count, 1)
        // Another place is its own.
        let other = await log.recordNBMIfDue(key: "b", coordinate: Coordinate(latitude: 41.8781, longitude: -87.6298), client: stub)
        XCTAssertEqual(other?.key, "b")
        XCTAssertEqual(stub.urls.count, 2)
        // At 3 hours the first is due again.
        clock.advance(60)
        let later = await log.recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertEqual(later?.issued, start.addingTimeInterval(ShadowRain.nbmInterval))
        XCTAssertEqual(stub.urls.count, 3)
        let all = await log.nbmRecords()
        XCTAssertEqual(all.map(\.key), ["a", "b", "a"])
        XCTAssertEqual(ShadowRain.nbmInterval, 3 * 3600)
    }

    /// A refused model, no network, an answer that isn't one: no record, nothing thrown, and the next try an hour on.
    func testAFailureIsSwallowedAndTriedAgainInAnHour() async {
        let clock = Clock(start), stub = Stub(.failure(Refused()))
        let log = logger(clock)
        let refused = await log.recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertNil(refused)
        XCTAssertEqual(stub.urls.count, 1)
        XCTAssertEqual(lines(ShadowRain.nbmFile).count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "nothing to write, nothing made")

        stub.answer(.success(twoDays))
        clock.advance(59 * 60)
        let early = await log.recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertNil(early)
        XCTAssertEqual(stub.urls.count, 1, "not hammered after a failure")
        clock.advance(60)
        let retried = await log.recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertNotNil(retried)
        XCTAssertEqual(stub.urls.count, 2)

        // Answers that say nothing are failures too.
        let bad: [Data] = [Data("not json".utf8), Data(#"{"error":true,"reason":"No data is available for this location"}"#.utf8),
                           answer(first: hour0.addingTimeInterval(-90 * 3600), chances: [10, 20, 30]),
                           answer(first: hour0, chances: [nil, nil, nil])]
        for (index, data) in bad.enumerated() {
            let key = "bad\(index)"
            stub.answer(.success(data))
            let nothing = await log.recordNBMIfDue(key: key, coordinate: nyc, client: stub)
            XCTAssertNil(nothing, key)
            clock.advance(30 * 60)
            let waiting = await log.recordNBMIfDue(key: key, coordinate: nyc, client: stub)
            XCTAssertNil(waiting, key)
            clock.advance(-30 * 60)
        }
        XCTAssertEqual(stub.urls.count, 2 + bad.count)
        XCTAssertEqual(lines(ShadowRain.nbmFile).count, 1)
        XCTAssertEqual(ShadowRain.nbmRetry, 3600)
    }

    func testNothingIsAskedWhenItShouldNotBe() async {
        let clock = Clock(start), stub = Stub(.success(twoDays))
        // Switched off, in a unit test by default, and outside the lower 48.
        let off = await logger(clock, enabled: false).recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertNil(off)
        let quiet = await logger(clock, fetches: false).recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertNil(quiet)
        let abroad = await logger(clock).recordNBMIfDue(key: "paris", coordinate: Coordinate(latitude: 48.8566, longitude: 2.3522), client: stub)
        XCTAssertNil(abroad)
        // While Open-Meteo has asked for a pause: not made, and not counted as a try.
        let log = logger(clock)
        let held = await log.recordNBMIfDue(key: "a", coordinate: nyc, client: stub) { true }
        XCTAssertNil(held)
        XCTAssertEqual(stub.urls.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let free = await log.recordNBMIfDue(key: "a", coordinate: nyc, client: stub) { false }
        XCTAssertNotNil(free, "the next refresh may ask at once")
        XCTAssertEqual(stub.urls.count, 1)
    }

    /// Two refreshes of one place at once make one request.
    func testOneRequestAtATime() async throws {
        let clock = Clock(start), stub = Stub(.success(twoDays))
        let log = logger(clock)
        stub.hold()
        let place = nyc
        async let first = log.recordNBMIfDue(key: "a", coordinate: place, client: stub)
        for _ in 0..<5000 where stub.urls.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(stub.urls.count, 1)
        // Even past the retry time, while the first is still out.
        clock.advance(2 * 3600)
        let second = await log.recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertNil(second)
        XCTAssertEqual(stub.urls.count, 1)
        stub.release()
        let record = await first
        XCTAssertNotNil(record)
        let all = await log.nbmRecords()
        XCTAssertEqual(all.count, 1)
    }

    /// A relaunch doesn't download again what the file already has.
    func testARelaunchGoesByTheFile() async {
        let clock = Clock(start), stub = Stub(.success(twoDays))
        let before = await logger(clock).recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertNotNil(before)
        clock.advance(3600)
        let relaunched = logger(clock)
        let again = await relaunched.recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertNil(again)
        XCTAssertEqual(stub.urls.count, 1)
        clock.advance(2 * 3600)
        let due = await relaunched.recordNBMIfDue(key: "a", coordinate: nyc, client: stub)
        XCTAssertNotNil(due)
        XCTAssertEqual(stub.urls.count, 2)
    }

    // MARK: A made-up radar

    private let site = Coordinate(latitude: 40.0, longitude: -75.0)

    /// A whole lowest tilt: half-degree beams, 250 m gates from 2,125 m, the Level II scale. `value(bin, gate)` in dBZ.
    private func sweep(at time: Date, gates: Int = 400, missing: ClosedRange<Int>? = nil, _ value: (Int, Int) -> Double?) -> Level2Sweep {
        let beams = 720
        var grid = [UInt8](repeating: 0, count: beams * gates)
        for bin in 0..<beams {
            for gate in 0..<gates {
                if let dbz = value(bin, gate) { grid[bin * gates + gate] = UInt8(max(2, min(255, Int((dbz * 2 + 66).rounded())))) }
            }
        }
        var filled = [UInt8](repeating: 1, count: beams)
        if let missing { for bin in missing { filled[bin] = 0 } }
        return Level2Sweep(site: "KXXX", latitude: site.latitude, longitude: site.longitude, time: time, azimuthCount: beams,
                           gateCount: gates, firstGateMeters: 2125, gateSpacingMeters: 250, scale: 2, offset: 66, gates: grid,
                           filled: filled, radialCount: beams - (missing?.count ?? 0), complete: missing == nil)
    }

    /// The middle of a gate.
    private func point(bin: Int, gate: Int) -> Coordinate {
        let spot = Level2Geometry.destination(latitude: site.latitude, longitude: site.longitude, azimuthDegrees: (Double(bin) + 0.5) / 2,
                                              rangeMeters: 2125 + Double(gate) * 250)
        return Coordinate(latitude: spot.latitude, longitude: spot.longitude)
    }

    /// 30 km east of the station.
    private var pin: Coordinate { point(bin: 180, gate: 112) }

    /// A patch of echo around a gate.
    private func patch(bin: Int, gate: Int, dbz: Double, beams: Int = 2, gates: Int = 3) -> (Int, Int) -> Double? {
        { b, g in abs(b - bin) <= beams && abs(g - gate) <= gates ? dbz : nil }
    }

    /// A small national composite of 0.01° cells. `value(row, column)` in dBZ.
    private func field(at time: Date, _ value: (Int, Int) -> Double?) -> MRMSField {
        let spec = PrecipGridSpec(width: 400, height: 300, lat0: 42.21, lon0: -76.01, delta: 0.01)
        var rowStart: [UInt32] = [0], runStart: [UInt16] = [], runEnd: [UInt16] = [], tenths: [Int16] = []
        for row in 0..<spec.height {
            for column in 0..<spec.width {
                guard let dbz = value(row, column) else { continue }
                runStart.append(UInt16(column))
                runEnd.append(UInt16(column + 1))
                tenths.append(Int16((dbz * 10).rounded()))
            }
            rowStart.append(UInt32(tenths.count))
        }
        return MRMSField(valid: time, spec: spec, rowStart: rowStart, runStart: runStart, runEnd: runEnd, runTenths: tenths)
    }

    /// Row 150, column 200 of that composite.
    private let fieldPin = Coordinate(latitude: 40.71, longitude: -74.01)

    // MARK: What a scan shows over the pin

    func testAStationsScan() throws {
        let over = try XCTUnwrap(RadarPinEcho.sample(sweep(at: start, patch(bin: 180, gate: 112, dbz: 30, beams: 0, gates: 0)), at: pin))
        XCTAssertEqual(over.source, .level2)
        XCTAssertEqual(over.station, "KXXX")
        XCTAssertEqual(over.scan, start)
        XCTAssertEqual(over.dbz, 30)
        XCTAssertEqual(over.near, 30)
        XCTAssertEqual(try XCTUnwrap(over.rangeKm), 30.125, accuracy: 0.01)
        XCTAssertTrue(over.hasEcho)
        // Dry over the pin and raining 3 km east of it: near, and not over.
        let beside = try XCTUnwrap(RadarPinEcho.sample(sweep(at: start, patch(bin: 180, gate: 124, dbz: 42)), at: pin))
        XCTAssertNil(beside.dbz)
        XCTAssertEqual(beside.near, 42)
        XCTAssertTrue(beside.hasEcho)
        // Rain 10 km on isn't near.
        let far = try XCTUnwrap(RadarPinEcho.sample(sweep(at: start, patch(bin: 180, gate: 152, dbz: 42)), at: pin))
        XCTAssertNil(far.dbz)
        XCTAssertNil(far.near)
        XCTAssertFalse(far.hasEcho)
        // A whole sweep with nothing in it says the pin is dry.
        let dry = try XCTUnwrap(RadarPinEcho.sample(sweep(at: start) { _, _ in nil }, at: pin))
        XCTAssertEqual(dry, RadarPinEcho(source: .level2, station: "KXXX", scan: start, dbz: nil, near: nil, rangeKm: dry.rangeKm))
        XCTAssertFalse(dry.hasEcho)
        // The same through the scan the map holds.
        let scan = RadarScan(file: "KXXX/1", grid: .sweep(sweep(at: start, patch(bin: 180, gate: 112, dbz: 30, beams: 0, gates: 0))))
        XCTAssertEqual(RadarPinEcho.sample(scan, at: pin), over)
    }

    func testWhatCountsAsAnEcho() {
        XCTAssertEqual(RadarPinEcho.echoDBZ, 15)
        XCTAssertEqual(RadarPinEcho.nearMeters, 3000)
        func echo(_ dbz: Double?, near: Double?) -> Bool { RadarPinEcho(source: .mrms, scan: start, dbz: dbz, near: near).hasEcho }
        XCTAssertTrue(echo(15, near: 15))
        XCTAssertFalse(echo(14.5, near: 14.5))
        XCTAssertTrue(echo(nil, near: 20))
        XCTAssertTrue(echo(5, near: 20))
        XCTAssertFalse(echo(nil, near: nil))
        XCTAssertEqual(RadarPinEcho.points(around: pin).count, 9)
        XCTAssertEqual(RadarPinEcho.points(around: pin).first, pin)
        for point in RadarPinEcho.points(around: pin).dropFirst() {
            let away = Level2Geometry.rangeAzimuth(fromLat: pin.latitude, fromLon: pin.longitude, latitude: point.latitude, longitude: point.longitude)
            XCTAssertEqual(away.range, 3000, accuracy: 1)
        }
    }

    /// A scan that says nothing about the pin is no record. "No echo" is only said by a scan that could have seen one.
    func testAScanThatDoesNotCoverThePin() {
        let rain = patch(bin: 180, gate: 112, dbz: 30)
        // Past the last gate, and inside the ring the radar can't see.
        XCTAssertNil(RadarPinEcho.sample(sweep(at: start, gates: 100, rain), at: pin))
        let close = Level2Geometry.destination(latitude: site.latitude, longitude: site.longitude, azimuthDegrees: 90, rangeMeters: 1000)
        XCTAssertNil(RadarPinEcho.sample(sweep(at: start, rain), at: Coordinate(latitude: close.latitude, longitude: close.longitude)))
        // A tilt still arriving: the pin's slice isn't in yet.
        XCTAssertNil(RadarPinEcho.sample(sweep(at: start, missing: 120...239, rain), at: pin))
        // Another slice is missing and the pin shows nothing: it can't be called dry yet.
        XCTAssertNil(RadarPinEcho.sample(sweep(at: start, missing: 400...519) { _, _ in nil }, at: pin))
        // But an echo that has arrived is an echo.
        XCTAssertEqual(RadarPinEcho.sample(sweep(at: start, missing: 400...519, rain), at: pin)?.dbz, 30)
    }

    func testTheNationalComposite() throws {
        let over = try XCTUnwrap(RadarPinEcho.sample(field(at: start) { row, column in row == 150 && column == 200 ? 35 : nil }, at: fieldPin))
        XCTAssertEqual(over, RadarPinEcho(source: .mrms, station: nil, scan: start, dbz: 35, near: 35, rangeKm: nil))
        // 3 km north is row 147.
        let beside = try XCTUnwrap(RadarPinEcho.sample(field(at: start) { row, column in row == 147 && column == 200 ? 45 : nil }, at: fieldPin))
        XCTAssertNil(beside.dbz)
        XCTAssertEqual(beside.near, 45)
        let dry = try XCTUnwrap(RadarPinEcho.sample(field(at: start) { _, _ in nil }, at: fieldPin))
        XCTAssertNil(dry.near)
        XCTAssertFalse(dry.hasEcho)
        XCTAssertNil(RadarPinEcho.sample(field(at: start) { _, _ in 30 }, at: Coordinate(latitude: 50, longitude: -74)), "off the grid")
        let scan = RadarScan(file: "mrms/1", grid: .field(field(at: start) { row, column in row == 150 && column == 200 ? 35 : nil }))
        XCTAssertEqual(RadarPinEcho.sample(scan, at: fieldPin), over)
    }

    func testAStationsPicture() throws {
        // IEM's levels are half a dBZ apart from -32.
        XCTAssertEqual(RadarPinEcho.dbz(ridgeLevel: 1), -32)
        XCTAssertEqual(RadarPinEcho.dbz(ridgeLevel: 95), 15)
        XCTAssertEqual(RadarPinEcho.dbz(ridgeLevel: 125), 30)
        func raster(_ level: (Int, Int) -> UInt8) -> RidgeRaster {
            var indices = [UInt8](repeating: 0, count: 200 * 200)
            for row in 0..<200 { for column in 0..<200 { indices[row * 200 + column] = level(row, column) } }
            return RidgeRaster(width: 200, height: 200, indices: indices, palette: (0..<256).map { (UInt8($0), 0, 0) },
                               lon0: -76, lat0: 41, dLon: 0.01, dLat: -0.01)
        }
        let centre = Coordinate(latitude: 40, longitude: -75) // row 100, column 100
        let wet = raster { row, column in abs(row - 100) <= 6 && abs(column - 100) <= 6 ? 125 : 0 }
        let over = try XCTUnwrap(RadarPinEcho.sample(wet, station: "KXXX", scan: start, at: centre))
        XCTAssertEqual(over, RadarPinEcho(source: .ridge, station: "KXXX", scan: start, dbz: 30, near: 30, rangeKm: nil))
        let dry = try XCTUnwrap(RadarPinEcho.sample(raster { _, _ in 0 }, station: "KXXX", scan: start, at: centre))
        XCTAssertNil(dry.dbz)
        XCTAssertFalse(dry.hasEcho)
        XCTAssertNil(RadarPinEcho.sample(wet, station: "KXXX", scan: start, at: Coordinate(latitude: 45, longitude: -75)), "off the picture")
        XCTAssertNil(RadarPinEcho.sample(wet, station: "KXXX", scan: start, at: Coordinate(latitude: 40, longitude: -80)))
    }

    /// The pin is kept as its cell of about 1 km, as the Mac's own location is everywhere else.
    func testThePinIsKeptCoarsely() {
        XCTAssertEqual(RadarPinEcho.key(nyc), "40.71,-74.01")
        XCTAssertEqual(RadarPinEcho.key(Coordinate(latitude: 40.714_49, longitude: -74.005_01)), "40.71,-74.01")
        XCTAssertEqual(RadarPinEcho.key(Coordinate(latitude: -33.8688, longitude: 151.2093)), "-33.87,151.21")
        // A saved city's id rounds to it.
        let city = WeatherLocation(name: "New York", coordinate: nyc)
        XCTAssertEqual(city.id, "40.7128,-74.0060")
        let parts = city.id.split(separator: ",").compactMap { Double($0) }
        XCTAssertEqual(RadarPinEcho.key(Coordinate(latitude: parts[0], longitude: parts[1])), RadarPinEcho.key(nyc))
    }

    // MARK: Recording the radar

    func testOneRecordPerPinInFiveMinutes() async throws {
        let clock = Clock(start)
        let log = logger(clock)
        let rain = patch(bin: 180, gate: 112, dbz: 30.24)
        func scan(_ minutesAgo: Double, at now: Date) -> RadarScan {
            RadarScan(file: "KXXX/\(minutesAgo)", grid: .sweep(sweep(at: now.addingTimeInterval(-minutesAgo * 60), rain)))
        }
        let first = await log.record(scan(3, at: start), pin: pin, at: start)
        let record = try XCTUnwrap(first)
        XCTAssertEqual(record.key, RadarPinEcho.key(pin))
        XCTAssertEqual(record.at, start)
        XCTAssertEqual(record.scan, start.addingTimeInterval(-180))
        XCTAssertEqual(record.source, .level2)
        XCTAssertEqual(record.station, "KXXX")
        XCTAssertEqual(record.dbz, 30)
        XCTAssertEqual(record.near, 30)
        XCTAssertEqual(record.rangeKm, 30, "to the kilometre")
        XCTAssertTrue(record.hasEcho)
        let written = lines(ShadowRain.radarFile)
        XCTAssertEqual(written.count, 1)
        XCTAssertEqual(Set(written[0].keys), ["k", "t", "s", "src", "st", "d", "n", "km", "e"])
        XCTAssertEqual(written[0]["src"] as? String, "level2")
        XCTAssertEqual(written[0]["k"] as? String, RadarPinEcho.key(pin))
        XCTAssertNotEqual(record.key, String(format: "%.4f,%.4f", pin.latitude, pin.longitude), "the pin itself isn't in the file")

        // The same scan again (the other map, or the loop coming round), and a newer one too soon.
        let same = await log.record(scan(3, at: start), pin: pin, at: start.addingTimeInterval(60))
        XCTAssertNil(same)
        let soon = await log.record(scan(0, at: start.addingTimeInterval(240)), pin: pin, at: start.addingTimeInterval(299))
        XCTAssertNil(soon)
        // Five minutes on, a newer scan is the next record. An older one never is.
        let older = await log.record(scan(10, at: start), pin: pin, at: start.addingTimeInterval(300))
        XCTAssertNil(older)
        let next = await log.record(scan(0, at: start.addingTimeInterval(240)), pin: pin, at: start.addingTimeInterval(300))
        XCTAssertEqual(next?.scan, start.addingTimeInterval(240))
        // Another pin has its own five minutes. One in the same cell shares them.
        let other = point(bin: 180, gate: 200)
        let second = await log.record(scan(0, at: start.addingTimeInterval(240)), pin: other, at: start.addingTimeInterval(301))
        XCTAssertEqual(second?.key, RadarPinEcho.key(other))
        XCTAssertNil(second?.dbz)
        XCTAssertEqual(second?.hasEcho, false)
        let neighbour = Coordinate(latitude: pin.latitude + 0.0004, longitude: pin.longitude)
        XCTAssertEqual(RadarPinEcho.key(neighbour), RadarPinEcho.key(pin))
        let shared = await log.record(scan(0, at: start.addingTimeInterval(300)), pin: neighbour, at: start.addingTimeInterval(302))
        XCTAssertNil(shared)
        let all = await log.radarRecords()
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(ShadowRain.radarInterval, 300)
    }

    /// A dry pin is a record too: it is half of what there is to learn. Its file line leaves the numbers out.
    func testADryPinIsRecorded() async throws {
        let log = logger(Clock(start))
        let first = await log.record(RadarScan(file: "mrms/1", grid: .field(field(at: start) { _, _ in nil })), pin: fieldPin, at: start)
        let record = try XCTUnwrap(first)
        XCTAssertEqual(record.source, .mrms)
        XCTAssertNil(record.station)
        XCTAssertNil(record.dbz)
        XCTAssertNil(record.near)
        XCTAssertNil(record.rangeKm)
        XCTAssertFalse(record.hasEcho)
        XCTAssertEqual(Set(lines(ShadowRain.radarFile)[0].keys), ["k", "t", "s", "src", "e"])
        // A scan that doesn't cover the pin writes nothing, and doesn't use up the five minutes.
        let off = Coordinate(latitude: 50, longitude: -74)
        let none = await log.record(RadarScan(file: "mrms/1", grid: .field(field(at: start) { _, _ in 30 })), pin: off, at: start)
        XCTAssertNil(none)
        let all = await log.radarRecords()
        XCTAssertEqual(all, [record])
    }

    /// A loop that plays decodes its older frames too. Only a scan that is "now" is written down.
    func testOnlyCurrentScans() async {
        XCTAssertTrue(ShadowRainLogger.isCurrent(start.addingTimeInterval(-20 * 60), at: start))
        XCTAssertFalse(ShadowRainLogger.isCurrent(start.addingTimeInterval(-20 * 60 - 1), at: start))
        XCTAssertTrue(ShadowRainLogger.isCurrent(start.addingTimeInterval(5 * 60), at: start), "a clock a little behind")
        XCTAssertFalse(ShadowRainLogger.isCurrent(start.addingTimeInterval(5 * 60 + 1), at: start))
        XCTAssertEqual(ShadowRain.radarMaxScanAge, 20 * 60)
        let log = logger(Clock(start))
        let rain = patch(bin: 180, gate: 112, dbz: 30)
        for minutes in [120.0, 60, 21] {
            let old = await log.record(RadarScan(file: "KXXX/old", grid: .sweep(sweep(at: start.addingTimeInterval(-minutes * 60), rain))), pin: pin, at: start)
            XCTAssertNil(old, "\(minutes) min old")
        }
        let echo = RadarPinEcho(source: .ridge, station: "KXXX", scan: start.addingTimeInterval(-3600), dbz: 30, near: 30)
        let stale = await log.record(echo, pin: pin, at: start)
        XCTAssertNil(stale)
        let none = await log.radarRecords()
        XCTAssertTrue(none.isEmpty)
        // An echo sampled from a station's picture goes the same way as a scan's.
        var fresh = echo
        fresh.scan = start.addingTimeInterval(-120)
        let kept = await log.record(fresh, pin: pin, at: start)
        XCTAssertEqual(kept?.source, .ridge)
        XCTAssertEqual(kept?.dbz, 30)
    }

    /// What the map calls: it returns at once, and the record is written off the main thread.
    func testFromTheMap() async throws {
        let clock = Clock(start)
        let log = logger(clock)
        let rain = patch(bin: 180, gate: 112, dbz: 30)
        log.radarScanShown(RadarScan(file: "KXXX/old", grid: .sweep(sweep(at: start.addingTimeInterval(-3600), rain))), pin: pin)
        log.radarScanShown(RadarScan(file: "KXXX/new", grid: .sweep(sweep(at: start.addingTimeInterval(-120), rain))), pin: pin)
        var records: [RadarPinRecord] = []
        for _ in 0..<5000 {
            records = await log.radarRecords()
            if !records.isEmpty { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.scan, start.addingTimeInterval(-120))
        XCTAssertEqual(records.first?.at, start)
    }

    func testSwitchedOffNothingIsWritten() async {
        let rain = patch(bin: 180, gate: 112, dbz: 30)
        let off = await logger(Clock(start), enabled: false).record(RadarScan(file: "KXXX/1", grid: .sweep(sweep(at: start, rain))), pin: pin, at: start)
        XCTAssertNil(off)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))

        let suite = "shadow-rain-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(ShadowRain.isEnabled(defaults: defaults), "on unless it's switched off")
        defaults.set("NO", forKey: ShadowRain.defaultsKey)
        XCTAssertFalse(ShadowRain.isEnabled(defaults: defaults))
        defaults.set("YES", forKey: ShadowRain.defaultsKey)
        XCTAssertTrue(ShadowRain.isEnabled(defaults: defaults))
        defaults.set(false, forKey: AccuracyMeasurement.defaultsKey)
        XCTAssertFalse(ShadowRain.isEnabled(defaults: defaults), "measurement off is this off")
        XCTAssertEqual(ShadowRain.defaultsKey, "SkylineShadowRain")
    }

    // MARK: Bounds

    func testTheFileIsCutBackBeforeItGrows() async {
        let clock = Clock(start)
        let limit = 4096
        let log = logger(clock, maxFileBytes: limit)
        var written = 0
        for step in 0..<300 {
            let now = start.addingTimeInterval(Double(step) * 300)
            let echo = RadarPinEcho(source: .level2, station: "KXXX", scan: now.addingTimeInterval(-60), dbz: Double(step % 60), near: 60, rangeKm: 30)
            let record = await log.record(echo, pin: pin, at: now)
            if record != nil { written += 1 }
            XCTAssertLessThanOrEqual(size(ShadowRain.radarFile), limit, "after record \(step)")
        }
        XCTAssertEqual(written, 300)
        let kept = await log.radarRecords()
        XCTAssertLessThan(kept.count, 100)
        XCTAssertGreaterThan(kept.count, 10)
        // What is left is the newest, in order, with none missing from the end.
        XCTAssertEqual(kept.last?.at, start.addingTimeInterval(299 * 300))
        XCTAssertEqual(kept.map(\.at), kept.map(\.at).sorted())
        XCTAssertEqual(kept.map(\.at), (300 - kept.count..<300).map { start.addingTimeInterval(Double($0) * 300) })
        XCTAssertEqual(ShadowRain.maxFileBytes, 1 << 20)
    }

    func testOldRecordsAreDropped() async {
        let clock = Clock(start)
        let log = logger(clock)
        func write(_ key: String) async {
            let now = clock.now
            _ = await log.record(RadarPinEcho(source: .mrms, scan: now, dbz: nil, near: nil), pin: pin, at: now)
            _ = await log.recordNBMIfDue(key: key, coordinate: nyc, client: Stub(.success(answer(first: now, chances: [10, 20, 30]))))
        }
        await write("a")
        clock.advance(44 * 86400)
        await write("b")
        var radar = await log.radarRecords(), nbm = await log.nbmRecords()
        XCTAssertEqual(radar.count, 2)
        XCTAssertEqual(nbm.map(\.key), ["a", "b"])
        clock.advance(2 * 86400) // the first is now 46 days old
        await write("c")
        radar = await log.radarRecords()
        nbm = await log.nbmRecords()
        XCTAssertEqual(radar.map(\.at), [start.addingTimeInterval(44 * 86400), start.addingTimeInterval(46 * 86400)])
        XCTAssertEqual(nbm.map(\.key), ["b", "c"])
        XCTAssertEqual(ShadowRain.retention, 45 * 86400)
    }

    /// Many places: every one is recorded, and nothing the log remembers grows with them.
    func testManyPlaces() async {
        let log = logger(Clock(start))
        for index in 0..<600 {
            let place = Coordinate(latitude: 30 + Double(index) * 0.02, longitude: -90)
            let record = await log.record(RadarPinEcho(source: .mrms, scan: start, dbz: 20, near: 20), pin: place, at: start)
            XCTAssertNotNil(record, "place \(index)")
        }
        let all = await log.radarRecords()
        XCTAssertEqual(all.count, 600)
        XCTAssertEqual(Set(all.map(\.key)).count, 600)
    }

    /// A relaunch appends to what is there. A folder that can't be written loses the record and nothing else.
    func testRelaunchAndABrokenFolder() async throws {
        let clock = Clock(start)
        let echo = RadarPinEcho(source: .mrms, scan: start, dbz: 20, near: 20)
        _ = await logger(clock).record(echo, pin: pin, at: start)
        var later = echo
        later.scan = start.addingTimeInterval(600)
        let relaunched = logger(clock)
        _ = await relaunched.record(later, pin: pin, at: start.addingTimeInterval(600))
        let all = await relaunched.radarRecords()
        XCTAssertEqual(all.map(\.scan), [start, start.addingTimeInterval(600)])
        // A line that isn't a record is skipped when the file is read.
        let url = directory.appendingPathComponent(ShadowRain.radarFile)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("garbage\n".utf8))
        try handle.close()
        let read = await logger(clock).radarRecords()
        XCTAssertEqual(read.count, 2)

        // A file where the folder should be.
        let blocked = FileManager.default.temporaryDirectory.appendingPathComponent("shadow-rain-file-\(UUID().uuidString)")
        try Data("x".utf8).write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }
        let broken = logger(clock, in: blocked.appendingPathComponent("shadow", isDirectory: true))
        let record = await broken.record(echo, pin: pin, at: start)
        XCTAssertNotNil(record, "sampled, and not kept")
        let none = await broken.radarRecords()
        XCTAssertTrue(none.isEmpty)
        let nbm = await broken.recordNBMIfDue(key: "a", coordinate: nyc, client: Stub(.success(twoDays)))
        XCTAssertNotNil(nbm)
        let nothing = await broken.nbmRecords()
        XCTAssertTrue(nothing.isEmpty)
    }

    /// The app's own log keeps nothing and asks for nothing while tests run.
    func testTheAppsLogIsInertInATest() async {
        XCTAssertFalse(RRFSBackfill.automaticallyFetch)
        let stub = Stub(.success(twoDays))
        let record = await ShadowRainLogger.shared.recordNBMIfDue(key: "test", coordinate: nyc, client: stub)
        XCTAssertNil(record)
        XCTAssertTrue(stub.urls.isEmpty)
        _ = await ShadowRainLogger.shared.record(RadarPinEcho(source: .mrms, scan: Date(), dbz: nil, near: nil), pin: site, at: Date())
        let radar = await ShadowRainLogger.shared.radarRecords(), nbm = await ShadowRainLogger.shared.nbmRecords()
        XCTAssertTrue(radar.isEmpty)
        XCTAssertTrue(nbm.isEmpty)
        XCTAssertEqual(ShadowRain.defaultDirectory().lastPathComponent, "shadow")
        XCTAssertEqual(ShadowRain.defaultDirectory().deletingLastPathComponent().lastPathComponent, "verification")
    }
}
