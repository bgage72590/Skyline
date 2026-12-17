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
/// Held-out on/off is the same gate for both (it did not change). Platt calibration is not
/// re-fit here; both policies see the stored chances. Pop weights use each source's own
/// age-weighted Brier on the hours already folded, which matches the production formula when
/// every voter has a chance on those hours.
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
    }

    public static func run(path: String) throws -> Summary {
        try evaluate(read(path: path))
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

    public static func evaluate(_ records: [VerifiedRecord]) -> Summary {
        let engine = Engine()
        return engine.evaluate(records)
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
    var popBoth = 0
    var popDiffer = 0
    var memory: [String: PolicyMemory] = ["old": PolicyMemory(), "new": PolicyMemory()]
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

private struct AmountAcc {
    var hits = 0
    var misses = 0
    var falseAlarms = 0
    mutating func add(forecastMM: Double, wet: Bool) {
        let called = forecastMM >= RainAmountAgreement.hitMM
        switch (called, wet) {
        case (true, true): hits += 1
        case (false, true): misses += 1
        case (true, false): falseAlarms += 1
        default: break
        }
    }
    var pod: Double? {
        let wetHours = hits + misses
        return wetHours > 0 ? Double(hits) / Double(wetHours) : nil
    }
    var far: Double? {
        let called = hits + falseAlarms
        return called > 0 ? Double(falseAlarms) / Double(called) : nil
    }
}

private struct SeriesKey: Hashable {
    var city: String
    var series: String
    var bucket: String
}

private final class Engine {
    var cities: [String: CityBook] = [:]
    var temp: [SeriesKey: TempAcc] = [:]
    var brier: [SeriesKey: BrierAcc] = [:]
    var amount: [SeriesKey: AmountAcc] = [:]
    var pendingOld: [Double?] = []
    var pendingNew: [Double?] = []

    func evaluate(_ records: [VerifiedRecord]) -> ForecastReplay.Summary {
        pendingOld = Array(repeating: nil, count: records.count)
        pendingNew = Array(repeating: nil, count: records.count)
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
        if let observed = rec.o.t, observed.isFinite {
            if let raw = oldTemp {
                addTemp(city: rec.r.loc, series: "old", rec: rec,
                        forecast: raw + oldOff, observed: observed)
            }
            if let raw = newTemp {
                addTemp(city: rec.r.loc, series: "new", rec: rec,
                        forecast: raw + newOff, observed: observed)
            }
            for source in VerificationSource.inputs {
                guard let forecast = rec.r.values(source)?.t, forecast.isFinite else { continue }
                addTemp(city: rec.r.loc, series: source.rawValue, rec: rec,
                        forecast: forecast, observed: observed)
            }
        }
        if let wet = rec.o.wet {
            let oldPop = reblendPop(rec, weights: merged(oldW), book: book)
            let newPop = reblendPop(rec, weights: merged(newW), book: book)
            if let oldPop {
                addBrier(city: rec.r.loc, series: "old", rec: rec, percent: oldPop, wet: wet)
            }
            if let newPop {
                addBrier(city: rec.r.loc, series: "new", rec: rec, percent: newPop, wet: wet)
            }
            let oldAmount = reblendAmount(rec, weights: merged(oldW), book: book)
            var newAmount = reblendAmount(rec, weights: merged(newW), book: book)
            if ReplayPolicy.new.agreeRain {
                newAmount = RainAmountAgreement.adjusted(amount: newAmount, chancePercent: newPop)
            }
            if let oldAmount {
                addAmount(city: rec.r.loc, series: "old", rec: rec, amount: oldAmount, wet: wet)
            }
            if let newAmount {
                addAmount(city: rec.r.loc, series: "new", rec: rec, amount: newAmount, wet: wet)
            }
            for source in VerificationSource.inputs {
                if let pop = rec.r.values(source)?.pop, pop.isFinite {
                    addBrier(city: rec.r.loc, series: source.rawValue, rec: rec, percent: pop, wet: wet)
                }
                if let amount = rec.r.values(source)?.p, amount.isFinite {
                    addAmount(city: rec.r.loc, series: source.rawValue, rec: rec, amount: amount, wet: wet)
                }
            }
        }
    }

    func learn(_ rec: VerifiedRecord, index: Int) {
        let book = city(rec.r.loc)
        foldSkill(rec, book: book)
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
        if let raw = pendingOld[index] {
            var memory = book.memory["old"] ?? PolicyMemory()
            addBias(&memory, target: target, day: day, block: block, error: raw - observed)
            book.memory["old"] = memory
        }
        if let raw = pendingNew[index] {
            var memory = book.memory["new"] ?? PolicyMemory()
            addBias(&memory, target: target, day: day, block: block, error: raw - observed)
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
            book.memory["old"]?.popProposal = proposePop(book, halfLife: ReplayPolicy.old.weightHalfLife, asOf: asOf)
            book.memory["new"]?.popProposal = proposePop(book, halfLife: ReplayPolicy.new.weightHalfLife, asOf: asOf)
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
        memory.weights = rateLimit(previous: memory.weights, proposal: memory.tempProposal,
                                   step: policy.step, rain: policy.learnRain ? memory.tempProposal : .neutral)
        if !policy.learnRain { memory.weights.multipliers[.rain] = nil }
        memory.pop = rateLimitPop(previous: memory.pop, proposal: memory.popProposal, step: policy.step)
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
            let weight = pow(0.5, age / policy.weightHalfLife)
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
        let independent = book.popBoth > 0
            && Double(book.popDiffer) / Double(book.popBoth) > PopWeightConfig.independentBestMatchShare
        var candidates: [VerificationSource] = [.nws, .ecmwf, .icon, .gfs]
        if independent { candidates.append(.bestMatch) }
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
            let (estimate, _) = BiasCorrection.estimate(rows: rows, asOf: rec.r.issued, halfLifeDays: policy.biasHalfLife)
            let targetC = gated ? -estimate : 0
            let same = memory.appliedDay[target] == issuedDay
            let recent = recentBias(memory.lead[target] ?? [:], issuedDay: issuedDay)
            let minPairs = target.isHourly ? BiasCorrection.signGuardMinPairs : BiasCorrection.signGuardMinDaily
            let applied = BiasCorrection.rateLimited(
                previous: memory.applied[target] ?? 0, targetC: targetC,
                sameLocalDay: same && gated, forceZero: !gated,
                recentBiasC: policy.signGuard ? recent.bias : nil,
                recentPairs: policy.signGuard ? recent.pairs : 0,
                guardMinPairs: minPairs)
            memory.applied[target] = applied
            if policy.tod, gated, target.isHourly {
                tod[target] = blockOffsets(policy: policy, memory: &memory, target: target,
                                           lead: applied, issued: rec.r.issued, issuedDay: issuedDay,
                                           sameDay: same)
            }
            memory.appliedDay[target] = issuedDay
        }
        book.memory[policy.name] = memory
        return BiasCorrection.displayedHourlyOffset(leadHours: rec.r.leadHours, valid: rec.r.valid,
                                                    timeZone: book.zone, offsets: memory.applied, tod: tod)
    }

    func blockOffsets(policy: ReplayPolicy, memory: inout PolicyMemory, target: CorrectionTarget,
                      lead: Double, issued: Date, issuedDay: Int, sameDay: Bool) -> [Int: Double] {
        var out: [Int: Double] = [:]
        for block in [0, 6, 12, 18] {
            let cells = memory.block[target]?[block] ?? [:]
            let rows = trainingRows(cells, target: target, block: block, loc: "replay")
            let days = Set(rows.map { Int($0.localDay.timeIntervalSince1970) }).count
            let pairs = rows.reduce(0) { $0 + max(0, $1.n) }
            guard days >= BiasCorrection.todMinDays, pairs >= BiasCorrection.todMinPairs else { continue }
            let (estimate, _) = BiasCorrection.estimate(rows: rows, asOf: issued, halfLifeDays: policy.biasHalfLife)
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

    func addBias(_ memory: inout PolicyMemory, target: CorrectionTarget, day: Int, block: Int, error: Double) {
        var lead = memory.lead[target]?[day] ?? BiasCell()
        lead.sumE += error
        lead.n += 1
        memory.lead[target, default: [:]][day] = lead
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
        if let gfs = rec.r.values(.gfs)?.pop, gfs.isFinite,
           let best = rec.r.values(.bestMatch)?.pop, best.isFinite {
            book.popBoth += 1
            if abs(gfs - best) > 1e-6 { book.popDiffer += 1 }
        }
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

    func addAmount(city: String, series: String, rec: VerifiedRecord, amount: Double, wet: Bool) {
        let bucket = rec.r.bucket.rawValue
        for key in [SeriesKey(city: city, series: series, bucket: bucket),
                    SeriesKey(city: city, series: series, bucket: "all"),
                    SeriesKey(city: "OVERALL", series: series, bucket: bucket),
                    SeriesKey(city: "OVERALL", series: series, bucket: "all")] {
            self.amount[key, default: AmountAcc()].add(forecastMM: amount, wet: wet)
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

    func report() -> ForecastReplay.Summary {
        let overall = SeriesKey(city: "OVERALL", series: "old", bucket: "all")
        let oldTemp = temp[overall]?.mae
        let newTemp = temp[SeriesKey(city: "OVERALL", series: "new", bucket: "all")]?.mae
        let oldBrier = brier[overall]?.brier
        let newBrier = brier[SeriesKey(city: "OVERALL", series: "new", bucket: "all")]?.brier
        let bestTemp = best(metric: { self.temp[SeriesKey(city: "OVERALL", series: $0, bucket: "all")] },
                            value: { $0.mae }, n: { $0.n })
        let bestRain = best(metric: { self.brier[SeriesKey(city: "OVERALL", series: $0, bucket: "all")] },
                            value: { $0.brier }, n: { $0.n })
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
            tempPairs: temp[overall]?.n ?? 0,
            rainPairs: brier[overall]?.n ?? 0)
    }

    func best<T>(metric: (String) -> T?, value: (T) -> Double?, n: (T) -> Int) -> (name: String, value: Double?) {
        var name = "n/a"
        var best: Double?
        for source in VerificationSource.inputs {
            guard let row = metric(source.rawValue), n(row) >= 20, let metric = value(row) else { continue }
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
        var lines = ["RAIN AMOUNT hit rate / false-alarm rate at \(RainAmountAgreement.hitMM) mm"]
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
