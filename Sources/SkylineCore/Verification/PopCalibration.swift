import Foundation

/// Held-out-gated Platt calibration of hourly rain chance.
///
/// The fit matches the backtest reference: start at (0, 1), full Newton step, clamp `a` to [-3, 3]
/// and `b` to [0.25, 2.5] after every step, stop at 50 iterations or when the clamped step is
/// under 1e-9. Rows with a non-finite input or a weight that is not strictly positive are dropped.
/// An empty sample, a singular Hessian, or a non-finite step returns the identity (0, 1) and does
/// not count as a successful fit, so a phase that was off cannot turn on from it.
enum PopCalibration {
    static let kappa = 100.0
    static let heldOutMinDays = 7
    static let heldOutWindow = 14
    static let heldOutOnGain = 0.001
    static let stayGain = 0.0
    static let minWetHours = 25
    static let minPairs = 300
    static let maxStepA = 0.10
    static let maxStepB = 0.05
    static let maxLogLines = 200
    static let maxFileBytes = 64 * 1024

    enum Phase: String, Codable, Sendable, Equatable {
        case collecting, on, paused
    }

    /// One city's persisted applied pair and the held-out window it was graded on.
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

        init(loc: String, a: Double = 0, b: Double = 1, appliedOn: String, phase: Phase = .collecting,
             heldOutDays: Int = 0, heldOutRawBrier: Double? = nil, heldOutCalBrier: Double? = nil,
             trainWetHours: Int = 0, trainPairs: Int = 0, autoOffAt: String? = nil,
             autoOffReason: String? = nil) {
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
        var fitOK: Bool
        var trainingReady: Bool
        var trainWetHours: Int
        var trainPairs: Int
        var gradedDays: Int
        var windowPairs: Int
        var gain: Double
        var meanRaw: Double
        var meanCal: Double
    }

    /// Live apply. PoP below 1% or above 99% is returned unchanged, then clamped to [0, 100].
    ///
    /// Fairbanks (reference a ≈ 0.170, b ≈ 0.601) is why the band exists: that fit maps 1% to about
    /// 7% while 0.99% stays 0.99%. The golden `calibrated_at_pop` numbers are the unbanded curve.
    static func apply(_ pop: Double, a: Double, b: Double) -> Double {
        guard pop.isFinite else { return 0 }
        if pop < 1 || pop > 99 { return min(100, max(0, pop)) }
        let out = unbanded(pop, a: a, b: b)
        guard out.isFinite else { return 0 }
        return min(100, max(0, out))
    }

    /// `100 * sigmoid(a + b * logit(clip(pop/100, 0.01, 0.99)))`, with no 1%/99% band.
    static func unbanded(_ pop: Double, a: Double, b: Double) -> Double {
        guard pop.isFinite, a.isFinite, b.isFinite else { return 0 }
        let p = min(0.99, max(0.01, pop / 100))
        let x = log(p / (1 - p))
        return 100 * sigmoid(a + b * x)
    }

    /// Hourly rain chance only. A precipitation icon is floored at `HourlyDisplay.popCutoff`
    /// after calibration; the icon itself is not touched. Nil probabilities stay nil.
    static func apply(hourly: inout [HourlyForecast], a: Double, b: Double) {
        for i in hourly.indices {
            guard let pop = hourly[i].precipitationProbability else { continue }
            var out = apply(pop, a: a, b: b)
            if hourly[i].condition.isPrecipitation {
                out = max(out, Double(HourlyDisplay.popCutoff))
            }
            hourly[i].precipitationProbability = min(100, max(0, out))
        }
    }

    /// Reference Newton fit. `ok` is false for an empty sample, a singular Hessian, or a non-finite step.
    static func fit(x: [Double], y: [Double], w: [Double], kappa: Double = kappa) -> (a: Double, b: Double, ok: Bool) {
        let n = min(x.count, y.count, w.count)
        var xs: [Double] = []
        var ys: [Double] = []
        var ws: [Double] = []
        xs.reserveCapacity(n)
        if n > 0 {
            for i in 0..<n {
                let xi = x[i], yi = y[i], wi = w[i]
                guard xi.isFinite, yi.isFinite, wi.isFinite, wi > 0 else { continue }
                xs.append(xi)
                ys.append(yi)
                ws.append(wi)
            }
        }
        if xs.isEmpty { return (0, 1, false) }
        var a = 0.0
        var b = 1.0
        for _ in 0..<50 {
            var ga = kappa * a
            var gb = kappa * (b - 1)
            var h00 = kappa
            var h01 = 0.0
            var h11 = kappa
            for i in xs.indices {
                let z = a + b * xs[i]
                let p = sigmoid(z)
                let diff = p - ys[i]
                let wi = ws[i]
                ga += wi * diff
                gb += wi * diff * xs[i]
                let h = wi * p * (1 - p)
                h00 += h
                h01 += h * xs[i]
                h11 += h * xs[i] * xs[i]
            }
            guard let step = solve(h00: h00, h01: h01, h11: h11, ga: ga, gb: gb) else {
                return (0, 1, false)
            }
            var na = a - step.0
            var nb = b - step.1
            if !na.isFinite || !nb.isFinite { return (0, 1, false) }
            na = min(max(na, -3), 3)
            nb = min(max(nb, 0.25), 2.5)
            let delta = max(abs(na - a), abs(nb - b))
            a = na
            b = nb
            if delta < 1e-9 { break }
        }
        return (a, b, true)
    }

    /// Fit from parallel PoP / wet / weight rows. Non-finite PoP or weight becomes a dropped row.
    static func fit(pops: [Double?], wets: [Double], weights: [Double?], kappa: Double = kappa) -> (a: Double, b: Double, ok: Bool) {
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

    /// One ramp step from the persisted pair toward today's fit. At most (0.10, 0.05).
    static func step(from a0: Double, _ b0: Double, toward a1: Double, _ b1: Double) -> (Double, Double) {
        let da = a1 - a0
        let db = b1 - b0
        let na = a0 + (abs(da) <= maxStepA ? da : (da > 0 ? maxStepA : -maxStepA))
        let nb = b0 + (abs(db) <= maxStepB ? db : (db > 0 ? maxStepB : -maxStepB))
        return (na, nb)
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
            let fitted = fit(x: train.x, y: train.y, w: train.w, kappa: kappa)
            guard fitted.ok else { continue }
            graded.append(samples.score(rowsByDay[day] ?? [], a: fitted.a, b: fitted.b))
            if graded.count == heldOutWindow { break }
        }
        let window = graded.reversed()
        let pairs = window.reduce(0) { $0 + $1.n }
        let sumRaw = window.reduce(0.0) { $0 + $1.raw }
        let sumCal = window.reduce(0.0) { $0 + $1.cal }
        let gain = pairs > 0 ? (sumRaw - sumCal) / Double(pairs) : 0
        let todayTrain = samples.training(asOf: today)
        let ready = todayTrain.wetHours >= minWetHours && todayTrain.pairs >= minPairs
        let todayFit = ready ? fit(x: todayTrain.x, y: todayTrain.y, w: todayTrain.w, kappa: kappa) : (a: 0, b: 1, ok: false)
        return Assessment(fitA: todayFit.a, fitB: todayFit.b, fitOK: todayFit.ok && ready,
                          trainingReady: ready, trainWetHours: todayTrain.wetHours, trainPairs: todayTrain.pairs,
                          gradedDays: window.count, windowPairs: pairs, gain: gain,
                          meanRaw: pairs > 0 ? sumRaw / Double(pairs) : 0,
                          meanCal: pairs > 0 ? sumCal / Double(pairs) : 0)
    }

    /// The fit that grades local day `day` (midnight). Outcomes on that day are not in the sample.
    static func fitAsOf(records: [VerifiedRecord], asOf: Date, kappa: Double = kappa) -> (a: Double, b: Double, ok: Bool) {
        let prepared = prepare(records, asOf: asOf)
        return fit(x: prepared.x, y: prepared.y, w: prepared.w, kappa: kappa)
    }

    struct Prepared {
        var x: [Double]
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
        var x: [Double] = []
        var y: [Double] = []

        init(_ records: [VerifiedRecord]) {
            for rec in records {
                guard let pop = rec.r.values(.blend)?.pop, pop.isFinite, let wet = rec.o.wet else { continue }
                valid.append(rec.r.valid)
                self.pop.append(pop)
                x.append(logit(pop))
                y.append(wet ? 1 : 0)
            }
        }

        /// Every row valid before `asOf`, weighted by its age then.
        func training(asOf: Date) -> Prepared {
            var out = Prepared(x: [], y: [], w: [], pairs: 0, wetHours: 0)
            var wetHours = Set<Int>()
            for i in valid.indices where valid[i] < asOf {
                let weight = PopWeightLearner.ageWeight(valid: valid[i], asOf: asOf)
                guard weight.isFinite, weight > 0 else { continue }
                out.x.append(x[i])
                out.y.append(y[i])
                out.w.append(weight)
                if y[i] == 1 { wetHours.insert(Int(valid[i].timeIntervalSince1970 / 3600)) }
            }
            out.pairs = out.x.count
            out.wetHours = wetHours.count
            return out
        }

        /// Raw and calibrated squared errors, summed over `rows`.
        func score(_ rows: [Int], a: Double, b: Double) -> Scored {
            var out = Scored()
            for i in rows {
                let pr = min(1, max(0, pop[i] / 100))
                let pc = apply(pop[i], a: a, b: b) / 100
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
