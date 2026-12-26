import Foundation

/// Questions across the saved cities: "which of my cities is warmest today?", "is it raining in Miami or Chicago?",
/// "will it rain in Miami tomorrow?"
///
/// Ask Skyline used to know one city, the one on screen, and told the person to go and pick the other. The app
/// already holds a forecast for every saved city, so these answer from those. Nothing is fetched, and no model is
/// asked. A city that isn't saved is still turned down the way it was (`limits`).
///
/// They run inside `topic()`, so the danger check and the safety rules have already had the question. A question
/// handed on to another city's forecast goes through all of them again there.
extension ForecastReplies {
    private enum Measure { case warm, cold, rain, dry, snow, wind }

    private struct CityView {
        var name: String
        var voice: ForecastVoice
        var isHere: Bool
    }

    /// A forecast older than this doesn't go into a comparison. Cities the window isn't showing refresh every 3 hours.
    private static let freshEnough: TimeInterval = 12 * 3600

    /// Names that are also plain words. They count as a city only after "in" or "for".
    private static let plainWords: Set<String> = ["nice", "mobile", "reading", "bath", "orange", "normal", "bend", "hope", "surprise", "cool",
                                                  "sandy", "union", "liberty", "opportunity", "page", "many", "moody", "start", "home"]

    /// Nil when the question isn't about another saved city, or when no other city is saved.
    func acrossCities() -> Reply? {
        let others = v.snapshot.others
        guard !others.isEmpty, !isGrave, !q.has(#"\bwhy\b"#) else { return nil }
        let raw = q.raw
        let named = others.filter { names($0.name) }
        let namesHere = AskQuestion.matches(#"\b(?:here|this city)\b"#, raw) || names(place)
        let asksAll = AskQuestion.matches(#"\b(?:cities|places|locations|towns)\b|\bwhich (?:city|place|location|town)\b|\bwhere (?:is|will|does|did|has) it\b|\bany ?where\b"#, raw)
        guard asksAll || !named.isEmpty else { return nil }
        let here = CityView(name: place, voice: v, isHere: true)
        func view(_ city: ForecastGroundingSnapshot.City) -> CityView {
            CityView(name: city.name, voice: ForecastVoice(ForecastGroundingSnapshot(report: city.report, units: v.units, now: v.now)), isHere: false)
        }
        let measure = self.measure
        if named.isEmpty {
            // "Which of my cities is warmest today?"
            guard let measure else { return nil }
            return ranked([here] + others.map(view), by: measure, isAll: true)
        }
        // "Is it raining in Miami or Chicago?", "is it warmer in Miami than here?"
        let isCompared = AskQuestion.matches(#"\b(?:than|or|vs|versus|which|compar\w*|warmer|colder|cooler|hotter|wetter|rainier|drier|windier|snowier|warmest|coldest|hottest|wettest|windiest)\b"#, raw)
        if let measure, isCompared, named.count + (namesHere ? 1 : 0) >= 2 {
            return ranked((namesHere ? [here] : []) + named.map(view), by: measure, isAll: false)
        }
        return handedOn(named)
    }

    /// Whether the question names a saved city: "in Miami", "Miami or Chicago", "Chicago's forecast".
    private func names(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.count >= 3 else { return false }
        let word = NSRegularExpression.escapedPattern(for: lower)
        if AskQuestion.matches("\\b(?:in|for|at|near|around|to|from|than) (?:the )?\(word)\\b", q.raw) { return true }
        guard !Self.plainWords.contains(lower) else { return false }
        // "Miami or Chicago", "Chicago weather", "Miami's forecast", "how is Boston looking".
        return AskQuestion.matches("\\b\(word)(?:'s)? (?:weather|forecast|temp\\w*|highs?|lows?|radar|or|vs|versus|and|looking|right now|today|tonight|tomorrow)\\b|\\b(?:or|vs|versus|and|about|is|does) \(word)\\b", q.raw)
    }

    /// What a question compares the cities by. Nil when it's none of these.
    private var measure: Measure? {
        let raw = q.raw
        if AskQuestion.matches(#"\b(?:snow\w*|flurr\w*)\b"#, raw) { return .snow }
        if AskQuestion.matches(#"\b(?:dry|drier|driest)\b"#, raw) { return .dry }
        if AskQuestion.matches(#"\b(?:rain\w*|wet\w*|shower\w*|precip\w*|umbrella|storm\w*|pour\w*)\b"#, raw) { return .rain }
        if AskQuestion.matches(#"\b(?:wind\w*|gust\w*|breez\w*)\b"#, raw) { return .wind }
        if AskQuestion.matches(#"\b(?:cold\w*|cool\w*|chill\w*|lowest|freez\w*)\b"#, raw) { return .cold }
        if AskQuestion.matches(#"\b(?:warm\w*|hot|hott\w*|heat|highest|toast\w*)\b"#, raw) { return .warm }
        return nil
    }

    /// The day a comparison is about, counted from today, or nil for this minute.
    private var comparedDay: Int? {
        let raw = q.raw
        let named = AskQuestion.namedDay(q.text, q.reading, v)
        if q.reading.isNow || AskQuestion.matches(#"\b(?:right now|currently|at the moment)\b"#, raw) { return nil }
        // "Is it raining in Miami or Chicago?", "is it warmer in Boston than here?" with no day: now.
        if named == nil, AskQuestion.matches(#"\b(?:is|are) (?:it|they|\w+) (?:\w+ ){0,2}(?:rain\w*|snow\w*|warm\w*|cold\w*|cool\w*|hot\w*|wind\w*|wet\w*|dry\w*)"#, raw)
            || (named == nil && AskQuestion.matches(#"\bwhere is it\b"#, raw)) { return nil }
        return min(max(named ?? 0, 0), 9)
    }

    // MARK: Comparing

    private func ranked(_ cities: [CityView], by measure: Measure, isAll: Bool) -> Reply? {
        let day = comparedDay
        let fresh = cities.filter { v.now.timeIntervalSince($0.voice.snapshot.report.freshnessDate) <= Self.freshEnough }
        let stale = cities.filter { c in !fresh.contains { $0.name == c.name } }.map(\.name)
        let when = day.map { v.day(v.start(ofDay: $0)) } ?? "right now"
        var scored: [(city: CityView, value: Double)] = fresh.compactMap { city in
            value(of: measure, in: city, day: day).map { (city, $0) }
        }
        guard scored.count >= 2 else { return nil }
        let count = scored.count
        let group = isAll ? "your \(count) cities" : Self.list(scored.map(\.city.name))
        let left = stale.isEmpty ? nil : "\(Self.list(stale)) \(stale.count == 1 ? "has" : "have") no recent forecast on this Mac, so \(stale.count == 1 ? "it's" : "they're") left out"
        func named(_ entry: (city: CityView, value: Double), _ text: String) -> String { "\(entry.city.name) (\(text))" }
        var reply: Reply
        switch measure {
        case .warm, .cold:
            scored.sort { measure == .warm ? $0.value > $1.value : $0.value < $1.value }
            let word = measure == .warm ? (count == 2 ? "warmer" : "the warmest") : (count == 2 ? "colder" : "the coldest")
            let what = day == nil ? "at" : measure == .warm ? "with a high of" : "with a low of"
            let first = scored[0], rest = scored.dropFirst()
            let lead = "\(first.city.name) is \(word)\(count > 2 ? " of \(group)" : "") \(when), \(what) \(v.temp(first.value))"
            let others = count == 2 ? "\(rest[rest.startIndex].city.name) is at \(v.temp(rest[rest.startIndex].value))"
                : "Then \(Self.list(rest.prefix(3).map { named($0, v.temp($0.value)) }))"
            let last = count > 4 ? scored.last.map { "\($0.city.name) is the \(measure == .warm ? "coldest" : "warmest") at \(v.temp($0.value))" } : nil
            reply = say(nil, lead, others, last, left)
        case .rain, .dry:
            if day == nil {
                let wet = scored.filter { $0.value > 0 }.map(\.city.name), dry = scored.filter { $0.value == 0 }.map(\.city.name)
                if wet.isEmpty { reply = say(measure == .dry ? .yes : .no, "\(isAll ? "None of \(group) has" : "Neither has") rain or snow falling right now", left) }
                else { reply = say(nil, "Rain or snow is falling in \(Self.list(wet)) right now", dry.isEmpty ? nil : "\(Self.list(dry)) \(dry.count == 1 ? "is" : "are") dry", left) }
                break
            }
            scored.sort { measure == .rain ? $0.value > $1.value : $0.value < $1.value }
            let first = scored[0], rest = scored.dropFirst()
            func chance(_ entry: (city: CityView, value: Double)) -> String { "\(Int(entry.value))%" }
            if measure == .rain, first.value < Double(ForecastVoice.possible) {
                reply = say(nil, "\(isAll ? "None of \(group) is" : "Neither is") likely to see rain \(when)", "The highest chance is \(chance(first)), in \(first.city.name)", left)
            } else {
                let lead = measure == .rain ? "\(first.city.name) has the best chance of rain \(when), at \(chance(first))"
                    : "\(first.city.name) looks driest \(when), with \(v.percent(Int(first.value))) chance of rain"
                reply = say(nil, lead, "Then \(Self.list(rest.prefix(3).map { named($0, chance($0)) }))", left)
            }
        case .snow:
            let snowy = scored.filter { $0.value >= 0.5 }.sorted { $0.value > $1.value }
            if snowy.isEmpty { reply = say(.no, "\(isAll ? "None of \(group) has" : "Neither has") snow in the forecast \(when)", left) }
            else { reply = say(nil, "Snow is in the forecast \(when) for \(Self.list(snowy.prefix(4).map { named($0, "about \(v.snow($0.value))") }))", left) }
        case .wind:
            scored.sort { $0.value > $1.value }
            let first = scored[0], rest = scored.dropFirst()
            reply = say(nil, "\(first.city.name) is \(count == 2 ? "windier" : "the windiest") \(when), with wind up to \(v.speed(first.value))",
                        "Then \(Self.list(rest.prefix(3).map { named($0, v.speed($0.value)) }))", left)
        }
        // Facts about several places, and no go-ahead for anything.
        reply.yes = nil
        reply.isFinal = true
        reply.isChecked = true
        return reply
    }

    /// One city's number for a comparison. Each city's day is its own: "today" in Honolulu isn't New York's.
    private func value(of measure: Measure, in city: CityView, day: Int?) -> Double? {
        let cv = city.voice, report = cv.snapshot.report
        guard !report.hourly.isEmpty || !report.daily.isEmpty else { return nil }
        guard let day else {
            switch measure {
            case .warm, .cold: return report.current.temperature
            case .rain, .dry, .snow:
                let falling = report.current.condition
                if measure == .snow { return falling.category == .snow ? 1 : 0 }
                return falling.isPrecipitation ? 1 : 0
            case .wind: return report.current.windSpeed
            }
        }
        let start = cv.start(ofDay: day), end = cv.start(ofDay: day + 1)
        let card = cv.dailies(start, end).first
        switch measure {
        case .warm: return card?.high
        case .cold: return card?.low
        case .rain, .dry: return cv.chance(start, end).map(Double.init) ?? card?.precipitationProbability.map { $0.rounded() }
        case .snow: return card.map { $0.snowfallSum ?? 0 }
        case .wind: return cv.wind(start, end).map { max($0.gust, $0.steady) }
        }
    }

    // MARK: Another city's own forecast

    /// "Will it rain in Miami tomorrow?" is "will it rain tomorrow?", asked of Miami's forecast. The whole of Skyline's
    /// rules answer it there, the danger check and the safety rules first, the same as on Miami's own page. Nil when
    /// they have nothing specific to say, and then the question is turned down the way it always was.
    private func handedOn(_ cities: [ForecastGroundingSnapshot.City]) -> Reply? {
        // Several cities at once only for a plain question about the weather. A plan gets one city, so its yes or no
        // still opens the answer and still gets the second look.
        guard cities.count == 1 || (cities.count <= 3 && q.asksAboutWeather) else { return nil }
        let names = cities.map { NSRegularExpression.escapedPattern(for: $0.name) }.joined(separator: "|")
        let one = "(?:\(names))(?:'s)?"
        let question = q.original
            .replacingOccurrences(of: "(?i)\\b(?:(?:in|for|at|near|around)\\s+(?:the\\s+)?)?\(one)(?:\\s*(?:,|and|or|vs\\.?|versus)\\s*\(one))*", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        guard question.contains(where: \.isLetter) else { return nil }
        var parts: [(name: String, reply: Reply)] = []
        for city in cities {
            let there = ForecastGroundingSnapshot(report: city.report, units: v.units, now: v.now)
            guard let reply = ForecastReplies(AskQuestion(question, there)).answer(), reply.isSpecific, !reply.text.isEmpty else { return nil }
            parts.append((city.name, reply))
        }
        guard let first = parts.first else { return nil }
        var out: Reply
        if parts.count == 1 {
            out = Reply(text: Self.placed(first.reply.text, in: first.name), yes: first.reply.yes)
        } else {
            out = Reply(text: parts.map { "\($0.name): \($0.reply.text)" }.joined(separator: " "), yes: nil)
        }
        out.isFinal = true
        // Each was checked against its own city's weather. This city's has nothing to say about it.
        out.isChecked = true
        return out
    }

    /// A sentence's opening, ready to follow a comma: "Tomorrow looks dry" becomes "tomorrow looks dry". A weekday,
    /// a month and "I" keep their capital.
    private static func cityMidSentence(_ text: String) -> String {
        AskQuestion.matches(#"^(?:I\b|(?:Sun|Mon|Tues|Wednes|Thurs|Fri|Satur)day|January|February|March|April|May \d|June|July|August|September|October|November|December|[A-Z]{2,})"#, text)
            ? text : text.lowercasedFirst
    }

    /// "Yes. In Miami, tomorrow looks dry." The verdict still opens the answer, and the place comes before any fact.
    static func placed(_ text: String, in name: String) -> String {
        guard let verdict = text.range(of: verdictWord, options: .regularExpression) else {
            // "No rain…" and "Don't…" read wrongly after a comma, so those keep their sentence.
            if AskQuestion.matches(#"^(?:No\b|Don't|Never|Better not|I )"#, text) { return "For \(name): \(text)" }
            return "In \(name), \(cityMidSentence(text))"
        }
        let opening = text[verdict].trimmingCharacters(in: .whitespaces)
        let rest = text[verdict.upperBound...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? "\(opening) That's for \(name)." : "\(opening) In \(name), \(cityMidSentence(rest))"
    }
}
