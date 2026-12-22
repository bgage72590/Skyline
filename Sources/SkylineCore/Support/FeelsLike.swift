import Foundation

/// What the air feels like, for the backup sources, which only give the temperature. Reusing the temperature hid the
/// danger: 95°F on a humid day feels like 110°F.
///
/// The National Weather Service's own formulas: https://www.wpc.ncep.noaa.gov/html/heatindex_equation.shtml and
/// https://www.weather.gov/safety/cold-wind-chill-chart
public enum FeelsLike {
    /// In °C. `humidity` is a percentage, and nil or 0 means it isn't known.
    public static func celsius(_ temperature: Double, humidity: Double?, windKmh: Double?) -> Double {
        let t = temperature * 1.8 + 32
        if t <= 50, let mph = windKmh.map({ $0 / 1.609344 }), mph > 3 {
            let w = pow(mph, 0.16)
            return (min(t, 35.74 + 0.6215 * t - 35.75 * w + 0.4275 * t * w) - 32) / 1.8
        }
        guard t >= 75, let rh = humidity.map({ min($0, 100) }), rh > 0 else { return temperature }
        let simple = (0.5 * (t + 61 + (t - 68) * 1.2 + rh * 0.094) + t) / 2
        guard simple >= 80 else { return temperature }
        var index = -42.379 + 2.04901523 * t + 10.14333127 * rh - 0.22475541 * t * rh - 0.00683783 * t * t - 0.05481717 * rh * rh
        index += 0.00122874 * t * t * rh + 0.00085282 * t * rh * rh - 0.00000199 * t * t * rh * rh
        if rh < 13, t <= 112 { index -= (13 - rh) / 4 * ((17 - abs(t - 95)) / 17).squareRoot() }
        if rh > 85, t <= 87 { index += (rh - 85) / 10 * (87 - t) / 5 }
        return (index - 32) / 1.8
    }
}
