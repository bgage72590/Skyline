import Foundation

/// Temperatures, sun and cloud, whole days and weeks, and one day against another.
extension ForecastReplies {
    // MARK: Whole days

    /// Everything a person would want to hear about a stretch of time, in one to three sentences.
    func dayLine(_ p: AskPeriod) -> String {
        if p.shape == .now { return [rightNow, spells(in: ahead).first.map { v.says($0) }].compactMap { $0 }.map(Self.sentence).joined(separator: " ") }
        if p.shape == .days { return daysLine(p) }
        let s = story(p)
        let temps = temperatures(p, s)
        var parts: [String] = []
        if let likely = s.wet.first(where: \.isLikely) {
            parts.append(tell(likely, p))
            let dry = s.hours.filter { $0.isDay && !ForecastVoice.isWet($0) }
            if p.shape == .day, dry.count * 2 > s.hours.filter(\.isDay).count, v.sky(dry) != "cloudy" { parts.append("Otherwise it's \(v.sky(dry))") }
            parts.append(temps.sentence)
        } else {
            parts.append("\(s.sky) \(p.phrase), \(temps.clause)")
            parts += s.wet.prefix(1).map { v.says(shown($0, p), chance: $0.chance) }
            if s.wet.isEmpty, s.chance >= HourlyDisplay.popCutoff { parts.append("There's \(v.percent(s.chance)) chance of rain") }
        }
        parts += s.wet.dropFirst().prefix(1).map { v.says(whole($0), chance: $0.chance) }
        if let wind = s.wind, wind.gust >= 40, !parts.contains(where: { $0.contains("gusts up to") }) { parts.append("Gusts reach \(v.speed(wind.gust))") }
        if let feels = extremeFeel(s) { parts.append(feels) }
        return parts.map(Self.sentence).joined(separator: " ")
    }

    /// The temperature as the end of a sentence ("with a high of 55°F…") and as its own.
    private func temperatures(_ p: AskPeriod, _ s: ForecastVoice.Story) -> (clause: String, sentence: String) {
        guard let high = s.high, let low = s.low else { return ("with no temperature in the forecast", "") }
        if p.isNight { return ("with a low of \(v.temp(low))", "The low is \(v.temp(low))") }
        guard p.shape == .day else {
            let words = v.temps(low, high)
            return (words, "It's \(words) \(p.phrase)")
        }
        // Late in the day the high has already happened.
        let current = v.report.current.temperature
        if v.offset(p.start) == 0, let peak = s.hours.map(\.temperature).max(), v.units.temperature(high) - v.units.temperature(peak) >= 3 || (v.hour(v.now) >= 15 && v.units.temperature(peak) - v.units.temperature(current) < 1.5) {
            let bottom = v.temp(s.hours.map(\.temperature).min() ?? low)
            let way = v.units.temperature(peak) - v.units.temperature(current) >= 2 ? "rising to \(v.temp(peak)), then falling to \(bottom)" : "falling to \(bottom)"
            return ("\(v.temp(current)) now, \(way)", "It's \(v.temp(current)) now, \(way)")
        }
        return ("with a high of \(v.temp(high)) and a low of \(v.temp(low))", "The high is \(v.temp(high)) and the low is \(v.temp(low))")
    }

    /// Wind chill or heat worth a warning.
    private func extremeFeel(_ s: ForecastVoice.Story) -> String? {
        let feels = s.hours.compactMap(\.apparentTemperature)
        guard let coldest = feels.min(), let hottest = feels.max(), let low = s.hours.map(\.temperature).min(), let high = s.hours.map(\.temperature).max() else { return nil }
        if hottest >= 35, hottest - high >= 1.5 { return "It feels like \(v.temp(hottest)) at its hottest" }
        if coldest <= -7, low - coldest >= 3 { return "It feels as cold as \(v.temp(coldest))" }
        return nil
    }

    /// A weekend, a week, or a few days.
    private func daysLine(_ p: AskPeriod) -> String {
        let days = v.dailies(p.start, p.end)
        guard !days.isEmpty else { return "That's past the end of this forecast, which runs \(horizon)." }
        let wet = spells(in: p)
        var parts: [String] = []
        if days.count <= 3 {
            parts.append(Self.list(days.map(dayClause)))
            parts += wet.prefix(2).map { tell($0) }
            if wet.isEmpty { parts.append(days.count == 1 ? "It looks dry" : days.count == 2 ? "Both days look dry" : "All three days look dry") }
        } else {
            parts += wet.prefix(3).map { tell($0) }
            let isShort = wet.count > 3 || days.count < 5
            parts.append(wet.isEmpty ? "It looks dry \(p.phrase)" : isShort ? "" : "The other days look dry")
            if let warm = days.max(by: { $0.high < $1.high }), let cold = days.min(by: { $0.high < $1.high }) {
                parts.append(v.temp(warm.high) == v.temp(cold.high) ? "Highs stay around \(v.temp(warm.high))"
                             : "Highs run from \(v.temp(cold.high)) \(v.day(cold.date)) to \(v.temp(warm.high)) \(v.day(warm.date))")
            }
        }
        if let last = v.lastDay, p.end > v.start(ofDay: v.offset(last) + 1).addingTimeInterval(3600) { parts.append("The forecast stops at \(v.day(last))") }
        return parts.filter { !$0.isEmpty }.map(Self.sentence).joined(separator: " ")
    }

    /// "Saturday is sunny with a high of 33°F".
    private func dayClause(_ day: DailyForecast) -> String {
        let p = AskQuestion.day(v.offset(day.date), v)
        let s = story(p)
        let wet = s.wet.max { $0.chance < $1.chance }
        let sky = wet.map { $0.isLikely ? ($0.isFrozen ? "snowy" : $0.kind == .storms ? "stormy" : "wet") : s.sky } ?? s.sky
        let chance = wet.flatMap { $0.isLikely ? nil : " with \(v.percent($0.chance)) chance of \($0.noun) and" } ?? " with"
        return "\(v.day(day.date)) is \(sky)\(chance) a high of \(v.temp(day.high))"
    }

    // MARK: How is it going to be

    func overview() -> Reply? {
        if q.has(#"\b(anything|heads up|worr(y|ied)|concern\w*|watch out|prepare\w*|important|notable|expect)\b"#) { return notable() }
        if let change = worseOrBetter() { return change }
        if let nice = pleasant() { return nice }
        // Only a time ("Thursday?"), or plainly about the weather in general.
        let isGeneral = q.has(#"\b(weather|forecast|like|look\w*|summary|summar\w+|overview|outlook|outside|conditions?|rundown|recap|plan (my|the|our) (day|week|weekend)|how (is|will|are)|what (is|about)|how about|tell me about)\b"#)
        guard q.period != nil else {
            guard isGeneral, q.has(#"\b(weather|forecast|outside|outlook|summar\w+|overview|rundown|recap|conditions|it like|looking)\b"#) else { return nil }
            var reply = general()
            reply.isSpecific = !hasUnknownWords
            return reply
        }
        var reply = general()
        reply.isSpecific = isGeneral && !hasUnknownWords || isOnlyTime
        return reply
    }

    /// The time asked about. With none named: today, and the next thing worth knowing.
    func general() -> Reply {
        if let p = q.period { return say(nil, dayLine(p), alertNote(after: p.start)) }
        let next = spells(in: ahead).first { $0.start >= span.end }
        var today = dayLine(span)
        let now = v.report.current, sky = ForecastVoice.skyWord(now.condition, isDay: now.isDay)
        // "It's 38°F and cloudy right now… Cloudy today" says it twice.
        for (from, to) in [("^(?i)\(sky) today, with a high", "Today's high is"), ("^(?i)\(sky) tonight, with a low", "Tonight's low is")] {
            today = today.replacingOccurrences(of: "\(from) of (\\S+)", with: "\(to) $1", options: .regularExpression).replacingOccurrences(of: "\(to) (\\S+) and a low of", with: "\(to) $1 and the low is", options: .regularExpression)
        }
        // "It's 41°F with light rain right now. It's raining now, and it should stop…" says it twice too.
        if now.condition.isPrecipitation {
            today = today.replacingOccurrences(of: #"^[^.]+ now, (and|but) it should"#, with: "It should", options: .regularExpression)
            today = today.replacingOccurrences(of: #"It's \S+ now, (rising|falling) to"#, with: "The temperature goes to", options: .regularExpression).replacingOccurrences(of: ", then falling to", with: ", then drops to").replacingOccurrences(of: "goes to", with: today.contains("now, rising") ? "rises to" : "drops to")
        }
        return say(nil, today.contains("\(v.temp(now.temperature)) now, ") && !now.condition.isPrecipitation ? nil : rightNow, today, next.map { tell($0) }, alertNote(after: span.start))
    }

    /// "Is it going to get worse out later?"
    private func worseOrBetter() -> Reply? {
        guard q.has(#"\bget(ting|s)? (any |a lot |much )?(worse|better)\b"#), !q.has(#"\b(traffic|cold|cough|pain|back|knee|flu)\b"#) else { return nil }
        let p = q.period ?? AskQuestion.day(0, v), wantsBetter = q.has(#"\bbetter\b"#)
        if let now = underway { return say(wantsBetter ? (now.end < p.end ? .yes : .no) : nil, whenItEnds, now.heavyStart.flatMap { $0 > v.now ? v.heaviest(now).map { "The heaviest of it is \($0)" } : nil }) }
        if let wet = spells(in: p).first { return say(wantsBetter ? .no : wet.isLikely ? .yes : .maybe, tell(wet, p)) }
        if let windy = v.gusty(p.start, p.end, over: 56) { return say(wantsBetter ? .no : .yes, "It turns windy from around \(v.at(windy.0)), with \(v.wind(p.start, p.end).map(v.windWords) ?? "strong gusts")") }
        return say(wantsBetter ? nil : .no, dayLine(p), strongest(ahead).flatMap { $0.start >= p.end ? "Looking ahead, \(tell($0).lowercasedFirst)" : nil })
    }

    private var isOnlyTime: Bool { q.topicWords.isEmpty }
    /// Words in a general question that the rules above don't use, like "tomatoes" or "telescope".
    private var hasUnknownWords: Bool {
        let known: Set<String> = ["weather", "forecast", "like", "look", "looks", "looking", "summary", "summarize", "overview", "outlook", "outside", "out", "conditions",
                                  "condition", "rundown", "recap", "will", "are", "be", "going", "to", "of", "me", "my", "plan", "should", "give", "tell", "today's", "whole", "rest", "entire",
                                  "coming", "ahead", "forward", "get", "a", "an", "it", "there", "here", "our", "we", "i", "do", "does", "you", "have", "quick", "daily", "shaping", "up",
                                  "seem", "supposed", "gonna", "hour", "hourly", "hours", "by", "full", "detailed", "general", "overall", "with", "deal", "holiday", "please", "around", "during", "before", "after"]
        return q.topicWords.contains { !known.contains($0) }
    }

    private func notable() -> Reply {
        let p = q.period ?? AskQuestion.day(0, v)
        let active = v.report.activeAlerts(at: v.now).filter { ($0.endTime ?? .distantFuture) > p.start }.prefix(2).map(alertLine)
        let s = story(p), felt = s.hours.map { f($0.apparentTemperature ?? $0.temperature) }
        let isExtreme = (felt.max() ?? 60) >= 95 || (felt.min() ?? 60) <= 0
        let isQuiet = s.isDry && !s.isWindy && active.isEmpty && !isExtreme
        // A quiet day is worth a word about what follows it.
        let next = strongest(ahead).flatMap { strength($0) >= 1 && $0.start >= p.end ? "Looking further ahead, \(tell($0).lowercasedFirst)" : nil }
        return say(isQuiet ? .no : .yes, active.isEmpty ? nil : Self.list(Array(active)), isQuiet ? "Nothing unusual" : nil, dayLine(p), next)
    }

    /// "Will it be nice out?", "is it a bad day?"
    private func pleasant() -> Reply? {
        let good = q.has(#"\b(nice|nicer|beautiful|pleasant|gorgeous|lovely|good|great|decent|perfect)\b"#)
        let bad = q.has(#"\b(bad|gross|ugly|gloomy|miserable|awful|terrible|crappy|nasty|dreary|lousy|mess|messy|washout|rough|brutal)\b"#)
        guard good || bad, !q.has(#"\bhow (nice|good|bad)\b"#) || q.period != nil else { return nil }
        // "A good movie for tonight" isn't.
        let words = "nice|nicer|beautiful|pleasant|gorgeous|lovely|good|great|decent|perfect|bad|gross|ugly|gloomy|miserable|awful|terrible|crappy|nasty|dreary|lousy|mess|messy|washout|rough|brutal"
        guard q.has("\\b(\(words))( \\w+)? (day|days|night|weather|out|outside|outdoors|time|week|weekend|morning|afternoon|evening|one)\\b")
                || q.has("\\b(is|be|are|it|looks?|looking|get|going|how) ((it|going|to|be|a|the|weather|really|very|so|pretty|that|any|gonna|\\w+day|today|tomorrow) )*(\(words))( $| (and|or|enough|today|tonight|tomorrow|this|on|for|in|at|is it|right)\\b)")
                || q.has("\\bany (good|nice) $|\\bsupposed to be (\(words))\\b") else { return nil }
        let p = q.period ?? AskQuestion.day(0, v)
        // "A good day to pour concrete" is about something the rules don't know.
        let isOpen = q.has(#"\b(day|time|night|week|morning|afternoon|evening|weekend) (to|for)\b"#)
        guard p.shape != .days else {
            var reply = say(nil, dayLine(p))
            reply.isSpecific = !isOpen
            return reply
        }
        let s = story(p)
        let daylight = s.hours.filter(\.isDay)
        let feels = (daylight.isEmpty ? s.hours : daylight).map { $0.apparentTemperature ?? $0.temperature }
        let typical = feels.isEmpty ? (s.high ?? 15) : feels.sorted()[feels.count * 2 / 3]
        let f = typical * 1.8 + 32
        let verdict: Verdict
        let but: String?
        if s.wet.contains(where: \.isLikely) { verdict = .no; but = nil }
        else if s.isWindy { verdict = .unlikely; but = "It's windy" }
        else if f < 45 { verdict = .notReally; but = s.isDry ? "It's dry, but cold" : "It's cold" }
        else if f < 58 { verdict = .somewhat; but = "It's dry, but on the cool side" }
        else if f > 93 { verdict = .no; but = "It's hot" }
        else { verdict = s.isDry ? .yes : .maybe; but = nil }
        // Without knowing the plan, there's no yes or no to give.
        var reply = say(isOpen ? nil : bad && !good ? verdict.opposite : verdict, but, dayLine(p), alertNote(after: p.start))
        reply.isSpecific = !isOpen
        return reply
    }

    /// Lower is nicer: how far from a mild, dry, calm, sunny day.
    func discomfort(_ offset: Int) -> Double {
        let p = AskQuestion.day(offset, v)
        let s = story(p)
        let daylight = s.hours.filter(\.isDay).map { $0.apparentTemperature ?? $0.temperature }
        let feels = daylight.max() ?? s.high ?? 15
        let mild = max(0, 19 - feels) + max(0, feels - 27) * 1.5
        let wet = s.wet.map { Double($0.chance) / 10 + $0.rainMM / 4 + $0.snowCM / 2 }.reduce(0, +)
        return mild * 0.45 + wet + max(0, (s.wind?.gust ?? 0) - 32) / 8 + (s.sky == "cloudy" ? 1 : s.sky == "partly cloudy" ? 0.4 : 0)
    }

    private static let extremes: [(word: String, pattern: String)] = [
        ("calmest", "calmest|least wind(y|iest)?|lightest winds?"), ("driest", "driest|least (rain|rainy|wet)"), ("coolest", "coolest|least (hot|warm)"), ("warmest", "warmest|least cold"),
        ("hottest", "hottest"), ("coldest", "coldest"), ("windiest", "windiest"), ("wettest", "wettest"), ("rainiest", "rainiest"), ("sunniest", "sunniest|least cloudy"), ("snowiest", "snowiest"),
        ("least humid", "least (humid|muggy|sticky)"), ("most humid", "most (humid|muggy|sticky)|muggiest|stickiest")
    ]

    /// "The calmest day to clean the gutters": the day is picked by what it names, whatever the plan.
    var asksForExtreme: Bool { q.has("\\b(\(Self.extremes.map(\.pattern).joined(separator: "|")))( \\w+)? (days?|weather|one)\\b") }

    /// "Which day is warmest?", "what's the worst day this week?"
    func rankedDay() -> Reply? {
        let word = Self.extremes.first { q.has("\\b(\($0.pattern))\\b") }?.word ?? ["worst", "best", "nicest", "prettiest"].first { q.has("\\b\($0)\\b") }
            ?? (q.has(#"\b(what|which|when) (is|are|would be) (an? )?(good|nice|great|perfect|ideal) (\w+ )?days?\b"#) ? "best" : nil)
        guard let word, q.has(#"\b(days?|week\w*|when)\b"#) || !["best", "worst"].contains(word), !q.has(#"\bbest time\b|\b(warmest|hottest|coldest|coolest) (it|we|temp\w*)\b"#) else { return nil }
        let p = q.period ?? ahead
        let days = v.dailies(p.start, p.end)
        guard days.count > 1 else { return nil }
        func top(_ score: (DailyForecast) -> Double) -> DailyForecast { days.max { score($0) < score($1) } ?? days[0] }
        func named(_ day: DailyForecast) -> String { v.day(day.date).prefix(1).uppercased() + v.day(day.date).dropFirst() }
        // For a day card without a chance.
        func topSpell(_ day: DailyForecast) -> Double { Double(spells(in: AskQuestion.day(v.offset(day.date), v)).map(\.chance).max() ?? 0) }
        // With a plan in the question, the rest of that day matters too.
        let isPlan = q.has(#"\bdays? (\w+ )?(to|for)\b"#)
        func rest(_ day: DailyForecast) -> String? { isPlan ? dayLine(AskQuestion.day(v.offset(day.date), v)) : nil }
        switch word {
        case "warmest", "hottest":
            let day = top { $0.high }
            return say(nil, isPlan ? named(day) : "\(named(day)), with a high of \(v.temp(day.high))", rest(day))
        case "coldest":
            let day = top { -$0.low }
            return say(nil, isPlan ? named(day) : "\(named(day)), with a low of \(v.temp(day.low)) and a high of \(v.temp(day.high))", rest(day))
        case "coolest":
            let day = top { -$0.high }
            return say(nil, isPlan ? named(day) : "\(named(day)), with a high of \(v.temp(day.high)) and a low of \(v.temp(day.low))", rest(day))
        case "calmest":
            func gust(_ day: DailyForecast) -> Double { v.wind(day.date, v.end(of: day))?.gust ?? .infinity }
            let day = top { -gust($0) }
            return say(nil, "\(named(day)), with \(v.wind(day.date, v.end(of: day)).map(v.windWords) ?? "the lightest wind")", rest(day))
        case "driest":
            let chances = days.map { $0.precipitationProbability ?? topSpell($0) }, low = chances.min() ?? 0
            let dry = zip(days, chances).filter { $0.1 <= low + 3 }.map(\.0)
            if dry.count == days.count { return say(nil, low < Double(HourlyDisplay.popCutoff) ? "Every day looks dry" : "They all look about the same, with \(v.percent(Int(low.rounded()))) chance of rain") }
            let chance = low < Double(HourlyDisplay.popCutoff) ? "with no rain in the forecast" : "with only \(v.percent(Int(low.rounded()))) chance of rain"
            return say(nil, "\(Self.list(dry.prefix(4).map(named))), \(chance)", spells(in: p).first.map { v.says(whole($0), chance: $0.chance) })
        case "windiest":
            let day = top { v.wind($0.date, v.end(of: $0))?.gust ?? 0 }
            return say(nil, "\(named(day)), with \(v.wind(day.date, v.end(of: day)).map(v.windWords) ?? "the strongest wind")")
        case "wettest", "rainiest":
            let day = top { day in
                let hours = day.precipitationSum == nil ? spells(in: AskQuestion.day(v.offset(day.date), v)) : []
                return (day.precipitationSum ?? hours.map(\.rainMM).reduce(0, +)) + (day.precipitationProbability ?? topSpell(day)) / 100
            }
            return say(nil, named(day), dayLine(AskQuestion.day(v.offset(day.date), v)))
        case "least humid", "most humid":
            func dew(_ day: DailyForecast) -> Double? { v.hours(day.date, v.end(of: day)).compactMap(\.dewPoint).max() }
            let known = days.compactMap { day in dew(day).map { (day: day, dew: $0) } }
            guard let pick = word == "least humid" ? known.min(by: { $0.dew < $1.dew }) : known.max(by: { $0.dew < $1.dew }) else { return say(nil, "Humidity isn't in this forecast") }
            let comfort = MenuSummary.comfort(dewPointC: pick.dew).map { ", which feels \($0.lowercased())" } ?? ""
            return say(nil, "\(named(pick.day)), with a dew point \(word == "least humid" ? "no higher than" : "up to") \(v.temp(pick.dew))\(comfort)", rest(pick.day))
        case "snowiest":
            // The chance breaks a tie, and is all there is when the forecast has no amounts.
            let day = top { day in (day.snowfallSum ?? 0) + Double(spells(in: AskQuestion.day(v.offset(day.date), v)).filter(\.isFrozen).map(\.chance).max() ?? 0) / 1000 }
            return say(nil, spells(in: p).contains(where: \.isFrozen) ? named(day) : "There's no snow in the forecast \(p.isNamed ? p.phrase : horizon)", spells(in: p).first(where: \.isFrozen).map { tell($0) })
        default:
            let isBad = word == "worst"
            let day = days.min { a, b in
                let x = discomfort(v.offset(a.date)), y = discomfort(v.offset(b.date))
                return isBad ? x > y : x < y
            } ?? days[0]
            // "The best day to pour concrete" needs more than the nicest day.
            let isOpen = q.has(#"\bdays? (\w+ )?(\w+ )?(to|for) (?!be\b|get outside|go outside)"#)
            var reply = say(nil, isOpen ? "\(named(day)) has the \(isBad ? "worst" : "nicest") weather" : named(day), dayLine(AskQuestion.day(v.offset(day.date), v)))
            reply.isSpecific = !isOpen
            return reply
        }
    }

    // MARK: One day against another

    func compare() -> Reply? {
        guard q.has(#"\b(than|vs|versus|compared?|or|better|nicer|warmer|colder|cooler|hotter|milder|wetter|drier|windier)\b"#) else { return nil }
        let isWarmth = q.has(#"\b(warmer|colder|cooler|hotter|milder)\b"#)
        guard q.days.count >= 2 || (isWarmth && q.period != nil) else { return nil }
        let a = q.days.first ?? 0
        func day(_ offset: Int) -> DailyForecast? { v.dailies(v.start(ofDay: offset), v.start(ofDay: offset + 1)).first }
        func name(_ offset: Int) -> String { v.day(v.start(ofDay: offset)) }
        // "Which is colder, tonight or tomorrow night?" is about the lows.
        if isWarmth, q.days.count >= 2, q.has(#"\b(tonight|nights?|overnight)\b"#), !q.has(#"\b(today|days?|afternoon|morning)\b"#) {
            func low(_ offset: Int) -> Double? { v.hours(v.time(day: offset, hour: 18), v.time(day: offset + 1, hour: 9)).map(\.temperature).min() }
            func night(_ offset: Int) -> String { offset == 0 ? "tonight" : "\(name(offset)) night" }
            if let x = low(a), let y = low(q.days[1]) {
                let gap = v.units.temperature(x).rounded() - v.units.temperature(y).rounded(), wantsWarm = q.has(#"\b(warmer|hotter|milder)\b"#)
                if q.has(#"\bor\b"#), !q.has(#"\bthan\b"#), abs(gap) >= 2 {
                    let isFirst = (gap > 0) == wantsWarm
                    return say(nil, night(isFirst ? a : q.days[1]), "The low is \(v.temp(isFirst ? x : y)), against \(v.temp(isFirst ? y : x)) \(night(isFirst ? q.days[1] : a))")
                }
                return say(abs(gap) < 2 ? .no : (gap > 0) == wantsWarm ? .yes : .no, "\(night(a)) is \(abs(gap) < 2 ? "about the same as" : gap > 0 ? "warmer than" : "\(cooler(x)) than") \(night(q.days[1])), with a low of \(v.temp(x)) against \(v.temp(y))")
            }
        }
        // "Is it getting colder this week?" and "will it be warmer after Friday?" ask where the days are heading. The warmest of them against today says little.
        let isAfter = q.period?.isAfter == true
        if isWarmth, let p = q.period, p.shape == .days, isAfter ? !q.has(#"\bthan\b"#) : q.days.isEmpty && p.start <= v.now, let heading = trend() { return heading }
        if isWarmth || q.has(#"\b(warm|cold|hot|temperatures?)\b"#) {
            // "Warmer this weekend?" is against today.
            let isDays = q.period?.shape == .days && (isAfter || q.days.isEmpty || q.days == [0])
            guard let first = isDays ? q.period.flatMap({ v.dailies($0.start, $0.end).max { $0.high < $1.high } }) : day(a),
                  let other = day(q.days.count > 1 ? q.days[1] : 0), first.date != other.date else { return nil }
            let gap = (v.units.temperature(first.high).rounded() - v.units.temperature(other.high).rounded())
            let subject = isDays ? q.period?.name ?? "" : name(v.offset(first.date))
            // "Really that much cooler?" Two degrees isn't.
            if isWarmth, q.isYesNo, abs(gap) < 5, q.has(#"\b(that much|so much|way|a lot|much|a ton) (cooler|colder|warmer|hotter|milder|nicer)\b"#) {
                func dew(_ day: DailyForecast) -> Double? { v.hours(v.time(day: v.offset(day.date), hour: 9), v.time(day: v.offset(day.date), hour: 21)).compactMap(\.dewPoint).max() }
                let isDrier = f(dew(other) ?? 0) >= 65 && f(dew(first) ?? 0) <= f(dew(other) ?? 0) - 5
                return say(.notReally, "The high is \(v.temp(first.high)) \(name(v.offset(first.date))), against \(v.temp(other.high)) \(name(v.offset(other.date)))",
                           isDrier ? "It will feel better, though, because the air is much less humid" : nil)
            }
            let word = abs(gap) < 2 ? "about the same as" : gap > 0 ? (q.has(#"\bhotter\b"#) ? "hotter than" : "warmer than") : "\(cooler(first.high)) than"
            let wantsWarm = q.has(#"\b(warmer|hotter|milder)\b"#)
            if isWarmth, q.days.count > 1, q.has(#"\bor\b"#), !q.has(#"\bthan\b"#), abs(gap) >= 2 {
                let isFirst = (gap > 0) == wantsWarm, won = isFirst ? first : other, lost = isFirst ? other : first
                return say(nil, name(v.offset(won.date)), "The high is \(v.temp(won.high)), against \(v.temp(lost.high)) \(name(v.offset(lost.date)))")
            }
            return say(abs(gap) < 2 ? .no : (gap > 0) == wantsWarm ? .yes : .no,
                       "\(subject) is \(word) \(name(v.offset(other.date))), with a high of \(v.temp(first.high)) against \(v.temp(other.high))")
        }
        let b = q.days[1]
        guard let first = day(a), let second = day(b) else { return say(nil, "This forecast doesn't include both of those days, so I can't compare them") }
        let x = discomfort(a), y = discomfort(b)
        let best = x <= y ? first : second, rest = x <= y ? second : first
        let lead = abs(x - y) < 0.6 ? "They look about the same, with a slight edge to \(v.day(best.date))" : "\(v.day(best.date)) looks better than \(v.day(rest.date))"
        let restDay = AskQuestion.day(v.offset(rest.date), v)
        return say(nil, lead, "\(dayClause(best)), and \(dayClause(rest))", spells(in: restDay).first.map { v.says(shown($0, restDay), chance: $0.chance) })
    }

    // MARK: Temperature

    /// "Hourly temps, noon to 6." The list itself.
    func hourly() -> Reply? {
        guard q.has(#"\b(hourly|hour by hour|(each|every) hour)\b"#), !q.has(#"\b(rate|wage|pay|chimes?)\b"#), q.period?.shape != .days else { return nil }
        let p = q.period.flatMap { $0.shape == .hour || $0.shape == .now ? nil : $0 } ?? AskPeriod(shape: .hours, start: v.now, end: v.now.addingTimeInterval(12 * 3600), name: "the next 12 hours")
        let hours = v.hours(p.start, p.end)
        guard hours.count > 1 else { return nil }
        let step = max(1, Int((Double(hours.count) / 8).rounded(.up)))
        let isWind = q.has(#"\bwind\w*\b"#), isWet = q.has(#"\b(rain|chance|precip\w*|snow)\b"#) && !isWind
        let list = stride(from: 0, to: hours.count, by: step).map { i in
            let hour = hours[i], what = isWind ? v.speed(hour.windSpeed ?? 0) : isWet ? "\(Int((hour.precipitationProbability ?? 0).rounded()))%" : v.temp(hour.temperature)
            return "\(what) at \(i == 0 || v.offset(hour.time) != v.offset(hours[i - step].time) ? v.at(hour.time) : v.clock(hour.time))"
        }
        return say(nil, Self.list(list), spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) } ?? looks("dry", p))
    }

    /// "Won't it cool off once the rain comes through?" The day after it against the day before.
    func afterRain() -> Reply? {
        guard q.has(#"\b(cool\w*|cold\w*|warm\w*|hot\w*|temp\w*|heat|humid\w*)\b.*\b(once|after|when|behind|with|from)\b.*\b(rain|storms?|front|showers?|thunderstorms?)\b"#), !namesActivity,
              let wet = spells(in: q.period?.shape == .days ? q.period ?? ahead : ahead).first(where: \.isLikely) else { return nil }
        func day(_ offset: Int) -> DailyForecast? { v.dailies(v.start(ofDay: offset), v.start(ofDay: offset + 1)).first }
        guard let before = day(v.offset(wet.start)), let after = day(v.offset(wet.end) + 1) else { return nil }
        let gap = v.units.temperature(after.high).rounded() - v.units.temperature(before.high).rounded(), wantsWarm = q.has(#"\bwarm\w*\b"#)
        return say(abs(gap) < 3 ? .notReally : (gap > 0) == wantsWarm ? .yes : .no, "\(v.day(after.date).prefix(1).uppercased() + v.day(after.date).dropFirst())'s high is \(v.temp(after.high)), against \(v.temp(before.high)) \(v.day(before.date))", v.says(wet, chance: wet.chance))
    }

    func temperature() -> Reply? {
        if q.has(#"\b(soup|stew|chili|cocoa|hot chocolate|sweater|sweatpants|fireplace|cozy)\b"#), q.has(#"\b(weather|day|night|season|good|perfect)\b"#) {
            let feels = story(outing()).hours.map { self.f($0.apparentTemperature ?? $0.temperature) }.max() ?? 60
            return say(feels <= 52 ? .yes : feels <= 62 ? .somewhat : .no, dayLine(span))
        }
        guard q.has(#"\b(temp|temperatures?|degrees?|hot|hotter|hottest|heat|heating|cold\w*|warm\w*|cool\w*|chill|chilly|freez\w*|froze\w*|frost\w*|frigid|highs?|lows?|feels? like|real ?feel|mild|milder|\d0'?s|(above|below)(?= (-?\d{1,3}[fc]?\b"# + AskQuestion.notDegrees + #"|zero|freezing))|(down|drops?|dips?|falls?|dropping|dipping|falling) to(?= -?\d{1,3}\b(?! (street|st|people|percent|inch\w*|feet|mph|miles)))|(hit|reach|top|break|crack|touch)(s|es|ing|ting|ping)?(?= (\w+ )?\d{2,3}\b(?! (percent|people|mph|miles)))|thaw\w*|melt\w*|sweltering|scorching|toasty|nippy|balmy)\b"#) else { return nil }
        if let range = decade() ?? threshold() { return range }
        // "How long is this cold supposed to last?"
        if q.has(#"\b(how (long|much longer)|when|until when)\b.*\b(last\w*|end\w*|stop\w*|over|break\w*|let up|ease\w*|go away|leave|leaving|stick around|stay|continue|done|gone)\b"#) { return trend() }
        if q.isYesNo || q.asksWhen || q.has(#"\bhow much\b"#), q.has(Self.falls) || q.has(Self.rises) { return trend() }
        if q.has(#"\b(warm(ing)? ?ups?|cool(ing)? ?(downs?|off)|heat(ing)? up|get(ting)? (any |much |a lot )?(warmer|colder|cooler|hotter)|thaw\w*|melt\w*|trend\w*|up or down|(go|going|goes) (up|down)|cold (snap|front|spell)|heat ?wave|warm spell)\b"#) { return trend() }
        let wantsLow = q.has(#"\b(lows?|cold\w*|chilly|cool|frigid|overnight)\b"#), wantsHigh = q.has(#"\b(highs?|hot\w*|warm\w*|heat|sweltering|scorching)\b"#)
        let isBareNow = q.period == nil && q.has(#"\b(how (cold|hot|warm|cool|chilly) is it|(what|whats) is the (current )?temperature( outside| out| like)?|is it (cold|hot|warm|chilly|freezing)|feels? like)\b"#)
        if let today = todays(wantsHigh, wantsLow) { return today }
        if q.period?.shape == .now || isBareNow { return say(judge(v.report.current.apparentTemperature, wantsLow, wantsHigh, isNight: false), rightNow, highLow(AskQuestion.day(0, v))) }
        let p = q.period ?? AskQuestion.day(0, v)
        let s = story(p)
        guard let high = s.high, let low = s.low else { return nil }
        let feels = s.hours.compactMap(\.apparentTemperature)

        if p.shape == .hour || p.shape == .hours {
            guard let first = s.hours.first, let last = s.hours.last else { return nil }
            let words = p.shape == .hour || v.temp(first.temperature) == v.temp(last.temperature) ? "About \(v.temp(first.temperature)) \(p.phrase)"
                : "\(v.temp(first.temperature)) \(p.phrase.hasPrefix("from") ? "at the start and" : "now and") \(v.temp(last.temperature)) by \(v.at(last.time))"
            // Over a few hours, the hottest moment matters for "is it too hot?", and the coldest for "too cold?".
            let extreme = p.shape == .hours && s.hours.count > 1 ? (f(last.temperature) >= 70 ? feels.max() : feels.min()) : nil
            let feel = extreme.map { "It feels like \(v.temp($0)) at its \(f(last.temperature) >= 70 ? "hottest" : "coldest")" } ?? first.apparentTemperature.flatMap { abs($0 - first.temperature) >= 1.6 ? "It feels like \(v.temp($0))" : nil }
            if p.shape == .hour, let feel, q.has(#"\b(feels? like|real ?feel|heat index|wind ?chill)\b"#) { return say(judge(first.apparentTemperature ?? first.temperature, wantsLow, wantsHigh, isNight: false), "\(feel) \(p.phrase)", "The actual temperature is \(v.temp(first.temperature))") }
            return say(judge(extreme ?? first.apparentTemperature ?? first.temperature, wantsLow, wantsHigh, isNight: false), words, feel)
        }
        if q.has(#"\bheat index\b"#), let hottest = s.hours.max(by: { ($0.apparentTemperature ?? -99) < ($1.apparentTemperature ?? -99) }), let feel = hottest.apparentTemperature {
            return say(nil, "The heat index peaks at \(v.temp(feel)) around \(v.at(hottest.time))", "The actual high is \(v.temp(high))")
        }
        if q.has(#"\bwind ?chill\b"#), let coldest = s.hours.min(by: { ($0.apparentTemperature ?? 99) < ($1.apparentTemperature ?? 99) }), let feel = coldest.apparentTemperature {
            // The weather service only gives a wind chill at 50°F or below.
            if self.f(feel) > 50 { return say(nil, "There's no wind chill when it's this warm", "It feels like \(v.temps(feels.min() ?? feel, feels.max() ?? feel)) \(p.phrase)") }
            return say(nil, "The wind chill bottoms out at \(v.temp(feel)) around \(v.at(coldest.time))", "The actual low is \(v.temp(low))")
        }
        if q.has(#"\b(feels? like|real ?feel)\b"#), !q.isYesNo, let low = feels.min(), let high = feels.max() {
            return say(nil, "It feels like \(v.temps(low, high)) \(p.phrase)", "The actual temperature is \(v.temps(s.hours.map(\.temperature).min() ?? low, s.hours.map(\.temperature).max() ?? high))")
        }
        if p.isNight, !wantsHigh || wantsLow { return say(judge(feels.min() ?? low, true, false, isNight: true), nightLow(p) ?? "The low is \(v.temp(low))") }
        if p.shape == .days {
            let days = v.dailies(p.start, p.end)
            guard let warm = days.max(by: { $0.high < $1.high }), let cold = days.min(by: { $0.low < $1.low }) else { return nil }
            if wantsLow, !wantsHigh { return say(judge(cold.high, true, false, isNight: false), "The coldest it gets \(p.phrase) is \(v.temp(cold.low)), \(v.day(cold.date))", "The warmest is \(v.temp(warm.high)) \(v.day(warm.date))") }
            return say(judge(warm.high, false, wantsHigh, isNight: false), "The warmest it gets \(p.phrase) is \(v.temp(warm.high)), \(v.day(warm.date))", "The coldest is \(v.temp(cold.low)) \(v.day(cold.date))")
        }
        let day = p.shape == .day ? v.day(p.start) : p.name
        let owner = day.prefix(1).uppercased() + day.dropFirst()
        if p.shape == .day, wantsHigh != wantsLow || !q.isYesNo {
            let peak = s.hours.max { $0.temperature < $1.temperature }, dip = s.hours.min { $0.temperature < $1.temperature }
            let isPast = v.offset(p.start) == 0 && (peak.map { v.units.temperature(high) - v.units.temperature($0.temperature) >= 2 } ?? false)
            let highText = "\(owner)'s high is \(v.temp(high))" + (isPast ? ", which has passed" : peak.map { ", around \(v.clock($0.time))" } ?? "")
            let lowText = "\(owner)'s low is \(v.temp(low))" + (dip.map { v.temp($0.temperature) == v.temp(low) ? ", around \(v.clock($0.time))" : "" } ?? "")
            if wantsHigh != wantsLow {
                let feel = wantsHigh ? feels.max().flatMap { $0 >= 32 && $0 - high >= 1.5 ? "It feels like \(v.temp($0))" : nil }
                    : feels.min().flatMap { low - $0 >= 2 ? "It feels as cold as \(v.temp($0))" : nil }
                let isLowWord = q.has(#"\blows?\b"#), isHighWord = q.has(#"\bhighs?\b"#)
                let judged = judge(wantsHigh ? feels.max() ?? high : high, wantsLow, wantsHigh, isNight: false)
                // "Is it cold Saturday?" is about the day more than about 5 AM.
                if q.isYesNo, wantsLow, !isLowWord { return say(judged, "\(owner)'s high is \(judged == .yes ? "only " : "")\(v.temp(high)), and the low is \(v.temp(low))", feel) }
                return say(judged, wantsHigh ? highText : lowText, feel, isLowWord || isHighWord ? nil : wantsHigh ? nil : "The high is \(v.temp(high))")
            }
            return say(nil, highText, lowText.replacingOccurrences(of: "\(owner)'s", with: "The"))
        }
        return say(judge(feels.isEmpty ? high : feels.reduce(0, +) / Double(feels.count), wantsLow, wantsHigh, isNight: false), "It's \(temperatures(p, s).clause) \(p.phrase)".replacingOccurrences(of: "It's with", with: "Expect"),
                   feels.min().flatMap { low - $0 >= 2 ? "It feels as cold as \(v.temp($0))" : nil })
    }

    /// "What's the high today?" after dark is about the day that's ending. The rest of the day may never reach it.
    private func todays(_ wantsHigh: Bool, _ wantsLow: Bool) -> Reply? {
        guard wantsHigh != wantsLow || q.has(#"\bhighs? and lows?\b"#), q.has(#"\b(highs?|lows?)\b"#), !q.isYesNo, !q.has(#"\b(tonight|overnight|night|this evening)\b"#), q.days.isEmpty || q.days == [0],
              q.period.map({ v.offset($0.start) == 0 && ($0.shape == .day || $0.isNight) }) ?? true, let card = v.dailies(v.now, v.start(ofDay: 1)).first else { return nil }
        let rest = v.hours(v.now, v.start(ofDay: 1))
        func line(_ isHigh: Bool) -> (text: String, isPast: Bool) {
            let value = isHigh ? card.high : card.low, word = isHigh ? "high" : "low"
            let edge = isHigh ? rest.max { $0.temperature < $1.temperature } : rest.min { $0.temperature < $1.temperature }
            guard let edge, abs(v.units.temperature(value) - v.units.temperature(edge.temperature)) < 1.5 else { return ("Today's \(word) was \(v.temp(value))", true) }
            return ("Today's \(word) is \(v.temp(value)), around \(v.clock(edge.time))", false)
        }
        guard line(wantsHigh).isPast else { return nil }
        let night = AskQuestion.part("night", 0, v), now = "It's \(v.temp(v.report.current.temperature)) now"
        return say(nil, line(wantsHigh).text, wantsHigh ? now : nil, nightLow(night))
    }

    /// Whether it counts as cold, warm, or hot.
    private func judge(_ celsius: Double, _ wantsLow: Bool, _ wantsHigh: Bool, isNight: Bool) -> Verdict? {
        let f = celsius * 1.8 + 32
        if q.has(#"\bfreezing\b"#) { return f <= 32 ? .yes : f <= 38 ? .somewhat : .no }
        if wantsLow, !wantsHigh { return isNight ? (f < 40 ? .yes : f < 52 ? .somewhat : .no) : (f < 47 ? .yes : f < 58 ? .somewhat : .no) }
        guard wantsHigh, !wantsLow else { return nil }
        if q.has(#"\bwarm"#) { return f >= 66 ? .yes : f >= 57 ? .somewhat : .no }
        return f >= 87 ? .yes : f >= 81 ? .somewhat : .no
    }

    private func highLow(_ p: AskPeriod) -> String? {
        guard p.shape == .day, let day = v.dailies(p.start, p.end).first else { return nil }
        return "Today's high is \(v.temp(day.high)) and the low is \(v.temp(day.low))"
    }

    /// A night runs to 8 AM, because the coldest hour is often just after sunrise.
    func nightLow(_ p: AskPeriod) -> String? {
        let morning = v.time(day: v.offset(p.end), hour: 9)
        guard let dip = v.hours(p.start, max(p.end, morning)).min(by: { $0.temperature < $1.temperature }) else { return nil }
        let feels = dip.apparentTemperature.flatMap { $0 <= 0 && dip.temperature - $0 >= 2.7 ? ", and it feels like \(v.temp($0))" : nil } ?? ""
        let name = p.name.prefix(1).uppercased() + p.name.dropFirst()
        return "\(name)'s low is around \(v.temp(dip.temperature)), bottoming out near \(v.clock(dip.time))\(feels)"
    }

    /// "Will it get above 60?", "when does it drop below freezing?"
    private func threshold() -> Reply? {
        let isFreeze = q.has(#"\b(freez\w*|froze\w*|frost\w*)\b"#) && !q.has(#"\bis it freezing\b"#)
        // "Drop to 20" is a temperature. "From 5 to 7" isn't.
        let number = q.number(after: #"\b(?:above|over|below|under|reach(?:es|ing)?|hit(?:s|ting)?|past|(?:get|gets|getting|drop|drops|dropping|fall|falls|falling|go|goes|going|climb|climbs|climbing|rise|rises|warm|warms|cool|cools|heat|heats|up|down|close|near) (?:up |down |back |all the way )?to|break(?:s|ing)?|top(?:s|ping)?|crack(?:s|ing)?|touch(?:es|ing)?|than|into the)\b"#).map { v.units.temperature == .fahrenheit ? ($0 - 32) / 1.8 : $0 }
        guard isFreeze || number != nil else { return nil }
        // The air reaching freezing isn't yet "will the hot tub freeze?"
        let met: Verdict = q.has(#"\bwill (my|the|our|a) (?!temp|ground|road|weather)\w+( \w+)? freeze\b"#) ? .maybe : .yes
        let isBelow = q.has(#"\b(below|under|drops?|fall|lower|down to)\b"#) || (number == nil && !q.has(#"\babove\b"#))
        let limit = number ?? 0
        let name = number == nil ? "freezing" : v.temp(limit)
        // "Over 90" leaves out 90 itself. "Hit 90" doesn't.
        let isStrict = number != nil && q.has(#"\b(above|over|past|below|under|break|top|more than|less than)\b"#)
        if q.period?.shape == .now {
            let now = v.report.current.temperature
            let later = v.hours(v.now, ahead.end).first { isBelow ? $0.temperature <= limit : $0.temperature >= limit }
            let isMet = isBelow ? now <= limit : now >= limit
            if isStrict, v.temp(now) == name { return say(nil, "It's right at \(name) now") }
            return say(isMet ? .yes : .no, "It's \(v.temp(now)) right now", isMet ? nil : later.map { "It first \(isBelow ? "drops to" : "reaches") \(name) around \(v.at($0.time))" })
        }
        let p = q.period ?? ahead
        let isFeel = q.has(#"\b(feels? like|real ?feel|heat index|wind ?chill)\b"#)
        // "Over 50 at noon?" is about that hour, however warm it gets later.
        if number != nil, !isFeel, p.shape == .hour, let at = v.hours(p.start, p.end).first?.temperature {
            let isLevel = v.temp(at) == name
            return say(isLevel && isStrict ? nil : isLevel || (isBelow ? at < limit : at > limit) ? .yes : .no, isLevel && isStrict ? "It's right on the line" : nil, "It's about \(v.temp(at)) \(p.phrase)")
        }
        // "Will it feel like over 100?", "will the wind chill be under 20?"
        if number != nil, isFeel, let most = v.hours(p.start, p.end).filter({ $0.apparentTemperature != nil }).max(by: { ($0.apparentTemperature ?? 0) * (isBelow ? -1 : 1) < ($1.apparentTemperature ?? 0) * (isBelow ? -1 : 1) }), let feel = most.apparentTemperature {
            return say((isBelow ? feel <= limit : feel >= limit) ? .yes : .no, "It feels like \(v.temp(feel)) at its \(isBelow ? "coldest" : "hottest"), around \(v.at(most.time))")
        }
        // A frost needs only 35 or 36 degrees at thermometer height.
        let isFrost = q.has(#"\bfrost"#) && number == nil
        let edge = isFrost ? 2 : limit
        func meets(_ hour: HourlyForecast) -> Bool { isBelow ? hour.temperature <= edge + 0.25 : hour.temperature >= edge - 0.25 }
        let night = p.isNight ? max(p.end, v.time(day: v.offset(p.end), hour: 9)) : p.end
        let hours = v.hours(p.start, night)
        guard let extreme = isBelow ? hours.min(by: { $0.temperature < $1.temperature }) : hours.max(by: { $0.temperature < $1.temperature }) else { return nil }
        let days = p.shape == .day || p.shape == .days ? v.dailies(p.start, p.end).filter { v.offset($0.date) > 0 } : []
        let cardHit = days.first { isBelow ? $0.low <= edge + 0.25 : $0.high >= edge - 0.25 }
        // "Does it stay above 40 all night?" needs every hour, not one.
        let staysAbove = !isBelow, isWhole = number != nil && !q.asksWhen && q.has(#"\bstay\w*\b|\b(all|whole|entire) (the )?(day|night|week|time|morning|afternoon|evening|weekend)\b"#)
        if isWhole, !hours.isEmpty, p.shape != .days || days.isEmpty {
            let worst = staysAbove ? hours.min { $0.temperature < $1.temperature } : hours.max { $0.temperature < $1.temperature }
            if let worst {
                let holds = staysAbove ? worst.temperature >= edge - 0.25 : worst.temperature <= edge + 0.25
                let isLevel = v.temp(worst.temperature) == name
                // "…or do I need to cover it?"
                if q.isChoice, let act = AskQuestion.groups(#"\bor (?:do|should|will|would) (?:i|we) (?:need to |have to |want to )?(cover|wrap|protect|bring) (it|them|that|those)\b"#, q.text) {
                    return say(nil, holds && !isLevel ? "You can leave \(act[2]) as \(act[2] == "it" || act[2] == "that" ? "it is" : "they are")" : "\(act[1].capitalized) \(act[2])\(act[1] == "bring" ? " in" : "")", "The \(staysAbove ? "coldest" : "warmest") it gets is \(v.temp(worst.temperature)), around \(v.at(worst.time))")
                }
                return say(isLevel ? nil : holds ? .yes : .no, isLevel ? "It's right on the line" : nil, "The \(staysAbove ? "coldest" : "warmest") it gets is \(v.temp(worst.temperature)), around \(v.at(worst.time))")
            }
        }
        guard let first = hours.first(where: meets) else {
            if let cardHit { return say(met, "\(v.day(cardHit.date))'s \(isBelow ? "low is \(v.temp(cardHit.low))" : "high is \(v.temp(cardHit.high))")") }
            let best = "The \(isBelow ? "coldest" : "warmest") it gets is \(v.temp(extreme.temperature)), around \(v.at(extreme.time))"
            // It never hits 100, but it feels like more.
            let feel = !isBelow && f(limit) >= 80 ? hours.max { ($0.apparentTemperature ?? -99) < ($1.apparentTemperature ?? -99) }.flatMap { hour in hour.apparentTemperature.flatMap { $0 >= limit ? "It feels like \(v.temp($0)) around \(v.at(hour.time)), though" : nil } } : nil
            let later = feel ?? (q.period == nil ? nil : v.hours(p.end, ahead.end).first(where: meets).map { "It first \(isBelow ? "drops to" : "reaches") \(name) around \(v.at($0.time))" })
            return say(.no, q.asksWhen ? q.period == nil ? "It doesn't, \(horizon)" : "It doesn't \(p.phrase)" : nil, best, later)
        }
        let verb = isBelow ? "drops to" : "reaches"
        // "Above 95" on a day that peaks at 95.
        if isStrict, !q.asksWhen, v.temp(extreme.temperature) == name {
            return say(.maybe, "It \(isBelow ? "bottoms out" : "peaks") right at \(name), around \(v.at(extreme.time))")
        }
        // Already there: say so, and how far it goes.
        let current = v.report.current.temperature, isMetNow = isBelow ? current <= edge + 0.25 : current >= edge - 0.25
        if p.start <= v.now, isMetNow, !hours.allSatisfy(meets) || first.time <= v.now.addingTimeInterval(1800) {
            return say(met, "It's already \(v.temp(v.report.current.temperature))", "The \(isBelow ? "low" : "high") is \(v.temp(extreme.temperature)), around \(v.at(extreme.time))")
        }
        // Below freezing from the start of the day asked about.
        if first.time == hours.first?.time, hours.count > 2, p.start > v.now || hours.allSatisfy(meets) {
            let all = hours.allSatisfy(meets)
            let high = hours.map(\.temperature).max() ?? 0, low = hours.map(\.temperature).min() ?? 0
            return say(met, all ? "It stays \(isBelow ? "below" : "above") \(name) \(p.phrase)" : nil, "The low is \(v.temp(low)) and the high is \(v.temp(high))")
        }
        let sameNight = extreme.time.timeIntervalSince(first.time) < 12 * 3600
        let bottom = v.temp(extreme.temperature) == name ? nil : sameNight ? "It gets to \(v.temp(extreme.temperature)) by \(v.at(extreme.time))" : "The \(isBelow ? "coldest" : "warmest") is \(v.temp(extreme.temperature)), around \(v.at(extreme.time))"
        return say(isFrost && extreme.temperature > 0 ? .maybe : met, isFrost ? "Frost is possible from around \(v.at(first.time))" : "It \(verb) \(name) around \(v.at(first.time))", bottom)
    }

    /// "Will it be in the 90s all week?", "when will it hit the mid 60s?"
    private func decade() -> Reply? {
        guard let hit = q.text.range(of: #"\b(low |mid |middle |high |upper |lower )?\d0'?s\b"#, options: .regularExpression) else { return nil }
        let words = String(q.text[hit])
        guard let base = Int(words.filter(\.isNumber)), (0...120).contains(base) else { return nil }
        let part = words.hasPrefix("low") ? 0...3 : words.hasPrefix("mid") ? 4...6 : words.hasPrefix("high") || words.hasPrefix("upper") ? 7...9 : 0...9
        let p = q.period?.shape == .now ? AskQuestion.day(0, v) : q.period ?? (q.asksWhen ? ahead : AskQuestion.day(0, v))
        let days = v.dailies(p.start, p.end)
        func holds(_ celsius: Double) -> Bool { part.contains(Int(v.units.temperature(celsius).rounded()) - base) }
        // "Does it get into the 20s this week?" In December that's about the lows.
        let isLow = p.isNight || q.has(#"\b(lows?|overnight|at night|tonight)\b"#) || (!q.has(#"\bhighs?\b"#) && !days.contains { holds($0.high) } && days.contains { holds($0.low) })
        func shown(_ day: DailyForecast) -> Int { Int(v.units.temperature(isLow ? day.low : day.high).rounded()) }
        func fits(_ day: DailyForecast) -> Bool { part.contains(shown(day) - base) }
        guard !days.isEmpty else { return nil }
        // "Still in the 90s at 8 tonight?" is about 8, not the day's high or low.
        let hours = p.isNight || p.shape == .day || p.shape == .days ? [] : v.hours(p.start, p.end)
        if !hours.isEmpty {
            let above = hours.map { Int(v.units.temperature($0.temperature).rounded()) - base }, count = above.filter(part.contains).count
            let temps = hours.map(\.temperature), feel = hours.compactMap(\.apparentTemperature).max() ?? -99
            return say(count == above.count ? .yes : count == 0 ? .no : .partly, "It's \(p.shape == .hour ? "about \(v.temp(temps[0]))" : v.temps(temps.min() ?? 0, temps.max() ?? 0)) \(p.phrase)",
                       feel - (temps.max() ?? 0) >= 1.5 ? "It feels like \(v.temp(feel))" : nil)
        }
        if p.isNight, let low = nightLow(p) { return say(v.hours(p.start, max(p.end, v.time(day: v.offset(p.end), hour: 9))).map { Int(v.units.temperature($0.temperature).rounded()) }.min().map { part.contains($0 - base) ? .yes : .no }, low) }
        let what = isLow ? "low" : "high", good = days.filter(fits)
        if q.asksWhen {
            guard let first = good.first else { return say(nil, "Not \(horizon)", "The \(what)s run from \(v.temp(days.map { isLow ? $0.low : $0.high }.min() ?? 0)) to \(v.temp(days.map { isLow ? $0.low : $0.high }.max() ?? 0))") }
            return say(nil, "\(v.day(first.date)), with a \(what) of \(v.temp(isLow ? first.low : first.high))")
        }
        func list(_ some: [DailyForecast]) -> String { Self.list(some.map { "\(v.temp(isLow ? $0.low : $0.high)) \(v.day($0.date))" }) }
        if days.count == 1 { return say(good.isEmpty ? .no : .yes, "\(v.day(days[0].date).prefix(1).uppercased() + v.day(days[0].date).dropFirst())'s \(what) is \(v.temp(isLow ? days[0].low : days[0].high))") }
        if good.count == days.count { return say(.yes, "The \(what)s stay between \(v.temp(days.map { isLow ? $0.low : $0.high }.min() ?? 0)) and \(v.temp(days.map { isLow ? $0.low : $0.high }.max() ?? 0)) \(p.phrase)") }
        let others = days.filter { !fits($0) }.map { isLow ? $0.low : $0.high }
        let range = "\(good.isEmpty ? "The" : "The other") \(what)s \(p.phrase) are \(v.temps(others.min() ?? 0, others.max() ?? 0))"
        let isAll = q.has(#"\b(all|whole|entire|every|rest of|stay\w*)\b"#)
        return say(good.isEmpty ? .no : isAll ? .no : .yes, good.isEmpty ? nil : "The \(what)s are \(list(good))", range)
    }

    /// "Temperatures drop", "highs fall". Not "this fall".
    private static let falls = #"\b(?:temp\w*|highs?|mercury)(?: \w+){0,3}? (?:drop\w*|(?<!this |next |the )fall(?:s|ing)?|dip\w*|plunge\w*|plummet\w*|go(?:es|ing)? down)\b"#
    private static let rises = #"\b(?:temp\w*|highs?|mercury)(?: \w+){0,3}? (?:ris(?:e|es|ing)|climb\w*|go(?:es|ing)? up)\b"#

    /// Where the highs are heading.
    private func trend() -> Reply? {
        if q.has(#"\bheat ?wave\b"#) { return heatWave() }
        // "Any time soon" is the days ahead, not just today.
        let p = q.has(#"\bsoon\b"#) ? nil : q.period, isFalling = q.has(Self.falls), dayOne = p.map { v.start(ofDay: v.offset($0.start)) } ?? v.now
        // "When will this cold end?" waits for warmth.
        let isEnding = q.has(Self.endWords) || q.has(#"\bhow (long|much longer)\b"#)
        let wantsCold = (isFalling || q.has(#"\b(cool\w*|cold\w*|chill\w*|freez\w*)\b"#)) != isEnding
        let isAfter = p?.isAfter == true
        // "After Monday", when the forecast ends on Monday, has nothing to go by.
        if !isAfter, q.has(#"(?<!day )\bafter (?:the )?(?:weekend|\w+day)\b(?!')"#) { return nil }
        let isBy = q.reading.isDeadline || q.has(#"\b(?:by|before|until|through|now and) (?:the |this |next |early |late |end of )*(?:week\w*|\w+day|tomorrow|then)\b"#)
        // "Does it cool off at night?", "after 5 pm tomorrow", or "when does it cool off tomorrow?" is about that night's low, not the week.
        let isWhen = q.asksWhen && !isBy && !isEnding && p?.shape == .day && dayOne > v.now
        let isEvening = !isAfter && !isBy && (isWhen || p.map { $0.shape == .hours && $0.name.hasPrefix("after ") && v.hour($0.start) >= 17 } == true
            || q.has(#"\b(at night|nights?|tonight|overnight|evenings?|after dark|(when|once|after) the sun)\b"#))
        if p?.isNight == true || isEvening, isFalling || q.has(#"\bcool\w*\b"#) {
            let night = p.flatMap { $0.isNight ? $0 : nil } ?? AskQuestion.part("night", p.map { v.offset($0.start) } ?? 0, v), day = v.offset(night.start)
            guard let high = v.dailies(day == 0 ? v.now : v.start(ofDay: day), v.start(ofDay: day + 1)).first?.high,
                  let low = v.hours(night.start, v.time(day: v.offset(night.end), hour: 9)).map(\.temperature).min() else { return nil }
            let gap = (high - low) * 1.8
            return say(gap >= 18 ? .yes : gap >= 10 ? .somewhat : .notReally, nightLow(night), "\(v.day(night.start))'s high is \(v.temp(high))")
        }
        // "When will it warm up tomorrow?"
        if isWhen, !wantsCold, let p, let peak = v.hours(p.start, p.end).max(by: { $0.temperature < $1.temperature }) {
            return say(nil, "\(v.day(p.start))'s high is \(v.temp(peak.temperature)), around \(v.clock(peak.time))")
        }
        // "Will it warm up by noon?", "will it cool off this afternoon?" Within today the hours change, not the high.
        if let p, !isEnding, p.shape != .now, v.offset(p.start) == 0, p.isNight || v.offset(p.end.addingTimeInterval(-1)) == 0 {
            let hours = v.hours(v.now, p.end), now = v.report.current.temperature
            guard let then = p.shape == .hour || p.shape == .hours ? hours.last : hours.min(by: { wantsCold ? $0.temperature < $1.temperature : $0.temperature > $1.temperature }) else { return nil }
            let gap = (then.temperature - now) * 1.8
            return say(abs(gap) >= 5 && (gap < 0) == wantsCold ? .yes : .no, "It's \(v.temp(now)) now and about \(v.temp(then.temperature)) at \(v.at(then.time))")
        }
        // "By Friday" is Friday and every day before it, against today. "After Friday" is every day since, against Friday.
        func changes(_ day: DailyForecast, from first: DailyForecast) -> Bool { wantsCold ? day.high <= first.high - 2.7 : day.high >= first.high + 2.7 }
        var days = v.dailies(isAfter ? p.map { v.start(ofDay: v.offset($0.start.addingTimeInterval(-1))) } ?? v.now : v.now, .distantFuture)
        // Colder still the day after Christmas, and milder from there: that's warming up too.
        if isAfter, days.count > 2, !days.contains(where: { changes($0, from: days[0]) }) { days.removeFirst() }
        guard let today = days.first, days.count > 1 else { return nil }
        let asked = days.dropFirst().filter { day in isAfter || p.map { day.date < ($0.isNight ? v.start(ofDay: v.offset($0.start) + 1) : $0.end) && (isBy || day.date >= dayOne) } ?? true }
        // One day of next week can't say how next week goes.
        guard asked.count > 1 || !asked.isEmpty && (p?.end ?? v.now) <= ahead.end else { return nil }
        // Turning points at least five degrees apart.
        var turns: [DailyForecast] = [today]
        for (i, day) in days.enumerated().dropFirst() {
            let next = i + 1 < days.count ? days[i + 1].high : nil
            let last = turns[turns.count - 1]
            let isPeak = day.high > last.high && (next ?? -99) <= day.high, isDip = day.high < last.high && (next ?? 99) >= day.high
            if (isPeak || isDip) && abs(day.high - last.high) >= 2.7 { turns.append(day) }
        }
        guard turns.count > 1 else { return say(.no, "Highs stay close to \(v.temp(today.high)) \(horizon)") }
        var parts: [String] = []
        for (last, day) in zip(turns, turns.dropFirst()).prefix(3) {
            parts.append("\(day.high > last.high ? (parts.isEmpty ? "rise to" : "climb to") : "drop to") \(v.temp(day.high)) \(v.day(day.date))")
        }
        let story = "Highs \(parts.count > 1 ? parts.dropLast().joined(separator: ", ") + ", then " + (parts.last ?? "") : parts[0])"
        if q.has(#"\bup or down\b"#) { return say(nil, story) }
        func step(_ day: DailyForecast) -> Double { v.units.temperature(day.high).rounded() - v.units.temperature(today.high).rounded() }
        func against(_ day: DailyForecast) -> String {
            let gap = step(day)
            return "\(v.day(day.date)) is \(abs(gap) < 2 ? "about the same as" : gap > 0 ? "warmer than" : "\(cooler(day.high)) than") \(v.day(today.date)), with a high of \(v.temp(day.high)) against \(v.temp(today.high))"
        }
        // The day the question names comes first: Friday, for "by Friday" and "on Friday".
        let named = p == nil || isAfter ? nil : dayOne > v.now ? asked.first { $0.date >= dayOne } : isBy ? asked.last : nil
        let target = named.flatMap { changes($0, from: today) ? $0 : nil } ?? asked.first { changes($0, from: today) }
        // Cooler on Wednesday, and warm again by Friday.
        if isBy, !q.asksWhen, !q.has(#"\bbefore\b"#), let named, let target, target.date != named.date {
            return say(nil, "\(against(target)), but \(v.day(named.date))'s high is \(v.temp(named.high))", story)
        }
        let lead = target.map { day in
            q.asksWhen || isEnding ? "\(isEnding ? "Until " : "")\(v.day(day.date)), with a high of \(v.temp(day.high)) against \(v.temp(today.high)) \(v.day(today.date))" : against(day)
        }
        // 95°F after 91°F is a little warmer.
        let change = named.map { wantsCold ? -step($0) : step($0) } ?? 0
        return say(target != nil ? .yes : change >= 2 ? .somewhat : .no, lead ?? named.map(against), story)
    }

    /// 80°F after 90°F is cooler, not colder.
    private func cooler(_ celsius: Double) -> String { celsius >= 14 ? "cooler" : "colder" }

    /// In the Northeast, three days in a row at 90°F or more.
    private func heatWave() -> Reply {
        let days = v.dailies(q.period?.start ?? v.now, .distantFuture)
        var run: [DailyForecast] = [], longest: [DailyForecast] = []
        for day in days {
            run = f(day.high) >= 89.5 ? run + [day] : []
            if run.count > longest.count { longest = run }
        }
        let note = alertNote(after: v.now)
        guard let first = longest.first, let last = longest.last, let peak = longest.max(by: { $0.high < $1.high }) else {
            let top = days.max { $0.high < $1.high }
            return say(.no, top.map { "The hottest day is \(v.day($0.date)), with a high of \(v.temp($0.high))" }, note)
        }
        let days90 = v.temp((90 - 32) / 1.8)
        if longest.count >= 3 { return say(.yes, "Highs stay at \(days90) or more from \(v.day(first.date)) through \(v.day(last.date)), peaking at \(v.temp(peak.high)) \(v.day(peak.date))", note) }
        let hot = longest.map { "\(v.temp($0.high)) \(v.day($0.date))" }
        let after = days.first { $0.date > last.date }.map { ", then \(v.temp($0.high)) \(v.day($0.date))" } ?? ""
        return say(.notReally, "Highs are \(Self.list(hot))\(after). A heat wave is usually three days in a row at \(days90) or more", note)
    }

    // MARK: Sun, cloud, and fog

    func sky() -> Reply? {
        if q.has(#"\b(fog\w*|mist|misty|visibility)\b"#) { return fog() }
        guard q.has(#"\b(sun|sunny|sunshine|sunglasses|clouds?|cloudy|overcast|clears?|clearing|skies|sky|stars?|stargaz\w*|moon|meteors?|eclipse|gray|grey|solar)\b"#) else { return nil }
        let isNightSky = q.has(#"\b(stars?|stargaz\w*|moon|meteors?|eclipse)\b"#)
        if isNightSky {
            let p = q.period.map { $0.isNight || $0.shape != .day ? $0 : AskQuestion.part("night", v.offset($0.start), v) } ?? AskQuestion.part("night", 0, v)
            let hours = v.hours(p.start, p.end).filter { !$0.isDay }
            guard !hours.isEmpty else { return nil }
            let sky = v.sky(hours)
            let clear = hours.filter { $0.weatherCode <= 1 }
            if clear.count >= hours.count / 2 { return say(.yes, "The sky is \(sky) \(p.phrase)") }
            if let first = clear.first, let last = clear.last, clear.count >= 2 { return say(.maybe, "It's clear only from \(v.range(first.time, last.time))") }
            return say(sky == "partly cloudy" ? .maybe : .no, "It's \(hours.contains { $0.condition.isPrecipitation } ? "wet and cloudy" : sky) \(p.phrase)")
        }
        // "Too cloudy to see anything from the Empire State Building?"
        if q.has(#"\b(empire state|observation deck|top of the rock|the (edge|summit|view)|overlook|lookout|views?|see anything|see (the )?(skyline|mountains?|city))\b"#), !q.asksWhen {
            let p = span, hours = v.hours(p.start, p.end).filter(\.isDay), far = hours.compactMap(\.visibility).min()
            let isHidden = v.sky(hours) == "foggy" || spells(in: p).contains(where: \.isLikely) || far.map { $0 < 5000 } ?? false, isGrey = v.sky(hours) == "cloudy"
            return say(nil, isHidden ? "The view could be poor" : isGrey ? "Low clouds could cut off the view" : "The view should be good", spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) } ?? "It looks dry and \(v.sky(hours)) \(p.phrase)",
                       far.flatMap { $0 < 8000 ? "Visibility is about \(v.units.visibilityString($0))" : nil })
        }
        let wantsCloud = q.has(#"\b(clouds?|cloudy|overcast|gray|grey)\b"#) && !q.has(#"\b(sun|sunny|sunshine|clear\w*)\b"#)
        if q.asksWhen || q.has(#"\b(come out|clear(s|ing)? up|break|again)\b"#) {
            let falling = underway.map { v.isEnding($0) ? "The \($0.noun) should end soon" : "The \($0.noun) should end around \(v.at($0.end))" }
            let hours = v.hours((q.period ?? ahead).start, (q.period ?? ahead).end).filter { $0.isDay }
            let sunny = runs(hours.filter { wantsCloud ? $0.weatherCode == 3 : $0.weatherCode <= 1 }).first { $0.count >= 2 }
            let mixed = wantsCloud ? nil : runs(hours.filter { $0.weatherCode == 2 }).first { $0.count >= 2 }?.first?.time
            if let mixed, let from = sunny?.first?.time, from.timeIntervalSince(mixed) > 12 * 3600 {
                return say(.yes, falling, "\(mixed <= v.now.addingTimeInterval(3600) ? "It's partly cloudy now, so there's some sun" : "There's some sun from around \(v.at(mixed))"), and it's \(v.sky(sunny ?? [])) from \(v.at(from))")
            }
            if let falling, let from = sunny?.first?.time { return say(.yes, falling, "The \(wantsCloud ? "clouds" : "sun") should be out from around \(v.at(from))") }
            guard let from = sunny?.first?.time, let to = sunny?.last?.time else {
                if let falling { return say(.partly, falling, "It stays cloudy after that \(q.period?.phrase ?? horizon)") }
                let partly = runs(hours.filter { $0.weatherCode == 2 }).first { $0.count >= 2 }?.first
                let next = q.period.flatMap { p in runs(v.hours(p.end, ahead.end).filter { $0.isDay && $0.weatherCode <= 1 }).first { $0.count >= 2 }?.first }
                return say(partly == nil ? .no : .partly, wantsCloud ? "It stays mostly clear \(q.period?.phrase ?? horizon)" : partly.map { "The best is some sun around \(v.at($0.time))" } ?? "It stays cloudy \(q.period?.phrase ?? horizon)",
                           wantsCloud ? nil : next.map { "The next sunny stretch starts around \(v.at($0.time))" })
            }
            if from <= v.now.addingTimeInterval(3600) { return say(.yes, "It's \(ForecastVoice.skyWord(v.report.current.condition, isDay: v.report.current.isDay)) now, until about \(v.at(to))") }
            return say(.yes, "\(wantsCloud ? "Clouds move in" : "The sun comes out") around \(v.at(from)) and \(wantsCloud ? "stay" : "lasts") until about \(v.at(to))")
        }
        let p = span
        if p.shape == .now { return say(nil, rightNow) }
        if p.shape == .days { return say(nil, dayLine(p)) }
        let s = story(p)
        // A few hours of sun are enough, whatever the evening does.
        if q.has(#"\bsunglasses\b"#) { return say(s.hours.filter { $0.isDay && $0.weatherCode <= 2 && !ForecastVoice.isWet($0) }.count >= 3 ? .yes : .no, dayLine(p)) }
        if q.has(#"\bsolar\b"#) {
            let sunny = s.hours.filter { $0.isDay && $0.weatherCode <= 1 }.count, light = s.hours.filter(\.isDay).count
            return say(sunny * 2 >= max(1, light) ? .yes : s.sky == "partly cloudy" ? .somewhat : .no, "It's \(s.sky) \(p.phrase)", s.wet.first.map { v.says(shown($0, p), chance: $0.chance) })
        }
        let isGrey = s.sky == "cloudy" || s.sky == "foggy" || s.wet.contains(where: \.isLikely)
        let verdict: Verdict = !isGrey && s.sky == "partly cloudy" ? .partly : isGrey == wantsCloud ? .yes : .no
        return say(verdict, dayLine(p))
    }

    /// Hours in a row.
    func runs(_ hours: [HourlyForecast]) -> [[HourlyForecast]] {
        var out: [[HourlyForecast]] = []
        for hour in hours {
            if let last = out.last?.last, hour.time.timeIntervalSince(last.time) <= 3700 { out[out.count - 1].append(hour) } else { out.append([hour]) }
        }
        return out
    }

    private func fog() -> Reply {
        let p = q.period ?? ahead
        let foggy = v.hours(p.start, p.end).filter { [45, 48].contains($0.weatherCode) || ($0.visibility ?? 99_999) < 1600 && !$0.condition.isPrecipitation }
        guard let run = runs(foggy).first, let from = run.first?.time, let to = run.last?.time else {
            // Heavy snow hides a road as well as fog does.
            let blind = v.hours(p.start, p.end).filter { ($0.visibility ?? 99_999) < 1600 && $0.condition.isPrecipitation }
            if q.has(#"\b(visibility|see)\b"#), let first = blind.first, let last = blind.last {
                return say(.yes, "\(first.condition.category == .snow ? "Snow" : "Heavy rain") cuts it \(first.time == last.time ? "around \(v.at(first.time))" : "from \(v.range(first.time, last.time))")")
            }
            return say(.no, "There's no fog in the forecast \(q.period?.phrase ?? horizon)")
        }
        return say(.yes, "Fog is likely \(from == to ? "around \(v.at(from))" : "from \(v.range(from, to))")")
    }
}
