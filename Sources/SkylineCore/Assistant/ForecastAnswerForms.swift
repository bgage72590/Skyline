import Foundation

/// Spoken answers whose shape follows the question: a time, a yes or no, a choice, a comparison,
/// an amount, or an honest "this forecast doesn't say."
///
/// Returns nil when the older sentence is the one tests and chips already lock in (jacket tonight,
/// rain at 3, yard work, the nicest day, the weekend).
enum ForecastAnswerForms {
    static func answer(question: String, sketch: QuestionSketch,
                       snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft? {
        let tokens = QuestionSketchParser.tokenSet(question)
        switch sketch.focus {
        case .jacket:
            let plainJacket = sketch.detail.isEmpty || sketch.detail == "jacket"
            if sketch.form == .yesNo && plainJacket && sketch.hours < 24 { return nil }
            return clothing(sketch, snapshot)
        case .rain:
            if sketch.form == .yesNo && sketch.dayCount <= 1 && sketch.hours < 24 && sketch.detail.isEmpty {
                return nil
            }
            return rain(sketch, snapshot)
        case .outdoor:
            switch sketch.detail {
            case "", "yard", "weekend", "nicest": return nil
            case "overview": return overview(sketch, snapshot)
            case "warmest", "coldest": return extreme(sketch, snapshot, tokens)
            case "water": return watering(sketch, snapshot)
            case "cover": return frostCover(sketch, snapshot, tokens)
            case "windows": return windows(sketch, snapshot, tokens)
            case "wear": return outfit(sketch, snapshot)
            case "snowblower": return snowblower(sketch, snapshot)
            case "roads": return roads(sketch, snapshot)
            default: return activity(sketch, snapshot, tokens)
            }
        case .snowIce:
            if sketch.form == .yesNo { return snowDecision(sketch, snapshot) }
            if sketch.form == .amount { return snowAmount(sketch, snapshot) }
            return nil
        case .sky:
            return sketch.form == .yesNo ? skyDecision(sketch, snapshot) : nil
        case .wind:
            return sketch.form == .yesNo ? windDecision(sketch, snapshot) : nil
        case .uv:
            return sketch.detail == "sunscreen" ? sunscreen(sketch, snapshot) : nil
        case .hourly:
            if sketch.form == .amount { return temperature(sketch, snapshot, tokens) }
            return hourlyFallback(sketch, snapshot)
        case .conditions:
            return conditions(sketch, snapshot)
        case .comparison:
            return comparison(sketch, snapshot, tokens)
        case .explanation:
            return explanation(sketch, snapshot, tokens)
        case .overnightLow, .confidence, .humidity, .daylight, .unsupported:
            return nil
        }
    }

    // MARK: Clothing

    private struct Gear {
        var id: String
        var noun: String
        var title: String
        var limit: Double
        var inclusive: Bool
        var snowCounts: Bool

        func wants(feelsC: Double, snow: Bool, units: DisplayUnits) -> Bool {
            if snowCounts && snow { return true }
            let shown = units.temperature(feelsC)
            return inclusive ? shown <= limit : shown < limit
        }

        var denial: String {
            switch id {
            case "gloves", "boots": "\(title) don't look necessary"
            default: "\(title) doesn't look necessary"
            }
        }
    }

    private static func gear(_ detail: String, _ units: DisplayUnits) -> Gear {
        let fahrenheit = units.temperature == .fahrenheit
        switch detail {
        case "heavyCoat":
            return Gear(id: "heavyCoat", noun: "a heavy coat", title: "A heavy coat",
                        limit: fahrenheit ? 32 : 0, inclusive: true, snowCounts: false)
        case "coat":
            return Gear(id: "coat", noun: "a coat", title: "A coat",
                        limit: fahrenheit ? 45 : 7, inclusive: true, snowCounts: false)
        case "lightLayer":
            return Gear(id: "lightLayer", noun: "a light layer", title: "A light layer",
                        limit: fahrenheit ? 68 : 20, inclusive: false, snowCounts: false)
        case "gloves":
            return Gear(id: "gloves", noun: "gloves", title: "Gloves",
                        limit: fahrenheit ? 40 : 4, inclusive: true, snowCounts: false)
        case "boots":
            return Gear(id: "boots", noun: "boots", title: "Boots",
                        limit: fahrenheit ? 32 : 0, inclusive: true, snowCounts: true)
        default:
            return Gear(id: "jacket", noun: "a jacket", title: "A jacket",
                        limit: fahrenheit ? ForecastJacketRules.feelsFahrenheit : ForecastJacketRules.feelsCelsius,
                        inclusive: false, snowCounts: false)
        }
    }

    private struct Chill {
        var time: Date
        var feelsC: Double
        var windKmh: Double
        var snow: Bool
        /// A daily low, not an hour. The clock on `time` is only a sort key.
        var daily: Bool
    }

    private static func clothing(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let units = snapshot.units
        let item = gear(sketch.detail, units)
        let samples = chills(sketch, snapshot)
        guard let coldest = samples.min(by: { $0.feelsC < $1.feelsC }) else {
            return ready("I don't have enough of that forecast to say whether you'll want \(item.noun).")
        }
        let hits = samples.filter { item.wants(feelsC: $0.feelsC, snow: $0.snow, units: units) }
            .sorted { $0.time < $1.time }
        if sketch.form == .when {
            if let hit = hits.first {
                return clothingWhen(hit, item, snapshot)
            }
            return clothingNever(coldest, item, snapshot)
        }
        let point = hits.min(by: { $0.feelsC < $1.feelsC }) ?? coldest
        let yes = !hits.isEmpty
        if point.daily {
            let name = relativeName(point.time, snapshot)
            let temp = units.temperatureString(point.feelsC, withUnit: true)
            let wind = units.speedString(point.windKmh)
            let because = yes ? "so \(item.noun) \(item.noun == "gloves" || item.noun == "boots" ? "make" : "makes") sense" : "so \(mid(item.denial))"
            let sentence = "\(yes ? "Yes" : "No"). \(name)'s low is about \(temp), with wind around \(wind), \(because)."
            return ready(sentence, anchors: [rounded(point.feelsC, units)], expectsYes: yes, mention: mention(in: name))
        }
        let when = shortWindow(sketch) ? ForecastClock.hour(point.time, snapshot.report.timeZone) : mid(stamp(point.time, snapshot))
        let feels = units.temperatureString(point.feelsC, withUnit: true)
        let wind = units.speedString(point.windKmh)
        let sentence = yes
            ? "Yes. It feels like about \(feels) at its coolest near \(when), with wind around \(wind)."
            : "No. It feels like about \(feels) at its coolest near \(when), with wind around \(wind)."
        return ready(sentence, anchors: [rounded(point.feelsC, units)], expectsYes: yes, mention: shortWindow(sketch) ? [] : mention(in: when))
    }

    private static func clothingWhen(_ hit: Chill, _ item: Gear, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let units = snapshot.units
        let temp = units.temperatureString(hit.feelsC, withUnit: true)
        if hit.daily {
            let name = relativeName(hit.time, snapshot)
            let sentence = "\(name) morning, when the low is about \(temp)."
            return ready(sentence, anchors: [rounded(hit.feelsC, units)], mention: mention(in: name))
        }
        let when = stamp(hit.time, snapshot)
        let sentence = "\(when), when it feels like \(temp) with \(units.speedString(hit.windKmh)) wind."
        return ready(sentence, anchors: [rounded(hit.feelsC, units)], mention: mention(in: when))
    }

    private static func clothingNever(_ coldest: Chill, _ item: Gear, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let units = snapshot.units
        let temp = units.temperatureString(coldest.feelsC, withUnit: true)
        let wind = units.speedString(coldest.windKmh)
        if coldest.daily {
            let name = relativeName(coldest.time, snapshot)
            let sentence = "\(item.denial) in this forecast. The coldest low is about \(temp) on \(name), with wind around \(wind)."
            return ready(sentence, anchors: [rounded(coldest.feelsC, units)], mention: mention(in: name))
        }
        let when = stamp(coldest.time, snapshot)
        let sentence = "\(item.denial) in this forecast. The coldest it feels is about \(temp) near \(mid(when)), with wind around \(wind)."
        return ready(sentence, anchors: [rounded(coldest.feelsC, units)], mention: mention(in: when))
    }

    private static func chills(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> [Chill] {
        let span = relevantHours(sketch, snapshot)
        var samples = span.map { hour in
            Chill(time: hour.time, feelsC: hour.apparentTemperature ?? hour.temperature,
                  windKmh: hour.windSpeed ?? 0,
                  snow: hour.condition.category == .snow || (hour.snowfall ?? 0) >= 0.1,
                  daily: false)
        }
        let covered = Set(span.map { dayKey($0.time, snapshot) })
        let cal = ForecastGrounding.calendar(snapshot.report.timeZone)
        for day in days(sketch, snapshot) where !covered.contains(dayKey(day.date, snapshot)) {
            let morning = cal.date(bySettingHour: 6, minute: 0, second: 0, of: day.date) ?? day.date
            samples.append(Chill(
                time: morning, feelsC: day.low, windKmh: day.windSpeedMax ?? 0,
                snow: day.condition.category == .snow || (day.snowfallSum ?? 0) >= 0.1,
                daily: true
            ))
        }
        return samples
    }

    // MARK: Rain

    private static func rain(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        if relevantHours(sketch, snapshot).isEmpty && days(sketch, snapshot).isEmpty {
            let sentence = sketch.form == .yesNo
                ? "I can't tell whether it will rain. This forecast doesn't include those hours."
                : "I can't tell when it will rain. This forecast doesn't include those hours."
            return ready(sentence)
        }
        switch sketch.form {
        case .amount: return rainAmount(sketch, snapshot)
        case .when:
            if sketch.detail == "duration" { return rainDuration(sketch, snapshot) }
            if sketch.detail == "until" { return rainUntil(sketch, snapshot) }
            return rainWhen(sketch, snapshot)
        default: return rainYes(sketch, snapshot)
        }
    }

    private static func rainWhen(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let span = relevantHours(sketch, snapshot)
        if let hour = span.first(where: ForecastGrounding.isRainy) {
            let pop = Int((hour.precipitationProbability ?? 0).rounded())
            let when = stamp(hour.time, snapshot)
            let sentence = "\(when), when the rain chance reaches about \(pop)%."
            return ready(sentence, anchors: [Double(pop)], mention: mention(in: when))
        }
        if let day = days(sketch, snapshot).first(where: isWetDay) {
            let pop = Int((day.precipitationProbability ?? 0).rounded())
            let name = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            let sentence = "\(name), when the rain chance is about \(pop)%."
            return ready(sentence, anchors: [Double(pop)], mention: [name.lowercased()])
        }
        return rainNone(span, days(sketch, snapshot), snapshot, lead: "No rain shows up in this forecast.")
    }

    private static func rainYes(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let span = relevantHours(sketch, snapshot)
        if span.isEmpty && days(sketch, snapshot).allSatisfy({ $0.precipitationProbability == nil && $0.precipitationSum == nil }) {
            return ready("I can't tell whether it will rain then. No rain chance is reported for that part of the forecast.")
        }
        if span.isEmpty, let day = days(sketch, snapshot).max(by: { ($0.precipitationProbability ?? -1) < ($1.precipitationProbability ?? -1) }),
           let pop = day.precipitationProbability {
            let name = relativeName(day.date, snapshot)
            let value = Int(pop.rounded())
            if isWetDay(day) {
                let sentence = "Yes. Rain is likely \(name), with about \(article(value)) \(value)% chance."
                return ready(sentence, anchors: [Double(value)], expectsYes: true, mention: mention(in: name))
            }
            let sentence = "No. \(name)'s rain chance is about \(value)%."
            return ready(sentence, anchors: [Double(value)], expectsYes: false, mention: mention(in: name))
        }
        if let hour = span.first(where: ForecastGrounding.isRainy) {
            let pop = Int((hour.precipitationProbability ?? 0).rounded())
            let when = mid(stamp(hour.time, snapshot))
            let sentence = "Yes. Rain is likely \(when), with about \(article(pop)) \(pop)% chance."
            return ready(sentence, anchors: [Double(pop)], expectsYes: true, mention: mention(in: when))
        }
        if let day = days(sketch, snapshot).first(where: isWetDay) {
            let pop = Int((day.precipitationProbability ?? 0).rounded())
            let name = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            let sentence = "Yes. Rain is likely \(name), with about \(article(pop)) \(pop)% chance."
            return ready(sentence, anchors: [Double(pop)], expectsYes: true, mention: [name.lowercased()])
        }
        if let peak = peakChance(span, days(sketch, snapshot)) {
            let name = peak.time.map { mid(stamp($0, snapshot)) } ?? peak.name
            let sentence = "No. The highest chance is about \(peak.pop)% \(name.map { "near \($0)" } ?? "then")."
            return ready(sentence, anchors: [Double(peak.pop)], expectsYes: false)
        }
        return ready("No. No rain shows up in this forecast.", expectsYes: false)
    }

    private static func rainDuration(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let span = relevantHours(sketch, snapshot)
        let rainy = span.filter(ForecastGrounding.isRainy)
        guard let first = rainy.first else {
            return rainNone(span, days(sketch, snapshot), snapshot, lead: "No rain shows up in this forecast.")
        }
        var run = [first]
        for hour in rainy.dropFirst() {
            guard let previous = run.last, hour.time.timeIntervalSince(previous.time) <= 5400 else { break }
            run.append(hour)
        }
        let start = stamp(first.time, snapshot)
        if run.count == 1 {
            return ready("Rain lasts about an hour, around \(mid(start)).", mention: mention(in: start))
        }
        let end = stamp(run[run.count - 1].time, snapshot)
        let sentence = "Rain lasts about \(run.count) hours, from \(mid(start)) to \(mid(end))."
        return ready(sentence, anchors: [Double(run.count)], mention: mention(in: start))
    }

    private static func rainUntil(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let span = relevantHours(sketch, snapshot)
        let rainy = span.filter(ForecastGrounding.isRainy)
        guard let last = rainy.last, let first = rainy.first else {
            return rainNone(span, days(sketch, snapshot), snapshot, lead: "No rain shows up in this forecast.")
        }
        let end = stamp(last.time, snapshot)
        let throughEnd = span.last.map { last.time.timeIntervalSince($0.time) > -7200 } ?? false
        if throughEnd && span.last?.time == last.time {
            return ready("Rain continues through \(mid(end)), the end of this forecast.", mention: mention(in: end))
        }
        return ready("Rain looks done after \(mid(end)).", mention: mention(in: stamp(first.time, snapshot)))
    }

    private static func rainAmount(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let units = snapshot.units
        let span = relevantHours(sketch, snapshot)
        let hourlySum = span.compactMap(\.precipitation).reduce(0, +)
        let reported = days(sketch, snapshot).compactMap(\.precipitationSum)
        let sum = span.isEmpty ? (reported.isEmpty ? nil : reported.reduce(0, +)) : hourlySum
        let period = periodPhrase(sketch, snapshot)
        guard let sum else {
            return ready("No rainfall total is reported for \(period).")
        }
        let pop = peakChance(span, days(sketch, snapshot))?.pop
        if sum < ForecastRainRules.amountMillimetres {
            if let pop {
                return ready("No measurable rain shows up \(period). The rain chance is about \(pop)%.", anchors: [Double(pop)])
            }
            return ready("No measurable rain shows up \(period).")
        }
        let sentence = "About \(units.precipitationString(sum)) of rain \(period)."
        return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: units.precipitationString(sum)))
    }

    private struct Peak {
        var pop: Int
        var time: Date?
        var name: String?
    }

    private static func peakChance(_ hours: [HourlyForecast], _ days: [DailyForecast]) -> Peak? {
        var best: Peak?
        for hour in hours {
            guard let pop = hour.precipitationProbability else { continue }
            let value = Int(pop.rounded())
            if best == nil || value > best!.pop { best = Peak(pop: value, time: hour.time, name: nil) }
        }
        for day in days {
            guard let pop = day.precipitationProbability else { continue }
            let value = Int(pop.rounded())
            if best == nil || value > best!.pop {
                best = Peak(pop: value, time: nil, name: nil)
                best?.time = day.date
            }
        }
        return best
    }

    private static func rainNone(_ hours: [HourlyForecast], _ days: [DailyForecast],
                                 _ snapshot: ForecastGroundingSnapshot, lead: String) -> ForecastAnswerDraft {
        guard let peak = peakChance(hours, days) else { return ready(lead) }
        let whereText: String
        if let time = peak.time {
            whereText = "near \(mid(stamp(time, snapshot)))"
        } else {
            whereText = "then"
        }
        return ready("\(lead) The highest chance is about \(peak.pop)% \(whereText).", anchors: [Double(peak.pop)])
    }

    private static func isWetDay(_ day: DailyForecast) -> Bool {
        if let pop = day.precipitationProbability, pop >= ForecastRainRules.chancePercent { return true }
        if let sum = day.precipitationSum, sum >= ForecastRainRules.amountMillimetres { return true }
        return false
    }

    // MARK: Activities

    private struct Profile {
        var phrase: String
        var maxPop: Double
        var maxWind: Double
        var minHigh: Double
        var maxHigh: Double
        var hazard: Bool
    }

    private static func profile(_ id: String) -> Profile {
        switch id {
        case "golf":
            return Profile(phrase: "golf", maxPop: 20, maxWind: 25, minHigh: 12, maxHigh: 30, hazard: false)
        case "beach":
            return Profile(phrase: "the beach", maxPop: 20, maxWind: 30, minHigh: 24, maxHigh: 40, hazard: false)
        case "grill":
            return Profile(phrase: "grilling", maxPop: 30, maxWind: 35, minHigh: 12, maxHigh: 38, hazard: false)
        case "mow":
            return Profile(phrase: "mowing", maxPop: 40, maxWind: 40, minHigh: 8, maxHigh: 32, hazard: false)
        case "paint":
            return Profile(phrase: "painting outside", maxPop: 20, maxWind: 25, minHigh: 10, maxHigh: 32, hazard: false)
        case "laundry":
            return Profile(phrase: "drying laundry", maxPop: 20, maxWind: 50, minHigh: 10, maxHigh: 35, hazard: false)
        case "dog":
            return Profile(phrase: "walking the dog", maxPop: 40, maxWind: 40, minHigh: -10, maxHigh: 30, hazard: false)
        case "picnic":
            return Profile(phrase: "a picnic", maxPop: 20, maxWind: 30, minHigh: 15, maxHigh: 32, hazard: false)
        case "bike":
            return Profile(phrase: "a bike ride", maxPop: 30, maxWind: 30, minHigh: 8, maxHigh: 32, hazard: false)
        case "swim":
            return Profile(phrase: "a swim", maxPop: 20, maxWind: 25, minHigh: 24, maxHigh: 40, hazard: false)
        case "drive":
            return Profile(phrase: "driving", maxPop: 40, maxWind: 40, minHigh: -20, maxHigh: 45, hazard: true)
        case "fly":
            return Profile(phrase: "flying", maxPop: 30, maxWind: 35, minHigh: -20, maxHigh: 45, hazard: true)
        case "walk":
            return Profile(phrase: "a walk", maxPop: 40, maxWind: 40, minHigh: 5, maxHigh: 30, hazard: false)
        default:
            return Profile(phrase: "a run", maxPop: 40, maxWind: 30, minHigh: 5, maxHigh: 28, hazard: false)
        }
    }

    private static func activity(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                                 _ tokens: Set<String>) -> ForecastAnswerDraft {
        let item = profile(sketch.detail)
        let ranked = days(sketch, snapshot)
        guard !ranked.isEmpty else {
            return ready("I don't have enough of the daily forecast to pick a day for \(item.phrase).")
        }
        let worst = tokens.contains("worst")
        let wantsTime = tokens.contains("time") && !tokens.contains("day")
        if sketch.form == .yesNo {
            return activityYes(sketch, snapshot, item)
        }
        if worst {
            let day = ranked.max { penalty($0, item) < penalty($1, item) } ?? ranked[0]
            return activityLine(day, sketch, snapshot, role: "the worst day for \(item.phrase)", item: item, flight: item.hazard)
        }
        let fits = ranked.filter { fitsDay($0, item) }
        if let day = fits.min(by: { better($0, $1, item) }) {
            if wantsTime, let hour = bestHour(on: day, sketch, snapshot, item) {
                let when = stamp(hour.time, snapshot)
                let units = snapshot.units
                let pop = Int((hour.precipitationProbability ?? 0).rounded())
                let sentence = "\(when) looks like the best time for \(item.phrase), around \(units.temperatureString(hour.temperature, withUnit: true)) with wind near \(units.speedString(hour.windSpeed)) and about \(article(pop)) \(pop)% chance of rain.\(flightNote(item))"
                return ready(sentence, anchors: [rounded(hour.temperature, units)], mention: mention(in: when))
            }
            let role = wantsTime ? "the best time for \(item.phrase)" : "the best day for \(item.phrase)"
            return activityLine(day, sketch, snapshot, role: role, item: item, flight: item.hazard)
        }
        return noSuitableDay(ranked, snapshot, item)
    }

    /// What actually rules an hour out. A 5% chance of rain is not a reason to say no.
    private enum Limit {
        case thunder
        case snow
        case rain(Int)
        case wind
        case tooHot
        case tooCool
        case missing
        case none
    }

    private static func activityYes(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                                    _ item: Profile) -> ForecastAnswerDraft {
        let span = relevantHours(sketch, snapshot)
        let decision = decisionHours(span, snapshot)
        if !decision.hours.isEmpty {
            if let window = activityWindow(decision.hours, soon: decision.soon, sketch, snapshot, item) {
                return window
            }
            return activityRefusal(decision.hours, sketch, snapshot, item)
        }
        if let day = days(sketch, snapshot).first {
            if fitsDay(day, item) { return yesDay(day, snapshot, item) }
            return dayRefusal(day, snapshot, item)
        }
        return ready("I can't tell whether that's a good time for \(item.phrase). That part of the forecast is missing.")
    }

    /// The hours to judge. A question about right now starts at the current hour. A later day
    /// uses daytime hours, so a mild midnight does not become "go swimming at 12 AM."
    private static func decisionHours(_ span: [HourlyForecast], _ snapshot: ForecastGroundingSnapshot) -> (soon: Bool, hours: [HourlyForecast]) {
        let soon = span.first.map { $0.time.timeIntervalSince(snapshot.now) < 90 * 60 } ?? false
        if soon { return (true, span) }
        let calendar = ForecastGrounding.calendar(snapshot.report.timeZone)
        let daytime = span.filter { (8..<20).contains(calendar.component(.hour, from: $0.time)) }
        return (false, daytime.isEmpty ? span : daytime)
    }

    /// Yes when any of the asked hours work. If now works and rain arrives later, say go now and name when it clears.
    private static func activityWindow(_ candidates: [HourlyForecast], soon: Bool, _ sketch: QuestionSketch,
                                       _ snapshot: ForecastGroundingSnapshot, _ item: Profile) -> ForecastAnswerDraft? {
        guard let start = candidates.first(where: { fitsHour($0, item) }) else { return nil }
        let units = snapshot.units
        let phrase = item.phrase
        let note = flightNote(item)
        if candidates.allSatisfy({ fitsHour($0, item) }) {
            let rep = representative(candidates, snapshot)
            let pop = Int((rep.precipitationProbability ?? 0).rounded())
            let temp = units.temperatureString(rep.temperature, withUnit: true)
            let period = periodName(sketch, snapshot)
            let title = period.prefix(1).uppercased() + period.dropFirst()
            let rainBit = pop == 0 ? "with no rain on the way" : "with about \(article(pop)) \(pop)% chance of rain"
            let sentence = "Yes. \(title) looks good for \(phrase), around \(temp) \(rainBit).\(note)"
            return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: sentence), expectsYes: true, mention: mention(in: title))
        }
        let nowFits = soon && candidates.first.map { fitsHour($0, item) } == true
        if nowFits, let bad = candidates.first(where: { !fitsHour($0, item) }) {
            return goNow(bad, candidates, sketch, snapshot, item)
        }
        let when = stamp(start.time, snapshot)
        if let wet = candidates.first(where: { $0.time < start.time && isRainLimit($0, item) }) {
            let pop = Int((wet.precipitationProbability ?? 0).rounded())
            let clock = ForecastClock.hour(wet.time, snapshot.report.timeZone)
            let clear = ForecastClock.hour(start.time, snapshot.report.timeZone)
            let sentence = "Yes. \(when) works for \(phrase). Rain moves in around \(clock) and clears by \(clear), with about \(article(pop)) \(pop)% chance.\(note)"
            return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: sentence), expectsYes: true, mention: mention(in: when))
        }
        let pop = Int((start.precipitationProbability ?? 0).rounded())
        let temp = units.temperatureString(start.temperature, withUnit: true)
        let rainBit = pop == 0 ? "with no rain on the way" : "with about \(article(pop)) \(pop)% chance of rain"
        let sentence = "Yes. \(when) works for \(phrase), around \(temp) \(rainBit).\(note)"
        return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: sentence), expectsYes: true, mention: mention(in: when))
    }

    private static func goNow(_ bad: HourlyForecast, _ candidates: [HourlyForecast], _ sketch: QuestionSketch,
                              _ snapshot: ForecastGroundingSnapshot, _ item: Profile) -> ForecastAnswerDraft {
        let zone = snapshot.report.timeZone
        let clock = ForecastClock.hour(bad.time, zone)
        let verb = imperative(sketch.detail)
        let note = flightNote(item)
        let sentence: String
        if case .rain(let pop) = hourLimit(bad, item) {
            let clear = candidates.first { $0.time > bad.time && fitsHour($0, item) }
                .map { ForecastClock.hour($0.time, zone) }
            let gap = clear.map { " and clears by \($0)" } ?? ""
            sentence = "Yes. \(verb) now. Rain moves in around \(clock)\(gap), with about \(article(pop)) \(pop)% chance.\(note)"
        } else {
            sentence = "Yes. \(verb) now, before it gets \(laterProblem(hourLimit(bad, item))) around \(clock).\(note)"
        }
        return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: sentence), expectsYes: true, mention: mention(in: clock))
    }

    private static func activityRefusal(_ hours: [HourlyForecast], _ sketch: QuestionSketch,
                                        _ snapshot: ForecastGroundingSnapshot, _ item: Profile) -> ForecastAnswerDraft {
        if hours.allSatisfy({ $0.temperature < item.minHigh }),
           let warmest = hours.max(by: { $0.temperature < $1.temperature }),
           let day = days(sketch, snapshot).first(where: { isSameDay($0.date, warmest.time, snapshot) }),
           day.high < item.minHigh {
            return dayRefusal(day, snapshot, item)
        }
        if hours.allSatisfy({ $0.temperature > item.maxHigh }),
           let coolest = hours.min(by: { $0.temperature < $1.temperature }),
           let day = days(sketch, snapshot).first(where: { isSameDay($0.date, coolest.time, snapshot) }),
           day.high > item.maxHigh {
            return dayRefusal(day, snapshot, item)
        }
        let closest = hours.min { miss($0, item) < miss($1, item) } ?? hours[0]
        return hourRefusal(closest, snapshot, item)
    }

    private static func yesDay(_ day: DailyForecast, _ snapshot: ForecastGroundingSnapshot,
                               _ item: Profile) -> ForecastAnswerDraft {
        let units = snapshot.units
        let name = relativeName(day.date, snapshot)
        let high = units.temperatureString(day.high, withUnit: true)
        let pop = Int((day.precipitationProbability ?? 0).rounded())
        let rainBit = pop == 0 ? "no rain on the way" : "about \(article(pop)) \(pop)% chance of rain"
        let sentence = "Yes. \(name) looks good for \(item.phrase), with a high around \(high) and \(rainBit).\(flightNote(item))"
        return ready(sentence, anchors: [rounded(day.high, units)], expectsYes: true, mention: mention(in: name))
    }

    private static func dayRefusal(_ day: DailyForecast, _ snapshot: ForecastGroundingSnapshot,
                                   _ item: Profile) -> ForecastAnswerDraft {
        let name = relativeName(day.date, snapshot)
        let units = snapshot.units
        let high = units.temperatureString(day.high, withUnit: true)
        let phrase = item.phrase
        let note = flightNote(item)
        switch dayBlocker(day, item) {
        case .thunder:
            return ready("No. Thunder is in the forecast \(mid(name)), so it isn't a good time for \(phrase).\(note)",
                         expectsYes: false, mention: mention(in: name))
        case .snow:
            return ready("No. Snow is in the forecast \(mid(name)), so it isn't a good time for \(phrase).\(note)",
                         expectsYes: false, mention: mention(in: name))
        case .rain(let pop):
            return ready("No. \(name)'s rain chance is about \(pop)%, so it isn't a good time for \(phrase).\(note)",
                         anchors: [Double(pop)], expectsYes: false, mention: mention(in: name))
        case .wind:
            let speed = units.speedString(day.windSpeedMax)
            let sentence = "No. Wind \(mid(name)) is \(speed), too windy for \(phrase).\(note)"
            return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: speed), expectsYes: false, mention: mention(in: name))
        case .tooHot:
            return ready("No. \(name)'s high is about \(high), too hot for \(phrase).\(note)",
                         anchors: [rounded(day.high, units)], expectsYes: false, mention: mention(in: name))
        case .tooCool:
            return ready("No. \(name)'s high is about \(high), too cool for \(phrase).\(note)",
                         anchors: [rounded(day.high, units)], expectsYes: false, mention: mention(in: name))
        case .missing:
            return ready("No. \(name) doesn't list a rain chance, so I can't say whether it works for \(phrase).\(note)",
                         expectsYes: false, mention: mention(in: name))
        case .none:
            return yesDay(day, snapshot, item)
        }
    }

    private static func hourRefusal(_ hour: HourlyForecast, _ snapshot: ForecastGroundingSnapshot,
                                    _ item: Profile) -> ForecastAnswerDraft {
        let units = snapshot.units
        let when = stamp(hour.time, snapshot)
        let phrase = item.phrase
        let note = flightNote(item)
        let temp = units.temperatureString(hour.temperature, withUnit: true)
        switch hourLimit(hour, item) {
        case .thunder:
            return ready("No. Thunder is in the forecast \(mid(when)), so it isn't a good time for \(phrase).\(note)",
                         expectsYes: false, mention: mention(in: when))
        case .snow:
            return ready("No. Snow is in the forecast \(mid(when)), so it isn't a good time for \(phrase).\(note)",
                         expectsYes: false, mention: mention(in: when))
        case .rain(let pop):
            return ready("No. Rain is likely \(mid(when)), with about \(article(pop)) \(pop)% chance, so it isn't a good time for \(phrase).\(note)",
                         anchors: [Double(pop)], expectsYes: false, mention: mention(in: when))
        case .wind:
            let speed = units.speedString(hour.windSpeed)
            let sentence = "No. Wind \(mid(when)) is \(speed), too windy for \(phrase).\(note)"
            return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: speed), expectsYes: false, mention: mention(in: when))
        case .tooHot:
            return ready("No. \(when) is about \(temp), too hot for \(phrase).\(note)",
                         anchors: [rounded(hour.temperature, units)], expectsYes: false, mention: mention(in: when))
        case .tooCool:
            return ready("No. \(when) is about \(temp), too cool for \(phrase).\(note)",
                         anchors: [rounded(hour.temperature, units)], expectsYes: false, mention: mention(in: when))
        case .missing, .none:
            return ready("No. It isn't a good time for \(phrase).\(note)", expectsYes: false)
        }
    }

    private static func noSuitableDay(_ ranked: [DailyForecast], _ snapshot: ForecastGroundingSnapshot,
                                      _ item: Profile) -> ForecastAnswerDraft {
        let driest = ranked.min { ($0.precipitationProbability ?? 100) < ($1.precipitationProbability ?? 100) } ?? ranked[0]
        let driestPop = driest.precipitationProbability ?? 100
        if driestPop > item.maxPop {
            let name = ForecastClock.weekdayLong(driest.date, snapshot.report.timeZone)
            let pop = Int(driestPop.rounded())
            let sentence = "No day in this forecast looks great for \(item.phrase). The lowest rain chance is \(name) at about \(pop)%.\(flightNote(item))"
            return ready(sentence, anchors: [Double(pop)], mention: [name.lowercased()])
        }
        let best = ranked.min { penalty($0, item) < penalty($1, item) } ?? ranked[0]
        let name = ForecastClock.weekdayLong(best.date, snapshot.report.timeZone)
        let units = snapshot.units
        let high = units.temperatureString(best.high, withUnit: true)
        let phrase = item.phrase
        let note = flightNote(item)
        switch dayBlocker(best, item) {
        case .tooCool:
            return ready("No day in this forecast is warm enough for \(phrase). The best high is \(name) at about \(high).\(note)",
                         anchors: [rounded(best.high, units)], mention: [name.lowercased()])
        case .tooHot:
            return ready("No day in this forecast is cool enough for \(phrase). The mildest high is \(name) at about \(high).\(note)",
                         anchors: [rounded(best.high, units)], mention: [name.lowercased()])
        case .wind:
            let speed = units.speedString(best.windSpeedMax)
            return ready("No day in this forecast is calm enough for \(phrase). \(name)'s wind is around \(speed).\(note)",
                         anchors: ForecastAnswerGuard.numberValues(in: speed), mention: [name.lowercased()])
        case .thunder:
            return ready("No day in this forecast stays clear of thunder for \(phrase). \(name) has thunder.\(note)",
                         mention: [name.lowercased()])
        case .snow:
            return ready("No day in this forecast stays clear of snow for \(phrase). Snow is in the forecast \(name).\(note)",
                         mention: [name.lowercased()])
        case .rain(let pop):
            return ready("No day in this forecast looks great for \(phrase). \(name)'s rain chance is about \(pop)%.\(note)",
                         anchors: [Double(pop)], mention: [name.lowercased()])
        case .missing:
            return ready("I can't pick a day for \(phrase), because \(name) doesn't list a rain chance.",
                         mention: [name.lowercased()])
        case .none:
            return ready("No day in this forecast looks great for \(phrase).\(note)", mention: [name.lowercased()])
        }
    }

    private static func hourLimit(_ hour: HourlyForecast, _ item: Profile) -> Limit {
        if hour.condition.category == .thunderstorm { return .thunder }
        if hour.condition.category == .snow || (hour.snowfall ?? 0) >= 0.1 { return .snow }
        let pop = hour.precipitationProbability ?? 0
        if pop > item.maxPop { return .rain(Int(pop.rounded())) }
        let wind = hour.windSpeed ?? 0
        if wind > item.maxWind { return .wind }
        if hour.temperature > item.maxHigh { return .tooHot }
        if hour.temperature < item.minHigh { return .tooCool }
        return .none
    }

    private static func dayBlocker(_ day: DailyForecast, _ item: Profile) -> Limit {
        if day.condition.category == .thunderstorm { return .thunder }
        if day.condition.category == .snow || (day.snowfallSum ?? 0) >= 0.1 { return .snow }
        let sum = day.precipitationSum ?? 0
        if let pop = day.precipitationProbability, pop > item.maxPop || sum > ForecastOutdoorRules.maxRainMillimetres {
            return .rain(Int(pop.rounded()))
        }
        if day.precipitationProbability == nil, sum > ForecastOutdoorRules.maxRainMillimetres {
            return .rain(0)
        }
        let wind = day.windSpeedMax ?? 0
        if wind > item.maxWind { return .wind }
        if day.high > item.maxHigh { return .tooHot }
        if day.high < item.minHigh { return .tooCool }
        if day.precipitationProbability == nil { return .missing }
        return .none
    }

    private static func isRainLimit(_ hour: HourlyForecast, _ item: Profile) -> Bool {
        if case .rain = hourLimit(hour, item) { return true }
        return false
    }

    private static func miss(_ hour: HourlyForecast, _ item: Profile) -> Double {
        var score = 0.0
        let pop = hour.precipitationProbability ?? 0
        if pop > item.maxPop { score += pop - item.maxPop }
        let wind = hour.windSpeed ?? 0
        if wind > item.maxWind { score += (wind - item.maxWind) * 2 }
        if hour.temperature < item.minHigh { score += (item.minHigh - hour.temperature) * 5 }
        if hour.temperature > item.maxHigh { score += (hour.temperature - item.maxHigh) * 5 }
        if hour.condition.category == .thunderstorm { score += 80 }
        if hour.condition.category == .snow || (hour.snowfall ?? 0) >= 0.1 { score += 40 }
        return score
    }

    private static func representative(_ hours: [HourlyForecast], _ snapshot: ForecastGroundingSnapshot) -> HourlyForecast {
        let calendar = ForecastGrounding.calendar(snapshot.report.timeZone)
        return hours.first { (12..<17).contains(calendar.component(.hour, from: $0.time)) } ?? hours[0]
    }

    private static func imperative(_ id: String) -> String {
        switch id {
        case "golf": "Play golf"
        case "beach": "Head to the beach"
        case "grill": "Grill"
        case "mow": "Mow"
        case "paint": "Paint"
        case "laundry": "Hang the laundry"
        case "dog": "Walk the dog"
        case "picnic": "Have the picnic"
        case "bike": "Go for a bike ride"
        case "swim": "Go for a swim"
        case "drive": "Drive"
        case "fly": "Fly"
        case "walk": "Go for a walk"
        default: "Go for a run"
        }
    }

    private static func laterProblem(_ limit: Limit) -> String {
        switch limit {
        case .tooHot: "too hot"
        case .tooCool: "too cool"
        case .wind: "too windy"
        case .thunder: "stormy"
        case .snow: "snowy"
        case .rain: "rainy"
        case .missing, .none: "worse"
        }
    }

    private static func activityLine(_ day: DailyForecast, _ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                                     role: String, item: Profile, flight: Bool) -> ForecastAnswerDraft {
        let units = snapshot.units
        let name = sketch.dayCount > 1
            ? ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            : relativeName(day.date, snapshot)
        let high = units.temperatureString(day.high, withUnit: true)
        let wind = units.speedString(day.windSpeedMax)
        let pop = Int((day.precipitationProbability ?? 0).rounded())
        let sentence = "\(name) looks like \(role), with a high around \(high), wind near \(wind), and about \(article(pop)) \(pop)% chance of rain.\(flight ? flightNote(item) : "")"
        return ready(sentence, anchors: [rounded(day.high, units)], mention: mention(in: name))
    }

    private static func flightNote(_ item: Profile) -> String {
        item.hazard && item.phrase == "flying" ? " The forecast can't say whether a flight leaves on time." : ""
    }

    private static func fitsDay(_ day: DailyForecast, _ item: Profile) -> Bool {
        if case .none = dayBlocker(day, item) { return true }
        return false
    }

    private static func fitsHour(_ hour: HourlyForecast, _ item: Profile) -> Bool {
        if case .none = hourLimit(hour, item) { return true }
        return false
    }

    private static func penalty(_ day: DailyForecast, _ item: Profile) -> Double {
        var score = day.precipitationProbability ?? 40
        let wind = day.windSpeedMax ?? 0
        if wind > item.maxWind { score += wind - item.maxWind }
        if day.high < item.minHigh { score += (item.minHigh - day.high) * 5 }
        if day.high > item.maxHigh { score += (day.high - item.maxHigh) * 3 }
        if day.condition.category == .thunderstorm { score += 100 }
        if day.condition.category == .snow { score += 40 }
        if let sum = day.precipitationSum { score += sum * 3 }
        return score
    }

    private static func better(_ lhs: DailyForecast, _ rhs: DailyForecast, _ item: Profile) -> Bool {
        let lp = lhs.precipitationProbability ?? 100
        let rp = rhs.precipitationProbability ?? 100
        if lp != rp { return lp < rp }
        let lw = lhs.windSpeedMax ?? 0
        let rw = rhs.windSpeedMax ?? 0
        if lw != rw { return lw < rw }
        return abs(lhs.high - 22) < abs(rhs.high - 22)
    }

    private static func bestHour(on day: DailyForecast, _ sketch: QuestionSketch,
                                 _ snapshot: ForecastGroundingSnapshot, _ item: Profile) -> HourlyForecast? {
        let cal = ForecastGrounding.calendar(snapshot.report.timeZone)
        return relevantHours(sketch, snapshot).first { hour in
            cal.isDate(hour.time, inSameDayAs: day.date) && fitsHour(hour, item)
        }
    }

    private static func extreme(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                                _ tokens: Set<String>) -> ForecastAnswerDraft {
        let warm = sketch.detail == "warmest"
        let mornings = tokens.contains("morning")
        if mornings {
            let hours = relevantHours(sketch, snapshot).filter { hour in
                let h = ForecastGrounding.calendar(snapshot.report.timeZone).component(.hour, from: hour.time)
                return (5..<12).contains(h)
            }
            if let hour = warm ? hours.max(by: { $0.temperature < $1.temperature }) : hours.min(by: { $0.temperature < $1.temperature }) {
                let when = stamp(hour.time, snapshot)
                let units = snapshot.units
                let word = warm ? "warmest" : "coldest"
                let sentence = "\(when) is the \(word) morning, around \(units.temperatureString(hour.temperature, withUnit: true))."
                return ready(sentence, anchors: [rounded(hour.temperature, units)], mention: mention(in: when))
            }
        }
        let ranked = days(sketch, snapshot)
        guard let day = warm ? ranked.max(by: { $0.high < $1.high }) : ranked.min(by: { $0.low < $1.low }) else {
            return ready("I don't have the daily forecast to say which day is \(warm ? "warmest" : "coldest").")
        }
        let units = snapshot.units
        let name = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
        if warm {
            let sentence = "\(name) is the warmest day, with a high around \(units.temperatureString(day.high, withUnit: true))."
            if mornings {
                return ready("Morning hours aren't in the rest of this forecast. \(sentence)",
                             anchors: [rounded(day.high, units)], mention: [name.lowercased()])
            }
            return ready(sentence, anchors: [rounded(day.high, units)], mention: [name.lowercased()])
        }
        let sentence = "\(name) is the coldest day, with a low around \(units.temperatureString(day.low, withUnit: true))."
        return ready(sentence, anchors: [rounded(day.low, units)], mention: [name.lowercased()])
    }

    private static func overview(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft? {
        let ranked = days(sketch, snapshot)
        guard ranked.count == 1, let day = ranked.first else { return nil }
        let units = snapshot.units
        let name = relativeName(day.date, snapshot)
        let pop = Int((day.precipitationProbability ?? 0).rounded())
        let popText = day.precipitationProbability == nil ? "no rain chance reported" : "about \(article(pop)) \(pop)% chance of rain"
        let sentence = "\(name)'s high is about \(units.temperatureString(day.high, withUnit: true)) and the low is about \(units.temperatureString(day.low, withUnit: true)), with wind near \(units.speedString(day.windSpeedMax)) and \(popText)."
        return ready(sentence, anchors: [rounded(day.high, units), rounded(day.low, units)], mention: mention(in: name))
    }

    // MARK: Household

    /// Rain on the way means skip watering. Dry heat means the plants could use it.
    private static func watering(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let ranked = days(sketch, snapshot)
        if ranked.isEmpty && relevantHours(sketch, snapshot).isEmpty {
            return ready("I don't have enough of the forecast to say whether to water the plants.")
        }
        if let snowy = ranked.first(where: { $0.condition.category == .snow || ($0.snowfallSum ?? 0) >= 0.1 }) {
            let name = mid(relativeName(snowy.date, snapshot))
            return ready("No. Snow is coming \(name), so the plants don't need watering.",
                         expectsYes: false, mention: mention(in: name))
        }
        let units = snapshot.units
        if let wet = ranked.max(by: { rainAmount($0) < rainAmount($1) }), rainAmount(wet) >= 2.5 || (wet.precipitationProbability ?? 0) >= 50 {
            let name = mid(relativeName(wet.date, snapshot))
            let pop = Int((wet.precipitationProbability ?? 0).rounded())
            let amount = wet.precipitationSum ?? 0
            let rain = amount >= 0.2
                ? "About \(units.precipitationString(amount)) of rain is coming \(name)"
                : "Rain is likely \(name)"
            let sentence = "No. \(rain), with about \(article(pop)) \(pop)% chance, so the plants can wait."
            return ready(sentence, anchors: [Double(pop)], expectsYes: false, mention: mention(in: name))
        }
        guard let warmest = ranked.max(by: { $0.high < $1.high }) else {
            return ready("I don't have enough of the daily forecast to say whether to water the plants.")
        }
        let high = units.temperatureString(warmest.high, withUnit: true)
        let name = mid(relativeName(warmest.date, snapshot))
        if units.temperature(warmest.high) >= 80 {
            let sentence = "Yes. It's dry and \(name)'s high is about \(high), so the plants could use water."
            return ready(sentence, anchors: [rounded(warmest.high, units)], expectsYes: true, mention: mention(in: name))
        }
        let sentence = "No. It's dry, and the high only reaches about \(high), so the plants don't look thirsty."
        return ready(sentence, anchors: [rounded(warmest.high, units)], expectsYes: false)
    }

    private static func rainAmount(_ day: DailyForecast) -> Double {
        day.precipitationSum ?? 0
    }

    private static func frostCover(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                                   _ tokens: Set<String>) -> ForecastAnswerDraft {
        let units = snapshot.units
        let bring = tokens.contains("bring") || tokens.contains("inside") || tokens.contains("indoors")
        let needed = bring ? "bring the plants inside" : "cover the plants"
        let unneeded = bring ? "the plants can stay outside" : "the plants don't need a cover"
        if let hour = relevantHours(sketch, snapshot).filter({ $0.temperature <= 0 }).min(by: { $0.time < $1.time }) {
            let when = stamp(hour.time, snapshot)
            let temp = units.temperatureString(hour.temperature, withUnit: true)
            let sentence = "Yes. It drops to about \(temp) \(mid(when)), so \(needed)."
            return ready(sentence, anchors: [rounded(hour.temperature, units)], expectsYes: true, mention: mention(in: when))
        }
        if let day = days(sketch, snapshot).filter({ $0.low <= 0 }).min(by: { $0.date < $1.date }) {
            let name = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            let temp = units.temperatureString(day.low, withUnit: true)
            let sentence = "Yes. \(name)'s low is about \(temp), so \(needed)."
            return ready(sentence, anchors: [rounded(day.low, units)], expectsYes: true, mention: [name.lowercased()])
        }
        if let hour = relevantHours(sketch, snapshot).min(by: { $0.temperature < $1.temperature }) {
            let temp = units.temperatureString(hour.temperature, withUnit: true)
            let when = mid(stamp(hour.time, snapshot))
            let sentence = "No. The coldest temperature is about \(temp) near \(when), so \(unneeded)."
            return ready(sentence, anchors: [rounded(hour.temperature, units)], expectsYes: false, mention: mention(in: when))
        }
        if let day = days(sketch, snapshot).min(by: { $0.low < $1.low }) {
            let name = relativeName(day.date, snapshot)
            let temp = units.temperatureString(day.low, withUnit: true)
            let sentence = "No. \(name)'s low is about \(temp), so \(unneeded)."
            return ready(sentence, anchors: [rounded(day.low, units)], expectsYes: false, mention: mention(in: name))
        }
        let ask = bring ? "bring the plants inside" : "cover the plants"
        return ready("I don't have enough of the forecast to say whether to \(ask).")
    }

    private static func windows(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                                _ tokens: Set<String>) -> ForecastAnswerDraft {
        let units = snapshot.units
        let span = relevantHours(sketch, snapshot)
        let wantsClosed = tokens.contains("close") && !tokens.contains("open")
        if let nowHour = span.first,
           nowHour.time.timeIntervalSince(snapshot.now) < 90 * 60,
           !ForecastGrounding.isRainy(nowHour),
           let wet = span.dropFirst().first(where: ForecastGrounding.isRainy) {
            let feels = nowHour.apparentTemperature ?? nowHour.temperature
            let shown = units.temperature(feels)
            let airBad = snapshot.report.airQuality.map { $0.usAQI >= 100 } ?? false
            let muggy = sketch.dayOffset == 0 && (snapshot.report.current.dewPoint).map { units.temperature($0) >= 65 } ?? false
            if !airBad && !muggy && shown >= 60 && shown < 80 {
                let pop = Int((wet.precipitationProbability ?? 0).rounded())
                let zone = snapshot.report.timeZone
                let clock = ForecastClock.hour(wet.time, zone)
                let clear = span.first { $0.time > wet.time && !ForecastGrounding.isRainy($0) }
                    .map { ForecastClock.hour($0.time, zone) }
                let gap = clear.map { " and clears by \($0)" } ?? ""
                let rain = "Rain moves in around \(clock)\(gap), with about \(article(pop)) \(pop)% chance."
                let sentence = wantsClosed
                    ? "No. Leave them open for now. \(rain) Close them before then."
                    : "Yes. Open them now. \(rain)"
                return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: sentence),
                             expectsYes: !wantsClosed, mention: mention(in: clock))
            }
        }
        guard let hour = span.min(by: { ($0.apparentTemperature ?? $0.temperature) < ($1.apparentTemperature ?? $1.temperature) })
                ?? span.first else {
            if let day = days(sketch, snapshot).first {
                return windowsDay(day, snapshot)
            }
            return ready("I don't have enough of the forecast to say whether to open the windows.")
        }
        if let wet = span.first(where: ForecastGrounding.isRainy) {
            let pop = Int((wet.precipitationProbability ?? 0).rounded())
            let when = mid(stamp(wet.time, snapshot))
            let sentence = "No. Rain is likely \(when), with about \(article(pop)) \(pop)% chance, so keep the windows closed."
            return ready(sentence, anchors: [Double(pop)], expectsYes: false, mention: mention(in: when))
        }
        let feels = hour.apparentTemperature ?? hour.temperature
        let shown = units.temperatureString(feels, withUnit: true)
        let when = mid(stamp(hour.time, snapshot))
        if let air = snapshot.report.airQuality, air.usAQI >= 100 {
            let sentence = "No. Air quality is \(air.category) (AQI \(air.usAQI)), so keep the windows closed."
            return ready(sentence, anchors: [Double(air.usAQI)], expectsYes: false)
        }
        if let dew = snapshot.report.current.dewPoint, units.temperature(dew) >= 65, sketch.dayOffset == 0 {
            let sentence = "No. The dew point is about \(units.temperatureString(dew, withUnit: true)), so it's too muggy to open the windows."
            return ready(sentence, anchors: [rounded(dew, units)], expectsYes: false)
        }
        if units.temperature(feels) >= 80 {
            let sentence = "No. It feels like about \(shown) near \(when), so opening the windows won't cool things down."
            return ready(sentence, anchors: [rounded(feels, units)], expectsYes: false, mention: mention(in: when))
        }
        if units.temperature(feels) < 60 {
            let sentence = "No. It feels like about \(shown) near \(when), so keep the windows closed."
            return ready(sentence, anchors: [rounded(feels, units)], expectsYes: false, mention: mention(in: when))
        }
        let sentence = "Yes. It feels like about \(shown) near \(when), with no rain on the way, so opening the windows looks fine."
        return ready(sentence, anchors: [rounded(feels, units)], expectsYes: true, mention: mention(in: when))
    }

    private static func windowsDay(_ day: DailyForecast, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let units = snapshot.units
        let name = relativeName(day.date, snapshot)
        let high = units.temperatureString(day.high, withUnit: true)
        let pop = Int((day.precipitationProbability ?? 0).rounded())
        if (day.precipitationProbability ?? 0) >= 40 || day.condition.category == .rain || day.condition.category == .thunderstorm {
            let sentence = "No. \(name)'s rain chance is about \(pop)%, so keep the windows closed."
            return ready(sentence, anchors: [Double(pop)], expectsYes: false, mention: mention(in: name))
        }
        if units.temperature(day.high) >= 80 || units.temperature(day.low) < 60 {
            let sentence = "No. \(name)'s high is about \(high), so keep the windows closed."
            return ready(sentence, anchors: [rounded(day.high, units)], expectsYes: false, mention: mention(in: name))
        }
        let sentence = "Yes. \(name)'s high is about \(high), with about \(article(pop)) \(pop)% chance of rain, so opening the windows looks fine."
        return ready(sentence, anchors: [rounded(day.high, units)], expectsYes: true, mention: mention(in: name))
    }

    private static func outfit(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let samples = chills(sketch, snapshot)
        guard let point = samples.min(by: { $0.feelsC < $1.feelsC }) else {
            return ready("I don't have enough of the forecast to say what to wear.")
        }
        let units = snapshot.units
        let temp = units.temperatureString(point.feelsC, withUnit: true)
        let wind = units.speedString(point.windKmh)
        let when = point.daily ? "\(relativeName(point.time, snapshot))'s low" : "near \(mid(stamp(point.time, snapshot)))"
        let tiers = ["heavyCoat", "coat", "jacket", "lightLayer"]
        if let id = tiers.first(where: { gear($0, units).wants(feelsC: point.feelsC, snow: point.snow, units: units) }) {
            let noun = gear(id, units).noun
            let lead = sketch.form == .yesNo ? "Yes. " : ""
            let sentence = "\(lead)\(noun.prefix(1).uppercased() + noun.dropFirst()) makes sense. It feels like about \(temp) \(when), with wind around \(wind)."
            return ready(sentence, anchors: [rounded(point.feelsC, units)], expectsYes: sketch.form == .yesNo ? true : nil,
                         mention: mention(in: when))
        }
        let lead = sketch.form == .yesNo ? "No. " : ""
        let sentence = "\(lead)It's about \(temp) \(when), so you won't need a coat or a jacket."
        return ready(sentence, anchors: [rounded(point.feelsC, units)], expectsYes: sketch.form == .yesNo ? false : nil,
                     mention: mention(in: when))
    }

    private static func snowblower(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let hours = relevantHours(sketch, snapshot)
        let ranked = days(sketch, snapshot)
        if hours.isEmpty && ranked.isEmpty {
            return ready("I don't have a snow forecast, so I can't say whether you'd want a snowblower.")
        }
        let units = snapshot.units
        let snowHours = hours.filter { ($0.snowfall ?? 0) >= 0.1 || $0.condition.category == .snow }
        if let first = snowHours.min(by: { $0.time < $1.time }) {
            let total = snowHours.reduce(0) { $0 + ($1.snowfall ?? 0) }
            let when = ForecastClock.weekdayLong(first.time, snapshot.report.timeZone)
            let amount = total >= 0.1 ? "About \(units.snowString(total)) of snow is coming \(when)" : "Snow is coming \(when)"
            let sentence = "Yes. \(amount), but \(winterScope)."
            let anchors = total >= 0.1 ? ForecastAnswerGuard.numberValues(in: units.snowString(total)) : []
            return ready(sentence, anchors: anchors, expectsYes: true, mention: [when.lowercased()])
        }
        if let day = ranked.first(where: { $0.condition.category == .snow || ($0.snowfallSum ?? 0) >= 0.1 }) {
            let when = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            let sentence = "Yes. Snow is coming \(when), but \(winterScope)."
            return ready(sentence, expectsYes: true, mention: [when.lowercased()])
        }
        return ready("No. No snow this week, but \(winterScope).", expectsYes: false)
    }

    /// A purchase answered from this forecast is only as long as the forecast.
    private static let winterScope = "this forecast can't tell you about the whole winter"

    private static func roads(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let units = snapshot.units
        let hours = relevantHours(sketch, snapshot)
        let ranked = days(sketch, snapshot)
        if hours.isEmpty && ranked.isEmpty {
            return ready("I can't say whether the roads are salted. This forecast doesn't include those hours.")
        }
        let tz = snapshot.report.timeZone
        var extra = ""
        var anchors: [Double] = []
        var named: [String] = []
        if let icy = hours.first(where: { hour in
            let freezingRain = hour.temperature <= 0 && (hour.precipitation ?? 0) >= 0.2
            let icySnow = hour.condition.category == .snow && hour.temperature <= 0
            return freezingRain || icySnow
        }) {
            let when = ForecastClock.weekdayLong(icy.time, tz)
            extra = " Ice shows up \(when)."
            named = [when.lowercased()]
        } else if let snowy = hours.first(where: { ($0.snowfall ?? 0) >= 0.1 || $0.condition.category == .snow }) {
            let when = ForecastClock.weekdayLong(snowy.time, tz)
            extra = " Snow is coming \(when)."
            named = [when.lowercased()]
        } else if let snowy = ranked.first(where: { $0.condition.category == .snow || ($0.snowfallSum ?? 0) >= 0.1 }) {
            let when = ForecastClock.weekdayLong(snowy.date, tz)
            extra = " Snow is coming \(when)."
            named = [when.lowercased()]
        }
        let hourCold = hours.min { $0.temperature < $1.temperature }
        let dayCold = ranked.min { $0.low < $1.low }
        let coldValue: Double?
        let coldPlace: String
        if let hourCold, dayCold == nil || hourCold.temperature <= (dayCold?.low ?? 999) {
            coldValue = hourCold.temperature
            coldPlace = ""
        } else if let dayCold {
            coldValue = dayCold.low
            coldPlace = " on \(ForecastClock.weekdayLong(dayCold.date, tz))"
        } else {
            coldValue = nil
            coldPlace = ""
        }
        if let coldValue {
            let temp = units.temperatureString(coldValue, withUnit: true)
            if extra.isEmpty {
                extra = " No ice shows up, and the coldest temperature is about \(temp)\(coldPlace)."
            } else {
                extra += " The coldest temperature is about \(temp)\(coldPlace)."
            }
            anchors = [rounded(coldValue, units)]
            if named.isEmpty { named = mention(in: coldPlace) }
        }
        return ready("I can't say whether the roads are salted.\(extra)", anchors: anchors, mention: named)
    }

    // MARK: Comparison

    private static func comparison(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                                   _ tokens: Set<String>) -> ForecastAnswerDraft {
        if tokens.contains("yesterday") && !hasYesterday(snapshot) {
            return ready("This forecast doesn't include yesterday, so I can't say whether it's warmer or colder.")
        }
        if let activity = activityName(tokens), tokens.contains("today") && tokens.contains("tomorrow") {
            return compareActivity(activity, snapshot)
        }
        let names = weekdayHits(tokens)
        if names.count >= 2 {
            return compareNamed(names, snapshot)
        }
        if tokens.contains("weekend") && (tokens.contains("weekday") || tokens.contains("weekdays") || tokens.contains("week")) {
            return compareWeekend(snapshot, asksWetter: tokens.contains("wetter"))
        }
        if tokens.contains("today") || tokens.contains("tomorrow") || tokens.contains("warmer") || tokens.contains("colder")
            || tokens.contains("hotter") || tokens.contains("cooler") {
            return compareTodayTomorrow(snapshot, tokens)
        }
        return ready("I can't compare those from this forecast.")
    }

    private static func compareTodayTomorrow(_ snapshot: ForecastGroundingSnapshot, _ tokens: Set<String>) -> ForecastAnswerDraft {
        let today = ForecastGrounding.resolveDays(ForecastToolArguments(dayOffset: 0, dayCount: 1), snapshot).first
        let tomorrow = ForecastGrounding.resolveDays(ForecastToolArguments(dayOffset: 1, dayCount: 1), snapshot).first
        guard let today, let tomorrow else {
            return ready("I can't compare today and tomorrow from this forecast.")
        }
        let units = snapshot.units
        let nowHigh = units.temperatureString(today.high, withUnit: true)
        let nextHigh = units.temperatureString(tomorrow.high, withUnit: true)
        let anchors = [rounded(today.high, units), rounded(tomorrow.high, units)]
        if abs(tomorrow.high - today.high) < 0.4 {
            return ready("Tomorrow's high is about the same as today's, around \(nowHigh).", anchors: [rounded(today.high, units)])
        }
        let cooler = tomorrow.high < today.high
        let relation = cooler ? "cooler" : "warmer"
        let fact = "Tomorrow is \(relation) than today. Tomorrow's high is about \(nextHigh), and today's is about \(nowHigh)."
        let asksColder = tokens.contains("colder") || tokens.contains("cooler")
        let asksWarmer = tokens.contains("warmer") || tokens.contains("hotter")
        if asksColder {
            let sentence = cooler ? "Yes. \(fact)" : "No. \(fact)"
            return ready(sentence, anchors: anchors, expectsYes: cooler)
        }
        if asksWarmer {
            let sentence = cooler ? "No. \(fact)" : "Yes. \(fact)"
            return ready(sentence, anchors: anchors, expectsYes: !cooler)
        }
        return ready(fact, anchors: anchors)
    }

    private static func compareWeekend(_ snapshot: ForecastGroundingSnapshot, asksWetter: Bool) -> ForecastAnswerDraft {
        let span = QuestionSketchParser.weekendSpan(now: snapshot.now, timeZone: snapshot.report.timeZone)
        let weekend = ForecastGrounding.resolveDays(ForecastToolArguments(dayOffset: span.offset, dayCount: span.count), snapshot)
        let week = ForecastGrounding.resolveDays(ForecastToolArguments(dayOffset: 0, dayCount: 7), snapshot)
        let weekdays = week.filter { day in
            let index = ForecastGrounding.calendar(snapshot.report.timeZone).component(.weekday, from: day.date)
            return index != 1 && index != 7
        }
        guard let wetWeekend = weekend.compactMap(\.precipitationProbability).max(),
              let wetWeek = weekdays.compactMap(\.precipitationProbability).max() else {
            return ready("I can't compare the weekend and the weekdays from this forecast.")
        }
        let weekendWetter = wetWeekend > wetWeek + 1
        let weekName = weekdays.max { ($0.precipitationProbability ?? 0) < ($1.precipitationProbability ?? 0) }
            .map { ForecastClock.weekdayLong($0.date, snapshot.report.timeZone) } ?? "A weekday"
        let fact = weekendWetter
            ? "The weekend is wetter than the weekdays. The weekend's rain chance reaches about \(Int(wetWeekend.rounded()))%, and the weekdays peak at about \(Int(wetWeek.rounded()))%."
            : "The weekdays are wetter than the weekend. \(weekName)'s rain chance is about \(Int(wetWeek.rounded()))%, and the weekend's highest is about \(Int(wetWeekend.rounded()))%."
        if asksWetter {
            let sentence = weekendWetter ? "Yes. \(fact)" : "No. \(fact)"
            return ready(sentence, anchors: [Double(Int(wetWeekend.rounded())), Double(Int(wetWeek.rounded()))], expectsYes: weekendWetter)
        }
        return ready(fact, anchors: [Double(Int(wetWeekend.rounded())), Double(Int(wetWeek.rounded()))])
    }

    private static func compareNamed(_ names: [String], _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let week = ForecastGrounding.resolveDays(ForecastToolArguments(dayOffset: 0, dayCount: 7), snapshot)
        let tz = snapshot.report.timeZone
        let matched = names.compactMap { name in
            week.first { ForecastClock.weekdayLong($0.date, tz).lowercased() == name }
        }
        guard matched.count >= 2 else {
            return ready("This forecast doesn't include both of those days, so I can't compare them.")
        }
        let lhs = matched[0]
        let rhs = matched[1]
        let betterDay = penalty(lhs, profile("walk")) <= penalty(rhs, profile("walk")) ? lhs : rhs
        let other = betterDay.date == lhs.date ? rhs : lhs
        let units = snapshot.units
        let bestName = ForecastClock.weekdayLong(betterDay.date, tz)
        let otherName = ForecastClock.weekdayLong(other.date, tz)
        let bestPop = Int((betterDay.precipitationProbability ?? 0).rounded())
        let otherPop = Int((other.precipitationProbability ?? 0).rounded())
        let sentence = "\(bestName) is nicer than \(otherName). \(bestName)'s rain chance is about \(bestPop)% with a high around \(units.temperatureString(betterDay.high, withUnit: true)), and \(otherName)'s rain chance is about \(otherPop)% with a high around \(units.temperatureString(other.high, withUnit: true))."
        return ready(sentence, anchors: [rounded(betterDay.high, units), rounded(other.high, units)],
                     mention: [bestName.lowercased()])
    }

    private static func compareActivity(_ id: String, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let item = profile(id)
        let today = ForecastGrounding.resolveDays(ForecastToolArguments(dayOffset: 0, dayCount: 1), snapshot).first
        let tomorrow = ForecastGrounding.resolveDays(ForecastToolArguments(dayOffset: 1, dayCount: 1), snapshot).first
        guard let today, let tomorrow else {
            return ready("I can't compare today and tomorrow for \(item.phrase).")
        }
        let units = snapshot.units
        if abs(penalty(tomorrow, item) - penalty(today, item)) < 0.5 {
            let high = units.temperatureString(today.high, withUnit: true)
            return ready("Today and tomorrow look about the same for \(item.phrase), with highs around \(high).",
                         anchors: [rounded(today.high, units)], mention: ["today"])
        }
        let tomorrowBetter = penalty(tomorrow, item) < penalty(today, item)
        let pick = tomorrowBetter ? "Tomorrow" : "Today"
        let other = tomorrowBetter ? "today" : "tomorrow"
        let sentence = "\(pick) is better than \(other) for \(item.phrase). Tomorrow's high is about \(units.temperatureString(tomorrow.high, withUnit: true)) with \(chance(tomorrow)) chance of rain, and today's high is about \(units.temperatureString(today.high, withUnit: true)) with \(chance(today)) chance of rain."
        return ready(sentence, anchors: [rounded(today.high, units), rounded(tomorrow.high, units)], mention: [pick.lowercased()])
    }

    private static func activityName(_ tokens: Set<String>) -> String? {
        QuestionSketchParser.activityName(tokens)
    }

    private static func weekdayHits(_ tokens: Set<String>) -> [String] {
        ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"].filter { tokens.contains($0) }
    }

    private static func hasYesterday(_ snapshot: ForecastGroundingSnapshot) -> Bool {
        let start = ForecastGrounding.calendar(snapshot.report.timeZone).startOfDay(for: snapshot.now)
        if snapshot.report.hourly.contains(where: { $0.time < start }) { return true }
        return snapshot.report.daily.contains { $0.date < start }
    }

    // MARK: Conditions

    private static func conditions(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        switch sketch.detail {
        case "pollen":
            return ready("Pollen isn't in this forecast, so I can't say how allergies will be.")
        case "air":
            return air(snapshot)
        case "heat":
            return heat(sketch, snapshot)
        case "fog":
            return hazard(sketch, snapshot, kind: "fog", matches: isFog)
        case "thunder":
            return hazard(sketch, snapshot, kind: "thunder", matches: isThunder)
        default:
            return frost(sketch, snapshot)
        }
    }

    private static func air(_ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        guard let air = snapshot.report.airQuality else {
            return ready("Air quality isn't in this forecast.")
        }
        return ready("Air quality is \(air.usAQI) (\(air.category)) right now.", anchors: [Double(air.usAQI)])
    }

    private static func heat(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let units = snapshot.units
        let span = relevantHours(sketch, snapshot)
        if let hour = span.first(where: { isHot($0.apparentTemperature ?? $0.temperature, units) }) {
            let when = stamp(hour.time, snapshot)
            let feels = hour.apparentTemperature ?? hour.temperature
            let sentence = sketch.form == .yesNo
                ? "Yes. It feels like about \(units.temperatureString(feels, withUnit: true)) near \(mid(when))."
                : "\(when), when it feels like \(units.temperatureString(feels, withUnit: true))."
            return ready(sentence, anchors: [rounded(feels, units)], expectsYes: sketch.form == .yesNo ? true : nil,
                         mention: mention(in: when))
        }
        let upcoming = days(sketch, snapshot).filter { day in
            isHot(day.high, units) && (sketch.form != .when || !isSameDay(day.date, snapshot.now, snapshot))
        }
        if let day = upcoming.first {
            let name = relativeName(day.date, snapshot)
            let high = units.temperatureString(day.high, withUnit: true)
            let sentence = sketch.form == .yesNo
                ? "Yes. \(name)'s high is about \(high)."
                : "\(name), when the high reaches about \(high)."
            return ready(sentence, anchors: [rounded(day.high, units)], expectsYes: sketch.form == .yesNo ? true : nil,
                         mention: mention(in: name))
        }
        let warmestHour = span.max { ($0.apparentTemperature ?? $0.temperature) < ($1.apparentTemperature ?? $1.temperature) }
        let warmestDay = days(sketch, snapshot).max { $0.high < $1.high }
        if let hour = warmestHour, sketch.form == .yesNo {
            let feels = hour.apparentTemperature ?? hour.temperature
            let sentence = "No. It feels like about \(units.temperatureString(feels, withUnit: true)) at its warmest near \(ForecastClock.hour(hour.time, snapshot.report.timeZone)), which isn't hot."
            return ready(sentence, anchors: [rounded(feels, units)], expectsYes: false)
        }
        if let day = warmestDay {
            let name = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            let high = units.temperatureString(day.high, withUnit: true)
            let sentence = sketch.form == .yesNo
                ? "No. \(name)'s high is about \(high), which isn't hot."
                : "It doesn't get hot in this forecast. The warmest high is about \(high) on \(name)."
            return ready(sentence, anchors: [rounded(day.high, units)], expectsYes: sketch.form == .yesNo ? false : nil,
                         mention: [name.lowercased()])
        }
        return ready("I can't tell how hot it gets. Temperatures aren't in this forecast.")
    }

    private static func isHot(_ celsius: Double, _ units: DisplayUnits) -> Bool {
        units.temperature == .fahrenheit ? units.temperature(celsius) >= 85 : celsius >= 29
    }

    private static func frost(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let units = snapshot.units
        let span = relevantHours(sketch, snapshot)
        if let hour = span.first(where: { $0.temperature <= 0 }) {
            let when = stamp(hour.time, snapshot)
            let temp = units.temperatureString(hour.temperature, withUnit: true)
            let sentence = sketch.form == .yesNo
                ? "Yes. The temperature drops to about \(temp) near \(mid(when)), cold enough to freeze."
                : "\(when), when the temperature drops to about \(temp), cold enough to freeze."
            return ready(sentence, anchors: [rounded(hour.temperature, units)], expectsYes: sketch.form == .yesNo ? true : nil,
                         mention: mention(in: when))
        }
        if let day = days(sketch, snapshot).first(where: { $0.low <= 0 }) {
            let name = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            let temp = units.temperatureString(day.low, withUnit: true)
            let sentence = sketch.form == .yesNo
                ? "Yes. \(name)'s low is about \(temp), cold enough to freeze."
                : "\(name) morning, when the low drops to about \(temp), cold enough to freeze."
            return ready(sentence, anchors: [rounded(day.low, units)], expectsYes: sketch.form == .yesNo ? true : nil,
                         mention: [name.lowercased()])
        }
        let coldest = span.min { $0.temperature < $1.temperature }
        let coldDay = days(sketch, snapshot).min { $0.low < $1.low }
        if let hour = coldest {
            let temp = units.temperatureString(hour.temperature, withUnit: true)
            let when = sketch.form == .yesNo && shortWindow(sketch)
                ? ForecastClock.hour(hour.time, snapshot.report.timeZone)
                : mid(stamp(hour.time, snapshot))
            let sentence = sketch.form == .yesNo
                ? "No. The coldest temperature is about \(temp) near \(when)."
                : "No freeze shows up in this forecast. The coldest temperature is about \(temp) near \(when)."
            return ready(sentence, anchors: [rounded(hour.temperature, units)], expectsYes: sketch.form == .yesNo ? false : nil,
                         mention: mention(in: when))
        }
        if let day = coldDay {
            let name = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            let temp = units.temperatureString(day.low, withUnit: true)
            let sentence = "No freeze shows up in this forecast. The coldest low is about \(temp) on \(name)."
            return ready(sentence, anchors: [rounded(day.low, units)], mention: [name.lowercased()])
        }
        return ready("I can't tell whether it will freeze. Temperatures aren't in this forecast.")
    }

    private static func hazard(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                               kind: String, matches: (HourlyForecast) -> Bool) -> ForecastAnswerDraft {
        let span = relevantHours(sketch, snapshot)
        if let hour = span.first(where: matches) {
            let when = stamp(hour.time, snapshot)
            let sentence = sketch.form == .yesNo
                ? "Yes. \(kind.capitalized) shows up \(mid(when))."
                : "\(when), when \(kind) shows up."
            return ready(sentence, expectsYes: sketch.form == .yesNo ? true : nil, mention: mention(in: when))
        }
        let dayMatch = days(sketch, snapshot).first { day in
            kind == "thunder" ? day.condition.category == .thunderstorm : day.condition.category == .fog
        }
        if let day = dayMatch {
            let name = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            let sentence = sketch.form == .yesNo ? "Yes. \(name) looks \(kind == "fog" ? "foggy" : "stormy")." : "\(name), when \(kind) shows up."
            return ready(sentence, expectsYes: sketch.form == .yesNo ? true : nil, mention: [name.lowercased()])
        }
        let period = periodName(sketch, snapshot)
        if sketch.form == .yesNo {
            return ready("No. No \(kind) shows up \(period).", expectsYes: false)
        }
        return ready("No \(kind) shows up in this forecast.")
    }

    private static func isFog(_ hour: HourlyForecast) -> Bool {
        if hour.condition.category == .fog { return true }
        if let visibility = hour.visibility, visibility < 1000 { return true }
        return false
    }

    private static func isThunder(_ hour: HourlyForecast) -> Bool {
        hour.condition.category == .thunderstorm
    }

    // MARK: Sun, wind, snow, temperature

    private static func sunscreen(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let span = relevantHours(sketch, snapshot)
        if let hour = span.first(where: { ($0.uvIndex ?? 0) >= 6 }) {
            return uvAnswer(sketch, value: hour.uvIndex ?? 6, when: stamp(hour.time, snapshot), snapshot: snapshot)
        }
        if let day = days(sketch, snapshot).first(where: { ($0.uvIndexMax ?? 0) >= 6 }), let peak = day.uvIndexMax {
            let name = ForecastClock.weekdayLong(day.date, snapshot.report.timeZone)
            return uvAnswer(sketch, value: peak, when: name, snapshot: snapshot)
        }
        if sketch.dayOffset == 0, let current = snapshot.report.current.uvIndex {
            let word = UVScale.category(current).lowercased()
            if current >= 6 {
                return uvAnswer(sketch, value: current, when: "right now", snapshot: snapshot)
            }
            let sentence = sketch.form == .when
                ? "Sunscreen doesn't look necessary. UV stays around \(Int(current.rounded())) (\(word)) in this forecast."
                : "No. UV peaks at about \(Int(current.rounded())) (\(word)), so sunscreen isn't necessary."
            return ready(sentence, anchors: [Double(Int(current.rounded()))], expectsYes: sketch.form == .yesNo ? false : nil)
        }
        let sentence = sketch.form == .yesNo
            ? "I can't say whether you need sunscreen. UV isn't in this forecast."
            : "UV isn't in this forecast, so I can't say when you'd want sunscreen."
        return ready(sentence)
    }

    private static func uvAnswer(_ sketch: QuestionSketch, value: Double, when: String,
                                 snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let shown = Int(value.rounded())
        let word = UVScale.category(value).lowercased()
        let sentence = sketch.form == .yesNo
            ? "Yes. UV reaches about \(shown) (\(word)) \(mid(when)), so sunscreen is worth it."
            : "\(when), when UV reaches about \(shown) (\(word))."
        return ready(sentence, anchors: [Double(shown)], expectsYes: sketch.form == .yesNo ? true : nil, mention: mention(in: when))
    }

    private static func skyDecision(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let text = spoken(ForecastGrounding.sky(sketch.arguments, snapshot))
        let lower = text.lowercased()
        let cloudy = lower.contains("cloud")
        let clear = lower.contains("clear") || lower.contains("sunny")
        let yes = sketch.detail == "cloudy" ? cloudy && !clear : clear && !cloudy
        let sentence = yes ? "Yes. \(text)" : "No. \(text)"
        return ready(sentence, anchors: ForecastAnswerGuard.numberValues(in: text), expectsYes: yes)
    }

    private static func windDecision(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let span = relevantHours(sketch, snapshot)
        let text = spoken(ForecastGrounding.wind(sketch.arguments, snapshot))
        guard let max = span.compactMap(\.windSpeed).max() else {
            if text.lowercased().hasPrefix("no") { return ready(text, expectsYes: false) }
            return ready("I can't tell whether it will be windy. \(text)")
        }
        let windy = max >= ForecastJacketRules.strongWindKmh
        let sentence = windy ? "Yes. \(text)" : "No. \(text)"
        let speeds = span.compactMap(\.windSpeed).map { Double(Int(snapshot.units.speed($0).rounded())) }
        let low = speeds.min() ?? 0
        let high = speeds.max() ?? 0
        return ready(sentence, anchors: low == high ? [high] : [low, high], expectsYes: windy)
    }

    private static func snowDecision(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let text = spoken(ForecastGrounding.snowIce(sketch.arguments, snapshot))
        if text.lowercased().hasPrefix("no") {
            return ready(text, anchors: ForecastAnswerGuard.numberValues(in: text), expectsYes: false)
        }
        return ready("Yes. \(text)", anchors: ForecastAnswerGuard.numberValues(in: text), expectsYes: true)
    }

    private static func snowAmount(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        let span = relevantHours(sketch, snapshot)
        let hourly = span.reduce(0.0) { $0 + ($1.snowfall ?? 0) }
        let daily = days(sketch, snapshot).compactMap(\.snowfallSum).reduce(0, +)
        let total = hourly > 0 ? hourly : daily
        if total < 0.1 {
            return ready("No snow shows up in this forecast.")
        }
        let snows = span.filter { $0.condition.category == .snow || ($0.snowfall ?? 0) >= 0.1 }
        let timing: String
        if let first = snows.first, let last = snows.last {
            timing = first.time == last.time
                ? "around \(mid(stamp(first.time, snapshot)))"
                : "from \(mid(stamp(first.time, snapshot))) to \(mid(stamp(last.time, snapshot)))"
        } else {
            timing = periodName(sketch, snapshot)
        }
        let amount = snapshot.units.snowString(total)
        return ready("About \(amount) of snow \(timing).", anchors: ForecastAnswerGuard.numberValues(in: amount))
    }

    private static func temperature(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                                    _ tokens: Set<String>) -> ForecastAnswerDraft {
        let units = snapshot.units
        let cold = !Set(["cold", "colder", "chilly", "low", "cool"]).isDisjoint(with: tokens)
        let hot = !Set(["hot", "heat", "heatwave", "warm", "high"]).isDisjoint(with: tokens)
        let whole = sketch.dayOffset > 0 || sketch.hours >= 24 || sketch.dayCount > 1
            || !weekdayHits(tokens).isEmpty
        if !whole && cold && !hot {
            let temp = units.temperatureString(snapshot.report.current.temperature, withUnit: true)
            return ready("It's about \(temp) right now.", anchors: [rounded(snapshot.report.current.temperature, units)])
        }
        let ranked = days(sketch, snapshot)
        if hot, let day = ranked.max(by: { $0.high < $1.high }) {
            let name = sketch.dayCount > 1 ? ForecastClock.weekdayLong(day.date, snapshot.report.timeZone) : relativeName(day.date, snapshot)
            let sentence = sketch.dayCount > 1
                ? "The warmest high is about \(units.temperatureString(day.high, withUnit: true)) on \(name)."
                : "\(name)'s high is about \(units.temperatureString(day.high, withUnit: true))."
            return ready(sentence, anchors: [rounded(day.high, units)], mention: mention(in: name))
        }
        if cold, let day = ranked.min(by: { $0.low < $1.low }) {
            let name = relativeName(day.date, snapshot)
            return ready("\(name)'s low is around \(units.temperatureString(day.low, withUnit: true)).",
                         anchors: [rounded(day.low, units)], mention: mention(in: name))
        }
        if let day = ranked.first {
            let name = relativeName(day.date, snapshot)
            return ready("\(name)'s high is about \(units.temperatureString(day.high, withUnit: true)) and the low is about \(units.temperatureString(day.low, withUnit: true)).",
                         anchors: [rounded(day.high, units), rounded(day.low, units)])
        }
        return ready("I don't have those temperatures in this forecast.")
    }

    private static func hourlyFallback(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft? {
        if !relevantHours(sketch, snapshot).isEmpty { return nil }
        guard let day = days(sketch, snapshot).first else { return nil }
        let units = snapshot.units
        let name = relativeName(day.date, snapshot)
        let sentence = "\(name)'s high is about \(units.temperatureString(day.high, withUnit: true)) and the low is about \(units.temperatureString(day.low, withUnit: true)). The hour-by-hour forecast doesn't cover that part of the day."
        return ready(sentence, anchors: [rounded(day.high, units), rounded(day.low, units)], mention: mention(in: name))
    }

    // MARK: Explanations

    private static func explanation(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot,
                                    _ tokens: Set<String>) -> ForecastAnswerDraft {
        let units = snapshot.units
        if tokens.contains("dew") || tokens.contains("dewpoint") {
            var sentence = "The dew point is the temperature the air has to cool to before dew forms."
            if let dew = snapshot.report.current.dewPoint {
                let comfort = MenuSummary.comfort(dewPointC: dew).map { ", which is \($0.lowercased())" } ?? ""
                sentence += " Right now it's about \(units.temperatureString(dew, withUnit: true))\(comfort)."
                return ready(sentence, anchors: [rounded(dew, units)])
            }
            return ready(sentence)
        }
        if tokens.contains("chill") {
            let feels = units.temperatureString(snapshot.report.current.apparentTemperature, withUnit: true)
            let sentence = "Wind chill is how much colder it feels when the wind pulls heat away. Right now it feels like about \(feels)."
            return ready(sentence, anchors: [rounded(snapshot.report.current.apparentTemperature, units)])
        }
        if tokens.contains("uv") || tokens.contains("ultraviolet") {
            var sentence = "The UV index measures ultraviolet light, and how quickly it can burn skin."
            if let uv = snapshot.report.current.uvIndex {
                sentence += " Right now it's about \(Int(uv.rounded())) (\(UVScale.category(uv).lowercased()))."
                return ready(sentence, anchors: [Double(Int(uv.rounded()))])
            }
            return ready(sentence)
        }
        if tokens.contains("pollen") {
            return ready("Pollen isn't in this forecast, so I can't say what the count means here.")
        }
        if !Set(["wind", "windy", "gust", "gusts"]).isDisjoint(with: tokens) {
            let fact = spoken(ForecastGrounding.wind(sketch.arguments, snapshot))
            return ready("The forecast doesn't say why it's windy. \(fact)", anchors: ForecastAnswerGuard.numberValues(in: fact))
        }
        if !Set(["rain", "raining"]).isDisjoint(with: tokens) {
            let span = relevantHours(sketch, snapshot)
            if let hour = span.first(where: ForecastGrounding.isRainy) {
                let pop = Int((hour.precipitationProbability ?? 0).rounded())
                let sentence = "The forecast doesn't say why it's raining. Rain is likely near \(ForecastClock.hour(hour.time, snapshot.report.timeZone)), with about \(article(pop)) \(pop)% chance."
                return ready(sentence, anchors: [Double(pop)])
            }
            return ready("The forecast doesn't say why. No rain shows up in that part of the forecast.")
        }
        if !Set(["humid", "humidity", "muggy"]).isDisjoint(with: tokens) {
            if let dew = snapshot.report.current.dewPoint {
                let comfort = MenuSummary.comfort(dewPointC: dew)?.lowercased() ?? "as it is"
                let sentence = "The forecast doesn't say why it's humid. The dew point is about \(units.temperatureString(dew, withUnit: true)) right now, which is \(comfort)."
                return ready(sentence, anchors: [rounded(dew, units)])
            }
            return ready("The forecast doesn't say why it's humid.")
        }
        return ready("The forecast doesn't say why. I can describe what it shows, not the cause.")
    }

    // MARK: Sentences

    private static func ready(_ sentence: String, anchors: [Double] = [], expectsYes: Bool? = nil,
                              mention: [String] = [], canAnswer: Bool = true) -> ForecastAnswerDraft {
        ForecastAnswerDraft(
            toolText: sentence, spoken: sentence, canAnswer: canAnswer,
            anchors: anchors, expectsYes: expectsYes, mustMention: mention
        )
    }

    private static func spoken(_ result: GroundingResult) -> String {
        var text = ForecastGrounding.displayText(result)
        let offline = "Saved forecast (offline)."
        if text.hasPrefix(offline) {
            text = String(text.dropFirst(offline.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func relevantHours(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> [HourlyForecast] {
        let all: [HourlyForecast]
        if sketch.dayCount > 1 || sketch.hours >= 24 {
            all = ForecastGrounding.topicHours(sketch.arguments, snapshot)
        } else if let window = ForecastGrounding.resolveWindow(sketch.arguments, snapshot) {
            all = window.hours
        } else {
            all = []
        }
        guard sketch.dayOffset == 0 else { return all }
        let start = snapshot.now.addingTimeInterval(-30 * 60)
        return all.filter { $0.time >= start }
    }

    private static func days(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> [DailyForecast] {
        ForecastGrounding.resolveDays(sketch.arguments, snapshot)
    }

    private static func shortWindow(_ sketch: QuestionSketch) -> Bool {
        sketch.dayCount <= 1 && sketch.hours < 24 && sketch.dayOffset == 0
    }

    private static func stamp(_ date: Date, _ snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        let hour = ForecastGrounding.calendar(tz).component(.hour, from: date)
        let clock = ForecastClock.hour(date, tz)
        let day = relativeName(date, snapshot)
        if hour < 5 || hour >= 21 { return "\(day) at \(clock)" }
        let part: String
        switch hour {
        case 5..<12: part = "morning"
        case 12..<17: part = "afternoon"
        default: part = "evening"
        }
        if day == "Today" { return "This \(part) at \(clock)" }
        if day == "Tomorrow" { return "Tomorrow \(part) at \(clock)" }
        return "\(day) \(part) at \(clock)"
    }

    private static func relativeName(_ date: Date, _ snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        let cal = ForecastGrounding.calendar(tz)
        if cal.isDate(date, inSameDayAs: snapshot.now) { return "Today" }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: snapshot.now), cal.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        return ForecastClock.weekdayLong(date, tz)
    }

    /// Lowercase the first letter so a stamp or gear name can sit mid-sentence. Weekday names stay capitalized.
    private static func mid(_ text: String) -> String {
        let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
        if weekdays.contains(where: { text.hasPrefix($0) }) { return text }
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }

    private static func mention(in text: String) -> [String] {
        let lower = text.lowercased()
        let names = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
                     "tomorrow", "today", "tonight", "morning", "afternoon", "evening"]
        return names.filter { lower.contains($0) }.prefix(1).map { $0 }
    }

    private static func periodName(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> String {
        if sketch.dayCount <= 1 && sketch.dayOffset == 0 && sketch.hours < 24 && sketch.startHour >= 18 {
            return "tonight"
        }
        if sketch.dayCount <= 1 && sketch.hours <= 6 && sketch.startHour == 12 {
            return "this afternoon"
        }
        if sketch.dayCount > 1 { return "in this forecast" }
        if let day = days(sketch, snapshot).first {
            let name = relativeName(day.date, snapshot)
            if name == "Today" || name == "Tomorrow" { return name.lowercased() }
            return name
        }
        return "then"
    }

    /// "today", "tomorrow", "tonight", "on Friday", "in this forecast".
    private static func periodPhrase(_ sketch: QuestionSketch, _ snapshot: ForecastGroundingSnapshot) -> String {
        let period = periodName(sketch, snapshot)
        if period == "today" || period == "tomorrow" || period == "tonight" || period.hasPrefix("this ") || period.hasPrefix("in ") {
            return period
        }
        return "on \(period)"
    }

    private static func dayKey(_ date: Date, _ snapshot: ForecastGroundingSnapshot) -> Date {
        ForecastGrounding.calendar(snapshot.report.timeZone).startOfDay(for: date)
    }

    private static func isSameDay(_ date: Date, _ other: Date, _ snapshot: ForecastGroundingSnapshot) -> Bool {
        ForecastGrounding.calendar(snapshot.report.timeZone).isDate(date, inSameDayAs: other)
    }

    private static func rounded(_ celsius: Double, _ units: DisplayUnits) -> Double {
        Double(Int(units.temperature(celsius).rounded()))
    }

    private static func article(_ n: Int) -> String {
        let s = String(abs(n))
        if s.hasPrefix("8") || s.hasPrefix("11") || s.hasPrefix("18") { return "an" }
        return "a"
    }

    private static func chance(_ day: DailyForecast) -> String {
        guard let pop = day.precipitationProbability else { return "an unreported" }
        let value = Int(pop.rounded())
        return "\(article(value)) \(value)%"
    }

    /// A yes or no has to be backed by the fact in the same sentence. A 5% rain chance does not
    /// support "no" for a swim, and a heavy rain chance does not support "yes, go" unless the
    /// sentence says the rain is later.
    static func reasonSupportsVerdict(question: String, spoken: String) -> Bool {
        let lower = spoken.lowercased()
        let yes = lower.range(of: #"^yes\b\s*[.!:]"#, options: .regularExpression) != nil
        let no = lower.range(of: #"^no\b\s*[.!:]"#, options: .regularExpression) != nil
        guard yes || no else { return true }
        let timing = ["moves in", "clears", "before", "after ", "until", "once", "go now", " now", "window"]
            .contains { lower.contains($0) }
        if (lower.contains("too cool") || lower.contains("too cold") || lower.contains("too hot")) && !lower.contains("°") {
            return false
        }
        if lower.contains("too windy") && !lower.contains("mph") && !lower.contains("km/h") && !lower.contains("m/s") {
            return false
        }
        if yes && !timing {
            if lower.contains("too cool") || lower.contains("too cold") || lower.contains("too hot") || lower.contains("too windy") {
                return false
            }
        }
        if no {
            let excused = lower.contains("doesn't look good") || lower.contains("does not look good")
                || lower.contains("isn't a good") || lower.contains("is not a good")
            if !excused && (lower.contains("go now") || lower.contains("looks good")) { return false }
        }
        guard decidesAnActivity(question) else { return true }
        let chances = percents(in: lower)
        let limiter = ["cool", "cold", "hot", "heat", "warm", "wind", "snow", "thunder", "ice", "freeze",
                       "frost", "fog", "humid", "muggy", "storm", "air quality", "dry"]
            .contains { lower.contains($0) }
        if no, chances.contains(where: { $0 <= 25 }), !limiter { return false }
        if yes, chances.contains(where: { $0 >= 50 }), !timing { return false }
        return true
    }

    private static func decidesAnActivity(_ question: String) -> Bool {
        let lower = question.lowercased()
        let activities = ["run", "walk", "dog", "swim", "bike", "picnic", "grill", "golf", "paint",
                          "mow", "laundry", "beach", "yard", "window", "drive", "fly"]
        guard activities.contains(where: { lower.contains($0) }) else { return false }
        return lower.contains("should") || lower.contains("can i") || lower.contains("could i")
            || lower.contains("good") || lower.contains("worth")
    }

    private static func percents(in text: String) -> [Int] {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+)\s*%"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            Int(ns.substring(with: $0.range(at: 1)))
        }
    }
}
