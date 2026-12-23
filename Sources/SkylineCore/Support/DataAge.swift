import Foundation

/// Wording for how old the shown weather data is ("Updated 5 min ago").
public enum DataAge {
    /// "just now" (< 1 min), "5 min ago", "2 h ago", "3 d ago".
    public static func relative(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) h ago" }
        return "\(Int(s / 86400)) d ago"
    }

    public static func updatedText(_ report: WeatherReport, now: Date = Date()) -> String {
        "Updated " + relative(report.freshnessAge(at: now))
    }

    /// Data older than this is treated as stale (dimmed, flagged), given the minutes between two refreshes and
    /// how old a forecast a refresh may keep (`reuse`). On schedule a forecast gets as old as the two
    /// together; 5 min more cover the timer's tolerance and the download. Never under 30 min.
    ///
    /// Pass the gap the refresh loop really keeps (`RefreshPlanner.loopMinutes`), not the setting: with the
    /// window closed the loop slows to twice the setting, and judged by the setting the menu bar icon faded
    /// at the end of every cycle (30 min allowed, 30 min and a bit between refreshes).
    public static func staleAfter(refreshMinutes: Int, reuse: TimeInterval = WeatherService.TTL.forecast) -> TimeInterval {
        max(30 * 60, Double(refreshMinutes) * 60 + reuse + 5 * 60)
    }

    /// Fresh-cadence cities keep `staleAfter(refreshMinutes:)`. Background cities use background TTL + 15 min
    /// so a row isn't dimmed at 30 min while its OM pair is still within `TTL.background`.
    public static func staleAfter(refreshMinutes: Int, role: RefreshPlanner.Role) -> TimeInterval {
        switch role {
        case .freshCadence: return staleAfter(refreshMinutes: refreshMinutes)
        case .background: return WeatherService.TTL.effectiveBackground() + 15 * 60
        }
    }

    /// Older than this, even data already on screen is withdrawn (the forecast offline-cache cap).
    public static let maxDisplayAge: TimeInterval = WeatherService.MaxStale.forecast
}
