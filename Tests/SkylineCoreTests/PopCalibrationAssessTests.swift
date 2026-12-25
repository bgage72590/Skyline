import Foundation
import XCTest
@testable import SkylineCore

/// `PopCalibration.assess` runs after every batch of checked forecasts. It used to filter and copy every
/// record of the city, and fit again, for each day of the history, then keep the last 14 days. It now reads the
/// records once and fits only the days that count. These tests hold it to the plain way's numbers, bit for bit.
final class PopCalibrationAssessTests: XCTestCase {

    // MARK: Parity

    func testSameAnswerAsThePlainCalculationInEveryTimeZone() throws {
        // New York and London change their clocks inside the window; Kathmandu is 5 h 45 min off UTC.
        let zones = ["America/New_York", "America/Phoenix", "Pacific/Honolulu", "America/St_Johns",
                     "Europe/London", "Asia/Kathmandu", "Pacific/Kiritimati"]
        for (n, id) in zones.enumerated() {
            let tz = try XCTUnwrap(TimeZone(identifier: id))
            let now = Date(timeIntervalSince1970: 1_762_000_000 + Double(n) * 4_321)
            var random = SeededRandom(seed: UInt64(100 + n))
            let records = city(days: 24, now: now, random: &random).shuffled(using: &random)
            let plain = PlainCalibration.assess(records: records, timeZone: tz, now: now)
            let new = PopCalibration.assess(records: records, timeZone: tz, now: now)
            XCTAssertEqual(new, plain, id)
            XCTAssertGreaterThan(new.gradedDays, 7, "\(id): the case must reach the graded part")
        }
    }

    func testSameAnswerForThinPatchyAndUnusableHistories() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let now = Date(timeIntervalSince1970: 1_781_000_000)
        var random = SeededRandom(seed: 7)

        // Nothing at all, nothing usable, and only today's hours.
        assertParity([], tz, now)
        assertParity(city(days: 10, now: now, random: &random).map { rec in
            var rec = rec
            rec.o.wet = nil
            return rec
        }, tz, now)
        assertParity(city(days: 10, now: now, random: &random).filter { $0.r.valid > now.addingTimeInterval(-6 * 3600) }, tz, now)

        // Every length from "no training yet" to a full window, so the day training starts is covered.
        for days in 1...22 {
            assertParity(city(days: days, now: now, random: &random), tz, now, "\(days) days")
        }

        // Whole days missing, days with only unusable rows, and a city that never sees rain.
        let gappy = city(days: 30, now: now, random: &random).filter { Int($0.r.valid.timeIntervalSince1970 / 86400) % 3 != 0 }
        assertParity(gappy, tz, now)
        let muted = city(days: 25, now: now, random: &random).map { rec in
            var rec = rec
            if Int(rec.r.valid.timeIntervalSince1970 / 86400) % 4 == 1 { rec.o.wet = nil }
            return rec
        }
        assertParity(muted, tz, now)
        let dry = city(days: 25, now: now, random: &random).map { rec in
            var rec = rec
            rec.o.wet = false
            return rec
        }
        assertParity(dry, tz, now)
        XCTAssertEqual(PopCalibration.assess(records: dry, timeZone: tz, now: now).gradedDays, 0)
    }

    func testFitForOneDayMatchesThePlainCalculation() throws {
        let now = Date(timeIntervalSince1970: 1_781_000_000)
        var random = SeededRandom(seed: 21)
        let records = city(days: 20, now: now, random: &random).shuffled(using: &random)
        for back in [0.0, 1, 5, 12, 40] {
            let asOf = now.addingTimeInterval(-back * 86400)
            // The plain way sees only the rows before the day: the hours after it must not reach the weights.
            let plain = PlainCalibration.prepare(records.filter { $0.r.valid < asOf }, asOf: asOf)
            let new = PopCalibration.prepare(records, asOf: asOf)
            XCTAssertEqual(new.x, plain.x)
            XCTAssertEqual(new.lead, plain.lead)
            XCTAssertEqual(new.y, plain.y)
            XCTAssertEqual(new.w, plain.w)
            XCTAssertEqual(new.pairs, plain.pairs)
            XCTAssertEqual(new.wetHours, plain.wetHours)
            let plainFit = PopCalibration.fit(x: plain.x, lead: plain.lead, y: plain.y, w: plain.w)
            let newFit = PopCalibration.fitAsOf(records: records, asOf: asOf)
            XCTAssertEqual(newFit.curve, plainFit.curve)
            XCTAssertEqual(newFit.ok, plainFit.ok)
        }
    }

    // MARK: Cost

    /// The history grew the cost with (days × records). Compared with the plain calculation in the same process,
    /// so a busy machine slows both.
    func testLongHistoryCostsAFractionOfThePlainCalculation() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = Date(timeIntervalSince1970: 1_781_000_000)
        var random = SeededRandom(seed: 3)
        let records = city(days: 60, now: now, random: &random)
        var plain: PopCalibration.Assessment?
        var new: PopCalibration.Assessment?
        let plainCost = cpuSeconds { plain = PlainCalibration.assess(records: records, timeZone: tz, now: now) }
        let newCost = cpuSeconds { new = PopCalibration.assess(records: records, timeZone: tz, now: now) }
        XCTAssertEqual(new, plain)
        XCTAssertEqual(new?.gradedDays, PopCalibration.heldOutWindow)
        XCTAssertLessThan(newCost, plainCost / 2, "new \(newCost) s, plain \(plainCost) s")
    }

    // MARK: Helpers

    private func assertParity(_ records: [VerifiedRecord], _ tz: TimeZone, _ now: Date, _ label: String = "",
                              line: UInt = #line) {
        XCTAssertEqual(PopCalibration.assess(records: records, timeZone: tz, now: now),
                       PlainCalibration.assess(records: records, timeZone: tz, now: now), label, line: line)
    }

    /// Hourly rain chances for `days` days up to a few hours past `now`, a few leads each: some rows have no
    /// chance, no outcome, or a chance that isn't a number.
    private func city(days: Int, now: Date, random: inout SeededRandom) -> [VerifiedRecord] {
        let top = (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600
        var out: [VerifiedRecord] = []
        for hour in -4..<(days * 24) {
            let valid = Date(timeIntervalSince1970: top - Double(hour) * 3600)
            let raining = Double.random(in: 0..<1, using: &random) < 0.2
            for lead in [2.0, 9, 30] {
                var blend = SourceValues(t: 10, pop: Double.random(in: 0..<100, using: &random) * (raining ? 1 : 0.6))
                var wet: Bool? = raining
                switch Int.random(in: 0..<40, using: &random) {
                case 0: blend.pop = nil
                case 1: blend.pop = .nan
                case 2: wet = nil
                default: break
                }
                let r = ForecastRecord(loc: "40.7128,-74.0060", issued: valid.addingTimeInterval(-lead * 3600), valid: valid,
                                       f: ["blend": blend, "gfs": SourceValues(t: 11, pop: 5)])
                out.append(VerifiedRecord(r, ObservedHour(t: 10, w: nil, wet: wet)))
            }
        }
        return out
    }

    private func cpuSeconds(_ work: () -> Void) -> Double {
        let start = clock()
        work()
        return Double(clock() - start) / Double(CLOCKS_PER_SEC)
    }
}

/// The calculation done the plain way, as the yardstick: every record of the city filtered, copied and fitted
/// again for each day of the history. It was the app's own way up to build 300; the numbers it works out
/// (the fit with a lead term, an hour's rows sharing one weight) are today's.
private enum PlainCalibration {
    static func assess(records: [VerifiedRecord], timeZone: TimeZone, now: Date) -> PopCalibration.Assessment {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let today = cal.startOfDay(for: now)
        let days = Set(records.map { cal.startOfDay(for: $0.r.valid) }).filter { $0 < today }.sorted()
        var graded: [(pairs: Int, raw: Double, cal: Double)] = []
        for day in days {
            let train = records.filter { $0.r.valid < day }
            let prepared = prepare(train, asOf: day)
            guard prepared.wetHours >= PopCalibration.minWetHours, prepared.pairs >= PopCalibration.minPairs else { continue }
            let fitted = PopCalibration.fit(x: prepared.x, lead: prepared.lead, y: prepared.y, w: prepared.w)
            guard fitted.ok else { continue }
            let scored = score(records.filter { cal.startOfDay(for: $0.r.valid) == day }, curve: fitted.curve)
            guard scored.n > 0 else { continue }
            graded.append((pairs: scored.n, raw: scored.raw, cal: scored.cal))
        }
        let window = graded.suffix(PopCalibration.heldOutWindow)
        let pairs = window.reduce(0) { $0 + $1.pairs }
        let sumRaw = window.reduce(0.0) { $0 + $1.raw }
        let sumCal = window.reduce(0.0) { $0 + $1.cal }
        let gain = pairs > 0 ? (sumRaw - sumCal) / Double(pairs) : 0
        let todayTrain = prepare(records.filter { $0.r.valid < today }, asOf: today)
        let ready = todayTrain.wetHours >= PopCalibration.minWetHours && todayTrain.pairs >= PopCalibration.minPairs
        let todayFit = ready ? PopCalibration.fit(x: todayTrain.x, lead: todayTrain.lead, y: todayTrain.y, w: todayTrain.w)
                             : (curve: .identity, ok: false)
        return PopCalibration.Assessment(
            fitA: todayFit.curve.a, fitB: todayFit.curve.b, fitLead: todayFit.curve.lead, fitOK: todayFit.ok && ready,
            trainingReady: ready, trainWetHours: todayTrain.wetHours, trainPairs: todayTrain.pairs,
            gradedDays: window.count, windowPairs: pairs, gain: gain,
            meanRaw: pairs > 0 ? sumRaw / Double(pairs) : 0,
            meanCal: pairs > 0 ? sumCal / Double(pairs) : 0)
    }

    static func prepare(_ records: [VerifiedRecord], asOf: Date) -> PopCalibration.Prepared {
        func usable(_ rec: VerifiedRecord) -> (pop: Double, wet: Bool)? {
            guard let pop = rec.r.values(.blend)?.pop, pop.isFinite, let wet = rec.o.wet else { return nil }
            return (pop, wet)
        }
        // An hour's usable rows share one weight.
        var rowsOfHour: [Date: Int] = [:]
        for rec in records where usable(rec) != nil { rowsOfHour[rec.r.valid, default: 0] += 1 }
        var x: [Double] = []
        var lead: [Double] = []
        var y: [Double] = []
        var w: [Double] = []
        var wetHours = Set<Int>()
        for rec in records where rec.r.valid < asOf {
            guard let row = usable(rec) else { continue }
            let weight = PopWeightLearner.ageWeight(valid: rec.r.valid, asOf: asOf)
            guard weight.isFinite, weight > 0 else { continue }
            x.append(PopCalibration.logit(row.pop))
            lead.append(PopCalibration.leadTerm(rec.r.leadHours))
            y.append(row.wet ? 1 : 0)
            w.append(weight * (1 / Double(rowsOfHour[rec.r.valid] ?? 1)))
            if row.wet { wetHours.insert(Int(rec.r.valid.timeIntervalSince1970 / 3600)) }
        }
        return PopCalibration.Prepared(x: x, lead: lead, y: y, w: w, pairs: x.count, wetHours: wetHours.count)
    }

    private static func score(_ records: [VerifiedRecord], curve: PopCurve) -> (n: Int, raw: Double, cal: Double) {
        var n = 0
        var raw = 0.0
        var cal = 0.0
        for rec in records {
            guard let pop = rec.r.values(.blend)?.pop, pop.isFinite, let wet = rec.o.wet else { continue }
            let y = wet ? 1.0 : 0.0
            let pr = min(1, max(0, pop / 100))
            let pc = PopCalibration.apply(pop, curve: curve, leadHours: rec.r.leadHours) / 100
            raw += (pr - y) * (pr - y)
            cal += (pc - y) * (pc - y)
            n += 1
        }
        return (n, raw, cal)
    }
}

/// SplitMix64: the same "random" history on every run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
