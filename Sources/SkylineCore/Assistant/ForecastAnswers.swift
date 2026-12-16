import Foundation

/// The sentence Skyline can say on its own, from facts it already computed.
/// The model may rephrase `toolText`. `spoken` is what we show when it does not.
public struct ForecastAnswerDraft: Sendable, Equatable {
    public var toolText: String
    public var spoken: String
    public var canAnswer: Bool
    /// Display numbers the answer has to mention. Empty when the fact has no number.
    public var anchors: [Double]
    /// Set for a yes/no decision (jacket, rain). Nil for everything else.
    public var expectsYes: Bool?
    /// The question's shape. A model sentence that doesn't match is dropped.
    public var form: QuestionForm
    /// Words the phrasing has to keep, usually the day the fact is about.
    public var mustMention: [String]

    public init(toolText: String, spoken: String, canAnswer: Bool, anchors: [Double], expectsYes: Bool?,
                form: QuestionForm = .describe, mustMention: [String] = []) {
        self.toolText = toolText
        self.spoken = spoken
        self.canAnswer = canAnswer
        self.anchors = anchors
        self.expectsYes = expectsYes
        self.form = form
        self.mustMention = mustMention
    }
}

/// Phrases a question from the same facts the tools compute. The model is not asked to decide them.
public enum ForecastAnswers {
    public static func draft(question: String, snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let sketch = QuestionSketchParser.sketch(question, now: snapshot.now, timeZone: snapshot.report.timeZone)
        let args = sketch.arguments
        let built: ForecastAnswerDraft
        if let formed = ForecastAnswerForms.answer(question: question, sketch: sketch, snapshot: snapshot) {
            built = formed
        } else {
            switch sketch.focus {
            case .overnightLow: built = overnight(question, args, snapshot)
            case .jacket: built = jacket(args, snapshot)
            case .rain: built = rain(args, snapshot)
            case .outdoor:
                switch sketch.detail {
                case "weekend": built = weekend(args, snapshot)
                case "nicest": built = nicest(args, snapshot)
                case "overview": built = overview(args, snapshot)
                default: built = outdoor(args, snapshot)
                }
            case .confidence: built = confidence(args, snapshot)
            case .hourly: built = hourly(args, snapshot)
            case .sky, .wind, .snowIce, .humidity, .daylight, .uv:
                built = topic(sketch.tool, args, snapshot)
            case .conditions, .comparison, .explanation:
                built = missing(.hourly, "That part of the forecast isn't available.")
            case .unsupported:
                let text = ForecastAssistantCopy.uncovered()
                built = ForecastAnswerDraft(toolText: text, spoken: text, canAnswer: true, anchors: [], expectsYes: nil)
            }
        }
        var copy = built
        copy.form = sketch.form
        return copy
    }

    /// Sky, wind, snow, humidity, sunrise, and UV already come back as the sentence to say.
    private static func topic(_ tool: ForecastToolName, _ args: ForecastToolArguments,
                              _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let result = ForecastGrounding.call(tool: tool, arguments: args, snapshot: snapshot)
        let spoken = ForecastGrounding.displayText(result)
        return ForecastAnswerDraft(toolText: spoken, spoken: spoken, canAnswer: result.canAnswer, anchors: [], expectsYes: nil)
    }

    private static func weekend(_ args: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let days = ForecastGrounding.resolveDays(args, snapshot)
        guard !days.isEmpty else {
            let text = "This forecast doesn't reach the weekend."
            return ForecastAnswerDraft(toolText: text, spoken: text, canAnswer: true, anchors: [], expectsYes: nil)
        }
        let units = snapshot.units
        let tz = snapshot.report.timeZone
        let parts = days.map { day -> String in
            let name = ForecastClock.weekdayLong(day.date, tz)
            let high = units.temperatureString(day.high, withUnit: true)
            let pop = Int((day.precipitationProbability ?? 0).rounded())
            return "\(name) reaches about \(high) with \(article(pop)) \(pop)% chance of rain"
        }
        let sentence = "The weekend looks like this: \(parts.joined(separator: ", and "))."
        return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: sentence), expectsYes: nil)
    }

    private static func nicest(_ args: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let days = ForecastGrounding.resolveDays(args, snapshot)
        guard !days.isEmpty else { return missing(.outdoor, ForecastGrounding.dailySummary(args, snapshot).text) }
        return daySentence(days, snapshot, role: "the nicest day")
    }

    private static func overview(_ args: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let days = ForecastGrounding.resolveDays(args, snapshot)
        guard !days.isEmpty else { return missing(.outdoor, ForecastGrounding.dailySummary(args, snapshot).text) }
        if days.count == 1 { return daySentence(days, snapshot, role: nil) }
        let units = snapshot.units
        let tz = snapshot.report.timeZone
        let first = ForecastClock.weekdayLong(days[0].date, tz)
        let last = ForecastClock.weekdayLong(days[days.count - 1].date, tz)
        let highs = days.map(\.high)
        guard let low = highs.min(), let high = highs.max() else {
            return missing(.outdoor, ForecastGrounding.dailySummary(args, snapshot).text)
        }
        let sentence = "\(first) through \(last), highs run from about \(units.temperatureString(low, withUnit: true)) to \(units.temperatureString(high, withUnit: true))."
        return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: sentence), expectsYes: nil)
    }

    private static func daySentence(_ days: [DailyForecast], _ snapshot: ForecastGroundingSnapshot, role: String?) -> ForecastAnswerDraft {
        let units = snapshot.units
        let tz = snapshot.report.timeZone
        switch ForecastGrounding.outdoorPick(days) {
        case .best(let day):
            let name = ForecastClock.weekdayLong(day.date, tz)
            let high = units.temperatureString(day.high, withUnit: true)
            let wind = units.speedString(day.windSpeedMax)
            let pop = Int((day.precipitationProbability ?? 0).rounded())
            let lead = role.map { "\(name) looks like \($0)" } ?? "\(name) looks"
            let sentence = "\(lead), with a high around \(high), wind near \(wind), and about \(article(pop)) \(pop)% chance of rain."
            return ready(sentence, anchors: [Double(Int(units.temperature(day.high).rounded()))], expectsYes: nil)
        case .none(let day, let pop):
            let name = ForecastClock.weekdayLong(day.date, tz)
            let sentence = role == nil
                ? "\(name)'s rain chance is about \(pop)%."
                : "No day this week stands out. The lowest rain chance is \(name) at about \(pop)%."
            return ready(sentence, anchors: [Double(pop)], expectsYes: nil)
        case .unreported:
            return ready("I can't describe that day, because it doesn't list a rain chance.", anchors: [], expectsYes: nil)
        }
    }

    private static func overnight(_ question: String, _ args: ForecastToolArguments,
                                  _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        guard ForecastGrounding.overnightWindow(args.dayOffset, snapshot) != nil else {
            return missing(.overnightLow, ForecastGrounding.overnightLow(args, snapshot).text)
        }
        guard let hour = ForecastGrounding.overnightMinimum(args.dayOffset, snapshot) else {
            return missing(.overnightLow, ForecastGrounding.overnightLow(args, snapshot).text)
        }
        let units = snapshot.units
        let when = ForecastClock.hour(hour.time, snapshot.report.timeZone)
        let temp = units.temperatureString(hour.temperature, withUnit: true)
        let shown = Int(units.temperature(hour.temperature).rounded())
        let sentence = "\(nightTitle(question)) low is around \(temp), bottoming out near \(when)."
        return ready(sentence, anchors: [Double(shown)], expectsYes: nil)
    }

    private static func jacket(_ args: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        guard let window = ForecastGrounding.resolveWindow(args, snapshot), !window.hours.isEmpty,
              let pick = ForecastGrounding.jacketPick(window.hours, snapshot) else {
            return missing(.jacket, ForecastGrounding.hourlyWindow(args, snapshot).text)
        }
        let units = snapshot.units
        let feels = units.temperatureString(pick.feelsC, withUnit: true)
        let when = ForecastClock.hour(pick.time, snapshot.report.timeZone)
        let wind = units.speedString(pick.windKmh)
        let body = pick.usedAir
            ? "It's about \(feels) at its coolest near \(when)"
            : "It feels like about \(feels) at its coolest near \(when)"
        let sentence: String
        if pick.under && pick.strong {
            sentence = "Yes. \(body), and the wind gets up to about \(wind)."
        } else if pick.strong {
            let lowered = body.prefix(1).lowercased() + body.dropFirst()
            sentence = "Yes. The wind gets up to about \(wind) tonight, and \(lowered)."
        } else if pick.under {
            sentence = "Yes. \(body), with wind around \(wind)."
        } else {
            sentence = "No. \(body), and the wind stays around \(wind)."
        }
        let shown = Int(units.temperature(pick.feelsC).rounded())
        return ready(sentence, anchors: [Double(shown)], expectsYes: pick.under || pick.strong)
    }

    private static func rain(_ args: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        guard let window = ForecastGrounding.resolveWindow(args, snapshot), !window.hours.isEmpty else {
            return missing(.rain, ForecastGrounding.rainTiming(args, snapshot).text)
        }
        let tz = snapshot.report.timeZone
        switch ForecastGrounding.rainPick(window.hours) {
        case .unreported:
            return ready("I can't tell whether it will rain then, because that window has no rain chances.",
                         anchors: [], expectsYes: nil)
        case .dry(let pop, let time):
            let sentence = "No. The highest chance is about \(pop)% near \(ForecastClock.hour(time, tz))."
            return ready(sentence, anchors: [Double(pop)], expectsYes: false)
        case .one(let pop, let time):
            let sentence = "Yes. Rain is likely near \(ForecastClock.hour(time, tz)), with about \(article(pop)) \(pop)% chance."
            return ready(sentence, anchors: [Double(pop)], expectsYes: true)
        case .span(let start, let end, let pop, let peak):
            let sentence = "Yes. Rain is likely from \(ForecastClock.hour(start, tz)) to \(ForecastClock.hour(end, tz)), peaking around \(pop)% near \(ForecastClock.hour(peak, tz))."
            return ready(sentence, anchors: [Double(pop)], expectsYes: true)
        }
    }

    private static func outdoor(_ args: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let days = ForecastGrounding.resolveDays(args, snapshot)
        guard !days.isEmpty else {
            return missing(.outdoor, ForecastGrounding.dailySummary(args, snapshot).text)
        }
        let units = snapshot.units
        let tz = snapshot.report.timeZone
        switch ForecastGrounding.outdoorPick(days) {
        case .best(let day):
            let name = ForecastClock.weekdayLong(day.date, tz)
            let high = units.temperatureString(day.high, withUnit: true)
            let wind = units.speedString(day.windSpeedMax)
            let pop = Int((day.precipitationProbability ?? 0).rounded())
            let sentence = "\(name) looks like the best day for yard work, with a high around \(high), wind near \(wind), and about \(article(pop)) \(pop)% chance of rain."
            return ready(sentence, anchors: [Double(Int(units.temperature(day.high).rounded()))], expectsYes: nil)
        case .none(let day, let pop):
            let name = ForecastClock.weekdayLong(day.date, tz)
            let sentence = "No day this week looks great for yard work. The lowest rain chance is \(name) at about \(pop)%."
            return ready(sentence, anchors: [Double(pop)], expectsYes: nil)
        case .unreported:
            return ready("I can't pick a yard-work day, because those days don't list rain chances.",
                         anchors: [], expectsYes: nil)
        }
    }

    private static func confidence(_ args: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let tool = ForecastGrounding.confidence(args, snapshot)
        guard tool.canAnswer else { return missing(.confidence, tool.text) }
        let days = ForecastGrounding.resolveDays(ForecastToolArguments(dayOffset: args.dayOffset, dayCount: 1), snapshot)
        guard let day = days.first else { return missing(.confidence, tool.text) }
        let tz = snapshot.report.timeZone
        let units = snapshot.units
        let insight = ForecastInsight.confidence(
            day: day, hourly: snapshot.report.hourly, timeZone: tz, now: snapshot.now,
            hourLabel: { ForecastClock.hour($0, tz) },
            delta: { Int(units.temperatureDelta($0).rounded()) },
            modelSeries: snapshot.report.modelSeries
        )
        let name = ForecastClock.weekdayLong(day.date, tz)
        let opener: String
        switch insight.level {
        case .low: opener = "Not very sure about \(name)."
        case .medium: opener = "Somewhat sure about \(name)."
        case .high: opener = "Fairly sure about \(name)."
        case nil: opener = "I can't say how sure to be about \(name)."
        }
        let sentence = insight.reason.map { "\(opener) \(soften($0))" } ?? opener
        return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: sentence), expectsYes: nil)
    }

    private static func hourly(_ args: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        guard let window = ForecastGrounding.resolveWindow(args, snapshot), !window.hours.isEmpty else {
            return missing(.hourly, ForecastGrounding.hourlyWindow(args, snapshot).text)
        }
        let units = snapshot.units
        let temps = window.hours.map(\.temperature)
        guard let low = temps.min(), let high = temps.max() else {
            return missing(.hourly, ForecastGrounding.hourlyWindow(args, snapshot).text)
        }
        let lowText = units.temperatureString(low, withUnit: true)
        let highText = units.temperatureString(high, withUnit: true)
        if lowText == highText {
            let shown = Double(Int(units.temperature(low).rounded()))
            return ready("It's about \(lowText) \(window.label).", anchors: [shown], expectsYes: nil)
        }
        let anchors = [low, high].map { Double(Int(units.temperature($0).rounded())) }
        return ready("Temperatures \(window.label) run from about \(lowText) to \(highText).",
                     anchors: anchors, expectsYes: nil)
    }

    private static func nightTitle(_ question: String) -> String {
        let tokens = QuestionSketchParser.tokenSet(question)
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let full = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        if let index = names.firstIndex(where: { tokens.contains($0) }) {
            return "\(full[index]) night's"
        }
        if tokens.contains("tomorrow") { return "Tomorrow night's" }
        return "Tonight's"
    }

    private static func article(_ n: Int) -> String {
        let s = String(n)
        if s.hasPrefix("8") || s.hasPrefix("11") || s.hasPrefix("18") { return "an" }
        return "a"
    }

    private static func soften(_ reason: String) -> String {
        if reason == ForecastConfidence.onlyOneForecast {
            return "There's only one forecast for that day."
        }
        if reason == ForecastConfidence.notEnoughOfTodayLeft {
            return "There isn't enough of the day left to judge."
        }
        var text = reason
        if text.hasPrefix("Models ") {
            text = "The models " + text.dropFirst("Models ".count)
        }
        if let regex = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?(?=\s*°)"#) {
            let ns = text as NSString
            if let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let at = text.index(text.startIndex, offsetBy: match.range.location)
                text.insert(contentsOf: "about ", at: at)
            }
        }
        if !text.hasSuffix(".") { text += "." }
        return text
    }

    private static func ready(_ sentence: String, anchors: [Double], expectsYes: Bool?) -> ForecastAnswerDraft {
        ForecastAnswerDraft(toolText: sentence, spoken: sentence, canAnswer: true, anchors: anchors, expectsYes: expectsYes)
    }

    private static func missing(_ focus: QuestionFocus, _ toolText: String) -> ForecastAnswerDraft {
        ForecastAnswerDraft(toolText: toolText, spoken: missingSentence(focus), canAnswer: false, anchors: [], expectsYes: nil)
    }

    private static func missingSentence(_ focus: QuestionFocus) -> String {
        switch focus {
        case .overnightLow:
            "I don't have tonight's low in this forecast."
        case .jacket:
            "I don't have enough of that forecast to say whether you'll want a jacket."
        case .rain:
            "I don't have those hours in this forecast, so I can't say whether it will rain."
        case .outdoor:
            "I don't have enough of the daily forecast to pick a yard-work day."
        case .confidence:
            "I don't have a confidence reading for that day."
        case .hourly:
            "I don't have those hours in this forecast."
        case .sky:
            "I don't have sky conditions for that part of the forecast."
        case .wind:
            "I don't have the wind for that part of the forecast."
        case .snowIce:
            "I don't have snow or ice in that part of the forecast."
        case .humidity:
            "I don't have humidity for that part of the forecast."
        case .daylight:
            "I don't have sunrise or sunset in this forecast."
        case .uv:
            "UV isn't in this forecast."
        case .conditions:
            "I don't have that condition in this forecast."
        case .comparison:
            "I can't compare those from this forecast."
        case .explanation:
            "The forecast doesn't say why."
        case .unsupported:
            ForecastAssistantCopy.uncovered()
        }
    }
}

/// Keeps a model sentence only when it answers in prose and uses numbers the draft supplied.
public enum ForecastAnswerComposer {
    public static func resolve(modelText: String, draft: ForecastAnswerDraft) -> ForecastAssistantTurn {
        var trimmed = modelText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if trimmed.lowercased().hasPrefix("answer:") {
            trimmed = String(trimmed.dropFirst("answer:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if accept(trimmed, draft: draft) {
            return ForecastAssistantTurn(text: trimmed, grounded: true, snapshots: [trimmed])
        }
        return ForecastAssistantTurn(text: draft.spoken, grounded: draft.canAnswer, snapshots: [draft.spoken])
    }

    static func accept(_ text: String, draft: ForecastAnswerDraft) -> Bool {
        guard !text.isEmpty, !text.contains("\n"), text.count <= 360 else { return false }
        let lower = text.lowercased()
        if lower.contains("insufficient") || lower.contains("feels-like") { return false }
        if lower.contains(": yes") || lower.contains(": no") || lower.contains("at or above") { return false }
        if lower.contains("best outdoor day:") { return false }
        if lower.hasPrefix("low confidence") || lower.hasPrefix("medium confidence") || lower.hasPrefix("high confidence") {
            return false
        }
        if text.filter({ $0 == "." || $0 == "!" }).count > 4 { return false }
        if !formMatches(lower, draft.form) { return false }
        for phrase in draft.mustMention where !lower.contains(phrase.lowercased()) { return false }
        let padded = " \(lower) "
        let verbs = [" is ", " are ", " feels ", " feel ", " looks ", " look ", " will ", " won't ",
                     " should ", " need ", " needs ", " skip ", " stays ", " gets ", " drops ",
                     " differ ", " differs ", " agree ", " agrees ", " likely ", " want ", " wants ",
                     " it's ", " there's ", " don't ", " doesn't ", " won't ", " isn't ", " have ", " run ", " runs ",
                     " reaches ", " lasts ", " brings ", " continues ", " makes ", " worth "]
        let opens = lower.hasPrefix("yes") || lower.hasPrefix("no") || lower.hasPrefix("it ")
        guard opens || verbs.contains(where: { padded.contains($0) }) else { return false }
        guard ForecastAnswerGuard.measuresAreInToolText(answer: text, toolText: draft.toolText) else { return false }
        let stated = ForecastAnswerGuard.numberValues(in: text)
        for anchor in draft.anchors {
            if !stated.contains(where: { ForecastAnswerGuard.equivalent($0, anchor) }) { return false }
        }
        if let expects = draft.expectsYes {
            let saysYes = lower.hasPrefix("yes") || padded.contains(" yes ")
            let saysNo = lower.hasPrefix("no") || padded.contains(" no ") || padded.contains(" don't ")
                || padded.contains(" do not ") || padded.contains(" skip ")
            if expects && saysNo && !saysYes { return false }
            if !expects && saysYes && !saysNo { return false }
        }
        return true
    }

    /// A when answer names a time. A yes/no answer opens with yes or no. A which answer names a choice.
    /// "No." is a yes/no answer. "No rain shows up" is a timing answer that the event never arrives.
    static func formMatches(_ lower: String, _ form: QuestionForm) -> Bool {
        let decision = lower.range(of: #"^(yes|no)\b\s*[.!:]"#, options: .regularExpression) != nil
        switch form {
        case .when:
            if decision { return false }
            return hasTimeCue(lower) || hasDenial(lower)
        case .yesNo:
            if lower.range(of: #"^(yes|no)\b"#, options: .regularExpression) != nil { return true }
            let gaps = ["can't tell", "can't say", "cannot tell", "cannot say", "don't have", "do not have"]
            return gaps.contains { lower.contains($0) }
        case .which:
            if decision { return false }
            return hasChoice(lower)
        case .comparison:
            let words = ["than", "same", "warmer", "cooler", "colder", "hotter", "wetter", "drier", "windier", "nicer",
                         "doesn't include", "does not include", "can't compare", "cannot compare", "versus"]
            return words.contains { lower.contains($0) }
        case .amount:
            return !decision
        case .explanation:
            let words = ["doesn't say why", "does not say why", "can't say why", "cannot say why",
                         "dew point", "wind chill", "means", "is the temperature", "ultraviolet", "pollen isn't"]
            return words.contains { lower.contains($0) } || hasDenial(lower)
        case .describe, .unsupported:
            return true
        }
    }

    private static func hasTimeCue(_ lower: String) -> Bool {
        let cues = ["today", "tonight", "tomorrow", "morning", "afternoon", "evening", "night", "now",
                    " am", " pm", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
                    "through", "until", "from ", "hour", "weekend", "week"]
        return cues.contains { lower.contains($0) }
    }

    private static func hasDenial(_ lower: String) -> Bool {
        let cues = ["doesn't", "does not", "don't", "do not", "isn't", "is not", "won't", "will not",
                    "never", "not in", "no rain", "no snow", "no ice", "no freeze", "no thunder", "no fog",
                    "no sunny", "no clear", "no wind", "shows up", "in this forecast", "isn't in"]
        return cues.contains { lower.contains($0) }
    }

    private static func hasChoice(_ lower: String) -> Bool {
        if hasTimeCue(lower) { return true }
        let cues = ["no day", "no time", "none", "doesn't", "isn't a", "not a",
                    "don't have", "do not have", "can't pick", "cannot pick", "can't say", "can't tell"]
        return cues.contains { lower.contains($0) }
    }
}
