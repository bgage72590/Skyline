import Foundation

/// Which way the pressure is heading: measured over the last 3 hours when the station's readings allow, else
/// forecast over the next 3. The main window's gauge draws it as an arrow and the dropdown's tile says it in a
/// word, both from the same number.
public enum PressureTrend: String, Equatable, Sendable, CaseIterable {
    case rising = "Rising"
    case steady = "Steady"
    case falling = "Falling"

    /// SF Symbol for the main window's pressure gauge.
    public var symbol: String {
        switch self {
        case .rising: return "arrow.up"
        case .steady: return "equal"
        case .falling: return "arrow.down"
        }
    }

    /// hPa over 3 hours before the pressure counts as rising or falling.
    public static let threshold = 0.5

    /// hPa change over 3 hours (positive = rising).
    ///
    /// What the city's station measured over the last 3 hours, when the report holds that and it is young
    /// enough to show (`observedChange`). Otherwise the forecast's own change over the next 3: from the hour
    /// just reached to the one 3 hours on. Nil with neither.
    public static func change(_ report: WeatherReport, now: Date) -> Double? {
        observedChange(report, now: now) ?? forecastChange(report, now: now)
    }

    /// The station's measured 3-hour change, while its newest reading is no older than the display anchor
    /// allows. Nil when the station had no pair of readings three hours apart.
    public static func observedChange(_ report: WeatherReport, now: Date) -> Double? {
        guard let observed = report.observedNow, let change = observed.pressureChange3h, change.isFinite,
              now.timeIntervalSince(observed.observedAt) <= ObservedConditions.maxReadingAge,
              observed.observedAt <= now.addingTimeInterval(ObservationAnchor.maxFutureSkew) else { return nil }
        return change
    }

    /// The forecast's change over the next 3 hours. Nil with fewer than two hours of pressure to compare.
    public static func forecastChange(_ report: WeatherReport, now: Date) -> Double? {
        let hours = report.upcomingHours(from: now, count: 4).compactMap(\.pressure)
        guard let first = hours.first, let last = hours.last, hours.count > 1 else { return nil }
        return last - first
    }

    /// Nil when there is no change to go by.
    public init?(change: Double?) {
        guard let change else { return nil }
        self = abs(change) < Self.threshold ? .steady : (change > 0 ? .rising : .falling)
    }

    public static func next(_ report: WeatherReport, now: Date) -> PressureTrend? {
        PressureTrend(change: change(report, now: now))
    }
}
