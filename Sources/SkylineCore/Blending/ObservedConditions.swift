import Foundation

/// What the official station measured beside the temperature, as it was put on screen for "now".
///
/// Nil fields were left on the forecast. On a report only so the views and a test can tell which numbers are
/// measured: nothing reads it back into a forecast, a score or a weight.
public struct ObservedNow: Codable, Hashable, Sendable {
    public var stationID: String
    /// The newest reading any of the fields came from.
    public var observedAt: Date
    public var windKmh: Double?
    public var windGustKmh: Double?
    public var windDirection: Double?
    public var humidity: Double?
    public var dewPointC: Double?
    public var pressureHPa: Double?
    public var visibilityM: Double?
    /// The station's own pressure change over the three hours up to `observedAt` (hPa, positive = rising).
    public var pressureChange3h: Double?

    public init(stationID: String, observedAt: Date) {
        self.stationID = stationID
        self.observedAt = observedAt
    }

    var isEmpty: Bool {
        windKmh == nil && windGustKmh == nil && windDirection == nil && humidity == nil && dewPointC == nil
            && pressureHPa == nil && visibilityM == nil && pressureChange3h == nil
    }
}

/// Puts the official station's other measurements on "now" (the station reply, kept whole).
///
/// The same rules as the temperature anchor (`ObservationAnchor`), and the same isolation:
/// * display only, after the raw blend has been copied for measurement;
/// * the city's own station, passing the siting rule, and a reading at most 90 minutes old;
/// * each value is the reading plus the forecast's own change since it was taken, so a reading from
///   40 minutes ago doesn't freeze "now" at what it was then;
/// * a value outside what the instrument can measure is not used, the gust is never below the wind, and
///   the result stays in the same range.
///
/// Only "now" is moved. The hours ahead stay the forecast: how long a wind or pressure error lasts has not
/// been measured the way the temperature's has.
public enum ObservedConditions {
    /// The same age limit as the temperature anchor.
    public static let maxReadingAge = ObservationAnchor.maxReadingAge

    public static let plausibleWindKmh: ClosedRange<Double> = 0...250
    public static let plausibleGustKmh: ClosedRange<Double> = 0...350
    public static let plausibleHumidity: ClosedRange<Double> = 0...100
    public static let plausibleDewPointC: ClosedRange<Double> = -90...40
    /// The lowest and highest sea-level pressure on record are about 870 and 1085 hPa.
    public static let plausiblePressureHPa: ClosedRange<Double> = 860...1090
    public static let plausibleVisibilityM: ClosedRange<Double> = 0...100_000
    /// An automatic station reports "10 miles" for anything further, and a METAR abroad "9999". From here up
    /// a reading means "at least this far" and never lowers a forecast.
    public static let visibilityCeilingM = 16_000.0
    /// A reading that says "at least", stored as this (10 statute miles).
    public static let visibilityAtLeastM = 16_093.0

    /// How far back the tendency looks, and how far from that a reading may be.
    public static let tendencySpan: TimeInterval = 3 * 3600
    public static let tendencyTolerance: TimeInterval = 40 * 60
    /// A change larger than this in three hours is two different instruments, not weather (hPa).
    public static let maxTendencyHPa = 30.0

    static func plausible(_ value: Double?, _ range: ClosedRange<Double>) -> Double? {
        guard let value, value.isFinite, range.contains(value) else { return nil }
        return value
    }

    /// The newest reading young enough to show that carries `field`.
    static func latest(_ readings: [OfficialReading], now: Date,
                       _ field: (OfficialReading) -> Double?) -> (reading: OfficialReading, value: Double)? {
        for reading in readings.reversed() {
            guard reading.time <= now.addingTimeInterval(ObservationAnchor.maxFutureSkew) else { continue }
            guard now.timeIntervalSince(reading.time) <= maxReadingAge else { return nil }
            if let value = field(reading) { return (reading, value) }
        }
        return nil
    }

    /// The station's pressure change over the three hours up to its newest young reading.
    ///
    /// Both ends are the same quantity: two sea-level pressures, or else two altimeter settings. Nil unless
    /// there is a reading within `tendencyTolerance` of three hours earlier, which a station that was only
    /// just asked for the first time, or one with a hole in its record, does not have.
    public static func pressureChange3h(_ readings: [OfficialReading], now: Date) -> (change: Double, at: Date)? {
        let sorted = readings.sorted { $0.time < $1.time }
        for field in [\OfficialReading.pressureHPa, \OfficialReading.altimeterHPa] {
            guard let newest = latest(sorted, now: now, { plausible($0[keyPath: field], plausiblePressureHPa) }) else { continue }
            let target = newest.reading.time.addingTimeInterval(-tendencySpan)
            let earlier = sorted.compactMap { reading -> (gap: TimeInterval, value: Double)? in
                guard let value = plausible(reading[keyPath: field], plausiblePressureHPa) else { return nil }
                let gap = abs(reading.time.timeIntervalSince(target))
                return gap <= tendencyTolerance ? (gap, value) : nil
            }.min { $0.gap < $1.gap }
            guard let earlier else { continue }
            let change = newest.value - earlier.value
            guard abs(change) <= maxTendencyHPa else { continue }
            return (change, newest.reading.time)
        }
        return nil
    }

    /// Moves the headline's wind, gust, direction, dew point, humidity, pressure and visibility to what the
    /// station measured. Call it after the headline's temperature is final.
    ///
    /// - Parameters:
    ///   - observations: the city's readings. The caller has already checked the station.
    ///   - hourly: the displayed hours, for the forecast's own change since each reading.
    /// - Returns: what was applied, or nil when no reading was young enough to change anything.
    @discardableResult
    public static func apply(to current: inout CurrentConditions, observations: OfficialObservations,
                             station: OfficialStation, hourly: [HourlyForecast], now: Date) -> ObservedNow? {
        guard station.sitingOK, !station.id.isEmpty,
              observations.stationID.caseInsensitiveCompare(station.id) == .orderedSame else { return nil }
        let readings = observations.readings
        var applied = ObservedNow(stationID: station.id, observedAt: .distantPast)
        func used(_ reading: OfficialReading) { applied.observedAt = max(applied.observedAt, reading.time) }
        /// The reading carried forward by the forecast's own change since it was taken.
        func carried(_ value: Double, from reading: OfficialReading, forecast: KeyPath<ForecastBlender.BlendedNow, Double?>,
                     shown: Double?) -> Double {
            guard let shown, let then = ForecastBlender.blendedCurrent(at: reading.time, hourly: hourly)?[keyPath: forecast],
                  then.isFinite, shown.isFinite else { return value }
            return value + (shown - then)
        }

        // Wind, with its gust and direction from the same report.
        if let wind = latest(readings, now: now, { plausible($0.windKmh, plausibleWindKmh) }) {
            let speed = min(max(carried(wind.value, from: wind.reading, forecast: \.windSpeed, shown: current.windSpeed), 0),
                            plausibleWindKmh.upperBound)
            let forecastSpeed = current.windSpeed
            current.windSpeed = speed
            applied.windKmh = speed
            used(wind.reading)
            if let gust = plausible(wind.reading.windGustKmh, plausibleGustKmh) {
                // The measured gust keeps its distance from the measured wind.
                let shownGust = max(speed, gust + (speed - wind.value))
                current.windGust = min(shownGust, plausibleGustKmh.upperBound)
                applied.windGustKmh = current.windGust
            } else if let forecastGust = current.windGust {
                // No gust was reported. The forecast's stays: no further above the wind than it was, and
                // never below it.
                let spread = forecastSpeed.map { max(0, forecastGust - $0) } ?? 0
                current.windGust = max(speed, min(forecastGust, speed + spread))
            }
            if let direction = wind.reading.windDirection, direction.isFinite, (0...360).contains(direction) {
                current.windDirection = direction == 360 ? 0 : direction
                applied.windDirection = current.windDirection
            }
        }

        // Dew point, held at or below the temperature shown. The humidity then follows from the two.
        if let dew = latest(readings, now: now, { plausible($0.dewPointC, plausibleDewPointC) }) {
            let value = carried(dew.value, from: dew.reading, forecast: \.dewPoint, shown: current.dewPoint)
            let held = min(max(value, plausibleDewPointC.lowerBound), current.temperature)
            current.dewPoint = held
            applied.dewPointC = held
            used(dew.reading)
            if let humidity = Humidity.relative(temperatureC: current.temperature, dewPointC: held) {
                current.humidity = humidity
                applied.humidity = humidity
            }
        } else if let humidity = latest(readings, now: now, { plausible($0.humidity, plausibleHumidity) }) {
            // A station with a humidity and no dew point: the humidity alone.
            let value = carried(humidity.value, from: humidity.reading, forecast: \.humidity, shown: current.humidity)
            current.humidity = min(max(value, 0), 100)
            applied.humidity = current.humidity
            used(humidity.reading)
        }

        // Sea-level pressure only: an altimeter setting is another reduction.
        if let pressure = latest(readings, now: now, { plausible($0.pressureHPa, plausiblePressureHPa) }) {
            let value = carried(pressure.value, from: pressure.reading, forecast: \.pressure, shown: current.pressure)
            if let kept = plausible(value, plausiblePressureHPa) {
                current.pressure = kept
                applied.pressureHPa = kept
                used(pressure.reading)
            }
        }
        if let tendency = pressureChange3h(readings, now: now) {
            applied.pressureChange3h = tendency.change
            applied.observedAt = max(applied.observedAt, tendency.at)
        }

        // Visibility is not carried forward: fog comes and goes in less time than a reading is old. A reading
        // at the instrument's ceiling says "at least", so it can raise a forecast and never lower one.
        if let visibility = latest(readings, now: now, { plausible($0.visibilityM, plausibleVisibilityM) }) {
            let value: Double? = visibility.value >= visibilityCeilingM
                ? current.visibility.map { max($0, visibility.value) } ?? visibility.value
                : visibility.value
            if let value, value != current.visibility || visibility.value < visibilityCeilingM {
                current.visibility = value
                applied.visibilityM = value
                used(visibility.reading)
            }
        }
        return applied.isEmpty ? nil : applied
    }

    /// The station's temperature at each of today's hours that has passed, for the day chart.
    ///
    /// One value per displayed hour of the local day so far: the reading nearest that hour, when there is one
    /// within `ObservationAggregator.instantTolerance` of it. Hours with none are left out, and the chart
    /// keeps the forecast there.
    public static func pastTemperatures(readings: [OfficialReading], hourly: [HourlyForecast], now: Date,
                                        timeZone: TimeZone) -> [HourlyValue] {
        let window = LocalDayAggregator.window(forDay: now, timeZone: timeZone)
        let tolerance = ObservationAggregator.instantTolerance
        let usable = readings.filter { ObservationAnchor.isPlausible($0.temperatureC) && $0.time <= now }
        guard !usable.isEmpty else { return [] }
        return hourly.compactMap { hour -> HourlyValue? in
            guard hour.time >= window.start, hour.time < window.end, hour.time <= now else { return nil }
            let nearest = usable.min { abs($0.time.timeIntervalSince(hour.time)) < abs($1.time.timeIntervalSince(hour.time)) }
            guard let nearest, abs(nearest.time.timeIntervalSince(hour.time)) <= tolerance else { return nil }
            return HourlyValue(time: hour.time, value: nearest.temperatureC)
        }
    }
}

extension WeatherReport {
    /// What the city's station measured at a displayed hour of today that has passed, for the day chart.
    /// Nil for an hour it has no reading near, and for every hour still to come: the chart keeps the
    /// forecast there.
    public func observedTemperature(at hour: Date) -> Double? {
        guard let values = observedHourlyTemperatures else { return nil }
        return values.first { $0.time == hour }?.value
    }

    /// The station those hours were measured at, when there are any.
    public var observedTemperatureStation: String? {
        guard let values = observedHourlyTemperatures, !values.isEmpty else { return nil }
        return observedNow?.stationID ?? officialObservation?.observedAtStation
    }
}
