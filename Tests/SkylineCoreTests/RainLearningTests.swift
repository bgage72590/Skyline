import Foundation
import XCTest
@testable import SkylineCore

/// Rain learning: learned hourly PoP weights and held-out-gated Platt calibration.
final class RainLearningTests: XCTestCase {
    private let nyc = "40.7100,-74.0100"
    private let paris = "48.8566,2.3522"
    private let tzNY = "America/New_York"

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: RainLearning.Switch.weightsDefaultsKey)
        UserDefaults.standard.removeObject(forKey: RainLearning.Switch.calibrationDefaultsKey)
        UserDefaults.standard.removeObject(forKey: AccuracyMeasurement.defaultsKey)
        super.tearDown()
    }

    // MARK: 1 — kind mapping

    /// A day's rain chance is a chance too. It used to be counted with the amounts, so what was learned about
    /// a source's rain amounts was read for its day chance.
    func testPopKindIsTheHourlyAndTheDailyProbability() {
        XCTAssertEqual(BlendWeights.kind(of: "precipitation_probability"), .pop)
        XCTAssertEqual(BlendWeights.kind(of: "precipitation_probability_max"), .pop)
        XCTAssertEqual(BlendWeights.kind(of: "precipitation"), .rain)
        XCTAssertEqual(BlendWeights.kind(of: "precipitation_sum"), .rain)
        XCTAssertEqual(BlendWeights.kind(of: "temperature_2m"), .temperature)
    }

    // MARK: 2 — golden multipliers

    func testGoldenWeightMultipliers() throws {
        let golden = try loadGolden()
        for item in golden.weights {
            var errs: [String: (brier: Double, n: Double)] = [:]
            for (name, err) in item.errs { errs[name] = (err.brier, err.n) }
            let got = PopWeightLearner.multipliers(named: errs, exponent: item.exponent, shrink: item.shrink)
            for (name, want) in item.multipliers {
                XCTAssertEqual(got[name] ?? -1, want, accuracy: 1e-6, item.name + " " + name)
            }
        }
    }

    // MARK: 3 — voters

    func testVotersExcludeBestMatchUnlessIndependentAndNeverHRRR() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let same = gateRows(now: now, days: 4, wetHours: 12, samples: 24, lead: 1,
                            pops: [.nws: 30, .ecmwf: 40, .icon: 35, .gfs: 32, .bestMatch: 32, .hrrr: 5])
        let copied = PopWeightLearner.proposal(records: same, now: now)
        XCTAssertFalse(PopWeightLearner.bestMatchIsIndependentVoter(same))
        XCTAssertNil(copied[.h0to6]?[.bestMatch])
        XCTAssertNil(copied[.h0to6]?[.hrrr])
        XCTAssertNotNil(copied[.h0to6]?[.nws])

        let split = gateRows(now: now, days: 4, wetHours: 12, samples: 24, lead: 1,
                             pops: [.nws: 30, .ecmwf: 40, .icon: 35, .gfs: 32, .bestMatch: 70, .hrrr: 5])
        XCTAssertTrue(PopWeightLearner.bestMatchIsIndependentVoter(split))
        let independent = PopWeightLearner.proposal(records: split, now: now)
        XCTAssertNotNil(independent[.h0to6]?[.bestMatch])
        XCTAssertNil(independent[.h0to6]?[.hrrr])
    }

    // MARK: 4 — gates

    func testPopGates() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let pass = gateRows(now: now, days: 4, wetHours: 12, samples: 24, lead: 1,
                            pops: [.nws: 40, .ecmwf: 20])
        XCTAssertNotNil(PopWeightLearner.proposal(records: pass, now: now)[.h0to6]?[.nws], "12 wet hours and 4 wet days pass")

        let shortWet = gateRows(now: now, days: 4, wetHours: 11, samples: 20, lead: 1,
                                pops: [.nws: 40, .ecmwf: 20])
        XCTAssertNil(PopWeightLearner.proposal(records: shortWet, now: now)[.h0to6])

        let threeWetDays = gateRows(now: now, days: 3, wetHours: 12, samples: 20, lead: 1,
                                    pops: [.nws: 40, .ecmwf: 20])
        XCTAssertNil(PopWeightLearner.proposal(records: threeWetDays, now: now)[.h0to6], "3 wet days fail the rain gate")

        let longLeadTooSmall = gateRows(now: now, days: 4, wetHours: 12, samples: 20, lead: 12,
                                        pops: [.nws: 40, .ecmwf: 20])
        XCTAssertNil(PopWeightLearner.proposal(records: longLeadTooSmall, now: now)[.h6to24], "6–24h needs n≥40 and 7 days")

        // 84 raw hours: a 6-day half-life ages a 7-day window enough that 56 no longer clears n≥40.
        let longLead = gateRows(now: now, days: 7, wetHours: 12, samples: 84, lead: 12,
                                pops: [.nws: 40, .ecmwf: 20])
        XCTAssertNotNil(PopWeightLearner.proposal(records: longLead, now: now)[.h6to24])

        let repeated = repeatedWetHour(now: now)
        XCTAssertNil(PopWeightLearner.proposal(records: repeated, now: now)[.h0to6], "one wet hour issued many times counts once")

        let nwsOnlyPop = gateRows(now: now, days: 4, wetHours: 12, samples: 24, lead: 1,
                                  pops: [.nws: 55, .ecmwf: 15])
        XCTAssertNotNil(PopWeightLearner.proposal(records: nwsOnlyPop, now: now)[.h0to6]?[.nws],
                        "NWS with PoP and no amount is eligible")
    }

    // MARK: 5 — fewer than two voters

    func testFewerThanTwoVotersStaysNeutral() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let rows = gateRows(now: now, days: 7, wetHours: 12, samples: 42, lead: 1, pops: [.nws: 40])
        XCTAssertTrue(PopWeightLearner.proposal(records: rows, now: now).isEmpty)
    }

    // MARK: A5 — missing GFS uses best_match; non-finite PoP is ignored

    func testMissingGFSUsesBestMatchAndDropsNonFinite() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let rows = gateRows(now: now, days: 4, wetHours: 12, samples: 24, lead: 1,
                            pops: [.nws: 70, .ecmwf: 20, .bestMatch: 25])
        let proposal = PopWeightLearner.proposal(records: rows, now: now)
        XCTAssertNotNil(proposal[.h0to6]?[.gfs], "gfs_seamless absent, best_match fills it")
        XCTAssertFalse(PopWeightLearner.bestMatchIsIndependentVoter(rows))

        var dirty = rows
        for i in dirty.indices {
            var values = dirty[i].r.values(.nws) ?? SourceValues(pop: 70)
            values.pop = .nan
            dirty[i].r.f[VerificationSource.nws.rawValue] = values
        }
        let dropped = PopWeightLearner.proposal(records: dirty, now: now)
        XCTAssertNil(dropped[.h0to6]?[.nws])
    }

    // MARK: 6 — rate limit, JSON, unknown version

    func testPopWeightRateLimitRoundTripAndUnknownVersion() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_781_000_000))
        let dir = try makeDir()
        let seeded = biasedRows(loc: nyc, now: clock.now)
        let direct = PopWeightLearner.proposal(records: seeded, now: clock.now)
        XCTAssertEqual(Set(direct.keys), [.h0to6, .h6to24], "buckets \(direct.keys.map(\.rawValue))")
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        await v.testingSeedVerified(seeded)
        let firstLoaded = await v.weightsIfLoaded(nyc, timeZoneIdentifier: tzNY)
        let first = try XCTUnwrap(firstLoaded?.multipliers[.pop])
        let nws = try XCTUnwrap(first[.h0to6]?[.nws])
        XCTAssertLessThanOrEqual(abs(nws - 1), AdaptiveWeighting.maxDailyMultiplierDelta + 1e-9)

        let url = dir.appendingPathComponent(AppliedPopWeightStore.fileName)
        let firstText = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        XCTAssertLessThan(firstText.range(of: "\"0-6h\"")?.lowerBound ?? firstText.endIndex,
                          firstText.range(of: "\"6-24h\"")?.lowerBound ?? firstText.startIndex)
        let stamped = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamped], ofItemAtPath: url.path)
        let again = await v.weightsIfLoaded(nyc, timeZoneIdentifier: tzNY)?.multipliers[.pop]
        XCTAssertEqual(again, first)
        let mtime = try XCTUnwrap(fileDate(url))
        XCTAssertEqual(mtime.timeIntervalSince1970, stamped.timeIntervalSince1970, accuracy: 1)

        clock.now = clock.now.addingTimeInterval(2 * 86400)
        let nextLoaded = await v.weightsIfLoaded(nyc, timeZoneIdentifier: tzNY)
        let next = try XCTUnwrap(nextLoaded?.multipliers[.pop])
        for bucket in Set(first.keys).union(next.keys) {
            for source in VerificationSource.inputs {
                let a = first[bucket]?[source] ?? 1
                let b = next[bucket]?[source] ?? 1
                XCTAssertLessThanOrEqual(abs(b - a), AdaptiveWeighting.maxDailyMultiplierDelta + 1e-9)
            }
        }

        let raw = try Data(contentsOf: url)
        let loaded = AppliedPopWeightStore.load(data: raw)
        XCTAssertFalse(loaded.readOnly)
        XCTAssertEqual(loaded.store.locations[nyc]?.multipliers, next)

        var dirty = AppliedPopWeightStore()
        dirty.locations[nyc] = AppliedPopWeightStore.Entry(
            localDay: "2026-06-01",
            multipliers: [.h0to6: [.nws: 9, .ecmwf: .infinity, .gfs: 1, .icon: 1.5]])
        dirty.sanitize()
        XCTAssertNil(dirty.locations[nyc]?.multipliers[.h0to6]?[.nws])
        XCTAssertNil(dirty.locations[nyc]?.multipliers[.h0to6]?[.ecmwf])
        XCTAssertNil(dirty.locations[nyc]?.multipliers[.h0to6]?[.gfs])
        XCTAssertEqual(dirty.locations[nyc]?.multipliers[.h0to6]?[.icon] ?? 0, 1.5, accuracy: 1e-12)

        let alien = Data("{\"version\":2,\"locations\":{\"x\":1}}".utf8)
        let alienDir = try makeDir()
        let alienURL = alienDir.appendingPathComponent(AppliedPopWeightStore.fileName)
        try alien.write(to: alienURL)
        let alienV = ForecastVerifier(directory: alienDir, client: MockHTTPClient(), now: { clock.now })
        await alienV.testingSeedVerified(biasedRows(loc: nyc, now: clock.now))
        let merged = await alienV.weightsIfLoaded(nyc, timeZoneIdentifier: tzNY)
        XCTAssertNil(merged?.multipliers[.pop])
        XCTAssertEqual(try Data(contentsOf: alienURL), alien)
    }

    // MARK: 7 — temperature rate limit uses the daily step

    func testTemperatureRateLimitMatchesExtractedHelper() {
        var proposal = BlendWeights()
        proposal.multipliers[.temperature] = [.h0to6: [.nws: 2, .ecmwf: 0.2], .day2: [.gfs: 3]]
        let once = AdaptiveWeighting.rateLimitedTemperatureWeights(proposal: proposal, previous: nil, sameLocalDay: false)
        XCTAssertEqual(once[.h0to6]?[.nws] ?? 0, 1.5, accuracy: 1e-12)
        XCTAssertEqual(once[.h0to6]?[.ecmwf] ?? 0, 0.5, accuracy: 1e-12)
        XCTAssertEqual(once[.day2]?[.gfs] ?? 0, 1.5, accuracy: 1e-12)
        let via = AdaptiveWeighting.rateLimitedWeights(
            proposal: proposal.multipliers[.temperature] ?? [:], previous: nil, sameLocalDay: false)
        XCTAssertEqual(once, via)
        let frozen = AdaptiveWeighting.rateLimitedTemperatureWeights(proposal: proposal, previous: once, sameLocalDay: true)
        XCTAssertEqual(frozen, once)
    }

    // MARK: 8 — blend integration

    func testPopMultipliersMoveHourlyChanceOnly() throws {
        let om = try OpenMeteoResponse.decode(try Fixture.data("om_nyc"))
        let nws = try NWSPeriod.decodeList(try Fixture.data("nws_hourly"))
        let now = try XCTUnwrap(om.currentConditions()).time
        var weights = BlendWeights()
        var row: [VerificationSource: Double] = [:]
        for source in [VerificationSource.nws] { row[source] = 3 }
        for bucket in LeadBucket.allCases { weights.multipliers[.pop, default: [:]][bucket] = row }
        let neutral = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: nws, now: now,
                                                  iconMinPoP: ForecastBlender.hourlyPrecipitationIconMinPoP)
        let learned = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: nws, now: now, weights: weights,
                                                  iconMinPoP: ForecastBlender.hourlyPrecipitationIconMinPoP)
        XCTAssertEqual(neutral.count, learned.count)
        var moved = false
        for (a, b) in zip(neutral, learned) {
            XCTAssertEqual(a.temperature, b.temperature, accuracy: 1e-9)
            XCTAssertEqual(a.precipitation ?? -1, b.precipitation ?? -1, accuracy: 1e-9)
            XCTAssertEqual(a.windSpeed ?? -1, b.windSpeed ?? -1, accuracy: 1e-9)
            XCTAssertEqual(a.windGust ?? -1, b.windGust ?? -1, accuracy: 1e-9)
            if a.precipitationProbability != b.precipitationProbability { moved = true }
        }
        XCTAssertTrue(moved)
        let tz = TimeZone(identifier: tzNY)!
        let dailyN = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: [], timeZone: tz, hourly: neutral)
        let dailyL = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: [], timeZone: tz, weights: weights, hourly: learned)
        XCTAssertEqual(dailyN.count, dailyL.count)
        for (a, b) in zip(dailyN, dailyL) {
            XCTAssertEqual(a.high, b.high, accuracy: 1e-9)
            XCTAssertEqual(a.low, b.low, accuracy: 1e-9)
            XCTAssertEqual(a.precipitationProbability ?? -1, b.precipitationProbability ?? -1, accuracy: 1e-9)
            XCTAssertEqual(a.precipitationSum ?? -1, b.precipitationSum ?? -1, accuracy: 1e-9)
            XCTAssertEqual(a.windSpeedMax ?? -1, b.windSpeedMax ?? -1, accuracy: 1e-9)
            XCTAssertEqual(a.windGustMax ?? -1, b.windGustMax ?? -1, accuracy: 1e-9)
        }
    }

    // MARK: 9 — report and weights stay temperature-only

    func testReportIgnoresPopAndSwitchGatesTheKind() async throws {
        let now = Date(timeIntervalSince1970: 1_781_000_000)
        let plain = ForecastVerifier(directory: try makeDir(), client: MockHTTPClient(), now: { now })
        let withPop = ForecastVerifier(directory: try makeDir(), client: MockHTTPClient(), now: { now })
        await withPop.testingSeedVerified(biasedRows(loc: nyc, now: now))
        let a = await plain.weights(nyc, timeZoneIdentifier: tzNY)
        let b = await withPop.weights(nyc, timeZoneIdentifier: tzNY)
        XCTAssertNil(a.multipliers[.pop])
        XCTAssertNil(b.multipliers[.pop])
        XCTAssertEqual(a.multipliers[.temperature] ?? [:], b.multipliers[.temperature] ?? [:])
        let plainReport = await plain.report(nyc)
        let popReport = await withPop.report(nyc)
        XCTAssertEqual(plainReport.status, popReport.status)
        XCTAssertEqual(plainReport.weights.multipliers, popReport.weights.multipliers)

        let loaded = await withPop.weightsIfLoaded(nyc, timeZoneIdentifier: tzNY)
        XCTAssertNotNil(loaded?.multipliers[.pop])
        UserDefaults.standard.set("NO", forKey: RainLearning.Switch.weightsDefaultsKey)
        let weightsOff = await withPop.weightsIfLoaded(nyc, timeZoneIdentifier: tzNY)
        XCTAssertNil(weightsOff?.multipliers[.pop])
        UserDefaults.standard.removeObject(forKey: RainLearning.Switch.weightsDefaultsKey)
        UserDefaults.standard.set("NO", forKey: AccuracyMeasurement.defaultsKey)
        let measurementOff = await withPop.weightsIfLoaded(nyc, timeZoneIdentifier: tzNY)
        XCTAssertNil(measurementOff?.multipliers[.pop])
    }

    func testWeightsSwitchOffDoesNotTouchTheFile() async throws {
        let now = Date(timeIntervalSince1970: 1_781_000_000)
        let dir = try makeDir()
        let url = dir.appendingPathComponent(AppliedPopWeightStore.fileName)
        let bytes = Data("{\"version\":1,\"locations\":{}}".utf8)
        try bytes.write(to: url)
        let stamped = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamped], ofItemAtPath: url.path)
        UserDefaults.standard.set("NO", forKey: RainLearning.Switch.weightsDefaultsKey)
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        await v.testingSeedVerified(biasedRows(loc: nyc, now: now))
        _ = await v.weightsIfLoaded(nyc, timeZoneIdentifier: tzNY)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try XCTUnwrap(fileDate(url)).timeIntervalSince1970, stamped.timeIntervalSince1970, accuracy: 1)
    }

    // MARK: 10 + A6 — golden Platt fits, including degenerate cases

    func testGoldenPlattFits() throws {
        let golden = try loadGolden()
        for item in golden.platt {
            let pops = item.pops.map { Optional($0) }
            let weights = item.weights.map { Optional($0) }
            let fit = PopCalibration.fit(pops: pops, wets: item.wets, weights: weights, kappa: item.kappa)
            XCTAssertTrue(fit.ok, item.name)
            XCTAssertEqual(fit.a, item.a, accuracy: 1e-6, item.name)
            XCTAssertEqual(fit.b, item.b, accuracy: 1e-6, item.name)
            for point in item.calibrated_at_pop {
                let out = PopCalibration.unbanded(point.pop, a: fit.a, b: fit.b)
                XCTAssertEqual(out, point.out, accuracy: 1e-6, "\(item.name) @ \(point.pop)")
            }
        }
        let mid = try XCTUnwrap(golden.platt.first { $0.name == "overconfident-mid" })
        let bandedZero = PopCalibration.apply(0, a: mid.a, b: mid.b)
        XCTAssertEqual(bandedZero, 0, accuracy: 1e-12)
        XCTAssertNotEqual(PopCalibration.unbanded(0, a: mid.a, b: mid.b), bandedZero, accuracy: 1e-3)
        XCTAssertEqual(PopCalibration.apply(100, a: mid.a, b: mid.b), 100, accuracy: 1e-12)

        for item in golden.degenerate {
            let fit = PopCalibration.fit(pops: item.rows.map(\.pop), wets: item.rows.map(\.wet),
                                        weights: item.rows.map(\.w), kappa: item.kappa)
            XCTAssertEqual(fit.a, item.a, accuracy: 1e-6, item.name)
            XCTAssertEqual(fit.b, item.b, accuracy: 1e-6, item.name)
            if item.name == "empty" {
                XCTAssertFalse(fit.ok)
            } else {
                XCTAssertTrue(fit.ok, item.name)
            }
        }
        let dirty = try XCTUnwrap(golden.degenerate.first { $0.name == "non-finite-and-zero-weight-rows-dropped" })
        XCTAssertEqual(dirty.a, mid.a, accuracy: 1e-12)
        XCTAssertEqual(dirty.b, mid.b, accuracy: 1e-12)
        let heavy = try XCTUnwrap(golden.degenerate.first { $0.name == "all-dry-heavy-weight-hits-bounds" })
        XCTAssertEqual(heavy.b, 2.5, accuracy: 1e-12)
    }

    func testSingularHessianFallsBackToIdentity() {
        let n = 8
        let fit = PopCalibration.fit(x: Array(repeating: 0, count: n), y: Array(repeating: 1, count: n),
                                     w: Array(repeating: 1, count: n), kappa: 0)
        XCTAssertFalse(fit.ok)
        XCTAssertEqual(fit.a, 0, accuracy: 1e-12)
        XCTAssertEqual(fit.b, 1, accuracy: 1e-12)
        XCTAssertNil(PopCalibration.solve(h00: 1, h01: 2, h11: 4, ga: 1, gb: 1))
    }

    // MARK: 11 — monotone, band, non-finite

    func testApplyIsMonotoneInsideTheBandAndSafeOutside() throws {
        let mid = try XCTUnwrap(loadGolden().platt.first { $0.name == "overconfident-mid" })
        var previous = PopCalibration.apply(1, a: mid.a, b: mid.b)
        for pop in stride(from: 2.0, through: 99.0, by: 1) {
            let value = PopCalibration.apply(pop, a: mid.a, b: mid.b)
            XCTAssertGreaterThanOrEqual(value + 1e-9, previous)
            XCTAssertTrue((0...100).contains(value))
            previous = value
        }
        XCTAssertEqual(PopCalibration.apply(0, a: mid.a, b: mid.b), 0, accuracy: 1e-12)
        XCTAssertEqual(PopCalibration.apply(100, a: mid.a, b: mid.b), 100, accuracy: 1e-12)
        XCTAssertEqual(PopCalibration.apply(.nan, a: mid.a, b: mid.b), 0, accuracy: 1e-12)
        XCTAssertEqual(PopCalibration.apply(.infinity, a: mid.a, b: mid.b), 0, accuracy: 1e-12)
        XCTAssertTrue(PopCalibration.apply(40, a: .nan, b: 1).isFinite)
        for pop in [0.0, 0.4, 1, 5, 50, 99, 99.6, 100] {
            XCTAssertEqual(PopCalibration.apply(pop, a: 0, b: 1), pop, accuracy: 1e-9)
        }
    }

    // MARK: 12 — held-out synthetic

    func testHeldOutPhases() {
        let tz = TimeZone(identifier: tzNY)!
        let start = localNoon(2026, 6, 1, tz)
        let over = series(start: start, days: 21, pop: 80, wetHours: [0, 12])
        let overNow = start.addingTimeInterval(20 * 86400)
        let overFit = PopCalibration.assess(records: over, timeZone: tz, now: overNow)
        XCTAssertGreaterThanOrEqual(overFit.gradedDays, 7)
        XCTAssertGreaterThan(overFit.gain, PopCalibration.heldOutOnGain)
        XCTAssertEqual(PopCalibration.nextPhase(wasOn: false, wasPaused: false, days: overFit.gradedDays, gain: overFit.gain), .on)

        let matched = series(start: start, days: 21, pop: 100.0 * 2.0 / 24.0, wetHours: [0, 12])
        let matchedFit = PopCalibration.assess(records: matched, timeZone: tz, now: overNow)
        XCTAssertEqual(PopCalibration.nextPhase(wasOn: false, wasPaused: false, days: matchedFit.gradedDays, gain: matchedFit.gain), .collecting)
        XCTAssertLessThan(abs(matchedFit.gain), 0.02)

        let short = series(start: start, days: 16, pop: 80, wetHours: [0, 12])
        let shortNow = start.addingTimeInterval(15 * 86400)
        let shortFit = PopCalibration.assess(records: short, timeZone: tz, now: shortNow)
        XCTAssertLessThan(shortFit.gradedDays, 7)
        XCTAssertEqual(PopCalibration.nextPhase(wasOn: false, wasPaused: false, days: shortFit.gradedDays, gain: shortFit.gain), .collecting)

        let dry = series(start: start, days: 21, pop: 40, wetHours: [])
        let dryFit = PopCalibration.assess(records: dry, timeZone: tz, now: overNow)
        XCTAssertFalse(dryFit.trainingReady)
        XCTAssertEqual(dryFit.gradedDays, 0)
        XCTAssertEqual(PopCalibration.statusLine(switchOn: true, trainingReady: false, phase: .collecting,
                                                 days: 0, rawBrier: 0, calBrier: 0),
                       "off: not enough rainy hours yet")
    }

    // MARK: 13 + A4 — hysteresis

    func testHysteresisAndCollectingWhenTheWindowShrinks() {
        XCTAssertEqual(PopCalibration.nextPhase(wasOn: true, wasPaused: false, days: 14, gain: 0.0004), .on)
        XCTAssertEqual(PopCalibration.nextPhase(wasOn: true, wasPaused: false, days: 14, gain: 0), .paused)
        XCTAssertEqual(PopCalibration.nextPhase(wasOn: true, wasPaused: false, days: 14, gain: -0.001), .paused)
        XCTAssertEqual(PopCalibration.nextPhase(wasOn: false, wasPaused: true, days: 14, gain: 0.0004), .paused)
        XCTAssertEqual(PopCalibration.nextPhase(wasOn: false, wasPaused: true, days: 14, gain: 0.001), .on)
        XCTAssertEqual(PopCalibration.nextPhase(wasOn: true, wasPaused: false, days: 6, gain: 0.01), .collecting)
        let paused = PopCalibration.statusLine(switchOn: true, trainingReady: true, phase: .paused,
                                               days: 14, rawBrier: 0.062, calBrier: 0.061)
        XCTAssertEqual(paused, "off: worse on recent days (0.062 vs 0.061)")
    }

    func testPauseWritesOneLogLine() async throws {
        let tz = TimeZone(identifier: tzNY)!
        let start = localNoon(2026, 6, 1, tz)
        let clock = TestClock(start.addingTimeInterval(20 * 86400))
        let dir = try makeDir()
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        let rows = series(start: start, days: 21, pop: 50, wetHours: Array(stride(from: 0, to: 24, by: 2)), loc: nyc)
        await v.testingSeedVerified(rows)
        let yesterday = AppliedTemperatureWeightStore.localDayStamp(
            clock.now.addingTimeInterval(-86400), timeZone: tz)
        await v.testingInstallPopCalibration(key: nyc, a: 0.4, b: 1.2, phase: .on, appliedOn: yesterday)
        await v.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        let loaded = PopCalibrationFile.load(from: dir)
        let got = try XCTUnwrap(loaded.file.entry(for: nyc))
        XCTAssertEqual(got.phase, .paused)
        XCTAssertEqual(got.autoOffReason, "worse on recent days")
        XCTAssertEqual(loaded.file.log.count, 1)
        XCTAssertEqual(loaded.file.log.first?.reason, "worse on recent days")
        XCTAssertEqual(loaded.file.log.first?.state, "off")
    }

    // MARK: 14 — no leakage, local midnight, DST

    func testGradingDoesNotSeeTheDayItGrades() {
        let tz = TimeZone(identifier: tzNY)!
        let start = localNoon(2026, 6, 1, tz)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let day = cal.startOfDay(for: start.addingTimeInterval(10 * 86400))
        let train = series(start: start, days: 10, pop: 20, wetHours: [])
        // Hours begin at local midnight. `series` snaps to UTC midnight, which is still the previous
        // local day in New York, and would leak into the fit that grades `day`.
        let wetDay = (0..<24).map { h in
            popRow(loc: nyc, valid: day.addingTimeInterval(Double(h) * 3600 + 1800), lead: 6, pop: 90, wet: true)
        }
        let dryDay = (0..<24).map { h in
            popRow(loc: nyc, valid: day.addingTimeInterval(Double(h) * 3600 + 1800), lead: 6, pop: 90, wet: false)
        }
        let closed = PopCalibration.fitAsOf(records: train + wetDay, asOf: day).curve
        let flipped = PopCalibration.fitAsOf(records: train + dryDay, asOf: day).curve
        XCTAssertEqual(closed, flipped)
        let next = PopCalibration.fitAsOf(records: train + wetDay, asOf: day.addingTimeInterval(86400)).curve
        XCTAssertNotEqual(next.a, closed.a, accuracy: 1e-6)
    }

    func testLocalMidnightCutoffIncludingDST() throws {
        let ny = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ny
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 3
        parts.day = 9
        let midnight = try XCTUnwrap(cal.date(from: parts))
        let before = popRow(loc: nyc, valid: Date(timeIntervalSince1970: midnight.timeIntervalSince1970 - 1800),
                            lead: 2, pop: 80, wet: true)
        let after = popRow(loc: nyc, valid: Date(timeIntervalSince1970: midnight.timeIntervalSince1970 + 1800),
                           lead: 2, pop: 10, wet: false)
        XCTAssertEqual(PopCalibration.prepare([before, after], asOf: midnight).pairs, 1)

        let anchorage = try XCTUnwrap(TimeZone(identifier: "America/Anchorage"))
        cal.timeZone = anchorage
        parts = DateComponents()
        parts.year = 2026
        parts.month = 1
        parts.day = 15
        let akMidnight = try XCTUnwrap(cal.date(from: parts))
        XCTAssertEqual(akMidnight.timeIntervalSince1970.truncatingRemainder(dividingBy: 86400), 9 * 3600, accuracy: 1,
                       "Anchorage midnight is 09:00 UTC in January")
        let akBefore = popRow(loc: "61.2181,-149.9003", valid: akMidnight.addingTimeInterval(-1800), lead: 2, pop: 40, wet: true)
        let akAfter = popRow(loc: "61.2181,-149.9003", valid: akMidnight.addingTimeInterval(1800), lead: 2, pop: 40, wet: false)
        XCTAssertEqual(PopCalibration.prepare([akBefore, akAfter], asOf: akMidnight).pairs, 1)

        // 2026-03-09 03:30 UTC is still March 8 in New York; 04:30 UTC is March 9 (EDT, UTC−4).
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var utcParts = DateComponents()
        utcParts.year = 2026
        utcParts.month = 3
        utcParts.day = 9
        utcParts.hour = 3
        utcParts.minute = 30
        let stillEighth = try XCTUnwrap(utc.date(from: utcParts))
        utcParts.hour = 4
        let ninth = try XCTUnwrap(utc.date(from: utcParts))
        cal.timeZone = ny
        XCTAssertEqual(cal.component(.day, from: stillEighth), 8)
        XCTAssertEqual(cal.component(.day, from: ninth), 9)
        let march9 = try XCTUnwrap(cal.date(from: {
            var c = DateComponents()
            c.year = 2026; c.month = 3; c.day = 9
            return c
        }()))
        let early = popRow(loc: nyc, valid: stillEighth, lead: 2, pop: 30, wet: true)
        let late = popRow(loc: nyc, valid: ninth, lead: 2, pop: 30, wet: false)
        XCTAssertEqual(PopCalibration.prepare([early, late], asOf: march9).pairs, 1)
    }

    // MARK: 15 + A2 + A3 — ramp

    func testRampStepsOncePerLocalDayAndHoldsWhenTheGateFails() async throws {
        let tz = TimeZone(identifier: tzNY)!
        let start = localNoon(2026, 6, 1, tz)
        let clock = TestClock(start.addingTimeInterval(20 * 86400))
        let dir = try makeDir()
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        await v.testingSeedVerified(series(start: start, days: 21, pop: 80, wetHours: [0, 12], loc: nyc))
        await v.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        let first = try entry(dir)
        // 80% forecast over two wet hours a day: the held-out days have earned the ramp's longest stride.
        let assessed = PopCalibration.assess(records: series(start: start, days: 21, pop: 80, wetHours: [0, 12], loc: nyc),
                                             timeZone: tz, now: start.addingTimeInterval(20 * 86400))
        let gain = assessed.gain
        let stride = PopCalibration.rampScale(gain: gain, gradedDays: assessed.gradedDays)
        XCTAssertEqual(stride, PopCalibration.fastRampScale, accuracy: 1e-12)
        XCTAssertLessThanOrEqual(abs(first.a), PopCalibration.maxStepA * stride + 1e-9)
        XCTAssertLessThanOrEqual(abs(first.b - 1), PopCalibration.maxStepB * stride + 1e-9)
        XCTAssertLessThanOrEqual(abs(first.curve.lead), PopCalibration.maxStepLead * stride + 1e-9)
        XCTAssertTrue(abs(first.a) > PopCalibration.maxStepA || abs(first.b - 1) > PopCalibration.maxStepB,
                      "longer than a plain step")
        await v.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        let frozen = try entry(dir)
        XCTAssertEqual(frozen.curve, first.curve)

        clock.now = clock.now.addingTimeInterval(86400)
        await v.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        let second = try entry(dir)
        XCTAssertLessThanOrEqual(abs(second.a - first.a), PopCalibration.maxStepA * PopCalibration.fastRampScale + 1e-9)
        XCTAssertLessThanOrEqual(abs(second.b - first.b), PopCalibration.maxStepB * PopCalibration.fastRampScale + 1e-9)
        XCTAssertLessThanOrEqual(abs(second.curve.lead - first.curve.lead),
                                 PopCalibration.maxStepLead * PopCalibration.fastRampScale + 1e-9)

        XCTAssertEqual(first.heldOutRawBrier.map { _ in gain } != nil, true)
        XCTAssertEqual(try XCTUnwrap(first.heldOutRawBrier) - XCTUnwrap(first.heldOutCalBrier), gain, accuracy: 1e-6)

        let holdDir = try makeDir()
        let hold = ForecastVerifier(directory: holdDir, client: MockHTTPClient(), now: { clock.now })
        let yesterday = AppliedTemperatureWeightStore.localDayStamp(clock.now.addingTimeInterval(-86400), timeZone: tz)
        await hold.testingInstallPopCalibration(key: nyc, a: 0.4, b: 1.4, phase: .paused, appliedOn: yesterday)
        await hold.testingSeedVerified([popRow(loc: nyc, valid: clock.now.addingTimeInterval(-3600), lead: 2, pop: 40, wet: false)])
        await hold.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        let held = try entry(holdDir)
        XCTAssertEqual(held.a, 0.4, accuracy: 1e-12)
        XCTAssertEqual(held.b, 1.4, accuracy: 1e-12)
    }

    func testRampAdvancesWhileCollecting() async throws {
        let tz = TimeZone(identifier: tzNY)!
        let start = localNoon(2026, 6, 1, tz)
        let now = start.addingTimeInterval(16 * 86400)
        let dir = try makeDir()
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        await v.testingSeedVerified(series(start: start, days: 17, pop: 80, wetHours: [0, 12], loc: nyc))
        await v.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        let got = try entry(dir)
        XCTAssertEqual(got.phase, .collecting)
        XCTAssertTrue(abs(got.a) > 1e-6 || abs(got.b - 1) > 1e-6)
        XCTAssertLessThanOrEqual(abs(got.a), PopCalibration.maxStepA + 1e-9)
        XCTAssertLessThanOrEqual(abs(got.b - 1), PopCalibration.maxStepB + 1e-9)
    }

    // MARK: 16 + A1 — hourly apply

    func testApplyTouchesOnlyProbability() {
        let issued = Date(timeIntervalSince1970: 1_700_000_000)
        let time = issued.addingTimeInterval(PopCalibration.leadPivotHours * 3600)
        func hour(_ pop: Double?, _ code: Int) -> HourlyForecast {
            HourlyForecast(time: time, temperature: 15, precipitationProbability: pop, precipitation: 1.25,
                           weatherCode: code, isDay: true, windSpeed: 12, humidity: 40)
        }
        let curve = PopCurve(a: -2, b: 1)
        let pulled = PopCalibration.apply(22, a: -2, b: 1)
        XCTAssertLessThan(pulled, Double(HourlyDisplay.popCutoff))
        // A rain icon no longer holds the chance at the printed cutoff: the icon is decided again on the
        // calibrated chance (`ForecastBlender.reconcileIcons`), so the number is the curve's, whatever the icon.
        for code in [61, 3] {
            var hours = [hour(22, code)]
            let before = hours[0]
            PopCalibration.apply(hourly: &hours, curve: curve, issued: issued)
            XCTAssertEqual(hours[0].precipitationProbability ?? -1, pulled, accuracy: 1e-9)
            var expected = before
            expected.precipitationProbability = hours[0].precipitationProbability
            XCTAssertEqual(hours[0], expected, "only the chance moves")
        }
        var missing = [hour(nil, 61)]
        PopCalibration.apply(hourly: &missing, curve: curve, issued: issued)
        XCTAssertNil(missing[0].precipitationProbability)
    }

    // MARK: 17 — measurement stays on the raw blend; the icons go by the calibrated chance

    func testMeasurementIgnoresCalibrationAndIconsFollowIt() async throws {
        // Fixture hours sit on the UTC hour. The sampler keeps a lead only when it is within
        // half an hour of an integer lead, so the issue time has to be on that hour too.
        // 1_791_725_400 is the fixture's "current", half an hour later, and would record nothing.
        let clock = TestClock(Date(timeIntervalSince1970: 1_791_723_600))
        let onDir = try makeDir()
        let offDir = try makeDir()
        let onV = ForecastVerifier(directory: onDir, client: MockHTTPClient(), now: { clock.now })
        let offV = ForecastVerifier(directory: offDir, client: MockHTTPClient(), now: { clock.now })
        let place = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                    coordinate: Coordinate(latitude: 40.71, longitude: -74.01))
        let key = VerificationKey.key(for: place)
        // An under-confident city's curve: every low chance comes out higher.
        let curve = PopCurve(a: 1.2, b: 0.5)
        await onV.testingInstallPopCalibration(key: key, a: curve.a, b: curve.b, phase: .on)
        await offV.testingInstallPopCalibration(key: key, a: curve.a, b: curve.b, phase: .on)
        let onService = WeatherService(client: MockHTTPClient(), cache: ResponseCache(directory: nil, now: { clock.now }),
                                       verifier: onV, now: { clock.now })
        let on = try await onService.report(for: place)
        UserDefaults.standard.set("NO", forKey: RainLearning.Switch.calibrationDefaultsKey)
        let offService = WeatherService(client: MockHTTPClient(), cache: ResponseCache(directory: nil, now: { clock.now }),
                                        verifier: offV, now: { clock.now })
        let off = try await offService.report(for: place)

        // The hours: the chance is the curve's, the icon agrees with it, the temperature is untouched.
        XCTAssertEqual(on.hourly.map(\.time), off.hourly.map(\.time))
        XCTAssertEqual(on.hourly.map(\.temperature), off.hourly.map(\.temperature))
        var raised = 0
        for (calibrated, raw) in zip(on.hourly, off.hourly) {
            let lead = raw.time.timeIntervalSince(clock.now) / 3600
            guard let before = raw.precipitationProbability, let chance = calibrated.precipitationProbability else {
                XCTAssertEqual(calibrated.precipitationProbability, raw.precipitationProbability)
                continue
            }
            XCTAssertEqual(chance, PopCalibration.apply(before, curve: curve, leadHours: lead), accuracy: 1e-9)
            let icon = WeatherCondition(wmoCode: calibrated.weatherCode)
            if icon.isPrecipitation {
                XCTAssertGreaterThanOrEqual(chance.rounded(), Double(HourlyDisplay.popCutoff), "\(raw.time)")
            } else if icon.category != .fog, lead > ForecastBlender.nearTermPrecipIconMaxLeadHours {
                XCTAssertLessThan(chance, ForecastBlender.hourlyPrecipitationIconMinPoP, "\(raw.time)")
            }
            if icon.isPrecipitation, !WeatherCondition(wmoCode: raw.weatherCode).isPrecipitation {
                XCTAssertLessThan(before, ForecastBlender.hourlyPrecipitationIconMinPoP)
                raised += 1
            }
        }
        XCTAssertGreaterThan(raised, 0, "some hour under the cutoff before calibration is over it after, and shows rain")

        // The days: the chance is never below the wettest hour's, calibrated or not, and the icon goes by the
        // chance the row shows. The rest of the day ignores calibration.
        func bare(_ daily: [DailyForecast]) -> [DailyForecast] {
            daily.map { var day = $0; day.precipitationProbability = nil; day.weatherCode = 0; return day }
        }
        XCTAssertEqual(bare(on.daily), bare(off.daily))
        XCTAssertTrue(zip(on.daily, off.daily).contains { ($0.precipitationProbability ?? 0) > ($1.precipitationProbability ?? 0) })
        for day in on.daily {
            let chance = day.precipitationProbability ?? 0
            let icon = WeatherCondition(wmoCode: day.weatherCode)
            if icon.isPrecipitation {
                XCTAssertGreaterThanOrEqual(chance, ForecastBlender.dailyPrecipitationIconMinPoP, "\(day.date)")
            } else if icon.category != .fog {
                XCTAssertLessThan(chance, ForecastBlender.hourlyPrecipitationIconMinPoP, "\(day.date)")
            }
        }

        // Measurement: the stored chance is the blend's, before calibration.
        var pending: [ForecastRecord] = []
        for _ in 0..<40 {
            pending = await onV.testingPendingRecords()
            if !pending.isEmpty { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertFalse(pending.isEmpty)
        var raw: [Date: Double] = [:]
        for hour in off.hourly {
            if let pop = hour.precipitationProbability { raw[hour.time] = pop }
        }
        for rec in pending {
            let stored = rec.values(.blend)?.pop
            XCTAssertEqual(stored ?? -1, raw[rec.valid] ?? -2, accuracy: 1e-6)
        }
    }

    // MARK: 18 + A10 — calibration file

    func testCalibrationFileRoundTripCapAndVersions() async throws {
        var file = PopCalibrationFile()
        file.upsert(PopCalibration.Entry(loc: nyc, a: 0.1, b: 1.1, appliedOn: "2026-06-02", phase: .on,
                                         heldOutDays: 8, heldOutRawBrier: 0.07, heldOutCalBrier: 0.06,
                                         trainWetHours: 40, trainPairs: 400))
        let dir = try makeDir()
        file.save(to: dir, readOnly: false)
        let loaded = PopCalibrationFile.load(from: dir)
        XCTAssertEqual(loaded.file.entries, file.entries)
        XCTAssertFalse(loaded.readOnly)

        var bulky = PopCalibrationFile()
        for i in 0..<250 {
            bulky.log.append(PopCalibration.LogLine(loc: nyc, state: "on", reason: String(repeating: "r", count: 500),
                                                    date: "2026-06-01", n: i))
        }
        let capDir = try makeDir()
        bulky.save(to: capDir, readOnly: false)
        let data = try Data(contentsOf: capDir.appendingPathComponent(PopCalibrationFile.fileName))
        XCTAssertLessThanOrEqual(data.count, PopCalibration.maxFileBytes)
        XCTAssertLessThanOrEqual(PopCalibrationFile.load(data: data).file.log.count, PopCalibration.maxLogLines)

        let clock = TestClock(localNoon(2026, 6, 2, TimeZone(identifier: tzNY)!))
        let stableDir = try makeDir()
        let stable = ForecastVerifier(directory: stableDir, client: MockHTTPClient(), now: { clock.now })
        await stable.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        let url = stableDir.appendingPathComponent(PopCalibrationFile.fileName)
        let stamped = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamped], ofItemAtPath: url.path)
        await stable.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        XCTAssertEqual(try XCTUnwrap(fileDate(url)).timeIntervalSince1970, stamped.timeIntervalSince1970, accuracy: 1)

        let higher = Data("{\"version\":9,\"entries\":[],\"log\":[]}".utf8)
        let highDir = try makeDir()
        let highURL = highDir.appendingPathComponent(PopCalibrationFile.fileName)
        try higher.write(to: highURL)
        let highV = ForecastVerifier(directory: highDir, client: MockHTTPClient(), now: { clock.now })
        await highV.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        XCTAssertEqual(try Data(contentsOf: highURL), higher)

        let junkDir = try makeDir()
        let junkURL = junkDir.appendingPathComponent(PopCalibrationFile.fileName)
        try Data("{".utf8).write(to: junkURL)
        let junkV = ForecastVerifier(directory: junkDir, client: MockHTTPClient(), now: { clock.now })
        await junkV.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        let replaced = try Data(contentsOf: junkURL)
        XCTAssertNotEqual(replaced, Data("{".utf8))
        XCTAssertFalse(PopCalibrationFile.load(data: replaced).readOnly)
    }

    // MARK: 19 + A11 — reset and absorb

    func testResetAndWinningSyncResetClearPopFiles() async throws {
        let defaultsKey = "savedLocations.v1"
        let previous = UserDefaults.standard.object(forKey: defaultsKey)
        UserDefaults.standard.set("sentinel", forKey: defaultsKey)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: defaultsKey) }
            else { UserDefaults.standard.removeObject(forKey: defaultsKey) }
        }
        let now = Date(timeIntervalSince1970: 1_781_000_000)
        let dir = try makeDir()
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        await v.testingSeedVerified(biasedRows(loc: nyc, now: now))
        _ = await v.weightsIfLoaded(nyc, timeZoneIdentifier: tzNY)
        await v.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(AppliedPopWeightStore.fileName).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(PopCalibrationFile.fileName).path))
        await v.reset()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(AppliedPopWeightStore.fileName).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(PopCalibrationFile.fileName).path))
        XCTAssertEqual(UserDefaults.standard.string(forKey: defaultsKey), "sentinel")

        let dir2 = try makeDir()
        let v2 = ForecastVerifier(directory: dir2, client: MockHTTPClient(), now: { now })
        let sentinel = Data("keep-me".utf8)
        let weightURL = dir2.appendingPathComponent(AppliedPopWeightStore.fileName)
        let calURL = dir2.appendingPathComponent(PopCalibrationFile.fileName)
        try sentinel.write(to: weightURL)
        try sentinel.write(to: calURL)
        let pair = popRow(loc: nyc, valid: now.addingTimeInterval(-3600), lead: 2, pop: 30, wet: false)
        _ = await v2.absorb(AccuracyFile(pairs: [pair]))
        XCTAssertEqual(try Data(contentsOf: weightURL), sentinel)
        XCTAssertEqual(try Data(contentsOf: calURL), sentinel)
        _ = await v2.absorb(AccuracyFile(reset: AccuracyReset(generation: 3, at: now.addingTimeInterval(-10))))
        XCTAssertFalse(FileManager.default.fileExists(atPath: weightURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: calURL.path))
        XCTAssertEqual(UserDefaults.standard.string(forKey: defaultsKey), "sentinel")
    }

    // MARK: 20 — switches

    /// The forecast path asks these before history is in memory. They must not call `load()`.
    func testCalibrationLookupsStayIdleBeforeLoad() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let dir = try makeDir()
        let row = popRow(loc: nyc, valid: now.addingTimeInterval(-3600), lead: 2, pop: 40, wet: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        var bytes = try enc.encode(row)
        bytes.append(0x0A)
        try bytes.write(to: dir.appendingPathComponent("verified.jsonl"))
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        let before = await v.isLoaded
        XCTAssertFalse(before)
        let needs = await v.popCalibrationNeedsRefresh(nyc)
        let pair = await v.popCalibrationIfLoaded(nyc)
        let after = await v.isLoaded
        XCTAssertFalse(needs)
        XCTAssertNil(pair)
        XCTAssertFalse(after)
    }

    func testCalibrationSwitchAndMeasurement() async throws {
        let now = localNoon(2026, 6, 2, TimeZone(identifier: tzNY)!)
        let v = ForecastVerifier(directory: try makeDir(), client: MockHTTPClient(), now: { now })
        await v.testingInstallPopCalibration(key: nyc, a: 0.3, b: 0.8, phase: .on)
        let on = await v.popCalibrationIfLoaded(nyc)
        XCTAssertEqual(on?.a ?? -1, 0.3, accuracy: 1e-12)
        let parisPair = await v.popCalibrationIfLoaded(paris)
        XCTAssertNil(parisPair)
        UserDefaults.standard.set("NO", forKey: RainLearning.Switch.calibrationDefaultsKey)
        let switched = await v.popCalibrationIfLoaded(nyc)
        XCTAssertNil(switched)
        let switchedStatus = await v.popCalibrationStatus(nyc)
        XCTAssertEqual(switchedStatus, "off: switched off")
        UserDefaults.standard.removeObject(forKey: RainLearning.Switch.calibrationDefaultsKey)
        UserDefaults.standard.set("NO", forKey: AccuracyMeasurement.defaultsKey)
        let measurementOff = await v.popCalibrationIfLoaded(nyc)
        XCTAssertNil(measurementOff)
        let parisOff = await v.popCalibrationIfLoaded(paris)
        XCTAssertNil(parisOff)
    }

    // MARK: 21 — copy and status lines

    func testCopyAndStatusLines() {
        XCTAssertEqual(AccuracyCorrectionCopy.scoresCaption, "Scores grade Skyline’s forecast before bias correction.")
        XCTAssertEqual(AccuracyCorrectionCopy.rainScoresCaption, "Rain scores grade Skyline’s forecast before rain-chance calibration.")
        XCTAssertTrue(AccuracyCorrectionCopy.rainHowItWorksSuffix.contains("before that adjustment"))
        XCTAssertTrue(AccuracyCorrectionCopy.popAutoOffFootnote.contains("\(PopCalibration.heldOutMinDays)"))
        XCTAssertTrue(AccuracyCorrectionCopy.popAutoOffFootnote.contains(String(format: "%.3f", PopCalibration.heldOutOnGain)))
        let on = PopCalibration.statusLine(switchOn: true, trainingReady: true, phase: .on, days: 14,
                                           rawBrier: 0.071, calBrier: 0.064)
        XCTAssertEqual(on, "on · held-out Brier 0.071 -> 0.064 (14 days)")
        XCTAssertEqual(PopCalibration.statusLine(switchOn: true, trainingReady: true, phase: .collecting, days: 3,
                                                 rawBrier: 0, calBrier: 0),
                       "collecting: 3 of 7 held-out days")
    }

    // MARK: 22 — icon seam

    func testIconMinPoPSeam() throws {
        let om = try OpenMeteoResponse.decode(try Fixture.data("om_nyc"))
        let now = try XCTUnwrap(om.currentConditions()).time
        let implicit = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: [], now: now)
        let explicit = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: [], now: now,
                                                  iconMinPoP: ForecastBlender.hourlyPrecipitationIconMinPoP)
        XCTAssertEqual(implicit.map(\.weatherCode), explicit.map(\.weatherCode))
        let promoted = ForecastBlender.reconcile(code: 3, precipitationProbability: 35, precipitation: 0,
                                                 temperature: 10, iconMinPoP: 30)
        let held = ForecastBlender.reconcile(code: 3, precipitationProbability: 35, precipitation: 0,
                                             temperature: 10, iconMinPoP: 40)
        XCTAssertNotEqual(promoted, held)
        XCTAssertEqual(ForecastBlender.reconcile(code: 3, precipitationProbability: 35, precipitation: 0, temperature: 10),
                       ForecastBlender.reconcile(code: 3, precipitationProbability: 35, precipitation: 0, temperature: 10,
                                                 iconMinPoP: 35))
    }

    // MARK: A9 — one ramp step, and a fresh stamp does not ask for another refresh

    func testConcurrentRefreshesTakeOneStep() async throws {
        let tz = TimeZone(identifier: tzNY)!
        let start = localNoon(2026, 6, 1, tz)
        let now = start.addingTimeInterval(20 * 86400)
        let rows = series(start: start, days: 21, pop: 80, wetHours: [0, 12], loc: nyc)
        let dirA = try makeDir()
        let dirB = try makeDir()
        let a = ForecastVerifier(directory: dirA, client: MockHTTPClient(), now: { now })
        let b = ForecastVerifier(directory: dirB, client: MockHTTPClient(), now: { now })
        await a.testingSeedVerified(rows)
        await b.testingSeedVerified(rows)
        let key = nyc
        let zone = tzNY
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await a.refreshPopCalibration(key, timeZoneIdentifier: zone) }
            group.addTask { await a.refreshPopCalibration(key, timeZoneIdentifier: zone) }
        }
        await b.refreshPopCalibration(nyc, timeZoneIdentifier: tzNY)
        let left = try entry(dirA)
        let right = try entry(dirB)
        XCTAssertEqual(left.a, right.a, accuracy: 1e-12)
        XCTAssertEqual(left.b, right.b, accuracy: 1e-12)
        let needs = await a.popCalibrationNeedsRefresh(nyc)
        XCTAssertFalse(needs)
    }

    // MARK: 23 — replay (opt-in)

    /// The bundled file only shows the format, with made-up numbers. Results worth comparing come from a real
    /// log, so they stay out of the repository: point `SKYLINE_REFERENCE_JSON` at them.
    func testReplayMatchesReferenceWhenEnvSet() throws {
        guard let jsonl = ProcessInfo.processInfo.environment["SKYLINE_VERIFIED_JSONL"] else { return }
        let referenceURL: URL
        if let override = ProcessInfo.processInfo.environment["SKYLINE_REFERENCE_JSON"] {
            referenceURL = URL(fileURLWithPath: override)
        } else {
            referenceURL = try XCTUnwrap(Bundle.module.url(forResource: "reference_state_20261128",
                                                           withExtension: "json", subdirectory: "Fixtures"))
        }
        let reference = try JSONDecoder().decode([String: ReferenceCity].self, from: Data(contentsOf: referenceURL))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let text = try String(contentsOfFile: jsonl, encoding: .utf8)
        var records: [VerifiedRecord] = []
        for line in text.split(separator: "\n") where !line.isEmpty {
            if let row = try? decoder.decode(VerifiedRecord.self, from: Data(line.utf8)) {
                records.append(row)
            }
        }
        let smoke = ProcessInfo.processInfo.environment["SKYLINE_SMOKE_NOW"].flatMap(Double.init)
        let buckets: [LeadBucket] = [.h0to6, .h6to24, .day2, .day3plus]
        let names: [String: VerificationSource] = [
            "nws": .nws, "ecmwf": .ecmwf, "icon": .icon, "gfs": .gfs, "bm": .bestMatch
        ]
        for (loc, city) in reference {
            let asOf = Date(timeIntervalSince1970: smoke ?? city.asof_local_midnight_epoch)
            let mine = AccuracySync.collapsedForScoring(records.filter { $0.r.loc == loc && $0.r.valid < asOf })
            let proposal = PopWeightLearner.proposal(records: mine, now: asOf)
            let zone = AppliedTemperatureWeightStore.inferredTimeZone(
                for: AppliedTemperatureWeightStore.coordinate(fromLocationKey: loc) ?? Coordinate(latitude: 0, longitude: 0))
            let assessed = PopCalibration.assess(records: mine, timeZone: zone, now: asOf)
            let phase = PopCalibration.nextPhase(wasOn: false, wasPaused: false, days: assessed.gradedDays, gain: assessed.gain)
            if ProcessInfo.processInfo.environment["SKYLINE_REFERENCE_JSON"] == nil { continue }
            XCTAssertEqual(PopWeightLearner.bestMatchIsIndependentVoter(mine), city.bestMatchIndependent, loc)
            for (index, row) in (city.weight_proposals ?? [:]) {
                guard let bucketIndex = Int(index), buckets.indices.contains(bucketIndex) else { continue }
                let bucket = buckets[bucketIndex]
                for (name, want) in row {
                    guard let source = names[name] else { continue }
                    XCTAssertEqual(proposal[bucket]?[source] ?? 1, want, accuracy: 1e-3, "\(loc) \(bucket.rawValue) \(name)")
                }
            }
            XCTAssertEqual(assessed.fitA, city.platt_a, accuracy: 1e-3, loc)
            XCTAssertEqual(assessed.fitB, city.platt_b, accuracy: 1e-3, loc)
            XCTAssertEqual(assessed.gradedDays, city.heldout_days, loc)
            XCTAssertEqual(assessed.gain, city.heldout_gain, accuracy: 1e-3, loc)
            XCTAssertEqual(phase == .on, city.on_from_off, loc)
        }
    }

    // MARK: Fixtures

    private struct GoldenFile: Decodable {
        struct Platt: Decodable {
            var name: String
            var kappa: Double
            var pops: [Double]
            var wets: [Double]
            var weights: [Double]
            var a: Double
            var b: Double
            var calibrated_at_pop: [Point]
        }
        struct Point: Decodable { var pop: Double; var out: Double }
        struct Degenerate: Decodable {
            var name: String
            var kappa: Double
            var rows: [Row]
            var a: Double
            var b: Double
        }
        struct Row: Decodable { var pop: Double?; var wet: Double; var w: Double? }
        struct Weight: Decodable {
            var name: String
            var errs: [String: Err]
            var exponent: Double
            var shrink: Double
            var multipliers: [String: Double]
        }
        struct Err: Decodable { var brier: Double; var n: Double }
        var platt: [Platt]
        var degenerate: [Degenerate]
        var weights: [Weight]
    }

    private struct ReferenceCity: Decodable {
        var asof_local_midnight_epoch: Double
        var bestMatchIndependent: Bool
        var weight_proposals: [String: [String: Double]]?
        var platt_a: Double
        var platt_b: Double
        var heldout_days: Int
        var heldout_gain: Double
        var on_from_off: Bool
    }

    private func loadGolden() throws -> GoldenFile {
        try JSONDecoder().decode(GoldenFile.self, from: Fixture.data("golden"))
    }

    private func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func fileDate(_ url: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    private func entry(_ dir: URL) throws -> PopCalibration.Entry {
        let loaded = PopCalibrationFile.load(from: dir)
        return try XCTUnwrap(loaded.file.entry(for: nyc))
    }

    private func popRow(loc: String, valid: Date, lead: Double, pop: Double, wet: Bool,
                        extra: [VerificationSource: Double] = [:]) -> VerifiedRecord {
        var f: [String: SourceValues] = [VerificationSource.blend.rawValue: SourceValues(pop: pop)]
        for (source, value) in extra { f[source.rawValue] = SourceValues(pop: value) }
        if extra.isEmpty { f[VerificationSource.nws.rawValue] = SourceValues(pop: pop) }
        let issued = valid.addingTimeInterval(-lead * 3600)
        return VerifiedRecord(ForecastRecord(loc: loc, issued: issued, valid: valid, f: f), ObservedHour(wet: wet))
    }

    /// `days` distinct UTC days and `samples` rows. Wet hours are spread across those days.
    private func gateRows(now: Date, days: Int, wetHours: Int, samples: Int, lead: Double,
                          pops: [VerificationSource: Double]) -> [VerifiedRecord] {
        var rows: [VerifiedRecord] = []
        let base = samples / days
        let extra = samples % days
        let wetBase = wetHours / max(days, 1)
        let wetExtra = wetHours % max(days, 1)
        let counts = (0..<days).map { base + ($0 < extra ? 1 : 0) }
        let lastHour = max((counts.last ?? 1) - 1, 0)
        // End one hour before `now`. A window parked days earlier decays under the 14-day half-life
        // and can miss an age-weighted n gate that the raw sample count would clear.
        let newest = now.addingTimeInterval(-3600)
        let origin = newest.addingTimeInterval(-Double(max(days - 1, 0)) * 86400 - Double(lastHour) * 3600)
        for day in 0..<days {
            let count = base + (day < extra ? 1 : 0)
            let wetCount = min(count, wetBase + (day < wetExtra ? 1 : 0))
            for i in 0..<count {
                let valid = origin.addingTimeInterval(Double(day) * 86400 + Double(i) * 3600)
                var f: [String: SourceValues] = [:]
                for (source, pop) in pops { f[source.rawValue] = SourceValues(pop: pop) }
                f[VerificationSource.blend.rawValue] = SourceValues(pop: pops[.nws] ?? pops.values.first ?? 0)
                rows.append(VerifiedRecord(
                    ForecastRecord(loc: nyc, issued: valid.addingTimeInterval(-lead * 3600), valid: valid, f: f),
                    ObservedHour(wet: i < wetCount)))
            }
        }
        return rows
    }

    private func repeatedWetHour(now: Date) -> [VerifiedRecord] {
        var rows = gateRows(now: now, days: 4, wetHours: 0, samples: 20, lead: 1, pops: [.nws: 40, .ecmwf: 20])
        let valid = rows[0].r.valid
        let f = rows[0].r.f
        for i in 0..<12 {
            let issued = valid.addingTimeInterval(Double(-3 - i) * 3600)
            rows.append(VerifiedRecord(ForecastRecord(loc: nyc, issued: issued, valid: valid, f: f), ObservedHour(wet: true)))
        }
        return rows
    }

    private func biasedRows(loc: String, now: Date) -> [VerifiedRecord] {
        let pops: [VerificationSource: Double] = [.nws: 20, .ecmwf: 80, .icon: 50, .gfs: 55]
        let near = gateRows(now: now, days: 8, wetHours: 16, samples: 48, lead: 3, pops: pops)
        let far = gateRows(now: now, days: 8, wetHours: 16, samples: 80, lead: 12, pops: pops)
        return (near + far).map { row in
            var copy = row
            copy.r.loc = loc
            return copy
        }
    }

    private func series(start: Date, days: Int, pop: Double, wetHours: [Int], loc: String = "40.7100,-74.0100") -> [VerifiedRecord] {
        var rows: [VerifiedRecord] = []
        let origin = Date(timeIntervalSince1970: (start.timeIntervalSince1970 / 86400).rounded(.down) * 86400)
        for day in 0..<days {
            for hour in 0..<24 {
                let valid = origin.addingTimeInterval(Double(day) * 86400 + Double(hour) * 3600 + 30 * 60)
                rows.append(popRow(loc: loc, valid: valid, lead: 6, pop: pop, wet: wetHours.contains(hour)))
            }
        }
        return rows
    }

    private func localNoon(_ year: Int, _ month: Int, _ day: Int, _ tz: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = 16
        return cal.date(from: parts) ?? Date(timeIntervalSince1970: 0)
    }
}
