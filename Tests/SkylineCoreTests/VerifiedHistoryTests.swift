import Foundation
import XCTest
@testable import SkylineCore

private let paris = "48.8500,2.3500"
private let london = "51.5000,-0.1200"

/// The history of checked forecasts was 90 days of unpacked records (over 200 MB), read on the verifier's own actor, so
/// the first forecast after launch waited seconds behind it. It is now 45 days, packed, and read in the background.
final class VerifiedHistoryTests: XCTestCase {
    private var dir = URL(fileURLWithPath: "/")
    private let nyc = WeatherLocation(name: "NYC", country: "United States",
                                      coordinate: Coordinate(latitude: 40.71, longitude: -74.01))

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: Packing

    func testPackingGivesBackEveryRecordExactly() {
        var random = SeededRandom(seed: 1)
        let records = Self.records(600, random: &random)
        var history = VerifiedHistory()
        for record in records { history.append(record) }
        XCTAssertEqual(history.count, records.count)
        XCTAssertEqual(Set(history.keys), Set(records.map(\.r.loc)))
        for key in history.keys {
            let expected = records.filter { $0.r.loc == key }
            XCTAssertEqual(history.records(for: key), expected, key)
            XCTAssertEqual(history.count(for: key), expected.count)
            XCTAssertEqual(history.earliestIssued(for: key), expected.map(\.r.issued).min())
        }
        XCTAssertEqual(history.records(for: "nowhere"), [])
        XCTAssertNil(history.earliestIssued(for: "nowhere"))
    }

    func testCuttingByAgeAndByResetMatchesAPlainFilter() {
        var random = SeededRandom(seed: 2)
        let records = Self.records(600, random: &random)
        var full = VerifiedHistory()
        for record in records { full.append(record) }
        let middle = records.map(\.r.valid).sorted()[300]
        for key in full.keys {
            XCTAssertEqual(full.records(for: key, since: middle), records.filter { $0.r.loc == key && $0.r.valid >= middle })
        }

        var young = full
        young.removeAll(validBefore: middle)
        var afterReset = full
        let changed = afterReset.removeAll(issuedBefore: middle)
        XCTAssertEqual(changed, Set(records.filter { AccuracySync.normalized($0).r.issued < middle }.map(\.r.loc)))
        for key in full.keys {
            let mine = records.filter { $0.r.loc == key }
            XCTAssertEqual(young.records(for: key), mine.filter { $0.r.valid >= middle })
            XCTAssertEqual(afterReset.records(for: key), mine.filter { AccuracySync.normalized($0).r.issued >= middle })
        }
        XCTAssertEqual(afterReset.removeAll(issuedBefore: middle), [], "nothing left to drop")
    }

    func testNewestTakesWholeHoursFromAllCities() {
        var random = SeededRandom(seed: 3)
        let records = Self.records(500, random: &random)
        var history = VerifiedHistory()
        for record in records { history.append(record) }
        let since = records.map(\.r.valid).sorted()[100]
        for limit in [1, 50, 399, 400, 5_000] {
            let window = records.filter { $0.r.valid >= since }
            let from = window.map(\.r.valid).sorted().suffix(limit).first
            XCTAssertEqual(Set(history.newest(limit, since: since)), Set(window.filter { $0.r.valid >= from! }), "\(limit)")
        }
    }

    func testMergingFollowsTheSharingRules() {
        var random = SeededRandom(seed: 4)
        let mine = Self.records(400, random: &random)
        var theirs = mine.prefix(300).enumerated().map { n, record -> VerifiedRecord in
            var copy = AccuracySync.normalized(record) // what a round trip through accuracy.json gives
            if n % 5 == 0 { copy.r.f[VerificationSource.icon.rawValue] = SourceValues(t: 4, pop: 10) }
            if n % 7 == 0 { copy.r.f[VerificationSource.nws.rawValue] = nil }
            if n % 11 == 0 { copy.o.t = 1.5 }
            return copy
        }
        theirs += Self.records(100, random: &random)
        theirs += theirs.prefix(20) // the same copies twice
        var history = VerifiedHistory()
        for record in mine { history.append(record) }
        let merged = history.merge(theirs)

        let all = history.keys.flatMap { history.records(for: $0) }.map(AccuracySync.normalized)
        XCTAssertEqual(all.count, Set(all).count)
        XCTAssertEqual(Set(all), Set(AccuracySync.merge(mine, theirs)))
        XCTAssertEqual(merged.added.count, 100)
        XCTAssertTrue(merged.rewrote)

        let again = history.merge(theirs)
        XCTAssertTrue(again.added.isEmpty)
        XCTAssertTrue(again.cities.isEmpty)
        XCTAssertFalse(again.rewrote)
    }

    // MARK: The file

    func testKeepsFortyFiveDaysInMemoryAndOnDisk() async throws {
        XCTAssertEqual(ForecastVerifier.retentionDays, 45)
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let ages = [89.0, 60, 45.1, 44.9, 20, 1]
        let lines = try ages.map { try Self.line(Self.record(paris, valid: now.addingTimeInterval(-$0 * 86400))) }
        try write(lines + ["{\"r\":{\"loc\":\"cut off"])
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        let count = await v.verifiedCount(for: paris)
        XCTAssertEqual(count, 3)
        XCTAssertEqual(try saved(), lines.suffix(3).map { $0 + "\n" }.joined(), "the lines it keeps stay as they were")
    }

    func testAFewOldLinesDoNotRewriteTheFile() async throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let old = try Self.line(Self.record(paris, valid: now.addingTimeInterval(-50 * 86400)))
        let young = try (1...30).map { try Self.line(Self.record(paris, valid: now.addingTimeInterval(-Double($0) * 86400))) }
        try write([old] + young)
        let before = try saved()
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        let count = await v.verifiedCount(for: paris)
        XCTAssertEqual(count, 30)
        XCTAssertEqual(try saved(), before)
    }

    func testOldPairsLeaveMemoryWhileTheAppKeepsRunning() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_790_000_000))
        try write(try (1...10).map { try Self.line(Self.record(paris, valid: clock.now.addingTimeInterval(-Double($0) * 86400))) })
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        let before = await v.verifiedCount(for: paris)
        XCTAssertEqual(before, 10)

        clock.now += 40 * 86400
        let valid = clock.now.addingTimeInterval(-3600)
        await v.record([ForecastRecord(loc: paris, issued: valid.addingTimeInterval(-3600), valid: valid,
                                       f: ["blend": SourceValues(t: 5)])], key: paris)
        // An hour is paired once the observations run 45 minutes past it, so there is a later reading too.
        let readings = [valid, valid.addingTimeInterval(50 * 60)].map {
            StationObservation(time: $0, temperatureC: 6, windKmh: nil, precipLastHourMM: nil, precipitating: false)
        }
        await v.ingest(observations: readings, key: paris)
        let after = await v.verifiedCount(for: paris)
        XCTAssertEqual(after, 5 + 1, "the five from under 45 days ago, and the new one")
    }

    // MARK: Launch

    func testFirstForecastUsesTheSavedWeightsAndDoesNotWait() async throws {
        let now = try XCTUnwrap(OpenMeteoResponse.decode(try Fixture.data("om_nyc")).currentConditions()).time
        let key = VerificationKey.key(for: nyc)
        let expected = try saveState(key: key, now: now)
        try write([try Self.line(Self.record(key, valid: now.addingTimeInterval(-86400)))])
        let gate = Gate()
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        await v.testingHoldHistory { await gate.wait() }
        let untouched = await v.weightsIfLoaded(key)
        XCTAssertNil(untouched)

        let first = try await report(verifier: v, now: now)
        let loaded = await v.isLoaded
        XCTAssertFalse(loaded, "the forecast is out and the history is still being read")
        let weights = await v.weightsIfLoaded(key)
        XCTAssertEqual(weights, expected)
        let abroad = await v.weightsIfLoaded(paris)
        XCTAssertNil(abroad, "only US cities save what they applied")
        let calibration = await v.popCalibrationIfLoaded(key)
        XCTAssertEqual(calibration?.a, 0.3)
        let wants = await v.wantsIssuance(key)
        XCTAssertTrue(wants)

        await gate.open()
        for _ in 0..<200 where !(await v.isLoaded) { try await Task.sleep(for: .milliseconds(10)) }
        let loadedThen = await v.isLoaded
        XCTAssertTrue(loadedThen)
        let second = try await report(verifier: v, now: now)
        let neutral = try await report(verifier: nil, now: now)
        XCTAssertEqual(first.hourly.map(\.temperature), second.hourly.map(\.temperature),
                       "the forecast doesn't jump when the history arrives")
        XCTAssertNotEqual(first.hourly.map(\.temperature), neutral.hourly.map(\.temperature))
    }

    func testEveryoneWaitingSharesOneRead() async throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        try write([try Self.line(Self.record(paris, valid: now.addingTimeInterval(-86400)))])
        let gate = Gate()
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        await v.testingHoldHistory { await gate.wait() }
        async let count = v.verifiedCount(for: paris)
        async let report = v.report(paris)
        async let weights = v.weights(paris)
        async let file = v.syncFile()
        try await Task.sleep(for: .milliseconds(100))
        await gate.open()
        let (n, r, w, f) = await (count, report, weights, file)
        XCTAssertEqual(n, 1)
        XCTAssertEqual(r.verifiedPairs, 1)
        XCTAssertTrue(w.isNeutral)
        XCTAssertEqual(f.pairs.count, 1)
        let reads = await gate.arrivals
        XCTAssertEqual(reads, 1)
    }

    func testAResetDuringTheReadIsNotUndone() async throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        try write(try (1...60).map { try Self.line(Self.record(paris, valid: now.addingTimeInterval(-Double($0) * 86400))) })
        let gate = Gate()
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        await v.testingHoldHistory { await gate.wait() }
        async let count = v.verifiedCount(for: paris)
        for _ in 0..<200 where await gate.arrivals == 0 { try await Task.sleep(for: .milliseconds(5)) }
        await v.reset()
        await gate.open()
        let n = await count
        XCTAssertEqual(n, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("verified.jsonl").path),
                       "the trimmed copy of the old file must not come back")
    }

    // MARK: Sharing between Macs

    func testAnotherMacsPairsAreAddedNotRewritten() async throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let mine = (1...20).map { Self.record(paris, valid: now.addingTimeInterval(-Double($0) * 6 * 3600)) }
            + (1...20).map { Self.record(london, valid: now.addingTimeInterval(-Double($0) * 6 * 3600)) }
        try write(try mine.map(Self.line))
        let before = try saved()
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        _ = await v.corrections(paris)
        _ = await v.corrections(london)
        let builds = await v.heldOutPoolBuildCount()

        let new = Self.record(paris, valid: now.addingTimeInterval(-3 * 3600))
        let expired = Self.record(paris, valid: now.addingTimeInterval(-46 * 86400))
        let file = AccuracyFile(pairs: mine.map(AccuracySync.normalized) + [new, expired])
        let changed = await v.absorb(file)
        XCTAssertTrue(changed)
        let after = try saved()
        XCTAssertTrue(after.hasPrefix(before))
        let addition = after.dropFirst(before.count).split(separator: "\n")
        XCTAssertEqual(addition.count, 1)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        XCTAssertEqual(try decoder.decode(VerifiedRecord.self, from: Data(try XCTUnwrap(addition.first).utf8)), new)
        let again = await v.absorb(file)
        XCTAssertFalse(again)
        XCTAssertEqual(try saved(), after)

        _ = await v.corrections(paris)
        _ = await v.corrections(london)
        let rebuilt = await v.heldOutPoolBuildCount() - builds
        XCTAssertEqual(rebuilt, 1, "only the city with a new pair is worked out again")
        let shared = await v.syncFile()
        XCTAssertEqual(shared.pairs, AccuracySync.merge(mine + [new], [], now: now))
    }

    func testAnotherMacsResetDropsOlderPairsFromTheFile() async throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let mine = (1...10).map { Self.record(paris, valid: now.addingTimeInterval(-Double($0) * 86400)) }
        try write(try mine.map(Self.line))
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        let reset = AccuracyReset(generation: 1, at: now.addingTimeInterval(-3.5 * 86400))
        let changed = await v.absorb(AccuracyFile(reset: reset))
        XCTAssertTrue(changed)
        let count = await v.verifiedCount(for: paris)
        XCTAssertEqual(count, 3)
        let again = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        let onDisk = await again.verifiedCount(for: paris)
        XCTAssertEqual(onDisk, 3)
    }

    // MARK: Helpers

    /// Something a test can hold shut.
    private actor Gate {
        private(set) var arrivals = 0
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            arrivals += 1
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        }

        func open() {
            isOpen = true
            for one in waiting { one.resume() }
            waiting = []
        }
    }

    private func report(verifier: ForecastVerifier?, now: Date) async throws -> WeatherReport {
        try await WeatherService(client: MockHTTPClient(), cache: ResponseCache(directory: nil, now: { now }),
                                 verifier: verifier, now: { now }).report(for: nyc)
    }

    /// What the last run left behind for a US city: applied weights of all three kinds, and a rain calibration.
    private func saveState(key: String, now: Date) throws -> BlendWeights {
        let day = AppliedTemperatureWeightStore.localDayStamp(now, timeZone: try XCTUnwrap(TimeZone(identifier: "America/New_York")))
        let temperature: [LeadBucket: [VerificationSource: Double]] = [
            .h0to6: [.nws: 2, .ecmwf: 0.5], .h6to24: [.nws: 0.5, .gfs: 1.5], .day2: [.ecmwf: 1.5, .icon: 0.6]]
        let rain: [LeadBucket: [VerificationSource: Double]] = [.h0to6: [.hrrr: 1.4]]
        let chance: [LeadBucket: [VerificationSource: Double]] = [.h6to24: [.nws: 1.3, .icon: 0.8]]
        AppliedTemperatureWeightStore(locations: [key: .init(localDay: day, timeZoneIdentifier: "America/New_York",
                                                             multipliers: temperature, rainMultipliers: rain)]).save(to: dir)
        var pop = AppliedPopWeightStore()
        pop.locations[key] = .init(localDay: day, timeZoneIdentifier: "America/New_York", multipliers: chance)
        pop.save(to: dir, readOnly: false)
        var calibration = PopCalibrationFile()
        calibration.upsert(PopCalibration.Entry(loc: key, a: 0.3, b: 0.9, appliedOn: day, phase: .on,
                                                heldOutDays: 9, trainWetHours: 40, trainPairs: 400))
        calibration.save(to: dir, readOnly: false)
        return BlendWeights(multipliers: [.temperature: temperature, .rain: rain, .pop: chance])
    }

    private func write(_ lines: [String]) throws {
        try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: dir.appendingPathComponent("verified.jsonl"))
    }

    private func saved() throws -> String {
        String(decoding: try Data(contentsOf: dir.appendingPathComponent("verified.jsonl")), as: UTF8.self)
    }

    /// One line as every build has written them. Sorted keys, so a test can compare bytes.
    private static func line(_ record: VerifiedRecord) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(record), as: UTF8.self)
    }

    private static func record(_ loc: String, valid: Date) -> VerifiedRecord {
        VerifiedRecord(ForecastRecord(loc: loc, issued: valid.addingTimeInterval(-2 * 3600), valid: valid,
                                      f: ["blend": SourceValues(t: 5)]), ObservedHour(t: 6))
    }

    /// Records for four cities with every kind of gap: missing values, sources listed without any, sources from a newer
    /// build, and issue times inside a second.
    private static func records(_ count: Int, random: inout SeededRandom) -> [VerifiedRecord] {
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        func maybe(_ range: ClosedRange<Double>, _ random: inout SeededRandom) -> Double? {
            Int.random(in: 0..<4, using: &random) == 0 ? nil : Double.random(in: range, using: &random)
        }
        return (0..<count).map { _ in
            let issued = start.addingTimeInterval(Double.random(in: 0..<(40 * 86400), using: &random))
            let hour = (issued.timeIntervalSince1970 / 3600).rounded(.up) + Double(Int.random(in: 0..<120, using: &random))
            var f: [String: SourceValues] = [:]
            for name in VerificationSource.allCases.map(\.rawValue) + ["a_newer_model", "another_newer_model"] {
                switch Int.random(in: 0..<6, using: &random) {
                case 0: continue
                case 1: f[name] = SourceValues()
                default: f[name] = SourceValues(t: maybe(-40...45, &random), pop: maybe(0...100, &random),
                                                p: maybe(0...30, &random), w: maybe(0...120, &random))
                }
            }
            let wet: Bool? = [nil, true, false][Int.random(in: 0..<3, using: &random)]
            return VerifiedRecord(
                ForecastRecord(loc: "city \(Int.random(in: 0..<4, using: &random))", issued: issued,
                               valid: Date(timeIntervalSince1970: hour * 3600), f: f),
                ObservedHour(t: maybe(-40...45, &random), w: maybe(0...120, &random), wet: wet, p: maybe(0...30, &random)))
        }
    }
}
