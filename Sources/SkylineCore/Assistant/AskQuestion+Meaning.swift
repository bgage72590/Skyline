import Foundation

/// Which way a yes or no question leans, and which part of a longer question asks something.
/// "Will the weather be a problem?" and "is the weather fine?" want opposite words for the same forecast,
/// and a wrong "yes" is worse than none.
extension AskQuestion {
    /// Yes would mean the weather gets in the way: "will it be a problem?", "am I going to get soaked?",
    /// "is it too hot to run?", "should we move it inside?"
    var asksTrouble: Bool {
        guard !isMovedTo else { return false }
        // "Any reason we shouldn't hike?"
        if has(#"\b(any|a|is there|see) (good )?reason (i|we|not|to (not|cancel|wait|stay|skip|worry))\b"#) { return true }
        return has(#"\b(problems?|issues?|trouble|worr(y|ied|ying)|concern(ed|s)?|nervous|dangerous|risky|unsafe|hazardous|sketchy|treacherous|mistake|regret\w*|crazy|stupid|dumb|insane|miserable|awful|horrible|terrible|brutal|rough|bad|nightmare|sucks?|soaked|drenched|sweat(y|ing)?|muddy|soggy|stuck|stranded|pushing (it|my luck|our luck))\b"#)
            || has(#"\b(ruin|spoil|affect|impact|delay|cancel|postpone|reschedul|interfer|interrupt|disrupt)\w*\b|\b(get in the way|mess(es|ed)? (up|with)|call(ed)? (it )?off|rain(ed)? (out|on)|push(ed)? (it )?back|slow (me|us|it|things|traffic|down)|hold (me|us) up)\b"#)
            || has(#"\bmake (me|us|him|her|them|my \w+|the \w+) (sick|ill|faint|pass out)\b|\bget (sick|heat ?stroke|sunburn\w*|burned)\b"#)
            || has(#"\btoo (hot|cold|warm|cool|chilly|freezing|wet|dry|damp|soggy|muddy|windy|gusty|breezy|humid|muggy|sticky|dark|bright|sunny|cloudy|foggy|hazy|smoky|rainy|snowy|stormy|icy|slick|slippery|late|early|soon|much|strong|high|low|deep|rough|bad|dangerous|risky)\b|\b(get|gets|getting|be) (wet|rained on|blown (away|around|over))\b"#)
            // "Should we move the party?" but not "should we move the piano?"
            || has(#"\b(should|do|does|need|have|better|smarter|wise|wiser) .*\b(skip|avoid|wait|hold off|move(?! (?:in|out|"# + Self.household + #")\b)|switch|stay (home|in|inside|indoors)|(go|come|eat|sit|dine|be|do it|have it|hold it|bring (it|them|everything|everyone)|take (it|them)) (inside|indoors))\b"#)
    }

    /// "Should we move practice to Friday?" Yes would mean Friday suits it.
    private var isMovedTo: Bool {
        has(#"\b(should|could|can|better|smarter|wise|wiser|worth) .*\b(move|moving|push|pushing|switch|switching|change|bump|shift|postpone|reschedule) .*\bto (the |this |next )?(\w+day|today|tonight|tomorrow|weekend|morning|afternoon|evening|\d)"#)
    }

    /// Changing a plan's day, rather than carrying something: "should we move it from Friday to Saturday?"
    var isRescheduling: Bool {
        has(#"\b(switch|change|postpone|push|reschedule|wait|delay|cancel|move(?! "# + Self.household + #"))\b"#)
    }

    /// What people carry from one home to another, as opposed to a plan they move to another day.
    static let household = #"(?:(?:the|a|an|my|our|some|all|this|that) ){0,2}(?:apartments?|houses?|homes|piano|couch|sofa|furniture|bed|mattress|dresser|desk|fridge|refrigerator|washer|dryer|boxes|stuff|hot tub)(?! (?:in|inside|indoors|back))"#

    /// Asks to be told it's all right to do something: "can I", "is it ok to", "would it be smart to", "any harm in".
    /// A yes to one of these is permission, so it has to be earned.
    var asksLeave: Bool {
        AskQuestion.matches(#"\b(?:can|could|may|should|shall|ought) (?:not )?(?!it\b|there\b)\w+|\b(?:is|are|am|be|being|was|were|will|would|it) (?:\w+ ){0,5}(?:ok|okay|k|safe|safely|fine|alright|all right|smart|wise|good|cool|worth|allowed)\b|^ (?:\w+ ){0,2}(?:ok|okay|safe|fine|cool|smart|alright|good|worth)\b|\b(?:mind if|any (?:reason|harm|issue|problem|risk)|get away with|no (?:harm|problem|big deal)|good (?:day|time|idea|night|weather) (?:to|for)|let (?:my|the|our|him|her|them)|do you think (?:i|we|he|she|they|my))\b"#, raw)
    }

    /// "Thinking of taking the dog to the park": a plan, with no question in it.
    var isPlan: Bool {
        // "Biking home in ten, got a rain jacket."
        if !original.contains("?"), AskQuestion.matches(#"^ (?:(?:just|still|ok|okay|so|about|we are|i am|im|were) )*(?:going |gonna go |out )?(?:bik|runn|jogg|walk|hik|driv|rid|swimm|golf|paddl|kayak|boat|fish|camp|climb|work|mow|garden|tak|leav|lett|wear|head|go|hold|host|haul|deliver|mov|bring|send)ing\b"#, raw) { return true }
        return !isYesNo && !AskQuestion.matches(#"\b(?:how|what|whats|when|which|where|why|who)\b(?! (?:long|far|late) (?:can|could|should|is it)| (?:about|if)\b)"#, raw) && AskQuestion.matches(#"\b(?:going to|gonna|plan(?:ning)?|thinking (?:of|about)|about to|want(?:s|ing)? to|heading|i will|we will|taking|letting|leaving|figured|figure|might|supposed to|have to|trying to)\b"#, raw)
    }

    /// "Will it be hot?", "can we expect snow?" A yes here is only about the sky.
    var asksAboutWeather: Bool {
        // "Is there enough water to kayak over the dam?" only starts like one.
        if AskQuestion.matches(#"^ (?:\w+ ){0,2}(?:will|is|are|was|would) there\b"#, raw), !has(ForecastReplies.weatherWords), !has(ForecastReplies.alertWords) { return false }
        return asksWeather
    }

    private var asksWeather: Bool {
        AskQuestion.matches(#"^ (?:\w+ ){0,2}(?:will|is|does|are|did|was|would|going to|do you think) (?:it|there|the (?:rain|snow|wind|sun|temp\w*|weather|storms?|heat|cold|high|low|roads?|humidity|air)|today|tomorrow|tonight|this \w+|\w+day)\b"#, raw)
            && !AskQuestion.matches(#"\b(?:ok|okay|safe|safely|fine|alright|smart|wise|good|cool|worth|dumb|crazy|stupid|bad idea|dangerous|risky|too \w+)\b"#, raw)
            // "Will the sun keep me awake for the drive home?"
            && !AskQuestion.matches(#"\b(?:keep|make|wake|help) (?:me|us|him|her|them|my \w+) \w+"#, raw)
            // "Is it cooler now, can I let the kids out?"
            && !AskQuestion.matches(#"\b(?:can|could|may|should) (?:i|we|he|she|they|(?:the|my|our) \w+) (?!expect\b|see\b|get\b|tell\b|say\b|know\b|be\b)\w+"#, raw)
            || AskQuestion.matches(#"\b(?:can|should|could) (?:i|we|you) (?:expect|see|get|tell|say|know)\b"#, raw)
    }

    /// Asks about going without: "can I skip sunscreen?", "do we need hats?" turns round with "do we really have to?" but not this.
    var asksToSkip: Bool {
        AskQuestion.matches(#"\b(?:(?:can|could) stay (?:in the (?:backpack|bag|car|closet|drawer|truck)|home|off)|nobody needs|no one needs|no need|pointless|unnecessary|overkill|waste of time|skip\w*|without|forget|ditch|leave (?:off|out|the)|go without|no|not (?:wear|use|put|bring|need|bother|have)|do not (?:wear|use|put|bring|need|have)|pass on|do away with|lose the|ignore)\b"#, raw)
    }

    /// Yes would mean all is well: "will the power stay on?", "are my pipes going to be ok?", "is it safe?"
    var asksFine: Bool {
        !asksTrouble && has(#"\b(ok|okay|safe|safely|fine|alright|all right|surviv\w*|make it|holds? up|stay(s|ing)? (on|dry|put|up|open|clear|alive)|in the clear|passable)\b"#)
    }

    /// Two things to pick from, so neither yes nor no answers it: "is it safe, or are the roads icy?", "walk or take the bus?"
    var isChoice: Bool { has(Self.choice) }

    /// "It doesn't warm up after Christmas, does it?" A bare "yes" to that could mean either thing. A "no" can't.
    var isDoubting: Bool {
        has(#"^ (?:(?:so|ok|okay|but|and) )*(?:it|there|that|this|we|they|the \w+|\w+day)(?: \w+){0,4} (?:not|no|never)\b"#) || has(#"\b(?:no way|doubt|no chance)\b|^ (?:(?:so|ok|okay|but|and) )*(?:is|are|will) there (?:be )?(?:no|not any|never)\b"#)
    }

    private static let choice: String = {
        let layer = #"(umbrella|coat|jacket|boots|sneakers|hoodie|sweater|puffer|parka|raincoat|shorts|pants|jeans|sandals|fleece|sweatshirt|blazer)"#
        let sky = #"(rain\w*|snow\w*|sleet|ice|icy|sun|sunny|clear|cloud\w*|overcast|gr[ae]y|dry|wet|warm\w*|hot\w*|cold\w*|cool\w*|chilly|mild|windy|calm|humid|nice|gross|crappy|light|dark)"#
        return #"\bor (will|would|is|are|am|do|does|can|could|should|did|has|have|might) (it|i|we|you|they|he|she|the|that|this|there|my|our)\b"#
            + #"|\bor (just |maybe |better to |am i better off |on |use |hit |do )*(wait|stay|skip|cancel|postpone|reschedule|hold off|later|drive|uber|order|cook inside|leave (it|them)|go (inside|in|home)|(the |a )?(treadmill|gym|peloton|indoors?|inside|delivery|takeout)|take (the|a|an|my) (bus|train|subway|car|cab|taxi|uber|ferry|metro)|(run|use|turn on|keep|crank|blast) (the |my |our )?(ac|a/c|air|fans?|heat)|(the )?(ac|a/c|air conditioning)|(too|still) \w+|same|the same|(only|just|mostly) (the |in the |on )?(morning|afternoon|evening|night|\w+day|a \w+|rain|light|regular|some))\b"#
            + #"|\b(like )?an? (sprinkle|drizzle|dusting|shower|little) or (an? \w+|something|enough|real|actual)"#
            + "|\\b\(sky) or (be |just |mostly |more )*\(sky)\\b"
            // "…or will sneakers be fine?", "…or let the rain do it?", "is it smoke or just humidity?"
            + #"|\bor (will|would|can|could|should) (the |my |some )?\w+ (be|do|work|hold)\b|\bor (just )?(let|leave) (the rain|it|nature|mother nature)\b|\bor just (humid\w*|fog\w*|haz\w*|smok\w*|clouds?|showers?)\b"#
            // "Wool coat or puffer?" One layer or the other. "A hat or gloves?" would be both.
            + "|\\b\(layer) or (a |an |my |the |just |light |heavy |wool |rain |warm |winter ){0,3}\(layer)\\b"
    }()

    /// Someone the cold or the heat is harder on.
    var isTender: Bool {
        has(#"\b(raynaud\w*|circulation|asthma\w*|copd|elderly|older|seniors?|grand(ma|pa|mother|father|parents?)|bab(y|ies)|newborns?|infants?|toddlers?|months? old|pregnant|chemo\w*|heart (condition|failure|disease|trouble)|diabet\w*|arthritis|(is|am) [789]\d|[789]\d[- ]years?[- ]old|sensitive to (the )?(cold|heat))\b"#)
    }

    /// The parts that ask something, when the question also says something: "Flying out Thursday, will it be windy?"
    /// Each part keeps the time the whole question named. Empty when the question is all one part.
    var asks: [AskQuestion] {
        let parts = Self.clauses(typed)
        guard parts.count > 1 else { return [] }
        let day = Self.namedDay(text, reading, voice)
        // "The movers come January 12. Will it snow that day?" A date weeks off can't be said as a weekday.
        if let day, day > 6 {
            let own = parts.filter(\.isAsk).map { AskQuestion($0.text, voice.snapshot) }
            return own.allSatisfy { Self.namedDay($0.text, $0.reading, voice) != nil } ? own : []
        }
        return parts.filter(\.isAsk).map { part in
            var ask = AskQuestion(part.text, voice.snapshot)
            // "We pour Monday morning. Does it stay above 40 that night?"
            if let day, ask.has(#"\bthat (same )?(night|evening|afternoon|morning|day)\b"#) {
                let name = day == 0 ? "today" : day == 1 ? "tomorrow" : ForecastClock.weekdayLong(voice.start(ofDay: day), voice.timeZone)
                ask = AskQuestion(part.text.replacingOccurrences(of: #"(?i)\bthat (?:same )?(night|evening|afternoon|morning)\b"#, with: "\(name) $1", options: .regularExpression)
                    .replacingOccurrences(of: #"(?i)\bthat (?:same )?day\b"#, with: name, options: .regularExpression).replacingOccurrences(of: "today night", with: "tonight"), voice.snapshot)
            }
            // "My flight is Thursday. Will it be windy at 6?" is about 6 on Thursday.
            if let day, ask.period.map({ $0.shape != .days }) ?? false, Self.namedDay(ask.text, ask.reading, voice) == nil {
                let name = day == 0 ? "today" : day == 1 ? "tomorrow" : ForecastClock.weekdayLong(voice.start(ofDay: day), voice.timeZone)
                ask = AskQuestion("\(part.text) \(name)", voice.snapshot)
            }
            ask.inherit(from: self)
            return ask
        }
    }

    /// "Last year half of them went home frozen. How is it looking this time?" Last year has weather words but asks nothing.
    static func withoutHistory(_ typed: String) -> String {
        let parts = clauses(typed)
        guard parts.count > 1, parts.contains(where: \.isAsk) else { return typed }
        // "The heat went out last night" is still true tonight.
        let isOut = #"(?i)\b(heat|heater|boiler|furnace|power|electricity|ac|a/c|air condition\w*)\b.*\b(out|off|broke|broken|died|dead|down|quit)\b|\blost (our |the |my )?(heat|power|electricity)\b"#
        if parts.contains(where: { !$0.isAsk && matches(isOut, $0.text) }) {
            return typed.replacingOccurrences(of: #"(?i) (since )?(last night|yesterday|earlier today)\b"#, with: "", options: .regularExpression)
        }
        let past = #"(?i)\b(last (year|month|week|winter|summer|spring|fall|season|time|night|weekend|christmas)|yesterday|(years?|months?|weeks?|days?) ago|used to (?!it\b|this\b|that\b|the (heat|cold)\b)|back (in|when)|when (i|we) (was|were))\b"#
        let ahead = #"(?i)\b(today|tonight|tomorrow|this (morning|afternoon|evening|week\w*)|next \w+|(sun|mon|tues|wednes|thurs|fri|satur)day|christmas|thanksgiving|the \d{1,2}(st|nd|rd|th)|\d{1,2}/\d{1,2}|\d ?[ap]m)\b"#
        let kept = parts.filter { $0.isAsk || !matches(past, $0.text) || matches(ahead, $0.text) }
        guard kept.count < parts.count else { return typed }
        return kept.map { $0.text.last?.isPunctuation == true ? $0.text : $0.text + "." }.joined(separator: " ")
    }

    /// A question in its parts, and whether each one asks something. A comma in a list doesn't end a part.
    static func clauses(_ question: String) -> [(text: String, isAsk: Bool)] {
        let mark = "\u{1F}"
        let helper = "(?:will|would|is|are|am|do|does|did|can|could|should|shall|might)"
        // "And do the gutters" isn't a question; "and do we" is.
        let subject = #"(?:it|i|we|you|they|he|she|there|the|this|that|these|those|my|our|your|his|her|their|any\w*|every\w*|\w+day|tomorrow|tonight|rain|snow|traffic|school|schools|flights|roads|trains|kids|people)\b"#
        let start = #"(?:(?:do )?you think\b|any (?:chance|idea|rain|snow|risk)\b|"# + #"(?:will|would|is|are|am|does|did|can|could|should|shall|might)(?: not)? "# + subject + #"|do(?: not)? (?:i|we|you|they|people|kids|schools)\b|(?:what|when|which|how|where|why|who)(?:'s|s)?\b(?: \w+)? \#(helper)\b|(?:what|when|how|where|who)'s\b|what (?:time|day|about|kind)\b|which day|how (?:much|many|cold|hot|warm|windy|bad|long|soon|about|likely|deep|humid|should)\b)"#
        var text = " \(question.replacingOccurrences(of: "’", with: "'")) "
        for (from, to) in [(#"(?i)\b([ap])\.\s?m\b\.?"#, "$1m"), (#"(?i)\b(st|mt|dr|mr|mrs|ms|vs|jr|sr)\."#, "$1"),
                           // The end of a sentence, or a dash.
                           (#"[?]+(?=\s|$)"#, "?\(mark)"), (#"[.!;…]+(?=\s|$)|\n|\s[-–—]+\s"#, mark),
                           // "…, will it be windy?", "… and should I bring a coat?" But "or will it" is the same question.
                           (#"(?i)(?:,\s*(?:(?:and|but|so|then|also|because|since|if so)\s+)*|\s(?:and|but|so)\s+(?:also\s+|then\s+)?)(?="# + start + ")", mark),
                           // "Will it rain Thursday, I'm flying to Florida"
                           (#"(?i),\s*(?=(?:i|i'm|we|we're|my|our|he|she|they|it's|there's|because|since)\b)"#, mark)] {
            text = text.replacingOccurrences(of: from, with: to, options: .regularExpression)
        }
        let isAsk = #"(?i)^(?:(?:hey|hi|ok|okay|so|and|but|also|then|just|well|please|skyline|if so|oh)[ ,]+)*(?:"# + start + #"|(?:tell|give|show|explain|let me know|remind|check)\b)"#
        // "I'm walking the dogs at 6 is it going to rain" runs on. "If it rains is it all day" and "dry or is it wet" don't.
        let isRunOn = #"(?i)(?<!\bor)(?<!\bthan)(?<!\bif)(?<!\bwhether)(?<!\bsure)(?<!\bknow)(?<!\band)(?<!\bbut)(?<!\bso)(?<!\blike)\s(?="# + start + ")"
        let isCondition = #"(?i)^(?:(?:so|ok|okay|and|but) )*(?:if|when|once|whenever|after|before|while|until|since|as soon as|(?:what|how) about|the (?:way|thing|day|time)|depend\w*)\b"#
        return text.components(separatedBy: mark).map { $0.trimmingCharacters(in: .whitespaces) }
            .flatMap { part -> [String] in
                guard !matches(isAsk, part), !matches(isCondition, part), let range = part.range(of: isRunOn, options: .regularExpression),
                      part[..<range.lowerBound].split(separator: " ").count >= 3 else { return [part] }
                return [String(part[..<range.lowerBound]), String(part[range.upperBound...])]
            }
            .filter { $0.contains(where: \.isLetter) }
            .map { ($0, $0.hasSuffix("?") || matches(isAsk, $0)) }
    }
}
