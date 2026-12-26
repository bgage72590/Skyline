import XCTest
@testable import SkylineCore

final class ForecastLearningTests: XCTestCase {
    func testSignGuardZerosAnAmplifyingOffsetOnTheSameDay() {
        let amplifying = BiasCorrection.rateLimited(previous: 1, targetC: 1, sameLocalDay: true,
                                                    forceZero: false, recentBiasC: 0.8, recentPairs: 16)
        XCTAssertEqual(amplifying, 0, "a warm offset on an already-warm week goes to zero immediately")
        let helping = BiasCorrection.rateLimited(previous: 1, targetC: 0.6, sameLocalDay: true,
                                                 forceZero: false, recentBiasC: -0.8, recentPairs: 16)
        XCTAssertEqual(helping, 1, accuracy: 1e-12, "opposite signs mean the correction is still helping")
        let thin = BiasCorrection.rateLimited(previous: 1, targetC: 1, sameLocalDay: true,
                                              forceZero: false, recentBiasC: 0.8, recentPairs: 15)
        XCTAssertEqual(thin, 1, accuracy: 1e-12, "15 pairs stay under the hourly gate")
        let quiet = BiasCorrection.rateLimited(previous: 1, targetC: 1, sameLocalDay: false,
                                               forceZero: false, recentBiasC: 0.2, recentPairs: 40)
        XCTAssertEqual(quiet, 1, accuracy: 1e-12, "a 0.2 °C recent bias is under the 0.35 °C floor")
        XCTAssertTrue(BiasCorrection.amplifies(offset: 1, recentBias: 0.8))
        XCTAssertFalse(BiasCorrection.amplifies(offset: 1, recentBias: -0.8))
        XCTAssertEqual(BiasCorrection.fastHalfLifeDays, 4, accuracy: 1e-9)
        XCTAssertEqual(BiasCorrection.halfLifeDays, 14, accuracy: 1e-9, "the old default stays for existing callers")
    }

    func testFastHalfLifeFollowsTheLatestRegime() {
        let day0 = Date(timeIntervalSince1970: 1_700_000_000)
        var rows: [TrainingRow] = []
        for day in 0..<10 {
            let when = day0.addingTimeInterval(Double(day) * 86400)
            let error = day < 9 ? -1.0 : 2.0
            rows.append(TrainingRow(loc: "city", localDay: when, target: .h0to6,
                                    sumE: error * 24, n: 24, distinct: 24))
        }
        let asOf = day0.addingTimeInterval(10 * 86400)
        let slow = BiasCorrection.estimate(rows: rows, asOf: asOf, halfLifeDays: BiasCorrection.halfLifeDays).targetC
        let fast = BiasCorrection.estimate(rows: rows, asOf: asOf, halfLifeDays: BiasCorrection.fastHalfLifeDays).targetC
        XCTAssertGreaterThan(fast, slow, "4 days weighs the warm day more than 14 days")
        XCTAssertLessThan(fast, 0, "nine cold days still keep the estimate negative")
    }

    func testRainAmountAgreesWithAHighChanceAndLeavesTheRestAlone() {
        let lifted = try! XCTUnwrap(RainAmountAgreement.adjusted(amount: 0, chancePercent: 80))
        XCTAssertGreaterThanOrEqual(lifted, RainAmountAgreement.hitMM)
        XCTAssertLessThanOrEqual(lifted, RainAmountAgreement.capMM)
        XCTAssertEqual(RainAmountAgreement.adjusted(amount: 0, chancePercent: 20), 0)
        XCTAssertNil(RainAmountAgreement.adjusted(amount: nil, chancePercent: 10))
        XCTAssertEqual(RainAmountAgreement.adjusted(amount: 3, chancePercent: 90), 3)
        XCTAssertEqual(RainAmountAgreement.adjusted(amount: 0.1, chancePercent: 44), 0.1)
        XCTAssertEqual(RainAmountAgreement.adjusted(amount: 0.1, chancePercent: 90), 0.1,
                       "a real trace stays put so it is not pushed across the hit line")
        let barely = try! XCTUnwrap(RainAmountAgreement.adjusted(amount: nil, chancePercent: 45))
        XCTAssertGreaterThanOrEqual(barely, RainAmountAgreement.floorMM)
    }

    func testTimeOfDayOffsetFallsBackWhenTheBlockIsMissing() {
        let zone = TimeZone(secondsFromGMT: 0)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        // 9 PM is the middle of the evening block, where its offset holds in full. `TimeOfDayOffsetTests` covers
        // the hours between two middles.
        let evening = calendar.date(from: DateComponents(year: 2026, month: 1, day: 6, hour: 21))!
        let offsets: [CorrectionTarget: Double] = [.h0to6: 0.4]
        let plain = BiasCorrection.displayedHourlyOffset(leadHours: 2, valid: evening, timeZone: zone, offsets: offsets)
        XCTAssertEqual(plain, BiasCorrection.hourlyOffset(leadHours: 2, offsets: offsets), accuracy: 1e-12)
        let withBlock = BiasCorrection.displayedHourlyOffset(
            leadHours: 2, valid: evening, timeZone: zone, offsets: offsets, tod: [.h0to6: [18: 1.0]])
        XCTAssertEqual(withBlock, 1.0, accuracy: 1e-12, "the block replaces the flat 0.4 °C lead offset")
        let otherBlock = BiasCorrection.displayedHourlyOffset(
            leadHours: 2, valid: evening, timeZone: zone, offsets: offsets, tod: [.h0to6: [6: 1.0]])
        XCTAssertEqual(otherBlock, plain, accuracy: 1e-12, "a different block leaves this hour on the lead offset")
        XCTAssertEqual(BiasCorrection.localHourBlock(evening, timeZone: zone), 18)
        XCTAssertEqual(BiasCorrection.todMinDays, 4)
        XCTAssertEqual(BiasCorrection.todMinPairs, 40)
    }

    func testRainWeightsIncludeHRRRAndRRFSGraduatesAfterSevenDays() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func records(rrfsDays: Int) -> [VerifiedRecord] {
            var out: [VerifiedRecord] = []
            for day in 0..<8 {
                for hour in 0..<6 {
                    let valid = start.addingTimeInterval(Double(day) * 86400 + Double(hour) * 3600)
                    let wet = hour % 2 == 0
                    var values: [VerificationSource: SourceValues] = [
                        .ecmwf: SourceValues(t: 10.2, p: wet ? 1 : 0),
                        .gfs: SourceValues(t: 14, p: wet ? 0 : 1),
                        .hrrr: SourceValues(t: 12, p: wet ? 1 : 0),
                    ]
                    if day < rrfsDays {
                        values[.rrfs] = SourceValues(t: 10.05, p: wet ? 1 : 0)
                    }
                    let forecast = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) })
                    out.append(VerifiedRecord(
                        ForecastRecord(loc: "40.0000,-75.2000", issued: valid.addingTimeInterval(-3 * 3600),
                                       valid: valid, f: forecast),
                        // Rain amount is scored against the measured amount, so the station reports one.
                        ObservedHour(t: 10, wet: wet, p: wet ? 1 : 0)))
                }
            }
            return out
        }
        var config = AdaptiveWeighting.Config()
        config.kinds = [.temperature, .rain]
        config.rrfsMinDays = AdaptiveWeighting.rrfsGraduateDays
        let early = AccuracyScorer.score(records(rrfsDays: 3), now: start.addingTimeInterval(20 * 86400), halfLifeDays: 0)
        let held = AdaptiveWeighting.weights(from: early, config: config)
        XCTAssertEqual(held.multiplier(.temperature, .rrfs, leadHours: 3), 1, "three days keeps the fixed RRFS weight")
        XCTAssertGreaterThan(held.multiplier(.temperature, .ecmwf, leadHours: 3),
                             held.multiplier(.temperature, .gfs, leadHours: 3))
        XCTAssertGreaterThan(held.multiplier(.rain, .hrrr, leadHours: 3),
                             held.multiplier(.rain, .gfs, leadHours: 3), "HRRR rain amount is learned")
        let later = AccuracyScorer.score(records(rrfsDays: 8), now: start.addingTimeInterval(20 * 86400), halfLifeDays: 0)
        let graduated = AdaptiveWeighting.weights(from: later, config: config)
        XCTAssertGreaterThan(graduated.multiplier(.temperature, .rrfs, leadHours: 3), 1)
        XCTAssertGreaterThan(graduated.multiplier(.rain, .rrfs, leadHours: 3),
                             graduated.multiplier(.rain, .gfs, leadHours: 3))
        XCTAssertEqual(AdaptiveWeighting.weightHalfLifeDays, 6, accuracy: 1e-9)
        XCTAssertEqual(AdaptiveWeighting.rrfsGraduateDays, 7, accuracy: 1e-9)
    }

    func testLearnedFilesDecodeWithoutTheNewFields() throws {
        let row = TrainingRow(loc: "40.0,-75.2", localDay: Date(timeIntervalSince1970: 1_700_000_000),
                              target: .h0to6, sumE: 1, n: 4, distinct: 4)
        XCTAssertFalse(row.key.contains("|b"))
        let blocked = TrainingRow(loc: row.loc, localDay: row.localDay, target: row.target,
                                  sumE: 1, n: 1, distinct: 1, hourBlock: 6)
        XCTAssertTrue(blocked.key.hasSuffix("|b6"))
        let encoded = try JSONEncoder().encode(row)
        let decoded = try JSONDecoder().decode(TrainingRow.self, from: encoded)
        XCTAssertNil(decoded.hourBlock)
        let legacy = #"{"loc":"40.0,-75.2","localDay":1700000000,"target":"0-6h","sumE":1,"n":4,"distinct":4}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let oldRow = try decoder.decode(TrainingRow.self, from: Data(legacy.utf8))
        XCTAssertNil(oldRow.hourBlock)
        XCTAssertEqual(oldRow.n, 4)

        let entry = CorrectionEntry(loc: "40.0,-75.2", target: .h0to6, appliedC: 0.2, targetC: 0.4, n: 3)
        let entryData = try JSONEncoder().encode(entry)
        let entryObject = try XCTUnwrap(JSONSerialization.jsonObject(with: entryData) as? [String: Any])
        XCTAssertNil(entryObject["todAppliedC"], "a nil time-of-day map is omitted, so old writers stay stable")
        let oldEntry = #"{"loc":"40.0,-75.2","target":"0-6h","appliedC":0.2,"targetC":0.4,"autoOff":false,"n":3}"#
        let decodedEntry = try JSONDecoder().decode(CorrectionEntry.self, from: Data(oldEntry.utf8))
        XCTAssertNil(decodedEntry.todAppliedC)
        XCTAssertEqual(decodedEntry.appliedC, 0.2, accuracy: 1e-12)

        let store = AppliedTemperatureWeightStore(locations: [
            "40.0,-75.2": .init(localDay: "2026-01-06", multipliers: [.h0to6: [.ecmwf: 1.2]]),
        ])
        let storeData = try JSONEncoder().encode(store)
        let storeObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storeData) as? [String: Any])
        let locations = try XCTUnwrap(storeObject["locations"] as? [String: [String: Any]])
        XCTAssertNil(locations["40.0,-75.2"]?["rainMultipliers"])
        let roundTrip = try JSONDecoder().decode(AppliedTemperatureWeightStore.self, from: storeData)
        XCTAssertNil(roundTrip.locations["40.0,-75.2"]?.rainMultipliers)
        XCTAssertEqual(roundTrip.locations["40.0,-75.2"]?.multipliers[.h0to6]?[.ecmwf] ?? 0, 1.2, accuracy: 1e-12)
    }

    func testHistoricalRRFSHostIsSeparateAndMergeStaysShortLead() throws {
        let coordinate = Coordinate(latitude: 40.0, longitude: -75.2)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let url = try XCTUnwrap(RRFSBackfill.historicalURL(coordinate: coordinate, start: start,
                                                          end: start.addingTimeInterval(86400)))
        XCTAssertEqual(url.host, RRFSBackfillHosts.historical)
        XCTAssertTrue(RRFSBackfillHosts.allows(url))
        XCTAssertFalse(RRFSBackfillHosts.allows(URL(string: "https://previous-runs-api.open-meteo.com/v1/forecast")!))
        XCTAssertFalse(RRFSBackfillHosts.allows(URL(string: "https://api.open-meteo.com/v1/forecast")!))
        XCTAssertFalse(RRFSBackfill.automaticallyFetch, "the test process does not fetch")

        let body = #"{"hourly":{"time":[1700000000,1700003600],"temperature_2m":[5.5,null],"precipitation":[0.1,0.4]}}"#
        let points = RRFSBackfill.parse(Data(body.utf8))
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].t ?? -1, 5.5, accuracy: 1e-9)
        XCTAssertNil(points[1].t)
        XCTAssertEqual(points[1].p ?? -1, 0.4, accuracy: 1e-9)

        let valid = Date(timeIntervalSince1970: 1_700_000_000)
        func record(lead: TimeInterval, rrfs: Double?) -> VerifiedRecord {
            var forecast: [String: SourceValues] = ["gfs_seamless": SourceValues(t: 1)]
            if let rrfs { forecast["ncep_rrfs_conus"] = SourceValues(t: rrfs) }
            return VerifiedRecord(ForecastRecord(loc: "40.0,-75.2", issued: valid.addingTimeInterval(-lead),
                                                 valid: valid, f: forecast), ObservedHour(t: 2))
        }
        let merged = RRFSBackfill.merge(
            [record(lead: 2 * 3600, rrfs: nil), record(lead: 24 * 3600, rrfs: nil), record(lead: 2 * 3600, rrfs: 9)],
            points: [RRFSBackfillPoint(valid: valid, t: 4, p: 0.2)])
        XCTAssertEqual(merged[0].r.values(.rrfs)?.t ?? -1, 4, accuracy: 1e-9)
        XCTAssertNil(merged[1].r.values(.rrfs)?.t, "a day-2 row is not a historical short-lead sample")
        XCTAssertEqual(merged[2].r.values(.rrfs)?.t ?? -1, 9, accuracy: 1e-9, "an existing RRFS value stays")
    }

    func testReplayDoesNotLearnFromTheForecastItIsScoring() {
        let valid = Date(timeIntervalSince1970: 1_700_000_000)
        let record = VerifiedRecord(
            ForecastRecord(loc: "40.0000,-75.2000", issued: valid.addingTimeInterval(-2 * 3600), valid: valid, f: [
                "nws": SourceValues(t: 10, pop: 80),
                "ecmwf_ifs025": SourceValues(t: 10, pop: 80, p: 0),
                "gfs_seamless": SourceValues(t: 10, pop: 80, p: 0),
                "icon_seamless": SourceValues(t: 10, pop: 80, p: 0),
                "best_match": SourceValues(t: 10, pop: 80, p: 0),
            ]),
            ObservedHour(t: 11, wet: true))
        let summary = ForecastReplay.evaluate([record])
        XCTAssertEqual(summary.tempPairs, 1)
        XCTAssertEqual(summary.oldTempMAEC, 1, accuracy: 1e-9)
        XCTAssertEqual(summary.newTempMAEC, 1, accuracy: 1e-9, "nothing before this issue, so no correction is applied")
    }

    func testReplayFixtureBeatsTheOldLearnerAndTheBestModel() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "replay-regime", withExtension: "jsonl",
                                                 subdirectory: "Fixtures"))
        let summary = try ForecastReplay.run(path: url.path)
        XCTAssertGreaterThan(summary.tempPairs, 100)
        XCTAssertGreaterThan(summary.rainPairs, 100)
        XCTAssertLessThan(summary.newTempMAEC, summary.oldTempMAEC)
        XCTAssertLessThanOrEqual(summary.newTempMAEC, summary.bestTempMAEC)
        // Rain chance uses the same 14-day learner in both policies. A shorter memory raised
        // held-out Brier on the real log, so this fixture ties instead of inventing a gap.
        // A tie can differ by the last bits of a Double, depending on the order the scores are summed.
        let rounding: Double = 1e-12
        XCTAssertLessThanOrEqual(summary.newBrier, summary.oldBrier + rounding)
        XCTAssertLessThanOrEqual(summary.newBrier, summary.bestBrier + rounding)
        let reread = try ForecastReplay.read(path: url.path)
        XCTAssertEqual(reread.count, summary.tempPairs)
    }
}
