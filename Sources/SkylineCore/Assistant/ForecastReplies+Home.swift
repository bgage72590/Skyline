import Foundation

/// The weather's part in jobs around the house: plants, windows, pipes, power, flooding, frost, salt, and loose furniture.
extension ForecastReplies {
    func household() -> Reply? {
        let topics: [() -> Reply?] = [planting, plants, leftOut, windows, pipes, power, flooding, windshield, salting, shade, looseThings]
        for topic in topics {
            if let reply = topic() { return reply }
        }
        return nil
    }

    /// "Do I still have time to plant bulbs before the ground freezes?"
    private func planting() -> Reply? {
        guard q.has(#"\b(plant(ing|ed)?|get|put)\b.*\b(bulbs?|tulips?|daffodils?|garlic|crocus\w*|hyacinths?)\b"#), q.has(#"\b(still|time|late|freez\w*|frozen|before|when|can i|should i)\b"#) else { return nil }
        let hours = v.hours(v.now, ahead.end)
        guard let first = hours.first(where: { f($0.temperature).rounded() <= 32 }) else { return say(nil, "You have time. It stays above freezing \(horizon)") }
        let isNow = first.time <= v.now.addingTimeInterval(3 * 3600)
        return say(nil, isNow ? "Soon, if you can still get a shovel in. It's already at or near freezing" : "You have time. It first drops to freezing around \(v.at(first.time)), and the ground freezes more slowly than the air",
                   dip(hours).map { "The coldest it gets is \($0.text)" })
    }

    private var stretch: AskPeriod { q.period ?? ahead }
    /// A night runs to 9 AM, because the coldest hour is often just after sunrise.
    private var coldHours: [HourlyForecast] {
        let p = stretch
        return v.hours(p.start, p.isNight ? max(p.end, v.time(day: v.offset(p.end), hour: 9)) : p.end)
    }

    private func dip(_ hours: [HourlyForecast]) -> (hour: HourlyForecast, text: String)? {
        hours.min { $0.temperature < $1.temperature }.map { ($0, "\(v.temp($0.temperature)) around \(v.at($0.time))") }
    }

    private func plants() -> Reply? {
        // "Is it ok for my mom to garden this afternoon?" is about my mom.
        guard !q.has(#"\bgardening\b|\b(to|can|should|could|will|while|when) (\w+ ){0,3}garden (in|today|tomorrow|tonight|this|on|at|for|outside|during|with|before|after|\w+day)\b"#) else { return nil }
        let isWrap = q.has(#"\b(wrap\w*|cover\w*|protect\w*|burlap)\b.*\b(trees?|shrubs?|bush(es)?|roses?|hedges?)\b"#)
        let isPlant = isWrap || q.has(#"\b(plants?|garden|flowers?|tomato(es)?|vegetables|veggies|herbs|rosemary|basil|mint|lavender|succulents?|cactus|ferns?|mums|poinsettias?|orchids?|hydrangeas?|palms?|ficus|lemon tree|planters?|shrubs|bushes|seedlings|roses|citrus)\b"#)
        if isPlant || q.has(#"\b(lawn|grass|yard|seeds?)\b"#), q.has(#"\b(water|watering|watered|sprinklers?|irrigat\w*)\b"#) { return watering() }
        if q.has(#"\b(run|use|turn on|need) (the |my |our )?sprinklers?\b"#) { return watering() }
        guard isPlant else { return nil }
        let isInside = q.has(#"\b(bring|take|move|put)\b.*\b(in|inside|indoors)\b"#)
        guard isInside || isWrap || q.has(#"\b(cover\w*|protect\w*|frost|freez\w*|sheet|tarp|die|kill|survive|too cold|ok|okay|outside)\b"#), let low = dip(coldHours) else { return nil }
        let act = isInside ? "bring them inside" : "cover them"
        // "What day should I wrap the fig tree?" The day before it freezes.
        if q.asksWhen || q.asksWhichDay, !q.asksFine, let first = coldHours.first(where: { f($0.temperature).rounded() <= 32 }) {
            return say(nil, "Do it before \(v.at(first.time)), when it drops to freezing", "The coldest it gets is \(low.text)")
        }
        // "Will my plants be ok outside?" hopes for no.
        if q.asksFine, !q.has(#"\b(should|need|have to|cover\w*|protect\w*)\b"#) {
            if low.hour.temperature <= 0 { return say(.no, "It drops to \(low.text), so cover them or bring them in before then") }
            return f(low.hour.temperature) <= 36.5 ? say(.maybe, "It drops to \(low.text), and frost can form at \(mark(36)) or below, so cover them if they're tender")
                : say(.yes, "The coldest it gets is \(low.text)")
        }
        if low.hour.temperature <= 0 { return say(.yes, "It drops to \(low.text), so \(act) before then") }
        // Frost settles on leaves while the air at head height is still a few degrees above freezing.
        if f(low.hour.temperature) <= 36.5 { return say(.maybe, "It drops to \(low.text), and frost can form at \(mark(36)) or below, so \(act) if they're tender") }
        return say(.no, isInside ? "They can stay outside" : "They don't need a cover", "The coldest it gets is \(low.text)")
    }

    /// "Can I leave my bike outside tonight?", "should I cover the grill?"
    private func leftOut() -> Reply? {
        let isCover = q.has(#"\b(cover\w*|tarp)\b"#) && q.has(#"\b(grill|pool|hot tub|boat|car|truck|bike|motorcycle|furniture|patio|wood|firewood|woodpile|mower|trailer|couch)\b"#)
        let isLeft = q.has(#"\b(leave|leaving|left|keep|store|sit)\b.*\b(out|outside|outdoors|uncovered|on (the|my|our) (porch|deck|patio|balcony|steps|stoop|roof|lawn|curb)|in (the|my|our) (yard|driveway|truck bed))\b"#)
            && !(q.has(#"\bsit\b"#) && (isFragile || q.has(#"\b(i|we|he|she|they|you|mom|dad|us|friends|people|guests|everyone)\b"#)))
        guard isCover || isLeft, !q.has(#"\b(dogs?|cats?|pets?|puppy|kids?|baby|plants?|chickens?|windows?|work|school|town|early|power|lights (go|going))\b"#) else { return nil }
        let p = q.period ?? (isCover ? ahead : span)
        let isFine: Verdict = isCover ? .no : .yes
        let gust = v.wind(p.start, p.end)?.gust ?? 0
        let windy = gust >= 56 ? "Gusts reach \(v.speed(gust))" : nil
        if let wet = spells(in: p).first {
            let all = shown(wet, p)
            let isSoon = v.isUnderway(all) || all.isOngoing || all.isWholeDay || all.start < v.now.addingTimeInterval(3600)
            return say(wet.isLikely ? isFine.opposite : .maybe, isCover && wet.isLikely && !isSoon ? "Do it before \(v.at(all.start))" : nil, v.says(all, chance: wet.chance), windy)
        }
        if let windy { return say(isFine.opposite, windy, "Anything light could blow away") }
        let low = v.hours(p.start, p.end).min { $0.temperature < $1.temperature }
        return say(isFine, looks("dry", p), low.flatMap { $0.temperature <= 0 ? "It drops to \(v.temp($0.temperature)) around \(v.at($0.time))" : nil })
    }

    private func watering() -> Reply {
        // "Can I skip watering?" is the opposite question.
        let isSkipping = q.has(#"\b(skip|hold off|without|stop|not) (on )?(the )?water\w*\b|\bwater\w* (can )?wait\b"#)
        func say(_ verdict: Verdict, _ sentences: String?...) -> Reply {
            // "Do I water, or will the rain do it?"
            if q.isChoice, verdict == .yes || verdict == .no { return self.say(nil, verdict == .yes ? "Water them" : "Let the rain do it", sentences.compactMap { $0 }.map(Self.sentence).joined(separator: " ")) }
            return self.say(isSkipping ? verdict.opposite : verdict, sentences.compactMap { $0 }.map(Self.sentence).joined(separator: " "))
        }
        // "Water tonight, or let the rain do it?" The rain has a couple of days to turn up.
        let isWaiting = q.has(#"\b(let|leave) (the rain|it|nature|mother nature)\b|\brain (is |will |be )?(going to |gonna )?(do|take care|handle|water|cover)\b"#)
        let p = (isWaiting ? nil : q.period) ?? AskPeriod(shape: .days, start: v.now, end: v.start(ofDay: 3), name: "the next two days")
        let rain = spells(in: p).filter { !$0.isFrozen }
        let days = v.dailies(p.start, p.end)
        // What already fell today counts too. Snow on another day doesn't.
        let left = v.hours(v.now, v.start(ofDay: 1)).compactMap(\.precipitation).reduce(0, +)
        let fallen = p.start <= v.now ? max(0, (days.first?.precipitationSum ?? 0) - left) : 0
        let ahead = rain.map(\.rainMM).reduce(0, +)
        let total = p.shape == .day && p.start > v.now ? max(ahead, days.first?.precipitationSum ?? 0) : ahead + (fallen >= 1 ? fallen : 0)
        if let first = rain.first(where: { $0.isLikely }) ?? rain.first, !first.isSized { return say(first.isLikely ? .no : .maybe, v.says(shown(first, p), chance: first.chance), first.isLikely ? nil : "If it misses you, water") }
        if let first = rain.first(where: { $0.isLikely }) ?? rain.first, total >= 4 {
            return say(first.isLikely ? .no : .maybe, v.says(shown(first, p), chance: first.chance), "The total is about \(v.rain(total))\(first.isLikely ? "" : " if it falls")")
        }
        // Today's high can be gone from the forecast by evening.
        let now = v.report.current.temperature, isLate = p.shape != .days && v.hasLostHigh(of: p.start)
        let high = isLate ? now : (p.isNight ? days.first?.high : days.map(\.high).max()) ?? now
        if f(high) < 45 { return say(.unlikely, "\(isLate ? "It's \(v.temp(now)) now" : "It only reaches \(v.temp(high))"), and most plants need little water when it's that cold") }
        return say(.yes, rain.first.map { "Only \(v.amount($0) ?? "a trace") of rain is likely \(p.phrase)" } ?? "\(p.title) look\(p.name.hasSuffix("days") ? "" : "s") dry", isLate ? "It's \(v.temp(now)) now" : "The high is \(v.temp(high))")
    }

    private func windows() -> Reply? {
        if q.has(#"\b(ac|a/c|air ?condition\w*|heat(er|ing)? on|furnace|turn (on|off|up|down) the (heat|ac)|(run|need) (the |a )?(heat|fan))\b"#), !q.has(#"\bwindows?\b"#) { return indoorClimate() }
        guard q.has(#"\b(windows?|sunroof|moonroof|skylight)\b"#), !q.has(#"\bwash\w*\b"#) else { return nil }
        // "I left my sunroof open and I'm stuck here until 5." Only the rain matters.
        if q.has(#"\b(sunroof|moonroof|car|truck|jeep)\b"#), q.has(#"\b(open|cracked|down)\b"#) {
            let p = span, wet = spells(in: p).first
            return suits(wet.map { $0.isLikely ? .no : .maybe } ?? .yes, wet.map { v.says(shown($0, p), chance: $0.chance) } ?? looks("dry", p))
        }
        // "Should I close them?" and "is it too hot to sleep with them open?" ask for the opposite of "can I open them?"
        let isShut = q.has(#"\b(close|closed|shut|closing|shutting)\b|\btoo (hot|warm|cold|cool|chilly|humid|muggy|wet|noisy|windy)\b"#)
        func answer(_ open: Verdict, _ sentences: String?...) -> Reply {
            // "Windows open, or run the AC?"
            if q.isChoice, q.has(#"\b(ac|a/c|air ?condition\w*)\b"#), open == .yes || open == .no {
                return say(nil, open == .yes ? "Open the windows" : "The AC", sentences.compactMap { $0 }.map(Self.sentence).joined(separator: " "))
            }
            return say(isShut ? open.opposite : open, sentences.compactMap { $0 }.map(Self.sentence).joined(separator: " "))
        }
        let isSleeping = q.has(#"\b(sleep\w*|bed|overnight|all night)\b"#)
        var p = isSleeping && q.period == nil ? AskQuestion.part("night", 0, v) : span
        // Sleeping hours, not the evening before them.
        if p.isNight, isSleeping { p.start = max(p.start, v.time(day: v.offset(p.start), hour: 22)); p.end = max(p.end, v.time(day: v.offset(p.start) + 1, hour: 7)) }
        let hours = v.hours(p.start, p.end)
        guard let coldest = hours.min(by: { $0.temperature < $1.temperature }), let warmest = hours.max(by: { $0.temperature < $1.temperature }) else { return nil }
        if let wet = spells(in: p).first { return answer(wet.isLikely ? .no : .maybe, v.says(shown(wet, p), chance: wet.chance), "Keep the windows closed while it's wet") }
        let air = worstAir(p).flatMap { $0 > 100 ? "The air quality index is \($0), so keep the windows closed" : nil }
        // Warm enough to matter comes first: "will it cool down enough to sleep with the windows open?"
        if let air, !(p.isNight && f(coldest.temperature) >= 72) { return answer(.no, air) }
        let gust = v.wind(p.start, p.end)?.gust ?? 0
        let dew = hours.compactMap(\.dewPoint).max()
        // Too warm inside, or just wanting air: cold is the point.
        if !isShut, f(warmest.temperature) < 65, AskQuestion.matches(#"\b(crack\w*|radiators?|boiling|stuffy|roasting|sweltering|steam heat|overheat\w*|fresh air|air (it |the \w+ )?out|too (hot|warm) (in|inside))\b"#, q.original.lowercased()) {
            return answer(gust >= 56 ? .maybe : .yes, "It's dry, with a low of \(v.temp(coldest.temperature)) \(p.phrase), so a crack is plenty", gust >= 56 ? "Gusts reach \(v.speed(gust))" : nil)
        }
        if f(warmest.temperature) < 58 { return answer(.no, "It only reaches \(v.temp(warmest.temperature)) \(p.phrase), so keep the windows closed to hold the heat") }
        if f(coldest.temperature) < 50 { return answer(.maybe, "It's warm enough around \(v.at(warmest.time)) (\(v.temp(warmest.temperature))), but it drops to \(v.temp(coldest.temperature)) around \(v.at(coldest.time))") }
        if p.isNight, f(coldest.temperature) >= 72 { return answer(.no, "It only drops to \(v.temp(coldest.temperature)) \(p.phrase)\(dew.map { f($0) >= 65 ? ", and it's muggy, with a dew point near \(v.temp($0))" : "" } ?? "")", air) }
        if f(warmest.temperature) > 84 { return answer(.no, "It reaches \(v.temp(warmest.temperature)) around \(v.at(warmest.time))", "Open windows help only while it's cooler outside than in") }
        if let dew, f(dew) >= 68 { return answer(.no, "It's muggy, with a dew point near \(v.temp(dew))") }
        return answer(.yes, "Good weather for open windows: \(conditions(hours))", gust >= 56 ? "Gusts reach \(v.speed(gust))" : nil)
    }

    /// "Do I need the AC tonight?", "should I turn the heat on?"
    private func indoorClimate() -> Reply? {
        let p = span
        let hours = v.hours(p.start, p.end)
        guard let low = hours.map(\.temperature).min(), let high = hours.map(\.temperature).max() else { return nil }
        let dew = hours.compactMap(\.dewPoint).max()
        let muggy = dew.flatMap { f($0) >= 65 ? "It's muggy, with a dew point near \(v.temp($0))" : nil }
        let temps = p.isNight ? "It \(f(low) >= 68 ? "only " : "")drops to \(v.temp(low)) \(p.phrase)" : "It's \(v.temps(low, high)) \(p.phrase)"
        // "Can I turn the AC off tonight?" is the opposite question.
        let isOff = q.has(#"\b(turn|shut|switch|leave|keep)(ing)? (\w+ ){0,3}off\b|\b(skip|without|go without|lay off|save on) (the |an? )?(ac|a/c|air ?condition\w*|heat)\b"#)
        if q.has(#"\b(heat(er|ing)?|furnace)\b"#), !q.has(#"\bheat (wave|advisory|index)\b"#) {
            let needs: Verdict = f(low) < 50 ? .yes : f(low) < 58 ? .maybe : .no
            return say(isOff ? needs.opposite : needs, temps)
        }
        let isHot = p.isNight ? f(low) >= 70 : f(high) >= 82
        let needs: Verdict = isHot || (muggy != nil && f(high) >= 76) ? .yes : f(high) >= 76 ? .maybe : .no
        return say(isOff ? needs.opposite : needs, temps, muggy)
    }

    private func pipes() -> Reply? {
        guard q.has(#"\b(pipes?|faucets?|spigots?|hoses?|sprinkler system|irrigation|hose bibs?|(tap|taps|water) (drip\w*|running))\b"#), let low = dip(coldHours) else { return nil }
        if q.has(#"\b(outside|outdoor|hoses?|spigots?|sprinkler|irrigation|hose bibs?|garden)\b"#) {
            return low.hour.temperature <= 0 ? warns(.yes, "It drops to \(low.text), cold enough to freeze water left in an outside line")
                : warns(.no, "It stays above freezing \(q.period?.phrase ?? horizon)", "The coldest it gets is \(low.text)")
        }
        if f(low.hour.temperature) <= 20 { return warns(.maybe, "It drops to \(low.text)", "Pipes are at risk near \(mark(20)), so let a faucet drip and keep heat near any on outside walls") }
        if low.hour.temperature <= 0 { return warns(.unlikely, "The coldest it gets is \(low.text)", "Pipes usually freeze at about \(mark(20)) or below") }
        return warns(.no, "It stays above freezing \(q.period?.phrase ?? horizon)", "The coldest it gets is \(low.text)")
    }

    private func power() -> Reply? {
        let isTree = q.has(#"\b(trees?|branch(es)?|limbs?)\b.*\b(down|fall\w*|blow\w*|break\w*|snap\w*)\b"#) && !q.has(#"\b(cut\w*|trim\w*|take|taking|christmas)\b"#)
        guard isTree || q.has(#"\b(outages?|generator|(lose|losing|lost) (\w+ )?(power|electricity)|(power|electricity|lights) ((be|go|going|goes|get|gets|to|will|might|could|knocked) )*(out|off|fail\w*|flicker\w*|cut)|(power|electricity|lights) stay(ing)? on)\b"#), !q.has(#"\b(solar|panels?|power ?wash\w*)\b"#) else { return nil }
        let p = stretch
        let wind = v.wind(p.start, p.end)
        let gust = wind?.gust ?? 0
        let when = wind?.gustAt.map { " around \(v.at($0))" } ?? ""
        let note = isTree ? nil : "The forecast can't tell you whether your power will go out"
        if let ice = spells(in: p).first(where: { $0.kind == .ice }) { return say(.maybe, "\(v.says(whole(ice), chance: ice.chance)), and ice brings down lines", note) }
        if gust >= 93 { return say(.maybe, "Gusts reach \(v.speed(gust))\(when), strong enough to bring down trees and lines", note) }
        if gust >= 72 { return say(.maybe, "Gusts reach \(v.speed(gust))\(when), which can bring down branches and lines", note) }
        if let storms = spells(in: p).first(where: { $0.kind == .storms && $0.isLikely }) { return say(.maybe, v.says(whole(storms), chance: storms.chance), note) }
        return warns(.unlikely, "The strongest gusts are \(v.speed(gust))\(when), and that rarely \(isTree ? "brings anything down" : "causes outages")", v.hasGusts ? nil : "This forecast doesn't include gusts, which can be much stronger")
    }

    private func flooding() -> Reply? {
        guard q.has(#"\bflood\w*\b|\bsump\b|\bbasement\b.*\b(wet|water|leak\w*|dry|ok|okay)\b|\b(wet|water|leak\w*)\b.*\bbasement\b"#) else { return nil }
        let p = stretch
        if let alert = v.report.activeAlerts(at: v.now).first(where: { $0.event.lowercased().contains("flood") }) { return warns(.yes, alertLine(alert)) }
        // "Is the road flooded?" is about now.
        if q.period == nil || q.period?.shape == .now, q.has(#"^ (is|are) (the |my |our )?(\w+ )?(roads?|streets?|highway|basement|bridge|\w+ expressway|\w+ parkway) flooded\b"#) {
            return say(nil, "I can't see roads, only the weather", v.report.current.condition.isPrecipitation ? rightNow : "It's dry right now", spells(in: ahead).first.map { tell($0) })
        }
        if let wet = spells(in: p).filter({ !$0.isFrozen && !$0.isSized }).max(by: { strength($0) < strength($1) }) {
            return warns(.maybe, tell(wet, p), v.heaviest(shown(wet, p)).map { "It's heaviest \($0)" }, v.toldAmount(wet) ?? "This forecast doesn't say how much, so watch for flood alerts")
        }
        guard let wet = spells(in: p).filter({ !$0.isFrozen }).max(by: { $0.rainMM < $1.rainMM }), wet.rainMM >= 12 else {
            return warns(.no, "There isn't enough rain to flood \(q.period?.phrase ?? horizon)", spells(in: p).first.map { tell($0, p) })
        }
        return warns(wet.rainMM >= 50 ? .yes : wet.rainMM >= 25 ? .maybe : .unlikely, tell(wet, p), v.heaviest(shown(wet, p)).map { "The heaviest of it is \($0)" },
                   wet.rainMM >= 25 ? "Low streets and basements that usually take on water could again" : nil)
    }

    private func windshield() -> Reply? {
        guard q.has(#"\b(windshield|scrape\w*|defrost|snow off (my|the) car|warm(ing)? up (my|the|our) (car|truck|engine)|(car|truck|engine) (to )?warm(ing)? up)\b"#) else { return nil }
        let p = q.period ?? AskQuestion.part("morning", v.hour(v.now) >= 9 ? 1 : 0, v)
        let day = v.offset(p.start)
        guard let low = v.hours(v.time(day: day, hour: 0), max(p.end, v.time(day: day, hour: 9))).min(by: { $0.temperature < $1.temperature }) else { return nil }
        if let snow = v.spells(v.time(day: day, hour: -6), p.end).first(where: { $0.isFrozen && $0.chance >= ForecastVoice.possible }) {
            return say(snow.isLikely ? .yes : .maybe, v.says(whole(snow), chance: snow.chance), "It gets down to \(v.temp(low.temperature))")
        }
        let isDamp = low.dewPoint.map { low.temperature - $0 <= 3.5 } ?? true, isCalm = (low.windSpeed ?? 0) < 18
        let text = "The low is \(v.temp(low.temperature)) around \(v.at(low.time))"
        if low.temperature > 1 { return say(.no, text) }
        return isDamp && isCalm ? say(.yes, "Frost is likely", text) : say(.maybe, "It's cold enough for frost, but \(isCalm ? "the air is dry" : "it's breezy")", text)
    }

    private func salting() -> Reply? {
        guard q.has(#"\b(salt|salting|de-?icer|ice melt)\b|\b(driveway|sidewalk|walkway|(front )?steps|stairs)\b.*\b(ice|icy|slick|slippery|freeze|treat\w*|safe)\b"#), !q.has(#"\b(salted|shovel\w*|plow\w*|roads?|seal\w*|power ?wash\w*|steak|pasta|food|chicken|turkey|soup|eggs)\b"#) else { return nil }
        let p = stretch
        if let why = slick(in: p) { return warns(.yes, why) }
        return warns(.no, "There's no snow or ice in the forecast \(q.period?.phrase ?? horizon)", dip(coldHours).map { "The coldest it gets is \($0.text)" })
    }

    /// "Do I need to rent a canopy?" It could be for rain or for sun.
    private func shade() -> Reply? {
        guard q.has(#"\b(canopy|awning|shade|pop ?up tent|party tent|event tent|(rent|rental|renting) (a |an |the |some )?(\w+ )?tent|tent rental)\b"#), q.has(#"\b(need|should|rent\w*|worth|get|bring|set up|put up|want|have to)\b"#),
              !q.has(#"\b(camp\w*|take (it |the \w+ )?down|blow\w*|secure|tie|cover|stay|find|in the shade)\b"#) else { return nil }
        let p = q.period ?? span
        let hours = v.hours(p.start, p.end).filter(\.isDay)
        let gust = v.wind(p.start, p.end)?.gust ?? 0
        let windy = gust >= 48 ? "Gusts reach \(v.speed(gust)), so anchor it well" : nil
        if let wet = spells(in: p).first { return say(wet.isLikely ? .yes : .maybe, v.says(shown(wet, p), chance: wet.chance), windy) }
        let uv = hours.compactMap(\.uvIndex).max() ?? 0, feel = hours.map { $0.apparentTemperature ?? $0.temperature }.max() ?? -99
        guard uv >= 5.5 || f(feel) >= 82 else { return say(.no, "\(looks("dry", p)), and the sun isn't strong", windy) }
        let reasons = [uv >= 5.5 ? "the UV index reaches \(Int(uv.rounded()))" : nil, f(feel) >= 82 ? "it feels like \(v.temp(feel))" : nil].compactMap { $0 }
        return say(.yes, "Not for rain, because \(looks("dry", p).lowercasedFirst)", "For shade: \(Self.list(reasons))", windy)
    }

    private func looseThings() -> Reply? {
        guard q.has(#"\b(patio|furniture|cushions|trash|garbage|recycling|bins?|decorations|inflatables?|chairs|grill cover|canopy|awning|(patio|table|beach) umbrella|umbrella (down|in)|trampoline|tent)\b|\b(put|move|bring|roll|wheel) (the |my |our )?grill (in|into|inside|away|back)\b"#),
              q.has(#"\b(bring|take|put|roll|set|leave|tie|move|secure|blow\w*|fly away|knock\w*|tip\w*|safe)\b"#) else { return nil }
        // "Can I take the trash out tonight?" hopes for calm air. "Should I bring the chairs in?" expects a gale.
        let isPuttingOut = q.has(#"\b(take|put|roll|set|leave|bring)\b.*\b(out|outside|outdoors|curb)\b"#) && !q.has(#"\b(blow\w*|fly away|knock\w*|tip\w*|should i (bring|tie|secure))\b"#)
        var p = isPuttingOut ? span : stretch
        // Cans that go out at night have to stand until the morning pickup.
        if p.isNight, q.has(#"\b(trash|garbage|recycling|bins?|cans?|curb)\b"#) { p.end = max(p.end, v.time(day: v.offset(p.start) + 1, hour: 10)) }
        guard let wind = v.wind(p.start, p.end) else { return nil }
        // A steady 22 mph wind has gusts strong enough to matter, whether or not the forecast gives them.
        let strength = v.hasGusts ? 56.0 : 35
        let calm = wind.gust < 32 ? "The wind stays light" : "The wind shouldn't be strong enough to blow things around"
        if isPuttingOut {
            let wet = spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) }
            if wind.gust >= strength { return say(.no, "Gusts reach \(v.speed(wind.gust))\(wind.gustAt.map { " around \(v.at($0))" } ?? ""), enough to blow things around", wet) }
            return say(.yes, "\(calm) \(p.phrase), \(lightly(wind))", wet)
        }
        guard wind.gust >= strength, let strong = v.gusty(p.start, p.end, over: strength) else {
            return warns(.no, "\(calm) \(q.period?.phrase ?? horizon), \(lightly(wind))", spells(in: p).first.map { v.says(whole($0), chance: $0.chance) })
        }
        let when = strong.0 == strong.1 ? "around \(v.at(strong.0))" : "from \(v.range(strong.0, strong.1))"
        let isAct = q.has(#"\b(should|need|have to|bring|take|put|tie|move|secure)\b"#) && !q.has(#"\b(blow\w*|fly away|knock\w*|tip\w*)\b"#)
        return warns(.yes, isAct && strong.0 > v.now.addingTimeInterval(3600) ? "Do it before \(v.at(strong.0))" : nil, "Gusts reach \(v.speed(wind.gust)), strongest \(when)")
    }
}
