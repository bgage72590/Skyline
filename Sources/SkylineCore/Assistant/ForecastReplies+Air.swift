import Foundation

/// The air and the sky's light: UV, air quality, humidity, and the moon.
extension ForecastReplies {
    // MARK: Sun strength

    /// The World Health Organization's bands. Sunscreen is advised from 3 up.
    private static func uvWord(_ index: Double) -> String {
        switch Int(index.rounded()) {
        case ..<3: "low"
        case 3...5: "moderate"
        case 6...7: "high"
        case 8...10: "very high"
        default: "extreme"
        }
    }

    /// Later in the day the sun is stronger.
    private func uvPeak(_ hours: [HourlyForecast], over index: Double) -> String? {
        guard let peak = hours.max(by: { ($0.uvIndex ?? 0) < ($1.uvIndex ?? 0) }), let top = peak.uvIndex, top >= index else { return nil }
        let strong = hours.filter { ($0.uvIndex ?? 0) >= 2.5 }
        return "It reaches \(Int(top.rounded())) (\(Self.uvWord(top))) around \(v.at(peak.time))" + (strong.count > 1 ? ", and it's 3 or more from \(v.range(strong[0].time, strong[strong.count - 1].time))" : "")
    }

    func sunStrength() -> Reply? {
        guard q.has(#"\b(uv|ultraviolet|sunscreen|sunblock|sunburn\w*|spf|get burn(ed|t)|sensitive to (the )?sun\w*|sun[- ]?sensitiv\w*|photosensitiv\w*|out of the sun|avoid the sun|sun exposure|burn easily|fair skin(ned)?|too much sun|strong sun|burns? (in|after|within|so|really|fast|quick\w*)|how (strong|bad|intense) (is|will) the sun)\b|\bhow long\b.*\b(in|out in) the sun\b"#) else { return nil }
        var p = q.period ?? (q.asksWhen ? ahead : AskQuestion.day(0, v))
        // After dark the next sun is tomorrow's.
        let isDark = !v.report.current.isDay && !q.asksWhen && v.offset(p.start) == 0 && p.shape != .days && !v.hours(p.start, p.end).contains { $0.isDay && v.offset($0.time) == 0 }
        if isDark, !v.hours(v.start(ofDay: 1), v.start(ofDay: 2)).isEmpty { p = AskQuestion.day(v.hour(v.now) < 5 ? 0 : 1, v) }
        let hours = v.hours(p.start, p.end).filter { $0.uvIndex != nil }
        func index(_ hour: HourlyForecast) -> Double { hour.uvIndex ?? 0 }
        // "What SPF do I need?" The dermatologists' own answer: 30 or higher, every two hours.
        if q.has(#"\bspf\b|\b(how often|reapply\w*|re-apply)\b|\bhow long\b.*\bin the sun\b"#), let peak = hours.max(by: { index($0) < index($1) }), index(peak) >= 2.5 {
            let isLong = q.has(#"\bhow long\b"#)
            return say(nil, isLong ? "Not long without sunscreen" : "SPF 30 or higher, put on again about every 2 hours and after a swim or a sweat",
                       "The UV index reaches \(Int(index(peak).rounded())) \(p.phrase) (\(Self.uvWord(index(peak))))\(index(peak) >= 7.5 ? ", and bare skin burns quickly in that" : "")",
                       isLong ? "With SPF 30 or higher, put it on again about every 2 hours, and take shade between 10 AM and 4 PM" : nil)
        }
        // "Will the UV be over 5?"
        if q.isYesNo, q.has(#"\b(uv|ultraviolet)\b"#), let limit = q.limit(""), let top = (p.shape == .now ? v.report.current.uvIndex : hours.map(index).max() ?? v.dailies(p.start, p.end).compactMap(\.uvIndexMax).max())?.rounded() {
            let holds = limit.holds(top)
            return say(holds ? .yes : .no, "The UV index \(p.shape == .now || p.shape == .hour ? "is" : holds == limit.isBelow ? "only reaches" : "reaches") \(Int(top)) \(p.phrase) (\(Self.uvWord(top)))")
        }
        let isNow = !isDark && (q.period?.shape == .now || (q.period == nil && !q.asksWhen && !q.isYesNo && v.report.current.isDay))
        let strong = runs(hours.filter { index($0) >= 2.5 }).first
        let lasts = strong.flatMap { run in run.last.map { last in run[0].time <= v.now.addingTimeInterval(3600) ? "It stays at 3 or more until \(v.at(last.time))" : "It's 3 or more from \(v.range(run[0].time, last.time))" } }
        // "Sunscreen seems pointless today."
        if q.asksToSkip, !q.isYesNo, let peak = hours.max(by: { index($0) < index($1) }), index(peak) >= 2.5 { return say(nil, "Wear it. The UV index reaches \(Int(index(peak).rounded())) \(p.phrase) (\(Self.uvWord(index(peak))))", lasts) }
        if isNow, let now = v.report.current.uvIndex { return say(nil, "The UV index is \(Int(now.rounded())) right now (\(Self.uvWord(now)))", now >= 2.5 ? lasts : uvPeak(hours, over: now + 1.5)) }
        guard let peak = hours.max(by: { index($0) < index($1) }) else {
            guard let day = v.dailies(p.start, p.end).filter({ $0.uvIndexMax != nil }).max(by: { ($0.uvIndexMax ?? 0) < ($1.uvIndexMax ?? 0) }), let top = day.uvIndexMax else {
                return say(nil, "I can't say, because UV isn't in this forecast")
            }
            return say(top >= 2.5 ? .yes : .no, "The UV index peaks at \(Int(top.rounded())) \(AskQuestion.day(v.offset(day.date), v).phrase) (\(Self.uvWord(top)))")
        }
        let top = "\(Int(index(peak).rounded()))"
        if q.asksWhen {
            guard let run = strong, let last = run.last else { return say(.no, "It doesn't get strong enough \(q.period?.phrase ?? horizon)", "The UV index peaks at \(top)") }
            let most = run.map(index).max() ?? 0
            if q.has(#"\b(low|lowest|below|weak\w*|drop\w*|safe\w*|over|go(es)? down)\b"#) { return say(nil, "After \(v.at(last.time))", "The UV index stays at 3 or more until then, peaking at \(Int(most.rounded())) (\(Self.uvWord(most)))") }
            return say(nil, run[0].time <= v.now ? "Now, until \(v.at(last.time))" : v.range(run[0].time, last.time), "The UV index peaks at \(Int(most.rounded())) (\(Self.uvWord(most)))")
        }
        if p.shape == .hour { return say(index(peak) >= 2.5 ? .yes : .no, "The UV index is \(top) \(p.phrase) (\(Self.uvWord(index(peak))))",
                                               index(peak) >= 7.5 && AskQuestion.matches(#"\b(burn\w*|skin|kids?|baby|toddler|\d+ (yr|year)s?[- ]old)\b"#, q.message) ? "Bare skin burns quickly in that, so use shade, a hat, and SPF 30 or higher" : nil) }
        // "Can I skip sunscreen?" is the opposite question.
        let isSkipping = q.asksToSkip || q.asksFine
        if index(peak) < 2.5 { return say(isSkipping ? .yes : .no, "The UV index \(q.isYesNo ? "only " : "")reaches \(top) \(p.phrase), which is low") }
        return say(isSkipping ? .no : .yes, "The UV index reaches \(top) \(p.phrase) (\(Self.uvWord(index(peak))))", p.shape == .days ? nil : lasts)
    }

    // MARK: Air quality

    /// The worst air quality index in a stretch, from the hours when the forecast has them.
    func worstAir(_ p: AskPeriod) -> Int? {
        guard let air = v.report.airQuality else { return nil }
        let hours = air.hourly.filter { $0.time >= max(p.start, v.now.addingTimeInterval(-3599)) && $0.time < p.end }.map { Int($0.value.rounded()) }
        return hours.max() ?? (p.start <= v.now.addingTimeInterval(3 * 3600) ? air.usAQI : nil)
    }

    /// "Is the air going to stay this dry?", "when will the static stop?" Cold air holds little water, and heating it indoors
    /// dries it further: with a dew point under 35°F, a heated room falls below about 30% humidity.
    func dryAir() -> Reply? {
        // "Is my hair going to frizz?" is about the damp, not the walk.
        if q.has(#"\bfrizz\w*\b"#) {
            let p = span, wet = spells(in: p).first
            guard let dampest = v.hours(p.start, p.end).compactMap(\.dewPoint).max() ?? v.report.current.dewPoint else { return nil }
            let comfort = MenuSummary.comfort(dewPointC: dampest).map { ", which feels \($0.lowercased())" } ?? ""
            return say(f(dampest) >= 65 || wet?.isLikely == true ? .yes : f(dampest) >= 60 || wet != nil ? .maybe : .unlikely, "The dew point gets to \(v.temp(dampest)) \(p.phrase)\(comfort)", wet.map { v.says(shown($0, p), chance: $0.chance) } ?? looks("dry", p))
        }
        guard q.has(#"\b(static|humidifier|dry air|air (\w+ ){0,5}dry(er)?|how dry is (the air|it))\b"#), !q.has(#"\b(laundry|clothes|sheets|air ?dry|fryer)\b"#) else { return nil }
        let p = q.period ?? ahead
        let hours = v.hours(p.start, p.end).filter { $0.dewPoint != nil }
        func dew(_ hour: HourlyForecast) -> Double { hour.dewPoint ?? 0 }
        guard let first = hours.first, let driest = hours.min(by: { dew($0) < dew($1) }) else { return say(nil, "Humidity isn't in this forecast") }
        func isDry(_ hour: HourlyForecast) -> Bool { f(dew(hour)) < 35 }
        /// The first of six hours in a row that are all dry, or all not.
        func turn(_ dry: Bool, from: Int) -> Int? { hours.indices.dropFirst(from).first { i in i + 6 <= hours.count && hours[i..<(i + 6)].allSatisfy { isDry($0) == dry } } }
        let low = "The driest is around \(v.at(driest.time)), when the dew point falls to \(v.temp(dew(driest)))"
        guard isDry(first) else {
            guard let dries = turn(true, from: 0) else { return say(.no, "The air isn't especially dry \(q.period?.phrase ?? horizon)", "The dew point stays at \(v.temp(dew(driest))) or higher") }
            return say(.partly, "The air turns dry around \(v.at(hours[dries].time))", low)
        }
        guard let damp = turn(false, from: 0) else { return say(.yes, "It stays dry \(q.period?.phrase ?? horizon)", low) }
        return say(.no, "It gets more humid around \(v.at(hours[damp].time))" + (turn(true, from: damp).map { ", then dries out again around \(v.at(hours[$0].time))" } ?? ""), low)
    }

    func airQuality() -> Reply? {
        guard q.has(#"\b(air quality|aqi|(is|are) the air (quality|today|tonight|tomorrow|outside|out there|ok|okay|good|bad|clean|safe|unhealthy|dirty)|(clean|bad|dirty|unhealthy) air|the air (is )?(ok|okay|bad|unhealthy|dirty|safe|clean)|smog\w*|smoky|smoke|haz(e|y)|breathe|pollution)\b|\bthe air $"#), !q.has(#"\bpollen\b|\ballerg\w*|\bsmoke (a|the|some)\b|\bin the air\b"#) else { return nil }
        guard let air = v.report.airQuality else { return say(nil, "Air quality isn't in this forecast") }
        let p = q.period ?? AskQuestion.day(0, v)
        let isNow = q.period == nil || q.period?.shape == .now || (q.period.map { v.offset($0.start) == 0 } ?? true)
        guard let index = isNow ? air.usAQI : worstAir(p) else { return say(nil, "The air quality forecast doesn't reach that far", "It's \(air.usAQI) (\(air.category)) right now") }
        let advice: String? = switch index {
        case ..<101: nil
        case ..<151: "People with asthma or heart or lung trouble should take it easy outside"
        case ..<201: "Keep hard effort outside short"
        default: "Stay inside if you can"
        }
        // "Is this haze smoke, or just humidity?" The forecast has a number for each.
        if q.has(#"\bhaz(e|y)\b"#), q.has(#"\b(humid\w*|muggy|fog\w*|moisture)\b"#), let dew = v.report.current.dewPoint {
            let isDirty = index > 100, isDamp = f(dew) >= 60
            return say(nil, isDirty && isDamp ? "It could be both" : isDirty ? "Smoke or smog is more likely" : isDamp ? "Humidity is more likely" : "Neither stands out",
                       "The air quality index is \(index) (\(AirQuality.category(index)))", "The dew point is \(v.temp(dew))\(MenuSummary.comfort(dewPointC: dew).map { ", which feels \($0.lowercased())" } ?? "")", advice)
        }
        // "Is the AQI over 100?"
        if q.has(#"\b(aqi|air quality)\b"#), let limit = q.limit("") {
            return say(limit.holds(Double(index)) ? .yes : .no, "The air quality index is \(index) (\(AirQuality.category(index))) \(isNow ? "right now" : p.phrase)", advice)
        }
        let isGood: Verdict = index <= 100 ? .yes : index <= 150 ? .maybe : .no
        let isBad: Verdict = index <= 100 ? .no : index <= 150 ? .somewhat : .yes
        let asksBad = q.has(#"\b(bad|smog\w*|smoky|smoke|haz(e|y)|unhealthy|dangerous|poor|pollut\w*|mask)\b"#)
        // Between "yes" and "no": fine for most, not for everyone.
        if q.isYesNo, !asksBad, (101...150).contains(index) { return Reply(text: "For most people, yes. " + say(nil, "The air quality index is \(index) (\(AirQuality.category(index))) \(isNow ? "right now" : p.phrase)", advice).text, yes: nil) }
        return say(asksBad ? isBad : isGood, "The air quality index is \(index) (\(AirQuality.category(index))) \(isNow ? "right now" : p.phrase)", advice)
    }

    // MARK: Humidity

    func humidity() -> Reply? {
        guard q.has(#"\b(humid\w*|muggy|sticky|dew ?points?|moisture|damp\w*)\b"#) else { return nil }
        if q.has(#"\bdamp\w*\b"#), let wet = spells(in: span).first(where: \.isLikely) { return say(.yes, v.says(shown(wet, q.period), chance: wet.chance)) }
        if q.asksWhen || q.has(Self.endWords) || q.has(#"\b(ever|break\w*|let up|eas(e|es|ing)|go(es|ing)? away|dr(y|ies|ying) out)\b"#), let change = airChange() { return change }
        let now = v.report.current
        let hours = q.period.map { v.hours($0.start, $0.end) } ?? []
        let dews = hours.compactMap(\.dewPoint), damp = hours.compactMap(\.humidity)
        let isNow = q.period == nil || q.period?.shape == .now || (dews.isEmpty && damp.isEmpty)
        guard let dew = isNow ? now.dewPoint : dews.max() else {
            return say(nil, now.humidity.map { "The humidity is \(Int($0.rounded()))% right now" } ?? "Humidity isn't in this forecast")
        }
        // "Will the humidity be over 70%?", "is the dew point under 60?"
        if q.isYesNo, let limit = q.limit("") {
            let isDew = q.has(#"\bdew ?points?\b"#), isCurrent = isNow && (q.period != nil || q.has(#"^ (is|are) "#))
            let hours = v.hours(span.start, span.end), later = isDew ? hours.compactMap(\.dewPoint) : hours.compactMap(\.humidity)
            // A source that doesn't report humidity leaves it out, never 0.
            let amounts = isCurrent || later.isEmpty ? (isDew ? dew : now.humidity).map { [$0] } ?? [] : later
            guard let low = amounts.min(), let high = amounts.max() else { return say(nil, "Humidity isn't in this forecast") }
            func shown(_ amount: Double) -> String { isDew ? v.temp(amount) : "\(Int(amount.rounded()))%" }
            let hits = amounts.filter { limit.holds((isDew ? v.units.temperature($0) : $0).rounded()) }.count
            return say(hits == amounts.count ? .yes : hits == 0 ? .no : limit.isBelow || q.has(#"\bstay\w*\b"#) ? .partly : .yes,
                       "The \(isDew ? "dew point" : "humidity") \(shown(low) == shown(high) ? "is \(shown(high))" : "runs from \(shown(low)) to \(shown(high))") \(amounts.count == 1 ? "right now" : span.phrase)")
        }
        // "How hot and humid?" is two questions.
        let heat: String? = !q.has(#"\b(hot|warm|heat|temp\w*|cold)\b"#) ? nil : isNow ? rightNow : hours.map(\.temperature).max().flatMap { high in
            let feel = hours.map { $0.apparentTemperature ?? $0.temperature }.max() ?? high
            return "It's \(v.temps(hours.map(\.temperature).min() ?? high, high)) \(q.period?.phrase ?? "")\(feel - high >= 1.5 ? ", and it feels like \(v.temp(feel))" : "")"
        }
        let f = dew * 1.8 + 32
        let comfort = MenuSummary.comfort(dewPointC: dew).map { ", which feels \($0.lowercased())" } ?? ""
        // Damp is how close the air is to full. Muggy is how much water it holds.
        let relative = q.has(#"\bdamp\w*\b"#) ? (isNow ? now.humidity : damp.max()) : nil
        let verdict: Verdict = relative.map { $0 >= 85 ? .yes : $0 >= 70 ? .somewhat : .no } ?? (f >= 65 ? .yes : f >= 60 ? .somewhat : .no)
        if isNow { return say(verdict, heat, "The \(now.humidity.map { "humidity is \(Int($0.rounded()))% and the " } ?? "")dew point is \(v.temp(dew)) right now\(comfort)") }
        let low = Int((damp.min() ?? 0).rounded()), high = Int((damp.max() ?? 0).rounded())
        let range = damp.isEmpty ? nil : low == high ? "The humidity is about \(low)%" : "The humidity runs from \(low) to \(high)%"
        return say(verdict, heat, "The dew point \(dews.min().map { dew - $0 < 1 } ?? true ? "is about" : "peaks at") \(v.temp(dew)) \(q.period?.phrase ?? "")\(comfort)", range)
    }

    /// "When will this humidity let up?", "when does it get muggy?" A dew point under 60°F is comfortable, and one over 65°F is muggy.
    /// "Is it going to be this gross all week?" On a sticky day that's about the humidity.
    func grossness() -> Reply? {
        guard q.has(#"\b(gross|disgusting|nasty|swampy|soupy|oppressive|unbearable|miserable|like this)\b"#), q.has(#"\b(all (week|weekend|month|day)|rest of|keep|stay\w*|last\w*|ever|forever|still)\b"#), !namesActivity,
              let dew = v.report.current.dewPoint, f(dew) >= 65, let change = airChange() else { return nil }
        let isOver = change.text.hasPrefix("Around")
        return say(isOver ? .no : .yes, isOver ? "It lets up \(change.text.lowercasedFirst)" : change.text)
    }

    private func airChange() -> Reply? {
        let hours = v.hours(q.period?.start ?? v.now, ahead.end).filter { $0.dewPoint != nil }
        guard let now = v.report.current.dewPoint ?? hours.first?.dewPoint, hours.count > 6 else { return nil }
        func dew(_ hour: HourlyForecast) -> Double { f(hour.dewPoint ?? now) }
        if f(now) < 60 {
            let muggy = hours.first { dew($0) >= 65 }
            return say(nil, muggy.map { "It turns muggy around \(v.at($0.time)), when the dew point reaches \(v.temp($0.dewPoint ?? now))" } ?? "It doesn't get humid \(horizon)", "The dew point is \(v.temp(now)) right now")
        }
        // Six comfortable hours in a row, so one dry hour at dawn doesn't count.
        let relief = hours.indices.first { i in i + 6 <= hours.count && hours[i..<(i + 6)].allSatisfy { dew($0) < 60 } }.map { hours[$0] }
        if let relief { return say(nil, "Around \(v.at(relief.time)), when the dew point drops to \(v.temp(relief.dewPoint ?? now))", "It's \(v.temp(now)) right now, which feels \(MenuSummary.comfort(dewPointC: now)?.lowercased() ?? "humid")") }
        let driest = hours.min { dew($0) < dew($1) }
        return say(nil, "It doesn't really let up \(horizon)", driest.map { "The lowest the dew point gets is \(v.temp($0.dewPoint ?? now)), around \(v.at($0.time))" })
    }

    // MARK: Pressure

    /// "What's the barometer doing?"
    func pressure() -> Reply? {
        guard q.has(#"\b(barometer|barometric|pressure)\b"#) else { return nil }
        let isNow = q.period == nil || q.period?.shape == .now
        let hours = (isNow ? v.hours(v.now, v.now.addingTimeInterval(48 * 3600)) : v.hours(span.start, span.end)).filter { $0.pressure != nil }
        guard let first = isNow ? v.report.current.pressure ?? hours.first?.pressure : hours.first?.pressure else { return say(nil, "Pressure isn't in this forecast") }
        // Three hectopascals is about 0.1 inch, enough to feel like a change in the weather.
        let far = hours.max { abs(($0.pressure ?? first) - first) < abs(($1.pressure ?? first) - first) }.flatMap { abs(($0.pressure ?? first) - first) >= 3 ? $0 : nil }
        let change = far.map { ($0.pressure ?? first) - first } ?? 0
        let asksUp = q.has(#"\b(ris\w*|up|climb\w*|high\w*|increas\w*)\b"#), asksDown = q.has(#"\b(drop\w*|fall\w*|down|low\w*|decreas\w*)\b"#)
        let verdict: Verdict? = asksUp == asksDown ? nil : (asksUp ? change > 0 : change < 0) ? .yes : .no
        let trend = far.map { "It \(change < 0 ? "falls" : "rises") to \(v.units.pressureString($0.pressure)) by \(v.at($0.time))" } ?? "It stays about the same \(isNow ? "for the next two days" : span.phrase)"
        return say(verdict, isNow ? "The pressure is \(v.units.pressureString(first)) right now" : "The pressure starts at \(v.units.pressureString(first)) \(span.phrase)", trend)
    }

    // MARK: The moon

    func moon() -> Reply? {
        guard q.has(#"\bmoon\b"#), !q.has(#"\b(see|visible|view|clear)\b"#) else { return nil }
        let night = q.period.map { $0.shape == .day ? AskQuestion.part("night", v.offset($0.start), v) : $0 } ?? AskQuestion.part("night", 0, v)
        let phase = MoonPhase(date: max(v.now, night.start.addingTimeInterval(3 * 3600)))
        if q.has(#"\bfull\b"#), q.asksWhen {
            let days = MoonPhase(date: v.now).daysUntilFull
            let date = v.now.addingTimeInterval(days * 86_400)
            return say(nil, days < 1 ? "Tonight" : "Around \(QuestionTime.dateName(date, v.calendar))", days < 1 ? nil : "The moon is \(Self.article(phase.name)) tonight")
        }
        let hours = v.hours(night.start, night.end).filter { !$0.isDay }
        let sky = hours.isEmpty ? nil : "The sky is \(hours.contains { $0.condition.isPrecipitation } ? "wet and cloudy" : v.sky(hours))"
        return say(q.has(#"\bfull\b"#) ? (phase.name == "Full Moon" ? .yes : .no) : nil,
                   "The moon is \(Self.article(phase.name)) \(night.phrase)" + (phase.name == "New Moon" ? ", so there's no moonlight" : phase.name == "Full Moon" ? "" : ", \(Int((phase.illumination * 100).rounded()))% lit"), sky)
    }

    private static func article(_ phase: String) -> String {
        switch phase {
        case "New Moon": "new"
        case "Full Moon": "full"
        case "First Quarter": "at first quarter"
        case "Last Quarter": "at last quarter"
        default: "a \(phase.lowercased())"
        }
    }
}
