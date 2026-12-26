import Foundation

/// Walk-forward replay of a `verified.jsonl` log.
///
/// Records are read as a stream and scored in time order. A forecast issued at `t` is scored
/// with weights and bias learned only from hours whose valid time is strictly before `t`.
/// At one timestamp, scoring runs before learning, so an hour is not trained on itself.
///
/// `old` is the learner this change replaces: 14-day bias, no sign guard, no time-of-day offset,
/// temperature-only weights, 14-day weight age, a 0.25 daily multiplier step, and the raw
/// blended rain amount. `new` is the live path: 4-day bias, the sign guard, 6-hour blocks,
/// temperature and rain-amount weights, a 7-day RRFS gate, 6-day weight age, a 0.5 step,
/// and the rain-amount agreement with the displayed chance.
///
/// The new bias prior is 12 days. `n/(n+40)` was leaving about half of a steady cold bias
/// after two months, and a training search on the Oct–Dec 2026 log preferred 12 over 40 and
/// over picking between them from the trailing window. Platt calibration is not re-fit: a
/// walk-forward reliability fit raised held-out Brier, and both policies already see the same
/// stored chances. Pop weights stay on the 14-day learner for both policies: a 6-day age
/// raised held-out Brier.
///
/// Rain amounts are scored against the gauge (`RainAmountAgreement.measured`), not the wet-hour
/// label: the label also counts drizzle and snow that no gauge registers, and an amount is a claim
/// about the gauge. Against the label the same search preferred the lift everywhere; against the
/// gauge four in five of the hours it raised measured nothing. So the lift is gated as the live
/// path gates it: off at a lead where a city's past candidate hours rarely measured rain.
///
/// Both policies count best_match's rain chance once. A city where it repeats another model's
/// (`PopWeightLearner.repeatedVoters`) blends that number with that model's weight alone.
public enum ForecastReplay {
    public struct Summary: Sendable, Equatable {
        public var text: String
        /// Overall displayed-temperature MAE, °C.
        public var oldTempMAEC: Double
        public var newTempMAEC: Double
        /// Overall rain-chance Brier, 0–1.
        public var oldBrier: Double
        public var newBrier: Double
        /// Best single model (blend excluded). NaN when fewer than 20 pairs.
        public var bestTempMAEC: Double
        public var bestBrier: Double
        public var tempPairs: Int
        public var rainPairs: Int
        /// Overall rain amount against the gauge, old policy and new.
        public var oldAmount: AmountScore
        public var newAmount: AmountScore
    }

    /// A rain amount against the gauge at `RainAmountAgreement.hitMM`. An hour is called when the
    /// forecast amount reaches the line and measured when the gauge's did.
    public struct AmountScore: Sendable, Equatable {
        /// Called and measured.
        public var hits = 0
        /// Measured, not called.
        public var misses = 0
        /// Called, not measured.
        public var falseAlarms = 0
        /// Neither.
        public var quiet = 0

        public init() {}

        public mutating func add(forecastMM: Double, measured: Bool) {
            let called = forecastMM >= RainAmountAgreement.hitMM
            switch (called, measured) {
            case (true, true): hits += 1
            case (false, true): misses += 1
            case (true, false): falseAlarms += 1
            case (false, false): quiet += 1
            }
        }

        public var pod: Double? {
            let measuredHours = hits + misses
            return measuredHours > 0 ? Double(hits) / Double(measuredHours) : nil
        }
        public var far: Double? {
            let called = hits + falseAlarms
            return called > 0 ? Double(falseAlarms) / Double(called) : nil
        }
        public var csi: Double? {
            let denom = hits + misses + falseAlarms
            return denom > 0 ? Double(hits) / Double(denom) : nil
        }
        public var ets: Double? {
            let total = hits + misses + falseAlarms + quiet
            guard total > 0 else { return nil }
            let hitRandom = Double(hits + misses) * Double(hits + falseAlarms) / Double(total)
            let denom = Double(hits + misses + falseAlarms) - hitRandom
            guard denom != 0 else { return nil }
            return (Double(hits) - hitRandom) / denom
        }
        public var scored: Int { hits + misses + falseAlarms + quiet }
    }

    /// Scoring window and the new-policy knobs a tuning run is allowed to change.
    /// Learning always uses every earlier hour. `scoreFrom` / `scoreUntil` only decide which
    /// valid times are added to the tables (valid ≥ since and valid < until).
    public struct Options: Sendable, Equatable {
        public var scoreFrom: Date?
        public var scoreUntil: Date?
        /// `nil` picks `BiasCorrection.fastShrink` or 40 from the trailing window. A number forces that
        /// day-prior. The default is the one the app uses, `BiasCorrection.fastShrink`.
        public var shrinkPrior: Double?
        /// Suppress the rain-amount lift at a lead where fewer than this share of the city's past
        /// candidate hours measured rain. `0` always lifts. Below `0` never lifts. The default is the
        /// live gate, `RainAmountAgreement.minMeasuredRate`.
        public var rainMinMeasuredRate: Double
        public var weightHalfLife: Double
        public var weightStep: Double
        /// How the new policy's bias correction is switched on and off. The default is the live rule.
        public var biasGate: BiasGate

        public init(scoreFrom: Date? = nil, scoreUntil: Date? = nil,
                    shrinkPrior: Double? = BiasCorrection.fastShrink,
                    rainMinMeasuredRate: Double = RainAmountAgreement.minMeasuredRate,
                    weightHalfLife: Double = AdaptiveWeighting.weightHalfLifeDays,
                    weightStep: Double = AdaptiveWeighting.maxDailyMultiplierDelta,
                    biasGate: BiasGate = .live) {
            self.scoreFrom = scoreFrom
            self.scoreUntil = scoreUntil
            self.shrinkPrior = shrinkPrior
            self.rainMinMeasuredRate = rainMinMeasuredRate
            self.weightHalfLife = weightHalfLife
            self.weightStep = weightStep
            self.biasGate = biasGate
        }

        func scores(_ valid: Date) -> Bool {
            if let scoreFrom, valid < scoreFrom { return false }
            if let scoreUntil, valid >= scoreUntil { return false }
            return true
        }
    }

    /// What, besides the day and pair counts, decides whether the new policy applies a bias offset.
    /// The old policy has none of it.
    public struct BiasGate: Sendable, Equatable {
        /// The held-out on/off rule of the live refresh (`BiasCorrection.heldOutGain` / `heldOutOn`):
        /// an offset applies only while it would have cut the error on the last graded days. Worked out
        /// once per city, lead and local day, from the pairs valid before that day, as the live one is.
        public var heldOut: Bool
        /// Grade that rule on the offset an hour is shown with, its time-of-day part included. False grades
        /// the lead offset alone, which is what the live rule did before the two were brought together.
        public var heldOutGradesTimeOfDay: Bool
        /// Leave the correction off where the day-to-day spread of the daily-mean error is above this
        /// (`BiasCorrection.dailyErrorSpread`). Nil never does.
        public var maxDailyErrorSpreadC: Double?

        public init(heldOut: Bool, heldOutGradesTimeOfDay: Bool, maxDailyErrorSpreadC: Double?) {
            self.heldOut = heldOut
            self.heldOutGradesTimeOfDay = heldOutGradesTimeOfDay
            self.maxDailyErrorSpreadC = maxDailyErrorSpreadC
        }

        /// As the app does it.
        public static let live = BiasGate(heldOut: true, heldOutGradesTimeOfDay: true,
                                          maxDailyErrorSpreadC: BiasCorrection.maxDailyErrorSpreadC)
        /// Day and pair counts only. What this replay did before it knew the two rules.
        public static let countsOnly = BiasGate(heldOut: false, heldOutGradesTimeOfDay: false,
                                                maxDailyErrorSpreadC: nil)
    }

    public static let newYorkKey = "40.7128,-74.0060"

    public static func run(path: String, options: Options = Options()) throws -> Summary {
        try evaluate(read(path: path), options: options)
    }

    /// Streams newline-delimited `VerifiedRecord`s. Dates are seconds since 1970.
    /// A line that does not decode is skipped. The whole file is never loaded as one `Data`.
    public static func read(path: String) throws -> [VerifiedRecord] {
        let url = URL(fileURLWithPath: path)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var records: [VerifiedRecord] = []
        var buffer = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            buffer.append(chunk)
            consumeLines(in: &buffer, decoder: decoder, into: &records, flush: false)
        }
        consumeLines(in: &buffer, decoder: decoder, into: &records, flush: true)
        return records
    }

    public static func evaluate(_ records: [VerifiedRecord], options: Options = Options()) -> Summary {
        let engine = Engine()
        engine.options = options
        return engine.evaluate(records)
    }

    /// Search the new-policy knobs on hours valid before the last 14 days, then score that
    /// choice on the last 14 days. The holdout hours are not an input to the choice.
    public static func tune(_ records: [VerifiedRecord]) -> String {
        let maxValid = records.map { $0.r.valid }.max() ?? Date(timeIntervalSince1970: 0)
        let cutoff = maxValid.addingTimeInterval(-14 * 86400)
        let grid: [(String, Options)] = tuneGrid(cutoff: cutoff)
        var lines = ["TUNE training window: valid < \(iso(cutoff)). Holdout is not scored here."]
        lines.append("choice rule: among configs that do not lose temperature MAE, Brier, or amount ETS")
        lines.append("on OVERALL, My Location, and New York, the lowest OVERALL temperature MAE, then Brier, then highest ETS.")
        var ranked: [(name: String, options: Options, loss: Double, ok: Bool)] = []
        for (name, options) in grid {
            let engine = Engine()
            engine.options = options
            _ = engine.evaluate(records)
            let ok = engine.qualifies()
            let loss = engine.trainLoss()
            ranked.append((name, options, loss, ok))
            lines.append(String(format: "%@  %@  loss %.4f  %@", name, ok ? "ok" : "FAIL", loss, engine.trainLine()))
        }
        let winner = ranked.filter(\.ok).min { $0.loss < $1.loss } ?? ranked.min { $0.loss < $1.loss }
        guard let winner else { return lines.joined(separator: "\n") }
        lines.append("")
        lines.append("CHOSEN \(winner.name) shrink=\(winner.options.shrinkPrior.map { String($0) } ?? "adaptive") rainMinMeasuredRate=\(winner.options.rainMinMeasuredRate) weightHalfLife=\(winner.options.weightHalfLife) step=\(winner.options.weightStep)")
        var hold = winner.options
        hold.scoreFrom = cutoff
        hold.scoreUntil = nil
        lines.append("")
        lines.append("HELD OUT valid ≥ \(iso(cutoff)) with the chosen config. This window was not used to choose it.")
        lines.append(evaluate(records, options: hold).text)
        return lines.joined(separator: "\n")
    }

    private static func tuneGrid(cutoff: Date) -> [(String, Options)] {
        var grid: [(String, Options)] = []
        let shrinks: [(String, Double?)] = [("adapt", nil), ("s6", 6), ("s12", 12), ("s40", 40)]
        // rainMinMeasuredRate < 0 never lifts. 0 always lifts. The gate suppresses a lead that rarely measures.
        let rains: [(String, Double)] = [("off", -1), ("gate", RainAmountAgreement.minMeasuredRate), ("lift", 0)]
        for shrink in shrinks {
            for rain in rains {
                let name = "\(shrink.0)-\(rain.0)"
                let options = Options(scoreFrom: nil, scoreUntil: cutoff, shrinkPrior: shrink.1,
                                      rainMinMeasuredRate: rain.1)
                grid.append((name, options))
            }
        }
        return grid
    }

    private static func iso(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private static func consumeLines(in buffer: inout Data, decoder: JSONDecoder,
                                     into records: inout [VerifiedRecord], flush: Bool) {
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 0x0A) {
            let line = buffer[start..<newline]
            start = buffer.index(after: newline)
            append(line, decoder: decoder, into: &records)
        }
        if start > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<start)
        }
        if flush, !buffer.isEmpty {
            append(buffer[...], decoder: decoder, into: &records)
            buffer.removeAll(keepingCapacity: false)
        }
    }

    private static func append(_ line: Data, decoder: JSONDecoder, into records: inout [VerifiedRecord]) {
        var bytes = [UInt8](line)
        while let first = bytes.first, first == 0x20 || first == 0x09 || first == 0x0D { bytes.removeFirst() }
        while let last = bytes.last, last == 0x20 || last == 0x09 || last == 0x0D { bytes.removeLast() }
        guard !bytes.isEmpty, let rec = try? decoder.decode(VerifiedRecord.self, from: Data(bytes)) else { return }
        records.append(rec)
    }
}

// MARK: - Replay

private struct ReplayPolicy {
    var name: String
    var weightHalfLife: Double
    var biasHalfLife: Double
    var step: Double
    var learnRain: Bool
    var rrfsMinDays: Double?
    var signGuard: Bool
    var tod: Bool
    var agreeRain: Bool

    static let old = ReplayPolicy(name: "old", weightHalfLife: 14, biasHalfLife: BiasCorrection.halfLifeDays,
                                  step: 0.25, learnRain: false, rrfsMinDays: nil, signGuard: false,
                                  tod: false, agreeRain: false)
    static let new = ReplayPolicy(name: "new", weightHalfLife: AdaptiveWeighting.weightHalfLifeDays,
                                  biasHalfLife: BiasCorrection.fastHalfLifeDays,
                                  step: AdaptiveWeighting.maxDailyMultiplierDelta, learnRain: true,
                                  rrfsMinDays: AdaptiveWeighting.rrfsGraduateDays, signGuard: true,
                                  tod: true, agreeRain: true)
}

private struct SkillCell {
    var tempN = 0.0
    var tempAbs = 0.0
    var tempBias = 0.0
    var rainN = 0.0
    var rainWrong = 0.0
}

private struct PopCell {
    var sumE = 0.0
    var n = 0.0
    var wetHours = Set<Int>()
    var wetDays = Set<Int>()
}

private struct BiasCell {
    var sumE = 0.0
    var n = 0
}

private struct PolicyMemory {
    var lead: [CorrectionTarget: [Int: BiasCell]] = [:]
    var block: [CorrectionTarget: [Int: [Int: BiasCell]]] = [:]
    var applied: [CorrectionTarget: Double] = [:]
    var appliedDay: [CorrectionTarget: Int] = [:]
    var blockApplied: [CorrectionTarget: [Int: Double]] = [:]
    var recent: [CorrectionTarget: [(day: Int, error: Double, localHour: Double)]] = [:]
    /// Whether the held-out rule has the target's correction on, and the local day that was worked out for.
    var heldOutOn: [CorrectionTarget: Bool] = [:]
    var heldOutDay: [CorrectionTarget: Int] = [:]
    var shrinkDay: [CorrectionTarget: (day: Int, prior: Double)] = [:]
    var weights = BlendWeights()
    var pop: [LeadBucket: [VerificationSource: Double]] = [:]
    var weightDay: Int?
    var tempProposal = BlendWeights()
    var popProposal: [LeadBucket: [VerificationSource: Double]] = [:]
}

private final class CityBook {
    let zone: TimeZone
    let coordinate: Coordinate?
    let bestMatchIsCopy: Bool
    var skill: [Int: [LeadBucket: [VerificationSource: SkillCell]]] = [:]
    var tempDays: [LeadBucket: [VerificationSource: Set<Int>]] = [:]
    var rainDays: [LeadBucket: [VerificationSource: Set<Int>]] = [:]
    var pop: [LeadBucket: [VerificationSource: [Int: PopCell]]] = [:]
    /// best_match's rain chance against each model's, over the hours learned so far.
    var popTwins: [VerificationSource: PopWeightLearner.TwinCount] = [:]
    var memory: [String: PolicyMemory] = ["old": PolicyMemory(), "new": PolicyMemory()]
    var liftSamples: [LeadBucket: RainAmountAgreement.Tally] = [:]
    var dirty = true

    init(key: String) {
        if let coordinate = AppliedTemperatureWeightStore.coordinate(fromLocationKey: key) {
            self.coordinate = coordinate
            self.zone = AppliedTemperatureWeightStore.inferredTimeZone(for: coordinate)
            self.bestMatchIsCopy = coordinate.isInCONUS
        } else {
            self.coordinate = nil
            self.zone = TimeZone(secondsFromGMT: 0)!
            self.bestMatchIsCopy = false
        }
    }
}

private struct TempAcc {
    var absSum = 0.0
    var biasSum = 0.0
    var n = 0
    mutating func add(forecast: Double, observed: Double) {
        let error = forecast - observed
        absSum += abs(error)
        biasSum += error
        n += 1
    }
    var mae: Double? { n > 0 ? absSum / Double(n) : nil }
    var bias: Double? { n > 0 ? biasSum / Double(n) : nil }
}

private struct BrierAcc {
    var sum = 0.0
    var n = 0
    mutating func add(percent: Double, wet: Bool) {
        let p = min(1, max(0, percent / 100))
        let y = wet ? 1.0 : 0.0
        sum += (p - y) * (p - y)
        n += 1
    }
    var brier: Double? { n > 0 ? sum / Double(n) : nil }
}

private typealias AmountAcc = ForecastReplay.AmountScore

private struct PairDiff {
    var n = 0
    var sum = 0.0
    var sumSq = 0.0
    mutating func add(_ delta: Double) {
        n += 1
        sum += delta
        sumSq += delta * delta
    }
    var mean: Double? { n > 0 ? sum / Double(n) : nil }
    /// 95% interval of the mean. Nil below 2 pairs.
    var interval: (low: Double, high: Double)? {
        guard n >= 2, let mean else { return nil }
        let variance = (sumSq - sum * sum / Double(n)) / Double(n - 1)
        let se = (max(0, variance) / Double(n)).squareRoot()
        return (mean - 1.96 * se, mean + 1.96 * se)
    }
}

private struct SameAcc {
    var model = TempAcc()
    var old = TempAcc()
    var new = TempAcc()
    var modelBrier = BrierAcc()
    var oldBrier = BrierAcc()
    var newBrier = BrierAcc()
    var modelAmount = AmountAcc()
    var oldAmount = AmountAcc()
    var newAmount = AmountAcc()
}

private struct SeriesKey: Hashable {
    var city: String
    var series: String
    var bucket: String
}

private final class Engine {
    var options = ForecastReplay.Options()
    var cities: [String: CityBook] = [:]
    var temp: [SeriesKey: TempAcc] = [:]
    var brier: [SeriesKey: BrierAcc] = [:]
    var amount: [SeriesKey: AmountAcc] = [:]
    var same: [SeriesKey: SameAcc] = [:]
    var tempGap: [SeriesKey: PairDiff] = [:]
    var brierGap: [SeriesKey: PairDiff] = [:]
    var pendingOld: [Double?] = []
    var pendingNew: [Double?] = []
    var pendingLift: [LeadBucket?] = []

    func evaluate(_ records: [VerifiedRecord]) -> ForecastReplay.Summary {
        pendingOld = Array(repeating: nil, count: records.count)
        pendingNew = Array(repeating: nil, count: records.count)
        pendingLift = Array(repeating: nil, count: records.count)
        var events: [(time: Double, kind: Int, index: Int)] = []
        events.reserveCapacity(records.count * 2)
        for (i, rec) in records.enumerated() {
            events.append((rec.r.issued.timeIntervalSince1970, 0, i))
            events.append((rec.r.valid.timeIntervalSince1970, 1, i))
        }
        events.sort { a, b in
            if a.time != b.time { return a.time < b.time }
            if a.kind != b.kind { return a.kind < b.kind }
            return a.index < b.index
        }
        for event in events {
            if event.kind == 0 {
                score(records[event.index], index: event.index)
            } else {
                learn(records[event.index], index: event.index)
            }
        }
        return report()
    }

    func score(_ rec: VerifiedRecord, index: Int) {
        let book = city(rec.r.loc)
        let issuedDay = localDayKey(rec.r.issued, zone: book.zone)
        prepare(book, asOf: rec.r.issued, issuedDay: issuedDay)
        let oldW = book.memory["old"] ?? PolicyMemory()
        let newW = book.memory["new"] ?? PolicyMemory()
        let oldTemp = reblendTemperature(rec, weights: merged(oldW), book: book)
        let newTemp = reblendTemperature(rec, weights: merged(newW), book: book)
        pendingOld[index] = oldTemp
        pendingNew[index] = newTemp
        let oldOff = displayedOffset(policy: .old, book: book, rec: rec, issuedDay: issuedDay)
        let newOff = displayedOffset(policy: .new, book: book, rec: rec, issuedDay: issuedDay)
        let scored = options.scores(rec.r.valid)
        if scored, let observed = rec.o.t, observed.isFinite {
            let oldDisplayed = oldTemp.map { $0 + oldOff }
            let newDisplayed = newTemp.map { $0 + newOff }
            if let forecast = oldDisplayed {
                addTemp(city: rec.r.loc, series: "old", rec: rec, forecast: forecast, observed: observed)
            }
            if let forecast = newDisplayed {
                addTemp(city: rec.r.loc, series: "new", rec: rec, forecast: forecast, observed: observed)
            }
            if let oldDisplayed, let newDisplayed {
                addGap(&tempGap, city: rec.r.loc, rec: rec,
                      delta: abs(newDisplayed - observed) - abs(oldDisplayed - observed))
            }
            for source in VerificationSource.inputs {
                guard let forecast = rec.r.values(source)?.t, forecast.isFinite else { continue }
                addTemp(city: rec.r.loc, series: source.rawValue, rec: rec,
                        forecast: forecast, observed: observed)
                if let oldDisplayed, let newDisplayed {
                    addSameTemp(city: rec.r.loc, model: source.rawValue, rec: rec,
                                forecast: forecast, old: oldDisplayed, new: newDisplayed, observed: observed)
                }
            }
        }
        // The chance is graded on the wet-hour label and the amount on the gauge. An hour can have either.
        let wet = rec.o.wet
        let measured = RainAmountAgreement.measured(rec.o)
        guard wet != nil || measured != nil else { return }
        let oldPop = reblendPop(rec, weights: merged(oldW), book: book)
        let newPop = reblendPop(rec, weights: merged(newW), book: book)
        let oldAmount = reblendAmount(rec, weights: merged(oldW), book: book)
        let rawNewAmount = reblendAmount(rec, weights: merged(newW), book: book)
        let stat = book.liftSamples[rec.r.bucket] ?? RainAmountAgreement.Tally()
        let suppress = options.rainMinMeasuredRate > 0 && stat.n >= RainAmountAgreement.minSamples
            && Double(stat.measured) / Double(stat.n) < options.rainMinMeasuredRate
        var newAmount = rawNewAmount
        if ReplayPolicy.new.agreeRain, options.rainMinMeasuredRate >= 0, !suppress {
            newAmount = RainAmountAgreement.adjusted(amount: rawNewAmount, chancePercent: newPop)
        }
        if RainAmountAgreement.isCandidate(amount: rawNewAmount, chancePercent: newPop) {
            pendingLift[index] = rec.r.bucket
        }
        guard scored else { return }
        if let wet {
            if let oldPop {
                addBrier(city: rec.r.loc, series: "old", rec: rec, percent: oldPop, wet: wet)
            }
            if let newPop {
                addBrier(city: rec.r.loc, series: "new", rec: rec, percent: newPop, wet: wet)
            }
            if let oldPop, let newPop {
                addGap(&brierGap, city: rec.r.loc, rec: rec,
                      delta: brierTerm(newPop, wet) - brierTerm(oldPop, wet))
            }
        }
        if let measured {
            if let oldAmount {
                addAmount(city: rec.r.loc, series: "old", rec: rec, amount: oldAmount, measured: measured)
            }
            if let newAmount {
                addAmount(city: rec.r.loc, series: "new", rec: rec, amount: newAmount, measured: measured)
            }
        }
        for source in VerificationSource.inputs {
            if let wet, let pop = rec.r.values(source)?.pop, pop.isFinite {
                addBrier(city: rec.r.loc, series: source.rawValue, rec: rec, percent: pop, wet: wet)
                if let oldPop, let newPop {
                    addSameBrier(city: rec.r.loc, model: source.rawValue, rec: rec,
                                 forecast: pop, old: oldPop, new: newPop, wet: wet)
                }
            }
            if let measured, let amount = rec.r.values(source)?.p, amount.isFinite {
                addAmount(city: rec.r.loc, series: source.rawValue, rec: rec, amount: amount, measured: measured)
                if let oldAmount, let newAmount {
                    addSameAmount(city: rec.r.loc, model: source.rawValue, rec: rec,
                                  forecast: amount, old: oldAmount, new: newAmount, measured: measured)
                }
            }
        }
    }

    func brierTerm(_ percent: Double, _ wet: Bool) -> Double {
        let p = min(1, max(0, percent / 100))
        let y = wet ? 1.0 : 0.0
        return (p - y) * (p - y)
    }

    func learn(_ rec: VerifiedRecord, index: Int) {
        let book = city(rec.r.loc)
        foldSkill(rec, book: book)
        if let bucket = pendingLift[index], let measured = RainAmountAgreement.measured(rec.o) {
            var stat = book.liftSamples[bucket] ?? RainAmountAgreement.Tally()
            stat.n += 1
            if measured { stat.measured += 1 }
            book.liftSamples[bucket] = stat
        }
        let lead = rec.r.leadHours
        guard lead >= BiasCorrection.minLeadHoursForLearning, let observed = rec.o.t, observed.isFinite else {
            book.dirty = true
            return
        }
        // A negative lead was learned before it could be scored. Skip that bias sample.
        guard pendingOld[index] != nil || pendingNew[index] != nil else {
            book.dirty = true
            return
        }
        let day = localDayKey(rec.r.valid, zone: book.zone)
        let target = CorrectionTarget(bucket: LeadBucket(leadHours: lead))
        let block = BiasCorrection.localHourBlock(rec.r.valid, timeZone: book.zone)
        let hour = BiasCorrection.localHour(rec.r.valid, timeZone: book.zone)
        if let raw = pendingOld[index] {
            var memory = book.memory["old"] ?? PolicyMemory()
            addBias(&memory, target: target, day: day, block: block, localHour: hour, error: raw - observed)
            book.memory["old"] = memory
        }
        if let raw = pendingNew[index] {
            var memory = book.memory["new"] ?? PolicyMemory()
            addBias(&memory, target: target, day: day, block: block, localHour: hour, error: raw - observed)
            book.memory["new"] = memory
        }
        book.dirty = true
    }

    func city(_ key: String) -> CityBook {
        if let book = cities[key] { return book }
        let book = CityBook(key: key)
        cities[key] = book
        return book
    }

    func localDayKey(_ date: Date, zone: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return Int(cal.startOfDay(for: date).timeIntervalSince1970)
    }

    func prepare(_ book: CityBook, asOf: Date, issuedDay: Int) {
        if book.dirty {
            book.memory["old"]?.tempProposal = proposeTemperature(book, policy: .old, asOf: asOf)
            book.memory["new"]?.tempProposal = proposeTemperature(book, policy: .new, asOf: asOf)
            book.memory["old"]?.popProposal = proposePop(book, halfLife: halfLife(.old), asOf: asOf)
            // Rain-chance age stays at 14 days for both. A 6-day age raised held-out Brier.
            book.memory["new"]?.popProposal = proposePop(book, halfLife: ReplayPolicy.old.weightHalfLife, asOf: asOf)
            book.dirty = false
        }
        stepWeights(book, policy: .old, issuedDay: issuedDay)
        stepWeights(book, policy: .new, issuedDay: issuedDay)
    }

    func stepWeights(_ book: CityBook, policy: ReplayPolicy, issuedDay: Int) {
        guard var memory = book.memory[policy.name] else { return }
        if memory.weightDay == issuedDay {
            book.memory[policy.name] = memory
            return
        }
        let step = self.step(policy)
        memory.weights = rateLimit(previous: memory.weights, proposal: memory.tempProposal,
                                   step: step, rain: policy.learnRain ? memory.tempProposal : .neutral)
        if !policy.learnRain { memory.weights.multipliers[.rain] = nil }
        let popStep = policy.name == "new" ? ReplayPolicy.old.step : step
        memory.pop = rateLimitPop(previous: memory.pop, proposal: memory.popProposal, step: popStep)
        memory.weightDay = issuedDay
        book.memory[policy.name] = memory
    }

    func merged(_ memory: PolicyMemory) -> BlendWeights {
        var weights = memory.weights
        if !memory.pop.isEmpty { weights.multipliers[.pop] = memory.pop }
        return weights
    }

    func proposeTemperature(_ book: CityBook, policy: ReplayPolicy, asOf: Date) -> BlendWeights {
        var scores = AccuracyScorer.Scores()
        let asOfDay = asOf.timeIntervalSince1970 / 86400
        for (day, buckets) in book.skill {
            let age = max(0, asOfDay - Double(day))
            let weight = pow(0.5, age / halfLife(policy))
            guard weight.isFinite, weight > 0 else { continue }
            for (bucket, sources) in buckets {
                for (source, cell) in sources {
                    var score = scores.byBucket[bucket]?[source] ?? SourceScore(source: source)
                    if cell.tempN > 0 {
                        score.tempN += weight * cell.tempN
                        score.tempAbs += weight * cell.tempAbs
                        score.tempBias += weight * cell.tempBias
                        if book.tempDays[bucket]?[source]?.contains(day) == true {
                            score.tempDays.insert(day)
                        }
                    }
                    if policy.learnRain, cell.rainN > 0 {
                        score.amountRainN += weight * cell.rainN
                        score.amountRainWrong += weight * cell.rainWrong
                        if book.rainDays[bucket]?[source]?.contains(day) == true {
                            score.rainDays.insert(day)
                        }
                    }
                    scores.byBucket[bucket, default: [:]][source] = score
                }
            }
        }
        var days = Set<Int>()
        for set in book.tempDays.values {
            for sourceDays in set.values { days.formUnion(sourceDays) }
        }
        scores.days = Double(days.count)
        var config = AdaptiveWeighting.Config()
        config.kinds = policy.learnRain ? [.temperature, .rain] : [.temperature]
        config.rrfsMinDays = policy.rrfsMinDays
        config.longLeadStricterGates = book.bestMatchIsCopy
        return AdaptiveWeighting.weights(from: scores, config: config)
    }

    func proposePop(_ book: CityBook, halfLife: Double, asOf: Date) -> [LeadBucket: [VerificationSource: Double]] {
        var candidates: [VerificationSource] = [.nws, .ecmwf, .icon, .gfs]
        if PopWeightLearner.bestMatchTwin(book.popTwins) == nil { candidates.append(.bestMatch) }
        let asOfDay = asOf.timeIntervalSince1970 / 86400
        var out: [LeadBucket: [VerificationSource: Double]] = [:]
        for bucket in LeadBucket.allCases {
            let samples = bucket == .h0to6 ? PopWeightConfig.shortSamples : PopWeightConfig.longSamples
            let needDays = bucket == .h0to6 ? PopWeightConfig.shortDays : PopWeightConfig.longDays
            var errs: [VerificationSource: (brier: Double, n: Double)] = [:]
            for source in candidates {
                guard let byDay = book.pop[bucket]?[source] else { continue }
                var sumE = 0.0
                var sumW = 0.0
                var days = Set<Int>()
                var wetHours = Set<Int>()
                var wetDays = Set<Int>()
                for (day, cell) in byDay where cell.n > 0 {
                    let age = max(0, asOfDay - Double(day))
                    let weight = pow(0.5, age / halfLife)
                    sumE += weight * cell.sumE
                    sumW += weight * cell.n
                    days.insert(day)
                    wetHours.formUnion(cell.wetHours)
                    wetDays.formUnion(cell.wetDays)
                }
                guard sumW >= samples, days.count >= needDays,
                      wetHours.count >= PopWeightConfig.minWetHours,
                      wetDays.count >= PopWeightConfig.minWetDays, sumW > 0 else { continue }
                errs[source] = (max(sumE / sumW, PopWeightConfig.brierFloor), sumW)
            }
            if let row = PopWeightLearner.multipliers(errs: errs) { out[bucket] = row }
        }
        return out
    }

    func displayedOffset(policy: ReplayPolicy, book: CityBook, rec: VerifiedRecord, issuedDay: Int) -> Double {
        guard var memory = book.memory[policy.name] else { return 0 }
        var tod: [CorrectionTarget: [Int: Double]] = [:]
        for target in CorrectionTarget.allCases {
            let rows = trainingRows(memory.lead[target] ?? [:], target: target, block: nil, loc: "replay")
            let gated = BiasCorrection.gate(rows: rows, target: target, sitingOK: true,
                                            switchOn: true, measurementOn: true)
            let shrink = shrinkPrior(policy, memory: &memory, target: target, rows: rows,
                                    issued: rec.r.issued, issuedDay: issuedDay)
            let (estimate, _) = BiasCorrection.estimate(rows: rows, asOf: rec.r.issued,
                                                       halfLifeDays: policy.biasHalfLife, shrinkPrior: shrink)
            let active = gated && allowed(policy, memory: &memory, target: target, rows: rows,
                                          issuedDay: issuedDay, shrink: shrink)
            let targetC = active ? -estimate : 0
            let same = memory.appliedDay[target] == issuedDay
            let recent = recentBias(memory.lead[target] ?? [:], issuedDay: issuedDay)
            let minPairs = target.isHourly ? BiasCorrection.signGuardMinPairs : BiasCorrection.signGuardMinDaily
            let applied = BiasCorrection.rateLimited(
                previous: memory.applied[target] ?? 0, targetC: targetC,
                sameLocalDay: same && active, forceZero: !active,
                recentBiasC: policy.signGuard ? recent.bias : nil,
                recentPairs: policy.signGuard ? recent.pairs : 0,
                guardMinPairs: minPairs)
            memory.applied[target] = applied
            if policy.tod, active, target.isHourly {
                tod[target] = blockOffsets(policy: policy, memory: &memory, target: target,
                                           lead: applied, issued: rec.r.issued, issuedDay: issuedDay,
                                           sameDay: same, shrink: shrink)
            }
            memory.appliedDay[target] = issuedDay
        }
        book.memory[policy.name] = memory
        return BiasCorrection.displayedHourlyOffset(leadHours: rec.r.leadHours, valid: rec.r.valid,
                                                    timeZone: book.zone, offsets: memory.applied, tod: tod)
    }

    /// The new policy's held-out and spread rules (`ForecastReplay.BiasGate`), each worked out once per
    /// local day from the days before it, as the live refresh does. The old policy applies whenever the
    /// day and pair counts are met.
    func allowed(_ policy: ReplayPolicy, memory: inout PolicyMemory, target: CorrectionTarget,
                 rows: [TrainingRow], issuedDay: Int, shrink: Double) -> Bool {
        guard policy.name == "new", target.isHourly else { return true }
        let gate = options.biasGate
        guard gate.heldOut || gate.maxDailyErrorSpreadC != nil else { return true }
        let today = Date(timeIntervalSince1970: Double(issuedDay))
        let earlier = rows.filter { $0.localDay < today }
        if let limit = gate.maxDailyErrorSpreadC, let spread = BiasCorrection.dailyErrorSpread(rows: earlier),
           spread > limit {
            return false
        }
        guard gate.heldOut else { return true }
        if memory.heldOutDay[target] == issuedDay { return memory.heldOutOn[target] ?? false }
        let errors = (memory.recent[target] ?? []).map {
            HeldOutError(day: Date(timeIntervalSince1970: Double($0.day)), error: $0.error, localHour: $0.localHour)
        }
        var blockRows: [TrainingRow] = []
        if gate.heldOutGradesTimeOfDay, policy.tod {
            for (block, cells) in memory.block[target] ?? [:] {
                blockRows += trainingRows(cells, target: target, block: block, loc: "replay")
            }
        }
        let gain = BiasCorrection.heldOutGain(rows: earlier, pairErrors: errors, asOfDay: today,
                                              halfLifeDays: policy.biasHalfLife, shrinkPrior: shrink,
                                              blockRows: blockRows)
        let on = BiasCorrection.heldOutOn(wasOn: memory.heldOutOn[target] ?? false, days: gain.days, gainC: gain.gain)
        memory.heldOutOn[target] = on
        memory.heldOutDay[target] = issuedDay
        return on
    }

    func blockOffsets(policy: ReplayPolicy, memory: inout PolicyMemory, target: CorrectionTarget,
                      lead: Double, issued: Date, issuedDay: Int, sameDay: Bool, shrink: Double) -> [Int: Double] {
        var out: [Int: Double] = [:]
        for block in [0, 6, 12, 18] {
            let cells = memory.block[target]?[block] ?? [:]
            let rows = trainingRows(cells, target: target, block: block, loc: "replay")
            let days = Set(rows.map { Int($0.localDay.timeIntervalSince1970) }).count
            let pairs = rows.reduce(0) { $0 + max(0, $1.n) }
            guard days >= BiasCorrection.todMinDays, pairs >= BiasCorrection.todMinPairs else { continue }
            let (estimate, _) = BiasCorrection.estimate(rows: rows, asOf: issued, halfLifeDays: policy.biasHalfLife,
                                                       shrinkPrior: shrink)
            let recent = recentBias(cells, issuedDay: issuedDay)
            let prior = memory.blockApplied[target]?[block] ?? lead
            let applied = BiasCorrection.rateLimited(
                previous: prior, targetC: -estimate, sameLocalDay: sameDay, forceZero: false,
                recentBiasC: policy.signGuard ? recent.bias : nil,
                recentPairs: policy.signGuard ? recent.pairs : 0)
            memory.blockApplied[target, default: [:]][block] = applied
            if abs(applied - lead) > 1e-6 { out[block] = applied }
        }
        return out
    }

    func trainingRows(_ cells: [Int: BiasCell], target: CorrectionTarget, block: Int?, loc: String) -> [TrainingRow] {
        cells.compactMap { day, cell in
            guard cell.n > 0 else { return nil }
            return TrainingRow(loc: loc, localDay: Date(timeIntervalSince1970: Double(day)),
                               target: target, sumE: cell.sumE, n: cell.n, distinct: cell.n, hourBlock: block)
        }
    }

    func recentBias(_ cells: [Int: BiasCell], issuedDay: Int) -> (bias: Double?, pairs: Int) {
        let cutoff = issuedDay - BiasCorrection.signGuardWindowDays * 86_400
        var sum = 0.0
        var pairs = 0
        for (day, cell) in cells where day >= cutoff {
            sum += cell.sumE
            pairs += cell.n
        }
        guard pairs > 0 else { return (nil, 0) }
        return (sum / Double(pairs), pairs)
    }

    func addBias(_ memory: inout PolicyMemory, target: CorrectionTarget, day: Int, block: Int,
                 localHour: Double, error: Double) {
        var lead = memory.lead[target]?[day] ?? BiasCell()
        lead.sumE += error
        lead.n += 1
        memory.lead[target, default: [:]][day] = lead
        var recent = memory.recent[target] ?? []
        recent.append((day, error, localHour))
        if recent.count > 500 {
            let cutoff = day - 16 * 86_400
            recent.removeAll { $0.day < cutoff }
        }
        memory.recent[target] = recent
        guard target.isHourly else { return }
        var cell = memory.block[target]?[block]?[day] ?? BiasCell()
        cell.sumE += error
        cell.n += 1
        memory.block[target, default: [:]][block, default: [:]][day] = cell
    }

    func foldSkill(_ rec: VerifiedRecord, book: CityBook) {
        let day = Int(rec.r.valid.timeIntervalSince1970 / 86400)
        let bucket = rec.r.bucket
        for source in VerificationSource.inputs {
            guard let values = rec.r.values(source) else { continue }
            var cell = book.skill[day]?[bucket]?[source] ?? SkillCell()
            if let forecast = values.t, forecast.isFinite, let observed = rec.o.t, observed.isFinite {
                let error = forecast - observed
                cell.tempN += 1
                cell.tempAbs += abs(error)
                cell.tempBias += error
                book.tempDays[bucket, default: [:]][source, default: []].insert(day)
            }
            if let amount = values.p, amount.isFinite, let wet = rec.o.wet {
                cell.rainN += 1
                if (amount >= 0.2) != wet { cell.rainWrong += 1 }
                book.rainDays[bucket, default: [:]][source, default: []].insert(day)
            }
            book.skill[day, default: [:]][bucket, default: [:]][source] = cell
            if let pop = values.pop, pop.isFinite, let wet = rec.o.wet,
               source == .nws || source == .ecmwf || source == .icon || source == .gfs || source == .bestMatch {
                var popCell = book.pop[bucket]?[source]?[day] ?? PopCell()
                let y = wet ? 1.0 : 0.0
                let p = min(100, max(0, pop)) / 100
                popCell.sumE += (p - y) * (p - y)
                popCell.n += 1
                if wet {
                    popCell.wetHours.insert(Int(rec.r.valid.timeIntervalSince1970 / 3600))
                    popCell.wetDays.insert(day)
                }
                book.pop[bucket, default: [:]][source, default: [:]][day] = popCell
            }
        }
        PopWeightLearner.count(rec, into: &book.popTwins)
    }

    func reblendTemperature(_ rec: VerifiedRecord, weights: BlendWeights, book: CityBook) -> Double? {
        blended(rec, weights: weights, book: book, kind: .temperature, variable: "temperature_2m") { $0.t }
    }

    func reblendAmount(_ rec: VerifiedRecord, weights: BlendWeights, book: CityBook) -> Double? {
        blended(rec, weights: weights, book: book, kind: .rain, variable: "precipitation") { $0.p }
    }

    func reblendPop(_ rec: VerifiedRecord, weights: BlendWeights, book: CityBook) -> Double? {
        blended(rec, weights: weights, book: book, kind: .pop, variable: "precipitation_probability") { values in
            guard let pop = values.pop, pop.isFinite else { return nil }
            return pop
        }
    }

    func blended(_ rec: VerifiedRecord, weights: BlendWeights, book: CityBook, kind: BlendWeights.Kind,
                 variable: String, value: (SourceValues) -> Double?) -> Double? {
        var family: [(model: ForecastModel, value: Double?, weight: Double)] = []
        var nws: (Double, Double)?
        for source in VerificationSource.inputs {
            guard let values = rec.r.values(source), let sample = value(values), sample.isFinite else { continue }
            guard let blend = blendSource(source) else { continue }
            if kind == .pop, case .model(let model) = blend, ForecastBlender.ignores(model, variable) { continue }
            let base = ForecastBlender.weight(blend, variable: variable, leadHours: rec.r.leadHours,
                                              coordinate: book.coordinate)
            let learned = weights.multiplier(kind, source, leadHours: rec.r.leadHours)
            let weight = base * learned
            switch blend {
            case .nws: nws = (sample, weight)
            case .model(let model): family.append((model, sample, weight))
            }
        }
        if kind == .pop {
            // As the live blend does from the reply's columns: a model best_match's chance has repeated
            // over the hours learned so far carries the number, and best_match's vote is dropped.
            let twins = Set(PopWeightLearner.repeatedVoters(book.popTwins).compactMap { source -> ForecastModel? in
                if case .model(let model)? = blendSource(source) { return model }
                return nil
            })
            family = ForecastBlender.chanceCountedOnce(family, twins: twins)
        }
        var samples = ForecastBlender.dedupedFamily(family, bestMatchIsCopy: book.bestMatchIsCopy)
        if let nws { samples.append((nws.0, nws.1)) }
        return ForecastBlender.weightedMean(samples)
    }

    func blendSource(_ source: VerificationSource) -> ForecastBlender.Source? {
        switch source {
        case .blend: return nil
        case .nws: return .nws
        case .bestMatch: return .model(.bestMatch)
        case .hrrr: return .model(.hrrr)
        case .ecmwf: return .model(.ecmwf)
        case .gfs: return .model(.gfs)
        case .icon: return .model(.icon)
        case .rrfs: return .model(.rrfs)
        }
    }

    func addTemp(city: String, series: String, rec: VerifiedRecord, forecast: Double, observed: Double) {
        let bucket = rec.r.bucket.rawValue
        temp[SeriesKey(city: city, series: series, bucket: bucket), default: TempAcc()]
            .add(forecast: forecast, observed: observed)
        temp[SeriesKey(city: city, series: series, bucket: "all"), default: TempAcc()]
            .add(forecast: forecast, observed: observed)
        temp[SeriesKey(city: "OVERALL", series: series, bucket: bucket), default: TempAcc()]
            .add(forecast: forecast, observed: observed)
        temp[SeriesKey(city: "OVERALL", series: series, bucket: "all"), default: TempAcc()]
            .add(forecast: forecast, observed: observed)
    }

    func addBrier(city: String, series: String, rec: VerifiedRecord, percent: Double, wet: Bool) {
        let bucket = rec.r.bucket.rawValue
        for key in [SeriesKey(city: city, series: series, bucket: bucket),
                    SeriesKey(city: city, series: series, bucket: "all"),
                    SeriesKey(city: "OVERALL", series: series, bucket: bucket),
                    SeriesKey(city: "OVERALL", series: series, bucket: "all")] {
            brier[key, default: BrierAcc()].add(percent: percent, wet: wet)
        }
    }

    func addAmount(city: String, series: String, rec: VerifiedRecord, amount: Double, measured: Bool) {
        let bucket = rec.r.bucket.rawValue
        for key in [SeriesKey(city: city, series: series, bucket: bucket),
                    SeriesKey(city: city, series: series, bucket: "all"),
                    SeriesKey(city: "OVERALL", series: series, bucket: bucket),
                    SeriesKey(city: "OVERALL", series: series, bucket: "all")] {
            self.amount[key, default: AmountAcc()].add(forecastMM: amount, measured: measured)
        }
    }

    func rateLimit(previous: BlendWeights, proposal: BlendWeights, step: Double, rain: BlendWeights) -> BlendWeights {
        var out = BlendWeights()
        out.multipliers[.temperature] = rateLimitTable(previous.multipliers[.temperature],
                                                       proposal.multipliers[.temperature], step: step)
        if rain.multipliers[.rain] != nil || previous.multipliers[.rain] != nil {
            out.multipliers[.rain] = rateLimitTable(previous.multipliers[.rain],
                                                    proposal.multipliers[.rain], step: step)
        }
        return out
    }

    func rateLimitPop(previous: [LeadBucket: [VerificationSource: Double]],
                      proposal: [LeadBucket: [VerificationSource: Double]],
                      step: Double) -> [LeadBucket: [VerificationSource: Double]] {
        rateLimitTable(previous, proposal, step: step) ?? [:]
    }

    func rateLimitTable(_ previous: [LeadBucket: [VerificationSource: Double]]?,
                        _ proposal: [LeadBucket: [VerificationSource: Double]]?,
                        step: Double) -> [LeadBucket: [VerificationSource: Double]]? {
        let prior = previous ?? [:]
        let proposed = proposal ?? [:]
        var buckets = Set(prior.keys)
        buckets.formUnion(proposed.keys)
        var out: [LeadBucket: [VerificationSource: Double]] = [:]
        for bucket in buckets {
            var row: [VerificationSource: Double] = [:]
            for source in VerificationSource.inputs {
                let next = stepped(previous: prior[bucket]?[source], proposed: proposed[bucket]?[source] ?? 1,
                                   step: step)
                if abs(next - 1) > 1e-12 { row[source] = next }
            }
            if !row.isEmpty { out[bucket] = row }
        }
        return out.isEmpty ? nil : out
    }

    func stepped(previous: Double?, proposed: Double, step: Double) -> Double {
        let proposed = proposed.isFinite ? min(3, max(0.35, proposed)) : 1
        guard let previous, previous.isFinite else {
            let delta = proposed - 1
            if abs(delta) <= step { return proposed }
            return 1 + (delta > 0 ? step : -step)
        }
        let delta = proposed - previous
        if abs(delta) <= step { return proposed }
        return min(3, max(0.35, previous + (delta > 0 ? step : -step)))
    }

    func halfLife(_ policy: ReplayPolicy) -> Double {
        policy.name == "new" ? options.weightHalfLife : policy.weightHalfLife
    }

    func step(_ policy: ReplayPolicy) -> Double {
        policy.name == "new" ? options.weightStep : policy.step
    }

    func shrinkPrior(_ policy: ReplayPolicy, memory: inout PolicyMemory, target: CorrectionTarget,
                     rows: [TrainingRow], issued: Date, issuedDay: Int) -> Double {
        guard policy.name == "new" else { return BiasCorrection.shrink }
        if let forced = options.shrinkPrior { return forced }
        if let cached = memory.shrinkDay[target], cached.day == issuedDay { return cached.prior }
        let errors = (memory.recent[target] ?? []).compactMap { item -> HeldOutError? in
            guard item.day <= issuedDay else { return nil }
            return HeldOutError(day: Date(timeIntervalSince1970: Double(item.day)), error: item.error)
        }
        let chosen = BiasCorrection.preferredShrink(rows: rows, pairErrors: errors, asOfDay: issued,
                                                   halfLifeDays: policy.biasHalfLife)
        memory.shrinkDay[target] = (issuedDay, chosen)
        return chosen
    }

    func addGap(_ gaps: inout [SeriesKey: PairDiff], city: String, rec: VerifiedRecord, delta: Double) {
        let bucket = rec.r.bucket.rawValue
        for key in [SeriesKey(city: "OVERALL", series: "gap", bucket: "all"),
                    SeriesKey(city: "OVERALL", series: "gap", bucket: bucket),
                    SeriesKey(city: city, series: "gap", bucket: "all"),
                    SeriesKey(city: city, series: "gap", bucket: bucket)] {
            gaps[key, default: PairDiff()].add(delta)
        }
    }

    func addSameTemp(city: String, model: String, rec: VerifiedRecord, forecast: Double,
                     old: Double, new: Double, observed: Double) {
        let bucket = rec.r.bucket.rawValue
        for key in [SeriesKey(city: "OVERALL", series: model, bucket: "all"),
                    SeriesKey(city: "OVERALL", series: model, bucket: bucket),
                    SeriesKey(city: city, series: model, bucket: "all"),
                    SeriesKey(city: city, series: model, bucket: bucket)] {
            var row = same[key] ?? SameAcc()
            row.model.add(forecast: forecast, observed: observed)
            row.old.add(forecast: old, observed: observed)
            row.new.add(forecast: new, observed: observed)
            same[key] = row
        }
    }

    func addSameBrier(city: String, model: String, rec: VerifiedRecord, forecast: Double,
                      old: Double, new: Double, wet: Bool) {
        let bucket = rec.r.bucket.rawValue
        for key in [SeriesKey(city: "OVERALL", series: model, bucket: "all"),
                    SeriesKey(city: "OVERALL", series: model, bucket: bucket),
                    SeriesKey(city: city, series: model, bucket: "all"),
                    SeriesKey(city: city, series: model, bucket: bucket)] {
            var row = same[key] ?? SameAcc()
            row.modelBrier.add(percent: forecast, wet: wet)
            row.oldBrier.add(percent: old, wet: wet)
            row.newBrier.add(percent: new, wet: wet)
            same[key] = row
        }
    }

    func addSameAmount(city: String, model: String, rec: VerifiedRecord, forecast: Double,
                       old: Double, new: Double, measured: Bool) {
        let bucket = rec.r.bucket.rawValue
        for key in [SeriesKey(city: "OVERALL", series: model, bucket: "all"),
                    SeriesKey(city: "OVERALL", series: model, bucket: bucket),
                    SeriesKey(city: city, series: model, bucket: "all"),
                    SeriesKey(city: city, series: model, bucket: bucket)] {
            var row = same[key] ?? SameAcc()
            row.modelAmount.add(forecastMM: forecast, measured: measured)
            row.oldAmount.add(forecastMM: old, measured: measured)
            row.newAmount.add(forecastMM: new, measured: measured)
            same[key] = row
        }
    }

    struct Slice {
        var oldT = Double.nan, newT = Double.nan
        var oldB = Double.nan, newB = Double.nan
        var oldE = Double.nan, newE = Double.nan
        var tempN = 0
    }

    func slice(_ city: String) -> Slice {
        var s = Slice()
        if let row = temp[SeriesKey(city: city, series: "old", bucket: "all")] {
            s.oldT = row.mae ?? .nan
            s.tempN = row.n
        }
        if let row = temp[SeriesKey(city: city, series: "new", bucket: "all")] { s.newT = row.mae ?? .nan }
        if let row = brier[SeriesKey(city: city, series: "old", bucket: "all")] { s.oldB = row.brier ?? .nan }
        if let row = brier[SeriesKey(city: city, series: "new", bucket: "all")] { s.newB = row.brier ?? .nan }
        if let row = amount[SeriesKey(city: city, series: "old", bucket: "all")] { s.oldE = row.ets ?? .nan }
        if let row = amount[SeriesKey(city: city, series: "new", bucket: "all")] { s.newE = row.ets ?? .nan }
        return s
    }

    /// The log's own My Location: the `here@…` place with the most scored hours, or nil when it has none.
    /// Read from the log because the repository is public, and a key written here would say where someone lives.
    var homeKey: String? {
        temp.filter { $0.key.series == "new" && $0.key.bucket == "all" && $0.key.city.hasPrefix("here@") }
            .max { ($0.value.n, $1.key.city) < ($1.value.n, $0.key.city) }?.key.city
    }

    /// The places a result has to hold up on by itself: everything together, My Location, and New York.
    var focusCities: [(key: String, name: String)] {
        [("OVERALL", "OVERALL")] + (homeKey.map { [($0, "HERE")] } ?? []) + [(ForecastReplay.newYorkKey, "NY")]
    }

    func qualifies() -> Bool {
        guard slice("OVERALL").tempN > 0 else { return false }
        for city in focusCities {
            let s = slice(city.key)
            guard s.tempN > 0, s.oldT.isFinite, s.newT.isFinite else { continue }
            if s.newT > s.oldT + 1e-12 { return false }
            if s.oldB.isFinite, s.newB.isFinite, s.newB > s.oldB + 0.0005 { return false }
            if s.oldE.isFinite, s.newE.isFinite, s.newE + 0.005 < s.oldE { return false }
        }
        return true
    }

    func trainLoss() -> Double {
        let s = slice("OVERALL")
        guard s.newT.isFinite else { return 1e9 }
        let ets = s.newE.isFinite ? s.newE : 0
        let brier = s.newB.isFinite ? s.newB : 1
        return s.newT * 1.8 + brier * 10 - ets
    }

    func trainLine() -> String {
        focusCities.map { key, name in
            let s = slice(key)
            return String(format: "%@ t %.3f b %.4f e %.3f", name, s.newT * 1.8, s.newB, s.newE)
        }.joined(separator: "  ")
    }

    func report() -> ForecastReplay.Summary {
        let overall = SeriesKey(city: "OVERALL", series: "old", bucket: "all")
        let oldTemp = temp[overall]?.mae
        let newTemp = temp[SeriesKey(city: "OVERALL", series: "new", bucket: "all")]?.mae
        let oldBrier = brier[overall]?.brier
        let newBrier = brier[SeriesKey(city: "OVERALL", series: "new", bucket: "all")]?.brier
        let tempPairs = temp[SeriesKey(city: "OVERALL", series: "new", bucket: "all")]?.n ?? 0
        let rainPairs = brier[SeriesKey(city: "OVERALL", series: "new", bucket: "all")]?.n ?? 0
        let minTemp = max(100, tempPairs / 5)
        let minRain = max(100, rainPairs / 5)
        let bestTemp = best(metric: { self.temp[SeriesKey(city: "OVERALL", series: $0, bucket: "all")] },
                            value: { $0.mae }, n: { $0.n }, minN: minTemp)
        let bestRain = best(metric: { self.brier[SeriesKey(city: "OVERALL", series: $0, bucket: "all")] },
                            value: { $0.brier }, n: { $0.n }, minN: minRain)
        var lines: [String] = []
        lines.append("Skyline walk-forward replay. Temperature is °F (forecast − observed). Brier is 0–1.")
        lines.append("Learning uses only hours valid before each issue. Score runs before learn at the same timestamp.")
        lines.append("")
        lines.append(temperatureTable())
        lines.append("")
        lines.append(rainTable())
        lines.append("")
        lines.append(amountTable())
        lines.append("")
        lines.append(skillTable())
        lines.append("")
        lines.append(sameRowsTable())
        lines.append("")
        lines.append(regressionTable())
        lines.append("")
        let oldF = (oldTemp ?? .nan) * 1.8
        let newF = (newTemp ?? .nan) * 1.8
        let bestF = (bestTemp.value ?? .nan) * 1.8
        lines.append(String(format: "OVERALL temperature MAE °F: old %.3f  new %.3f  best %@ %.3f",
                            oldF, newF, bestTemp.name, bestF))
        lines.append(String(format: "OVERALL rain Brier: old %.4f  new %.4f  best %@ %.4f",
                            oldBrier ?? .nan, newBrier ?? .nan, bestRain.name, bestRain.value ?? .nan))
        return ForecastReplay.Summary(
            text: lines.joined(separator: "\n"),
            oldTempMAEC: oldTemp ?? .nan,
            newTempMAEC: newTemp ?? .nan,
            oldBrier: oldBrier ?? .nan,
            newBrier: newBrier ?? .nan,
            bestTempMAEC: bestTemp.value ?? .nan,
            bestBrier: bestRain.value ?? .nan,
            tempPairs: tempPairs,
            rainPairs: rainPairs,
            oldAmount: amount[overall] ?? AmountAcc(),
            newAmount: amount[SeriesKey(city: "OVERALL", series: "new", bucket: "all")] ?? AmountAcc())
    }

    func best<T>(metric: (String) -> T?, value: (T) -> Double?, n: (T) -> Int, minN: Int = 20) -> (name: String, value: Double?) {
        var name = "n/a"
        var best: Double?
        for source in VerificationSource.inputs {
            guard let row = metric(source.rawValue), n(row) >= minN, let metric = value(row) else { continue }
            if best == nil || metric < best! {
                best = metric
                name = source.displayName
            }
        }
        return (name, best)
    }

    func temperatureTable() -> String {
        var lines = ["TEMPERATURE MAE / bias by lead (°F)"]
        let header = "city\tbucket\tn\told MAE\told bias\tnew MAE\tnew bias\t" + modelHeader()
        lines.append(header)
        for city in cityNames() {
            for bucket in buckets() {
                let old = temp[SeriesKey(city: city, series: "old", bucket: bucket)]
                let new = temp[SeriesKey(city: city, series: "new", bucket: bucket)]
                guard (old?.n ?? 0) + (new?.n ?? 0) > 0 else { continue }
                var row = [city, bucket, String(max(old?.n ?? 0, new?.n ?? 0)),
                           f(old?.mae), f(old?.bias), f(new?.mae), f(new?.bias)]
                for source in VerificationSource.inputs {
                    let acc = temp[SeriesKey(city: city, series: source.rawValue, bucket: bucket)]
                    row.append(f(acc?.mae))
                }
                lines.append(row.joined(separator: "\t"))
            }
        }
        return lines.joined(separator: "\n")
    }

    func rainTable() -> String {
        var lines = ["RAIN CHANCE Brier by lead"]
        lines.append("city\tbucket\tn\told\tnew\t" + modelHeader())
        for city in cityNames() {
            for bucket in buckets() {
                let old = brier[SeriesKey(city: city, series: "old", bucket: bucket)]
                let new = brier[SeriesKey(city: city, series: "new", bucket: bucket)]
                guard (old?.n ?? 0) + (new?.n ?? 0) > 0 else { continue }
                var row = [city, bucket, String(max(old?.n ?? 0, new?.n ?? 0)),
                           num(old?.brier, 4), num(new?.brier, 4)]
                for source in VerificationSource.inputs {
                    let acc = brier[SeriesKey(city: city, series: source.rawValue, bucket: bucket)]
                    row.append(num(acc?.brier, 4))
                }
                lines.append(row.joined(separator: "\t"))
            }
        }
        return lines.joined(separator: "\n")
    }

    func amountTable() -> String {
        var lines = ["RAIN AMOUNT hit rate / false-alarm rate at \(RainAmountAgreement.hitMM) mm, against the gauge"]
        lines.append("city\tbucket\told hit\told FAR\tnew hit\tnew FAR\t" + modelHeader())
        for city in cityNames() {
            for bucket in ["all"] + LeadBucket.allCases.map(\.rawValue) {
                let old = amount[SeriesKey(city: city, series: "old", bucket: bucket)]
                let new = amount[SeriesKey(city: city, series: "new", bucket: bucket)]
                guard (old?.hits ?? 0) + (old?.misses ?? 0) + (new?.hits ?? 0) + (new?.misses ?? 0) > 0 else { continue }
                var row = [city, bucket, num(old?.pod, 3), num(old?.far, 3), num(new?.pod, 3), num(new?.far, 3)]
                for source in VerificationSource.inputs {
                    let acc = amount[SeriesKey(city: city, series: source.rawValue, bucket: bucket)]
                    row.append(num(acc?.pod, 3) + "/" + num(acc?.far, 3))
                }
                lines.append(row.joined(separator: "\t"))
            }
        }
        return lines.joined(separator: "\n")
    }

    func cityNames() -> [String] {
        var names = Set(temp.keys.map(\.city))
        names.formUnion(brier.keys.map(\.city))
        names.remove("OVERALL")
        return ["OVERALL"] + names.sorted()
    }

    func buckets() -> [String] { ["all"] + LeadBucket.allCases.map(\.rawValue) }

    func skillTable() -> String {
        var lines = ["RAIN AMOUNT skill at \(RainAmountAgreement.hitMM) mm, against the gauge (CSI / ETS). Higher is better."]
        lines.append("city\tbucket\tn\told CSI\told ETS\tnew CSI\tnew ETS")
        for city in cityNames() {
            for bucket in buckets() {
                let old = amount[SeriesKey(city: city, series: "old", bucket: bucket)]
                let new = amount[SeriesKey(city: city, series: "new", bucket: bucket)]
                guard (old?.scored ?? 0) + (new?.scored ?? 0) > 0 else { continue }
                lines.append([city, bucket, String(max(old?.scored ?? 0, new?.scored ?? 0)),
                              num(old?.csi, 3), num(old?.ets, 3), num(new?.csi, 3), num(new?.ets, 3)]
                    .joined(separator: "\t"))
            }
        }
        return lines.joined(separator: "\n")
    }

    func sameRowsTable() -> String {
        var lines = ["SAME ROWS. Each model is scored only on hours where old, new, and that model all have a value."]
        lines.append("A model needs at least 100 hours and at least a fifth of the blend's hours to be called best.")
        let focus = focusCities.map { $0.key }
        lines.append("TEMPERATURE °F")
        lines.append("city\tmodel\tn\told MAE\tnew MAE\tmodel MAE")
        for city in focus {
            let blendN = temp[SeriesKey(city: city, series: "new", bucket: "all")]?.n ?? 0
            let minN = max(100, blendN / 5)
            var bestName = "n/a"
            var bestValue = Double.greatestFiniteMagnitude
            var bestRow: SameAcc?
            for source in VerificationSource.inputs {
                let row = same[SeriesKey(city: city, series: source.rawValue, bucket: "all")]
                guard let row, row.model.n >= minN, let mae = row.model.mae, mae < bestValue else { continue }
                bestValue = mae
                bestName = source.displayName
                bestRow = row
            }
            if let bestRow {
                lines.append([city, bestName, String(bestRow.model.n), f(bestRow.old.mae), f(bestRow.new.mae), f(bestRow.model.mae)]
                    .joined(separator: "\t"))
            }
            for source in VerificationSource.inputs where source.displayName != bestName {
                guard let row = same[SeriesKey(city: city, series: source.rawValue, bucket: "all")], row.model.n >= 20 else { continue }
                lines.append([city, source.displayName, String(row.model.n), f(row.old.mae), f(row.new.mae), f(row.model.mae)]
                    .joined(separator: "\t"))
            }
        }
        lines.append("RAIN CHANCE Brier")
        lines.append("city\tmodel\tn\told\tnew\tmodel")
        for city in focus {
            let blendN = brier[SeriesKey(city: city, series: "new", bucket: "all")]?.n ?? 0
            let minN = max(100, blendN / 5)
            for source in VerificationSource.inputs {
                guard let row = same[SeriesKey(city: city, series: source.rawValue, bucket: "all")],
                      row.modelBrier.n >= 20 else { continue }
                let mark = row.modelBrier.n >= minN ? "" : " (thin)"
                lines.append([city, source.displayName + mark, String(row.modelBrier.n),
                              num(row.oldBrier.brier, 4), num(row.newBrier.brier, 4), num(row.modelBrier.brier, 4)]
                    .joined(separator: "\t"))
            }
        }
        lines.append("RAIN AMOUNT ETS")
        lines.append("city\tmodel\tn\told ETS\tnew ETS\tmodel ETS")
        for city in focus {
            for source in VerificationSource.inputs {
                guard let row = same[SeriesKey(city: city, series: source.rawValue, bucket: "all")],
                      row.modelAmount.scored >= 20 else { continue }
                lines.append([city, source.displayName, String(row.modelAmount.scored),
                              num(row.oldAmount.ets, 3), num(row.newAmount.ets, 3), num(row.modelAmount.ets, 3)]
                    .joined(separator: "\t"))
            }
        }
        return lines.joined(separator: "\n")
    }

    func regressionTable() -> String {
        var lines = ["WHERE NEW IS WORSE. Temperature and Brier deltas are new − old on paired hours (positive means new is worse)."]
        lines.append("A slice whose 95% interval contains 0 is noise. Amount skill is ETS, new − old (negative means new is worse).")
        lines.append("kind\tcity\tbucket\tn\tdelta\t95% low\t95% high\tnote")
        for city in cityNames() {
            for bucket in buckets() {
                let key = SeriesKey(city: city, series: "gap", bucket: bucket)
                if let gap = tempGap[key], let mean = gap.mean, mean > 0, let interval = gap.interval {
                    let note = interval.low > 0 ? "worse" : "noise"
                    lines.append(["temp °C", city, bucket, String(gap.n),
                                  String(format: "%.4f", mean), String(format: "%.4f", interval.low),
                                  String(format: "%.4f", interval.high), note].joined(separator: "\t"))
                }
                if let gap = brierGap[key], let mean = gap.mean, mean > 0, let interval = gap.interval {
                    let note = interval.low > 0 ? "worse" : "noise"
                    lines.append(["brier", city, bucket, String(gap.n),
                                  String(format: "%.5f", mean), String(format: "%.5f", interval.low),
                                  String(format: "%.5f", interval.high), note].joined(separator: "\t"))
                }
                let old = amount[SeriesKey(city: city, series: "old", bucket: bucket)]
                let new = amount[SeriesKey(city: city, series: "new", bucket: bucket)]
                if let oldE = old?.ets, let newE = new?.ets, newE + 0.005 < oldE, (old?.scored ?? 0) >= 30 {
                    lines.append(["amount ETS", city, bucket, String(new?.scored ?? 0),
                                  String(format: "%.3f", newE - oldE), "n/a", "n/a", "worse"].joined(separator: "\t"))
                }
            }
        }
        if lines.count == 3 { lines.append("(none)") }
        return lines.joined(separator: "\n")
    }

    func modelHeader() -> String {
        VerificationSource.inputs.map(\.displayName).joined(separator: "\t")
    }

    func f(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "n/a" }
        return String(format: "%.2f", celsius * 1.8)
    }

    func num(_ value: Double?, _ digits: Int) -> String {
        guard let value, value.isFinite else { return "n/a" }
        return String(format: "%.\(digits)f", value)
    }
}
