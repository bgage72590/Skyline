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
    /// Background request C gives up waiting after this. The forecast path waits `firstLookWait` at most (A1).
    public static let requestCTimeout: TimeInterval = 8
    /// How long a forecast with no snow or ice in hand waits for request C and the NWS grid together.
    public static let firstLookWait: TimeInterval = 2.5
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

    // MARK: Display tuning (not backtest evidence)

    /// `UserDefaults` bool, default on. Also readable as `-SkylineWinterDisplay NO`.
    public static let displayKey = "SkylineWinterDisplay"
    public static let displayArgument = "-SkylineWinterDisplay"
    /// Argument-only layout overlay. Never written to preferences.
    public static let displayQAArgument = "-SkylineWinterDisplayQA"

    /// A storm is at least this many local days with shown snow.
    public static let stormMinDays = 2
    /// Smallest shown storm, centimetres. 5 cm is about 2 in; the comparison stays in centimetres.
    public static let stormMinTotalCm = 5.0
    /// A day counts toward the run at or above this shown snowfall.
    public static let stormDayMinCm = 0.5
    /// Spread below the larger of 1 in and this share of the point prints "about".
    public static let rangeMinSpreadIn = 1.0
    public static let rangeMinSpreadShare = 0.25
    /// Ice is shown from this amount. Below it is treated as unknown, not zero.
    public static let iceMinMm = 0.25
    /// A stand-alone ice line starts here when there is no snow storm.
    public static let iceStormMinMm = 2.5
    /// A day kind counts when the winning type has this many wet hours, or the share below.
    public static let typeMinWetHours = 2
    public static let typeMinWetShare = 0.20
    /// Display overlay is fresh at or under this age. The scorecard may still reuse a grid for 6 h.
    public static let overlayMaxAge: TimeInterval = 10800
    /// Hour-ending kinds kept on the overlay, from the first hour after the fetch.
    public static let overlayKindHours = 144
    public static let maxCaptionChars = 12
    public static let maxStormLineChars = 44
    public static let maxWidgetStormChars = 30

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
        argumentIsYes(gateOverrideArgument, arguments: arguments)
    }

    /// Default on. A launch argument wins over the defaults value so a one-shot `NO` does not persist.
    public static func displayEnabled(defaults: UserDefaults = .standard,
                                      arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        if let flag = argumentFlag(displayArgument, arguments: arguments) { return flag }
        return DefaultsFlag.value(defaults, displayKey, default: true)
    }

    public static func displayQA(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        argumentIsYes(displayQAArgument, arguments: arguments)
    }

    private static func argumentIsYes(_ name: String, arguments: [String]) -> Bool {
        argumentFlag(name, arguments: arguments) == true
    }

    private static func argumentFlag(_ name: String, arguments: [String]) -> Bool? {
        guard let i = arguments.lastIndex(of: name), arguments.indices.contains(i + 1) else { return nil }
        switch arguments[i + 1].trimmingCharacters(in: .whitespaces).lowercased() {
        case "yes", "true", "1", "on": return true
        case "no", "false", "0", "off": return false
        default: return nil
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

    /// Storm chip, mixed-day captions, and ice. Default on. Off means exactly the pre-display report.
    public var displayEnabled: Bool {
        WinterConstants.displayEnabled(defaults: defaults, arguments: arguments)
    }

    /// Argument-only synthetic storm for layout. Never stored.
    public var displayQA: Bool { WinterConstants.displayQA(arguments: arguments) }
}
