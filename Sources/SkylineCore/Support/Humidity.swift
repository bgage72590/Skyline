import Foundation

/// Relative humidity from a temperature and a dew point, so the three numbers a tile prints agree.
///
/// The blend averages temperature, dew point and humidity each on their own. That is close enough until a
/// later step moves the temperature alone (the bias correction, the observation anchor): 3 °C at a fixed dew
/// point is some 15 points of humidity. After such a step the humidity is worked out again for the temperature
/// shown, with the dew point held (`reconcile`).
public enum Humidity {
    /// Magnus coefficients over water (Alduchov and Eskridge 1996), good to about 0.4% between −40 and 50 °C.
    static let a = 17.625
    static let b = 243.04

    /// Saturation vapour pressure (hPa) at `temperatureC`.
    static func saturationPressure(_ temperatureC: Double) -> Double {
        6.1094 * exp(a * temperatureC / (b + temperatureC))
    }

    /// Relative humidity (%), 0 to 100. Nil when either input is not a number or is outside the formula's
    /// range. A dew point above the temperature reads as saturated.
    public static func relative(temperatureC: Double, dewPointC: Double) -> Double? {
        guard temperatureC.isFinite, dewPointC.isFinite,
              (-80...60).contains(temperatureC), (-100...60).contains(dewPointC) else { return nil }
        let ratio = saturationPressure(min(dewPointC, temperatureC)) / saturationPressure(temperatureC)
        guard ratio.isFinite else { return nil }
        return min(100, max(0, ratio * 100))
    }

    /// The humidity after the temperature moved from `from` to `to` with the moisture in the air unchanged:
    /// the same vapour pressure against a new saturation pressure. Held to 0...100. Nil when a number is
    /// missing or outside the formula's range.
    public static func rescaled(_ humidity: Double, from: Double, to: Double) -> Double? {
        guard humidity.isFinite, from.isFinite, to.isFinite,
              (-80...60).contains(from), (-80...60).contains(to) else { return nil }
        let value = humidity * saturationPressure(from) / saturationPressure(to)
        guard value.isFinite else { return nil }
        return min(100, max(0, value))
    }

    /// The humidity and dew point to show once a temperature has moved from `was` to `shown`.
    ///
    /// The dew point is the moisture and does not move with the thermometer: it is only held at or below the
    /// new temperature. The humidity is then worked out again for the new temperature and that same moisture
    /// (`rescaled`), which is the humidity `relative` gives for the dew point whenever the three numbers
    /// agreed to begin with, and keeps whatever small gap the blend left between them when they didn't, so
    /// an hour that moved a little doesn't step away from its neighbour that didn't move. With no humidity
    /// to start from it comes from the dew point alone. Air cooled to its dew point is saturated.
    static func moved(humidity: Double?, dewPoint: Double?, was: Double, shown: Double) -> (humidity: Double?, dewPoint: Double?) {
        let held = dewPoint.map { min($0, shown) }
        var out = humidity
        if let humidity, let next = rescaled(humidity, from: was, to: shown) {
            out = next
        } else if humidity == nil, let held, let next = relative(temperatureC: shown, dewPointC: held) {
            out = next
        }
        if let dewPoint, dewPoint >= shown, out != nil { out = 100 }
        return (out, held)
    }

    /// Makes the hours whose temperature a later step moved (the bias correction, the observation anchor)
    /// agree with themselves again: see `moved`.
    ///
    /// An hour is "moved" when its temperature differs from the same hour of `before`. Hours that were not
    /// moved keep exactly the humidity and dew point the blend gave them.
    /// - Returns: how many hours changed.
    @discardableResult
    public static func reconcile(_ hourly: inout [HourlyForecast], before: [HourlyForecast]) -> Int {
        var earlier: [Date: Double] = [:]
        for hour in before { earlier[hour.time] = hour.temperature }
        var changed = 0
        for i in hourly.indices {
            guard let was = earlier[hourly[i].time], abs(hourly[i].temperature - was) > 1e-9 else { continue }
            let next = moved(humidity: hourly[i].humidity, dewPoint: hourly[i].dewPoint, was: was,
                             shown: hourly[i].temperature)
            guard next.humidity != hourly[i].humidity || next.dewPoint != hourly[i].dewPoint else { continue }
            hourly[i].humidity = next.humidity
            hourly[i].dewPoint = next.dewPoint
            changed += 1
        }
        return changed
    }

    /// The same for the headline, whose temperature moved from `was` to what it shows now.
    public static func reconcile(_ current: inout CurrentConditions, was: Double) {
        guard abs(current.temperature - was) > 1e-9 else { return }
        let next = moved(humidity: current.humidity, dewPoint: current.dewPoint, was: was, shown: current.temperature)
        current.humidity = next.humidity
        current.dewPoint = next.dewPoint
    }
}
