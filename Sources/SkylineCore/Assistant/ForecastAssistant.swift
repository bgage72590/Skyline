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
    /// Which kind of answer the question wants. The model phrases it; it does not pick a different one.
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

    static func chooseFocus(_ tokens: Set<String>) -> QuestionFocus {
        if isUnanswerable(tokens) { return .unsupported }
        if isExplanation(tokens) { return .explanation }
        if isComparison(tokens) { return .comparison }
        if practicalKind(tokens) != nil { return .outdoor }
        let confidence: Set<String> = ["sure", "confidence", "confident", "certain", "certainty", "accurate", "accuracy", "disagree", "disagreement", "agree", "agrees", "agreeing", "agreement"]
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

    private static func isExplanation(_ tokens: Set<String>) -> Bool {
        if tokens.contains("why") || tokens.contains("explain") { return true }
        if tokens.contains("mean") || tokens.contains("means") || tokens.contains("meaning") { return true }
        let asksWhat = tokens.contains("what") || tokens.contains("whats")
        if asksWhat && tokens.contains("is") && (tokens.contains("a") || tokens.contains("an")) { return true }
        // "What is wind chill" names the idea. "What's the dew point" asks for the reading.
        let concept = !Set(["chill", "dewpoint", "dew", "humidity", "uv", "pollen", "aqi"]).isDisjoint(with: tokens)
        return asksWhat && tokens.contains("is") && !tokens.contains("the") && concept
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

    static func tokenSet(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter }.map { aliases[String($0)] ?? String($0) })
    }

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
            "Match the question. A when question names a day or time. A yes or no question starts with yes or no. A which question names the choice.",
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
