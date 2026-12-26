import Foundation

/// The stretch of time a question is about.
struct AskPeriod: Equatable, Sendable {
    enum Shape: Sendable {
        /// This minute.
        case now
        /// One clock time: "at 3".
        case hour
        /// A few hours: "between 2 and 5", "after 4", "the next few hours".
        case hours
        /// Morning, afternoon, evening, night.
        case part
        case day
        /// A weekend, a week, "the next three days".
        case days
    }

    var shape: Shape
    var start: Date
    var end: Date
    /// How a sentence names it: "tomorrow afternoon", "Thursday", "this weekend".
    var name: String
    /// False when the question named no time and this is Skyline's guess.
    var isNamed = true
    /// For a night: it runs into the next morning.
    var isNight = false

    /// "After Friday", "after the weekend": the days from there on.
    var isAfter: Bool { shape == .days && name.hasPrefix("after ") }

    /// "Tomorrow afternoon", to open a sentence.
    var title: String { name.prefix(1).uppercased() + name.dropFirst() }

    /// "on Thursday", "tomorrow", "in the next 3 hours", "at 5 PM".
    var phrase: String {
        if name.hasPrefix("the next") { return "in \(name)" }
        if shape == .hour || shape == .hours || shape == .now { return name }
        if name.hasPrefix("the rest of") { return "for \(name)" }
        let bare = ["today", "tomorrow", "tonight", "this ", "next ", "through ", "before ", "after ", "early ", "late "]
        if bare.contains(where: { name.hasPrefix($0) }) { return name }
        return "on \(name)"
    }

    /// "all day", "all night", "all afternoon", "the whole time".
    var whole: String {
        switch shape {
        case .day: "all day"
        case .part: isNight ? "all night" : "all \(name.split(separator: " ").last.map(String.init) ?? "day")"
        default: "the whole time"
        }
    }
}

/// A question in terms the forecast can answer: plain words, and the time it is about.
struct AskQuestion: Sendable {
    let original: String
    /// The same words, spelled out: "rain sat 5ish" is "rain saturday around 5". Punctuation and capitals stay.
    let typed: String
    /// The whole message in the person's own words: plain and lowercase, with nothing else rewritten. The danger check
    /// reads this one, so "run the car in the garage" still says car, and a story before the question still counts.
    private(set) var raw: String
    /// Lowercase, contractions opened up, named times replaced, one space on each side.
    private(set) var text: String
    /// The whole message in plain words, when this is only the part of it that asks something.
    private(set) var message: String
    private(set) var reading: QuestionTime.Reading
    /// The time the question names. Nil when it names none.
    private(set) var period: AskPeriod?
    /// "Will it…", "Do I…", "Is there…": the answer opens with a yes or a no.
    private(set) var isYesNo: Bool
    /// Days after today for each day the question names, in order: "Friday or Saturday".
    private(set) var days: [Int]
    private(set) var voice: ForecastVoice
    /// The weather system the conversation is about, for "where is it heading?".
    var stormContext: String? = nil
    var followsStorm = false
    var inheritedStormQuestion: String? = nil

    init(_ question: String, _ snapshot: ForecastGroundingSnapshot) {
        original = question
        typed = Self.withoutHistory(QuestionWords.respell(question))
        voice = ForecastVoice(snapshot)
        raw = Self.raw(question)
        let plain = Self.plain(typed)
        reading = QuestionTime.read(plain, now: voice.now, timeZone: voice.timeZone, lastDay: voice.lastDay)
        if let day = reading.dayOffset, day > 0, let holiday = reading.holiday { voice.names[day] = holiday }
        text = " " + reading.question.lowercased() + " "
        message = text
        // Asked about "Wednesday", answer about Wednesday, even when that is tomorrow.
        let next = ForecastClock.weekdayLong(voice.start(ofDay: 1), voice.timeZone)
        if voice.names[1] == nil, Self.matches("\\b\(next.lowercased())\\b", " \(plain) "), !text.contains("tomorrow") { voice.names[1] = next }
        period = Self.period(text, reading, voice)
        days = Self.days(text, reading, voice)
        isYesNo = Self.isYesNo(text) || Self.matches(Self.inOrOut, text)
            || (Self.isFragment(text) && QuestionSketchParser.sketch(typed, now: voice.now, timeZone: voice.timeZone).form == .yesNo)
    }

    /// "Drive home" was read as 5 PM, and nobody said so.
    var isAssumedHour: Bool {
        Self.matches(#"\b(?:driv\w*|way|head\w*|get|getting|go|going|commute|ride|bike|walk\w*) (?:\w+ )?home\b"#, raw) && has(#"\bcommute at 5 pm\b"#)
            && !Self.matches(#"\b(?:at|by|around|after|before) \d|\b(?:tomorrow|\w+day|rush hour|evening commute)\b"#, raw)
    }

    var asksWhen: Bool { has(#"\bwhen\b|\b(what|which) (time|hours?)\b|\bhow (soon|early)\b|\bhow (long|much time)\b.*\b(until|till|before)\b|\b(best|good|next) time\b"#) }
    var asksWhichDay: Bool { has(#"\b(what|which)( is| are| would be)?( an?| the)?( \w+)? days?\b|\b(best|worst|nicest|better) (\w+ )?days?\b"#) }

    /// "Should we eat inside or outside?"
    static let inOrOut = #"\b(inside|indoors?) or (outside|outdoors?)\b|\b(outside|outdoors?) or (inside|indoors?)\b"#

    /// A regular expression over the plain words.
    func has(_ pattern: String) -> Bool { Self.matches(pattern, text) }

    static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Long enough for any story. Past that, only patterns get slower.
    private static func raw(_ question: String) -> String {
        let text = QuestionWords.respell(String(question.prefix(1500))).lowercased().replacingOccurrences(of: #"[?!,;:"()*…–—]|\.(?!\d)|(?<=\w)-(?=\w)"#, with: " ", options: .regularExpression)
        return " " + text.split(separator: " ").joined(separator: " ") + " "
    }

    /// Lowercase, without sentence punctuation or idioms that only sound like weather. "3:30", "12/24" and "40%" stay.
    static func plain(_ typed: String) -> String {
        var text = " " + typed.lowercased() + " "
        text = text.replacingOccurrences(of: #"[?!,;"()]|\.(?!\d)|:(?!\d)"#, with: " ", options: .regularExpression)
        let fixed = text.split(separator: " ").map { QuestionSketchParser.spelling(String($0)) }
        text = " " + fixed.joined(separator: " ") + " "
        for (from, to) in idioms { text = text.replacingOccurrences(of: from, with: to, options: .regularExpression) }
        return settled(withoutWhy(text)).split(separator: " ").joined(separator: " ")
    }

    /// "Which day is best for a hike, and why?" The pick comes with its reasons, so there's nothing left to explain.
    static func withoutWhy(_ text: String) -> String {
        let pick = #"\b(?:(?:best|worst|nicest|better|good|bad|ideal|perfect) (?:\w+ )?(?:days?|time|weekend|idea)|(?:what|which) (?:days?|time))\b"#
        return text.replacingOccurrences(of: "(\(pick).*?) (?:and )?(?:(?:tell me|say|explain) )?why(?: is (?:that|it)| that is| so)? *$", with: "$1", options: .regularExpression)
    }

    /// What can't follow "what is humidity" when it asks what humidity is. "What is humidity like tomorrow?" wants the reading.
    static let notReading = #"(?! (?:index |level )?(?:like|going|right now|now|today|tonight|tomorrow|this|at|on|in|for|outside|\w+day)\b)"#

    /// What "over" and "under" mean in a question, spelled out: "over 90" is above it, and "over lunch" is during it.
    /// Any "over" left after this means finished, as in "is the rain over?" and "will it be over 3 days from now?"
    static func settled(_ text: String) -> String {
        senses.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
    }

    /// The words in "half an inch" and "a couple of feet".
    private static let few = "an?|half|quarter|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|couple|few|several|of"

    private static let senses: [(String, String)] = {
        // Something the forecast has a number for, and not a length of time or somebody's age.
        let amount = #"(?=(?:an? )?-?(?:\d+(?:[./]\d+)?|\.\d+)(?![\d./:]| ?(?:days?|nights?|weeks?|months?|years?|hours?|hrs?|minutes?|mins?)\b)|(?:(?:"# + few + #") ){1,4}(?:inch(?:es)?|foot|feet)\b|(?:zero|freezing)\b)"#
        let someone = "(?<!one |people |adults |kids |children |those )"
        return [(someone + #"\b(?:under|(?:no more|less|fewer) than|(?:cold|cool|low|light)er than) "# + amount, "below "),
                (someone + #"\b(?:over|(?:more|greater) than|(?:hott|warm|high|strong)er than) "# + amount, "above "),
                (#"\bover night\b"#, "overnight"),
                (#"\bover (?:the |our |my )?((?:spring|winter|summer|fall|school|christmas|thanksgiving) )?break\b"#, "during $1vacation"),
                (#"\bover (?=(?:the|my|our|these) (?:\w+ ){0,3}?(?:weekend|week|month|year|season|summer|winter|spring|fall|days?(?! after)|nights?|hours?|holidays?|vacation)\b|(?:christmas|xmas|new year|thanksgiving|easter|(?:memorial|labor) day|breakfast|brunch|lunch|dinner)\b)"#, "during ")]
    }()

    /// Weather words, and names of outdoor plans, in phrases about something else. "Run the dishwasher" isn't a run,
    /// and nobody asking about ice cream wants to hear about icy roads.
    private static let idioms: [(String, String)] = [
        (#"\b(best|good|better|perfect|ideal) window (to|for)\b"#, "$1 time $2"),
        (#"\brun(ning)? (the |a |an |my |our |some )?(dishwasher|washer|washing machine|dryer|load|vacuum|meeting|program|update|backup|report|numbers|script|app|business|bath|car|engine|truck|mower)\b"#, "use the $3"),
        (#"\brun(ning)? (?:the |a |an |my |our |some |his |her )?(?:\w+ ){0,2}(heaters?|generators?|fans?|ac|a/c|air conditioner|humidifier|dehumidifier|furnace|sprinklers?|hose|pump|stove|oven|faucets?|taps?|water|cords?)\b"#, "use the $2"),
        (#"\brun (out )?(to|by|over to|into) (?!(the )?(park|beach|river|lake|trail|track)\b)"#, "go to "),
        (#"\b(ferry|ferries|trains?|bus|buses|subways?|shuttles?|flights?|planes?|races?|shows?) (still |be |going to be |going to )*run(ning)?\b"#, "$1 operate"),
        (#"\b(ice cream|iced (coffee|tea|latte)|ice (cubes?|maker|pack|bucket|chest)|(buy|bring|pick up|bags? of) (some |more )?ice|cold (brew|cuts?|medicine|sores?|pizza|beer|drinks?)|hot (dogs?|sauce|wings|pot|cakes?)|snow (peas?|crabs?|cones?)|frozen (pizza|foods?|dinners?|meals?|yogurt|peas|vegetables|fruit|turkey|chicken|meat|fish|drinks?|custard)|frosting|frosted (cookies|cakes?|cupcakes?|flakes|donuts?))\b"#, "food"),
        (#"\bfreezers?\b"#, "fridge"),
        (#"\bdefrost\w* (?!(the |my |our )?(car|truck|windshield|windows?)\b)"#, "clean "),
        (#"\b(have|has|had|got|get|getting|catch|catching|caught|fighting|with|over|for) (a|my|this) (bad |nasty |head |chest )?cold(?= ($|should|can|what|how|that|since|if|from|for))"#, "$1 $2 bug"),
        (#"\b(cloud (storage|computing|services?|drive|backups?|servers?|software|stocks?|account|sync)|icloud|(in|to|on|from) the cloud)\b"#, "computer"),
        (#"\bdry[ -]?clean(ing|ers?|ed)?\b"#, "errands"),
        (#"\bdry[ -]?(erase|wall|skin|cough|shampoo|ice|rub)\b"#, "thing"),
        (#"\b(skin|hands?|lips|throat|eyes?|hair|mouth|nose|scalp|knuckles) (is|are|feels?|gets?|getting|has been|have been) (so |really |very |super |always |all |getting |this )*(dry|cracked|chapped)\b"#, "$1 hurts"),
        (#"\b(more|less) (hot|warm|cold|cool|chilly)\b"#, "$1$2"), (#"\bmore(hot|warm|cold|cool|chilly)\b"#, "$1er"), (#"\bless(hot|warm)\b"#, "cooler"), (#"\bless(cold|cool|chilly)\b"#, "warmer"),
        (#"\bhoter\b"#, "hotter"), (#"\bchillyer\b"#, "colder"),
        // "Will I get caught in anything?" is about rain.
        (#"\bcaught (out )?in (anything|something|it|one|a downpour)\b"#, "rained on"),
        // "Yes or no?" asks nothing new.
        (#"\byes or no\b|\bor not\b(?! to\b)|\bor (no|nah|what|naw|so)(?= ($|today|tonight|tomorrow|this|on))"#, ""),
        (#"\bis (it|that) cool (if|with|that)\b"#, "is $1 okay $2"),
        (#"\bcool (movie|song|places?|things?|stuff|ideas?|gifts?|apps?|car|bar|spots?|restaurants?)\b"#, "fun $1"),
        (#"\bchill (out|with|some|my|wine|music|spot)\b"#, "relax $1"),
        (#"\b(warm|heat|reheat|cook)(ing)? (up )?(the |my |some )?(leftovers|food|soup|coffee|pizza|dinner|lunch|oven|bottle|milk)\b"#, "make $5"),
        (#"\bhigh (school\w*|scores?|five|chair|blood|cholesterol|end|tech|heels?|demand|interest|yield|rent|prices?)\b"#, "$1"),
        (#"\blow (battery|sodium|carbs?|fat|calorie|blood|interest|income|rates?|prices?|fares?)\b"#, "$1"),
        (#"\b(blood|tire|peer|water|sales|social|under) pressure\b"#, "$1 level"),
        (#"\b(rates?|prices?|fare|tax|toll|interest|fee|rent) hikes?\b|\bhike (the |interest )?(rates?|prices?|rent|taxes|fares?)\b"#, "increase"),
        (#"\b(hard|flash|google|thumb|food|blood|toy|usb|external|coat) drive\b"#, "$1 thing"),
        (#"\bwindows (updates?|\d+|pc|laptop|computer|machine)\b"#, "computer"),
        (#"\bdark (mode|chocolate|roast|web)\b"#, "$1"),
        (#"\b(take|taking|took|hop in|jump in) (a |the )?(quick |hot |cold |warm )?shower\b"#, "wash"),
        (#"\b(baby|bridal|wedding) shower\b"#, "party"),
        (#"\bsmoke (detectors?|alarms?)\b"#, "device"),
        (#"\brain ?checks?\b"#, "pass"),
        (#"\bhail (a|the) (cab|taxi|ride)\b"#, "get a ride"),
        (#"\b(play|playing|shoot|shooting) pool\b|\bpool (table|hall|league)\b|\bcar ?pool\b"#, "play cards"),
        (#"\b(that|this|it|would that|will that|does that) (going to |gonna )?fly( with \w+)?(?= ($|today|tonight|tomorrow|this|on))"#, "$1 work"),
        (#"\bclear (my|the|our) (calendar|schedule|cache|history|table|browser|inbox|desk)\b"#, "free $1 $2"),
        (#"\b(\d|one|two|three|four|five)[ -]stars?\b|\bstars? (ratings?|reviews?|hotels?|wars|trek)\b|\b(movie|pop|rock|dallas) stars?\b"#, "thing"),
        // "Riding home at 6 am I going to get soaked?" is six, and "am I".
        (#"\bat (\d{1,2}(?::\d\d)?) am i (gonna|going|gunna|supposed|likely|allowed|crazy|ok|okay|good|safe|better|in for|about|still|really)\b"#, "at $1, am i $2"),
        // When the caterer needs an answer isn't when the party is.
        (#"\b(needs?|wants?) (an answer|to know|a decision|to decide|a yes or no|a (?:head|final) ?count)(?: from (?:me|us))? (?:by |on )?(?:today|tonight|tomorrow|now|(?:sun|mon|tues|wednes|thurs|fri|satur)day)\b"#, "$1 $2"),
        // "In the next week" starts today. "Next week" starts Monday.
        (#"\b(in|over|for|during|within|through) the next week\b"#, "$1 the next 7 days"),
        // "Does it drop into the teens?" is a question about 19 degrees.
        (#"\b(drops?|dips?|falls?|gets?|goes|go|dropping|dipping|falling|getting|going) (?:down )?(?:in ?to|to|in) (?:the )?teens\b"#, "$1 down to 19"),
        (#"\b(drops?|dips?|falls?|gets?|goes|go|dropping|dipping|falling|getting|going) (?:down )?(?:in ?to|to|in) (?:the )?single digits\b"#, "$1 down to 9"),
        (#"\b(drops?|dips?|falls?|dropping|dipping|falling) (?:down )?(?:in ?to|to|in) the (?:20'?s|twenties)\b"#, "$1 down to 29"),
        (#"\b(drops?|dips?|falls?|dropping|dipping|falling) (?:down )?(?:in ?to|to|in) the (?:30'?s|thirties)\b"#, "$1 down to 39"),
        // "Should I push tennis from 6 to 8?" asks whether 8 is any good.
        (#"\b(push|move|switch|shift|bump|change|reschedule)((?: \w+){1,3}) from \d{1,2}(?::\d\d)?(?: ?[ap]m)? to (?=\d)"#, "hold$2 at "),
        // Teams with names out of a forecast.
        (#"\b(did|has|have|will|are|is|should) the (lightning|thunder|heat|storm|hurricanes?|avalanche|suns?|flames|rays|cyclones?|tornadoe?s?|blizzard) (going to |ever )?(sign\w*|draft\w*|trad(e|ing)\w*|hir(e|ing)\w*|fir(e|ing)d?|waive\w*)\b"#, "$1 the pro team $4"),
        (#"\b(the )?(lightning|thunder|heat|storm|hurricanes?|avalanche|suns?|flames|rays|cyclones?|tornadoe?s?|blizzard) (?=(games?|match|scores?|won|win|lose|lost|play|playing|plays|beat|tickets?|jersey|vs|versus|on tv|roster|trade)\b)"#, "the team ")
    ]

    // MARK: The kind of question

    private static let helpers = "will|would|is|are|am|do|does|did|can|could|should|shall|has|have|might|may|need|any"
    private static let askers = "what|when|which|how|where|why|who"

    /// "Can you tell me if it will rain" asks "will it rain".
    private static func opened(_ text: String) -> String {
        let lead = #"^ (?:(?:hey|hi|ok|okay|so|and|but|also|well|please|skyline|just) )*(?:(?:(?:can|could|would) you (?:please )?(?:tell|let|give|show|check|say)(?: (?:me|us))?(?: know)?|do you (?:know|think)|(?:i|we) (?:want|need|would like) to know|(?:i am |we are )?(?:wondering|curious)|(?:i|we) wonder|tell me|let me know|any idea) )?(?:if |whether )?"#
        return text.replacingOccurrences(of: lead, with: " ", options: .regularExpression)
    }

    private static func isYesNo(_ text: String) -> Bool {
        let core = opened(text)
        // "Think the game gets called?"
        if matches(#"^ (?:(?:so|ok|okay|hey) )*(?:you )?(?:think|guessing|reckon) (?!about)\w+"#, text) { return true }
        // "Good day to paint?"
        if matches(#"^ (?:a )?(good|bad|nice|great|decent|perfect|ok|okay|safe) (day|time|night|week|weekend|morning|afternoon|evening|idea|weather)\b"#, core) { return true }
        if matches("^ (\(helpers))\\b(?! (ideas?|suggestions?|advice)\\b)", core) { return true }
        if matches("\\b(\(askers))\\b", core) { return false }
        return matches("\\b(\(helpers)|going to) (it|i|we|you|they|he|she|there|the|my|our|this|that|be)\\b", core)
    }

    /// "Umbrella tomorrow?" has no verb to say what kind of question it is.
    private static func isFragment(_ text: String) -> Bool {
        !matches("\\b(\(helpers)|\(askers)|give|tell|show|explain|summar\\w+)\\b", text)
    }

    // MARK: Following up

    private static let fillers = #"\b(ok|okay|so|and|or|then|but|what|whats|how|about|on|in|at|the|this|that|for|next|\d+|am|pm|is|it|day|days)\b"#
    private static let times = #"\b((sun|mon|tues|wednes|thurs|fri|satur)days?|today|tonight|tomorrow|overnight|weekends?|weeks?|early|late|later|mornings?|afternoons?|evenings?|nights?|now|right)\b"#

    /// What is left of the question without its time and small words: "what about the wind Thursday?" is "wind".
    var topicWords: [String] {
        text.replacingOccurrences(of: Self.fillers, with: " ", options: .regularExpression)
            .replacingOccurrences(of: Self.times, with: " ", options: .regularExpression)
            .split { !$0.isLetter && $0 != "'" }.map(String.init)
    }

    /// What comes after a number that isn't a temperature: "3 pm", "20 mph", "2 inches".
    static let notDegrees = #"(?! ?(?:%|/|:|(?:am|pm|o'clock|percent|inch|inches|foot|feet|ft|cm|mm|mph|kmh|kph|km|knots|miles?|people|guests|kids|years?|weeks?|days?|hours?|minutes?|street|st)\b))"#

    /// "Above 60", "over 90f", "hit 32": the number after one of these words, unless it is a clock time or an amount.
    func number(after lead: String) -> Double? {
        let pattern = lead + #"(?: the)?(?: \w+)? (-?\d{1,3})"# + (voice.units.temperature == .fahrenheit ? "f?" : "c?") + #"\b"# + Self.notDegrees
        return Self.groups(pattern, text).flatMap { $0.last }.flatMap(Double.init)
    }

    /// A number the question measures the weather against: "over 20 mph", "under 50%", "at least half an inch", "a foot".
    struct Limit: Equatable, Sendable {
        var value: Double
        /// "mph", "inches". Empty when the question gives only a number.
        var unit: String
        var isBelow: Bool
        /// "Over 2 inches" leaves out 2 itself. "2 inches" and "at least 2" don't.
        var isStrict: Bool

        func holds(_ amount: Double) -> Bool { isBelow ? amount < value : isStrict ? amount > value : amount >= value }
    }

    /// The limit in these units. "Will we get 2 inches?" has one without a word like "over", but in "a 40% chance, will it rain?" the number is only news.
    func limit(_ units: String, needsWord: Bool = true) -> Limit? {
        let lead = #"\b(above|below|over|under|(?:more|less|longer) than|at least|past|exceed\w*|top\w*|hit\w*|reach\w*|(?:get|gets|up) to) "#
        // "2 to 4 inches" is a range.
        guard let hit = Self.groups((needsWord ? lead : "(?:\(lead))?") + #"(?:(?:an?|the|about|around|like) )*(?<!\d (?:to|or|and) )(?<![\d-])(\d+(?:[./]\d+)?|\.\d+|(?:"# + Self.few + ")(?: (?:" + Self.few + "))*) ?(" + units + #")(?: or (less|under|below))?"#, text),
              let value = Self.amount(hit[2]) else { return nil }
        let isBelow = ["below", "under", "less than"].contains(hit[1]) || !hit[4].isEmpty
        return Limit(value: value, unit: hit[3], isBelow: isBelow, isStrict: ["above", "over", "more than", "longer than", "past"].contains(hit[1]) || hit[1].hasPrefix("exceed") || hit[1].hasPrefix("top"))
    }

    /// "2.5", "1/2", "half an", "a couple of".
    private static func amount(_ words: String) -> Double? {
        let parts = words.split(separator: "/").compactMap { Double($0) }
        if let first = parts.first { return parts.count == 2 ? first / max(parts[1], 1) : first }
        if words.contains("half") { return 0.5 }
        if words.contains("quarter") { return 0.25 }
        return QuestionTime.count(words.replacingOccurrences(of: #"^(?:a )?(?=couple|few)"#, with: "a ", options: .regularExpression)).map(Double.init)
    }

    /// The same question about another stretch of time.
    func about(_ other: AskPeriod) -> AskQuestion {
        var out = self
        out.period = other
        return out
    }

    /// The same question, asked of a forecast that ends sooner.
    func within(_ end: Date) -> AskQuestion {
        var snapshot = voice.snapshot
        let last = voice.offset(end.addingTimeInterval(-3600))
        snapshot.report.hourly.removeAll { $0.time > end }
        snapshot.report.daily.removeAll { voice.offset($0.date) > last }
        var out = self
        out.voice = ForecastVoice(snapshot)
        out.voice.names = voice.names
        if let period { out.period?.end = min(period.end, end) }
        return out
    }

    /// "What about Thursday?" keeps the last question's topic. "And the wind?" keeps its time.
    func following(_ last: AskQuestion?) -> AskQuestion {
        var result = followingPrevious(last)
        guard let last else { return result }
        if let own = ForecastReplies.namedStorm(in: original) {
            result.stormContext = own
        } else if let previous = last.stormContext ?? ForecastReplies.namedStorm(in: last.original),
                  ForecastReplies.refersBackToStorm(original) {
            result.stormContext = previous
            result.followsStorm = true
            if topicWords.isEmpty, period != nil,
               has(#"^ (?:(?:ok|okay|so|and|or|then|but) )*(?:what|how) about\b|^ (?:and|or|then)\b"#),
               ForecastReplies(last).unavailableStormDetail() != nil {
                result.inheritedStormQuestion = last.inheritedStormQuestion ?? last.original
            }
        }
        return result
    }

    private func followingPrevious(_ last: AskQuestion?) -> AskQuestion {
        guard let last else { return self }
        if isPressing(last) {
            var out = last
            out.raw = last.raw + raw.dropFirst()
            out.period = period ?? last.period
            return out
        }
        guard has(#"^ (?:(?:ok|okay|so|and|or|then|but) )*(?:what|how) about\b|^ (?:and|or|then)\b"#) else { return self }
        var out = self
        // The danger check reads both questions, unless this one has moved on to the weather itself.
        if !has(ForecastReplies.weatherWords) { out.raw = last.raw + raw.dropFirst() }
        if topicWords.isEmpty {
            // Only a time: ask the last question again, about that time.
            guard period != nil else { return self }
            out.text = last.text.replacingOccurrences(of: Self.times, with: "", options: .regularExpression)
            out.isYesNo = last.isYesNo
        } else if period == nil {
            out.period = last.period
            out.reading.dayOffset = last.reading.dayOffset
            out.voice.names = last.voice.names
        }
        return out
    }

    /// "And if I crack the windows?", "just for five minutes?", "why not?" After a question that got a warning, it's that question again.
    private func isPressing(_ last: AskQuestion) -> Bool {
        let isExcuse = Self.matches(#"^ (?:(?:ok|okay|so|and|or|then|but|well|fine|hmm|sure|no|nah|yeah|yes|wait|please|oh|come on) )*(?:(?:what|how) (?:if|about (?:if|just|only|for|with))|if|even|only|just|for|with|without|not even|because|why|how come|are you sure|really|seriously|is that|does that|would that|will that|(?:it|he|she|they|i|we) (?:is|are|am|was|will|would|have|has|do|does|did|can|always|only|just)|(?:can|could) (?:i|we) (?:at least|still|just)|do(?:es)? (?:it|that) (?:still )?matter|that is|i am|it will|is it (?:ok|okay|safe|fine|better|different) (?:if|when|with|as long as))\b"#, raw)
        let isMore = Self.matches(#"^ (?:(?:ok|okay|so|well) )*(?:and|or|but|(?:what|how) about)\b"#, raw) && !has(ForecastReplies.weatherWords)
            && (asksLeave || !Self.matches(#"^ (?:\w+ ){0,3}(?:will|is|are|do|does|when|where|which|who)\b"#, raw))
        guard isExcuse || isMore, raw.split(separator: " ").count <= 14, !has(ForecastReplies.newSubject) else { return false }
        // Its own danger, or its own subject, comes first.
        let own = ForecastReplies(self)
        guard !own.isAboutSafety, ForecastReplies(last).isWarning else { return false }
        return isExcuse || ForecastReplies(joined(to: last)).danger() != nil
    }

    private func joined(to last: AskQuestion) -> AskQuestion {
        var out = last
        out.raw = last.raw + raw.dropFirst()
        return out
    }

    /// A part of a longer question takes the time the rest of it named.
    mutating func inherit(from whole: AskQuestion) {
        message = whole.message
        voice.names.merge(whole.voice.names) { own, _ in own }
        guard period == nil else { return }
        period = whole.period
        days = whole.days
        reading.dayOffset = whole.reading.dayOffset
        reading.name = whole.reading.name
        reading.isPastForecast = whole.reading.isPastForecast
    }

    // MARK: The time

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<hit.numberOfRanges).map { i in Range(hit.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }

    /// Days after today for the one day a question names.
    static func namedDay(_ text: String, _ reading: QuestionTime.Reading, _ v: ForecastVoice) -> Int? {
        if let days = reading.dayOffset { return days }
        if let name = groups(#"\b(?:(next) )?(sun|mon|tues|wednes|thurs|fri|satur)day'?s?\b"#, text),
           let wanted = weekdays.firstIndex(of: name[2] + "day") {
            let days = (wanted + 1 - v.calendar.component(.weekday, from: v.now) + 7) % 7
            return days == 0 && !name[1].isEmpty ? 7 : days
        }
        if matches(#"\btomorrow"#, text) { return 1 }
        if matches(#"\b(today|tonight|this (morning|afternoon|evening))"#, text) { return 0 }
        return nil
    }

    /// Every day the question names, in order, without repeats.
    private static func days(_ text: String, _ reading: QuestionTime.Reading, _ v: ForecastVoice) -> [Int] {
        guard let regex = try? NSRegularExpression(pattern: #"\b(next )?(today|tonight|tomorrow|(?:sun|mon|tues|wednes|thurs|fri|satur)day)\b"#) else { return [] }
        let weekday = v.calendar.component(.weekday, from: v.now)
        var found: [Int] = []
        for hit in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(hit.range(at: 2), in: text) else { continue }
            let word = String(text[range])
            let named = weekdays.firstIndex(of: word).map { ($0 + 1 - weekday + 7) % 7 }
            // "Next Tuesday", asked on a Tuesday, is a week away.
            var offset = named == 0 && hit.range(at: 1).location != NSNotFound ? 7 : named ?? (word == "tomorrow" ? 1 : 0)
            // A date a week or more out was rewritten to its weekday.
            if let far = reading.dayOffset, far >= 7, far % 7 == offset % 7 { offset = far }
            if !found.contains(offset) { found.append(offset) }
        }
        return found
    }

    static func day(_ offset: Int, _ v: ForecastVoice, name: String? = nil, isNamed: Bool = true) -> AskPeriod {
        let start = offset == 0 ? v.now : v.start(ofDay: offset)
        // Late in the evening, "today" means the rest of the night.
        if offset == 0, v.hour(v.now) >= 20 { return part("night", 0, v, isNamed: isNamed) }
        return AskPeriod(shape: .day, start: start, end: v.start(ofDay: offset + 1), name: name ?? v.day(start), isNamed: isNamed)
    }

    static func part(_ word: String, _ offset: Int, _ v: ForecastVoice, isNamed: Bool = true) -> AskPeriod {
        let hourNow = v.hour(v.now)
        // At 2 AM "tonight" is the night already under way.
        let underway = word == "night" && offset == 0 && hourNow < 5
        let (from, to): (Int, Int) = switch word {
        case "early morning": (5, 9)
        case "morning": (6, 12)
        case "afternoon": (12, 18)
        case "late afternoon": (15, 18)
        case "evening": (17, 22)
        case "late night": (21, 27)
        default: underway ? (0, 7) : (18, 30)
        }
        let start = v.time(day: offset, hour: from), end = v.time(day: offset, hour: to)
        let isNight = word.hasSuffix("night")
        // "Christmas morning", not "Christmas Day morning".
        let day = offset == 0 ? "this" : v.day(v.start(ofDay: offset)).replacingOccurrences(of: "Christmas Day", with: "Christmas")
        // "Late tomorrow afternoon", "early Thursday morning".
        let lead = word.hasPrefix("early ") ? "early " : word.hasPrefix("late ") ? "late " : "", bare = String(word.dropFirst(lead.count))
        let name = isNight && offset == 0 ? "\(lead)tonight" : "\(lead)\(day) \(bare)"
        return AskPeriod(shape: .part, start: offset == 0 ? max(start, min(v.now, end)) : start, end: end,
                         name: name, isNamed: isNamed, isNight: isNight)
    }

    private static func days(_ from: Int, _ count: Int, _ name: String, _ v: ForecastVoice) -> AskPeriod {
        AskPeriod(shape: .days, start: from == 0 ? v.now : v.start(ofDay: from), end: v.start(ofDay: from + count), name: name)
    }

    private static func number(_ word: String) -> Int? {
        Int(word) ?? ["a": 1, "one": 1, "two": 2, "couple": 2, "couple of": 2, "three": 3, "few": 3, "several": 4, "four": 4,
                      "five": 5, "six": 6, "seven": 7, "ten": 10][word]
    }

    private static func period(_ text: String, _ reading: QuestionTime.Reading, _ v: ForecastVoice) -> AskPeriod? {
        let weekday = v.calendar.component(.weekday, from: v.now) // 1 = Sunday
        // "Between now and New Year's", "by Christmas", "before the 28th". Past the end of the forecast, the end is as far as it goes.
        if reading.isDeadline, let day = reading.dayOffset, day > 0 {
            let last = v.lastDay.map(v.offset) ?? day
            if day > last { return days(0, last + 1, "through \(v.day(v.start(ofDay: last)))", v) }
            let name = reading.name ?? v.day(v.start(ofDay: day))
            return matches(#"\bbefore\b"#, text) ? days(0, day, "before \(name)", v) : days(0, day + 1, "through \(name)", v)
        }
        let count = #"(\d+|a|one|two|three|four|five|six|seven|ten|few|several|(?:a )?couple(?: of)?)"#

        // "Before Friday", "after tomorrow", "after the weekend", "the day after Christmas".
        if let hit = groups(#"\b(day )?(before|after) (?:the )?(weekend|(?<=after )(?:today|tonight|tomorrow)|(?:sun|mon|tues|wednes|thurs|fri|satur)day)\b(?!'| (?:morning|afternoon|evening|night|at))"#, text) {
            let isWeekend = hit[3] == "weekend"
            let named = isWeekend ? (weekday == 1 ? 0 : 7 - weekday) : ["today": 0, "tonight": 0, "tomorrow": 1][hit[3]] ?? ((weekdays.firstIndex(of: hit[3]) ?? 0) + 1 - weekday + 7) % 7
            // A date a week or more out was rewritten to its weekday.
            let day = reading.dayOffset.flatMap { $0 >= 7 && $0 % 7 == named ? $0 : nil } ?? named
            let last = v.lastDay.map(v.offset) ?? day
            let name = isWeekend ? "the weekend" : v.day(v.start(ofDay: day))
            if !hit[1].isEmpty {
                let other = hit[2] == "after" ? day + 1 : day - 1
                if other >= 0 { return Self.day(other, v) }
            } else if hit[2] == "before", day > 0 {
                return days(0, day, "before \(name)", v)
            } else if hit[2] == "after", last > day + (isWeekend ? 1 : 0) {
                let first = day + (isWeekend && weekday != 1 ? 2 : 1)
                if last >= first { return days(first, last - first + 1, "after \(name)", v) }
            }
        }
        // Several days.
        // "Now through Friday", "between now and Thursday".
        if let hit = groups(#"\b(?:now (?:and|until|through|to)|(?<!day )through) (sun|mon|tues|wednes|thurs|fri|satur)day\b"#, text), let named = weekdays.firstIndex(of: hit[1] + "day") {
            let last = (named + 1 - weekday + 7) % 7
            if last > 0 { return days(0, last + 1, "through \(v.day(v.start(ofDay: last)))", v) }
        }
        if let stretch = weekPart(text, weekday, v) { return stretch }
        // "Christmas weekend" is the holiday and the days off around it.
        if let hit = groups(#"\b(sun|mon|tues|wednes|thurs|fri|satur)day weekend\b"#, text), let named = weekdays.firstIndex(of: hit[1] + "day"), let offset = reading.dayOffset {
            let name = "\((v.names[offset] ?? v.day(v.start(ofDay: offset))).replacingOccurrences(of: "Christmas Day", with: "Christmas")) weekend"
            // Sunday is 0. A Tuesday or Wednesday holiday keeps the ordinary weekend.
            let around: (first: Int, count: Int)? = switch named {
            case 0: (offset - 1, 2)
            case 1: (offset - 2, 3)
            case 4: (offset, 4)
            case 5: (offset, 3)
            case 6: (offset, 2)
            default: nil
            }
            if let around { return days(max(0, around.first), around.count, name, v) }
        }
        if matches(#"\bweekend"#, text) {
            let away = weekday == 1 ? 0 : 7 - weekday
            if matches(#"\bnext weekend"#, text) { return days(away + (weekday == 1 ? 6 : 7), 2, "next weekend", v) }
            return days(away, weekday == 1 ? 1 : 2, "this weekend", v)
        }
        if let run = groups(#"\b(sun|mon|tues|wednes|thurs|fri|satur)day (?:to|through|until|and) (sun|mon|tues|wednes|thurs|fri|satur)day\b"#, text),
           !matches(#"\b(or|than|versus|vs|better|move|switch|change|push|postpone|reschedule|pick|choose|decide|compare)\b"#, text) || matches(#"\bthrough\b"#, text),
           let first = weekdays.firstIndex(of: run[1] + "day"), let last = weekdays.firstIndex(of: run[2] + "day") {
            let from = (first + 1 - weekday + 7) % 7
            let length = (last - first + 7) % 7 + 1
            return days(from, length, "\(run[1].capitalized)day through \(run[2].capitalized)day", v)
        }
        if matches(#"\bnext week\b"#, text), reading.dayOffset == nil, !matches(#"\b(sun|mon|tues|wednes|thurs|fri|satur)day"#, text) {
            let monday = (2 - weekday + 7) % 7
            return days(monday == 0 ? 7 : monday, 7, "next week", v)
        }
        if let ahead = groups(#"\b(?:next|coming|following) "# + count + #" days?\b"#, text) ?? groups(#"\b(next few|coming) days\b"#, text) {
            let n = max(1, min(number(ahead[1].replacingOccurrences(of: "a couple", with: "couple")) ?? 3, 10))
            return days(0, n, n == 1 ? "tomorrow" : "the next \(n) days", v)
        }
        if matches(#"\b(this|the|my|our|all|coming|rest of the|for the|of the) (coming |whole |entire |rest of the )?week\b(?! after)|\bweek ahead\b|\b(7|seven|10|ten)[ -]day\b|\bweekly\b|\ball week\b|\bthis week's\b|\ba good week\b"#, text),
           namedDayOnly(text, reading) == false {
            // Tuesday's "rest of the week" ends Sunday. By Saturday it means the week ahead.
            if matches(#"\brest of (the|this|my) week\b"#, text), (2...6).contains(weekday) { return days(0, 9 - weekday, "the rest of the week", v) }
            return days(0, 7, "this week", v)
        }

        let day = namedDay(text, reading, v)

        // Hours.
        if let next = groups(#"\bnext (?:"# + count + #" )?(hours?|minutes?|hrs?|mins?)\b"#, text) {
            let isMinutes = next[2].hasPrefix("min")
            let n = max(1, min(number(next[1].replacingOccurrences(of: "a couple", with: "couple")) ?? 1, isMinutes ? 600 : 48))
            let name = "the next \(next[1].isEmpty ? "" : "\(n) ")\(n == 1 && next[1].isEmpty ? next[2] : isMinutes ? "minutes" : n == 1 ? "hour" : "hours")"
            return AskPeriod(shape: .hours, start: v.now, end: v.now.addingTimeInterval(Double(n) * (isMinutes ? 60 : 3600)), name: name)
        }
        if let hours = clockPeriod(text, day, v) { return hours }

        // Parts of a day.
        let hourNow = v.hour(v.now)
        if let parts = joinedParts(text, day, v) { return parts }
        if matches(#"\bduring the day\b|\bday ?time\b|\bdaylight hours\b"#, text) {
            let offset = day ?? (hourNow >= 17 ? 1 : 0)
            return AskPeriod(shape: .hours, start: max(v.now, v.time(day: offset, hour: 8)), end: v.time(day: offset, hour: 18), name: "during the day\(offset == 0 ? "" : " \(v.day(v.start(ofDay: offset)))")")
        }
        // "Is it all day or just the morning?" is about the day.
        if let day, matches(#"\b(all|whole|entire) day or\b|\bor (is it |will it be |for )?(all|the whole|the entire) day\b"#, text) { return Self.day(day, v) }
        for (pattern, word, over) in [(#"\bearly (?:in the |\w+ )?morning\b|\bbefore sunrise\b|\bat dawn\b"#, "early morning", 9),
                                      (#"\bmornings?\b"#, "morning", 11),
                                      (#"\blate(?:r)? (?:this |in the )?afternoon\b"#, "late afternoon", 17), (#"\bafternoons?\b"#, "afternoon", 17),
                                      (#"\blate (?:at |\w+day |tomorrow )?(?:tonight|night)\b|\blate \w+day evening\b"#, "late night", 24),
                                      (#"\bevenings?\b|\blate (?:in the day|\w+day|tomorrow)\b"#, "evening", 21), (#"\b(tonight|overnight|nights?)\b"#, "night", 24)]
        where matches(pattern, text) {
            // "Tomorrow night" was rewritten to "tomorrow evening" for the older parser. Undo that here.
            let night = word == "evening" && matches(#"\bnight\b"#, " \(reading.original.lowercased()) ")
            let offset = day ?? (hourNow >= over && !matches(#"\bthis\b"#, text) ? 1 : 0)
            return part(night ? "night" : word, offset, v)
        }
        if let day { return Self.day(day, v) }
        if reading.isNow { return AskPeriod(shape: .now, start: v.now, end: v.now.addingTimeInterval(3600), name: "right now") }
        if matches(#"\b(later|rest of (the|my) day|soon|end of the day)\b"#, text) { return Self.day(0, v) }
        return nil
    }

    /// "Later this week", "early next week", "midweek".
    private static func weekPart(_ text: String, _ weekday: Int, _ v: ForecastVoice) -> AskPeriod? {
        let sunday = (8 - weekday) % 7, monday = sunday + 1
        if matches(#"\b(early|beginning of|start of|first (half|part) of) next week\b|\bnext week (early|at the start)\b"#, text) { return days(monday, 2, "early next week", v) }
        if matches(#"\b(late|later|end of|second half of) next week\b"#, text) { return days(monday + 3, 3, "late next week", v) }
        if matches(#"\bmid-?\s?week\b|\bmiddle of (the|this) week\b"#, text) { return day((4 - weekday + 7) % 7, v) }
        if matches(#"\blater? (this|in the|on this|on in the) week\b|\b(?<!by )(?<!before )(?<!by the )(the )?end of (the|this) week\b|\brest of (the|this) week after\b"#, text), !matches(#"\bby (the )?end\b"#, text), sunday >= 2 {
            return days(2, sunday - 1, "later this week", v)
        }
        return nil
    }

    /// "This afternoon and tonight", "Friday night into Saturday". But "morning or afternoon?" is a choice within the day.
    private static func joinedParts(_ text: String, _ day: Int?, _ v: ForecastVoice) -> AskPeriod? {
        let part = "(morning|afternoon|evening|night|tonight)s?"
        if let hit = groups("\\b\(part) (and|or|into|through|to|until) (?:into |through |on |the |tomorrow |early |\\w+day )*\(part)\\b", text) {
            let first = hit[1] == "tonight" ? "night" : hit[1], second = hit[3] == "tonight" ? "night" : hit[3]
            let order = ["morning", "afternoon", "evening", "night"]
            guard let i = order.firstIndex(of: first), let j = order.firstIndex(of: second), i != j else { return nil }
            let offset = day ?? 0
            if hit[2] == "or", first == "morning" { return Self.day(offset, v) }
            let from = part_(first, offset, v), to = part_(second, i < j ? offset : offset + 1, v)
            guard to.end > v.now else { return nil }
            return AskPeriod(shape: .hours, start: from.start, end: to.end, name: "\(from.name) \(i < j ? "and" : "into") \(i < j && offset > 0 ? second : to.name)")
        }
        // "Tonight and tomorrow", "Friday night into Saturday".
        guard matches(#"\b(tonight|overnight|night|evening) (and|into|through) (into )?(tomorrow|\w+day)\b(?! (morning|afternoon|evening|night))"#, text), !matches(#"\b(or|than|vs|versus|better)\b"#, text) else { return nil }
        let offset = matches(#"\b(tonight|overnight) (and|into|through)\b"#, text) ? 0 : day ?? 0
        let from = part_("night", offset, v), next = v.start(ofDay: offset + 1)
        let isInto = matches(#"\binto\b"#, text)
        return AskPeriod(shape: .hours, start: from.start, end: isInto ? v.time(day: offset + 1, hour: 12) : v.start(ofDay: offset + 2), name: "\(from.name) \(isInto ? "into" : "and") \(v.day(next))")
    }

    private static func part_(_ word: String, _ offset: Int, _ v: ForecastVoice) -> AskPeriod { part(word, offset, v) }

    /// "This week" with a day named ("Thursday of this week") is about the day.
    private static func namedDayOnly(_ text: String, _ reading: QuestionTime.Reading) -> Bool {
        reading.dayOffset != nil || matches(#"\b(sun|mon|tues|wednes|thurs|fri|satur)day\b|\b(today|tomorrow|tonight)\b"#, text)
    }

    /// "At 3", "around 5:30 pm", "between 2 and 5", "from 9 to noon", "after 4", "before 10 am".
    private static func clockPeriod(_ text: String, _ day: Int?, _ v: ForecastVoice) -> AskPeriod? {
        let isLate = matches(#"\b(tonight|evening|night|afternoon|dinner)\b"#, text)
        // "Tonight around 11, or should he wait until morning?"
        let isTonight = matches(#"\b(?:tonight|this evening) (?:at |around |about |by |like )?\d{1,2}\b|\b\d{1,2}(?::\d{2})? (?:o'?clock )?(?:tonight|this evening)\b"#, text)
        // "My train to work is at 7."
        let isEarly = !isTonight && matches(#"\bmorning\b"#, text) || (!isLate && matches(#"\b(((go|goes|going|get|gets|getting|drive|driving|drives|walk\w*|bike|biking|ride|riding|run|running|head\w*|leav\w*|commut\w*|train|bus|subway|way|trip|off|back|be|take|taking|kids) (\w+ )?to (work|school|class|the office|the gym|mass|church))|school bus|bus stop|breakfast|wake up|alarm|sunrise)\b"#, text) && !matches(#"\b(after|from|home|leaving|leave)\b"#, text))
        let isNight = matches(#"\b(tonight|night|midnight)\b"#, text)
        // "The crew starts at 7 tomorrow", "I leave at 6:15 tomorrow". But a game or a party starts at 7 in the evening.
        let startsDay = matches(#"\b(crews?|shift|job ?site|starts? work|class|school|leav(e|ing)|head(ing)? out|hit(ting)? the road|get(ting)? up|set(ting)? off|race|marathon|half|5k|10k|tee (time|off)|pour|concrete|contractors?|deliver(y|ies)|movers)\b"#, text)
            && !matches(#"\b(leav(e|ing) (work|school|the office|the gym)|gets? off|ends?|party|concert|game|movie|show|dinner|drinks|date|recital|gala|wedding)\b"#, text)
        /// "At 6" and "between 4 and 8", with no am or pm: what the question says, or the next time it comes round while people are up.
        func waking(_ from: Int, _ until: Int) -> (from: Int, to: Int) {
            let to = until < from ? until + 12 : until, late = (from: from + 12, to: to + 12)
            if from == 12 { return isNight && until == 12 ? (24, 24) : (12, to) }
            if isEarly { return (from, to) }
            // "Walking home at 1 tonight".
            if isNight, from <= 4 { return (from + 24, to + 24) }
            if isLate { return to + 12 <= 28 ? late : (from, to) }
            if let day, day > 0 { return from < (startsDay ? 4 : 8) ? late : (from, to) }
            for option in [(from: from, to: to), late] where option.from >= 6 && option.from < 24 && v.time(day: 0, hour: option.from) > v.now.addingTimeInterval(-600) { return option }
            return from >= 6 ? (from, to) : late
        }
        func hour(_ raw: String, _ meridiem: String) -> Int? {
            guard let n = Int(raw), (0...24).contains(n) else { return nil }
            if n > 12 || n == 0 { return n % 24 }
            if meridiem.hasPrefix("a") { return n % 12 }
            if meridiem.hasPrefix("p") { return n % 12 + 12 }
            return waking(n, n).from
        }
        func place(_ hour: Int) -> Int {
            if let day { return day }
            return v.time(day: 0, hour: hour) < v.now.addingTimeInterval(-3600) ? 1 : 0
        }
        /// "at 5 PM", "at 5 PM tomorrow", "at 9 AM Thursday".
        func name(_ hour: Int, _ offset: Int) -> String { v.at(v.time(day: offset, hour: hour)) }

        let clock = #"(\d{1,2})(?::\d{2})? ?(am|pm)?"#
        let range = groups(#"\b(?:between|from) "# + clock + #" ?(?:and|to|until|till|til|-|–) ?"# + clock + #"\b"#, text)
            ?? groups(#"\b"# + clock + #" ?(?:-|–|to|until|till) ?(\d{1,2})(?::\d{2})? ?(am|pm)\b"#, text)
        if let range, var from = Int(range[1]), var to = Int(range[3]), (0...24).contains(from), (0...24).contains(to) {
            if range[2].isEmpty, range[4].isEmpty {
                if (1...12).contains(from), (1...12).contains(to) { (from, to) = waking(from, to) }
            } else if !range[2].isEmpty, range[4].isEmpty {
                // "10 am to 2", "8 pm to 11".
                from = hour(range[1], range[2]) ?? from
                while to <= from { to += 12 }
            } else {
                // "4 to midnight", "10 to 2 pm".
                let until = hour(range[3], range[4]) ?? to
                to = until == 0 ? 24 : until
                from = hour(range[1], !range[2].isEmpty ? range[2] : to == 24 ? "pm" : range[4]) ?? to
                if from > to { from = hour(range[1], "am") ?? from }
            }
            if from < to {
                let offset = place(to)
                let start = v.time(day: offset, hour: from), end = v.time(day: offset, hour: to)
                return AskPeriod(shape: .hours, start: start, end: end.addingTimeInterval(3600), name: "from \(v.range(start, end))")
            }
        }
        let units = #"(?! ?(?:°|%|degrees?|percent|inch|inches|feet|ft|miles?|mph|km|days?|hours?|hrs?|minutes?|mins?|people|kids|st\b|nd\b|rd\b|th\b|/|\d))"#
        guard let hit = groups(#"\b(?:(at|by|around|about|before|after|until|till|til|past|for|from) )?(\d{1,2})(?::\d{2})? ?(am|pm|o'?clock)\b"#, text)
                ?? groups(#"\b(at|by|around|before|after|until|till|til|past) (\d{1,2})(?::\d{2})?\b"# + units, text)?.appending("") else { return nil }
        guard var at = hour(hit[2], hit[3]) else { return nil }
        // Midnight ends the day it's named with.
        if at == 0 { at = 24 }
        let offset = place(at), moment = v.time(day: offset, hour: at)
        switch hit[1] {
        case "after", "past", "from":
            let end = at >= 21 ? v.time(day: offset, hour: at + 6) : v.start(ofDay: offset + 1)
            return AskPeriod(shape: .hours, start: moment, end: end, name: "after \(name(at, offset))")
        case "before", "by", "until", "till", "til":
            let start = offset == 0 ? v.now : v.time(day: offset, hour: min(6, at))
            return AskPeriod(shape: .hours, start: start, end: moment.addingTimeInterval(3600), name: "before \(name(at, offset))")
        default:
            // A walk or a run takes more than one hour's column.
            let length = matches(#"\b(walk|run|hike|ride|game|practice|golf|party|picnic|wedding|match|concert)"#, text) ? 2 : 1
            return AskPeriod(shape: .hour, start: moment, end: moment.addingTimeInterval(Double(length) * 3600), name: "at \(name(at, offset))")
        }
    }
}

private extension Array where Element == String {
    func appending(_ item: String) -> [String] { self + [item] }
}
