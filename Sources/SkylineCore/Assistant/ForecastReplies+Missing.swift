import Foundation

/// What to say when there's no forecast to answer from. All that's left is what it's like outside right now.
extension ForecastReplies {
    func withoutForecast() -> String {
        let s = QuestionSketchParser.sketch(q.reading.question, now: v.now, timeZone: v.timeZone), now = v.snapshot.report.current
        let isYesNo = s.form == .yesNo, isLong = s.dayCount > 1
        let text = switch s.focus {
        case .overnightLow: "I don't have tonight's low in this forecast"
        case .confidence: "I don't have a confidence reading for that day"
        case .jacket: "I don't have enough of that forecast to say whether you'll want \(Self.layers[s.detail] ?? "a jacket")"
        case .rain where isYesNo && !isLong && s.hours < 24: "I don't have those hours in this forecast, so I can't say whether it will rain"
        case .rain: "I can't tell \(isYesNo ? "whether" : "when") it will rain. This forecast doesn't include those hours"
        case .snowIce where s.detail == "both" && s.form != .amount: "No snow shows up in this forecast. No ice shows up in this forecast"
        case .snowIce: "No \(s.form == .amount ? "snow" : s.detail) shows up in this forecast"
        case .sky where isLong: "No \(s.detail == "clear" ? "clear period" : s.detail == "cloudy" ? "cloudy stretch" : "sunny period") shows up in this forecast"
        case .sky: "\(isYesNo ? "No. " : "")Sky conditions aren't in this forecast"
        case .wind where isLong: "No wind at or above \(v.speed(Self.strongWind)) shows up in this forecast"
        case .wind: "\(isYesNo ? "I can't tell whether it will be windy. " : "")Wind isn't in this forecast"
        case .uv where s.detail == "sunscreen": isYesNo ? "I can't say whether you need sunscreen. UV isn't in this forecast" : "UV isn't in this forecast, so I can't say when you'd want sunscreen"
        case .uv: now.uvIndex.map { "UV now is \(Int($0.rounded())) (\(UVScale.category($0).lowercased()))" } ?? "UV isn't in this forecast"
        case .daylight: s.detail == "both" ? "Sunrise and sunset aren't in this forecast" : "\(s.detail.capitalized) isn't in this forecast"
        // A missing humidity is a gap, not 0 %. A real 0 % is still a reading.
        case .humidity where now.humidity == nil && now.dewPoint == nil: "Humidity isn't in this forecast"
        case .humidity: "\(now.dewPoint.map { "Dew point now is \(v.temp($0))\(MenuSummary.comfort(dewPointC: $0).map { " (\($0))" } ?? ""). " } ?? "")\(now.humidity.map { "Humidity \(Int($0.rounded()))%" } ?? "")"
        case .hourly where s.form != .amount: "I don't have those hours in this forecast"
        case .hourly:
            s.dayOffset == 0 && s.hours < 24 && !isLong && q.has(#"\b(cold|colder|chilly|low|cool)\b"#) && !q.has(#"\b(hot|heat|warm|high)\b"#) ? "It's about \(v.temp(now.temperature)) right now" : "I don't have those temperatures in this forecast"
        case .conditions: condition(s)
        case .comparison: comparison()
        case .outdoor: plan(s)
        case .explanation: meaning().text
        case .unsupported: ForecastAssistantCopy.uncovered()
        }
        return Self.sentence(text)
    }

    private func condition(_ s: QuestionSketch) -> String {
        switch s.detail {
        case "air": return v.report.airQuality.map { "Air quality is \($0.usAQI) (\($0.category)) right now" } ?? "Air quality isn't in this forecast"
        case "heat": return "I can't tell how hot it gets. Temperatures aren't in this forecast"
        case "fog", "thunder":
            guard s.form == .yesNo, s.dayCount == 1 else { return "\(s.form == .yesNo ? "No. " : "")No \(s.detail) shows up in this forecast" }
            return "No. No \(s.detail) shows up \(s.dayOffset == 0 && s.hours < 24 && s.startHour >= 18 ? "tonight" : s.hours <= 6 && s.startHour == 12 ? "this afternoon" : "then")"
        default: return "I can't tell whether it will freeze. Temperatures aren't in this forecast"
        }
    }

    private func comparison() -> String {
        let words = QuestionSketchParser.tokenSet(q.reading.question)
        if words.contains("yesterday") { return "This forecast doesn't include yesterday, so I can't say whether it's warmer or colder" }
        if let activity = QuestionSketchParser.activityName(words), words.isSuperset(of: ["today", "tomorrow"]) { return "I can't compare today and tomorrow for \(Self.plans[activity] ?? "a run")" }
        if words.intersection(["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]).count >= 2 { return "This forecast doesn't include both of those days, so I can't compare them" }
        if words.isSuperset(of: ["weekend", "week"]) { return "I can't compare the weekend and the weekdays from this forecast" }
        return words.isDisjoint(with: ["today", "tomorrow", "warmer", "colder", "hotter", "cooler"]) ? "I can't compare those from this forecast" : "I can't compare today and tomorrow from this forecast"
    }

    private func plan(_ s: QuestionSketch) -> String {
        switch s.detail {
        case "", "yard", "nicest", "overview": "I don't have enough of the daily forecast to pick a yard-work day"
        case "weekend": "This forecast doesn't reach the weekend"
        case "warmest", "coldest": "I don't have the daily forecast to say which day is \(s.detail)"
        case "water": "I don't have enough of the forecast to say whether to water the plants"
        case "cover": "I don't have enough of the forecast to say whether to \(q.has(#"\b(bring|inside|indoors)\b"#) ? "bring the plants inside" : "cover the plants")"
        case "windows": "I don't have enough of the forecast to say whether to open the windows"
        case "wear": "I don't have enough of the forecast to say what to wear"
        case "roads": plowed().text
        default: "I don't have enough of the daily forecast to pick a day for \(Self.plans[s.detail] ?? "a run")"
        }
    }

    private static let layers = ["heavyCoat": "a heavy coat", "coat": "a coat", "lightLayer": "a light layer", "gloves": "gloves", "boots": "boots"]
    private static let plans = ["golf": "golf", "beach": "the beach", "grill": "grilling", "mow": "mowing", "paint": "painting outside", "laundry": "drying laundry", "dog": "walking the dog",
                                "picnic": "a picnic", "bike": "a bike ride", "swim": "a swim", "drive": "driving", "fly": "flying", "walk": "a walk"]
}
