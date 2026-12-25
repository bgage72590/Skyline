import Foundation
import XCTest
@testable import SkylineCore

/// Four changes to the rain-chance calibration: the curve knows how far ahead the hour is, a strong city
/// reaches its fit sooner, an hour forecast at 21 leads is one hour of evidence, and nothing jumps at 1%.
final class PopCalibrationRefinementTests: XCTestCase {
    private let key = "64.8400,-147.7200"
    private let start = SyntheticReply.midnight
    /// About the curve Fairbanks earned: every low chance comes out higher.
    private let northern = PopCurve(a: 0.17, b: 0.6)

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: RainLearning.Switch.calibrationDefaultsKey)
        super.tearDown()
    }

    // MARK: The lead term

    func testTheLeadTermIsTheLogOfTheHoursAheadInsideTheCheckedLeads() {
        XCTAssertEqual(PopCalibration.leadTerm(16), 0, accuracy: 1e-15)
        XCTAssertEqual(PopCalibration.leadTerm(1), log(2.0 / 17), accuracy: 1e-12)
        XCTAssertEqual(PopCalibration.leadTerm(120), log(121.0 / 17), accuracy: 1e-12)
        XCTAssertEqual(PopCalibration.leadTerm(1), -2.14, accuracy: 0.01)
        XCTAssertEqual(PopCalibration.leadTerm(120), 1.96, accuracy: 0.01)
        // The checked leads are the ones the app records, and the term is held inside them.
        XCTAssertEqual(Double(ForecastSampler.leads.min() ?? 0), PopCalibration.leadMinHours)
        XCTAssertEqual(Double(ForecastSampler.leads.max() ?? 0), PopCalibration.leadMaxHours)
        XCTAssertEqual(PopCalibration.leadTerm(0), PopCalibration.leadTerm(1))
        XCTAssertEqual(PopCalibration.leadTerm(-7), PopCalibration.leadTerm(1), "an hour under way is an hour ahead")
        XCTAssertEqual(PopCalibration.leadTerm(240), PopCalibration.leadTerm(120), "days 6 to 10 are day 5")
        XCTAssertEqual(PopCalibration.leadTerm(.nan), 0)
        XCTAssertEqual(PopCalibration.leadTerm(.infinity), 0)
        var previous = PopCalibration.leadTerm(1)
        for lead in ForecastSampler.leads.dropFirst() {
            let term = PopCalibration.leadTerm(Double(lead))
            XCTAssertGreaterThan(term, previous, "\(lead)")
            previous = term
        }
        // Quick over the first hours, slow over the later days.
        XCTAssertGreaterThan(PopCalibration.leadTerm(6) - PopCalibration.leadTerm(1),
                             PopCalibration.leadTerm(120) - PopCalibration.leadTerm(60))
    }

    func testACurveWithALeadTermMovesTheFarHoursAndTheNearOnesApart() {
        let curve = PopCurve(a: 0.2, b: 0.9, lead: 0.5)
        let flat = PopCurve(a: 0.2, b: 0.9)
        for pop in [3.0, 20, 50, 80, 97] {
            // At the pivot the lead term is nothing, and `a` and `b` are the whole curve.
            XCTAssertEqual(PopCalibration.apply(pop, curve: curve, leadHours: PopCalibration.leadPivotHours),
                           PopCalibration.apply(pop, curve: flat, leadHours: 3), accuracy: 1e-12)
            XCTAssertEqual(PopCalibration.apply(pop, a: 0.2, b: 0.9),
                           PopCalibration.apply(pop, curve: flat, leadHours: 77), accuracy: 1e-12)
            var previous = -1.0
            for lead in ForecastSampler.leads {
                let value = PopCalibration.apply(pop, curve: curve, leadHours: Double(lead))
                XCTAssertGreaterThan(value, previous, "\(pop) at \(lead) h")
                previous = value
                XCTAssertEqual(PopCalibration.apply(pop, curve: flat, leadHours: Double(lead)),
                               PopCalibration.apply(pop, curve: flat, leadHours: 16), accuracy: 1e-12)
            }
            // Below zero it runs the other way.
            let falling = PopCurve(a: 0.2, b: 0.9, lead: -0.5)
            XCTAssertGreaterThan(PopCalibration.apply(pop, curve: falling, leadHours: 2),
                                 PopCalibration.apply(pop, curve: falling, leadHours: 72))
        }
        // The bound: a whole unit moves an even chance to about 88% five days out and 11% in the next hour.
        XCTAssertEqual(PopCalibration.maxLead, 1)
        XCTAssertEqual(PopCalibration.apply(50, curve: PopCurve(lead: 1), leadHours: 120), 87.7, accuracy: 0.1)
        XCTAssertEqual(PopCalibration.apply(50, curve: PopCurve(lead: 1), leadHours: 1), 10.5, accuracy: 0.1)
        XCTAssertEqual(PopCurve.identity, PopCurve(a: 0, b: 1, lead: 0))
        XCTAssertTrue(PopCurve(a: 1, b: 1, lead: 0.2).isFinite)
        XCTAssertFalse(PopCurve(a: 1, b: 1, lead: .nan).isFinite)
    }

    /// Rows whose outcomes are exactly what a known curve says: each chance at each lead, wet with the
    /// curve's probability and dry with the rest.
    private func rows(from truth: PopCurve, pops: [Double] = [2, 5, 10, 20, 35, 50, 65, 80, 95],
                      leads: [Double] = ForecastSampler.leads.map(Double.init),
                      scale: Double = 1) -> (x: [Double], lead: [Double], y: [Double], w: [Double]) {
        var x: [Double] = [], lead: [Double] = [], y: [Double] = [], w: [Double] = []
        for pop in pops {
            for hours in leads {
                let p = PopCalibration.apply(pop, curve: truth, leadHours: hours) / 100
                for (outcome, weight) in [(1.0, p), (0.0, 1 - p)] {
                    x.append(PopCalibration.logit(pop))
                    lead.append(PopCalibration.leadTerm(hours))
                    y.append(outcome)
                    w.append(weight * scale)
                }
            }
        }
        return (x, lead, y, w)
    }

    func testTheFitFindsALeadEffect() {
        let truth = PopCurve(a: 0.2, b: 0.8, lead: 0.5)
        let data = rows(from: truth)
        // With next to no ridge the fit is the curve the outcomes came from.
        let free = PopCalibration.fit(x: data.x, lead: data.lead, y: data.y, w: data.w, kappa: 1e-9)
        XCTAssertTrue(free.ok)
        XCTAssertEqual(free.curve.a, truth.a, accuracy: 1e-6)
        XCTAssertEqual(free.curve.b, truth.b, accuracy: 1e-6)
        XCTAssertEqual(free.curve.lead, truth.lead, accuracy: 1e-6)
        // The live ridge holds every coefficient toward the identity, the lead's toward none.
        let live = PopCalibration.fit(x: data.x, lead: data.lead, y: data.y, w: data.w)
        XCTAssertTrue(live.ok)
        XCTAssertGreaterThan(live.curve.lead, 0.05)
        XCTAssertLessThan(live.curve.lead, truth.lead)
        XCTAssertGreaterThan(live.curve.b, truth.b)
        XCTAssertLessThan(live.curve.b, 1)
        // More of the same evidence, and the ridge gives way.
        let heavy = rows(from: truth, scale: 50)
        let sure = PopCalibration.fit(x: heavy.x, lead: heavy.lead, y: heavy.y, w: heavy.w)
        XCTAssertGreaterThan(sure.curve.lead, live.curve.lead)
        XCTAssertEqual(sure.curve.lead, truth.lead, accuracy: 0.02)
        // The curve without a lead term can't say it: it is worse on these rows than the one with.
        let reference = PopCalibration.fit(x: heavy.x, y: heavy.y, w: heavy.w, kappa: PopCalibration.kappa)
        func loss(_ curve: PopCurve) -> Double {
            var sum = 0.0
            for i in heavy.x.indices {
                let z = curve.a + curve.b * heavy.x[i] + curve.lead * heavy.lead[i]
                let p = 1 / (1 + exp(-z))
                sum += heavy.w[i] * (p - heavy.y[i]) * (p - heavy.y[i])
            }
            return sum
        }
        XCTAssertLessThan(loss(sure.curve), loss(PopCurve(a: reference.a, b: reference.b)) - 1)
        // And where the truth has no lead effect, the fit finds none.
        let plain = rows(from: PopCurve(a: -0.3, b: 1.2), scale: 50)
        let none = PopCalibration.fit(x: plain.x, lead: plain.lead, y: plain.y, w: plain.w)
        XCTAssertEqual(none.curve.lead, 0, accuracy: 1e-3)
        XCTAssertEqual(none.curve.a, -0.3, accuracy: 0.02)
        XCTAssertEqual(none.curve.b, 1.2, accuracy: 0.02)
    }

    func testWithEveryRowAtThePivotTheFitIsTheReferenceFit() {
        var random = SeededRandom(seed: 9)
        var x: [Double] = [], y: [Double] = [], w: [Double] = []
        for _ in 0..<400 {
            let pop = Double.random(in: 0...100, using: &random)
            x.append(PopCalibration.logit(pop))
            y.append(Double.random(in: 0...1, using: &random) < 0.1 + pop / 200 ? 1 : 0)
            w.append(Double.random(in: 0.05...1, using: &random))
        }
        let pivot = Array(repeating: PopCalibration.leadTerm(PopCalibration.leadPivotHours), count: x.count)
        for kappa in [1.0, 20, 100] {
            let reference = PopCalibration.fit(x: x, y: y, w: w, kappa: kappa)
            let live = PopCalibration.fit(x: x, lead: pivot, y: y, w: w, kappa: kappa)
            XCTAssertTrue(reference.ok && live.ok)
            XCTAssertEqual(live.curve.a, reference.a, accuracy: 1e-9, "\(kappa)")
            XCTAssertEqual(live.curve.b, reference.b, accuracy: 1e-9, "\(kappa)")
            XCTAssertEqual(live.curve.lead, 0, "\(kappa)")
        }
        XCTAssertEqual(PopCalibration.kappa, 20)
    }

    func testTheLeadCoefficientIsHeldLikeTheOthers() {
        // Far hours always wet, near hours never: the term runs to its bound and stops there.
        var x: [Double] = [], lead: [Double] = [], y: [Double] = [], w: [Double] = []
        for i in 0..<400 {
            let far = i % 2 == 0
            x.append(PopCalibration.logit(30))
            lead.append(PopCalibration.leadTerm(far ? 96 : 2))
            y.append(far ? 1 : 0)
            w.append(1)
        }
        let rising = PopCalibration.fit(x: x, lead: lead, y: y, w: w, kappa: 0.01)
        XCTAssertTrue(rising.ok)
        XCTAssertEqual(rising.curve.lead, PopCalibration.maxLead)
        let falling = PopCalibration.fit(x: x, lead: lead, y: y.map { 1 - $0 }, w: w, kappa: 0.01)
        XCTAssertEqual(falling.curve.lead, -PopCalibration.maxLead)
        for fitted in [rising, falling] {
            XCTAssertTrue((-3.0...3.0).contains(fitted.curve.a))
            XCTAssertTrue((0.25...2.5).contains(fitted.curve.b))
        }
        // Two rows can't move it far from none.
        let few = PopCalibration.fit(x: Array(x.prefix(2)), lead: Array(lead.prefix(2)), y: Array(y.prefix(2)),
                                     w: Array(w.prefix(2)))
        XCTAssertTrue(few.ok)
        XCTAssertGreaterThan(few.curve.lead, 0)
        XCTAssertLessThan(few.curve.lead, 0.15)
        XCTAssertLessThan(abs(few.curve.a), 0.15)
    }

    func testRowsTheFitCannotUseAreDroppedAndNothingToFitIsTheIdentity() {
        let data = rows(from: PopCurve(a: 0.3, b: 0.7, lead: -0.4))
        let clean = PopCalibration.fit(x: data.x, lead: data.lead, y: data.y, w: data.w)
        var x = data.x, lead = data.lead, y = data.y, w = data.w
        for bad in [(Double.nan, 0.0, 1.0, 1.0), (0.5, .infinity, 1, 1), (0.5, 0, .nan, 1), (0.5, 0, 1, .nan),
                    (0.5, 0, 1, 0), (0.5, 0, 1, -3)] {
            x.insert(bad.0, at: 7)
            lead.insert(bad.1, at: 7)
            y.insert(bad.2, at: 7)
            w.insert(bad.3, at: 7)
        }
        let dirty = PopCalibration.fit(x: x, lead: lead, y: y, w: w)
        XCTAssertEqual(dirty.curve, clean.curve)
        XCTAssertTrue(dirty.ok)
        // Columns of different lengths are read as far as the shortest.
        let short = PopCalibration.fit(x: data.x, lead: Array(data.lead.prefix(40)), y: data.y, w: data.w)
        let cut = PopCalibration.fit(x: Array(data.x.prefix(40)), lead: Array(data.lead.prefix(40)),
                                     y: Array(data.y.prefix(40)), w: Array(data.w.prefix(40)))
        XCTAssertEqual(short.curve, cut.curve)

        let empty = PopCalibration.fit(x: [], lead: [], y: [], w: [])
        XCTAssertFalse(empty.ok)
        XCTAssertEqual(empty.curve, .identity)
        let weightless = PopCalibration.fit(x: [0.1, 0.2], lead: [0, 1], y: [1, 0], w: [0, 0])
        XCTAssertFalse(weightless.ok)
        XCTAssertEqual(weightless.curve, .identity)
        // With no ridge, rows that share one lead can't tell the lead term from the intercept.
        let oneLead = PopCalibration.fit(x: data.x, lead: Array(repeating: 0.7, count: data.x.count), y: data.y, w: data.w, kappa: 0)
        XCTAssertFalse(oneLead.ok)
        XCTAssertEqual(oneLead.curve, .identity)
        XCTAssertNil(PopCalibration.solve(h00: 1, h01: 2, h02: 0.7, h11: 5, h12: 1.4, h22: 0.49, ga: 1, gb: 1, gc: 1))
        // The ridge settles it.
        let ridged = PopCalibration.fit(x: data.x, lead: Array(repeating: 0.7, count: data.x.count), y: data.y, w: data.w)
        XCTAssertTrue(ridged.ok)
        XCTAssertTrue(ridged.curve.isFinite)
        let solved = PopCalibration.solve(h00: 4, h01: 1, h02: 0, h11: 3, h12: 1, h22: 2, ga: 9, gb: 6.5, gc: 4)
        XCTAssertEqual(solved?.0 ?? .nan, 2, accuracy: 1e-12)
        XCTAssertEqual(solved?.1 ?? .nan, 1, accuracy: 1e-12)
        XCTAssertEqual(solved?.2 ?? .nan, 1.5, accuracy: 1e-12)
    }

    // MARK: An hour is one outcome

    /// One checked forecast of `valid`, issued `lead` hours before.
    private func row(_ valid: Date, lead: Double, pop: Double?, wet: Bool?) -> VerifiedRecord {
        VerifiedRecord(ForecastRecord(loc: key, issued: valid.addingTimeInterval(-lead * 3600), valid: valid,
                                      f: [VerificationSource.blend.rawValue: SourceValues(pop: pop)]),
                       ObservedHour(wet: wet))
    }

    func testAnHoursRowsShareOneWeight() {
        let asOf = start.addingTimeInterval(10 * 86400)
        let soaked = start.addingTimeInterval(3 * 3600), shower = start.addingTimeInterval(5 * 86400)
        let patchy = start.addingTimeInterval(8 * 86400 + 1800)
        var records = ForecastSampler.leads.map { row(soaked, lead: Double($0), pop: 60, wet: true) }
        records.append(row(shower, lead: 6, pop: 40, wet: true))
        // Four rows, two of them no use to a fit: no chance, and no word on rain.
        records += [row(patchy, lead: 1, pop: 20, wet: false), row(patchy, lead: 3, pop: nil, wet: false),
                    row(patchy, lead: 12, pop: 30, wet: nil), row(patchy, lead: 24, pop: 25, wet: false)]
        // Not yet happened as of the fit.
        records.append(row(asOf.addingTimeInterval(3600), lead: 2, pop: 90, wet: true))

        let prepared = PopCalibration.prepare(records, asOf: asOf)
        XCTAssertEqual(prepared.pairs, 21 + 1 + 2)
        XCTAssertEqual(prepared.wetHours, 2)
        XCTAssertEqual(prepared.x.count, 24)
        XCTAssertEqual(prepared.lead.count, 24)
        XCTAssertEqual(Array(prepared.lead.prefix(21)), ForecastSampler.leads.map { PopCalibration.leadTerm(Double($0)) })

        let soakedAge = PopWeightLearner.ageWeight(valid: soaked, asOf: asOf)
        let showerAge = PopWeightLearner.ageWeight(valid: shower, asOf: asOf)
        let patchyAge = PopWeightLearner.ageWeight(valid: patchy, asOf: asOf)
        for weight in prepared.w.prefix(21) { XCTAssertEqual(weight, soakedAge / 21, accuracy: 1e-15) }
        XCTAssertEqual(prepared.w.prefix(21).reduce(0, +), soakedAge, accuracy: 1e-12)
        XCTAssertEqual(prepared.w[21], showerAge, accuracy: 1e-15)
        XCTAssertEqual(prepared.w[22], patchyAge / 2, accuracy: 1e-15, "the rows a fit can't use take no share")
        XCTAssertEqual(prepared.w[23], patchyAge / 2, accuracy: 1e-15)
        // The newer hour outweighs all 21 rows of the older one together.
        XCTAssertGreaterThan(showerAge, soakedAge)
        XCTAssertEqual(showerAge / soakedAge, pow(0.5, -(5 * 86400 - 3 * 3600) / 86400 / 14), accuracy: 1e-9)
    }

    /// The same weather, checked once an hour or at all 21 leads: the fit is the same.
    func testTwentyOneLeadsOfAnHourCountAsTheHour() {
        let asOf = start.addingTimeInterval(20 * 86400)
        var once: [VerifiedRecord] = [], often: [VerifiedRecord] = []
        for hour in 0..<(20 * 24) {
            let valid = start.addingTimeInterval(Double(hour) * 3600)
            // A soaking day in every five: 70%, and wet seven hours in eight. The rest dry at 20%, bar a shower.
            let soaking = (hour / 24) % 5 == 2
            let wet = soaking ? hour % 8 != 0 : hour % 24 == 9
            let pop = soaking ? 70.0 : 20
            once.append(row(valid, lead: 16, pop: pop, wet: wet))
            // The soaking days were seen coming at every lead. The others were looked at once.
            for lead in soaking ? Array(repeating: 16.0, count: 21) : [16] {
                often.append(row(valid, lead: lead, pop: pop, wet: wet))
            }
        }
        XCTAssertEqual(often.count - once.count, 4 * 24 * 20)
        let a = PopCalibration.prepare(once, asOf: asOf), b = PopCalibration.prepare(often, asOf: asOf)
        XCTAssertEqual(a.wetHours, b.wetHours)
        XCTAssertEqual(a.w.reduce(0, +), b.w.reduce(0, +), accuracy: 1e-9)
        let fitOnce = PopCalibration.fitAsOf(records: once, asOf: asOf)
        let fitOften = PopCalibration.fitAsOf(records: often, asOf: asOf)
        XCTAssertTrue(fitOnce.ok && fitOften.ok)
        XCTAssertEqual(fitOften.curve.a, fitOnce.curve.a, accuracy: 1e-9)
        XCTAssertEqual(fitOften.curve.b, fitOnce.curve.b, accuracy: 1e-9)
        XCTAssertEqual(fitOften.curve.lead, fitOnce.curve.lead, accuracy: 1e-9)

        // Counted row by row, as it used to be, the soaking days are 21 times the evidence and drag the curve.
        let rowWeights = b.w.indices.map { i -> Double in
            let valid = often[i].r.valid
            return PopWeightLearner.ageWeight(valid: valid, asOf: asOf)
        }
        let byRow = PopCalibration.fit(x: b.x, lead: b.lead, y: b.y, w: rowWeights)
        XCTAssertGreaterThan(abs(byRow.curve.a - fitOnce.curve.a) + abs(byRow.curve.b - fitOnce.curve.b), 0.05)
    }

    /// Every hour forecast twice: 30% two hours ahead and 2% sixty hours ahead. It rains one hour in twelve,
    /// so the near chance cries rain and the far one misses it. One curve for both can't say that.
    private func twoLeads(days: Int) -> [VerifiedRecord] {
        var records: [VerifiedRecord] = []
        for hour in 0..<(days * 24) {
            let valid = start.addingTimeInterval(Double(hour) * 3600 + 1800)
            let wet = hour % 12 == 3
            records.append(row(valid, lead: 2, pop: 30, wet: wet))
            records.append(row(valid, lead: 60, pop: 2, wet: wet))
        }
        // In the order the verifier hands them over.
        return AccuracySync.collapsedForScoring(records)
    }

    func testAssessGradesEachRowAtItsLeadAndCountsAnHourOnce() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Anchorage"))
        let records = twoLeads(days: 28)
        XCTAssertEqual(records.count, 28 * 24 * 2)
        let now = start.addingTimeInterval(28 * 86400)
        let today = Calendar.gregorian(zone).startOfDay(for: now)
        let assessed = PopCalibration.assess(records: records, timeZone: zone, now: now)
        XCTAssertTrue(assessed.fitOK)
        XCTAssertGreaterThan(assessed.fitLead, 0.2, "the far hours are raised and the near ones lowered")
        XCTAssertLessThan(PopCalibration.apply(30, curve: assessed.fit, leadHours: 2), 25)
        XCTAssertGreaterThan(PopCalibration.apply(2, curve: assessed.fit, leadHours: 60), 3)
        XCTAssertEqual(assessed.gradedDays, PopCalibration.heldOutWindow)
        XCTAssertGreaterThan(assessed.gain, PopCalibration.fastRampGain)
        XCTAssertLessThan(assessed.meanCal, assessed.meanRaw)
        // Rows are counted as rows where a count of rows is meant, and wet hours as hours.
        let before = records.filter { $0.r.valid < today }
        XCTAssertEqual(assessed.trainPairs, before.count)
        XCTAssertEqual(assessed.trainWetHours, Set(before.filter { $0.o.wet == true }.map(\.r.valid)).count)
        XCTAssertEqual(assessed.trainWetHours * 2, before.filter { $0.o.wet == true }.count)
        // Today's fit is the fit as of today's local midnight.
        let direct = PopCalibration.fitAsOf(records: records, asOf: today)
        XCTAssertTrue(direct.ok)
        XCTAssertEqual(direct.curve, assessed.fit)
        // The same hours with the far forecast left out: nothing to tell the leads apart, and no lead term to speak of.
        let nearOnly = PopCalibration.assess(records: records.filter { $0.r.leadHours < 6 }, timeZone: zone, now: now)
        XCTAssertTrue(nearOnly.fitOK)
        XCTAssertLessThan(abs(nearOnly.fitLead), assessed.fitLead)
    }

    // MARK: The ramp's stride

    func testTheStrideGrowsWithTheHeldOutGain() {
        XCTAssertEqual(PopCalibration.fastRampScale, 3)
        XCTAssertEqual(PopCalibration.fastRampGain, 0.003)
        let days = PopCalibration.heldOutMinDays
        // A city the curve barely helps, or not yet graded for a week, keeps the plain step.
        XCTAssertEqual(PopCalibration.rampScale(gain: 0.05, gradedDays: days - 1), 1)
        XCTAssertEqual(PopCalibration.rampScale(gain: 0.05, gradedDays: 0), 1)
        XCTAssertEqual(PopCalibration.rampScale(gain: PopCalibration.heldOutOnGain, gradedDays: 14), 1)
        XCTAssertEqual(PopCalibration.rampScale(gain: 0.0004, gradedDays: 14), 1)
        XCTAssertEqual(PopCalibration.rampScale(gain: 0, gradedDays: 14), 1)
        XCTAssertEqual(PopCalibration.rampScale(gain: -0.02, gradedDays: 14), 1)
        XCTAssertEqual(PopCalibration.rampScale(gain: .nan, gradedDays: 14), 1)
        XCTAssertEqual(PopCalibration.rampScale(gain: .infinity, gradedDays: 14), 1)
        // Past the gate's own threshold the stride grows with the gain, to three plain steps.
        XCTAssertEqual(PopCalibration.rampScale(gain: 0.0011, gradedDays: days), 1.1, accuracy: 1e-9)
        XCTAssertEqual(PopCalibration.rampScale(gain: 0.002, gradedDays: 14), 2, accuracy: 1e-9)
        XCTAssertEqual(PopCalibration.rampScale(gain: 0.003, gradedDays: 14), 3, accuracy: 1e-9)
        XCTAssertEqual(PopCalibration.rampScale(gain: 0.0074, gradedDays: days), 3)
        XCTAssertEqual(PopCalibration.rampScale(gain: 1, gradedDays: 14), 3)
        var previous = 1.0
        for gain in stride(from: 0.0, through: 0.006, by: 0.0001) {
            let scale = PopCalibration.rampScale(gain: gain, gradedDays: 14)
            XCTAssertGreaterThanOrEqual(scale, previous)
            XCTAssertTrue((1.0...3.0).contains(scale))
            previous = scale
        }
    }

    func testAStepIsHeldToItsStrideOnEveryCoefficient() {
        let target = PopCurve(a: 1, b: 2, lead: -1)
        let plain = PopCalibration.step(from: .identity, toward: target)
        XCTAssertEqual(plain.a, 0.10, accuracy: 1e-12)
        XCTAssertEqual(plain.b, 1.05, accuracy: 1e-12)
        XCTAssertEqual(plain.lead, -0.05, accuracy: 1e-12)
        let long = PopCalibration.step(from: .identity, toward: target, scale: 3)
        XCTAssertEqual(long.a, 0.30, accuracy: 1e-12)
        XCTAssertEqual(long.b, 1.15, accuracy: 1e-12)
        XCTAssertEqual(long.lead, -0.15, accuracy: 1e-12)
        // A coefficient within reach lands on the fit, whatever the others still have to go.
        let near = PopCalibration.step(from: PopCurve(a: 0.95, b: 1.2, lead: -0.98), toward: target, scale: 2)
        XCTAssertEqual(near.a, 1)
        XCTAssertEqual(near.b, 1.3, accuracy: 1e-12)
        XCTAssertEqual(near.lead, -1)
        XCTAssertEqual(PopCalibration.step(from: target, toward: target, scale: 3), target)
        // And back down as fast as up.
        let back = PopCalibration.step(from: target, toward: .identity, scale: 3)
        XCTAssertEqual(back.a, 0.70, accuracy: 1e-12)
        XCTAssertEqual(back.b, 1.85, accuracy: 1e-12)
        XCTAssertEqual(back.lead, -0.85, accuracy: 1e-12)
    }

    private func assessment(fit: PopCurve, gain: Double, gradedDays: Int) -> PopCalibration.Assessment {
        PopCalibration.Assessment(fitA: fit.a, fitB: fit.b, fitLead: fit.lead, fitOK: true, trainingReady: true,
                                  trainWetHours: 60, trainPairs: 900, gradedDays: gradedDays, windowPairs: 600,
                                  gain: gain, meanRaw: 0.08, meanCal: 0.08 - gain)
    }

    /// The days a city waits for its fit, by how much the fit has been helping.
    func testAStrongCityReachesItsFitInAThirdOfTheDays() {
        // The slope is eight plain steps from the identity.
        let fit = PopCurve(a: 0.17, b: 0.6, lead: 0.3)
        func daysToReach(gain: Double, gradedDays: Int = 14) -> Int {
            var curve = PopCurve.identity
            for day in 1...40 {
                curve = PopCalibration.step(from: curve, toward: assessment(fit: fit, gain: gain, gradedDays: gradedDays))
                if abs(curve.a - fit.a) < 1e-12, abs(curve.b - fit.b) < 1e-12, abs(curve.lead - fit.lead) < 1e-12 { return day }
            }
            return .max
        }
        XCTAssertEqual(daysToReach(gain: 0.0005), 8, "a marginal city keeps the plain step")
        XCTAssertEqual(daysToReach(gain: PopCalibration.heldOutOnGain), 8)
        XCTAssertEqual(daysToReach(gain: 0.0074), 3, "a city the curve helps as it helps Fairbanks")
        XCTAssertEqual(daysToReach(gain: 0.002), 4)
        XCTAssertEqual(daysToReach(gain: 0.0074, gradedDays: 6), 8, "not before a week has been graded")
        // One day's move is bounded by the stride, never by the fit alone.
        let first = PopCalibration.step(from: .identity, toward: assessment(fit: PopCurve(a: 3, b: 0.25, lead: 1), gain: 0.02, gradedDays: 14))
        XCTAssertEqual(first.a, 0.30, accuracy: 1e-12)
        XCTAssertEqual(first.b, 0.85, accuracy: 1e-12)
        XCTAssertEqual(first.lead, 0.15, accuracy: 1e-12)
        let slow = PopCalibration.step(from: .identity, toward: assessment(fit: PopCurve(a: 3, b: 0.25, lead: 1), gain: 0.0009, gradedDays: 14))
        XCTAssertEqual(slow.a, 0.10, accuracy: 1e-12)
        XCTAssertEqual(slow.b, 0.95, accuracy: 1e-12)
        XCTAssertEqual(slow.lead, 0.05, accuracy: 1e-12)
    }

    // MARK: No cliff at 1%

    private let curves = [PopCurve(a: 0.17, b: 0.6), PopCurve(a: -1.2, b: 1.4), PopCurve(a: 3, b: 0.25),
                          PopCurve(a: -3, b: 2.5), PopCurve(a: 0.4, b: 0.8, lead: 0.7), PopCurve(a: 0, b: 1, lead: -1)]

    func testNothingJumpsAtOnePercent() {
        // The curve at 1% is 7%. Just under 1% used to be left as it was: 0.99% beside 7%.
        let edge = PopCalibration.apply(1, curve: northern, leadHours: 16)
        XCTAssertEqual(edge, 7.0, accuracy: 0.05)
        XCTAssertEqual(PopCalibration.apply(0.99, curve: northern, leadHours: 16), 0.99 * edge, accuracy: 1e-9)
        XCTAssertEqual(edge - PopCalibration.apply(0.99, curve: northern, leadHours: 16), 0.07, accuracy: 0.001)
        XCTAssertEqual(PopCalibration.apply(0.5, curve: northern, leadHours: 16), edge / 2, accuracy: 1e-9)
        // And at the top: the curve at 99% is 95%, and 99.5% is halfway from there to 100%.
        let top = PopCalibration.apply(99, curve: northern, leadHours: 16)
        XCTAssertEqual(top, 94.9, accuracy: 0.05)
        XCTAssertEqual(PopCalibration.apply(99.5, curve: northern, leadHours: 16), (top + 100) / 2, accuracy: 1e-9)

        for curve in curves {
            for lead in [1.0, 16, 120] {
                for boundary in [PopCalibration.bandLow, PopCalibration.bandHigh] {
                    let at = PopCalibration.apply(boundary, curve: curve, leadHours: lead)
                    let below = PopCalibration.apply(boundary - 1e-7, curve: curve, leadHours: lead)
                    let above = PopCalibration.apply(boundary + 1e-7, curve: curve, leadHours: lead)
                    XCTAssertEqual(below, at, accuracy: 1e-4, "\(curve) \(lead) under \(boundary)")
                    XCTAssertEqual(above, at, accuracy: 1e-4, "\(curve) \(lead) over \(boundary)")
                }
            }
        }
    }

    func testTheEndsAreFixedAndAHigherChanceNeverComesOutLower() {
        for curve in curves {
            for lead in [1.0, 16, 120] {
                XCTAssertEqual(PopCalibration.apply(0, curve: curve, leadHours: lead), 0)
                XCTAssertEqual(PopCalibration.apply(100, curve: curve, leadHours: lead), 100, accuracy: 1e-12)
                XCTAssertEqual(PopCalibration.apply(-4, curve: curve, leadHours: lead), 0)
                XCTAssertEqual(PopCalibration.apply(130, curve: curve, leadHours: lead), 100, accuracy: 1e-12)
                var previous = 0.0
                var widest = 0.0
                for step in 1...10_000 {
                    let value = PopCalibration.apply(Double(step) / 100, curve: curve, leadHours: lead)
                    XCTAssertGreaterThanOrEqual(value, previous - 1e-12, "\(curve) \(lead) at \(Double(step) / 100)")
                    XCTAssertTrue((0.0...100.0).contains(value))
                    widest = max(widest, value - previous)
                    previous = value
                }
                // A hundredth of a point of chance never moves the answer a whole point. The cliff was 6 for
                // Fairbanks's curve and could be 85.
                XCTAssertLessThan(widest, 1, "\(curve) \(lead)")
            }
        }
        XCTAssertEqual(PopCalibration.apply(.nan, curve: northern, leadHours: 16), 0)
        XCTAssertEqual(PopCalibration.apply(40, curve: northern, leadHours: .nan),
                       PopCalibration.apply(40, curve: northern, leadHours: 16), accuracy: 1e-12)
        XCTAssertEqual(PopCalibration.apply(40, curve: PopCurve(a: .nan, b: 1), leadHours: 16), 0)
    }

    func testInsideTheBandTheChanceIsTheCurveAndTheIdentityIsNothing() {
        for curve in curves where curve.lead == 0 {
            for pop in stride(from: 1.0, through: 99.0, by: 0.5) {
                XCTAssertEqual(PopCalibration.apply(pop, curve: curve, leadHours: 40),
                               PopCalibration.unbanded(pop, a: curve.a, b: curve.b), accuracy: 1e-12)
            }
        }
        for pop in [0.0, 0.3, 0.99, 1, 1.01, 37, 98.99, 99, 99.4, 100] {
            for lead in [1.0, 16, 120] {
                XCTAssertEqual(PopCalibration.apply(pop, curve: .identity, leadHours: lead), pop, accuracy: 1e-9)
            }
        }
    }

    func testTheHoursAreCalibratedEachAtItsOwnLead() {
        let curve = PopCurve(a: 0.1, b: 0.9, lead: 0.6)
        let issued = start
        let leads: [Double] = [-2, 0, 1, 5, 16, 60, 200]
        var hours = leads.map { HourlyForecast(time: issued.addingTimeInterval($0 * 3600), temperature: 9, precipitationProbability: 30,
                                               precipitation: 0.4, weatherCode: 61, isDay: true) }
        hours.append(HourlyForecast(time: issued.addingTimeInterval(8 * 3600), temperature: 9, precipitation: 0.4, weatherCode: 61, isDay: true))
        let before = hours
        PopCalibration.apply(hourly: &hours, curve: curve, issued: issued)
        let chances = hours.map(\.precipitationProbability)
        for (i, lead) in leads.enumerated() {
            XCTAssertEqual(chances[i] ?? -1, PopCalibration.apply(30, curve: curve, leadHours: lead), accuracy: 1e-12)
        }
        // An hour already under way is an hour ahead, and past five days is five days.
        XCTAssertEqual(chances[0], chances[2])
        XCTAssertEqual(chances[1], chances[2])
        XCTAssertEqual(chances[6] ?? -1, PopCalibration.apply(30, curve: curve, leadHours: 120), accuracy: 1e-12)
        XCTAssertEqual(chances[4] ?? -1, PopCalibration.apply(30, a: 0.1, b: 0.9), accuracy: 1e-12)
        XCTAssertLessThan(chances[3] ?? 100, chances[4] ?? 0)
        XCTAssertLessThan(chances[4] ?? 100, chances[5] ?? 0)
        XCTAssertNil(hours[7].precipitationProbability, "an hour with no chance has none after")
        // Nothing else moves, the icon included.
        var rest = hours
        for i in rest.indices { rest[i].precipitationProbability = before[i].precipitationProbability }
        XCTAssertEqual(rest, before)
    }

    // MARK: The saved file

    /// The entry as builds before the lead term wrote it.
    private struct OldEntry: Codable, Equatable {
        var loc: String
        var a: Double
        var b: Double
        var appliedOn: String
        var phase: String
        var heldOutDays: Int
        var heldOutRawBrier: Double?
        var heldOutCalBrier: Double?
        var trainWetHours: Int
        var trainPairs: Int
        var autoOffAt: String?
        var autoOffReason: String?
    }

    private struct OldFile: Codable, Equatable {
        var version: Int
        var entries: [OldEntry]
        var log: [PopCalibration.LogLine]
    }

    private func encodedSorted<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    func testAnOldFileReadsAsItDidAndACurveWithNothingNewWritesAsItDid() throws {
        let old = OldFile(version: 1, entries: [
            OldEntry(loc: key, a: 0.17, b: 0.6, appliedOn: "2026-10-09", phase: "on", heldOutDays: 14,
                     heldOutRawBrier: 0.081, heldOutCalBrier: 0.074, trainWetHours: 212, trainPairs: 9400),
            OldEntry(loc: "x", a: 0.4, b: 1.4, appliedOn: "2026-10-09", phase: "paused", heldOutDays: 9,
                     trainWetHours: 30, trainPairs: 400, autoOffAt: "2026-10-08", autoOffReason: "worse on recent days"),
        ], log: [PopCalibration.LogLine(loc: key, state: "on", reason: "held-out gain", date: "2026-10-01", n: 7,
                                        rawBrier: 0.08, calBrier: 0.07)])
        let oldBytes = try encodedSorted(old)

        // The old file is read as it always was: the curve has no lead term and no lead is suppressed.
        let loaded = PopCalibrationFile.load(data: oldBytes)
        XCTAssertFalse(loaded.readOnly)
        let entry = try XCTUnwrap(loaded.file.entry(for: key))
        XCTAssertEqual(entry.curve, PopCurve(a: 0.17, b: 0.6, lead: 0))
        XCTAssertNil(entry.lead)
        XCTAssertNil(entry.lift)
        XCTAssertEqual(entry.liftSuppressedLeads, [])
        XCTAssertEqual(entry.phase, .on)
        XCTAssertEqual(loaded.file.entry(for: "x")?.autoOffReason, "worse on recent days")
        // Written back with nothing new to say, it is the same bytes.
        XCTAssertEqual(loaded.file.encoded(), oldBytes)
        XCTAssertEqual(PopCalibrationFile.formatVersion, 1)

        // An entry made with no lead term and no tallies leaves both keys out.
        var plain = PopCalibrationFile()
        plain.upsert(PopCalibration.Entry(loc: key, a: 0.17, b: 0.6, appliedOn: "2026-10-09", phase: .on, heldOutDays: 14,
                                          trainWetHours: 212, trainPairs: 9400, lead: 0, lift: [:]))
        let plainText = String(decoding: try XCTUnwrap(plain.encoded()), as: UTF8.self)
        XCTAssertFalse(plainText.contains("\"lead\""))
        XCTAssertFalse(plainText.contains("\"lift\""))
    }

    func testTheLeadTermIsSavedAndAnOlderBuildStillReadsTheFile() throws {
        var file = PopCalibrationFile()
        let saved = PopCalibration.Entry(loc: key, a: 0.17, b: 0.6, appliedOn: "2026-10-11", phase: .on, heldOutDays: 14,
                                         heldOutRawBrier: 0.081, heldOutCalBrier: 0.074, trainWetHours: 212, trainPairs: 9400,
                                         lead: 0.35, lift: [.day2: RainAmountAgreement.Tally(n: 30, measured: 4)])
        XCTAssertEqual(saved.curve, PopCurve(a: 0.17, b: 0.6, lead: 0.35))
        file.upsert(saved)
        let bytes = try XCTUnwrap(file.encoded())
        let text = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(text.contains("\"lead\":0.35"))
        XCTAssertTrue(text.contains("\"lift\":{\"day2\":{\"measured\":4,\"n\":30}}"))

        let loaded = PopCalibrationFile.load(data: bytes)
        XCTAssertFalse(loaded.readOnly)
        XCTAssertEqual(loaded.file.entry(for: key), saved)
        XCTAssertEqual(loaded.file.entry(for: key)?.curve.lead, 0.35)

        // A build from before the lead term reads the same file: the keys it doesn't know are passed over,
        // and it applies the curve's `a` and `b` as it always did.
        let older = try JSONDecoder().decode(OldFile.self, from: bytes)
        XCTAssertEqual(older.version, 1)
        XCTAssertEqual(older.entries.first?.a, 0.17)
        XCTAssertEqual(older.entries.first?.b, 0.6)
        XCTAssertEqual(older.entries.first?.phase, "on")
    }

    func testTheVerifierServesTheWholeCurve() async throws {
        func served(_ entry: PopCalibration.Entry?) async throws -> PopCurve? {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pop-curve-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let entry {
                var file = PopCalibrationFile()
                file.upsert(entry)
                file.save(to: dir, readOnly: false)
            }
            let now = start
            let verifier = ForecastVerifier(directory: dir, client: SyntheticOpenMeteoHTTP(SyntheticReply(hours: 1, at: RainTestPlace.fairbanks).response),
                                            now: { now })
            let unread = await verifier.popCalibrationIfLoaded(key)
            XCTAssertNil(unread, "nothing is read from disk to answer this")
            await verifier.prepare()
            return await verifier.popCalibrationIfLoaded(key)
        }
        let on = PopCalibration.Entry(loc: key, a: 0.17, b: 0.6, appliedOn: "2026-10-11", phase: .on, heldOutDays: 14,
                                      trainWetHours: 212, trainPairs: 9400, lead: 0.35)
        let withLead = try await served(on)
        XCTAssertEqual(withLead, PopCurve(a: 0.17, b: 0.6, lead: 0.35))
        let old = try await served(PopCalibration.Entry(loc: key, a: 0.17, b: 0.6, appliedOn: "2026-10-11", phase: .on,
                                                        heldOutDays: 14, trainWetHours: 212, trainPairs: 9400))
        XCTAssertEqual(old, PopCurve(a: 0.17, b: 0.6, lead: 0))
        var collecting = on
        collecting.phase = .collecting
        let notYet = try await served(collecting)
        XCTAssertNil(notYet)
        let none = try await served(nil)
        XCTAssertNil(none)
        UserDefaults.standard.set("NO", forKey: RainLearning.Switch.calibrationDefaultsKey)
        let switchedOff = try await served(on)
        XCTAssertNil(switchedOff)
    }

    /// The verifier's daily refresh learns the lead term, takes the long stride a strong gain earns, and
    /// saves the term with the curve.
    func testTheRefreshLearnsAndSavesTheLeadTerm() async throws {
        let records = twoLeads(days: 28)
        let zoneName = "America/Anchorage"
        let zone = try XCTUnwrap(TimeZone(identifier: zoneName))
        let clock = TestClock(start.addingTimeInterval(28 * 86400))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pop-lead-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let verifier = ForecastVerifier(directory: dir, client: SyntheticOpenMeteoHTTP(SyntheticReply(hours: 1, at: RainTestPlace.fairbanks).response),
                                        now: { clock.now })
        await verifier.testingSeedVerified(records)
        let assessed = PopCalibration.assess(records: records, timeZone: zone, now: clock.now)
        XCTAssertEqual(PopCalibration.rampScale(gain: assessed.gain, gradedDays: assessed.gradedDays), PopCalibration.fastRampScale)
        XCTAssertGreaterThan(assessed.fitLead, PopCalibration.maxStepLead * PopCalibration.fastRampScale)

        await verifier.refreshPopCalibration(key, timeZoneIdentifier: zoneName)
        let first = try XCTUnwrap(PopCalibrationFile.load(from: dir).file.entry(for: key))
        XCTAssertEqual(first.phase, .on)
        let expected = PopCalibration.step(from: .identity, toward: assessed.fit, scale: PopCalibration.fastRampScale)
        XCTAssertEqual(first.curve.a, expected.a, accuracy: 1e-9)
        XCTAssertEqual(first.curve.b, expected.b, accuracy: 1e-9)
        XCTAssertEqual(first.curve.lead, expected.lead, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(first.lead), PopCalibration.maxStepLead * PopCalibration.fastRampScale, accuracy: 1e-12)
        await verifier.prepare()
        let served = await verifier.popCalibrationIfLoaded(key)
        XCTAssertEqual(served, first.curve)

        // The next local day takes the next stride, from where the first one stopped.
        clock.now = clock.now.addingTimeInterval(86400)
        let next = PopCalibration.assess(records: records, timeZone: zone, now: clock.now)
        await verifier.refreshPopCalibration(key, timeZoneIdentifier: zoneName)
        let second = try XCTUnwrap(PopCalibrationFile.load(from: dir).file.entry(for: key))
        let stepped = PopCalibration.step(from: first.curve, toward: next)
        XCTAssertEqual(second.curve.a, stepped.a, accuracy: 1e-9)
        XCTAssertEqual(second.curve.b, stepped.b, accuracy: 1e-9)
        XCTAssertEqual(second.curve.lead, stepped.lead, accuracy: 1e-9)
        XCTAssertGreaterThan(second.curve.lead, first.curve.lead)
    }
}

private extension Calendar {
    static func gregorian(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}
