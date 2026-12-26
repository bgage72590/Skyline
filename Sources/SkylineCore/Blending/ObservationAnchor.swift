import Foundation

/// One report from the city's official station: the temperature, and whatever else it measured with it.
///
/// Only the temperature is required. Every other value is nil when the station didn't report it, quality
/// control threw it out, or it was outside what the instrument can measure (`OfficialReadingDecoder`).
/// For display only: nothing here is read by scoring, the weights or the bias correction.
public struct OfficialReading: Codable, Hashable, Sendable {
    public var time: Date
    public var temperatureC: Double
    /// Sustained wind (km/h).
    public var windKmh: Double?
    /// Gust (km/h), never below `windKmh`. Nil when the station reported no gust.
    public var windGustKmh: Double?
    /// Degrees the wind comes from. Nil when calm or variable.
    public var windDirection: Double?
    /// Relative humidity (%).
    public var humidity: Double?
    public var dewPointC: Double?
    /// Pressure reduced to sea level (hPa), the quantity the forecast's pressure is.
    public var pressureHPa: Double?
    /// Altimeter setting (hPa). Not the same reduction, so never shown as the pressure: two of them three
    /// hours apart still give the tendency.
    public var altimeterHPa: Double?
    /// Visibility (metres). At or above `ObservedConditions.visibilityCeilingM` it means "at least this far".
    public var visibilityM: Double?

    public init(time: Date, temperatureC: Double, windKmh: Double? = nil, windGustKmh: Double? = nil,
                windDirection: Double? = nil, humidity: Double? = nil, dewPointC: Double? = nil,
                pressureHPa: Double? = nil, altimeterHPa: Double? = nil, visibilityM: Double? = nil) {
        self.time = time
        self.temperatureC = temperatureC
        self.windKmh = windKmh
        self.windGustKmh = windGustKmh
        self.windDirection = windDirection
        self.humidity = humidity
        self.dewPointC = dewPointC
        self.pressureHPa = pressureHPa
        self.altimeterHPa = altimeterHPa
        self.visibilityM = visibilityM
    }

    /// Short names: a day of readings per city is saved (`OfficialObservationFeed`), and they add up.
    enum CodingKeys: String, CodingKey {
        case time = "t", temperatureC = "c", windKmh = "w", windGustKmh = "g", windDirection = "d"
        case humidity = "h", dewPointC = "dp", pressureHPa = "p", altimeterHPa = "a", visibilityM = "v"
    }
}

/// The official station's recent readings, oldest first, and the station they came from.
public struct OfficialObservations: Hashable, Sendable {
    public var stationID: String
    public var readings: [OfficialReading]
    public var fetchedAt: Date

    public init(stationID: String, readings: [OfficialReading], fetchedAt: Date) {
        self.stationID = stationID
        self.readings = readings.sorted { $0.time < $1.time }
        self.fetchedAt = fetchedAt
    }
}

/// The station a city's forecasts are scored against, and whether it stands where the city does.
public struct OfficialStation: Hashable, Sendable {
    public enum Feed: String, Hashable, Sendable {
        /// api.weather.gov `/stations/{id}/observations`.
        case nwsStation
        /// aviationweather.gov METAR reports.
        case metarReport
    }

    public var id: String
    public var name: String?
    public var feed: Feed
    /// `BiasCorrection.sitingPasses` for this station and city.
    public var sitingOK: Bool

    public init(id: String, name: String? = nil, feed: Feed = .nwsStation, sitingOK: Bool) {
        self.id = id
        self.name = name
        self.feed = feed
        self.sitingOK = sitingOK
    }
}

/// The official reading a report was anchored to, for an "Observed at KXXX, 12 min ago" line.
/// Nil on a report that had none, and on reports saved by older builds.
public struct OfficialObservationBadge: Codable, Hashable, Sendable {
    public var observedAtStation: String
    public var stationName: String?
    public var observedTemperatureC: Double
    public var observedAt: Date
    /// How far the headline moved toward the reading (°C, displayed forecast minus anchored), after the cap.
    public var anchorShiftC: Double

    public init(observedAtStation: String, stationName: String? = nil, observedTemperatureC: Double,
                observedAt: Date, anchorShiftC: Double) {
        self.observedAtStation = observedAtStation
        self.stationName = stationName
        self.observedTemperatureC = observedTemperatureC
        self.observedAt = observedAt
        self.anchorShiftC = anchorShiftC
    }

    /// Whole minutes since the reading.
    public func ageMinutes(at now: Date) -> Int {
        max(0, Int((now.timeIntervalSince(observedAt) / 60).rounded()))
    }

    /// Past this the reading no longer says anything about "now", and the caption goes: a report that stays
    /// on screen for hours (no network) shouldn't keep pointing at a reading from the morning.
    public static let captionMaxAge: TimeInterval = 3 * 3600

    /// "Observed at KNYC, 12 min ago", for one small line under the temperature. Nil when there is no
    /// station id, or the reading is older than `captionMaxAge`.
    public func caption(at now: Date) -> String? {
        let station = observedAtStation.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let age = now.timeIntervalSince(observedAt)
        guard !station.isEmpty, age <= Self.captionMaxAge else { return nil }
        return "Observed at \(station), \(DataAge.relative(age))"
    }

    /// The same for VoiceOver, in whole words, with the station's name when it has one and its id spelled
    /// out: "Temperature observed at LaGuardia Airport, station K L G A, 12 minutes ago."
    public func accessibilityText(at now: Date) -> String? {
        let station = observedAtStation.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let age = now.timeIntervalSince(observedAt)
        guard !station.isEmpty, age <= Self.captionMaxAge else { return nil }
        let spelled = station.map(String.init).joined(separator: " ")
        let name = stationName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let place = name.isEmpty ? "station \(spelled)" : "\(name), station \(spelled)"
        let minutes = max(0, Int(age / 60))
        let when: String
        switch minutes {
        case 0: when = "just now"
        case 1: when = "1 minute ago"
        case 2..<60: when = "\(minutes) minutes ago"
        case 60..<120: when = "1 hour ago"
        default: when = "\(minutes / 60) hours ago"
        }
        return "Temperature observed at \(place), \(when)."
    }
}

/// Pulls what is shown toward what the official station just measured (temperature review, T1 and T3).
///
/// Display only. It runs after the raw blend has been copied for measurement, so scoring, the learned weights
/// and the bias correction never see it: they keep reading the weights-only blend.
///
/// * T1: the difference between the displayed forecast and the latest reading is taken off "now" in full and
///   off the hours ahead with a weight that decays with lead. A forecast's error persists: against the
///   stations it was still 0.64 of itself three hours on and 0.40 after six.
/// * T3: today's high is never below, and today's low never above, a temperature already measured today.
///   Once the day's peak has passed, the high is the measured maximum.
public enum ObservationAnchor {
    public static let defaultsKey = "SkylineObservationAnchor"

    /// `-SkylineObservationAnchor NO` shows the forecast as it was before this step, and asks for no readings.
    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        DefaultsFlag.value(defaults, defaultsKey, default: true)
    }

    /// A reading older than this anchors nothing. At 60 minutes the first three hours kept most of the gain,
    /// at 120 about half.
    public static let maxReadingAge: TimeInterval = 90 * 60
    /// A reading stamped later than the clock by more than this is not "the latest" but a clock that is off.
    public static let maxFutureSkew: TimeInterval = 5 * 60
    /// The most the anchor may move any temperature (°C).
    public static let maxAdjustmentC = 3.0
    public static let defaultDecayHours = 6.0
    public static let defaultMaxLeadHours = 12.0
    /// Readings outside this are a sensor fault, not weather (°C).
    public static let plausibleC: ClosedRange<Double> = -70...60

    /// How fast the anchor fades with lead, and where it stops. Per city: `ObservationAnchorDecayStore`.
    public struct Parameters: Codable, Hashable, Sendable {
        public var decayHours: Double
        public var maxLeadHours: Double

        public init(decayHours: Double = ObservationAnchor.defaultDecayHours,
                    maxLeadHours: Double = ObservationAnchor.defaultMaxLeadHours) {
            self.decayHours = decayHours
            self.maxLeadHours = maxLeadHours
        }

        public static let standard = Parameters()
    }

    /// Why a report was left as it was.
    public enum Skip: String, Error, Hashable, Sendable {
        case noStation, sitingFailed, noReadings, stationMismatch, stale, noForecastAtReading
    }

    // MARK: Guardrails

    /// The reading that may anchor a report at `now`, or the reason there is none.
    ///
    /// * the city has a truth station, and it passes the siting rule the bias correction uses;
    /// * the readings are that station's, not another's;
    /// * the newest one is at most `maxReadingAge` old.
    public static func usableReading(_ observations: OfficialObservations?, station: OfficialStation?,
                                     now: Date) -> Result<OfficialReading, Skip> {
        guard let station, !station.id.isEmpty else { return .failure(.noStation) }
        guard station.sitingOK else { return .failure(.sitingFailed) }
        guard let observations else { return .failure(.noReadings) }
        guard observations.stationID.caseInsensitiveCompare(station.id) == .orderedSame else {
            return .failure(.stationMismatch)
        }
        let latest = observations.readings.last {
            $0.time <= now.addingTimeInterval(maxFutureSkew) && isPlausible($0.temperatureC)
        }
        guard let latest else { return .failure(.noReadings) }
        guard now.timeIntervalSince(latest.time) <= maxReadingAge else { return .failure(.stale) }
        return .success(latest)
    }

    static func isPlausible(_ temperatureC: Double) -> Bool {
        temperatureC.isFinite && plausibleC.contains(temperatureC)
    }

    /// The share of the anchor an hour `leadHours` ahead of the clock gets: all of it for the hour under way,
    /// `exp(-lead / decay)` ahead, and none past `maxLeadHours` or for an hour that has already ended.
    public static func weight(leadHours: Double, parameters: Parameters = .standard) -> Double {
        guard leadHours > -1, leadHours <= parameters.maxLeadHours, parameters.decayHours > 0 else { return 0 }
        return exp(-max(0, leadHours) / parameters.decayHours)
    }

    static func capped(_ anchor: Double) -> Double {
        guard anchor.isFinite else { return 0 }
        return min(max(anchor, -maxAdjustmentC), maxAdjustmentC)
    }

    // MARK: T1

    /// What `apply` did.
    public struct Applied: Hashable, Sendable {
        public var reading: OfficialReading
        /// Displayed forecast at the reading's time, before the anchor.
        public var forecastAtReadingC: Double
        /// `forecastAtReadingC` minus the reading: positive when the forecast ran warm.
        public var rawAnchorC: Double
        /// The same within ±`maxAdjustmentC`. This is what is taken off.
        public var anchorC: Double
        /// The reading plus the forecast's own change since it, moved by no more than the cap.
        public var headlineC: Double
        public var parameters: Parameters
    }

    /// Anchors the displayed hours, and the days they belong to, on `reading`. Mutates in place.
    ///
    /// - `a` = displayed forecast at the reading's time − the reading, held to ±3 °C.
    /// - Each hour from the one under way to `maxLeadHours` ahead loses `a × exp(−lead / decayHours)`.
    /// - Feels-like moves with the temperature, the dew point stays at or below it, and a precipitation
    ///   hour's rain-or-snow is decided again at its new temperature.
    /// - A day whose hours moved has its high and low moved by as much as that day's hourly maximum and
    ///   minimum moved, so the row keeps the gap to its curve that the blend gave it.
    ///
    /// The headline is returned, not written: `applyHeadline` sets it once the header fields are built.
    /// - Returns: nil, with nothing changed, when the hours don't cover the reading's time.
    @discardableResult
    public static func apply(hourly: inout [HourlyForecast], daily: inout [DailyForecast],
                             current: CurrentConditions, reading: OfficialReading, now: Date,
                             timeZone: TimeZone, parameters: Parameters = .standard) -> Applied? {
        guard isPlausible(reading.temperatureC),
              let atReading = ForecastBlender.temperature(at: reading.time, hourly: hourly)?.temperature,
              atReading.isFinite else { return nil }
        let rawAnchor = atReading - reading.temperatureC
        let anchor = capped(rawAnchor)
        let displayedNow = ForecastBlender.temperature(at: now, hourly: hourly)?.temperature ?? current.temperature
        let applied = Applied(reading: reading, forecastAtReadingC: atReading, rawAnchorC: rawAnchor,
                              anchorC: anchor, headlineC: displayedNow - anchor, parameters: parameters)
        guard abs(anchor) > 1e-12 else { return applied }

        let before = hourly
        for i in hourly.indices {
            let lead = hourly[i].time.timeIntervalSince(now) / 3600
            let shift = anchor * weight(leadHours: lead, parameters: parameters)
            guard abs(shift) > 1e-12 else { continue }
            hourly[i].temperature -= shift
            if let apparent = hourly[i].apparentTemperature { hourly[i].apparentTemperature = apparent - shift }
            if let dew = hourly[i].dewPoint { hourly[i].dewPoint = min(dew, hourly[i].temperature) }
            if hourly[i].condition.isPrecipitation {
                let shown = hourly[i].temperature
                hourly[i].weatherCode = ForecastBlender.precipitationType(
                    ForecastBlender.rainIfWarm(hourly[i].weatherCode, temperature: shown),
                    snowfall: hourly[i].snowfall, precipitation: hourly[i].precipitation, temperature: shown)
            }
        }
        reconcileDays(&daily, before: before, after: hourly, timeZone: timeZone)
        return applied
    }

    /// The days follow their hours. A day's high moves by what the maximum of its hours moved, its low by
    /// what their minimum moved. Then, as after the bias correction, a high that was at or above its hours
    /// stays so, a low at or below them stays so, and a low never ends above its high. A day whose high or
    /// low moved and whose icon is snow gets rain when its new mean is too warm for snow.
    static func reconcileDays(_ daily: inout [DailyForecast], before: [HourlyForecast], after: [HourlyForecast],
                              timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        for i in daily.indices {
            let day = daily[i].date
            func inDay(_ hour: HourlyForecast) -> Bool {
                hour.time >= day && calendar.isDate(hour.time, inSameDayAs: day) && hour.temperature.isFinite
            }
            let was = before.filter(inDay).map(\.temperature)
            let shown = after.filter(inDay).map(\.temperature)
            guard let wasMax = was.max(), let wasMin = was.min(),
                  let shownMax = shown.max(), let shownMin = shown.min() else { continue }
            let high = daily[i].high, low = daily[i].low
            daily[i].high += shownMax - wasMax
            daily[i].low += shownMin - wasMin
            if high >= wasMax, daily[i].high < shownMax { daily[i].high = shownMax }
            if low <= wasMin, daily[i].low > shownMin { daily[i].low = shownMin }
            if low <= high, daily[i].low > daily[i].high { daily[i].low = daily[i].high }
            let moved = abs(daily[i].high - high) > 1e-12 || abs(daily[i].low - low) > 1e-12
            if moved, daily[i].condition.isPrecipitation {
                let mean = (daily[i].high + daily[i].low) / 2
                daily[i].weatherCode = ForecastBlender.rainIfWarm(daily[i].weatherCode, temperature: mean)
            }
        }
    }

    /// Sets the headline to the anchored value. Feels-like keeps its distance from the air temperature, and
    /// the dew point stays at or below it.
    public static func applyHeadline(_ applied: Applied, to current: inout CurrentConditions) {
        guard applied.headlineC.isFinite else { return }
        current.apparentTemperature += applied.headlineC - current.temperature
        current.temperature = applied.headlineC
        if let dew = current.dewPoint { current.dewPoint = min(dew, current.temperature) }
    }

    // MARK: T3

    /// The highest and lowest official temperature of the city's calendar day so far: every reading from
    /// local midnight up to `now`, the definition a finished day is scored by (`LocalDayAggregator.extremes`).
    /// Nil when the day has no reading yet.
    public static func observedExtremes(_ readings: [OfficialReading], now: Date,
                                        timeZone: TimeZone) -> (high: Double, low: Double)? {
        let window = LocalDayAggregator.window(forDay: now, timeZone: timeZone)
        let today = readings.filter {
            $0.time >= window.start && $0.time < window.end && $0.time <= now.addingTimeInterval(maxFutureSkew)
                && isPlausible($0.temperatureC)
        }
        guard let high = today.map(\.temperatureC).max(), let low = today.map(\.temperatureC).min() else { return nil }
        return (high, low)
    }

    /// The readings have to run through the day so far without a hole longer than this before the observed
    /// maximum may stand in for a forecast high: a peak that fell in a longer silence was never seen.
    public static let maxCoverageGap: TimeInterval = 2 * 3600
    /// Every hour still to come today has to sit this far below the observed maximum (°C), and the newest
    /// reading too, before the day's peak counts as passed.
    public static let peakPassedMarginC = 0.5

    /// Whether today's maximum is behind us: the station has been heard from all day, it has cooled off from
    /// its maximum, and no hour left in the day is forecast to get back there.
    ///
    /// - Parameter remaining: the displayed temperatures of today's hours still to come. Empty late in the
    ///   evening, when no hour of today is left.
    static func peakHasPassed(observedHigh: Double, today: [OfficialReading], remaining: [Double],
                              now: Date, dayStart: Date) -> Bool {
        guard let newest = today.last else { return false }
        // Heard from since midnight with no long silence, and recently.
        var previous = dayStart
        for reading in today {
            guard reading.time.timeIntervalSince(previous) <= maxCoverageGap else { return false }
            previous = reading.time
        }
        guard now.timeIntervalSince(previous) <= maxCoverageGap else { return false }
        guard newest.temperatureC <= observedHigh - peakPassedMarginC else { return false }
        return remaining.allSatisfy { $0.isFinite && $0 <= observedHigh - peakPassedMarginC }
    }

    /// Today's row agrees with what the station has already measured today.
    ///
    /// * The low is only capped: the day's minimum is often still ahead (after 6 PM on 11 to 45% of days), so
    ///   a low forecast below the coldest reading so far is left alone.
    /// * The high is floored: it is never below the warmest reading so far.
    /// * Once the day's peak has passed (`peakHasPassed`), the high is the observed maximum, also when the
    ///   forecast high was above it. Before this an evening "High" could be one the day never reached. This
    ///   needs `hourly`, the displayed hours: without them, and whenever the readings can't show that the
    ///   peak is behind, the high stays a floor.
    /// - Returns: true when the row changed.
    @discardableResult
    public static func applyObservedExtremes(daily: inout [DailyForecast], readings: [OfficialReading],
                                             now: Date, timeZone: TimeZone,
                                             hourly: [HourlyForecast]? = nil) -> Bool {
        guard let observed = observedExtremes(readings, now: now, timeZone: timeZone) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let index = daily.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: now) }) else { return false }
        let was = daily[index]
        // observed.high ≥ observed.low, so the high ends at or above the low whatever the row held.
        var high = max(was.high, observed.high)
        if let hourly, was.high > observed.high {
            let window = LocalDayAggregator.window(forDay: now, timeZone: timeZone)
            let today = readings.filter {
                $0.time >= window.start && $0.time < window.end && $0.time <= now.addingTimeInterval(maxFutureSkew)
                    && isPlausible($0.temperatureC)
            }.sorted { $0.time < $1.time }
            let remaining = hourly.filter { $0.time > now && $0.time < window.end }.map(\.temperature)
            if peakHasPassed(observedHigh: observed.high, today: today, remaining: remaining, now: now,
                             dayStart: window.start) {
                high = observed.high
            }
        }
        daily[index].high = high
        daily[index].low = min(was.low, observed.low)
        let changed = daily[index].high != was.high || daily[index].low != was.low
        if changed, daily[index].condition.isPrecipitation {
            let mean = (daily[index].high + daily[index].low) / 2
            daily[index].weatherCode = ForecastBlender.rainIfWarm(daily[index].weatherCode, temperature: mean)
        }
        return changed
    }
}
