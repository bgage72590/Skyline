import Foundation

/// Questions with the same answer whatever the sky is doing. They run first, so no other rule can say "Yes, today
/// looks good" to one of them. The advice is the agencies' own: NHTSA on parked cars, the National Weather Service
/// on floods, lightning, tornadoes, and heat, the CPSC on carbon monoxide, the CDC on heat illness, cold, pregnancy,
/// and homes without air conditioning, New York City Emergency Management on basement homes, the EPA's AirNow on asthma,
/// the American Heart Association on shoveling, the veterinarians' AVMA on pets, and the USDA on food.
extension ForecastReplies {
    /// They come after the danger check, which covers what's never safe.
    func safety() -> Reply? {
        let rules: [() -> Reply?] = [overYet, illness, food, basementHome, lightning, tornado, shoveling, homeHeat, pregnancy, exposure]
        for rule in rules {
            if var reply = rule() { reply.isChecked = true; return reply }
        }
        return asthma()
    }

    /// Whether one of these, or the danger check, has something to say.
    var isAboutSafety: Bool { danger() != nil || safety() != nil }

    /// Whether the answer is a warning about something that could hurt someone.
    var isWarning: Bool { danger() != nil || answer().map { $0.isChecked && $0.yes != true } ?? false }

    /// "And should I bring a jacket?" has moved on.
    static let newSubject = #"\b(jackets?|coats?|umbrellas?|wear|sunscreen|sunrise|sunset|moon|pollen|weekend|forecast|weather|car wash|lawn|garden|tomatoes|laundry|flights?)\b"#

    // MARK: Is it over?

    /// "Is the heat over yet?", "has the thunder stopped?" A yes sends people back out, so it has to hold for all of the time asked about.
    private func overYet() -> Reply? {
        guard q.isYesNo, !q.asksWhen, q.days.count < 2,
              let kind = AskQuestion.groups(#"\b(?:is|are|has|have|did|will|does) (?:all )?(?:the |this |that )?(?:\w+ ){0,2}?(heat|cold|freeze|thunder\w*|lightning|winds?|gusts?|windstorm)(?: (?:wave|snap|spell|weather|storm|advisory))? (?:\w+ ){0,2}?(?:over|done|gone|finished|pass(?:ed)?|end(?:ed)?|stop(?:ped)?|let up|break|broken?|broke|eased?|die|died|calm|calmed|moved? (?:out|on|off|away))\b"#, q.raw)?[1],
              !q.raw.contains(" advisory "), !q.has(#"\b(worst|hottest|coldest|windiest)\b"#) else { return nil }
        let p = span, hours = v.hours(p.start, p.end)
        func feels(_ hour: HourlyForecast) -> Double { hour.apparentTemperature ?? hour.temperature }
        func alert(_ words: String...) -> WeatherAlert? { v.report.activeAlerts(at: v.now).first { hit in words.contains { hit.event.lowercased().contains($0) } && (hit.endTime ?? .distantFuture) > p.start } }
        /// The first later day that's out of it.
        func relief(_ isBad: (HourlyForecast) -> Bool) -> Date? {
            v.dailies(p.end, ahead.end).first { day in
                let hours = v.hours(day.date, day.date.addingTimeInterval(86_400))
                return hours.count > 12 && !hours.contains(where: isBad)
            }?.date
        }
        switch kind {
        case "heat":
            guard let hottest = hours.max(by: { feels($0) < feels($1) }) else { return nil }
            let warning = alert("heat")
            if f(feels(hottest)) >= 90 || warning != nil {
                return say(.no, "It feels like \(v.temp(feels(hottest))) around \(v.at(hottest.time))", warning.map(alertLine), relief { f(feels($0)) >= 90 }.map { "It eases \(v.day($0))" })
            }
            if let back = v.hours(p.end, p.end.addingTimeInterval(3 * 86_400)).first(where: { f(feels($0)) >= 95 }) { return say(nil, "Only for now. It feels like \(v.temp(feels(hottest))) at most \(p.phrase), and \(v.temp(feels(back))) by \(v.at(back.time))") }
            return say(.yes, "It feels like \(v.temp(feels(hottest))) at most \(p.phrase)")
        case "cold", "freeze":
            guard let coldest = hours.min(by: { feels($0) < feels($1) }) else { return nil }
            let warning = alert("cold", "chill", "freeze"), limit = kind == "freeze" ? 32.0 : 25
            if f(feels(coldest)) <= limit || warning != nil {
                return say(.no, "It feels like \(v.temp(feels(coldest))) around \(v.at(coldest.time))", warning.map(alertLine), relief { f(feels($0)) <= limit }.map { "It eases \(v.day($0))" })
            }
            return say(.yes, "It feels like \(v.temp(feels(coldest))) at the coldest \(p.phrase)")
        case let kind where kind.hasPrefix("thunder") || kind == "lightning":
            let wait = "Stay inside until 30 minutes after the last thunder"
            if p.start <= v.now, underway?.kind == .storms || v.report.current.condition.category == .thunderstorm || alert("thunderstorm", "tornado") != nil { return say(.no, "It's still storming", whenItEnds, wait) }
            let within = AskPeriod(shape: .hours, start: p.start, end: max(p.end, p.start.addingTimeInterval(12 * 3600)), name: p.name)
            if let next = spells(in: within).first(where: { $0.kind == .storms }) { return say(.no, v.says(shown(next, p), chance: next.chance), wait) }
            return say(.yes, "No thunderstorms show up \(q.period == nil ? "for the rest of today" : p.phrase)", "Give it 30 minutes after the last thunder before you go back out")
        default:
            guard let wind = v.wind(p.start, p.end) else { return nil }
            let warning = alert("wind")
            if wind.gust >= 56 || warning != nil {
                return say(.no, "Gusts reach \(v.speed(wind.gust))\(wind.gustAt.map { " around \(v.at($0))" } ?? "")", warning.map(alertLine), v.gusty(p.start, ahead.end, over: 48).map { "It eases after \(v.at($0.1))" })
            }
            // It never was windy.
            guard wind.gust >= 40 else { return nil }
            return say(.yes, "Gusts stay under \(v.speed(wind.gust + 1)) \(p.phrase)")
        }
    }

    private var isRisky: Bool { q.has(#"\b(dangerous|risky|unsafe|bad)\b"#) }

    /// A flat no, whether the question was "can I?", "how long can I?", or "is it dangerous to?"
    private func never(_ lead: String = "", _ sentences: String?...) -> Reply {
        let opening = q.isChoice ? nil : !q.isYesNo ? "Don't\(lead)" : isRisky ? "Yes" : "No\(lead)"
        return Reply(text: ([opening] + sentences).compactMap { $0 }.map(Self.sentence).joined(separator: " "), yes: q.isYesNo && !q.isChoice ? isRisky : nil)
    }

    // MARK: Feeling ill

    /// "I've been working outside since 8 and I'm dizzy. Is it just the heat?" What to do comes first, and the forecast hardly matters.
    private func illness() -> Reply? {
        let feel = f(v.report.current.apparentTemperature)
        let isHot = q.has(#"\b(heat|hot|sun|sunstroke|sweat\w*|overheat\w*|humid\w*)\b"#) || feel >= 80, isCold = q.has(#"\b(cold|freez\w*|frost\w*|hypothermia|snow\w*|shiver\w*|numb|wind ?chill)\b"#) || feel <= 45
        let isPet = q.has(#"\b(dogs?|pupp(y|ies)|pups?|cats?|pets?)\b"#)
        if isPet {
            guard isHot, !q.has(#"\b(will|going to|should i walk)\b"#), q.has(#"\b(panting|drooling|wobbl\w*|stagger\w*|collaps\w*|vomit\w*|letharg\w*|limp|heat ?stroke)\b"#) else { return nil }
            return say(nil, "That can be heatstroke, so call a vet now", "On the way, get them out of the sun and put towels wet with room-temperature water on the neck, armpits, and groin. Don't use ice or a cold bath")
        }
        // "What are the signs of heat stroke?"
        if q.has(#"\b(signs?|symptoms?|look (out )?for|watch (out )?for|how (do|can|will|would) (i|you|we) (know|tell)|what (is|are|does)|treat\w*|first aid)\b"#), !q.has(#"\bi (am|feel|have)\b"#) {
            if q.has(#"\b(heat ?stroke|heat exhaustion|sunstroke|heat (illness|sickness))\b"#) {
                return say(nil, "Heat exhaustion brings heavy sweating, headache, dizziness, nausea, and weakness. Get somewhere cool, loosen clothing, and sip water",
                           "Confusion, slurred speech, or fainting can be heat stroke, so call 911 and cool the person down")
            }
            if q.has(#"\b(hypothermia|frostbite)\b"#) {
                return say(nil, q.has(#"\bfrostbite\b"#) ? "Frostbite makes skin numb and white, gray, or waxy. Get inside and get it checked, and don't rub it" : nil,
                           "Hypothermia brings shivering, fumbling hands, confusion, slurred speech, and drowsiness. It's an emergency, so call 911 and get the person warm and dry")
            }
        }
        guard !q.has(#"\b(migraines?|pressure|barometer|allerg\w*|pollen|hung ?over|hangover|will|going to|might|could i|would i)\b"#) else { return nil }
        let isOther = q.has(#"\b(he|she|they|him|her|them|son|daughter|kid|kids|husband|wife|mom|dad|mother|father|friend|coworker|worker|someone|somebody|guy|man|woman|grand\w+|neighbor)\b"#)
        let isSevere = q.has(#"\b(confus\w*|slurr\w*|faint(ed|ing|s)?|pass(ed|ing|es)? out|unconscious|collaps\w*|seizures?|delirious|disoriented|unresponsive|hallucinat\w*|not making (any )?sense|(stopped|not) sweating)\b"#)
        let isIll = q.has(#"\b(dizz\w*|light ?-?headed|woozy|queasy|nause\w*|throw(ing|n)? up|threw up|vomit\w*|puk\w*|cramp\w*|headache|head hurts|clammy|overheat(ed|ing)|heart is (racing|pounding)|feel(s|ing)? (sick|faint|weak|awful|terrible|ill|off|funny))\b"#)
        if isHot, isSevere {
            return say(nil, "Call 911. Confusion, slurred speech, or fainting in the heat can be heat stroke",
                       isOther ? "Until help comes, move them somewhere cool and use cool, wet cloths. Don't give them anything to drink" : "Until help comes, get somewhere cool and put cool, wet cloths on your skin")
        }
        // "I feel sick" on a hot day could be anything. "I'm dizzy" couldn't, and neither could either one after a morning on the roof.
        let isActive = q.has(#"\b(heat|hot|sun|sweat\w*|overheat\w*|outside|outdoors|working|work\w* out|mow\w*|run|running|hik\w*|roof\w*|garden\w*|yard|beach|game|practice|walk\w*|bik\w*|construction|parade|concert|dizz\w*|light ?-?headed|woozy)\b"#)
        if isHot, isIll, isActive {
            let isVomiting = q.has(#"\b(throw(ing|n)? up|threw up|vomit\w*|puk\w*)\b"#)
            return say(nil, "It could be heat exhaustion, so \(isOther ? "have them stop" : "stop") now", isOther ? "Get them somewhere cool, loosen their clothes, and give them sips of water" : "Get somewhere cool, loosen your clothes, and sip water",
                       isVomiting ? "Get medical help now, because vomiting makes it more serious" : "Get medical help if \(isOther ? "they" : "you") throw up, if it gets worse, or if it lasts more than an hour", "Confusion, slurred speech, or fainting means call 911")
        }
        guard isCold else { return nil }
        if isSevere || q.has(#"\b(very |really |so )?drows\w*\b|\b(can not|will not) (stop shivering|wake)\b"#) {
            return say(nil, "Call 911. Confusion, slurred speech, or drowsiness in the cold can be hypothermia", "Until help comes, get \(isOther ? "them " : "")somewhere warm, take off anything wet, and use blankets")
        }
        if q.has(#"\b(numb|frostbit\w*|can not feel|tingling|waxy|turn(ed|ing) white)\b"#), q.has(#"\b(fingers?|toes?|hands?|feet|foot|nose|ears?|face|cheeks?|skin)\b"#), q.has(#"\b(is|are|am|feels?|got|gone|went|can not|turn(ed|ing))\b"#) {
            return say(nil, "Numb skin can be frostbite, so go inside and get it checked", "Until then, warm it in warm water, not hot. Don't rub it, and don't use a heating pad or a stove")
        }
        if q.has(#"\bshiver\w*\b"#) { return say(nil, "Shivering is an early sign of hypothermia, so get somewhere warm and into dry clothes now", "Confusion, slurred speech, or drowsiness means call 911") }
        return nil
    }

    // MARK: Food and floods

    /// "How long can the potato salad sit out?" The USDA's rule is 2 hours, or 1 above 90°F.
    private func food() -> Reply? {
        guard q.has(#"\b(food|leftovers|potato salad|pasta salad|deviled eggs|burgers|chicken|turkey|ham|shrimp|seafood|sushi|mayo\w*|dips?|cheese|charcuterie|cake|cheesecake|buttercream|dessert|milk|groceries)\b"#),
              q.has(#"\b(sit|sitting|left|leave|leaving|stay|keep|be|last|hold up|set)\b.*\b(out|outside|outdoors|in the (sun|heat)|on the (porch|deck|patio|table|counter|balcony))\b|\bmelt\w*\b"#),
              !q.has(#"\b(dogs?|cats?|deliver\w*|cook\w*|grill\w*|eat|dinner|lunch|picnic basket)\b"#) else { return nil }
        let p = span, temps = v.hours(p.start, p.end).map(\.temperature)
        guard let low = temps.min(), let high = temps.max() else { return nil }
        let range = "It's \(v.temps(low, high)) \(p.phrase)"
        if f(high) <= 40 { return say(low <= 0 ? .maybe : .yes, "\(range), about as cold as a fridge\(low <= 0 ? ", but it can freeze" : "")", "Keep it out of the sun and closed up") }
        if f(high) < 70 { return say(.no, "\(range), and chilled food is only safe for about 2 hours above \(mark(40))", "On ice in a cooler it keeps longer") }
        let melts = q.has(#"\b(cake|cheesecake|buttercream|dessert|melt\w*)\b"#) && f(high) >= 75 ? "Frosting softens in that, so keep it inside or on ice until it's time" : nil
        return say(nil, "No more than 2 hours, or 1 hour once it's above \(mark(90))", range, melts ?? "Past that, throw it out. On ice in a cooler it keeps longer")
    }

    /// "Could anything flood us this week? I'm in a basement apartment." Basements fill first and fastest.
    private func basementHome() -> Reply? {
        guard q.has(#"\b(basement|cellar|garden level|below[- ]ground) (apartment|apt|unit|bedroom|studio|room|place)\b|\b(live|living|sleep\w*|stay\w*|bedroom is|apartment is|room is) (down )?in (a |the |my |our |his |her )?(basement|cellar)\b"#),
              q.has(#"\b(flood\w*|water|rain\w*|storm\w*|safe|wet|leak\w*|worr\w*|ok|okay)\b"#) else { return nil }
        let act = "If a Flash Flood Warning goes out, go to a higher floor right away. Don't wait until you see water"
        let p = q.period ?? ahead
        if let alert = v.report.activeAlerts(at: v.now).first(where: { $0.event.lowercased().contains("flood") }) { return say(.yes, alertLine(alert), act) }
        guard let wet = spells(in: p).filter({ !$0.isFrozen }).max(by: { strength($0) < strength($1) }) else { return say(.unlikely, looks("dry", p), act) }
        let isRisky = wet.rainMM >= 25 || wet.kind == .storms || !wet.isSized
        return say(!isRisky ? .unlikely : wet.rainMM >= 50 ? .yes : .maybe, tell(wet, p), v.heaviest(shown(wet, p)).map { "The heaviest of it is \($0)" }, act)
    }

    private func lightning() -> Reply? {
        // "In the storm" counts when the storm has thunder in it.
        let named = q.has(#"\b(thunder\w*|lightning)\b"#), storms = spells(in: q.period ?? ahead).first { $0.kind == .storms }
        // "How long after thunder do we have to keep the kids out of the pool?"
        if named, q.has(#"\b(how (long|soon|many minutes)|when|wait)\b"#), q.has(#"\b(after|since|wait|safe|back (in|out|outside)|out of the)\b"#),
           !q.has(#"\b(will|is|are|when does|how long (does|will|is|are)) (the |it |there |this )?(be |still |going to |supposed to )*(thunder\w*|lightning|last|end|stop|start|over)\b"#) {
            return say(nil, "30 minutes after the last thunder", "Start the count over each time you hear it, and stay inside until then", underway.flatMap { $0.kind == .storms ? whenItEnds : nil })
        }
        // "Just heard thunder, can the kids stay in the pool?" It's close enough already.
        if q.has(#"\b(hear\w*|heard|saw|seen|seeing|there is|there was|getting)\b( \w+){0,3} (thunder\w*|lightning)\b|\b(thunder|lightning)\b( \w+){0,2} (outside|nearby|close|overhead|in the distance|right now|rumbling|started|starting)\b"#),
           !q.has(#"\b(will|going to|when|supposed to|chance|expect\w*)\b( \w+){0,4} (thunder\w*|lightning)\b"#) {
            let isGoingIn = q.has(#"\b(should|need|have|better|time to)\b.*\b(go|come|get|bring|take|call|move|head|clear|pull)\b.*\b(in|inside|indoors|out of|home)\b"#)
            let act = "Go inside, and stay there until 30 minutes after the last thunder"
            if isGoingIn { return Reply(text: "\(q.isYesNo ? "Yes. " : "")If you can hear thunder, lightning can reach you. \(act).", yes: q.isYesNo ? true : nil) }
            return never("", "If you can hear thunder, lightning can reach you", act)
        }
        guard named || storms != nil, q.has(#"\b(safe|ok|okay|can|could|should|dangerous|risky|bad)\b"#),
              q.has(#"\b(during|in|if|when|while|with|through|under)\b( \w+){0,6} (thunder\w*|lightning|storms?|storming)\b"#),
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
                   active == nil ? noAlert("tornado watch or warning") : nil)
    }

    /// "Should my dad be out shoveling? He's 74."
    private func shoveling() -> Reply? {
        guard said(#"\bshovel\w*\b"#), said(#"\b(stents?|cardiolog\w*|surgery|along|out of shape|safe|dangerous|risky|ok|okay|heart|elderly|older|old|pregnant|dad|father|mom|mother|grand\w+|husband|wife|parents?|bad back|[6-9]\d)\b"#) else { return nil }
        let p = q.period ?? ahead
        let snow = v.spells(p.start, p.end).filter { $0.isFrozen && $0.chance >= ForecastVoice.possible }.max { $0.snowCM < $1.snowCM }
        if said(#"\b(?:heart|stents?|bypass|pacemaker|cardiolog\w*|blood pressure|surgery|stroke|pregnan\w*|months along|doctor (?:said|says|told))\b"#) {
            return refuse("", "Shoveling is hard on the heart, and worse in the cold, so leave it to someone else, even if it's only a little", snow.map { all in v.says(whole(all), chance: all.chance) + (v.amount(all).map { ", with \($0)" } ?? "") })
        }
        return say(nil, snow.map { all in v.says(whole(all), chance: all.chance) + (v.amount(all).map { ", with \($0)" } ?? "") } ?? "There's no snow in the forecast \(q.period?.phrase ?? horizon)",
                   "Shoveling is hard on the heart, so anyone with heart trouble, high blood pressure, or little regular exercise should leave it to someone else")
    }

    /// "Grandma has no AC, will she be ok?", "our furnace is out, how cold will it get?"
    private func homeHeat() -> Reply? {
        let ac = #"(ac|a/c|air ?condition\w*|power)"#, heat = #"(heat pump|heat|heating|heater|furnace|boiler|power)"#, out = #"( (is|are|has been|just|went|has|still))* (out|off|broken?|broke|down|died|dead|not working|quit)\b"#
        // The whole message counts here: "she has no AC, but she's used to it. No need to drive over?"
        func has(_ pattern: String) -> Bool { q.has(pattern) || said(pattern) }
        func lost(_ thing: String) -> Bool { has(#"\b(no|without|lost|((does|do|did) not|doesn't|don't|didn't) have)( \w+)? "# + thing + #"\b"#) || has(#"\b"# + thing + out) }
        // "My dad is 79 and won't run his AC."
        let isRefusing = q.has(#"\b(will not|refuses? to|does not|never|hates? to|does not like to) (run|use|turn on|put on)( (his|her|their|the|an?|any))? (ac|a/c|air ?condition\w*)\b|\b(only|just) (has|have|uses?|using|got) (a |the )?(box |ceiling |window )?fans?\b"#) && !q.has(#"\bturn(ing)?( \w+){0,2} (ac|a/c|air ?condition\w*)? ?off\b"#)
        let isOut = (lost(ac) || lost(heat)) && !q.has(#"\b(if|when|car|truck)\b|\bturn(ing)?( \w+){0,2} (ac|a/c|air ?condition\w*|heat)? ?off\b"#)
        guard q.has(#"\b(ok|okay|safe|fine|dangerous|risky|worr(y|ied)|survive|bad|too (hot|cold)|how (hot|warm|cold))\b"#) || isRefusing || isOut, lost(ac) || lost(heat) || isRefusing, !q.has(#"\b(lose|will (the|my|our) (power|electricity)|outages?)\b"#) else { return nil }
        var p = span
        // "This afternoon", asked in the evening.
        if p.end <= v.now.addingTimeInterval(1800) { p = AskPeriod(shape: .hours, start: v.now, end: v.now.addingTimeInterval(6 * 3600), name: "in the next few hours") }
        // No heat in the house: the night ahead matters as much as the day named.
        if lost(heat), !lost(ac), p.start > v.now, p.start < v.start(ofDay: 2) { p.start = v.now }
        // Living without air conditioning is about the next few days, not tonight.
        let isDays = (lost(ac) || isRefusing) && (q.period == nil || isRefusing)
        if isDays { p = AskPeriod(shape: .days, start: v.now, end: v.start(ofDay: min(3, (v.lastDay.map(v.offset) ?? 0) + 1)), name: "the next few days") }
        // A night's heat is what's left at bedtime, not the evening before it.
        if p.isNight { p.start = max(p.start, v.time(day: v.offset(p.start), hour: 21)) }
        let feels = v.hours(p.start, p.end).map { ($0, $0.apparentTemperature ?? $0.temperature) }
        guard let hottest = feels.max(by: { $0.1 < $1.1 }), let coldest = feels.min(by: { $0.1 < $1.1 }) else { return nil }
        if lost(ac) || isRefusing, f(hottest.1) >= 90 {
            let nights = isDays ? "The nights only get down to \(v.temp(coldest.0.temperature)), and a room without air conditioning stays warmer than that" : nil
            let isOther = q.isTender || q.has(#"\b(he|she|they|him|her|mom|dad|mother|father|parents?|grand\w+|neighbor|aunt|uncle)\b"#)
            let leansBad = isRisky || q.asksTrouble || q.has(#"\benough (that|to|for)\b"#), leansFine = q.asksFine || q.has(#"\b(can|could|may) (i|we|he|she|they)\b"#)
            return say(q.isChoice ? nil : leansBad ? .yes : leansFine ? .no : nil, "It could be dangerous. It feels like \(v.temp(hottest.1)) around \(v.at(hottest.0.time))", nights,
                       "A fan won't prevent heat illness in that, so \(isOther ? "get them" : "spend the hottest hours") somewhere with air conditioning, like a library or a cooling center",
                       isOther ? "Check on them at least twice a day" : nil)
        }
        if lost(ac), p.isNight, f(coldest.0.temperature) >= 70 {
            return say(q.isChoice ? nil : isRisky ? .maybe : .unlikely, "It feels like \(v.temp(hottest.1)) around \(v.at(hottest.0.time)), and the low is only \(v.temp(coldest.0.temperature))", "A room without air conditioning usually stays warmer than that",
                       q.isTender ? "Heat is harder on babies and older people, so a room with air conditioning is safer" : nil)
        }
        if lost(heat), coldest.0.temperature <= 4.5 {
            return say(nil, "It drops to \(v.temp(coldest.0.temperature)) around \(v.at(coldest.0.time)), so have a warm place to go",
                       "Never heat a home with an oven, a grill, or a generator indoors. They give off carbon monoxide")
        }
        return nil
    }

    /// "I'm 7 months pregnant. Will the subway platform be ok at rush hour?" Heat illness comes on sooner in pregnancy.
    private func pregnancy() -> Reply? {
        guard q.has(#"\b(pregnant|pregnancy|trimester)\b"#), !q.has(Self.clothes) else { return nil }
        let p = span, hours = v.hours(p.start, p.end)
        guard let hottest = hours.max(by: { ($0.apparentTemperature ?? $0.temperature) < ($1.apparentTemperature ?? $1.temperature) }) else { return nil }
        let feel = hottest.apparentTemperature ?? hottest.temperature
        guard f(feel) >= 88 else { return nil }
        // "Which days should I work from home?"
        if q.has(#"\b(which|what) days?\b"#) {
            let bad = v.dailies(v.now, ahead.end).compactMap { day in v.hours(max(v.now, day.date), day.date.addingTimeInterval(86_400)).map { $0.apparentTemperature ?? $0.temperature }.max().flatMap { f($0) >= 95 ? "\(v.day(day.date)) (feels like \(v.temp($0)))" : nil } }
            if !bad.isEmpty { return say(nil, Self.list(bad), "Heat illness can come on sooner in pregnancy, so on days you do go out, carry water and rest somewhere cool. Get medical care right away if you feel dizzy, sick, or overheated", alertNote(after: v.now)) }
        }
        return say(nil, "\(f(feel) >= 100 ? "Better to skip it, or move it inside" : "Go easy"). It feels like \(v.temp(feel)) around \(v.at(hottest.time))\(q.has(#"\b(subway|platforms?|station)\b"#) ? ", and a subway platform can be hotter still" : "")",
                   "Heat illness can come on sooner in pregnancy, so carry water and rest somewhere cool. Get medical care right away if you feel dizzy, sick, or overheated", alertNote(after: p.start))
    }

    /// "My son has asthma. Is soccer ok tonight?" From an index of 101 the air is a reason of its own.
    private func asthma() -> Reply? {
        guard q.has(#"\b(asthma\w*|inhalers?|copd|emphysema|(lung|breathing|respiratory) (condition|disease|problems?|trouble|issues?)|trouble breathing)\b"#) else { return nil }
        guard let air = v.report.airQuality else {
            // No air quality in this forecast. The cold is still worth a word.
            let hours = v.hours(span.start, span.end).map { $0.apparentTemperature ?? $0.temperature }
            guard let low = hours.min(), f(low) < 40, let reply = activity() else { return nil }
            return Reply(text: "\(reply.text) Cold, dry air can set off asthma, so loosely cover the nose and mouth with a scarf and keep a quick-relief inhaler handy.", yes: reply.yes)
        }
        let p = span, index = worstAir(p) ?? air.usAQI
        // The Lung Association's advice for cold, dry air.
        let coldest = v.hours(p.start, p.end).map { $0.apparentTemperature ?? $0.temperature }.min() ?? 20
        let cold = f(coldest) < 40 && !q.has(#"\bair (quality|ok|okay)\b"#) ? "Cold, dry air can set off asthma, so loosely cover the nose and mouth with a scarf and keep a quick-relief inhaler handy" : nil
        let words = "The air quality index is \(index) (\(AirQuality.category(index))) \(p.shape == .now || q.period == nil ? "right now" : p.phrase)"
        let wet = spells(in: p).first { $0.isLikely && $0.kind == .storms }.map { tell($0, p) }
        guard index > 100 else {
            // Good air leaves only the weather to answer for.
            guard let reply = activity() ?? airQuality() else { return nil }
            return reply.text.contains("air quality index") ? reply : Reply(text: "\(reply.text) \(cold ?? words).", yes: reply.yes)
        }
        return say(nil, index <= 150 ? "Keep it short and easy" : "Better to do it inside, or on another day", words + ", which is hard on \(q.has(#"\basthma"#) ? "asthma" : "the lungs")", wet,
                   "Keep a quick-relief inhaler handy, take breaks, and stop for coughing or shortness of breath", alertNote(after: p.start))
    }

    /// "Should I worry about frostbite?" The weather service's chart gives it about 30 minutes at a wind chill of -20°F.
    private func frostbite() -> Reply? {
        guard q.has(#"\bfrost ?bit\w*\b"#) else { return nil }
        let p = q.period ?? ahead, hours = v.hours(p.start, p.isNight ? max(p.end, v.time(day: v.offset(p.end), hour: 9)) : p.end)
        guard let coldest = hours.min(by: { ($0.apparentTemperature ?? $0.temperature) < ($1.apparentTemperature ?? $1.temperature) }) else { return nil }
        let feel = coldest.apparentTemperature ?? coldest.temperature
        guard feel <= 0 else { return say(.no, "The coldest it feels is \(v.temp(feel)), around \(v.at(coldest.time))") }
        return say(f(feel) <= -18 ? .yes : f(feel) <= 0 ? .maybe : .unlikely, "The coldest it feels is \(v.temp(feel)), around \(v.at(coldest.time))",
                   "Bare skin can freeze in about 30 minutes at \(mark(-20))\(f(feel) <= 15 ? ", so cover your face, ears, and hands" : "")")
    }

    /// "Do I need to worry about my grandfather going out Saturday?" The cold and the heat are both harder on some people.
    private func frail() -> Reply? {
        guard q.isTender, q.isYesNo, !q.has(Self.clothes), q.has(#"\b(ok|okay|safe|fine|worry|worried|dangerous|risky|too (hot|cold))\b"#), q.has(#"\b(go|goes|going|be|being|get|getting|take|taking|head|sit|sitting|stay) (\w+ )?(out|outside)\b|\bwalk\w*\b"#) else { return nil }
        let p = span, hours = v.hours(p.start, p.end).filter { p.shape != .day || (8..<21).contains(v.hour($0.time)) }
        let feels = hours.map { $0.apparentTemperature ?? $0.temperature }
        guard let low = feels.min(), let high = feels.max(), spells(in: p).first(where: \.isLikely) == nil else { return nil }
        let range = "It feels like \(v.temps(low, high)) \(p.phrase)"
        if f(high) >= 88 { return say(nil, "Better to go early or stay in the shade", range, "Heat is harder on some people, so keep it short, drink water, and rest somewhere cool", alertNote(after: p.start)) }
        if f(high) < 40 { return say(nil, "Fine for a short time, bundled up", range, slick(in: p) ?? "Cold is harder on some people, so wear a hat, gloves, and layers, and come in at the first shiver") }
        return nil
    }

    /// "Is it safe to be out in this heat?" The weather service asks for extreme caution from a heat index of 90°F
    /// and calls 103°F dangerous.
    private func exposure() -> Reply? {
        if let reply = frostbite() ?? frail() { return reply }
        guard q.has(#"\b(safe|unsafe|dangerous|risky)\b"#), q.has(#"\b(outside|outdoors|(be|being|go|going|stay|staying) out|in (this|the) (heat|cold))\b"#),
              !q.has(#"\b(leav\w*|left|keep|store|ladder|roof|fire|driv\w*|bike|plants?)\b"#) else { return nil }
        let p = span
        let hours = v.hours(p.start, p.end)
        func feels(_ hour: HourlyForecast) -> Double { hour.apparentTemperature ?? hour.temperature }
        guard let hottest = hours.max(by: { feels($0) < feels($1) }), let coldest = hours.min(by: { feels($0) < feels($1) }) else { return nil }
        func answer(_ safe: Verdict, _ sentences: String?...) -> Reply {
            say(isRisky || q.has(#"\bunsafe\b"#) ? safe.opposite : safe, (sentences + [alertNote(after: p.start)]).compactMap { $0 }.map(Self.sentence).joined(separator: " "))
        }
        let hot = "It feels like \(v.temp(feels(hottest))) around \(v.at(hottest.time))", cold = "It feels like \(v.temp(feels(coldest))) around \(v.at(coldest.time))"
        let wet = spells(in: p).first { $0.isLikely && ($0.kind == .storms || $0.kind == .ice) }.map { tell($0, p) }
        // What's happening now comes before what the afternoon will feel like.
        if let wet, underway?.kind == .storms, p.start <= v.now { return answer(.no, "Not while it's storming", wet, "Stay inside until 30 minutes after the last thunder") }
        if f(feels(hottest)) >= 103 { return answer(.no, "\(hot), which is dangerous", "Keep it short, drink water, and rest in the shade", wet) }
        if let wet { return answer(.no, "Not while it's storming", wet) }
        if f(feels(hottest)) >= 90 { return answer(.maybe, hot, "Drink water and take breaks in the shade") }
        if f(feels(coldest)) <= -10 { return answer(.no, "\(cold), cold enough for frostbite", "Cover all your skin and keep it short") }
        if f(feels(coldest)) <= 20 { return answer(.yes, "\(cold), so cover up and don't stay out long") }
        return answer(.yes, dayLine(p))
    }
}
