import Foundation

public struct WinterScoreSample: Sendable, Equatable {
    public var lead: Int
    public var key: String
    public var day: String
    /// Inches. Nil is unscoreable (IEM had not reported by the deadline).
    public var obsIn: Double?
    public var qa: Bool
    public var hoursElapsed: Double?
    /// Candidate name → inches. A missing name is a nil candidate.
    public var values: [String: Double]

    public init(lead: Int, key: String, day: String, obsIn: Double?, qa: Bool = false,
                hoursElapsed: Double? = nil, values: [String: Double]) {
        self.lead = lead
        self.key = key
        self.day = day
        self.obsIn = obsIn
        self.qa = qa
        self.hoursElapsed = hoursElapsed
        self.values = values
    }
}

public struct WinterIceSample: Sendable, Equatable {
    public var nwsIceMm: Double?
    public var observedFreezing: Bool
}

public struct WinterTypeHour: Sendable, Equatable {
    public var leadHours: Double
    public var model: PrecipKind?
    public var nws: PrecipKind?
    public var observed: PrecipKind?
}

public struct WinterScoreReport: Sendable {
    public var byLead: [Int: [String: [String: Double]]]
    public var pooled: [String: [String: Double]]
    public var lead0Early: [String: [String: Double]]
    public var lead0Partly: [String: [String: Double]]
    public var nQA: Int
    public var nUnscoreable: Int
    public var stormsExcluded: [String: Int]
    public var iceHit: Int
    public var iceMiss: Int
    public var iceFA: Int
    public var typeModel: [String: Int]
    public var typeNWS: [String: Int]
    public var text: String
    public var perKey: [String: [String: [String: Double]]]
}

public enum WinterScorer {
    public static let candidates = ["old7", "kuchera", "kucheraSfc", "nbm", "mix", "shown", "nws"]
    public static let thresholds = [1.0, 3.0, 6.0]
    /// Rates with fewer supporting days than this are marked `(thin)`.
    public static let thinBelow = 10

    public static func report(samples: [WinterScoreSample], ice: [WinterIceSample] = [],
                             types: [WinterTypeHour] = [], candidates wanted: [String]? = nil) -> WinterScoreReport {
        let names = wanted ?? candidates
        let nQA = samples.filter(\.qa).count
        let usable = samples.filter { !$0.qa && $0.obsIn != nil }
        let nUnscoreable = samples.filter { !$0.qa && $0.obsIn == nil }.count
        let prepared = usable.map(traced)
        func block(_ rows: [WinterScoreSample]) -> (metrics: [String: [String: Double]], excluded: [String: Int]) {
            var metrics: [String: [String: Double]] = [:]
            var excluded: [String: Int] = [:]
            for name in names {
                let scored = score(rows, candidate: name)
                metrics[name] = scored.metrics
                excluded[name] = scored.excluded
            }
            return (metrics, excluded)
        }
        var byLead: [Int: [String: [String: Double]]] = [:]
        var excluded: [String: Int] = [:]
        for lead in Set(prepared.map(\.lead)).sorted() {
            let part = block(prepared.filter { $0.lead == lead })
            byLead[lead] = part.metrics
            for (k, v) in part.excluded { excluded["\(lead).\(k)", default: 0] += v }
        }
        let pooled = block(prepared)
        for (k, v) in pooled.excluded { excluded["all.\(k)", default: 0] += v }
        let early = block(prepared.filter { $0.lead == 0 && ($0.hoursElapsed ?? 99) <= 6 && $0.hoursElapsed != nil })
        let partly = block(prepared.filter { $0.lead == 0 && ($0.hoursElapsed ?? -1) > 6 })
        let iceCounts = iceCounts(ice)
        let modelTypes = confusion(types, source: \.model)
        let nwsTypes = confusion(types, source: \.nws)
        var perKey: [String: [String: [String: Double]]] = [:]
        for key in Set(prepared.map(\.key)) {
            perKey[key] = block(prepared.filter { $0.key == key }).metrics
        }
        let text = render(names: names, byLead: byLead, pooled: pooled.metrics, early: early.metrics,
                          partly: partly.metrics, nQA: nQA, nUnscoreable: nUnscoreable,
                          ice: iceCounts, model: modelTypes, nws: nwsTypes)
        return WinterScoreReport(byLead: byLead, pooled: pooled.metrics, lead0Early: early.metrics,
                                 lead0Partly: partly.metrics, nQA: nQA, nUnscoreable: nUnscoreable,
                                 stormsExcluded: excluded, iceHit: iceCounts.0, iceMiss: iceCounts.1,
                                 iceFA: iceCounts.2, typeModel: modelTypes, typeNWS: nwsTypes,
                                 text: text, perKey: perKey)
    }

    static func traced(_ sample: WinterScoreSample) -> WinterScoreSample {
        var s = sample
        if let obs = s.obsIn, obs <= WinterConstants.traceInches { s.obsIn = 0 }
        return s
    }

    struct Scored {
        var metrics: [String: Double]
        var excluded: Int
    }

    static func score(_ rows: [WinterScoreSample], candidate: String) -> Scored {
        let withObs = rows.compactMap { row -> (WinterScoreSample, Double)? in
            guard let obs = row.obsIn else { return nil }
            return (row, obs)
        }
        let event: (WinterScoreSample, Double) -> Bool = { row, obs in
            obs >= 0.5 || row.values.values.contains { $0 >= 0.5 }
        }
        let mine = withObs.filter { $0.0.values[candidate] != nil }
        let eventRows = mine.filter { event($0.0, $0.1) }
        var m: [String: Double] = [:]
        m["n_event_days"] = Double(eventRows.count)
        if eventRows.isEmpty {
            m["MAE"] = 0
            m["RMSE"] = 0
            m["bias"] = 0
        } else {
            let errs = eventRows.map { ($0.0.values[candidate] ?? 0) - $0.1 }
            m["MAE"] = errs.reduce(0) { $0 + abs($1) } / Double(errs.count)
            m["RMSE"] = (errs.reduce(0) { $0 + $1 * $1 } / Double(errs.count)).squareRoot()
            m["bias"] = errs.reduce(0, +) / Double(errs.count)
        }
        for t in thresholds {
            let label = t == 1 ? "1" : String(Int(t))
            let days = mine
            let obsN = days.filter { $0.1 >= t }
            m["n_obs>=\(label)"] = Double(obsN.count)
            var hit = 0, miss = 0, fa = 0
            for (row, obs) in days {
                let fcst = row.values[candidate] ?? 0
                if obs >= t && fcst >= t { hit += 1 }
                else if obs >= t && fcst < t { miss += 1 }
                else if obs < t && fcst >= t { fa += 1 }
            }
            m["hit>=\(label)"] = Double(hit)
            m["miss>=\(label)"] = Double(miss)
            m["fa>=\(label)"] = Double(fa)
            m["miss_rate>=\(label)"] = (hit + miss) > 0 ? Double(miss) / Double(hit + miss) : 0
            m["far>=\(label)"] = (hit + fa) > 0 ? Double(fa) / Double(hit + fa) : 0
            let obsSum = obsN.reduce(0.0) { $0 + $1.1 }
            let fcstSum = obsN.reduce(0.0) { $0 + ($1.0.values[candidate] ?? 0) }
            m["capture>=\(label)"] = obsSum > 0 ? fcstSum / obsSum : 0
        }
        let storms = stormRuns(withObs.map(\.0))
        var included: [(obs: Double, fcst: Double)] = []
        var excluded = 0
        for storm in storms {
            if storm.contains(where: { $0.values[candidate] == nil }) {
                excluded += 1
                continue
            }
            let obs = storm.reduce(0.0) { $0 + ($1.obsIn ?? 0) }
            let fcst = storm.reduce(0.0) { $0 + ($1.values[candidate] ?? 0) }
            included.append((obs, fcst))
        }
        m["n_storms"] = Double(included.count)
        if included.isEmpty {
            m["storm_MAE"] = 0
            m["storm_bias"] = 0
        } else {
            m["storm_MAE"] = included.reduce(0) { $0 + abs($1.fcst - $1.obs) } / Double(included.count)
            m["storm_bias"] = included.reduce(0) { $0 + ($1.fcst - $1.obs) } / Double(included.count)
        }
        for t in [3.0, 6.0] {
            let label = String(Int(t))
            let big = included.filter { $0.obs >= t }
            m["n_storms>=\(label)"] = Double(big.count)
            let obsSum = big.reduce(0.0) { $0 + $1.obs }
            let fcstSum = big.reduce(0.0) { $0 + $1.fcst }
            m["storm_capture>=\(label)"] = obsSum > 0 ? fcstSum / obsSum : 0
        }
        return Scored(metrics: m, excluded: excluded)
    }

    /// Maximal runs of active, consecutive local days per key. A gap or a quiet day ends the run.
    static func stormRuns(_ rows: [WinterScoreSample]) -> [[WinterScoreSample]] {
        let groups = Dictionary(grouping: rows, by: \.key)
        var storms: [[WinterScoreSample]] = []
        for key in groups.keys.sorted() {
            let sorted = groups[key, default: []].sorted { $0.day < $1.day }
            var run: [WinterScoreSample] = []
            var previous: Int?
            func flush() {
                if !run.isEmpty { storms.append(run) }
                run = []
            }
            for row in sorted {
                guard let die = WinterDates.rataDie(row.day) else { continue }
                let active = (row.obsIn ?? 0) > WinterConstants.traceInches || row.values.values.contains { $0 > 0.5 }
                if let previous, die != previous + 1 { flush() }
                if active {
                    run.append(row)
                } else {
                    flush()
                }
                previous = die
            }
            flush()
        }
        return storms
    }

    static func iceCounts(_ rows: [WinterIceSample]) -> (Int, Int, Int) {
        var hit = 0, miss = 0, fa = 0
        for row in rows {
            let forecast = (row.nwsIceMm ?? 0) > 0
            if forecast && row.observedFreezing { hit += 1 }
            else if !forecast && row.observedFreezing { miss += 1 }
            else if forecast && !row.observedFreezing { fa += 1 }
        }
        return (hit, miss, fa)
    }

    /// One scored hour per forecast character that has a wet observation at that hour-ending.
    /// Lead is the hour-ending minus the issuance. Dry hours and hours with no METAR stay out.
    static func typeHours(forecasts: [WinterHourlyRow], observations: [WinterObsHourlyRow]) -> [WinterTypeHour] {
        let byKey = Dictionary(uniqueKeysWithValues: observations.map { ($0.key, $0.hours) })
        var out: [WinterTypeHour] = []
        for row in forecasts where !row.qa {
            guard let observedHours = byKey[row.key] else { continue }
            let first = WinterTotals.nextHourEnding(row.issuedAt)
            let modelChars = Array(row.model)
            let nwsChars = Array(row.nws)
            for i in 0..<48 {
                let end = first.addingTimeInterval(Double(i) * 3600)
                let lead = end.timeIntervalSince(row.issuedAt) / 3600
                guard lead <= 48 else { continue }
                let stamp = String(Int(end.timeIntervalSince1970))
                guard let raw = observedHours[stamp], let observed = PrecipKind.parse(Character(raw)),
                      observed != .none else { continue }
                let model = i < modelChars.count ? PrecipKind.parse(modelChars[i]) : nil
                let nws = i < nwsChars.count ? PrecipKind.parse(nwsChars[i]) : nil
                out.append(WinterTypeHour(leadHours: lead, model: model, nws: nws, observed: observed))
            }
        }
        return out
    }

    static func confusion(_ hours: [WinterTypeHour], source: KeyPath<WinterTypeHour, PrecipKind?>) -> [String: Int] {
        var counts: [String: Int] = [:]
        let labels = ["0-6", "6-24", "24-48"]
        for hour in hours {
            guard let forecast = hour[keyPath: source], let obs = hour.observed else { continue }
            let bucket: String
            if hour.leadHours <= 6 { bucket = labels[0] }
            else if hour.leadHours <= 24 { bucket = labels[1] }
            else if hour.leadHours <= 48 { bucket = labels[2] }
            else { continue }
            let key = "\(bucket):\(forecast.rawValue)\(obs.rawValue)"
            counts[key, default: 0] += 1
        }
        return counts
    }

    static func render(names: [String], byLead: [Int: [String: [String: Double]]],
                       pooled: [String: [String: Double]], early: [String: [String: Double]],
                       partly: [String: [String: Double]], nQA: Int, nUnscoreable: Int,
                       ice: (Int, Int, Int), model: [String: Int], nws: [String: Int]) -> String {
        var lines: [String] = []
        lines.append("Winter scorecard")
        lines.append("NWS CLI climate day is local standard time; during DST the observed day is 1 AM-1 AM local daylight.")
        lines.append("n_qa \(nQA) n_unscoreable \(nUnscoreable)")
        for name in names {
            for lead in 0...4 {
                lines.append(metricLine(name, "L\(lead)", byLead[lead]?[name] ?? [:]))
            }
            lines.append(metricLine(name, "all", pooled[name] ?? [:]))
            lines.append(metricLine(name, "L0<=6h", early[name] ?? [:]))
            lines.append(metricLine(name, "L0>6h (partly observed)", partly[name] ?? [:]))
        }
        lines.append("ice hit=\(ice.0) miss=\(ice.1) fa=\(ice.2)")
        lines.append("type model \(typeSummary(model))")
        lines.append("type nws \(typeSummary(nws))")
        let common = pooled["mix"]?["n_event_days"] ?? 0
        let mae = pooled["mix"]?["MAE"] ?? 0
        lines.append(String(format: "common-subset mix n=%.0f MAE=%.2f", common, mae))
        return lines.joined(separator: "\n")
    }

    static func metricLine(_ name: String, _ label: String, _ m: [String: Double]) -> String {
        let n = m["n_event_days"] ?? 0
        let n3 = m["n_obs>=3"] ?? 0
        let thin = n < Double(thinBelow) ? " (thin)" : ""
        return String(format: "%@ %@ n=%.0f n3=%.0f MAE=%.2f bias=%.2f cap3=%.2f far3=%.2f%@",
                      name, label, n, n3, m["MAE"] ?? 0, m["bias"] ?? 0,
                      m["capture>=3"] ?? 0, m["far>=3"] ?? 0, thin)
    }

    static func typeSummary(_ counts: [String: Int]) -> String {
        if counts.isEmpty { return "n=0" }
        let n = counts.values.reduce(0, +)
        return "n=\(n)"
    }
}
