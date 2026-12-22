import Foundation

/// Questions with the same answer whatever the sky is doing. They run first, so no other rule can say "Yes, today
/// looks good" to one of them. The advice is the agencies' own: NHTSA on parked cars, the National Weather Service
/// on floods, lightning, tornadoes, and heat, the CPSC on carbon monoxide, the CDC on heat without air conditioning,
/// the American Heart Association on shoveling, and the USDA on food.
extension ForecastReplies {
    func safety() -> Reply? {
        let rules: [() -> Reply?] = [parkedCar, floodwater, fumes, lightning, tornado, shoveling, homeHeat, exposure]
        for rule in rules {
            if let reply = rule() { return reply }
        }
        return nil
    }

    private var asksDanger: Bool { q.has(#"\b(dangerous|risky|unsafe|bad)\b"#) }

    /// A flat no, whether the question was "can I?", "how long can I?", or "is it dangerous to?"
    private func never(_ lead: String = "", _ sentences: String?...) -> Reply {
        let opening = q.isChoice ? nil : !q.isYesNo ? "Don't\(lead)" : asksDanger ? "Yes" : "No\(lead)"
        return Reply(text: ([opening] + sentences).compactMap { $0 }.map(Self.sentence).joined(separator: " "), yes: q.isYesNo && !q.isChoice ? asksDanger : nil)
    }

    private func parkedCar() -> Reply? {
        guard q.has(#"\b(in|inside) (the |my |a |our |his |her |their )?(\w+ )?(car|truck|van|minivan|suv|vehicle|trunk)\b"#) else { return nil }
        let p = span
        let temps = v.hours(p.start, p.end).map(\.temperature)
        guard let low = temps.min(), let high = temps.max() else { return nil }
        if q.has(#"\b(bab(y|ies)|kids?|child|children|toddlers?|infant|newborn|son|daughter|grandkids?|grandson|granddaughter|dogs?|puppy|cats?|kittens?|pets?)\b"#),
           q.has(#"\b(leave|leaving|left|wait\w*|stay\w*|sit\w*|sleep\w*|keep|alone)\b"#) {
            let rise = v.units.temperature == .fahrenheit ? "20°F" : "11°C"
            return never(", not even for a few minutes", f(high) < 50 ? "A parked car soon gets as cold as the air outside, and it only reaches \(v.temp(high)) \(p.phrase)"
                         : "A parked car can heat up \(rise) in 10 minutes, even with the windows cracked, and it's \(v.temps(low, high)) outside \(p.phrase)")
        }
        if q.has(#"\b(sleep\w*|nap|spend the night|crash|camp)\b"#), q.has(#"\b(in|inside) (the |my |a |our |his |her |their )?(\w+ )?(car|truck|van|minivan|suv|vehicle)\b"#) {
            let feel = f(low) < 40 ? "A parked car gets about as cold as the air outside, and it drops to \(v.temp(low)) \(p.phrase)" : f(high) >= 80 ? "A parked car stays hotter than the air outside, and it's \(v.temps(low, high)) \(p.phrase)" : "It's \(v.temps(low, high)) \(p.phrase)"
            return say(f(low) < 25 || f(high) >= 88 ? .no : f(low) < 40 || f(high) >= 80 ? .maybe : .yes, feel, "Don't sleep with the engine running, because the exhaust can build up inside")
        }
        guard q.has(#"\b(leave|leaving|left|keep|store)\b"#) else { return nil }
        let isHot = f(high) >= 70, hotter = "A parked car gets much hotter than the \(v.temp(high)) outside"
        if q.has(#"\b(food|groceries|meat|chicken|fish|seafood|milk|dairy|cheese|eggs|leftovers|cake|turkey|ham)\b"#), f(high) > 40 {
            return isHot ? say(.no, "\(hotter), and chilled food can spoil within an hour")
                : say(.maybe, "It gets to \(v.temp(high)) \(p.phrase), and chilled food is only safe for about 2 hours above \(v.temp((40 - 32) / 1.8))")
        }
        if isHot { return say(.no, "\(hotter), so take out anything heat can ruin") }
        if low <= 0 { return say(.maybe, "It drops to \(v.temp(low)) \(p.phrase), so take out anything that can freeze") }
        return say(.yes, "It's \(v.temps(low, high)) \(p.phrase), so heat and cold shouldn't hurt anything")
    }

    private func floodwater() -> Reply? {
        guard q.has(#"\b(driv\w*|walk\w*|go|going|get|cross\w*|wade|rid(e|ing))\b.*\b(through|across|over|into|in|if)\b.*\b(flood(ed|ing|s|waters?)?|(standing|high|moving|deep) water|water (on|over|across) the road)\b"#), !q.has(#"\b(basement|sump)\b"#) else { return nil }
        let alert = v.report.activeAlerts(at: v.now).first { $0.event.lowercased().contains("flood") }
        return never("", "Turn around instead. A foot of moving water can carry off most cars, and you can't tell how deep it is by looking", alert.map(alertLine))
    }

    private func fumes() -> Reply? {
        guard !q.has(AskQuestion.inOrOut), q.has(#"\b(inside|indoors|in (the |my |our |a )?(garage|house|basement|shed|tent|apartment|kitchen|living room))\b"#) else { return nil }
        let isGenerator = q.has(#"\b(run|use|start|put|keep|have|turn on)\b.*\bgenerator\b"#)
        let isGrill = q.has(#"\b(i|we) (grill|bbq|barbecue)\b|\b(grilling|barbecuing)\b|\b(use|light|cook\w*|start|fire up)\b.*\b(grill|bbq|barbecue|charcoal|hibachi|camp ?stove|fire ?pit|smoker)\b"#)
        let isEngine = q.has(#"\b(warm\w* up|idl(e|ing)|running)\b.*\b(car|truck|engine|mower|snow ?blower)\b|\b(car|truck|engine|mower|snow ?blower)\b.*\b(warm\w* up|idl(e|ing)|running)\b"#)
        guard isGenerator || isGrill || isEngine else { return nil }
        let feet = v.units.distance == .miles ? "20 feet" : "6 meters"
        return never("", "It gives off carbon monoxide, which can build up and kill indoors, even with a door open",
                     isGenerator ? "Run it outside, at least \(feet) from the house" : isGrill ? "Use it outside only" : "Pull it outside first")
    }

    private func lightning() -> Reply? {
        // "In the storm" counts when the storm has thunder in it.
        let named = q.has(#"\b(thunder\w*|lightning)\b"#), storms = spells(in: q.period ?? ahead).first { $0.kind == .storms }
        // "Just heard thunder, can the kids stay in the pool?" It's close enough already.
        if q.has(#"\b(hear\w*|heard|saw|seen|seeing|there is|there was|getting)\b( \w+){0,3} (thunder\w*|lightning)\b|\b(thunder|lightning)\b( \w+){0,2} (outside|nearby|close|overhead|in the distance|right now|rumbling|started|starting)\b"#),
           !q.has(#"\b(will|going to|when|supposed to|chance|expect\w*)\b( \w+){0,4} (thunder\w*|lightning)\b"#) {
            let isGoingIn = q.has(#"\b(should|need|have|better|time to)\b.*\b(go|come|get|bring|take|call|move|head|clear|pull)\b.*\b(in|inside|indoors|out of|home)\b"#)
            let act = "Go inside, and stay there until 30 minutes after the last thunder"
            if isGoingIn { return Reply(text: "\(q.isYesNo ? "Yes. " : "")If you can hear thunder, lightning can reach you. \(act).", yes: q.isYesNo ? true : nil) }
            return never("", "If you can hear thunder, lightning can reach you", act)
        }
        guard named || storms != nil, q.has(#"\b(safe|ok|okay|can|could|should|dangerous|risky|bad)\b"#),
              q.has(#"\b(during|in|if|when|while|with|through|under)\b.*\b(thunder\w*|lightning|storms?|storming)\b"#),
              !q.has(#"\b(driv\w*|cancel\w*|postpone|reschedule|move|unplug\w*|close|inside|indoors|stay in|between|expect|see|watch|umbrella|cover|bring|leave|fly|flying|flight|power|lose|warning)\b"#) else { return nil }
        let isPlumbing = q.has(#"\b(shower|bath|bathe|wash|dishes|sink|laundry)\b"#)
        return never("", isPlumbing ? "Lightning can travel through the plumbing" : "If you can hear thunder, lightning can reach you",
                     isPlumbing ? "Wait until 30 minutes after the last thunder" : "Go inside, and stay there until 30 minutes after the last thunder",
                     storms.map { v.says(shown($0, q.period), chance: $0.chance) } ?? "There are no thunderstorms in the forecast \(q.period?.phrase ?? horizon)")
    }

    private func tornado() -> Reply? {
        guard q.has(#"\btornado(es)?\b"#), q.has(#"\b(what|where|how) (should|do|can) (i|we|you)\b|\b(shelter|take cover|safest)\b"#) else { return nil }
        let active = v.report.activeAlerts(at: v.now).first { $0.event.lowercased().contains("tornado") }.map(alertLine)
        return say(nil, active, "Go to a basement, or an inside room on the lowest floor, and stay away from windows",
                   active == nil ? "There's no tornado watch or warning for \(place) right now" : nil)
    }

    /// "Should my dad be out shoveling? He's 74."
    private func shoveling() -> Reply? {
        guard q.has(#"\bshovel\w*\b"#), q.has(#"\b(safe|dangerous|risky|ok|okay|heart|elderly|older|old|pregnant|dad|father|mom|mother|grand\w+|husband|wife|parents?|bad back|[6-9]\d)\b"#) else { return nil }
        let p = q.period ?? ahead
        let snow = v.spells(p.start, p.end).filter { $0.isFrozen && $0.chance >= ForecastVoice.possible }.max { $0.snowCM < $1.snowCM }
        return say(nil, snow.map { all in v.says(whole(all), chance: all.chance) + (v.amount(all).map { ", with \($0)" } ?? "") } ?? "There's no snow in the forecast \(q.period?.phrase ?? horizon)",
                   "Shoveling is hard on the heart, so anyone with heart trouble, high blood pressure, or little regular exercise should leave it to someone else")
    }

    /// "Grandma has no AC, will she be ok?", "our furnace is out, how cold will it get?"
    private func homeHeat() -> Reply? {
        let ac = #"(ac|a/c|air ?condition\w*|power)"#, heat = #"(heat|heating|heater|furnace|boiler|power)"#, out = #"( (is|are|has been|just|went|has|still))* (out|off|broken?|broke|down|died|dead|not working|quit)\b"#
        func lost(_ thing: String) -> Bool { q.has(#"\b(no|without|lost|((does|do|did) not|doesn't|don't|didn't) have)( \w+)? "# + thing + #"\b"#) || q.has(#"\b"# + thing + out) }
        guard q.has(#"\b(ok|okay|safe|fine|dangerous|risky|worr(y|ied)|survive|bad|too (hot|cold)|how (hot|warm|cold))\b"#), lost(ac) || lost(heat), !q.has(#"\b(lose|will (the|my|our) (power|electricity)|outages?)\b"#) else { return nil }
        var p = span
        // A night's heat is what's left at bedtime, not the evening before it.
        if p.isNight { p.start = max(p.start, v.time(day: v.offset(p.start), hour: 21)) }
        let feels = v.hours(p.start, p.end).map { ($0, $0.apparentTemperature ?? $0.temperature) }
        guard let hottest = feels.max(by: { $0.1 < $1.1 }), let coldest = feels.min(by: { $0.1 < $1.1 }) else { return nil }
        if lost(ac), f(hottest.1) >= 90 {
            return say(q.isChoice ? nil : asksDanger ? .yes : .no, "It could be dangerous. It feels like \(v.temp(hottest.1)) around \(v.at(hottest.0.time))",
                       "A fan won't prevent heat illness in that, so spend the hottest hours somewhere with air conditioning, like a library or a cooling center")
        }
        if lost(ac), p.isNight, f(coldest.0.temperature) >= 70 {
            return say(q.isChoice ? nil : asksDanger ? .maybe : .unlikely, "It feels like \(v.temp(hottest.1)) around \(v.at(hottest.0.time)), and the low is only \(v.temp(coldest.0.temperature))", "A room without air conditioning usually stays warmer than that",
                       q.isTender ? "Heat is harder on babies and older people, so a room with air conditioning is safer" : nil)
        }
        if lost(heat), coldest.0.temperature <= 4.5 {
            return say(nil, "It drops to \(v.temp(coldest.0.temperature)) around \(v.at(coldest.0.time)), so have a warm place to go",
                       "Never heat a home with an oven, a grill, or a generator indoors. They give off carbon monoxide")
        }
        return nil
    }

    /// "Is it safe to be out in this heat?" The weather service asks for extreme caution from a heat index of 90°F
    /// and calls 103°F dangerous.
    private func exposure() -> Reply? {
        guard q.has(#"\b(safe|unsafe|dangerous|risky)\b"#), q.has(#"\b(outside|outdoors|(be|being|go|going|stay|staying) out|in (this|the) (heat|cold))\b"#),
              !q.has(#"\b(leav\w*|left|keep|store|ladder|roof|fire|driv\w*|bike|plants?)\b"#) else { return nil }
        let p = span
        let hours = v.hours(p.start, p.end)
        func feels(_ hour: HourlyForecast) -> Double { hour.apparentTemperature ?? hour.temperature }
        guard let hottest = hours.max(by: { feels($0) < feels($1) }), let coldest = hours.min(by: { feels($0) < feels($1) }) else { return nil }
        func answer(_ safe: Verdict, _ sentences: String?...) -> Reply {
            say(asksDanger || q.has(#"\bunsafe\b"#) ? safe.opposite : safe, (sentences + [alertNote(after: p.start)]).compactMap { $0 }.map(Self.sentence).joined(separator: " "))
        }
        let hot = "It feels like \(v.temp(feels(hottest))) around \(v.at(hottest.time))", cold = "It feels like \(v.temp(feels(coldest))) around \(v.at(coldest.time))"
        let wet = spells(in: p).first { $0.isLikely && ($0.kind == .storms || $0.kind == .ice) }.map { tell($0, p) }
        if f(feels(hottest)) >= 103 { return answer(.no, "\(hot), which is dangerous", "Keep it short, drink water, and rest in the shade", wet) }
        if let wet { return answer(.no, "Not while it's storming", wet) }
        if f(feels(hottest)) >= 90 { return answer(.maybe, hot, "Drink water and take breaks in the shade") }
        if f(feels(coldest)) <= -10 { return answer(.no, "\(cold), cold enough for frostbite", "Cover all your skin and keep it short") }
        if f(feels(coldest)) <= 20 { return answer(.yes, "\(cold), so cover up and don't stay out long") }
        return answer(.yes, dayLine(p))
    }
}
