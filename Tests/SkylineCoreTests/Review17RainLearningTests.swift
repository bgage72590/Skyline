import Foundation
import XCTest
@testable import SkylineCore

/// Review-17 batch C: paired PoP Brier (#10), history gated on settled corrections (#12a),
/// and the corrections kick throttle (#12b, C-L1). #9 and #11 stay as they are.
final class Review17RainLearningTests: XCTestCase {
    private let key = "40.7100,-74.0100"
    private let other = "48.8566,2.3522"
    private let tzNY = "America/New_York"
    private let fixtureTime = Date(timeIntervalSince1970: 1_791_725_400)
    private let learnNow = Date(timeIntervalSince1970: 1_780_000_000)

    private var nyc: WeatherLocation {
        WeatherLocation(id: key, name: "New York", region: "NY", country: "United States",
                        coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                        timeZoneIdentifier: tzNY)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: BiasCorrection.Switch.defaultsKey)
        UserDefaults.standard.removeObject(forKey: AccuracyMeasurement.defaultsKey)
        UserDefaults.standard.removeObject(forKey: RainLearning.Switch.weightsDefaultsKey)
        super.tearDown()
    }

    // MARK: #10 paired Brier

    func testPairedBrierIgnoresRowsMissingAnEligibleVoter() {
        let now = learnNow
        let newest = now.addingTimeInterval(-3600)
        var shared: [VerifiedRecord] = []
        for day in 0..<4 {
            for hour in 0..<8 {
                let valid = newest.addingTimeInterval(-Double(3 - day) * 86400 - Double(7 - hour) * 3600)
                let wet = hour < 4
                shared.append(popRow(valid: valid, lead: 2, pops: [.nws: 80, .ecmwf: 25],
                                     wet: wet, precip: wet ? 1 : 0))
            }
        }
        // The 10 wettest rows (observed amount 20). NWS has no PoP on them.
        var wettest: [VerifiedRecord] = []
        for i in 0..<10 {
            let valid = newest.addingTimeInterval(-3 * 86400 - Double(10 + i) * 3600)
            wettest.append(popRow(valid: valid, lead: 2, pops: [.ecmwf: 0], wet: true, precip: 20))
        }
        let records = shared + wettest
        let proposal = PopWeightLearner.proposal(records: records, now: now)
        let paired = pairedMultipliers(shared: shared, now: now)
        let unpaired = unpairedMultipliers(records: records, now: now)
        let got = proposal[.h0to6]?[.nws]
        XCTAssertEqual(got ?? -1, paired?[.nws] ?? -2, accuracy: 1e-9)
        XCTAssertNotNil(proposal[.h0to6]?[.ecmwf])
        XCTAssertNil(proposal[.h0to6]?[.icon])
        XCTAssertGreaterThan(abs((paired?[.nws] ?? 0) - (unpaired[.nws] ?? 0)), 1e-3,
                             "dropping NWS on the wettest rows must move the unpaired multiplier")
    }

    func testStructurallyMissingVoterIsNotEligible() {
        let now = learnNow
        let rows = bucketRows(now: now, days: 4, wetHours: 12, samples: 24, lead: 1,
                              pops: [.nws: 40, .ecmwf: 20, .gfs: 35])
        let proposal = PopWeightLearner.proposal(records: rows, now: now)
        let row = proposal[.h0to6]
        XCTAssertNotNil(row?[.nws])
        XCTAssertNotNil(row?[.ecmwf])
        XCTAssertNotNil(row?[.gfs])
        XCTAssertNil(row?[.icon], "ICON never issued a PoP, so it is not a voter")
        XCTAssertFalse(proposal.isEmpty, "the remaining voters still learn")
    }

    func testPairedGateOmitsBucket() {
        let now = learnNow
        let short = omittedShort(now: now)
        XCTAssertNil(PopWeightLearner.proposal(records: short, now: now)[.h0to6],
                     "common set below 20 samples and 3 days omits 0–6 h")
        XCTAssertNotNil(PopWeightLearner.proposal(records: fillingBothVoters(short), now: now)[.h0to6],
                        "the same rows learn once every eligible voter is present on them")

        let long = omittedLong(now: now)
        XCTAssertNil(PopWeightLearner.proposal(records: long, now: now)[.h6to24],
                     "common set below 40 samples and 7 days omits 6–24 h")
        XCTAssertNotNil(PopWeightLearner.proposal(records: fillingBothVoters(long), now: now)[.h6to24])
    }

    func testOmittedBucketRampsNotSnaps() async throws {
        let clock = TestClock(learnNow)
        let dir = scratch("ramp")
        let zone = try XCTUnwrap(TimeZone(identifier: tzNY))
        let stamp = AppliedTemperatureWeightStore.localDayStamp(clock.now, timeZone: zone)
        var store = AppliedPopWeightStore()
        store.locations[key] = AppliedPopWeightStore.Entry(
            localDay: stamp, timeZoneIdentifier: tzNY,
            multipliers: [.h0to6: [.nws: 1.6, .ecmwf: 1.6]])
        store.save(to: dir, readOnly: false)

        let verifier = makeVerifier(dir: dir, clock: clock)
        await verifier.testingSeedVerified(omittedShort(now: clock.now))
        let sameLoaded = await verifier.weightsIfLoaded(key, timeZoneIdentifier: tzNY)
        let same = try XCTUnwrap(sameLoaded?.multipliers[.pop])
        XCTAssertEqual(same[.h0to6]?[.nws] ?? 0, 1.6, accuracy: 1e-12)
        XCTAssertEqual(same[.h0to6]?[.ecmwf] ?? 0, 1.6, accuracy: 1e-12)

        clock.now = clock.now.addingTimeInterval(36 * 3600)
        let nextLoaded = await verifier.weightsIfLoaded(key, timeZoneIdentifier: tzNY)
        let next = try XCTUnwrap(nextLoaded?.multipliers[.pop])
        let stepped = 1.6 - AdaptiveWeighting.maxDailyMultiplierDelta
        XCTAssertEqual(next[.h0to6]?[.nws] ?? 0, stepped, accuracy: 1e-12)
        XCTAssertEqual(next[.h0to6]?[.ecmwf] ?? 0, stepped, accuracy: 1e-12)
        XCTAssertNil(next[.h0to6]?[.icon])
        XCTAssertNotEqual(next[.h0to6]?[.nws] ?? 0, 1, accuracy: 1e-9)
    }

    // MARK: #12a history gate

    func testHistoryRecordedWhenSwitchOff() async throws {
        UserDefaults.standard.set(false, forKey: BiasCorrection.Switch.defaultsKey)
        let clock = TestClock(fixtureTime)
        let history = ForecastHistory(directory: scratch("hist-switch"))
        let verifier = makeVerifier(dir: scratch("v-switch"), clock: clock)
        let settled = await verifier.correctionsSettled(key)
        XCTAssertTrue(settled)
        let report = try await liveReport(verifier: verifier, history: history, clock: clock)
        XCTAssertFalse(report.daily.isEmpty)
        let count = await history.count(key)
        XCTAssertEqual(count, 1)
    }

    func testHistoryRecordedWhenMeasurementOff() async throws {
        UserDefaults.standard.set(false, forKey: AccuracyMeasurement.defaultsKey)
        let clock = TestClock(fixtureTime)
        let history = ForecastHistory(directory: scratch("hist-measure"))
        let verifier = makeVerifier(dir: scratch("v-measure"), clock: clock)
        let settled = await verifier.correctionsSettled(key)
        XCTAssertTrue(settled)
        let report = try await liveReport(verifier: verifier, history: history, clock: clock)
        XCTAssertFalse(report.daily.isEmpty)
        let count = await history.count(key)
        XCTAssertEqual(count, 1)
    }

    func testHistoryNotRecordedBeforeLoad() async throws {
        UserDefaults.standard.removeObject(forKey: BiasCorrection.Switch.defaultsKey)
        UserDefaults.standard.removeObject(forKey: AccuracyMeasurement.defaultsKey)
        let clock = TestClock(fixtureTime)
        let history = ForecastHistory(directory: scratch("hist-early"))
        let verifier = makeVerifier(dir: scratch("v-early"), clock: clock)
        let kicked = await verifier.shouldKickCorrections(key, now: clock.now)
        XCTAssertTrue(kicked, "the first not-ready kick is recorded so the report does not start another")
        let before = await verifier.correctionsSettled(key)
        XCTAssertFalse(before)
        let report = try await liveReport(verifier: verifier, history: history, clock: clock)
        XCTAssertFalse(report.daily.isEmpty)
        let after = await verifier.correctionsSettled(key)
        XCTAssertFalse(after)
        let count = await history.count(key)
        XCTAssertEqual(count, 0)
    }

    func testHistoryRecordedWhenLoadedZeroOffsets() async throws {
        UserDefaults.standard.removeObject(forKey: BiasCorrection.Switch.defaultsKey)
        UserDefaults.standard.removeObject(forKey: AccuracyMeasurement.defaultsKey)
        let clock = TestClock(fixtureTime)
        let history = ForecastHistory(directory: scratch("hist-zero"))
        let verifier = makeVerifier(dir: scratch("v-zero"), clock: clock)
        let offsets = await verifier.corrections(key, timeZoneIdentifier: tzNY)
        XCTAssertFalse(offsets.isEmpty)
        XCTAssertFalse(offsets.values.contains { abs($0) > 1e-12 })
        let settled = await verifier.correctionsSettled(key)
        XCTAssertTrue(settled)
        let report = try await liveReport(verifier: verifier, history: history, clock: clock)
        XCTAssertFalse(report.daily.isEmpty)
        let count = await history.count(key)
        XCTAssertEqual(count, 1)
    }

    func testHistoryRecordedWhenVerifierIsNil() async throws {
        let clock = TestClock(fixtureTime)
        let history = ForecastHistory(directory: scratch("hist-nil"))
        let report = try await liveReport(verifier: nil, history: history, clock: clock)
        XCTAssertFalse(report.daily.isEmpty)
        let count = await history.count(key)
        XCTAssertEqual(count, 1)
    }

    // MARK: #12b throttle

    func testZeroOffsetKickThrottled() async throws {
        UserDefaults.standard.removeObject(forKey: BiasCorrection.Switch.defaultsKey)
        UserDefaults.standard.removeObject(forKey: AccuracyMeasurement.defaultsKey)
        let t0 = learnNow

        let fresh = makeVerifier(dir: scratch("kick-fresh"), clock: TestClock(t0))
        let notReady = await fresh.correctionsSettled(key)
        XCTAssertFalse(notReady)
        let city = key
        let stamp = t0
        async let firstKick = fresh.shouldKickCorrections(city, now: stamp)
        async let secondKick = fresh.shouldKickCorrections(city, now: stamp)
        let concurrent = await [firstKick, secondKick].filter { $0 }.count
        XCTAssertEqual(concurrent, 1, "the timestamp is recorded in the same call, so one of two reports kicks")

        let again = makeVerifier(dir: scratch("kick-again"), clock: TestClock(t0))
        let firstNotReady = await again.shouldKickCorrections(key, now: t0)
        let secondNotReady = await again.shouldKickCorrections(key, now: t0.addingTimeInterval(60))
        XCTAssertTrue(firstNotReady)
        XCTAssertFalse(secondNotReady)

        let clock = TestClock(t0)
        let loaded = makeVerifier(dir: scratch("kick-zero"), clock: clock)
        let offsets = await loaded.corrections(key, timeZoneIdentifier: tzNY)
        XCTAssertFalse(offsets.values.contains { abs($0) > 1e-12 })
        var zeroKicks = 0
        for minutes in [0.0, 3, 8] {
            if await loaded.shouldKickCorrections(key, now: t0.addingTimeInterval(minutes * 60)) {
                zeroKicks += 1
            }
        }
        XCTAssertEqual(zeroKicks, 1, "3 reports in 10 min → 1 kick")
        let atTen = await loaded.shouldKickCorrections(key, now: t0.addingTimeInterval(10 * 60))
        let atSix = await loaded.shouldKickCorrections(key, now: t0.addingTimeInterval(6 * 3600))
        XCTAssertFalse(atTen)
        XCTAssertTrue(atSix)

        UserDefaults.standard.set(false, forKey: BiasCorrection.Switch.defaultsKey)
        let switched = makeVerifier(dir: scratch("kick-switch"), clock: TestClock(t0))
        try await assertSixHourThrottle(switched, now: t0)

        UserDefaults.standard.removeObject(forKey: BiasCorrection.Switch.defaultsKey)
        UserDefaults.standard.set(false, forKey: AccuracyMeasurement.defaultsKey)
        let measured = makeVerifier(dir: scratch("kick-measure"), clock: TestClock(t0))
        try await assertSixHourThrottle(measured, now: t0)
    }

    func testLostFirstKickRetriesAfterTenMinutes() async throws {
        UserDefaults.standard.removeObject(forKey: BiasCorrection.Switch.defaultsKey)
        UserDefaults.standard.removeObject(forKey: AccuracyMeasurement.defaultsKey)
        let t0 = learnNow
        let verifier = makeVerifier(dir: scratch("kick-lost"), clock: TestClock(t0))
        let lostKick = await verifier.shouldKickCorrections(key, now: t0)
        XCTAssertTrue(lostKick)
        _ = await verifier.corrections(other, timeZoneIdentifier: "UTC")
        let nycSettled = await verifier.correctionsSettled(key)
        XCTAssertFalse(nycSettled, "ready, switch on, this city's offsets never landed")
        let otherSettled = await verifier.correctionsSettled(other)
        XCTAssertTrue(otherSettled)
        let atNine = await verifier.shouldKickCorrections(key, now: t0.addingTimeInterval(9 * 60))
        let justBefore = await verifier.shouldKickCorrections(key, now: t0.addingTimeInterval(10 * 60 - 1))
        let atTen = await verifier.shouldKickCorrections(key, now: t0.addingTimeInterval(10 * 60))
        XCTAssertFalse(atNine)
        XCTAssertFalse(justBefore)
        XCTAssertTrue(atTen, "a lost first kick retries at 10 minutes, not at 6 hours")
    }

    func testThrottleLosesNoTrainingRows() async throws {
        UserDefaults.standard.removeObject(forKey: BiasCorrection.Switch.defaultsKey)
        UserDefaults.standard.removeObject(forKey: AccuracyMeasurement.defaultsKey)
        let zone = try XCTUnwrap(TimeZone(identifier: tzNY))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        func at(_ day: Int, _ hour: Int) -> Date {
            var parts = DateComponents()
            parts.year = 2026
            parts.month = 1
            parts.day = day
            parts.hour = hour
            return cal.date(from: parts)!
        }
        var records: [VerifiedRecord] = []
        for day in [14, 15] {
            for hour in 0..<24 {
                let valid = at(day, hour)
                records.append(VerifiedRecord(
                    ForecastRecord(loc: key, issued: valid.addingTimeInterval(-2 * 3600), valid: valid,
                                   f: [VerificationSource.blend.rawValue: SourceValues(t: 10)]),
                    ObservedHour(t: 12)))
            }
        }
        let t0 = at(15, 23)
        let times = [t0, t0.addingTimeInterval(3 * 60), t0.addingTimeInterval(6 * 60),
                     t0.addingTimeInterval(6 * 3600)]

        let throttledDir = scratch("train-throttled")
        let openDir = scratch("train-open")
        let throttledClock = TestClock(t0)
        let openClock = TestClock(t0)
        let throttled = makeVerifier(dir: throttledDir, clock: throttledClock)
        let open = makeVerifier(dir: openDir, clock: openClock)
        await throttled.testingSeedVerified(records)
        await open.testingSeedVerified(records)

        var kicks = 0
        for t in times {
            throttledClock.now = t
            if await throttled.shouldKickCorrections(key, now: t) {
                kicks += 1
                _ = await throttled.corrections(key, timeZoneIdentifier: tzNY)
            }
        }
        XCTAssertEqual(kicks, 2)
        for t in times {
            openClock.now = t
            _ = await open.corrections(key, timeZoneIdentifier: tzNY)
        }

        let throttledRows = try trainingRows(throttledDir)
        let openRows = try trainingRows(openDir)
        XCTAssertEqual(Set(throttledRows), Set(openRows))
        XCTAssertGreaterThanOrEqual(Set(throttledRows.map(\.localDay)).count, 2,
                                    "the kick 6 h later writes the day that just finished")
    }

    // MARK: Helpers

    private func assertSixHourThrottle(_ verifier: ForecastVerifier, now: Date) async throws {
        var kicks = 0
        for minutes in [0.0, 3, 8] {
            if await verifier.shouldKickCorrections(key, now: now.addingTimeInterval(minutes * 60)) {
                kicks += 1
            }
        }
        XCTAssertEqual(kicks, 1)
        let atTen = await verifier.shouldKickCorrections(key, now: now.addingTimeInterval(10 * 60))
        let atSix = await verifier.shouldKickCorrections(key, now: now.addingTimeInterval(6 * 3600))
        XCTAssertFalse(atTen)
        XCTAssertTrue(atSix)
    }

    private func pairedMultipliers(shared: [VerifiedRecord], now: Date) -> [VerificationSource: Double]? {
        var errs: [VerificationSource: (brier: Double, n: Double)] = [:]
        for source in [VerificationSource.nws, .ecmwf] {
            if let score = brier(shared, source: source, now: now) { errs[source] = score }
        }
        return PopWeightLearner.multipliers(errs: errs)
    }

    /// The pre-#10 score: each voter uses only the rows where that voter has a PoP.
    private func unpairedMultipliers(records: [VerifiedRecord], now: Date) -> [VerificationSource: Double] {
        var errs: [VerificationSource: (brier: Double, n: Double)] = [:]
        for source in [VerificationSource.nws, .ecmwf] {
            if let score = brier(records, source: source, now: now) { errs[source] = score }
        }
        return PopWeightLearner.multipliers(errs: errs) ?? [:]
    }

    private func brier(_ rows: [VerifiedRecord], source: VerificationSource, now: Date) -> (brier: Double, n: Double)? {
        var sumW = 0.0
        var sumE = 0.0
        for rec in rows {
            guard let raw = rec.r.values(source)?.pop, raw.isFinite, let wet = rec.o.wet else { continue }
            let w = PopWeightLearner.ageWeight(valid: rec.r.valid, asOf: now,
                                               halfLifeDays: PopWeightConfig.weightHalfLifeDays)
            guard w.isFinite, w > 0 else { continue }
            let y = wet ? 1.0 : 0.0
            let clipped = min(100, max(0, raw))
            sumE += w * pow(clipped / 100 - y, 2)
            sumW += w
        }
        guard sumW > 0 else { return nil }
        return (max(sumE / sumW, PopWeightConfig.brierFloor), sumW)
    }

    private func omittedShort(now: Date) -> [VerifiedRecord] {
        var rows: [VerifiedRecord] = []
        for day in [0, 1] {
            rows += hours(day, 0..<2, lead: 2, pops: [.nws: 40, .ecmwf: 20], wet: true, now: now)
            rows += hours(day, 2..<5, lead: 2, pops: [.nws: 40, .ecmwf: 20], wet: false, now: now)
        }
        for day in [2, 3] {
            rows += hours(day, 0..<12, lead: 2, pops: [.nws: 40], wet: true, now: now)
        }
        for day in [4, 5] {
            rows += hours(day, 0..<12, lead: 2, pops: [.ecmwf: 20], wet: true, now: now)
        }
        return rows
    }

    private func omittedLong(now: Date) -> [VerifiedRecord] {
        var rows: [VerifiedRecord] = []
        for day in 6..<10 {
            rows += hours(day, 0..<8, lead: 12, pops: [.nws: 40, .ecmwf: 20], wet: true, now: now)
        }
        for day in 0..<3 {
            rows += hours(day, 0..<12, lead: 12, pops: [.nws: 55], wet: true, now: now)
        }
        for day in 3..<6 {
            rows += hours(day, 0..<12, lead: 12, pops: [.ecmwf: 15], wet: true, now: now)
        }
        return rows
    }

    private func fillingBothVoters(_ rows: [VerifiedRecord]) -> [VerifiedRecord] {
        rows.map { rec in
            var copy = rec
            if copy.r.values(.nws)?.pop == nil {
                copy.r.f[VerificationSource.nws.rawValue] = SourceValues(pop: 40)
            }
            if copy.r.values(.ecmwf)?.pop == nil {
                copy.r.f[VerificationSource.ecmwf.rawValue] = SourceValues(pop: 20)
            }
            return copy
        }
    }

    private func hours(_ day: Int, _ hourRange: Range<Int>, lead: Double,
                       pops: [VerificationSource: Double], wet: Bool, now: Date) -> [VerifiedRecord] {
        let newest = now.addingTimeInterval(-3600)
        return hourRange.map { hour in
            let valid = newest.addingTimeInterval(-Double(day) * 86400 - Double(hour) * 3600)
            return popRow(valid: valid, lead: lead, pops: pops, wet: wet)
        }
    }

    private func bucketRows(now: Date, days: Int, wetHours: Int, samples: Int, lead: Double,
                            pops: [VerificationSource: Double]) -> [VerifiedRecord] {
        var rows: [VerifiedRecord] = []
        let base = samples / days
        let extra = samples % days
        let wetBase = wetHours / max(days, 1)
        let wetExtra = wetHours % max(days, 1)
        let counts = (0..<days).map { base + ($0 < extra ? 1 : 0) }
        let lastHour = max((counts.last ?? 1) - 1, 0)
        let newest = now.addingTimeInterval(-3600)
        let origin = newest.addingTimeInterval(-Double(max(days - 1, 0)) * 86400 - Double(lastHour) * 3600)
        for day in 0..<days {
            let count = base + (day < extra ? 1 : 0)
            let wetCount = min(count, wetBase + (day < wetExtra ? 1 : 0))
            for i in 0..<count {
                let valid = origin.addingTimeInterval(Double(day) * 86400 + Double(i) * 3600)
                rows.append(popRow(valid: valid, lead: lead, pops: pops, wet: i < wetCount))
            }
        }
        return rows
    }

    private func popRow(valid: Date, lead: Double, pops: [VerificationSource: Double], wet: Bool,
                        precip: Double? = nil) -> VerifiedRecord {
        var f: [String: SourceValues] = [:]
        for (source, pop) in pops { f[source.rawValue] = SourceValues(pop: pop, p: precip) }
        f[VerificationSource.blend.rawValue] = SourceValues(pop: pops.values.first ?? 0)
        let issued = valid.addingTimeInterval(-lead * 3600)
        return VerifiedRecord(ForecastRecord(loc: key, issued: issued, valid: valid, f: f),
                              ObservedHour(wet: wet, p: precip))
    }

    private func makeVerifier(dir: URL, clock: TestClock) -> ForecastVerifier {
        ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now },
                         launchArguments: ["Skyline"])
    }

    private func liveReport(verifier: ForecastVerifier?, history: ForecastHistory,
                            clock: TestClock) async throws -> WeatherReport {
        let service = WeatherService(client: MockHTTPClient(),
                                     cache: ResponseCache(directory: nil, now: { clock.now }),
                                     verifier: verifier, history: history, now: { clock.now })
        return try await service.report(for: nyc)
    }

    private func trainingRows(_ dir: URL) throws -> [TrainingRow] {
        let url = dir.appendingPathComponent("benchmark/training.jsonl")
        let text = try String(contentsOf: url, encoding: .utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return text.split(separator: "\n").compactMap { line in
            try? decoder.decode(TrainingRow.self, from: Data(line.utf8))
        }
    }

    private func scratch(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("review17-c-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
