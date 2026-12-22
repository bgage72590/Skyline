import Foundation

/// What a number means, what the forecast can't say, and questions that only sound like weather.
extension ForecastReplies {
    // MARK: What it means

    /// "What does a 40% chance of rain mean?", "why does it feel hotter than it says?", "why does my phone say something else?"
    func explain() -> Reply? {
        if q.has(#"\b(mean\w*|explain)\b"#), q.has(#"\b(chances?|percent\w*|probability|odds)\b|\d ?%"#), q.has(#"\b(rain\w*|snow\w*|showers?|storms?|precip\w*)\b"#) {
            // The weather service's own definition: at least a hundredth of an inch, at any one spot.
            let trace = "\(v.units.precipitation == .inches ? "a hundredth of an inch" : "0.25 mm") of \(q.has(#"\bsnow\w*\b"#) ? "snow" : "rain")"
            let chance = AskQuestion.groups(#"\b(\d{1,3}) ?(?:%|percent)"#, q.text).flatMap { Int($0[1]) }
            return say(nil, chance.map { "Any one spot has \(v.percent($0)) chance of getting at least \(trace) in that time" } ?? "It's the chance that any one spot gets at least \(trace) in that time",
                       "It doesn't say how much of the area gets wet, how long it lasts, or how hard it falls")
        }
        if q.has(#"\bwhy\b.*\bfeel(s|ing)?\b.*\b(hot\w*|cold\w*|warm\w*|cool\w*|chilly|freezing|humid|sticky|muggy|different|worse|than|like)\b"#) {
            let now = v.report.current, gap = v.units.temperature(now.apparentTemperature) - v.units.temperature(now.temperature)
            let both = "\(v.temp(now.temperature)) feels like \(v.temp(now.apparentTemperature)) right now"
            if gap >= 2 {
                return say(nil, "Humidity\(now.isDay ? " and sun" : ""). Sweat dries more slowly in damp air, so \(both)", now.dewPoint.map { "The dew point is \(v.temp($0))\(MenuSummary.comfort(dewPointC: $0).map { ", which feels \($0.lowercased())" } ?? "")" })
            }
            if gap <= -2 { return say(nil, "Mostly wind. It carries heat away from your skin, so \(both)", "The wind is \(v.speed(now.windSpeed))\(now.windGust.map { $0 > now.windSpeed + 5 ? ", with gusts to \(v.speed($0))" : "" } ?? "")") }
            return say(nil, "It feels about the same as the thermometer says right now, \(v.temp(now.temperature))")
        }
        if q.has(#"\b(phone|iphone|apple|google|siri|alexa|tv|news|weather (channel|app)|accuweather|(other|another|different) (app|forecast|site|website)s?)\b"#), q.has(#"\b(differen\w*|disagree\w*|differ|match\w*|same|else|wrong|right)\b"#), q.has(#"\b(you|your|yours|skyline|this app|here)\b"#),
           !q.has(#"\b(will it|is it going to|should i|do i need|right now)\b"#) {
            let sources = v.report.daily.first?.sources.count ?? 0
            return say(nil, "Every app mixes its forecasts its own way", sources > 1 ? "Skyline blends \(sources) of them, and gives more weight to the ones that have been closest for \(place)" : "Skyline blends several, and gives more weight to the ones that have been closest for \(place)", trackRecord)
        }
        return nil
    }

    // MARK: What the forecast can't say

    func limits() -> Reply? {
        if let settings = units() ?? reminders() { return settings }
        if isOffTopic { return Reply(text: ForecastAssistantCopy.uncovered()) }
        // "How many days until Christmas?"
        if q.has(#"\bhow many (more )?(days|sleeps) (until|till|til|to|before)\b"#), let days = q.reading.dayOffset, days > 0 {
            return say(nil, days == 1 ? "One day" : "\(days) days", q.period.flatMap { $0.start <= ahead.end.addingTimeInterval(-3600) ? dayLine($0) : nil })
        }
        // "How does the rest of July look?" It only goes so far, but that much is worth saying.
        if q.has(#"\b(rest|remainder) of (the |this )?(month|season|summer|winter|spring|fall|year|january|february|march|april|may|june|july|august|september|october|november|december)\b"#) {
            return say(nil, "This forecast only runs \(horizon)", dayLine(AskPeriod(shape: .days, start: v.now, end: ahead.end, name: "the days ahead", isNamed: false)))
        }
        let past = isPastForecast
        if !past, let other = elsewhere ?? destination {
            // "We're driving to my sister's in New Jersey." The trip starts here, so this end is worth an answer.
            if q.has("\\b(driv\\w+|head\\w*|go|going|fly\\w*|flight|travel\\w*|trip|train|bus|get|getting) (\\w+ )?(to|from)\\b.*\\bin (the )?\(NSRegularExpression.escapedPattern(for: other.lowercased()))\\b"),
               !q.has(#"\bthere\b"#), var trip = travel() {
                trip.text += " That's the forecast for \(place). Search for \(other) in the sidebar to check the other end."
                return trip
            }
            return say(nil, "I only have the forecast for \(place) here", "Search for \(other) in the sidebar, pick it, and ask again there")
        }
        // "Where can I buy a window AC?" isn't about the weather.
        if q.has(#"\bwhere (can|could|do|should|would|to|is a good place to) (i |we |you )?(buy|get|find|rent|order|watch|eat|park|shop|stay|go)\b"#) {
            return say(nil, "I can only help with the weather", q.period.map(dayLine))
        }
        if let known = iceSafety() ?? sea() ?? services() ?? schedules() { return known }
        let isRecord = q.has(#"\b(hottest|coldest|snowiest|wettest|rainiest|windiest|warmest|worst|biggest|most|record)\b.*\b(ever|on record|in history|all[- ]time)\b"#)
        if isRecord || q.has(#"\b(normal\w*|average|typical\w*|usual\w*|unusual\w*|seasonable|records?|(for|at) this time of (the )?year)\b"#),
           isRecord || q.has(Self.weatherWords) || q.has(#"\b(this|normal|usual) $|\bthis time of (the )?year\b|\bfor (january|february|march|april|may|june|july|august|september|october|november|december)\b"#) {
            let p = q.period ?? AskQuestion.day(0, v)
            return say(nil, "I don't have averages or records for \(place)\(q.isYesNo ? ", so I can't say how this compares" : "")", dayLine(p))
        }
        if q.reading.isHistory, q.has(Self.weatherWords) || q.has(#"\b(yesterday|like|it)\b"#) {
            let today = v.dailies(v.now, v.start(ofDay: 1)).first
            if q.has(#"\b(than|compared?|vs|versus|warmer|colder|cooler|hotter)\b"#) {
                return say(nil, "This forecast doesn't include yesterday, so I can't say whether it's warmer or colder",
                           today.map { "Today's high is \(v.temp($0.high))" })
            }
            return say(nil, "The forecast only looks ahead, so I can't see what already happened", q.days.contains { $0 > 0 } ? q.period.flatMap { $0.start < ahead.end ? dayLine($0) : nil } ?? rightNow : rightNow)
        }
        let far = q.period == nil && q.has(#"\b(next|this|the) (month|year|winter|summer|spring|fall|autumn|season)\b(?! (storm|weather|advisory|warning|watch|coat|jacket|boots|solstice|break|clothes|tires))|\b(two|2|three|3|four|4) weeks\b|\bin (january|february|march|april|may|june|july|august|september|october|november|december)\b"#)
        if past || (far && !q.has(#"\bsnow ?blower\b"#)) {
            let when = q.reading.name ?? (q.period?.name).map { $0 }
            return say(nil, "That's past the end of this forecast, which runs \(horizon)", when.map { "Ask again closer to \($0)" })
        }
        return nil
    }

    /// "My laptop keeps freezing", "what temp do I pull a prime rib at?", "did the Giants win?" Weather words about something else.
    private var isOffTopic: Bool {
        let isOutside = q.has(#"\b(outside|outdoors|in the (cold|heat|sun|rain|snow|car)|weather|forecast|beach|too (hot|cold))\b"#)
        let isDevice = q.has(#"\b(laptop|computer|phone|iphone|ipad|android|tablet|screen|zoom|apps?|wifi|internet|browser|printer|tv|xbox|playstation|website|netflix)\b"#)
            && q.has(#"\b(keeps?|froze|freez\w*|crash\w*|slow|updat\w*|lag\w*|delete|storage|password|log ?in|battery|download\w*|install\w*|restart|reboot)\b"#) && !isOutside
        let isRepair = q.has(#"\bwhat is wrong with (it|my|the|this|our)\b|\bhow (do|can|should|would) (i|we|you) (fix|repair|troubleshoot|reset)\b"#) && !isOutside
        let isCooking = q.has(#"\b(medium rare|internal temp\w*|prime rib|sous vide|preheat|air ?fryer|meat thermometer)\b"#)
            || q.has(#"\b(what temp\w*|how long|how hot|what heat)\b.*\b(cook|bake|roast|boil|fry|broil|reheat|pull)\b"#)
            || q.has(#"\b(make|mix|recipe|ingredients|order)\b.*\b(dark (and|n) stormy|tequila sunrise|hot toddy|hurricane (cocktail|drink)s?)\b"#)
        let isScore = q.has(#"\b(did|do|does|will|can|are) (the )?(?!it\b|we\b|i\b|you\b|rain\b|snow\b)\w+( \w+)? (win|won|winning|beat)\b|\b(final|box) score\b|\bpoint spread\b|\bpro team (\w+ )?(sign|trade|draft|hire|fire|coach|roster)\w*\b"#)
        let isReview = q.has(#"\bstars?\b"#) && q.has(#"\b(hotels?|motel|restaurants?|movies?|airbnb|reviews?|ratings?|rated|yelp)\b"#)
        let isHealth = q.has(#"\b(medicines?|meds|medications?|remed(y|ies)|dose|dosage|tylenol|advil|ibuprofen|aspirin|nyquil|dayquil|mucinex|antibiotics?|vaccine|flu shot)\b"#) && !isOutside && !q.has(#"\b(leave|leaving|left|keep|store|car|mail\w*|sun|sunlight|uv|heat|hot|humid\w*|inside|indoors)\b"#)
        let isMoney = q.has(#"\b(stock (price|market|ticker|split)|share price|(snowflake|cloudflare|sunrun|sunoco) (stock|shares?|earnings|price)|(nasdaq|dow jones|s&p|bitcoin|crypto|mortgages?|interest rates?|dividends?))\b"#)
            || q.has(#"\b(tip|tipping|tips)\b.*\b(super|doorm[ae]n|porter|waiter|waitress|server|driver|barber|stylist|mail ?(man|carrier)|cleaners?|nanny|movers)\b|\bhow much\b.* tip\b"#)
        // "Take a rain check on golf?" can be about the rain. How to word one isn't.
        let isIdiom = q.has(#"\bunder the weather\b"#) || AskQuestion.matches(#"(?i)\bhow (do|can|should|would|to)\b.*\brain ?check\b"#, q.original)
        let isElse = q.has(#"\b(retrograde|horoscopes?|zodiac|astrology|tarot|stocks?|earnings|polite pass|stains? (out|from|off))\b|\b(get|getting|remove|removing)\b.*\bstains?\b"#) || (q.has(#"\bfeeling sick\b|\b(is|am|are|feel|feels) sick\b"#) && !q.has(#"\b(dog|cat|heat|hot|sun)\b"#))
        let isLanguage = q.has(#"\bhow (do|would|can) (you|i|we) (say|spell|pronounce|translate)\b|\btranslat\w*\b"#)
        return isLanguage || isIdiom || isDevice || isRepair || isCooking || isScore || isReview || isHealth || isMoney || (isElse && !q.has(#"\b(rain\w*|snow\w*|storm\w*|weather|forecast)\b"#) && !isOutside)
    }

    /// "Can you notify me when it starts snowing?" Settings has a switch for that. "Set an alarm" is another app's job.
    private func reminders() -> Reply? {
        if q.has(#"\b(notif\w*|(alert|ping|text|email|warn|buzz|remind) (me|us))\b.*\b(when|if|before|once|about)\b"#), !q.has(#"\bremind (me|us) about\b"#) {
            let isAlert = q.has(Self.alertWords) || q.has(#"\b(tornado\w*|flood\w*|hurricane)\b"#)
            let next = spells(in: ahead).first { q.has(#"\bsnow\w*\b"#) ? $0.isFrozen : true }
            return say(nil, "Open Settings from the Skyline menu, and turn on “\(isAlert ? "Weather warnings" : "Rain starting or stopping")” under Notifications", isAlert ? nil : "It watches the next couple of hours, for snow too",
                       isAlert ? alertNote(after: v.now) : next.map { v.says($0) })
        }
        guard q.has(#"^ (please |can you |could you |will you |would you |hey )*(remind me|(set|make|create) (a|an|my|the) (\w+ )?(alarm|timer|reminder|appointment)|wake me)\b"#) else { return nil }
        return say(nil, "I can't set alarms or reminders, only answer questions about the weather")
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

    /// "What's the high on Christmas in Celsius, please?" is about Christmas. The same question, answered in those units.
    func inOtherUnits() -> Reply? {
        guard !q.has(#"\b(switch|change|use|show|set|turn|convert|display|settings?|always)\b|\d ?°?( degrees)?( [fc])? (in|to|into) (celsius|centigrade|fahrenheit)\b"#),
              let words = q.typed.range(of: #"(?i),?\s*\bin (?:degrees )?(?:celsius|centigrade|fahrenheit)\b,?"#, options: .regularExpression) else { return nil }
        var snapshot = v.snapshot
        snapshot.units.temperature = q.has(#"\bfahrenheit\b"#) ? .fahrenheit : .celsius
        return ForecastReplies(AskQuestion(q.typed.replacingCharacters(in: words, with: ""), snapshot)).answer()
    }

    /// "Is there a cooling center nearby?", "is alternate side suspended?" Skyline can't see those, but can say who would know.
    private func services() -> Reply? {
        let isNewYork = place.hasPrefix("New York")
        if let hit = AskQuestion.groups(#"\b(cooling|warming) (?:cent(?:er|re)|station|shelter|site)s?\b"#, q.text) {
            return say(nil, "I can't see where \(hit[1]) centers are, only the weather", isNewYork ? "Call 311 to find one near you" : "Your city or health department can tell you which are open",
                       q.period?.shape == .now || q.period == nil ? rightNow : q.period.map(dayLine), alertNote(after: span.start))
        }
        if q.has(#"\balternate side\b|\bparking (rules?|meters?|suspended|in effect)\b"#) {
            return say(nil, "I can't see parking rules, only the weather", isNewYork ? "Call 311 to check" : "Your city can tell you", q.period.map(dayLine))
        }
        return nil
    }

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
    func accuracy() -> Reply? {
        guard q.period == nil || q.period?.shape == .now, q.has(#"\b(accura\w*|reliab\w*|trust\w*|track record)\b|\bhow often (are|is) (you|it|this|the forecast) (right|wrong)\b"#) else { return nil }
        return say(nil, trackRecord ?? "I can't say yet. Skyline is still checking its forecasts for \(place) against the nearest weather station")
    }

    /// "Over the past 21 days, Skyline's temperatures for New York were off by about 1° on average."
    private var trackRecord: String? {
        guard let report = v.snapshot.accuracy, !report.isDemo, report.status == .ready, let blend = report.overall[.blend], let error = blend.tempMAE else { return nil }
        let days = max(1, Int(report.daysCollected.rounded())), degrees = Int(v.units.temperatureDelta(error).rounded())
        let caught = blend.wetHours >= 12 ? blend.hitRate.map { " It caught \(Int(($0 * 100).rounded()))% of the rainy hours." } : nil
        return "Over the past \(days) days, Skyline's temperatures for \(place) were off by about \(degrees)° on average.\(caught ?? "")"
    }

    /// "Is the ice on the pond safe to skate on?" Lives ride on that one.
    private func iceSafety() -> Reply? {
        guard q.has(#"\b(pond|lake|river|reservoir)\b.*\b(safe|thick|solid|skat\w*|walk on|hold|frozen)\b|\b(skat\w*|walk\w*|ice fish\w*|stand|drive) (on|across|over) (the |a )?(frozen |icy )?(ice|pond|lake|river)\b|\bice fishing\b|\bthe ice\b.*\b(safe|thick|hold)\b"#) else { return nil }
        return say(nil, "A forecast can't tell you whether ice is thick enough to hold anyone, so go by a local report", dayLine(span))
    }

    // MARK: Somewhere else

    /// "I fly to Lisbon tomorrow, what should I pack for there?"
    private var destination: String? {
        guard q.has(#"\b(pack\w*|wear|bring|weather|forecast|like|hot|cold|warm|rain\w*|snow\w*|temp\w*)\b.*\bthere\b|\b(over|down|up) there\b"#) else { return nil }
        // "Going to work" isn't a trip, so an ordinary verb needs a name with a capital.
        let place = #"((?:san|los|las|new|st|saint|fort|el|santa|hong|rio|puerto|costa|key|palm|cape|north|south|west|east|the) \w+|\w+)"#
        guard let hit = AskQuestion.groups(#"\b(?:fly\w*|flight|vacation\w*|trip) (?:out |down |up |over |back |off )?to "# + place, q.text) else { return nil }
        let common: Set<String> = ["work", "school", "church", "bed", "town", "see", "get", "be", "visit", "my", "our", "a", "home", "the city", "the beach", "the airport", "the office", "the store"]
        guard !common.contains(hit[1]) else { return nil }
        return hit[1].split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// A place the question names that isn't this one.
    var elsewhere: String? {
        // "My sister in Boston is coming. Will it rain here?"
        guard !q.has(#"\bhere\b"#) else { return nil }
        let isNewYork = place.hasPrefix("New York")
        // Every word has to belong here: "New Jersey" isn't New York, and "Rhode Island" isn't Staten Island.
        let own = Set([place, v.report.location.region ?? "", v.report.location.country ?? "", "city greater downtown upper lower north south east west northern southern eastern western central", isNewYork ? "nyc manhattan brooklyn queens bronx" : ""]
            .joined(separator: " ").lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init))
        // "York" alone isn't New York, but "Newport" is Newport Beach.
        let names = ([place, v.report.location.region ?? "", v.report.location.country ?? ""] + (isNewYork ? ["nyc", "manhattan", "brooklyn", "queens", "bronx"] : [])).map { $0.lowercased() }
        // Whole names only. Greenwich Village is here, and Greenwich isn't.
        let neighborhoods: Set<String> = !isNewYork ? [] : [
            "staten island", "harlem", "east harlem", "dumbo", "soho", "noho", "nolita", "tribeca", "chelsea", "astoria", "bushwick", "williamsburg", "greenpoint", "flushing", "inwood", "bensonhurst", "flatbush",
            "ridgewood", "woodside", "sunnyside", "forest hills", "bay ridge", "red hook", "park slope", "cobble hill", "carroll gardens", "gowanus", "sunset park", "riverdale", "fordham", "rockaway", "far rockaway",
            "the rockaways", "rockaways", "rockaway beach", "coney island", "brighton beach", "west village", "east village", "chinatown", "gramercy", "murray hill", "kips bay", "financial district", "fidi", "hudson yards",
            "long island city", "lic", "roosevelt island", "governors island", "midtown", "midtown east", "midtown west", "midtown manhattan", "flatiron", "nomad", "little italy", "sheepshead bay", "mill basin", "hell's kitchen", "lower east side", "upper east side", "upper west side"]
        func isOwn(_ name: String) -> Bool {
            let name = name.lowercased()
            let words = name.split(separator: " ").map(String.init)
            if words.count == 1 { return neighborhoods.contains(name) || names.contains { $0 == name || $0.hasPrefix(name + " ") } }
            return neighborhoods.contains(name) || words.allSatisfy(own.contains)
        }
        // "In Boston", typed with its capital.
        let common: Set<String> = ["the", "my", "our", "this", "that", "a", "an", "general", "advance", "fahrenheit", "celsius", "bed", "time", "mom", "dad", "mum", "grandma", "grandpa", "zone", "english", "spanish", "french", "italian", "polish", "chinese"]
        if q.original.contains(where: \.isLowercase),
           let hit = q.original.range(of: #"\b[Ii]n (?:the )?([A-Z][a-z]+(?: [A-Z][a-z]+)*)\b(?!['’]s)"#, options: .regularExpression) {
            let name = q.original[hit].replacingOccurrences(of: #"^[Ii]n (the )?"#, with: "", options: .regularExpression)
            let first = name.lowercased().split(separator: " ").first.map(String.init) ?? ""
            // "In Central Park", "in Yankee Stadium": still this city.
            let isLandmark = AskQuestion.matches(#"\b(square|park|center|centre|stadium|street|avenue|ave|airport|bridge|downtown|midtown|uptown|gardens?|zoo|field|arena|plaza|mall|hall|terminal|station|church|school|university|college|museum|campus|heights|village|side)$"#, name.lowercased())
            let isTime = AskQuestion.matches(#"\b(morning|afternoon|evening|night|january|february|march|april|may|june|july|august|september|october|november|december|\w+day|christmas|easter|spring|summer|fall|winter)\b"#, name.lowercased())
            if !common.contains(first), !isTime, !isLandmark, !isOwn(name) { return name }
        }
        // "Any snow up at Hunter Mountain?", however it's typed.
        if let hit = AskQuestion.groups(#"\b(?:up|over|out|down) (?:at|in|on|by) ((?!the |my |our |a |this |that )\w+(?: \w+)? (?:mountain|mtn|lake|valley|island|beach|falls|hills|springs))\b"#, q.text), !isOwn(hit[1]) {
            return hit[1].split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
        let states = PlaceSearch.usStates.values.map { $0.lowercased() }
        let cities = ["boston", "chicago", "miami", "los angeles", "san francisco", "seattle", "denver", "dallas", "houston", "austin",
                      "atlanta", "philadelphia", "philly", "orlando", "tampa", "las vegas", "phoenix", "san diego", "portland", "detroit",
                      "minneapolis", "nashville", "new orleans", "new york", "nyc", "london", "paris", "toronto", "tokyo"]
        // "Near Houston Street" and "in Washington Square" are here.
        guard let name = (states + cities).first(where: { q.has("\\b(in|for|near) \($0)\\b(?! (square|heights|ave|avenue|street|st|road|rd|bridge|park|plaza|hall|center|station|university|college|school)\\b)") }), !isOwn(name) else { return nil }
        return name == "nyc" ? "New York" : name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}
