import Foundation

/// Turns the way people type into plain words: "r we getting rain sat 5ish" becomes "are we getting rain saturday around 5".
/// Capitals and punctuation stay, because they mark the names of places and the parts of a longer question.
enum QuestionWords {
    static func respell(_ question: String) -> String {
        var text = " " + question.replacingOccurrences(of: "[’‘`´]", with: "'", options: .regularExpression) + " "
        for (from, to) in signs { text = replace(from, in: text, with: to) }
        text = eachWord(in: text) { words[$0] ?? contraction($0) ?? nearest($0) }
        for (digit, word) in numbers.enumerated() {
            // "Until nine tonight", "at six". But "at one point" and "around five inches" aren't times.
            text = replace("\\b(at|until|by|before|after|around|from|between) \(word)\\b(?! (?:point|of|time|another|more|or two|and a half|hundred)\\b)\(units)", in: text, with: "$1 \(digit + 1)")
            text = replace("(?<=\\b(?:from|between) \\d{1,2}) (and|to|until) \(word)\\b\(units)", in: text, with: " $1 \(digit + 1)")
        }
        for (from, to) in days + clocks { text = replace(from, in: text, with: to) }
        text = quarterTo(text)
        if matches(#"\b(today|tonight|tomorrow|\w+day|mornings?|afternoons?|evenings?|nights?|eve|christmas|weekend|[ap]m|shift|working|works?|party|game|event|open|hours)\b"#, text) {
            for (from, to) in spans { text = replace(from, in: text, with: to) }
        }
        return text.split(separator: " ").joined(separator: " ")
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        text.replacingOccurrences(of: "(?i)" + pattern, with: template, options: .regularExpression)
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: "(?i)" + pattern, options: .regularExpression) != nil
    }

    /// Changes one word at a time and leaves everything between them alone.
    private static func eachWord(in text: String, _ change: (String) -> String?) -> String {
        var out = "", word = ""
        func flush() {
            guard !word.isEmpty else { return }
            out += change(word.lowercased()) ?? word
            word = ""
        }
        for character in text {
            if character.isLetter || (character == "'" && !word.isEmpty) || (character.isNumber && word.isEmpty && out.last.map { $0 == " " } == true) || (character.isNumber && word.first?.isNumber == true) {
                word.append(character)
            } else {
                flush()
                out.append(character)
            }
        }
        flush()
        return out
    }

    // MARK: Words

    private static let signs: [(String, String)] = [
        // "Good morning. Will it rain?" isn't about the morning.
        (#"^\s*(?:(?:hey|hi|hello|yo|ok|okay)[ ,]+)?(?:good (?:morning|afternoon|evening|day)|hello|hi|hey|yo)(?: (?:skyline|there|everyone|all|again))?\s*[.!,]+\s"#, " "),
        (#"^\s*(?:morning|evening)(?: (?:skyline|everyone|all))?\s*[.!]+\s"#, " "),
        (#"\bu\b(?!\.)"#, "you"), (#"\br(?= (?:you|we|they|there|the|my|our|roads?|schools?|trains?)\b)"#, "are"),
        (#"^\s*good (?:morning|afternoon|evening)\s+(?=(?:will|is|are|can|could|would|what|what's|whats|how|how's|do|does|should|any|when|which|please|i|i'm|im|we|my)\b)"#, " "),
        (#"\bill (?=(?:be|go|need|have|take|get|probably|just|bring|wear)\b)"#, "i will "),
        (#"\bw/o\b"#, "without"), (#"\bb/w\b|\bbtwn\b|\bbetwn\b"#, "between"), (#"\bw/\s?(?=\w)"#, "with "),
        (#"(?<=\w)\s?&\s?(?=\w)"#, " and "), (#"(?<=\d)\s?[–—]\s?(?=\d)|(?<=day)[–—](?=\w)"#, "-")
    ]

    private static let words: [String: String] = [
        "lookin": "looking", "goin": "going", "gettin": "getting", "rainin": "raining", "snowin": "snowing", "freezin": "freezing", "comin": "coming", "blowin": "blowing", "walkin": "walking",
        "runnin": "running", "drivin": "driving", "doin": "doing", "feelin": "feeling", "nothin": "nothing", "anythin": "anything", "mornin": "morning", "evenin": "evening", "pourin": "pouring",
        "hes": "he is", "shes": "she is", "ima": "i am going to", "tryna": "trying to", "finna": "going to", "kinda": "kind of", "sorta": "sort of", "outta": "out of", "oughta": "ought to", "shoulda": "should have",
        "ur": "your", "ya": "you", "wat": "what", "wut": "what", "wht": "what", "cuz": "because", "bc": "because",
        "gonna": "going to", "gona": "going to", "gunna": "going to", "wanna": "want to", "gotta": "have to", "hafta": "have to", "lemme": "let me", "gimme": "give me",
        "abt": "about", "tho": "though", "thru": "through", "til": "until", "till": "until", "approx": "about", "prob": "probably", "probs": "probably", "def": "definitely",
        "pls": "please", "plz": "please", "thx": "", "ty": "", "lol": "", "lmao": "", "haha": "", "omg": "", "ugh": "", "smh": "", "tbh": "", "imo": "", "btw": "", "fyi": "", "idk": "",
        "2moro": "tomorrow", "2morrow": "tomorrow", "2mrw": "tomorrow", "tmrw": "tomorrow", "tmr": "tomorrow", "tmw": "tomorrow", "tmo": "tomorrow", "tomo": "tomorrow", "tmrrw": "tomorrow", "2day": "today",
        "2nite": "tonight", "2night": "tonight", "tn": "tonight", "tnite": "tonight", "nite": "night", "rn": "right now",
        "wknd": "weekend", "wkend": "weekend", "wk": "week", "hr": "hour", "hrs": "hours", "mins": "minutes", "deg": "degrees", "degs": "degrees", "temps": "temperatures",
        "its": "it is", "im": "i am", "ive": "i have", "itll": "it will", "thats": "that is", "theres": "there is", "whats": "what is", "whens": "when is", "wheres": "where is", "hows": "how is",
        "whos": "who is", "youre": "you are", "theyre": "they are", "weve": "we have", "cannot": "can not",
        "isnt": "is not", "arent": "are not", "wasnt": "was not", "wont": "will not", "cant": "can not", "dont": "do not", "doesnt": "does not", "didnt": "did not", "shouldnt": "should not",
        "wouldnt": "would not", "couldnt": "could not", "havent": "have not", "hasnt": "has not", "aint": "is not", "won't": "will not", "can't": "can not", "ain't": "is not",
        "shoud": "should", "shuold": "should", "shold": "should", "woud": "would", "wil": "will", "wll": "will", "tomatos": "tomatoes", "sprikle": "sprinkle", "windey": "windy", "snoe": "snow",
        "gril": "grill", "propain": "propane", "propaine": "propane", "jenerator": "generator", "jenny": "genny", "barbaque": "barbecue", "barbacue": "barbecue", "flodded": "flooded", "carbin": "carbon",
        "strom": "storm", "athsma": "asthma", "asma": "asthma", "asthama": "asthma", "teh": "the", "stroms": "storms", "humidty": "humidity", "umberella": "umbrella", "umbrela": "umbrella", "weathr": "weather", "whether's": "weather is", "tempature": "temperature", "temprature": "temperature", "frezing": "freezing", "freazing": "freezing", "thunderstrom": "thunderstorm", "thunderstroms": "thunderstorms"
    ]

    /// "It's" and "doesn't", opened up.
    private static func contraction(_ word: String) -> String? {
        guard let mark = word.firstIndex(of: "'") else { return nil }
        let stem = String(word[..<mark]), end = String(word[word.index(after: mark)...])
        switch end {
        case "t" where stem.hasSuffix("n"): return "\(stem.dropLast()) not"
        case "m": return "\(stem) am"
        case "re": return "\(stem) are"
        case "ll": return "\(stem) will"
        case "ve": return "\(stem) have"
        case "d" where ["i", "we", "you", "they", "he", "she", "it"].contains(stem): return "\(stem) would"
        case "s" where ["it", "that", "there", "here", "what", "when", "where", "how", "who", "he", "she"].contains(stem): return "\(stem) is"
        default: return nil
        }
    }

    /// The long words a weather question turns on, for "saterday" and "thunderstrom".
    private static let keys = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "tomorrow", "tonight", "weekend", "morning", "afternoon", "evening",
                               "weather", "forecast", "temperature", "humidity", "thunderstorm", "thunderstorms", "lightning", "umbrella", "christmas", "thanksgiving", "hurricane",
                               "tornado", "sunscreen", "snowstorm", "overnight", "tomatoes"]
    /// The words that can make a question dangerous. "Genarator" once slipped past the rule for generators and got a "Yes".
    private static let hazards = ["generator", "generators", "charcoal", "propane", "kerosene", "monoxide", "carbon", "detector", "detectors", "alarm", "garage", "basement", "indoors", "inside", "grill", "heater", "heaters",
                                  "flooded", "flooding", "floodwater", "evacuate", "evacuation", "warning", "warnings", "thunder", "toddler", "infant", "puppy", "windows"]
    /// Real words one letter away from those.
    private static let real: Set<String> = ["leather", "feather", "heather", "whether", "mourning", "sundae", "sundry", "moaning", "lighting", "christian", "christians", "temperate", "overweight", "foremost",
                                            "forecaster", "forecasted", "humidifier",
                                            "generate", "generates", "generated", "generation", "generations", "carton", "garbage", "heated", "header", "headers", "hater", "haters", "healer", "healers", "hearer",
                                            "profane", "floored", "flooring", "evaluate", "evaluation", "warming", "waning", "warping", "warring", "warding", "earning", "poppy", "peppy", "widow", "widows", "insider",
                                            "grille", "grilled", "defector", "detected"]

    private static func nearest(_ word: String) -> String? {
        guard word.count >= 5, !real.contains(word), word.allSatisfy(\.isLetter), !keys.contains(word) else { return nil }
        func near(_ key: String, _ limit: Int) -> Bool {
            abs(key.count - word.count) <= limit && word != key + "s" && word.first == key.first && distance(word, key) <= limit
        }
        guard !hazards.contains(word) else { return nil }
        return keys.first { near($0, $0.count >= 8 ? 2 : 1) } ?? hazards.first { near($0, $0.count >= 9 ? 2 : 1) }
    }

    /// Letters added, dropped, changed, or swapped with a neighbour.
    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var rows = [Array(0...b.count)]
        for i in 1...a.count {
            var row = [i]
            for j in 1...b.count {
                var best = min(rows[i - 1][j] + 1, row[j - 1] + 1, rows[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { best = min(best, rows[i - 2][j - 2] + 1) }
                row.append(best)
            }
            rows.append(row)
        }
        return rows[a.count][b.count]
    }

    // MARK: Days

    private static let day = "(?:mon|tues|wednes|thurs|fri|satur|sun)day"

    private static let days: [(String, String)] = [
        (#"\btues?\b\.?"#, "tuesday"), (#"(?<!\bto )(?<!\bbe )(?<!\bget )(?<!\bgetting )\bweds?\b\.?"#, "wednesday"), (#"\b(?:thurs?|thu)\b\.?"#, "thursday"), (#"\bfri\b\.?"#, "friday"), (#"\bmon\b\.?"#, "monday"),
        (#"(?<!\bi )(?<!\bwe )(?<!\bhe )(?<!\bshe )(?<!\bthey )(?<!\bjust )(?<!\bhave )\bsat\b(?! (?:down|outside|out|by|there|around)\b| in (?!the (?:morning|afternoon|evening)))\.?"#, "saturday"),
        // "Sun" is usually the sun.
        (#"\b(saturday|friday)(\s?[-/,]\s?| and | or | to | through )sun\b"#, "$1$2sunday"), (#"\bsun(?= (?:morning|afternoon|evening|night|am\b|pm\b|at \d))"#, "sunday"),
        (#"\b(on|next|this|until|through|by|before|after|coming) sun\b(?! (?:is|comes?|goes|sets?|rises?|out|will|screen|block)\b)"#, "$1 sunday"),
        (#"\b(rain|snow|weather|forecast|wind|temperatures?|temp|highs?|lows?|game|beach|storms?) sun(?=\s*(?:\?|$))"#, "$1 sunday"),
        ("\\b(\(day))\\s?-\\s?(\(day))\\b", "$1 through $2"), ("\\b(\(day))\\s?/\\s?(\(day))\\b", "$1 and $2"),
        ("\\b(\(day)|tomorrow|today) (?:in the )?am\\b", "$1 morning"), ("\\b(\(day)|tomorrow|today) (?:in the )?pm\\b", "$1 afternoon"),
        // "First thing tomorrow", "first thing in the morning".
        ("\\bfirst thing (?:on )?(\(day)|tomorrow|today)(?: morning)?\\b", "early $1 morning"), (#"\bfirst thing(?: in the morning)?\b|\bcrack of dawn\b"#, "early in the morning")
    ]

    // MARK: Clock times

    private static let numbers = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
    private static let units = #"(?!\s?(?:°|%|-|/|:|\d|(?:degrees?|percent|inch|inches|in\b|feet|foot|ft|miles?|mi|mph|km|cm|mm|k|days?|hours?|hrs?|weeks?|months?|years?|yrs?|minutes?|mins?|people|kids|guests|times|blocks|bucks|dollars|st|nd|rd|th|floors?|flights?|stars?|point|x)\b))"#
    private static let clock = #"(1[0-2]|0?[1-9])((?::[0-5]\d)?)\s?((?:[ap]m\b)?)"#

    private static let clocks: [(String, String)] = [
        (#"\b([ap])\.\s?m\b\.?"#, "$1m"), (#"\b(\d{1,2})\.([0-5]\d)\s?([ap]m)\b"#, "$1:$2 $3"),
        // "530am", "at 530", "at 1730".
        (#"\b(1[0-2]|[1-9])([0-5]\d)\s?([ap]m)\b"#, "$1:$2 $3"),
        // But "around 100" and "at 105" are temperatures.
        (#"\b(at|around|by|before|after|until|from) (1[0-2]|[2-9]|1(?=[1-5]\d\b))([0-5]\d)\b"# + units, "$1 $2:$3"), (#"\b(at|around|by|before|after|until|from) ([01]\d|2[0-3])([0-5]\d)\b"# + units, "$1 $2:$3"),
        // "7ish", "around 6-ish", "noonish".
        (#"\bnoon-?\s?ish\b"#, "noon"), (#"\b(at|around|by|before|after|about|until|from) (\d{1,2}(?::\d{2})?)\s?([ap]m)?\s?-?ish\b"#, "$1 $2 $3"), (#"\b(?:like )?(\d{1,2}(?::\d{2})?)\s?([ap]m)?\s?-?ish\b"#, "around $1 $2"),
        (#"\b(?:(?:at|around|about|by) )?half past (\d{1,2})\b"#, "at $1:30"), (#"\b(?:(?:at|around|about|by) )?(?:a )?quarter (?:past|after) (\d{1,2})\b"#, "at $1:15"),
        // "4 to midnight", "9 to noon".
        (#"(\d\s?(?:[ap]m)?)\s?(?:-|to|until)\s?midnight\b"#, "$1 to 12 am"), (#"(\d\s?(?:[ap]m)?)\s?(?:-|to|until|and)\s?noon\b"#, "$1 to 12 pm"), (#"\bnoon\s?(?:-|to|until|and)\s?(?=\d)"#, "12 pm to "),
        (#"\b(from|between) (?:about|around|like|roughly|maybe|probably) (?=\d)"#, "$1 "),
        // "My 5:30 game", "landing 6:40 tonight".
        (#"(?<!\bat )(?<!\bby )(?<!\bto )(?<!\bor )(?<!\band )(?<!\bfrom )(?<!\baround )(?<!\babout )(?<!\bbefore )(?<!\bafter )(?<!\buntil )(?<!\bbetween )(?<!\bpast )(?<!-)\b((?:1[0-2]|0?[1-9]):[0-5]\d)\b(?! (?:pace|mile|split|marathon|per))"#, "at $1")
    ]

    /// "5-7 tonight", "1 to 6", "at 6 and again around 9". Only when the question is about a day or a time.
    private static let spans: [(String, String)] = [
        (#"(?<!\bfrom )(?<!\bbetween )(?<![\d.:/-])\b"# + clock + #"\s?(?:-|to|until)\s?"# + clock + units, "from $1$2 $3 to $4$5 $6"),
        (#"\bbetween "# + clock + #"\s?-\s?"# + clock + units, "from $1$2 $3 to $4$5 $6"),
        (#"\b(?:at|around|about|like) "# + clock + #" (?:and|(?<!m )or)(?: then)?(?: again)?(?: at| around| about| like)? "# + clock + units, "from $1$2 $3 to $4$5 $6")
    ]

    /// "Quarter to 8" is 7:45.
    private static func quarterTo(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)\b(?:(?:at|around|about|by) )?(?:a )?quarter (?:to|until|of|before) (\d{1,2})\b"#),
              let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let all = Range(hit.range, in: text),
              let number = Range(hit.range(at: 1), in: text).flatMap({ Int(text[$0]) }), (1...12).contains(number) else { return text }
        return text.replacingCharacters(in: all, with: "at \(number == 1 ? 12 : number - 1):45")
    }
}
