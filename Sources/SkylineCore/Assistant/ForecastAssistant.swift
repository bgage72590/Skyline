import Foundation

// Ask Skyline's seam. The app picks a provider; the provider may only phrase tool results from
// `ForecastGrounding`. A cloud provider is not implemented. `ForecastAssistantRouter` already
// knows the preference order so one can be registered later without a new call path.

public enum ForecastAssistantKind: String, Sendable, Equatable {
    case onDevice
    case cloud
}

public enum ForecastAssistantPreference: String, Sendable, Equatable {
    case automatic
    case onDevice
    case cloud
}

/// Read-only. V1 never writes this key. Absent or unknown values mean `.automatic`.
public enum ForecastAssistantPreferenceStore {
    public static let defaultsKey = "askSkyline.provider.v1"

    public static func read(_ defaults: UserDefaults) -> ForecastAssistantPreference {
        guard let raw = defaults.string(forKey: defaultsKey) else { return .automatic }
        return ForecastAssistantPreference(rawValue: raw) ?? .automatic
    }
}

public enum ForecastAssistantUnavailableReason: String, Sendable, Equatable {
    case unsupportedOS
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case notConfigured
    case unknown
}

public struct ForecastAssistantAvailability: Sendable, Equatable {
    public var isAvailable: Bool
    public var reason: ForecastAssistantUnavailableReason?

    public init(isAvailable: Bool, reason: ForecastAssistantUnavailableReason?) {
        self.isAvailable = isAvailable
        self.reason = reason
    }

    public static let available = ForecastAssistantAvailability(isAvailable: true, reason: nil)

    public static func unavailable(_ reason: ForecastAssistantUnavailableReason) -> ForecastAssistantAvailability {
        ForecastAssistantAvailability(isAvailable: false, reason: reason)
    }
}

/// What the app read from the on-device model, or `.unsupportedOS` when that model cannot be asked.
public enum OnDeviceModelState: Sendable, Equatable {
    case available
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case unsupportedOS
    case unknown
}

public enum ForecastModelFailure: Sendable, Equatable {
    case contextTooLarge
    case refused
    case unavailable
    case other
}

public enum ForecastAssistantCopy {
    public static func explanation(_ reason: ForecastAssistantUnavailableReason) -> String {
        switch reason {
        case .unsupportedOS:
            "Ask Skyline needs a newer version of macOS."
        case .deviceNotEligible:
            "Ask Skyline isn't supported on this Mac."
        case .appleIntelligenceNotEnabled:
            "Ask Skyline uses the on-device model, and Apple Intelligence is turned off."
        case .modelNotReady:
            "Ask Skyline's on-device model isn't ready yet. Try again in a little while."
        case .notConfigured:
            "Ask Skyline doesn't have a cloud model set up."
        case .unknown:
            "Ask Skyline isn't available on this Mac right now."
        }
    }

    public static func ungrounded(location: String) -> String {
        "I can only answer from Skyline's forecast for \(location), and I didn't get a usable reading."
    }

    public static func failure(_ kind: ForecastModelFailure) -> String {
        switch kind {
        case .contextTooLarge:
            "That question is too long for the on-device model. Try a shorter one."
        case .refused:
            "Skyline couldn't answer that."
        case .unavailable:
            "The on-device model isn't available right now."
        case .other:
            "Skyline couldn't answer just now. Try again in a moment."
        }
    }

    /// A question the forecast tools do not cover. No temperature or other unrelated fact.
    public static func uncovered() -> String {
        "I can't answer that from this forecast. I can answer rain, jackets, sun and clouds, wind, snow and ice, humidity, sunrise and sunset, UV, the nicest day, and the weekend."
    }
}

public enum ForecastAssistantGate {
    public enum Presentation: Sendable, Equatable {
        case hidden
        case explain(String)
        case ready
    }

    public static func availability(_ state: OnDeviceModelState) -> ForecastAssistantAvailability {
        switch state {
        case .available: .available
        case .deviceNotEligible: .unavailable(.deviceNotEligible)
        case .appleIntelligenceNotEnabled: .unavailable(.appleIntelligenceNotEnabled)
        case .modelNotReady: .unavailable(.modelNotReady)
        case .unsupportedOS: .unavailable(.unsupportedOS)
        case .unknown: .unavailable(.unknown)
        }
    }

    /// Permanent gaps hide the feature. Anything the user might fix, or a temporary model state, is a sentence.
    public static func presentation(_ selection: ForecastAssistantSelection) -> Presentation {
        switch selection {
        case .provider:
            return .ready
        case .unavailable(let reason):
            switch reason {
            case .unsupportedOS, .deviceNotEligible:
                return .hidden
            case .appleIntelligenceNotEnabled, .modelNotReady, .notConfigured, .unknown:
                return .explain(ForecastAssistantCopy.explanation(reason))
            }
        }
    }
}

public struct ForecastAssistantCandidate: Sendable, Equatable {
    public var kind: ForecastAssistantKind
    public var availability: ForecastAssistantAvailability

    public init(kind: ForecastAssistantKind, availability: ForecastAssistantAvailability) {
        self.kind = kind
        self.availability = availability
    }
}

public enum ForecastAssistantSelection: Sendable, Equatable {
    case provider(ForecastAssistantKind)
    case unavailable(ForecastAssistantUnavailableReason)
}

public enum ForecastAssistantRouter {
    /// `.automatic` prefers the on-device model, then a cloud provider if one is registered and available.
    /// `.onDevice` does not fall through to the cloud. `.cloud` falls back to on-device when the cloud
    /// provider is missing or not available. V1 registers no cloud provider.
    public static func select(preference: ForecastAssistantPreference,
                              candidates: [ForecastAssistantCandidate]) -> ForecastAssistantSelection {
        if candidates.isEmpty { return .unavailable(.unsupportedOS) }
        for kind in order(preference) {
            if candidates.contains(where: { $0.kind == kind && $0.availability.isAvailable }) {
                return .provider(kind)
            }
        }
        guard let fallback = order(preference).compactMap({ kind in candidates.first { $0.kind == kind } }).first else {
            return .unavailable(.unsupportedOS)
        }
        return .unavailable(fallback.availability.reason ?? .unknown)
    }

    public static func order(_ preference: ForecastAssistantPreference) -> [ForecastAssistantKind] {
        switch preference {
        case .automatic: [.onDevice, .cloud]
        case .onDevice: [.onDevice]
        case .cloud: [.cloud, .onDevice]
        }
    }
}

public enum QuestionFocus: String, Sendable, Equatable {
    case overnightLow
    case jacket
    case rain
    case outdoor
    case confidence
    case hourly
    case sky
    case wind
    case snowIce
    case humidity
    case daylight
    case uv
    /// Not one of the forecast topics. The reply says so and does not quote another fact.
    case unsupported
}

public struct QuestionSketch: Sendable, Equatable {
    public var tool: ForecastToolName
    public var dayOffset: Int
    public var startHour: Int
    public var hours: Int
    public var dayCount: Int
    /// Which kind of answer the question wants. The model phrases it; it does not pick a different one.
    public var focus: QuestionFocus
    /// A finer reading inside that kind: "sunny", "clear", "cloudy", "when", "snow", "ice", "sunrise", "weekend", "nicest".
    public var detail: String

    public init(tool: ForecastToolName, dayOffset: Int, startHour: Int, hours: Int, dayCount: Int,
                focus: QuestionFocus = .hourly, detail: String = "") {
        self.tool = tool
        self.dayOffset = dayOffset
        self.startHour = startHour
        self.hours = hours
        self.dayCount = dayCount
        self.focus = focus
        self.detail = detail
    }

    public var arguments: ForecastToolArguments {
        ForecastToolArguments(dayOffset: dayOffset, startHour: startHour, hours: hours, dayCount: dayCount, focus: detail)
    }
}

/// Turns a question into which tool to call and the window to pass. It does not read the forecast.
public enum QuestionSketchParser {
    public static func sketch(_ question: String, now: Date, timeZone: TimeZone) -> QuestionSketch {
        let tokens = tokenSet(question)
        let focus = chooseFocus(tokens)
        let tool = toolName(for: focus)
        let cal = ForecastGrounding.calendar(timeZone)
        let explicitDay = weekdayOffset(tokens, now: now, timeZone: timeZone)
        var dayOffset = explicitDay ?? (tokens.contains("tomorrow") ? 1 : 0)
        var startHour = cal.component(.hour, from: now)
        var hours = 6
        var dayCount = 1
        let namedDay = explicitDay != nil || tokens.contains("tomorrow") || tokens.contains("tonight")
            || tokens.contains("evening")

        var detail = ""
        let clock = clockHour(in: question)
        if tool == .dailySummary {
            dayCount = tokens.contains("week") ? 7 : 1
            startHour = 0
            hours = 1
        } else if tool == .confidence {
            startHour = 0
            hours = 1
        } else if let hour = clock {
            startHour = hour
            hours = (tokens.contains("walk") || tokens.contains("run")) ? 2 : 3
            if !namedDay, let todayAt = cal.date(bySettingHour: hour, minute: 0, second: 0, of: now),
               now.timeIntervalSince(todayAt) > 3600 {
                dayOffset += 1
            }
        } else if tokens.contains("tonight") || tokens.contains("evening") {
            let hourNow = cal.component(.hour, from: now)
            if hourNow >= 18 {
                startHour = hourNow
                hours = max(1, min(6, 24 - hourNow))
            } else {
                startHour = 18
                hours = 6
            }
            dayOffset = explicitDay ?? 0
        } else if tokens.contains("afternoon") {
            startHour = 12
            hours = 6
        } else if tokens.contains("morning") {
            startHour = 6
            hours = 6
        }
        let scoped = explicitDay != nil || tokens.contains("tomorrow") || tokens.contains("tonight")
            || tokens.contains("evening") || tokens.contains("afternoon") || tokens.contains("morning") || clock != nil
        switch tool {
        case .sky:
            detail = skyFocus(tokens)
            if tokens.contains("week") || (asksWhen(tokens) && !scoped) {
                dayOffset = explicitDay ?? 0
                dayCount = 7
                startHour = cal.component(.hour, from: now)
                hours = 1
            } else if tokens.contains("tomorrow") || explicitDay != nil {
                dayCount = 1
                if clock == nil && !tokens.contains("tonight") && !tokens.contains("evening")
                    && !tokens.contains("morning") && !tokens.contains("afternoon") {
                    startHour = 0
                    hours = 24
                }
            }
        case .wind:
            if asksWhen(tokens) && !scoped {
                detail = "when"
                dayOffset = 0
                dayCount = 7
                startHour = cal.component(.hour, from: now)
                hours = 1
            }
        case .snowIce:
            detail = snowFocus(tokens)
            if !scoped {
                dayOffset = 0
                dayCount = 7
                startHour = 0
                hours = 1
            } else if (tokens.contains("tomorrow") || explicitDay != nil) && clock == nil
                        && !tokens.contains("tonight") && !tokens.contains("evening")
                        && !tokens.contains("morning") && !tokens.contains("afternoon") {
                dayCount = 1
                startHour = 0
                hours = 24
            }
        case .humidity, .uv:
            if (tokens.contains("tomorrow") || explicitDay != nil) && clock == nil
                && !tokens.contains("tonight") && !tokens.contains("evening") {
                dayCount = 1
                startHour = 0
                hours = 24
            }
        case .daylight:
            detail = daylightFocus(tokens)
            if explicitDay != nil || tokens.contains("tomorrow") {
                dayCount = 1
                startHour = 0
                hours = 1
            } else {
                dayOffset = 0
                dayCount = 1
                startHour = 0
                hours = 1
            }
        case .dailySummary:
            if tokens.contains("weekend") {
                let span = weekendSpan(now: now, timeZone: timeZone)
                dayOffset = span.offset
                dayCount = span.count
                detail = "weekend"
                startHour = 0
                hours = 1
            } else if tokens.contains("nicest") {
                dayCount = 7
                dayOffset = explicitDay ?? 0
                detail = "nicest"
                startHour = 0
                hours = 1
            } else if !Set(["weather", "forecast"]).isDisjoint(with: tokens)
                        && Set(["yard", "outdoor", "outside", "garden", "mow"]).isDisjoint(with: tokens)
                        && !(tokens.contains("best") && tokens.contains("day")) {
                detail = "overview"
            }
        case .hourlyWindow, .rainTiming, .confidence, .overnightLow, .unsupported:
            break
        }
        return QuestionSketch(tool: tool, dayOffset: dayOffset, startHour: startHour, hours: hours,
                              dayCount: dayCount, focus: focus, detail: detail)
    }

    static func chooseFocus(_ tokens: Set<String>) -> QuestionFocus {
        let confidence: Set<String> = ["sure", "confidence", "confident", "certain", "certainty", "accurate", "accuracy", "disagree", "disagreement"]
        if !confidence.isDisjoint(with: tokens) { return .confidence }
        if isDaylight(tokens) { return .daylight }
        let uv: Set<String> = ["uv", "ultraviolet", "sunburn"]
        if !uv.isDisjoint(with: tokens) { return .uv }
        let outdoor: Set<String> = ["yard", "outdoor", "outside", "garden", "mow"]
        let wantsOutdoor = !outdoor.isDisjoint(with: tokens) || tokens.contains("nicest")
            || (tokens.contains("best") && tokens.contains("day"))
        if !skyTokens(tokens).isEmpty && !wantsOutdoor { return .sky }
        let humidity: Set<String> = ["humidity", "humid", "muggy", "dew", "dewpoint", "sticky"]
        if !humidity.isDisjoint(with: tokens) { return .humidity }
        let wind: Set<String> = ["wind", "windy", "gust", "gusts", "gusty", "breeze", "breezy"]
        let clothing: Set<String> = ["jacket", "coat", "hoodie", "sweater", "layers", "layer"]
        let lowWords: Set<String> = ["low", "lows", "coldest", "minimum"]
        let night = !Set(["tonight", "evening", "overnight"]).isDisjoint(with: tokens)
        let coldNight = night && (tokens.contains("cold") || tokens.contains("chilly"))
        // A cold night is an overnight low, and a jacket question stays a jacket question.
        if !wind.isDisjoint(with: tokens) && clothing.isDisjoint(with: tokens) && !tokens.contains("warm")
            && !tokens.contains("freezing") && !coldNight && lowWords.isDisjoint(with: tokens) {
            return .wind
        }
        if isSnowOrIce(tokens) { return .snowIce }
        let overview: Set<String> = ["weather", "forecast"]
        if tokens.contains("week") || tokens.contains("weekend") || wantsOutdoor || !overview.isDisjoint(with: tokens) {
            return .outdoor
        }
        let rain: Set<String> = ["rain", "raining", "umbrella", "wet", "shower", "showers", "precip", "precipitation", "drizzle", "storm", "thunderstorm", "hail"]
        if !rain.isDisjoint(with: tokens) { return .rain }
        if !clothing.isDisjoint(with: tokens) || tokens.contains("warm") || tokens.contains("freezing") { return .jacket }
        if !lowWords.isDisjoint(with: tokens) || tokens.contains("overnight") || coldNight { return .overnightLow }
        let temperature: Set<String> = ["temperature", "temp", "temperatures", "hot", "heat"]
        if !temperature.isDisjoint(with: tokens) { return .hourly }
        return .unsupported
    }

    private static func skyTokens(_ tokens: Set<String>) -> Set<String> {
        tokens.intersection(["sunny", "sunshine", "sun", "cloudy", "cloud", "clouds", "overcast", "clear", "clears", "clearing", "skies", "sky"])
    }

    private static func isDaylight(_ tokens: Set<String>) -> Bool {
        let named: Set<String> = ["sunrise", "sunset", "dawn", "dusk"]
        if !named.isDisjoint(with: tokens) { return true }
        let sun = tokens.contains("sun") || tokens.contains("suns")
        let event = !Set(["rise", "rises", "set", "sets"]).isDisjoint(with: tokens)
        return sun && event
    }

    private static func isSnowOrIce(_ tokens: Set<String>) -> Bool {
        let snow: Set<String> = ["snow", "snowing", "snowy", "flurries", "flurry", "blizzard"]
        let ice: Set<String> = ["ice", "icy", "sleet", "glaze"]
        if !snow.isDisjoint(with: tokens) || !ice.isDisjoint(with: tokens) { return true }
        let freezingRain = tokens.contains("freezing") && !Set(["rain", "drizzle", "raining"]).isDisjoint(with: tokens)
        return freezingRain
    }

    private static func asksWhen(_ tokens: Set<String>) -> Bool {
        tokens.contains("when") || tokens.contains("again") || tokens.contains("until")
            || tokens.contains("clears") || tokens.contains("clearing")
            || tokens.contains("break") || tokens.contains("breaks")
    }

    private static func skyFocus(_ tokens: Set<String>) -> String {
        let breaks = tokens.contains("clears") || tokens.contains("clearing") || tokens.contains("clear")
            || tokens.contains("break") || tokens.contains("breaks")
        let cloudy = !Set(["cloudy", "cloud", "clouds", "overcast"]).isDisjoint(with: tokens)
        let sunny = !Set(["sunny", "sunshine", "sun"]).isDisjoint(with: tokens)
        if breaks { return "clear" }
        if cloudy && !sunny { return "cloudy" }
        return "sunny"
    }

    private static func snowFocus(_ tokens: Set<String>) -> String {
        let snow = !Set(["snow", "snowing", "snowy", "flurries", "flurry", "blizzard"]).isDisjoint(with: tokens)
        let ice = !Set(["ice", "icy", "sleet", "glaze"]).isDisjoint(with: tokens)
            || (tokens.contains("freezing") && !Set(["rain", "drizzle", "raining"]).isDisjoint(with: tokens))
        if snow && ice { return "both" }
        return ice ? "ice" : "snow"
    }

    private static func daylightFocus(_ tokens: Set<String>) -> String {
        let rise = tokens.contains("sunrise") || tokens.contains("dawn") || tokens.contains("rise") || tokens.contains("rises")
        let set = tokens.contains("sunset") || tokens.contains("dusk") || tokens.contains("set") || tokens.contains("sets")
        if rise && !set { return "sunrise" }
        if set && !rise { return "sunset" }
        return "both"
    }

    static func weekendSpan(now: Date, timeZone: TimeZone) -> (offset: Int, count: Int) {
        let weekday = ForecastGrounding.calendar(timeZone).component(.weekday, from: now) // 1 = Sunday … 7 = Saturday
        switch weekday {
        case 7: return (0, 2)
        case 1: return (0, 1)
        default: return (7 - weekday, 2)
        }
    }

    static func toolName(for focus: QuestionFocus) -> ForecastToolName {
        switch focus {
        case .overnightLow: .overnightLow
        case .jacket, .hourly: .hourlyWindow
        case .rain: .rainTiming
        case .outdoor: .dailySummary
        case .confidence: .confidence
        case .sky: .sky
        case .wind: .wind
        case .snowIce: .snowIce
        case .humidity: .humidity
        case .daylight: .daylight
        case .uv: .uv
        case .unsupported: .unsupported
        }
    }

    static func weekdayOffset(_ tokens: Set<String>, now: Date, timeZone: TimeZone) -> Int? {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        guard let wanted = names.firstIndex(where: { tokens.contains($0) }) else { return nil }
        let cal = ForecastGrounding.calendar(timeZone)
        let today = cal.component(.weekday, from: now) // 1 = Sunday
        return (wanted + 1 - today + 7) % 7
    }

    /// "3pm", "3 pm", "at 3", "at 15". A bare 1–7 is treated as the afternoon.
    static func clockHour(in question: String) -> Int? {
        let lower = question.lowercased()
        if let match = firstMatch(#"(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b"#, in: lower) {
            return apply(hour: match.0, meridiem: match.2)
        }
        if let match = firstMatch(#"\bat\s+(\d{1,2})\b"#, in: lower) {
            return apply(hour: match.0, meridiem: nil)
        }
        return nil
    }

    private static func apply(hour raw: Int, meridiem: String?) -> Int? {
        switch meridiem {
        case "am":
            if raw == 12 { return 0 }
            return (1...11).contains(raw) ? raw : nil
        case "pm":
            if raw == 12 { return 12 }
            return (1...11).contains(raw) ? raw + 12 : nil
        default:
            if (13...23).contains(raw) { return raw }
            if raw == 0 { return 0 }
            guard (1...12).contains(raw) else { return nil }
            return (1...7).contains(raw) ? raw + 12 : raw
        }
    }

    private static func firstMatch(_ pattern: String, in text: String) -> (Int, Int, String?)? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let hourRange = Range(match.range(at: 1), in: text), let hour = Int(text[hourRange]) else { return nil }
        var meridiem: String?
        if match.numberOfRanges > 3, let meridiemRange = Range(match.range(at: 3), in: text) {
            meridiem = String(text[meridiemRange])
        }
        return (hour, hour, meridiem)
    }

    static func tokenSet(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter }.map(String.init))
    }
}

public struct ForecastPromptContext: Sendable, Equatable {
    public var instructions: String
    public var prompt: String
    public var sketch: QuestionSketch

    public var characterCount: Int { instructions.count + prompt.count }

    public init(instructions: String, prompt: String, sketch: QuestionSketch) {
        self.instructions = instructions
        self.prompt = prompt
        self.sketch = sketch
    }
}

/// The text the model sees before it calls a tool. Forecast numbers are not included.
public enum ForecastContextBuilder {
    public static func make(question: String, snapshot: ForecastGroundingSnapshot) -> ForecastPromptContext {
        let sketch = QuestionSketchParser.sketch(question, now: snapshot.now, timeZone: snapshot.report.timeZone)
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(trimmed.prefix(ForecastToolCatalog.maxQuestionCharacters))
        return ForecastPromptContext(
            instructions: instructions(),
            prompt: prompt(question: limited, sketch: sketch, snapshot: snapshot),
            sketch: sketch
        )
    }

    public static func instructions() -> String {
        var lines = [
            "You answer one question about one place's forecast.",
            "You have no weather knowledge. Use only the tool result, then answer in one or two friendly sentences.",
            "The first sentence answers the question that was asked.",
            "Use only numbers and times that appear in the tool result. If it says INSUFFICIENT, say the forecast does not cover the question.",
            "Do not add a temperature, rain chance, wind speed, or time the tool result did not state.",
            "Write the way you would tell a friend. Do not answer with a checklist, labels, or yes/no fragments.",
            "If the tool result says the question is not covered, say that. Do not substitute a different fact."
        ]
        for tool in ForecastToolName.allCases {
            lines.append("\(tool.rawValue): \(ForecastToolCatalog.description(for: tool))")
        }
        return lines.joined(separator: "\n")
    }

    static func prompt(question: String, sketch: QuestionSketch, snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        let units = snapshot.units
        var lines = [
            "Place: \(snapshot.report.location.name)",
            "Zone: \(tz.identifier)",
            "Now: \(ForecastClock.weekday(snapshot.now, tz)) \(ForecastClock.hour(snapshot.now, tz))",
            "Units: \(units.temperature.label), \(units.speed.label), \(units.precipitation.label)"
        ]
        if snapshot.report.isOfflineFallback { lines.append("Data: offline saved copy.") }
        let alerts = snapshot.report.activeAlerts(at: snapshot.now).prefix(3).map(\.event)
        if !alerts.isEmpty { lines.append("Active alerts: \(alerts.joined(separator: ", ")).") }
        lines.append(callLine(sketch))
        lines.append("Question: \(question)")
        return lines.joined(separator: "\n")
    }

    static func callLine(_ sketch: QuestionSketch) -> String {
        let detail = sketch.detail.isEmpty ? "" : " Focus \(sketch.detail)."
        switch sketch.tool {
        case .hourlyWindow, .rainTiming:
            return "Call \(sketch.tool.rawValue) with dayOffset \(sketch.dayOffset), startHour \(sketch.startHour), hours \(sketch.hours)."
        case .dailySummary:
            return "Call dailySummary with dayOffset \(sketch.dayOffset), dayCount \(sketch.dayCount).\(detail)"
        case .confidence:
            return "Call confidence with dayOffset \(sketch.dayOffset)."
        case .overnightLow:
            return "Call overnightLow with dayOffset \(sketch.dayOffset)."
        case .sky, .wind, .snowIce, .humidity, .uv:
            return "Call \(sketch.tool.rawValue) with dayOffset \(sketch.dayOffset), startHour \(sketch.startHour), hours \(sketch.hours), dayCount \(sketch.dayCount).\(detail)"
        case .daylight:
            return "Call daylight with dayOffset \(sketch.dayOffset).\(detail)"
        case .unsupported:
            return "Do not call a tool."
        }
    }
}

/// Rejects an answer that states a number the tool text does not contain.
/// `55`, `55.0`, and `55°F` are the same reading. A whole number also matches a tool value that
/// rounds to it when they are within half a unit, so a phrasing of `55.4` as `55` still stands.
/// Values under 1 only match closely, so `0.08` is not a license to say `0`.
public enum ForecastAnswerGuard {
    public static func measuresAreInToolText(answer: String, toolText: String) -> Bool {
        let allowed = numberValues(in: toolText)
        for stated in numberValues(in: answer) {
            if !allowed.contains(where: { equivalent($0, stated) }) { return false }
        }
        return true
    }

    static func numberValues(in text: String) -> [Double] {
        guard let regex = try? NSRegularExpression(pattern: #"-?\d+(?:\.\d+)?"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            Double(ns.substring(with: $0.range))
        }
    }

    static func equivalent(_ tool: Double, _ stated: Double) -> Bool {
        if abs(tool - stated) < 0.051 { return true }
        if abs(tool) < 1 || abs(stated) < 1 { return false }
        return abs(tool - stated) < 0.51 && Int(tool.rounded()) == Int(stated.rounded())
    }
}

public struct ForecastQuestion: Sendable {
    public var text: String
    public var snapshot: ForecastGroundingSnapshot
    public var context: ForecastPromptContext

    public init(text: String, snapshot: ForecastGroundingSnapshot, context: ForecastPromptContext) {
        self.text = text
        self.snapshot = snapshot
        self.context = context
    }
}

public struct ForecastAssistantTurn: Sendable, Equatable {
    public var text: String
    public var grounded: Bool
    public var snapshots: [String]

    public init(text: String, grounded: Bool, snapshots: [String]) {
        self.text = text
        self.grounded = grounded
        self.snapshots = snapshots
    }
}

public enum ForecastAssistantOutcome: Sendable, Equatable {
    case answered(ForecastAssistantTurn, provider: ForecastAssistantKind)
    case unavailable(ForecastAssistantUnavailableReason)
    case empty
}

public protocol ForecastAssistantProvider: Sendable {
    var kind: ForecastAssistantKind { get }
    func availability() -> ForecastAssistantAvailability
    func answer(_ question: ForecastQuestion, onSnapshot: @escaping @Sendable (String) -> Void) async -> ForecastAssistantTurn
}

public enum ForecastAssistantSession {
    public static func ask(question: String, snapshot: ForecastGroundingSnapshot,
                           providers: [any ForecastAssistantProvider],
                           preference: ForecastAssistantPreference,
                           onSnapshot: @escaping @Sendable (String) -> Void = { _ in }) async -> ForecastAssistantOutcome {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let candidates = providers.map {
            ForecastAssistantCandidate(kind: $0.kind, availability: $0.availability())
        }
        let selection = ForecastAssistantRouter.select(preference: preference, candidates: candidates)
        guard case .provider(let kind) = selection,
              let provider = providers.first(where: { $0.kind == kind && $0.availability().isAvailable }) else {
            if case .unavailable(let reason) = selection { return .unavailable(reason) }
            return .unavailable(.unknown)
        }
        let context = ForecastContextBuilder.make(question: trimmed, snapshot: snapshot)
        if context.sketch.tool == .unsupported {
            let text = ForecastAssistantCopy.uncovered()
            onSnapshot(text)
            return .answered(ForecastAssistantTurn(text: text, grounded: true, snapshots: [text]), provider: kind)
        }
        let turn = await provider.answer(
            ForecastQuestion(text: trimmed, snapshot: snapshot, context: context),
            onSnapshot: onSnapshot
        )
        return .answered(turn, provider: kind)
    }
}

public enum AskSkylinePresets {
    public static let questions: [String] = [
        "Will it rain during my walk at 3?",
        "Do I need a jacket tonight?",
        "Best day for yard work this week?",
        "How sure are you about Saturday?"
    ]
}
