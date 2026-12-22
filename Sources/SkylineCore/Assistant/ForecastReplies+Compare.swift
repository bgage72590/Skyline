import Foundation

/// Two times side by side ("is it colder at 8 tonight or 8 tomorrow morning?"), and questions that count or find days
/// ("how many more days over 90?", "do we get two dry days in a row?").
extension ForecastReplies {
    // MARK: Two times

    private enum Measure { case temperature, feel, humidity, wind, rain }

    /// Compares what was asked about at the two times that were asked about, not one day's high with another's.
    func twoTimes() -> Reply? {
        let isComparing = q.has(#"\b(colder|warmer|hotter|cooler|chillier|milder|windier|breezier|gustier|calmer|muggier|stickier|wetter|rainier|drier|(more|less) (humid|windy|rain|wind|breezy|muggy)|rain (more|less|harder)|compared? (to|with))\b"#)
        let isListing = q.has(#"\b(vs|versus)\b"#) && q.has(#"\b(feels? like|temp\w*|cold|hot|warm|wind\w*|humid\w*|dew ?point|degrees)\b"#)
        guard isComparing || isListing, let (a, b, isThan) = sides(), a.start != b.start || a.end != b.end else { return nil }
        let measure: Measure = q.has(#"\b(humid\w*|muggy|muggier|stick(y|ier)|dew ?point)\b"#) ? .humidity
            : q.has(#"\b(wind(y|ier|s)?|gust\w*|breez\w*|calmer|blustery)\b"#) ? .wind
            : q.has(#"\b(wetter|rainier|drier|(more|less) rain|rain (more|less|harder))\b"#) ? .rain
            : q.has(#"\b(feels? like|real ?feel|heat index|wind ?chill)\b"#) ? .feel : .temperature
        // Two whole days, by warmth, have a rule of their own. It compares highs.
        if measure == .temperature || measure == .feel, a.shape == .day || a.shape == .days || b.shape == .day || b.shape == .days { return nil }
        guard let x = value(measure, a), let y = value(measure, b) else {
            return say(nil, "This forecast runs \(horizon), so I can't compare those two times")
        }
        // The word in the question says which end of the scale it's after.
        let wantsMore = q.has(#"\b(warmer|hotter|milder|windier|breezier|gustier|muggier|stickier|wetter|rainier|rain (more|harder)|more (humid|windy|rain|wind|breezy|muggy))\b"#)
        let wantsLess = q.has(#"\b(colder|cooler|chillier|calmer|drier|rain less|less (humid|windy|rain|wind|breezy|muggy))\b"#)
        let gap = x.number - y.number, isLevel = abs(gap) < (measure == .rain ? 0.5 : measure == .wind ? 4 : 2)
        /// "It feels like 24°F and 53°F", when that differs from the temperature.
        func feel(_ first: AskPeriod, _ second: AskPeriod) -> String? {
            guard measure == .temperature, let one = value(.feel, first), let two = value(.feel, second), let real = value(.temperature, first), let other = value(.temperature, second),
                  abs(one.number - real.number) >= 4 || abs(two.number - other.number) >= 4 else { return nil }
            return "It feels like \(one.words)\(one.words == two.words ? " both times" : " and \(two.words)")"
        }
        let bothNights = a.isNight && b.isNight
        func lead(_ words: String) -> String {
            switch measure {
            case .temperature: bothNights ? "the low is \(words)" : "it's \(words)"
            case .feel: "it feels like \(words)"
            case .humidity: "the dew point is \(words)"
            case .wind: "gusts reach \(words)"
            case .rain: words == "dry" ? "it's dry" : "expect \(words)"
            }
        }
        if isLevel { return say(isThan ? .no : nil, "It's about the same", x.words == y.words ? "\(lead(x.words)) both times" : "\(lead(x.words)) \(a.phrase), and \(y.words) \(b.phrase)", feel(a, b)) }
        if isThan || wantsMore == wantsLess {
            let isSo = wantsMore ? gap > 0 : gap < 0
            return say(isThan ? isSo ? .yes : .no : nil, "\(lead(x.words)) \(a.phrase), \(isThan ? "against" : "and") \(y.words) \(b.phrase)", feel(a, b))
        }
        let isFirst = (gap > 0) == wantsMore, won = isFirst ? a : b, lost = isFirst ? b : a
        return say(nil, won.title, "\(lead(isFirst ? x.words : y.words)) then, against \(isFirst ? y.words : x.words) \(lost.phrase)", feel(won, lost))
    }

    /// The two times on either side of "or", "vs", or "than". The last is true for "than".
    private func sides() -> (AskPeriod, AskPeriod, Bool)? {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)\b(or|vs\.?|versus|than|compared? (?:to|with))\b"#) else { return nil }
        let text = q.typed
        for hit in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(hit.range, in: text) else { continue }
            let isThan = !["or", "vs", "vs.", "versus"].contains(text[range].lowercased())
            let left = AskQuestion(String(text[..<range.lowerBound]), v.snapshot), right = AskQuestion(String(text[range.upperBound...]), v.snapshot)
            // "Colder than this when I leave at 6:15 tomorrow", "warmer tomorrow at 8 than it is now".
            if isThan, let now = AskQuestion.groups(#"^ (?:(?:it is|it's|this|that|right|how it is|what it is|today)(?: is)? ?)*(?:right )?(now|this|is|today)\b"#, right.text.replacingOccurrences(of: #"^ this (morning|afternoon|evening|week\w*)"#, with: " later", options: .regularExpression)) {
                let rest = AskQuestion(String(right.text.dropFirst(now[0].count)), v.snapshot)
                guard let period = left.period ?? rest.period else { continue }
                // Against a whole day, "today" is the whole day too.
                if period.shape == .day || period.shape == .days { return right.period.map { $0.shape == .day ? (period, $0, true) : (period, AskQuestion.day(0, v), true) } ?? (period, AskQuestion.day(0, v), true) }
                return (period, AskPeriod(shape: .now, start: v.now, end: v.now, name: "right now"), true)
            }
            // "8 AM vs 5 PM tomorrow": both are tomorrow.
            let days = (AskQuestion.namedDay(left.text, left.reading, v), AskQuestion.namedDay(right.text, right.reading, v))
            func on(_ side: AskQuestion, _ day: Int?) -> AskPeriod? {
                guard let day, side.period?.shape != .now else { return side.period }
                let name = day == 0 ? "today" : day == 1 ? "tomorrow" : ForecastClock.weekdayLong(v.start(ofDay: day), v.timeZone)
                return AskQuestion("\(side.typed) \(name)", v.snapshot).period
            }
            guard let a = on(left, days.0 == nil ? days.1 : nil), let b = on(right, days.1 == nil ? days.0 : nil) else { continue }
            return (a, b, isThan)
        }
        return nil
    }

    /// The number to compare, in the units on screen, and the words for it.
    private func value(_ measure: Measure, _ p: AskPeriod) -> (number: Double, words: String)? {
        let now = v.report.current, isNow = p.shape == .now
        // A night's low comes before breakfast.
        let hours = isNow ? [] : v.hours(p.start, p.isNight ? max(p.end, v.time(day: v.offset(p.end), hour: 9)) : p.end)
        guard isNow || !hours.isEmpty else { return nil }
        func warmth(_ current: Double, _ read: (HourlyForecast) -> Double) -> (number: Double, words: String) {
            if isNow { return (v.units.temperature(current).rounded(), v.temp(current)) }
            let all = hours.map(read), low = all.min() ?? 0, high = all.max() ?? 0
            if p.isNight { return (v.units.temperature(low).rounded(), v.temp(low)) }
            return p.shape == .hour ? (v.units.temperature(all[0]).rounded(), v.temp(all[0])) : (v.units.temperature((low + high) / 2).rounded(), v.temps(low, high))
        }
        switch measure {
        case .temperature: return warmth(now.temperature, \.temperature)
        case .feel: return warmth(now.apparentTemperature) { $0.apparentTemperature ?? $0.temperature }
        case .humidity:
            guard let dew = isNow ? now.dewPoint : hours.compactMap(\.dewPoint).max() else { return nil }
            let word = MenuSummary.comfort(dewPointC: dew).map { " (\($0.lowercased()))" } ?? ""
            return (v.units.temperature(dew).rounded(), "\(v.temp(dew))\(word)")
        case .wind:
            guard let wind = isNow ? ForecastVoice.Wind(steady: now.windSpeed, gust: max(now.windGust ?? 0, now.windSpeed), gustAt: v.now) : v.wind(p.start, p.end) else { return nil }
            return (v.units.speed(wind.gust).rounded(), v.speed(wind.gust))
        case .rain:
            guard !isNow, let wet = spells(in: p).max(by: { strength($0) < strength($1) }) else { return (0, "dry") }
            return (wet.isSized ? max(1, wet.rainMM + wet.snowCM) : max(1, Double(wet.chance) / 10), "\(wet.noun) (\(wet.chance)%)\(v.amount(shown(wet, p)).map { ", \($0)" } ?? "")")
        }
    }

    // MARK: The weekend against the weekdays

    /// "Is the weekend wetter than the weekdays?", "will the weekdays be warmer than the weekend?" From the day cards.
    func weekendAgainstWeekdays() -> Reply? {
        guard q.has(#"\bweekend\b"#) else {
            // "Is Monday better than the other weekdays?" But two named days, or today against tomorrow, have rules of their own.
            return q.days.count < 2 && !q.has(#"\b(today|tomorrow|yesterday|warmer|colder|hotter|cooler)\b"#) ? say(nil, "I can't compare those from this forecast") : nil
        }
        let span = QuestionSketchParser.weekendSpan(now: v.now, timeZone: v.timeZone)
        let weekend = v.report.daily.filter { (span.offset..<span.offset + span.count).contains(v.offset($0.date)) }
        // Sunday is 1 and Saturday is 7.
        let weekdays = v.report.daily.filter { (0..<7).contains(v.offset($0.date)) && (2...6).contains(v.calendar.component(.weekday, from: $0.date)) }
        let isRain = q.has(#"\bwetter\b"#)
        if !weekend.isEmpty, !weekdays.isEmpty, !isRain {
            if q.has(#"\b(warmer|hotter|milder|colder|cooler)\b"#) { return warmerSide(weekend, weekdays) }
            if q.has(#"\b(nicer|better)\b"#) { return nicerSide(weekend, weekdays) }
        }
        guard let rain = wetterSide(weekend, weekdays) else { return say(nil, "I can't compare the weekend and the weekdays from this forecast") }
        guard isRain, !asksWhichSide else { return say(nil, rain.lead, rain.detail) }
        let isSo = rain.isWeekend == !asksWeekdays
        return Reply(text: "\(isSo ? "Yes" : "No"). \(rain.lead). \(rain.detail).", yes: isSo)
    }

    /// "Will the weekdays be wetter than the weekend?" is about the weekdays.
    private var asksWeekdays: Bool { q.has(#"\b(than|compared (to|with)) (\w+ ){0,3}weekend\b"#) }
    /// "Which is wetter, the weekend or the weekdays?" has no yes or no.
    private var asksWhichSide: Bool { q.has(#"\bwhich\b|\bor (\w+ ){0,2}(weekend|weekdays?)\b"#) }

    /// Which side is wetter, by its highest chance of rain. `isWeekend` is nil when neither is.
    private func wetterSide(_ weekend: [DailyForecast], _ weekdays: [DailyForecast]) -> (isWeekend: Bool?, lead: String, detail: String)? {
        func wettest(_ days: [DailyForecast]) -> (day: DailyForecast, chance: Double)? { days.compactMap { day in day.precipitationProbability.map { (day, $0) } }.max { $0.1 < $1.1 } }
        guard let off = wettest(weekend), let on = wettest(weekdays) else { return nil }
        func about(_ chance: Double) -> String { "about \(Int(chance.rounded()))%" }
        let top = off.chance > on.chance ? off : on, isEven = abs(off.chance - on.chance) <= 1
        if top.chance < Double(ForecastVoice.possible) {
            return (nil, "The weekend and the weekdays both look dry", "The highest rain chance is \(about(top.chance))\(isEven ? "" : ", on \(ForecastClock.weekdayLong(top.day.date, v.timeZone))")")
        }
        if isEven { return (nil, "The weekend and the weekdays look about the same", "The rain chance reaches \(about(top.chance)) on both") }
        return off.chance > on.chance ? (true, "The weekend is wetter than the weekdays", "The weekend's rain chance reaches \(about(off.chance)), and the weekdays peak at \(about(on.chance))")
            : (false, "The weekdays are wetter than the weekend", "\(ForecastClock.weekdayLong(on.day.date, v.timeZone))'s rain chance is \(about(on.chance)), and the weekend's highest is \(about(off.chance))")
    }

    private func averageHigh(_ days: [DailyForecast]) -> Double { days.map(\.high).reduce(0, +) / Double(days.count) }

    private func warmerSide(_ weekend: [DailyForecast], _ weekdays: [DailyForecast]) -> Reply {
        let off = averageHigh(weekend), on = averageHigh(weekdays), gap = v.units.temperature(off).rounded() - v.units.temperature(on).rounded()
        let wantsWarm = q.has(#"\b(warmer|hotter|milder)\b"#), isWeekdays = asksWhichSide ? (gap < 0) == wantsWarm : asksWeekdays
        let mine = isWeekdays ? on : off, other = isWeekdays ? off : on, isWarmer = isWeekdays ? gap < 0 : gap > 0
        let word = abs(gap) < 2 ? "about the same as" : isWarmer ? (q.has(#"\bhotter\b"#) ? "hotter than" : "warmer than") : "\(cooler(mine)) than"
        return say(asksWhichSide ? nil : abs(gap) >= 2 && isWarmer == wantsWarm ? .yes : .no,
                   "\(isWeekdays ? "The weekdays are \(word) the weekend" : "The weekend is \(word) the weekdays"), with an average high of \(v.temp(mine)) \(v.temp(mine) == v.temp(other) ? "on both" : "against \(v.temp(other))")")
    }

    /// By the same score as "which is nicer, Saturday or Sunday?", averaged over each side.
    private func nicerSide(_ weekend: [DailyForecast], _ weekdays: [DailyForecast]) -> Reply {
        func score(_ days: [DailyForecast]) -> Double { days.map { discomfort(v.offset($0.date)) }.reduce(0, +) / Double(days.count) }
        func sky(_ days: [DailyForecast]) -> String { v.sky(days.flatMap { v.hours($0.date, $0.date.addingTimeInterval(86_400)) }) }
        let gap = score(weekdays) - score(weekend), isEven = abs(gap) < 0.6, isWeekdays = isEven ? asksWeekdays : gap < 0
        let word = isEven ? "about the same as" : "nicer than", (mine, other) = isWeekdays ? (weekdays, weekend) : (weekend, weekdays)
        func dry(_ days: [DailyForecast]) -> Int { days.filter { topChance(AskQuestion.day(v.offset($0.date), v)) < ForecastVoice.possible }.count }
        let off = dry(weekend), on = dry(weekdays), isDry = off + on == weekend.count + weekdays.count
        let gale = (weekend + weekdays).compactMap { day in v.wind(day.date, day.date.addingTimeInterval(86_400)).map { (day, $0.gust) } }.max { $0.1 < $1.1 }.flatMap { $0.1 >= 48 ? $0 : nil }
        return say(asksWhichSide ? nil : !isEven && isWeekdays == asksWeekdays ? .yes : .no,
                   "\(isWeekdays ? "The weekdays look \(word) the weekend" : "The weekend looks \(word) the weekdays"): \(sky(mine)) with an average high of \(v.temp(averageHigh(mine))), against \(sky(other)) and \(v.temp(averageHigh(other)))",
                   isDry ? "Every day looks dry\(gale.map { ", but gusts reach \(v.speed($0.1)) \(ForecastClock.weekdayLong($0.0.date, v.timeZone))" } ?? "")"
                       : "It looks dry on \(off) of \(weekend.count) weekend days and \(on) of \(weekdays.count) weekdays")
    }

    // MARK: Counting and finding days

    /// "How many more days over 90?", "does it get above 40 any afternoon this week?", "will we see any sun at all?"
    func countedDays() -> Reply? {
        let isCount = q.has(#"\bhow many (\w+ ){0,4}(days?|nights?|afternoons?|mornings?)\b"#)
        let row = AskQuestion.groups(#"\b(two|three|four|five|six|2|3|4|5|6|a couple|a few|couple)(?: of)?(?: \w+){0,2} (?:days|nights) (?:in a row|straight|back to back)\b|\b(back[- ]to[- ]back|consecutive)( \w+)? days\b"#, q.text)
        let isNone = q.has(#"\bno (\w+ )?days\b|\bnot (a|one|any) (\w+ ){0,2}days?\b"#), isAny = isNone || q.has(#"\b(any|which|what|one|a single) (\w+ ){0,2}?(days?|nights?|afternoons?|mornings?|evenings?)\b"#), isWhich = q.has(#"\b(which|what) (\w+ ){0,2}?(days|nights|afternoons|mornings|evenings)\b"#)
        let isAnySun = q.has(#"\b(any|some|see|get|the) (more |real |actual |bit of |little )?(sun|sunshine|blue sk(y|ies))\b"#) && (q.period.map { $0.shape == .days } ?? q.has(#"\b(ever|at all|soon)\b"#)) && !q.asksWhen
        // "The least humid day" picks one, and "any rain Thursday night?" is about that night.
        let isPicking = asksForExtreme || q.has(#"\b(least|most|best|worst|\w+iest|coldest|warmest|hottest)\b"#), isOneDay = q.period.map { $0.shape != .days } ?? false && q.has(#"\b(today|tonight|tomorrow|(sun|mon|tues|wednes|thurs|fri|satur)day)\b"#)
        guard isCount || row != nil || isAny || isAnySun, !isPicking, !isOneDay, !namesActivity else { return nil }
        let p = q.period.flatMap { $0.shape == .days ? $0 : nil } ?? ahead, days = v.dailies(p.start, p.end), when = p.isNamed ? p.phrase : horizon
        guard days.count > 1, let test = isAnySun ? sunny : trait else { return nil }
        let hits = days.filter(test.fits)
        // "Two dry days in a row."
        if let row {
            let want = ["two": 2, "2": 2, "three": 3, "3": 3, "a few": 3, "four": 4, "4": 4, "five": 5, "5": 5, "six": 6, "6": 6][row[1]] ?? 2
            var runs: [[DailyForecast]] = []
            for day in hits {
                if let last = runs.last?.last, v.offset(day.date) == v.offset(last.date) + 1 { runs[runs.count - 1].append(day) } else { runs.append([day]) }
            }
            func names(_ run: [DailyForecast]) -> String { run.count < 3 ? Self.list(run.map(test.day)) : "\(test.day(run[0])) through \(test.day(run[run.count - 1]))" }
            if let run = runs.first(where: { $0.count >= want }) { return say(.yes, "\(names(run)) \(test.are)") }
            guard let best = runs.max(by: { $0.count < $1.count }) else { return say(.no, "None \(test.are) \(when)", test.none(days)) }
            return say(.no, "The most in a row is \(best.count == 1 ? "one, \(names(best))" : "\(best.count), \(names(best))")")
        }
        guard !hits.isEmpty else { return say(isCount || isWhich ? nil : .no, isCount || isWhich ? "None" : nil, test.none(days)) }
        let words = ["", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"], count = hits.count < words.count ? words[hits.count] : "\(hits.count)"
        // "Is there not a single dry day?" A bare yes or no could mean either.
        if isNone, q.isYesNo { return say(nil, "\(hits.count == 1 ? "There's one" : "There are \(count.lowercased())"): \(Self.list(hits.map(test.day)))") }
        if hits.count == days.count { return say(isCount || isWhich ? nil : .yes, isCount ? "All \(count.lowercased()) \(when)" : "Every day \(when)", test.all(days)) }
        let list = Self.list(hits.map { "\(test.day($0))\(test.detail($0).map { " (\($0))" } ?? "")" })
        return say(isCount || isWhich ? nil : .yes, isCount ? "\(count): \(list)" : list)
    }

    /// One thing a day can be: how to tell, how to say it, and what to add when no day is, or every day.
    private struct Trait {
        /// "look dry", "are over 90°F"
        var are: String
        var fits: (DailyForecast) -> Bool
        var detail: (DailyForecast) -> String? = { _ in nil }
        var day: (DailyForecast) -> String
        var none: ([DailyForecast]) -> String?
        var all: ([DailyForecast]) -> String? = { _ in nil }
    }

    private func dayName(_ day: DailyForecast) -> String { v.day(day.date) }

    private var trait: Trait? {
        let number = #"(-?\d{1,3}|freezing)\b(?! (?:percent|mph|miles|inch\w*|people|days|minutes))"#
        let over = AskQuestion.groups(#"\b(above|over|past|more than|(?:hotter|warmer|higher) than|at least|hits?|reach(?:es)?|breaks?|tops?|get(?:s)? to|of) "# + number, q.text)
            ?? AskQuestion.groups(#"\b()(-?\d{1,3}) ?(?:\+|plus\b|(?:degrees )?(?:or|and) (?:more|above|higher|hotter|warmer|over|up)\b)"#, q.text) ?? AskQuestion.groups(#"\b()(\d0)'?s\b"#, q.text)
        let under = AskQuestion.groups(#"\b(below|under|less than|(?:colder|cooler|lower) than|down to) "# + number, q.text)
        if let hit = under ?? over, let limit = hit[2] == "freezing" ? 0 : Double(hit[2]).map({ v.units.temperature == .celsius ? $0 : ($0 - 32) / 1.8 }) {
            // "Under 32 the whole day", "never gets above 40".
            let isWhole = q.has(#"\b(whole|all|entire) day\b|\bday long\b|\bstay\w*\b|\bhighs?\b"#), isNever = q.has(#"\b(never|not|no)\b.*\b(above|over|past|reach\w*|hits?|break\w*|gets? to)\b"#)
            let isNightly = q.has(#"\b(nights?|overnight)\b"#), isUnder = under != nil || isNever
            // "Below 25" in winter is about the low, "under 80" in summer about the high.
            let usesLow = isNightly || (isUnder && !isWhole && !isNever && (f(limit) <= 40 || q.has(#"\b(drops?|dips?|falls?|lows?|mornings?|down to)\b"#)))
            func degrees(_ day: DailyForecast) -> Double {
                guard isNightly else { return usesLow ? day.low : day.high }
                let offset = v.offset(day.date)
                return v.hours(v.time(day: offset, hour: 18), v.time(day: offset + 1, hour: 9)).map(\.temperature).min() ?? day.low
            }
            func shown(_ day: DailyForecast) -> Double { v.units.temperature(degrees(day)).rounded() }
            func name(_ day: DailyForecast) -> String { !isNightly ? dayName(day) : v.offset(day.date) == 0 ? "tonight" : "\(dayName(day).replacingOccurrences(of: " Day", with: "")) night" }
            let edge = v.units.temperature(limit).rounded()
            let isStrict = ["above", "over", "past", "more than", "hotter than", "warmer than", "higher than", "below", "under", "less than", "colder than", "cooler than", "lower than"].contains(hit[1])
            return Trait(are: "are \(isUnder ? "under" : isStrict ? "over" : "at or over") \(v.temp(limit))",
                         fits: { isUnder ? (isStrict || isNever ? shown($0) < edge : shown($0) <= edge) : isStrict ? shown($0) > edge : shown($0) >= edge },
                         detail: { v.temp(degrees($0)) }, day: name, none: { days in
                             guard let day = isUnder ? days.min(by: { shown($0) < shown($1) }) : days.max(by: { shown($0) < shown($1) }) else { return nil }
                             let what = usesLow ? "low" : "high"
                             return isUnder && !usesLow ? "The coolest day is \(name(day)), with a high of \(v.temp(degrees(day)))" : "The \(isUnder ? "lowest" : "highest") \(what) is \(v.temp(degrees(day))), \(name(day))"
                         }, all: { days in "The \(usesLow ? "lows" : "highs") run from \(v.temps(days.map(degrees).min() ?? 0, days.map(degrees).max() ?? 0))".replacingOccurrences(of: "run from around", with: "stay around") })
        }
        if q.has(#"\b(dry|rain ?free|(without|no|not) (any )?(rain\w*|snow\w*|precip\w*))\b"#) {
            func chance(_ day: DailyForecast) -> Int { topChance(AskQuestion.day(v.offset(day.date), v)) }
            return Trait(are: "look dry", fits: { chance($0) < ForecastVoice.possible }, day: dayName,
                         none: { days in days.min { chance($0) < chance($1) }.map { "\(dayName($0)) has the lowest chance of rain, \(chance($0))%" } })
        }
        if q.has(#"\b(nice|good|decent|pleasant|beautiful|gorgeous|lovely)\b"#) { return pleasant }
        if q.has(#"\b(sun|sunny|sunshine|clear|blue sk(y|ies))\b"#) { return sunny }
        if q.has(#"\b(windy|gusty|blustery|windier)\b"#) {
            func wind(_ day: DailyForecast) -> ForecastVoice.Wind? { v.wind(day.date, day.date.addingTimeInterval(86_400)) }
            return Trait(are: "look windy", fits: { (wind($0)?.gust ?? 0) >= 48 }, detail: { wind($0).map(v.windWords) }, day: dayName,
                         none: { days in days.max { (wind($0)?.gust ?? 0) < (wind($1)?.gust ?? 0) }.flatMap { day in wind(day).map { "The windiest is \(dayName(day)), with \(v.windWords($0))" } } })
        }
        if q.has(#"\b(humid|muggy|sticky|comfortable|swampy)\b"#) {
            let wantsDry = q.has(#"\b(comfortable|less|not)\b"#)
            func dew(_ day: DailyForecast) -> Double? { v.hours(day.date, day.date.addingTimeInterval(86_400)).compactMap(\.dewPoint).max() }
            return Trait(are: wantsDry ? "look comfortable" : "look humid", fits: { day in dew(day).map { wantsDry ? $0 < 16 : $0 >= 18.3 } ?? false }, detail: { dew($0).map { "dew point \(v.temp($0))" } }, day: dayName,
                         none: { days in days.filter { dew($0) != nil }.max { (dew($0) ?? 0) * (wantsDry ? -1 : 1) < (dew($1) ?? 0) * (wantsDry ? -1 : 1) }.flatMap { day in dew(day).map { "The \(wantsDry ? "lowest" : "highest") dew point is \(v.temp($0)), \(dayName(day))" } } })
        }
        return nil
    }

    /// Dry, not windy, some sun, and neither cold nor sweltering. "Is Saturday nice?" draws the same lines.
    private var pleasant: Trait {
        func sky(_ day: DailyForecast) -> String { story(AskQuestion.day(v.offset(day.date), v)).sky }
        func chance(_ day: DailyForecast) -> Int { topChance(AskQuestion.day(v.offset(day.date), v)) }
        func feel(_ day: DailyForecast) -> Double {
            let feels = v.hours(day.date, day.date.addingTimeInterval(86_400)).filter(\.isDay).map { $0.apparentTemperature ?? $0.temperature }.sorted()
            return f(feels.isEmpty ? day.high : feels[feels.count * 2 / 3])
        }
        func about(_ day: DailyForecast) -> String { "\(sky(day)), \(v.temp(day.high))" }
        func isBright(_ day: DailyForecast) -> Bool {
            chance(day) < ForecastVoice.possible && ["sunny", "mostly sunny", "partly cloudy", "clear", "mostly clear"].contains(sky(day)) && (v.wind(day.date, day.date.addingTimeInterval(86_400))?.gust ?? 0) < 56
        }
        return Trait(are: "look nice", fits: { isBright($0) && (45...93).contains(feel($0)) }, detail: about, day: dayName, none: { days in
            let close = days.filter(isBright)
            guard let first = close.first else {
                return days.min { chance($0) < chance($1) }.map { "The best of them is \(dayName($0)): \(chance($0) < ForecastVoice.possible ? "dry, " : "\(chance($0))% chance of rain, ")\(about($0))" }
            }
            return "\(Self.list(close.map { "\(dayName($0)) (\(about($0)))" })) come\(close.count == 1 ? "s" : "") closest, but \(close.count == 1 ? "it's" : "they're") \(feel(first) < 45 ? "cold" : "hot")"
        })
    }

    private var sunny: Trait {
        func sky(_ day: DailyForecast) -> String { story(AskQuestion.day(v.offset(day.date), v)).sky }
        // "Some sun" is easier to come by than "a sunny day".
        let words = ["sunny", "mostly sunny", "clear", "mostly clear"] + (q.has(#"\bsunny\b"#) && !q.has(#"\bany sun\b"#) ? [] : ["partly cloudy"])
        return Trait(are: "look sunny", fits: { words.contains(sky($0)) }, detail: { sky($0) }, day: dayName,
                     none: { days in days.first { sky($0) == "partly cloudy" }.map { "The most sun is \(dayName($0)), which is partly cloudy" } ?? "It looks cloudy \(q.period.map { $0.isNamed ? $0.phrase : horizon } ?? horizon)" })
    }
}
