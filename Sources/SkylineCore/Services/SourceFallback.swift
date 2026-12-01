import Foundation

/// Launch-arg kill switch for the Open-Meteo source fallback. Absent, or any value other than
/// `NO` / `0` / `false` (case-insensitive), leaves the fallback on. Never written to preferences.
public enum SourceFallbackSwitch {
    public static let argument = "-SkylineSourceFallback"
    public static let simulateArgument = "-SkylineSimulateOMDown"

    public static func isEnabled(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard let raw = value(after: argument, arguments: arguments) else { return true }
        switch raw.lowercased() {
        case "no", "0", "false": return false
        default: return true
        }
    }

    /// `-SkylineSimulateOMDown YES` only. Launch arguments, never a stored preference.
    public static func simulateDown(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard let raw = value(after: simulateArgument, arguments: arguments) else { return false }
        switch raw.lowercased() {
        case "yes", "1", "true": return true
        default: return false
        }
    }

    private static func value(after flag: String, arguments: [String]) -> String? {
        guard let i = arguments.lastIndex(of: flag), arguments.indices.contains(i + 1) else { return nil }
        let raw = arguments[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }
}

/// Subtle source-down lines. Not quota copy and not the offline / saved-data banners.
public enum SourceFallbackCopy {
    public static let showingNWSPrefix = "Open-Meteo unavailable · showing NWS · last updated "
    public static let showingMETPrefix = "Open-Meteo unavailable · showing MET Norway · last updated "
    public static let unavailablePrefix = "Open-Meteo unavailable · last updated "
    public static let busyPrefix = "Open-Meteo unavailable · busy, retrying at "
    public static let modelsUnavailable = "Models unavailable while Open-Meteo is down"

    public static func showingNWS(updated: Date, timeZone: TimeZone, locale: Locale) -> String {
        showingNWSPrefix + UserFacingError.clockTime(updated, timeZone: timeZone, locale: locale)
    }

    public static func showingMET(updated: Date, timeZone: TimeZone, locale: Locale) -> String {
        showingMETPrefix + UserFacingError.clockTime(updated, timeZone: timeZone, locale: locale)
    }

    public static func unavailable(updated: Date, timeZone: TimeZone, locale: Locale) -> String {
        unavailablePrefix + UserFacingError.clockTime(updated, timeZone: timeZone, locale: locale)
    }

    /// Same clock rounding as `UserFacingError.busyLine` (retry slack, minute rounded up).
    public static func busy(until: Date, timeZone: TimeZone, locale: Locale) -> String {
        let shown = until.addingTimeInterval(UserFacingError.retrySlack)
        return busyPrefix + UserFacingError.clockTime(shown, timeZone: timeZone, locale: locale, roundUp: true)
    }
}

/// Which banner a finished report should get. A 503 `.nwsOnly` report is not the daily-limit path.
public enum SourceFallbackRoute {
    public struct Decision: Equatable, Sendable {
        public var quotaBanner: Bool
        public var liveSourceFallback: Bool
        public var savedData: Bool

        public init(quotaBanner: Bool, liveSourceFallback: Bool, savedData: Bool) {
            self.quotaBanner = quotaBanner
            self.liveSourceFallback = liveSourceFallback
            self.savedData = savedData
        }
    }

    public static func decide(degraded: Bool, isOfflineFallback: Bool, fallbackCause: FallbackCause?,
                              dailyLimitUntil: Date?) -> Decision {
        let quota = dailyLimitUntil != nil || fallbackCause == .dailyLimit
        if quota {
            return Decision(quotaBanner: true, liveSourceFallback: false, savedData: false)
        }
        if degraded && !isOfflineFallback {
            return Decision(quotaBanner: false, liveSourceFallback: true, savedData: false)
        }
        if isOfflineFallback {
            return Decision(quotaBanner: false, liveSourceFallback: false, savedData: true)
        }
        return Decision(quotaBanner: false, liveSourceFallback: false, savedData: false)
    }

    /// A live NWS/MET stand-in, or a host still in backoff, must not sit behind the 10-minute store guard.
    public static func bypassesStoreGuard(degraded: Bool, hostBackoff: Bool) -> Bool {
        degraded || hostBackoff
    }
}

/// Per-source times for the detail footer. The shown source's clock is not `min()` of the inputs.
public enum SourceLabels {
    public static let openMeteoAttribution = "Weather data by Open-Meteo.com (CC BY 4.0)"
    public static let nwsAttribution = "Official forecast: National Weather Service"

    public static func headline(_ report: WeatherReport) -> String {
        switch report.forecastMode {
        case .nwsOnly:
            return "Forecast from the National Weather Service"
        case .metNorwayOnly:
            return "Forecast from MET Norway"
        default:
            return "Blended forecast from " + report.sources.joined(separator: ", ")
        }
    }

    public static func perSourceLine(_ report: WeatherReport, timeZone: TimeZone, locale: Locale) -> String {
        var parts: [String] = []
        func clock(_ date: Date) -> String {
            UserFacingError.clockTime(date, timeZone: timeZone, locale: locale)
        }
        if report.forecastMode == .nwsOnly {
            parts.append("NWS \(clock(report.nwsAsOf ?? report.dataAsOf))")
        }
        if report.forecastMode == .metNorwayOnly {
            parts.append("MET Norway \(clock(report.metAsOf ?? report.dataAsOf))")
        }
        if let om = report.forecastAsOf {
            let unavailable = report.openMeteoDegraded == true ? " (unavailable)" : ""
            parts.append("Open-Meteo \(clock(om))\(unavailable)")
        }
        return parts.joined(separator: " · ")
    }

    public static func attribution(_ report: WeatherReport) -> String {
        switch report.forecastMode {
        case .metNorwayOnly:
            return METNorwayClient.attribution
        case .nwsOnly:
            return nwsAttribution
        default:
            return openMeteoAttribution
        }
    }
}
