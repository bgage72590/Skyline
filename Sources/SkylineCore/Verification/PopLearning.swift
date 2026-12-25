import Foundation

/// Hidden kill switches for rain learning. Both default on, and both stay off while
/// `AccuracyMeasurement` is off. No Settings row; launch arguments use the string `"NO"`.
public enum RainLearning {
    public enum Switch {
        public static let weightsDefaultsKey = "SkylineRainLearning"
        public static let calibrationDefaultsKey = "SkylineRainCalibration"

        public static func isWeightsEnabled(defaults: UserDefaults = .standard) -> Bool {
            AccuracyMeasurement.isEnabled(defaults: defaults)
                && DefaultsFlag.value(defaults, weightsDefaultsKey, default: true)
        }

        public static func isCalibrationEnabled(defaults: UserDefaults = .standard) -> Bool {
            AccuracyMeasurement.isEnabled(defaults: defaults)
                && DefaultsFlag.value(defaults, calibrationDefaultsKey, default: true)
        }
    }
}

/// Gates and the inverse-Brier formula for learned hourly PoP multipliers.
enum PopWeightConfig {
    static let halfLifeDays = 14.0
    /// Age weight for learned rain-chance multipliers. A 6-day age raised held-out Brier on the
    /// Oct–Dec 2026 log (the blend was already ahead of every voter, and the shorter memory
    /// chased a ranking that did not hold). Calibration uses the same 14 days.
    static let weightHalfLifeDays = 14.0
    static let exponent = 2.0
    static let shrink = 40.0
    static let floor = 0.35
    static let cap = 3.0
    static let brierFloor = 0.01
    static let shortSamples = 20.0
    static let shortDays = 3
    static let longSamples = 40.0
    static let longDays = 7
    static let minWetHours = 12
    static let minWetDays = 4
    /// best_match is its own voter only when its PoP differs from every other model's on more than this
    /// share of the hours where both are finite. HRRR is never a voter.
    static let independentBestMatchShare = 0.03
}

/// Learned per-city hourly rain-chance multipliers. Scans verified records itself so NWS, which has
/// no precipitation amount, can still vote. `SourceScore.rainDays` is not used.
enum PopWeightLearner {
    static func ageWeight(valid: Date, asOf: Date, halfLifeDays: Double = PopWeightConfig.halfLifeDays) -> Double {
        let ageDays = max(0, asOf.timeIntervalSince(valid) / 86400)
        let life = halfLifeDays > 0 ? halfLifeDays : PopWeightConfig.halfLifeDays
        return pow(0.5, ageDays / life)
    }

    /// The models best_match's chance can be a copy of, in the order they are tried.
    static let twinCandidates: [VerificationSource] = [.gfs, .ecmwf, .icon]

    /// Hours where best_match and one other model both have a chance, and how many of those differ.
    struct TwinCount: Equatable, Sendable {
        var both = 0
        var differ = 0
    }

    /// Adds one checked forecast to the counts. Compared after clipping to [0, 100].
    static func count(_ rec: VerifiedRecord, into counts: inout [VerificationSource: TwinCount]) {
        guard let bm = rec.r.values(.bestMatch)?.pop, bm.isFinite else { return }
        for other in twinCandidates {
            guard let pop = rec.r.values(other)?.pop, pop.isFinite else { continue }
            counts[other, default: TwinCount()].both += 1
            if clipPop(bm) != clipPop(pop) { counts[other, default: TwinCount()].differ += 1 }
        }
    }

    /// The models whose chance best_match repeats: they differ on no more than `independentBestMatchShare`
    /// of the hours both have. GFS in the lower 48. In Alaska it is ECMWF, and a test against GFS alone
    /// called that an independent voter: ECMWF's number then voted twice, each time with a learned weight.
    static func repeatedVoters(_ counts: [VerificationSource: TwinCount]) -> [VerificationSource] {
        twinCandidates.filter { other in
            guard let count = counts[other], count.both > 0 else { return false }
            return Double(count.differ) / Double(count.both) <= PopWeightConfig.independentBestMatchShare
        }
    }

    /// The voter best_match stands for: the one it repeats, or GFS when no hour has a GFS chance to hold it
    /// against (records from before gfs_seamless was stored, when best_match was the only NOAA chance).
    /// Nil when it is a voter of its own.
    static func bestMatchTwin(_ counts: [VerificationSource: TwinCount]) -> VerificationSource? {
        if let repeated = repeatedVoters(counts).first { return repeated }
        return (counts[.gfs]?.both ?? 0) == 0 ? .gfs : nil
    }

    static func bestMatchTwin(_ records: [VerifiedRecord]) -> VerificationSource? {
        var counts: [VerificationSource: TwinCount] = [:]
        for rec in records { count(rec, into: &counts) }
        return bestMatchTwin(counts)
    }

    /// True when best_match's PoP is nobody else's: not GFS's, ECMWF's or ICON's.
    static func bestMatchIsIndependentVoter(_ records: [VerifiedRecord]) -> Bool {
        bestMatchTwin(records) == nil
    }

    /// Paired Brier over eligible voters only (#10).
    ///
    /// Each candidate is judged on its own rows (samples, days, distinct wet hours, wet days).
    /// The candidate list is not the voter set: a source that fails those gates is left out, and
    /// the bucket is scored only on rows where every eligible voter has a finite PoP. The same
    /// gates are applied to that common set. Fewer than two eligible voters, or a common set that
    /// fails, omits the bucket. The caller rate-limits an omission toward neutral; it does not snap.
    static func proposal(records: [VerifiedRecord], now: Date) -> [LeadBucket: [VerificationSource: Double]] {
        let twin = bestMatchTwin(records)
        var candidates: [VerificationSource] = [.nws, .ecmwf, .icon, .gfs]
        if twin == nil { candidates.append(.bestMatch) }
        var out: [LeadBucket: [VerificationSource: Double]] = [:]
        for bucket in LeadBucket.allCases {
            let rows = records.filter { $0.r.bucket == bucket }
            let needSamples = bucket == .h0to6 ? PopWeightConfig.shortSamples : PopWeightConfig.longSamples
            let needDays = bucket == .h0to6 ? PopWeightConfig.shortDays : PopWeightConfig.longDays
            let eligible = candidates.filter {
                accumulate(rows, source: $0, now: now, twin: twin,
                           halfLifeDays: PopWeightConfig.weightHalfLifeDays)
                    .passes(samples: needSamples, days: needDays)
            }
            guard eligible.count >= 2 else { continue }
            let common = rows.filter { rec in
                guard rec.o.wet != nil else { return false }
                return eligible.allSatisfy { source in
                    guard let raw = pop(for: source, record: rec, twin: twin) else {
                        return false
                    }
                    return raw.isFinite
                }
            }
            var errs: [VerificationSource: (brier: Double, n: Double)] = [:]
            var commonOK = true
            for source in eligible {
                let scored = accumulate(common, source: source, now: now, twin: twin,
                                       halfLifeDays: PopWeightConfig.weightHalfLifeDays)
                guard scored.passes(samples: needSamples, days: needDays), scored.sumW > 0 else {
                    commonOK = false
                    break
                }
                errs[source] = (max(scored.sumE / scored.sumW, PopWeightConfig.brierFloor), scored.sumW)
            }
            guard commonOK, let row = multipliers(errs: errs) else { continue }
            out[bucket] = row
        }
        return out
    }

    /// One voter's age-weighted Brier and the bucket gates, on the rows where that voter has a finite PoP.
    private struct RowScore {
        var sumW = 0.0
        var sumE = 0.0
        var days = Set<Int>()
        var wetHours = Set<Int>()
        var wetDays = Set<Int>()

        func passes(samples: Double, days needDays: Int) -> Bool {
            sumW >= samples && self.days.count >= needDays
                && wetHours.count >= PopWeightConfig.minWetHours
                && wetDays.count >= PopWeightConfig.minWetDays
        }
    }

    private static func accumulate(_ rows: [VerifiedRecord], source: VerificationSource, now: Date,
                                   twin: VerificationSource?,
                                   halfLifeDays: Double = PopWeightConfig.halfLifeDays) -> RowScore {
        var score = RowScore()
        for rec in rows {
            guard let raw = pop(for: source, record: rec, twin: twin),
                  raw.isFinite, let wet = rec.o.wet else { continue }
            let w = ageWeight(valid: rec.r.valid, asOf: now, halfLifeDays: halfLifeDays)
            guard w.isFinite, w > 0 else { continue }
            let y = wet ? 1.0 : 0.0
            score.sumE += w * pow(clipPop(raw) / 100 - y, 2)
            score.sumW += w
            let day = Int(rec.r.valid.timeIntervalSince1970 / 86400)
            score.days.insert(day)
            if wet {
                score.wetHours.insert(Int(rec.r.valid.timeIntervalSince1970 / 3600))
                score.wetDays.insert(day)
            }
        }
        return score
    }

    /// Inverse-Brier^exponent, divided by the mean, shrunk by `n/(n+shrink)`, clamped to [0.35, 3].
    /// Keys are `VerificationSource` raw values so the golden fixture can call this directly.
    static func multipliers(errs: [VerificationSource: (brier: Double, n: Double)],
                            exponent: Double = PopWeightConfig.exponent,
                            shrink: Double = PopWeightConfig.shrink) -> [VerificationSource: Double]? {
        guard errs.count >= 2 else { return nil }
        let inv = errs.mapValues { pow(1 / max($0.brier, PopWeightConfig.brierFloor), exponent) }
        let mean = inv.values.reduce(0, +) / Double(inv.count)
        guard mean.isFinite, mean > 0 else { return nil }
        var out: [VerificationSource: Double] = [:]
        for (source, v) in inv {
            let n = errs[source]?.n ?? 0
            let shrunk = 1 + (v / mean - 1) * n / (n + shrink)
            let clamped = min(max(shrunk, PopWeightConfig.floor), PopWeightConfig.cap)
            if clamped.isFinite { out[source] = clamped }
        }
        return out.isEmpty ? nil : out
    }

    /// Golden-fixture form of `multipliers` (source name → Brier, n).
    static func multipliers(named errs: [String: (brier: Double, n: Double)],
                            exponent: Double = PopWeightConfig.exponent,
                            shrink: Double = PopWeightConfig.shrink) -> [String: Double] {
        let inv = errs.mapValues { pow(1 / max($0.brier, PopWeightConfig.brierFloor), exponent) }
        let mean = inv.values.reduce(0, +) / Double(max(inv.count, 1))
        var out: [String: Double] = [:]
        for (name, v) in inv {
            let n = errs[name]?.n ?? 0
            let shrunk = 1 + (v / mean - 1) * n / (n + shrink)
            out[name] = min(max(shrunk, PopWeightConfig.floor), PopWeightConfig.cap)
        }
        return out
    }

    private static func clipPop(_ pop: Double) -> Double { min(100, max(0, pop)) }

    /// The model best_match repeats uses best_match's PoP in a row where it has none of its own: the number
    /// is the same one. Only that model: in Alaska a missing GFS chance is not ECMWF's.
    private static func pop(for source: VerificationSource, record: VerifiedRecord,
                            twin: VerificationSource?) -> Double? {
        if source == twin, record.r.values(source)?.pop == nil {
            return record.r.values(.bestMatch)?.pop
        }
        return record.r.values(source)?.pop
    }
}

/// `applied-pop-weights.json`, version 1, beside `verified.jsonl`. Not synced.
struct AppliedPopWeightStore: Codable, Equatable, Sendable {
    static let fileName = "applied-pop-weights.json"
    static let formatVersion = 1

    struct Entry: Codable, Equatable, Sendable {
        var localDay: String
        var timeZoneIdentifier: String?
        var multipliers: [LeadBucket: [VerificationSource: Double]]

        init(localDay: String, timeZoneIdentifier: String? = nil,
             multipliers: [LeadBucket: [VerificationSource: Double]] = [:]) {
            self.localDay = localDay
            self.timeZoneIdentifier = timeZoneIdentifier
            self.multipliers = multipliers
        }

        // String keys, so the file is a JSON object and `.sortedKeys` orders `0-6h` before `6-24h`.
        // A dictionary of enums encodes as an alternating array, which does not sort.
        private enum CodingKeys: String, CodingKey {
            case localDay, timeZoneIdentifier, multipliers
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(localDay, forKey: .localDay)
            try container.encodeIfPresent(timeZoneIdentifier, forKey: .timeZoneIdentifier)
            var flat: [String: [String: Double]] = [:]
            for (bucket, row) in multipliers {
                var inner: [String: Double] = [:]
                for (source, value) in row { inner[source.rawValue] = value }
                flat[bucket.rawValue] = inner
            }
            try container.encode(flat, forKey: .multipliers)
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            localDay = try container.decode(String.self, forKey: .localDay)
            timeZoneIdentifier = try container.decodeIfPresent(String.self, forKey: .timeZoneIdentifier)
            let flat = try container.decodeIfPresent([String: [String: Double]].self, forKey: .multipliers) ?? [:]
            var decoded: [LeadBucket: [VerificationSource: Double]] = [:]
            for (bucketName, row) in flat {
                guard let bucket = LeadBucket(rawValue: bucketName) else { continue }
                var inner: [VerificationSource: Double] = [:]
                for (sourceName, value) in row {
                    guard let source = VerificationSource(rawValue: sourceName) else { continue }
                    inner[source] = value
                }
                if !inner.isEmpty { decoded[bucket] = inner }
            }
            multipliers = decoded
        }
    }

    var version: Int = formatVersion
    var locations: [String: Entry] = [:]

    init(locations: [String: Entry] = [:]) { self.locations = locations }

    struct LoadResult: Sendable {
        var store: AppliedPopWeightStore
        var readOnly: Bool
    }

    /// Unknown, missing, or higher `version` → empty and read-only (the file is left untouched).
    /// Undecodable JSON, or version 1 with a body that does not decode → empty and writable.
    static func load(from directory: URL) -> LoadResult {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else {
            return LoadResult(store: AppliedPopWeightStore(), readOnly: false)
        }
        return load(data: data)
    }

    static func load(data: Data) -> LoadResult {
        struct Probe: Decodable { var version: Int? }
        guard let probe = try? JSONDecoder().decode(Probe.self, from: data) else {
            return LoadResult(store: AppliedPopWeightStore(), readOnly: false)
        }
        guard probe.version == formatVersion else {
            return LoadResult(store: AppliedPopWeightStore(), readOnly: true)
        }
        guard var decoded = try? JSONDecoder().decode(AppliedPopWeightStore.self, from: data) else {
            return LoadResult(store: AppliedPopWeightStore(), readOnly: false)
        }
        decoded.sanitize()
        return LoadResult(store: decoded, readOnly: false)
    }

    /// Drops non-finite, exactly-neutral, and out-of-range multipliers.
    mutating func sanitize() {
        for key in Array(locations.keys) {
            var entry = locations[key]!
            var kept: [LeadBucket: [VerificationSource: Double]] = [:]
            for (bucket, row) in entry.multipliers {
                var next: [VerificationSource: Double] = [:]
                for (source, m) in row where m.isFinite && abs(m - 1) > 1e-12
                    && m >= PopWeightConfig.floor && m <= PopWeightConfig.cap {
                    next[source] = m
                }
                if !next.isEmpty { kept[bucket] = next }
            }
            entry.multipliers = kept
            locations[key] = entry
        }
    }

    func encoded() -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try? enc.encode(self)
    }

    /// No-op when `readOnly` or when the bytes already on disk match.
    func save(to directory: URL, readOnly: Bool) {
        guard !readOnly, let data = encoded() else { return }
        let url = directory.appendingPathComponent(Self.fileName)
        if let existing = try? Data(contentsOf: url), existing == data { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
