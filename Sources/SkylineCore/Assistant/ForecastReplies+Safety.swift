import Foundation

/// Questions with the same answer whatever the sky is doing. They run first, so no other rule can say "Yes, today
/// looks good" to one of them. The advice is the agencies' own: NHTSA on parked cars, the National Weather Service
/// on floods, lightning, tornadoes, and heat, the CPSC on carbon monoxide, and the USDA on food.
extension ForecastReplies {
    func safety() -> Reply? {
        let rules: [() -> Reply?] = [parkedCar, floodwater, fumes, lightning, tornado, exposure]
        for rule in rules {
            if let reply = rule() { return reply }
        }
        return nil
    }

    private var asksDanger: Bool { q.has(#"\b(dangerous|risky|unsafe|bad)\b"#) }

    /// A flat no, whether the question was "can I?", "how long can I?", or "is it dangerous to?"
    private func never(_ lead: String = "", _ sentences: String?...) -> Reply {
        let opening = !q.isYesNo ? "Don't\(lead)" : asksDanger ? "Yes" : "No\(lead)"
        return Reply(text: ([opening] + sentences.compactMap { $0 }).map(Self.sentence).joined(separator: " "), yes: q.isYesNo ? asksDanger : nil)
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
