import Foundation

/// The questions Ask Skyline offers before anyone types.
///
/// They come from this forecast and this hour, so nobody is offered a walk at 3 when it's 8 PM. A warning in effect
/// comes first, then rain, snow, or a windy stretch on the way, then what people ask at that time of day. Each one is
/// put to Skyline's own rules before it's offered, and dropped unless they settle it, so a tap gets a real answer on a
/// Mac with no model to ask.
public enum AskSkylinePresets {
    /// How many fit under the question box.
    public static let limit = 4

    /// The questions to offer for this forecast, the most pressing first. Empty when there is no forecast to ask about.
    public static func starterPrompts(for snapshot: ForecastGroundingSnapshot, limit: Int = limit) -> [String] {
        guard limit > 0, !snapshot.report.hourly.isEmpty else { return [] }
        let voice = ForecastVoice(snapshot)
        var offered: [String] = []
        for wordings in weather(voice) + timeOfDay(voice) {
            guard offered.count < limit else { break }
            // The first wording the rules settle. One that's already offered has had its turn.
            if let pick = wordings.first(where: { !offered.contains($0.question) && $0.isSettled(for: snapshot) }) { offered.append(pick.question) }
        }
        return offered
    }

    /// One question, and what its answer has to name when it's about one particular thing.
    struct Starter {
        var question: String
        var names: String?

        init(_ question: String, names: String? = nil) {
            self.question = question
            self.names = names
        }

        /// Whether Skyline's own rules settle it: a real answer, not the day's forecast in place of one, not an "I can't",
        /// and no go-ahead that would wait on a model's second look.
        func isSettled(for snapshot: ForecastGroundingSnapshot) -> Bool {
            let asked = AskQuestion(question, snapshot)
            let (draft, isSettled) = ForecastAnswers.answer(asked, snapshot)
            guard isSettled, draft.canAnswer, !draft.spoken.hasPrefix("I "), !ForecastReplies(asked).needsSecondLook(draft.spoken) else { return false }
            return names.map { draft.spoken.contains($0) } ?? true
        }
    }

    /// Gusts of 35 mph, or a steady 22, are where the wind rule starts calling it windy.
    private static let windyGust = 56.0, windySteady = 35.0
    /// An alert's name comes from the weather service. A longer one than this wouldn't fit in a question.
    private static let longestEvent = 48

    /// What this forecast gives people to ask about, the most pressing first. Each entry is one topic, with the
    /// wordings to try for it in order.
    private static func weather(_ v: ForecastVoice) -> [[Starter]] {
        var topics: [[Starter]] = []
        // The most serious warning is the one the rules speak to: what to do about it, and when it ends.
        if let alert = v.report.activeAlerts(at: v.now).max(by: { $0.severity < $1.severity }) {
            let event = alert.event.trimmingCharacters(in: .whitespacesAndNewlines)
            let named = event.isEmpty || event.count > longestEvent ? [] : [Starter("What should I do about the \(event)?", names: event)]
            // The rules know the common kinds by name. Any other is still "the weather alert".
            topics.append(named + [Starter("What should I do about the weather alert?", names: event.isEmpty ? nil : event)])
        }
        let tomorrowEnds = v.start(ofDay: 2)
        let wet = v.spellsAhead.filter { $0.chance >= ForecastVoice.possible || v.isUnderway($0) }
        // Rain that's falling, or due by the end of tomorrow.
        if let rain = wet.first(where: { !$0.isFrozen }), rain.start < tomorrowEnds {
            topics.append([Starter(v.isUnderway(rain) ? "When will the rain stop?" : rain.kind == .storms ? "When do the storms start?" : "When does the rain start?")])
        }
        // Snow and ice are worth asking about days ahead.
        if let frozen = wet.first(where: \.isFrozen) {
            let timing = Starter(v.isUnderway(frozen) ? "When will the snow stop?" : "When does the snow start?")
            if frozen.kind == .ice {
                topics.append([Starter("Will the roads be icy?")])
            } else {
                // How much is what people ask first, when the forecast says.
                topics.append(frozen.isSized && frozen.snowCM >= 0.5 ? [Starter("How much snow will we get?"), timing] : [timing])
            }
        }
        let windy = (v.windySpells(v.now, tomorrowEnds, over: windyGust) + v.windySpells(v.now, tomorrowEnds, over: windySteady, isSteady: true)).min { $0.from < $1.from }
        if let windy {
            let day = v.offset(windy.from) > 0 ? "tomorrow" : v.hour(windy.from) >= 18 ? "tonight" : "today"
            topics.append([Starter(windy.from <= v.now.addingTimeInterval(3600) ? "When will the wind die down?" : "How windy will it get \(day)?")])
        }
        return topics
    }

    /// What people ask at this time of day, for the places the forecast leaves free.
    private static func timeOfDay(_ v: ForecastVoice) -> [[Starter]] {
        let hour = v.hour(v.now), weekday = v.calendar.component(.weekday, from: v.now)
        // On Sunday, and by Saturday evening, the weekend is mostly behind us, and the week ahead is what's left to ask about.
        let outlook = weekday == 1 || (weekday == 7 && hour >= 17) ? "What's the week ahead looking like?" : "How's the weekend looking?"
        let outside = "What's the best day to be outside this week?"
        let asks: [String]
        switch hour {
        case 5..<12:
            asks = ["What should I wear today?", "What's the best time for a walk today?", outlook, outside]
        case 12..<17:
            asks = ["Do I need a jacket tonight?", "What's this evening looking like?", outlook, outside]
        case 17..<22:
            asks = ["Do I need a jacket tonight?", "What's tomorrow looking like?", outlook, "What should I wear tomorrow?"]
        default:
            // Overnight. After midnight, the day people call "tomorrow" has already started.
            let day = hour < 5 ? "today" : "tomorrow"
            asks = ["How cold will it get tonight?", "What's \(day) looking like?", "What should I wear \(day)?", outlook]
        }
        // The last two stand in for any of the others that this forecast can't answer.
        return (asks + [outside, "What's tomorrow looking like?"]).map { [Starter($0)] }
    }
}
