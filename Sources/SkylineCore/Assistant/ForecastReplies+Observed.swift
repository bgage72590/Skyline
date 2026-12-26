import Foundation

/// What already happened: "how cold was it this morning?", "did it rain earlier today?", "how warm did it get?"
///
/// The forecast only looks ahead, and these used to be turned down. But the city's station has been read all day
/// for the "now" temperature, and its readings are saved for checking forecasts, so the answer is on the Mac.
/// These rules read it out and name the station. No model is asked, and nothing is fetched.
///
/// They run inside `topic()`, so the danger check and the safety rules have already had the question.
extension ForecastReplies {
    /// A stretch of time that is over, or over so far.
    struct PastSpan: Equatable {
        var start: Date
        var end: Date
        /// "this morning", "last night", "so far today", "in the last 3 hours".
        var name: String
        /// Yesterday or last night: a time in it needs no "yesterday" after it.
        var isBeforeToday = false
    }

    /// "Did it", "was it", "has it rained", "how much have we had". A bare "have" isn't one: "do we have rain today?"
    private static let pastTense = #"\b(?:did|was|were|fell|rained|snowed|froze)\b|\b(?:has|have|had)\b.*\b(?:rained|snowed|fallen|gotten|dropped|frozen|been|had|seen)\b|\bgot (?:up|down) to\b"#
    /// Anything about now or later leaves the question to the forecast.
    private static let notPast = #"\b(?:will|would|going to|gonna|supposed|expect\w*|forecast\w*|predict\w*|tomorrow|later|next|should|might|may|could|is it|are we|right now|currently)\b"#
    /// Times these readings can't reach. A day named by its date or weekday is one too.
    private static let longAgo = #"\b(?:last (?!night\b|hour\b|few hours\b|couple\b|\d)\w+|ago|ever|records?|the last time|(?:sun|mon|tues|wednes|thurs|fri|satur)day|january|february|march|april|june|july|august|september|october|november|december|\d+(?:st|nd|rd|th)|week|month|year)\b"#
    private static let wetWords = #"\b(?:rain\w*|snow\w*|precip\w*|shower\w*|drizzl\w*|sleet\w*|pour\w*|wet|dry|flurr\w*)\b"#
    private static let tempWords = #"\b(?:cold\w*|cool\w*|chill\w*|warm\w*|hot|hott\w*|heat|temp\w*|highs?|lows?|freez\w*|froze\w*|frost\w*|degrees)\b"#
    private static let windWords = #"\b(?:wind\w*|gust\w*|breez\w*)\b"#

    /// Nil when the question isn't about the weather so far, or when there are no readings to answer it from.
    func observed() -> Reply? {
        guard let seen = v.snapshot.observed, !seen.readings.isEmpty, !isGrave else { return nil }
        let raw = q.raw
        guard !q.has(#"\bwhy\b"#) else { return nil }
        if let compared = againstYesterday(seen) { return compared }
        guard AskQuestion.matches(Self.pastTense, raw), !AskQuestion.matches(Self.notPast, raw) else { return nil }
        // Thunder, hail and lightning aren't in a station's readings here.
        guard !AskQuestion.matches(#"\b(?:thunder\w*|lightning|hail\w*|tornado\w*|fog\w*|humid\w*|sun\w*|cloud\w*)\b"#, raw) else { return nil }
        let isWet = AskQuestion.matches(Self.wetWords, raw), isTemp = AskQuestion.matches(Self.tempWords, raw)
        let isWind = AskQuestion.matches(Self.windWords, raw)
        let isGeneral = AskQuestion.matches(#"\b(?:weather|conditions|like (?:out|outside))\b|\bhow was it\b"#, raw)
        guard isWet || isTemp || isWind || isGeneral else { return nil }
        guard !AskQuestion.matches(Self.longAgo, raw), q.reading.holiday == nil, let span = pastSpan() else { return nil }
        let inSpan = seen.readings.filter { $0.time >= span.start && $0.time <= span.end }
        guard !inSpan.isEmpty else {
            return final(say(nil, "I don't have readings from \(seen.source) for \(span.name), so I can't say what happened then"))
        }
        let reply: Reply? = if isWet { wetness(inSpan, span, seen) } else if isTemp { warmth(inSpan, span, seen) }
            else if isWind { windiness(inSpan, span, seen) } else { summary(inSpan, span, seen) }
        return reply.map(final)
    }

    /// Whole as it stands: nothing about this city's forecast is added to it.
    private func final(_ reply: Reply) -> Reply {
        var reply = reply
        reply.isFinal = true
        return reply
    }

    // MARK: When

    /// The time a question about the past names. Nil when it names one that hasn't happened yet.
    func pastSpan() -> PastSpan? {
        let raw = q.raw, now = v.now, hourNow = v.hour(now)
        func today(_ hour: Int) -> Date { v.time(day: 0, hour: hour) }
        func yesterday(_ hour: Int) -> Date { v.time(day: -1, hour: hour) }
        func span(_ start: Date, _ end: Date, _ name: String, before: Bool = false) -> PastSpan? {
            start < now ? PastSpan(start: start, end: min(end, now), name: name, isBeforeToday: before) : nil
        }
        if let hit = AskQuestion.groups(#"\b(?:in|over|during|for|within)? ?the (?:last|past) (?:(\d+|few|couple(?: of)?|two|three|four|five|six|twelve) )?hours?\b"#, raw) {
            let words = ["few": 3, "couple": 2, "couple of": 2, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "twelve": 12]
            let count = min(24, max(1, Int(hit[1]) ?? words[hit[1]] ?? 1))
            return span(now.addingTimeInterval(Double(-count) * 3600), now, count == 1 ? "in the last hour" : "in the last \(count) hours")
        }
        if let hit = AskQuestion.groups(#"\byesterday(?: (morning|afternoon|evening|night))?\b"#, raw) {
            switch hit[1] {
            case "morning": return span(yesterday(4), yesterday(12), "yesterday morning", before: true)
            case "afternoon": return span(yesterday(12), yesterday(18), "yesterday afternoon", before: true)
            case "evening": return span(yesterday(18), today(0), "yesterday evening", before: true)
            case "night": return span(yesterday(18), today(7), "last night", before: true)
            default: return span(yesterday(0), today(0), "yesterday", before: true)
            }
        }
        if AskQuestion.matches(#"\b(?:last night|overnight|over night|during the night|in the night)\b"#, raw) {
            return span(yesterday(18), today(7), "last night", before: true)
        }
        if AskQuestion.matches(#"\bthis morning\b"#, raw) { return hourNow >= 4 ? span(today(4), today(12), "this morning") : nil }
        if AskQuestion.matches(#"\bthis afternoon\b"#, raw) { return span(today(12), today(18), "this afternoon") }
        if AskQuestion.matches(#"\b(?:this evening|tonight)\b"#, raw) { return span(today(18), today(24), "this evening") }
        // "Earlier", "so far", "today", or no time at all: today, up to now.
        return span(today(0), now, "so far today")
    }

    /// "Around 6 AM", and the day when it isn't the one the answer is about.
    private func around(_ time: Date, _ span: PastSpan) -> String {
        "around \(v.clock(time))" + (v.offset(time) < 0 && !span.isBeforeToday ? " yesterday" : "")
    }

    /// What the readings in a span leave out, when it is a good part of it.
    private func gap(_ readings: [ObservedWeather.Reading], _ span: PastSpan) -> String? {
        guard let first = readings.first?.time, let last = readings.last?.time else { return nil }
        let late = first.timeIntervalSince(span.start) > 2 * 3600, early = span.end.timeIntervalSince(last) > 2 * 3600
        guard late || early else { return nil }
        if late && early { return "This Mac only has its readings from \(v.clock(first)) to \(v.clock(last))" }
        return late ? "This Mac only has its readings from \(v.clock(first)) on" : "This Mac only has its readings up to \(v.clock(last))"
    }

    // MARK: What

    private func warmth(_ readings: [ObservedWeather.Reading], _ span: PastSpan, _ seen: ObservedWeather) -> Reply? {
        let temps = readings.compactMap { r in r.temperatureC.map { (time: r.time, value: $0) } }
        guard let low = temps.min(by: { $0.value < $1.value }), let high = temps.max(by: { $0.value < $1.value }) else {
            return say(nil, "\(seen.source) has no temperature readings on this Mac for \(span.name)")
        }
        let raw = q.raw
        let wantsLow = AskQuestion.matches(#"\b(?:cold\w*|cool\w*|chill\w*|lows?|lowest|freez\w*|froze\w*|frost\w*|drop\w*|dip\w*|bottom\w*)\b"#, raw)
        let wantsHigh = AskQuestion.matches(#"\b(?:warm\w*|hot|hott\w*|heat|highs?|highest|peak\w*|top\w*)\b"#, raw)
        let note = gap(readings, span)
        // "Did it freeze last night?"
        if AskQuestion.matches(#"\b(?:freez\w*|froze\w*|frost\w*)\b"#, raw), q.isYesNo {
            let froze = f(low.value).rounded() <= 32
            return say(froze ? .yes : .no, froze ? "It got down to \(v.temp(low.value)) \(around(low.time, span)) at \(seen.source)"
                       : "The coldest reading at \(seen.source) \(span.name) was \(v.temp(low.value)), \(around(low.time, span))", note)
        }
        if wantsLow && !wantsHigh {
            return say(nil, "The coldest reading at \(seen.source) \(span.name) was \(v.temp(low.value)), \(around(low.time, span))", note)
        }
        if wantsHigh && !wantsLow {
            return say(nil, "The warmest reading at \(seen.source) \(span.name) was \(v.temp(high.value)), \(around(high.time, span))", note)
        }
        guard v.temp(low.value) != v.temp(high.value) else {
            return say(nil, "\(seen.source) measured \(v.temp(high.value)) \(span.name)", note)
        }
        return say(nil, "\(seen.source) measured between \(v.temp(low.value)) and \(v.temp(high.value)) \(span.name)",
                   "The coldest was \(around(low.time, span)) and the warmest \(around(high.time, span))", note)
    }

    private func wetness(_ readings: [ObservedWeather.Reading], _ span: PastSpan, _ seen: ObservedWeather) -> Reply? {
        let raw = q.raw
        let known = readings.filter { $0.wet != nil }, wet = known.filter { $0.wet == true }
        guard !known.isEmpty else {
            return say(nil, "The readings from \(seen.source) on this Mac don't say whether it rained or snowed \(span.name)")
        }
        let note = gap(known, span)
        let asksSnow = AskQuestion.matches(#"\b(?:snow\w*|flurr\w*)\b"#, raw) && !AskQuestion.matches(#"\brain\w*\b"#, raw)
        let asksDry = AskQuestion.matches(#"\bdry\b"#, raw) && !AskQuestion.matches(#"\b(?:rain\w*|snow\w*|wet)\b"#, raw)
        let asksAmount = AskQuestion.matches(#"\bhow (?:much|many)\b|\b(?:total|amounts?|inches)\b"#, raw)
        guard let first = wet.first, let last = wet.last else {
            if asksAmount { return say(nil, "None that \(seen.source) reported \(span.name)", note) }
            return say(asksDry ? .yes : .no, "\(seen.source) reported no rain or snow \(span.name)", note)
        }
        let when = first.time == last.time ? around(first.time, span) : "between about \(v.clock(first.time)) and \(v.clock(last.time))"
            + (v.offset(last.time) < 0 && !span.isBeforeToday ? " yesterday" : "")
        // The readings say that something fell, not what. The temperature at the time says which it could have been.
        let temps = wet.compactMap(\.temperatureC)
        let isCold = !temps.isEmpty && temps.allSatisfy { $0 <= 1.5 }, isWarm = !temps.isEmpty && temps.allSatisfy { $0 >= 3 }
        let kind = isCold ? "snow or ice" : isWarm ? "rain" : "rain or snow"
        if asksAmount {
            guard !asksSnow else {
                return say(nil, "\(seen.source) reported \(kind) \(when)", "Its readings on this Mac don't measure snowfall", note)
            }
            // One amount an hour: the hourly report's, which covers the hour before it.
            var byHour: [Int: Double] = [:]
            for r in readings { if let mm = r.precipMM { let hour = Int((r.time.timeIntervalSince1970 / 3600).rounded(.down)); byHour[hour] = max(byHour[hour] ?? 0, mm) } }
            let total = byHour.values.reduce(0, +)
            if byHour.isEmpty { return say(nil, "\(seen.source) reported \(kind) \(when)", "Its readings on this Mac don't include amounts", note) }
            if !v.isMeasurable(total) { return say(nil, "\(seen.source) reported \(kind) \(when), with no measurable amount in its hourly reports", note) }
            return say(nil, "About \(v.rain(total)) \(span.name), going by the hourly reports from \(seen.source)", "It fell \(when)", note)
        }
        if asksSnow {
            if isWarm, let warmest = temps.max() {
                return say(.no, "\(seen.source) reported precipitation \(when), but at \(v.temp(warmest)) that was rain", note)
            }
            return say(nil, "\(seen.source) reported precipitation \(when)\(temps.min().map { ", with the temperature as low as \(v.temp($0))" } ?? "")",
                       "Its readings on this Mac don't say whether it fell as snow", note)
        }
        return say(asksDry ? .no : .yes, "\(seen.source) reported \(kind) \(when)", note)
    }

    private func windiness(_ readings: [ObservedWeather.Reading], _ span: PastSpan, _ seen: ObservedWeather) -> Reply? {
        let winds = readings.compactMap { r in r.windKmh.map { (time: r.time, value: $0) } }
        guard let peak = winds.max(by: { $0.value < $1.value }) else {
            return say(nil, "The readings from \(seen.source) on this Mac don't include the wind for \(span.name)")
        }
        return say(nil, "The strongest steady wind \(seen.source) reported \(span.name) was \(v.speed(peak.value)), \(around(peak.time, span))", gap(readings, span))
    }

    /// "What was the weather like this morning?"
    private func summary(_ readings: [ObservedWeather.Reading], _ span: PastSpan, _ seen: ObservedWeather) -> Reply? {
        let temps = readings.compactMap(\.temperatureC)
        guard let low = temps.min(), let high = temps.max() else { return nil }
        let known = readings.filter { $0.wet != nil }, wet = known.filter { $0.wet == true }
        let fell: String? = known.isEmpty ? nil : wet.first.map { first in
            "It reported rain or snow " + (first.time == wet.last?.time ? around(first.time, span) : "between about \(v.clock(first.time)) and \(v.clock(wet.last?.time ?? first.time))")
        } ?? "It reported no rain or snow"
        let measured = v.temp(low) == v.temp(high) ? v.temp(high) : "between \(v.temp(low)) and \(v.temp(high))"
        return say(nil, "\(seen.source) measured \(measured) \(span.name)", fell, gap(readings, span))
    }

    /// "Is it warmer than yesterday?": now against this time yesterday.
    private func againstYesterday(_ seen: ObservedWeather) -> Reply? {
        let raw = q.raw
        guard AskQuestion.matches(#"\byesterday\b"#, raw), AskQuestion.matches(#"\b(?:than|compared?|vs|versus|warmer|colder|cooler|hotter)\b"#, raw),
              !AskQuestion.matches(Self.wetWords, raw), !AskQuestion.matches(Self.windWords, raw),
              !AskQuestion.matches(#"\b(?:will|would|going to|gonna|tomorrow|tonight|later|next|(?:sun|mon|tues|wednes|thurs|fri|satur)day\w*)\b"#, raw) else { return nil }
        let then = v.now.addingTimeInterval(-24 * 3600)
        let near = seen.readings.filter { $0.temperatureC != nil && abs($0.time.timeIntervalSince(then)) <= 75 * 60 }
            .min { abs($0.time.timeIntervalSince(then)) < abs($1.time.timeIntervalSince(then)) }
        guard let near, let was = near.temperatureC else { return nil }
        let nowC = v.report.current.temperature
        let change = Int(v.units.temperature(nowC).rounded() - v.units.temperature(was).rounded())
        let asksWarmer = AskQuestion.matches(#"\b(?:warmer|hotter)\b"#, raw), asksColder = AskQuestion.matches(#"\b(?:colder|cooler)\b"#, raw)
        let verdict: Verdict? = asksWarmer == asksColder ? nil : (asksWarmer ? change >= 1 : change <= -1) ? .yes : .no
        let facts = "It's \(v.temp(nowC)) now, and \(seen.source) measured \(v.temp(was)) at about this time yesterday"
        let size = change == 0 ? "about the same" : "\(abs(change))° \(change > 0 ? "warmer" : "colder")"
        return final(say(verdict, "\(facts), so it's \(size)"))
    }
}
