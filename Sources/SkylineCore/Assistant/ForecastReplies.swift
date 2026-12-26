import Foundation

/// The answers Skyline writes itself. Each is worked out from the forecast, so it comes out the same every time
/// and can be tested. For a question none of these recognise, the on-device model says what weather it takes (`AskReading`).
///
/// Every answer leads with what was asked, then adds the one or two facts that matter. The chance decides the
/// words: 90% and up is stated plainly, 55% and up is "likely", 30% and up is "a chance", and less is a no.
struct ForecastReplies {
    struct Reply: Equatable {
        var text: String
        /// The verdict, for a question that asks for one.
        var yes: Bool?
        /// False when no topic was recognised and this is only that day's forecast.
        var isSpecific = true
        /// Written by a rule that already weighs the danger, so nothing has to look at it again.
        var isChecked = false
        /// The hours a yes is about, when it's not the whole time asked about: "7 to 9 AM looks good".
        var window: AskPeriod?
        /// Not about this city's forecast: what its station already measured, or another saved city. Nothing from this
        /// forecast (the wind, where the rain forecast ends) is added to it.
        var isFinal = false
    }

    enum Verdict {
        case yes, somewhat, partly, maybe, unlikely, notReally, no

        /// For a question asked the other way round: "should I close the windows?"
        var opposite: Verdict {
            switch self {
            case .yes: .no
            case .no, .unlikely, .notReally: .yes
            default: self
            }
        }
    }

    let q: AskQuestion
    var v: ForecastVoice { q.voice }
    var place: String { v.report.location.name }

    init(_ question: AskQuestion) { q = question }

    /// Nil when nothing here covers the question.
    func answer() -> Reply? {
        if let reply = danger() { return reply }
        // Keep urgent and safety advice first; otherwise say plainly what a point forecast cannot tell.
        if let reply = unavailableStormDetail(), safety() == nil { return reply }
        if let reply = settledByWords(), safety() == nil { return reply }
        guard !v.report.hourly.isEmpty, !v.report.daily.isEmpty else { return nil }
        if let converted = inOtherUnits() { return converted }
        guard var reply = safety() ?? explain() ?? (isDefinition ? nil : askedParts() ?? topic()), !reply.text.isEmpty else { return nil }
        if reply.isFinal {
            if q.isChoice { reply.yes = nil }
            return checked(reply)
        }
        if let covered = pastTheRain(reply) { return covered }
        // "Between now and New Year's" can run past what the forecast covers.
        if q.reading.isDeadline, let day = q.reading.dayOffset, let last = v.lastDay, day > v.offset(last), !reply.text.contains(horizon) {
            reply.text += " The forecast only runs \(horizon)."
        }
        if let wind = missingWind(reply) { reply.text += " \(Self.sentence(wind))" }
        reply.text = tidy(reply.text)
        if q.isChoice { reply.yes = nil }
        return checked(reply)
    }

    /// Past the last hour of rain a forecast covers, "dry" would only mean that nobody said. So anything about rain is
    /// answered from the days it covers. Nil when the forecast covers all that was asked.
    private func pastTheRain(_ reply: Reply) -> Reply? {
        guard let end = v.rainEnds, AskQuestion.matches(#"\b(dry|driest|wet\w*|rain\w*|snow\w*|storm\w*|thunder\w*|ice|icy|showers?|precip\w*|umbrella)\b"#, q.text + reply.text.lowercased()) else { return nil }
        let p = q.period ?? ahead
        guard p.end > end.addingTimeInterval(2 * 3600) else { return nil }
        let gap = "this forecast doesn't cover rain or snow after \(v.offset(end) == 0 ? "today" : v.day(end.addingTimeInterval(-12 * 3600)))"
        // Most of a single day has to be covered, or the first half day of several.
        guard end.timeIntervalSince(p.start) > min(12 * 3600, p.end.timeIntervalSince(p.start) / 2) else {
            let days = v.dailies(p.start, p.end), highs = days.map(\.high), lows = days.map(\.low)
            return say(nil, "I can't say, because \(gap)", days.count == 1 ? "The high is \(v.temp(highs[0])) and the low is \(v.temp(lows[0]))" : highs.max().map { "The highs are \(v.temps(highs.min() ?? $0, $0))" })
        }
        guard var covered = ForecastReplies(q.within(end)).answer() else { return nil }
        covered.text += " \(Self.sentence(gap))"
        return covered
    }

    /// "Will wind or rain be a problem at noon?" asks about both, so an answer about the rain owes a word about the wind.
    private func missingWind(_ reply: Reply) -> String? {
        guard q.has(#"\bwind(s|y)?\b"#), q.has(#"\b(rain\w*|snow\w*|wet|storm\w*|temp\w*|cold|hot|warm)\b"#), !reply.text.contains("wind"), !reply.text.contains("usts"), !reply.text.contains(v.units.speedUnit) else { return nil }
        let p = span
        guard let wind = v.wind(p.start, p.end) else { return nil }
        return max(wind.gust, wind.steady) >= 20 ? "Gusts reach \(v.speed(max(wind.gust, wind.steady)))" : "The wind stays light, up to \(v.speed(max(wind.gust, wind.steady)))"
    }

    /// The first rule that covers the question.
    private func topic() -> Reply? {
        // What the forecast for this city can't say and Skyline knows anyway: another saved city's forecast, and what
        // this city's station has already measured. Both are nil without that data, and the danger check and the
        // safety rules have already run.
        if let known = acrossCities() ?? observed() { return known }
        // "Who won the game last night?" isn't about the game's weather.
        if q.reading.isHistory { return limits() }
        let topics: [() -> Reply?] = [accuracy, limits, alerts, twoTimes, hourly, afterRain, beforeHeat, sunStrength, dryAir, grossness, sweating, airQuality, moon, household, countedDays, shoes, travel, activity, clothing, rankedDay, compare,
                                      stopping, ice, snow, thunder, rain, storm, wind, daylight, humidity, pressure, temperature, sky, overview]
        for topic in topics {
            // With hours missing, a rule can recognize a question and still have nothing to say.
            if let reply = topic(), !reply.text.isEmpty { return reply }
        }
        return nil
    }

    /// "Flying out Thursday, will it be windy?" is about the wind, and "how cold will it get, and will it snow?" is two
    /// questions. Nil when the parts that ask don't stand on their own.
    private func askedParts() -> Reply? {
        let asks = q.asks
        // "Heading to a cabin in Vermont this weekend, will it snow?" The whole question knows it's about Vermont.
        guard !asks.isEmpty, asks.count <= 2, elsewhere == nil else { return nil }
        // "There's talk of a hurricane. Is anything headed our way?" needs the first part to make sense.
        if asks.count == 1, let ask = asks.first, !ask.has(Self.weatherWords), !ask.has(Self.clothes), !ask.has(#"\b(above|below|over|under|past) -?\d"#), !ForecastReplies(ask).namesActivity { return nil }
        // "Is there a heat advisory, and when does it end?" The first answer says when.
        // "What time is sunrise, and will there be clouds in the way?" is about the sky at sunrise.
        if asks.count == 2, asks[0].has(Self.sunTimes), asks[1].has(#"\b(cloud\w*|clear|see|visible|view|overcast|fog\w*)\b"#), var sun = ForecastReplies(asks[0]).topic() {
            let day = v.dailies(asks[0].period?.start ?? v.now, .distantFuture).first
            if let at = asks[0].has(#"\b(sunrise|sun (rise|rises|come|comes)|dawn)\b"#) ? day?.sunrise : day?.sunset {
                let near = v.hours(at.addingTimeInterval(-1800), at.addingTimeInterval(5400))
                sun.text += " It looks \(near.contains(where: ForecastVoice.isWet) ? "wet" : v.sky(near)) around then."
                return sun
            }
        }
        if asks.count == 2, asks[0].has(Self.alertWords), asks[1].has(#"^ (and )?(when|what time|how long|until when) (is|does|do|will|would) (it|that|this|they) "#) { return ForecastReplies(asks[0]).topic() }
        var replies: [Reply] = []
        for ask in asks {
            // "Is it dry enough?" and "is it too windy?" need the plan the rest of the question names.
            if asks.count == 1, ask.has(#"\b(enough|too \w+|(for|do|doing|with|by|of) (it|that|this|them)|(it|that|this) be (ok|okay|fine|safe))\b"#) { return nil }
            guard let reply = ForecastReplies(ask).topic(), reply.isSpecific else { return nil }
            replies.append(reply)
        }
        guard let first = replies.first else { return nil }
        guard let second = replies.dropFirst().first, second.text != first.text else { return first }
        // "Yes. Rain is likely… And yes: it feels like 45°F tonight."
        // What the first answer already said isn't said again.
        let fresh = second.text.replacingOccurrences(of: ". ", with: ".\n").split(separator: "\n").map(String.init).compactMap { line -> String? in
            if first.text.contains(line) { return nil }
            let parts = line.components(separatedBy: ", so ")
            return parts.count == 2 && first.text.contains(parts[0]) ? Self.sentence(parts[1]) : line
        }.joined(separator: " ")
        guard !fresh.isEmpty else { return first }
        let rest = fresh.replacingOccurrences(of: #"^(Yes|No)\. "#, with: "", options: .regularExpression)
        let joined = rest == fresh ? fresh
            : "And \(second.yes == true ? "yes" : "no"): \(Self.midSentence(rest))"
        return Reply(text: "\(first.text) \(joined)", yes: nil)
    }

    /// "Why is it windy?" and "what is a dew point?" have answers of their own.
    private var isDefinition: Bool {
        q.has(#"\bwhy\b|\bexplain\b|\bmeans?\b|\bmeaning\b|^ what (is|are) (a |an )?(dew ?point|wind chill|humidity|uv|heat index|aqi)\b"# + AskQuestion.notReading)
    }

    // MARK: Putting a reply together

    /// The verdict is spoken only when the question asks for one.
    func say(_ verdict: Verdict? = nil, _ sentences: String?...) -> Reply {
        var parts = sentences.compactMap { $0 }.filter { !$0.isEmpty }.map(Self.sentence)
        guard let verdict, q.isYesNo else { return Reply(text: parts.joined(separator: " ")) }
        let word = switch verdict {
        case .yes: "Yes."
        case .somewhat: "A little."
        case .partly: "Partly."
        case .maybe: "Possibly."
        case .unlikely: "Probably not."
        case .notReally: "Not really."
        case .no: "No."
        }
        let yes: Bool? = switch verdict {
        case .yes, .somewhat: true
        case .partly, .maybe: nil
        case .unlikely, .notReally, .no: false
        }
        // "Any sun, or just gray?" and "it doesn't warm up at all, does it?" get the facts, not a yes or no that could mean either.
        // "Partly. Partly cloudy…" says it twice.
        let isBare = q.isChoice || (verdict == .yes && q.isDoubting) || (verdict == .partly && parts.first?.hasPrefix("Partly") == true)
        if !isBare || parts.isEmpty { parts.insert(word, at: 0) }
        return Reply(text: parts.joined(separator: " "), yes: yes)
    }

    /// The opening `say` gives a verdict.
    static let verdictWord = #"^(Yes|No|A little|Partly|Possibly|Probably not|Not really)\. "#

    /// For a plan: the verdict says whether the weather suits it. "Will it be a problem?" turns it round.
    func suits(_ verdict: Verdict, _ sentences: String?...) -> Reply {
        let text = sentences.compactMap { $0 }.map(Self.sentence).joined(separator: " ")
        return say(q.isChoice ? nil : q.asksTrouble ? verdict.opposite : verdict, text)
    }

    /// For a hazard: the verdict says whether it's coming. "Will the power stay on?" turns it round.
    func warns(_ verdict: Verdict, _ sentences: String?...) -> Reply {
        let text = sentences.compactMap { $0 }.map(Self.sentence).joined(separator: " ")
        return say(q.isChoice ? nil : q.asksFine ? verdict.opposite : verdict, text)
    }

    /// Once an answer has named its one day, later times don't repeat it: "until 2 PM Thursday. It's heaviest from 5 to 11 AM."
    func tidy(_ text: String) -> String {
        var text = text
        if !v.hasGusts { for (gust, wind) in Self.steadyWords { text = text.replacingOccurrences(of: gust, with: wind) } }
        if !v.hasChances { text = text.replacingOccurrences(of: " (100%)", with: "") }
        let days = (0...max(1, (v.lastDay.map(v.offset) ?? 0) + 1)).flatMap { [v.day(v.start(ofDay: $0)), ForecastClock.weekdayLong(v.start(ofDay: $0), v.timeZone)] } + ["tonight"]
        let names = Set(days).sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: "((?:[AP]M|noon) )?\\b(\(names))\\b(?!')", options: .caseInsensitive) else { return text }
        var seen: Set<String> = []
        var out = "", from = text.startIndex
        for hit in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let name = Range(hit.range(at: 2), in: text) else { continue }
            let day = text[name].lowercased()
            // "4 PM tomorrow to 2 PM Thursday" keeps both.
            if hit.range(at: 1).location != NSNotFound, seen == [day], !text[name.upperBound...].hasPrefix(" to ") {
                out += text[from..<text.index(before: name.lowerBound)]
                from = name.upperBound
            }
            seen.insert(day)
        }
        return out + text[from...]
    }

    /// Without gusts in the forecast, its strongest number is the steady wind.
    private static let steadyWords = [("The strongest gusts are", "The strongest wind is"), ("Gusts only reach", "The wind only reaches"), ("Gusts reach", "The wind reaches"), ("gusts reach", "the wind reaches"),
                                      ("gusts only up to", "wind only up to"), ("gusts up to", "wind up to"), ("gusts to", "wind up to"), ("strong gusts", "strong wind")]

    static func sentence(_ text: String) -> String {
        let text = text.prefix(1).uppercased() + text.dropFirst()
        return text.hasSuffix(".") || text.hasSuffix("?") || text.hasSuffix("!") ? text : text + "."
    }

    /// A sentence to follow "And yes:". Names keep their capitals.
    static func midSentence(_ text: String) -> String {
        AskQuestion.matches(#"^(I|(Sun|Mon|Tues|Wednes|Thurs|Fri|Satur)day|Christmas|New Year|Thanksgiving|Easter|Halloween)\b"#, text) ? text : text.lowercasedFirst
    }

    static func list(_ items: [String]) -> String {
        guard items.count > 2 else { return items.joined(separator: " and ") }
        return items.dropLast().joined(separator: ", ") + ", and " + (items.last ?? "")
    }

    /// The time asked about, or the rest of today.
    var span: AskPeriod { q.period ?? AskQuestion.day(0, v, isNamed: false) }
    /// "through Monday", the end of the forecast.
    var horizon: String { v.lastDay.map { "through \(v.day($0))" } ?? "in this forecast" }

    /// From now to the end of the forecast.
    var ahead: AskPeriod {
        AskPeriod(shape: .days, start: v.now, end: v.start(ofDay: (v.lastDay.map(v.offset) ?? 0) + 1), name: "the days ahead", isNamed: false)
    }

    func story(_ p: AskPeriod) -> ForecastVoice.Story {
        var story = v.story(p.start, p.end)
        // A summer night starts in daylight, but nobody calls a night sunny.
        let dark = p.isNight ? story.hours.filter { !$0.isDay } : []
        if !dark.isEmpty { story.sky = v.sky(dark) }
        return story
    }

    func spells(in p: AskPeriod) -> [WetSpell] { v.spells(p.start, p.end).filter { $0.chance >= ForecastVoice.possible } }

    // MARK: Words the rules look for

    static let clothes = #"\b(umbrellas?|wear\w*|dress|jackets?|coats?|gloves|mittens|boots|hat|scarf|sweaters?|hoodie|sweatshirt|layers?|shorts|pants|jeans|sandals|raincoat|sunscreen|sunglasses|t-?shirt|bundl\w* up)\b"#
    static let weatherWords = #"\b(weather|forecast|temp\w*|uv|dew point|muggy|air quality|pollen|sunrise|sunset|rain\w*|snow\w*|storm\w*|cold\w*|hot|hotter|warm\w*|cool|cooler|chilly|freez\w*|heat|humid\w*|wind\w*|sun|sunny|cloud\w*|fog\w*|ice|icy|thunder\w*|highs?|lows?|wet|dry)\b"#

    static let alertWords = #"\b(alerts?|warnings?|advisor(y|ies)|advisories|watches|(storm|winter|flood|tornado|wind|heat|freeze) watch)\b"#

    // MARK: Alerts

    private func alerts() -> Reply? {
        guard q.has(Self.alertWords) else { return nil }
        let active = v.report.activeAlerts(at: v.now)
        let ahead = strongest(ahead).flatMap { strength($0) >= 1 ? "Looking ahead, \(tell($0).lowercasedFirst)" : nil }
        // "Tornado watch??" with only a heat advisory up: there isn't one, and here is what there is.
        if let hit = AskQuestion.groups(#"\b(tornado|(?:flash )?flood|wind|heat|freeze|frost|winter (?:storm|weather)|(?:severe )?thunderstorm|storm|hurricane|tropical storm|fog|air quality|blizzard|ice storm|snow squall|red flag|coastal flood)s? (?:watch(?:es)?|warnings?|advisor(?:y|ies)|alerts?)\b"#, q.text) {
            let kind = hit[1], same = active.filter { $0.event.lowercased().contains(kind) }
            if same.isEmpty { return say(v.report.knowsAlerts ? .no : nil, noAlert("\(kind) watch or warning"), active.isEmpty ? nil : "But \(Self.list(active.prefix(2).map(alertLine)))", ahead) }
            return say(.yes, Self.list(same.prefix(3).map(alertLine)))
        }
        guard !active.isEmpty else { return say(v.report.knowsAlerts ? .no : nil, v.report.knowsAlerts ? "There are no weather alerts for \(place) right now" : noAlert(""), ahead) }
        return say(.yes, Self.list(active.prefix(3).map(alertLine)))
    }

    /// "a Wind Advisory is in effect until 6 PM today", or "starts at 7 PM today and runs until…" for one that hasn't started.
    func alertLine(_ alert: WeatherAlert) -> String {
        let article = "AEIOU".contains(alert.event.prefix(1).uppercased()) ? "an" : "a"
        if alert.startsLater(at: v.now), let start = alert.startTime { return "\(article) \(alert.event) starts at \(v.at(start))\(alert.endTime.map { " and runs until \(v.at($0))" } ?? "")" }
        return "\(article) \(alert.event) is in effect\(alert.endTime.map { " until \(v.at($0))" } ?? "")"
    }

    /// The most serious alert still in effect at a given time, worth a word in any answer about being outside.
    func alertNote(after time: Date) -> String? {
        v.report.activeAlerts(at: v.now).filter { ($0.endTime ?? .distantFuture) > time }.max { $0.severity < $1.severity }.map(alertLine)
    }

    // MARK: Right now

    var rightNow: String {
        let now = v.report.current
        let sky = now.condition.isPrecipitation ? "with \(ForecastVoice.fallingWord(now.condition))" : "and \(ForecastVoice.skyWord(now.condition, isDay: now.isDay))"
        let feels = abs(v.units.temperature(now.apparentTemperature) - v.units.temperature(now.temperature)) >= 3 ? ", and it feels like \(v.temp(now.apparentTemperature))" : ""
        return "It's \(v.temp(now.temperature)) \(sky) right now\(feels)"
    }

    // MARK: Rain and snow

    /// What a wet-weather question is about.
    struct Falling {
        var noun: String
        var isNow: Bool
        var matches: (WetSpell) -> Bool
    }

    /// "When will it stop?", "is it letting up any time soon?" with nothing named: whatever is falling, or what comes next.
    private func stopping() -> Reply? {
        guard q.has(#"\b(it|this)\b( \w+){0,4} (stop\w*|let(ting)? up|quit\w*|end\w*|be (over|done)|die down|ease\w*|clear(ing)? (up|out)|taper\w*|pass\w*|last\w*|keep (going|up)|go(ing)? on|over|done)\b"#),
              !q.has(Self.weatherWords), q.topicWords.count <= 8, !namesActivity else { return nil }
        let spell = underway ?? spells(in: ahead).first
        guard underway != nil || v.report.current.condition.isPrecipitation else {
            guard let spell else { return say(nil, "\(rightNow)", "No rain or snow shows up \(horizon)") }
            return say(nil, "Nothing is falling right now", tell(spell))
        }
        if q.has(Self.isOver), q.isYesNo { return over(spell) }
        return fallingEnds(Falling(noun: spell?.noun ?? "rain", isNow: true) { _ in true }, spell)
    }

    private func rain() -> Reply? {
        // "How many inches are they calling for?" could be either.
        if q.has(#"\binches\b"#), !q.has(#"\b(rain\w*|snow\w*)\b"#), let most = strongest(q.period ?? ahead) {
            return falling(Falling(noun: most.isFrozen ? "snow" : "rain", isNow: false) { $0.isFrozen == most.isFrozen })
        }
        guard q.has(#"\b(rain\w*|showers?|drizzl\w*|umbrellas?|poncho|wet|dry|precip\w*|pour(ing)?(?! (concrete|cement|a|the))|downpours?|sprinkl(e|es|ing)|soak\w*|muddy)\b"#) else { return nil }
        let now = v.report.current.condition
        return falling(Falling(noun: "rain", isNow: now.isPrecipitation && now.category != .snow) { $0.kind != .snow })
    }

    private func snow() -> Reply? {
        guard q.has(#"\b(snow\w*|flurr\w*|blizzard\w*|accumulat\w*|wintry|slush\w*|sledding|plow\w*|shovel\w*)\b|\bwhite \w+day\b"#) else { return nil }
        let about = Falling(noun: "snow", isNow: v.report.current.condition.category == .snow) { $0.hasSnow }
        let ahead = spells(in: q.period ?? ahead).filter(about.matches)
        if q.has(#"\bwhite\b"#) {
            guard let first = ahead.first else { return say(.no, "There's no snow in the forecast \(q.period?.phrase ?? horizon)", spells(in: self.ahead).first(where: about.matches).map { v.says($0) }) }
            return say(first.isLikely && first.snowCM >= 1 ? .yes : .maybe, v.says(whole(first), chance: first.chance), v.amount(first).map { "Expect \($0)" } ?? (first.isSized ? "Only a dusting is expected" : unsized(first)))
        }
        // "A dusting, or something I have to shovel?", "will over 2 inches stick?"
        if q.has(#"\bdusting or\b"#) || q.limit(Self.sizes, needsWord: false) != nil, !ahead.isEmpty { return howMuch(about, ahead) }
        // "If it snows tomorrow, will it stick?" First, whether it does.
        if q.has(#"\bif\b"#), q.period != nil, ahead.isEmpty, !about.isNow { return falling(about) }
        if q.has(#"\bmelt\w*\b|\bsnow ?man\b.*\b(last|survive|make it)\b|\bsnow (last|stay|stick) around\b"#) { return melting() }
        if q.has(#"\b(stick\w*|accumulat\w*)\b"#), let first = ahead.first {
            let temps = v.hours(first.start, first.end.addingTimeInterval(1)).map(\.temperature)
            let ground = temps.isEmpty ? nil : temps.reduce(0, +) / Double(temps.count)
            let sticks = (ground ?? 0) <= 0.8 && first.snowCM >= 1
            if !first.isSized {
                return say((ground ?? 0) <= 0.8 ? .maybe : .unlikely, v.says(whole(first), chance: first.chance), ground.map { "It's about \(v.temp($0)) while it snows, \($0 > 0.8 ? "so most of it should melt" : "cold enough to stick")" }, unsized(first))
            }
            return say(sticks ? .yes : .unlikely, v.amount(first).map { "\($0) \(v.when(whole(first)))" } ?? "Only a trace falls \(v.when(whole(first)))",
                       ground.map { "It's about \(v.temp($0)) while it snows" + ($0 > 0.8 ? ", so most of it should melt" : "") })
        }
        if q.has(#"\b(shovel\w*|plow\w*)\b"#) {
            if let first = ahead.first, !first.isSized { return say(first.isLikely ? .maybe : .unlikely, v.says(whole(first), chance: first.chance), unsized(first)) }
            guard let first = ahead.first, first.snowCM >= 2.5 else {
                return say(ahead.isEmpty ? .no : .unlikely, ahead.first.map { "Only \(v.amount($0) ?? "a dusting") is expected, \(v.when(whole($0)))" }
                           ?? "There's no snow in the forecast \(q.period?.phrase ?? horizon)")
            }
            return say(.yes, "\(v.amount(first) ?? "Snow") is expected \(v.when(whole(first)))")
        }
        return falling(about)
    }

    /// The first day warm enough to melt it, once the snow has stopped.
    private func melting() -> Reply {
        let fresh = v.spellsAhead.last { $0.isFrozen && $0.isLikely }
        let start = max(q.period?.start ?? v.now, fresh.map { $0.end } ?? v.now)
        let days = v.dailies(start, ahead.end), end = q.period?.end ?? ahead.end
        let isLasting = !q.has(#"\bmelt\w*\b"#)
        guard let thaw = days.first(where: { f($0.high) >= 36 }) else {
            return say(isLasting ? .yes : .no, "It stays close to freezing \(horizon)", days.map(\.high).max().map { "The warmest it gets is \(v.temp($0))" })
        }
        let melts = thaw.date < end
        return say(melts == isLasting ? .no : .yes, "It gets above freezing \(v.day(thaw.date)), with a high of \(v.temp(thaw.high))",
                   fresh.map { "\(v.amount($0).map { "\($0) of snow" } ?? "Snow") is \($0.chance >= 90 ? "expected" : "likely") \(v.when($0))" })
    }

    /// The full stretch a clipped one is part of.
    func whole(_ part: WetSpell) -> WetSpell { v.whole(part) }

    /// The stretch as someone asking about `p` would tell it. Rain that began the day before runs "until 2 PM Thursday",
    /// and its total counts from the start of that day, the same as the day card.
    func shown(_ part: WetSpell, _ p: AskPeriod?) -> WetSpell {
        let all = whole(part)
        guard let p, p.shape == .day || p.shape == .part, !v.isUnderway(all), v.offset(all.start) < v.offset(p.start) else { return all }
        guard var rest = v.spells(v.start(ofDay: v.offset(p.start)), all.end.addingTimeInterval(1)).last else { return all }
        rest.isOngoing = true
        return rest
    }

    /// "Will the rain hold off?", "will the storm miss us?": yes would mean it stays dry.
    static let spared = #"\b(hold(s|ing)? off|stay(s|ing)? (away|dry|north|south|east|west|offshore)|miss(es|ing)? us|go(es|ing)? around us|skip(s|ping)? us|pass(es|ing)? us by|fizzle\w*|dodge|avoid|spared|in the clear|escape|out of here|without (any |getting )?(rain\w*|snow\w*|wet))\b"#

    static let endWords = #"\b(stop\w*|end|ends|ending|over|out of here|gone|move[sd]? (out|on|off|past)|let(s|ting)? up|clear(s|ing)? (up|out)|quit|done|taper\w*|until when|how long(?! (until|till|before))|lasts?|lasting|blow(s|ing)? over|pass(es|ed)?|how much (longer|more time))\b"#

    func falling(_ it: Falling) -> Reply {
        // "Will it hold off until tonight?" is about the hours before tonight.
        if q.has(Self.spared), let p = q.period, p.shape != .now, p.shape != .days, p.start > v.now, q.has(#"\b(until|till|til|before)\b"#) {
            let name = p.shape == .hour || p.shape == .hours ? "until \(v.at(p.start))" : "before \(p.name)"
            return ForecastReplies(q.about(AskPeriod(shape: .hours, start: v.now, end: p.start, name: name))).falling(it)
        }
        // "Rain or snow Friday?"
        if q.has(#"\b(rain|snow|sleet|ice)\w* or (be |just |all |mostly |still )?(rain|snow|sleet|ice)\w*\b"#), !q.asksWhen, !q.has(#"\bhow\b"#) {
            let p = q.period ?? self.ahead, coming = spells(in: p)
            guard !coming.isEmpty else { return say(nil, "Neither", q.period == nil ? "It looks dry \(horizon)" : looks("dry", p)) }
            return say(nil, coming.prefix(2).map { Self.sentence(v.says(shown($0, q.period), chance: $0.chance)) }.joined(separator: " "), coming.count == 1 ? v.amount(shown(coming[0], q.period)).map { "Expect \($0)" } : nil)
        }
        let ahead = spells(in: ahead).filter(it.matches)
        let hits = q.period.map { p in spells(in: p).filter(it.matches) } ?? ahead
        let sayNow = q.period?.shape == .now || (q.period == nil && q.has(#"\bis it (still |currently |already )?(\w+ing|wet|dry)\b(?!.*\b(later|soon|to)\b)|\b(has|did) (it|the \w+) (already )?(start\w*|stop\w*|end\w*)\b|\bis (it|the \w+) (over|done|gone|finished)( yet| now)? $"#))
        if sayNow { return fallingNow(it, ahead) }

        if let chance = howLikely(it, hits, ahead) ?? turning() { return chance }
        let isHowLong = q.has(#"\bhow (long|much time)\b.*\b(until|till|before)\b"#)
        let isStart = isHowLong || q.has(#"\b(start\w*|begin\w*|arriv\w*|hit|get here|move in)\b"#)
        if !isStart, q.has(Self.endWords) {
            if let by = byThen?.falling(it) { return isLasting ? flipped(by) : by }
            if q.has(Self.isOver), q.isYesNo { return over(hits.first ?? ahead.first) }
            // "When will the rain stop?" while it snows is about the snow.
            if q.period == nil, let now = underway, !it.matches(now) { return say(nil, "\(v.fallingNow(now)), not \(it.noun == "snow" ? "snowing" : "raining")", whenItEnds) }
            return fallingEnds(it, underway.flatMap { it.matches($0) ? $0 : nil } ?? hits.first ?? ahead.first)
        }
        if q.has(#"\b(break|gap|lull|dry (spell|stretch|window|period|time|hours?))\b|\bwhen .*\bdry\b"#), let first = hits.first ?? ahead.first {
            return dryGap(first)
        }
        if q.has(#"\bhow many (\w+ )?days\b"#) { return whichDays(it, hits) }
        if q.has(#"\bhow (much|many|deep)\b|\b(inches|amounts?|totals?)\b"#) || q.limit(Self.sizes, needsWord: false) != nil { return howMuch(it, hits) }
        if q.asksWhichDay { return whichDays(it, hits) }
        if q.asksWhen || isStart {
            guard let first = hits.first else { return nothing(it, ahead.first) }
            let later = hits.dropFirst().first
            let wait = whole(first).start.timeIntervalSince(v.now) / 3600
            let hours = Int(wait.rounded()), days = Int((wait / 24).rounded())
            let lead = !isHowLong || wait <= 0.5 || first.isWholeDay ? nil : hours <= 1 ? "About an hour" : hours < 48 ? "About \(hours) hours" : "About \(days) days"
            return say(.yes, lead, starts(first), later.map { v.says(whole($0), chance: $0.chance) })
        }
        // Nothing falls hard tonight when nothing falls tonight, whatever comes tomorrow.
        if q.has(#"\b(heavy|heavily|hard|pour(ing)?|downpours?|intense|bad)\b"#), let first = hits.first ?? (q.period == nil ? ahead.first : nil) {
            let all = shown(first, q.period)
            guard let worst = v.heaviest(all) ?? (all.heavyStart == nil ? nil : v.when(all)) else {
                guard all.isSized else { return say(.unlikely, "The forecast doesn't call it heavy", v.says(all, chance: first.chance)) }
                return say(.no, "It looks light: \(v.amount(all) ?? "very little") \(v.when(all))")
            }
            return say(.yes, "The heaviest \(all.noun) is \(worst)", v.amount(all).map { "The total is \($0)" })
        }
        let wantsDry = (q.has(#"\bdry\b"#) && !q.has(#"\b(rain\w*|wet|snow\w*)\b"#)) || q.has(Self.spared)
            // "Can I get away without an umbrella?"
            || q.has(#"\b(without|skip|leave|leaving|forget) (\w+ ){0,2}(umbrellas?|rain ?(coat|jacket|gear|boots))\b"#)
        guard let first = hits.first, q.period != nil || first.start < AskQuestion.day(0, v).end || it.noun == "snow" else {
            return nothing(it, ahead.first, wantsDry: wantsDry)
        }
        let isUmbrella = q.has(#"\b(umbrellas?|poncho|rain ?(coat|jacket|gear|boots))\b"#)
        let all = shown(first, q.period)
        let gust = v.wind(first.start, first.end.addingTimeInterval(1))?.gust ?? 0
        let verdict: Verdict = first.isLikely ? .yes : .maybe
        let opposite: Verdict = first.isLikely ? .no : .maybe
        // The size matters for a day or a whole storm, not for "will it rain at 3?" or an umbrella.
        let isBrief = q.period?.shape == .hour || q.period?.shape == .hours || isUmbrella
        let isInside = q.period.map { p in all.end < p.end || all.heavyStart.map { $0 < p.end } == true } ?? true
        let size = !isBrief && isInside && (all.snowCM >= 0.5 || all.rainMM >= 6) ? v.amount(all) : nil
        let heavy = isBrief || !isInside ? nil : v.heaviest(all).map { "It's heaviest \($0)" }
        return say(wantsDry ? opposite : verdict, v.says(all, chance: first.chance),
                   size.map { size in heavy.map { "\($0), and the total is \(size)" } ?? "Expect \(size)" } ?? heavy,
                   hits.dropFirst().first.map { v.says(whole($0), chance: $0.chance) },
                   isUmbrella && gust >= 56 ? "With gusts up to \(v.speed(gust)), a hooded jacket will do better than an umbrella" : nil)
    }

    /// "What's the chance of rain at 5?", "how sure are you about the snow?"
    private func howLikely(_ it: Falling, _ hits: [WetSpell], _ ahead: [WetSpell]) -> Reply? {
        let isSure = q.has(#"\b(how|are you|you) (sure|confident|certain|likely)\b"#), limit = q.limit("%|percent")
        guard isSure || limit != nil || (q.has(#"\b(chances?|probability|odds|percent)\b"#) && !q.has(#"^ (is|are|will|any|do|does|there)\b"#)) else { return nil }
        let p = span
        if !v.hasChances { return say(nil, "This forecast doesn't give chances", (hits.first ?? ahead.first).map { v.says(whole($0), chance: $0.chance) } ?? looks("dry", p)) }
        let other = q.period.flatMap { spells(in: $0).first }
        // "Is there more than a 50% chance?"
        if let limit {
            // The chance is for anything that falls, so it says nothing about snow in July.
            if hits.isEmpty, it.noun == "snow" || other != nil { return limit.isBelow ? flipped(nothing(it, ahead.first)) : nothing(it, ahead.first) }
            let chance = topChance(p)
            return say(limit.holds(Double(chance)) ? .yes : .no, "The chance of \(it.noun) is \(chance)% \(p.phrase)", hits.first.map { v.says(shown($0, q.period), chance: $0.chance) })
        }
        // "What are the chances it stays dry?" is the rest of the hundred.
        if !isSure, q.has(#"\b(stay\w*|be|is|it is|remain\w*|keeps?) dry\b|\b(no|not|without) (any )?rain\w*\b|\bnot (rain|snow)\b"#) {
            return say(nil, "About \(100 - topChance(p))% that it stays dry \(p.phrase.replacingOccurrences(of: "before ", with: "until "))", hits.first.map { v.says(shown($0, q.period), chance: $0.chance) } ?? nextOne(it, ahead.first))
        }
        if isSure {
            guard let first = hits.first else { return nil }
            let lead = first.chance >= 90 ? "Very sure" : first.chance >= 70 ? "Fairly sure" : first.isMoreLikelyThanNot ? "More likely than not" : "Not very sure"
            return say(nil, lead, v.says(shown(first, q.period), chance: first.chance))
        }
        if hits.isEmpty, let other {
            return say(nil, "\(topChance(p))% \(p.phrase), but as \(other.noun), \(v.when(shown(other, p)))", v.amount(shown(other, p)).map { "Expect \($0)" })
        }
        if it.isNow, let spell = underway, p.start <= v.now { return say(nil, "\(v.fallingNow(spell)) now", whenItEnds) }
        // The 15-minute forecast settles the stretch it covers, whatever the hourly chance says.
        if case .dry(let until)? = v.soon, p.end <= until {
            let hourly = v.chance(p.start, p.end) ?? topChance(p), isDoubtful = hourly >= ForecastVoice.possible
            return say(nil, isDoubtful ? "Low for now" : "\(hourly)% \(p.phrase)", "The 15-minute forecast looks dry for the next \(v.nowcastWindow)\(isDoubtful ? ", even though the hourly forecast gives \(v.percent(hourly)) chance" : "")")
        }
        if case .starts(let start)? = v.soon, start < p.end, let coming = hits.first ?? ahead.first { return say(nil, "Very likely", v.says(whole(coming))) }
        return say(nil, "\(topChance(p))% \(p.phrase)", hits.first.map { v.says(shown($0, q.period), chance: $0.chance) } ?? nextOne(it, ahead.first))
    }

    /// "Will the rain turn to snow?"
    private func turning() -> Reply? {
        guard q.has(#"\b(turn|change|switch|mix)\w* (over )?(in)?(to|with) (snow|ice|sleet|rain|freezing)\b"#) else { return nil }
        let coming = spells(in: q.period ?? ahead)
        if let mix = coming.first(where: { $0.kind == .mix || $0.kind == .ice }) { return say(.yes, v.says(whole(mix), chance: mix.chance), v.amount(whole(mix)).map { "Expect \($0)" }) }
        let isMixed = coming.contains(where: \.isFrozen) && coming.contains { !$0.isFrozen }
        return say(.no, isMixed ? "They come separately" : nil, coming.isEmpty ? "It looks dry \(q.period?.phrase ?? horizon)" : coming.prefix(2).map { Self.sentence(v.says(whole($0), chance: $0.chance)) }.joined(separator: " "))
    }

    /// "Rain should start around 4 PM tomorrow and last until 2 PM Thursday".
    private func starts(_ part: WetSpell) -> String {
        let all = whole(part)
        if v.isUnderway(all) { return "It has already started. \(whenItEnds)" }
        if case .starts(let start)? = v.soon, start <= all.start { return v.says(all, chance: part.chance) }
        guard part.isLikely, !all.isWholeDay, all.end > all.start else { return v.says(all, chance: part.chance) }
        return "\(all.noun) should start around \(v.at(all.start))\(part.chance < 90 ? " (\(part.chance)%)" : "") and last until \(v.at(all.end))"
    }

    private func fallingNow(_ it: Falling, _ ahead: [WetSpell]) -> Reply {
        // "Has it stopped?" wants a dry sky as much as "is it dry?" does.
        let wantsDry = q.has(#"\b(dry|stop\w*|end|ended|over|done|gone|finished)\b"#)
        if it.isNow { return say(wantsDry ? .no : .yes, "\(underway.map(v.fallingNow) ?? (it.noun == "snow" ? "It's snowing" : "It's raining")) now", whenItEnds) }
        let now = v.report.current.condition
        if now.isPrecipitation { return say(.no, "\(underway.map(v.fallingNow) ?? "It's \(now.description.lowercased())") now", whenItEnds) }
        let sky = "It's dry and \(ForecastVoice.skyWord(now, isDay: v.report.current.isDay))"
        return say(wantsDry ? .yes : .no, "\(sky) right now", nextOne(it, ahead.first))
    }

    /// What is falling now.
    var underway: WetSpell? { v.spellsAhead.first(where: v.isUnderway) }

    /// "It should stop in about 20 minutes", "It should end around 2 PM tomorrow".
    var whenItEnds: String {
        if case .stops(let end)? = v.soon { return "It should stop \(v.minutes(to: end))" }
        guard let spell = underway, !v.isEnding(spell) else { return v.soon == .lasts ? "It should last at least another \(v.nowcastWindow)" : "It should end soon" }
        return "It should end around \(v.at(spell.end))"
    }

    private func nextOne(_ it: Falling, _ next: WetSpell?) -> String {
        next.map { v.says($0) } ?? "No \(it.noun) shows up \(horizon)"
    }

    /// "Is the storm over?", "has it passed?"
    static let isOver = #"\b(is|are|has|have) (it|the \w+( \w+)?|that) (all |finally |basically |pretty much )?(over|done|gone|finished|passed|cleared|moved (out|on|off)|ended|stopped)\b(?! (?:by|after)\b)"#

    /// Not while it's still falling, and not when it hasn't come yet.
    private func over(_ spell: WetSpell?) -> Reply {
        if let now = underway { return say(.no, "\(v.fallingNow(now)) now", whenItEnds) }
        let dry = "It's \(v.report.current.condition.isPrecipitation ? "easing" : "dry") now"
        guard let spell, spell.start < v.now.addingTimeInterval(48 * 3600) else { return say(.yes, dry, spell.map { v.says(whole($0), chance: $0.chance) } ?? "No more rain or snow shows up \(horizon)") }
        return say(.no, "\(dry), but \(v.says(whole(spell), chance: spell.chance).lowercasedFirst)")
    }

    private func fallingEnds(_ it: Falling, _ spell: WetSpell?) -> Reply {
        // "Will it last over 3 hours?"
        let limit = q.limit(#"hours?\b(?! (?:before|after|later))"#, needsWord: !q.has(#"\b(last\w*|go on|keep up)\b"#))
        guard let spell else { return limit != nil ? nothing(it, nil) : say(.yes, "No \(it.noun) shows up \(horizon), so there's nothing to wait out") }
        let all = whole(spell), isNow = v.isUnderway(all)
        if let limit, !all.isWholeDay {
            let hours = max(1, Int((all.end.timeIntervalSince(isNow ? v.now : all.start) / 3600).rounded()))
            return say(limit.holds(Double(hours)) ? .yes : .no, "About \(hours) \(isNow ? "more " : "")hour\(hours == 1 ? "" : "s"), \(v.when(all))")
        }
        // "Will the rain be gone by this evening?" when it isn't due until tomorrow.
        if let p = q.period, all.start >= p.end { return say(.yes, looks("dry", p), v.says(all, chance: spell.chance)) }
        if isNow {
            let next = v.spellsAhead.first { $0.start > all.end && $0.chance >= ForecastVoice.possible && $0.start < all.end.addingTimeInterval(18 * 3600) }.map { "\(v.says($0, chance: $0.chance)), though" }
            if case .stops(let end)? = v.soon {
                if q.has(#"\bhow (long|much (longer|more time))\b"#) { return say(nil, "About \(Nowcast.minutes(until: end, now: v.now)) more minutes", next) }
                let inTime = q.period.map { $0.shape == .now || end < $0.end } ?? true
                return say(inTime ? .yes : .no, q.isYesNo ? "It should stop \(v.minutes(to: end))" : v.minutes(to: end), next)
            }
            if v.isEnding(all) { return say(.yes, "It should end soon", next) }
            let hours = max(1, Int((all.end.timeIntervalSince(v.now) / 3600).rounded()))
            if q.has(#"\bhow (long|much (longer|more time))\b"#) { return say(nil, "About \(hours) more hour\(hours == 1 ? "" : "s"), \(v.when(all))") }
            // "Will it stop soon?" is about the next couple of hours.
            let inTime = q.has(#"\b(soon|any ?time soon|any (minute|second)|shortly)\b"#) ? hours <= 2 : q.period.map { $0.shape == .now ? hours <= 2 : all.end < $0.end } ?? true
            return say(inTime ? .yes : .no, "\(q.isYesNo && !inTime ? "\(v.fallingNow(all)) now, and it" : q.has(Self.weatherWords) || !q.isYesNo ? "It" : "The \(all.noun)") should end around \(v.at(all.end))", v.heaviest(all).map { "It's heaviest \($0)" })
        }
        // "When will the rain stop?" before it has started.
        if !it.isNow, !q.isYesNo, q.period == nil, q.has(#"\bmuch longer\b|\bwhen (will|is|does) (it|this)\b"#) { return say(nil, "It isn't \(it.noun == "snow" ? "snowing" : "raining") right now", tell(spell)) }
        if q.has(#"\bhow (long|much longer)\b"#), !all.isWholeDay {
            let hours = max(1, Int((all.end.timeIntervalSince(all.start) / 3600).rounded()))
            return say(nil, "About \(hours) hour\(hours == 1 ? "" : "s"), \(v.when(all))")
        }
        // "Will it stop by noon?" has a yes or a no.
        let inTime = q.period.map { all.end < $0.end } ?? true
        let start = all.isWholeDay ? nil : "It starts around \(v.at(all.start))"
        return say(inTime ? .yes : .no, all.isWholeDay ? "\(it.noun) is in the forecast for \(v.day(all.start)), but not hour by hour yet" : "It should end around \(v.at(all.end))", start)
    }

    /// "Will the rain be over after tomorrow?" It is if it ends by then, so that's about the days up to there.
    private var byThen: ForecastReplies? {
        guard let p = q.period, p.isAfter else { return nil }
        let last = String(p.name.dropFirst(6))
        return ForecastReplies(q.about(AskPeriod(shape: .days, start: v.now, end: p.start, name: last == "today" ? last : "through \(last)")))
    }

    /// "Will it last after Thursday?" is the other way around.
    private var isLasting: Bool { q.has(#"\blast(?:s|ing)?\b"#) }

    /// What there is to say about the size of a spell without amounts.
    func unsized(_ spell: WetSpell) -> String { v.toldAmount(spell) ?? "This forecast doesn't say how much" }

    static let sizes = #"(?:inch(?:es)?|foot|feet|ft|cm|mm|centimet\w+|millimet\w+)\b"#

    /// "Will we get over 2 inches?" The total is an estimate, so a near miss is a maybe, and so is rain that may not come.
    private func fallsPast(_ limit: AskQuestion.Limit, _ total: Double, isSnow: Bool, isLikely: Bool) -> Verdict {
        let mm = limit.unit.hasPrefix("i") ? 25.4 : limit.unit.hasPrefix("f") ? 304.8 : limit.unit.hasPrefix("c") ? 10.0 : 1
        let size = limit.value * mm / (isSnow ? 10 : 1)
        // "Over an inch? Yes. About 1 inch" would contradict itself.
        let isLevel = limit.isStrict && (isSnow ? v.snow(total) == v.snow(size) : v.rain(total) == v.rain(size))
        if isLevel || abs(total - size) <= size * 0.1 { return .maybe }
        return (total < size) != limit.isBelow ? .no : limit.isBelow || isLikely ? .yes : .maybe
    }

    private func howMuch(_ it: Falling, _ hits: [WetSpell]) -> Reply {
        let isSnow = it.noun == "snow", limit = q.limit(Self.sizes, needsWord: false)
        // None at all is less than an inch.
        guard let first = hits.first else { return limit?.isBelow == true ? flipped(nothing(it, nil)) : nothing(it, nil) }
        // A whole day uses the day card's own total.
        let card = q.period.flatMap { p in p.shape == .day ? v.dailies(p.start, p.end).first : nil }
        let snow = card?.snowfallSum ?? hits.map(\.snowCM).reduce(0, +), total = isSnow ? snow : card?.precipitationSum ?? hits.map(\.rainMM).reduce(0, +)
        guard isSnow ? total >= 0.5 : v.isMeasurable(total) else {
            if let some = hits.first(where: { !$0.isSized }) { return say(nil, unsized(some), v.says(whole(first), chance: first.chance), v.heaviest(shown(first, q.period)).map { "It's heaviest \($0)" }) }
            return say(limit.map { $0.isBelow ? .yes : .no }, isSnow ? "A dusting at most" : "Hardly any", v.says(whole(first), chance: first.chance))
        }
        // "How many inches Thursday?" gets told which; "how much rain?" already knows.
        let amount = (isSnow ? v.snow(total) : v.rain(total)) + (q.has(#"\b(rain\w*|snow\w*|precip\w*)\b"#) ? "" : " of \(it.noun)")
        // "Like a sprinkle or a real soaking?"
        let size = !q.has(#"\b(sprinkle|drizzle|soaking|soaker|downpour|dusting|washout)\b"#) || !q.has(#"\bor\b"#) ? nil
            : isSnow ? (total < 2 ? "Just a dusting" : total < 12 ? "More than a dusting" : "A big one") : total < 2.5 ? "Just a sprinkle" : total < 12 ? "Somewhere in between" : "A real soaking"
        let when = q.period.map { hits.count == 1 && $0.shape != .day ? v.when(whole(first)) : $0.phrase } ?? (hits.count == 1 ? v.when(first) : horizon)
        let most = v.heaviest(shown(first, q.period)).map { "Most of it falls \($0)" }
        let kinds = hits.count > 1 && q.period?.shape != .day ? "It comes in \(hits.count == 2 ? "two" : "\(hits.count)") rounds, the first \(v.when(whole(first)))" : nil
        return say(limit.map { fallsPast($0, total, isSnow: isSnow, isLikely: first.isLikely || card != nil) }, size, "About \(amount) \(when)", !isSnow && snow >= 0.5 ? "That counts about \(v.snow(snow)) of snow, melted" : nil, kinds ?? most, first.isLikely || card != nil ? nil : "That's if it falls: the chance is \(first.chance)%")
    }

    private func whichDays(_ it: Falling, _ hits: [WetSpell]) -> Reply {
        var days: [(offset: Int, chance: Int)] = []
        for hit in hits {
            for offset in v.offset(hit.start)...max(v.offset(hit.start), v.offset(hit.end)) where !days.contains(where: { $0.offset == offset }) {
                let daily = v.dailies(v.start(ofDay: offset), v.start(ofDay: offset + 1)).first?.precipitationProbability
                days.append((offset, Int((daily ?? Double(hit.chance)).rounded())))
            }
        }
        guard !days.isEmpty else { return nothing(it, nil) }
        let count = !q.has(#"\bhow many\b"#) ? nil : days.count == 1 ? "One day" : "\(["", "", "Two", "Three", "Four", "Five", "Six", "Seven"][min(days.count, 7)]) days"
        return say(nil, count, "\(it.noun) is in the forecast for " + Self.list(days.prefix(4).map { "\(v.day(v.start(ofDay: $0.offset))) (\($0.chance)%)" }),
                   q.period?.shape == .days || q.period == nil ? "The other days look dry" : nil)
    }

    private func dryGap(_ spell: WetSpell) -> Reply {
        let p = q.period ?? ahead
        let dry = v.hours(p.start, p.end).filter { !ForecastVoice.isWet($0) && (q.period != nil || $0.time > spell.start) }
        var runs: [[HourlyForecast]] = []
        for hour in dry {
            if let last = runs.last?.last, hour.time.timeIntervalSince(last.time) <= 3700 { runs[runs.count - 1].append(hour) } else { runs.append([hour]) }
        }
        guard let run = runs.first(where: { $0.count >= 3 }), let from = run.first?.time, let to = run.last?.time else {
            return say(.no, "It stays wet \(p.phrase)", v.says(whole(spell), chance: spell.chance))
        }
        // The same clock times the wet stretches use: dry from the hour one ends to the hour the next begins.
        let closes = to >= p.end.addingTimeInterval(-3700), opens = q.period != nil && from.timeIntervalSince(max(p.start, v.now)) < 3600
        let ends = from.addingTimeInterval(-3600), begins = to.addingTimeInterval(3600)
        return say(.yes, opens ? "It's dry until \(v.at(begins))" : closes ? "It's dry after \(v.at(ends))" : "It's dry from \(v.range(ends, begins))",
                   v.says(whole(spell), chance: spell.chance))
    }

    /// Nothing at 30% or more in the time asked about.
    private func nothing(_ it: Falling, _ next: WetSpell?, wantsDry: Bool = false) -> Reply {
        let p = span
        let other = spells(in: p).first
        let chance = topChance(p)
        let coming = next.map { v.says($0, chance: $0.chance) }
        if let other, !wantsDry, !it.matches(other) {
            let whole = shown(other, p)
            // "Will it snow at 5?", in the one icy hour of a snowstorm: that hour is told on its own.
            let all = it.noun == "snow" && it.matches(whole) ? other : whole
            return say(.no, v.says(all, chance: other.chance) + (it.matches(all) ? "" : ", not \(it.noun)"), v.amount(all).map { "Expect \($0)" })
        }
        // Asked about snow, a rain chance is no help.
        let relevant = it.noun == "rain" && chance >= HourlyDisplay.popCutoff
        let looksDry = q.period == nil && next == nil ? "It looks dry \(horizon)" : looks("dry", p)
        let quiet = it.noun == "rain" && !q.asksWhen ? looksDry : "There's no \(it.noun) in the forecast \(q.period?.phrase ?? horizon)"
        if q.isChoice { return say(nil, quiet, coming) }
        // The day card can be sure of rain that no single hour is. "Yes" and "probably not" beside a bare chance are
        // claims about the odds, so they keep the cut above an even chance.
        if relevant, chance >= ForecastVoice.moreLikelyThanNot { return say(wantsDry ? .unlikely : .yes, "There's \(v.percent(chance)) chance of rain \(p.phrase)") }
        return say(wantsDry ? .yes : relevant ? .unlikely : .no, relevant ? "There's only \(v.percent(chance)) chance of rain \(p.phrase)" : quiet,
                   p.start < v.start(ofDay: 2) || q.asksWhen ? coming : nil)
    }

    /// "Saturday looks dry", "The next 3 days look dry", "It looks dry at 2 PM Saturday".
    func looks(_ word: String, _ p: AskPeriod) -> String {
        if p.shape == .hour || p.shape == .hours || p.shape == .now { return "It looks \(word) \(p.phrase)" }
        return "\(p.title) look\(p.name.contains(" through ") || p.name.hasSuffix("days") ? "" : "s") \(word)"
    }

    /// The highest chance in the period: the day card's number for a whole day, or the hours'.
    func topChance(_ p: AskPeriod) -> Int {
        let open = v.hours(p.start, p.end), hours = open.compactMap(\.precipitationProbability).max()
        // The 15-minute forecast has already settled these hours.
        if hours == nil, !open.isEmpty { return 0 }
        let days = p.shape == .day || p.shape == .days || hours == nil ? v.dailies(p.start, p.end).filter { v.offset($0.date) > 0 || hours == nil }.compactMap(\.precipitationProbability).max() : nil
        return Int(max(hours ?? 0, days ?? 0).rounded())
    }

    // MARK: Ice

    /// Freezing rain, snow on cold ground, or wet pavement that drops below freezing within a few hours. The worst comes first.
    func slick(in p: AskPeriod) -> String? {
        var reasons: [(rank: Int, text: String)] = []
        for spell in v.spells(p.start.addingTimeInterval(-30 * 3600), p.end) where spell.chance >= ForecastVoice.possible && (spell.isFrozen || spell.end > p.start.addingTimeInterval(-6 * 3600)) {
            // Over by then: what matters is whether it freezes.
            guard spell.end >= p.start else {
                let cold = v.hours(p.start, p.end).filter { $0.temperature <= (spell.isFrozen ? -0.5 : 0) }
                if spell.isLikely, spell.isFrozen, let low = cold.min(by: { $0.temperature < $1.temperature }) {
                    // Snow that melts in the afternoon freezes again overnight.
                    reasons.append((2, "\(q.has(#"\bsnow\w*\b"#) && !v.spells(p.start, p.end).contains { $0.isFrozen && $0.chance >= ForecastVoice.possible } ? "There's no snow in the forecast \(p.phrase). But any" : "Any") snow or slush left from \(v.day(spell.end)) can freeze again, because it drops to \(v.temp(low.temperature)) around \(v.at(low.time))"))
                } else if spell.isLikely, let first = cold.first, first.time < spell.end.addingTimeInterval(8 * 3600) { reasons.append((2, "Wet ground can freeze after \(v.at(first.time))")) }
                continue
            }
            let says = v.says(whole(spell), chance: spell.chance)
            if spell.kind == .ice { reasons.append((0, says)); continue }
            let during = v.hours(spell.start, spell.end.addingTimeInterval(1))
            if spell.isFrozen, let cold = during.map(\.temperature).min(), cold <= 0.5 { reasons.append((1, "\(says), with temperatures near \(v.temp(cold))")); continue }
            let after = v.hours(max(p.start, spell.end), min(p.end, spell.end.addingTimeInterval(6 * 3600)))
            if spell.isLikely, let freeze = after.first(where: { $0.temperature <= 0 }) { reasons.append((2, "Wet ground can freeze after \(v.at(freeze.time))")) }
        }
        return reasons.min { $0.rank < $1.rank }?.text
    }

    /// "Will the roads freeze?"
    static let frozenGround = #"\b(roads?|streets?|bridges?|pavement|sidewalks?|puddles)\b.*\b(re)?(freez\w*|froze\w*)\b"#

    private func ice() -> Reply? {
        guard q.has(#"\b(ice|icy|sleet\w*|freezing (rain|drizzle)|slick|slippery|wintry mix)\b"#) || q.has(Self.frozenGround) else { return nil }
        let p = q.period ?? ahead
        // "Is it safe to walk, or is it icy?" gets the facts without a promise.
        let isSafe = q.asksFine || q.isChoice || q.has(#"\b(clear|safe)\b"#)
        if let why = slick(in: p) { return say(isSafe ? nil : .maybe, why) }
        let low = story(p).low
        return say(isSafe ? nil : .no, "There's no ice in the forecast \(q.period?.phrase ?? horizon)", low.map { "The coldest it gets is \(v.temp($0))" }, caveat(p))
    }

    /// "No" to ice can still leave a storm worth knowing about.
    private func caveat(_ p: AskPeriod) -> String? {
        guard q.period != nil, let spell = strongest(p), spell.isLikely, strength(spell) >= 1 else { return nil }
        return "But \(tell(spell, p).lowercasedFirst)"
    }

    // MARK: Storms

    private func thunder() -> Reply? {
        guard q.has(#"\b(thunder\w*|lightning|hail\w*|tornado\w*|severe|hurricanes?|tropical)\b"#) else { return nil }
        let p = q.period ?? ahead
        let hours = v.hours(p.start, p.end).filter { $0.condition.category == .thunderstorm }
        let risk = v.report.severeOutlooks.filter { $0.isSevere && $0.validFrom < p.end && $0.validUntil > p.start }.max { $0.risk < $1.risk }
            .map { "The Storm Prediction Center has \($0.risk == .enhanced ? "an" : "a") \($0.sentence(now: v.now, timeZone: v.timeZone).lowercasedFirst)" }
        let kind = q.has(#"\btornado"#) ? "tornado" : q.has(#"\b(hurricanes?|tropical)\b"#) ? "hurricane" : nil
        if let kind {
            let active = v.report.activeAlerts(at: v.now).filter { $0.event.lowercased().contains(kind) || (kind == "hurricane" && $0.event.lowercased().contains("tropical")) }
            if let first = active.first { return say(.yes, alertLine(first)) }
            return say(v.report.knowsAlerts ? .no : nil, noAlert("\(kind) watch or warning"), risk ?? strongest(p).map { tell($0, p) })
        }
        // Thunder in the forecast comes and goes; hours apart it is another round.
        var rounds: [[HourlyForecast]] = []
        for hour in hours {
            if let last = rounds.last?.last, hour.time.timeIntervalSince(last.time) <= 3 * 3600 { rounds[rounds.count - 1].append(hour) } else { rounds.append([hour]) }
        }
        func told(_ round: [HourlyForecast]) -> (text: String, chance: Int)? {
            guard let first = round.first?.time, let last = round.last?.time else { return nil }
            let part = spells(in: p).first { $0.start <= last && $0.end >= first }
            let chance = max(Int((round.compactMap(\.precipitationProbability).max() ?? 0).rounded()), part?.chance ?? 0)
            let when = first == last ? "around \(v.at(first))" : "from \(v.range(first, last))"
            return (chance >= 90 ? "Thunderstorms are expected \(when)" : chance >= ForecastVoice.likely ? "Thunderstorms are likely \(when) (\(chance)%)" : "There's \(v.percent(chance)) chance of thunderstorms \(when)", chance)
        }
        guard let first = rounds.first, let told1 = told(first) else {
            return say(risk == nil ? .no : .maybe, risk ?? "There are no thunderstorms in the forecast \(q.period?.phrase ?? horizon)", risk == nil && q.period != nil ? caveat(p) ?? strongest(ahead).flatMap { $0.kind == .storms ? tell($0) : nil } : nil)
        }
        if q.has(#"\bhail\w*\b"#) {
            let isForecast = hours.contains { [96, 99].contains($0.weatherCode) }
            return say(.maybe, "\(told1.text)\(isForecast ? ", and some could drop hail" : "")", isForecast ? nil : "Strong ones can drop hail, but the forecast doesn't say whether these will", risk)
        }
        if q.has(Self.endWords), let spell = spells(in: p).first(where: { $0.start <= (first.last?.time ?? v.now) && $0.end >= first[0].time }) {
            return fallingEnds(Falling(noun: "thunder", isNow: false) { $0.kind == .storms }, spell)
        }
        let next = rounds.dropFirst().first.flatMap(told)
        return say(told1.chance >= ForecastVoice.likely ? .yes : told1.chance >= ForecastVoice.possible ? .maybe : .unlikely, told1.text, risk, next?.text)
    }

    /// How much a spell would disrupt a day. An inch of rain, four inches of snow, or 45 mph gusts are each 1.
    func strength(_ spell: WetSpell) -> Double {
        let gust = v.wind(spell.start, spell.end.addingTimeInterval(1))?.gust ?? 0
        // With no amounts, "heavy rain" in the forecast is the next best thing.
        let unsized = spell.isSized ? 0 : (spell.heavyStart == nil ? 0.2 : 1) * (spell.isLikely ? 1 : 0.5)
        return spell.rainMM / 25 * (spell.isFrozen ? 0 : 1) + spell.snowCM / 10 + (gust >= 93 ? 2 : gust >= 72 ? 1 : gust >= 56 ? 0.4 : 0)
            + (spell.kind == .storms ? 1 : 0) + (spell.kind == .ice ? 1.5 : 0) + unsized
    }

    func strongest(_ p: AskPeriod) -> WetSpell? { spells(in: p).max { strength($0) < strength($1) } }

    /// "Rain is expected from 4 PM tomorrow to 2 PM Thursday, with about 1.57 inches and gusts up to 48 mph".
    func tell(_ spell: WetSpell, _ p: AskPeriod? = nil) -> String {
        let all = shown(spell, p)
        let runsOn = p.map { ($0.shape == .day || $0.shape == .part) && all.end >= $0.end } ?? false
        let wind = v.wind(all.start, runsOn ? p?.end ?? all.end : all.end.addingTimeInterval(1))
        let extras = [runsOn ? nil : v.amount(all), wind.flatMap { $0.gust >= 48 ? "gusts up to \(v.speed($0.gust))" : nil }].compactMap { $0 }
        return v.says(all, chance: spell.chance) + (extras.isEmpty ? "" : ", with \(Self.list(extras))")
    }

    private func storm() -> Reply? {
        guard q.has(#"\b(storm\w*|nor'?easter|rough weather|bad weather)\b"#) else { return nil }
        if q.has(Self.endWords), let by = byThen?.storm() { return isLasting ? flipped(by) : by }
        let p = q.period ?? ahead
        let isSpared = q.has(Self.spared)
        guard let spell = strongest(p) else {
            // "Will the storm be over by Friday?" It is, with nothing stormy on Friday.
            let isOver = q.has(Self.isOver) || q.has(#"\b(be|have) (all |completely )?(over|done|gone|finished|passed|cleared|moved (out|on|off)|ended|stopped)\b(?! (us|the|our|my)\b)"#)
            return say(isSpared || isOver ? .yes : .no, "Nothing stormy shows up \(q.period?.phrase ?? horizon)", spells(in: ahead).first.map { v.says($0) })
        }
        let size = strength(spell)
        let worst = v.heaviest(shown(spell, p)).map { "The worst of it is \($0)" }
        if q.has(Self.isOver), q.isYesNo { return over(spell) }
        if q.has(Self.endWords) { return fallingEnds(Falling(noun: "storm", isNow: false) { _ in true }, underway ?? spell) }
        // "Should I leave early to beat the storm?"
        if q.has(#"\b(beat|ahead of|leave|get home|make it)\b"#), !whole(spell).isWholeDay, !v.isUnderway(whole(spell)) {
            return say(size >= 1 || spell.isLikely ? .yes : .unlikely, "Leave before \(v.at(whole(spell).start)) to stay ahead of it", tell(spell, p), worst)
        }
        if q.has(#"\bhow (bad|strong|severe|big|serious)\b"#) {
            let lead = !spell.isSized && size < 1 ? nil : size < 0.5 ? "Not bad" : size < 1.5 ? "Moderate" : size < 3 ? "Bad enough to plan around" : "Bad, so keep an eye on warnings"
            return say(nil, lead, tell(spell, p), worst)
        }
        if q.asksWhen || !q.isYesNo { return say(nil, tell(spell, p), worst) }
        // "Isn't there a big storm Friday?" There is one, on another day.
        let bigger = size >= 1 || q.period == nil ? nil : strongest(ahead).flatMap { strength($0) >= 1 ? $0 : nil }
        // Rain from 4 PM tomorrow, with the worst of it on Thursday.
        if let bigger, bigger.start < p.end, bigger.end > p.start {
            let part = bigger.start >= p.start ? "the start of" : bigger.end <= p.end ? "the end of" : "part of"
            return say(nil, isSpared ? "Not entirely" : "Just \(part) one", tell(bigger), v.heaviest(bigger).map { "The worst of it is \($0)" })
        }
        return say((size >= 1) != isSpared ? .yes : .no, size >= 1 ? nil : "Nothing that looks like a storm", tell(spell, p), size >= 1 ? worst : bigger.map { "The bigger storm comes \($0.start < p.start ? "before that" : "after that"): \(tell($0).lowercasedFirst)" })
    }

    // MARK: Wind

    /// "Over 20 mph", or "gusts over 20": where it is in km/h, and whether a speed is past it by the rounded number an answer shows.
    struct WindLimit {
        var kmh: Double
        var isBelow: Bool
        var holds: (Double) -> Bool
    }

    var windLimit: WindLimit? {
        let speeds = #"mph|miles (?:per|an) hour|km/?h|kph|kilomet\w+ (?:per|an) hour|m/s|knots?|kts?"#
        let isBare = #"\b(?:winds?|gusts?)\b(?: \w+){0,4} (?:above|below|at least|past|exceed\w*|top|hit|reach)\b"#
        guard let limit = q.limit(speeds, needsWord: false) ?? (q.has(isBare) ? q.limit("") : nil) else { return nil }
        let one = switch limit.unit.prefix(2) {
        case "mp", "mi": 1.609344
        case "km", "kp", "ki": 1.0
        case "m/": 3.6
        case "kn", "kt": 1.852
        default: 1 / v.units.speed(1)
        }
        return WindLimit(kmh: limit.value * one, isBelow: limit.isBelow) { limit.holds(($0 / one).rounded()) }
    }

    /// "Will gusts top 40 mph?", "when is the wind under 15?" The number asked about decides, not Skyline's own idea of windy.
    private func wind(against limit: WindLimit) -> Reply? {
        let isNow = q.period?.shape == .now, now = v.report.current, isGust = q.has(#"\bgust\w*\b"#)
        let p = q.period ?? ahead, stretch = q.period?.phrase ?? horizon
        guard let wind = isNow ? now.windSpeed.map({ ForecastVoice.Wind(steady: $0, gust: max(now.windGust ?? 0, $0)) }) : v.wind(p.start, p.end) else { return nil }
        func hours(_ from: Date, _ to: Date) -> String { from == to ? "around \(v.at(from))" : "from \(v.range(from, to))" }
        if q.asksWhen {
            // The hours the wind itself gets that strong, or the gustiest ones when only gusts do.
            let isSteady = !isGust && !limit.isBelow && limit.holds(wind.steady)
            guard let first = v.windySpells(p.start, p.end, over: limit.kmh, isSteady: isSteady).first else { return say(nil, limit.isBelow ? "It stays under that \(stretch)" : "It doesn't, \(stretch)", "Gusts only reach \(v.speed(wind.gust))") }
            if limit.isBelow { return say(nil, first.from <= v.now.addingTimeInterval(3600) ? "After \(v.at(first.to))" : "It's under that until gusts reach \(v.speed(first.gust)) \(hours(first.from, first.to))") }
            return say(nil, "\(hours(first.from, first.to)), with gusts up to \(v.speed(first.gust))")
        }
        // A wind of 15 mph with gusts to 25 is only over 20 some of the time.
        let steady = limit.holds(wind.steady), gust = limit.holds(wind.gust), only = gust == limit.isBelow ? "only " : ""
        // "Over 60 with wind under 10 mph?" is only half answered here.
        let isAll = q.number(after: #"\b(?:above|below)\b"#) == nil || !q.has(#"\b(degrees|temp\w*)\b"#)
        let peak = isNow || !only.isEmpty || p.shape == .hour ? nil : v.gusty(p.start, p.end, over: max(limit.kmh, wind.gust * 0.8)).flatMap { $1.timeIntervalSince($0) > 18 * 3600 ? nil : ", strongest \(hours($0, $1))" }
        if isGust { return say(noGusts != nil || !isAll ? nil : gust ? .yes : .no, noGusts, "Gusts \(only)reach \(v.speed(wind.gust))\(peak ?? " \(stretch)")") }
        let gusts = wind.gust > wind.steady + 5 ? ", with gusts up to \(v.speed(wind.gust))" : ""
        return say(steady != gust || !isAll ? nil : gust ? .yes : .no, steady == gust ? nil : limit.isBelow ? "Except in gusts" : "Only in gusts",
                   "The wind \(isNow ? "is" : "\(only)reaches") \(v.speed(wind.steady))\(peak == nil ? " \(stretch)" : "")\(gusts)\(peak ?? "")")
    }

    private func wind() -> Reply? {
        let limit = windLimit
        guard limit != nil || q.has(#"\b(winds?|windy|windier|gust\w*|breez\w*|blustery|blowing)\b"#), !q.has(#"\bwind ?chill\b"#) else { return nil }
        if q.has(#"\b(direction|which way|(coming|come|blowing) from|(north|south|east|west)\w* wind)\b"#) { return windDirection() }
        if let limit { return wind(against: limit) }
        let now = v.report.current
        if q.period?.shape == .now || (q.period == nil && q.has(#"\b(how windy is it|is it (still )?windy)\b"#)) {
            guard let steady = now.windSpeed else { return say(nil, "The wind isn't in this forecast right now", nextWind) }
            let gust = now.windGust ?? steady
            let verdict: Verdict = gust >= 56 ? .yes : gust >= 40 ? .somewhat : .no
            return say(verdict, "The wind is \(v.speed(steady)) right now\(gust > steady + 5 ? ", with gusts to \(v.speed(gust))" : "")", nextWind)
        }
        let isAhead = q.period == nil && (q.isYesNo || q.asksWhen)
        let p = isAhead ? ahead : span
        let stretch = isAhead ? horizon : p.phrase
        guard let wind = v.wind(p.start, p.end) else { return nil }
        let strong = v.gusty(p.start, p.end, over: max(40, wind.gust * 0.8))
        // "When will it die down?" is about the wind now, or the next of it.
        let isDying = q.has(#"\b(die\w*|stop\w*|calm\w*|ease\w*|let up|settle\w*|drop off|end|over|how long)\b"#)
        if isDying, let first = v.windySpells(p.start, p.end, over: 40).first,
           let next = v.windySpells(first.from, first.to.addingTimeInterval(1), over: max(40, first.gust * 0.7)).last {
            let after = v.wind(next.to.addingTimeInterval(3600), next.to.addingTimeInterval(7 * 3600))?.gust
            let isNow = next.from <= v.now.addingTimeInterval(3600)
            return say(.yes, isNow || q.period?.shape == .day ? "After \(v.at(next.to))" : "It isn't windy now, and the next windy stretch ends around \(v.at(next.to))",
                       "Gusts reach \(v.speed(next.gust)) \(isNow ? "until then" : next.from == next.to ? "around \(v.at(next.from))" : "from \(v.range(next.from, next.to))")\(after.map { ", then drop to about \(v.speed($0))" } ?? "")")
        }
        let hours = strong.map { $0 == $1 ? "around \(v.at($0))" : "from \(v.range($0, $1))" }
        if isDying { return say(nil, "It's not windy \(stretch), \(lightly(wind))") }
        if wind.gust < 40 {
            return say(noGusts == nil ? .no : nil, noGusts, "\(q.asksWhen ? "It doesn't. " : "")The wind stays light \(stretch), \(lightly(wind))", q.period == nil ? nextWind : nil)
        }
        let verdict: Verdict = wind.gust >= 56 || wind.steady >= 35 ? .yes : .somewhat
        return say(verdict, noGusts, "Gusts reach \(v.speed(wind.gust))\(hours.map { ", strongest \($0)" } ?? " \(p.phrase)")")
    }

    /// Asked about gusts, a forecast without them has to say so.
    private var noGusts: String? { !v.hasGusts && q.has(#"\bgust\w*\b"#) ? "This forecast doesn't include gusts" : nil }

    /// Winds are named for where they come from.
    private func windDirection() -> Reply {
        func name(_ degrees: Double) -> String {
            ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"][Int((degrees / 45).rounded()) % 8]
        }
        let now = v.report.current
        let isNow = q.period == nil || q.period?.shape == .now
        let p = isNow ? AskPeriod(shape: .hours, start: v.now, end: q.asksWhen ? ahead.end : v.now.addingTimeInterval(86_400), name: "") : span
        let hours = v.hours(p.start, p.end).filter { $0.windDirection != nil }
        guard let first = isNow ? now.windDirection ?? hours.first?.windDirection : hours.first?.windDirection else { return say(nil, "Wind direction isn't in this forecast") }
        // A real shift: at least a quarter turn from where it started.
        let turn = hours.first { hour in
            let gap = abs((hour.windDirection ?? first) - first).truncatingRemainder(dividingBy: 360)
            return min(gap, 360 - gap) >= 67.5
        }
        let shift = turn.map { "It turns to come from the \(name($0.windDirection ?? 0)) around \(v.at($0.time))" }
        guard !isNow else { return say(nil, "The wind is from the \(name(first))\(now.windSpeed.map { " at \(v.speed($0))" } ?? "") right now", shift ?? (q.asksWhen ? "It stays close to that \(horizon)" : nil)) }
        return say(nil, "The wind is from the \(name(first)) \(p.phrase)", shift, v.wind(p.start, p.end).map { "It's \($0.gust < 40 ? "light, \(lightly($0))" : "strong, with \(v.windWords($0))")" })
    }

    func lightly(_ wind: ForecastVoice.Wind) -> String {
        wind.gust > wind.steady + 5 ? "with gusts only up to \(v.speed(wind.gust))" : "only up to \(v.speed(wind.steady))"
    }

    private var nextWind: String? {
        guard let peak = v.wind(v.now, ahead.end), peak.gust >= 56, let at = peak.gustAt, at > v.now.addingTimeInterval(3 * 3600) else { return nil }
        return "The next windy stretch peaks around \(v.at(at)), with gusts up to \(v.speed(peak.gust))"
    }

    // MARK: Daylight

    private static let sunTimes = #"\b(sunrise|sunset|sun(s)? (rise|rises|set|sets|go down|goes down|come up|comes up|be up|be down)|dawn|dusk|daylight|twilight|golden hour|(first|last) light)\b"#
    private static let lightOut = #"\b(light|dark) (enough|out|outside|yet|by|at)\b|\b(get|gets|getting|got|still|be) (light|dark)\b"#

    /// "Is it light enough to run at 6?" is about the light. "Can I run before sunset?" is about the run.
    var asksAboutLight: Bool {
        guard !q.has(#"\b(traffic|rain|snow|winds?|coat|jacket|layers?|lights)\b"#) else { return false }
        return q.has(Self.lightOut) || (q.has(Self.sunTimes) && !q.has(#"\b(before|after|at|by|around|until|till|near) (the )?(sunrise|sunset|dawn|dusk|daylight|first light|golden hour|sun)\b"#))
    }

    private func daylight() -> Reply? {
        guard asksAboutLight || q.has(Self.sunTimes) || q.has(#"\bdark\b"#) else { return nil }
        var offset = q.period.map { v.offset($0.start) } ?? 0
        func day(_ offset: Int) -> DailyForecast? { v.dailies(v.start(ofDay: offset), v.start(ofDay: offset + 1)).first }
        guard var today = day(offset) else { return nil }
        let isLate = q.has(#"\b(still|how late|until|till|stay|stays|evening|afternoon|after work|pm)\b"#)
        let isRise = q.has(#"\b(sunrise|sun (rise|rises|come up|comes up|be up)|dawn|first light)\b"#) || (!isLate && q.has(#"\b(light (enough|out|outside|yet)|(get|gets|getting|be) light)\b"#))
        let isSet = q.has(#"\b(sunset|sun (set|sets|go down|goes down|be down)|dusk|dark|golden hour|last light)\b"#) || (isLate && !isRise && q.has(#"\blight\b"#))
        // This morning's sunrise is over; the next one is what people want.
        if isRise, !isSet, q.period == nil, let rise = today.sunrise, rise < v.now, let next = day(offset + 1) { today = next; offset += 1 }
        guard let rise = today.sunrise, let set = today.sunset else { return say(nil, "Sunrise and sunset times aren't in this forecast") }
        let name = offset == 0 ? "today" : v.day(today.date)
        func time(_ date: Date) -> String { ForecastClock.time(date, v.timeZone) }
        // Bright enough to see by for about half an hour on either side.
        if q.isYesNo, let p = q.period, p.shape == .hour || p.shape == .now || (p.shape == .hours && q.has(#"\bby\b"#)), q.has(#"\b(light|dark|daylight|sun)\b"#) {
            let moment = p.shape == .hours ? p.end.addingTimeInterval(-3600) : p.start
            let isLit = moment >= rise.addingTimeInterval(-1800) && moment <= set.addingTimeInterval(1800)
            return say(isLit != q.has(#"\b(dark|down)\b"#) ? .yes : .no, moment < v.time(day: offset, hour: 12) ? "Sunrise is \(time(rise)) \(name)" : "Sunset is \(time(set)) \(name)", "It's light for about half an hour \(moment < v.time(day: offset, hour: 12) ? "before that" : "after that")")
        }
        // "Will there be a decent sunset, or too many clouds?"
        if isSet, !isRise, q.has(#"\b(decent|good|nice|pretty|beautiful|great|colorful|amazing|worth|see|watch\w*|view\w*|visible|clouds?|cloudy|clear)\b"#), !q.has(#"\b(what time|when|how long|before|after|until|dark)\b"#) {
            let near = v.hours(set.addingTimeInterval(-5400), set.addingTimeInterval(1800))
            let sky = v.sky(near), isWet = near.contains(where: ForecastVoice.isWet), isHidden = isWet || sky == "cloudy" || sky == "foggy"
            return say(isHidden ? .unlikely : .yes, "It looks \(isWet ? "wet" : sky) around sunset, which is \(time(set)) \(name)", sky == "partly cloudy" && !isWet ? "A few clouds can make for better color" : nil)
        }
        if q.has(#"\bgolden hour\b"#) {
            return say(nil, isRise ? "Roughly \(time(rise)) to \(time(rise.addingTimeInterval(3600))) \(name), the hour after sunrise" : "Roughly \(time(set.addingTimeInterval(-3600))) to \(time(set)) \(name), the hour before sunset")
        }
        if isRise, !isSet, q.has(#"\blight\b"#) { return say(nil, "Around \(time(rise.addingTimeInterval(-1800))) \(name), about half an hour before sunrise at \(time(rise))") }
        if isSet, !isRise, q.has(#"\blight\b"#), !q.has(#"\bhow long\b"#) { return say(nil, "Until around \(time(set.addingTimeInterval(1800))) \(name), about half an hour after sunset at \(time(set))") }
        if q.has(#"\bdark\b"#) {
            return say(nil, "Sunset is \(time(set)) \(name), and it's dark about half an hour later")
        }
        if q.has(#"\bhow (long|many|much)\b.*\b(daylight|light)\b|\bhours of\b"#) {
            let minutes = Int(set.timeIntervalSince(rise) / 60)
            return say(nil, "About \(minutes / 60) hours and \(minutes % 60) minutes, from \(time(rise)) to \(time(set)) \(name)")
        }
        if q.has(#"\bhow long\b"#), offset == 0 {
            let event = isRise && !isSet ? rise : set
            let minutes = max(0, Int(event.timeIntervalSince(v.now) / 60))
            return say(nil, "\(minutes < 60 ? "About \(minutes) minutes" : "About \(minutes / 60) hour\(minutes / 60 == 1 ? "" : "s") and \(minutes % 60) minutes"). \(isRise && !isSet ? "Sunrise" : "Sunset") is \(time(event)) \(name)")
        }
        if isRise == isSet { return say(nil, "Sunrise is \(time(rise)) and sunset is \(time(set)) \(name)") }
        return say(nil, isRise ? "Sunrise is \(time(rise)) \(name)" : "Sunset is \(time(set)) \(name)")
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
