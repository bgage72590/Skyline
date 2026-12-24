import Foundation

/// Plain-language bits for the menu-bar dropdown (polish 3), kept here so they're testable.
public enum MenuSummary {
    /// The rain card's line: the shared `RainTiming` sentence (the headline and radar header use the same
    /// one). Nil when there's no nowcast line and no hourly data at all.
    public static func rainTiming(_ report: WeatherReport, now: Date, hourLabel: (Date) -> String) -> String? {
        RainTiming.text(report, now: now, hourLabel: hourLabel)
    }

    /// The rain card's icon: what's falling now, or what the next 2 hours bring. An umbrella when it's dry.
    public static func rainSymbol(_ report: WeatherReport, now: Date) -> String {
        guard report.current.condition.isPrecipitation || Briefing.rainDueSoon(report, now: now) else { return "umbrella" }
        return WeatherCondition(wmoCode: report.nowcastCode(at: now)).symbolName(isDay: report.current.isDay)
    }

    /// The title over today's chance: "Rain today", or "Snow today" and "Sleet today" when that's the day's icon.
    public static func chanceTitle(_ day: DailyForecast) -> String {
        let word = day.condition.category == .snow ? day.condition.precipitationWord : nil
        return RainTiming.capitalized(word ?? "rain") + " today"
    }

    /// Radar-header "Forecast" line: the exact same string as the menu bar. Never derived from HRRR tiles.
    public static func radarForecastLine(_ report: WeatherReport?, now: Date, hourLabel: (Date) -> String) -> String? {
        guard let report else { return nil }
        return rainTiming(report, now: now, hourLabel: hourLabel)
    }

    /// The next sunrise or sunset after `now` (today's or tomorrow's).
    public static func nextSunEvent(_ report: WeatherReport, now: Date) -> (isSunrise: Bool, time: Date)? {
        let events = report.daily.prefix(3).flatMap { d -> [(Bool, Date)] in
            [d.sunrise.map { (true, $0) }, d.sunset.map { (false, $0) }].compactMap { $0 }
        }
        return events.filter { $0.1 > now }.min { $0.1 < $1.1 }.map { (isSunrise: $0.0, time: $0.1) }
    }

    /// Plain words for relative humidity via the dew point (what people feel), e.g. "Muggy".
    public static func comfort(dewPointC: Double?) -> String? {
        guard let d = dewPointC else { return nil }
        switch d {
        case ..<10: return "Dry"
        case ..<16: return "Comfortable"
        case ..<20: return "Sticky"
        default: return "Muggy"
        }
    }

    /// "Feels like 72°" only when it differs from the air temperature by at least 3° in the units shown,
    /// compared before rounding (67.4 vs 67.6 °F printed "67°" and "Feels like 68°"). nil otherwise.
    public static let feelsLikeMinDifference = 3.0
    public static func feelsLikeText(temperature: Double, apparent: Double, units: DisplayUnits, withUnit: Bool = false) -> String? {
        abs(units.temperatureDelta(apparent - temperature)) >= feelsLikeMinDifference
            ? "Feels like \(units.temperatureString(apparent, withUnit: withUnit))" : nil
    }

    /// The wind tile's gust: the highest gust in the next 24 hours, labelled as such (it read as now).
    /// The number and its unit can't be split over two lines (`unbreakable`).
    public static func gustCaption(_ peakGust: String) -> String { "24-h peak " + unbreakable(peakGust) }

    /// Keeps a value and its unit on one line, so a tile's caption can't end with "mph" alone on a line of its
    /// own: a non-breaking space instead of each space, and a word joiner (U+2060, no width) after a slash,
    /// where "km/h" and "m/s" could otherwise be split.
    public static func unbreakable(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "\u{00A0}").replacingOccurrences(of: "/", with: "/\u{2060}")
    }

    /// The wind tile's caption, short enough for two lines of an 84-point tile in every unit:
    /// "SE · 24-h peak 50 mph". Just "from SE" or "24-h peak 50 mph" when the other half is missing.
    public static func windCaption(direction: Double?, peakGust: Double?, units: DisplayUnits) -> String {
        let gust = peakGust.map { gustCaption(units.speedString($0)) }
        guard let direction else { return gust ?? "" }
        let point = Compass.abbreviation(direction)
        return gust.map { "\(point) · \($0)" } ?? "from \(point)"
    }

    /// What VoiceOver reads for the wind tile's caption, with the words the short one leaves out:
    /// "from SE, 24-hour peak gust 50 mph".
    public static func windSpoken(direction: Double?, peakGust: Double?, units: DisplayUnits) -> String {
        [direction.map { "from \(Compass.abbreviation($0))" },
         peakGust.map { "24-hour peak gust \(units.speedString($0))" }].compactMap { $0 }.joined(separator: ", ")
    }

    /// A caption as plain words for VoiceOver: its two lines and its dot become commas, and the characters that
    /// only steer line breaks go.
    public static func plain(_ caption: String) -> String {
        caption.replacingOccurrences(of: "\u{2060}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\n", with: ", ")
            .replacingOccurrences(of: " · ", with: ", ")
    }

    /// The humidity tile's caption, on two lines: the dew point, then the comfort word it stands for
    /// ("Dew point 52°" over "comfortable"). The word alone under "89%" read as a contradiction, and the old
    /// "Comfortable · dew 52°" wrapped with its dot left at the end of the first line. The dew point has no
    /// unit letter, as before. Empty without a dew point.
    public static func humidityCaption(dewPointC: Double?, units: DisplayUnits) -> String {
        guard let dewPointC, let word = comfort(dewPointC: dewPointC) else { return "" }
        return unbreakable("Dew point \(units.temperatureString(dewPointC))") + "\n" + word.lowercased()
    }

    /// The UV tile's caption: the category, and the day's peak on a line of its own ("Moderate" over "max 7").
    /// "Very High · max 10" is wider than the tile, and wrapped with its dot left at the end of the first line.
    public static func uvCaption(index: Double, dayMax: Double?) -> String {
        UVScale.category(index) + (dayMax.map { "\nmax\u{00A0}\(Int($0.rounded()))" } ?? "")
    }

    // MARK: Alert row

    /// The dropdown's alert row: the first alert's name and how many more there are ("Flood Warning +2 more",
    /// the same words as the main window's banner). "+2 more" stays together when the name wraps.
    public static func alertTitle(event: String, count: Int) -> String {
        count > 1 ? "\(event) +\(count - 1)\u{00A0}more" : event
    }

    /// What VoiceOver reads for that row: "Flood Warning, and 2 more alerts".
    public static func alertAccessibilityLabel(event: String, count: Int) -> String {
        switch count - 1 {
        case ..<1: return event
        case 1: return "\(event), and 1 more alert"
        default: return "\(event), and \(count - 1) more alerts"
        }
    }

    // MARK: Daily rows

    /// What VoiceOver reads for one of the dropdown's daily rows: the date, the sky, what the caption under
    /// the icon says (a chance, or a snow or ice amount, as on the 10-day card), then the low and the high.
    public static func dailyRowSpoken(_ day: DailyForecast, label: DailyDateLabel, caption: DailyPrecipCaption?,
                                      units: DisplayUnits) -> String {
        let sky = WinterDisplay.conditionLabel(weatherCode: day.weatherCode, winter: day.winter,
                                               analysed: day.winterAnalysed == true) ?? day.condition.description
        var parts = [label.accessibility, sky]
        if let caption { parts.append(caption.spoken(iceFromNow: day.winter?.iceFromNow == true)) }
        parts.append(units.temperatureString(day.low, withUnit: true))
        parts.append(units.temperatureString(day.high, withUnit: true))
        return parts.joined(separator: ", ")
    }

    // MARK: Footer

    /// The "…" menu's unit item, named for what choosing it does: "Show °C" while the dropdown is in °F.
    /// It sat in the footer as a bare "°F" button, where one stray click changed a setting that syncs to
    /// every Mac.
    public static func unitToggleTitle(current: TemperatureUnit) -> String {
        "Show " + (current == .fahrenheit ? TemperatureUnit.celsius : TemperatureUnit.fahrenheit).label
    }

    // MARK: Other cities

    /// The dropdown lists this many other cities at most.
    public static let otherCitiesLimit = 5

    /// The number beside "Other cities": how many there are, or "5 of 15" when the list stops at the limit
    /// (a bare "5" read as "you have 5 other cities").
    public static func otherCitiesBadge(total: Int, limit: Int = otherCitiesLimit) -> String {
        total > limit ? "\(limit) of \(total)" : "\(total)"
    }

    /// The same for VoiceOver: "15 other cities, the first 5 listed".
    public static func otherCitiesSpoken(total: Int, limit: Int = otherCitiesLimit) -> String {
        let cities = total == 1 ? "1 other city" : "\(total) other cities"
        return total > limit ? "\(cities), the first \(limit) listed" : cities
    }

    /// The dropdown's amber row: SPC's Day-1 outlook at level 2 (Slight) or higher, still in force.
    /// "Severe storms possible tonight · level 2 of 5".
    public static let severeRowMinLevel = 2
    public static func severeRow(_ report: WeatherReport, now: Date) -> String? {
        guard let o = report.severeOutlooks
                .filter({ $0.day == 1 && $0.validUntil > now && ($0.risk.level ?? 0) >= severeRowMinLevel })
                .max(by: { $0.risk < $1.risk }),
              let level = o.risk.level else { return nil }
        return "Severe storms possible \(o.when(now: now, timeZone: report.timeZone)) · level \(level) of 5"
    }

    /// How old another city's row is, shown once it's stale ("45 min", "2 h"); nil while fresh.
    /// Age is the shown forecast (`freshnessAge`), not the oldest input.
    public static func rowAge(_ report: WeatherReport, now: Date, staleAfter: TimeInterval) -> String? {
        let age = report.freshnessAge(at: now)
        guard age >= staleAfter else { return nil }
        return age < 3600 ? "\(Int(age / 60)) min" : (age < 86400 ? "\(Int(age / 3600)) h" : "\(Int(age / 86400)) d")
    }

    /// Opening the dropdown refreshes (bypassing the 10-minute guard and the HTTP cache) when it's raining
    /// or rain is due within 2 hours and the data is at least `rainingRefreshAge` old: the nowcast changes fast.
    public static let rainingRefreshAge: TimeInterval = 5 * 60
    /// At most one forced refresh-on-open per this long, whether the last one worked or failed (CR #11
    /// M1: a source that keeps failing must not turn every open into a full refetch).
    public static let forcedOpenCooldown: TimeInterval = 3 * 60

    /// - Parameter lastForcedAttempt: when the last forced refresh-on-open for this place started.
    public static func refreshOnOpen(_ report: WeatherReport, now: Date, lastForcedAttempt: Date? = nil) -> Bool {
        if let last = lastForcedAttempt, now.timeIntervalSince(last) < forcedOpenCooldown { return false }
        let raining = report.current.condition.isPrecipitation || Briefing.rainDueSoon(report, now: now)
        return raining && primaryForecastAge(report, now: now) >= rainingRefreshAge
    }

    /// Age of the Open-Meteo forecast (the primary source), not the oldest input: an NWS copy kept from
    /// cache after a failure would otherwise make the report look old forever (CR #11 M1).
    public static func primaryForecastAge(_ report: WeatherReport, now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(report.forecastAsOf ?? report.dataAsOf))
    }
}

/// One small tile of the dropdown's grid: an icon and a title, a value, and a caption of at most two lines
/// (a line break in it is deliberate).
public struct MenuTile: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case wind, humidity, uv, rainToday, airQuality, sun, pressure
    }

    public var kind: Kind
    public var symbol: String
    public var title: String
    public var value: String
    public var caption: String
    /// The caption in full words for VoiceOver, where the short one drops some. Nil reads `caption` itself.
    public var spokenCaption: String?

    public var id: Kind { kind }

    public init(kind: Kind, symbol: String, title: String, value: String, caption: String = "",
                spokenCaption: String? = nil) {
        self.kind = kind
        self.symbol = symbol
        self.title = title
        self.value = value
        self.caption = caption
        self.spokenCaption = spokenCaption
    }

    /// The whole tile for VoiceOver: "Wind, 12 mph, from SE, 24-hour peak gust 50 mph".
    public var spoken: String {
        [title, value, spokenCaption ?? MenuSummary.plain(caption)].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension MenuSummary {
    /// The grid is 3 across and 2 down.
    public static let tileColumns = 3
    public static let tileLimit = 6

    /// The dropdown's tiles, in order: wind, humidity, UV, air quality, the next sunrise or sunset, and pressure
    /// with its 3-hour trend. A tile whose value the source doesn't give is left out. After dark the UV tile
    /// (always 0 then) makes way for today's chance of rain, and by day that chance only fills a gap left by
    /// another tile. The chance is the one the Today row prints (`HourlyDisplay.rowChance`).
    /// - Parameter timeLabel: formats a time as e.g. "6:42 AM" in the report's time zone.
    public static func tiles(_ report: WeatherReport, units: DisplayUnits, now: Date,
                             timeLabel: (Date) -> String) -> [MenuTile] {
        let current = report.current
        let today = report.today(at: now)
        let rain: MenuTile? = today.flatMap { day in
            HourlyDisplay.rowChance(day, in: report, now: now).map {
                MenuTile(kind: .rainToday, symbol: "drop.fill", title: chanceTitle(day), value: "\(Int($0.rounded()))%")
            }
        }
        let uv: MenuTile? = current.uvIndex.map {
            MenuTile(kind: .uv, symbol: "sun.max.fill", title: "UV", value: "\(Int($0.rounded()))",
                     caption: uvCaption(index: $0, dayMax: today?.uvIndexMax))
        }
        // The gust is the highest in the 24 hours from the current reading, as on the main window's wind tile.
        let gust = Briefing.peak(report.hourly.compactMap { hour in hour.windGust.map { (hour.time, $0) } },
                                 from: current.time, hours: 24)
        var tiles = [MenuTile(kind: .wind, symbol: "wind", title: "Wind", value: units.speedString(current.windSpeed),
                              caption: windCaption(direction: current.windDirection, peakGust: gust?.value, units: units),
                              spokenCaption: windSpoken(direction: current.windDirection, peakGust: gust?.value,
                                                        units: units))]
        if let humidity = current.humidity {
            tiles.append(MenuTile(kind: .humidity, symbol: "humidity.fill", title: "Humidity",
                                  value: "\(Int(humidity.rounded()))%",
                                  caption: humidityCaption(dewPointC: current.dewPoint, units: units)))
        }
        if let third = current.isDay ? uv : (rain ?? uv) { tiles.append(third) }
        if let air = report.airQuality {
            tiles.append(MenuTile(kind: .airQuality, symbol: "aqi.medium", title: "Air quality", value: "\(air.usAQI)",
                                  caption: air.category))
        }
        if let sun = nextSunEvent(report, now: now) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = report.timeZone
            tiles.append(MenuTile(kind: .sun, symbol: sun.isSunrise ? "sunrise.fill" : "sunset.fill",
                                  title: sun.isSunrise ? "Sunrise" : "Sunset", value: timeLabel(sun.time),
                                  caption: calendar.isDate(sun.time, inSameDayAs: now) ? "today" : "tomorrow"))
        }
        if tiles.count < tileLimit, let pressure = report.pressure(at: now) {
            tiles.append(MenuTile(kind: .pressure, symbol: "gauge.with.dots.needle.50percent", title: "Pressure",
                                  value: units.pressureString(pressure),
                                  caption: PressureTrend.next(report, now: now)?.rawValue ?? ""))
        }
        if tiles.count < tileLimit, let rain, !tiles.contains(where: { $0.kind == .rainToday }) { tiles.append(rain) }
        return Array(tiles.prefix(tileLimit))
    }

    /// The tiles in rows of `tileColumns`, for a grid whose rows are each as tall as their tallest tile.
    public static func tileRows(_ tiles: [MenuTile], columns: Int = tileColumns) -> [[MenuTile]] {
        guard columns > 0 else { return [] }
        return stride(from: 0, to: tiles.count, by: columns).map { Array(tiles[$0..<min($0 + columns, tiles.count)]) }
    }
}
