import Foundation

/// What to do about the weather: what to wear, when to go out, whether to drive, and what to do around the house.
extension ForecastReplies {
    func f(_ celsius: Double) -> Double { celsius * 1.8 + 32 }
    /// A temperature that comes from the advice, not the forecast, in the units the person reads.
    func mark(_ fahrenheit: Double) -> String { v.temp((fahrenheit - 32) / 1.8) }

    // MARK: Activities

    struct Activity {
        /// Finishes "good for …".
        var name: String
        var pattern: String
        /// Below this temperature (°F) it doesn't work at all. Merely cold is a warning, not a no.
        var floor: Double = -100
        /// Below this one it's a maybe: the on-device model's guess at how warm a plan needs to be.
        var comfort: Double = -100
        /// The feels-like temperature (°F) that rules it out: lower for hard effort. The weather service asks for
        /// extreme caution from 90 and calls 103 dangerous.
        var ceiling: Double = 100
        /// The feels-like temperature (°F) that suits it best.
        var ideal: Double = 65
        /// The strongest gust (mph) it can take.
        var gust: Double = 35
        var needsDaylight = false
        var needsDark = false
        /// Clouds spoil it, as with stars.
        var needsClear = false
        /// When people do it, for a question that names a day but no time.
        var usual = 8..<20
        /// Hours it takes, and hours that have to stay dry afterwards.
        var length = 1
        var dryAfter = 0
        var wantsSnow = false
        /// Why the floor matters, when it does. "%@" stands for the floor itself.
        var need = ""
        /// " for a picnic", or nothing for a plan without a name.
        var forIt: String { name.isEmpty ? "" : " for \(name)" }
    }

    static let activities: [Activity] = [
        Activity(name: "painting outside", pattern: #"\b(paint\w*|stain(ing)?|seal(ing)? the)\b"#, floor: 50, ceiling: 90, ideal: 68, gust: 25, needsDaylight: true, length: 4, dryAfter: 12, need: "most paint needs %@ or more"),
        Activity(name: "washing the car", pattern: #"\bwash\w* (my |the |our |a )?(car|truck|suv|van)\b|\bcar ?wash\b|\b(car|truck|suv|van) (washed|waxed|detailed)\b|\b(wax|detail)\w* (my |the |our )?(car|truck)\b"#, floor: 34, ceiling: 105, ideal: 65, gust: 40, needsDaylight: true, length: 1, dryAfter: 24, need: "water would freeze on the car"),
        Activity(name: "pouring concrete", pattern: #"\b(concrete|cement|mortar|asphalt|blacktop)\b"#, floor: 40, ceiling: 92, ideal: 62, gust: 30, needsDaylight: true, length: 4, dryAfter: 24, need: "concrete needs %@ or more to set"),
        Activity(name: "driving with the top down", pattern: #"\btop (down|off)\b|\bconvertible\b"#, floor: 55, ceiling: 98, ideal: 74, gust: 35, need: "that's cold with the top down"),
        Activity(name: "stargazing", pattern: #"\b(stargaz\w*|telescope|meteors?|milky way|constellations?|northern lights|aurora|eclipse|astronomy)\b"#, ideal: 60, needsDark: true, needsClear: true, usual: 17..<24),
        Activity(name: "looking at the lights", pattern: #"\b(look\w*|see(ing)?|view\w*|drive around|tour\w*)\b.*\b(lights|light display)\b"#, ideal: 45, needsDark: true, usual: 17..<22),
        Activity(name: "decorating outside", pattern: #"\b(hang\w*|put\w*|string\w*|install\w*|tak(e|ing) down|do(ing)?) .*\b(lights|decorations|inflatables?|wreath|garland)\b|\bdecorat(e|ing)\b"#, ideal: 55, gust: 25, needsDaylight: true, length: 2),
        Activity(name: "swimming", pattern: #"\b(swim\w*|pool)\b"#, floor: 75, ceiling: 115, ideal: 90, gust: 25, needsDaylight: true, usual: 9..<20, length: 2, need: "that's too cool for a swim"),
        Activity(name: "the beach", pattern: #"\bbeach\b"#, floor: 70, ceiling: 106, ideal: 86, gust: 25, needsDaylight: true, usual: 9..<19, length: 3, need: "that's too cool for the beach"),
        Activity(name: "sledding", pattern: #"\b(sled\w*|snowman|snowball|snow fort|tubing)\b"#, wantsSnow: true),
        Activity(name: "a balloon ride", pattern: #"\bhot[- ]air balloon\w*\b|\bballoon (ride|flight|festival)\b"#, gust: 14, needsDaylight: true, usual: 6..<20, length: 2),
        Activity(name: "flying a drone", pattern: #"\bdrones?\b"#, gust: 22, needsDaylight: true),
        Activity(name: "flying a kite", pattern: #"\bkites?\b"#, gust: 30, needsDaylight: true),
        Activity(name: "skiing", pattern: #"\b(ski|skiing|skis|snowboard\w*)\b"#, ceiling: 42, ideal: 27, gust: 35, needsDaylight: true, length: 3, wantsSnow: true),
        Activity(name: "skating", pattern: #"\b(ice |roller ?)?(skat(e|es|ing)|rollerblad\w*|skateboard\w*)\b"#, ceiling: 92, ideal: 50, gust: 30, usual: 9..<21, length: 2),
        Activity(name: "golf", pattern: #"\bgolf\w*\b"#, floor: 42, ceiling: 98, ideal: 72, gust: 25, needsDaylight: true, length: 4, need: "that's too cold for golf"),
        Activity(name: "a picnic", pattern: #"\bpicnic\b"#, floor: 52, ceiling: 97, ideal: 74, gust: 22, needsDaylight: true, usual: 10..<19, length: 2, need: "that's too cold for a picnic"),
        Activity(name: "eating outside", pattern: #"\b(eat|dine|dining|dinner|lunch|brunch|drinks|sit)( at \d+ (am|pm))?( \w+){0,2} (outside|outdoors|on (the|my|our|a) (patio|deck|porch|terrace|balcony|rooftop))\b|\b(patio|outdoor|outside|rooftop|sidewalk) (dinner|lunch|brunch|dining|drinks|seating|table|tables|seats|bar|weather|reservations?)\b"#, floor: 55, ceiling: 97, ideal: 74, gust: 22, usual: 11..<21, length: 2, need: "that's too cold to sit outside"),
        Activity(name: "camping", pattern: #"\b((?<!day )(?<!summer )(?<!sports )(?<!soccer )(?<!music )camp|camping|tent)\b(?! (?:has|bus|counsel\w*|director|group|kids))"#, floor: 35, ceiling: 96, ideal: 65, gust: 25, usual: 0..<24, length: 10, need: "that's cold for a tent"),
        Activity(name: "being on the water", pattern: #"\b(sail\w*|boat\w*|kayak\w*|canoe\w*|paddle ?board\w*|fishing|go fish)\b"#, floor: 45, ideal: 75, gust: 22, needsDaylight: true, usual: 6..<20, length: 3, need: "that's cold on the water"),
        Activity(name: "a fire outside", pattern: #"\b(fire ?pit|bonfire|campfire)\b"#, ideal: 50, gust: 18, usual: 16..<23, length: 2),
        Activity(name: "grilling", pattern: #"\b(grill\w*|bbqs?|barbe[cq]ues?|cook ?outs?|smoke (a|the|some))\b"#, ceiling: 104, ideal: 72, gust: 30, usual: 11..<21),
        Activity(name: "drying laundry outside", pattern: #"\blaundry\b|\b(hang|dry|line)\w* .*\b(clothes|wash|sheets)\b|\bclothes ?line\b"#, floor: 40, ceiling: 120, ideal: 75, gust: 35, needsDaylight: true, length: 3, need: "clothes won't dry well in that"),
        Activity(name: "mowing", pattern: #"\b(mow\w*|cut the (grass|lawn))\b"#, floor: 45, ceiling: 94, ideal: 68, gust: 35, needsDaylight: true, length: 2, need: "grass barely grows in that"),
        Activity(name: "working on a ladder", pattern: #"\b(ladders?|gutters?|(on|onto|up on) (the|my|our|a) roof|roofing|shingles|chimney)\b"#, ceiling: 92, ideal: 65, gust: 20, needsDaylight: true, length: 2),
        Activity(name: "yard work", pattern: #"\b(rak(e|ing)|leaves|yard ?work|garden(ing)?|landscap\w*|prun(e|ing))\b"#, ceiling: 94, ideal: 66, gust: 30, needsDaylight: true, length: 2),
        Activity(name: "a hike", pattern: #"\bhik\w+\b"#, ceiling: 92, ideal: 60, gust: 30, needsDaylight: true, length: 3),
        Activity(name: "a bike ride", pattern: #"\b(bike\w*|biking|bicycle|cycling)\b"#, ceiling: 94, ideal: 66, gust: 25, needsDaylight: true, length: 2),
        Activity(name: "a motorcycle ride", pattern: #"\b(motorcycle|motorbike|scooter|moped)\b"#, floor: 40, ceiling: 98, ideal: 70, gust: 30, usual: 7..<21, need: "that's cold on a motorcycle"),
        Activity(name: "errands", pattern: #"\berrands?\b|\bgrocer(y|ies)\b|\bshopping\b|\b(go|get|head|trip|pop|swing|stop) (\w+ )?(to|by) (the |a |my )?(stores?|supermarket|market|mall|bank|pharmacy|drug ?store|post office|library|target|costco|walmart|cvs|walgreens|home depot|trader joe'?s|whole foods)\b"#, gust: 45, usual: 8..<21),
        Activity(name: "a run", pattern: #"\b(run|running|jog|jogging)\b(?! (?:into|out|late|through|until|low|behind|short|away|off|over|for (?:president|office|mayor|congress))\b)"#, ceiling: 89, ideal: 52, gust: 30, usual: 6..<21),
        Activity(name: "walking the dog", pattern: #"\b(walk\w*|take|taking|let|run|play|out|outside|outdoors|potty|pee|paws|park|leave|stay|sleep\w*|keep|too \w+)\b.*\b(dogs?|pups?|puppy|doggo|chihuahua)\b|\b(dogs?|pups?|puppy|doggo|chihuahua)\b.*\b(walk\w*|out|outside|outdoors|potty|pee|paws|park|cold|hot|warm|sweater|booties|too \w+)\b"#, ceiling: 89, ideal: 62, usual: 6..<22),
        Activity(name: "the game", pattern: #"\b(tennis|soccer|baseball|football|softball|lacrosse|practice|the game|a game|tailgat\w*|pickleball)\b"#, ceiling: 95, ideal: 66, gust: 30, usual: 9..<21, length: 2),
        Activity(name: "a yard sale", pattern: #"\b(yard|garage|tag|estate|rummage) sale\b"#, ideal: 70, gust: 25, needsDaylight: true, usual: 8..<16, length: 4),
        Activity(name: "the market", pattern: #"\b(flea|farmers'?|christmas|holiday|outdoor) market\b"#, ideal: 65, gust: 30, usual: 9..<20, length: 2),
        Activity(name: "an outdoor party", pattern: #"\b(party|wedding|ceremony|reception|birthday|concert|parade|fireworks|festival|outdoor event)\b"#, floor: 45, ideal: 74, gust: 25, usual: 11..<22, length: 3, need: "that's cold for a party outside"),
        Activity(name: "caroling", pattern: #"\bcarol(s|ing|ers?)\b"#, ideal: 50, gust: 30, usual: 16..<21, length: 2),
        Activity(name: "moving", pattern: #"\b(movers|u-?haul|moving (day|truck|van|apartments?|house|boxes|furniture)|(i am|we are) moving|mov(?:e|ing) (?:in|out)(?= (?:on |this |next )?(?:\w+day|today|tomorrow|tonight|the \d))|mov(?:e|ing) "# + AskQuestion.household + #")\b"#, ceiling: 92, ideal: 62, gust: 35, usual: 8..<19, length: 4),
        Activity(name: "taking photos", pattern: #"\b(photo ?shoot|(engagement|family|holiday|outdoor|senior) (photos|pictures|portraits)|tak(e|ing) (\w+ )?(photos|pictures))\b"#, ideal: 65, gust: 22, needsDaylight: true, usual: 8..<20, length: 2),
        Activity(name: "a walk", pattern: #"\b(walk(s|ed|ing)?|stroll\w*)\b"#, ceiling: 95, ideal: 64, usual: 7..<21),
        Activity(name: "being outside", pattern: #"\b(outside|outdoors|outdoor|playground|the park|(the|petting) zoo|botanic\w* gardens?|(amusement|theme|water) park|county fair|carnival|play (out|in the|at the)|(kids?|children|toddler|son|daughter|grandkids) (\w+ ){0,4}play|recess|gone all day|stroller|(take|bring) (the |my |our )?(baby|newborn|infant|toddler|(grand)?kids?|(grand)?children) (out|outside|for))\b"#, ceiling: 97, ideal: 68)
    ]

    private func need(_ a: Activity) -> String? { a.need.isEmpty ? nil : a.need.replacingOccurrences(of: "%@", with: mark(a.floor)) }

    /// Something that stops an activity in a given hour.
    private enum Stop: Equatable { case wet, wind, cold, hot, dark, light, cloudy }

    private func stop(_ a: Activity, _ hour: HourlyForecast) -> Stop? {
        let isSnow = hour.condition.category == .snow
        if ForecastVoice.isWet(hour), !(a.wantsSnow && isSnow) { return .wet }
        if (hour.precipitationProbability ?? 0) >= 40, !a.wantsSnow { return .wet }
        if max(hour.windGust ?? 0, hour.windSpeed ?? 0) / 1.609 > a.gust { return .wind }
        if f(hour.temperature) < a.floor { return .cold }
        if f(hour.apparentTemperature ?? hour.temperature) > a.ceiling { return .hot }
        if a.needsDaylight, !hour.isDay { return .dark }
        if a.needsDark, hour.isDay { return .light }
        return a.needsClear && hour.weatherCode > 2 ? .cloudy : nil
    }

    /// How far an hour is from ideal. Lower suits it better.
    private func misfit(_ a: Activity, _ hour: HourlyForecast) -> Double {
        abs(f(hour.apparentTemperature ?? hour.temperature) - a.ideal) * 0.5 + max(0, (hour.windGust ?? 0) / 1.609 - 15) * 0.4
            + (hour.precipitationProbability ?? 0) * 0.15 + (hour.isDay ? 0 : 7) - (hour.weatherCode <= 1 && hour.isDay ? 2 : 0)
    }

    private func misfit(_ a: Activity, _ run: [HourlyForecast]) -> Double {
        run.isEmpty ? 99 : run.map { misfit(a, $0) }.reduce(0, +) / Double(run.count)
    }

    /// The hours to consider: the usual ones when only a day is named, or every hour of a named time.
    private func open(_ a: Activity, _ p: AskPeriod) -> [HourlyForecast] {
        let hours = v.hours(p.start, p.end)
        // "Tomorrow night" is an evening out, unless it's a tent.
        if p.isNight, a.usual.count < 24 { return hours.filter { v.hour($0.time) >= 17 } }
        guard p.shape == .day || p.shape == .days else { return hours }
        return hours.filter { a.usual.contains(v.hour($0.time)) }
    }

    /// Stretches long enough for the activity, with whatever has to stay dry afterwards.
    private func windows(_ a: Activity, _ hours: [HourlyForecast], needsDryAfter: Bool = true) -> [[HourlyForecast]] {
        runs(hours.filter { stop(a, $0) == nil }).compactMap { run in
            var run = run
            if needsDryAfter, a.dryAfter > 0 {
                run = run.filter { hour in
                    !v.hours(hour.time, hour.time.addingTimeInterval(Double(a.dryAfter + 1) * 3600)).contains { ForecastVoice.isWet($0) && ($0.precipitationProbability ?? 100) >= 50 }
                }
            }
            return run.count >= max(1, min(a.length, hours.count)) ? run : nil
        }
    }

    /// The best stretch of a longer window, up to four hours past the activity's own length.
    private func best(_ a: Activity, _ run: [HourlyForecast]) -> [HourlyForecast] {
        let size = min(a.length, run.count)
        guard size > 0 else { return run }
        let start = (0...(run.count - size)).min { misfit(a, Array(run[$0..<($0 + size)])) < misfit(a, Array(run[$1..<($1 + size)])) } ?? 0
        var low = start, high = start + size
        let base = misfit(a, Array(run[low..<high]))
        while high - low < size + 4 {
            let before = low > 0 ? misfit(a, run[low - 1]) : .infinity, after = high < run.count ? misfit(a, run[high]) : .infinity
            guard min(before, after) <= base + 2.5 else { break }
            if before <= after { low -= 1 } else { high += 1 }
        }
        return Array(run[low..<high])
    }

    /// Whether the question names a plan of its own, beyond being outside.
    var namesActivity: Bool { Self.activities.contains { $0.name != "being outside" && q.has($0.pattern) } }

    func activity() -> Reply? {
        // "The calmest day to clean the gutters" names its own measure, and "is it light enough to run at 6?" asks about the light.
        guard !leadsWithWeather, !asksForExtreme, !asksAboutLight else { return nil }
        // "Should I buy a bike?" and "how much are tickets?" aren't about going.
        guard !q.has(#"\b(buy\w*|sell\w*|fix\w*|repair\w*|assemble|price\w*|cheap\w*|cost|tickets?|recipes?|on tv|watch the (game|match|race))\b"#) || q.has(#"\b(outside|outdoors|sleds?)\b"#) else { return nil }
        guard var a = Self.activities.first(where: { q.has($0.pattern) }) else { return nil }
        // A day's work outside takes more than one good hour, and hard work heats people up.
        if a.name == "being outside", q.has(#"\bwork\w*\b"#) { a.length = 6; a.ceiling = 92 }
        // People ride home after dark. They need lights, not a no.
        if a.name == "a bike ride", let shape = q.period?.shape, shape != .day, shape != .days { a.needsDaylight = false }
        // "Will the snowman last?" is about the thaw.
        if a.name == "sledding", q.has(#"\b(last|survive|melt\w*|make it|still be)\b"#) { return nil }
        if q.has(Self.clothes) { return nil }
        // "What's it like outside?" and "how cold is it outside" are about the weather itself.
        if a.name == "being outside", !q.has(#"\b(play\w*|kids?|should|can|could|good|ok|okay|safe|sit|errands|recess|gone|when|best|work\w*)\b"#)
            || q.has(#"\b(nice|warm|cold|hot|how) (out|outside|is it)\b"#) { return nil }
        // A dog left out all day needs warmer weather than a dog on a walk.
        if a.name == "walking the dog", q.has(#"\b(stay|leave|left|sleep|keep|live)\b.*\b(out|outside|outdoors)\b"#) {
            var p = q.period ?? AskQuestion.day(0, v)
            // "All day" and "while I'm at work" end by evening.
            if p.shape == .day, q.has(#"\b(all day|during the day|(at|to) work|daytime)\b"#), !q.has(#"\bnight\b"#) {
                let day = v.offset(p.start), end = v.time(day: day, hour: 20)
                if end > v.now { p = AskPeriod(shape: p.shape, start: max(v.now, v.time(day: day, hour: 7)), end: end, name: p.name) }
            }
            let hours = v.hours(p.start, p.end)
            guard let coldest = hours.map(feels).min(), let warmest = hours.map(feels).max() else { return nil }
            let isBad = f(coldest) < 40 || f(warmest) > 85 || !spells(in: p).filter(\.isLikely).isEmpty
            return say(isBad ? .no : .yes, isBad ? "Bring them inside" : nil, feelsLine(hours, p), spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) })
        }
        // These two are about the danger already.
        if var reply = partyTent() ?? commute(a) ?? chilledDog(a) ?? hoursToAvoid(a) { reply.isChecked = reply.text.hasPrefix("Only for a quick trip"); return reply }
        return tooMuch(a) ?? decide(a)
    }

    /// "What hours should I keep them off the roof?" wants the bad hours, not the good ones.
    private func hoursToAvoid(_ a: Activity) -> Reply? {
        guard q.asksWhen, q.has(#"\b(keep|stay|get|pull) (\w+ )?(off|inside|indoors|away|out of)\b|\bavoid\w*\b|\bworst (time|hours?)\b"#) else { return nil }
        let start = scope(a).start, p = AskQuestion.day(v.offset(start), v)
        let hours = v.hours(start, p.end).filter(\.isDay), bad = runs(hours.filter { stop(a, $0) != nil })
        guard !bad.isEmpty else { return say(nil, "None. \(p.title) looks fine: \(conditions(hours))") }
        let hottest = hours.max { feels($0) < feels($1) }
        return say(nil, Self.list(bad.prefix(3).compactMap { run in run.first.flatMap { from in run.last.map { v.range(from.time, $0.time) } } }),
                   hottest.flatMap { f(feels($0)) > a.ceiling ? "It feels like \(v.temp(feels($0))) around \(v.at($0.time))" : nil }, spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) }, alertNote(after: start))
    }

    /// "Do we need the tent for the ceremony?" is about the rain, not about sleeping in one.
    private func partyTent() -> Reply? {
        guard q.has(#"\btents?\b"#), q.has(#"\b(wedding|ceremony|reception|party|event|guests|rent\w*|caterers?|graduation|birthday|shower|reunion)\b"#) else { return nil }
        let p = span, wet = spells(in: p).first, needs: Verdict = wet.map { $0.isLikely ? .yes : .maybe } ?? .no
        guard q.isYesNo || q.isChoice else { return nil }
        return say(q.has(#"\b(without|skip|cancel)\b"#) ? needs.opposite : needs, wet.map { v.says(shown($0, p), chance: $0.chance) } ?? looks("dry", p), feelsLine(v.hours(p.start, p.end), p),
                   v.gusty(p.start, p.end, over: 40).map { _ in "Gusts reach \(v.speed(v.wind(p.start, p.end)?.gust ?? 0)), so stake it well" })
    }

    /// "How long before it's too cold for my chihuahua?" The veterinarians give signs to go by, not a number.
    private func chilledDog(_ a: Activity) -> Reply? {
        guard a.name == "walking the dog" else { return nil }
        let isSmall = q.has(#"\b(chihuahua|yorkies?|dachshunds?|pugs?|frenchie|french bulldog|greyhounds?|whippets?|boxers?|small|little|tiny|puppy|puppies|old|older|elderly|senior|short[- ]?hair\w*|\d+[- ](pounds?|lbs?|years?))\b"#)
        let asksHowLong = !q.isYesNo && q.has(#"\btoo cold\b"#)
        guard isSmall || asksHowLong else { return nil }
        var p = asksHowLong && q.period == nil ? ahead : scope(a)
        // "How long can he be out after work?" starts then and runs into the evening.
        if asksHowLong, p.shape == .hour { p = AskPeriod(shape: .hours, start: p.start, end: p.start.addingTimeInterval(5 * 3600), name: v.offset(p.start) == 0 ? "this evening" : p.name) }
        let hours = asksHowLong || p.shape != .day ? v.hours(p.start, p.end) : open(a, p)
        guard let coldest = hours.min(by: { feels($0) < feels($1) }), f(feels(coldest)) < 40, spells(in: p).first(where: \.isLikely) == nil else { return nil }
        let care = "\(isSmall ? "Small, short-coated, and older dogs feel it most, so use a coat and head in" : "Head in") if the dog shivers, whines, or slows down"
        let limit = isSmall ? 32.0 : 20
        guard let first = hours.first(where: { f(feels($0)).rounded() <= limit }) else {
            return say(q.asksTrouble ? .no : .yes, asksHowLong ? "It doesn't get that cold \(p.phrase)" : nil, "The coldest it feels is \(v.temp(feels(coldest))), around \(v.at(coldest.time))", care)
        }
        if asksHowLong { return say(nil, first.time <= v.now ? "It already is for more than a quick trip" : "Around \(v.at(first.time)), when it feels like \(v.temp(feels(first)))", care) }
        return say(q.asksTrouble ? .yes : nil, "\(q.asksTrouble ? "For more than" : "Only for") a quick trip", "It feels like \(v.temps(hours.map(feels).min() ?? 0, hours.map(feels).max() ?? 0)) \(p.phrase)", care)
    }

    /// "Can I bike to work tomorrow?" is two rides.
    private func commute(_ a: Activity) -> Reply? {
        guard ["a bike ride", "a motorcycle ride", "a walk", "a run"].contains(a.name), q.has(#"\b(to|from|into) (work|the office|school|campus|class)\b|\bcommut\w*\b|\b(each way|both ways|there and back)\b"#),
              !q.asksWhen, !q.asksWhichDay, q.days.count < 2 else { return nil }
        let p = scope(a)
        guard p.shape == .day else { return nil }
        let day = v.offset(p.start)
        // People commute in the dark.
        var ride = a
        ride.needsDaylight = false
        func leg(_ from: Int, _ to: Int) -> [HourlyForecast] { v.hours(v.time(day: day, hour: from), v.time(day: day, hour: to + 1)).filter { $0.time > v.now } }
        func bad(_ hours: [HourlyForecast]) -> Bool { hours.filter { stop(ride, $0) != nil }.count * 2 > hours.count || hours.contains { ForecastVoice.isWet($0) } }
        func told(_ hours: [HourlyForecast], _ name: String) -> String {
            guard bad(hours), let from = hours.first?.time, let to = hours.last?.time else { return "The \(name) looks good: \(conditions(hours))" }
            return "The \(name) doesn't look good: \(why(ride, AskPeriod(shape: .hours, start: from, end: to.addingTimeInterval(1), name: day == 0 ? "today" : v.day(p.start)), hours).lowercasedFirst)"
        }
        let there = leg(7, 9), back = leg(16, 18)
        guard !there.isEmpty, !back.isEmpty else { return nil }
        let isBad = (bad(there), bad(back))
        // "Do I need to pack a change of clothes?" is about arriving soaked or sweaty.
        if q.has(#"\b(change of clothes|(extra|spare|dry) (clothes|shirt|socks|shoes|pair))\b"#) {
            let hottest = (there + back).map(feels).max() ?? 0, isWet = (there + back).contains(where: ForecastVoice.isWet)
            let wet = isWet ? spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) } : nil
            return say(isWet || f(hottest) >= 82 ? .yes : .no, f(hottest) >= 82 ? "It feels like up to \(v.temp(hottest)) on the way" : nil, wet, isWet || f(hottest) >= 82 ? nil : "Both ways look fine: \(conditions(there + back))")
        }
        return suits(isBad == (false, false) ? .yes : isBad == (true, true) ? .no : .partly, told(there, "ride in".replacingOccurrences(of: "ride", with: a.name == "a walk" ? "walk" : a.name == "a run" ? "run" : "ride")),
                     told(back, a.name == "a walk" ? "walk home" : a.name == "a run" ? "run home" : "ride home"), alertNote(after: there[0].time))
    }

    /// Whether, when, or on which day to do it, in the terms the question asks.
    func decide(_ a: Activity) -> Reply {
        // Nobody holds a winter wedding in the yard.
        if a.name == "an outdoor party", !q.has(#"\b(outside|outdoors?|backyard|yard|tent|patio|deck|park|parade|fireworks|festival)\b"#), (story(scope(a)).high ?? 20) * 1.8 + 32 < a.floor { return getThere() }
        if let first = tooLate(a) ?? waiting(a) ?? isWorthIt(a) ?? shortWait(a) { return first }
        let reply = plan(a)
        // Whether it's called off isn't Skyline's to say, only whether the weather gives a reason to.
        if q.isYesNo, q.has(#"\b(cancel\w*|postponed|rained out|rain out|called off|(get|gets|getting|be|being) called(?! (in|up|back|by|at))|delayed)\b"#), !q.has(#"\b(should|do|need|have)\b.*\b(cancel|postpone|call off)\b"#), let isGood = reply.yes {
            let rest = reply.text.replacingOccurrences(of: Self.verdictWord, with: "", options: .regularExpression)
            return Reply(text: "\(isGood ? "Probably not" : "It could be"). \(rest)", yes: isGood ? false : nil)
        }
        if q.has(AskQuestion.inOrOut) {
            let rest = reply.text.replacingOccurrences(of: Self.verdictWord, with: "", options: .regularExpression)
            return Reply(text: (reply.yes == true ? "Outside. " : reply.yes == false ? "Inside. " : "") + rest)
        }
        guard q.isYesNo, q.days.count < 2 else { return reply }
        if q.isChoice { return chosen(reply, a) }
        // "Should we postpone the game?" and "is it a bad day to paint?" are the opposite question.
        return q.asksTrouble ? flipped(reply) : reply
    }

    /// "Should I wait until Saturday to mow?" weighs today against Saturday.
    private func waiting(_ a: Activity) -> Reply? {
        guard q.has(#"\b(wait|hold off|put (it |this )?off)\b.*\b(until|till|til|for)\b"#), q.days.count == 1, let day = q.days.first, day > 0 else { return nil }
        return choose(a, [0, day])
    }

    /// "Is there any point washing the car?" Not when it's about to rain on it.
    private func isWorthIt(_ a: Activity) -> Reply? {
        guard a.dryAfter > 0, q.isYesNo, q.has(#"\b(point|worth|waste|bother\w*|pointless|sense)\b"#) else { return nil }
        let p = scope(a), wet = v.spells(p.start, p.end.addingTimeInterval(36 * 3600)).first { $0.chance >= 50 }
        guard let all = wet.map(whole), all.start.timeIntervalSince(max(p.start, v.now)) < 60 * 3600 else { return nil }
        return say(q.has(#"\b(waste|pointless)\b"#) ? .yes : .notReally, v.says(all), next(a, after: max(p.end, all.end)))
    }

    /// "What time should the crew knock off before the heat gets dangerous?", "how early do I start to beat the heat?"
    /// The weather service asks for extreme caution from a heat index of 90°F and calls 103°F dangerous.
    func beforeHeat() -> Reply? {
        guard q.has(#"\bbefore (it|the (heat|day|sun|weather|temp\w*)) (\w+ ){0,3}(hot|hotter|heat|warm|dangerous|disgusting|gross|unbearable|brutal|miserable|nasty|humid|muggy|bad|oppressive|sweltering|awful|terrible|hits|up)\b|\b(beat|before) the heat\b"#) else { return nil }
        // By the afternoon, the next cool stretch is tomorrow's.
        let day = q.period.map { v.offset($0.start) } ?? (v.hour(v.now) >= 12 ? 1 : 0)
        let hours = v.hours(v.time(day: day, hour: 5), v.time(day: day, hour: 22))
        guard let hottest = hours.max(by: { feels($0) < feels($1) }) else { return nil }
        guard let hot = hours.first(where: { f(feels($0)) >= 90 }) else {
            return say(nil, "It doesn't get that hot \(day == 0 ? "today" : v.day(v.start(ofDay: day)))", "It feels like \(v.temp(feels(hottest))) at its hottest, around \(v.at(hottest.time))")
        }
        let line = v.temp((90 - 32) / 1.8)
        let isDangerous = f(feels(hottest)) >= 103
        let peak = "It peaks at \(v.temp(feels(hottest))) around \(v.at(hottest.time))\(isDangerous ? ", which is dangerous" : "")"
        guard q.has(#"\b(start|how early|leave|head out|go|get up|wake up|begin|run|walk|hike|bike|miles)\b"#), !q.has(#"\b(knock off|finish|stop|quit|done|wrap up|end)\b"#) else {
            // Asked about danger, and there is some: when that starts, and when to start being careful.
            if q.has(#"\b(dangerous|unsafe|deadly)\b"#), let danger = hours.first(where: { f(feels($0)) >= 103 }), danger.time > hot.time {
                return say(nil, "By \(v.at(danger.time)), when it feels like \(v.temp((103 - 32) / 1.8)) or more", "It already feels like \(line) from \(v.clock(hot.time)), so plan on water and shade breaks well before that", alertNote(after: danger.time))
            }
            return say(nil, "By \(v.at(hot.time)), when it starts to feel like \(line)", peak, alertNote(after: hot.time))
        }
        // A runner covers about six miles in an hour, and a walk or a ride is usually about as long.
        func distance(_ unit: String) -> Double? { q.text.range(of: "\\b\\d+(?= ?(\(unit))\\b)", options: .regularExpression).flatMap { Double(q.text[$0]) } }
        let miles = distance("miles?|mi") ?? distance("k|km|kilomet(er|re)s?").map { $0 / 1.609 } ?? 5
        let start = hot.time.addingTimeInterval(-max(1, (miles / 6).rounded(.up)) * 3600)
        let cool = hours.first { $0.time >= start }.map { "It feels like \(v.temp(feels($0))) then" }
        let rise = v.dailies(v.start(ofDay: day), v.start(ofDay: day + 1)).first?.sunrise
        return say(nil, "Start by \(v.at(start)), because it feels like \(line) from \(v.clock(hot.time)) on", cool, peak, rise.map { "Sunrise is \(ForecastClock.time($0, v.timeZone))" })
    }

    /// "Is it safe to run at 5, or will it be too hot?" and "should we grill or order in?" take more than a yes or a no.
    private func chosen(_ reply: Reply, _ a: Activity) -> Reply {
        guard reply.yes == false else { return reply }
        let isWaiting = q.has(#"\bor (will|would|is|are|does|do|should i (wait|hold)|wait|later|too|still|hold off)\b"#)
        let what = a.name.replacingOccurrences(of: #"^an? "#, with: "the ", options: .regularExpression)
        let canSkip = what.hasPrefix("the ") || ["golf", "grilling", "mowing", "swimming", "camping", "skiing", "skating", "eating outside"].contains(what)
        return Reply(text: "\(isWaiting || !canSkip ? "Better to wait" : "Skip \(what)"). \(reply.text)")
    }

    /// "Is it too windy for a drone?", "will it be too hot for the dog?"
    private func tooMuch(_ a: Activity) -> Reply? {
        let words: [(Stop, String)] = [(.wind, "windy|gusty|breezy"), (.cold, "cold|chilly|freezing|cool"), (.hot, "hot|warm|humid|muggy"), (.wet, "wet|rainy|stormy")]
        guard q.isYesNo, !q.isChoice, let reason = words.first(where: { q.has("\\btoo (\($0.1))\\b") })?.0 else { return nil }
        let p = scope(a)
        let hours = open(a, p).filter { $0.isDay || !a.needsDaylight }
        guard !hours.isEmpty else { return nil }
        // Where merely cold isn't a no, bare skin still is: 25°F for paws, 20°F for people.
        let chill = a.name == "walking the dog" ? 25.0 : 20
        func isBad(_ hour: HourlyForecast) -> Bool {
            switch reason {
            case .wind: max(hour.windGust ?? 0, hour.windSpeed ?? 0) / 1.609 > a.gust
            case .cold: a.floor > -100 ? f(hour.temperature) < a.floor : f(feels(hour)) < chill
            case .hot: f(feels(hour)) > a.ceiling
            default: ForecastVoice.isWet(hour)
            }
        }
        let bad = hours.filter(isBad)
        let fact: String? = switch reason {
        case .wind: v.wind(p.start, p.end).map { "\($0.gust / 1.609 > a.gust ? "Gusts reach" : "Gusts only reach") \(v.speed($0.gust))\($0.gustAt.map { " around \(v.at($0))" } ?? "")" }
        case .cold: hours.min { feels($0) < feels($1) }.map { "It feels like \(v.temp(feels($0))) around \(v.at($0.time))" }
        case .hot: hours.max { feels($0) < feels($1) }.map { "It feels like \(v.temp(feels($0))) around \(v.at($0.time))" }
        default: spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) } ?? looks("dry", p)
        }
        // A five-month-old feels 42°F more than whoever is pushing the stroller.
        let care = q.isTender && reason == .cold && f(hours.map(feels).min() ?? 20) < 50 ? "Dress them warmly" : nil
        guard !bad.isEmpty else { return say(.no, fact, care) }
        let good = windows(a, hours).map { best(a, $0) }.max { $0.count < $1.count }
        return say(bad.count * 2 >= hours.count || good == nil ? .yes : .partly, fact, good.map { "\(span($0)) is better: \(conditions($0))" } ?? next(a, after: p.end), reason == .hot ? alertNote(after: p.start) : nil)
    }

    func flipped(_ reply: Reply) -> Reply {
        var out = reply
        if reply.text.hasPrefix("Yes.") { out = Reply(text: "No." + reply.text.dropFirst(4), yes: false, isSpecific: reply.isSpecific) }
        for word in ["No.", "Probably not.", "Not really."] where reply.text.hasPrefix(word) { out = Reply(text: "Yes." + reply.text.dropFirst(word.count), yes: true, isSpecific: reply.isSpecific) }
        return out
    }

    /// "Will the snow be over by the time I drive to work?" and "will it rain during my walk?" ask about the weather,
    /// not the plan. "Will the snow delay my flight?" asks about the plan.
    var leadsWithWeather: Bool {
        // "Is it windy at the beach today?", "how cold will it be for my run?" But "is it warm enough to swim?" is about the swim.
        if q.has(#"^ (?:is|will|was|how)\b(?: (?:it|the weather|going to|be|get|really|very|that|super|gonna))* (windy|breezy|gusty|sunny|cloudy|hot|cold|warm|cool|chilly|humid|muggy|foggy)\b(?! enough)"#), !q.has(#"\btoo\b"#) { return true }
        let weather = #"\b(rain\w*|snow(ing|s|y)?|storm\w*|thunder\w*|showers?|hail|sleet|icy|slippery|slick)\b"#
        guard let first = q.text.range(of: weather, options: .regularExpression) else { return false }
        if q.has(#"\b(delay\w*|affect\w*|ruin\w*|mess|impact\w*|cancel\w*|slow|snow day|get in the way|problem)\b"#) { return false }
        let plans = [#"\b(should|can|could|may|driv\w*|flight|fly\w*|commute|travel\w*|walk\w*|run|party|game|picnic|golf|bike|hike|school|work|roads?|airport|trip)\b"#] + Self.activities.map(\.pattern)
        return plans.compactMap { q.text.range(of: $0, options: .regularExpression)?.lowerBound }.min().map { first.lowerBound < $0 } ?? true
    }

    private func plan(_ a: Activity) -> Reply {
        if q.days.count >= 2, q.period?.shape != .days { return choose(a, q.days) }
        if a.name == "sledding" { return sledding() }
        if q.asksWhichDay || (q.period?.shape == .days && !q.asksWhen) { return bestDay(a) }
        return q.asksWhen || q.has(#"\bnow or\b|\bor (later|wait)\b"#) ? bestTime(a) : yesOrNo(a)
    }

    /// Plans asked about after the day's usual hours mean tomorrow.
    private func scope(_ a: Activity) -> AskPeriod {
        if let p = q.period { return p }
        let today = AskQuestion.day(0, v, isNamed: false)
        let hours = v.hours(today.start, today.end)
        let isOver = a.needsDaylight ? !hours.contains(where: \.isDay) : open(a, today).isEmpty
        // "Can I go for a run?" at 11 PM means now.
        if isOver, q.isYesNo, ["a run", "a walk", "walking the dog"].contains(a.name) { return AskPeriod(shape: .now, start: v.now, end: v.now.addingTimeInterval(2 * 3600), name: "right now", isNamed: false) }
        return isOver && !hours.isEmpty ? AskQuestion.day(1, v, isNamed: false) : today
    }

    /// "Is it too late to go for a walk?" is about the light, and whatever is falling.
    private func tooLate(_ a: Activity) -> Reply? {
        guard q.has(#"\btoo late\b"#), q.period == nil || q.period?.shape == .now, let sunset = v.dailies(v.now, v.start(ofDay: 1)).first?.sunset else { return nil }
        let hours = Array(v.hours(v.now, v.now.addingTimeInterval(2 * 3600)))
        if hours.contains(where: { stop(a, $0) == .wet }), let wet = spells(in: AskPeriod(shape: .hours, start: v.now, end: v.now.addingTimeInterval(2 * 3600), name: "")).first { return say(.yes, v.says(whole(wet), chance: wet.chance), next(a, after: v.now.addingTimeInterval(2 * 3600))) }
        let isLight = sunset > v.now.addingTimeInterval(1800), clock = ForecastClock.time(sunset, v.timeZone)
        return say(isLight ? .no : a.needsDaylight ? .yes : nil, isLight ? "It's light until about \(clock)" : v.report.current.isDay ? "Sunset is at \(clock)" : v.now < sunset ? "It isn't light yet" : "It's already dark, since sunset was at \(clock)",
                   "It's \(conditions(hours))")
    }

    /// "Can I walk the dog now?" in rain that's about to stop.
    private func shortWait(_ a: Activity) -> Reply? {
        guard q.isYesNo, !q.isChoice, q.period == nil || q.period?.shape == .now, let wet = underway, case .stops(let end)? = v.soon else { return nil }
        // The column the rain stops in still counts as wet.
        let after = Array(v.hours(end.addingTimeInterval(3600), end.addingTimeInterval(4 * 3600)).prefix(max(1, a.length)))
        guard !after.isEmpty, after.allSatisfy({ stop(a, $0) == nil }) else { return nil }
        return say(nil, "Give it about \(Nowcast.minutes(until: end, now: v.now)) minutes", "\(v.fallingNow(wet)) now, but it should stop by then", "After that it's \(conditions(after))", caution(a, after), alertNote(after: end))
    }

    private func yesOrNo(_ a: Activity) -> Reply {
        let p = scope(a)
        // "Can we eat outside tonight?" at 11 PM is past the usual hours, but the night isn't over.
        let usual = open(a, p), hours = usual.isEmpty ? Array(v.hours(p.start, p.end).prefix(3)) : usual
        guard !hours.isEmpty else { return dayOnly(a, p) }
        let all = windows(a, hours)
        // "Should I go for a run?" means now, if now works.
        guard let pick = all.first(where: { $0[0].time <= v.now }) ?? all.min(by: { misfit(a, best(a, $0)) < misfit(a, best(a, $1)) }) else { return refuse(a, p, hours) }
        // "Can I go for a run?" means now, and it's pouring. A later window is still worth knowing.
        if q.period == nil, pick[0].time > v.now.addingTimeInterval(2 * 3600), let first = hours.first, first.time <= v.now.addingTimeInterval(3600), let wet = underway, stop(a, first) == .wet {
            return say(nil, "Not right now", v.says(wet), "After that, \(span(pick)) looks good: \(conditions(pick))", caution(a, pick), alertNote(after: pick[0].time))
        }
        let isAll = pick.count >= (a.needsDaylight ? hours.filter(\.isDay) : hours).count
        let isNow = pick[0].time <= v.now && !isAll
        let lead: String
        if isNow, pick.count <= 3 { lead = "Now is good\(a.name == "being outside" ? "" : a.forIt): \(conditions(pick))" } else {
            let when = isAll ? p.title.replacingOccurrences(of: "At ", with: "") : span(pick)
            lead = "\(when) looks good\(a.name == "being outside" ? "" : a.forIt): \(conditions(pick))"
        }
        // Dry for now, but not for as long as it should be.
        if a.dryAfter > 0, let open = windows(a, hours, needsDryAfter: false).first(where: { $0.contains(pick[0]) }), pick.count * 2 < open.count,
           let wet = v.spells(pick[0].time, pick[0].time.addingTimeInterval(Double(a.dryAfter + 14) * 3600)).first(where: { $0.chance >= 50 }) {
            return say(.maybe, "It's dry until \(v.at(whole(wet).start)), but then \(v.says(whole(wet), chance: wet.chance).lowercasedFirst)", next(a, after: max(p.end, whole(wet).end)))
        }
        let again = isNow ? all.drop { $0 != pick }.dropFirst().first.map { "It's dry again from \(v.at($0[0].time))" } : nil
        // Dry, but colder than anyone would call good. A night out lasts through its coldest hour.
        let feel = pick.map(feels)
        let isBitter = a.floor < 0 && !a.wantsSnow && f((p.isNight ? feel.min() : feel.max()) ?? 10) < 22
        if isBitter || f(pick.map(\.temperature).max() ?? 0) < a.comfort { return say(.maybe, "\(isAll ? p.title : span(pick)) is \(conditions(pick))", caution(a, pick), isAll ? nil : around(a, pick, p)) }
        let water = q.has(#"\bsafe\b"#) && ["swimming", "the beach", "being on the water"].contains(a.name) && !q.has(#"\bpool\b"#) ? "Currents and water quality aren't in this forecast, so check locally" : nil
        var reply = say(.yes, lead, caution(a, pick), lights(a, pick), isAll && a.dryAfter == 0 ? nil : around(a, pick, p), again, airNote(a, pick), alertNote(after: pick[0].time), snowNote(a), water)
        if !isAll { reply.window = AskPeriod(shape: .hours, start: pick[0].time, end: pick[pick.count - 1].time.addingTimeInterval(3600), name: "from \(v.range(pick[0].time, pick[pick.count - 1].time))") }
        return reply
    }

    /// "9 AM to 3 PM today", or "now until 3 PM today".
    private func span(_ run: [HourlyForecast]) -> String {
        guard let from = run.first?.time, let to = run.last?.time else { return "" }
        if from <= v.now { return from == to ? "right now" : "now until \(v.at(to))" }
        return v.range(from, to)
    }

    /// "dry, cloudy, 42 to 46°F, light wind".
    func conditions(_ hours: [HourlyForecast]) -> String {
        let temps = hours.map(\.temperature)
        let low = temps.min() ?? 0, high = temps.max() ?? 0
        let gust = hours.compactMap(\.windGust).max() ?? hours.compactMap(\.windSpeed).max() ?? 0
        let isDry = !hours.contains(where: ForecastVoice.isWet)
        return [isDry ? "dry" : nil, v.sky(hours), v.temps(low, high), gust < 32 ? "light wind" : "gusts to \(v.speed(gust))"].compactMap { $0 }.joined(separator: ", ")
    }

    /// Cold or hot enough to say so, without ruling it out.
    private func caution(_ a: Activity, _ hours: [HourlyForecast]) -> String? {
        let feels = hours.map { $0.apparentTemperature ?? $0.temperature }
        guard let low = feels.min(), let high = feels.max() else { return nil }
        if q.isTender, f(low) >= 32, f(low) < 50 { return "It feels like \(v.temp(low)), so \(q.has(#"\b(raynaud\w*|circulation|fingers|hands)\b"#) ? "wear warm gloves" : "dress warmly") and keep it short" }
        if f(high) < 40, a.name != "skiing" { return "It feels like \(v.temp(low))\(f(low) < 32 ? ", so bundle up" : ", so dress warmly")" }
        guard f(high) >= 90, let hottest = hours.max(by: { self.feels($0) < self.feels($1) }) else { return nil }
        return hottest.isDay && v.hour(hottest.time) < 18 ? "It feels like \(v.temp(high)), so take water and find shade" : "It still feels like \(v.temp(high)) around \(v.at(hottest.time))"
    }

    /// A ride after dark.
    private func lights(_ a: Activity, _ hours: [HourlyForecast]) -> String? {
        guard a.name == "a bike ride", let dark = hours.first(where: { !$0.isDay }), let last = hours.last, !last.isDay else { return nil }
        return dark.time == hours.first?.time ? "It's dark then, so use lights" : "It's dark from about \(v.clock(dark.time)), so use lights"
    }

    /// Air bad enough to matter to someone breathing hard.
    private func airNote(_ a: Activity, _ hours: [HourlyForecast]) -> String? {
        guard ["a run", "a hike", "a bike ride", "the game", "being outside", "a walk", "walking the dog", "mowing", "yard work"].contains(a.name),
              let from = hours.first?.time, let to = hours.last?.time,
              let index = worstAir(AskPeriod(shape: .hours, start: from, end: to.addingTimeInterval(1), name: "")), index > 100 else { return nil }
        return "The air quality index is \(index) (\(AirQuality.category(index)))\(index <= 150 ? "" : ", so keep it short")"
    }

    /// The rain or wind on either side of a window: "After that, rain is likely from 4 PM tomorrow…".
    private func around(_ a: Activity, _ run: [HourlyForecast], _ p: AskPeriod) -> String? {
        guard let from = run.first?.time, let to = run.last?.time else { return nil }
        let end = p.end.addingTimeInterval(Double(a.dryAfter) * 3600)
        let spells = v.spells(p.start, end).filter { $0.chance >= ForecastVoice.possible && !(a.wantsSnow && $0.isFrozen) }
        let after = spells.first { $0.start > to }, before = spells.last { $0.end < from }
        if let after, before.map({ after.start.timeIntervalSince(to) <= from.timeIntervalSince($0.end) }) ?? true { return "After that, \(v.says(whole(after), chance: after.chance).lowercasedFirst)" }
        if let before { return "Before that, \(v.says(whole(before), chance: before.chance).lowercasedFirst)" }
        guard let windy = v.gusty(p.start, p.end, over: a.gust * 1.609), let wind = v.wind(p.start, p.end) else { return nil }
        return "Gusts reach \(v.speed(wind.gust)) \(windy.0 > to ? "after" : "before") that"
    }

    // MARK: When it doesn't work

    private func refuse(_ a: Activity, _ p: AskPeriod, _ hours: [HourlyForecast]) -> Reply {
        // Rain makes for a wet trip to the store, not a reason to stay home.
        if a.name == "errands" {
            let isRough = roadTrouble(p)?.isBad ?? false
            return say(nil, isRough ? "Better to wait if you can" : "You can, but it won't be pleasant", why(a, p, hours), next(a, after: p.end), alertNote(after: p.start))
        }
        return say(.no, why(a, p, hours), next(a, after: p.end), alertNote(after: p.start), snowNote(a))
    }

    private func why(_ a: Activity, _ p: AskPeriod, _ hours: [HourlyForecast]) -> String {
        let light = a.needsDaylight ? hours.filter(\.isDay) : a.needsDark ? hours.filter { !$0.isDay } : hours
        guard !light.isEmpty else { return a.needsDark ? "It's still light \(p.phrase)" : "It's dark \(p.phrase)" }
        let stops = light.compactMap { stop(a, $0) }
        func count(_ stop: Stop) -> Int { stops.filter { $0 == stop }.count }
        let main = [Stop.wet, .cold, .wind, .hot, .cloudy].max { count($0) < count($1) }
        let wet = spells(in: p).max { $0.chance < $1.chance }
        let isStormy = wet.map { $0.isLikely && ($0.kind == .storms || $0.kind == .ice) } ?? false
        if count(.wet) > 0, main == .wet || isStormy, let wet { return isStormy ? tell(wet, p) : v.says(shown(wet, p), chance: wet.chance) }
        // Wind and rain are both reasons.
        if main == .wind, count(.wet) > 0, let wet, let wind = v.wind(p.start, p.end) { return "\(v.says(shown(wet, p), chance: wet.chance)), and gusts reach \(v.speed(wind.gust))" }
        if main == .cold, count(.cold) > 0 {
            let high = light.map(\.temperature).max() ?? 0
            if f(high) < a.floor { return "It only reaches \(v.temp(high)) \(p.phrase)" + (need(a).map { ", and \($0)" } ?? "") }
            // A night out lasts through its coldest hour.
            if a.name == "camping", let low = light.min(by: { $0.temperature < $1.temperature }) { return "It gets down to \(v.temp(low.temperature)) around \(v.at(low.time))" + (need(a).map { ", and \($0)" } ?? "") }
            // It does get warm enough, so something else spoils those hours.
            if let close = tooSoonWet(a, light) { return close }
            let warm = light.filter { f($0.temperature) >= a.floor }, fine = warm.filter { stop(a, $0) == nil }
            if let hour = warm.first?.time, warm.allSatisfy(ForecastVoice.isWet), let wet = spells(in: p).first(where: { $0.start <= hour && $0.end >= hour }) {
                return "\(v.says(shown(wet, p), chance: wet.chance)), and it's too cold the rest of the time"
            }
            if let from = fine.first?.time, let to = fine.last?.time, v.offset(from) == v.offset(to) { return "It only works \(from == to ? "around \(v.at(from))" : "from \(v.range(from, to))"), and that's too short\(a.forIt)" }
            return "No stretch is dry, calm, and above \(mark(a.floor)) for long enough"
        }
        if main == .wind, count(.wind) > 0, let wind = v.wind(p.start, p.end) { return "Gusts reach \(v.speed(wind.gust))\(wind.gustAt.map { " around \(v.at($0))" } ?? "")" }
        if main == .cloudy, count(.cloudy) > 0 { return "It's \(v.sky(light)) \(p.phrase)" }
        if main == .hot, count(.hot) > 0 { return "It feels like \(v.temp(light.map { $0.apparentTemperature ?? $0.temperature }.max() ?? 0)) at its hottest" }
        // The hours themselves are fine; what follows isn't.
        let later = spells(in: AskPeriod(shape: .days, start: p.start, end: p.end.addingTimeInterval(Double(a.dryAfter) * 3600), name: "")).first
        if a.dryAfter > 0, let later { return "\(v.says(whole(later), chance: later.chance)), and it should stay dry for about \(a.dryAfter) hours afterward" }
        return wet.map { v.says(shown($0, p), chance: $0.chance) } ?? "The dry stretch \(p.phrase) is too short\(a.forIt)"
    }

    /// The next time that works.
    private func next(_ a: Activity, after end: Date) -> String? {
        let from = v.offset(end.addingTimeInterval(-60))
        guard let last = v.lastDay.map(v.offset), from <= last else { return nil }
        for offset in from...last {
            let hours = v.hours(max(end, v.start(ofDay: offset)), v.start(ofDay: offset + 1)).filter { a.usual.contains(v.hour($0.time)) }
            guard let run = windows(a, hours).first(where: { $0.count >= a.length }) else { continue }
            let pick = best(a, run)
            return "The next good time is \(span(pick)): \(conditions(pick))"
        }
        return "Nothing better shows up \(horizon)"
    }

    /// Past the hourly forecast there is only the day to go on.
    private func dayOnly(_ a: Activity, _ p: AskPeriod) -> Reply {
        guard let day = v.dailies(p.start, p.end).first else { return say(nil, dayLine(p)) }
        if let wet = story(p).wet.first(where: \.isLikely) { return say(.no, v.says(wet), next(a, after: p.end)) }
        if f(day.high) < a.floor { return say(.no, "It only reaches \(v.temp(day.high)) \(p.phrase)" + (need(a).map { ", and \($0)" } ?? "")) }
        if (day.windGustMax ?? day.windSpeedMax ?? 0) / 1.609 > a.gust + 5 { return say(.no, "Gusts reach \(v.speed(day.windGustMax ?? day.windSpeedMax ?? 0)) \(p.phrase)") }
        return say(.yes, "\(p.title) looks good\(a.forIt): \(conditions(day))")
    }

    /// The day card as a list: "dry, sunny, a high of 72°F, light wind".
    private func conditions(_ day: DailyForecast) -> String {
        let s = story(AskQuestion.day(v.offset(day.date), v))
        let wind = s.wind?.gust ?? 0
        return [s.isDry ? "dry" : "\(v.percent(s.chance)) chance of rain", s.sky, "a high of \(v.temp(day.high))", wind < 32 ? "light wind" : "gusts to \(v.speed(wind))"].joined(separator: ", ")
    }

    // MARK: The best time or day

    private func bestTime(_ a: Activity) -> Reply {
        // "Now or later?" is about the rest of today.
        let named = q.period?.shape == .now ? nil : q.period
        func picks(_ p: AskPeriod) -> [[HourlyForecast]] { windows(a, open(a, p)).filter { $0.count >= a.length }.map { best(a, $0) } }
        var p = named ?? scope(a)
        if p.shape == .now { p = AskQuestion.day(0, v, isNamed: false) }
        var found = picks(p)
        // No day was named, so take the first one that works.
        if named == nil, let last = v.lastDay.map(v.offset) {
            for offset in 0...max(0, last) where found.isEmpty { p = AskQuestion.day(offset, v); found = picks(p) }
        }
        guard let pick = found.min(by: { misfit(a, $0) < misfit(a, $1) }) else {
            let none = named ?? ahead
            return Reply(text: say(nil, named == nil ? "Not \(horizon)" : "No good time \(none.phrase)", nearMiss(a, none), snowNote(a)).text)
        }
        let isLater = pick[0].time > v.now.addingTimeInterval(3600)
        let choice = q.has(#"\bnow or\b"#) ? "\(isLater ? "Later" : "Now"), \(span(pick).lowercasedFirst)" : span(pick)
        return say(nil, "\(choice): \(conditions(pick))", caution(a, pick), around(a, pick, p), airNote(a, pick), alertNote(after: pick[0].time), snowNote(a))
    }

    /// The hours that would work if rain didn't follow them too soon.
    private func tooSoonWet(_ a: Activity, _ hours: [HourlyForecast]) -> String? {
        guard a.dryAfter > 0, let close = windows(a, hours, needsDryAfter: false).first(where: { $0.count >= a.length }).map({ best(a, $0) }), let to = close.last?.time,
              let wet = v.spells(to, to.addingTimeInterval(Double(a.dryAfter + 24) * 3600)).first(where: { $0.chance >= 50 }) else { return nil }
        return "\(span(close)) comes closest: \(conditions(close)). But \(v.says(whole(wet), chance: wet.chance).lowercasedFirst), and it should stay dry for about \(a.dryAfter) hours afterward"
    }

    /// Why no time works: the closest one and what is wrong with it.
    private func nearMiss(_ a: Activity, _ p: AskPeriod) -> String {
        let hours = open(a, p)
        if let close = tooSoonWet(a, hours) { return close }
        let dry = hours.filter { !ForecastVoice.isWet($0) && (!a.needsDaylight || $0.isDay) }
        if let warmest = dry.max(by: { $0.temperature < $1.temperature }), f(warmest.temperature) < a.floor {
            return "The warmest it gets while it's dry is \(v.temp(warmest.temperature)), around \(v.at(warmest.time))" + (need(a).map { ", and \($0)" } ?? "")
        }
        return why(a, p, hours)
    }

    /// Going by the day card alone. Nil when the day doesn't work.
    private func misfit(_ a: Activity, _ day: DailyForecast) -> Double? {
        let chance = day.precipitationProbability ?? 0, gust = (day.windGustMax ?? day.windSpeedMax ?? 0) / 1.609
        guard chance < 50, f(day.high) >= a.floor, gust <= a.gust + 5 else { return nil }
        return abs(f(day.high) - a.ideal) * 0.5 + max(0, gust - 15) * 0.4 + chance * 0.15
    }

    private func bestDay(_ a: Activity) -> Reply {
        let p = q.period ?? ahead
        let days = v.dailies(p.start, p.end)
        if q.has(#"\bworst\b"#), let day = days.max(by: { discomfort(v.offset($0.date)) < discomfort(v.offset($1.date)) }) {
            return say(nil, "\(v.day(day.date)) is the worst day\(a.forIt)", dayLine(AskQuestion.day(v.offset(day.date), v)))
        }
        struct Option { var day: DailyForecast; var run: [HourlyForecast]; var cost: Double }
        var ranked: [Option] = []
        for day in days {
            let hours = open(a, AskQuestion.day(v.offset(day.date), v))
            if hours.count >= max(3, a.length) || v.offset(day.date) == 0 {
                guard let run = windows(a, hours).filter({ $0.count >= a.length }).map({ best(a, $0) }).min(by: { misfit(a, $0) < misfit(a, $1) }) else { continue }
                // Rain or wind in the rest of the day makes it a worse pick.
                let blocked = hours.filter { [.wet, .wind].contains(stop(a, $0)) && ($0.isDay || !a.needsDaylight) }.count
                ranked.append(Option(day: day, run: run, cost: misfit(a, run) + Double(blocked) * 1.5))
            } else {
                guard let cost = misfit(a, day) else { continue }
                ranked.append(Option(day: day, run: [], cost: cost))
            }
        }
        ranked.sort { $0.cost < $1.cost }
        // The soonest of several days that are about as good.
        if let lowest = ranked.first?.cost, let soonest = ranked.filter({ $0.cost <= lowest + 1.5 }).min(by: { $0.day.date < $1.day.date }),
           let i = ranked.firstIndex(where: { $0.day.date == soonest.day.date }) { ranked.insert(ranked.remove(at: i), at: 0) }
        guard let top = ranked.first else {
            return say(q.isYesNo ? .no : nil, q.isYesNo ? nil : "No day \(q.period?.phrase ?? "in this forecast") works\(a.forIt)", nearMiss(a, p), snowNote(a))
        }
        let others = ranked.dropFirst().filter { $0.cost < top.cost + 8 }.prefix(2).sorted { $0.day.date < $1.day.date }.map { v.day($0.day.date) }
        let name = v.day(top.day.date)
        // One good day is a yes to "any day?", and a partly to "is this week good?"
        return say(ranked.count * 2 >= days.count || q.has(#"\b(any|a) (\w+ )?(days?|chance|time)\b"#) ? .yes : .partly,
                   ranked.count == 1 && days.count > 1 ? "\(name) is the only good day\(a.forIt): \(top.run.isEmpty ? conditions(top.day) : conditions(top.run))"
                       : "\(name) looks like the best day\(a.forIt): \(top.run.isEmpty ? conditions(top.day) : conditions(top.run))",
                   caution(a, top.run), others.isEmpty ? nil : "\(Self.list(others)) would also work",
                   spells(in: p).first { !(a.wantsSnow && $0.isFrozen) }.map { v.says(whole($0), chance: $0.chance) }, snowNote(a))
    }

    /// "Friday or Saturday?", "should we move it from Friday to Saturday?"
    private func choose(_ a: Activity, _ offsets: [Int]) -> Reply {
        struct Option { var offset: Int; var run: [HourlyForecast]; var works: Bool; var cost: Double }
        // "Tomorrow night or Sunday?" weighs tomorrow's night, not its afternoon.
        func part(_ offset: Int) -> String? {
            let day = offset == 1 ? "(?:tomorrow|\(ForecastClock.weekdayLong(v.start(ofDay: 1), v.timeZone).lowercased()))" : offset == 0 ? "today" : ForecastClock.weekdayLong(v.start(ofDay: offset), v.timeZone).lowercased()
            return AskQuestion.groups("\\b\(day) (morning|afternoon|evening|night)\\b", q.text)?[1]
        }
        func period(_ offset: Int) -> AskPeriod { part(offset).map { AskQuestion.part($0, offset, v) } ?? AskQuestion.day(offset, v) }
        let options = offsets.prefix(2).map { offset -> Option in
            let hours = open(a, period(offset))
            if hours.isEmpty, let card = v.dailies(v.start(ofDay: offset), v.start(ofDay: offset + 1)).first {
                let cost = misfit(a, card)
                return Option(offset: offset, run: [], works: cost != nil, cost: cost ?? 60)
            }
            let run = windows(a, hours).filter { $0.count >= a.length }.map { best(a, $0) }.min { misfit(a, $0) < misfit(a, $1) }
            let blocked = Double(hours.filter { [.wet, .wind].contains(stop(a, $0)) && ($0.isDay || !a.needsDaylight) }.count)
            if let run { return Option(offset: offset, run: run, works: true, cost: misfit(a, run) + blocked) }
            // It doesn't fully work: still say what the middle of the day is like.
            let light = hours.filter { (11..<17).contains(v.hour($0.time)) }
            return Option(offset: offset, run: light, works: false, cost: 40 + misfit(a, light) + blocked * 3)
        }
        let first = options[0], second = options[1]
        let winner = first.cost <= second.cost ? first : second, loser = first.cost <= second.cost ? second : first
        func title(_ offset: Int) -> String {
            offset == 0 && q.has(#"\btonight\b"#) ? "tonight" : v.day(v.start(ofDay: offset)) + (part(offset).map { $0 == "evening" ? " night" : " \($0)" } ?? "")
        }
        let name = title(winner.offset), other = title(loser.offset)
        let isMove = q.isRescheduling
        let isClose = winner.works == loser.works && abs(winner.cost - loser.cost) < 2.5
        let lead = isMove ? nil : isClose ? "They look about the same, with a slight edge to \(name)" : "\(name) looks better than \(other)"
        let day = period(loser.offset)
        let wet = spells(in: day).first.map { v.says(shown($0, day), chance: $0.chance) }
        let gust = v.wind(day.start, day.end)?.gust ?? 0
        let windy = gust / 1.609 > a.gust ? "Gusts reach \(v.speed(gust)) \(day.phrase)" : nil
        let against = wet == nil && windy == nil ? loser.run.isEmpty ? nil : "\(other) is \(conditions(loser.run))" : nil
        let verdict: Verdict? = isMove ? (winner.offset == second.offset ? .yes : .no) : nil
        let words = say(nil, lead, winner.run.isEmpty ? dayLine(AskQuestion.day(winner.offset, v)) : "\(name) is \(conditions(winner.run))",
                        winner.works ? caution(a, winner.run) : need(a).map { "Still, \($0)" }, wet, windy, against,
                        wet == nil && winner.works ? around(a, winner.run, AskQuestion.day(winner.offset, v)) : nil)
        return verdict.map { Reply(text: "\($0 == .yes ? "Yes" : "No"). \(words.text)", yes: $0 == .yes) } ?? words
    }

    /// Sledding needs a couple of inches on the ground.
    private func sledding() -> Reply {
        let p = q.period ?? ahead
        let snow = v.spells(v.now, p.end).filter { $0.hasSnow && $0.isLikely && ($0.snowCM >= 0.5 || !$0.isSized) }.max { $0.snowCM < $1.snowCM }
        if let snow, !snow.isSized { return say(.maybe, v.says(whole(snow), chance: snow.chance), unsized(snow)) }
        guard let snow, let amount = v.amount(snow) else { return say(.no, "No snow shows up \(q.period?.phrase ?? horizon)", "I can't see how much is already on the ground") }
        return say(snow.snowCM >= 4.5 ? .yes : .unlikely, "\(amount) is expected \(v.when(whole(snow)))", snow.snowCM >= 4.5 ? nil : "\(q.has(#"\bsnow(man|ball|balls| fort)\b"#) ? "You'd want" : "Sledding takes") at least \(v.units.precipitation == .inches ? "2 inches" : "5 cm")")
    }

    private func snowNote(_ a: Activity) -> String? { a.wantsSnow ? "That's the forecast for \(place), not the mountain" : nil }

    // MARK: What to wear

    /// A garment a question can name, and the feels-like temperature (°F) that calls for it.
    private struct Garment {
        var pattern: String
        var name: String
        var limit: Double
        /// The feels-like temperature (°F) down to which it is enough on its own.
        var enough = 0.0
        var isPlural = false
    }

    private static let garments = [
        Garment(pattern: #"\b(heavy|hevy|winter|warm|big|thick|puffy|down|wool) (coat|jacket)\b|\b(parka|puffer|puffy|overcoat|peacoat)\b"#, name: "a heavy coat", limit: 32, enough: 10),
        Garment(pattern: #"\b(gloves?|mittens?)\b"#, name: "gloves", limit: 40, isPlural: true),
        Garment(pattern: #"\b(hat|beanie|scarf)\b"#, name: "a hat", limit: 40),
        Garment(pattern: #"\b(boots?)\b"#, name: "boots", limit: 20, isPlural: true),
        Garment(pattern: #"\bcoats?\b"#, name: "a coat", limit: 45, enough: 28),
        Garment(pattern: #"\b(jackets?|bundle up)\b"#, name: "a jacket", limit: 59.5, enough: 42),
        Garment(pattern: #"\b(hoodie|sweater|sweatshirt|layers?|long sleeves)\b"#, name: "a light layer", limit: 67.5, enough: 52)
    ]

    private func feels(_ hour: HourlyForecast) -> Double { hour.apparentTemperature ?? hour.temperature }

    /// The hours to dress for: until bedtime today, the waking hours of another day, or an evening out from its start.
    func outing() -> AskPeriod {
        var p = span
        if p.shape == .day {
            p.end = min(p.end, v.time(day: v.offset(p.start), hour: 22))
            if v.offset(p.start) > 0 { p.start = v.time(day: v.offset(p.start), hour: 7) }
        }
        if p.shape == .hour { p.end = p.start.addingTimeInterval(4 * 3600) }
        return p
    }

    func clothing() -> Reply? {
        guard !q.has(#"\brain ?(coat|jacket|boots|gear)\b"#) else { return nil }
        if let formal = suitUp() { return formal }
        if let picked = whichToWear() { return picked }
        if let item = Self.garments.first(where: { q.has($0.pattern) }) { return garment(item) }
        guard q.has(#"\b(wear\w*|dress\w*|bundl\w* up|outfit|clothes|shorts|t-?shirt|sandals|flip flops)\b"#), !q.has(#"\b(laundry|sunglasses|mask)\b"#) else { return nil }
        let p = outing()
        let hours = v.hours(p.start, p.end)
        guard let coldest = hours.min(by: { feels($0) < feels($1) }), let warmest = hours.max(by: { feels($0) < feels($1) }) else { return nil }
        let low = feels(coldest), high = feels(warmest)
        if q.has(#"\b(shorts|t-?shirt|sandals|flip flops)\b"#) { return say(f(high) >= 72 ? .yes : f(high) >= 65 ? .maybe : .no, feelsLine(hours, p)) }
        let wet = spells(in: p).first
        let gust = v.wind(p.start, p.end)?.gust ?? 0
        let isBlowing = gust >= 56
        let extra = wet.map { $0.isFrozen ? "Wear boots" : isBlowing ? "Gusts reach \(v.speed(gust)), so a rain jacket with a hood beats an umbrella" : "Bring an umbrella" }
        return say(nil, outfit(low, high), feelsLine(hours, p), wet.map { v.says(shown($0, p), chance: $0.chance) }, extra, isBlowing && wet.map { !$0.isFrozen } != true ? "Gusts reach \(v.speed(gust))" : nil)
    }

    /// "Am I going to show up drenched in sweat?"
    func sweating() -> Reply? {
        guard q.has(#"\b(sweat(y|ing|s)?|drenched in sweat|pit stains)\b"#), !q.has(#"\bsuit\b"#) else { return nil }
        let p = span, hours = v.hours(p.start, max(p.end, p.start.addingTimeInterval(3600)))
        guard let hottest = hours.max(by: { feels($0) < feels($1) }) else { return nil }
        let feel = f(feels(hottest))
        return say(feel >= 84 ? .yes : feel >= 74 ? .maybe : .no, "It feels like \(v.temp(feels(hottest))) \(p.shape == .hour ? p.phrase : "around \(v.at(hottest.time))")",
                   feel >= 84 ? "Bring water, walk in the shade, and leave a few minutes early to cool off inside" : nil, spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) })
    }

    /// "I have to wear a suit to an interview." It's what they're wearing, whatever the weather.
    private func suitUp() -> Reply? {
        guard q.has(#"\b(wear\w*|in) (a |an |my |the )?(\w+ )?(suit|tux\w*|blazer|gown)\b|\bblack tie\b|\bsuit and tie\b"#), !q.has(#"\b(swim|bathing|wet|snow|ski|track|jump|sweat) ?suit\b"#) else { return nil }
        let p = outing(), hours = v.hours(p.start, p.end)
        guard let low = hours.map(feels).min(), let high = hours.map(feels).max() else { return nil }
        let advice = f(high) >= 85 ? "You'll be hot in it, so carry the jacket until you're inside" : f(high) >= 75 ? "You'll be warm in it, so carry the jacket on the way" : f(low) < 50 ? "Wear a coat over it" : "It's about right for one"
        return say(nil, advice, feelsLine(hours, p), spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) })
    }

    /// "Am I going to regret wearing heels?", "are suede shoes ok Thursday?"
    func shoes() -> Reply? {
        guard q.has(#"\b(heels|stilettos|suede|loafers|flats|sneakers|uggs|(dress|nice|good|new|white|leather|canvas) shoes)\b"#), !q.has(#"\b(buy|clean\w*|wash\w*|size)\b"#) else { return nil }
        let p = outing()
        // "Snow boots, or will sneakers be fine?"
        if q.isChoice, q.has(#"\bboots\b"#) {
            let wet = spells(in: p).first(where: \.isLikely), all = wet.map { shown($0, p) }, noSnow = q.has(#"\bsnow\b"#) && !spells(in: p).contains(where: \.isFrozen) ? "There's no snow in the forecast \(p.phrase)" : nil
            if let wet, let all, wet.isFrozen { return say(nil, "Boots", v.says(all, chance: wet.chance), v.amount(all).map { "Expect \($0)" }) }
            if let ice = slick(in: p) { return say(nil, "Boots, for the grip", ice) }
            guard let wet, let all else { return say(nil, "Sneakers are fine", looks("dry", p), feelsLine(v.hours(p.start, p.end), p)) }
            let isLater = all.start > max(p.start, v.now).addingTimeInterval(2 * 3600)
            return say(nil, isLater ? "Sneakers are fine until about \(v.at(all.start)), when \(all.noun) is \(wet.chance >= 90 ? "expected" : "likely") (\(wet.chance)%)" : "Something waterproof", isLater ? nil : v.says(all, chance: wet.chance), noSnow)
        }
        if let wet = spells(in: p).first(where: \.isLikely) ?? spells(in: p).first {
            let act = wet.isFrozen ? "Wear boots and carry them" : "Carry them, and wear something that can get wet"
            return suits(wet.isLikely ? .no : .maybe, v.says(shown(wet, p), chance: wet.chance), wet.isLikely ? act : nil)
        }
        if let ice = slick(in: p) { return suits(.no, ice, "Wear something with grip") }
        return suits(.yes, looks("dry", p), feelsLine(v.hours(p.start, p.end), p))
    }

    /// "Heavy coat or light jacket?", "shorts or pants?": whichever suits the feels-like temperature (°F) better.
    private func whichToWear() -> Reply? {
        guard q.has(#"\bor\b"#) else { return nil }
        // Each with the middle of the range it suits. The first pattern that matches names the thing.
        let things: [(pattern: String, name: String, suits: Double)] = [
            (#"\b(puffer|puffy)( (coat|jacket))?\b"#, "the puffer", 33), (#"\b(heavy|winter|warm|big|thick|down|wool) (coat|jacket)\b|\b(parka|overcoat|peacoat)\b"#, "the heavy coat", 33), (#"\b(light|spring|rain|jean|denim|leather|fall) (coat|jacket)\b"#, "the light jacket", 58),
            (#"\bcoat\b"#, "a coat", 37), (#"\bjacket\b"#, "a jacket", 52), (#"\b(hoodie|sweatshirt)\b"#, "the \(q.has(#"\bhoodie\b"#) ? "hoodie" : "sweatshirt")", 60), (#"\b(sweater|fleece|cardigan)\b"#, "a sweater", 60),
            (#"\b(pants|jeans|leggings|trousers)\b"#, "\(q.has(#"\bjeans\b"#) ? "jeans" : "pants")", 60), (#"\bshorts\b"#, "shorts", 82), (#"\b(t-?shirt|tee|tank top|short sleeves)\b"#, "short sleeves", 80), (#"\blong sleeves\b"#, "long sleeves", 62)
        ]
        var text = q.text
        var named: [(name: String, suits: Double)] = []
        for thing in things where AskQuestion.matches(thing.pattern, text) {
            named.append((thing.name, thing.suits))
            text = text.replacingOccurrences(of: thing.pattern, with: " ", options: .regularExpression)
        }
        // "A coat or gloves?" are for the same weather. "A coat or a jacket?" aren't.
        guard named.count == 2 else { return nil }
        let p = outing(), hours = v.hours(p.start, p.end)
        guard !hours.isEmpty else { return nil }
        let typical = hours.map { f(feels($0)) }.reduce(0, +) / Double(hours.count)
        // "Wool coat or puffer?" are for the same weather too, but only one goes on.
        guard abs(named[0].suits - named[1].suits) >= 10 else {
            guard named.allSatisfy({ $0.suits < 45 }) else { return nil }
            return say(nil, typical > 50 ? "Both are more than you need" : "Either works", feelsLine(hours, p), spells(in: p).first(where: \.isLikely).map { v.says(shown($0, p), chance: $0.chance) })
        }
        let pick = named.min { abs($0.suits - typical) < abs($1.suits - typical) }?.name ?? named[0].name
        return say(nil, pick, feelsLine(hours, p), spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) })
    }

    /// "It feels like 32°F around 7 AM and 61°F around 3 PM Thursday", in the order it happens.
    private func feelsLine(_ hours: [HourlyForecast], _ p: AskPeriod) -> String {
        guard let coldest = hours.min(by: { feels($0) < feels($1) }), let warmest = hours.max(by: { feels($0) < feels($1) }) else { return dayLine(p) }
        let gap = v.units.temperature(feels(warmest)) - v.units.temperature(feels(coldest))
        guard gap >= 4 else { return "It feels like \(v.temp(feels(coldest))) \(p.phrase)" }
        let (first, second) = coldest.time < warmest.time ? (coldest, warmest) : (warmest, coldest)
        return "It feels like \(v.temp(feels(first))) around \(v.clock(first.time)) and \(v.temp(feels(second))) around \(v.at(second.time))"
    }

    private func garment(_ item: Garment) -> Reply {
        let isWhen = q.asksWhen
        let p = isWhen ? q.period ?? ahead : outing()
        let hours = v.hours(p.start, p.end)
        // Boots are for snow, or for a soaking.
        if item.name == "boots" {
            let wet = spells(in: p).first { $0.isFrozen } ?? spells(in: p).first { $0.isLikely && ($0.rainMM >= 6 || !$0.isSized) }
            if let wet { return say(wet.isLikely && (wet.isFrozen || wet.isSized) ? .yes : .maybe, v.says(shown(wet, p), chance: wet.chance), v.amount(shown(wet, p)).map { "Expect \($0)" }) }
        }
        // "Can I go in just a hoodie?", "can I go without a coat?"
        if q.isYesNo, item.enough > 0, let coldest = hours.map(feels).min().map(f) {
            let wet = spells(in: p).first.map { v.says(shown($0, p), chance: $0.chance) }
            // "Warm enough to take their coats off?" is about going without.
            let isOff = q.has(#"\b(without|skip|ditch|lose)\b|\btak(e|ing)\b.*\boff\b"#)
            if !isOff, q.has(#"\b(just|only|enough|get away with)\b"#) { return say(coldest >= item.enough ? .yes : coldest >= item.enough - 5 ? .maybe : .no, feelsLine(hours, p), wet) }
            if isOff || q.has(#"\b(no|leave)\b"#) { return say(coldest > item.limit ? .yes : coldest > item.limit - 6 ? .maybe : .no, feelsLine(hours, p), wet) }
        }
        // "Can the kids go without hats and gloves?"
        if q.isYesNo, item.enough == 0, q.asksToSkip, let coldest = hours.map(feels).min().map(f) {
            return say(coldest > item.limit ? .yes : coldest > item.limit - 6 ? .maybe : .no, feelsLine(hours, p), coldest <= 0 ? "Bare skin can freeze in that" : nil)
        }
        // "Is it too warm for a coat?"
        if q.isYesNo, q.has(#"\btoo (warm|hot|mild|nice)\b"#), let warmest = hours.map(feels).max().map(f), let coldest = hours.map(feels).min().map(f) {
            return say(coldest > item.limit ? .yes : warmest > item.limit + 12 ? .partly : .no, feelsLine(hours, p))
        }
        func wants(_ hour: HourlyForecast) -> Bool {
            f(feels(hour)) <= item.limit || (item.name == "a jacket" && (hour.windSpeed ?? 0) >= 32 && f(feels(hour)) < 68)
        }
        guard let coldest = hours.min(by: { feels($0) < feels($1) }) else { return garmentFromDays(item, p) }
        guard let first = hours.first(where: wants) else {
            let days = isWhen ? garmentDay(item, p) : nil
            return days ?? say(.no, isWhen ? "It doesn't get cold enough for \(item.name) \(q.period?.phrase ?? horizon)" : nil, "The coldest it feels is \(v.temp(feels(coldest))), around \(v.at(coldest.time))")
        }
        if isWhen {
            return say(nil, first.time <= v.now ? "Now. It feels like \(v.temp(v.report.current.apparentTemperature))" : "Around \(v.at(first.time)), when it feels like \(v.temp(feels(first)))",
                       coldest.time != first.time ? "The coldest it feels is \(v.temp(feels(coldest))), around \(v.at(coldest.time))" : nil)
        }
        let wet = spells(in: p).first
        let gust = v.wind(p.start, p.end)?.gust ?? 0
        let hood = wet.map { $0.isLikely && !$0.isFrozen } == true && ["a jacket", "a coat", "a heavy coat"].contains(item.name)
        return say(.yes, feelsLine(hours, p), hood ? wet.map { v.says(shown($0, p), chance: $0.chance) + ", so pick one that sheds water" } : nil,
                   gust >= 56 && !hood ? "Gusts reach \(v.speed(gust))" : nil)
    }

    /// Past the hourly forecast, the first day whose low calls for it.
    private func garmentDay(_ item: Garment, _ p: AskPeriod) -> Reply? {
        let covered = Set(v.hours(p.start, p.end).map { v.offset($0.time) })
        guard let day = v.dailies(p.start, p.end).first(where: { !covered.contains(v.offset($0.date)) && f($0.low) <= item.limit }) else { return nil }
        return say(nil, "\(v.day(day.date)), when the low is \(v.temp(day.low))")
    }

    private func garmentFromDays(_ item: Garment, _ p: AskPeriod) -> Reply {
        guard let day = v.dailies(p.start, p.end).min(by: { $0.low < $1.low }) else { return say(nil, dayLine(p)) }
        return say(f(day.low) <= item.limit ? .yes : .no, "\(v.day(day.date))'s low is \(v.temp(day.low)) and the high is \(v.temp(day.high))")
    }

    private func outfit(_ low: Double, _ high: Double) -> String {
        func item(_ f: Double) -> String {
            switch f {
            case 76...: "shorts and a T-shirt"
            case 67..<76: "a T-shirt or light shirt"
            case 58..<67: "long sleeves or a light jacket"
            case 45..<58: "a jacket"
            case 30..<45: "a warm coat"
            case 15..<30: "a heavy coat, a hat, and gloves"
            default: "your warmest coat, a hat, gloves, and a scarf"
            }
        }
        let cold = item(f(low)), warm = item(f(high))
        guard f(high) - f(low) >= 18, cold != warm else { return item(f(low) * 0.6 + f(high) * 0.4) }
        return "Layers: \(cold) to start, then \(warm)"
    }

    // MARK: Getting around

    func travel() -> Reply? {
        let isFlight = q.has(#"\b(flights?|fly|flying|plane|airline|airport|laguardia|lga|jfk|newark|ewr|layover|landing|circling|turbulen\w*|takeoff|taking off)\b"#) && !AskQuestion.matches(#"\b(santa|reindeer)\b"#, q.original.lowercased())
        let isService = q.has(#"\b(ferry|ferries|trains?|bus|buses|subways?|amtrak|metro[- ]north|lirr|shuttles?)\b"#) && !q.has(#"\btrain (for|my|the|a)\b|\b(bus|train) (stop|station)\b|\bat the (bus|train)\b"#)
        let isStay = q.has(#"\b(work from home|wfh|stay (home|in)(?! (bed|touch))|(go|going) (in ?to|to) (the office|work))\b"#)
        // "Should I leave work early Thursday?"
        let isHeadingHome = q.has(#"\b(leave|leaving|get out of|go|going|head|heading|get) (work|the office|school|home)( \w+)? (early|earlier|sooner)\b|\b(leave|leaving|head|go|get) (home )?(early|earlier) (from|to beat|before)\b"#)
        let isDrive = isStay || isHeadingHome || q.has(#"\b(driv(e|ing)|commut\w*|roads?|traffic|travel\w*|road ?trip|highway|bridge|car ride|on the way|uber|to the airport)\b"#) || isService
        let isSchool = q.has(#"\bsnow day\b|\bschools? .*\b(clos\w*|cancel\w*|delay\w*|open)\b|\b(clos\w*|cancel\w*|delay\w*) .*\bschools?\b"#)
        // "Walk or take the subway?" is about the walk.
        if q.isChoice, q.has(#"\b(walk|bike|run|jog|scooter|motorcycle)\b.* or \b"#) { return nil }
        guard isFlight || isDrive || isSchool, !q.has(#"\b(salted|plowed|wash\w*|drones?|kites?|ice|icy|slick|slippery|convertible|lights|top (down|off))\b"#), !q.has(Self.frozenGround), !leadsWithWeather else { return nil }
        // Flight status with no day named is beyond a forecast.
        if q.period == nil, q.has(#"\b(on time|cancel\w*)\b|\bairport be\b"#) { return nil }
        if q.asksWhichDay || q.has(#"\bbest time\b"#) || (q.days.count >= 2 && q.period?.shape != .days) { return travelDay(isFlight) }
        var p = q.period ?? AskQuestion.day(0, v)
        // "Can I drive in the snow?" is about when it snows.
        if q.period == nil, q.has(#"\b(in|during|through) (the |a |an |this )?(\w+ )?(rain|snow|storm|thunderstorms?|blizzard|weather)\b"#) {
            let isSnow = q.has(#"\b(snow|blizzard)\b"#)
            if let spell = spells(in: ahead).first(where: { !isSnow || $0.isFrozen }) { p = AskPeriod(shape: .hours, start: max(v.now, spell.start), end: spell.end.addingTimeInterval(1), name: v.when(whole(spell))) }
        }
        if isFlight, p.isNight { p.end = min(p.end, v.time(day: v.offset(p.start), hour: 25)) }
        // "Is it safe to drive home?" takes 5 PM for granted. When it's bad now, or 5 PM has gone, now is what matters.
        if q.isAssumedHour {
            let soon = AskPeriod(shape: .hours, start: v.now, end: v.now.addingTimeInterval(2 * 3600), name: "in the next couple of hours")
            if p.start > v.now.addingTimeInterval(8 * 3600) || p.end <= v.now || v.hour(v.now) >= 16 { p = soon }
            else if roadTrouble(soon)?.isBad == true { p = AskPeriod(shape: .hours, start: v.now, end: p.end, name: "between now and \(v.clock(p.start))") }
        } else if v.hours(p.start, p.end).isEmpty, p.end <= v.now.addingTimeInterval(3600) {
            p = AskPeriod(shape: .hours, start: v.now, end: v.now.addingTimeInterval(3 * 3600), name: "in the next few hours")
        }
        if isLeavingNow { return leaveNow() }
        if isHeadingHome { return headHome(p) }
        let trouble = roadTrouble(p)
        if isSchool {
            let note = "I can't see closings, so check with the school"
            let isOpen = q.has(#"\bopen\b"#)
            if let snow = spells(in: p).filter(\.isFrozen).max(by: { strength($0) < strength($1) }) {
                return say(isOpen ? nil : snow.kind == .ice || snow.snowCM >= 5 || !snow.isSized ? .maybe : .unlikely, tell(snow, p), note)
            }
            let dry = q.has(#"\bsnow day\b"#) ? "There's no snow in the forecast \(q.period?.phrase ?? horizon)" : nil
            guard let trouble else { return say(isOpen ? nil : .unlikely, dry ?? "Nothing in the weather should cause one: \(calm(p))", note) }
            return say(isOpen ? nil : trouble.isBad ? .maybe : .unlikely, dry, trouble.text, note)
        }
        if isService, q.has(#"\b(operate|delay\w*|cancel\w*|on time|late|stop\w*|affect\w*)\b"#) {
            return say(nil, trouble.map { "\($0.text) That can slow or stop service" } ?? "The weather shouldn't get in the way: \(calm(p))", "I can't see schedules, so check with the operator")
        }
        let isEarly = q.has(#"\b(early|earlier|extra time|leave)\b"#)
        if isFlight, !isEarly || !q.has(#"\bairport\b"#) {
            let note = "I can't see flight status, so check with your airline"
            guard let trouble else { return say(.unlikely, "The weather in \(place) shouldn't be the reason: \(calm(p))", note) }
            return say(.maybe, "\(trouble.text)", "That's the kind of weather that slows flights", note)
        }
        let isSafe = q.has(#"\b(safe|safely|ok|okay|good|fine|alright|should|can|could|clear|passable|open|make it)\b"#)
        let isTrouble = q.asksTrouble || isEarly || (isStay && q.has(#"\b(home|stay in|wfh)\b"#))
        guard let trouble else {
            // "Will traffic be heavy?" leans neither way, so it gets the facts alone.
            // A heat advisory is no reason to stay off the road.
            let alert = alertNote(after: p.start).flatMap { $0.contains("Heat") || $0.contains("Air Quality") ? nil : $0 }
            // Not for 5:45, which isn't 5 PM.
            let at = p.shape == .hour && !AskQuestion.matches(#"\d:[0-5][1-9]|\d:[1-5]0"#, q.original) ? " \(p.phrase)" : ""
            return say(q.isChoice || q.has(#"\bpack\w*\b"#) ? nil : isTrouble ? .no : isSafe ? .yes : nil, "\(isEarly ? "The weather shouldn't slow you down" : "The weather shouldn't be a problem")\(at): \(calm(p))", alert)
        }
        let clear = trouble.clears.map { "It's easier after \(v.at($0))" }
        if isStay {
            let verdict: Verdict = trouble.isBad ? .yes : .maybe
            return say(q.isChoice ? nil : q.has(#"\b(home|stay in|wfh)\b"#) ? verdict : verdict.opposite, trouble.text, clear)
        }
        // "Should I pack a cooler for the drive?" isn't asking whether to go.
        if q.isChoice || q.has(#"\bpack\w*\b"#) { return say(nil, trouble.isBad ? "Better to wait if you can" : nil, trouble.text, clear) }
        if isEarly { return say(.yes, "Allow extra time", trouble.text, clear) }
        // "Will it be bad?" gets a yes or a no. "Would it be smart to?" hopes for a yes, and mustn't hear one meant for the other.
        if q.asksTrouble { return say(trouble.isBad ? .yes : .somewhat, trouble.text, clear) }
        return say(nil, trouble.isBad ? "Better to wait if you can" : q.isYesNo ? "\(isSafe ? "Yes, but take" : "Take") it slow" : nil, trouble.text, clear)
    }

    /// "Should I wait to drive home?", "can I leave now?" with no time named.
    private var isLeavingNow: Bool {
        let typed = " \(AskQuestion.plain(q.typed)) "
        return AskQuestion.matches(#"\b(wait\w*|hold off|hang (back|out|around|tight)|stay put|sit tight|(leave|go|drive|head (out|home|back)|drive home|get going|hit the road) (right )?now)\b"#, typed)
            && !AskQuestion.matches(#"\d|\b(today|tonight|tomorrow|mornings?|afternoon|evening|night|\w+day|weekend|later|until|till|after|before|christmas\w*)\b"#, typed)
    }

    /// The next couple of hours against the ones after.
    private func leaveNow() -> Reply {
        let isWaiting = q.has(#"\b(wait\w*|hold off|hang (back|out|around|tight)|stay put|sit tight)\b"#)
        let soon = AskPeriod(shape: .hours, start: v.now, end: v.now.addingTimeInterval(2 * 3600), name: "in the next couple of hours")
        guard let trouble = roadTrouble(soon) else {
            let later = AskPeriod(shape: .hours, start: soon.end, end: v.now.addingTimeInterval(14 * 3600), name: "later")
            return say(isWaiting ? .no : .yes, "The next couple of hours look fine: \(calm(soon))", roadTrouble(later)?.text)
        }
        let wait = trouble.clears.map { $0.timeIntervalSince(v.now) / 3600 } ?? 24
        // "Is it safe to drive right now?"
        if !isWaiting, q.isYesNo { return say(nil, trouble.isBad ? "Better to wait if you can" : "Yes, but take it slow", trouble.text, trouble.clears.map { "It's easier after \(v.at($0))" }) }
        if wait <= 5, let clears = trouble.clears { return say(isWaiting ? .yes : .no, trouble.text, "It's easier after \(v.at(clears))") }
        return say(trouble.isBad ? (isWaiting ? .yes : .no) : nil, trouble.isBad ? nil : "Waiting a few hours won't help much, so take it slow", trouble.text)
    }

    /// The early afternoon against the usual drive home.
    private func headHome(_ p: AskPeriod) -> Reply {
        let day = v.offset(p.start)
        func hours(_ from: Int, _ to: Int, _ name: String) -> AskPeriod { AskPeriod(shape: .hours, start: max(v.now, v.time(day: day, hour: from)), end: v.time(day: day, hour: to), name: name) }
        let usual = hours(16, 20, "from 4 to 8 PM"), early = hours(12, 16, "from noon to 4 PM")
        guard let trouble = roadTrouble(usual) else {
            let before = spells(in: early).last.map { v.says(shown($0, AskQuestion.day(day, v)), chance: $0.chance) }
            return say(.no, "The usual drive home looks fine: \(calm(usual))", before)
        }
        guard let sooner = roadTrouble(early) else { return say(.yes, trouble.text) }
        return say(.maybe, sooner.isBad == trouble.isBad ? "It's rough either way" : nil, trouble.text)
    }

    private func calm(_ p: AskPeriod) -> String {
        let hours = v.hours(p.start, p.end)
        return hours.isEmpty ? dayLine(p) : conditions(p.shape == .day ? hours.filter { (6..<23).contains(v.hour($0.time)) } : hours)
    }

    /// What would slow a drive, whether it's bad enough to put off, and when it eases.
    func roadTrouble(_ p: AskPeriod) -> (text: String, isBad: Bool, clears: Date?)? {
        let gust = v.wind(p.start, p.end)?.gust ?? 0
        let wind = gust >= 56 ? "gusts reach \(v.speed(gust))" : nil
        var parts: [String] = []
        var isBad = gust >= 93
        var ends: Date?
        if let wet = spells(in: p).max(by: { strength($0) < strength($1) }), wet.isLikely || wet.isFrozen {
            let all = shown(wet, p)
            let heavy = all.isFrozen || all.heavyStart.map { $0 >= p.end } ?? true ? nil : v.heaviest(all).map { ", heaviest \($0)" }
            let says = v.says(all, chance: wet.chance) + (heavy ?? "")
            // "It's storming now, and it should stop soon, and gusts reach 40 mph" runs on.
            if says.contains(", and ") || says.contains(", but ") { parts += [says] + (wind.map { [$0] } ?? []) } else { parts.append(says + (wind.map { ", and \($0)" } ?? "")) }
            isBad = isBad || all.kind == .ice || all.snowCM >= 5
            ends = all.end
        } else if let wind { parts.append(wind) }
        if !parts.contains(where: { $0.lowercased().contains("snow") || $0.contains("ice") || $0.contains("freezing") }), let slick = slick(in: p) { parts.append(slick); isBad = isBad || !slick.contains("snow or slush left") }
        let foggy = v.hours(p.start, p.end).filter { [45, 48].contains($0.weatherCode) || (($0.visibility ?? 99_999) < 800 && !$0.condition.isPrecipitation) }
        if let first = foggy.first, let last = foggy.last { parts.append("fog cuts visibility \(first.time == last.time ? "around \(v.at(first.time))" : "from \(v.range(first.time, last.time))")") }
        guard !parts.isEmpty else { return nil }
        return (parts.map(Self.sentence).joined(separator: " "), isBad, ends)
    }

    /// "Is it safer to drive tonight or tomorrow afternoon?"
    private func partsCompared() -> Reply? {
        guard let hit = AskQuestion.groups(#"\b(tonight|this evening|this afternoon|(?:(?:tomorrow|\w+day) )(?:morning|afternoon|evening|night)) (?:or|vs|versus|than) (?:wait until |until |on )?(tonight|this evening|this afternoon|(?:(?:tomorrow|\w+day) )(?:morning|afternoon|evening|night))\b"#, q.text) else { return nil }
        let two = [hit[1], hit[2]].compactMap { AskQuestion("drive \($0)", v.snapshot).period }
        guard two.count == 2, two.allSatisfy({ !v.hours($0.start, $0.end).isEmpty }) else { return nil }
        func cost(_ p: AskPeriod) -> Double { roadTrouble(p).map { ($0.isBad ? 10 : 1) + (spells(in: p).map(strength).max() ?? 0) } ?? 0 }
        let better = cost(two[0]) <= cost(two[1]) ? two[0] : two[1], worse = better == two[0] ? two[1] : two[0]
        guard cost(two[0]) != cost(two[1]) else { return say(nil, "They look about the same", roadTrouble(better)?.text ?? "The weather shouldn't be a problem either time") }
        return say(nil, "\(better.title) looks better for driving", roadTrouble(better)?.text ?? calm(better), roadTrouble(worse)?.text)
    }

    private func travelDay(_ isFlight: Bool) -> Reply {
        let p = q.period ?? ahead
        if let parts = partsCompared() { return parts }
        let named = q.days.count >= 2 && p.shape != .days ? q.days : nil
        let days = v.dailies(named == nil ? p.start : v.now, named == nil ? p.end : ahead.end).filter { named?.contains(v.offset($0.date)) ?? true }
        guard days.count > 1 else { return say(nil, dayLine(p)) }
        func cost(_ day: DailyForecast) -> Double {
            let s = AskQuestion.day(v.offset(day.date), v)
            return spells(in: s).map { strength($0) * 2 + Double($0.chance) / 50 }.reduce(0, +) + max(0, (v.wind(s.start, s.end)?.gust ?? 0) - 40) / 15 + (slick(in: s) == nil ? 0 : 3)
        }
        let isWorst = q.has(#"\bworst\b"#)
        let day = days.min { isWorst ? cost($0) > cost($1) : cost($0) < cost($1) } ?? days[0]
        let name = isFlight ? "flying" : "driving"
        let rank = named != nil ? "better" : isWorst ? "worst" : "best"
        let other = named == nil ? nil : days.first { $0.date != day.date }.flatMap { rest in spells(in: AskQuestion.day(v.offset(rest.date), v)).first.map { v.says(whole($0), chance: $0.chance) } }
        return say(nil, "\(v.day(day.date)) is the \(rank) day for \(name)", dayLine(AskQuestion.day(v.offset(day.date), v)), other,
                   isFlight ? "That's only the weather in \(place)" : nil)
    }
}
