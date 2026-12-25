import Foundation

/// A city's learned rain-chance curve: `sigmoid(a + b · logit(p) + lead · leadTerm(hours ahead))`.
/// `(0, 1, 0)` leaves every chance as it is. A curve saved before the lead term existed has none: 0.
public struct PopCurve: Equatable, Sendable {
    public var a: Double
    public var b: Double
    /// Shift per unit of `PopCalibration.leadTerm`. Above zero the far hours are raised and the near ones lowered.
    public var lead: Double

    public init(a: Double = 0, b: Double = 1, lead: Double = 0) {
        self.a = a
        self.b = b
        self.lead = lead
    }

    public static let identity = PopCurve()

    var isFinite: Bool { a.isFinite && b.isFinite && lead.isFinite }
}

/// Held-out-gated Platt calibration of hourly rain chance.
///
/// The fit matches the backtest reference: start at (0, 1), full Newton step, clamp `a` to [-3, 3]
/// and `b` to [0.25, 2.5] after every step, stop at 50 iterations or when the clamped step is
/// under 1e-9. Rows with a non-finite input or a weight that is not strictly positive are dropped.
/// An empty sample, a singular Hessian, or a non-finite step returns the identity (0, 1) and does
/// not count as a successful fit, so a phase that was off cannot turn on from it.
///
/// The live fit adds a third term for how far ahead the hour is (`leadTerm`): a chance for tomorrow is not
/// wrong in the same way as a chance for the next hour, and one curve for both was the one gain a held-out
/// comparison of curve shapes found. The term starts at 0, is held to 0 by the same ridge, and is clamped
/// to ±`maxLead`. A valid hour is forecast at up to 21 leads, and its rows share one weight
/// (`Samples`), so a day of steady rain is not 21 times the evidence of a shower.
enum PopCalibration {
    /// Ridge toward the identity, in valid hours' worth of evidence. It was 100 when every row counted as
    /// one. An hour's rows now share one weight, which leaves about a fifth of the evidence, and 100 held
    /// the curve too near the identity: walking forward over nine cities' checked forecasts, 15 to 25 gave
    /// the best held-out score, a third better than the old fit, and 100 gave none of that.
    static let kappa = 20.0
    static let heldOutMinDays = 7
    static let heldOutWindow = 14
    static let heldOutOnGain = 0.001
    static let stayGain = 0.0
    static let minWetHours = 25
    static let minPairs = 300
    static let maxStepA = 0.10
    static let maxStepB = 0.05
    static let maxStepLead = 0.05
    /// Bounds of the lead coefficient. At the ends of `leadTerm` (about ±2) a full one moves a 50% chance to 88% or 11%.
    static let maxLead = 1.0
    /// The ramp's longest stride, in plain steps, and the held-out gain that earns it.
    static let fastRampScale = 3.0
    static let fastRampGain = 0.003
    /// Below `bandLow` and above `bandHigh` (%) the curve is not followed: see `apply`.
    static let bandLow = 1.0
    static let bandHigh = 99.0
    /// Where `leadTerm` is zero, so `a` and `b` are the curve this far ahead: the middle of the checked leads
    /// on the scale the term uses.
    static let leadPivotHours = 16.0
    /// The checked leads run from 1 h to 120 h (`ForecastSampler.leads`). The term is held inside them.
    static let leadMinHours = 1.0
    static let leadMaxHours = 120.0
    static let maxLogLines = 200
    static let maxFileBytes = 64 * 1024

    enum Phase: String, Codable, Sendable, Equatable {
        case collecting, on, paused
    }

    /// One city's persisted applied curve and the held-out window it was graded on.
    ///
    /// `lead` and `lift` came later and are left out of the file when there is nothing to say, so a file
    /// written before them reads as it always did, and an older build reads a newer file as `(a, b)`.
    struct Entry: Codable, Equatable, Sendable {
        var loc: String
        var a: Double
        var b: Double
        var appliedOn: String
        var phase: Phase
        var heldOutDays: Int
        var heldOutRawBrier: Double?
        var heldOutCalBrier: Double?
        var trainWetHours: Int
        var trainPairs: Int
        var autoOffAt: String?
        var autoOffReason: String?
        /// The curve's lead coefficient. Nil is 0.
        var lead: Double?
        /// `RainAmountAgreement.tallies` for this city, keyed by `LeadBucket.rawValue`.
        var lift: [String: RainAmountAgreement.Tally]?

        init(loc: String, a: Double = 0, b: Double = 1, appliedOn: String, phase: Phase = .collecting,
             heldOutDays: Int = 0, heldOutRawBrier: Double? = nil, heldOutCalBrier: Double? = nil,
             trainWetHours: Int = 0, trainPairs: Int = 0, autoOffAt: String? = nil,
             autoOffReason: String? = nil, lead: Double = 0,
             lift: [LeadBucket: RainAmountAgreement.Tally] = [:]) {
            self.loc = loc
            self.a = a
            self.b = b
            self.appliedOn = appliedOn
            self.phase = phase
            self.heldOutDays = heldOutDays
            self.heldOutRawBrier = heldOutRawBrier
            self.heldOutCalBrier = heldOutCalBrier
            self.trainWetHours = trainWetHours
            self.trainPairs = trainPairs
            self.autoOffAt = autoOffAt
            self.autoOffReason = autoOffReason
            self.lead = lead == 0 ? nil : lead
            self.lift = lift.isEmpty ? nil : Dictionary(uniqueKeysWithValues: lift.map { ($0.key.rawValue, $0.value) })
        }

        var curve: PopCurve { PopCurve(a: a, b: b, lead: lead ?? 0) }

        /// The leads where this city's high-chance, empty-amount hours have rarely measured rain.
        var liftSuppressedLeads: Set<LeadBucket> {
            var tallies: [LeadBucket: RainAmountAgreement.Tally] = [:]
            for (name, tally) in lift ?? [:] {
                if let bucket = LeadBucket(rawValue: name) { tallies[bucket] = tally }
            }
            return RainAmountAgreement.suppressedLeads(tallies)
        }
    }

    struct LogLine: Codable, Equatable, Sendable {
        var loc: String
        var state: String
        var reason: String
        var date: String
        var n: Int
        var rawBrier: Double?
        var calBrier: Double?
    }

    struct Assessment: Sendable, Equatable {
        var fitA: Double
        var fitB: Double
        var fitLead: Double
        var fitOK: Bool
        var trainingReady: Bool
        var trainWetHours: Int
        var trainPairs: Int
        var gradedDays: Int
        var windowPairs: Int
        var gain: Double
        var meanRaw: Double
        var meanCal: Double

        /// Today's unramped fit.
        var fit: PopCurve { PopCurve(a: fitA, b: fitB, lead: fitLead) }
    }

    /// Live apply for an hour `leadHours` ahead.
    ///
    /// Between `bandLow` and `bandHigh` the chance follows the curve. Outside them it can't: the fit clips
    /// every chance to that band, so the curve alone would give 0% whatever it gives 1%. Such a chance used
    /// to be left exactly as it was, which put a cliff at the band's edge: with a fit like Fairbanks's
    /// (a ≈ 0.17, b ≈ 0.6), 0.99% stayed 0.99% and 1% became 7%. Now the curve's value at the edge runs in
    /// a straight line to the fixed end. 0% is still 0% and 100% still 100%, nothing jumps in between, and
    /// a higher chance never comes out lower. The golden `calibrated_at_pop` numbers are the curve itself
    /// (`unbanded`).
    static func apply(_ pop: Double, curve: PopCurve, leadHours: Double) -> Double {
        guard pop.isFinite else { return 0 }
        let percent = min(100, max(0, pop))
        let shift = curve.lead * leadTerm(leadHours)
        func onCurve(_ percent: Double) -> Double { 100 * sigmoid(curve.a + curve.b * logit(percent) + shift) }
        let out: Double
        if percent < bandLow {
            out = percent / bandLow * onCurve(bandLow)
        } else if percent > bandHigh {
            out = 100 - (100 - percent) / (100 - bandHigh) * (100 - onCurve(bandHigh))
        } else {
            out = onCurve(percent)
        }
        guard out.isFinite else { return 0 }
        return min(100, max(0, out))
    }

    /// `apply` for a curve with no lead term.
    static func apply(_ pop: Double, a: Double, b: Double) -> Double {
        apply(pop, curve: PopCurve(a: a, b: b), leadHours: leadPivotHours)
    }

    /// `100 * sigmoid(a + b * logit(clip(pop/100, 0.01, 0.99)))`, with no 1%/99% band.
    static func unbanded(_ pop: Double, a: Double, b: Double) -> Double {
        guard pop.isFinite, a.isFinite, b.isFinite else { return 0 }
        let p = min(0.99, max(0.01, pop / 100))
        let x = log(p / (1 - p))
        return 100 * sigmoid(a + b * x)
    }

    /// Hourly rain chance only, each hour by how far it is from `issued`. Nil probabilities stay nil.
    /// The icons are not touched here: `ForecastBlender.reconcileIcons` decides them again on the new chance.
    static func apply(hourly: inout [HourlyForecast], curve: PopCurve, issued: Date) {
        for i in hourly.indices {
            guard let pop = hourly[i].precipitationProbability else { continue }
            let lead = hourly[i].time.timeIntervalSince(issued) / 3600
            hourly[i].precipitationProbability = apply(pop, curve: curve, leadHours: lead)
        }
    }

    /// The lead covariate: `ln((1 + hours) / (1 + leadPivotHours))`, with the hours held inside the checked
    /// leads. A logarithm because a chance changes character quickly over the first hours and slowly over
    /// the later days. About −2.1 at 1 h, 0 at 16 h, +2.0 at 120 h. An hour already under way counts as 1 h
    /// ahead, days 6 to 10 as 120 h, and a lead that is not a number as the pivot.
    static func leadTerm(_ leadHours: Double) -> Double {
        guard leadHours.isFinite else { return 0 }
        let hours = min(leadMaxHours, max(leadMinHours, leadHours))
        return log((1 + hours) / (1 + leadPivotHours))
    }

    /// Reference Newton fit. `ok` is false for an empty sample, a singular Hessian, or a non-finite step.
    static func fit(x: [Double], y: [Double], w: [Double], kappa: Double) -> (a: Double, b: Double, ok: Bool) {
        let fitted = newton(x: x, lead: nil, y: y, w: w, kappa: kappa)
        return (fitted.curve.a, fitted.curve.b, fitted.ok)
    }

    /// Reference fit from parallel PoP / wet / weight rows. Non-finite PoP or weight becomes a dropped row.
    static func fit(pops: [Double?], wets: [Double], weights: [Double?], kappa: Double) -> (a: Double, b: Double, ok: Bool) {
        let n = min(pops.count, wets.count, weights.count)
        var x: [Double] = []
        var y: [Double] = []
        var w: [Double] = []
        for i in 0..<n {
            let xi: Double = pops[i].map { logit($0) } ?? .nan
            let wi: Double = weights[i] ?? .nan
            x.append(xi)
            y.append(wets[i])
            w.append(wi)
        }
        return fit(x: x, y: y, w: w, kappa: kappa)
    }

    /// The live fit: the reference fit with the lead term beside it. `lead` holds each row's `leadTerm`.
    /// Same start, same ridge on every coefficient (the lead's toward 0), same clamps after every step and
    /// same stopping rule; the same rows are dropped, and a failure is the identity with `ok` false.
    /// With every `lead` at 0 it is the reference fit.
    static func fit(x: [Double], lead: [Double], y: [Double], w: [Double],
                    kappa: Double = kappa) -> (curve: PopCurve, ok: Bool) {
        newton(x: x, lead: lead, y: y, w: w, kappa: kappa)
    }

    /// Both fits. With no `lead` the lead coefficient stays 0 and each step is the reference's 2×2 one.
    private static func newton(x: [Double], lead: [Double]?, y: [Double], w: [Double],
                               kappa: Double) -> (curve: PopCurve, ok: Bool) {
        let n = min(x.count, lead?.count ?? x.count, y.count, w.count)
        var xs: [Double] = []
        var ls: [Double] = []
        var ys: [Double] = []
        var ws: [Double] = []
        xs.reserveCapacity(n)
        ls.reserveCapacity(n)
        ys.reserveCapacity(n)
        ws.reserveCapacity(n)
        for i in 0..<n {
            let xi = x[i], li = lead?[i] ?? 0, yi = y[i], wi = w[i]
            guard xi.isFinite, li.isFinite, yi.isFinite, wi.isFinite, wi > 0 else { continue }
            xs.append(xi)
            ls.append(li)
            ys.append(yi)
            ws.append(wi)
        }
        if xs.isEmpty { return (.identity, false) }
        var a = 0.0
        var b = 1.0
        var c = 0.0
        for _ in 0..<50 {
            var ga = kappa * a
            var gb = kappa * (b - 1)
            var gc = kappa * c
            var h00 = kappa
            var h01 = 0.0
            var h02 = 0.0
            var h11 = kappa
            var h12 = 0.0
            var h22 = kappa
            for i in xs.indices {
                let p = sigmoid(a + b * xs[i] + c * ls[i])
                let diff = ws[i] * (p - ys[i])
                ga += diff
                gb += diff * xs[i]
                gc += diff * ls[i]
                let h = ws[i] * p * (1 - p)
                h00 += h
                h01 += h * xs[i]
                h02 += h * ls[i]
                h11 += h * xs[i] * xs[i]
                h12 += h * xs[i] * ls[i]
                h22 += h * ls[i] * ls[i]
            }
            let step: (Double, Double, Double)?
            if lead == nil {
                step = solve(h00: h00, h01: h01, h11: h11, ga: ga, gb: gb).map { ($0.0, $0.1, 0) }
            } else {
                step = solve(h00: h00, h01: h01, h02: h02, h11: h11, h12: h12, h22: h22, ga: ga, gb: gb, gc: gc)
            }
            guard let step else { return (.identity, false) }
            var na = a - step.0
            var nb = b - step.1
            var nc = c - step.2
            if !na.isFinite || !nb.isFinite || !nc.isFinite { return (.identity, false) }
            na = min(max(na, -3), 3)
            nb = min(max(nb, 0.25), 2.5)
            nc = min(max(nc, -maxLead), maxLead)
            let delta = max(abs(na - a), abs(nb - b), abs(nc - c))
            a = na
            b = nb
            c = nc
            if delta < 1e-9 { break }
        }
        return (PopCurve(a: a, b: b, lead: c), true)
    }

    static func logit(_ pop: Double) -> Double {
        let p = min(0.99, max(0.01, pop / 100))
        return log(p / (1 - p))
    }

    /// Days &lt; 7 → collecting, even if it was on. Otherwise on when it was on and still helping
    /// (`gain > 0`) or the gain clears 0.001. A miss after on or paused is paused; otherwise collecting.
    static func nextPhase(wasOn: Bool, wasPaused: Bool, days: Int, gain: Double) -> Phase {
        if days < heldOutMinDays { return .collecting }
        if (wasOn && gain > stayGain) || gain >= heldOutOnGain { return .on }
        if wasOn || wasPaused { return .paused }
        return .collecting
    }

    static func statusLine(switchOn: Bool, trainingReady: Bool, phase: Phase, days: Int,
                           rawBrier: Double, calBrier: Double) -> String {
        if !switchOn { return "off: switched off" }
        if !trainingReady { return "off: not enough rainy hours yet" }
        switch phase {
        case .collecting:
            if days >= heldOutMinDays {
                return String(format: "off: not helping yet (Brier %.3f vs %.3f, needs a ≥%.3f cut)",
                              rawBrier, calBrier, heldOutOnGain)
            }
            return "collecting: \(days) of \(heldOutMinDays) held-out days"
        case .on:
            return String(format: "on · held-out Brier %.3f -> %.3f (%d days)", rawBrier, calBrier, days)
        case .paused:
            return String(format: "off: worse on recent days (%.3f vs %.3f)", rawBrier, calBrier)
        }
    }

    /// How many plain steps the ramp may take today: 1 to `fastRampScale`.
    ///
    /// The plain step (0.10, 0.05) is right for a city where the curve barely helps: a fit that is a little
    /// wrong can't move the forecast far in a day. It also made the cities the curve helps most wait longest.
    /// Fairbanks's slope is eight plain steps from the identity, and in Florida the ramp and the gate
    /// together gave back a third of the gain. The held-out gain is measured on the unramped fits, so a
    /// large one says exactly that jumping to the fit would have been right on those days. The stride grows
    /// with the gain past the gate's own threshold and is at its longest from `fastRampGain`. A city short
    /// of the graded days, or at the threshold or under it, keeps the plain step.
    static func rampScale(gain: Double, gradedDays: Int) -> Double {
        guard gradedDays >= heldOutMinDays, gain.isFinite, gain > heldOutOnGain else { return 1 }
        let earned = min(1, (gain - heldOutOnGain) / (fastRampGain - heldOutOnGain))
        return 1 + (fastRampScale - 1) * earned
    }

    /// One ramp step from the persisted curve toward a fit: at most (0.10, 0.05, 0.05) times `scale`.
    static func step(from start: PopCurve, toward target: PopCurve, scale: Double = 1) -> PopCurve {
        func moved(_ from: Double, _ to: Double, _ limit: Double) -> Double {
            let delta = to - from
            let reach = limit * scale
            return from + (abs(delta) <= reach ? delta : (delta > 0 ? reach : -reach))
        }
        return PopCurve(a: moved(start.a, target.a, maxStepA), b: moved(start.b, target.b, maxStepB),
                        lead: moved(start.lead, target.lead, maxStepLead))
    }

    /// Today's ramp step toward today's fit, as long as the held-out days allow (`rampScale`).
    static func step(from start: PopCurve, toward assessed: Assessment) -> PopCurve {
        step(from: start, toward: assessed.fit,
             scale: rampScale(gain: assessed.gain, gradedDays: assessed.gradedDays))
    }

    /// Held-out grades use the unramped fit trained on `valid <` that day's local midnight.
    /// The ramp pair is not an input, so it cannot change the gain.
    ///
    /// Runs after every batch of checked forecasts, so it reads each record once and fits only the days
    /// the window counts.
    static func assess(records: [VerifiedRecord], timeZone: TimeZone, now: Date, kappa: Double = kappa) -> Assessment {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let today = cal.startOfDay(for: now)
        let samples = Samples(records)
        // The rows of one valid hour share a day, and the calendar is the slow part.
        var dayOf: [Date: Date] = [:]
        var rowsByDay: [Date: [Int]] = [:]
        for (i, valid) in samples.valid.enumerated() {
            let day = dayOf[valid] ?? cal.startOfDay(for: valid)
            dayOf[valid] = day
            if day < today { rowsByDay[day, default: []].append(i) }
        }
        var graded: [Scored] = []
        for day in rowsByDay.keys.sorted(by: >) {
            let train = samples.training(asOf: day)
            // An earlier day trains on fewer rows still.
            guard train.wetHours >= minWetHours, train.pairs >= minPairs else { break }
            let fitted = fit(x: train.x, lead: train.lead, y: train.y, w: train.w, kappa: kappa)
            guard fitted.ok else { continue }
            graded.append(samples.score(rowsByDay[day] ?? [], curve: fitted.curve))
            if graded.count == heldOutWindow { break }
        }
        let window = graded.reversed()
        let pairs = window.reduce(0) { $0 + $1.n }
        let sumRaw = window.reduce(0.0) { $0 + $1.raw }
        let sumCal = window.reduce(0.0) { $0 + $1.cal }
        let gain = pairs > 0 ? (sumRaw - sumCal) / Double(pairs) : 0
        let todayTrain = samples.training(asOf: today)
        let ready = todayTrain.wetHours >= minWetHours && todayTrain.pairs >= minPairs
        let todayFit = ready ? fit(x: todayTrain.x, lead: todayTrain.lead, y: todayTrain.y, w: todayTrain.w, kappa: kappa)
                             : (curve: .identity, ok: false)
        return Assessment(fitA: todayFit.curve.a, fitB: todayFit.curve.b, fitLead: todayFit.curve.lead,
                          fitOK: todayFit.ok && ready,
                          trainingReady: ready, trainWetHours: todayTrain.wetHours, trainPairs: todayTrain.pairs,
                          gradedDays: window.count, windowPairs: pairs, gain: gain,
                          meanRaw: pairs > 0 ? sumRaw / Double(pairs) : 0,
                          meanCal: pairs > 0 ? sumCal / Double(pairs) : 0)
    }

    /// The fit that grades local day `day` (midnight). Outcomes on that day are not in the sample.
    static func fitAsOf(records: [VerifiedRecord], asOf: Date, kappa: Double = kappa) -> (curve: PopCurve, ok: Bool) {
        let prepared = prepare(records, asOf: asOf)
        return fit(x: prepared.x, lead: prepared.lead, y: prepared.y, w: prepared.w, kappa: kappa)
    }

    struct Prepared {
        var x: [Double]
        /// Each row's `leadTerm`.
        var lead: [Double]
        var y: [Double]
        var w: [Double]
        var pairs: Int
        var wetHours: Int
    }

    static func prepare(_ records: [VerifiedRecord], asOf: Date) -> Prepared {
        Samples(records).training(asOf: asOf)
    }

    private struct Scored { var n = 0; var raw = 0.0; var cal = 0.0 }

    /// The records a fit or a grade can use (a finite chance and a known outcome), in the records' order.
    /// Sums run in that order, so the result does not depend on how the days are walked.
    private struct Samples {
        var valid: [Date] = []
        var pop: [Double] = []
        var hours: [Double] = []
        var x: [Double] = []
        var lead: [Double] = []
        var y: [Double] = []
        /// One over the number of usable rows for the row's valid hour. An hour is forecast at up to 21
        /// leads and it rained in it or it didn't: its rows are one outcome, and they share one weight.
        var share: [Double] = []

        init(_ records: [VerifiedRecord]) {
            var rowsOfHour: [Date: Int] = [:]
            for rec in records {
                guard let pop = rec.r.values(.blend)?.pop, pop.isFinite, let wet = rec.o.wet else { continue }
                valid.append(rec.r.valid)
                self.pop.append(pop)
                hours.append(rec.r.leadHours)
                x.append(logit(pop))
                lead.append(leadTerm(rec.r.leadHours))
                y.append(wet ? 1 : 0)
                rowsOfHour[rec.r.valid, default: 0] += 1
            }
            share = valid.map { 1 / Double(rowsOfHour[$0] ?? 1) }
        }

        /// Every row valid before `asOf`, weighted by its hour's age then and its share of that hour.
        func training(asOf: Date) -> Prepared {
            var out = Prepared(x: [], lead: [], y: [], w: [], pairs: 0, wetHours: 0)
            var wetHours = Set<Int>()
            for i in valid.indices where valid[i] < asOf {
                let weight = PopWeightLearner.ageWeight(valid: valid[i], asOf: asOf)
                guard weight.isFinite, weight > 0 else { continue }
                out.x.append(x[i])
                out.lead.append(lead[i])
                out.y.append(y[i])
                out.w.append(weight * share[i])
                if y[i] == 1 { wetHours.insert(Int(valid[i].timeIntervalSince1970 / 3600)) }
            }
            out.pairs = out.x.count
            out.wetHours = wetHours.count
            return out
        }

        /// Raw and calibrated squared errors, summed over `rows`.
        func score(_ rows: [Int], curve: PopCurve) -> Scored {
            var out = Scored()
            for i in rows {
                let pr = min(1, max(0, pop[i] / 100))
                let pc = apply(pop[i], curve: curve, leadHours: hours[i]) / 100
                out.raw += (pr - y[i]) * (pr - y[i])
                out.cal += (pc - y[i]) * (pc - y[i])
                out.n += 1
            }
            return out
        }
    }

    private static func sigmoid(_ z: Double) -> Double {
        if z >= 0 {
            let e = exp(-z)
            return 1 / (1 + e)
        }
        let e = exp(z)
        return e / (1 + e)
    }

    /// Nil when the 2×2 Hessian is singular or the solution is non-finite.
    static func solve(h00: Double, h01: Double, h11: Double, ga: Double, gb: Double) -> (Double, Double)? {
        let det = h00 * h11 - h01 * h01
        if !det.isFinite || abs(det) < 1e-18 { return nil }
        let sa = (h11 * ga - h01 * gb) / det
        let sb = (h00 * gb - h01 * ga) / det
        if !sa.isFinite || !sb.isFinite { return nil }
        return (sa, sb)
    }

    /// The same for the symmetric 3×3 Hessian of the fit with a lead term. Singular also when the
    /// determinant is lost in the rounding of its own terms: without a ridge, rows that all share one lead
    /// make the lead column a multiple of the intercept's.
    static func solve(h00: Double, h01: Double, h02: Double, h11: Double, h12: Double, h22: Double,
                      ga: Double, gb: Double, gc: Double) -> (Double, Double, Double)? {
        let c00 = h11 * h22 - h12 * h12
        let c01 = h02 * h12 - h01 * h22
        let c02 = h01 * h12 - h02 * h11
        let c11 = h00 * h22 - h02 * h02
        let c12 = h01 * h02 - h00 * h12
        let c22 = h00 * h11 - h01 * h01
        let det = h00 * c00 + h01 * c01 + h02 * c02
        if !det.isFinite || abs(det) < 1e-18 || abs(det) <= 1e-12 * abs(h00 * h11 * h22) { return nil }
        let sa = (c00 * ga + c01 * gb + c02 * gc) / det
        let sb = (c01 * ga + c11 * gb + c12 * gc) / det
        let sc = (c02 * ga + c12 * gb + c22 * gc) / det
        if !sa.isFinite || !sb.isFinite || !sc.isFinite { return nil }
        return (sa, sb, sc)
    }
}

/// `pop-calibration.json`, version 1, beside `verified.jsonl`. Not synced. Log capped at 200 lines
/// and the file at 64 KB (oldest log lines dropped first).
struct PopCalibrationFile: Codable, Equatable, Sendable {
    static let fileName = "pop-calibration.json"
    static let formatVersion = 1

    var version: Int = formatVersion
    var entries: [PopCalibration.Entry] = []
    var log: [PopCalibration.LogLine] = []

    struct LoadResult: Sendable {
        var file: PopCalibrationFile
        var readOnly: Bool
    }

    static func load(from directory: URL) -> LoadResult {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else {
            return LoadResult(file: PopCalibrationFile(), readOnly: false)
        }
        return load(data: data)
    }

    static func load(data: Data) -> LoadResult {
        struct Probe: Decodable { var version: Int? }
        guard let probe = try? JSONDecoder().decode(Probe.self, from: data) else {
            return LoadResult(file: PopCalibrationFile(), readOnly: false)
        }
        guard probe.version == formatVersion else {
            return LoadResult(file: PopCalibrationFile(), readOnly: true)
        }
        guard let decoded = try? JSONDecoder().decode(PopCalibrationFile.self, from: data) else {
            return LoadResult(file: PopCalibrationFile(), readOnly: false)
        }
        return LoadResult(file: decoded, readOnly: false)
    }

    func entry(for loc: String) -> PopCalibration.Entry? { entries.first { $0.loc == loc } }

    mutating func upsert(_ entry: PopCalibration.Entry) {
        if let i = entries.firstIndex(where: { $0.loc == entry.loc }) {
            entries[i] = entry
        } else {
            entries.append(entry)
        }
        entries.sort { $0.loc < $1.loc }
    }

    func encoded() -> Data? {
        var copy = self
        if copy.log.count > PopCalibration.maxLogLines {
            copy.log.removeFirst(copy.log.count - PopCalibration.maxLogLines)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard var data = try? enc.encode(copy) else { return nil }
        while data.count > PopCalibration.maxFileBytes, !copy.log.isEmpty {
            copy.log.removeFirst()
            guard let next = try? enc.encode(copy) else { return nil }
            data = next
        }
        return data
    }

    func save(to directory: URL, readOnly: Bool) {
        guard !readOnly, let data = encoded() else { return }
        let url = directory.appendingPathComponent(Self.fileName)
        if let existing = try? Data(contentsOf: url), existing == data { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
