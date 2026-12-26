import Foundation

/// Details of a weather system that a forecast for one point does not contain.
extension ForecastReplies {
    private enum UnavailableDetail {
        case movement, identity, pressure, lightning, hail, other
    }

    static let stormNoun = #"(?:storms?|thunderstorms?|snowstorms?|windstorms?|hurricanes?|typhoons?|cyclones?|tornadoe?s?|blizzards?|noreasters?|nor easters?|squall lines?|supercells?|derechos?|tropical depressions?|(?:cold|warm|stationary|occluded|weather) fronts?|weather systems?|low pressure systems?)"#

    static func stormWords(_ input: String) -> String {
        var t = String(input.prefix(1500))
        t = t.replacingOccurrences(of: "[’‘\u{0060}´]", with: "'", options: .regularExpression)
        // "Hurricane Milton's track": the name is part of the subject.
        t = t.replacingOccurrences(of: #"\b([Hh]urricane|HURRICANE|[Tt]yphoon|[Cc]yclone|[Tt]ropical [Ss]torm)\s+[A-Z][a-z]+(?:'s)?\b"#,
                                   with: "$1", options: .regularExpression)
        t = t.lowercased()
        let contractions: [(String, String)] = [
            ("what's", "what is"), ("whats", "what is"), ("where's", "where is"), ("wheres", "where is"),
            ("when's", "when is"), ("how's", "how is"), ("it's", "it is"), ("that's", "that is"),
            ("there's", "there is"), ("they're", "they are"), ("it'll", "it will"), ("i'm", "i am"),
            ("we're", "we are"), ("gonna", "going to"), ("nor'easter", "noreaster"), ("nor'easters", "noreasters"),
            ("strom", "storm"), ("stroms", "storms")
        ]
        for (from, to) in contractions {
            t = t.replacingOccurrences(of: "\\b" + from + "\\b", with: to, options: .regularExpression)
        }
        t = t.replacingOccurrences(of: "'s\\b", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
        return " " + t.split(separator: " ").joined(separator: " ") + " "
    }

    static func namedStorm(in input: String) -> String? {
        let t = stormWords(input)
        guard let range = t.range(of: "\\b" + stormNoun + "\\b", options: .regularExpression) else {
            if AskQuestion.matches(#"\b(?:rain|raining|showers|snow|snowing|precipitation)\b"#, t) { return "rain" }
            return nil
        }
        let word = String(t[range])
        if word.hasPrefix("hurricane") { return "hurricane" }
        if word.hasPrefix("typhoon") { return "typhoon" }
        if word.hasPrefix("cyclone") { return "cyclone" }
        return "storm"
    }

    static func refersBackToStorm(_ input: String) -> Bool {
        let t = stormWords(input)
        if AskQuestion.matches(#"\b(?:wind|winds|sun|moon|sunrise|sunset|temperature|i|we)\b"#, t) { return false }
        return AskQuestion.matches(#"\b(?:it|its|they|them|their|this one|that one)\b|^ (?:and|or|then|so|what about|how about)\b|^ (?:which|what) (?:direction|way|path|track|category|name) $"#, t)
    }

    func unavailableStormDetail() -> Reply? {
        let input = q.inheritedStormQuestion ?? q.original
        let clauses = input.replacingOccurrences(of: #"[?!.;]+"#, with: "\n", options: .regularExpression)
            .components(separatedBy: "\n")
        var context = q.followsStorm ? q.stormContext : nil
        for clause in clauses {
            let t = Self.stormWords(clause)
            let own = Self.namedStorm(in: clause)
            if let own { context = own }
            if let found = Self.unavailableDetail(in: clause, context: context) {
                let noun = own ?? context ?? "storm"
                let subject = noun == "rain" ? "rain" : noun
                let lead = "Skyline only has the local point forecast for \(place)"
                let text: String
                switch found {
                case .movement:
                    text = "\(lead), not the \(subject == "rain" ? "rain's" : subject + "'s") track or path. Check the Radar tab to see where precipitation is moving."
                case .identity:
                    text = "\(lead), not the \(subject)'s name, category, or other characteristics. Check the National Weather Service or National Hurricane Center for those details."
                case .pressure:
                    text = "\(lead), not the pressure at the \(subject)'s center. Check the National Weather Service or National Hurricane Center for those details."
                case .lightning:
                    text = "\(lead), not lightning strike locations or distances. Check the National Weather Service for lightning information."
                case .hail:
                    text = "\(lead), not hail size. Check the Radar tab and the National Weather Service for more information."
                case .other:
                    text = "\(lead), not that detail about the \(subject). Check the Radar tab or the National Weather Service for more information."
                }
                return Reply(text: text, yes: nil, isChecked: true, isFinal: true)
            }
            // A later clause about something else ends the reference only when it changes the subject.
            if own == nil, !t.trimmingCharacters(in: .whitespaces).isEmpty,
               AskQuestion.matches(#"\b(?:wind|winds|sun|moon|temperature)\b"#, t) {
                context = nil
            }
        }
        return nil
    }

    private static func unavailableDetail(in clause: String, context: String?) -> UnavailableDetail? {
        var t = stormWords(clause)
        func has(_ pattern: String) -> Bool { AskQuestion.matches(pattern, t) }

        if has(#"^ (?:what (?:is|are) (?:a|an)|define|explain what|what does .{1,40} mean)\b"#) { return nil }
        if has(#"\bstorm (?:drains?|shelters?|doors?|windows?|cellars?|sewers?)\b|\btrack record\b"#) { return nil }

        if has(#"\blightning\b"#) {
            let lightning = [
                #"\bhow (?:far|close|near|distant)\b"#,
                #"\b(?:distance|distances|locations?|coordinates|count)\b"#,
                #"\b(?:miles?|kilometers?|kilometres?|km) (?:away|off|from)\b"#,
                #"\bhow many\b.{0,25}\b(?:lightning|strikes|bolts)\b"#,
                #"\bwhere\b.{0,40}\b(?:lightning|strikes?|struck)\b"#,
                #"\blightning\b.{0,30}\bwhere\b"#
            ]
            if lightning.contains(where: has) { return .lightning }
        }
        if has(#"\bhail(?:stones?)?\b"#),
           has(#"\b(?:how (?:big|large)|size|sized|diameter|golf ?ball|baseball)\b"#) { return .hail }

        // A pronoun refers to the weather system named just before it.
        if let context, !has("\\b" + stormNoun + "\\b"), refersBackToStorm(clause),
           !has(#"\b(?:rain|snow|showers|precipitation)\b"#) || context != "rain" {
            let replacement = context == "rain" ? "rain" : context
            t = t.replacingOccurrences(of: #"\b(?:it|its|they|them|their|this one|that one)\b"#,
                                       with: replacement, options: .regularExpression)
        }

        // "Will the storm come here?" and "is the storm heading our way?" are about this place.
        let localArrival = has(#"\b(?:heading|headed|moving|going|coming|traveling|travelling|move|head|go)\s+(?:(?:right|straight|directly)\s+)?(?:here|our way|my way|(?:toward|towards|to|at|through|over)\s+(?:us|me|here|our area|my area|this area)|this way)\b"#)
            && !has(#"\b(?:where|which direction|what direction|which way|track|path|trajectory)\b"#)
        if localArrival { return nil }
        if has(#"\b(?:moved|move|moving)\s+(?:out|on|off|in)\b"#), !has(#"\bwhere\b"#) { return nil }

        let det = #"(?:(?:the|this|that|these|those|a|an|another|next|incoming|approaching|current|upcoming|big|major|severe|winter|tropical|ice|dust|tomorrow|today|tonight|whole|entire|same)\s+)*"#
        let aux = #"(?:(?:is|are|was|were|will|would|did|does|do|has|have|had|may|might|could|can|be|been|going to|likely to|expected to|supposed to|predicted to|forecast to|currently|actually|now|still|probably|then|next|exactly|all|else|ever)\s+)*"#
        let mods = #"(?:(?:projected|forecast|forecasted|predicted|expected|current|future|likely|estimated|exact|actual|possible|probable|regional|original|entire|whole|official|central|center|centre|minimum|forward|travel|movement|maximum|max|peak)\s+)*"#

        let subj = det + "(?:" + stormNoun + ")"
        let s = "\\b" + subj + "\\b"

        // Normalize lowercase named tropical systems by removing the name between the system and a known continuation.
        t = t.replacingOccurrences(
            of: #"\b(hurricane|typhoon|cyclone)\s+(?!(?:is|are|was|were|will|would|did|does|do|has|have|had|may|might|could|can|be|been|going|come|comes|coming|came|tracks?|paths?|trajectory|route|course|movement|direction|origin|location|position|cone|name|category|classification|rating|eye|eyewall|center|centre|central|pressure|minimum|diameter|radius|width|size|extent|surge|landfall|and|or|to|in|at|on|now|today|tomorrow|tonight|here|hit|hits|make|made|move|moves|moving|moved|heading|headed|head|go|goes|went|from|warning|watch|season|speed|projected|forecast|predicted|expected|current|future|likely|estimated|become|travel|traveling|travelling|formed|form|started|start)\b)([a-z]+)\s+(?=(?:is|are|was|will|would|did|does|has|had|may|might|could|track|path|trajectory|route|course|movement|direction|origin|location|position|cone|name|category|eye|eyewall|center|centre|central|pressure|heading|headed|head|moving|move|moves|going|go|went|come|coming|came|from|make|made|landfall|travel|traveling|travelling|formed|form|started|become|currently|projected|predicted|expected)\b)"#,
            with: "$1 ", options: .regularExpression)

        let pressure = [
            s + #"\s+(?:(?:center|centre|central|minimum|core|eye)\s+)?pressure\b"#,
            #"\b(?:central |center |centre |minimum )?pressure\s+(?:of|at|in)\s+(?:(?:the\s+)?(?:center|centre|eye|core)\s+of\s+)?"# + s
        ]
        if pressure.contains(where: has) { return .pressure }

        let identity = [
            s + #"\s+"# + mods + #"(?:name|category|classification|rating|eye|eyewall|eye wall|center|centre|diameter|radius|width|size|extent|surge|landfall|coordinates)\b"#,
            #"\b(?:name|category|classification|rating|eye|eyewall|center|centre|diameter|radius|width|size|extent|coordinates)\s+(?:of|at|in)\s+"# + s,
            #"\b(?:what|which)\s+(?:category|cat|classification|name|rating)\b.{0,35}"# + s,
            #"\bwhat\s+(?:is|was|are|were)\s+"# + s + #"\s+(?:called|named)\b"#,
            #"\b(?:is|was|has)\s+"# + s + #"\s+(?:been\s+)?(?:named|called)\b"#,
            #"\b(?:does|did|has)\s+"# + s + #"\s+(?:have|got|get|gotten)\s+(?:a\s+)?name\b"#,
            s + #".{0,35}\b(?:category|cat)\s*[1-5]\b"#,
            #"\b(?:category|cat)\s*[1-5]\b.{0,35}"# + s,
            #"\b(?:will|could|is)\s+"# + s + #"\s+"# + aux + #"(?:become|turn into|strengthen into|intensify into)\b"#,
            #"\blandfall\b"#,
            #"\b(?:storm|hurricane) surge\b"#
        ]
        if identity.contains(where: has) { return .identity }

        let movement = [
            #"\bwhere\s+(?:else\s+)?"# + aux + s,
            #"\bfrom where\b.*"# + s,
            #"\bwhere\b.{0,45}"# + s + #".{0,35}\b(?:from|heading|headed|moving|going|go|went|originated|formed)\b"#,
            #"\b(?:which|what|in which|in what|from which|from what|to which)\s+(?:direction|way|path|track|route|course|trajectory)\s+"# + aux + s,
            #"\b(?:which|what)\s+(?:direction|path|track|route|course|trajectory)\s+"# + aux + #"(?:take|taking|follow|following)\b"#,
            s + #"\s+"# + mods + #"(?:tracks?|paths?|trajector(?:y|ies)|routes?|course|movements?|direction|origin|location|position|cone)\b"#,
            #"\b(?:tracks?|paths?|trajector(?:y|ies)|routes?|course|movements?|direction|origin|location|position|cone)\s+(?:of|for)\s+"# + s,
            #"\b(?:track|tracking|locate|plot)\s+"# + s,
            s + #"\s+"# + aux + #"(?:moving|moved|move|moves|heading|headed|traveling|travelling|tracking|drifting|shifting|veering|turning)\b"#,
            s + #"\s+"# + aux + #"(?:come|comes|coming|came|arrive|arriving|originat\w*|form|formed|forming|start|started)\s+(?:in\s+)?from\b"#,
            s + #"\s+"# + aux + #"(?:originat\w*|formed|forming)\b"#,
            #"\b(?:which|what)\s+(?:other\s+)?(?:cities|city|states|areas|area|places|regions|region|counties|towns|countries|parts)\b.{0,35}"# + s,
            #"\bwhere else\b.{0,35}"# + s,
            s + #".{0,30}\b(?:hit|affect|impact|cross|reach)\b.{0,15}\b(?:other|elsewhere|next)\b"#,
            #"\bhow\s+(?:far|close|near)\s+(?:away\s+)?"# + aux + s,
            #"\bhow\s+fast\s+"# + aux + s + #"\s+"# + aux + #"(?:mov\w*|travel\w*|approach\w*|going|advanc\w*)\b"#,
            s + #"\s+(?:(?:forward|movement|travel)\s+)?speed\b"#,
            #"\bcone of uncertainty\b"#,
            #"\b(?:forecast|regional) cone\b"#
        ]
        if movement.contains(where: has) { return .movement }

        // Rain, snow and weather fronts have no regional track in a point forecast either.
        let p = #"\b"# + det + #"(?:rain|rains|rainstorm|showers|snow|precipitation|weather|clouds|front)\b"#
        let broader = [
            #"\bwhere\s+"# + aux + p + #"\s+"# + aux + #"(?:come|comes|coming|came|go|going|went|head|heading|headed|move|moving|moved|travel|traveling|travelling|originat\w*)\b"#,
            #"\b(?:which|what|from which|in which)\s+(?:direction|way)\s+"# + aux + p + #"\s+"# + aux + #"(?:come|coming|came|go|going|head|heading|headed|move|moving|travel\w*)\b"#,
            p + #"\s+"# + mods + #"(?:trajectory|trajectories|path|track)\b"#,
            #"\b(?:trajectory|path|track)\s+of\s+"# + p
        ]
        if broader.contains(where: has) { return .movement }

        // Other possessive attributes: "what is the storm's rotation?"
        let lower = String(clause.prefix(1500)).lowercased().replacingOccurrences(of: "’", with: "'")
        let attributes = [
            #"\b(?:what|which|where|how)\b.*?\b"# + stormNoun + #"(?:\s+[a-z]+)?(?:'s|s')\s+([a-z]+)"#,
            #"\b(?:what|which|where)\s+(?:is|are|was|were)\s+(?:the\s+)?([a-z]+)\s+of\s+"# + s
        ]
        let local: Set<String> = [
            "time", "timing", "start", "starting", "end", "ending", "duration", "length", "rain", "rainfall",
            "precipitation", "snow", "snowfall", "wind", "winds", "windy", "gust", "gusts", "temperature",
            "temperatures", "humidity", "chance", "chances", "probability", "likelihood", "impact", "impacts",
            "effect", "effects", "worst", "peak", "severity", "strength", "intensity", "amount", "total",
            "forecast", "warning", "warnings", "watch", "advisory", "weather", "visibility", "dew", "rest",
            "beginning", "finish", "arrival", "conditions", "cloud", "clouds", "ice", "high", "low"
        ]
        for pattern in attributes {
            if let g = AskQuestion.groups(pattern, lower), g.count > 1 {
                let attribute = g[1]
                if !local.contains(attribute) { return .other }
            }
        }
        return nil
    }
}
