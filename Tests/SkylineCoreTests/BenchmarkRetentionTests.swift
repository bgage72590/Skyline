import Foundation
import XCTest
@testable import SkylineCore

/// The comparison store sat at its 10 MB limit, rewrote its files on nearly every save, and threw away the
/// forecasts cities abroad learn their hourly correction from. These tests cover what it keeps, how it trims,
/// when it rewrites, and 11 simulated days in Paris that end with a correction.
final class BenchmarkRetentionTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private let paris = "48.8566,2.3522"
    private let nyc = "40.7128,-74.0060"
    private let base = Date(timeIntervalSince1970: 1_780_002_000 - 1_780_002_000.truncatingRemainder(dividingBy: 86_400))

    // MARK: What goes first changes no score

    func testDroppingReplacedIssuesKeepsEveryDailyScore() {
        var random = SeededRandom(seed: 11)
        var issues: [DailyForecastIssue] = []
        var obs: [DailyObservedExtremes] = []
        for city in ["a", "b"] {
            for d in 0..<20 {
                let localDay = base.addingTimeInterval(Double(d) * day)
                if d < 15 {
                    obs.append(DailyObservedExtremes(loc: city, localDay: localDay, timeZoneIdentifier: "UTC",
                                                     highC: 20 + Double(d % 5), lowC: 9, distinctHours: 24, source: "metar"))
                }
                // Issues from 9 days ahead to a few hours after the day began (those never count).
                for step in -3..<72 where Int.random(in: 0..<5, using: &random) > 0 {
                    issues.append(DailyForecastIssue(
                        loc: city, issued: localDay.addingTimeInterval(-Double(step) * 3 * 3600), localDay: localDay,
                        timeZoneIdentifier: "UTC",
                        highs: ["skyline": .random(in: 15...30, using: &random), "nws": .random(in: 15...30, using: &random)],
                        lows: step % 7 == 0 ? [:] : ["skyline": .random(in: 0...12, using: &random)]))
                }
            }
        }
        issues.shuffle(using: &random)
        let kept = zip(issues, BenchmarkRetention.replaced(issues)).compactMap { $1 ? nil : $0 }
        XCTAssertLessThan(kept.count, issues.count / 10)
        for kind in BenchmarkForecastKind.allCases {
            for high in [true, false] {
                let before = BenchmarkScorer.dailyMAE(issues: issues, obs: obs, kind: kind, high: high)
                let after = BenchmarkScorer.dailyMAE(issues: kept, obs: obs, kind: kind, high: high)
                XCTAssertEqual(before?.mae, after?.mae)
                XCTAssertEqual(before?.n, after?.n)
            }
        }
    }

    func testDroppingReplacedPairsKeepsTheComparisonAndWhatACityLearnsFrom() {
        var random = SeededRandom(seed: 12)
        var pairs: [BenchmarkHourlyPair] = []
        for city in [paris, nyc] {
            for hour in 0..<(30 * 24) {
                let valid = base.addingTimeInterval(Double(hour) * 3600)
                for kind in BenchmarkForecastKind.allCases where !(city == paris && kind == .nws) {
                    for lead in [0.5, 0.9, 1, 2, 5, 5, 26, 50] where Int.random(in: 0..<4, using: &random) > 0 {
                        pairs.append(pair(city, kind, valid: valid, lead: lead, forecast: .random(in: 0...30, using: &random)))
                    }
                }
            }
        }
        pairs.shuffle(using: &random)
        let since = base.addingTimeInterval(14 * day)
        let learning: (BenchmarkHourlyPair) -> Bool = { $0.loc == self.paris && $0.kind == .skyline && $0.valid >= since }
        let kept = zip(pairs, BenchmarkRetention.replaced(pairs, learning: learning)).compactMap { $1 ? nil : $0 }
        XCTAssertEqual(kept.filter(learning), pairs.filter(learning), "every lead a city learns from stays")
        XCTAssertLessThan(kept.count, pairs.count / 2)
        for city in [paris, nyc] {
            let before = BenchmarkScorer.pairedHourly(pairs, loc: city), after = BenchmarkScorer.pairedHourly(kept, loc: city)
            XCTAssertEqual(after.n, before.n)
            XCTAssertEqual(after.windowDays, before.windowDays)
            XCTAssertEqual(Set(after.kinds.keys), Set(before.kinds.keys))
            // The mean is summed in dictionary order, so only the last bits may differ.
            for (kind, mae) in before.kinds { XCTAssertEqual(after.kinds[kind] ?? .nan, mae, accuracy: 1e-9) }
        }
    }

    func testOldStationReadingsThinOutWithoutChangingADaysHours() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = base.addingTimeInterval(9 * day)
        // A US station every 5 minutes, plus its hourly report at :53.
        var rows: [MetarObservationRecord] = []
        for minute in stride(from: 0, to: 9 * 24 * 60, by: 5) {
            rows.append(reading(nyc, "KNYC", base.addingTimeInterval(Double(minute) * 60), Double(minute % 97) / 5))
            if minute % 60 == 50 { rows.append(reading(nyc, "KNYC", base.addingTimeInterval(Double(minute + 3) * 60), 8)) }
        }
        let kept = zip(rows, BenchmarkRetention.replaced(rows, now: now)).compactMap { $1 ? nil : $0 }
        let young = now.addingTimeInterval(-Double(BenchmarkRetention.everyMetarDays) * day)
        XCTAssertEqual(kept.filter { $0.time >= young }, rows.filter { $0.time >= young })
        XCTAssertLessThanOrEqual(kept.filter { $0.time < young }.count, 5 * 48 + 1)
        func temps(_ rows: [MetarObservationRecord]) -> [(Date, Double)] { rows.map { ($0.time, $0.temperatureC ?? 0) } }
        for d in 1..<8 {
            let local = base.addingTimeInterval(Double(d) * day + 12 * 3600)
            let before = BiasCorrection.hourlySlotExtremes(temps: temps(rows), day: local, timeZone: tz, now: now)
            let after = BiasCorrection.hourlySlotExtremes(temps: temps(kept), day: local, timeZone: tz, now: now)
            XCTAssertNotNil(before)
            XCTAssertEqual(after?.high, before?.high)
            XCTAssertEqual(after?.low, before?.low)
            XCTAssertEqual(after?.slots, before?.slots)
        }
    }

    // MARK: Sharing out the limit

    func testEveryKindGivesUpItsOldestDaysTogether() {
        let forty = (0..<40).flatMap { Array(repeating: $0, count: 10) }
        let learning = BenchmarkRetention.Kind(ages: forty, bytesPerRow: 1, neededDays: 16)
        let comparison = BenchmarkRetention.Kind(ages: forty, bytesPerRow: 1)
        let stations = BenchmarkRetention.Kind(ages: forty, bytesPerRow: 1, neededDays: 8, leastDays: 3)
        let kinds = [learning, comparison, stations]
        func days(_ room: Double) -> [Int] {
            let window = BenchmarkRetention.window(for: kinds, room: room)
            return kinds.map { min(40, $0.days(window)) }
        }
        XCTAssertEqual(days(2_000), [40, 40, 40], "everything fits")
        XCTAssertEqual(days(900), [30, 30, 30])
        XCTAssertEqual(days(400), [16, 12, 12], "the days correction needs stay while others shrink")
        XCTAssertEqual(days(240), [16, 0, 8])
        XCTAssertEqual(days(150), [11, 0, 3], "no room for them either: they shrink too")
        XCTAssertEqual(days(0), [0, 0, 3], "and the newest readings always stay")
        XCTAssertEqual(BenchmarkRetention.window(for: [], room: 0), 0)
    }

    /// Forecasts checked against METARs are the biggest rows, so they fill the store. They used to push out every
    /// hourly pair, and the trim stopped just under the limit.
    func testATrimLeavesHeadroomAndKeepsWhatCorrectionNeeds() async throws {
        let dir = try scratch()
        let now = base.addingTimeInterval(40 * day)
        let cities = [paris, "51.5072,-0.1276", "52.5200,13.4050"]
        var checked: [VerifiedRecord] = [], pairs: [BenchmarkHourlyPair] = [], readings: [MetarObservationRecord] = []
        let sources = VerificationSource.inputs.map(\.rawValue) + ["blend"]
        for city in cities {
            for hour in 1...(24 * 24) {
                let valid = now.addingTimeInterval(-Double(hour) * 3600)
                readings.append(reading(city, "X", valid, 10))
                for lead in [1.0, 3, 6, 10, 24, 48, 96] {
                    let f = Dictionary(uniqueKeysWithValues: sources.map {
                        ($0, SourceValues(t: 12.300000000000001, pop: 41, p: 0.1, w: 14.399999999999999))
                    })
                    checked.append(VerifiedRecord(ForecastRecord(loc: city, issued: valid.addingTimeInterval(-lead * 3600), valid: valid, f: f),
                                                  ObservedHour(t: 11, w: 9, wet: false)))
                    pairs.append(pair(city, .skyline, valid: valid, lead: lead, forecast: 12))
                }
            }
        }
        try write(checked, "metar-verified.jsonl", dir)
        try write(pairs, "hourly.jsonl", dir)
        try write(readings, "metars.jsonl", dir)
        let store = BenchmarkStore(directory: dir, client: ClosedHTTP(), now: { now })
        let size = await store.totalByteSize()
        XCTAssertLessThanOrEqual(Double(size), Double(BenchmarkStore.maxTotalBytes) * 0.82)
        XCTAssertGreaterThan(Double(size), Double(BenchmarkStore.maxTotalBytes) * 0.5, "no more than it had to")
        for city in cities {
            let errors = await store.skylineGradingErrors(key: city, timeZoneIdentifier: "Europe/Paris")
            XCTAssertEqual(Set((errors[.h0to6] ?? []).map(\.day)).count, 15, "all 15 days hourly correction grades")
            let days = await store.distinctMetarDays(for: city)
            XCTAssertGreaterThanOrEqual(days, 7)
            let left = await store.metarVerifiedCount(for: city)
            XCTAssertGreaterThan(left, 10 * 24 * 6)
        }
    }

    // MARK: Rewrites

    func testSavesBetweenTwoPrunesOnlyAppend() async throws {
        let dir = try scratch()
        let clock = TestClock(base.addingTimeInterval(30 * day))
        let store = BenchmarkStore(directory: dir, client: ClosedHTTP(), now: { clock.now })
        await save(hours: 48, before: clock.now, to: store)
        let names = ["hourly.jsonl", "metars.jsonl", "metar-verified.jsonl", "daily-issues.jsonl", "met-pending.jsonl"]
        func contents() throws -> [String: Data] {
            try Dictionary(uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: dir.appendingPathComponent($0))) })
        }
        var before = try contents()
        for _ in 0..<20 {
            clock.now += 3600
            await save(hours: 1, before: clock.now, to: store)
            let after = try contents()
            for name in names { XCTAssertTrue(after[name]?.starts(with: before[name] ?? Data()) == true, name) }
            before = after
        }
        // The next day's prune drops the replaced issues and the checked MET Norway hours.
        clock.now += 6 * 3600
        await save(hours: 1, before: clock.now, to: store)
        let pruned = try contents()
        XCTAssertLessThan(try XCTUnwrap(pruned["daily-issues.jsonl"]).count, try XCTUnwrap(before["daily-issues.jsonl"]).count / 2)
        XCTAssertLessThan(try XCTUnwrap(pruned["met-pending.jsonl"]).count, try XCTUnwrap(before["met-pending.jsonl"]).count)
    }

    func testARelaunchBetweenPrunesReadsTheSameRowsAndWritesNothing() async throws {
        let dir = try scratch()
        let clock = TestClock(base.addingTimeInterval(30 * day))
        let first = BenchmarkStore(directory: dir, client: ClosedHTTP(), now: { clock.now })
        await save(hours: 72, before: clock.now, to: first)
        let summary = await first.summary(for: paris)
        let pairs = await first.hourlyBenchCount(for: paris)
        let stamps = try modified(dir)
        clock.now += 2 * 3600
        let second = BenchmarkStore(directory: dir, client: ClosedHTTP(), now: { clock.now })
        let again = await second.summary(for: paris)
        let pairsAgain = await second.hourlyBenchCount(for: paris)
        XCTAssertEqual(again, summary)
        XCTAssertEqual(pairsAgain, pairs)
        XCTAssertEqual(try modified(dir), stamps)
        // The hours checked before the relaunch are read back from met-pending.jsonl. Checking them again adds nothing.
        let obs = await second.metarObservations(for: paris)
        let scored = await second.scoreMetPending(key: paris, observations: obs, now: clock.now)
        await second.recordHourlyPairs(scored)
        let pairsAfter = await second.hourlyBenchCount(for: paris)
        XCTAssertEqual(pairsAfter, pairs)
    }

    func testAnHourOfMetNorwayPairsStoresOneRow() async throws {
        let dir = try scratch()
        let now = base.addingTimeInterval(20 * day)
        let store = BenchmarkStore(directory: dir, client: ClosedHTTP(), now: { now })
        let valid = now.addingTimeInterval(-3600)
        let offered = (1...20).map { pair(paris, .metNorway, valid: valid, lead: Double($0) * 3, forecast: Double($0)) }
        await store.recordHourlyPairs(offered)
        var stored = await store.hourlyPairs(for: paris)
        XCTAssertEqual(stored.map(\.forecastC), [1], "only the latest forecast for the hour")
        await store.recordHourlyPairs(offered)
        stored = await store.hourlyPairs(for: paris)
        XCTAssertEqual(stored.count, 1, "offering the older ones again adds nothing")
        // Correction learns from every lead of the city's own forecast.
        await store.recordHourlyPairs((1...7).map { pair(paris, .skyline, valid: valid, lead: Double($0) * 3, forecast: 9) })
        // A US city learns from its verified history instead.
        await store.recordHourlyPairs((1...7).map { pair(nyc, .skyline, valid: valid, lead: Double($0) * 3, forecast: 9) })
        let abroad = await store.hourlyPairs(for: paris).filter { $0.kind == .skyline }
        let home = await store.hourlyPairs(for: nyc)
        XCTAssertEqual(abroad.count, 7)
        XCTAssertEqual(home.count, 1)
    }

    func testAClockSetBackDoesNotStopPruning() async throws {
        let dir = try scratch()
        let clock = TestClock(base.addingTimeInterval(4_000 * day))
        let store = BenchmarkStore(directory: dir, client: ClosedHTTP(), now: { clock.now })
        _ = await store.metarCount(for: paris) // prunes, stamped years ahead
        clock.now = base
        let old = reading(paris, "LFPB", base.addingTimeInterval(-60 * day), 4)
        await store.recordNWSTemps(key: paris, stationID: "LFPB", obs: [
            StationObservation(time: old.time, temperatureC: 4, windKmh: nil, precipLastHourMM: nil, precipitating: false),
            StationObservation(time: base, temperatureC: 5, windKmh: nil, precipLastHourMM: nil, precipitating: false),
        ])
        let kept = await store.metarCount(for: paris)
        XCTAssertEqual(kept, 1)
    }

    // MARK: A city abroad, start to finish

    /// Paris at the app's real pace: a forecast every 3 hours for 11 days, checked against a METAR station, with
    /// MET Norway's 60 hourly values per issue alongside, and a relaunch every other day. The forecast runs 2 °C
    /// warm. The old shared cap of 4,000 pairs held 5 of those days, and correction needs 7 before it starts.
    func testACityAbroadGetsItsHourlyCorrection() async throws {
        let dir = try scratch()
        let clock = TestClock(base)
        var verifier = ForecastVerifier(directory: dir, client: ParisWeather(clock), now: { clock.now })
        let om = try OpenMeteoResponse.decode(Fixture.data("om_paris"))
        let city = Coordinate(latitude: 48.8566, longitude: 2.3522)
        // A few minutes over 3 hours, so MET Norway (3 hours plus some jitter) is due every time as well.
        for step in 0..<(11 * 8) {
            if step % 16 == 15 { verifier = ForecastVerifier(directory: dir, client: ParisWeather(clock), now: { clock.now }) }
            clock.now += 3 * 3600 + 5 * 60
            let issued = clock.now
            let hour = Date(timeIntervalSince1970: (issued.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
            await verifier.record(ForecastSampler.leads.map { lead in
                let valid = hour.addingTimeInterval(Double(lead) * 3600)
                let truth = ParisWeather.temperature(valid)
                return ForecastRecord(loc: paris, issued: issued, valid: valid,
                                      f: ["blend": SourceValues(t: truth + 2), "best_match": SourceValues(t: truth + 1)])
            }, key: paris)
            await verifier.runMeasurement(key: paris, coordinate: city, timeZoneIdentifier: "Europe/Paris", daily: [],
                                          openMeteo: om, blended: [], isUS: false, cityElevationM: 60)
        }
        let offsets = await verifier.corrections(paris, timeZoneIdentifier: "Europe/Paris", cityElevationM: 60, isUS: false)
        for target in [CorrectionTarget.h0to6, .h6to24] {
            XCTAssertLessThan(offsets[target] ?? 0, -0.4, "\(target): a forecast 2 °C too warm is corrected down")
        }
        // Checked forecasts leave the waiting list; what's left is still ahead.
        let waiting = await verifier.pendingCount(for: paris)
        XCTAssertLessThan(waiting, ForecastSampler.leads.count * 24)

        let store = BenchmarkStore(directory: dir.appendingPathComponent("benchmark"), client: ClosedHTTP(), now: { clock.now })
        let graded = await store.skylineGradingErrors(key: paris, timeZoneIdentifier: "Europe/Paris")
        XCTAssertGreaterThanOrEqual(Set((graded[.h0to6] ?? []).map(\.day)).count, 11)
        // The comparison spans the whole time, not the last few days MET Norway's volume left room for.
        let rawSummary = await store.summary(for: paris)
        let comparison = try XCTUnwrap(rawSummary?.pairedHourly)
        XCTAssertEqual(Set(comparison.kinds.keys), [.skyline, .metNorway, .bestMatch])
        XCTAssertGreaterThanOrEqual(comparison.windowDays, 10)
        XCTAssertEqual(comparison.kinds[.skyline] ?? 0, 2, accuracy: 1e-6)
        XCTAssertEqual(comparison.kinds[.metNorway] ?? 0, 0.5, accuracy: 1e-6)
    }

    // MARK: Helpers

    /// `hours` hours of saves up to `end`, as a refresh makes them: readings, checked forecasts, daily issues and
    /// MET Norway hours that are checked later.
    private func save(hours: Int, before end: Date, to store: BenchmarkStore) async {
        for back in stride(from: hours - 1, through: 0, by: -1) {
            let valid = end.addingTimeInterval(-Double(back) * 3600)
            await store.recordNWSTemps(key: paris, stationID: "LFPB", obs: [
                StationObservation(time: valid, temperatureC: 10, windKmh: 5, precipLastHourMM: nil, precipitating: false)])
            let obs = await store.metarObservations(for: paris)
            let scored = await store.scoreMetPending(key: paris, observations: obs, now: valid.addingTimeInterval(1800))
            await store.recordHourlyPairs(scored + [1.0, 4, 30].map { pair(paris, .skyline, valid: valid, lead: $0, forecast: 11) })
            await store.recordMetarVerified([2.0, 5].map { lead in
                VerifiedRecord(ForecastRecord(loc: paris, issued: valid.addingTimeInterval(-lead * 3600), valid: valid,
                                              f: ["blend": SourceValues(t: 11)]), ObservedHour(t: 10))
            })
            await store.recordMetPending(key: paris, issued: valid, hours: (1...30).map {
                MetNorwayHour(time: valid.addingTimeInterval(Double($0) * 3600), temperatureC: 12)
            }, fetchedAt: valid)
            await store.recordDailyIssues((1...10).map { d in
                DailyForecastIssue(loc: paris, issued: valid, localDay: base.addingTimeInterval(Double(30 + d + back / 24) * day),
                                   timeZoneIdentifier: "UTC", highs: ["skyline": 20], lows: ["skyline": 9])
            })
        }
    }

    private func pair(_ loc: String, _ kind: BenchmarkForecastKind, valid: Date, lead: Double, forecast: Double) -> BenchmarkHourlyPair {
        BenchmarkHourlyPair(loc: loc, issued: valid.addingTimeInterval(-lead * 3600), valid: valid, kind: kind,
                            forecastC: forecast, observedC: 10)
    }

    private func reading(_ loc: String, _ station: String, _ time: Date, _ t: Double) -> MetarObservationRecord {
        MetarObservationRecord(loc: loc, stationID: station, time: time, temperatureC: t, windKmh: 5, wet: false)
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-retention-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func write<T: Encodable>(_ rows: [T], _ name: String, _ dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var data = Data()
        for row in rows {
            data.append(try encoder.encode(row))
            data.append(0x0A)
        }
        try data.write(to: dir.appendingPathComponent(name))
    }

    private func modified(_ dir: URL) throws -> [String: Date] {
        var out: [String: Date] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
            out[name] = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(name).path)[.modificationDate] as? Date
        }
        return out
    }
}

/// Paris' airport station and MET Norway, both answering for the test clock's time.
private final class ParisWeather: HTTPClient, @unchecked Sendable {
    private let clock: TestClock
    init(_ clock: TestClock) { self.clock = clock }

    static func temperature(_ time: Date) -> Double {
        12 + 6 * sin((time.timeIntervalSince1970 / 3600 - 9) / 24 * 2 * .pi)
    }

    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        let now = clock.now
        if url.path.hasSuffix("stationinfo") { return try Fixture.data("awc_stationinfo") }
        if url.path.hasSuffix("metar") {
            let rows = (0..<12).map { i -> [String: Any] in
                let time = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 1800).rounded(.down) * 1800 - Double(i) * 1800)
                return ["icaoId": "LFPB", "obsTime": Int(time.timeIntervalSince1970), "temp": Self.temperature(time),
                        "wspd": 5, "rawOb": "METAR LFPB"]
            }
            return try JSONSerialization.data(withJSONObject: rows)
        }
        if url.host == "api.met.no" {
            let iso = ISO8601DateFormatter()
            let series = (0..<60).map { i -> [String: Any] in
                let time = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600 + Double(i) * 3600)
                return ["time": iso.string(from: time),
                        "data": ["instant": ["details": ["air_temperature": Self.temperature(time) + 0.5]]]]
            }
            return try JSONSerialization.data(withJSONObject: ["properties": ["timeseries": series]])
        }
        throw URLError(.badServerResponse)
    }
}

private struct ClosedHTTP: HTTPClient {
    func get(_ url: URL, headers: [String: String]) async throws -> Data { throw URLError(.notConnectedToInternet) }
}
