import Foundation

/// One answer to "is it raining, and when does that change?" (dropdown review, Oct 17). The headline,
/// the dropdown's rain card, the radar header and the main window all format this one result, so they
/// can never name different times (before: the headline used PoP < 40 % and the hour's start, the card
/// PoP < 30 % and the hour's end, and they said "8 PM" and "12 AM" for the same data).
///
/// Rules:
/// * The 15-minute nowcast wins when it has a line ("Rain stopping in about 20 min").
/// * When the nowcast has no line (dry, or a single blip), the hours it covers to their end are not used:
///   the nowcast is the better source there. How far it covers is what it has, and nothing is assumed past
///   its last quarter: the 8 quarters Skyline asks for (`Endpoints.nowcastQuarters`) end 90 to 105 minutes
///   out, which is always the hour under way and, from a quarter past, the hour after it. An hour that runs
///   past the last quarter keeps its hourly chance, because the nowcast has seen only part of it. (The rule
///   used to wait for 2 hours of quarters, which a request for 8 never returns, so it never ran.)
/// * An hour is wet when its chance is at least `wetPoP` or its icon is precipitation; rain "ends" only
///   when `dryHoursToEnd` dry hours follow in a row (a one-hour lull before 50 % isn't the end).
/// * MET Norway gives no chances, so there an hour with a precipitation icon or a measurable amount is a
///   likely one, with no number to print.
/// * "No rain expected" needs a chance or an amount for every hour it speaks for, and no precipitation icon
///   among them. Without one the line says the chance is unavailable.
/// * The word is what falls: snow, sleet and freezing rain are never called rain.
/// * Hours are named by their END time, the same as the hourly row's columns (Brian, Oct 17): an hourly
///   value at T covers the hour ending at T, so "ending around 11 PM" means the 11 PM column is the last
///   wet one, and "likely around 10 PM" names the 10 PM column.
public enum RainTiming {
    public static let wetPoP = 30.0
    public static let likelyPoP = 40.0
    public static let dryHoursToEnd = 2
    public static let horizonHours = 12.0

    public enum Kind: Equatable, Sendable {
        case nowcast(String)
        /// Raining now; the last wet hour ends at `at`.
        case ending(at: Date)
        /// Raining now, but the hour under way is already dry by the hourly forecast.
        case endingSoon
        case continuing
        /// Not raining now; `at` is the end of the first likely hour. `pop` is nil when the source has no chances.
        case starting(at: Date, pop: Int?, kind: String)
        /// The hour under way is already likely.
        case likelyNow(pop: Int?, kind: String)
        case chance(peak: Int, kind: String)
        case none(kind: String)
        /// Some of the hours ahead have neither a chance nor an amount, so there's no telling.
        case unavailable(kind: String)
    }

    public struct Result: Equatable, Sendable {
        public var kind: Kind
        /// "Rain", "Light Drizzle"… (the current condition, for the raining-now wording).
        public var condition: String
        /// True for the rain sentences (nowcast, ending, continuing, starting, likely now); false for the
        /// "small chance" / "no rain" lines, which the headline replaces with its sky-change sentence.
        public var isRain: Bool {
            switch kind {
            case .chance, .none, .unavailable: false
            default: true
            }
        }
        /// The hours ahead say nothing about rain, so there is no sentence to give beyond "unavailable".
        var isUnavailable: Bool {
            if case .unavailable = kind { return true }
            return false
        }
    }

    /// The hour's chance as the hourly row prints it, a whole percent. The rules below compare this number and
    /// not the raw one: at 39.6 the row said 40% under a rain icon while the line skipped that hour as "under
    /// 40" and named the next one ("Rain likely around 1 AM (47%)").
    static func shownChance(_ h: HourlyForecast) -> Double? { h.precipitationProbability.map { $0.rounded() } }

    static func isWet(_ h: HourlyForecast) -> Bool {
        (shownChance(h) ?? 0) >= wetPoP || h.condition.isPrecipitation || isMeasurableWithoutAChance(h)
    }

    static func isLikely(_ h: HourlyForecast) -> Bool {
        shownChance(h).map { $0 >= likelyPoP } ?? (h.condition.isPrecipitation || isMeasurableWithoutAChance(h))
    }

    private static func isMeasurableWithoutAChance(_ h: HourlyForecast) -> Bool {
        h.precipitationProbability == nil && (h.precipitation ?? 0) >= ForecastRainRules.amountMillimetres
    }

    /// What falls in this hour, for a sentence. The icon says; a chance beside a dry icon goes by temperature.
    static func word(_ h: HourlyForecast) -> String {
        h.condition.precipitationWord ?? word(temperatures: [h.temperature])
    }

    /// What could fall at these temperatures: snow when it stays at or below freezing, rain when it stays too
    /// warm for snow, and either one in between.
    static func word(temperatures: [Double]) -> String {
        guard let low = temperatures.min(), let high = temperatures.max(),
              low <= ForecastBlender.snowToRainAbove else { return "rain" }
        return high <= 0 ? "snow" : "rain or snow"
    }

    private static let quarter: TimeInterval = 15 * 60

    /// The end of the stretch the 15-minute forecast covers from `now` without a gap: the last quarter of the
    /// unbroken run that starts with the quarter under way. Nil when that quarter is missing. Each value covers
    /// the 15 minutes ending at its time, so a list that skips one has said nothing about that quarter hour.
    static func nowcastCoveredUntil(_ minutely: [MinutelyPrecipitation], now: Date) -> Date? {
        let quarters = Nowcast.quarters(minutely, now: now)
        guard var last = quarters.first?.time, last <= now.addingTimeInterval(quarter) else { return nil }
        for next in quarters.dropFirst() {
            guard next.time.timeIntervalSince(last) <= quarter else { break }
            last = next.time
        }
        return last
    }

    /// The stretch a sentence may speak for on the nowcast alone, in words that follow "the next": no more than
    /// it has. "90 minutes" for the 8 quarters Skyline asks for, which end 90 to 105 minutes out; "2 hours" only
    /// for a nowcast that reaches them.
    static func nowcastWindow(_ minutely: [MinutelyPrecipitation], now: Date) -> String {
        let reach = nowcastCoveredUntil(minutely, now: now)?.timeIntervalSince(now) ?? 0
        if reach >= 120 * 60 { return "2 hours" }
        if reach >= 90 * 60 { return "90 minutes" }
        if reach >= 60 * 60 { return "hour" }
        if reach >= 30 * 60 { return "30 minutes" }
        return "few minutes"
    }

    /// The 15-minute forecast's own line ("Rain stopping in about 20 min"). Nil when it has none.
    ///
    /// It is `Nowcast.summary`'s but for one thing. Rain that doesn't stop within the quarters there are is
    /// "continuing for the next 2 hours" there, however far they reach, and the 8 Skyline asks for reach 90 to 105
    /// minutes. Here it continues for the stretch they do cover: "Rain continuing for the next 90 minutes".
    static func nowcastLine(_ minutely: [MinutelyPrecipitation], now: Date, temperature: Double, kind: String? = nil) -> String? {
        guard let line = Nowcast.summary(minutely, now: now, temperature: temperature, kind: kind) else { return nil }
        let claimed = "2 hours"
        guard line.hasSuffix("continuing for the next \(claimed)") else { return line }
        return String(line.dropLast(claimed.count)) + nowcastWindow(minutely, now: now)
    }

    /// nil when there's no nowcast line and no hourly data at all.
    public static func next(_ report: WeatherReport, now: Date) -> Result? {
        let condition = report.current.condition.description
        if let s = report.nowcastSummary(at: now) { return Result(kind: .nowcast(s), condition: condition) }
        let ahead = report.hourly.filter { $0.time > now && $0.time <= now.addingTimeInterval(horizonHours * 3600) }
            .sorted { $0.time < $1.time }
        guard !ahead.isEmpty else { return nil }
        // The nowcast has no line, so it is dry (or a single blip) for as far as it reaches. An hour it covers to
        // its end is its call. One that runs past its last quarter is the hourly forecast's: the nowcast has seen
        // only part of it.
        let covered = nowcastCoveredUntil(report.minutely, now: now)
        func isSettled(_ hour: HourlyForecast) -> Bool { covered.map { end(of: hour, in: report) <= $0 } ?? false }
        if report.current.condition.isPrecipitation {
            // The header still says rain and the quarter under way is dry: it's easing. An hour the nowcast has
            // settled counts as dry, so two of them in a row are "ending soon" whatever their hourly chance.
            func staysWet(_ hour: HourlyForecast) -> Bool { !isSettled(hour) && isWet(hour) }
            for i in ahead.indices where !staysWet(ahead[i]) {
                let run = ahead[i..<min(ahead.count, i + dryHoursToEnd)]
                guard run.allSatisfy({ !staysWet($0) }) else { continue }
                if i == 0 { return Result(kind: .endingSoon, condition: condition) }
                return Result(kind: .ending(at: ahead[i - 1].time), condition: condition)
            }
            return Result(kind: .continuing, condition: condition)
        }
        let usable = ahead.filter { !isSettled($0) }
        guard let wet = usable.first(where: isLikely) else { return Result(kind: unlikely(usable), condition: condition) }
        let pop = wet.precipitationProbability.map { Int($0.rounded()) }
        let kind = capitalized(word(wet))
        // The backup sources name hours by their start, so there the hour under way is never one of these.
        let isNow = wet.time == report.hourUnderWay(at: now)?.time
        return Result(kind: isNow ? .likelyNow(pop: pop, kind: kind) : .starting(at: wet.time, pop: pop, kind: kind),
                      condition: condition)
    }

    /// When the hour is over. The blend names an hour by its end; the backup sources name it by its start.
    private static func end(of hour: HourlyForecast, in report: WeatherReport) -> Date {
        report.namesHoursByStart ? hour.time.addingTimeInterval(3600) : hour.time
    }

    /// No hour is likely to be wet: a small chance, none, or no telling.
    private static func unlikely(_ hours: [HourlyForecast]) -> Kind {
        let icon = hours.first { $0.condition.isPrecipitation }
        let highest = hours.max { ($0.precipitationProbability ?? -1) < ($1.precipitationProbability ?? -1) }
        if let highest, let peak = highest.precipitationProbability.map({ Int($0.rounded()) }),
           peak >= HourlyDisplay.popCutoff || icon != nil {
            return .chance(peak: peak, kind: word(icon ?? highest))
        }
        let kind = word(temperatures: hours.map(\.temperature))
        let isKnown = !hours.isEmpty && hours.allSatisfy { $0.precipitationProbability != nil || $0.precipitation != nil }
        return isKnown ? .none(kind: kind) : .unavailable(kind: kind)
    }

    static func capitalized(_ word: String) -> String { word.prefix(1).uppercased() + word.dropFirst() }

    /// The one sentence (no final period), e.g. "Rain ending around 11 PM".
    public static func sentence(_ r: Result, hourLabel: (Date) -> String) -> String {
        switch r.kind {
        case .nowcast(let s): s
        case .ending(let at): "\(r.condition) ending around \(hourLabel(at))"
        case .endingSoon: "\(r.condition) ending soon"
        case .continuing: "\(r.condition) continuing for the next 12 hours"
        case let .starting(at, pop, kind): "\(kind) likely around \(hourLabel(at))" + percent(pop)
        case let .likelyNow(pop, kind): "\(kind) likely now" + percent(pop)
        case let .chance(peak, kind): "Small chance of \(kind)\(percent(peak)) in the next 12 hours"
        case .none(let kind): "No \(kind) expected in the next 12 hours"
        case .unavailable(let kind): "Chance of \(kind) unavailable right now"
        }
    }

    private static func percent(_ pop: Int?) -> String { pop.map { " (\($0)%)" } ?? "" }

    public static func text(_ report: WeatherReport, now: Date, hourLabel: (Date) -> String) -> String? {
        next(report, now: now).map { sentence($0, hourLabel: hourLabel) }
    }
}

/// When a precipitation chance is printed (hourly row and daily rows): one cutoff for the number and
/// for the icon. `ForecastBlender.reconcile` drops a precipitation icon below the same cutoff, and a
/// precipitation icon always gets its number, so you never see a rain icon without a % (dropdown review).
public enum HourlyDisplay {
    public static let popCutoff = 20

    public static func popText(probability: Double?, isPrecipitationIcon: Bool) -> String? {
        guard let probability else { return nil }
        let p = Int(probability.rounded())
        return p >= popCutoff || isPrecipitationIcon ? "\(p)%" : nil
    }

    public static func popText(_ hour: HourlyForecast) -> String? {
        popText(probability: hour.precipitationProbability, isPrecipitationIcon: hour.condition.isPrecipitation)
    }

    public static func popText(_ day: DailyForecast) -> String? {
        popText(probability: day.precipitationProbability, isPrecipitationIcon: day.condition.isPrecipitation)
    }

    /// Caption under a daily icon. Snowfall total only for a snow icon with at least 0.5 cm; every other
    /// icon uses `popText` (a missing probability stays blank, including when models still have snow).
    public static func dailyCaption(weatherCode: Int, snowfallSum: Double?, precipitationProbability: Double?,
                                     units: DisplayUnits, winter: WinterDayDisplay? = nil) -> DailyPrecipCaption? {
        let condition = WeatherCondition(wmoCode: weatherCode)
        if let winter {
            if let ice = winter.iceMm, ice >= WinterConstants.iceMinMm,
               winter.kind == .freezingRain || winter.kind == .sleet {
                return .ice(WinterDisplay.iceCaption(millimetres: ice, units: units))
            }
            if (winter.kind == .rainSnow || winter.kind == .sleet || winter.kind == .freezingRain),
               (snowfallSum ?? 0) >= WinterConstants.stormDayMinCm {
                return .mix(units.snowString(snowfallSum) + " mix")
            }
            if winter.kind == .snow, (snowfallSum ?? 0) >= WinterConstants.stormDayMinCm,
               condition.category != .snow {
                return .snow(units.snowString(snowfallSum) + " snow")
            }
        }
        if condition.category == .snow, (snowfallSum ?? 0) >= 0.5 {
            return .snow(units.snowString(snowfallSum) + " snow")
        }
        return popText(probability: precipitationProbability, isPrecipitationIcon: condition.isPrecipitation)
            .map { .chance($0) }
    }

    public static func dailyCaption(_ day: DailyForecast, units: DisplayUnits) -> DailyPrecipCaption? {
        dailyCaption(weatherCode: day.weatherCode, snowfallSum: day.snowfallSum,
                     precipitationProbability: day.precipitationProbability, units: units, winter: day.winter)
    }

    /// The chance a daily row prints, worked out when the row is drawn. Today's is the highest among today's
    /// hours that aren't over yet. The stored value was raised to the wettest hour when the forecast was
    /// downloaded (`ForecastBlender.raiseDailyChances`) and keeps the daily models' whole-day number, so by
    /// evening the row could say 80% over an hourly row with nothing above 20%. Every other day, and a today
    /// whose remaining hours give no chance (MET Norway, or a forecast that has run out of hours), keeps the
    /// stored value. The report itself is never changed.
    public static func rowChance(_ day: DailyForecast, in report: WeatherReport, now: Date) -> Double? {
        guard DailyDateLabel.isToday(day: day.date, now: now, timeZone: report.timeZone) else {
            return day.precipitationProbability
        }
        return report.remainingHoursToday(at: now).compactMap(\.precipitationProbability).max()
            ?? day.precipitationProbability
    }

    /// The caption under a daily row's icon in the 10-day card and the dropdown: `dailyCaption` with the
    /// chance from `rowChance`, so a snow or ice amount still wins and only Today's percent follows the clock.
    public static func dailyCaption(_ day: DailyForecast, in report: WeatherReport, units: DisplayUnits,
                                     now: Date) -> DailyPrecipCaption? {
        dailyCaption(weatherCode: day.weatherCode, snowfallSum: day.snowfallSum,
                     precipitationProbability: rowChance(day, in: report, now: now), units: units, winter: day.winter)
    }

    public static func dailyCaption(_ day: WidgetSnapshot.Day, units: DisplayUnits) -> DailyPrecipCaption? {
        dailyCaption(weatherCode: day.weatherCode, snowfallSum: day.snowfallSum,
                     precipitationProbability: day.precipitationProbability, units: units,
                     winter: day.winterDisplay)
    }
}

/// What the 10-day card, the dropdown and the large widget print under the daily icon.
public enum DailyPrecipCaption: Equatable, Sendable {
    case chance(String)
    case snow(String)
    case mix(String)
    case ice(String)

    public var text: String {
        switch self {
        case .chance(let text), .snow(let text), .mix(let text), .ice(let text): return text
        }
    }

    /// False for a percent, true for a snow, mix or ice amount ("0.6 in snow"), which is about twice as wide.
    public var isAmount: Bool {
        if case .chance = self { return false }
        return true
    }

    /// VoiceOver. A snow amount is `Snow, 0.6 in` — the unit string once, not the visible word again.
    public var accessibilityLabel: String { spoken(iceFromNow: false) }

    /// `iceFromNow` adds "from now" for today's partial ice. The visible caption stays inside 12 characters.
    public func spoken(iceFromNow: Bool) -> String {
        switch self {
        case .chance(let text):
            return text
        case .snow(let text):
            let amount = text.hasSuffix(" snow") ? String(text.dropLast(" snow".count)) : text
            return "Snow, \(amount)"
        case .mix(let text):
            let amount = text.hasSuffix(" mix") ? String(text.dropLast(" mix".count)) : text
            return "Rain and snow mix, \(amount) of snow"
        case .ice(let text):
            let amount = text.hasSuffix(" ice") ? String(text.dropLast(" ice".count)) : text
            return iceFromNow ? "Ice from now, \(amount)" : "Ice, \(amount)"
        }
    }
}
