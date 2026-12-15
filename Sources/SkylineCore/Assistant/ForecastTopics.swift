import Foundation

// Sky, wind, snow, humidity, daylight, and UV answers. Each one reads fields the blend already
// stores (weather codes, wind, snowfall, dew point, sunrise, UV) and returns the sentence the
// model is allowed to phrase. No new network calls.

extension ForecastGrounding {
    static func sky(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        let focus = arguments.focus.isEmpty ? "sunny" : arguments.focus
        let text = arguments.dayCount > 1
            ? skyTiming(arguments, snapshot, focus: focus)
            : skyDescribe(arguments, snapshot)
        return pack(ForecastToolName.sky.rawValue, lead(snapshot) + [text], canAnswer: true)
    }

    static func wind(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        let text = arguments.focus == "when" || arguments.dayCount > 1
            ? windWhen(arguments, snapshot)
            : windWindow(arguments, snapshot)
        return pack(ForecastToolName.wind.rawValue, lead(snapshot) + [text], canAnswer: true)
    }

    static func snowIce(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        let hours = topicHours(arguments, snapshot)
        let focus = arguments.focus.isEmpty ? "snow" : arguments.focus
        var parts: [String] = []
        if focus != "ice" { parts.append(snowSentence(hours, snapshot)) }
        if focus != "snow" { parts.append(iceSentence(hours, snapshot)) }
        let text = parts.isEmpty ? "No snow or ice shows up in this forecast." : parts.joined(separator: " ")
        return pack(ForecastToolName.snowIce.rawValue, lead(snapshot) + [text], canAnswer: true)
    }

    static func humidity(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        let text = humiditySentence(arguments, snapshot)
        return pack(ForecastToolName.humidity.rawValue, lead(snapshot) + [text], canAnswer: true)
    }

    static func daylight(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        let text = daylightSentence(arguments, snapshot)
        return pack(ForecastToolName.daylight.rawValue, lead(snapshot) + [text], canAnswer: true)
    }

    static func uv(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> GroundingResult {
        let text = uvSentence(arguments, snapshot)
        return pack(ForecastToolName.uv.rawValue, lead(snapshot) + [text], canAnswer: true)
    }

    // MARK: Sky

    /// A sunny hour is daytime clear or mostly clear. "Clears up" also accepts partly cloudy and a clear night.
    private enum SkyTarget {
        case sunny
        case clearing
        case cloudy
    }

    private static func skyTarget(_ focus: String) -> SkyTarget {
        switch focus {
        case "clear": .clearing
        case "cloudy": .cloudy
        default: .sunny
        }
    }

    private static func skyTiming(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot,
                                  focus: String) -> String {
        let target = skyTarget(focus)
        let hours = topicHours(arguments, snapshot)
        let usable = hours.filter { $0.time >= hourStart(snapshot.now, snapshot.report.timeZone) || arguments.dayOffset > 0 }
        if let match = usable.first(where: { skyMatches($0, target: target) }) {
            if let first = usable.first, skyMatches(first, target: target) {
                return alreadySentence(usable, match: match, target: target, snapshot: snapshot)
            }
            let lead = usable.prefix { !skyMatches($0, target: target) }
            let cover = lead.contains { calendar(snapshot.report.timeZone).isDate($0.time, equalTo: snapshot.now, toGranularity: .hour) }
                ? snapshot.report.current.cloudCover : nil
            let word = dominantWord(Array(lead), cloudCover: cover)
            let arrival = arrivalWord(match)
            return "\(word) through \(throughPhrase(match.time, snapshot: snapshot)); \(arrival) \(whenPhrase(match.time, snapshot: snapshot))."
        }
        if let later = dailySkyMatch(afterHourly: usable, target: target, snapshot: snapshot) {
            return later
        }
        switch target {
        case .sunny: return "No sunny period shows up in this forecast."
        case .clearing: return "No clear period shows up in this forecast."
        case .cloudy: return "No cloudy stretch shows up in this forecast."
        }
    }

    private static func alreadySentence(_ hours: [HourlyForecast], match: HourlyForecast, target: SkyTarget,
                                        snapshot: ForecastGroundingSnapshot) -> String {
        let run = Array(hours.prefix { skyMatches($0, target: target) })
        guard let last = run.last else { return arrivalWord(match).capitalized + " now." }
        let word = arrivalWord(last)
        if run.count == hours.count {
            return "It's \(word) through the rest of this forecast."
        }
        return "It's \(word) through \(whenPhrase(last.time, snapshot: snapshot))."
    }

    private static func skyDescribe(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> String {
        let hours = topicHours(arguments, snapshot)
        let label = describeLabel(arguments, snapshot)
        let daytime = daytimeHours(hours)
        let sample = (label == "Tonight" || daytime.isEmpty) ? hours : daytime
        if sample.isEmpty {
            return dailyDescribe(arguments, snapshot, label: label)
        }
        if sample.count >= 4 {
            let mid = sample.count / 2
            let first = dominantWord(Array(sample.prefix(mid)), cloudCover: nil)
            let second = dominantWord(Array(sample.suffix(sample.count - mid)), cloudCover: nil)
            if normalizedSky(first) != normalizedSky(second), let pivot = sample.dropFirst(mid).first {
                let later = dayPartName(pivot.time, snapshot: snapshot)
                if normalizedSky(second) == "clear" {
                    return "\(label) starts \(lowered(first)); clear in the \(later)."
                }
                return "\(label) starts \(lowered(first)); \(lowered(second)) later."
            }
        }
        let word = dominantWord(sample, cloudCover: nil)
        if normalizedSky(word) == "wet" {
            return "\(label) looks like \(lowered(word))."
        }
        return "\(label) looks \(lowered(word))."
    }

    private static func dailyDescribe(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot,
                                      label: String) -> String {
        let days = resolveDays(ForecastToolArguments(dayOffset: arguments.dayOffset, dayCount: 1), snapshot)
        guard let day = days.first else { return "Sky conditions aren't in this forecast." }
        return "\(label) looks \(lowered(word(forDailyCode: day.weatherCode)))."
    }

    private static func dailySkyMatch(afterHourly hours: [HourlyForecast], target: SkyTarget,
                                      snapshot: ForecastGroundingSnapshot) -> String? {
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        let covered = Set(hours.filter(\.isDay).map { cal.startOfDay(for: $0.time) })
        let start = hourStart(snapshot.now, tz)
        for day in snapshot.report.daily where day.date >= cal.startOfDay(for: start) {
            if covered.contains(cal.startOfDay(for: day.date)) { continue }
            guard dailyMatches(day.weatherCode, target: target) else { continue }
            let arrival = dailyMatches(day.weatherCode, target: .sunny) ? (day.weatherCode == 1 ? "mostly clear" : "clear") : "partly cloudy"
            let spokenArrival = target == .cloudy ? "cloudy" : arrival
            let when = dayName(day.date, snapshot: snapshot)
            guard !hours.isEmpty else { return "\(spokenArrival.capitalized) \(when)." }
            let word = dominantWord(hours, cloudCover: snapshot.report.current.cloudCover)
            return "\(word) through \(throughDay(day.date, snapshot: snapshot)); \(spokenArrival) \(when)."
        }
        return nil
    }

    private enum SkyBand { case sunny, clearNight, partly, cloudy, wet }

    private static func skyBand(_ hour: HourlyForecast) -> SkyBand {
        if hour.condition.isPrecipitation { return .wet }
        switch hour.weatherCode {
        case 0, 1: return hour.isDay ? .sunny : .clearNight
        case 2: return .partly
        case 45, 48: return .cloudy
        default: return .cloudy
        }
    }

    private static func skyMatches(_ hour: HourlyForecast, target: SkyTarget) -> Bool {
        let band = skyBand(hour)
        switch target {
        case .sunny:
            return band == .sunny
        case .clearing:
            // A clear hour in the middle of the night, with cloud on either side, is not "clearing up".
            return band == .sunny || (band == .partly && hour.isDay)
        case .cloudy:
            return band == .cloudy || band == .wet
        }
    }

    private static func dailyMatches(_ code: Int, target: SkyTarget) -> Bool {
        switch target {
        case .sunny: return code == 0 || code == 1
        case .clearing: return code == 0 || code == 1 || code == 2
        case .cloudy: return code == 3 || code == 45 || code == 48 || WeatherCondition(wmoCode: code).isPrecipitation
        }
    }

    private static func skyRank(_ hour: HourlyForecast) -> Int {
        switch skyBand(hour) {
        case .wet: 4
        case .cloudy: 3
        case .partly: 2
        case .sunny, .clearNight: 1
        }
    }

    private static func dominantWord(_ hours: [HourlyForecast], cloudCover: Double?) -> String {
        guard !hours.isEmpty else { return "Cloudy" }
        var counts: [SkyBand: Int] = [:]
        for hour in hours { counts[skyBand(hour), default: 0] += 1 }
        let winner = counts.max { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return skyRank(hours.first { skyBand($0) == lhs.key } ?? hours[0]) < skyRank(hours.first { skyBand($0) == rhs.key } ?? hours[0])
        }?.key ?? .cloudy
        switch winner {
        case .wet:
            let names = hours.filter { skyBand($0) == .wet }.map { $0.condition.description }
            return mostCommon(names) ?? "Rain"
        case .partly:
            return "Partly cloudy"
        case .sunny, .clearNight:
            return "Clear"
        case .cloudy:
            let fog = hours.filter { $0.weatherCode == 45 || $0.weatherCode == 48 }.count
            let overcast = hours.filter { $0.weatherCode == 3 || skyBand($0) == .cloudy }.count
            if fog > overcast - fog { return "Fog" }
            if let cloudCover, (50..<90).contains(cloudCover) { return "Mostly cloudy" }
            return "Cloudy"
        }
    }

    private static func word(forDailyCode code: Int) -> String {
        switch code {
        case 0, 1: return "clear"
        case 2: return "partly cloudy"
        case 45, 48: return "foggy"
        case 3: return "cloudy"
        default:
            let condition = WeatherCondition(wmoCode: code)
            return condition.isPrecipitation ? condition.description : "cloudy"
        }
    }

    private static func arrivalWord(_ hour: HourlyForecast) -> String {
        switch hour.weatherCode {
        case 0: "clear"
        case 1: "mostly clear"
        case 2: "partly cloudy"
        default: hour.condition.isPrecipitation ? lowered(hour.condition.description) : "clear"
        }
    }

    private static func normalizedSky(_ word: String) -> String {
        let lower = word.lowercased()
        if lower.contains("clear") { return "clear" }
        if lower.contains("partly") { return "partly" }
        if lower.contains("fog") { return "fog" }
        if lower.contains("rain") || lower.contains("snow") || lower.contains("drizzle") || lower.contains("thunder") || lower.contains("shower") {
            return "wet"
        }
        return "cloudy"
    }

    // MARK: Wind

    private static func windWindow(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> String {
        let hours = topicHours(arguments, snapshot)
        let speeds = hours.compactMap(\.windSpeed)
        guard let low = speeds.min(), let high = speeds.max() else { return "Wind isn't in this forecast." }
        let label = windLabel(arguments, hours: hours, snapshot: snapshot)
        var line = "Wind \(label) is \(speedRange(low, high, snapshot))."
        if let gust = hours.compactMap(\.windGust).max(), gust > high + 0.5 {
            line += " Gusts \(snapshot.units.speedString(gust))."
        }
        return line
    }

    private static func windWhen(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> String {
        let hours = topicHours(arguments, snapshot).filter {
            $0.time >= hourStart(snapshot.now, snapshot.report.timeZone) || arguments.dayOffset > 0
        }
        let threshold = ForecastJacketRules.strongWindKmh
        let windy = hours.filter { ($0.windSpeed ?? 0) >= threshold }
        let limit = snapshot.units.speedString(threshold)
        guard let first = windy.first, let last = windy.last, let peak = windy.compactMap(\.windSpeed).max() else {
            return "No wind at or above \(limit) shows up in this forecast."
        }
        let peakText = snapshot.units.speedString(peak)
        if calendar(snapshot.report.timeZone).isDate(first.time, equalTo: last.time, toGranularity: .hour) {
            return "Wind reaches \(peakText) \(whenPhrase(first.time, snapshot: snapshot))."
        }
        return "Wind reaches \(peakText) from \(whenPhrase(first.time, snapshot: snapshot)) to \(whenPhrase(last.time, snapshot: snapshot))."
    }

    private static func windLabel(_ arguments: ForecastToolArguments, hours: [HourlyForecast],
                                  snapshot: ForecastGroundingSnapshot) -> String {
        if arguments.hours >= 24, let first = hours.first {
            return dayName(first.time, snapshot: snapshot)
        }
        guard let first = hours.first, let last = hours.last else { return "then" }
        let end = last.time.addingTimeInterval(3600)
        return spanLabel(start: first.time, end: end, snapshot: snapshot)
    }

    private static func speedRange(_ low: Double, _ high: Double, _ snapshot: ForecastGroundingSnapshot) -> String {
        let units = snapshot.units
        let lo = Int(units.speed(low).rounded())
        let hi = Int(units.speed(high).rounded())
        if lo == hi { return "\(lo) \(units.speedUnit)" }
        return "\(lo) to \(hi) \(units.speedUnit)"
    }

    // MARK: Snow and ice

    private static func snowSentence(_ hours: [HourlyForecast], _ snapshot: ForecastGroundingSnapshot) -> String {
        let snows = hours.filter { $0.condition.category == .snow || ($0.snowfall ?? 0) >= 0.1 }
        guard !snows.isEmpty else { return "No snow shows up in this forecast." }
        let amount = snows.reduce(0.0) { $0 + ($1.snowfall ?? 0) }
        let timing = fromTo(snows, snapshot)
        if amount >= 0.1 { return "Snow \(timing), about \(snapshot.units.snowString(amount))." }
        return "Snow \(timing)."
    }

    private static func iceSentence(_ hours: [HourlyForecast], _ snapshot: ForecastGroundingSnapshot) -> String {
        let ice = hours.filter { [56, 57, 66, 67].contains($0.weatherCode) }
        guard !ice.isEmpty else { return "No ice shows up in this forecast." }
        let name = mostCommon(ice.map { $0.condition.description }) ?? "Freezing rain"
        return "\(name) \(fromTo(ice, snapshot))."
    }

    private static func fromTo(_ hours: [HourlyForecast], _ snapshot: ForecastGroundingSnapshot) -> String {
        guard let first = hours.first, let last = hours.last else { return "in this forecast" }
        let start = clockStamp(first.time, snapshot)
        if calendar(snapshot.report.timeZone).isDate(first.time, equalTo: last.time, toGranularity: .hour) {
            return "at \(start)"
        }
        return "from \(start) to \(clockStamp(last.time, snapshot))"
    }

    // MARK: Humidity

    private static func humiditySentence(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> String {
        var hours = topicHours(arguments, snapshot)
        if hours.isEmpty, arguments.dayOffset == 0 {
            hours = snapshot.report.hourly.filter {
                calendar(snapshot.report.timeZone).isDate($0.time, equalTo: snapshot.now, toGranularity: .hour)
            }
        }
        let dews = hours.compactMap(\.dewPoint)
        let hums = hours.compactMap(\.humidity)
        if dews.isEmpty && hums.isEmpty {
            return currentHumidity(snapshot) ?? "Humidity isn't in this forecast."
        }
        let label = humidityLabel(arguments, hours: hours, snapshot: snapshot)
        var parts: [String] = []
        if let low = dews.min(), let high = dews.max() {
            let range = temperatureRange(low, high, snapshot)
            let comfort = MenuSummary.comfort(dewPointC: high).map { " (\($0))" } ?? ""
            parts.append("Dew point \(label) is \(range)\(comfort).")
        }
        if let low = hums.min(), let high = hums.max() {
            let lo = Int(low.rounded())
            let hi = Int(high.rounded())
            let range = lo == hi ? "\(lo)" : "\(lo) to \(hi)"
            parts.append("Humidity \(range)%.")
        }
        return parts.joined(separator: " ")
    }

    private static func currentHumidity(_ snapshot: ForecastGroundingSnapshot) -> String? {
        let current = snapshot.report.current
        guard current.dewPoint != nil || current.humidity > 0 else { return nil }
        var parts: [String] = []
        if let dew = current.dewPoint {
            let comfort = MenuSummary.comfort(dewPointC: dew).map { " (\($0))" } ?? ""
            parts.append("Dew point now is \(snapshot.units.temperatureString(dew, withUnit: true))\(comfort).")
        }
        if current.humidity > 0 {
            parts.append("Humidity \(Int(current.humidity.rounded()))%.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func humidityLabel(_ arguments: ForecastToolArguments, hours: [HourlyForecast],
                                      snapshot: ForecastGroundingSnapshot) -> String {
        if arguments.hours >= 24, let first = hours.first { return "on \(dayName(first.time, snapshot: snapshot))" }
        return windLabel(arguments, hours: hours, snapshot: snapshot)
    }

    private static func temperatureRange(_ low: Double, _ high: Double, _ snapshot: ForecastGroundingSnapshot) -> String {
        let a = snapshot.units.temperatureString(low, withUnit: true)
        let b = snapshot.units.temperatureString(high, withUnit: true)
        return a == b ? a : "\(a) to \(b)"
    }

    // MARK: Daylight and UV

    private static func daylightSentence(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> String {
        let focus = arguments.focus.isEmpty ? "both" : arguments.focus
        let tz = snapshot.report.timeZone
        if arguments.dayOffset > 0 || arguments.focus == "day" {
            guard let day = resolveDays(ForecastToolArguments(dayOffset: arguments.dayOffset, dayCount: 1), snapshot).first else {
                return "Sunrise and sunset aren't in this forecast."
            }
            return sunLine(day: day, focus: focus, snapshot: snapshot)
        }
        let rise = nextSun(sunrise: true, after: snapshot.now, snapshot: snapshot)
        let set = nextSun(sunrise: false, after: snapshot.now, snapshot: snapshot)
        func line(_ date: Date, _ title: String) -> String {
            "\(title) is \(ForecastClock.time(date, tz)) \(weekdayName(date, tz))."
        }
        var events: [(Date, String)] = []
        if focus != "sunset", let rise { events.append((rise, line(rise, "Sunrise"))) }
        if focus != "sunrise", let set { events.append((set, line(set, "Sunset"))) }
        if events.isEmpty {
            return focus == "sunrise" ? "Sunrise isn't in this forecast."
                : focus == "sunset" ? "Sunset isn't in this forecast."
                : "Sunrise and sunset aren't in this forecast."
        }
        return events.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ")
    }

    private static func sunLine(day: DailyForecast, focus: String, snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        let name = weekdayName(day.date, tz)
        func one(_ date: Date?, _ title: String, missing: String) -> String {
            guard let date else { return missing }
            return "\(title) is \(ForecastClock.time(date, tz)) \(name)."
        }
        switch focus {
        case "sunrise": return one(day.sunrise, "Sunrise", missing: "Sunrise isn't in this forecast.")
        case "sunset": return one(day.sunset, "Sunset", missing: "Sunset isn't in this forecast.")
        default:
            if day.sunrise == nil && day.sunset == nil { return "Sunrise and sunset aren't in this forecast." }
            var parts: [String] = []
            if let rise = day.sunrise { parts.append("sunrise \(ForecastClock.time(rise, tz))") }
            if let set = day.sunset { parts.append("sunset \(ForecastClock.time(set, tz))") }
            return "\(name): \(parts.joined(separator: ", "))."
        }
    }

    private static func nextSun(sunrise: Bool, after now: Date, snapshot: ForecastGroundingSnapshot) -> Date? {
        snapshot.report.daily
            .compactMap { sunrise ? $0.sunrise : $0.sunset }
            .filter { $0 > now }
            .min()
    }

    private static func uvSentence(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> String {
        let hours = topicHours(arguments, snapshot)
        if let peak = hours.compactMap(\.uvIndex).max() {
            let label = arguments.hours >= 24 ? (hours.first.map { dayName($0.time, snapshot: snapshot) } ?? "then") : "then"
            let name = arguments.hours >= 24 ? label : uvDayName(arguments, snapshot)
            return "UV \(name) peaks at \(Int(peak.rounded())) (\(uvWord(peak)))."
        }
        let days = resolveDays(ForecastToolArguments(dayOffset: arguments.dayOffset, dayCount: max(arguments.dayCount, 1)), snapshot)
        if let day = days.first(where: { $0.uvIndexMax != nil }), let peak = day.uvIndexMax {
            return "UV \(weekdayName(day.date, snapshot.report.timeZone)) peaks at \(Int(peak.rounded())) (\(uvWord(peak)))."
        }
        if let current = snapshot.report.current.uvIndex, arguments.dayOffset == 0, arguments.dayCount <= 1 {
            return "UV now is \(Int(current.rounded())) (\(uvWord(current)))."
        }
        return "UV isn't in this forecast."
    }

    private static func uvDayName(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        guard let day = cal.date(byAdding: .day, value: arguments.dayOffset, to: cal.startOfDay(for: snapshot.now)) else {
            return "then"
        }
        return dayName(day, snapshot: snapshot)
    }

    private static func uvWord(_ value: Double) -> String {
        switch Int(value.rounded()) {
        case ..<3: "low"
        case 3...5: "moderate"
        case 6...7: "high"
        case 8...10: "very high"
        default: "extreme"
        }
    }

    // MARK: Hours and phrases

    static func topicHours(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> [HourlyForecast] {
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        guard let today = cal.date(byAdding: .day, value: 0, to: cal.startOfDay(for: snapshot.now)),
              let day = cal.date(byAdding: .day, value: arguments.dayOffset, to: today) else { return [] }
        let start: Date
        let end: Date
        if arguments.dayCount > 1 {
            start = arguments.dayOffset == 0 ? hourStart(snapshot.now, tz) : day
            guard let stop = cal.date(byAdding: .day, value: arguments.dayOffset + arguments.dayCount, to: today) else { return [] }
            end = stop
        } else if arguments.hours >= 24 {
            start = day
            guard let stop = cal.date(byAdding: .day, value: 1, to: day) else { return [] }
            end = stop
        } else {
            let startHour = min(max(arguments.startHour, 0), 23)
            let count = min(max(arguments.hours, 1), 24)
            guard let windowStart = cal.date(byAdding: .hour, value: startHour, to: day),
                  let windowEnd = cal.date(byAdding: .hour, value: count, to: windowStart) else { return [] }
            start = windowStart
            end = windowEnd
        }
        return snapshot.report.hourly.filter { $0.time >= start && $0.time < end }.sorted { $0.time < $1.time }
    }

    private static func hourStart(_ date: Date, _ timeZone: TimeZone) -> Date {
        let cal = calendar(timeZone)
        return hourStart(date, cal)
    }

    private static func hourStart(_ date: Date, _ cal: Calendar) -> Date {
        let hour = cal.component(.hour, from: date)
        return cal.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date
    }

    private static func daytimeHours(_ hours: [HourlyForecast]) -> [HourlyForecast] {
        let daytime = hours.filter(\.isDay)
        return daytime.isEmpty ? hours : daytime
    }

    private static func describeLabel(_ arguments: ForecastToolArguments, _ snapshot: ForecastGroundingSnapshot) -> String {
        if arguments.dayCount <= 1, arguments.hours <= 8, arguments.startHour >= 17 { return "Tonight" }
        if arguments.dayCount <= 1, arguments.hours <= 8, arguments.dayOffset == 0, (12..<17).contains(arguments.startHour) {
            return "This afternoon"
        }
        if arguments.dayCount <= 1, arguments.hours <= 8, arguments.dayOffset == 0, (5..<12).contains(arguments.startHour) {
            return "This morning"
        }
        if arguments.dayOffset == 0 { return "Today" }
        if arguments.dayOffset == 1 { return "Tomorrow" }
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        guard let day = cal.date(byAdding: .day, value: arguments.dayOffset, to: cal.startOfDay(for: snapshot.now)) else {
            return "That day"
        }
        return weekdayName(day, tz)
    }

    private enum DayPart { case night, morning, afternoon, evening }

    private static func dayPart(hour: Int) -> DayPart {
        switch hour {
        case 5..<12: .morning
        case 12..<17: .afternoon
        case 17..<21: .evening
        default: .night
        }
    }

    private static func dayPartName(_ date: Date, snapshot: ForecastGroundingSnapshot) -> String {
        switch dayPart(hour: calendar(snapshot.report.timeZone).component(.hour, from: date)) {
        case .night: "night"
        case .morning: "morning"
        case .afternoon: "afternoon"
        case .evening: "evening"
        }
    }

    /// The cloudy stretch's end, named as the period before the sky changes.
    private static func throughPhrase(_ match: Date, snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        let hour = cal.component(.hour, from: match)
        switch dayPart(hour: hour) {
        case .morning:
            guard let prev = cal.date(byAdding: .day, value: -1, to: match) else { return "tonight" }
            if isSameDay(prev, snapshot.now, tz) { return "tonight" }
            return "\(weekdayName(prev, tz)) night"
        case .afternoon:
            return partOn("morning", match, snapshot: snapshot)
        case .evening:
            return partOn("afternoon", match, snapshot: snapshot)
        case .night:
            return partOn("evening", match, snapshot: snapshot)
        }
    }

    private static func throughDay(_ matchDay: Date, snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        guard let prev = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: matchDay)) else { return "today" }
        if isSameDay(prev, snapshot.now, tz) {
            return cal.component(.hour, from: snapshot.now) >= 12 ? "tonight" : "today"
        }
        return weekdayName(prev, tz)
    }

    private static func whenPhrase(_ date: Date, snapshot: ForecastGroundingSnapshot) -> String {
        partOn(dayPartName(date, snapshot: snapshot), date, snapshot: snapshot)
    }

    private static func partOn(_ part: String, _ date: Date, snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        if isSameDay(date, snapshot.now, tz) { return "this \(part)" }
        if isTomorrow(date, snapshot.now, tz) { return "tomorrow \(part)" }
        return "\(weekdayName(date, tz)) \(part)"
    }

    private static func dayName(_ date: Date, snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        if isSameDay(date, snapshot.now, tz) { return "today" }
        if isTomorrow(date, snapshot.now, tz) { return "tomorrow" }
        return weekdayName(date, tz)
    }

    private static func spanLabel(start: Date, end: Date, snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        let cal = calendar(tz)
        let last = end.addingTimeInterval(-60)
        let startHour = ForecastClock.hour(start, tz)
        let endHour = ForecastClock.hour(last, tz)
        let startDay = weekdayName(start, tz)
        if cal.isDate(start, inSameDayAs: last) {
            return startHour == endHour ? "\(startDay) \(startHour)" : "\(startDay) \(startHour)–\(endHour)"
        }
        return "\(startDay) \(startHour)–\(weekdayName(last, tz)) \(endHour)"
    }

    private static func clockStamp(_ date: Date, _ snapshot: ForecastGroundingSnapshot) -> String {
        let tz = snapshot.report.timeZone
        return "\(weekdayName(date, tz)) \(ForecastClock.hour(date, tz))"
    }

    static func weekdayName(_ date: Date, _ timeZone: TimeZone) -> String {
        let symbols = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let index = calendar(timeZone).component(.weekday, from: date) - 1
        guard symbols.indices.contains(index) else { return "that day" }
        return symbols[index]
    }

    private static func isSameDay(_ date: Date, _ other: Date, _ timeZone: TimeZone) -> Bool {
        calendar(timeZone).isDate(date, inSameDayAs: other)
    }

    private static func isTomorrow(_ date: Date, _ now: Date, _ timeZone: TimeZone) -> Bool {
        let cal = calendar(timeZone)
        guard let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) else { return false }
        return cal.isDate(date, inSameDayAs: tomorrow)
    }

    private static func lowered(_ word: String) -> String {
        guard let first = word.first else { return word }
        return first.lowercased() + word.dropFirst()
    }

    private static func mostCommon(_ values: [String]) -> String? {
        var counts: [String: Int] = [:]
        for value in values { counts[value, default: 0] += 1 }
        return counts.max { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }?.key
    }
}
