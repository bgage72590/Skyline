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
        guard !v.report.hourly.isEmpty, !v.report.daily.isEmpty, !isDefinition else { return nil }
        guard var reply = safety() ?? askedParts() ?? topic() else { return nil }
        // "Between now and New Year's" can run past what the forecast covers.
        if q.reading.isDeadline, let day = q.reading.dayOffset, let last = v.lastDay, day > v.offset(last), !reply.text.contains(horizon) {
            reply.text += " The forecast only runs \(horizon)."
        }
        reply.text = tidy(reply.text)
        if q.isChoice { reply.yes = nil }
        return reply
    }

    /// The first rule that covers the question.
    private func topic() -> Reply? {
        // "Who won the game last night?" isn't about the game's weather.
        if q.reading.isHistory { return limits() }
        let topics: [() -> Reply?] = [accuracy, limits, alerts, beforeHeat, sunStrength, dryAir, airQuality, household, shoes, travel, activity, clothing, rankedDay, compare,
                                      ice, snow, thunder, rain, storm, wind, daylight, humidity, pressure, temperature, moon, sky, overview]
        for topic in topics {
            if let reply = topic() { return reply }
        }
        return nil
    }

    /// "Flying out Thursday, will it be windy?" is about the wind, and "how cold will it get, and will it snow?" is two
    /// questions. Nil when the parts that ask don't stand on their own.
    private func askedParts() -> Reply? {
        let asks = q.asks
        guard !asks.isEmpty, asks.count <= 2 else { return nil }
        // "There's talk of a hurricane. Is anything headed our way?" needs the first part to make sense.
        if asks.count == 1, let ask = asks.first, !ask.has(Self.weatherWords), !ask.has(Self.clothes), !ForecastReplies(ask).namesActivity { return nil }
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
        q.has(#"\bwhy\b|\bexplain\b|\bmeans?\b|\bmeaning\b|^ what (is|are) (a |an )?(dew ?point|wind chill|humidity|uv|heat index|aqi)\b"#)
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

    // MARK: What the forecast can't say

    private func limits() -> Reply? {
        if let settings = units() { return settings }
        if isOffTopic { return Reply(text: ForecastAssistantCopy.uncovered()) }
        let past = isPastForecast
        if !past, let other = elsewhere {
            return say(nil, "I only have the forecast for \(place) here", "Search for \(other) in the sidebar, pick it, and ask again there")
        }
        // "Where can I buy a window AC?" isn't about the weather.
        if q.has(#"\bwhere (can|could|do|should|would|to|is a good place to) (i |we |you )?(buy|get|find|rent|order|watch|eat|park|shop|stay|go)\b"#) {
            return say(nil, "I can only help with the weather", q.period.map(dayLine))
        }
        if let known = iceSafety() ?? sea() ?? schedules() { return known }
        if q.has(#"\b(normal\w*|average|typical\w*|usual\w*|unusual\w*|seasonable|records?|(for|at) this time of (the )?year)\b"#),
           q.has(Self.weatherWords) || q.has(#"\b(this|normal|usual) $|\bthis time of (the )?year\b|\bfor (january|february|march|april|may|june|july|august|september|october|november|december)\b"#) {
            let p = q.period ?? AskQuestion.day(0, v)
            return say(nil, "I don't have averages or records for \(place)\(q.isYesNo ? ", so I can't say how this compares" : "")", dayLine(p))
        }
        if q.reading.isHistory, q.has(Self.weatherWords) || q.has(#"\b(yesterday|like|it)\b"#) {
            let today = v.dailies(v.now, v.start(ofDay: 1)).first
            if q.has(#"\b(than|compared?|vs|versus|warmer|colder|cooler|hotter)\b"#) {
                return say(nil, "This forecast doesn't include yesterday, so I can't say whether it's warmer or colder",
                           today.map { "Today's high is \(v.temp($0.high))" })
            }
            return say(nil, "The forecast only looks ahead, so I can't see what already happened", q.days.contains { $0 > 0 } ? q.period.map(dayLine) : rightNow)
        }
        let far = q.period == nil && q.has(#"\b(next|this|the) (month|year|winter|summer|spring|fall|autumn|season)\b|\b(two|2|three|3|four|4) weeks\b|\bin (january|february|march|april|may|june|july|august|september|october|november|december)\b"#)
        if past || (far && !q.has(#"\bsnow ?blower\b"#)) {
            let when = q.reading.name ?? (q.period?.name).map { $0 }
            return say(nil, "That's past the end of this forecast, which runs \(horizon)", when.map { "Ask again closer to \($0)" })
        }
        return nil
    }

    /// "My laptop keeps freezing", "what temp do I pull a prime rib at?", "did the Giants win?" Weather words about something else.
    private var isOffTopic: Bool {
        let isDevice = q.has(#"\b(laptop|computer|phone|iphone|ipad|android|tablet|screen|zoom|apps?|wifi|internet|browser|printer|tv|xbox|playstation|website|netflix)\b"#)
            && q.has(#"\b(keeps?|froze|freez\w*|crash\w*|slow|updat\w*|lag\w*|delete|storage|password|log ?in|battery|download\w*|install\w*|restart|reboot)\b"#)
            && !q.has(#"\b(outside|outdoors|in the (cold|heat|sun|rain|snow|car)|weather|beach|too (hot|cold))\b"#)
        let isCooking = q.has(#"\b(medium rare|internal temp\w*|prime rib|sous vide|preheat|air ?fryer|meat thermometer)\b"#)
            || q.has(#"\b(what temp\w*|how long|how hot|what heat)\b.*\b(cook|bake|roast|boil|fry|broil|reheat|pull)\b"#)
        let isScore = q.has(#"\b(did|do|does|will|can|are) (the )?(?!it\b|we\b|i\b|you\b|rain\b|snow\b)\w+( \w+)? (win|won|winning|beat)\b|\b(final|box) score\b|\bpoint spread\b"#)
        let isElse = q.has(#"\b(retrograde|horoscopes?|zodiac|astrology|tarot|stocks?|stock market|nasdaq|dow jones|s&p|bitcoin|crypto|mortgages?|interest rates?|earnings|dividends?)\b"#)
        return isDevice || isCooking || isScore || (isElse && !q.has(#"\b(rain\w*|snow\w*|storm\w*|weather|forecast)\b"#))
    }

    private var isPastForecast: Bool {
        guard !q.reading.isPastForecast else { return true }
        guard let p = q.period, let last = v.lastDay else { return false }
        return p.start > v.start(ofDay: v.offset(last) + 1).addingTimeInterval(-1)
    }

    /// "How do I switch this to Celsius?", "what is 75 in Celsius?"
    private func units() -> Reply? {
        guard q.has(#"\b(celsius|centigrade|fahrenheit|metric|imperial|units|temperature unit|(24|twenty four)[ -]hour (clock|time|format)|military time)\b"#) else { return nil }
        if let raw = q.number(after: #"\b(?:is|what|convert|of|was)\b"#), !q.has(#"\b(switch|change)\b"#) {
            if q.has(#"\b(in|to|into) (celsius|centigrade)\b"#) { return say(nil, "\(Int(raw))°F is \(Int(((raw - 32) / 1.8).rounded()))°C") }
            if q.has(#"\b(in|to|into) fahrenheit\b"#) { return say(nil, "\(Int(raw))°C is \(Int((raw * 1.8 + 32).rounded()))°F") }
        }
        guard q.has(#"\b(switch|change|use|show|set|turn|convert|display|make|put|get|see|have|how do i|how can i)\b"#), !q.has(#"\b(ac|a/c|heat pump|unit running|storage unit)\b"#) else { return nil }
        let isClock = q.has(#"\b(hour|time)\b"#)
        return say(nil, "Open Settings from the Skyline menu, and change \(isClock ? "Time" : "it") under Units",
                   isClock ? nil : "For the temperature, you can also click \(v.units.temperature.label) at the bottom of the menu bar forecast")
    }

    static let clothes = #"\b(umbrellas?|wear\w*|dress|jackets?|coats?|gloves|mittens|boots|hat|scarf|sweaters?|hoodie|sweatshirt|layers?|shorts|pants|jeans|sandals|raincoat|sunscreen|sunglasses|t-?shirt)\b"#
    static let weatherWords = #"\b(weather|forecast|temp\w*|uv|dew point|muggy|air quality|pollen|sunrise|sunset|rain\w*|snow\w*|storm\w*|cold\w*|hot|hotter|warm\w*|cool|cooler|chilly|freez\w*|heat|humid\w*|wind\w*|sun|sunny|cloud\w*|fog\w*|ice|icy|thunder\w*|highs?|lows?|wet|dry)\b"#

    /// "What time does the pool close?", "is there a game tonight?", "who's playing?"
    private func schedules() -> Reply? {
        let event = "game|games|match|parade|concert|party|festival|race|show|movie|sale|kickoff"
        let place = #"(the |my |our |their )?(\w+ ){1,3}"#
        let asks = q.has("\\b(what time|when|what days?) (does|do|will|is|are) \(place)(open|close|closes|closing|opening|start|starts|begin|begins|end|ends|over)\\b")
            || q.has("^ (is|are) (the|my|our) (\\w+ ){1,3}(open|closed)\\b") || q.has("^ (is|are) there (a|an|any|going to be a) (\\w+ ){0,2}(\(event))\\b")
            || q.has("\\b(what time|when|where|what channel) (is|are) (the |my |our )?(\\w+ ){0,3}(\(event)|fireworks)\\b")
            || q.has(#"\bwho (is |are )?(won|wins?|winning|play\w*|pitching)\b|\bwhat is the score\b|\bwhen (do|does|is|are) the \w+ (play|playing)\b"#)
        guard asks, !q.has(Self.weatherWords), !q.has(#"\b(it|this|best|worst|good|better|safe|should|windows?|roads?|bridge|schools?|winter|spring|summer|fall)\b"#) else { return nil }
        return say(nil, "I can't see schedules or opening hours, only the weather", q.reading.isHistory ? nil : q.period.map(dayLine))
    }

    private func sea() -> Reply? {
        guard q.has(#"\b(tides?|surf (report|forecast|height)|rip currents?|wave heights?|(water|ocean|lake|sea|river) temp\w*)\b|\bhow (warm|cold) is the (water|ocean|lake|sea|sound|river)\b"#) else { return nil }
        return say(nil, "Tides, waves, and water temperatures aren't in this forecast", dayLine(span))
    }

    /// Skyline checks its forecasts against the nearest weather station.
    private func accuracy() -> Reply? {
        guard q.period == nil || q.period?.shape == .now, q.has(#"\b(accura\w*|reliab\w*|trust\w*|track record)\b|\bhow often (are|is) (you|it|this|the forecast) (right|wrong)\b"#) else { return nil }
        let report = v.snapshot.accuracy
        guard let report, !report.isDemo, report.status == .ready, let blend = report.overall[.blend], let error = blend.tempMAE else {
            return say(nil, "I can't say yet. Skyline is still checking its forecasts for \(place) against the nearest weather station")
        }
        let days = max(1, Int(report.daysCollected.rounded())), degrees = Int(v.units.temperatureDelta(error).rounded())
        let caught = blend.wetHours >= 12 ? blend.hitRate.map { "It caught \(Int(($0 * 100).rounded()))% of the rainy hours" } : nil
        return say(nil, "Over the past \(days) days, Skyline's temperatures for \(place) were off by about \(degrees)° on average", caught)
    }

    /// "Is the ice on the pond safe to skate on?" Lives ride on that one.
    private func iceSafety() -> Reply? {
        guard q.has(#"\b(pond|lake|river|reservoir)\b.*\b(safe|thick|solid|skat\w*|walk on|hold|frozen)\b|\b(skat\w*|walk\w*|ice fish\w*|stand|drive) (on|across|over) (the |a )?(frozen |icy )?(ice|pond|lake|river)\b|\bice fishing\b|\bthe ice\b.*\b(safe|thick|hold)\b"#) else { return nil }
        return say(nil, "A forecast can't tell you whether ice is thick enough to hold anyone, so go by a local report", dayLine(span))
    }

    /// A place the question names that isn't this one.
    private var elsewhere: String? {
        var own = [place, v.report.location.region ?? "", v.report.location.country ?? ""].joined(separator: " ").lowercased()
        if place.hasPrefix("New York") { own += " nyc manhattan brooklyn queens bronx staten island harlem" }
        func isOwn(_ name: String) -> Bool { name.split(separator: " ").contains { own.contains($0.lowercased()) } }
        // "In Boston", typed with its capital.
        let common: Set<String> = ["the", "my", "our", "this", "that", "a", "an", "general", "advance", "fahrenheit", "celsius", "bed", "time"]
        if q.original.contains(where: \.isLowercase),
           let hit = q.original.range(of: #"\b[Ii]n (?:the )?([A-Z][a-z]+(?: [A-Z][a-z]+)*)"#, options: .regularExpression) {
            let name = q.original[hit].replacingOccurrences(of: #"^[Ii]n (the )?"#, with: "", options: .regularExpression)
            let first = name.lowercased().split(separator: " ").first.map(String.init) ?? ""
            // "In Central Park", "in Yankee Stadium": still this city.
            let isLandmark = AskQuestion.matches(#"\b(square|park|center|centre|stadium|street|avenue|ave|airport|bridge|downtown|midtown|uptown|gardens?|zoo|field|arena|plaza|mall|hall|terminal|station|church|school|university|college|museum|campus|heights|village|side)$"#, name.lowercased())
            let isTime = AskQuestion.matches(#"\b(morning|afternoon|evening|night|january|february|march|april|may|june|july|august|september|october|november|december|\w+day|christmas|easter|spring|summer|fall|winter)\b"#, name.lowercased())
            if !common.contains(first), !isTime, !isLandmark, !isOwn(name) { return name }
        }
        let states = PlaceSearch.usStates.values.map { $0.lowercased() }.filter { $0 != "washington" }
        let cities = ["boston", "chicago", "miami", "los angeles", "san francisco", "seattle", "denver", "dallas", "houston", "austin",
                      "atlanta", "philadelphia", "philly", "orlando", "tampa", "las vegas", "phoenix", "san diego", "portland", "detroit",
                      "minneapolis", "nashville", "new orleans", "washington dc", "new york", "nyc", "london", "paris", "toronto", "tokyo"]
        guard let name = (states + cities).first(where: { q.has("\\b(in|for|near) \($0)\\b") }), !isOwn(name) else { return nil }
        return name == "nyc" ? "New York" : name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private func alerts() -> Reply? {
        guard q.has(#"\b(alerts?|warnings?|advisor(y|ies)|advisories|watches|(storm|winter|flood|tornado|wind|heat|freeze) watch)\b"#) else { return nil }
        let active = v.report.activeAlerts(at: v.now)
        guard !active.isEmpty else {
            return say(.no, "There are no weather alerts for \(place) right now", strongest(ahead).flatMap { strength($0) >= 1 ? "Looking ahead, \(tell($0).lowercasedFirst)" : nil })
        }
        return say(.yes, Self.list(active.prefix(3).map(alertLine)))
    }

    /// "a Wind Advisory is in effect until 6 PM today".
    func alertLine(_ alert: WeatherAlert) -> String {
        let article = "AEIOU".contains(alert.event.prefix(1).uppercased()) ? "an" : "a"
        return "\(article) \(alert.event) is in effect\(alert.endTime.map { " until \(v.at($0))" } ?? "")"
    }

    /// The most serious alert still in effect at a given time, worth a word in any answer about being outside.
    func alertNote(after time: Date) -> String? {
        v.report.activeAlerts(at: v.now).filter { ($0.endTime ?? .distantFuture) > time }.max { $0.severity < $1.severity }.map(alertLine)
    }

    // MARK: Right now

    var rightNow: String {
        let now = v.report.current
        let sky = now.condition.isPrecipitation ? now.condition.description.lowercased() : ForecastVoice.skyWord(now.condition, isDay: now.isDay)
        let feels = abs(v.units.temperature(now.apparentTemperature) - v.units.temperature(now.temperature)) >= 3 ? ", and it feels like \(v.temp(now.apparentTemperature))" : ""
        return "It's \(v.temp(now.temperature)) and \(sky) right now\(feels)"
    }

    // MARK: Rain and snow

    /// What a wet-weather question is about.
    struct Falling {
        var noun: String
        var isNow: Bool
        var matches: (WetSpell) -> Bool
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
        let about = Falling(noun: "snow", isNow: v.report.current.condition.category == .snow) { $0.kind == .snow || $0.kind == .mix }
        let ahead = spells(in: q.period ?? ahead).filter(about.matches)
        if q.has(#"\bwhite\b"#) {
            guard let first = ahead.first else { return say(.no, "There's no snow in the forecast \(q.period?.phrase ?? horizon)", spells(in: self.ahead).first(where: about.matches).map { v.says($0) }) }
            return say(first.isLikely && first.snowCM >= 1 ? .yes : .maybe, v.says(whole(first), chance: first.chance), v.amount(first).map { "Expect \($0)" } ?? "Only a dusting is expected")
        }
        if q.has(#"\bmelt\w*\b|\bsnow ?man\b.*\b(last|survive|make it)\b|\bsnow (last|stay|stick) around\b"#) { return melting() }
        if q.has(#"\b(stick\w*|accumulat\w*)\b"#), let first = ahead.first {
            let temps = v.hours(first.start, first.end.addingTimeInterval(1)).map(\.temperature)
            let ground = temps.isEmpty ? nil : temps.reduce(0, +) / Double(temps.count)
            let sticks = (ground ?? 0) <= 0.8 && first.snowCM >= 1
            return say(sticks ? .yes : .unlikely, v.amount(first).map { "\($0) \(v.when(whole(first)))" } ?? "Only a trace falls \(v.when(whole(first)))",
                       ground.map { "It's about \(v.temp($0)) while it snows" + ($0 > 0.8 ? ", so most of it should melt" : "") })
        }
        if q.has(#"\b(shovel\w*|plow\w*)\b"#) {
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

    static let endWords = #"\b(stop\w*|end|ends|ending|over|out of here|gone|move[sd]? (out|on|off|past)|let(s|ting)? up|clear(s|ing)? (up|out)|quit|done|taper\w*|until when|how long(?! (until|till|before))|lasts?|lasting|blow(s|ing)? over|pass(es|ed)?)\b"#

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
        let hits = q.period.map { spells(in: $0).filter(it.matches) } ?? ahead
        let sayNow = q.period?.shape == .now || (q.period == nil && q.has(#"\bis it (still |currently |already )?(\w+ing|wet|dry)\b(?!.*\b(later|soon|to)\b)|\b(has|did) (it|the \w+) (already )?(start\w*|stop\w*|end\w*)\b|\bis (it|the \w+) (over|done|gone|finished)( yet| now)? $"#))
        if sayNow { return fallingNow(it, ahead) }

        if let chance = howLikely(it, hits, ahead) ?? turning() { return chance }
        let isHowLong = q.has(#"\bhow (long|much time)\b.*\b(until|till|before)\b"#)
        let isStart = isHowLong || q.has(#"\b(start\w*|begin\w*|arriv\w*|hit|get here|move in)\b"#)
        if !isStart, q.has(Self.endWords) {
            return fallingEnds(it, hits.first ?? ahead.first)
        }
        if q.has(#"\b(break|gap|lull|dry (spell|stretch|window|period|time|hours?))\b|\bwhen .*\bdry\b"#), let first = hits.first ?? ahead.first {
            return dryGap(first)
        }
        if q.has(#"\bhow (much|many|deep)\b|\b(inches|amounts?|totals?)\b"#) { return howMuch(it, hits) }
        if q.asksWhichDay { return whichDays(it, hits) }
        if q.asksWhen || isStart {
            guard let first = hits.first else { return nothing(it, ahead.first) }
            let later = hits.dropFirst().first
            let wait = whole(first).start.timeIntervalSince(v.now) / 3600
            let hours = Int(wait.rounded()), days = Int((wait / 24).rounded())
            let lead = !isHowLong || wait <= 0.5 || first.isWholeDay ? nil : hours <= 1 ? "About an hour" : hours < 48 ? "About \(hours) hours" : "About \(days) days"
            return say(.yes, lead, starts(first), later.map { v.says(whole($0), chance: $0.chance) })
        }
        if q.has(#"\b(heavy|heavily|hard|pour(ing)?|downpours?|intense|bad)\b"#), let first = hits.first ?? ahead.first {
            let all = shown(first, q.period)
            guard let worst = v.heaviest(all) ?? (all.heavyStart == nil ? nil : v.when(all)) else {
                return say(.no, "It looks light: \(v.amount(all) ?? "very little") \(v.when(all))")
            }
            return say(.yes, "The heaviest \(all.noun) is \(worst)", v.amount(all).map { "The total is \($0)" })
        }
        let wantsDry = (q.has(#"\bdry\b"#) && !q.has(#"\b(rain\w*|wet|snow\w*)\b"#)) || q.has(Self.spared)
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
        let isSure = q.has(#"\b(how|are you|you) (sure|confident|certain|likely)\b"#)
        guard isSure || (q.has(#"\b(chances?|probability|odds|percent)\b"#) && !q.has(#"^ (is|are|will|any|do|does|there)\b"#)) else { return nil }
        let p = span
        let other = q.period.flatMap { spells(in: $0).first }
        if isSure {
            guard let first = hits.first else { return nil }
            let lead = first.chance >= 90 ? "Very sure" : first.chance >= 70 ? "Fairly sure" : first.isLikely ? "More likely than not" : "Not very sure"
            return say(nil, lead, v.says(shown(first, q.period), chance: first.chance))
        }
        if hits.isEmpty, let other {
            return say(nil, "\(topChance(p))% \(p.phrase), but as \(other.noun), \(v.when(shown(other, p)))", v.amount(shown(other, p)).map { "Expect \($0)" })
        }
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
        if v.isUnderway(all) { return "It has already started, and it should last until \(v.at(all.end))" }
        guard part.isLikely, !all.isWholeDay, all.end > all.start else { return v.says(all, chance: part.chance) }
        return "\(all.noun) should start around \(v.at(all.start))\(part.chance < 90 ? " (\(part.chance)%)" : "") and last until \(v.at(all.end))"
    }

    private func fallingNow(_ it: Falling, _ ahead: [WetSpell]) -> Reply {
        // "Has it stopped?" wants a dry sky as much as "is it dry?" does.
        let wantsDry = q.has(#"\b(dry|stop\w*|end|ended|over|done|gone|finished)\b"#)
        if it.isNow {
            let spell = v.spellsAhead.first(where: v.isUnderway)
            let ends = v.report.nowcastSummary(at: v.now) ?? spell.map { "It should stop around \(v.at($0.end))" }
            return say(wantsDry ? .no : .yes, "It's \(it.noun == "snow" ? "snowing" : "raining") now", ends)
        }
        let now = v.report.current.condition
        let sky = now.isPrecipitation ? "It's \(now.description.lowercased())" : "It's dry and \(ForecastVoice.skyWord(now, isDay: v.report.current.isDay))"
        return say(wantsDry && !now.isPrecipitation ? .yes : .no, "\(sky) right now", v.report.nowcastSummary(at: v.now) ?? nextOne(it, ahead.first))
    }

    private func nextOne(_ it: Falling, _ next: WetSpell?) -> String {
        next.map { v.says($0) } ?? "No \(it.noun) shows up \(horizon)"
    }

    private func fallingEnds(_ it: Falling, _ spell: WetSpell?) -> Reply {
        guard let spell else { return say(.yes, "No \(it.noun) shows up \(horizon), so there's nothing to wait out") }
        let all = whole(spell)
        // "Will the rain be gone by this evening?" when it isn't due until tomorrow.
        if let p = q.period, all.start >= p.end { return say(.yes, looks("dry", p), v.says(all, chance: spell.chance)) }
        if v.isUnderway(all), let line = v.report.nowcastSummary(at: v.now) { return say(.yes, line) }
        if q.has(#"\bhow long\b"#), !all.isWholeDay {
            let hours = max(1, Int((all.end.timeIntervalSince(v.isUnderway(all) ? v.now : all.start) / 3600).rounded()))
            return say(nil, "About \(hours) hour\(hours == 1 ? "" : "s"), \(v.when(all))")
        }
        // "Will it stop by noon?" has a yes or a no.
        let inTime = q.period.map { all.end < $0.end } ?? true
        let start = v.isUnderway(all) ? nil : all.isWholeDay ? nil : "It starts around \(v.at(all.start))"
        return say(inTime ? .yes : .no, all.isWholeDay ? "\(it.noun) is in the forecast for \(v.day(all.start)), but not hour by hour yet" : "It should end around \(v.at(all.end))", start)
    }

    private func howMuch(_ it: Falling, _ hits: [WetSpell]) -> Reply {
        guard let first = hits.first else { return nothing(it, nil) }
        let isSnow = it.noun == "snow"
        // A whole day uses the day card's own total.
        let card = q.period.flatMap { p in p.shape == .day ? v.dailies(p.start, p.end).first : nil }
        let total = isSnow ? card?.snowfallSum ?? hits.map(\.snowCM).reduce(0, +) : card?.precipitationSum ?? hits.map(\.rainMM).reduce(0, +)
        guard isSnow ? total >= 0.5 : v.isMeasurable(total) else {
            return say(nil, isSnow ? "A dusting at most" : "Hardly any", v.says(whole(first), chance: first.chance))
        }
        // "How many inches Thursday?" gets told which; "how much rain?" already knows.
        let amount = (isSnow ? v.snow(total) : v.rain(total)) + (q.has(#"\b(rain\w*|snow\w*|precip\w*)\b"#) ? "" : " of \(it.noun)")
        // "Like a sprinkle or a real soaking?"
        let size = !q.has(#"\b(sprinkle|drizzle|soaking|soaker|downpour|dusting|washout)\b"#) || !q.has(#"\bor\b"#) ? nil
            : isSnow ? (total < 2 ? "Just a dusting" : total < 12 ? "More than a dusting" : "A big one") : total < 2.5 ? "Just a sprinkle" : total < 12 ? "Somewhere in between" : "A real soaking"
        let when = q.period.map { hits.count == 1 && $0.shape != .day ? v.when(whole(first)) : $0.phrase } ?? (hits.count == 1 ? v.when(first) : horizon)
        let most = v.heaviest(shown(first, q.period)).map { "Most of it falls \($0)" }
        let kinds = hits.count > 1 && q.period?.shape != .day ? "It comes in \(hits.count == 2 ? "two" : "\(hits.count)") rounds, the first \(v.when(whole(first)))" : nil
        return say(nil, size, "About \(amount) \(when)", kinds ?? most, first.isLikely || card != nil ? nil : "That's if it falls: the chance is \(first.chance)%")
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
        return say(nil, "\(it.noun) is in the forecast for " + Self.list(days.prefix(4).map { "\(v.day(v.start(ofDay: $0.offset))) (\($0.chance)%)" }),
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
            let all = shown(other, p)
            return say(.no, "\(v.says(all, chance: other.chance)), not \(it.noun)", v.amount(all).map { "Expect \($0)" })
        }
        // Asked about snow, a rain chance is no help.
        let relevant = it.noun == "rain" && chance >= HourlyDisplay.popCutoff
        let looksDry = q.period == nil && next == nil ? "It looks dry \(horizon)" : looks("dry", p)
        let quiet = it.noun == "rain" && !q.asksWhen ? looksDry : "There's no \(it.noun) in the forecast \(q.period?.phrase ?? horizon)"
        if q.isChoice { return say(nil, quiet, coming) }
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
        let hours = v.hours(p.start, p.end).compactMap(\.precipitationProbability).max()
        let days = p.shape == .day || p.shape == .days || hours == nil ? v.dailies(p.start, p.end).filter { v.offset($0.date) > 0 || hours == nil }.compactMap(\.precipitationProbability).max() : nil
        return Int(max(hours ?? 0, days ?? 0).rounded())
    }

    // MARK: Ice

    /// Freezing rain, snow on cold ground, or wet pavement that drops below freezing within a few hours. The worst comes first.
    func slick(in p: AskPeriod) -> String? {
        var reasons: [(rank: Int, text: String)] = []
        for spell in v.spells(p.start.addingTimeInterval(-6 * 3600), p.end) where spell.chance >= ForecastVoice.possible {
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
            return say(.no, "There's no \(kind) watch or warning for \(place) right now", risk ?? strongest(p).map { tell($0, p) })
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
        return spell.rainMM / 25 * (spell.isFrozen ? 0 : 1) + spell.snowCM / 10 + (gust >= 93 ? 2 : gust >= 72 ? 1 : gust >= 56 ? 0.4 : 0)
            + (spell.kind == .storms ? 1 : 0) + (spell.kind == .ice ? 1.5 : 0)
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
        let p = q.period ?? ahead
        let isSpared = q.has(Self.spared)
        guard let spell = strongest(p) else {
            return say(isSpared ? .yes : .no, "Nothing stormy shows up \(q.period?.phrase ?? horizon)", spells(in: ahead).first.map { v.says($0) })
        }
        let size = strength(spell)
        let worst = v.heaviest(shown(spell, p)).map { "The worst of it is \($0)" }
        if q.has(Self.endWords) { return fallingEnds(Falling(noun: "storm", isNow: false) { _ in true }, spell) }
        // "Should I leave early to beat the storm?"
        if q.has(#"\b(beat|ahead of|leave|get home|make it)\b"#), !whole(spell).isWholeDay, !v.isUnderway(whole(spell)) {
            return say(size >= 1 || spell.isLikely ? .yes : .unlikely, "Leave before \(v.at(whole(spell).start)) to stay ahead of it", tell(spell, p), worst)
        }
        if q.has(#"\bhow (bad|strong|severe|big|serious)\b"#) {
            let lead = size < 0.5 ? "Not bad" : size < 1.5 ? "Moderate" : size < 3 ? "Bad enough to plan around" : "Bad, so keep an eye on warnings"
            return say(nil, lead, tell(spell, p), worst)
        }
        if q.asksWhen || !q.isYesNo { return say(nil, tell(spell, p), worst) }
        return say((size >= 1) != isSpared ? .yes : .no, size >= 1 ? nil : "Nothing that looks like a storm", tell(spell, p), size >= 1 ? worst : nil)
    }

    // MARK: Wind

    private func wind() -> Reply? {
        guard q.has(#"\b(winds?|windy|windier|gust\w*|breez\w*|blustery|blowing)\b"#), !q.has(#"\bwind ?chill\b"#) else { return nil }
        if q.has(#"\b(direction|which way|(coming|come|blowing) from|(north|south|east|west)\w* wind)\b"#) { return windDirection() }
        let now = v.report.current
        if q.period?.shape == .now || (q.period == nil && q.has(#"\b(how windy is it|is it (still )?windy)\b"#)) {
            let gust = now.windGust ?? now.windSpeed
            let verdict: Verdict = gust >= 56 ? .yes : gust >= 40 ? .somewhat : .no
            return say(verdict, "The wind is \(v.speed(now.windSpeed)) right now\(gust > now.windSpeed + 5 ? ", with gusts to \(v.speed(gust))" : "")", nextWind)
        }
        let isAhead = q.period == nil && (q.isYesNo || q.asksWhen)
        let p = isAhead ? ahead : span
        let stretch = isAhead ? horizon : p.phrase
        guard let wind = v.wind(p.start, p.end) else { return nil }
        let strong = v.gusty(p.start, p.end, over: max(40, wind.gust * 0.8))
        let hours = strong.map { $0 == $1 ? "around \(v.at($0))" : "from \(v.range($0, $1))" }
        if q.has(#"\b(die\w*|stop\w*|calm\w*|ease\w*|let up|settle\w*|drop off|end)\b"#) {
            let limit = max(40, wind.gust * 0.7)
            guard let last = v.gusty(p.start, p.end, over: limit)?.1, wind.gust >= 40 else {
                return say(.yes, "It's not windy \(stretch), \(lightly(wind))")
            }
            let after = v.wind(last.addingTimeInterval(3600), last.addingTimeInterval(7 * 3600))?.gust
            return say(.yes, "After \(v.at(last))", hours.map { "Gusts reach \(v.speed(wind.gust)) \($0)\(after.map { ", then drop to about \(v.speed($0))" } ?? "")" })
        }
        if wind.gust < 40 {
            return say(.no, "\(q.asksWhen ? "It doesn't. " : "")The wind stays light \(stretch), \(lightly(wind))", q.period == nil ? nextWind : nil)
        }
        let verdict: Verdict = wind.gust >= 56 || wind.steady >= 35 ? .yes : .somewhat
        return say(verdict, "Gusts reach \(v.speed(wind.gust))\(hours.map { ", strongest \($0)" } ?? " \(p.phrase)")")
    }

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
        guard !isNow else { return say(nil, "The wind is from the \(name(first)) at \(v.speed(now.windSpeed)) right now", shift ?? (q.asksWhen ? "It stays close to that \(horizon)" : nil)) }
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
