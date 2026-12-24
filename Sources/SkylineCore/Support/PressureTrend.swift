import Foundation

/// Which way the pressure is heading over the next 3 hours. The main window's gauge draws it as an arrow and the
/// dropdown's tile says it in a word, both from the same two numbers.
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

    /// hPa change over the next 3 hours (positive = rising): from the hour just reached to the one 3 hours on.
    /// Nil with fewer than two hours of pressure to compare.
    public static func change(_ report: WeatherReport, now: Date) -> Double? {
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
