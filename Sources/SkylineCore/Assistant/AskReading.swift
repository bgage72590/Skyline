import Foundation

/// How the on-device model reads a question that Skyline's rules don't know: what the person has in mind, and what
/// weather it takes. The model sees only the question. It never sees the forecast and never writes the answer, so
/// it has no numbers to get wrong.
public struct AskReading: Equatable, Sendable {
    public enum Subject: String, CaseIterable, Sendable {
        /// Something to do, or somewhere to go.
        case plan
        /// What the weather will be like.
        case weather
        /// Nothing the weather decides.
        case other
    }

    /// The least warmth it needs.
    public enum Warmth: String, CaseIterable, Sendable { case any, aboveFreezing, mild, warm }
    public enum Light: String, CaseIterable, Sendable { case any, day, night }

    public var subject: Subject
    public var isOutdoors: Bool
    public var needsCalm: Bool
    public var needsClearSky: Bool
    public var warmth: Warmth
    public var light: Light

    public init(subject: Subject, isOutdoors: Bool = false, needsCalm: Bool = false, needsClearSky: Bool = false,
                warmth: Warmth = .any, light: Light = .any) {
        self.subject = subject
        self.isOutdoors = isOutdoors
        self.needsCalm = needsCalm
        self.needsClearSky = needsClearSky
        self.warmth = warmth
        self.light = light
    }

    /// The plan in the terms the activity rules use. It has no name, because the model's words are never shown.
    /// Asked about ordinary plans, the model says most of them need mild, clear daylight. So its warmth only turns a
    /// yes into a maybe, and what the person wrote decides about the light and the sky.
    func activity(for q: AskQuestion) -> ForecastReplies.Activity {
        var a = ForecastReplies.Activity(name: "", pattern: "")
        a.gust = needsCalm ? 22 : 35
        a.needsClear = needsClearSky && q.has(#"\b(see|watch\w*|view\w*|spot|catch|sky|skies|stars?|moon|sunrise|sunset|eclipse|comet|planets?|satellites?|space station|iss)\b"#)
        a.needsDaylight = light == .day && q.period?.isNight != true
        a.needsDark = light == .night
        if light == .night { a.usual = 17..<24 }
        switch warmth {
        case .any: a.ceiling = 104
        case .aboveFreezing: (a.comfort, a.ceiling) = (34, 100)
        case .mild: (a.comfort, a.ceiling, a.ideal) = (48, 93, 68)
        case .warm: (a.floor, a.comfort, a.ceiling, a.ideal) = (50, 66, 100, 80)
        }
        return a
    }
}

extension AskReading {
    /// What the model is told. The question follows as the prompt.
    public static let instructions = """
    People ask a weather app about their plans. Work out what weather each question needs. Don't answer it.
    subject: plan if they want to do something, go somewhere, or leave something outside. weather if they ask what the weather will do. other if the weather has nothing to do with it, such as stocks, movies, scores, or recipes.
    isOutdoors: true if any of it happens outside, including work on a roof, yard, car, or fence.
    needsCalm: true if strong wind would spoil it or make it unsafe, as with ladders, tents, and paper.
    needsClearSky: true only if they want to see the sky.
    warmth: the least warmth it needs. any if cold is fine, aboveFreezing if only a freeze matters, mild for light-jacket weather, warm for T-shirt weather.
    light: day if it needs daylight, night if it needs the dark, any if it doesn't matter.
    """

    static let maxQuestionCharacters = 300

    static func prompt(_ question: String) -> String { "Question: \(question.prefix(maxQuestionCharacters))" }
}

extension ForecastReplies {
    /// The answer to a question the on-device model had to read.
    func answer(_ reading: AskReading) -> Reply {
        var reply: Reply
        switch reading.subject {
        case .other:
            guard let p = q.period else { return Reply(text: ForecastAssistantCopy.uncovered()) }
            reply = say(nil, "I can only help with the weather", dayLine(p))
        case .weather:
            reply = general()
        case .plan:
            reply = reading.isOutdoors || reading.needsClearSky ? decide(reading.activity(for: q)) : getThere()
        }
        reply.text = tidy(reply.text)
        return checked(reply)
    }

    /// A plan that isn't outside only has to be reached, so all that matters is weather rough enough to slow anyone down.
    func getThere() -> Reply {
        let p = span
        let feels = v.hours(p.start, p.end).map { f($0.apparentTemperature ?? $0.temperature) }
        let isExtreme = (feels.min() ?? 50) <= 20 || (feels.max() ?? 50) >= 100
        guard roadTrouble(p) == nil, !isExtreme else { return general() }
        return say(nil, "The weather shouldn't get in the way \(p.phrase)", dayLine(p), alertNote(after: p.start))
    }
}
