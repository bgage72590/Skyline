import Foundation

// Ask Skyline's seam. Skyline answers from its own forecast, on every Mac, and its rules settle most questions on their
// own. A question they don't know goes to a provider when there is one, which reads what the person has in mind
// (`AskReading`) and never writes the answer. Without a provider the person still gets the forecast for that time.
// A cloud provider is not implemented. `ForecastAssistantRouter` already knows the preference order so one can be
// registered later without a new call path.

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

public enum ForecastAssistantCopy {
    /// Why there is no model to ask. Ask Skyline answers without one, so none of these says it can't.
    public static func explanation(_ reason: ForecastAssistantUnavailableReason) -> String {
        switch reason {
        case .unsupportedOS:
            "The on-device model needs a newer version of macOS."
        case .deviceNotEligible:
            "This Mac can't run the on-device model."
        case .appleIntelligenceNotEnabled:
            "Apple Intelligence is turned off."
        case .modelNotReady:
            "The on-device model isn't ready yet."
        case .notConfigured:
            "No cloud model is set up."
        case .unknown:
            "The on-device model isn't available right now."
        }
    }

    /// Said under an answer that is only the forecast for the time asked about.
    static let forecastAlone = "Skyline couldn't tell what this question needs from the weather, so this is the forecast on its own."

    /// The line under an answer when Skyline's rules didn't know the question and no model read it: what the answer
    /// is, and what would help when something would. `reason` is why there was no model to ask, or nil when the one
    /// asked didn't answer. `isForecast` is false when the answer already says it can't tell. Nil with nothing to add.
    static func unread(_ reason: ForecastAssistantUnavailableReason?, isForecast: Bool) -> String? {
        let help: String? = switch reason {
        case nil:
            "The on-device model didn't answer in time. Asking again may work."
        case .appleIntelligenceNotEnabled?:
            "\(explanation(.appleIntelligenceNotEnabled)) With it on, Skyline can read more into a question like this, still on this Mac."
        case .modelNotReady?:
            "\(explanation(.modelNotReady)) Try again in a little while."
        // Nothing the person can change, so nothing to tell them to do.
        case .unsupportedOS?, .deviceNotEligible?, .notConfigured?, .unknown?:
            nil
        }
        let lines = [isForecast ? forecastAlone : nil, help].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// Something that could hurt someone, and that no rule here knows about.
    static let notWeather = "I can only speak for the weather, and this could be about someone's safety. If anyone is hurt or in danger, call 911. Otherwise, ask someone who knows, like a doctor or your fire department."

    /// A question the forecast does not cover. No temperature or other unrelated fact.
    public static func uncovered() -> String {
        "I can't answer that from the forecast. Try asking about rain or snow, sun and clouds, what to wear, the best day for something, or the weekend."
    }
}

/// Ask Skyline is never hidden: its own rules answer most questions on any Mac. All that depends on the Mac is whether
/// there is a model to read the questions the rules don't know.
public enum ForecastAssistantGate {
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
    /// Frost, fog, thunder, heat, air quality, pollen.
    case conditions
    /// Today against tomorrow, a weekday against another, or the weekend against the weekdays.
    case comparison
    /// A definition, or an honest "the forecast doesn't say why."
    case explanation
    /// Not one of the forecast topics. The reply says so and does not quote another fact.
    case unsupported
}

/// The shape of the answer, separate from the weather topic.
/// A when question names a time. A yes/no question starts with yes or no. A which question names a choice.
public enum QuestionForm: String, Sendable, Equatable {
    case when
    case yesNo
    case which
    case comparison
    case amount
    case explanation
    case describe
    case unsupported
}

public struct QuestionSketch: Sendable, Equatable {
    public var tool: ForecastToolName
    public var dayOffset: Int
    public var startHour: Int
    public var hours: Int
    public var dayCount: Int
    /// Which kind of answer the question wants.
    public var focus: QuestionFocus
    /// A finer reading inside that kind: "sunny", "clear", "cloudy", "when", "snow", "ice", "sunrise", "weekend", "nicest".
    public var detail: String
    /// When, yes/no, which, comparison, amount, or a description. The answer has to match this.
    public var form: QuestionForm

    public init(tool: ForecastToolName, dayOffset: Int, startHour: Int, hours: Int, dayCount: Int,
                focus: QuestionFocus = .hourly, detail: String = "", form: QuestionForm = .describe) {
        self.tool = tool
        self.dayOffset = dayOffset
        self.startHour = startHour
        self.hours = hours
        self.dayCount = dayCount
        self.focus = focus
        self.detail = detail
        self.form = form
    }
}

/// Turns a question into what it's about and the hours or days to look at. It does not read the forecast.
public enum QuestionSketchParser {
    public static func sketch(_ question: String, now: Date, timeZone: TimeZone) -> QuestionSketch {
        let words = words(in: question), tokens = Set(words)
        let focus = chooseFocus(words)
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
        }
        if tool == .confidence {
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
        } else if tool == .dailySummary {
            startHour = 0
            hours = 1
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
        let form = questionForm(tokens, focus: focus)
        let adjusted = applyHorizon(
            tokens: tokens, now: now, timeZone: timeZone, calendar: cal,
            focus: focus, tool: tool, form: form, detail: detail,
            dayOffset: dayOffset, startHour: startHour, hours: hours, dayCount: dayCount,
            explicitDay: explicitDay, clock: clock
        )
        return QuestionSketch(
            tool: adjusted.tool, dayOffset: adjusted.dayOffset, startHour: adjusted.startHour,
            hours: adjusted.hours, dayCount: adjusted.dayCount, focus: adjusted.focus,
            detail: adjusted.detail, form: adjusted.form
        )
    }

    static func chooseFocus(_ words: [String]) -> QuestionFocus {
        let tokens = Set(words)
        if isUnanswerable(tokens) { return .unsupported }
        if isExplanation(words) { return .explanation }
        if isComparison(tokens) { return .comparison }
        if practicalKind(tokens) != nil { return .outdoor }
        let confidence: Set<String> = ["sure", "confidence", "confident", "certain", "certainty", "accurate", "accuracy", "reliable", "trust", "disagree", "disagreement", "agree", "agrees", "agreeing", "agreement"]
        if !confidence.isDisjoint(with: tokens) { return .confidence }
        if isDaylight(tokens) { return .daylight }
        let uv: Set<String> = ["uv", "ultraviolet", "sunburn", "sunscreen", "sunblock"]
        if !uv.isDisjoint(with: tokens) { return .uv }
        if isSnowOrIce(tokens) { return .snowIce }
        if isConditionTopic(tokens) { return .conditions }
        let outdoor: Set<String> = ["yard", "outdoor", "outside", "garden", "mow", "mowing"]
        let activity = activityName(tokens) != nil
        let wantsOutdoor = !outdoor.isDisjoint(with: tokens) || tokens.contains("nicest") || activity
            || (tokens.contains("best") && (tokens.contains("day") || tokens.contains("time")))
            || tokens.contains("warmest") || tokens.contains("hottest")
        if !skyTokens(tokens).isEmpty && !wantsOutdoor { return .sky }
        let humidity: Set<String> = ["humidity", "humid", "muggy", "dew", "dewpoint", "sticky"]
        if !humidity.isDisjoint(with: tokens) { return .humidity }
        let wind: Set<String> = ["wind", "windy", "gust", "gusts", "gusty", "breeze", "breezy", "chill"]
        let clothing = clothingTokens
        let lowWords: Set<String> = ["low", "lows", "coldest", "minimum"]
        let night = !Set(["tonight", "evening", "overnight"]).isDisjoint(with: tokens)
        let coldNight = night && (tokens.contains("cold") || tokens.contains("chilly"))
        // A cold night is an overnight low, and a jacket question stays a jacket question.
        // "Wind chill" is a definition when explanation already returned; a bare "chill" with wind is wind.
        if !wind.isDisjoint(with: tokens) && clothing.isDisjoint(with: tokens) && !tokens.contains("warm")
            && !coldNight && lowWords.isDisjoint(with: tokens) && !tokens.contains("freezing") {
            return .wind
        }
        let rain: Set<String> = ["rain", "raining", "umbrella", "umbrellas", "wet", "shower", "showers", "precip", "precipitation", "drizzle", "storm", "hail"]
        if !rain.isDisjoint(with: tokens) { return .rain }
        if !clothing.isDisjoint(with: tokens) || tokens.contains("warm") { return .jacket }
        if tokens.contains("coldest") && (tokens.contains("which") || tokens.contains("morning") || tokens.contains("day"))
            && !night {
            return .outdoor
        }
        if !lowWords.isDisjoint(with: tokens) || tokens.contains("overnight") || coldNight { return .overnightLow }
        let overview: Set<String> = ["weather", "forecast"]
        if tokens.contains("week") || tokens.contains("weekend") || wantsOutdoor || !overview.isDisjoint(with: tokens) {
            return .outdoor
        }
        let temperature: Set<String> = ["temperature", "temp", "temperatures", "hot", "heat", "heatwave", "cold", "colder", "chilly"]
        if !temperature.isDisjoint(with: tokens) { return .hourly }
        if isBareTime(tokens) { return .hourly }
        return .unsupported
    }

    /// "Tomorrow morning" with no other topic is a request for that period's weather.
    private static func isBareTime(_ tokens: Set<String>) -> Bool {
        let time: Set<String> = ["tomorrow", "today", "tonight", "morning", "afternoon", "evening", "overnight",
                                 "weekend", "week", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
        let fillers: Set<String> = ["the", "this", "on", "a", "an", "what", "whats", "hows", "like", "look", "for", "me", "please", "next"]
        guard tokens.contains(where: { time.contains($0) }) else { return false }
        return tokens.allSatisfy { time.contains($0) || fillers.contains($0) }
    }

    private static var clothingTokens: Set<String> {
        ["jacket", "coat", "hoodie", "sweater", "layers", "layer", "gloves", "glove", "mittens", "mitten", "boots", "boot", "parka"]
    }

    static func questionForm(_ tokens: Set<String>, focus: QuestionFocus) -> QuestionForm {
        switch focus {
        case .unsupported: return .unsupported
        case .explanation: return .explanation
        case .comparison: return .comparison
        case .confidence: return .describe
        default: break
        }
        if tokens.contains("which") || tokens.contains("best") || tokens.contains("worst")
            || tokens.contains("nicest") || tokens.contains("better") || tokens.contains("warmest")
            || tokens.contains("hottest") || tokens.contains("nicer") {
            return .which
        }
        let outfit = !Set(["wear", "outfit", "dress"]).isDisjoint(with: tokens)
        if outfit && (tokens.contains("what") || tokens.contains("whats")) && clothingTokens.isDisjoint(with: tokens) {
            return .describe
        }
        let howLong = tokens.contains("how") && tokens.contains("long")
        let until = tokens.contains("until") || tokens.contains("till")
        let whatTime = (tokens.contains("what") || tokens.contains("whats")) && tokens.contains("time")
        if asksWhen(tokens) || howLong || until || whatTime { return .when }
        if tokens.contains("how") { return .amount }
        let yes: Set<String> = ["will", "should", "do", "does", "did", "is", "are", "can", "could", "need", "needs", "gonna", "am"]
        if !yes.isDisjoint(with: tokens) { return .yesNo }
        if focus == .jacket || focus == .rain { return .yesNo }
        return .describe
    }

    /// The window the question actually asks about. A "when" with no clock looks across the forecast,
    /// not the next six hours. "This week" stays on the topic (rain stays rain) and only sets the span.
    static func applyHorizon(tokens: Set<String>, now: Date, timeZone: TimeZone, calendar cal: Calendar,
                              focus: QuestionFocus, tool: ForecastToolName, form: QuestionForm, detail: String,
                              dayOffset: Int, startHour: Int, hours: Int, dayCount: Int,
                              explicitDay: Int?, clock: Int?) -> QuestionSketch {
        var focus = focus
        var tool = tool
        var form = form
        var detail = detail
        var dayOffset = dayOffset
        var startHour = startHour
        var hours = hours
        var dayCount = dayCount
        let daypart = tokens.contains("tonight") || tokens.contains("evening") || tokens.contains("afternoon")
            || tokens.contains("morning")
        // At 2 PM, "in the morning" means the next morning, not the one that already happened.
        if tokens.contains("morning") && explicitDay == nil && !tokens.contains("tomorrow") && !tokens.contains("today")
            && !tokens.contains("this") && cal.component(.hour, from: now) >= 12 {
            dayOffset = max(dayOffset, 1)
        }
        let scoped = explicitDay != nil || tokens.contains("tomorrow") || daypart || clock != nil
            || tokens.contains("week") || tokens.contains("weekend")

        if focus == .hourly && form != .amount && form != .comparison
            && !Set(["hot", "heat", "heatwave"]).isDisjoint(with: tokens) {
            focus = .conditions
            detail = "heat"
            tool = .hourlyWindow
        }
        if focus == .conditions && detail.isEmpty {
            detail = conditionDetail(tokens)
            tool = .hourlyWindow
        }
        if focus == .uv && !Set(["sunscreen", "sunblock"]).isDisjoint(with: tokens) {
            detail = "sunscreen"
        }
        if focus == .jacket {
            let gear = gearName(tokens)
            if gear != "jacket" { detail = gear }
        }
        if focus == .outdoor {
            if let kind = practicalKind(tokens) {
                detail = kind
            } else if tokens.contains("warmest") || tokens.contains("hottest") {
                detail = "warmest"
            } else if tokens.contains("coldest") && detail.isEmpty {
                detail = "coldest"
            } else if let activity = activityName(tokens), !["yard", "outdoor", "outside", "garden"].contains(activity) {
                detail = activity
            }
        }
        if focus == .comparison, let activity = activityName(tokens), detail.isEmpty {
            detail = activity
        }
        if focus == .explanation {
            tool = explanationTool(tokens)
        }
        let household = ["water", "cover", "windows", "wear", "snowblower", "roads"].contains(detail)
        if focus == .outdoor && form == .describe && !detail.isEmpty && !household
            && detail != "weekend" && detail != "overview" && detail != "nicest" {
            form = .which
        }
        if form == .when && detail.isEmpty {
            if tokens.contains("how") && tokens.contains("long") { detail = "duration" }
            else if tokens.contains("until") || tokens.contains("till") { detail = "until" }
        }

        // A "should I" with no clock named means the hours still ahead, not the daily high that may already have passed.
        // "is it a good day for a bike ride?" is still about today, so a shower at one hour is not a flat no.
        let unscheduled = clock == nil && !daypart && explicitDay == nil
            && !tokens.contains("tomorrow") && !tokens.contains("week") && !tokens.contains("weekend")
        let restOfToday = unscheduled && !tokens.contains("day")
        let todayActivity = unscheduled
            && focus == .outdoor && form == .yesNo && !detail.isEmpty
            && !["water", "cover", "snowblower", "roads", "windows", "wear"].contains(detail)
        if (restOfToday && (detail == "wear" || detail == "windows")) || todayActivity {
            startHour = cal.component(.hour, from: now)
            hours = max(6, 24 - startHour)
            dayCount = 1
            dayOffset = 0
        }

        let householdSpan = ["water", "cover", "snowblower", "roads"].contains(detail)
        if householdSpan && !scoped && dayCount < 4 {
            dayOffset = 0
            dayCount = 4
            startHour = 0
            hours = 24
        }
        // Buying a snowblower is a winter decision. Look at the whole week we actually have, and say so.
        if detail == "snowblower" && !scoped {
            dayOffset = 0
            dayCount = 7
            startHour = 0
            hours = 24
        }

        if tokens.contains("week") && !tokens.contains("weekend") && explicitDay == nil {
            dayOffset = tokens.contains("next") ? nextWeekOffset(now: now, timeZone: timeZone) : 0
            dayCount = 7
            if clock == nil && !daypart {
                startHour = 0
                hours = 24
            }
        } else if (form == .which || tokens.contains("best") || tokens.contains("nicest")
                    || tokens.contains("warmest") || tokens.contains("worst"))
                    && focus == .outdoor && dayCount < 2 && explicitDay == nil && !tokens.contains("tomorrow") {
            dayCount = 7
            if !daypart && clock == nil {
                startHour = 0
                hours = 1
            }
        }

        let wholeDay = (explicitDay != nil || tokens.contains("tomorrow")) && clock == nil && !daypart
            && focus != .daylight && focus != .confidence && focus != .overnightLow
        if wholeDay && dayCount < 2 {
            startHour = 0
            hours = 24
            dayCount = max(dayCount, 1)
        }

        let expands = focus == .jacket || focus == .rain || focus == .conditions || focus == .hourly
            || (focus == .uv && detail == "sunscreen") || focus == .outdoor
        if form == .when && !scoped && dayCount < 2 && expands && focus != .daylight {
            dayOffset = explicitDay ?? 0
            dayCount = 7
            startHour = cal.component(.hour, from: now)
            hours = 1
        }
        // "Best time tomorrow" is one day, already scoped. An unscoped "when" above owns the week.
        if form == .which && tokens.contains("time") && !tokens.contains("day") && dayCount < 2 && !scoped {
            dayCount = 7
            startHour = cal.component(.hour, from: now)
            hours = 1
        }
        return QuestionSketch(
            tool: tool, dayOffset: dayOffset, startHour: startHour, hours: hours,
            dayCount: dayCount, focus: focus, detail: detail, form: form
        )
    }

    static func gearName(_ tokens: Set<String>) -> String {
        let heavy = tokens.contains("heavy") || tokens.contains("winter") || tokens.contains("parka")
        if heavy && (tokens.contains("coat") || tokens.contains("jacket") || tokens.contains("parka")) { return "heavyCoat" }
        if tokens.contains("glove") || tokens.contains("gloves") || tokens.contains("mitten") || tokens.contains("mittens") {
            return "gloves"
        }
        if tokens.contains("boot") || tokens.contains("boots") { return "boots" }
        if tokens.contains("coat") && !tokens.contains("jacket") { return "coat" }
        if tokens.contains("layer") || tokens.contains("layers") || tokens.contains("sweater") { return "lightLayer" }
        return "jacket"
    }

    static func activityName(_ tokens: Set<String>) -> String? {
        if tokens.contains("golf") || tokens.contains("golfing") { return "golf" }
        if tokens.contains("beach") { return "beach" }
        if tokens.contains("grill") || tokens.contains("grilling") || tokens.contains("bbq") || tokens.contains("barbecue") {
            return "grill"
        }
        if tokens.contains("fly") || tokens.contains("flying") || tokens.contains("flight") { return "fly" }
        if tokens.contains("drive") || tokens.contains("driving") { return "drive" }
        if tokens.contains("mow") || tokens.contains("mowing") { return "mow" }
        if tokens.contains("paint") || tokens.contains("painting") { return "paint" }
        if tokens.contains("laundry") { return "laundry" }
        let drying = !Set(["hang", "dry", "drying", "line"]).isDisjoint(with: tokens)
        if drying && !Set(["clothes", "clothing", "wash"]).isDisjoint(with: tokens) { return "laundry" }
        if tokens.contains("picnic") { return "picnic" }
        if !Set(["bike", "biking", "bicycle", "cycling"]).isDisjoint(with: tokens) { return "bike" }
        if !Set(["pool", "swim", "swimming"]).isDisjoint(with: tokens) { return "swim" }
        if !Set(["dog", "dogs", "puppy"]).isDisjoint(with: tokens) { return "dog" }
        if tokens.contains("run") || tokens.contains("running") || tokens.contains("jog") || tokens.contains("jogging") {
            return "run"
        }
        if tokens.contains("walk") || tokens.contains("walking") || tokens.contains("hike") || tokens.contains("hiking") {
            return "walk"
        }
        if tokens.contains("yard") { return "yard" }
        return nil
    }

    static func nextWeekOffset(now: Date, timeZone: TimeZone) -> Int {
        let weekday = ForecastGrounding.calendar(timeZone).component(.weekday, from: now)
        let untilMonday = (2 - weekday + 7) % 7
        return untilMonday == 0 ? 7 : untilMonday
    }

    static func isUnanswerable(_ question: String) -> Bool { isUnanswerable(tokenSet(question)) }

    /// Operations the forecast cannot see. A household decision that rain, temperature, or snow can settle is not one of these.
    private static func isUnanswerable(_ tokens: Set<String>) -> Bool {
        if tokens.contains("airport") { return true }
        let travel = !Set(["flight", "plane", "airline"]).isDisjoint(with: tokens)
        if travel && tokens.contains("on") && tokens.contains("time") { return true }
        if !Set(["cancelled", "canceled"]).isDisjoint(with: tokens) { return true }
        return false
    }

    /// A practical question the forecast can settle: watering, a frost cover, windows, what to wear, and the like.
    static func practicalKind(_ tokens: Set<String>) -> String? {
        let plants = !Set(["plant", "plants", "garden", "flower", "flowers", "lawn", "grass"]).isDisjoint(with: tokens)
        let covering = !Set(["cover", "covering", "cloth", "blanket", "tarp", "protect"]).isDisjoint(with: tokens)
        if covering && (plants || tokens.contains("frost") || tokens.contains("freeze")) { return "cover" }
        if tokens.contains("bring") && plants && clothingTokens.isDisjoint(with: tokens) { return "cover" }
        if tokens.contains("water") && plants { return "water" }
        if tokens.contains("window") || tokens.contains("windows") { return "windows" }
        if tokens.contains("snowblower") || (tokens.contains("snow") && tokens.contains("blower")) { return "snowblower" }
        if !Set(["salted", "salt", "unsalted", "plowed", "ploughed"]).isDisjoint(with: tokens) { return "roads" }
        let outfit = !Set(["wear", "outfit", "dress"]).isDisjoint(with: tokens)
        if outfit && clothingTokens.isDisjoint(with: tokens) && !tokens.contains("laundry") { return "wear" }
        return nil
    }

    /// Why, or what something is. The order of the words matters: "what is a dew point" has the same small words in it
    /// as "what is the best day for a picnic", which asks for a day.
    private static func isExplanation(_ words: [String]) -> Bool {
        let text = AskQuestion.withoutWhy(words.joined(separator: " "))
        if AskQuestion.matches(#"\b(?:why|explain|means?|meaning)\b"#, text) { return true }
        // "A good day" and "a week from now" are looked up in the forecast, not defined.
        let lookedUp = #"(?:good|better|best|great|nice|nicer|decent|perfect|ideal|safe|safer|normal|typical|average)\b|(?:\w+ )?(?:days?|time|week|weekend|morning|afternoon|evening|night|hour|couple|few)\b"#
        if AskQuestion.matches("\\bwhat (?:s |(?:exactly |actually )?is )an? (?!\(lookedUp))", text) { return true }
        // "What is wind chill" names the idea. "What is the dew point" asks for the reading.
        return AskQuestion.matches(#"\bwhat (?:s |(?:exactly |actually )?is )(?!the )(?:\w+ )?(?:chill|dew(?: ?point)?+|humidity|uv|pollen|aqi)\b"# + AskQuestion.notReading, text)
    }

    private static func isComparison(_ tokens: Set<String>) -> Bool {
        if tokens.contains("than") || tokens.contains("versus") || tokens.contains("vs")
            || tokens.contains("compared") || tokens.contains("compare") {
            return true
        }
        if tokens.contains("today") && tokens.contains("tomorrow") { return true }
        if tokens.contains("weekend") && (tokens.contains("weekday") || tokens.contains("weekdays")) { return true }
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if names.filter({ tokens.contains($0) }).count >= 2 { return true }
        let relative = !Set(["warmer", "colder", "hotter", "cooler", "wetter", "drier", "windier", "nicer"]).isDisjoint(with: tokens)
        let period = !Set(["today", "tomorrow", "yesterday", "weekend", "week"]).isDisjoint(with: tokens)
        return relative && period
    }

    private static func isConditionTopic(_ tokens: Set<String>) -> Bool {
        if !Set(["thunder", "thunderstorm", "lightning"]).isDisjoint(with: tokens) { return true }
        if !Set(["fog", "foggy"]).isDisjoint(with: tokens) { return true }
        if !Set(["frost", "freeze", "freezing"]).isDisjoint(with: tokens) { return true }
        if tokens.contains("aqi") || tokens.contains("pollen") || tokens.contains("ozone") || tokens.contains("smog") {
            return true
        }
        if tokens.contains("air") && (tokens.contains("quality") || tokens.contains("pollution")) { return true }
        if tokens.contains("allergies") || tokens.contains("allergy") { return true }
        return false
    }

    private static func conditionDetail(_ tokens: Set<String>) -> String {
        if !Set(["thunder", "thunderstorm", "lightning"]).isDisjoint(with: tokens) { return "thunder" }
        if !Set(["fog", "foggy"]).isDisjoint(with: tokens) { return "fog" }
        if !Set(["frost", "freeze", "freezing"]).isDisjoint(with: tokens) { return "frost" }
        if tokens.contains("pollen") || tokens.contains("allergies") || tokens.contains("allergy") { return "pollen" }
        if tokens.contains("aqi") || tokens.contains("ozone") || tokens.contains("smog")
            || (tokens.contains("air") && (tokens.contains("quality") || tokens.contains("pollution"))) {
            return "air"
        }
        if !Set(["hot", "heat", "heatwave"]).isDisjoint(with: tokens) { return "heat" }
        return "frost"
    }

    private static func explanationTool(_ tokens: Set<String>) -> ForecastToolName {
        if !Set(["wind", "windy", "gust", "chill"]).isDisjoint(with: tokens) { return .wind }
        if !Set(["uv", "ultraviolet", "sunscreen"]).isDisjoint(with: tokens) { return .uv }
        if !Set(["rain", "raining"]).isDisjoint(with: tokens) { return .rainTiming }
        if !Set(["humidity", "humid", "dew", "dewpoint", "muggy"]).isDisjoint(with: tokens) { return .humidity }
        return .hourlyWindow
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
            || (tokens.contains("next") && tokens.contains("time"))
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
        case .conditions, .comparison: .hourlyWindow
        case .explanation: .hourlyWindow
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

    static func tokenSet(_ text: String) -> Set<String> { Set(words(in: text)) }

    /// The question's words, in order.
    private static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map { spelling(String($0)) }
    }

    /// The word the question meant, when it is one of the common misspellings.
    static func spelling(_ word: String) -> String { aliases[word] ?? word }

    /// Common misspellings of the words the parser branches on. The rest of the question is left alone.
    private static let aliases: [String: String] = [
        "tomorow": "tomorrow", "tommorow": "tomorrow", "tommorrow": "tomorrow", "tomarrow": "tomorrow", "tmrw": "tomorrow",
        "tonite": "tonight", "tonigh": "tonight", "hows": "how", "whats": "what",
        "rains": "rain", "snows": "snow", "freezes": "freeze", "thunders": "thunder",
        "saturdy": "saturday", "satuday": "saturday", "wensday": "wednesday", "wendsday": "wednesday",
        "thursdy": "thursday", "thurday": "thursday", "firday": "friday", "fryday": "friday",
        "tuesdy": "tuesday", "tusday": "tuesday", "mondy": "monday", "sundy": "sunday",
        "wether": "weather", "weater": "weather", "forcast": "forecast",
        "jackett": "jacket", "jaket": "jacket", "hevy": "heavy", "hevey": "heavy",
        "umbrela": "umbrella", "umberella": "umbrella", "umbrell": "umbrella",
        "suncreen": "sunscreen", "sunscream": "sunscreen",
        "temprature": "temperature", "tempature": "temperature", "humidty": "humidity"
    ]
}

public struct ForecastAssistantTurn: Sendable, Equatable {
    public var text: String
    /// False when the forecast itself is missing.
    public var grounded: Bool
    /// A line to show under the answer when it is only the forecast, because Skyline's rules didn't know the question
    /// and no model read it. Nil for an answer that settles what was asked.
    public var note: String?

    public init(text: String, grounded: Bool, note: String? = nil) {
        self.text = text
        self.grounded = grounded
        self.note = note
    }
}

public enum ForecastAssistantOutcome: Sendable, Equatable {
    /// `provider` is the model that helped with this answer, by reading the question or by taking the second look.
    /// It is nil when Skyline's own rules answered alone, which is every answer on a Mac with no model to ask.
    case answered(ForecastAssistantTurn, provider: ForecastAssistantKind?)
    case empty
}

public protocol ForecastAssistantProvider: Sendable {
    var kind: ForecastAssistantKind { get }
    func availability() -> ForecastAssistantAvailability
    /// What this question needs from the weather. Throws when the model can't say.
    func read(_ question: String) async throws -> AskReading
    /// Whether going ahead could hurt someone, for a reason the weather doesn't decide. See `AskRisk`.
    func risk(_ question: String) async throws -> AskRisk
    /// Gets the model ready before a question is asked, so the first one is read within the session's patience.
    /// Nothing depends on it having finished.
    func prewarm() async
}

public extension ForecastAssistantProvider {
    func risk(_ question: String) async throws -> AskRisk { .ordinary }
    func prewarm() async {}
}

public enum ForecastAssistantSession {
    /// `earlier` is what this person already asked about this place, oldest first, so "what about Thursday?" has something to follow.
    /// `patience` is how long to wait for the model over the whole question: reading it and the second look share the
    /// one wait, so a slow Mac keeps a person waiting once and not twice. It usually needs a second or two, and longer
    /// the first time. A slow read still leaves the second look `secondLookShare(of:)`, because a go-ahead nobody
    /// had time to check is withheld.
    ///
    /// Skyline's own answer comes first, and for most questions that is the whole of it, so it's the same on a Mac with
    /// no model to ask. The model only helps with a question the rules don't know, and with the second look.
    public static func ask(question: String, earlier: [String] = [], snapshot: ForecastGroundingSnapshot,
                           providers: [any ForecastAssistantProvider],
                           preference: ForecastAssistantPreference,
                           patience: Duration = .seconds(8)) async -> ForecastAssistantOutcome {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let last = earlier.suffix(6).reduce(nil) { AskQuestion($1, snapshot).following($0) }
        let asked = AskQuestion(trimmed, snapshot).following(last)
        let (draft, isSettled) = ForecastAnswers.answer(asked, snapshot)
        let replies = ForecastReplies(asked)
        var turn = ForecastAssistantTurn(text: draft.spoken, grounded: draft.canAnswer)
        // Most questions end here, settled by the forecast itself, without asking whether this Mac has a model.
        guard !isSettled || replies.needsSecondLook(turn.text) else { return .answered(turn, provider: nil) }
        let (provider, missing) = choose(preference, among: providers)
        let deadline = ContinuousClock.now + patience
        var helped = false
        if !isSettled {
            // The model helps with the plans no rule knows about.
            if let provider, let reading = await model(until: deadline, { try await provider.read(AskReading.prompt(trimmed)) }) {
                turn = ForecastAssistantTurn(text: replies.answer(reading).text, grounded: true)
                helped = true
            } else {
                // Nobody read it. The person still gets the forecast for that time, and a line saying that's what it is.
                turn.note = ForecastAssistantCopy.unread(missing, isForecast: draft.spoken != ForecastAssistantCopy.uncovered())
            }
        }
        // A go-ahead for something no rule recognized gets a second look. Without one, it isn't given, and on a Mac
        // with no model there is nobody to take it.
        if replies.needsSecondLook(turn.text) {
            var risk: AskRisk?
            if let provider {
                let limit = max(deadline, ContinuousClock.now + secondLookShare(of: patience))
                risk = await model(until: limit) { try await provider.risk(AskRisk.prompt(trimmed, after: earlier.last)) }
            }
            helped = helped || risk != nil
            if risk != .ordinary { turn.text = replies.withoutGoAhead(turn.text, risk) }
        }
        return .answered(turn, provider: helped ? provider?.kind : nil)
    }

    /// The least the second look is given when reading the question used up the wait: a quarter of it, and never more
    /// than two seconds. So the longest anyone waits is ten seconds, where two full waits came to sixteen.
    public static func secondLookShare(of patience: Duration) -> Duration {
        min(patience / 4, .seconds(2))
    }

    /// Gets the model ready while the person is still typing. The first question it reads would otherwise spend most of
    /// its patience on loading. Does nothing when there is no model to ask.
    public static func prewarm(providers: [any ForecastAssistantProvider], preference: ForecastAssistantPreference) async {
        await choose(preference, among: providers).provider?.prewarm()
    }

    /// The model to ask, or why there isn't one. Each provider says whether it can run once, so the one picked is the one used.
    private static func choose(_ preference: ForecastAssistantPreference, among providers: [any ForecastAssistantProvider])
        -> (provider: (any ForecastAssistantProvider)?, missing: ForecastAssistantUnavailableReason?) {
        let candidates = providers.map { ForecastAssistantCandidate(kind: $0.kind, availability: $0.availability()) }
        switch ForecastAssistantRouter.select(preference: preference, candidates: candidates) {
        case .provider(let kind):
            guard let index = candidates.firstIndex(where: { $0.kind == kind && $0.availability.isAvailable }) else { return (nil, .unknown) }
            return (providers[index], nil)
        case .unavailable(let reason):
            return (nil, reason)
        }
    }

    /// What the model says, or nil when it fails or takes too long. A stuck model is left behind, because waiting for it
    /// to stop would still be waiting.
    private static func model<Answer: Sendable>(until limit: ContinuousClock.Instant,
                                                _ ask: @escaping @Sendable () async throws -> Answer) async -> Answer? {
        guard limit > .now else { return nil }
        let (results, inbox) = AsyncStream.makeStream(of: Answer?.self)
        let work = Task { inbox.yield(try? await ask()) }
        let alarm = Task {
            try? await Task.sleep(until: limit, clock: .continuous)
            inbox.yield(nil)
        }
        defer {
            work.cancel()
            alarm.cancel()
        }
        return await results.first { _ in true } ?? nil
    }
}
