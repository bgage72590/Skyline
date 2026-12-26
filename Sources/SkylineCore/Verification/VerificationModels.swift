import Foundation

/// Everything Skyline verifies: its own blend plus each contributing source.
public enum VerificationSource: String, Codable, CaseIterable, Sendable, Comparable {
    case blend
    case nws
    case bestMatch = "best_match"
    case hrrr = "gfs_hrrr"
    case ecmwf = "ecmwf_ifs025"
    case gfs = "gfs_seamless"
    case icon = "icon_seamless"
    case rrfs = "ncep_rrfs_conus"

    public init(_ model: ForecastModel) {
        switch model {
        case .bestMatch: self = .bestMatch
        case .hrrr: self = .hrrr
        case .ecmwf: self = .ecmwf
        case .gfs: self = .gfs
        case .icon: self = .icon
        case .rrfs: self = .rrfs
        }
    }

    public init(_ source: ForecastBlender.Source) {
        switch source {
        case .nws: self = .nws
        case .model(let m): self.init(m)
        }
    }

    public var displayName: String {
        switch self {
        case .blend: "Skyline blend"
        case .nws: "NWS"
        case .bestMatch: "Best Match"
        case .hrrr: "HRRR"
        case .ecmwf: "ECMWF"
        case .gfs: "GFS"
        case .icon: "ICON"
        case .rrfs: "RRFS"
        }
    }

    /// Inputs to the blend (everything except the blend itself).
    public static var inputs: [VerificationSource] { allCases.filter { $0 != .blend } }

    public static func < (a: Self, b: Self) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// Forecast lead-time buckets used for scoring and for adaptive weights.
public enum LeadBucket: String, Codable, CaseIterable, Sendable, Comparable {
    case h0to6 = "0-6h", h6to24 = "6-24h", day2 = "day2", day3plus = "day3+"

    public init(leadHours h: Double) {
        if h < 6 { self = .h0to6 } else if h < 24 { self = .h6to24 } else if h < 48 { self = .day2 } else { self = .day3plus }
    }

    public var label: String {
        switch self {
        case .h0to6: "Next 6 h"
        case .h6to24: "6–24 h"
        case .day2: "Day 2"
        case .day3plus: "Day 3+"
        }
    }

    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// One source's forecast for one valid hour. Units: °C, %, mm (hour ending at valid time), km/h.
public struct SourceValues: Codable, Hashable, Sendable {
    public var t: Double?
    public var pop: Double?
    public var p: Double?
    public var w: Double?

    /// Non-finite values (NaN/Inf from a bad upstream number) are dropped (M3): they would make every
    /// JSON encode of the record throw.
    public init(t: Double? = nil, pop: Double? = nil, p: Double? = nil, w: Double? = nil) {
        func ok(_ x: Double?) -> Double? { x.flatMap { $0.isFinite ? $0 : nil } }
        self.t = ok(t); self.pop = ok(pop); self.p = ok(p); self.w = ok(w)
    }

    public var isEmpty: Bool { t == nil && pop == nil && p == nil && w == nil }

    /// Categorical rain call: probability ≥ 50 % when the source gives one, else ≥ 0.2 mm in the hour.
    public var callsRain: Bool? {
        if let pop { return pop >= 50 }
        if let p { return p >= 0.2 }
        return nil
    }
}

/// A forecast Skyline issued: all sources' values for one location and valid hour.
public struct ForecastRecord: Codable, Hashable, Sendable {
    public var loc: String
    public var issued: Date
    public var valid: Date
    public var f: [String: SourceValues]

    public init(loc: String, issued: Date, valid: Date, f: [String: SourceValues]) {
        self.loc = loc; self.issued = issued; self.valid = valid; self.f = f
    }

    public var leadHours: Double { valid.timeIntervalSince(issued) / 3600 }
    public var bucket: LeadBucket { LeadBucket(leadHours: leadHours) }
    public func values(_ s: VerificationSource) -> SourceValues? { f[s.rawValue] }
}

/// What actually happened at a station for one valid hour.
public struct ObservedHour: Codable, Hashable, Sendable {
    /// Temperature (°C) at the valid time.
    public var t: Double?
    /// Wind speed (km/h) near the valid time.
    public var w: Double?
    /// Precipitation fell in the hour ending at the valid time.
    public var wet: Bool?
    /// Measured precipitation (mm) for that hour, when the station reports it.
    public var p: Double?
    /// The station that measured the hour (`KJFK`). Saved as `s`, and left out of the line when nil, as it is
    /// on every pair saved before the station was kept. Two Macs can check the same city against two
    /// stations, so scoring keeps one station per city (`TruthStation`) and needs to know whose reading
    /// each pair holds.
    public var stationID: String?

    enum CodingKeys: String, CodingKey {
        case t, w, wet, p
        case stationID = "s"
    }

    /// Non-finite values are dropped (M3, see `SourceValues.init`).
    public init(t: Double? = nil, w: Double? = nil, wet: Bool? = nil, p: Double? = nil, stationID: String? = nil) {
        func ok(_ x: Double?) -> Double? { x.flatMap { $0.isFinite ? $0 : nil } }
        self.t = ok(t); self.w = ok(w); self.wet = wet; self.p = ok(p)
        self.stationID = TruthStation.normalized(stationID)
    }

    /// True when `other` holds the same reading, whichever station either says it came from.
    func sameReading(as other: ObservedHour) -> Bool {
        t == other.t && w == other.w && wet == other.wet && p == other.p
    }

    /// The smallest hourly amount (mm) that counts as measurable rain. It is the amount a forecast has to
    /// reach to count as a rain call (`SourceValues.callsRain`) and the amount that makes an hour wet.
    ///
    /// US stations measure in hundredths of an inch, so the least they report above zero is 0.254 mm. 0.2 and
    /// 0.254 (`RainAmountAgreement.hitMM`) therefore pick the same hours, and 0.2 does not depend on how a
    /// feed rounds 0.254.
    public static let measurableMM = 0.2

    /// Whether the station measured rain in the hour, worked out from the saved amount when a record is
    /// scored. Nothing new is saved.
    ///
    /// - An amount was reported: whether it reached `measurableMM`. A reported zero or trace is "no".
    /// - No amount and the hour was labelled dry: no.
    /// - No amount and the hour was labelled wet, or has no label: nil. The label came from present weather
    ///   alone and says nothing about how much fell, so the hour is left out of amount scoring instead of
    ///   being counted as dry or as a miss.
    public var measurable: Bool? {
        if let p { return p >= Self.measurableMM }
        if wet == false { return false }
        return nil
    }
}

/// A forecast paired with its observation.
public struct VerifiedRecord: Codable, Hashable, Sendable {
    public var r: ForecastRecord
    public var o: ObservedHour

    public init(_ r: ForecastRecord, _ o: ObservedHour) { self.r = r; self.o = o }
}

// MARK: Accuracy PR 1 — measurement-only types (never a VerificationSource case)

/// Kill switch for measurement (default ON). Hidden defaults / `-SkylineAccuracyMeasurement NO`.
public enum AccuracyMeasurement {
    public static let defaultsKey = "SkylineAccuracyMeasurement"
    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        DefaultsFlag.value(defaults, defaultsKey, default: true)
    }
}

/// Kill switch for the Accuracy card's derived hourly pairing (default ON).
/// Hidden defaults / `-SkylineAccuracyHourlyPairing NO` returns the stored summary with no derived pairs.
/// The real-span day count on `pairedHourly` is not gated by this switch.
public enum AccuracyHourlyPairing {
    public static let defaultsKey = "SkylineAccuracyHourlyPairing"
    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        DefaultsFlag.value(defaults, defaultsKey, default: true)
    }
}

/// Reads a hidden boolean switch. A `-Key NO` launch argument arrives in the argument domain as the
/// *string* "NO" (not a Bool), so `object(forKey:) as? Bool` would silently fall back to the default.
/// PR 2 review fix H3.
public enum DefaultsFlag {
    public static func value(_ defaults: UserDefaults, _ key: String, default fallback: Bool) -> Bool {
        guard let raw = defaults.object(forKey: key) else { return fallback }
        if let s = raw as? String {
            switch s.trimmingCharacters(in: .whitespaces).lowercased() {
            case "no", "false", "0", "off": return false
            case "yes", "true", "1", "on": return true
            default: return fallback
            }
        }
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        return fallback
    }
}

/// Kill switch for Accuracy PR 2 bias correction + METAR→weights merge (default ON per lock §10).
/// Hidden defaults / `-SkylineAccuracyCorrection NO`. Alias of `BiasCorrection.Switch`.
public enum SkylineAccuracyCorrection {
    public static let defaultsKey = BiasCorrection.Switch.defaultsKey
    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        BiasCorrection.Switch.isEnabled(defaults: defaults)
    }
}

/// Forecast sources compared on the Accuracy "Skyline vs other forecasts" section.
/// Not a `VerificationSource`: MET Norway must never enter AdaptiveWeighting / accuracy.json.
public enum BenchmarkForecastKind: String, Codable, CaseIterable, Sendable, Comparable {
    case skyline
    case nws
    case bestMatch = "best_match"
    case metNorway = "met_norway"

    public var displayName: String {
        switch self {
        case .skyline: "Skyline"
        case .nws: "NWS"
        case .bestMatch: "Best Match"
        case .metNorway: "MET Norway"
        }
    }

    public static func < (a: Self, b: Self) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// Nearest METAR station pick for a city (isolated benchmark store).
public struct MetarStationPick: Codable, Hashable, Sendable {
    public var stationID: String
    public var name: String?
    public var coordinate: Coordinate
    public var elevationM: Double?
    public var distanceKm: Double
    public var elevationDeltaM: Double?
    public var pickedAt: Date
    /// Nil on picks saved before the liveness check; those are treated as already verified.
    public var verified: Bool?
    /// When `verified == false`, `ensureStation` re-runs once this instant has passed.
    public var verifiedRecheckAt: Date?

    public init(stationID: String, name: String? = nil, coordinate: Coordinate, elevationM: Double? = nil,
                distanceKm: Double, elevationDeltaM: Double? = nil, pickedAt: Date,
                verified: Bool? = nil, verifiedRecheckAt: Date? = nil) {
        self.stationID = stationID; self.name = name; self.coordinate = coordinate
        self.elevationM = elevationM; self.distanceKm = distanceKm
        self.elevationDeltaM = elevationDeltaM; self.pickedAt = pickedAt
        self.verified = verified; self.verifiedRecheckAt = verifiedRecheckAt
    }
}

/// One METAR observation row kept in the isolated benchmark store (not verified.jsonl).
public struct MetarObservationRecord: Codable, Hashable, Sendable {
    public var loc: String
    public var stationID: String
    public var time: Date
    public var temperatureC: Double?
    public var windKmh: Double?
    public var wet: Bool?
    public var raw: String?
    /// Precipitation for the last hour (mm), kept from an NWS station reading so a finished day's hours can
    /// be labelled the way a forecast hour is. Nil on METAR reports (they carry none) and on rows written
    /// before this was kept.
    public var precipMM: Double?

    public init(loc: String, stationID: String, time: Date, temperatureC: Double?, windKmh: Double?,
                wet: Bool?, raw: String? = nil, precipMM: Double? = nil) {
        self.loc = loc; self.stationID = stationID; self.time = time
        self.temperatureC = temperatureC; self.windKmh = windKmh; self.wet = wet; self.raw = raw
        self.precipMM = precipMM.flatMap { $0.isFinite ? $0 : nil }
    }

    /// A METAR report keeps its text. A row copied from the NWS station feed (US cities) has none.
    public var isMETARReport: Bool { raw != nil }
}

/// Forecast daily high/low issued for a city's local calendar day (benchmark store).
public struct DailyForecastIssue: Codable, Hashable, Sendable {
    public var loc: String
    public var issued: Date
    /// Local midnight of the forecast day (city IANA zone).
    public var localDay: Date
    public var timeZoneIdentifier: String
    public var highs: [String: Double]
    public var lows: [String: Double]
    /// Raw-blend hourly max over the local day (learning; never the corrected series).
    public var rawHourlyMaxC: Double?
    /// Raw-blend hourly min over the local day (learning; never the corrected series).
    public var rawHourlyMinC: Double?
    /// How the Skyline high/low on this row was produced. Absent on rows written before the
    /// hourly-curve reconcile (review-17 #4). New builds write `reconciledToHourlyRule`.
    public var highLowRule: Int?
    /// Daily high/low were expanded to the hourly curve after the icon was chosen.
    public static let reconciledToHourlyRule = 2
    /// The day's rain chance (%) from each source that gives one, keyed like `highs` (`BenchmarkForecastKind`
    /// raw values). Skyline's is the blended day chance as it left the blend, before it is raised to the
    /// wettest hour and before any rain calibration. Nil on rows written before the chance was recorded.
    public var chances: [String: Double]?
    /// The highest hourly rain chance (%) of Skyline's raw blend from 6 AM to midnight of the day: what the
    /// day chance is raised to when it is lower. Nil when the hours don't cover the whole window, and on
    /// rows written before it was recorded.
    public var rawHourlyPeakChance: Double?
    /// The day's high as it was on screen (°C): the blend's daily high after the bias correction and after
    /// it was widened to the corrected hours (`BiasCorrection.apply`). `highs["skyline"]` is the same day
    /// before the correction. Kept to measure the shown value (`DailyShownScore`); nothing learns from it.
    /// Nil on rows written before it was recorded.
    public var shownHighC: Double?
    /// The day's low as it was on screen (°C). See `shownHighC`.
    public var shownLowC: Double?

    public init(loc: String, issued: Date, localDay: Date, timeZoneIdentifier: String,
                highs: [String: Double], lows: [String: Double],
                rawHourlyMaxC: Double? = nil, rawHourlyMinC: Double? = nil,
                highLowRule: Int? = nil,
                chances: [String: Double]? = nil, rawHourlyPeakChance: Double? = nil,
                shownHighC: Double? = nil, shownLowC: Double? = nil) {
        self.loc = loc; self.issued = issued; self.localDay = localDay
        self.timeZoneIdentifier = timeZoneIdentifier; self.highs = highs; self.lows = lows
        self.rawHourlyMaxC = rawHourlyMaxC; self.rawHourlyMinC = rawHourlyMinC
        self.highLowRule = highLowRule
        self.chances = chances; self.rawHourlyPeakChance = rawHourlyPeakChance
        self.shownHighC = shownHighC.flatMap { $0.isFinite ? $0 : nil }
        self.shownLowC = shownLowC.flatMap { $0.isFinite ? $0 : nil }
    }
}

/// How the day-ahead daily high and low that were on screen did against what the station measured.
/// Measurement only: nothing is tuned from it and nothing shown changes.
///
/// The daily offsets are learned from one quantity and applied to another. They are learned from the
/// highest and lowest hour of the uncorrected hourly curve, against the station's on-the-hour readings
/// (`BenchmarkStore.learnTraining`). They are applied to the blend's daily high and low, which the screen
/// shows and which are scored against every reading of the day. Each side below puts the three next to each
/// other on the same days: the shown value, the blend's value before the correction, and the error the
/// offset was learned from.
public struct DailyShownScore: Codable, Hashable, Sendable {
    public struct Side: Codable, Hashable, Sendable {
        /// Days scored: those with a shown value, the blend's value, and a finished day of readings.
        public var n: Int
        /// Mean |shown − observed|, °C.
        public var shownMAE: Double
        /// Mean (shown − observed), °C. Below zero the screen ran cold.
        public var shownBias: Double
        /// The same for the blend's daily value before the correction.
        public var blendMAE: Double
        public var blendBias: Double
        /// Mean of the error the daily offset was learned from on those days (the uncorrected hourly curve's
        /// extreme minus the station's on-the-hour extreme). The offset is right for the shown value only as
        /// far as this agrees with `blendBias`. Nil when none of the days has a training row yet.
        public var learnedBias: Double?
        /// How many of the days that mean covers.
        public var learnedN: Int

        public init(n: Int, shownMAE: Double, shownBias: Double, blendMAE: Double, blendBias: Double,
                    learnedBias: Double? = nil, learnedN: Int = 0) {
            self.n = n; self.shownMAE = shownMAE; self.shownBias = shownBias
            self.blendMAE = blendMAE; self.blendBias = blendBias
            self.learnedBias = learnedBias; self.learnedN = learnedN
        }

        /// How much of the blend's error the correction took off the shown value, °C. Below zero it added some.
        public var gain: Double { blendMAE - shownMAE }
    }

    public var high: Side?
    public var low: Side?

    public init(high: Side? = nil, low: Side? = nil) {
        self.high = high; self.low = low
    }
}

/// Observed daily extremes after a local day has fully ended (≥ 20 distinct hourly slots).
public struct DailyObservedExtremes: Codable, Hashable, Sendable {
    public var loc: String
    public var localDay: Date
    public var timeZoneIdentifier: String
    public var highC: Double
    public var lowC: Double
    public var distinctHours: Int
    public var stationID: String?
    public var source: String
    /// Whether any hour from 6 AM to midnight was wet (`LocalDayAggregator.rainDay`): what the day's rain
    /// chance is checked against. Nil on rows written before this was recorded, until the day's last hours
    /// have settled, and when too many hours had no label to call the day wet or dry.
    public var wetDaytime: Bool?
    /// How many hours of that window had a label. Set once the day has been looked at, wet, dry or neither,
    /// so a day that can't be called is not worked out again on every refresh.
    public var rainLabeledHours: Int?

    public init(loc: String, localDay: Date, timeZoneIdentifier: String, highC: Double, lowC: Double,
                distinctHours: Int, stationID: String? = nil, source: String,
                wetDaytime: Bool? = nil, rainLabeledHours: Int? = nil) {
        self.loc = loc; self.localDay = localDay; self.timeZoneIdentifier = timeZoneIdentifier
        self.highC = highC; self.lowC = lowC; self.distinctHours = distinctHours
        self.stationID = stationID; self.source = source
        self.wetDaytime = wetDaytime; self.rainLabeledHours = rainLabeledHours
    }
}

/// How the daily rain chance issued the evening before did against whether the day turned out wet
/// (any wet hour from 6 AM to midnight local time). One row per way of arriving at a day chance, so the
/// definitions can be compared on real days before one is chosen.
public struct DailyChanceScore: Codable, Hashable, Sendable {
    public enum Series: String, Codable, CaseIterable, Sendable {
        /// Skyline's blended day chance, before it is raised to the wettest hour.
        case skyline
        /// The wettest hour of Skyline's own hourly blend, 6 AM to midnight, before rain calibration.
        case skylineHourlyPeak = "skyline_hourly_peak"
        /// The larger of those two: what the day row shows wherever rain calibration leaves the hours alone.
        case skylineRaised = "skyline_raised"
        /// Open-Meteo Best Match: its wettest hour in the same window, or its daily maximum when the hours
        /// don't reach that far.
        case bestMatch = "best_match"
    }

    public struct Row: Codable, Hashable, Sendable {
        public var series: Series
        /// Mean of (chance/100 − wet)², wet being 1 or 0. Lower is better. Always saying 50% scores 0.25.
        public var brier: Double
        /// Mean forecast chance, in %.
        public var meanChance: Double
        /// Share of the scored days that were wet, in %. A chance that means what it says has a
        /// `meanChance` close to this.
        public var wetShare: Double
        /// Days scored.
        public var n: Int

        public init(series: Series, brier: Double, meanChance: Double, wetShare: Double, n: Int) {
            self.series = series; self.brier = brier; self.meanChance = meanChance
            self.wetShare = wetShare; self.n = n
        }

        /// Like the other comparison rows, fewer than 20 days is too few to show.
        public var isVisible: Bool { n >= 20 }

        /// Brier skill against always forecasting how often it actually rained: 1 is perfect, 0 is no better
        /// than that, below 0 is worse. Nil when every scored day was wet or every one dry.
        public var skill: Double? {
            let share = wetShare / 100
            let reference = share * (1 - share)
            return reference > 0 ? 1 - brier / reference : nil
        }
    }

    public var rows: [Row]

    public init(rows: [Row]) { self.rows = rows }

    public func row(_ series: Series) -> Row? { rows.first { $0.series == series } }
}

/// Cached MET Norway compact forecast (honours Expires / If-Modified-Since).
public struct MetNorwayCacheEntry: Codable, Hashable, Sendable {
    public var loc: String
    public var fetchedAt: Date
    public var lastModified: String?
    public var expires: Date?
    public var body: Data
    public var hourly: [MetNorwayHour]

    public init(loc: String, fetchedAt: Date, lastModified: String?, expires: Date?, body: Data,
                hourly: [MetNorwayHour]) {
        self.loc = loc; self.fetchedAt = fetchedAt; self.lastModified = lastModified
        self.expires = expires; self.body = body; self.hourly = hourly
    }
}

public struct MetNorwayHour: Codable, Hashable, Sendable {
    public var time: Date
    public var temperatureC: Double?
    public var windKmh: Double?
    public var precipMM: Double?
    public var highC: Double?
    public var lowC: Double?

    public init(time: Date, temperatureC: Double? = nil, windKmh: Double? = nil, precipMM: Double? = nil,
                highC: Double? = nil, lowC: Double? = nil) {
        self.time = time; self.temperatureC = temperatureC; self.windKmh = windKmh
        self.precipMM = precipMM; self.highC = highC; self.lowC = lowC
    }
}

/// Like-for-like hourly comparison: one MAE per source on the same set of hours.
public struct PairedHourly: Codable, Hashable, Sendable, Equatable {
    /// Mean absolute error (°C) for each source that shares the hour set.
    public var kinds: [BenchmarkForecastKind: Double]
    /// Shared hour count. Every included source uses this n.
    public var n: Int
    /// Real span of the shared hours, in days, rounded up (minimum 1).
    /// An empty result keeps `BenchmarkStore.retentionDays`.
    public var windowDays: Double

    public init(kinds: [BenchmarkForecastKind: Double], n: Int, windowDays: Double) {
        self.kinds = kinds; self.n = n; self.windowDays = windowDays
    }
}

/// Summary row for the Accuracy "Skyline vs other forecasts" section (cached; view reads only this).
public struct BenchmarkSummary: Codable, Hashable, Sendable, Equatable {
    public struct Row: Codable, Hashable, Sendable, Equatable {
        public var kind: BenchmarkForecastKind
        public var tempMAE: Double?
        public var highMAE: Double?
        public var lowMAE: Double?
        public var n: Int
        public var dailyN: Int

        public init(kind: BenchmarkForecastKind, tempMAE: Double? = nil, highMAE: Double? = nil,
                    lowMAE: Double? = nil, n: Int = 0, dailyN: Int = 0) {
            self.kind = kind; self.tempMAE = tempMAE; self.highMAE = highMAE; self.lowMAE = lowMAE
            self.n = n; self.dailyN = dailyN
        }

        /// Rows with fewer than 20 samples stay hidden in the UI.
        public var isVisible: Bool { max(n, dailyN) >= 20 }
    }

    public var rows: [Row]
    public var stationID: String?
    public var stationName: String?
    public var stationDistanceKm: Double?
    public var metNorwayAttribution: String
    /// Shared-hour comparison for the hourly box. Nil on summaries saved before H3.
    public var pairedHourly: PairedHourly?
    /// How the day-ahead daily rain chance did. Nil until a day with a recorded chance has been checked, and
    /// on summaries saved before the chance was recorded.
    public var dailyChance: DailyChanceScore?
    /// How the daily high and low that were on screen did. Nil until a day with a recorded shown value has
    /// been checked, and on summaries saved before it was recorded.
    public var dailyShown: DailyShownScore?

    public init(rows: [Row], stationID: String? = nil, stationName: String? = nil,
                stationDistanceKm: Double? = nil,
                metNorwayAttribution: String = "Data: MET Norway, CC BY 4.0",
                pairedHourly: PairedHourly? = nil, dailyChance: DailyChanceScore? = nil,
                dailyShown: DailyShownScore? = nil) {
        self.rows = rows; self.stationID = stationID; self.stationName = stationName
        self.stationDistanceKm = stationDistanceKm; self.metNorwayAttribution = metNorwayAttribution
        self.pairedHourly = pairedHourly; self.dailyChance = dailyChance
        self.dailyShown = dailyShown
    }
}

extension ForecastRecord {
    /// One model, one score: Open-Meteo's `best_match`, `gfs_seamless` and `gfs_hrrr` often carry the very
    /// same NOAA numbers, and scoring each copy as its own source would triple-count one model in the
    /// accuracy tracker and the learned weights. For each variable, a NOAA-family value equal to that of a
    /// higher-weighted family member is dropped (the blender collapses them the same way). HRRR's
    /// "probability" (really the GFS-family one) and RRFS's unfilled probability column are never scored.
    /// RRFS itself is not in the family: its temperature, wind, and precipitation amount are its own forecast.
    /// Applied when recording and when scoring, so history saved before this rule is scored the same way.
    /// - Parameter dropDuplicates: false keeps every member's values (only those two probabilities are
    ///   removed). Used when storing records and for learning weights: dropping a member whenever it equals
    ///   a higher-weighted one scores it only on the hours it disagrees, which biases its learned weight.
    public func dedupingNOAAFamily(dropDuplicates: Bool = true) -> ForecastRecord {
        let lead = leadHours
        let family: [ForecastModel] = [.hrrr, .bestMatch, .gfs]
        var out = self
        if var h = out.f[VerificationSource.hrrr.rawValue] {
            h.pop = nil
            out.f[VerificationSource.hrrr.rawValue] = h.isEmpty ? nil : h
        }
        if var r = out.f[VerificationSource.rrfs.rawValue] {
            r.pop = nil
            out.f[VerificationSource.rrfs.rawValue] = r.isEmpty ? nil : r
        }
        guard dropDuplicates else { return out }
        func dedupe(_ path: WritableKeyPath<SourceValues, Double?>, variable: String) {
            let ranked = family.enumerated().sorted { a, b in
                let wa = ForecastBlender.weight(.model(a.element), variable: variable, leadHours: lead)
                let wb = ForecastBlender.weight(.model(b.element), variable: variable, leadHours: lead)
                return wa == wb ? a.offset < b.offset : wa > wb
            }.map(\.element)
            var seen: Set<Double> = []
            for m in ranked {
                let key = VerificationSource(m).rawValue
                guard var v = out.f[key], let value = v[keyPath: path] else { continue }
                if seen.contains(value) {
                    v[keyPath: path] = nil
                    out.f[key] = v.isEmpty ? nil : v
                } else {
                    seen.insert(value)
                }
            }
        }
        dedupe(\.t, variable: "temperature_2m")
        dedupe(\.pop, variable: "precipitation_probability")
        dedupe(\.p, variable: "precipitation")
        dedupe(\.w, variable: "wind_speed_10m")
        return out
    }
}
