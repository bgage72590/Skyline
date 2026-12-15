import Foundation

/// Names the on-device model, and a future cloud model, may call. The strings are the tool names.
public enum ForecastToolName: String, Sendable, Equatable, CaseIterable {
    case hourlyWindow
    case dailySummary
    case rainTiming
    case confidence
    case overnightLow
    case sky
    case wind
    case snowIce
    case humidity
    case daylight
    case uv
    /// The question is not one of the forecast topics. The reply says so; it does not quote another fact.
    case unsupported
}

/// Arguments every provider passes into the grounding tools. Out-of-range hours are clamped.
/// A day offset the forecast does not cover is reported as insufficient rather than shifted.
public struct ForecastToolArguments: Sendable, Equatable {
    public var dayOffset: Int
    public var startHour: Int
    public var hours: Int
    public var dayCount: Int

    /// Which reading the tool should speak: "sunny", "clear", "cloudy", "snow", "ice", "nicest", "weekend", and so on.
    public var focus: String

    public init(dayOffset: Int = 0, startHour: Int = 0, hours: Int = 6, dayCount: Int = 1, focus: String = "") {
        self.dayOffset = dayOffset
        self.startHour = startHour
        self.hours = hours
        self.dayCount = dayCount
        self.focus = focus
    }
}

/// One tool's reply. `text` is the only weather the model is allowed to quote.
public struct GroundingResult: Sendable, Equatable {
    public var toolName: String
    public var text: String
    public var canAnswer: Bool

    public init(toolName: String, text: String, canAnswer: Bool) {
        self.toolName = toolName
        self.text = text
        self.canAnswer = canAnswer
    }
}

/// The forecast slice Ask Skyline is allowed to read. Built by the app for the selected location.
public struct ForecastGroundingSnapshot: Sendable {
    public var report: WeatherReport
    public var units: DisplayUnits
    public var now: Date
    public var accuracy: AccuracyReport?

    public init(report: WeatherReport, units: DisplayUnits, now: Date, accuracy: AccuracyReport? = nil) {
        self.report = report
        self.units = units
        self.now = now
        self.accuracy = accuracy
    }
}

/// Thresholds the tools apply in code. The model quotes the resulting line; it does not decide them.
public enum ForecastRainRules {
    /// A hour at or above this chance, or `amountMillimetres`, counts as rain in the window.
    public static let chancePercent = 30.0
    public static let amountMillimetres = 0.2
}

public enum ForecastJacketRules {
    public static let feelsFahrenheit = 60.0
    public static let feelsCelsius = 15.0
    /// 20 mph, compared in km/h so the display unit does not change the decision.
    public static let strongWindKmh = 32.18688
}

public enum ForecastOutdoorRules {
    public static let maxRainChance = 40.0
    public static let maxRainMillimetres = 2.0
    public static let maxWindKmh = 40.0
    public static let minHighCelsius = 8.0
    public static let maxHighCelsius = 32.0
    public static let mildHighCelsius = 21.0
}

public enum ForecastToolCatalog {
    public static let resultCharacterBudget = 1200
    public static let preambleCharacterBudget = 2100
    public static let maxQuestionCharacters = 300

    public static func description(for tool: ForecastToolName) -> String {
        switch tool {
        case .hourlyWindow:
            "Blended hours for a short window, already in the user's units."
        case .dailySummary:
            "Blended daily forecast and the best outdoor day for the days you ask for."
        case .rainTiming:
            "When the blended forecast expects rain in a short window."
        case .confidence:
            "How much the models disagree, and how accurate Skyline has been here."
        case .overnightLow:
            "The overnight low and the hour it is reached."
        case .sky:
            "When the sky is sunny, clear, or cloudy."
        case .wind:
            "Wind speed and gusts for the hours you ask about."
        case .snowIce:
            "Snow and ice in the forecast, or that none is expected."
        case .humidity:
            "Humidity and dew point."
        case .daylight:
            "Sunrise and sunset."
        case .uv:
            "The UV index, or that this forecast has none."
        case .unsupported:
            "The question is outside what Skyline can answer from this forecast."
        }
    }
}

/// Facts computed from the blended forecast, per-model series, and accuracy report.
/// Providers call this; they do not format weather themselves.
public enum ForecastGrounding {
    public static func call(name: String, arguments: ForecastToolArguments,
                            snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        guard let tool = ForecastToolName(rawValue: name) else {
            return insufficient(name, "Unknown tool.")
        }
        return call(tool: tool, arguments: arguments, snapshot: snapshot)
    }

    public static func call(tool: ForecastToolName, arguments: ForecastToolArguments,
                            snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        switch tool {
        case .hourlyWindow: return hourlyWindow(arguments, snapshot)
        case .dailySummary: return dailySummary(arguments, snapshot)
        case .rainTiming: return rainTiming(arguments, snapshot)
        case .confidence: return confidence(arguments, snapshot)
        case .overnightLow: return overnightLow(arguments, snapshot)
        case .sky: return sky(arguments, snapshot)
        case .wind: return wind(arguments, snapshot)
        case .snowIce: return snowIce(arguments, snapshot)
        case .humidity: return humidity(arguments, snapshot)
        case .daylight: return daylight(arguments, snapshot)
        case .uv: return uv(arguments, snapshot)
        case .unsupported:
            return GroundingResult(toolName: tool.rawValue, text: ForecastAssistantCopy.uncovered(), canAnswer: true)
        }
    }

    /// The sentence to show when the model does not return a usable phrasing of `result`.
    public static func displayText(_ result: GroundingResult) -> String {
        var text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "INSUFFICIENT: "
        if text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        return text
    }

    // MARK: Tools

    public static func hourlyWindow(_ arguments: ForecastToolArguments,
                                    _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        guard let window = resolveWindow(arguments, snapshot) else {
            return insufficient(ForecastToolName.hourlyWindow.rawValue, "That hour is outside this forecast.")
        }
        guard !window.hours.isEmpty else {
            return insufficient(ForecastToolName.hourlyWindow.rawValue, "No forecast hours in \(window.label).")
        }
        var lines = lead(snapshot)
        lines.append("\(snapshot.report.location.name). \(window.label).")
        lines.append(contentsOf: window.hours.map { hourLine($0, snapshot) })
        lines.append(jacketLine(window.hours, snapshot))
        return pack(ForecastToolName.hourlyWindow.rawValue, lines, canAnswer: true)
    }

    public static func dailySummary(_ arguments: ForecastToolArguments,
                                    _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        let days = resolveDays(arguments, snapshot)
        if arguments.focus == "weekend", days.isEmpty {
            return pack(ForecastToolName.dailySummary.rawValue,
                        ["This forecast doesn't reach the weekend."], canAnswer: true)
        }
        if arguments.focus == "nicest" {
            guard !days.isEmpty else {
                return insufficient(ForecastToolName.dailySummary.rawValue, "No daily forecast for that day.")
            }
            var lines = lead(snapshot)
            if days.count > 1 {
                lines.append(outdoorLine(days, snapshot))
            } else {
                lines.append(dayLine(days[0], snapshot))
            }
            return pack(ForecastToolName.dailySummary.rawValue, lines, canAnswer: true)
        }
        guard !days.isEmpty else {
            return insufficient(ForecastToolName.dailySummary.rawValue, "No daily forecast for that day.")
        }
        var lines = lead(snapshot)
        let first = ForecastClock.weekday(days[0].date, snapshot.report.timeZone)
        let last = ForecastClock.weekday(days[days.count - 1].date, snapshot.report.timeZone)
        let span = days.count == 1 ? first : "\(first) through \(last)"
        lines.append("\(snapshot.report.location.name). \(span).")
        for day in days { lines.append(dayLine(day, snapshot)) }
        if days.count > 1 { lines.append(outdoorLine(days, snapshot)) }
        return pack(ForecastToolName.dailySummary.rawValue, lines, canAnswer: true)
    }

    public static func rainTiming(_ arguments: ForecastToolArguments,
                                  _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        guard let window = resolveWindow(arguments, snapshot) else {
            return insufficient(ForecastToolName.rainTiming.rawValue, "That hour is outside this forecast.")
        }
        guard !window.hours.isEmpty else {
            return insufficient(ForecastToolName.rainTiming.rawValue, "No forecast hours in \(window.label).")
        }
        var lines = lead(snapshot)
        lines.append("\(snapshot.report.location.name). \(window.label).")
        lines.append(contentsOf: window.hours.map { hourLine($0, snapshot) })
        lines.append(rainLine(window.hours, snapshot))
        if let quarter = minutelyLine(start: window.start, end: window.end, snapshot: snapshot) {
            lines.append(quarter)
        }
        return pack(ForecastToolName.rainTiming.rawValue, lines, canAnswer: true)
    }

    public static func confidence(_ arguments: ForecastToolArguments,
                                  _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        let offset = arguments.dayOffset
        guard (0...10).contains(offset) else {
            return insufficient(ForecastToolName.confidence.rawValue, "No daily forecast that far out.")
        }
        let days = resolveDays(ForecastToolArguments(dayOffset: offset, dayCount: 1), snapshot)
        guard let day = days.first else {
            return insufficient(ForecastToolName.confidence.rawValue, "No daily forecast for that day.")
        }
        let tz = snapshot.report.timeZone
        let units = snapshot.units
        let insight = ForecastInsight.confidence(
            day: day, hourly: snapshot.report.hourly, timeZone: tz, now: snapshot.now,
            hourLabel: { ForecastClock.hour($0, tz) },
            delta: { Int(units.temperatureDelta($0).rounded()) },
            modelSeries: snapshot.report.modelSeries
        )
        var lines = lead(snapshot)
        lines.append("\(snapshot.report.location.name). \(ForecastClock.weekday(day.date, tz)).")
        lines.append(insight.sentence)
        if let spread = day.highSpread {
            lines.append("Daily high spread \(Int(units.temperatureDelta(spread).rounded()))°.")
        }
        let sources = day.sources.filter { $0.weight > 0 && $0.high != nil }
        if sources.count >= 2 {
            let parts = sources.map { "\($0.name) \(units.temperatureString($0.high, withUnit: true))" }
            lines.append("Sources: \(parts.joined(separator: ", ")).")
        } else if sources.count == 1 {
            lines.append("Sources: only \(sources[0].name).")
        }
        if let models = modelSpreadLine(day: day.date, snapshot: snapshot) { lines.append(models) }
        lines.append(accuracyLine(snapshot))
        return pack(ForecastToolName.confidence.rawValue, lines, canAnswer: true)
    }

    /// Coldest air temperature from this evening (6 PM) through 8 AM. That is the overnight low,
    /// which is later than the evening jacket window.
    public static func overnightLow(_ arguments: ForecastToolArguments,
                                    _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        guard overnightWindow(arguments.dayOffset, snapshot) != nil else {
            return insufficient(ForecastToolName.overnightLow.rawValue, "No overnight low that far out.")
        }
        guard let low = overnightMinimum(arguments.dayOffset, snapshot) else {
            return insufficient(ForecastToolName.overnightLow.rawValue, "No overnight hours in this forecast.")
        }
        let units = snapshot.units
        let tz = snapshot.report.timeZone
        let line = "Overnight low \(units.temperatureString(low.temperature, withUnit: true)) at \(ForecastClock.hour(low.time, tz))."
        return pack(ForecastToolName.overnightLow.rawValue, lead(snapshot) + [line], canAnswer: true)
    }

    // MARK: Formatting

    static func hourLine(_ hour: HourlyForecast, _ snapshot: ForecastGroundingSnapshot) -> String {
        let units = snapshot.units
        let tz = snapshot.report.timeZone
        let feels: String
        if let apparent = hour.apparentTemperature {
            feels = "feels \(units.temperatureString(apparent, withUnit: true))"
        } else {
            feels = "feels n/a"
        }
        let pop = hour.precipitationProbability.map { "\(Int($0.rounded()))%" } ?? "n/a"
        let rain = units.precipitationString(hour.precipitation ?? 0)
        var line = "\(ForecastClock.hour(hour.time, tz)) \(units.temperatureString(hour.temperature, withUnit: true)) \(feels) rain \(pop) \(rain) wind \(units.speedString(hour.windSpeed)) \(hour.condition.description)"
        if let spread = hour.precipitationProbabilitySpread, spread >= 50 {
            line += " rain-spread \(Int(spread.rounded()))pts"
        }
        return line
    }

    struct JacketPick {
        var feelsC: Double
        var time: Date
        var windKmh: Double
        var under: Bool
        var strong: Bool
        var usedAir: Bool
        var threshold: Double
    }

    static func jacketPick(_ hours: [HourlyForecast], _ snapshot: ForecastGroundingSnapshot) -> JacketPick? {
        let units = snapshot.units
        let feels = hours.map { ($0.time, $0.apparentTemperature ?? $0.temperature) }
        guard let coolest = feels.min(by: { $0.1 < $1.1 }) else { return nil }
        let threshold = units.temperature == .fahrenheit ? ForecastJacketRules.feelsFahrenheit : ForecastJacketRules.feelsCelsius
        let wind = hours.compactMap(\.windSpeed).max() ?? 0
        return JacketPick(
            feelsC: coolest.1,
            time: coolest.0,
            windKmh: wind,
            under: units.temperature(coolest.1) < threshold,
            strong: wind >= ForecastJacketRules.strongWindKmh,
            usedAir: hours.contains { $0.apparentTemperature == nil },
            threshold: threshold
        )
    }

    static func jacketLine(_ hours: [HourlyForecast], _ snapshot: ForecastGroundingSnapshot) -> String {
        let units = snapshot.units
        let tz = snapshot.report.timeZone
        guard let pick = jacketPick(hours, snapshot) else { return "Jacket: no hours." }
        let note = pick.usedAir ? " (no feels-like for some hours; the air temperature was used)" : ""
        return "Coolest feels-like \(units.temperatureString(pick.feelsC, withUnit: true)) at \(ForecastClock.hour(pick.time, tz))\(note). Under \(Int(pick.threshold))°: \(pick.under ? "yes" : "no"). Max wind \(units.speedString(pick.windKmh)). At or above \(units.speedString(ForecastJacketRules.strongWindKmh)): \(pick.strong ? "yes" : "no")."
    }

    enum RainPick {
        case unreported
        case dry(pop: Int, time: Date)
        case one(pop: Int, time: Date)
        case span(start: Date, end: Date, pop: Int, peak: Date)
    }

    static func rainPick(_ hours: [HourlyForecast]) -> RainPick {
        let rainy = hours.filter(isRainy)
        if rainy.isEmpty {
            guard let peak = hours.max(by: { ($0.precipitationProbability ?? -1) < ($1.precipitationProbability ?? -1) }),
                  let pop = peak.precipitationProbability else { return .unreported }
            return .dry(pop: Int(pop.rounded()), time: peak.time)
        }
        if rainy.count == 1, let only = rainy.first {
            return .one(pop: Int((only.precipitationProbability ?? 0).rounded()), time: only.time)
        }
        let first = rainy[0]
        let last = rainy[rainy.count - 1]
        let peak = rainy.max { ($0.precipitationProbability ?? -1) < ($1.precipitationProbability ?? -1) } ?? first
        return .span(
            start: first.time,
            end: last.time,
            pop: Int((peak.precipitationProbability ?? 0).rounded()),
            peak: peak.time
        )
    }

    static func rainLine(_ hours: [HourlyForecast], _ snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        switch rainPick(hours) {
        case .unreported:
            return "Rain: no rain chance was reported in this window."
        case .dry(let pop, let time):
            return "Rain: no. Highest chance \(pop)% at \(ForecastClock.hour(time, tz))."
        case .one(let pop, let time):
            return "Rain: yes at \(ForecastClock.hour(time, tz)) (\(pop)%)."
        case .span(let start, let end, let pop, let peak):
            return "Rain: yes from \(ForecastClock.hour(start, tz)) to \(ForecastClock.hour(end, tz)). Peak \(pop)% at \(ForecastClock.hour(peak, tz))."
        }
    }

    static func isRainy(_ hour: HourlyForecast) -> Bool {
        if let pop = hour.precipitationProbability, pop >= ForecastRainRules.chancePercent { return true }
        if let amount = hour.precipitation, amount >= ForecastRainRules.amountMillimetres { return true }
        return false
    }

    static func dayLine(_ day: DailyForecast, _ snapshot: ForecastGroundingSnapshot) -> String {
        let units = snapshot.units
        let tz = snapshot.report.timeZone
        let pop = day.precipitationProbability.map { "\(Int($0.rounded()))%" } ?? "n/a"
        let sum = day.precipitationSum.map { units.precipitationString($0) } ?? "n/a"
        var line = "\(ForecastClock.weekday(day.date, tz)) high \(units.temperatureString(day.high, withUnit: true)) low \(units.temperatureString(day.low, withUnit: true)) rain \(pop) \(sum) wind \(units.speedString(day.windSpeedMax)) \(day.condition.description)"
        if day.hasSnow { line += " snow \(units.snowString(day.snowfallSum))" }
        return line
    }

    enum OutdoorPick {
        case best(DailyForecast)
        case none(DailyForecast, Int)
        case unreported
    }

    static func outdoorPick(_ days: [DailyForecast]) -> OutdoorPick {
        let ranked = days.enumerated().map { index, day -> (Int, DailyForecast, Bool) in
            (index, day, isOutdoorDay(day))
        }
        let suitable = ranked.filter { $0.2 }.sorted { lhs, rhs in
            let lp = lhs.1.precipitationProbability ?? 100
            let rp = rhs.1.precipitationProbability ?? 100
            if lp != rp { return lp < rp }
            let lw = lhs.1.windSpeedMax ?? 0
            let rw = rhs.1.windSpeedMax ?? 0
            if lw != rw { return lw < rw }
            let ld = abs(lhs.1.high - ForecastOutdoorRules.mildHighCelsius)
            let rd = abs(rhs.1.high - ForecastOutdoorRules.mildHighCelsius)
            if ld != rd { return ld < rd }
            return lhs.0 < rhs.0
        }
        if let best = suitable.first?.1 { return .best(best) }
        let withPop = days.compactMap { day -> (DailyForecast, Double)? in
            day.precipitationProbability.map { (day, $0) }
        }
        guard let driest = withPop.min(by: { $0.1 < $1.1 }) else { return .unreported }
        return .none(driest.0, Int(driest.1.rounded()))
    }

    static func outdoorLine(_ days: [DailyForecast], _ snapshot: ForecastGroundingSnapshot) -> String {
        let units = snapshot.units
        let tz = snapshot.report.timeZone
        func name(_ day: DailyForecast) -> String { ForecastClock.weekday(day.date, tz) }
        switch outdoorPick(days) {
        case .best(let best):
            let pop = best.precipitationProbability.map { "\(Int($0.rounded()))%" } ?? "n/a"
            return "Best outdoor day: \(name(best)) (rain \(pop), high \(units.temperatureString(best.high, withUnit: true)), wind \(units.speedString(best.windSpeedMax)))."
        case .none(let day, let pop):
            return "Best outdoor day: none. Lowest rain chance is \(name(day)) at \(pop)%."
        case .unreported:
            return "Best outdoor day: none. Rain chances were not reported for these days."
        }
    }

    static func isOutdoorDay(_ day: DailyForecast) -> Bool {
        guard let pop = day.precipitationProbability, pop < ForecastOutdoorRules.maxRainChance else { return false }
        if (day.precipitationSum ?? 0) >= ForecastOutdoorRules.maxRainMillimetres { return false }
        if (day.windSpeedMax ?? 0) >= ForecastOutdoorRules.maxWindKmh { return false }
        if day.high < ForecastOutdoorRules.minHighCelsius || day.high > ForecastOutdoorRules.maxHighCelsius { return false }
        if (95...99).contains(day.weatherCode) { return false }
        return true
    }

    static func modelSpreadLine(day: Date, snapshot: ForecastGroundingSnapshot) -> String? {
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        let models = snapshot.report.modelSeries.filter { !$0.isBlend }
        var parts: [String] = []
        var highs: [Double] = []
        for model in models {
            let temps = zip(model.times, model.temperatures).compactMap { time, value -> Double? in
                cal.isDate(time, inSameDayAs: day) ? value : nil
            }
            guard let high = temps.max() else { continue }
            parts.append("\(model.name) \(snapshot.units.temperatureString(high, withUnit: true))")
            highs.append(high)
        }
        guard highs.count >= 2, let max = highs.max(), let min = highs.min() else { return nil }
        let spread = Int(snapshot.units.temperatureDelta(max - min).rounded())
        return "Model highs that day: \(parts.joined(separator: ", ")). Highs differ by \(spread)°."
    }

    static func accuracyLine(_ snapshot: ForecastGroundingSnapshot) -> String {
        guard let report = snapshot.accuracy else {
            return "Local accuracy: no verified history for this place yet."
        }
        if report.isDemo { return "Local accuracy: demo numbers, not real checks." }
        guard let blend = report.overall[.blend], let mae = blend.tempMAE, report.verifiedPairs > 0 else {
            return "Local accuracy: not enough verified hours yet."
        }
        let degrees = Int(snapshot.units.temperatureDelta(mae).rounded())
        let days = max(1, Int(report.daysCollected.rounded()))
        var line = "Local accuracy: blend temperatures off by about \(degrees)° over \(days) days (\(report.verifiedPairs) verified hours)."
        let rainy = blend.wetHours > 0 ? blend.wetHours : Int((blend.hits + blend.misses).rounded())
        if let rate = blend.hitRate, rainy >= 12 {
            line += " Rain caught \(Int((rate * 100).rounded()))% of rainy hours."
        }
        return line
    }

    static func minutelyLine(start: Date, end: Date, snapshot: ForecastGroundingSnapshot) -> String? {
        let slots = snapshot.report.minutely
            .filter { $0.time >= start && $0.time < end && $0.precipitation >= 0.1 }
            .sorted { $0.time < $1.time }
            .prefix(4)
        guard !slots.isEmpty else { return nil }
        let tz = snapshot.report.timeZone
        let parts = slots.map {
            "\(ForecastClock.time($0.time, tz)) \(snapshot.units.precipitationString($0.precipitation))"
        }
        return "15-min: \(parts.joined(separator: ", "))."
    }

    // MARK: Windows

    struct Window {
        var start: Date
        var end: Date
        var hours: [HourlyForecast]
        var label: String
    }

    static func resolveWindow(_ arguments: ForecastToolArguments,
                              _ snapshot: ForecastGroundingSnapshot) -> Window? {
        guard (0...10).contains(arguments.dayOffset) else { return nil }
        let startHour = min(max(arguments.startHour, 0), 23)
        let count = min(max(arguments.hours, 1), 8)
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        guard let day = cal.date(byAdding: .day, value: arguments.dayOffset, to: cal.startOfDay(for: snapshot.now)),
              let start = cal.date(byAdding: .hour, value: startHour, to: day),
              let end = cal.date(byAdding: .hour, value: count, to: start) else { return nil }
        let hours = snapshot.report.hourly
            .filter { $0.time >= start && $0.time < end }
            .sorted { $0.time < $1.time }
        return Window(start: start, end: end, hours: hours, label: windowLabel(start: start, end: end, tz: tz))
    }

    static func resolveDays(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> [DailyForecast] {
        guard (0...10).contains(arguments.dayOffset) else { return [] }
        let count = min(max(arguments.dayCount, 1), 7)
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        guard let start = cal.date(byAdding: .day, value: arguments.dayOffset, to: cal.startOfDay(for: snapshot.now)) else {
            return []
        }
        return (0..<count).compactMap { offset -> DailyForecast? in
            guard let day = cal.date(byAdding: .day, value: offset, to: start) else { return nil }
            return snapshot.report.daily.first { cal.isDate($0.date, inSameDayAs: day) }
        }
    }

    /// 6 PM through 8 AM. Before 5 AM, "tonight" is the night already underway.
    static func overnightWindow(_ dayOffset: Int, _ snapshot: ForecastGroundingSnapshot) -> (start: Date, end: Date)? {
        guard (0...10).contains(dayOffset) else { return nil }
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        let startOfToday = cal.startOfDay(for: snapshot.now)
        let hourNow = cal.component(.hour, from: snapshot.now)
        let base: Date
        if dayOffset == 0 && hourNow < 5 {
            guard let yesterday = cal.date(byAdding: .day, value: -1, to: startOfToday) else { return nil }
            base = yesterday
        } else {
            guard let day = cal.date(byAdding: .day, value: dayOffset, to: startOfToday) else { return nil }
            base = day
        }
        guard let start = cal.date(byAdding: .hour, value: 18, to: base),
              let end = cal.date(byAdding: .hour, value: 14, to: start) else { return nil }
        return (start, end)
    }

    static func overnightMinimum(_ dayOffset: Int, _ snapshot: ForecastGroundingSnapshot) -> HourlyForecast? {
        guard let window = overnightWindow(dayOffset, snapshot) else { return nil }
        return snapshot.report.hourly
            .filter { $0.time >= window.start && $0.time < window.end }
            .min(by: { lhs, rhs in
                if lhs.temperature != rhs.temperature { return lhs.temperature < rhs.temperature }
                return lhs.time < rhs.time
            })
    }

    static func windowLabel(start: Date, end: Date, tz: TimeZone) -> String {
        let cal = calendar(tz)
        let last = end.addingTimeInterval(-60)
        let startHour = ForecastClock.hour(start, tz)
        let endHour = ForecastClock.hour(last, tz)
        let day = ForecastClock.weekday(start, tz)
        if cal.isDate(start, inSameDayAs: last) {
            return startHour == endHour ? "\(day) \(startHour)" : "\(day) \(startHour)–\(endHour)"
        }
        return "\(day) \(startHour)–\(ForecastClock.weekday(last, tz)) \(endHour)"
    }

    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    static func lead(_ snapshot: ForecastGroundingSnapshot) -> [String] {
        snapshot.report.isOfflineFallback ? ["Saved forecast (offline)."] : []
    }

    static func insufficient(_ tool: String, _ reason: String) -> GroundingResult {
        GroundingResult(toolName: tool, text: "INSUFFICIENT: \(reason)", canAnswer: false)
    }

    static func pack(_ tool: String, _ lines: [String], canAnswer: Bool) -> GroundingResult {
        var text = lines.joined(separator: "\n")
        if text.count > ForecastToolCatalog.resultCharacterBudget {
            let limit = ForecastToolCatalog.resultCharacterBudget - 1
            text = String(text.prefix(limit)) + "…"
        }
        return GroundingResult(toolName: tool, text: text, canAnswer: canAnswer)
    }
}

/// Hour and weekday labels with a fixed English clock, so tool text does not depend on the Mac's locale.
enum ForecastClock {
    static func hour(_ date: Date, _ timeZone: TimeZone) -> String {
        let parts = parts(date, timeZone)
        return "\(clockHour(parts.hour)) \(parts.hour < 12 ? "AM" : "PM")"
    }

    static func time(_ date: Date, _ timeZone: TimeZone) -> String {
        let parts = parts(date, timeZone)
        return String(format: "%d:%02d %@", clockHour(parts.hour), parts.minute, parts.hour < 12 ? "AM" : "PM")
    }

    static func weekday(_ date: Date, _ timeZone: TimeZone) -> String {
        let symbols = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let index = weekdayIndex(date, timeZone)
        guard symbols.indices.contains(index) else { return "Day" }
        return symbols[index]
    }

    static func weekdayLong(_ date: Date, _ timeZone: TimeZone) -> String {
        let symbols = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let index = weekdayIndex(date, timeZone)
        guard symbols.indices.contains(index) else { return "that day" }
        return symbols[index]
    }

    private static func weekdayIndex(_ date: Date, _ timeZone: TimeZone) -> Int {
        ForecastGrounding.calendar(timeZone).component(.weekday, from: date) - 1
    }

    private static func parts(_ date: Date, _ timeZone: TimeZone) -> (hour: Int, minute: Int) {
        let cal = ForecastGrounding.calendar(timeZone)
        return (cal.component(.hour, from: date), cal.component(.minute, from: date))
    }

    private static func clockHour(_ hour: Int) -> Int { hour % 12 == 0 ? 12 : hour % 12 }
}
