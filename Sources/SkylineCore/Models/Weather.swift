import Foundation

// All values are stored in metric/SI-ish units (°C, km/h, mm, hPa, metres) and converted
// for display by `UnitPreference` at the edge. Every model is a value type and Sendable.

/// A value the source in use doesn't report is nil, never 0: MET Norway has no UV or humidity, and a gap
/// must not read as "UV 0" or "0%".
public struct CurrentConditions: Codable, Hashable, Sendable {
    public var time: Date
    public var temperature: Double          // °C
    public var apparentTemperature: Double  // °C
    public var humidity: Double?            // %
    public var dewPoint: Double?            // °C
    public var weatherCode: Int             // WMO code
    public var isDay: Bool
    public var precipitation: Double?       // mm in the last interval
    public var cloudCover: Double?          // %
    public var pressure: Double?            // hPa (MSL)
    public var windSpeed: Double?           // km/h
    public var windDirection: Double?       // degrees (from)
    public var windGust: Double?            // km/h
    public var visibility: Double?          // metres
    public var uvIndex: Double?

    public init(time: Date, temperature: Double, apparentTemperature: Double, humidity: Double?,
                dewPoint: Double?, weatherCode: Int, isDay: Bool, precipitation: Double?,
                cloudCover: Double?, pressure: Double?, windSpeed: Double?, windDirection: Double?,
                windGust: Double?, visibility: Double?, uvIndex: Double?) {
        self.time = time; self.temperature = temperature; self.apparentTemperature = apparentTemperature
        self.humidity = humidity; self.dewPoint = dewPoint; self.weatherCode = weatherCode
        self.isDay = isDay; self.precipitation = precipitation; self.cloudCover = cloudCover
        self.pressure = pressure; self.windSpeed = windSpeed; self.windDirection = windDirection
        self.windGust = windGust; self.visibility = visibility; self.uvIndex = uvIndex
    }

    public var condition: WeatherCondition { WeatherCondition(wmoCode: weatherCode) }
}

public struct HourlyForecast: Codable, Hashable, Identifiable, Sendable {
    public var time: Date
    public var temperature: Double               // °C (blended)
    public var apparentTemperature: Double?      // °C
    public var precipitationProbability: Double? // %
    public var precipitation: Double?            // mm
    public var weatherCode: Int
    public var isDay: Bool
    public var uvIndex: Double?
    public var windSpeed: Double?                // km/h
    public var windDirection: Double?
    public var humidity: Double?
    /// Max − min temperature across contributing sources (°C). Small = high confidence.
    public var temperatureSpread: Double?
    public var dewPoint: Double?                 // °C
    public var pressure: Double?                 // hPa
    public var visibility: Double?               // metres
    public var windGust: Double?                 // km/h
    /// Max − min rain chance across contributing sources (percentage points). Large = sources disagree
    /// on whether/when it rains (used for "Models disagree on rain timing", T11).
    public var precipitationProbabilitySpread: Double?
    /// Blended snowfall in the hour (cm of snow, Open-Meteo's unit; 7 cm ≈ 10 mm of water). T13.
    public var snowfall: Double?

    public var id: Date { time }
    public var condition: WeatherCondition { WeatherCondition(wmoCode: weatherCode) }

    public init(time: Date, temperature: Double, apparentTemperature: Double? = nil,
                precipitationProbability: Double? = nil, precipitation: Double? = nil,
                weatherCode: Int, isDay: Bool, uvIndex: Double? = nil, windSpeed: Double? = nil,
                windDirection: Double? = nil, humidity: Double? = nil, temperatureSpread: Double? = nil,
                dewPoint: Double? = nil, pressure: Double? = nil, visibility: Double? = nil,
                windGust: Double? = nil) {
        self.windGust = windGust
        self.time = time; self.temperature = temperature; self.apparentTemperature = apparentTemperature
        self.precipitationProbability = precipitationProbability; self.precipitation = precipitation
        self.weatherCode = weatherCode; self.isDay = isDay; self.uvIndex = uvIndex
        self.windSpeed = windSpeed; self.windDirection = windDirection; self.humidity = humidity
        self.temperatureSpread = temperatureSpread
        self.dewPoint = dewPoint; self.pressure = pressure; self.visibility = visibility
    }
}

/// One source's take on a day (shown in the Confidence detail).
public struct SourceReading: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var high: Double?
    public var low: Double?
    public var weight: Double
    /// Share (0…1) of the blended high / low this row carries, from the blend's own per-field dedupe:
    /// a NOAA-family row equal to another on that field only shares one vote (review L3). nil = not computed.
    public var highShare: Double?
    public var lowShare: Double?
    public var id: String { name }
    public init(name: String, high: Double?, low: Double?, weight: Double) {
        self.name = name; self.high = high; self.low = low; self.weight = weight
    }

    /// Per-field shares like the blend counts them. `family[i]`: row i is a NOAA-family forecast, whose
    /// equal values on a field are one vote (the largest weight counts, the rest 0).
    public static func withShares(_ rows: [SourceReading], family: [Bool]) -> [SourceReading] {
        var out = rows
        for field in [\SourceReading.high, \SourceReading.low] {
            var counted = rows.map { $0[keyPath: field] == nil ? 0 : $0.weight }
            var best: [Double: Int] = [:]
            for (i, r) in rows.enumerated() where family[i] {
                guard let v = r[keyPath: field] else { continue }
                if let j = best[v] {
                    if counted[i] > counted[j] { counted[j] = 0; best[v] = i } else { counted[i] = 0 }
                } else { best[v] = i }
            }
            let total = counted.reduce(0, +)
            for i in out.indices where rows[i][keyPath: field] != nil {
                let share = total > 0 ? counted[i] / total : 0
                if field == \SourceReading.high { out[i].highShare = share } else { out[i].lowShare = share }
            }
        }
        return out
    }
}

public struct DailyForecast: Codable, Hashable, Identifiable, Sendable {
    /// Local midnight of the forecast day.
    public var date: Date
    public var weatherCode: Int
    public var high: Double                       // °C (blended)
    public var low: Double                        // °C (blended)
    public var precipitationProbability: Double?  // %
    public var precipitationSum: Double?          // mm
    public var sunrise: Date?
    public var sunset: Date?
    public var uvIndexMax: Double?
    public var windSpeedMax: Double?              // km/h
    public var windGustMax: Double?               // km/h
    public var windDirectionDominant: Double?
    /// Official NWS text for the daytime period, when available.
    public var summary: String?
    /// Spread of the daily high across sources (°C).
    public var highSpread: Double?
    /// Per-source highs/lows that went into the blend.
    public var sources: [SourceReading] = []
    /// Blended snowfall for the day (cm of snow). T13. Replaced by the NBM/Kuchera mix when that total is applied.
    public var snowfallSum: Double?
    /// The legacy 7:1 total that `snowfallSum` replaced. Omitted from JSON when nil, so a totals-off
    /// report encodes the same daily bytes as before (A17).
    public var legacySnowfallSum: Double? = nil
    /// Mixed-day kind and ice. Nil, and omitted, when display is off or the day is plain rain.
    public var winter: WinterDayDisplay? = nil
    /// Hours were classified. Omitted when nil so a display-off report stays byte-identical.
    public var winterAnalysed: Bool? = nil

    public var id: Date { date }
    /// Worth showing a snow total (≥ 0.5 cm, about 0.2 in).
    public var hasSnow: Bool { (snowfallSum ?? 0) >= 0.5 }
    public var condition: WeatherCondition { WeatherCondition(wmoCode: weatherCode) }

    public init(date: Date, weatherCode: Int, high: Double, low: Double,
                precipitationProbability: Double? = nil, precipitationSum: Double? = nil,
                sunrise: Date? = nil, sunset: Date? = nil, uvIndexMax: Double? = nil,
                windSpeedMax: Double? = nil, windGustMax: Double? = nil,
                windDirectionDominant: Double? = nil, summary: String? = nil, highSpread: Double? = nil) {
        self.date = date; self.weatherCode = weatherCode; self.high = high; self.low = low
        self.precipitationProbability = precipitationProbability; self.precipitationSum = precipitationSum
        self.sunrise = sunrise; self.sunset = sunset; self.uvIndexMax = uvIndexMax
        self.windSpeedMax = windSpeedMax; self.windGustMax = windGustMax
        self.windDirectionDominant = windDirectionDominant; self.summary = summary; self.highSpread = highSpread
    }

    private enum CodingKeys: String, CodingKey {
        case date, weatherCode, high, low, precipitationProbability, precipitationSum
        case sunrise, sunset, uvIndexMax, windSpeedMax, windGustMax, windDirectionDominant
        case summary, highSpread, sources, snowfallSum, legacySnowfallSum, winter, winterAnalysed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(Date.self, forKey: .date)
        weatherCode = try c.decode(Int.self, forKey: .weatherCode)
        high = try c.decode(Double.self, forKey: .high)
        low = try c.decode(Double.self, forKey: .low)
        precipitationProbability = try c.decodeIfPresent(Double.self, forKey: .precipitationProbability)
        precipitationSum = try c.decodeIfPresent(Double.self, forKey: .precipitationSum)
        sunrise = try c.decodeIfPresent(Date.self, forKey: .sunrise)
        sunset = try c.decodeIfPresent(Date.self, forKey: .sunset)
        uvIndexMax = try c.decodeIfPresent(Double.self, forKey: .uvIndexMax)
        windSpeedMax = try c.decodeIfPresent(Double.self, forKey: .windSpeedMax)
        windGustMax = try c.decodeIfPresent(Double.self, forKey: .windGustMax)
        windDirectionDominant = try c.decodeIfPresent(Double.self, forKey: .windDirectionDominant)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        highSpread = try c.decodeIfPresent(Double.self, forKey: .highSpread)
        sources = try c.decodeIfPresent([SourceReading].self, forKey: .sources) ?? []
        snowfallSum = try c.decodeIfPresent(Double.self, forKey: .snowfallSum)
        legacySnowfallSum = try c.decodeIfPresent(Double.self, forKey: .legacySnowfallSum)
        winter = try c.decodeIfPresent(WinterDayDisplay.self, forKey: .winter)
        winterAnalysed = try c.decodeIfPresent(Bool.self, forKey: .winterAnalysed)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(date, forKey: .date)
        try c.encode(weatherCode, forKey: .weatherCode)
        try c.encode(high, forKey: .high)
        try c.encode(low, forKey: .low)
        try c.encodeIfPresent(precipitationProbability, forKey: .precipitationProbability)
        try c.encodeIfPresent(precipitationSum, forKey: .precipitationSum)
        try c.encodeIfPresent(sunrise, forKey: .sunrise)
        try c.encodeIfPresent(sunset, forKey: .sunset)
        try c.encodeIfPresent(uvIndexMax, forKey: .uvIndexMax)
        try c.encodeIfPresent(windSpeedMax, forKey: .windSpeedMax)
        try c.encodeIfPresent(windGustMax, forKey: .windGustMax)
        try c.encodeIfPresent(windDirectionDominant, forKey: .windDirectionDominant)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encodeIfPresent(highSpread, forKey: .highSpread)
        try c.encode(sources, forKey: .sources)
        try c.encodeIfPresent(snowfallSum, forKey: .snowfallSum)
        try c.encodeIfPresent(legacySnowfallSum, forKey: .legacySnowfallSum)
        try c.encodeIfPresent(winter, forKey: .winter)
        try c.encodeIfPresent(winterAnalysed, forKey: .winterAnalysed)
    }

    /// Hours of `hourly` that fall on this day in `timeZone`.
    public func hours(from hourly: [HourlyForecast], timeZone: TimeZone) -> [HourlyForecast] {
        let end = date.addingTimeInterval(36 * 3600)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return hourly.filter { $0.time >= date && $0.time < end && cal.isDate($0.time, inSameDayAs: date) }
    }
}

public struct MinutelyPrecipitation: Codable, Hashable, Sendable {
    public var time: Date
    public var precipitation: Double // mm per 15 min
    public init(time: Date, precipitation: Double) { self.time = time; self.precipitation = precipitation }
}

public enum AlertSeverity: String, Codable, Sendable, Comparable, CaseIterable {
    case unknown = "Unknown", minor = "Minor", moderate = "Moderate", severe = "Severe", extreme = "Extreme"

    private var rank: Int {
        switch self { case .unknown: 0; case .minor: 1; case .moderate: 2; case .severe: 3; case .extreme: 4 }
    }
    public static func < (lhs: AlertSeverity, rhs: AlertSeverity) -> Bool { lhs.rank < rhs.rank }
}

public struct WeatherAlert: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var event: String
    public var headline: String?
    public var severity: AlertSeverity
    public var urgency: String?
    public var areaDescription: String?
    public var description: String?
    public var instruction: String?
    /// When the message was issued, which can be a day before the weather it's about.
    public var effective: Date?
    /// When that weather starts.
    public var onset: Date?
    public var expires: Date?
    public var ends: Date?
    public var senderName: String?
    /// Outline(s) of the warned area: storm-based polygons from the alert itself, or the affected
    /// forecast zones' shapes (filled in by `WeatherService`). Each ring is a list of coordinates.
    public var polygons: [[Coordinate]] = []
    /// NWS forecast-zone URLs, used to look up an outline when the alert has no polygon of its own.
    public var affectedZones: [URL] = []
    /// True when `polygons` are the affected forecast zones' outlines (filled in by `WeatherService`),
    /// not the alert's own storm-based polygon. Zone-based alerts already cover the queried point.
    public var outlineIsZone = false
    /// Ids of earlier messages this one updates or replaces (NWS `references`).
    public var references: [String] = []
    /// VTEC event keys still in force ("KOKX.FL.W.0006"): the same warning keeps its key across updates.
    public var trackingKeys: [String] = []
    /// A cancellation/expiry statement (it keeps the event name, e.g. "Tornado Warning").
    public var isCancellation = false

    public init(id: String, event: String, headline: String?, severity: AlertSeverity, urgency: String?,
                areaDescription: String?, description: String?, instruction: String?,
                effective: Date?, expires: Date?, ends: Date?, senderName: String?) {
        self.id = id; self.event = event; self.headline = headline; self.severity = severity
        self.urgency = urgency; self.areaDescription = areaDescription; self.description = description
        self.instruction = instruction; self.effective = effective; self.expires = expires
        self.ends = ends; self.senderName = senderName
    }

    /// When the hazard is over: `ends` if given, else when the message `expires`. Nil = open-ended.
    public var endTime: Date? { ends ?? expires }
    public var startTime: Date? { onset ?? effective }
    /// Issued for later: tomorrow's winter storm warning isn't in effect yet.
    public func startsLater(at now: Date) -> Bool { startTime.map { $0 > now } ?? false }

    /// False once the alert has ended (an expired warning must never stay on screen), and for a
    /// cancellation/expiry statement (CAN/EXP): the warning it ends is over, so nothing shows it as
    /// active (banner, menu bar, sidebar, radar outline, briefing, widget, intents; QA batch 5 #1).
    public func isActive(at now: Date) -> Bool { !isCancellation && (endTime.map { $0 > now } ?? true) }

    enum CodingKeys: String, CodingKey {
        case id, event, headline, severity, urgency, areaDescription, description, instruction, effective, onset, expires, ends,
             senderName, polygons, affectedZones, outlineIsZone, references, trackingKeys, isCancellation
    }

    /// Tolerant: fields added after batch 4 (references, tracking keys, cancellation, outlines) default
    /// when missing, so an older cached alert still decodes (QA batch 5 #4).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        event = try c.decode(String.self, forKey: .event)
        headline = try c.decodeIfPresent(String.self, forKey: .headline)
        severity = (try? c.decodeIfPresent(AlertSeverity.self, forKey: .severity)) ?? .unknown
        urgency = try c.decodeIfPresent(String.self, forKey: .urgency)
        areaDescription = try c.decodeIfPresent(String.self, forKey: .areaDescription)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        instruction = try c.decodeIfPresent(String.self, forKey: .instruction)
        effective = try c.decodeIfPresent(Date.self, forKey: .effective)
        onset = (try? c.decodeIfPresent(Date.self, forKey: .onset)) ?? nil
        expires = try c.decodeIfPresent(Date.self, forKey: .expires)
        ends = try c.decodeIfPresent(Date.self, forKey: .ends)
        senderName = try c.decodeIfPresent(String.self, forKey: .senderName)
        polygons = (try? c.decodeIfPresent([[Coordinate]].self, forKey: .polygons)) ?? []
        affectedZones = (try? c.decodeIfPresent([URL].self, forKey: .affectedZones)) ?? []
        outlineIsZone = (try? c.decodeIfPresent(Bool.self, forKey: .outlineIsZone)) ?? false
        references = (try? c.decodeIfPresent([String].self, forKey: .references)) ?? []
        trackingKeys = (try? c.decodeIfPresent([String].self, forKey: .trackingKeys)) ?? []
        isCancellation = (try? c.decodeIfPresent(Bool.self, forKey: .isCancellation)) ?? false
    }
}

/// What an empty list of warnings means. "No warnings" and "couldn't check" mustn't look the same.
public enum AlertCheck: Codable, Hashable, Sendable {
    /// Downloaded at this time.
    case checked(Date)
    /// Issued for this place, but Skyline can't get them. The last time it could, if it ever has.
    case failed(Date?)
    /// Skyline has no source of warnings for this place.
    case notCovered
}

/// One timestamped value of an hourly series (AQI forecast etc.).
public struct HourlyValue: Codable, Hashable, Sendable, Identifiable {
    public var time: Date
    public var value: Double
    public var id: Date { time }
    public init(time: Date, value: Double) { self.time = time; self.value = value }
}

public struct AirQuality: Codable, Hashable, Sendable {
    public var usAQI: Int
    public var pm25: Double?
    public var pm10: Double?
    public var ozone: Double?
    /// Hourly US AQI forecast (next ~2 days), when available.
    public var hourly: [HourlyValue] = []

    public init(usAQI: Int, pm25: Double?, pm10: Double?, ozone: Double?) {
        self.usAQI = usAQI; self.pm25 = pm25; self.pm10 = pm10; self.ozone = ozone
    }

    public var category: String { Self.category(usAQI) }

    public static func category(_ usAQI: Int) -> String {
        switch usAQI {
        case ..<51: "Good"
        case ..<101: "Moderate"
        case ..<151: "Unhealthy for Sensitive Groups"
        case ..<201: "Unhealthy"
        case ..<301: "Very Unhealthy"
        default: "Hazardous"
        }
    }
}

/// How `WeatherService` assembled the forecast (additive; older snapshots decode with nil).
public enum ForecastMode: String, Codable, Sendable, Equatable {
    case blend
    case nwsOnly
    /// MET Norway hours shown because Open-Meteo is down and the city is outside NWS coverage.
    /// New raw value; older payloads that only knew `.blend` / `.nwsOnly` still decode.
    case metNorwayOnly
}

/// Everything the UI needs for one location, produced by `WeatherService`.
public struct WeatherReport: Codable, Hashable, Sendable {
    public var location: WeatherLocation
    public var fetchedAt: Date
    public var timeZoneIdentifier: String
    public var current: CurrentConditions
    public var hourly: [HourlyForecast]
    public var daily: [DailyForecast]
    public var minutely: [MinutelyPrecipitation]
    public var alerts: [WeatherAlert]
    public var airQuality: AirQuality?
    /// Human-readable list of data sources that contributed.
    public var sources: [String]
    /// NWS forecast office / city label when NWS contributed.
    public var nwsOffice: String?
    /// When the forecast data was actually downloaded (the oldest forecast input). Differs from
    /// `fetchedAt` (when this report was assembled) whenever cached data was used.
    public var dataAsOf: Date
    /// True when the network failed and the forecast came from Skyline's offline cache.
    public var isOfflineFallback: Bool
    /// When the primary (Open-Meteo) forecast was downloaded; nil in reports saved by older builds.
    public var forecastAsOf: Date?
    /// Why the saved copy was used (nil when the data is live). Only `.offline` may be called "Offline".
    public var fallbackCause: FallbackCause?
    /// NWS forecast office (e.g. "OKX") when the location is in NWS coverage; used for Forecaster's notes.
    public var nwsGridID: String?
    /// The forecast Skyline showed for this place about 12 h earlier (for "why the forecast changed", T11).
    public var earlierOutlook: ForecastSnapshot?
    /// SPC convective outlooks covering the place (Day 1 / Day 2, marginal risk or higher; US only). L20.
    public var severeOutlooks: [SevereOutlook] = []
    /// Each model's hourly temperature next to the blend, for the model comparison chart (L18).
    public var modelSeries: [ModelSeries] = []
    /// How the forecast was assembled. Nil in build-124 snapshots (optional/defaulted).
    public var forecastMode: ForecastMode? = nil
    /// Storm chip or stand-alone ice line. Nil, and omitted, when display is off or nothing qualifies.
    public var winterStorm: WinterStormTotal? = nil
    /// When the NWS forecast used for this report was downloaded. Nil when NWS did not contribute.
    public var nwsAsOf: Date? = nil
    /// When the MET Norway display fetch succeeded. Nil unless that source is shown.
    public var metAsOf: Date? = nil
    /// The forecast host is degraded (backoff, 503/429, timeout, or another non-success) and the
    /// source fallback is on. Nil on older reports and when the kill switch is off.
    public var openMeteoDegraded: Bool? = nil
    /// Subtle “Open-Meteo unavailable …” line. Nil when there is nothing to add to the orange banner.
    public var sourceNotice: String? = nil
    /// Whether the warnings could be checked. Nil on reports saved by older builds.
    public var alertCheck: AlertCheck? = nil
    /// The official station reading "now" and the next hours were anchored to. Nil, and omitted, when there
    /// was none young enough, and on reports saved by older builds.
    public var officialObservation: OfficialObservationBadge? = nil
    /// What else that station measured and "now" shows: wind, gust, humidity, dew point, pressure,
    /// visibility, and its own 3-hour pressure change. Nil, and omitted, when no reading was young enough.
    public var observedNow: ObservedNow? = nil
    /// The station's temperature at today's hours that have passed, for the day chart. Display only. Nil, and
    /// omitted, when there are none.
    public var observedHourlyTemperatures: [HourlyValue]? = nil

    /// False when an empty list doesn't mean there are no warnings.
    public var knowsAlerts: Bool {
        switch alertCheck {
        case nil, .checked: true
        case .failed, .notCovered: false
        }
    }

    public init(location: WeatherLocation, fetchedAt: Date, timeZoneIdentifier: String,
                current: CurrentConditions, hourly: [HourlyForecast], daily: [DailyForecast],
                minutely: [MinutelyPrecipitation] = [], alerts: [WeatherAlert] = [],
                airQuality: AirQuality? = nil, sources: [String] = [], nwsOffice: String? = nil,
                dataAsOf: Date? = nil, isOfflineFallback: Bool = false) {
        self.location = location; self.fetchedAt = fetchedAt; self.timeZoneIdentifier = timeZoneIdentifier
        self.current = current; self.hourly = hourly; self.daily = daily; self.minutely = minutely
        self.alerts = alerts; self.airQuality = airQuality; self.sources = sources; self.nwsOffice = nwsOffice
        self.dataAsOf = dataAsOf ?? fetchedAt; self.isOfflineFallback = isOfflineFallback
    }

    public var timeZone: TimeZone { TimeZone(identifier: timeZoneIdentifier) ?? .current }

    /// How old the forecast data is at `now` (seconds).
    public func dataAge(at now: Date = Date()) -> TimeInterval { max(0, now.timeIntervalSince(dataAsOf)) }

    /// When the shown forecast counts as fresh: Open-Meteo's download time, or `dataAsOf` when NWS or
    /// MET Norway is the shown source (and when an older saved report has no `forecastAsOf`).
    public var freshnessDate: Date {
        switch forecastMode {
        case .nwsOnly, .metNorwayOnly:
            return dataAsOf
        default:
            return forecastAsOf ?? dataAsOf
        }
    }

    /// Stale Open-Meteo model curves stay off the comparison card.
    public var suppressesOpenMeteoModels: Bool {
        if let forecastMode, forecastMode != .blend { return true }
        return openMeteoDegraded == true && isOfflineFallback
    }

    /// How old the shown forecast is at `now` (seconds).
    public func freshnessAge(at now: Date = Date()) -> TimeInterval { max(0, now.timeIntervalSince(freshnessDate)) }

    /// Alerts that haven't ended yet at `now` (display-time filter; the parser already drops ended ones).
    public func activeAlerts(at now: Date = Date()) -> [WeatherAlert] { alerts.filter { $0.isActive(at: now) } }

    /// The alert the dropdown or a notification asked to open. Nil once it has ended, or while nothing is asked for.
    public func activeAlert(id: String?, at now: Date = Date()) -> WeatherAlert? {
        guard let id else { return nil }
        return activeAlerts(at: now).first { $0.id == id }
    }

    /// Hourly entries from the current hour onward.
    public func upcomingHours(from now: Date = Date(), count: Int = 24) -> [HourlyForecast] {
        let start = now.addingTimeInterval(-3600)
        return Array(hourly.filter { $0.time > start }.prefix(count))
    }

    /// The city's own calendar: "today" is the date there, not where the Mac is.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// The row for the city's date at `now`, never just the first one: a forecast downloaded before midnight
    /// still starts with yesterday, for up to 3 hours (12 on a saved copy). Nil when there's no row for that
    /// date, so another day's high can't pass for today's.
    public func today(at now: Date) -> DailyForecast? {
        daily.first { calendar.isDate($0.date, inSameDayAs: now) }
    }
    public var today: DailyForecast? { today(at: Date()) }

    /// The row for the city's next date.
    public func tomorrow(at now: Date) -> DailyForecast? {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)).flatMap { today(at: $0) }
    }

    /// The rows from today on, for lists that start with today. A saved forecast whose days are all over comes
    /// back whole: it still has something to show, under its own dates.
    public func upcomingDays(from now: Date = Date()) -> [DailyForecast] {
        let start = calendar.startOfDay(for: now)
        let ahead = daily.filter { $0.date >= start }
        return ahead.isEmpty ? daily : ahead
    }

    /// The backup sources name an hour by its start. Open-Meteo names it by its END, so there at 9:30 the hour under
    /// way is the 10 AM entry, and the 9 AM one just ended.
    var namesHoursByStart: Bool { forecastMode == .nwsOnly || forecastMode == .metNorwayOnly }

    private func end(of hour: HourlyForecast) -> Date { namesHoursByStart ? hour.time.addingTimeInterval(3600) : hour.time }

    /// The hours that aren't over yet, the one under way first.
    public func remainingHours(at now: Date) -> [HourlyForecast] { hourly.filter { end(of: $0) > now } }

    /// The hours of the city's day at `now` that aren't over yet, the one under way first. An hour belongs to the
    /// day it ends in, as in `ForecastBlender.raiseDailyChances`, so the last one is the hour that ends at midnight.
    public func remainingHoursToday(at now: Date) -> [HourlyForecast] {
        guard let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return [] }
        return remainingHours(at: now).filter { end(of: $0) <= midnight }
    }

    /// The entry for the hour under way. Nil when the forecast has none for it.
    public func hourUnderWay(at now: Date) -> HourlyForecast? {
        hourly.first { end(of: $0) > now && end(of: $0) <= now.addingTimeInterval(3600) }
    }

    /// The pressure now: the current reading while it's under an hour old, then the hour under way's.
    public func pressure(at now: Date) -> Double? {
        let reading = now.timeIntervalSince(current.time) < 3600 ? current.pressure : nil
        return reading ?? hourUnderWay(at: now)?.pressure ?? current.pressure
    }

    /// Short nowcast like "Rain stopping in about 30 min", from 15-minute data.
    public var nowcastSummary: String? { nowcastSummary(at: current.time) }
    /// The nowcast line as of `now` (the briefing notification passes the real time, like the rain
    /// notification does, so the two give the same start time). Rain that goes on past the last quarter is
    /// "continuing" for as long as the quarters reach, and no longer (`RainTiming.nowcastLine`).
    public func nowcastSummary(at now: Date) -> String? {
        RainTiming.nowcastLine(minutely, now: now, temperature: current.temperature, kind: nowcastKind(at: now))
    }

    /// The code of what the 15-minute forecast starts or stops.
    func nowcastCode(at now: Date) -> Int {
        Nowcast.wetCode(current: current.weatherCode, hours: hourly.map { ($0.time, $0.weatherCode) },
                        temperature: current.temperature, now: now)
    }

    /// "Rain", "Snow"…: that code in a word, for the nowcast line and for the notification.
    func nowcastKind(at now: Date) -> String { Nowcast.kind(nowcastCode(at: now)) }
}

extension WeatherReport {
    private enum CodingKeys: String, CodingKey {
        case location, fetchedAt, timeZoneIdentifier, current, hourly, daily, minutely, alerts
        case airQuality, sources, nwsOffice, dataAsOf, isOfflineFallback, forecastAsOf, fallbackCause
        case nwsGridID, earlierOutlook, severeOutlooks, modelSeries, forecastMode, winterStorm
        case nwsAsOf, metAsOf, openMeteoDegraded, sourceNotice, alertCheck, officialObservation
        case observedNow, observedHourlyTemperatures
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        location = try c.decode(WeatherLocation.self, forKey: .location)
        fetchedAt = try c.decode(Date.self, forKey: .fetchedAt)
        timeZoneIdentifier = try c.decode(String.self, forKey: .timeZoneIdentifier)
        current = try c.decode(CurrentConditions.self, forKey: .current)
        hourly = try c.decode([HourlyForecast].self, forKey: .hourly)
        daily = try c.decode([DailyForecast].self, forKey: .daily)
        minutely = try c.decodeIfPresent([MinutelyPrecipitation].self, forKey: .minutely) ?? []
        alerts = try c.decodeIfPresent([WeatherAlert].self, forKey: .alerts) ?? []
        airQuality = try c.decodeIfPresent(AirQuality.self, forKey: .airQuality)
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? []
        nwsOffice = try c.decodeIfPresent(String.self, forKey: .nwsOffice)
        dataAsOf = try c.decodeIfPresent(Date.self, forKey: .dataAsOf) ?? fetchedAt
        isOfflineFallback = try c.decodeIfPresent(Bool.self, forKey: .isOfflineFallback) ?? false
        forecastAsOf = try c.decodeIfPresent(Date.self, forKey: .forecastAsOf)
        fallbackCause = try c.decodeIfPresent(FallbackCause.self, forKey: .fallbackCause)
        nwsGridID = try c.decodeIfPresent(String.self, forKey: .nwsGridID)
        earlierOutlook = try c.decodeIfPresent(ForecastSnapshot.self, forKey: .earlierOutlook)
        severeOutlooks = try c.decodeIfPresent([SevereOutlook].self, forKey: .severeOutlooks) ?? []
        modelSeries = try c.decodeIfPresent([ModelSeries].self, forKey: .modelSeries) ?? []
        forecastMode = try c.decodeIfPresent(ForecastMode.self, forKey: .forecastMode)
        winterStorm = try c.decodeIfPresent(WinterStormTotal.self, forKey: .winterStorm)
        nwsAsOf = try c.decodeIfPresent(Date.self, forKey: .nwsAsOf)
        metAsOf = try c.decodeIfPresent(Date.self, forKey: .metAsOf)
        openMeteoDegraded = try c.decodeIfPresent(Bool.self, forKey: .openMeteoDegraded)
        sourceNotice = try c.decodeIfPresent(String.self, forKey: .sourceNotice)
        alertCheck = (try? c.decodeIfPresent(AlertCheck.self, forKey: .alertCheck)) ?? nil
        officialObservation = (try? c.decodeIfPresent(OfficialObservationBadge.self, forKey: .officialObservation)) ?? nil
        observedNow = (try? c.decodeIfPresent(ObservedNow.self, forKey: .observedNow)) ?? nil
        observedHourlyTemperatures = (try? c.decodeIfPresent([HourlyValue].self, forKey: .observedHourlyTemperatures)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(location, forKey: .location)
        try c.encode(fetchedAt, forKey: .fetchedAt)
        try c.encode(timeZoneIdentifier, forKey: .timeZoneIdentifier)
        try c.encode(current, forKey: .current)
        try c.encode(hourly, forKey: .hourly)
        try c.encode(daily, forKey: .daily)
        try c.encode(minutely, forKey: .minutely)
        try c.encode(alerts, forKey: .alerts)
        try c.encodeIfPresent(airQuality, forKey: .airQuality)
        try c.encode(sources, forKey: .sources)
        try c.encodeIfPresent(nwsOffice, forKey: .nwsOffice)
        try c.encode(dataAsOf, forKey: .dataAsOf)
        try c.encode(isOfflineFallback, forKey: .isOfflineFallback)
        try c.encodeIfPresent(forecastAsOf, forKey: .forecastAsOf)
        try c.encodeIfPresent(fallbackCause, forKey: .fallbackCause)
        try c.encodeIfPresent(nwsGridID, forKey: .nwsGridID)
        try c.encodeIfPresent(earlierOutlook, forKey: .earlierOutlook)
        try c.encode(severeOutlooks, forKey: .severeOutlooks)
        try c.encode(modelSeries, forKey: .modelSeries)
        try c.encodeIfPresent(forecastMode, forKey: .forecastMode)
        try c.encodeIfPresent(winterStorm, forKey: .winterStorm)
        try c.encodeIfPresent(nwsAsOf, forKey: .nwsAsOf)
        try c.encodeIfPresent(metAsOf, forKey: .metAsOf)
        try c.encodeIfPresent(openMeteoDegraded, forKey: .openMeteoDegraded)
        try c.encodeIfPresent(sourceNotice, forKey: .sourceNotice)
        try c.encodeIfPresent(alertCheck, forKey: .alertCheck)
        try c.encodeIfPresent(officialObservation, forKey: .officialObservation)
        try c.encodeIfPresent(observedNow, forKey: .observedNow)
        try c.encodeIfPresent(observedHourlyTemperatures, forKey: .observedHourlyTemperatures)
    }
}

/// A geocoding search result.
public struct PlaceSearchResult: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var name: String
    public var admin1: String?
    public var country: String?
    public var countryCode: String?
    public var coordinate: Coordinate
    public var timeZoneIdentifier: String?
    public var population: Int?
    /// GeoNames feature code ("PPLA2" city, "AIRP" airport, "PCLI"/"PCLIX" country…), when given.
    public var featureCode: String?

    public init(id: Int, name: String, admin1: String?, country: String?, countryCode: String?,
                coordinate: Coordinate, timeZoneIdentifier: String?, population: Int?, featureCode: String? = nil) {
        self.id = id; self.name = name; self.admin1 = admin1; self.country = country
        self.countryCode = countryCode; self.coordinate = coordinate
        self.timeZoneIdentifier = timeZoneIdentifier; self.population = population
        self.featureCode = featureCode
    }

    public var isAirport: Bool { featureCode.map { $0 == "AIRP" || $0 == "AIRF" } ?? false }
    /// A whole country or dependency (PCL*), or a first-order division of one: never a "city".
    public var isCountryLevel: Bool { featureCode.map { $0.hasPrefix("PCL") || $0 == "TERR" || $0 == "ADM0" } ?? false }

    /// "Airport · Sint Maarten", "New York, United States", "Country".
    public var subtitle: String {
        let place = [admin1, country ?? countryCode.flatMap { Locale(identifier: "en_US").localizedString(forRegionCode: $0) }]
            .compactMap { $0 }.joined(separator: ", ")
        let kind = isAirport ? "Airport" : (isCountryLevel ? "Country or territory" : nil)
        return [kind, place.isEmpty ? nil : place].compactMap { $0 }.joined(separator: " · ")
    }

    public var asLocation: WeatherLocation {
        WeatherLocation(name: name, region: admin1, country: country, coordinate: coordinate,
                        timeZoneIdentifier: timeZoneIdentifier, countryCode: countryCode)
    }
}
