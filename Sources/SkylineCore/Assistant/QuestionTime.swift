import Foundation

/// Rewrites the times people name into words the question parser already knows: "on Christmas" becomes
/// "on Friday", "the 24th" becomes "Thursday", "after school" becomes "at 3 pm". Without this a question
/// about Christmas was answered with this morning's rain chance.
public enum QuestionTime {
    public struct Reading: Equatable, Sendable {
        /// The question as it was asked.
        public var original: String
        /// The question with every named time in the parser's own words.
        public var question: String
        /// Days after today when the question names a single day.
        public var dayOffset: Int?
        /// The name to say back: "Christmas Eve", "December 24".
        public var name: String?
        /// The name again, when the day is a holiday.
        public var holiday: String?
        /// The day named is past the last day of the forecast.
        public var isPastForecast = false
        /// The day named is the end of the time asked about: "between now and New Year's".
        public var isDeadline = false
        /// The question is about a time that is already over ("yesterday", "last night").
        public var isHistory = false
        /// "Now", "right now", "at the moment".
        public var isNow = false
    }

    public static func read(_ question: String, now: Date, timeZone: TimeZone, lastDay: Date? = nil) -> Reading {
        let cal = ForecastGrounding.calendar(timeZone)
        let today = cal.startOfDay(for: now)
        var text = " " + question.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        var out = Reading(original: question, question: question)

        // "The 24th through the 28th" is Thursday through Monday.
        for (range, words) in dateRanges(in: text, today: today, calendar: cal, timeZone).reversed() { text.replaceSubrange(range, with: words) }

        func offset(_ day: Date) -> Int { cal.dateComponents([.day], from: today, to: cal.startOfDay(for: day)).day ?? 0 }
        /// Replaces the phrase with the day in the parser's words and remembers it. `time` is a clock time on that day, " at 9 am".
        func use(_ day: Date, name: String, at range: Range<String.Index>, time: String = "") {
            let days = offset(day)
            out.dayOffset = days
            out.name = name
            out.isDeadline = time.isEmpty && match(#"\b(?:(?:between )?now (?:and|until|till|through|to)|(?<!day )before|until|till|by) (?:the )?$"#, String(text[..<range.lowerBound])) != nil
            if let lastDay, !out.isDeadline, cal.startOfDay(for: day) > cal.startOfDay(for: lastDay) { out.isPastForecast = true }
            let word = days == 0 ? "today" : days == 1 ? "tomorrow" : ForecastClock.weekdayLong(day, timeZone)
            text.replaceSubrange(range, with: " \(word)\(time) ")
        }

        if match(#"\b(yesterday|last night|last week|last weekend|last month|earlier today|when was the last time|when (?:was|were|did) the last|the last time (?:it|we|there|new york))\b"#, text) != nil { out.isHistory = true }
        // "How much rain have we had?" and "did it snow?" are over too. "Did they say it would?" isn't.
        if match(#"\bhow (?:much|many)\b.*\b(?:rain|snow|inches|precipitation|rainfall|snowfall)\b.*\b(?:have|has|had|did (?:it|we)|was|were|fell|fallen)\b|\bdid (?:it|we) (?:rain|snow|freeze|get|have)\b|\b(?:what|how \w+) (?:was|were) (?:the |our |it )(?:highs?|lows?|temp\w*|weather|rain\w*|snow\w*|wind\w*|heat|on|over|last)\b(?!.*\b(?:again|supposed|today|tomorrow|tonight|this week\w*|next|rest of)\b)|\bwas (?:it|there)\b(?! (?:supposed|going|meant))|\bhas it (?:rained|snowed|been)\b"#, text) != nil,
           match(#"\b(?:will|expect|expected|coming|going to|supposed)\b"#, text) == nil { out.isHistory = true }
        // "Three days from now" isn't now, and neither is "from now on".
        if match(#"\b(right now|just now|(?<!from )now|currently|at the moment|this minute)\b"#, text) != nil { out.isNow = true }

        // Holidays first: "Christmas Eve" must not be read as Christmas. A day named outright wins, unless the two are compared.
        let isDayNamed = match(#"\b(today|tonight|tomorrow|(?:mon|tues|wednes|thurs|satur)day|(?<!black )friday|(?<!easter )sunday)\b"#, text) != nil && match(#"\b(or|than|vs|versus|and|through)\b"#, text) == nil
        // "Before the holiday", "over the holidays": the next one, when it is close.
        if let hit = match(#"\b(?:over|during|for|through) the holidays\b"#, text) { text.replaceSubrange(hit.range, with: " this week ") }
        if !isDayNamed, let hit = match(#"\b(?:the|this) holiday\b(?! (?:party|parties|lights|market|shopping|season|decorations|sale))"#, text),
           let near = Holiday.allCases.filter({ $0 != .christmasEve && $0 != .newYearsEve }).compactMap({ holiday in holiday.next(from: today, calendar: cal).map { (holiday, $0) } }).filter({ (0...13).contains(offset($0.1)) }).min(by: { $0.1 < $1.1 }) {
            use(near.1, name: near.0.name, at: hit.range)
            out.holiday = near.0.name
        }
        // Midnight Mass is on Christmas Eve, and walking home from it at 1:15 is already Christmas.
        if !isDayNamed, match(#"\b(?:christmas|xmas)\b"#, text) == nil, let mass = match(#"\bmidnight mass\b"#, text) {
            let late = #"\b((?:at|around|about|by) (?:12|1|2)(?::\d\d)?)(?! ?(?:am|pm)\b|:|\d)"#
            text.replaceSubrange(mass.range, with: match(late, text) == nil ? "late night mass christmas eve" : "mass christmas day")
            if let hit = match(late, text) { text.replaceSubrange(hit.range, with: "\(hit.groups[0]) am") }
        }
        for holiday in Holiday.allCases where !isDayNamed && out.holiday == nil {
            guard let hit = match(holiday.pattern, text), let day = holiday.next(from: today, calendar: cal) else { continue }
            use(day, name: holiday.name, at: hit.range)
            out.holiday = holiday.name
            break
        }
        if out.dayOffset == nil, let hit = match(#"\bday after tomorrow\b"#, text),
           let day = cal.date(byAdding: .day, value: 2, to: today) {
            use(day, name: ForecastClock.weekdayLong(day, timeZone), at: hit.range)
        }
        // "In a few days" isn't one day.
        if out.dayOffset == nil, let hit = ahead("days?", some: "a few|several", in: text), let first = cal.date(byAdding: .day, value: 2, to: today), let last = cal.date(byAdding: .day, value: 4, to: today) {
            text.replaceSubrange(hit.range, with: " \(ForecastClock.weekdayLong(first, timeZone)) through \(ForecastClock.weekdayLong(last, timeZone)) ".lowercased())
        }
        // "In 3 days", "5 days from now", "two weeks from today".
        for (unit, component, size) in [("days?", Calendar.Component.day, 1), ("weeks?", .day, 7), ("months?", .month, 1), ("years?", .year, 1)] where out.dayOffset == nil {
            guard let hit = ahead(unit, in: text), let day = cal.date(byAdding: component, value: hit.count * size, to: today) else { continue }
            // "A year from now" has today's date, so it needs the year.
            use(day, name: offset(day) < 7 ? ForecastClock.weekdayLong(day, timeZone) : dateName(day, cal) + (offset(day) < 365 ? "" : ", \(cal.component(.year, from: day))"), at: hit.range)
        }
        if out.dayOffset == nil, let found = calendarDate(in: text, today: today, calendar: cal) {
            use(found.day, name: found.name, at: found.range)
        }

        // "A week from Saturday".
        if out.dayOffset == nil, let hit = match(#"\b(?:a|one) week (?:from|after) (?:this |next )?(today|tomorrow|(?:sun|mon|tues|wednes|thurs|fri|satur)day)\b"#, text) {
            let word = hit.groups[0], weekday = cal.component(.weekday, from: today)
            let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            let ahead = word == "today" ? 0 : word == "tomorrow" ? 1 : ((names.firstIndex(of: word) ?? 0) + 1 - weekday + 7) % 7
            if let day = cal.date(byAdding: .day, value: ahead + 7, to: today) { use(day, name: dateName(day, cal), at: hit.range) }
        }

        // "In 45 minutes", "half an hour from now".
        let soon = #"(?:(\d+) min\w*|half an hour|a half hour|a few minutes"#
        if let hit = match("\\bin (?:about |like )?\(soon)|a bit|a minute)\\b(?: from now\\b)?|\\b\(soon)) from now\\b", text) {
            let then = now.addingTimeInterval(Double(hit.groups.compactMap { Int($0) }.first ?? 30) * 60)
            text.replaceSubrange(hit.range, with: cal.component(.hour, from: then) == cal.component(.hour, from: now) ? " in the next hour " : " \(offset(then) == 0 ? "today" : "tomorrow") at \(clock(cal.component(.hour, from: then))) ")
        }
        // "In two hours" and "48 hours from now" are clock times on whatever day they land.
        if let hit = ahead("(?:and a half )?hours?(?: and a half)?", in: text),
           let then = cal.date(byAdding: .minute, value: hit.count * 60 + (text[hit.range].contains("half") ? 30 : 0), to: now) {
            use(then, name: offset(then) < 7 ? ForecastClock.weekdayLong(then, timeZone) : dateName(then, cal), at: hit.range, time: " at \(clock(cal.component(.hour, from: then)))")
        }
        // "Dinner at 7:30" has its own time.
        let hasClock = match(#"\b\d{1,2}(?::\d{2})? ?(?:am|pm)\b|\b(?:at|around|by|for) \d{1,2}(?::\d{2})?\b(?! ?(?:people|of|degrees|°|%|inch|mph|miles?|days?|hours?|minutes?))"#, text) != nil
        for (pattern, words) in (hasClock ? [] : routines) + periods {
            guard let hit = match(pattern, text) else { continue }
            let filled = words.replacingOccurrences(of: "$1", with: hit.groups.first ?? "")
            text.replaceSubrange(hit.range, with: " \(filled) ")
        }
        let cleaned = text.split(separator: " ").joined(separator: " ")
        let original = question.lowercased().replacingOccurrences(of: "’", with: "'").split(separator: " ").joined(separator: " ")
        out.question = cleaned == original ? question : cleaned
        return out
    }

    /// The holiday on a day, for the forecast the model reads.
    public static func holiday(on day: Date, timeZone: TimeZone) -> String? {
        let cal = ForecastGrounding.calendar(timeZone)
        let start = cal.startOfDay(for: day)
        return Holiday.allCases.first { $0.next(from: start, calendar: cal) == start }?.name
    }

    /// The hours most people keep, for a question that gives no clock time. Order matters: longer phrases first.
    private static let routines: [(String, String)] = [
        (#"\b(?:this |the )?(?:morning commute|commute to work|drive to work|way to work)\b"#, "commute at 8 am"),
        (#"\b(?:this |the )?(?:evening commute|commute home|drive home|way home|rush hour)\b"#, "commute at 5 pm"),
        (#"\bbefore work\b"#, "before 9 am"),
        (#"\bafter work\b|\b(?:when|once|after|as soon as) i (?:get|am) (?:off|out of|out|done with|done|home from)(?: of| from| at)?(?: work)?\b|\b(?:getting|get) (?:off|out of) work\b(?! early| late)"#, "at 5 pm"),
        (#"\bwhile (?:i am|we are|he is|she is) at work\b|\bduring (?:my |the )?(?:shift|work ?day|work)\b"#, "from 9 am to 5 pm"),
        (#"\b(?:before school|school (?:drop[- ]?off|bus)|drop(?:ping)? (?:off )?(?:the |my |our )?kids?(?: off)?(?: at school)?|bus stop|walk\w* (?:the kids )?to school)\b"#, "bus stop at 8 am"),
        (#"\bafter school\b|\bschool (?:pick[- ]?up|dismissal)\b|\b(?:when|after) school (?:lets|gets|is) out\b|\bpick(?:ing)? up (?:the |my |our )?kids?(?: from school)?\b"#, "at 3 pm"),
        (#"\bafter breakfast\b"#, "after 9 am"), (#"\bbefore lunch(?:time)?\b"#, "before 12 pm"), (#"\bafter lunch(?:time)?\b"#, "after 1 pm"),
        (#"\bbefore (?:dinner|supper)\b"#, "before 6 pm"), (#"\bafter (?:dinner|supper)\b"#, "after 7 pm"), (#"\bbefore (?:i go to )?bed(?:time)?\b|\bat bedtime\b"#, "at 10 pm"),
        (#"\b(?:at |around |for |during |to )?breakfast\b"#, "breakfast at 8 am"), (#"\b(?:at |around |for |during |to )?brunch\b"#, "brunch at 11 am"),
        (#"\b(?:at |around |for |during |to )?happy hour\b"#, "happy hour at 5 pm"),
        (#"\b(?:at |around |for |during |to )?(?:lunch|lunchtime|midday)\b"#, "lunch at 12 pm"),
        (#"\b(?:at |around |for |to |during )?(?:dinner|dinnertime|supper)\b(?: tonight)?"#, "dinner at 6 pm")
    ]

    /// Parts of the day in the parser's words.
    private static let periods: [(String, String)] = [
        (#"\b(?:at |around |by )?noon\b"#, "at 12 pm"),
        (#"\bmidnight (mass|service|snack|run|showing)\b"#, "late night $1"), (#"\b(?:at |around |by )?midnight\b"#, "at 12 am"),
        (#"\btomorrow night\b"#, "tomorrow evening"),
        (#"\b((?:sun|mon|tues|wednes|thurs|fri|satur)day) night\b"#, "$1 evening"),
        (#"\btoday evening\b"#, "tonight")
    ]

    private struct Hit { var range: Range<String.Index>; var text: String; var groups: [String] }

    private static func match(_ pattern: String, _ text: String) -> Hit? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(found.range, in: text) else { return nil }
        let groups = (1..<found.numberOfRanges).map { i -> String in
            Range(found.range(at: i), in: text).map { String(text[$0]) } ?? ""
        }
        return Hit(range: range, text: String(text[range]), groups: groups)
    }

    static func count(_ word: String) -> Int? {
        if let n = Int(word) { return (0...240).contains(n) ? n : nil }
        if word.hasPrefix("a couple") { return 2 }
        return ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "a few": 3, "several": 3][word]
    }

    /// How far ahead "in 3 days", "3 days from now" or "in three days' time" is, in the unit given.
    private static func ahead(_ unit: String, some: String = #"\d+|an?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|a couple(?: of)?|a few|several"#, in text: String) -> (count: Int, range: Range<String.Index>)? {
        let much = "(\(some)) \(unit)(?:(?:'s?)? time)?"
        guard let hit = match("\\bin (?:about |like )?\(much)\\b(?: from (?:now|today)\\b)?|\\b\(much) from (?:now|today)\\b", text),
              let count = hit.groups.first(where: { !$0.isEmpty }).flatMap(count) else { return nil }
        return (count, hit.range)
    }

    private static func clock(_ hour: Int) -> String { "\(hour % 12 == 0 ? 12 : hour % 12) \(hour < 12 ? "am" : "pm")" }

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august",
                                 "september", "october", "november", "december"]

    /// "December 24".
    static func dateName(_ day: Date, _ cal: Calendar) -> String {
        "\(months[cal.component(.month, from: day) - 1].capitalized) \(cal.component(.day, from: day))"
    }

    /// "The 24th through the 28th", "Dec 24-28" and "12/24 to 12/27", in weekdays when they are close enough to have a forecast.
    private static func dateRanges(in text: String, today: Date, calendar cal: Calendar, _ timeZone: TimeZone) -> [(Range<String.Index>, String)] {
        let month = "(?:" + months.map { String($0.prefix(3)) }.joined(separator: "|") + #")[a-z]*\.? "#
        let first = #"(?:the \d{1,2}(?:st|nd|rd|th)|\d{1,2}(?:st|nd|rd|th)|"# + month + #"\d{1,2}(?:st|nd|rd|th)?|\d{1,2}/\d{1,2})"#
        guard let hit = match("\\b(\(first))\\s?(?:through|to|until|and|-)\\s?(\(first)|\\d{1,2})\\b(?!\\s?(?:inch|people|degrees|%|/))", text),
              let from = calendarDate(in: hit.groups[0].hasPrefix("the ") || hit.groups[0].first?.isLetter == true || hit.groups[0].contains("/") ? hit.groups[0] : "the \(hit.groups[0])", today: today, calendar: cal)?.day else { return [] }
        let second = hit.groups[1]
        let end = second.contains("/") || second.contains(where: \.isLetter) ? calendarDate(in: second.hasPrefix("the ") || !(second.first?.isNumber ?? false) || second.contains("/") ? second : "the \(second)", today: today, calendar: cal)?.day
            : calendarDate(in: "the \(second)th", today: today, calendar: cal)?.day
        guard let end, let away = cal.dateComponents([.day], from: today, to: from).day, let length = cal.dateComponents([.day], from: from, to: end).day, away < 7, (1...6).contains(length) else { return [] }
        return [(hit.range, " \(ForecastClock.weekdayLong(from, timeZone).lowercased()) through \(ForecastClock.weekdayLong(end, timeZone).lowercased()) ")]
    }

    /// "December 24", "Dec 24th", "12/24", "the 24th".
    private static func calendarDate(in text: String, today: Date, calendar cal: Calendar)
        -> (day: Date, name: String, range: Range<String.Index>)? {
        func next(month: Int?, day: Int) -> Date? {
            let start = cal.date(byAdding: .day, value: -1, to: today) ?? today
            var parts = DateComponents(day: day)
            parts.month = month
            guard let found = cal.nextDate(after: start, matching: parts, matchingPolicy: .strict) else { return nil }
            return cal.startOfDay(for: found)
        }
        func name(_ day: Date) -> String { dateName(day, cal) }
        let short = months.map { String($0.prefix(3)) }.joined(separator: "|")
        if let hit = match(#"\b("# + short + #")[a-z]*\.? (\d{1,2})(?:st|nd|rd|th)?\b"#, text),
           let month = months.firstIndex(where: { $0.hasPrefix(hit.groups[0]) }), let number = Int(hit.groups[1]),
           let day = next(month: month + 1, day: number) {
            return (day, name(day), hit.range)
        }
        if let hit = match(#"\b(\d{1,2})/(\d{1,2})\b(?! ?(?:an? |of an? )?(?:inch|foot|mile|hour))"#, text), let month = Int(hit.groups[0]), (1...12).contains(month),
           let number = Int(hit.groups[1]), let day = next(month: month, day: number) {
            return (day, name(day), hit.range)
        }
        if let hit = match(#"\bthe (\d{1,2})(?:st|nd|rd|th)\b(?! (?:floor|street|st|ave\w*|grade|birthday|anniversary|mile|hole|inning|hour|time|story|precinct|ward|district|century|year)\b)"#, text), let number = Int(hit.groups[0]),
           let day = next(month: nil, day: number) {
            return (day, name(day), hit.range)
        }
        return nil
    }

    private enum Holiday: CaseIterable {
        case christmasEve, christmas, newYearsEve, newYearsDay, mlk, valentines, presidents, stPatricks, easter
        case mothers, memorial, juneteenth, fathers, independence, labor, columbus, halloween, veterans
        case blackFriday, thanksgiving

        var name: String {
            switch self {
            case .christmasEve: "Christmas Eve"
            case .christmas: "Christmas Day"
            case .newYearsEve: "New Year's Eve"
            case .newYearsDay: "New Year's Day"
            case .mlk: "Martin Luther King Jr. Day"
            case .valentines: "Valentine's Day"
            case .presidents: "Presidents' Day"
            case .stPatricks: "St. Patrick's Day"
            case .easter: "Easter"
            case .mothers: "Mother's Day"
            case .memorial: "Memorial Day"
            case .juneteenth: "Juneteenth"
            case .fathers: "Father's Day"
            case .independence: "the Fourth of July"
            case .labor: "Labor Day"
            case .columbus: "Columbus Day"
            case .halloween: "Halloween"
            case .veterans: "Veterans Day"
            case .blackFriday: "Black Friday"
            case .thanksgiving: "Thanksgiving"
            }
        }

        var pattern: String {
            switch self {
            case .christmasEve: #"\b(?:christmas|xmas) eve\b|\bsanta\b(?=.*\b(?:fly\w*|flight|sleigh|deliver\w*|trip|weather)\b)"#
            case .christmas: #"\b(?:christmas|xmas)(?: day)?\b(?! (?:lights|tree|photos?|pictures?|movies?|wreath|decorations|shopping|party|packages?|presents?|gifts?|cards?|cookies|concert|parade|market|pageant|break|vacation|season|sweater|play|show))"#
            case .newYearsEve: #"\bnew year'?s'? eve\b|\bnye\b|\bball drop\w*\b"#
            case .newYearsDay: #"\bnew year'?s?'?(?: day)?\b"#
            case .mlk: #"\bmlk(?: jr)?(?: day)?\b|\bmartin luther king(?: jr\.?)?(?: day)?\b"#
            case .valentines: #"\bvalentine'?s?(?: day)?\b"#
            case .presidents: #"\bpresident'?s'? day\b"#
            case .stPatricks: #"\bst\.? (?:patrick|patty|paddy)'?s?(?: day)?\b"#
            case .easter: #"\beaster(?: sunday)?\b"#
            case .mothers: #"\bmother'?s'? day\b"#
            case .memorial: #"\bmemorial day\b"#
            case .juneteenth: #"\bjuneteenth\b"#
            case .fathers: #"\bfather'?s'? day\b"#
            case .independence: #"\b(?:the )?(?:fourth|4th) of july\b|\bjuly (?:4th|fourth|4)\b|\bindependence day\b"#
            case .labor: #"\blabou?r day\b"#
            case .columbus: #"\bcolumbus day\b|\bindigenous peoples?'?s? day\b"#
            case .halloween: #"\bhalloween\b|\btrick.or.treat(?:ing)?\b"#
            case .veterans: #"\bveteran'?s'? day\b"#
            case .blackFriday: #"\bblack friday\b"#
            case .thanksgiving: #"\bthanksgiving(?: day)?\b"#
            }
        }

        /// The first one on or after `today`.
        func next(from today: Date, calendar cal: Calendar) -> Date? {
            let year = cal.component(.year, from: today)
            return [year, year + 1].compactMap { date(in: $0, cal) }.first { $0 >= today }
        }

        private func date(in year: Int, _ cal: Calendar) -> Date? {
            func fixed(_ month: Int, _ day: Int) -> Date? { cal.date(from: DateComponents(year: year, month: month, day: day)) }
            /// The `n`th given weekday (1 = Sunday) of a month.
            func nth(_ n: Int, _ weekday: Int, _ month: Int) -> Date? {
                guard let first = fixed(month, 1) else { return nil }
                let shift = (weekday - cal.component(.weekday, from: first) + 7) % 7
                return cal.date(byAdding: .day, value: shift + (n - 1) * 7, to: first)
            }
            switch self {
            case .christmasEve: return fixed(12, 24)
            case .christmas: return fixed(12, 25)
            case .newYearsEve: return fixed(12, 31)
            case .newYearsDay: return fixed(1, 1)
            case .mlk: return nth(3, 2, 1)
            case .valentines: return fixed(2, 14)
            case .presidents: return nth(3, 2, 2)
            case .stPatricks: return fixed(3, 17)
            case .easter: return easter(year, cal)
            case .mothers: return nth(2, 1, 5)
            case .memorial:
                guard let last = fixed(5, 31) else { return nil }
                return cal.date(byAdding: .day, value: -((cal.component(.weekday, from: last) - 2 + 7) % 7), to: last)
            case .juneteenth: return fixed(6, 19)
            case .fathers: return nth(3, 1, 6)
            case .independence: return fixed(7, 4)
            case .labor: return nth(1, 2, 9)
            case .columbus: return nth(2, 2, 10)
            case .halloween: return fixed(10, 31)
            case .veterans: return fixed(11, 11)
            case .blackFriday: return nth(4, 5, 11).flatMap { cal.date(byAdding: .day, value: 1, to: $0) }
            case .thanksgiving: return nth(4, 5, 11)
            }
        }

        /// Western Easter (the anonymous Gregorian algorithm).
        private func easter(_ y: Int, _ cal: Calendar) -> Date? {
            let a = y % 19, b = y / 100, c = y % 100
            let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
            let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7
            let m = (a + 11 * h + 22 * l) / 451
            let n = h + l - 7 * m + 114
            return cal.date(from: DateComponents(year: y, month: n / 31, day: n % 31 + 1))
        }
    }
}
