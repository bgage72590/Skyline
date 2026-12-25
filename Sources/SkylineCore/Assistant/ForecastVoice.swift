import Foundation

/// One stretch of rain or snow: when it starts, when it ends, how much falls, and how likely it is.
struct WetSpell: Equatable, Sendable {
    enum Kind: Sendable { case rain, showers, drizzle, storms, snow, mix, ice }

    var kind: Kind
    /// The first and last wet hours. Hours are named the way the hourly row names them.
    var start: Date
    var end: Date
    /// The highest chance in the stretch.
    var chance: Int
    var rainMM: Double
    var snowCM: Double
    /// The hours of heavy rain or snow, when there are any.
    var heavyStart: Date?
    var heavyEnd: Date?
    /// Past the hourly forecast, all that is known is the day.
    var isWholeDay = false
    /// Already falling when the day asked about begins, so only its end is news.
    var isOngoing = false
    /// False when the forecast leaves out how much, as the National Weather Service's hourly one does. The zeros above
    /// then mean "not said", never "hardly any".
    var isSized = true
    /// Some of it falls as snow. An hour of freezing drizzle makes a whole snowstorm `.ice`, because one icy hour is what
    /// matters on the roads, and it's still a snowstorm.
    var hasSnow = false

    var isFrozen: Bool { kind == .snow || kind == .mix || kind == .ice }
    /// A person would call it off, or at least pack for it.
    var isLikely: Bool { chance >= ForecastVoice.likely }
    /// Better than even by a clear margin. "Likely" starts lower, so it can't stand in for this.
    var isMoreLikelyThanNot: Bool { chance >= ForecastVoice.moreLikelyThanNot }

    var noun: String {
        switch kind {
        case .rain: "rain"
        case .showers: "showers"
        case .drizzle: "drizzle"
        case .storms: "thunderstorms"
        case .snow: "snow"
        case .mix: "a mix of rain and snow"
        case .ice: hasSnow ? "snow mixed with freezing rain or sleet" : "freezing rain or sleet"
        }
    }

    var isPlural: Bool { kind == .showers || kind == .storms }
}

/// Times, amounts, and weather in the words a person would use. The answers Skyline writes itself and the
/// forecast text the on-device model reads both come from here, so they can't disagree.
struct ForecastVoice: Sendable {
    /// "Likely" means here what it means in the headline and on the rain card: `RainTiming.likelyPoP`, 40% and up.
    /// It was 55, the National Weather Service's own cut, and one forecast read "Rain likely around 3 PM (45%)" in the
    /// headline and "There's a 45% chance of rain" in an answer.
    static let likely = Int(RainTiming.likelyPoP)
    /// "More likely than not" is a claim about the odds, not the headline's word, and keeps the cut it had.
    static let moreLikelyThanNot = 55
    static let possible = 30
    /// Two dry hours in a row end a spell, the same as `RainTiming`.
    static let dryHoursToEnd = 2

    let snapshot: ForecastGroundingSnapshot
    /// The report with this hour set to what is happening now, and the next two hours to the 15-minute forecast.
    let report: WeatherReport
    let calendar: Calendar
    /// What the 15-minute forecast says is coming. Nil without one.
    let soon: Soon?
    /// The sources Skyline falls back on leave things out: neither has gusts, and MET Norway has no chances.
    let hasGusts: Bool
    let hasChances: Bool
    /// When the forecast stops covering rain and snow, if its temperatures go on after that. MET Norway's do.
    let rainEnds: Date?
    /// Days with a day card and no hours.
    private let bareDays: [DailyForecast]
    /// Days to call by another name, by days after today: "Christmas Day" for a question about Christmas.
    var names: [Int: String] = [:]

    init(_ snapshot: ForecastGroundingSnapshot) {
        self.snapshot = snapshot
        calendar = ForecastGrounding.calendar(snapshot.report.timeZone)
        soon = Self.soon(snapshot.report, snapshot.now)
        var report = snapshot.report
        hasGusts = report.hourly.contains { $0.windGust != nil } || report.daily.contains { $0.windGustMax != nil }
        hasChances = report.hourly.contains { $0.precipitationProbability != nil } || report.daily.contains { $0.precipitationProbability != nil }
        report.hourly = Self.settled(snapshot.report, soon, snapshot.now)
        if report.daily.isEmpty { report.daily = Self.dayCards(report, calendar) }
        var rainEnds: Date?
        if !hasChances {
            // Rain with no chance beside it is still a forecast of rain.
            let covered = report.hourly.indices.filter { report.hourly[$0].precipitation != nil || report.hourly[$0].condition.isPrecipitation }
            for i in covered { report.hourly[i].precipitationProbability = Self.isWet(report.hourly[i]) ? 100 : 0 }
            let last = covered.last.map { report.hourly[$0].time } ?? snapshot.now
            if let end = report.hourly.last?.time, end > last.addingTimeInterval(6 * 3600) { rainEnds = last }
        }
        self.rainEnds = rainEnds
        // The National Weather Service's hours have the humidity and no dew point. One gives the other.
        for i in report.hourly.indices where report.hourly[i].dewPoint == nil { report.hourly[i].dewPoint = Self.dewPoint(report.hourly[i].temperature, report.hourly[i].humidity) }
        if report.current.dewPoint == nil { report.current.dewPoint = Self.dewPoint(report.current.temperature, report.current.humidity) }
        let days = self.calendar
        bareDays = report.daily.filter { day in
            guard day.date > snapshot.now, let next = days.date(byAdding: .day, value: 1, to: day.date) else { return false }
            return !report.hourly.contains { $0.time >= day.date && $0.time < next }
        }
        self.report = report
    }

    /// Day cards made from the hours. With Open-Meteo down, the National Weather Service's hourly forecast can arrive without
    /// its daily one. A last day that the hours only begin is left out, because its high would be a guess.
    private static func dayCards(_ report: WeatherReport, _ calendar: Calendar) -> [DailyForecast] {
        let byDay = Dictionary(grouping: report.hourly) { calendar.startOfDay(for: $0.time) }.sorted { $0.key < $1.key }
        return byDay.enumerated().compactMap { i, entry in
            let hours = entry.value, temps = hours.map(\.temperature), sun = Astronomy.sunTimes(on: entry.key, coordinate: report.location.coordinate, timeZone: report.timeZone)
            guard i == 0 || hours.count >= 18, let high = temps.max(), let low = temps.min() else { return nil }
            /// Nil when no hour has an amount, which isn't the same as none falling.
            func total(_ amounts: [Double]) -> Double? { amounts.isEmpty ? nil : amounts.reduce(0, +) }
            let wettest = hours.max { ($0.precipitationProbability ?? 0) < ($1.precipitationProbability ?? 0) }
            var day = DailyForecast(date: entry.key, weatherCode: wettest?.weatherCode ?? 3, high: high, low: low, precipitationProbability: wettest?.precipitationProbability,
                                    precipitationSum: total(hours.compactMap(\.precipitation)), sunrise: sun.sunrise, sunset: sun.sunset, uvIndexMax: hours.compactMap(\.uvIndex).max(),
                                    windSpeedMax: hours.compactMap(\.windSpeed).max(), windGustMax: hours.compactMap(\.windGust).max())
            day.snowfallSum = total(hours.compactMap(\.snowfall))
            return day
        }
    }

    var units: DisplayUnits { snapshot.units }
    var now: Date { snapshot.now }
    var timeZone: TimeZone { report.timeZone }
    var today: Date { calendar.startOfDay(for: now) }
    /// The last day the forecast covers.
    var lastDay: Date? { report.daily.map(\.date).max() ?? report.hourly.map(\.time).max() }

    // MARK: Times

    func offset(_ date: Date) -> Int {
        calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: date)).day ?? 0
    }

    func hour(_ date: Date) -> Int { calendar.component(.hour, from: date) }

    func start(ofDay offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }

    /// The midnight a day ends at. A day the clocks change has 23 hours, or 25.
    func end(of day: DailyForecast) -> Date { start(ofDay: offset(day.date) + 1) }

    /// An hour on the clock. 30 is 6 AM the next day.
    func time(day offset: Int, hour: Int) -> Date { ForecastGrounding.time(hour, on: start(ofDay: offset), calendar) ?? today }

    /// "today", "tomorrow", "Thursday". A week or more out also gets the date.
    func day(_ date: Date) -> String {
        switch offset(date) {
        case let days where names[days] != nil: return names[days] ?? ""
        case 0: return "today"
        case 1: return "tomorrow"
        case 2...6: return ForecastClock.weekdayLong(date, timeZone)
        default: return "\(ForecastClock.weekdayLong(date, timeZone)) the \(ordinal(calendar.component(.day, from: date)))"
        }
    }

    private func ordinal(_ n: Int) -> String {
        let suffix = (11...13).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
        return "\(n)\(suffix)"
    }

    /// "4 PM", "noon", "12 AM".
    func clock(_ date: Date) -> String { hour(date) == 12 ? "noon" : ForecastClock.hour(date, timeZone) }

    /// "4 PM today", "9 PM tonight", "4 PM tomorrow", "2 PM Thursday". Hours after midnight take the weekday,
    /// because "1 AM tomorrow" can be heard two ways.
    func at(_ date: Date) -> String {
        let name = day(date)
        if name == "today", hour(date) >= 18 { return "\(clock(date)) tonight" }
        if name == "tomorrow", hour(date) < 5 { return "\(clock(date)) \(ForecastClock.weekdayLong(date, timeZone))" }
        return "\(clock(date)) \(name)"
    }

    /// "5 to 10 AM Friday", "11 AM to 3 PM Friday", "4 PM tomorrow to 2 PM Thursday".
    func range(_ from: Date, _ to: Date, naming: Bool = true) -> String {
        // "8 PM to midnight tonight".
        if hour(to) == 0, offset(to) == offset(from) + 1, naming { return "\(clock(from)) to midnight \(offset(from) == 0 && hour(from) >= 16 ? "tonight" : day(from))" }
        guard calendar.isDate(from, inSameDayAs: to) else { return "\(naming ? at(from) : clock(from)) to \(at(to))" }
        // "2 to 7 PM today", not "tonight", when it starts in the afternoon.
        let end = !naming ? clock(to) : offset(to) == 0 && hour(from) < 17 ? "\(clock(to)) \(day(to))" : at(to)
        if from == to { return end }
        let first = clock(from), last = clock(to)
        if first != "noon", last != "noon", first.suffix(2) == last.suffix(2) { return "\(first.dropLast(3)) to \(end)" }
        return "\(first) to \(end)"
    }

    /// "morning", "afternoon", "evening", "night".
    func part(_ date: Date) -> String {
        switch hour(date) {
        case 5..<12: "morning"
        case 12..<17: "afternoon"
        case 17..<21: "evening"
        default: "night"
        }
    }

    // MARK: Amounts

    func temp(_ celsius: Double) -> String { units.temperatureString(celsius, withUnit: true) }
    /// "42 to 46°F", or "around 44°F" when they are close.
    func temps(_ low: Double, _ high: Double) -> String {
        guard units.temperature(high) - units.temperature(low) >= 4 else { return "around \(temp((high + low) / 2))" }
        return "\(units.temperatureString(low).filter { $0 != "°" }) to \(temp(high))"
    }
    func speed(_ kmh: Double) -> String { units.speedString(kmh) }
    /// "1.35 inches", "34.0 mm".
    func rain(_ mm: Double) -> String {
        let text = units.precipitationString(mm)
        return text.hasSuffix("\"") ? "\(text.dropLast()) inches" : text
    }
    /// "0.4 inches", "1 inch", "3.6 cm".
    func snow(_ cm: Double) -> String {
        let text = units.snowString(cm)
        guard text.hasSuffix(" in") else { return text }
        return text == "1 in" ? "1 inch" : "\(text.dropLast(3)) inches"
    }
    /// "a 70%", "an 80%".
    func percent(_ value: Int) -> String {
        let s = String(value)
        return "\(s.hasPrefix("8") || s == "11" || s == "18" ? "an" : "a") \(s)%"
    }

    /// Whether an amount is worth printing: a hundredth of an inch, or a tenth of a millimetre.
    func isMeasurable(_ mm: Double) -> Bool { units.precipitation == .inches ? mm / 25.4 >= 0.01 : mm >= 0.1 }

    /// The Magnus formula, in °C.
    private static func dewPoint(_ temperature: Double, _ humidity: Double?) -> Double? {
        guard let humidity, humidity > 0 else { return nil }
        let x = log(min(humidity, 100) / 100) + 17.625 * temperature / (243.04 + temperature)
        return 243.04 * x / (17.625 - x)
    }

    // MARK: Now and the next two hours

    enum Soon: Equatable, Sendable {
        case stops(Date), lasts, starts(Date)
        /// Nothing to announce for as far as the 15-minute forecast reaches, which is `until`.
        case dry(until: Date)
    }

    /// The rest of the app trusts the 15-minute forecast over the hourly one for as far as it reaches. An answer that
    /// didn't could say "no" under a headline that says rain starts in half an hour.
    private static func soon(_ report: WeatherReport, _ now: Date) -> Soon? {
        // A 15-minute forecast that starts later says nothing about now.
        guard let first = Nowcast.quarters(report.minutely, now: now).first, first.time <= now.addingTimeInterval(16 * 60) else { return nil }
        if Nowcast.isWet(first) { return Nowcast.rainEnd(report.minutely, now: now).map(Soon.stops) ?? .lasts }
        if let start = Nowcast.rainStart(report.minutely, now: now) { return .starts(start) }
        // Dry as far as it goes, the same stretch `RainTiming` leaves to it. It waited for 2 hours of quarters, which
        // the 8 Skyline asks for never are, so this never ran.
        return RainTiming.nowcastCoveredUntil(report.minutely, now: now).map { .dry(until: $0) }
    }

    /// "90 minutes": how far the 15-minute forecast reaches, for a sentence that leans on it.
    var nowcastWindow: String { RainTiming.nowcastWindow(snapshot.report.minutely, now: now) }

    private static func settled(_ report: WeatherReport, _ soon: Soon?, _ now: Date) -> [HourlyForecast] {
        let current = report.current, isWetNow = current.condition.isPrecipitation
        let quarters = Nowcast.quarters(report.minutely, now: now)
        return report.hourly.map { hour in
            var hour = hour
            let began = hour.time.addingTimeInterval(-3600)
            // A column is named for the hour that ends at it, so the last one to pass stands for now.
            if hour.time <= now, hour.time > now.addingTimeInterval(-3600) {
                hour.temperature = current.temperature; hour.apparentTemperature = current.apparentTemperature
                hour.humidity = current.humidity ?? hour.humidity; hour.dewPoint = current.dewPoint ?? hour.dewPoint
                hour.windSpeed = current.windSpeed ?? hour.windSpeed; hour.windGust = current.windGust ?? hour.windGust; hour.windDirection = current.windDirection ?? hour.windDirection
                hour.visibility = current.visibility ?? hour.visibility; hour.uvIndex = current.uvIndex ?? hour.uvIndex
                hour.weatherCode = current.weatherCode; hour.isDay = current.isDay
                hour.precipitationProbability = isWetNow ? 100 : nil
                // What's left of the hour under way is next to nothing. An amount the forecast never had stays unknown.
                hour.precipitation = hour.precipitation.map { _ in 0 }; hour.snowfall = hour.snowfall.map { _ in 0 }
                return hour
            }
            // It's falling, so the chance for the hour under way is settled.
            if isWetNow, hour.time > now, began <= now, RainTiming.isWet(hour) { hour.precipitationProbability = 100 }
            guard let soon, hour.time > now, began < now.addingTimeInterval(2 * 3600) else { return hour }
            // A dry 15-minute forecast settles the hours it covers to their end. One that runs past its last quarter
            // keeps its hourly chance.
            if case .dry(let until) = soon, hour.time > until { return hour }
            let falls = quarters.filter { $0.time > began && $0.time <= hour.time }
            let isWet = switch soon {
            case .dry: false
            case .lasts: true
            case .stops(let end): began < end || falls.contains(where: Nowcast.isWet)
            case .starts(let start): hour.time > start && (falls.isEmpty || falls.contains(where: Nowcast.isWet))
            }
            if isWet {
                hour.precipitationProbability = 100
                hour.precipitation = max(hour.precipitation ?? 0, falls.map(\.precipitation).reduce(0, +))
                if !hour.condition.isPrecipitation { hour.weatherCode = hour.temperature <= 0 ? 71 : 61 }
            } else if RainTiming.isWet(hour) {
                hour.precipitationProbability = nil; hour.precipitation = 0; hour.snowfall = 0
                if hour.condition.isPrecipitation { hour.weatherCode = 3 }
            }
            return hour
        }
    }

    /// The hourly forecast's own chance, for a question that asks for the number.
    func chance(_ from: Date, _ end: Date) -> Int? {
        let first = max(from, now)
        let hours = snapshot.report.hourly.filter { $0.time >= first && $0.time < max(end, first.addingTimeInterval(3600)) }
        return hours.compactMap(\.precipitationProbability).max().map { Int($0.rounded()) }
    }

    // MARK: Hours and spells

    /// Hours from the one under way up to, not including, `end`.
    func hours(_ from: Date, _ end: Date) -> [HourlyForecast] {
        let first = max(from, now.addingTimeInterval(-3599))
        return report.hourly.filter { $0.time >= first && $0.time < end }.sorted { $0.time < $1.time }
    }

    func dailies(_ from: Date, _ end: Date) -> [DailyForecast] {
        let first = max(calendar.startOfDay(for: from), today)
        return report.daily.filter { $0.date >= first && $0.date < end }.sorted { $0.date < $1.date }
    }

    static func isWet(_ hour: HourlyForecast) -> Bool {
        RainTiming.isWet(hour) || (hour.precipitation ?? 0) >= ForecastRainRules.amountMillimetres
    }

    private static let heavyCodes: Set<Int> = [65, 67, 75, 82, 86]
    /// Freezing drizzle and freezing rain. Sleet comes with the same codes.
    private static let icyCodes: Set<Int> = [56, 57, 66, 67]
    static func isHeavy(_ hour: HourlyForecast) -> Bool {
        heavyCodes.contains(hour.weatherCode) || (hour.precipitation ?? 0) >= 4 || (hour.snowfall ?? 0) >= 2.5
    }

    static func spells(_ hours: [HourlyForecast]) -> [WetSpell] {
        var runs: [[HourlyForecast]] = []
        var dry = dryHoursToEnd
        for hour in hours {
            guard isWet(hour) else { dry += 1; continue }
            let joins = dry < dryHoursToEnd && runs.last?.last.map { hour.time.timeIntervalSince($0.time) <= 3 * 3600 } == true
            if joins { runs[runs.count - 1].append(hour) } else { runs.append([hour]) }
            dry = 0
        }
        return runs.compactMap(spell)
    }

    private static func spell(_ wet: [HourlyForecast]) -> WetSpell? {
        guard let first = wet.first, let last = wet.last else { return nil }
        let codes = Set(wet.map(\.weatherCode))
        let sky = Set(wet.map(\.condition.category))
        let ice = !codes.isDisjoint(with: icyCodes)
        let snow = sky.contains(.snow) || wet.contains { ($0.snowfall ?? 0) >= 0.1 }
        let rain = sky.contains(.rain) || sky.contains(.drizzle) || sky.contains(.thunderstorm) || wet.contains(where: \.condition.isSleet)
        let kind: WetSpell.Kind
        if ice { kind = .ice } else if snow { kind = rain ? .mix : .snow } else if sky.contains(.thunderstorm) { kind = .storms }
        else if !codes.isDisjoint(with: [61, 63, 65]) { kind = .rain }
        else if !codes.isDisjoint(with: [80, 81, 82]) { kind = .showers }
        else if sky.contains(.drizzle) { kind = .drizzle } else { kind = .rain }
        let heavy = wet.filter(isHeavy)
        return WetSpell(kind: kind, start: first.time, end: last.time,
                        chance: Int((wet.compactMap(\.precipitationProbability).max() ?? 0).rounded()),
                        rainMM: wet.compactMap(\.precipitation).reduce(0, +), snowCM: wet.compactMap(\.snowfall).reduce(0, +),
                        heavyStart: heavy.first?.time, heavyEnd: heavy.last?.time,
                        isSized: wet.allSatisfy { kind == .snow || $0.condition.category == .snow ? $0.snowfall != nil : $0.precipitation != nil }, hasSnow: snow)
    }

    /// The day card can show a higher chance than any one hour (60% over hours of 40%), or a slightly different
    /// total. When a spell is that day's only one it takes the card's numbers, so an answer matches what is on
    /// screen. Today is left alone: its numbers may be for rain that already fell.
    func spells(_ from: Date, _ end: Date) -> [WetSpell] {
        let found = Self.spells(hours(from, end))
        let told = found.map { spell in
            var spell = spell
            for day in dailies(spell.start, spell.end.addingTimeInterval(1)) where offset(day.date) > 0 {
                guard let next = calendar.date(byAdding: .day, value: 1, to: day.date) else { continue }
                let sameDay = found.filter { $0.start < next && $0.end >= day.date }
                guard sameDay.count == 1 else { continue }
                spell.chance = max(spell.chance, Int((day.precipitationProbability ?? 0).rounded()))
                if from <= day.date, end > spell.end, spell.start >= day.date, spell.end < next {
                    if let rain = day.precipitationSum, rain > 0 { spell.rainMM = rain; spell.isSized = spell.isSized || spell.kind != .snow }
                    if let snow = day.snowfallSum, snow > 0, spell.isFrozen { spell.snowCM = snow; spell.isSized = true; spell.hasSnow = spell.hasSnow || day.hasSnow }
                }
            }
            return spell
        }
        let unhoured = bareDays.filter { $0.date >= calendar.startOfDay(for: from) && $0.date < end }.compactMap(daySpell)
        return unhoured.isEmpty ? told : (told + unhoured).sorted { $0.start < $1.start }
    }

    /// Every spell from now to the end of the hourly forecast.
    var spellsAhead: [WetSpell] { spells(now, .distantFuture) }

    /// The whole spell a clipped one belongs to, so "rain Thursday" can say it began the day before.
    func whole(_ part: WetSpell) -> WetSpell {
        spellsAhead.first { $0.start <= part.start && $0.end >= part.end } ?? part
    }

    /// "about 1.35 inches", "about 1 inch" (of snow, for snow). Nil when there is nothing measurable.
    func amount(_ spell: WetSpell) -> String? {
        if spell.snowCM >= 0.5 { return "about \(snow(spell.snowCM))" }
        guard !spell.isFrozen || spell.kind == .ice, isMeasurable(spell.rainMM) else { return nil }
        return "about \(rain(spell.rainMM))"
    }

    /// Falling now. The hour under way is named for its end, so at 10:10 it is the 11 o'clock one.
    func isUnderway(_ spell: WetSpell) -> Bool {
        report.current.condition.isPrecipitation && spell.start <= now.addingTimeInterval(3600) && spell.end > now.addingTimeInterval(-3600)
    }

    /// Falling now, with nothing in the next hour's forecast.
    func isEnding(_ spell: WetSpell) -> Bool { isUnderway(spell) && spell.end <= now }

    /// "It's raining".
    func fallingNow(_ spell: WetSpell) -> String {
        switch spell.kind {
        case .snow: "It's snowing"
        case .storms: "It's storming"
        case .drizzle: "It's drizzling"
        case .mix: "Rain and snow are falling"
        case .ice: report.current.condition.category == .snow ? "It's snowing" : "It's icy rain"
        case .rain, .showers: "It's raining"
        }
    }

    /// "in about 20 minutes".
    func minutes(to date: Date) -> String { "in about \(Nowcast.minutes(until: date, now: now)) minutes" }

    /// What the next minutes hold for a spell, when the 15-minute forecast can say.
    private func soonest(_ spell: WetSpell) -> String? {
        switch soon {
        case .stops(let end)? where isUnderway(spell): return "\(fallingNow(spell)) now, and it should stop \(minutes(to: end))"
        case .starts(let start)? where !isUnderway(spell) && start <= spell.start && start > spell.start.addingTimeInterval(-4501):
            return "\(spell.noun.prefix(1).uppercased() + spell.noun.dropFirst()) should start \(minutes(to: start))\(spell.end > spell.start ? " and last until \(at(spell.end))" : "")"
        default: return isEnding(spell) ? "\(fallingNow(spell)) now, but it should end soon" : nil
        }
    }

    /// "from 4 PM tomorrow to 2 PM Thursday", "around 3 PM today", "until 2 PM today", "Monday".
    func when(_ spell: WetSpell) -> String {
        // From the day's first hour to its last, however many hours the day has.
        let first = offset(spell.start)
        if offset(spell.end) == first, spell.start.timeIntervalSince(start(ofDay: first)) < 3600, start(ofDay: first + 1).timeIntervalSince(spell.end) <= 3600 {
            return "all day \(day(spell.start))"
        }
        if spell.isWholeDay { return day(spell.start) }
        if isEnding(spell) { return "for a little longer" }
        if spell.isOngoing || isUnderway(spell) { return "until \(at(spell.end))" }
        return spell.start == spell.end ? "around \(at(spell.start))" : "from \(range(spell.start, spell.end))"
    }

    /// "Rain is likely from 4 PM tomorrow to 2 PM Thursday (70%)". The words follow the chance.
    func says(_ spell: WetSpell, chance: Int? = nil) -> String {
        let chance = chance ?? spell.chance
        let noun = spell.noun.prefix(1).uppercased() + spell.noun.dropFirst()
        let be = spell.isPlural ? "are" : "is"
        if let line = soonest(spell) { return line }
        if chance >= 90 { return "\(noun) \(be) expected \(when(spell))" }
        if chance >= Self.likely { return "\(noun) \(be) likely \(when(spell)) (\(chance)%)" }
        return "There's \(percent(chance)) chance of \(spell.noun) \(when(spell))"
    }

    /// The heaviest hours: "from 5 to 11 AM Thursday". Nil when the whole spell is much the same.
    func heaviest(_ spell: WetSpell) -> String? {
        guard let from = spell.heavyStart, let to = spell.heavyEnd, from > spell.start || to < spell.end else { return nil }
        return from == to ? "around \(at(from))" : "from \(range(from, to))"
    }

    /// The forecaster's own words, when the numbers leave out the amount: "New rainfall amounts between 1 and 2 inches possible".
    func toldAmount(_ spell: WetSpell) -> String? {
        for card in dailies(calendar.startOfDay(for: spell.start), spell.end.addingTimeInterval(1)) {
            guard let text = card.summary, let hit = text.range(of: #"\b\w+ (\w+ )*(rainfall|precipitation|snow|ice|sleet) (amounts?|accumulation)\b([^.]|\.\d)*"#, options: .regularExpression) else { continue }
            // A day card carries the daytime text, or tonight's once the day is done.
            let when = offset(card.date) == 0 && hour(now) >= 18 ? "forecast for tonight" : "daytime forecast for \(day(card.date))"
            return "The \(when) says “\(text[hit])”"
        }
        return nil
    }

    // MARK: Wind

    struct Wind { var steady: Double; var gust: Double; var gustAt: Date? }

    func wind(_ from: Date, _ end: Date) -> Wind? {
        let span = hours(from, end)
        let days = span.isEmpty ? dailies(from, end) : []
        guard let steady = (span.compactMap(\.windSpeed) + days.compactMap(\.windSpeedMax)).max() else { return nil }
        let peak = span.filter { $0.windGust != nil }.max { ($0.windGust ?? 0) < ($1.windGust ?? 0) }
        return Wind(steady: steady, gust: max(steady, peak?.windGust ?? days.compactMap(\.windGustMax).max() ?? steady), gustAt: peak?.time)
    }

    /// The stretches when gusts top `kmh`, or the steady wind does. A lull of an hour or two doesn't end one.
    func windySpells(_ from: Date, _ end: Date, over kmh: Double, isSteady: Bool = false) -> [(from: Date, to: Date, gust: Double)] {
        var found: [(from: Date, to: Date, gust: Double)] = []
        for hour in hours(from, end) {
            let gust = max(hour.windGust ?? 0, hour.windSpeed ?? 0)
            guard isSteady ? (hour.windSpeed ?? 0) >= kmh : gust >= kmh else { continue }
            if let last = found.last, hour.time.timeIntervalSince(last.to) <= 3 * 3600 { found[found.count - 1] = (last.from, hour.time, max(last.gust, gust)) } else { found.append((hour.time, hour.time, gust)) }
        }
        return found
    }

    /// The windiest of them.
    func gusty(_ from: Date, _ end: Date, over kmh: Double) -> (Date, Date)? {
        windySpells(from, end, over: kmh).max { $0.gust < $1.gust }.map { ($0.from, $0.to) }
    }

    /// "gusts up to 48 mph", or the steady wind when the forecast has no stronger gusts.
    func windWords(_ wind: Wind) -> String {
        wind.gust > wind.steady + 5 ? "gusts up to \(speed(wind.gust))" : "wind up to \(speed(wind.steady))"
    }

    // MARK: Sky and days

    /// "sunny", "partly cloudy", "clear" at night. Rain and snow are said separately.
    func sky(_ hours: [HourlyForecast], fallback: WeatherCondition? = nil) -> String {
        let daylight = hours.filter(\.isDay)
        let pool = (daylight.isEmpty ? hours : daylight).filter { !$0.condition.isPrecipitation }
        var counts: [String: Int] = [:]
        for hour in pool { counts[Self.skyWord(hour.condition, isDay: hour.isDay), default: 0] += 1 }
        // Ties go to the cloudier word, so the answer never promises more sun than the forecast has.
        let order = ["foggy", "cloudy", "partly cloudy", "mostly sunny", "mostly clear", "sunny", "clear"]
        if let word = counts.max(by: { a, b in
            a.value != b.value ? a.value < b.value : (order.firstIndex(of: a.key) ?? 9) > (order.firstIndex(of: b.key) ?? 9)
        })?.key { return word }
        guard let fallback, !fallback.isPrecipitation else { return "cloudy" }
        return Self.skyWord(fallback, isDay: true)
    }

    static func skyWord(_ condition: WeatherCondition, isDay: Bool) -> String {
        switch condition.wmoCode {
        case 0: isDay ? "sunny" : "clear"
        case 1: isDay ? "mostly sunny" : "mostly clear"
        case 2: "partly cloudy"
        case 45, 48: "foggy"
        default: "cloudy"
        }
    }

    /// "Light rain", "thunderstorms": what is falling, to follow "with".
    static func fallingWord(_ condition: WeatherCondition) -> String {
        condition.category == .thunderstorm ? "thunderstorms" : condition.description.lowercased()
    }

    /// Everything worth saying about a stretch of time, from the hours or, past the hourly forecast, the day.
    struct Story {
        var spells: [WetSpell]
        var sky: String
        var wind: Wind?
        var high: Double?
        var low: Double?
        var chance: Int
        var hours: [HourlyForecast]

        var wet: [WetSpell] { spells.filter { $0.chance >= ForecastVoice.possible } }
        var isDry: Bool { wet.isEmpty && chance < ForecastVoice.possible }
        /// 35 mph gusts, or a steady 22.
        var isWindy: Bool { (wind?.gust ?? 0) >= 56 || (wind?.steady ?? 0) >= 35 }
        var isDamagingWind: Bool { (wind?.gust ?? 0) >= 72 }
        /// Half an inch of rain, two inches of snow, thunder, or gusts near 45 mph with rain.
        var isStormy: Bool {
            spells.contains { $0.isLikely && ($0.rainMM >= 12 || $0.snowCM >= 5 || $0.kind == .storms || $0.kind == .ice || (!$0.isSized && $0.heavyStart != nil)) }
                || (isDamagingWind && spells.contains(where: \.isLikely))
        }
    }

    func story(_ from: Date, _ end: Date) -> Story {
        let span = hours(from, end)
        let days = dailies(from, end)
        // A chance with no rainy hour behind it still counts ("30% chance", every hour dry).
        let hourly = span.compactMap(\.precipitationProbability).max()
        let wholeDays = days.filter { $0.date >= from.addingTimeInterval(-60) || calendar.isDate($0.date, inSameDayAs: now) }
        let covers = end.timeIntervalSince(max(from, now)) >= 12 * 3600
        let daily = covers || span.isEmpty ? wholeDays.compactMap(\.precipitationProbability).max() : nil
        let spells = span.isEmpty ? days.compactMap(daySpell) : spells(from, end)
        // The day card's high and low are the numbers on screen; use them whenever a whole day is asked about.
        let onScreen = days.count == 1 && (span.isEmpty || covers) ? days.first : nil
        return Story(spells: spells, sky: sky(span, fallback: days.first?.condition), wind: wind(from, end),
                     high: onScreen?.high ?? span.map(\.temperature).max() ?? days.map(\.high).max(),
                     low: onScreen?.low ?? span.map(\.temperature).min() ?? days.map(\.low).min(),
                     chance: Int((max(hourly ?? 0, spells.isEmpty && span.isEmpty ? daily ?? 0 : hourly ?? daily ?? 0)).rounded()), hours: span)
    }

    /// A day past the hourly forecast, as one spell across the day.
    private func daySpell(_ day: DailyForecast) -> WetSpell? {
        let chance = Int((day.precipitationProbability ?? 0).rounded())
        guard day.condition.isPrecipitation || chance >= Self.possible else { return nil }
        let hasSnow = day.hasSnow || day.condition.category == .snow || day.winter.map { $0.kind == .snow || $0.kind == .rainSnow || $0.includesSnow } ?? false
        let kind: WetSpell.Kind = switch day.winter?.kind {
        case .freezingRain?, .sleet?: .ice
        case .rainSnow?: .mix
        case .snow?: .snow
        case nil:
            switch day.condition.category {
            case _ where Self.icyCodes.contains(day.weatherCode): .ice
            case .snow: day.condition.isSleet ? .mix : .snow
            case _ where hasSnow: .mix
            case .thunderstorm: .storms
            case .drizzle: .drizzle
            default: .rain
            }
        }
        return WetSpell(kind: kind, start: day.date, end: end(of: day).addingTimeInterval(-3600), chance: chance, rainMM: day.precipitationSum ?? 0,
                        snowCM: day.snowfallSum ?? 0, heavyStart: nil, heavyEnd: nil, isWholeDay: true,
                        isSized: hasSnow ? day.snowfallSum != nil : day.precipitationSum != nil, hasSnow: hasSnow)
    }
}
