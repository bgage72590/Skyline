import Foundation

/// Which way a yes or no question leans, and which part of a longer question asks something.
/// "Will the weather be a problem?" and "is the weather fine?" want opposite words for the same forecast,
/// and a wrong "yes" is worse than none.
extension AskQuestion {
    /// Yes would mean the weather gets in the way: "will it be a problem?", "am I going to get soaked?",
    /// "is it too hot to run?", "should we move it inside?"
    var asksTrouble: Bool {
        has(#"\b(problems?|issues?|trouble|worr(y|ied|ying)|concern(ed|s)?|nervous|dangerous|risky|unsafe|hazardous|sketchy|treacherous|mistake|crazy|stupid|dumb|insane|miserable|awful|horrible|terrible|brutal|rough|bad|nightmare|sucks?|soaked|drenched|muddy|soggy|stuck|stranded)\b"#)
            || has(#"\b(ruin|spoil|affect|impact|delay|cancel|postpone|reschedul|interfer|interrupt|disrupt)\w*\b|\b(get in the way|mess(es|ed)? (up|with)|call(ed)? (it )?off|rain(ed)? (out|on)|push(ed)? (it )?back|slow (me|us|it|things|traffic|down)|hold (me|us) up)\b"#)
            || has(#"\btoo (hot|cold|warm|cool|chilly|freezing|wet|dry|damp|soggy|muddy|windy|gusty|breezy|humid|muggy|sticky|dark|bright|sunny|cloudy|foggy|hazy|smoky|rainy|snowy|stormy|icy|slick|slippery|late|early|soon|much|strong|high|low|deep|rough|bad|dangerous|risky)\b|\b(get|gets|getting|be) (wet|rained on|blown (away|around|over))\b"#)
            || has(#"\b(should|do|does|need|have|better|smarter|wise|wiser) .*\b(skip|avoid|wait|hold off|move|switch|stay (home|in|inside|indoors)|(go|come|eat|sit|dine|be|do it|have it|hold it|bring (it|them|everything|everyone)|take (it|them)) (inside|indoors))\b"#)
    }

    /// Yes would mean all is well: "will the power stay on?", "are my pipes going to be ok?", "is it safe?"
    var asksFine: Bool {
        !asksTrouble && has(#"\b(ok|okay|safe|safely|fine|alright|all right|surviv\w*|make it|holds? up|stay(s|ing)? (on|dry|put|up|open|clear|alive)|in the clear|passable)\b"#)
    }

    /// Two things to pick from, so neither yes nor no answers it: "is it safe, or are the roads icy?", "walk or take the bus?"
    var isChoice: Bool { has(Self.choice) }

    private static let choice: String = {
        let sky = #"(rain\w*|snow\w*|sleet|ice|icy|sun|sunny|clear|cloud\w*|overcast|gr[ae]y|dry|wet|warm\w*|hot\w*|cold\w*|cool\w*|chilly|mild|windy|calm|humid|nice|gross|crappy|light|dark)"#
        return #"\bor (will|would|is|are|am|do|does|can|could|should|did|has|have|might) (it|i|we|you|they|he|she|the|that|this|there|my|our)\b"#
            + #"|\bor (just |maybe |better to |am i better off )*(wait|stay|skip|cancel|postpone|reschedule|hold off|later|drive|uber|order|cook inside|leave (it|them)|go (inside|in|home)|take (the|a|an|my) (bus|train|subway|car|cab|taxi|uber|ferry|metro)|(too|still) \w+)\b"#
            + "|\\b\(sky) or (be |just |mostly |more )*\(sky)\\b"
    }()

    /// The parts that ask something, when the question also says something: "Flying out Thursday, will it be windy?"
    /// Each part keeps the time the whole question named. Empty when the question is all one part.
    var asks: [AskQuestion] {
        let parts = Self.clauses(original)
        guard parts.count > 1 else { return [] }
        let day = Self.namedDay(text, reading, voice)
        return parts.filter(\.isAsk).map { part in
            var ask = AskQuestion(part.text, voice.snapshot)
            // "My flight is Thursday. Will it be windy at 6?" is about 6 on Thursday.
            if let day, ask.period.map({ $0.shape != .days }) ?? false, Self.namedDay(ask.text, ask.reading, voice) == nil {
                let name = day == 0 ? "today" : day == 1 ? "tomorrow" : ForecastClock.weekdayLong(voice.start(ofDay: day), voice.timeZone)
                ask = AskQuestion("\(part.text) \(name)", voice.snapshot)
            }
            ask.inherit(from: self)
            return ask
        }
    }

    /// A question in its parts, and whether each one asks something. A comma in a list doesn't end a part.
    static func clauses(_ question: String) -> [(text: String, isAsk: Bool)] {
        let mark = "\u{1F}"
        let helper = "(?:will|would|is|are|am|do|does|did|can|could|should|shall|might)"
        // "And do the gutters" isn't a question; "and do we" is.
        let subject = #"(?:it|i|we|you|they|he|she|there|the|this|that|these|those|my|our|your|his|her|their|any\w*|every\w*|\w+day|tomorrow|tonight|rain|snow|traffic|school|schools|flights|roads|trains|kids|people)\b"#
        let start = #"(?:(?:do )?you think\b|any (?:chance|idea|rain|snow|risk)\b|"# + #"(?:will|would|is|are|am|does|did|can|could|should|shall|might)(?:n't)? "# + subject + #"|do(?:n't)? (?:i|we|you|they|people|kids|schools)\b|(?:what|when|which|how|where|why|who)(?:'s|s)?\b(?: \w+)? \#(helper)\b|(?:what|when|how|where|who)'s\b|what (?:time|day|about|kind)\b|which day|how (?:much|many|cold|hot|warm|windy|bad|long|soon|about|likely|deep|humid|should)\b)"#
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
        return text.components(separatedBy: mark).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains(where: \.isLetter) }
            .map { ($0, $0.hasSuffix("?") || matches(isAsk, $0)) }
    }
}
