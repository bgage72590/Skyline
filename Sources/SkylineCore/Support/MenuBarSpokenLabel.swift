import Foundation

/// What the menu-bar item says to VoiceOver and in its tooltip (audit item 13).
///
/// The item draws its temperature into an image, so the only words macOS had for it were the ones set by hand,
/// and those were the app's name: VoiceOver read "Skyline" over an item showing 42° and a tornado warning.
public enum MenuBarSpokenLabel {
    public static let appName = "Skyline"

    /// "Skyline — 42°F in New York, Partly Cloudy. Tornado Warning in effect."
    /// - Parameters:
    ///   - temperature: as the item shows it, with its unit ("42°F"). Nil before the first forecast.
    ///   - alert: the event name of the most severe warning in force.
    ///   - isStale: the item is drawn dimmed, because the forecast is old or couldn't be refreshed.
    public static func text(temperature: String?, city: String?, condition: String? = nil, alert: String? = nil,
                            isStale: Bool = false) -> String {
        func clean(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let temperature = clean(temperature) else { return appName }
        var text = "\(appName) — \(temperature)"
        if let city = clean(city) { text += " in \(city)" }
        if let condition = clean(condition) { text += ", \(condition)" }
        text += "."
        if let alert = clean(alert) { text += " \(alert) in effect." }
        if isStale { text += " Not updated recently." }
        return text
    }

    /// The same, from the report the item is drawn from.
    public static func text(report: WeatherReport?, city: String?, units: DisplayUnits, isStale: Bool,
                            now: Date = Date()) -> String {
        guard let report else { return appName }
        return text(temperature: units.temperatureString(report.current.temperature, withUnit: true), city: city,
                    condition: report.current.condition.description, alert: topAlert(report, now: now), isStale: isStale)
    }

    /// Severe and Extreme warnings also put a visible mark beside the menu-bar temperature.
    public static func showsWarningMark(report: WeatherReport, now: Date = Date()) -> Bool {
        report.activeAlerts(at: now).contains { $0.severity >= .severe && !$0.isCancellation }
    }

    /// The most severe warning still in force, Moderate and up: the one the widget names too.
    public static func topAlert(_ report: WeatherReport, now: Date) -> String? {
        report.activeAlerts(at: now).filter { $0.severity >= .moderate }
            .max { $0.severity < $1.severity }?.event
    }
}
