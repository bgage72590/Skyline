import Foundation
import XCTest
@testable import SkylineCore

/// The lift writes a light amount onto an hour with a high chance and an empty one. It was kept on
/// everywhere because those hours were "wet" 43% of the time. A gauge registered rain in 19% of them. So a
/// city's own gauge now decides, lead by lead, and the replay grades amounts against the gauge too.
final class RainAmountLiftGateTests: XCTestCase {
    private let start = SyntheticReply.midnight

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: RainLearning.Switch.calibrationDefaultsKey)
        super.tearDown()
    }

    // MARK: What the gauge measured

    func testMeasuredRainIsAHundredthOfAnInchOnTheGauge() {
        XCTAssertEqual(RainAmountAgreement.hitMM, 0.254)
        XCTAssertEqual(RainAmountAgreement.measured(ObservedHour(wet: true, p: 0.254)), true)
        XCTAssertEqual(RainAmountAgreement.measured(ObservedHour(wet: true, p: 3)), true)
        XCTAssertEqual(RainAmountAgreement.measured(ObservedHour(wet: nil, p: 0.6)), true, "an amount needs no label")
        // Drizzle and a trace are wet hours that a gauge doesn't register.
        XCTAssertEqual(RainAmountAgreement.measured(ObservedHour(wet: true, p: 0.2539)), false)
        XCTAssertEqual(RainAmountAgreement.measured(ObservedHour(wet: true, p: 0)), false)
        XCTAssertEqual(RainAmountAgreement.measured(ObservedHour(wet: true)), false, "wet by the weather report, nothing in the gauge")
        XCTAssertEqual(RainAmountAgreement.measured(ObservedHour(wet: false)), false)
        XCTAssertNil(RainAmountAgreement.measured(ObservedHour(t: 12)), "no word on rain either way")
    }

    func testCandidateIsAHighChanceBesideAnEmptyAmount() throws {
        XCTAssertTrue(RainAmountAgreement.isCandidate(amount: 0, chancePercent: 45))
        XCTAssertTrue(RainAmountAgreement.isCandidate(amount: nil, chancePercent: 80))
        XCTAssertTrue(RainAmountAgreement.isCandidate(amount: 0.049, chancePercent: 100))
        XCTAssertFalse(RainAmountAgreement.isCandidate(amount: 0, chancePercent: 44.9))
        XCTAssertFalse(RainAmountAgreement.isCandidate(amount: 0.05, chancePercent: 90))
        XCTAssertFalse(RainAmountAgreement.isCandidate(amount: 2, chancePercent: 90))
        XCTAssertFalse(RainAmountAgreement.isCandidate(amount: 0, chancePercent: nil))
        XCTAssertFalse(RainAmountAgreement.isCandidate(amount: 0, chancePercent: .nan))
        XCTAssertFalse(RainAmountAgreement.isCandidate(amount: .nan, chancePercent: 90))

        // The lift itself is what it was: a candidate comes out light rain, anything else as it went in.
        XCTAssertEqual(RainAmountAgreement.adjusted(amount: 0, chancePercent: 45), RainAmountAgreement.floorMM)
        XCTAssertEqual(RainAmountAgreement.adjusted(amount: nil, chancePercent: 100), RainAmountAgreement.capMM)
        XCTAssertEqual(try XCTUnwrap(RainAmountAgreement.adjusted(amount: 0.01, chancePercent: 72.5)), 0.7, accuracy: 1e-12)
        XCTAssertEqual(RainAmountAgreement.adjusted(amount: 0, chancePercent: 44), 0)
        XCTAssertEqual(RainAmountAgreement.adjusted(amount: 0.2, chancePercent: 90), 0.2)
        XCTAssertNil(RainAmountAgreement.adjusted(amount: nil, chancePercent: 20))
    }

    // MARK: A city's record, lead by lead

    /// `count` checked forecasts `lead` hours ahead with the blend's chance and amount as given.
    private func stored(_ count: Int, lead: Double, chance: Double?, amount: Double? = 0, from offset: Int = 0,
                        observed: (Int) -> ObservedHour) -> [VerifiedRecord] {
        (0..<count).map { i in
            let valid = start.addingTimeInterval(Double(offset + i) * 3600)
            let record = ForecastRecord(loc: "61.2200,-149.9000", issued: valid.addingTimeInterval(-lead * 3600), valid: valid,
                                        f: [VerificationSource.blend.rawValue: SourceValues(pop: chance, p: amount)])
            return VerifiedRecord(record, observed(i))
        }
    }

    func testTalliesCountCandidateHoursAgainstTheGaugeByLead() {
        var records: [VerifiedRecord] = []
        // Next 6 hours: 12 candidates, every third one measured.
        records += stored(12, lead: 2, chance: 60) { ObservedHour(wet: true, p: $0 % 3 == 0 ? 0.8 : nil) }
        // 6 to 24 hours: 8 candidates, wet by the label every time and never in the gauge.
        records += stored(8, lead: 12, chance: 90, amount: nil, from: 100) { _ in ObservedHour(wet: true, p: 0.1) }
        // Day 2: 5 candidates and 4 hours the station said nothing about.
        records += stored(5, lead: 30, chance: 50, from: 200) { _ in ObservedHour(wet: false) }
        records += stored(4, lead: 30, chance: 50, from: 300) { _ in ObservedHour(t: 10) }
        // Not candidates: a low chance, and an amount already there.
        records += stored(6, lead: 2, chance: 30, from: 400) { _ in ObservedHour(wet: true, p: 2) }
        records += stored(6, lead: 60, chance: 80, amount: 0.3, from: 500) { _ in ObservedHour(wet: true, p: 2) }
        records += stored(3, lead: 60, chance: nil, from: 600) { _ in ObservedHour(wet: true, p: 2) }

        let tallies = RainAmountAgreement.tallies(records)
        XCTAssertEqual(tallies, [
            .h0to6: RainAmountAgreement.Tally(n: 12, measured: 4),
            .h6to24: RainAmountAgreement.Tally(n: 8, measured: 0),
            .day2: RainAmountAgreement.Tally(n: 5, measured: 0),
        ])
        XCTAssertNil(tallies[.day3plus])
        XCTAssertEqual(RainAmountAgreement.tallies([]), [:])
    }

    /// The stored chance is the blend's own. The lift goes by the calibrated one, so the count does too.
    func testTalliesGoByTheChanceTheRowShows() {
        let records = stored(10, lead: 16, chance: 30) { _ in ObservedHour(wet: false) }
            + stored(10, lead: 16, chance: 60, from: 100) { _ in ObservedHour(wet: true, p: 1) }
        XCTAssertEqual(RainAmountAgreement.tallies(records), [.h6to24: RainAmountAgreement.Tally(n: 10, measured: 10)])

        // A city whose chances are raised: 30% shows as 55%, and those hours are lifted too.
        let raising = PopCurve(a: 1.05, b: 1)
        XCTAssertGreaterThanOrEqual(PopCalibration.apply(30, curve: raising, leadHours: 16), RainAmountAgreement.minChance)
        XCTAssertEqual(RainAmountAgreement.tallies(records, calibration: raising),
                       [.h6to24: RainAmountAgreement.Tally(n: 20, measured: 10)])

        // A city whose chances are lowered: 60% shows as 34%, and nothing is lifted.
        let lowering = PopCurve(a: -1.05, b: 1)
        XCTAssertLessThan(PopCalibration.apply(60, curve: lowering, leadHours: 16), RainAmountAgreement.minChance)
        XCTAssertEqual(RainAmountAgreement.tallies(records, calibration: lowering), [:])
        XCTAssertEqual(RainAmountAgreement.tallies(records, calibration: .identity), RainAmountAgreement.tallies(records))
    }

    func testALeadIsSuppressedOnlyOnARecordAndOnlyWhenRainWasRarelyMeasured() {
        XCTAssertEqual(RainAmountAgreement.minSamples, 20)
        XCTAssertEqual(RainAmountAgreement.minMeasuredRate, 0.25)
        XCTAssertFalse(RainAmountAgreement.suppressed(samples: 0, measured: 0))
        XCTAssertFalse(RainAmountAgreement.suppressed(samples: 19, measured: 0), "a thin record keeps the lift")
        XCTAssertTrue(RainAmountAgreement.suppressed(samples: 20, measured: 0))
        XCTAssertTrue(RainAmountAgreement.suppressed(samples: 20, measured: 4))
        XCTAssertFalse(RainAmountAgreement.suppressed(samples: 20, measured: 5), "a quarter measured keeps it")
        XCTAssertFalse(RainAmountAgreement.suppressed(samples: 200, measured: 120))
        // The old gate asked for 40% by the wet-hour label. 30% in the gauge is rain often enough.
        XCTAssertFalse(RainAmountAgreement.suppressed(samples: 100, measured: 30))

        let leads = RainAmountAgreement.suppressedLeads([
            .h0to6: RainAmountAgreement.Tally(n: 60, measured: 30),
            .h6to24: RainAmountAgreement.Tally(n: 60, measured: 14),
            .day2: RainAmountAgreement.Tally(n: 12, measured: 0),
            .day3plus: RainAmountAgreement.Tally(n: 400, measured: 20),
        ])
        XCTAssertEqual(leads, [.h6to24, .day3plus])
        XCTAssertEqual(RainAmountAgreement.suppressedLeads([:]), [])
    }

    func testOnlyTheSuppressedLeadsKeepTheirEmptyAmounts() throws {
        // An hour for each lead bucket, each a candidate, and one the lift never touches.
        let leads: [Double] = [1, 5.5, 6, 23, 24, 47, 48, 200]
        func hours() -> [HourlyForecast] {
            leads.map { HourlyForecast(time: start.addingTimeInterval($0 * 3600), temperature: 10, precipitationProbability: 70,
                                       precipitation: 0, weatherCode: 61, isDay: true) }
                + [HourlyForecast(time: start.addingTimeInterval(12 * 3600), temperature: 10, precipitationProbability: 20,
                                  precipitation: 0, weatherCode: 3, isDay: true)]
        }
        func lifted(_ suppress: Set<LeadBucket>) -> [Bool] {
            var out = hours()
            RainAmountAgreement.apply(hourly: &out, issued: start, suppress: suppress)
            return out.map { ($0.precipitation ?? 0) >= RainAmountAgreement.floorMM }
        }
        XCTAssertEqual(lifted([]), [true, true, true, true, true, true, true, true, false])
        XCTAssertEqual(lifted([.h0to6]), [false, false, true, true, true, true, true, true, false])
        XCTAssertEqual(lifted([.h6to24, .day3plus]), [true, true, false, false, true, true, false, false, false])
        XCTAssertEqual(lifted([.day2]), [true, true, true, true, false, false, true, true, false])
        XCTAssertEqual(lifted(Set(LeadBucket.allCases)), Array(repeating: false, count: 9))

        // The lifted amount is the same light rain as ever, and nothing but the amount moves.
        var out = hours()
        RainAmountAgreement.apply(hourly: &out, issued: start, suppress: [.day2])
        XCTAssertEqual(try XCTUnwrap(out[0].precipitation), 0.4 + (70.0 - 45) / 55 * 0.6, accuracy: 1e-12)
        var expected = hours()
        for i in expected.indices { expected[i].precipitation = out[i].precipitation }
        XCTAssertEqual(out, expected)
    }

    // MARK: Saved with the city's calibration

    func testEntryCarriesTheTalliesAndOldFilesHaveNone() throws {
        let entry = PopCalibration.Entry(loc: "61.2200,-149.9000", appliedOn: "2026-10-11", lift: [
            .h6to24: RainAmountAgreement.Tally(n: 40, measured: 3),
            .day2: RainAmountAgreement.Tally(n: 25, measured: 20),
        ])
        XCTAssertEqual(entry.liftSuppressedLeads, [.h6to24])
        var file = PopCalibrationFile()
        file.upsert(entry)
        let loaded = PopCalibrationFile.load(data: try XCTUnwrap(file.encoded()))
        XCTAssertFalse(loaded.readOnly)
        XCTAssertEqual(loaded.file.entry(for: "61.2200,-149.9000"), entry)
        XCTAssertEqual(loaded.file.entry(for: "61.2200,-149.9000")?.liftSuppressedLeads, [.h6to24])

        // A file from before the tallies: no lead is suppressed. A lead name this build doesn't know is passed over.
        let old = Data(#"{"version":1,"log":[],"entries":[{"loc":"x","a":0.1,"b":0.9,"appliedOn":"2026-10-01","phase":"on","heldOutDays":9,"trainWetHours":40,"trainPairs":400}]}"#.utf8)
        XCTAssertEqual(PopCalibrationFile.load(data: old).file.entry(for: "x")?.liftSuppressedLeads, [])
        let newer = Data(#"{"version":1,"log":[],"entries":[{"loc":"x","a":0,"b":1,"appliedOn":"2026-10-01","phase":"collecting","heldOutDays":0,"trainWetHours":0,"trainPairs":0,"lift":{"week2":{"n":90,"measured":0},"day3+":{"n":90,"measured":1}}}]}"#.utf8)
        XCTAssertEqual(PopCalibrationFile.load(data: newer).file.entry(for: "x")?.liftSuppressedLeads, [.day3plus])
    }

    func testVerifierCountsTheCitysRecordAndServesTheSuppressedLeads() async throws {
        let key = "61.2200,-149.9000"
        let dir = try makeDir()
        let now = start.addingTimeInterval(12 * 86400)
        let verifier = ForecastVerifier(directory: dir, client: SyntheticOpenMeteoHTTP(SyntheticReply(hours: 1, at: RainTestPlace.anchorage).response),
                                        now: { now })
        let unloaded = await verifier.rainLiftSuppressionIfLoaded(key)
        XCTAssertEqual(unloaded, [], "nothing is read from disk to answer this")
        // Day 2 has 30 candidate hours that never measured rain. The next six hours have 30 that mostly did.
        // Six to 24 hours has too few to say.
        let history = stored(30, lead: 30, chance: 70) { _ in ObservedHour(wet: true) }
            + stored(30, lead: 3, chance: 70, from: 100) { ObservedHour(wet: true, p: $0 % 2 == 0 ? 1.2 : 0) }
            + stored(10, lead: 12, chance: 70, from: 200) { _ in ObservedHour(wet: false) }
        await verifier.testingSeedVerified(history)
        await verifier.refreshPopCalibration(key, timeZoneIdentifier: "America/Anchorage")

        let saved = try XCTUnwrap(PopCalibrationFile.load(from: dir).file.entry(for: key))
        XCTAssertEqual(saved.phase, .collecting, "the gate does not wait for the calibration to turn on")
        XCTAssertEqual(saved.lift, ["day2": RainAmountAgreement.Tally(n: 30, measured: 0),
                                    "0-6h": RainAmountAgreement.Tally(n: 30, measured: 15),
                                    "6-24h": RainAmountAgreement.Tally(n: 10, measured: 0)])
        let leads = await verifier.rainLiftSuppressionIfLoaded(key)
        XCTAssertEqual(leads, [.day2])
        let elsewhere = await verifier.rainLiftSuppressionIfLoaded("64.8400,-147.7200")
        XCTAssertEqual(elsewhere, [])

        UserDefaults.standard.set("NO", forKey: RainLearning.Switch.calibrationDefaultsKey)
        let switchedOff = await verifier.rainLiftSuppressionIfLoaded(key)
        XCTAssertEqual(switchedOff, [], "the hidden switch brings the plain lift back")
    }

    // MARK: The forecast path

    /// A 70% chance over an empty amount in every hour of three days, for a city whose day-2 hours rarely measure.
    func testTheForecastLiftsEveryLeadButTheSuppressedOne() async throws {
        let place = WeatherLocation(name: "Anchorage", region: "Alaska", country: "United States",
                                    coordinate: RainTestPlace.anchorage, countryCode: "US")
        let key = VerificationKey.key(for: place)
        let now = start
        var built = SyntheticReply(start: now, hours: 72, at: RainTestPlace.anchorage)
        built.add(.bestMatch, chance: Array(repeating: 70, count: 72), amount: Array(repeating: 0, count: 72),
                  code: Array(repeating: 61, count: 72))
        built.add(.gfs, temperature: 11, chance: Array(repeating: 70, count: 72), amount: Array(repeating: 0, count: 72))
        built.addDays(3, models: [.bestMatch, .gfs])
        built.current = OpenMeteoResponse.Current(time: now.timeIntervalSince1970, temperature_2m: 12)
        let reply = built.response
        let light = 0.4 + (70.0 - 45) / 55 * 0.6

        /// Whether each lead's hours all came out lifted (true), all left empty (false), or a mix (nil).
        func lifted(_ lift: [LeadBucket: RainAmountAgreement.Tally]) async throws -> [LeadBucket: Bool?] {
            let dir = try makeDir()
            var file = PopCalibrationFile()
            file.upsert(PopCalibration.Entry(loc: key, appliedOn: "2026-10-11", lift: lift))
            file.save(to: dir, readOnly: false)
            let client = SyntheticOpenMeteoHTTP(reply)
            let verifier = ForecastVerifier(directory: dir, client: client, now: { now })
            let service = WeatherService(client: client, cache: ResponseCache(directory: nil, now: { now }),
                                         verifier: verifier, now: { now })
            let report = try await service.report(for: place)
            var seen: [LeadBucket: Set<Bool?>] = [:]
            for hour in report.hourly where hour.time > now {
                XCTAssertEqual(try XCTUnwrap(hour.precipitationProbability), 70, accuracy: 1e-9)
                let amount = try XCTUnwrap(hour.precipitation)
                let state: Bool? = abs(amount - light) < 1e-9 ? true : (amount == 0 ? false : nil)
                seen[LeadBucket(leadHours: hour.time.timeIntervalSince(now) / 3600), default: []].insert(state)
            }
            return seen.mapValues { $0.count == 1 ? $0.first! : nil }
        }
        let plain = try await lifted([:])
        XCTAssertEqual(plain, [.h0to6: true, .h6to24: true, .day2: true, .day3plus: true])
        let gated = try await lifted([.day2: RainAmountAgreement.Tally(n: 40, measured: 2),
                                      .h6to24: RainAmountAgreement.Tally(n: 40, measured: 30)])
        XCTAssertEqual(gated, [.h0to6: true, .h6to24: true, .day2: false, .day3plus: true])
    }

    // MARK: The replay

    func testAmountScoreCountsAgainstTheHitLine() throws {
        var score = ForecastReplay.AmountScore()
        XCTAssertNil(score.pod)
        XCTAssertNil(score.far)
        XCTAssertNil(score.csi)
        XCTAssertNil(score.ets)
        for _ in 0..<6 { score.add(forecastMM: 0.254, measured: true) }
        for _ in 0..<2 { score.add(forecastMM: 0.25, measured: true) }
        for _ in 0..<4 { score.add(forecastMM: 5, measured: false) }
        for _ in 0..<28 { score.add(forecastMM: 0, measured: false) }
        XCTAssertEqual([score.hits, score.misses, score.falseAlarms, score.quiet], [6, 2, 4, 28])
        XCTAssertEqual(score.scored, 40)
        XCTAssertEqual(try XCTUnwrap(score.pod), 0.75, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(score.far), 0.4, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(score.csi), 0.5, accuracy: 1e-12)
        // By chance 8 × 10 / 40 = 2 hits: (6 − 2) / (12 − 2).
        XCTAssertEqual(try XCTUnwrap(score.ets), 0.4, accuracy: 1e-12)
    }

    /// One model's amount, called or not, over each kind of hour a station reports.
    func testReplayGradesAmountsOnTheGaugeNotTheLabel() {
        let kinds: [(observed: ObservedHour, measured: Bool?)] = [
            (ObservedHour(wet: true, p: 0.5), true),
            (ObservedHour(wet: true), false),          // wet by the weather report, nothing in the gauge
            (ObservedHour(wet: true, p: 0.1), false),  // a trace
            (ObservedHour(wet: false), false),
            (ObservedHour(wet: nil, p: 0.6), true),    // an amount and no label
            (ObservedHour(t: 10), nil),                // no word on rain: not graded
        ]
        var records: [VerifiedRecord] = []
        var expected = ForecastReplay.AmountScore()
        for i in 0..<60 {
            let kind = kinds[i % kinds.count]
            let amount = (i / kinds.count) % 2 == 0 ? 1.0 : 0.0
            let valid = start.addingTimeInterval(Double(i + 1) * 3600)
            let record = ForecastRecord(loc: "61.2200,-149.9000", issued: valid.addingTimeInterval(-3600), valid: valid,
                                        f: [VerificationSource.ecmwf.rawValue: SourceValues(pop: 10, p: amount)])
            records.append(VerifiedRecord(record, kind.observed))
            if let measured = kind.measured { expected.add(forecastMM: amount, measured: measured) }
        }
        XCTAssertEqual([expected.hits, expected.misses, expected.falseAlarms, expected.quiet], [10, 10, 15, 15])
        let summary = ForecastReplay.evaluate(records)
        XCTAssertEqual(summary.newAmount, expected)
        XCTAssertEqual(summary.oldAmount, expected)
        // Graded on the label, the 15 called hours that were only "wet" would have been hits.
        XCTAssertEqual(summary.rainPairs, 40, "the chance is still graded on the label, where there is one")
    }

    /// Hours with an 80% chance and an empty amount. An hour ahead the gauge agrees every time. A day and
    /// more ahead it never does, though the hours are "wet".
    private func liftHistory() -> [VerifiedRecord] {
        func row(valid hour: Int, lead: Double, observed: ObservedHour) -> VerifiedRecord {
            let valid = start.addingTimeInterval(Double(hour) * 3600)
            let values = SourceValues(pop: 80, p: 0)
            let record = ForecastRecord(loc: "61.2200,-149.9000", issued: valid.addingTimeInterval(-lead * 3600), valid: valid,
                                        f: [VerificationSource.ecmwf.rawValue: values, VerificationSource.gfs.rawValue: values])
            return VerifiedRecord(record, observed)
        }
        // Even hours an hour ahead, odd hours 31 hours ahead: no hour is forecast twice.
        let near = (1...60).map { row(valid: 2 * $0, lead: 1, observed: ObservedHour(wet: true, p: 0.5)) }
        let far = (0..<60).map { row(valid: 2 * $0 + 31, lead: 31, observed: ObservedHour(wet: true)) }
        return near + far
    }

    func testReplayStopsLiftingALeadThatRarelyMeasures() throws {
        let records = liftHistory()
        // Neither policy's raw amount calls rain: the old one misses the 60 measured hours and is quiet on the rest.
        var raw = ForecastReplay.AmountScore()
        raw.misses = 60
        raw.quiet = 60
        let never = ForecastReplay.evaluate(records, options: ForecastReplay.Options(rainMinMeasuredRate: -1))
        XCTAssertEqual(never.oldAmount, raw)
        XCTAssertEqual(never.newAmount, raw)

        // Always lifting gets the 60 near hours and puts rain on all 60 far ones.
        var always = ForecastReplay.AmountScore()
        always.hits = 60
        always.falseAlarms = 60
        XCTAssertEqual(ForecastReplay.evaluate(records, options: ForecastReplay.Options(rainMinMeasuredRate: 0)).newAmount, always)

        // The gate: a far hour is lifted until 20 earlier ones have been checked, and the 35th is the last
        // issued before that. The near lead goes on lifting: each lead has its own count.
        var gated = ForecastReplay.AmountScore()
        gated.hits = 60
        gated.falseAlarms = 35
        gated.quiet = 25
        let live = ForecastReplay.evaluate(records)
        XCTAssertEqual(ForecastReplay.Options().rainMinMeasuredRate, RainAmountAgreement.minMeasuredRate)
        XCTAssertEqual(live.newAmount, gated)
        XCTAssertEqual(live.oldAmount, raw, "the old policy never lifted")
        XCTAssertGreaterThan(try XCTUnwrap(live.newAmount.csi), try XCTUnwrap(always.csi))
    }

    func testReplayKeepsLiftingALeadThatMeasuresOftenEnough() {
        // The far hours measure rain one time in three: over the quarter that keeps the lift.
        let records = liftHistory().enumerated().map { index, record -> VerifiedRecord in
            var record = record
            if record.r.leadHours > 6, index % 3 == 0 { record.o.p = 0.9 }
            return record
        }
        let live = ForecastReplay.evaluate(records)
        XCTAssertEqual(live.newAmount.hits, 80)
        XCTAssertEqual(live.newAmount.falseAlarms, 40)
        XCTAssertEqual(live.newAmount.quiet, 0)
        XCTAssertEqual(live.newAmount.misses, 0)
    }

    // MARK: Fixtures

    private func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rain-lift-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
