import Foundation
#if canImport(os)
import os
#endif

/// Accuracy PR 2 — pure per-city additive temperature bias correction.
/// Gate, estimate, clamp, rate limit, siting, out-of-sample auto-off, and `apply`.
/// Learning always uses uncorrected blend values; display applies the persisted offset.
public enum BiasCorrection {
    public static let clampC = 2.0
    public static let rampPerDayC = 0.5
    public static let shrink = 40.0
    /// Day-prior on the live path. `n/(n+40)` leaves about half of a steady bias after two
    /// months (`60/100`). `n/(n+6)` applies most of it inside three weeks. A training search preferred
    /// a short prior over 40 and over switching between them from the trailing window.
    ///
    /// It was 12 until the walk-forward replay compared the two on six weeks of checked pairs from ten
    /// places (`SkylineBacktest --collapse --prior`), with the rest of the bias layer as it is now. On
    /// every hour of the log 6 brought the displayed error from 2.387 to 2.372 °F, and from 2.356 to
    /// 2.337 on the last five weeks. It was the better of the two on 31 days and the worse on 9, and
    /// stayed ahead with any one place left out. The gain is small and uneven: most of it came from the
    /// two places with the largest standing bias, one place was 0.02 °F worse, and the last two weeks
    /// alone do not tell the two apart. Run that comparison again before moving it.
    public static let fastShrink = 6.0
    /// Legacy estimate window. `estimate` / held-out keep this default so older callers stay put.
    /// The live correction uses `fastHalfLifeDays`.
    public static let halfLifeDays = 14.0
    /// Age weight for the offset that is actually applied. Short enough to follow a regime flip
    /// in a few days, still long enough that one afternoon does not rewrite the correction.
    public static let fastHalfLifeDays = 4.0
    /// Recent window for the sign guard (local days, including the day under way).
    public static let signGuardWindowDays = 3
    /// Hourly recent pairs before a sign disagreement can zero an amplifying offset.
    public static let signGuardMinPairs = 16
    /// Daily recent rows (one per day) before the same guard fires.
    public static let signGuardMinDaily = 2
    /// Ignore a recent bias smaller than this (°C). About 0.6 °F.
    public static let signGuardMinAbsC = 0.35
    /// Local hour blocks: 0, 6, 12, 18. Thin blocks fall back to the lead-bucket offset.
    public static let hourBlockHours = 6
    public static let todMinDays = 4
    public static let todMinPairs = 40
    public static let edgeRampHours = 3.0
    public static let maxEdgeStepC = 0.35
    public static let autoOffHysteresisC = 0.05
    public static let autoOffWindowDays = 14
    public static let autoOffReenableDays = 7
    /// Held-out on/off (C6). ε is 0.05 °F and must not be rounded to 0.03 °C.
    /// `autoOffReenableDays` / `autoOffHysteresisC` stay as constants; no logic or copy uses them.
    public static let heldOutMinDays = 7
    public static let heldOutOnGainC = 0.05 / 1.8
    public static let maxStationDistanceKm = 25.0
    public static let maxElevationDeltaM = 100.0
    public static let unknownCityMaxDistanceKm = 15.0
    public static let trainingRetentionDays = 180.0
    public static let trainingCapPerCityTarget = 200
    public static let trainingMaxBytes = 2 * 1024 * 1024
    /// Size cap of `corrections.json`, which is read whole at launch. A place takes about 1.3 KB, so this
    /// is some 400 of them. It used to be 64 KB (about 50) and nothing past it was written. Past the cap
    /// the places used longest ago make room (`CorrectionsFile.dropOldestPlaces`).
    public static let correctionsMaxBytes = 512 * 1024
    public static let minLeadHoursForLearning = 1.0
    /// Gate thresholds (shared by `gate` and `statusLine`). Values unchanged.
    public static let hourlyGateDays = 7
    public static let hourlyGatePairs = 300
    public static let dailyGateDays = 14
    public static let dailyGatePairs = 20
    /// An hourly correction stays off where the day-to-day spread of the daily-mean error is above this
    /// (°C, see `dailyErrorSpread`). A correction removes a steady bias. Where the error swings by more than
    /// 2 °C from one day to the next there is none to remove: the mean of the last few days says little
    /// about tomorrow, and subtracting it made the forecast worse in the one such place in the first six
    /// weeks of data (interior Alaska in winter, spread 2.6 to 2.9 °C against 0.6 to 0.9 elsewhere).
    public static let maxDailyErrorSpreadC = 2.0
    /// The spread is taken over the last this-many days that have pairs.
    public static let spreadWindowDays = 21
    /// With fewer days than this the spread is not judged, and does not hold a correction off.
    public static let spreadMinDays = 7

    #if canImport(os)
    private static let log = Logger(subsystem: "com.briangage.Skyline", category: "accuracy")
    #endif

    public static func accuracyLog(_ message: String) {
        #if canImport(os)
        log.info("\(message, privacy: .public)")
        #endif
    }

    // MARK: Kill switch / QA override

    /// Default ON. Hidden defaults / `-SkylineAccuracyCorrection NO`.
    public enum Switch {
        public static let defaultsKey = "SkylineAccuracyCorrection"
        public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
            DefaultsFlag.value(defaults, defaultsKey, default: true)
        }
    }

    /// Launch-arg only, never persisted: `-SkylineCorrectionQAOverride 1.0`.
    /// Reads the process arguments only, never UserDefaults (a `defaults write` must not enable it).
    /// Finite values only, clamped to ±2 °C (review fix H1).
    public enum QAOverride {
        public static let argument = "-SkylineCorrectionQAOverride"
        /// Never read; kept so tests can prove a persisted value is ignored.
        public static let defaultsKey = "SkylineCorrectionQAOverride"
        public static func celsius(arguments: [String] = ProcessInfo.processInfo.arguments) -> Double? {
            guard let i = arguments.lastIndex(of: argument), arguments.indices.contains(i + 1),
                  let v = Double(arguments[i + 1].trimmingCharacters(in: .whitespaces)), v.isFinite else { return nil }
            return clamp(v)
        }
    }

    // MARK: Siting (c2)

    /// Exclude when distance > 25 km or |Δz| > 100 m. Unknown station elevation → exclude.
    /// Unknown city elevation → distance-only rule ≤ 15 km.
    public static func sitingPasses(distanceKm: Double?, stationElevationM: Double?,
                                    cityElevationM: Double?) -> Bool {
        guard let d = distanceKm, d.isFinite, d >= 0 else { return false }
        if let cityZ = cityElevationM {
            guard let stZ = stationElevationM, stZ.isFinite, cityZ.isFinite else { return false }
            return d <= maxStationDistanceKm && abs(stZ - cityZ) <= maxElevationDeltaM
        }
        return d <= unknownCityMaxDistanceKm
    }

    // MARK: Gate (B6)

    public static func gate(rows: [TrainingRow], target: CorrectionTarget,
                            sitingOK: Bool, switchOn: Bool, measurementOn: Bool) -> Bool {
        guard switchOn, measurementOn, sitingOK else { return false }
        let days = Set(rows.map { Int($0.localDay.timeIntervalSince1970) }).count
        let pairs = rows.reduce(0) { $0 + max(0, $1.n) }
        switch target {
        case .dailyHigh, .dailyLow:
            return days >= dailyGateDays && pairs >= dailyGatePairs
        case .h0to6, .h6to24, .day2, .day3plus:
            return pairs >= hourlyGatePairs && days >= hourlyGateDays
        }
    }

    // MARK: Day-to-day spread of the error

    /// The sample standard deviation (°C) of the daily-mean error over the last `spreadWindowDays` days that
    /// have pairs. Each day counts once, however many pairs it has. Time-of-day rows are not read: the
    /// lead-bucket row already holds the whole day.
    /// - Returns: nil with fewer than `spreadMinDays` days.
    public static func dailyErrorSpread(rows: [TrainingRow]) -> Double? {
        var sums: [Date: (sum: Double, n: Int)] = [:]
        for row in rows where row.hourBlock == nil && row.sumE.isFinite && row.n > 0 {
            let day = sums[row.localDay] ?? (0, 0)
            sums[row.localDay] = (day.sum + row.sumE, day.n + row.n)
        }
        // Oldest first, so the sums below always add up in the same order.
        let means = sums.keys.sorted().suffix(spreadWindowDays).compactMap { day in
            sums[day].map { $0.sum / Double($0.n) }
        }
        guard means.count >= max(2, spreadMinDays) else { return nil }
        let mean = means.reduce(0, +) / Double(means.count)
        let squares = means.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        return (squares / Double(means.count - 1)).squareRoot()
    }

    /// Whether a target's error is steady enough to correct. Hourly targets only: a daily high or low has one
    /// error a day, which swings more than a mean of many hours does, and its spread has not been measured.
    /// A spread that can't be judged yet passes.
    public static func spreadPasses(rows: [TrainingRow], target: CorrectionTarget) -> Bool {
        guard target.isHourly, let spread = dailyErrorSpread(rows: rows) else { return true }
        return spread <= maxDailyErrorSpreadC
    }

    public static func dayThreshold(for target: CorrectionTarget) -> Int {
        switch target {
        case .dailyHigh, .dailyLow: return dailyGateDays
        case .h0to6, .h6to24, .day2, .day3plus: return hourlyGateDays
        }
    }

    public static func pairThreshold(for target: CorrectionTarget) -> Int {
        switch target {
        case .dailyHigh, .dailyLow: return dailyGatePairs
        case .h0to6, .h6to24, .day2, .day3plus: return hourlyGatePairs
        }
    }

    // MARK: Estimate (B7)

    /// Age-weighted mean error e (forecast − observed) × n/(n+shrinkPrior), clamped to ±2 °C.
    /// `n` is distinct local days. `shrinkPrior` defaults to 40 so older callers stay put.
    /// The live path passes `fastShrink` (6). `rows` must already be filtered to localDay < asOf.
    public static func estimate(rows: [TrainingRow], asOf: Date,
                                halfLifeDays: Double = halfLifeDays,
                                shrinkPrior: Double = shrink) -> (targetC: Double, n: Int) {
        let n = Set(rows.map { Int($0.localDay.timeIntervalSince1970) }).count
        guard n > 0 else { return (0, 0) }
        // Sum in a fixed order. Reload prunes training into dictionary order, and a different
        // addition order moves targetC by ~1e-16, which used to rewrite corrections.json (N1).
        let ordered = rows.sorted { a, b in
            if a.localDay != b.localDay { return a.localDay < b.localDay }
            if a.loc != b.loc { return a.loc < b.loc }
            if a.target != b.target { return a.target < b.target }
            if a.n != b.n { return a.n < b.n }
            return a.sumE < b.sumE
        }
        var wSum = 0.0, weSum = 0.0
        for r in ordered {
            let meanE = r.n > 0 ? r.sumE / Double(r.n) : r.sumE
            let ageDays = max(0, asOf.timeIntervalSince(r.localDay) / 86400)
            let w = halfLifeDays > 0 ? pow(0.5, ageDays / halfLifeDays) : 1
            wSum += w
            weSum += w * meanE
        }
        guard wSum > 0 else { return (0, n) }
        let mean = weSum / wSum
        let prior = shrinkPrior.isFinite && shrinkPrior > 0 ? shrinkPrior : shrink
        let shrunk = mean * Double(n) / (Double(n) + prior)
        return (clamp(shrunk), n)
    }

    /// Shrink prior whose offset has the lower pair MAE on the trailing graded window.
    /// Fewer than 7 graded days keeps `shrink` (40). The live path does not call this: a
    /// training search preferred the short prior on every city, and the live path always uses
    /// `fastShrink`. The replay still offers it as the adaptive option. Each graded day is fit on rows
    /// strictly before that day.
    public static func preferredShrink(rows: [TrainingRow], pairErrors: [HeldOutError], asOfDay: Date,
                                       dayKey: @Sendable (Date) -> Date = { $0 },
                                       halfLifeDays: Double = fastHalfLifeDays) -> Double {
        let asOf = dayKey(asOfDay)
        var byDay: [Date: [Double]] = [:]
        for sample in pairErrors {
            guard sample.error.isFinite else { continue }
            let d = dayKey(sample.day)
            guard d < asOf else { continue }
            byDay[d, default: []].append(sample.error)
        }
        let graded = Array(byDay.keys.sorted().suffix(autoOffWindowDays))
        guard graded.count >= heldOutMinDays else { return shrink }
        let fitRows = rows.filter { dayKey($0.localDay) < asOf }
        var fastMAE = 0.0
        var slowMAE = 0.0
        var m = 0
        for d in graded {
            let priorRows = fitRows.filter { dayKey($0.localDay) < d }
            let fast = -estimate(rows: priorRows, asOf: d, halfLifeDays: halfLifeDays,
                                 shrinkPrior: fastShrink).targetC
            let slow = -estimate(rows: priorRows, asOf: d, halfLifeDays: halfLifeDays,
                                 shrinkPrior: shrink).targetC
            for e in byDay[d] ?? [] {
                fastMAE += abs(e + fast)
                slowMAE += abs(e + slow)
                m += 1
            }
        }
        guard m > 0 else { return shrink }
        return fastMAE <= slowMAE ? fastShrink : shrink
    }

    /// ±2 °C; non-finite input → 0 (review fix M5).
    public static func clamp(_ c: Double) -> Double {
        guard c.isFinite else { return 0 }
        return min(max(c, -clampC), clampC)
    }

    /// True when applying `offset` would push the forecast further in the direction of `recentBias`
    /// (forecast − observed). A positive offset adds heat; a positive recent bias means the raw
    /// forecast is already warm. Same sign amplifies. Opposite signs are the correction doing its job.
    public static func amplifies(offset: Double, recentBias: Double) -> Bool {
        guard offset.isFinite, recentBias.isFinite else { return false }
        guard abs(offset) > 1e-9, abs(recentBias) >= signGuardMinAbsC else { return false }
        return offset * recentBias > 0
    }

    /// Applied offset moves toward `targetC` by at most 0.5 °C per city-local day.
    /// Kill switch / auto-off → 0 immediately. Re-enabling ramps back up.
    ///
    /// When `recentBiasC` has the same sign as the offset and enough recent pairs, the offset is
    /// amplifying the current error. It goes to 0 immediately, including on the same local day,
    /// and the proposed target is not allowed to ramp back toward that amplifying sign.
    public static func rateLimited(previous: Double, targetC: Double, sameLocalDay: Bool,
                                   forceZero: Bool, recentBiasC: Double? = nil,
                                   recentPairs: Int = 0,
                                   guardMinPairs: Int = signGuardMinPairs) -> Double {
        if forceZero { return 0 }
        // Inputs and output clamped: a stale/corrupt persisted `previous` can't bypass ±2 °C (M5).
        let p = clamp(previous)
        var t = clamp(targetC)
        if let recentBiasC, recentPairs >= guardMinPairs, recentBiasC.isFinite {
            if amplifies(offset: t, recentBias: recentBiasC) { t = 0 }
            if amplifies(offset: p, recentBias: recentBiasC) { return 0 }
        }
        if sameLocalDay { return p }
        let delta = t - p
        if abs(delta) <= rampPerDayC { return t }
        return clamp(p + (delta > 0 ? rampPerDayC : -rampPerDayC))
    }

    /// Local hour floored to a 6-hour block: 0, 6, 12, or 18.
    public static func localHourBlock(_ date: Date, timeZone: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let hour = cal.component(.hour, from: date)
        let block = (hour / hourBlockHours) * hourBlockHours
        return min(18, max(0, block))
    }

    /// Lead-bucket offset, plus what this time of day has learned on top of it.
    ///
    /// A block's offset holds at the middle of the block (3 AM, 9 AM, 3 PM, 9 PM) and runs in a straight line
    /// to the next one's, around midnight too. It used to hold for the whole block, so the temperature
    /// jumped by the full difference at 6 AM, noon, 6 PM and midnight. A thin or missing block stands at the
    /// lead-only offset. The ±3 h lead-edge ramp runs over the result, so a bucket's time-of-day part eases
    /// in and out with the bucket instead of switching at 6, 24 and 48 h.
    public static func displayedHourlyOffset(leadHours h: Double, valid: Date, timeZone: TimeZone,
                                             offsets: [CorrectionTarget: Double],
                                             tod: [CorrectionTarget: [Int: Double]] = [:]) -> Double {
        guard !tod.isEmpty else { return hourlyOffset(leadHours: h, offsets: offsets) }
        let hour = localHour(valid, timeZone: timeZone)
        var blended = offsets
        for (target, blocks) in tod where target.isHourly {
            blended[target] = timeOfDayOffset(localHour: hour, blocks: blocks, flat: offsets[target] ?? 0)
        }
        return clamp(hourlyOffset(leadHours: h, offsets: blended))
    }

    /// Hours since local midnight, by the clock on the wall (so 0 ..< 24 on a day with a clock change too).
    static func localHour(_ date: Date, timeZone: TimeZone) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute, .second], from: date)
        return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
    }

    /// Straight line between the middles of the two blocks around `localHour`. A block with nothing learned
    /// counts as `flat`.
    static func timeOfDayOffset(localHour: Double, blocks: [Int: Double], flat: Double) -> Double {
        let width = Double(hourBlockHours)
        let count = 24 / hourBlockHours
        // In blocks from the middle of the first: −0.5 at midnight, 0 at 3 AM, 1 at 9 AM.
        let position = localHour / width - 0.5
        let before = position.rounded(.down)
        func offset(_ index: Int) -> Double {
            blocks[((index + count) % count) * hourBlockHours] ?? flat
        }
        let from = offset(Int(before)), to = offset(Int(before) + 1)
        return from + (to - from) * (position - before)
    }

    /// Decode the persisted `"0"`, `"6"`, `"12"`, `"18"` map. Unknown keys are dropped.
    public static func todOffsets(from raw: [String: Double]?) -> [Int: Double] {
        guard let raw else { return [:] }
        var out: [Int: Double] = [:]
        for (key, value) in raw {
            guard let block = Int(key), block == 0 || block == 6 || block == 12 || block == 18,
                  value.isFinite else { continue }
            out[block] = clamp(value)
        }
        return out
    }

    // MARK: Hourly offset with edge ramp (B8)

    /// Lead < first bucket uses the first bucket's offset. ±3 h linear ramp at 6 / 24 / 48 h edges.
    public static func hourlyOffset(leadHours h: Double, offsets: [CorrectionTarget: Double]) -> Double {
        let h = max(0, h)
        let o0 = offsets[.h0to6] ?? 0
        let o1 = offsets[.h6to24] ?? 0
        let o2 = offsets[.day2] ?? 0
        let o3 = offsets[.day3plus] ?? 0
        let r = edgeRampHours
        func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
            a + (b - a) * min(1, max(0, t))
        }
        if h <= 6 - r { return o0 }
        if h < 6 + r { return lerp(o0, o1, (h - (6 - r)) / (2 * r)) }
        if h <= 24 - r { return o1 }
        if h < 24 + r { return lerp(o1, o2, (h - (24 - r)) / (2 * r)) }
        if h <= 48 - r { return o2 }
        if h < 48 + r { return lerp(o2, o3, (h - (48 - r)) / (2 * r)) }
        return o3
    }

    // MARK: Apply (B8 / B9)

    /// Applies additive °C offsets to temperature (and knock-ons). Mutates in place.
    /// `issued` is the report's "now" for lead-hour math. Daily offsets use local calendar days.
    public static func apply(hourly: inout [HourlyForecast], daily: inout [DailyForecast],
                             current: inout CurrentConditions, issued: Date, timeZone: TimeZone,
                             offsets rawOffsets: [CorrectionTarget: Double],
                             todOffsets: [CorrectionTarget: [Int: Double]] = [:]) {
        // Non-finite → 0 and every offset clamped to ±2 °C before use (M5).
        let offsets = rawOffsets.mapValues { clamp($0) }
        let tod = todOffsets.mapValues { blocks in blocks.mapValues { clamp($0) } }
        let anyTod = tod.values.contains { $0.values.contains { abs($0) > 1e-12 } }
        guard anyTod || offsets.values.contains(where: { abs($0) > 1e-12 }) else { return }
        let rawHourly = hourly
        for i in hourly.indices {
            let lead = hourly[i].time.timeIntervalSince(issued) / 3600
            let dT = displayedHourlyOffset(leadHours: lead, valid: hourly[i].time, timeZone: timeZone,
                                           offsets: offsets, tod: tod)
            guard abs(dT) > 1e-12 else { continue }
            hourly[i].temperature += dT
            if let a = hourly[i].apparentTemperature { hourly[i].apparentTemperature = a + dT }
            if let dp = hourly[i].dewPoint { hourly[i].dewPoint = min(dp, hourly[i].temperature) }
            // Precip type follows the corrected temperature. Dry codes, and hours whose offset
            // is zero, are left alone (the `abs(dT)` guard above).
            if hourly[i].condition.isPrecipitation {
                let corrected = hourly[i].temperature
                hourly[i].weatherCode = ForecastBlender.precipitationType(
                    ForecastBlender.rainIfWarm(hourly[i].weatherCode, temperature: corrected),
                    snowfall: hourly[i].snowfall, precipitation: hourly[i].precipitation,
                    temperature: corrected)
            }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        for i in daily.indices {
            let hi = offsets[.dailyHigh] ?? 0
            let lo = offsets[.dailyLow] ?? 0
            let rawHigh = daily[i].high, rawLow = daily[i].low
            daily[i].high += hi
            daily[i].low += lo
            // Keep high ≥ corrected hourly max / low ≤ corrected hourly min only where PR 1 already satisfied
            // that (lock B8), and never let low exceed high where PR 1 had low ≤ high.
            func inDay(_ h: HourlyForecast) -> Bool { h.time >= daily[i].date && cal.isDate(h.time, inSameDayAs: daily[i].date) }
            let rawDay = rawHourly.filter(inDay).map(\.temperature)
            let dayHours = hourly.filter(inDay).map(\.temperature)
            if let rmx = rawDay.max(), rawHigh >= rmx, let mx = dayHours.max(), daily[i].high < mx { daily[i].high = mx }
            if let rmn = rawDay.min(), rawLow <= rmn, let mn = dayHours.min(), daily[i].low > mn { daily[i].low = mn }
            if rawLow <= rawHigh, daily[i].low > daily[i].high { daily[i].low = daily[i].high }
            // Snow becomes rain when the corrected daily mean is warm. Rain never becomes snow:
            // a day has no flag for "this code came from NWS wording", and `precipitationType`
            // would retype rain the other way. A day whose high and low did not move is left alone.
            let tempsMoved = abs(daily[i].high - rawHigh) > 1e-12 || abs(daily[i].low - rawLow) > 1e-12
            if tempsMoved, daily[i].condition.isPrecipitation {
                let mid = (daily[i].high + daily[i].low) / 2
                daily[i].weatherCode = ForecastBlender.rainIfWarm(daily[i].weatherCode, temperature: mid)
            }
        }
        // Current conditions get the lead-0 offset (same as the first hours), so the headline moves by exactly
        // the offset even when the headline line can't interpolate; feels-like keeps its offset (B8).
        let dNow = displayedHourlyOffset(leadHours: current.time.timeIntervalSince(issued) / 3600,
                                        valid: current.time, timeZone: timeZone, offsets: offsets, tod: tod)
        if abs(dNow) > 1e-12 {
            current.temperature += dNow
            current.apparentTemperature += dNow
        }
        if let dp = current.dewPoint { current.dewPoint = min(dp, current.temperature) }
    }

    // MARK: Like-for-like daily observed slots (B2)

    /// One temperature per local hour: nearest sample to that hour's :00 within ±20 min.
    /// Never uses 5-minute spikes that aren't near the hour mark.
    public static func hourlySlotTemps(temps: [(Date, Double)], day: Date,
                                       timeZone: TimeZone) -> [Double] {
        let w = LocalDayAggregator.window(forDay: day, timeZone: timeZone)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var out: [Double] = []
        var cursor = w.start
        while cursor < w.end {
            let slot = temps.filter { abs($0.0.timeIntervalSince(cursor)) <= ObservationAggregator.instantTolerance }
                .min { abs($0.0.timeIntervalSince(cursor)) < abs($1.0.timeIntervalSince(cursor)) }
            if let t = slot?.1, t.isFinite { out.append(t) }
            guard let next = cal.date(byAdding: .hour, value: 1, to: cursor) else { break }
            if next <= cursor { break }
            cursor = next
        }
        return out
    }

    public static func hourlySlotExtremes(temps: [(Date, Double)], day: Date, timeZone: TimeZone,
                                          now: Date) -> (high: Double, low: Double, slots: Int)? {
        let w = LocalDayAggregator.window(forDay: day, timeZone: timeZone)
        guard LocalDayAggregator.isComplete(w, now: now) else { return nil }
        let slots = hourlySlotTemps(temps: temps, day: day, timeZone: timeZone)
        guard slots.count >= LocalDayAggregator.minDistinctHours,
              let hi = slots.max(), let lo = slots.min() else { return nil }
        return (hi, lo, slots.count)
    }

    // MARK: Auto-off replay (B5 / B12)

    /// Out-of-sample: for each of the last `window` scored days, train on earlier days only,
    /// compare corrected vs uncorrected MAE. Returns (correctedMAE, uncorrectedMAE).
    public static func outOfSampleMAEs(rows: [TrainingRow], window: Int = autoOffWindowDays) -> (corrected: Double, uncorrected: Double)? {
        let sorted = rows.sorted { $0.localDay < $1.localDay }
        guard sorted.count >= 2 else { return nil }
        let recent = Array(sorted.suffix(window))
        guard recent.count >= 3 else { return nil }
        var cSum = 0.0, uSum = 0.0, n = 0
        for day in recent {
            let prior = sorted.filter { $0.localDay < day.localDay }
            guard !prior.isEmpty else { continue }
            let (rawTarget, _) = estimate(rows: prior, asOf: day.localDay)
            // Applied correction would be −bias (warm forecasts → negative offset).
            let offset = -rawTarget
            let e = day.n > 0 ? day.sumE / Double(day.n) : day.sumE
            // Uncorrected error magnitude ≈ |e|; corrected ≈ |e + offset| when e = F−O and offset≈−bias.
            uSum += abs(e)
            cSum += abs(e + offset)
            n += 1
        }
        guard n > 0 else { return nil }
        return (cSum / Double(n), uSum / Double(n))
    }

    /// Pair-level held-out gain (A2 / C5 / A12). Each graded day's offset is `estimate` + `clamp`
    /// on strictly earlier rows only. `dayKey` is city-local midnight live and UTC valid-day in the replay.
    /// Non-finite pair errors are skipped. No pairs → days 0, gain 0, MAEs nil.
    ///
    /// `blockRows` are the target's time-of-day rows (`hourBlock` set). With them, a pair that says what time
    /// of day it was valid (`HeldOutError.localHour`) is graded on the offset that hour is shown with: each
    /// 6-hour block's own offset where the block has enough days and pairs, the lead offset where it
    /// doesn't, and a straight line between block middles (`timeOfDayOffset`). The check used to grade the
    /// lead offset alone, so it switched a correction on or off by an offset the screen did not show.
    /// Without `blockRows`, or for a pair with no hour, the lead offset is graded as before.
    public static func heldOutGain(rows: [TrainingRow], pairErrors: [HeldOutError], asOfDay: Date,
                                   dayKey: @Sendable (Date) -> Date = { $0 },
                                   halfLifeDays: Double = halfLifeDays,
                                   shrinkPrior: Double = shrink,
                                   blockRows: [TrainingRow] = []) -> HeldOutGain {
        let asOf = dayKey(asOfDay)
        var byDay: [Date: [HeldOutError]] = [:]
        for sample in pairErrors {
            guard sample.error.isFinite else { continue }
            let d = dayKey(sample.day)
            guard d < asOf else { continue }
            byDay[d, default: []].append(sample)
        }
        let graded = Array(byDay.keys.sorted().suffix(autoOffWindowDays))
        let fitRows = rows.filter { dayKey($0.localDay) < asOf }
        let fitBlocks = Dictionary(grouping: blockRows.filter { $0.hourBlock != nil && dayKey($0.localDay) < asOf },
                                   by: { $0.hourBlock ?? 0 })
        var raw = 0.0, corr = 0.0, m = 0
        for d in graded {
            let prior = fitRows.filter { dayKey($0.localDay) < d }
            let flat = -estimate(rows: prior, asOf: d, halfLifeDays: halfLifeDays,
                                 shrinkPrior: shrinkPrior).targetC
            var blocks: [Int: Double] = [:]
            for (block, rows) in fitBlocks {
                let earlier = rows.filter { dayKey($0.localDay) < d }
                let days = Set(earlier.map { Int(dayKey($0.localDay).timeIntervalSince1970) }).count
                let pairs = earlier.reduce(0) { $0 + max(0, $1.n) }
                guard days >= todMinDays, pairs >= todMinPairs else { continue }
                blocks[block] = -estimate(rows: earlier, asOf: d, halfLifeDays: halfLifeDays,
                                          shrinkPrior: shrinkPrior).targetC
            }
            for sample in byDay[d] ?? [] {
                var offset = flat
                if !blocks.isEmpty, let hour = sample.localHour, hour.isFinite {
                    offset = clamp(timeOfDayOffset(localHour: hour, blocks: blocks, flat: flat))
                }
                raw += abs(sample.error)
                corr += abs(sample.error + offset)
                m += 1
            }
        }
        guard m > 0 else { return HeldOutGain(days: 0, rawMAE: nil, corrMAE: nil, gain: 0) }
        let rawMAE = raw / Double(m)
        let corrMAE = corr / Double(m)
        return HeldOutGain(days: graded.count, rawMAE: rawMAE, corrMAE: corrMAE, gain: rawMAE - corrMAE)
    }

    /// Pure on/off decision shared by live refresh and the Swift replay (C6).
    /// On from off needs ≥ `heldOutMinDays` and gain ≥ 0.05 °F. Stays on while gain > 0.
    public static func heldOutOn(wasOn: Bool, days: Int, gainC: Double) -> Bool {
        guard days >= heldOutMinDays, gainC.isFinite else { return false }
        return wasOn ? gainC > 0 : gainC >= heldOutOnGainC
    }

    /// S₀ from the stored entry (C6). `autoOff` wins; a legacy applying offset counts as on.
    public static func heldOutPhase(of entry: CorrectionEntry) -> HeldOutPhase {
        if entry.autoOff { return .paused }
        if (entry.heldOutDays ?? -1) >= heldOutMinDays { return .on }
        if entry.heldOutDays == nil, abs(entry.appliedC) > 1e-12 { return .on }
        return .collecting
    }

    /// MAE stored in corrections.json: 1e-4 °C, never NaN/Inf (C9).
    static func roundedHeldOutMAE(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return (value * 10_000).rounded() / 10_000
    }

    /// Held-out state machine (C6 / C7 / C8). Replaces the `outOfSampleMAEs` decision.
    /// One log entry per phase change; the same inputs are idempotent.
    public static func evaluateAutoOff(entry: CorrectionEntry, rows: [TrainingRow],
                                       pairErrors: [HeldOutError], asOf: Date,
                                       dayKey: @Sendable (Date) -> Date,
                                       halfLifeDays: Double = halfLifeDays,
                                       shrinkPrior: Double = shrink,
                                       blockRows: [TrainingRow] = []) -> (CorrectionEntry, CorrectionLogEntry?) {
        var e = entry
        let gain = heldOutGain(rows: rows, pairErrors: pairErrors, asOfDay: asOf, dayKey: dayKey,
                               halfLifeDays: halfLifeDays, shrinkPrior: shrinkPrior, blockRows: blockRows)
        let phase0 = heldOutPhase(of: entry)
        let wasOn = phase0 == .on
        let days = gain.days
        let newPhase: HeldOutPhase = days < heldOutMinDays
            ? .collecting
            : (heldOutOn(wasOn: wasOn, days: days, gainC: gain.gain) ? .on : .paused)
        let rawMAE: Double? = days == 0 ? nil : roundedHeldOutMAE(gain.rawMAE)
        let corrMAE: Double? = days == 0 ? nil : roundedHeldOutMAE(gain.corrMAE)
        var log: CorrectionLogEntry?
        if newPhase != phase0 {
            switch newPhase {
            case .paused:
                log = CorrectionLogEntry(state: "off", reason: "worse on recent days", n: days,
                                         correctedMAE: corrMAE, uncorrectedMAE: rawMAE, date: asOf)
                accuracyLog("correction auto-off \(e.loc)/\(e.target.rawValue) gain=\(gain.gain)")
            case .on:
                log = CorrectionLogEntry(state: "on", reason: "hysteresis re-enable", n: days,
                                         correctedMAE: corrMAE, uncorrectedMAE: rawMAE, date: asOf)
                accuracyLog("correction auto-on \(e.loc)/\(e.target.rawValue) n=\(days)")
            case .collecting:
                log = CorrectionLogEntry(state: "off", reason: "held-out days < 7", n: days,
                                         correctedMAE: corrMAE, uncorrectedMAE: rawMAE, date: asOf)
                accuracyLog("correction collecting \(e.loc)/\(e.target.rawValue) days=\(days)")
            }
        }
        switch newPhase {
        case .collecting, .on:
            e.autoOff = false
            e.autoOffReason = nil
            e.autoOffAt = nil
        case .paused:
            e.autoOff = true
            e.autoOffReason = "worse on recent days"
            if phase0 != .paused { e.autoOffAt = asOf }
        }
        e.heldOutDays = days
        e.heldOutRawMAEC = rawMAE
        e.heldOutCorrMAEC = corrMAE
        return (e, log)
    }

    // MARK: UI copy

    /// Siting failure with no US station pick yet (seed in flight or not yet attempted).
    public static let offStationPending = "off: station (pending)"
    /// Siting failure after back-off or for a non-US / failed key.
    public static let offStation = "off: station"
    /// Off because the error swings too much from day to day to have a steady part (`spreadPasses`).
    public static let offUnsteady = "off: error varies too much day to day"
    /// Paused because held-out days did not help. Turns back on at a ≥0.05 °F cut (C6 / C10).
    public static var autoOffLine: String {
        let cut = String(format: "%.2f", heldOutOnGainC * 1.8)
        return "paused: did not help on recent held-out days · turns back on when it would have cut error by ≥\(cut) °F"
    }

    public static func statusLine(entry: CorrectionEntry?, gated: Bool, sitingOK: Bool,
                                  switchOn: Bool, nDays: Int, units: (Double) -> Double,
                                  qaOverride: Bool = false,
                                  target: CorrectionTarget = .dailyHigh,
                                  nPairs: Int = 0,
                                  stationPending: Bool = false,
                                  unsteady: Bool = false) -> String {
        if !switchOn { return "off: switched off" }
        if !sitingOK { return stationPending ? offStationPending : offStation }
        // Gate before paused (C11): an ungated target must not say "paused".
        if !gated {
            let needDays = dayThreshold(for: target)
            let needPairs = pairThreshold(for: target)
            return "off (\(nDays)/\(needDays) days · \(nPairs)/\(needPairs) pairs)"
        }
        // Enough data, and it says there is no steady bias here. Before "paused": the held-out check
        // grades an offset this target does not apply.
        if unsteady { return offUnsteady }
        if let e = entry, e.autoOff { return autoOffLine }
        let applied = entry?.appliedC ?? 0
        let shown = units(applied)
        let qa = qaOverride ? " (QA override)" : ""
        return String(format: "correction in use: %+.1f° (n %d days)%@", shown, nDays, qa)
    }
}

// MARK: - Types

/// Six correction targets: four hourly lead buckets + daily high/low.
public enum CorrectionTarget: String, Codable, CaseIterable, Sendable, Hashable, Comparable {
    case h0to6 = "0-6h"
    case h6to24 = "6-24h"
    case day2 = "day2"
    case day3plus = "day3+"
    case dailyHigh = "dailyHigh"
    case dailyLow = "dailyLow"

    public init(bucket: LeadBucket) {
        switch bucket {
        case .h0to6: self = .h0to6
        case .h6to24: self = .h6to24
        case .day2: self = .day2
        case .day3plus: self = .day3plus
        }
    }

    public var isDaily: Bool { self == .dailyHigh || self == .dailyLow }
    public var isHourly: Bool { !isDaily }

    public var displayName: String {
        switch self {
        case .h0to6: "0–6 h"
        case .h6to24: "6–24 h"
        case .day2: "Day 2"
        case .day3plus: "Day 3+"
        case .dailyHigh: "Daily high"
        case .dailyLow: "Daily low"
        }
    }

    public static func < (a: Self, b: Self) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// Compact training row: one per city × local day × target (c1).
public struct TrainingRow: Codable, Hashable, Sendable {
    public var loc: String
    public var localDay: Date
    public var target: CorrectionTarget
    /// Sum of (forecast − observed) over deduped pairs that day (hourly) or the single daily error.
    public var sumE: Double
    /// Deduped pair count (hourly) or 1 (daily).
    public var n: Int
    /// Distinct hourly slots contributing (hourly targets); nil for daily.
    public var distinct: Int?
    /// Local hour block (0, 6, 12, 18) when this row is a time-of-day slice.
    /// Nil on the lead-bucket row and on every file written before time-of-day offsets.
    public var hourBlock: Int?

    public init(loc: String, localDay: Date, target: CorrectionTarget, sumE: Double, n: Int,
                distinct: Int? = nil, hourBlock: Int? = nil) {
        self.loc = loc; self.localDay = localDay; self.target = target
        self.sumE = sumE; self.n = n; self.distinct = distinct; self.hourBlock = hourBlock
    }

    public var key: String {
        let base = "\(loc)|\(Int(localDay.timeIntervalSince1970))|\(target.rawValue)"
        if let hourBlock { return base + "|b\(hourBlock)" }
        return base
    }
}

public struct CorrectionEntry: Codable, Hashable, Sendable {
    public var loc: String
    public var target: CorrectionTarget
    /// Currently applied offset (°C), rate-limited.
    public var appliedC: Double
    /// Clamped estimate target (°C) for the current local day.
    public var targetC: Double
    /// City-local date when `appliedC` was last stepped.
    public var appliedOn: Date?
    public var autoOff: Bool
    public var autoOffReason: String?
    public var autoOffAt: Date?
    public var n: Int
    /// Held-out graded days on the last refresh. Nil on files written before this field (C6 legacy).
    public var heldOutDays: Int?
    /// Held-out raw MAE (°C), rounded to 1e-4. Nil when there are no graded pairs (C9).
    public var heldOutRawMAEC: Double?
    /// Held-out corrected MAE (°C), rounded to 1e-4. Nil when there are no graded pairs (C9).
    public var heldOutCorrMAEC: Double?
    /// Time-of-day offsets (°C) keyed by `"0"`, `"6"`, `"12"`, `"18"`. Nil on files from before
    /// time-of-day learning, which keeps the lead-bucket offset for every hour.
    public var todAppliedC: [String: Double]?
    /// Day-to-day spread of the daily-mean error (°C, rounded to 1e-4) on the last refresh, for an hourly
    /// target with enough days to judge (`BiasCorrection.dailyErrorSpread`). Above
    /// `BiasCorrection.maxDailyErrorSpreadC` the correction is off. Nil on files from before the spread
    /// was measured, on daily targets, and while there are too few days.
    public var spreadC: Double?

    public init(loc: String, target: CorrectionTarget, appliedC: Double = 0, targetC: Double = 0,
                appliedOn: Date? = nil, autoOff: Bool = false, autoOffReason: String? = nil,
                autoOffAt: Date? = nil, n: Int = 0, heldOutDays: Int? = nil,
                heldOutRawMAEC: Double? = nil, heldOutCorrMAEC: Double? = nil,
                todAppliedC: [String: Double]? = nil, spreadC: Double? = nil) {
        self.loc = loc; self.target = target; self.appliedC = appliedC; self.targetC = targetC
        self.appliedOn = appliedOn; self.autoOff = autoOff; self.autoOffReason = autoOffReason
        self.autoOffAt = autoOffAt; self.n = n
        self.heldOutDays = heldOutDays; self.heldOutRawMAEC = heldOutRawMAEC
        self.heldOutCorrMAEC = heldOutCorrMAEC
        self.todAppliedC = todAppliedC
        self.spreadC = spreadC
    }

    /// True when the last refresh found the error too changeable to correct.
    public var isUnsteady: Bool { spreadC.map { $0 > BiasCorrection.maxDailyErrorSpreadC } ?? false }

    public var key: String { "\(loc)|\(target.rawValue)" }
}

public struct CorrectionLogEntry: Codable, Hashable, Sendable {
    public var state: String
    public var reason: String
    public var n: Int
    public var correctedMAE: Double?
    public var uncorrectedMAE: Double?
    public var date: Date
    public var loc: String?
    public var target: CorrectionTarget?

    public init(state: String, reason: String, n: Int, correctedMAE: Double? = nil,
                uncorrectedMAE: Double? = nil, date: Date, loc: String? = nil,
                target: CorrectionTarget? = nil) {
        self.state = state; self.reason = reason; self.n = n
        self.correctedMAE = correctedMAE; self.uncorrectedMAE = uncorrectedMAE
        self.date = date; self.loc = loc; self.target = target
    }
}

public struct CorrectionsFile: Codable, Hashable, Sendable {
    public var entries: [CorrectionEntry]
    public var log: [CorrectionLogEntry]

    public init(entries: [CorrectionEntry] = [], log: [CorrectionLogEntry] = []) {
        self.entries = entries; self.log = log
    }

    public mutating func upsert(_ entry: CorrectionEntry) {
        if let i = entries.firstIndex(where: { $0.key == entry.key }) {
            entries[i] = entry
        } else {
            entries.append(entry)
        }
    }

    public mutating func appendLog(_ e: CorrectionLogEntry) {
        log.append(e)
        if log.count > 50 { log.removeFirst(log.count - 50) }
    }

    public func entry(loc: String, target: CorrectionTarget) -> CorrectionEntry? {
        entries.first { $0.loc == loc && $0.target == target }
    }

    /// Drops whole places, the ones whose correction was stepped longest ago first, until `fits`. `keeping` (the
    /// place being saved) always stays. A dropped place that comes back learns its offsets again from its
    /// training rows, which are kept in their own file.
    public mutating func dropOldestPlaces(keeping loc: String?, until fits: (CorrectionsFile) -> Bool) {
        guard !fits(self) else { return }
        var lastUsed: [String: Date] = [:]
        for entry in entries where entry.loc != loc {
            lastUsed[entry.loc] = max(lastUsed[entry.loc] ?? .distantPast, entry.appliedOn ?? .distantPast)
        }
        // By name on a tie, so the same file always loses the same places.
        for (place, _) in lastUsed.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
            entries.removeAll { $0.loc == place }
            if fits(self) { return }
        }
    }
}

/// One finite pair error on a day key (city-local midnight, or UTC valid-day in the replay).
public struct HeldOutError: Hashable, Sendable {
    public var day: Date
    public var error: Double
    /// Hours since local midnight at the pair's valid time (0 ..< 24), which decides the time-of-day offset
    /// the hour is shown with. Nil for a daily error, and where the hour isn't known: the pair is then
    /// graded on the lead offset alone.
    public var localHour: Double?

    public init(day: Date, error: Double, localHour: Double? = nil) {
        self.day = day
        self.error = error
        self.localHour = localHour
    }
}

/// Pair-level raw vs corrected MAE over the last ≤14 graded days (A2).
public struct HeldOutGain: Equatable, Sendable {
    public var days: Int
    public var rawMAE: Double?
    public var corrMAE: Double?
    /// rawMAE − corrMAE (°C). 0 when there is nothing to grade.
    public var gain: Double

    public init(days: Int, rawMAE: Double?, corrMAE: Double?, gain: Double) {
        self.days = days
        self.rawMAE = rawMAE
        self.corrMAE = corrMAE
        self.gain = gain
    }
}

/// Held-out application state (C6). Collecting is off and not paused.
public enum HeldOutPhase: Equatable, Sendable {
    case collecting
    case on
    case paused
}

/// UI / test surface for one city × target correction line.
public struct CorrectionStatus: Codable, Hashable, Sendable {
    public var loc: String
    public var target: CorrectionTarget
    public var line: String
    public var appliedC: Double
    public var nDays: Int
    public var nPairs: Int
    public var gated: Bool
    public var autoOff: Bool
    public var sitingOK: Bool

    public init(loc: String, target: CorrectionTarget, line: String, appliedC: Double = 0,
                nDays: Int = 0, nPairs: Int = 0, gated: Bool = false, autoOff: Bool = false, sitingOK: Bool = true) {
        self.loc = loc; self.target = target; self.line = line; self.appliedC = appliedC
        self.nDays = nDays; self.nPairs = nPairs; self.gated = gated; self.autoOff = autoOff; self.sitingOK = sitingOK
    }
}
