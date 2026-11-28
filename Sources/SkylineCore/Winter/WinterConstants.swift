import Foundation

/// Winter Stage 1 + 2 constants, switches, and the QA gate argument.
///
/// Kuchera-style SLR uses the max of the 850/700/500 hPa temperatures (surface layer excluded).
/// That is a documented variant of column-max Kuchera, not the surface-inclusive form.
/// Code Review sensitivity (lower 48, lead 0): the 850/700/500 mix is MAE 0.832, bias −0.08,
/// storm MAE 0.922, capture of ≥3 in days 93%, false-alarm rate ≥3 in 29%. Including 2 m T in the
/// column max moves that to MAE 0.848, bias −0.34, storm MAE 0.936, capture 83%, FAR ≥3 in 12%.
/// The shown total stays on 850/700/500 (D1). `kucheraSfc` is recorded only on the scorecard.
public enum WinterConstants {
    /// Open-Meteo `snowfall` cm per mm of liquid (fixed 7:1). Liquid mm = snowfall cm / this.
    public static let cmSnowPerMmLiquid = 0.7
    /// SLR floor. Golden-pinned; [5, 25] is the shipped clamp (D2).
    public static let slrMin = 5.0
    /// SLR ceiling.
    public static let slrMax = 25.0
    /// Kuchera slope on the cold side of the pivot (K ≤ 271.16).
    public static let kucheraColdSlope = 1.0
    /// Kuchera slope on the warm side of the pivot (K > 271.16).
    public static let kucheraWarmSlope = 2.0
    /// Pivot temperature, kelvin (−2 °C). SLR is 12 at the pivot.
    public static let kucheraPivotK = 271.16
    /// Share of the hour given to NBM when NBM snowfall is present. The rest is Kuchera.
    public static let nbmShare = 0.5
    /// A local day needs this many valid hours or the new total stays nil (legacy kept).
    public static let minValidHoursPerDay = 20
    /// When no model has T850+T700+T500, Tmax = blended 2 m temperature minus this (°C).
    public static let profileFallbackOffsetC = 3.0
    /// Gate: some model hour at or below this (°C) can open winter totals.
    public static let gateMaxTempC = 4.0
    /// Gate: precipitation above this (mm) counts as wet. Same threshold as the blender's type split.
    public static let gatePrecipMm = 0.05
    /// Observed snow at or below this (inches) is a trace and scores as 0. IEM's 0.0001 marker is kept on disk.
    public static let traceInches = 0.05
    /// Request C and the new totals cover this many local days (indices 0..<windowDays).
    public static let windowDays = 5
    /// Fresh request-C cache (seconds). Matches `WeatherService.TTL.winterRequestC`.
    public static let cacheTTL: TimeInterval = 1800
    /// Oldest request C that may still fill a total when a live one isn't ready (seconds).
    public static let staleMax: TimeInterval = 10800
    /// Background request C gives up waiting after this. The forecast path never waits on it (A1).
    public static let requestCTimeout: TimeInterval = 8
    /// NWS grid is asked at most this often per location key.
    public static let gridInterval: TimeInterval = 3600
    /// IEM and AWC are asked at most this often per location key, and only while a past day still lacks a final observation.
    public static let observationInterval: TimeInterval = 3600
    /// A failed grid lookup (404 / outside coverage) is not retried for a day.
    public static let gridNegativeTTL: TimeInterval = 86400
    /// Last good grid kept this long after an error.
    public static let gridStaleMax: TimeInterval = 6 * 3600
    /// A local day gets an NWS snow/ice/qpf value only when the series covers at least this many hours (A10).
    public static let gridMinCoveredHours = 20.0
    /// Scorecard files are rewritten at most this often.
    public static let scorecardInterval: TimeInterval = 6 * 3600
    /// Daily issuance rows and observed-daily rows are kept this many days.
    public static let dailyRetentionDays = 400.0
    /// Hourly type rows are kept this many days.
    public static let hourlyRetentionDays = 120.0
    /// `winter-daily.jsonl` cap. Oldest rows drop first (A14).
    public static let dailyCapBytes = 4 * 1024 * 1024
    /// `winter-hourly.jsonl` cap.
    public static let hourlyCapBytes = 3 * 1024 * 1024
    /// `winter-obs-daily.jsonl` and `winter-obs-hourly.jsonl` share this cap.
    public static let obsCapBytes = 1 * 1024 * 1024
    /// IEM / AWC / NWS grid calls from the collector.
    public static let observationTimeout: TimeInterval = 15

    public static let totalsKey = "SkylineWinterTotals"
    public static let measurementKey = "SkylineWinterMeasurement"
    /// Launch argument only. Never written to defaults. Present and YES forces the gate open for QA (A7).
    public static let gateOverrideArgument = "-SkylineWinterGateOverride"

    public static func totalsEnabled(defaults: UserDefaults = .standard) -> Bool {
        DefaultsFlag.value(defaults, totalsKey, default: true)
    }

    public static func measurementEnabled(defaults: UserDefaults = .standard) -> Bool {
        DefaultsFlag.value(defaults, measurementKey, default: true)
    }

    /// Stage 1 runs only when the winter measurement switch and `SkylineAccuracyMeasurement` are both on.
    /// Stage 2 totals do not consult this (A12).
    public static func scorecardEnabled(defaults: UserDefaults = .standard) -> Bool {
        measurementEnabled(defaults: defaults) && AccuracyMeasurement.isEnabled(defaults: defaults)
    }

    public static func gateOverride(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard let i = arguments.lastIndex(of: gateOverrideArgument), arguments.indices.contains(i + 1) else { return false }
        switch arguments[i + 1].trimmingCharacters(in: .whitespaces).lowercased() {
        case "yes", "true", "1", "on": return true
        default: return false
        }
    }
}

/// UserDefaults is not Sendable. Winter reads two switches through this box and never writes
/// `savedLocations.v1` or any other existing key.
public final class WinterSettings: @unchecked Sendable {
    public let defaults: UserDefaults
    public let arguments: [String]
    public let factory: WinterCalendarFactory

    public init(defaults: UserDefaults = .standard,
                arguments: [String] = ProcessInfo.processInfo.arguments,
                factory: WinterCalendarFactory = WinterCalendarFactory()) {
        self.defaults = defaults
        self.arguments = arguments
        self.factory = factory
    }

    public var totalsEnabled: Bool { WinterConstants.totalsEnabled(defaults: defaults) }
    public var scorecardEnabled: Bool { WinterConstants.scorecardEnabled(defaults: defaults) }
    public var gateOverride: Bool { WinterConstants.gateOverride(arguments: arguments) }
}
