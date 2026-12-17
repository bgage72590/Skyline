import Foundation

/// Pulls a near-zero blended rain amount up when the displayed rain chance is already high,
/// so the amount and the chance describe the same hour. The lift is a light amount: it crosses
/// the 0.01 inch (0.254 mm) hit line without turning a likely shower into a washout.
public enum RainAmountAgreement {
    /// Calibrated (or raw) chance, in percent, before an empty amount is raised.
    public static let minChance = 45.0
    /// Amounts at or above this (mm) are a real trace and are left alone. Only an empty
    /// blend (under 0.05 mm) is raised, so a light 0.2 mm hour is not pushed across the
    /// 0.254 mm hit line and turned into a false alarm.
    public static let nearZeroMM = 0.05
    /// Hit / false-alarm threshold the backtest and the diagnosis use (0.01 inch).
    public static let hitMM = 0.254
    /// Floor of a raised amount (mm). Above `hitMM`, still light rain.
    public static let floorMM = 0.40
    /// Cap of a raised amount (mm). A sure chance stays a light hour, not a flood.
    public static let capMM = 1.0

    /// `nil` chance or a chance under `minChance` returns `amount` unchanged.
    /// A missing amount is treated as zero when the chance is high enough to lift.
    public static func adjusted(amount: Double?, chancePercent: Double?) -> Double? {
        guard let chancePercent, chancePercent.isFinite, chancePercent >= minChance else { return amount }
        let current = amount ?? 0
        guard current.isFinite, current < hitMM, current < nearZeroMM else { return amount }
        let span = min(1, max(0, (chancePercent - minChance) / 55))
        let lifted = min(capMM, floorMM + span * (capMM - floorMM))
        return max(current, lifted)
    }

    public static func apply(hourly: inout [HourlyForecast]) {
        for i in hourly.indices {
            guard let next = adjusted(amount: hourly[i].precipitation,
                                     chancePercent: hourly[i].precipitationProbability) else { continue }
            hourly[i].precipitation = next
        }
    }
}
