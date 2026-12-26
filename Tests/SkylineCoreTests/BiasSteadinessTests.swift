import Foundation
import XCTest
@testable import SkylineCore

/// The bias layer's two checks before an offset is applied: the held-out check grades the offset an hour is
/// shown with, and a correction stays off where the error swings too much from day to day to have a steady
/// part. Every number here is made up.
final class BiasSteadinessTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: BiasCorrection.Switch.defaultsKey)
        UserDefaults.standard.removeObject(forKey: AccuracyMeasurement.defaultsKey)
        super.tearDown()
    }

    private func day(_ offset: Int) -> Date {
        let midnight = (t0.timeIntervalSince1970 / 86400).rounded(.down) * 86400
        return Date(timeIntervalSince1970: midnight + Double(offset) * 86400)
    }

    /// One lead-bucket row a day, `pairs` pairs with the day's mean error.
    private func rows(_ means: [Double], pairs: Int = 20, target: CorrectionTarget = .h0to6,
                      loc: String = "x", endingAt last: Int = -1) -> [TrainingRow] {
        means.enumerated().map { index, mean in
            TrainingRow(loc: loc, localDay: day(last - (means.count - 1 - index)), target: target,
                        sumE: mean * Double(pairs), n: pairs, distinct: min(pairs, 24))
        }
    }

    private func alternating(_ a: Double, _ b: Double, days: Int) -> [Double] {
        (0..<days).map { $0 % 2 == 0 ? a : b }
    }

    private func makeStore(_ name: String) throws -> (BenchmarkStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyline-steady-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = t0
        return (BenchmarkStore(directory: dir, client: PR1HTTPClient(), now: { now }), dir)
    }

    // MARK: The spread

    func testTheSpreadIsTheSampleDeviationOfTheDailyMeans() throws {
        let means: [Double] = [0, 1, 0, 1, 0, 1, 0, 1]
        let spread = try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: rows(means)))
        XCTAssertEqual(spread, (2.0 / 7.0).squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(BiasCorrection.dailyErrorSpread(rows: rows([1.5, 1.5, 1.5, 1.5, 1.5, 1.5, 1.5])) ?? -1, 0, accuracy: 1e-12,
                       "the same error every day is a bias and nothing else")
    }

    func testTooFewDaysAreNotJudged() {
        XCTAssertEqual(BiasCorrection.spreadMinDays, 7)
        XCTAssertNil(BiasCorrection.dailyErrorSpread(rows: rows(alternating(9, -9, days: 6))))
        XCTAssertNotNil(BiasCorrection.dailyErrorSpread(rows: rows(alternating(9, -9, days: 7))))
        XCTAssertNil(BiasCorrection.dailyErrorSpread(rows: []))
        XCTAssertTrue(BiasCorrection.spreadPasses(rows: rows(alternating(9, -9, days: 6)), target: .h0to6),
                      "a spread that can't be judged yet holds nothing off")
    }

    func testADayCountsOnceHoweverManyPairsItHas() throws {
        let means = alternating(2, -1, days: 10)
        let even = try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: rows(means, pairs: 20)))
        var uneven = rows(means, pairs: 20)
        uneven[0].sumE *= 30; uneven[0].n *= 30
        uneven[5].sumE /= 20; uneven[5].n = 1
        XCTAssertEqual(try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: uneven)), even, accuracy: 1e-12)

        // Two rows for one day are one day: 30 pairs at +4 and 10 at −4 make a mean of +2.
        var split = rows(means, pairs: 20)
        split[0] = TrainingRow(loc: "x", localDay: split[0].localDay, target: .h0to6, sumE: 120, n: 30)
        split.append(TrainingRow(loc: "x", localDay: split[0].localDay, target: .h0to6, sumE: -40, n: 10))
        XCTAssertEqual(try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: split)), even, accuracy: 1e-12)
    }

    func testTheSameRowsGiveTheSameSpreadInAnyOrder() throws {
        let means: [Double] = [0.3, -1.7, 2.2, 0.9, -0.4, 3.1, -2.6, 0.05, 1.45, -0.85, 0.6]
        let ordered = rows(means)
        let first = try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: ordered))
        var random = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            let shuffled = ordered.shuffled(using: &random)
            XCTAssertEqual(BiasCorrection.dailyErrorSpread(rows: shuffled), first, "bit for bit")
        }
    }

    func testTimeOfDayRowsAndBrokenRowsAreNotRead() throws {
        let steady = rows([1, 1, 1, 1, 1, 1, 1, 1])
        var noisy = steady
        for (index, row) in steady.enumerated() {
            noisy.append(TrainingRow(loc: "x", localDay: row.localDay, target: .h0to6,
                                     sumE: index % 2 == 0 ? 90 : -90, n: 10, hourBlock: 12))
        }
        noisy.append(TrainingRow(loc: "x", localDay: day(-30), target: .h0to6, sumE: .nan, n: 5))
        noisy.append(TrainingRow(loc: "x", localDay: day(-31), target: .h0to6, sumE: 50, n: 0))
        XCTAssertEqual(try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: noisy)), 0, accuracy: 1e-12)
    }

    func testOnlyTheLastThreeWeeksCount() throws {
        XCTAssertEqual(BiasCorrection.spreadWindowDays, 21)
        // Nine wild days, then three calm weeks.
        let means = alternating(6, -6, days: 9) + [Double](repeating: 0.5, count: 21)
        XCTAssertEqual(try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: rows(means))), 0, accuracy: 1e-12)
        let oneWildDayLeft = alternating(6, -6, days: 9) + [Double](repeating: 0.5, count: 20)
        XCTAssertGreaterThan(try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: rows(oneWildDayLeft))), 1)
    }

    func testTheCorrectionIsHeldOffAboveTwoDegrees() throws {
        XCTAssertEqual(BiasCorrection.maxDailyErrorSpreadC, 2.0)
        // Means of mean ± a over an even number of days spread by a·√(n/(n−1)).
        let below = rows(alternating(0.5 + 1.8, 0.5 - 1.8, days: 8))
        let above = rows(alternating(0.5 + 1.9, 0.5 - 1.9, days: 8))
        XCTAssertEqual(try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: below)), 1.8 * (8.0 / 7.0).squareRoot(), accuracy: 1e-12)
        XCTAssertLessThan(try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: below)), 2)
        XCTAssertGreaterThan(try XCTUnwrap(BiasCorrection.dailyErrorSpread(rows: above)), 2)
        XCTAssertTrue(BiasCorrection.spreadPasses(rows: below, target: .h0to6))
        XCTAssertFalse(BiasCorrection.spreadPasses(rows: above, target: .h0to6))
        for target in [CorrectionTarget.h6to24, .day2, .day3plus] {
            XCTAssertFalse(BiasCorrection.spreadPasses(rows: above, target: target))
        }
        // A daily high or low has one error a day. Its spread is not judged.
        XCTAssertTrue(BiasCorrection.spreadPasses(rows: above, target: .dailyHigh))
        XCTAssertTrue(BiasCorrection.spreadPasses(rows: above, target: .dailyLow))
    }

    // MARK: The held-out check grades what is shown

    /// Twenty days of forecasts 2° warm before dawn and 2° cold in the afternoon. Over the whole day the
    /// error is nil, so the lead offset is nil; the two time-of-day offsets are what is on screen.
    private func nightAndAfternoon(pairsPerPart: Int = 10) -> (lead: [TrainingRow], parts: [TrainingRow], errors: [HeldOutError]) {
        var lead: [TrainingRow] = []
        var parts: [TrainingRow] = []
        var errors: [HeldOutError] = []
        for d in 0..<20 {
            lead.append(TrainingRow(loc: "x", localDay: day(d), target: .h6to24, sumE: 0, n: 2 * pairsPerPart))
            parts.append(TrainingRow(loc: "x", localDay: day(d), target: .h6to24, sumE: 2 * Double(pairsPerPart),
                                     n: pairsPerPart, hourBlock: 0))
            parts.append(TrainingRow(loc: "x", localDay: day(d), target: .h6to24, sumE: -2 * Double(pairsPerPart),
                                     n: pairsPerPart, hourBlock: 12))
            errors.append(HeldOutError(day: day(d), error: 2, localHour: 3))
            errors.append(HeldOutError(day: day(d), error: -2, localHour: 15))
        }
        return (lead, parts, errors)
    }

    func testAnOffsetThatOnlyTheTimeOfDayPartsCarryIsGradedAsShown() {
        let data = nightAndAfternoon()
        let prior = BiasCorrection.fastShrink
        let leadOnly = BiasCorrection.heldOutGain(rows: data.lead, pairErrors: data.errors, asOfDay: day(20),
                                                  halfLifeDays: BiasCorrection.fastHalfLifeDays, shrinkPrior: prior)
        XCTAssertEqual(leadOnly.days, BiasCorrection.autoOffWindowDays)
        XCTAssertEqual(leadOnly.gain, 0, accuracy: 1e-12, "the lead offset is nil, so grading it says the correction does nothing")
        XCTAssertFalse(BiasCorrection.heldOutOn(wasOn: false, days: leadOnly.days, gainC: leadOnly.gain))

        let shown = BiasCorrection.heldOutGain(rows: data.lead, pairErrors: data.errors, asOfDay: day(20),
                                               halfLifeDays: BiasCorrection.fastHalfLifeDays, shrinkPrior: prior,
                                               blockRows: data.parts)
        XCTAssertEqual(shown.days, leadOnly.days)
        XCTAssertEqual(shown.rawMAE ?? -1, 2, accuracy: 1e-12)
        // On day d each part's offset is 2 × d/(d + prior), taken off an error of 2.
        var expected = 0.0
        for d in 6..<20 { expected += 2 - 2 * Double(d) / (Double(d) + prior) }
        XCTAssertEqual(shown.corrMAE ?? -1, expected / 14, accuracy: 1e-9)
        XCTAssertGreaterThan(shown.gain, 0.5)
        XCTAssertTrue(BiasCorrection.heldOutOn(wasOn: false, days: shown.days, gainC: shown.gain))
    }

    func testAPartWithTooLittleBehindItIsGradedOnTheLeadOffset() {
        XCTAssertEqual(BiasCorrection.todMinDays, 4)
        XCTAssertEqual(BiasCorrection.todMinPairs, 40)
        // One pair a day in each part: 19 days at most, never 40 pairs.
        let thin = nightAndAfternoon(pairsPerPart: 1)
        let leadOnly = BiasCorrection.heldOutGain(rows: thin.lead, pairErrors: thin.errors, asOfDay: day(20),
                                                  shrinkPrior: BiasCorrection.fastShrink)
        let withParts = BiasCorrection.heldOutGain(rows: thin.lead, pairErrors: thin.errors, asOfDay: day(20),
                                                   shrinkPrior: BiasCorrection.fastShrink, blockRows: thin.parts)
        XCTAssertEqual(withParts, leadOnly)
    }

    func testPairsThatDoNotSayTheirHourAndCallsWithoutPartsGradeAsBefore() {
        let data = nightAndAfternoon()
        let warm = data.lead.map { TrainingRow(loc: "x", localDay: $0.localDay, target: .h6to24, sumE: 30, n: 20) }
        let unnamed = data.errors.map { HeldOutError(day: $0.day, error: 1.5) }
        let before = BiasCorrection.heldOutGain(rows: warm, pairErrors: unnamed, asOfDay: day(20),
                                                shrinkPrior: BiasCorrection.fastShrink)
        let after = BiasCorrection.heldOutGain(rows: warm, pairErrors: unnamed, asOfDay: day(20),
                                               shrinkPrior: BiasCorrection.fastShrink, blockRows: data.parts)
        XCTAssertEqual(after, before, "no hour, so the lead offset is all there is to grade")
        XCTAssertGreaterThan(before.gain, 0)
        XCTAssertNil(HeldOutError(day: day(0), error: 1).localHour)
    }

    func testAPartLearnsOnlyFromEarlierDays() {
        let data = nightAndAfternoon()
        var leaked = data.parts
        // The graded day's own row, and a later one, must not move that day's offset.
        leaked.append(TrainingRow(loc: "x", localDay: day(19), target: .h6to24, sumE: 9000, n: 10, hourBlock: 0))
        leaked.append(TrainingRow(loc: "x", localDay: day(25), target: .h6to24, sumE: -9000, n: 10, hourBlock: 12))
        let errors = data.errors.filter { $0.day == day(19) }
        let clean = BiasCorrection.heldOutGain(rows: data.lead, pairErrors: errors, asOfDay: day(20),
                                               shrinkPrior: BiasCorrection.fastShrink,
                                               blockRows: data.parts.filter { $0.localDay < day(19) })
        let dirty = BiasCorrection.heldOutGain(rows: data.lead, pairErrors: errors, asOfDay: day(20),
                                               shrinkPrior: BiasCorrection.fastShrink, blockRows: leaked)
        XCTAssertEqual(dirty, clean)
    }

    func testBetweenTwoPartsTheGradedOffsetIsTheLineBetweenThem() {
        let data = nightAndAfternoon()
        // 9 AM is the middle of a part with nothing learned: the lead offset, nil here.
        let morning = [HeldOutError(day: day(19), error: 1, localHour: 9)]
        let atNine = BiasCorrection.heldOutGain(rows: data.lead, pairErrors: morning, asOfDay: day(20),
                                                shrinkPrior: BiasCorrection.fastShrink, blockRows: data.parts)
        XCTAssertEqual(atNine.corrMAE ?? -1, 1, accuracy: 1e-12)
        // 6 AM is half way from the 3 AM offset to it.
        let dawn = [HeldOutError(day: day(19), error: 1, localHour: 6)]
        let atSix = BiasCorrection.heldOutGain(rows: data.lead, pairErrors: dawn, asOfDay: day(20),
                                               shrinkPrior: BiasCorrection.fastShrink, blockRows: data.parts)
        let night = -2 * 19 / (19 + BiasCorrection.fastShrink)
        XCTAssertEqual(atSix.corrMAE ?? -1, abs(1 + night / 2), accuracy: 1e-9)
    }

    func testTheLiveRefreshTurnsOnWhatTheShownOffsetsEarn() async throws {
        let (store, dir) = try makeStore("shown")
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = nightAndAfternoon()
        // Shift the twenty days to end yesterday.
        func moved(_ row: TrainingRow) -> TrainingRow {
            var row = row
            row.localDay = row.localDay.addingTimeInterval(-20 * 86400)
            return row
        }
        let errors = data.errors.map { HeldOutError(day: $0.day.addingTimeInterval(-20 * 86400), error: $0.error, localHour: $0.localHour) }
        await store.seedTraining(data.lead.map(moved) + data.parts.map(moved))
        _ = await store.refreshCorrections(key: "x", timeZoneIdentifier: "UTC", sitingOK: true,
                                           gradingErrors: [.h6to24: errors])
        let saved = await store.correctionEntry(loc: "x", target: .h6to24)
        let entry = try XCTUnwrap(saved)
        XCTAssertEqual(BiasCorrection.heldOutPhase(of: entry), .on, "graded on the lead offset alone this stayed off")
        XCTAssertEqual(entry.heldOutRawMAEC ?? -1, 2, accuracy: 1e-4)
        XCTAssertLessThan(entry.heldOutCorrMAEC ?? 9, 1.5)
        XCTAssertEqual(entry.appliedC, 0, accuracy: 1e-12, "the lead offset itself is nil")
        XCTAssertLessThan(entry.todAppliedC?["0"] ?? 0, 0, "warm before dawn: taken down")
        XCTAssertGreaterThan(entry.todAppliedC?["12"] ?? 0, 0, "cold in the afternoon: brought up")
    }

    // MARK: The spread, through the live refresh

    func testASteadyBiasIsCorrectedAndAChangeableOneIsNot() async throws {
        let (store, dir) = try makeStore("spread")
        defer { try? FileManager.default.removeItem(at: dir) }
        // Both run 1.5° warm on average, 20 days of 20 pairs. One does so every day; the other swings.
        let steady = rows([Double](repeating: 1.5, count: 20), loc: "steady")
        let swinging = rows(alternating(4, -1, days: 20), loc: "swinging")
        await store.seedTraining(steady + swinging)
        func errors(_ rows: [TrainingRow]) -> [HeldOutError] {
            rows.flatMap { row in (0..<4).map { _ in HeldOutError(day: row.localDay, error: row.sumE / Double(row.n)) } }
        }
        let on = await store.refreshCorrections(key: "steady", timeZoneIdentifier: "UTC", sitingOK: true,
                                                gradingErrors: [.h0to6: errors(steady)])
        let off = await store.refreshCorrections(key: "swinging", timeZoneIdentifier: "UTC", sitingOK: true,
                                                 gradingErrors: [.h0to6: errors(swinging)])
        XCTAssertLessThan(on[.h0to6] ?? 0, 0, "a steady warm bias is taken off")
        XCTAssertEqual(off[.h0to6] ?? -1, 0, "no steady part to take off")

        let steadySaved = await store.correctionEntry(loc: "steady", target: .h0to6)
        let steadyEntry = try XCTUnwrap(steadySaved)
        XCTAssertEqual(steadyEntry.spreadC ?? -1, 0, accuracy: 1e-9)
        XCTAssertFalse(steadyEntry.isUnsteady)

        let swingingSaved = await store.correctionEntry(loc: "swinging", target: .h0to6)
        let entry = try XCTUnwrap(swingingSaved)
        XCTAssertEqual(entry.spreadC ?? -1, 2.5 * (20.0 / 19.0).squareRoot(), accuracy: 1e-4)
        XCTAssertTrue(entry.isUnsteady)
        XCTAssertEqual(entry.appliedC, 0, accuracy: 1e-12)
        XCTAssertEqual(entry.targetC, 0, accuracy: 1e-12)
        XCTAssertNil(entry.todAppliedC)

        let log = await store.correctionsSnapshot().log.filter { $0.loc == "swinging" && $0.target == .h0to6 }
        XCTAssertEqual(log.filter { $0.reason == "daily error varies too much" }.map(\.state), ["off"])
        let steadyLog = await store.correctionsSnapshot().log.filter { $0.loc == "steady" }
        XCTAssertFalse(steadyLog.contains { $0.reason.contains("daily error") })

        // Asking again changes nothing and writes no second line.
        let again = await store.refreshCorrections(key: "swinging", timeZoneIdentifier: "UTC", sitingOK: true,
                                                   gradingErrors: [.h0to6: errors(swinging)])
        XCTAssertEqual(again[.h0to6] ?? -1, 0)
        let logAgain = await store.correctionsSnapshot().log.filter { $0.loc == "swinging" && $0.target == .h0to6 }
        XCTAssertEqual(logAgain, log)
    }

    func testADailyHighIsNotHeldOffByItsSpread() async throws {
        let (store, dir) = try makeStore("daily")
        defer { try? FileManager.default.removeItem(at: dir) }
        // One error a day, 2° warm on average and swinging by 3 either way.
        let highs = rows(alternating(5, -1, days: 30), pairs: 1, target: .dailyHigh)
        await store.seedTraining(highs)
        _ = await store.refreshCorrections(key: "x", timeZoneIdentifier: "UTC", sitingOK: true)
        let saved = await store.correctionEntry(loc: "x", target: .dailyHigh)
        let entry = try XCTUnwrap(saved)
        XCTAssertNil(entry.spreadC)
        XCTAssertFalse(entry.isUnsteady)
        let log = await store.correctionsSnapshot().log
        XCTAssertFalse(log.contains { $0.reason.contains("daily error") })
    }

    func testAnEntrySavedBeforeTheSpreadWasMeasuredDecodes() throws {
        let old = Data(#"{"loc":"x","target":"0-6h","appliedC":-0.4,"targetC":-0.6,"autoOff":false,"n":12}"#.utf8)
        let entry = try JSONDecoder().decode(CorrectionEntry.self, from: old)
        XCTAssertNil(entry.spreadC)
        XCTAssertFalse(entry.isUnsteady)
        XCTAssertEqual(entry.appliedC, -0.4)
        XCTAssertTrue(CorrectionEntry(loc: "x", target: .h0to6, spreadC: 2.0001).isUnsteady)
        XCTAssertFalse(CorrectionEntry(loc: "x", target: .h0to6, spreadC: 2.0).isUnsteady)
    }

    // MARK: What the Accuracy screen says

    func testTheStatusLineSaysWhyItIsOff() {
        let entry = CorrectionEntry(loc: "x", target: .h0to6, spreadC: 2.6)
        func line(gated: Bool = true, siting: Bool = true, switchOn: Bool = true, unsteady: Bool = true,
                  _ entry: CorrectionEntry) -> String {
            BiasCorrection.statusLine(entry: entry, gated: gated, sitingOK: siting, switchOn: switchOn, nDays: 20,
                                      units: { $0 }, target: .h0to6, nPairs: 400, unsteady: unsteady)
        }
        XCTAssertEqual(line(entry), BiasCorrection.offUnsteady)
        XCTAssertEqual(BiasCorrection.offUnsteady, "off: error varies too much day to day")
        // Whatever came first still does.
        XCTAssertEqual(line(switchOn: false, entry), "off: switched off")
        XCTAssertEqual(line(siting: false, entry), BiasCorrection.offStation)
        XCTAssertEqual(line(gated: false, entry), "off (20/7 days · 400/300 pairs)")
        // It is said before "paused": the held-out check graded an offset that is not applied.
        var paused = entry
        paused.autoOff = true
        XCTAssertEqual(line(paused), BiasCorrection.offUnsteady)
        XCTAssertEqual(line(unsteady: false, paused), BiasCorrection.autoOffLine)
        XCTAssertTrue(line(unsteady: false, CorrectionEntry(loc: "x", target: .h0to6, appliedC: -0.5))
            .hasPrefix("correction in use"))
    }

    func testTheVerifierReportsAChangeableCityAsOff() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyline-steady-verifier-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(t0)
        let verifier = ForecastVerifier(directory: dir, client: PR1HTTPClient(), now: { clock.now })
        // Twenty finished days of hourly pairs three hours ahead: 4° warm one day, 1° cold the next.
        var pairs: [VerifiedRecord] = []
        for d in 1...20 {
            let error: Double = d % 2 == 0 ? 4 : -1
            for h in 0..<24 {
                let valid = day(-d).addingTimeInterval(Double(h) * 3600)
                let values: [String: SourceValues] = [VerificationSource.blend.rawValue: SourceValues(t: 10 + error)]
                pairs.append(VerifiedRecord(
                    ForecastRecord(loc: "x", issued: valid.addingTimeInterval(-3 * 3600), valid: valid, f: values),
                    ObservedHour(t: 10)))
            }
        }
        await verifier.testingSeedVerified(pairs)
        let station = MetarStationPick(stationID: "KXXX", coordinate: Coordinate(latitude: 40, longitude: -74),
                                       elevationM: 10, distanceKm: 5, elevationDeltaM: 0, pickedAt: t0)
        await verifier.seedBenchmark(station: station, key: "x", cityElevationM: 10)
        let offsets = await verifier.corrections("x", timeZoneIdentifier: "UTC", cityElevationM: 10)
        XCTAssertEqual(offsets[.h0to6] ?? -1, 0)
        let statuses = await verifier.correctionStatuses("x")
        let status = try XCTUnwrap(statuses.first { $0.target == .h0to6 })
        XCTAssertEqual(status.nPairs, 480)
        XCTAssertEqual(status.line, BiasCorrection.offUnsteady)
    }

    // MARK: The prior

    func testThePriorTheLiveCorrectionShrinksWith() {
        XCTAssertEqual(BiasCorrection.fastShrink, 6, "see the note at the constant before changing it")
        XCTAssertEqual(ForecastReplay.Options().shrinkPrior, BiasCorrection.fastShrink, "the replay follows the app")
        XCTAssertEqual(BiasCorrection.shrink, 40, "the slow prior older callers default to has not moved")
        // Ten days of a steady 1.2° bias: 10/(10 + 6) of it is taken off.
        let ten = rows([Double](repeating: 1.2, count: 10))
        let estimate = BiasCorrection.estimate(rows: ten, asOf: day(0), halfLifeDays: BiasCorrection.fastHalfLifeDays,
                                               shrinkPrior: BiasCorrection.fastShrink)
        XCTAssertEqual(estimate.targetC, 1.2 * 10 / 16, accuracy: 1e-12)
        XCTAssertEqual(estimate.n, 10)
    }

    // MARK: The replay knows both rules

    func testTheReplayAppliesTheSameTwoRules() {
        XCTAssertEqual(ForecastReplay.BiasGate.live,
                       ForecastReplay.BiasGate(heldOut: true, heldOutGradesTimeOfDay: true,
                                               maxDailyErrorSpreadC: BiasCorrection.maxDailyErrorSpreadC))
        XCTAssertEqual(ForecastReplay.Options().biasGate, .live)

        // One place, 24 days, a forecast every hour four hours ahead. The blend's only input runs 5° warm two
        // days in three and 2° cold on the third: warm on average, with nothing steady about it.
        let start = Date(timeIntervalSince1970: 1_800_000_000 - 1_800_000_000.truncatingRemainder(dividingBy: 86400))
        let late = start.addingTimeInterval(14 * 86400)
        var records: [VerifiedRecord] = []
        var uncorrected: [Double] = []
        for d in 0..<24 {
            let error: Double = d % 3 == 2 ? -2 : 5
            for h in 0..<24 {
                let valid = start.addingTimeInterval(Double(d) * 86400 + Double(h) * 3600)
                let values: [String: SourceValues] = [VerificationSource.ecmwf.rawValue: SourceValues(t: 10 + error),
                                                     VerificationSource.blend.rawValue: SourceValues(t: 10 + error)]
                records.append(VerifiedRecord(
                    ForecastRecord(loc: "51.5000,-0.1200", issued: valid.addingTimeInterval(-4 * 3600), valid: valid, f: values),
                    ObservedHour(t: 10)))
                if valid >= late { uncorrected.append(abs(error)) }
            }
        }
        let shownAsIs = uncorrected.reduce(0, +) / Double(uncorrected.count)
        let counts = ForecastReplay.evaluate(records, options: ForecastReplay.Options(scoreFrom: late, biasGate: .countsOnly))
        let spreadOnly = ForecastReplay.evaluate(records, options: ForecastReplay.Options(
            scoreFrom: late, biasGate: ForecastReplay.BiasGate(heldOut: false, heldOutGradesTimeOfDay: false,
                                                             maxDailyErrorSpreadC: BiasCorrection.maxDailyErrorSpreadC)))
        let live = ForecastReplay.evaluate(records, options: ForecastReplay.Options(scoreFrom: late))
        XCTAssertEqual(counts.tempPairs, 240)
        XCTAssertEqual(spreadOnly.newTempMAEC, shownAsIs, accuracy: 1e-9, "held off: the forecast is shown as it was")
        XCTAssertEqual(live.newTempMAEC, shownAsIs, accuracy: 1e-9)
        XCTAssertGreaterThan(abs(counts.newTempMAEC - shownAsIs), 0.05, "on the day and pair counts alone an offset is applied")
        XCTAssertEqual(counts.oldTempMAEC, spreadOnly.oldTempMAEC, "the old policy has neither rule")
    }
}
