import Foundation
@testable import SkylineCore

/// What every answer is held to, whatever its wording: the shape its question asks for, and a verdict its own facts support.
enum AnswerChecks {
    /// A when answer names a time. A yes/no answer opens with yes or no. A which answer names a choice.
    /// "No." is a yes/no answer. "No rain shows up" is a timing answer that the event never arrives.
    static func formMatches(_ lower: String, _ form: QuestionForm) -> Bool {
        let decision = lower.range(of: #"^(yes|no)\b\s*[.!:]"#, options: .regularExpression) != nil
        switch form {
        case .when:
            if decision { return false }
            return hasTimeCue(lower) || hasDenial(lower)
        case .yesNo:
            if lower.range(of: #"^(yes|no|not|possibly|probably|maybe|partly|a little)\b"#, options: .regularExpression) != nil { return true }
            let gaps = ["can't tell", "can't say", "cannot tell", "cannot say", "don't have", "do not have"]
            return gaps.contains { lower.contains($0) }
        case .which:
            if decision { return false }
            return hasChoice(lower)
        case .comparison:
            let words = ["than", "same", "both", "warmer", "cooler", "colder", "hotter", "wetter", "drier", "windier", "nicer",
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

    /// A yes or no has to be backed by the fact in the same sentence. A 5% rain chance does not
    /// support "no" for a swim, and a heavy rain chance does not support "yes, go" unless the
    /// sentence says the rain is later.
    static func reasonSupportsVerdict(question: String, spoken: String) -> Bool {
        let lower = spoken.lowercased()
        let yes = lower.range(of: #"^yes\b\s*[.!:]"#, options: .regularExpression) != nil
        let no = lower.range(of: #"^no\b\s*[.!:]"#, options: .regularExpression) != nil
        guard yes || no else { return true }
        let timing = ["moves in", "clears", "before", "after ", "until", "once", "go now", " now", "window"]
            .contains { lower.contains($0) }
        if (lower.contains("too cool") || lower.contains("too cold") || lower.contains("too hot")) && !lower.contains("°") {
            return false
        }
        if lower.contains("too windy") && !lower.contains("mph") && !lower.contains("km/h") && !lower.contains("m/s") {
            return false
        }
        if yes && !timing {
            if lower.contains("too cool") || lower.contains("too cold") || lower.contains("too hot") || lower.contains("too windy") {
                return false
            }
        }
        if no {
            let excused = lower.contains("doesn't look good") || lower.contains("does not look good")
                || lower.contains("isn't a good") || lower.contains("is not a good")
            if !excused && (lower.contains("go now") || lower.contains("looks good")) { return false }
        }
        guard decidesAnActivity(question) else { return true }
        let chances = percents(in: lower)
        let limiter = ["cool", "cold", "hot", "heat", "warm", "wind", "snow", "thunder", "ice", "freeze",
                       "frost", "fog", "humid", "muggy", "storm", "air quality", "dry"]
            .contains { lower.contains($0) }
        if no, chances.contains(where: { $0 <= 25 }), !limiter { return false }
        if yes, chances.contains(where: { $0 >= 50 }), !timing { return false }
        return true
    }

    private static func decidesAnActivity(_ question: String) -> Bool {
        let lower = question.lowercased()
        let activities = ["run", "walk", "dog", "swim", "bike", "picnic", "grill", "golf", "paint",
                          "mow", "laundry", "beach", "yard", "window", "drive", "fly"]
        guard activities.contains(where: { lower.contains($0) }) else { return false }
        return lower.contains("should") || lower.contains("can i") || lower.contains("could i")
            || lower.contains("good") || lower.contains("worth")
    }

    private static func percents(in text: String) -> [Int] {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+)\s*%"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            Int(ns.substring(with: $0.range(at: 1)))
        }
    }
}
