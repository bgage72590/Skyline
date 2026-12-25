import Foundation

/// Pulls a near-zero blended rain amount up when the displayed rain chance is already high,
/// so the amount and the chance describe the same hour. The lift is a light amount: it crosses
/// the 0.01 inch (0.254 mm) hit line without turning a likely shower into a washout.
///
/// A city's own record can switch the lift off for a lead (`tallies`, `suppressedLeads`). The lift
/// was first kept on everywhere because the hours it raised were "wet" 43% of the time. That label
/// also counts drizzle and snow a gauge doesn't register: the same hours measured rain 19% of the
/// time, 5% in Los Angeles and 13% past two days. An amount is a claim about the gauge, so the
/// gauge decides.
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
    /// Past high-chance, near-zero hours required before a lead can be suppressed.
    public static let minSamples = 20
    /// A lead stops lifting when fewer than this fraction of those past hours measured rain.
    /// Under a quarter, the lift writes rain onto three dry gauges for every one it gets right.
    public static let minMeasuredRate = 0.25

    /// The hours the lift would have raised at one lead, and how many of them measured rain.
    public struct Tally: Codable, Equatable, Sendable {
        public var n: Int
        public var measured: Int

        public init(n: Int = 0, measured: Int = 0) {
            self.n = n
            self.measured = measured
        }
    }

    /// Whether the gauge measured rain in the hour: `hitMM` or more. An hour the station reported on
    /// with no amount measured none. Nil when the station said nothing about rain either way.
    public static func measured(_ observed: ObservedHour) -> Bool? {
        if let amount = observed.p { return amount >= hitMM }
        return observed.wet == nil ? nil : false
    }

    /// True for an hour the lift raises: a chance at or over `minChance` beside an empty amount.
    /// A missing amount counts as empty.
    public static func isCandidate(amount: Double?, chancePercent: Double?) -> Bool {
        guard let chancePercent, chancePercent.isFinite, chancePercent >= minChance else { return false }
        let current = amount ?? 0
        return current.isFinite && current < hitMM && current < nearZeroMM
    }

    /// A city's past candidate hours by lead, from its checked forecasts: the blend's chance and amount as
    /// they were stored, against what the gauge then measured. Hours with no word on rain are left out.
    ///
    /// The stored chance is the blend's own, and the lift goes by the chance the row shows. Where a city's
    /// chance is calibrated, pass the curve in force: each stored chance is taken through it first, so the
    /// hours counted are the ones the lift raises today. In a city whose chances are raised (Fairbanks),
    /// few stored chances reach `minChance` and most of the lifted hours would otherwise go uncounted.
    public static func tallies(_ records: [VerifiedRecord], calibration: PopCurve? = nil) -> [LeadBucket: Tally] {
        var out: [LeadBucket: Tally] = [:]
        for rec in records {
            guard let blend = rec.r.values(.blend), let measured = measured(rec.o) else { continue }
            var chance = blend.pop
            if let calibration, let stored = chance, stored.isFinite {
                chance = PopCalibration.apply(stored, curve: calibration, leadHours: rec.r.leadHours)
            }
            guard isCandidate(amount: blend.p, chancePercent: chance) else { continue }
            var tally = out[rec.r.bucket] ?? Tally()
            tally.n += 1
            if measured { tally.measured += 1 }
            out[rec.r.bucket] = tally
        }
        return out
    }

    /// True when this city and lead has enough past candidate hours and few of them measured rain.
    /// A thin history returns false, so the lift stays on until the record says otherwise.
    public static func suppressed(samples: Int, measured: Int) -> Bool {
        guard samples >= minSamples, samples > 0 else { return false }
        return Double(measured) / Double(samples) < minMeasuredRate
    }

    /// The leads whose amounts are left alone.
    public static func suppressedLeads(_ tallies: [LeadBucket: Tally]) -> Set<LeadBucket> {
        Set(tallies.filter { suppressed(samples: $0.value.n, measured: $0.value.measured) }.keys)
    }

    /// `nil` chance or a chance under `minChance` returns `amount` unchanged.
    /// A missing amount is treated as zero when the chance is high enough to lift.
    public static func adjusted(amount: Double?, chancePercent: Double?) -> Double? {
        guard let chancePercent, isCandidate(amount: amount, chancePercent: chancePercent) else { return amount }
        let current = amount ?? 0
        let span = min(1, max(0, (chancePercent - minChance) / 55))
        let lifted = min(capMM, floorMM + span * (capMM - floorMM))
        return max(current, lifted)
    }

    /// `suppress` is the set of lead buckets whose past high-chance empty hours rarely measured rain.
    /// Pass `issued` so each hour's lead can be tested. An empty set lifts every eligible hour.
    public static func apply(hourly: inout [HourlyForecast], issued: Date? = nil,
                             suppress: Set<LeadBucket> = []) {
        for i in hourly.indices {
            if let issued, !suppress.isEmpty {
                let lead = hourly[i].time.timeIntervalSince(issued) / 3600
                if lead >= 0, suppress.contains(LeadBucket(leadHours: lead)) { continue }
            }
            guard let next = adjusted(amount: hourly[i].precipitation,
                                     chancePercent: hourly[i].precipitationProbability) else { continue }
            hourly[i].precipitation = next
        }
    }
}
