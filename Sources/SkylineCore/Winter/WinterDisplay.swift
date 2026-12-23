import Foundation

/// What kind of wintry day the hour counts supported. Rain with no winning winter type stays nil.
public enum WinterDayKind: String, Codable, Sendable, Equatable {
    case snow
    case rainSnow
    case sleet
    case freezingRain
}

/// Mixed-day kind and ice for one local day. Omitted from the report when nil.
public struct WinterDayDisplay: Codable, Hashable, Sendable, Equatable {
    public var kind: WinterDayKind
    public var iceMm: Double?
    public var wetHours: Int
    /// Sleet that also counted snow, so VoiceOver can say "Snow and Sleet".
    public var includesSnow: Bool
    /// Today's ice is the grid's partial sum (coverage under 20 h). Scoring does not use this.
    public var iceFromNow: Bool

    public init(kind: WinterDayKind, iceMm: Double?, wetHours: Int, includesSnow: Bool, iceFromNow: Bool) {
        self.kind = kind
        self.iceMm = iceMm
        self.wetHours = wetHours
        self.includesSnow = includesSnow
        self.iceFromNow = iceFromNow
    }
}

/// One storm chip, or a stand-alone ice line when `standAloneIce` is set.
public struct WinterStormTotal: Codable, Hashable, Sendable, Equatable {
    public var firstDay: Date
    public var lastDay: Date
    public var days: Int
    public var pointCm: Double
    public var lowCm: Double
    public var highCm: Double
    public var openEnded: Bool
    /// Sum of shown ice in the window. Nil when any day is unknown, or when there is none.
    public var iceMm: Double?
    public var standAloneIce: Bool
    public var iceFromNow: Bool

    public init(firstDay: Date, lastDay: Date, days: Int, pointCm: Double, lowCm: Double, highCm: Double,
                openEnded: Bool, iceMm: Double?, standAloneIce: Bool, iceFromNow: Bool) {
        self.firstDay = firstDay
        self.lastDay = lastDay
        self.days = days
        self.pointCm = pointCm
        self.lowCm = lowCm
        self.highCm = highCm
        self.openEnded = openEnded
        self.iceMm = iceMm
        self.standAloneIce = standAloneIce
        self.iceFromNow = iceFromNow
    }
}

/// Display tuning. These numbers are product choices, not backtest evidence.
public struct WinterDisplayTuning: Sendable, Equatable {
    public var stormMinDays: Int
    public var stormMinTotalCm: Double
    public var stormDayMinCm: Double
    public var rangeMinSpreadIn: Double
    public var rangeMinSpreadShare: Double
    public var iceMinMm: Double
    public var iceStormMinMm: Double
    public var typeMinWetHours: Int
    public var typeMinWetShare: Double
    public var showRange: Bool

    public init(stormMinDays: Int, stormMinTotalCm: Double, stormDayMinCm: Double,
                rangeMinSpreadIn: Double, rangeMinSpreadShare: Double, iceMinMm: Double, iceStormMinMm: Double,
                typeMinWetHours: Int, typeMinWetShare: Double, showRange: Bool) {
        self.stormMinDays = stormMinDays
        self.stormMinTotalCm = stormMinTotalCm
        self.stormDayMinCm = stormDayMinCm
        self.rangeMinSpreadIn = rangeMinSpreadIn
        self.rangeMinSpreadShare = rangeMinSpreadShare
        self.iceMinMm = iceMinMm
        self.iceStormMinMm = iceStormMinMm
        self.typeMinWetHours = typeMinWetHours
        self.typeMinWetShare = typeMinWetShare
        self.showRange = showRange
    }

    public static let `default` = WinterDisplayTuning(
        stormMinDays: WinterConstants.stormMinDays,
        stormMinTotalCm: WinterConstants.stormMinTotalCm,
        stormDayMinCm: WinterConstants.stormDayMinCm,
        rangeMinSpreadIn: WinterConstants.rangeMinSpreadIn,
        rangeMinSpreadShare: WinterConstants.rangeMinSpreadShare,
        iceMinMm: WinterConstants.iceMinMm,
        iceStormMinMm: WinterConstants.iceStormMinMm,
        typeMinWetHours: WinterConstants.typeMinWetHours,
        typeMinWetShare: WinterConstants.typeMinWetShare,
        showRange: true)
}

/// Fresh NWS grid kinds and ice. About 2–3 KB. Raw grid bytes are not kept here.
public struct WinterGridOverlay: Codable, Sendable, Equatable {
    public var key: String
    public var fetchedAt: Date
    /// First hour-ending the `kinds` string describes. Hours before this are uncovered.
    public var firstHourEnding: Date
    /// Display ice by local day, including today's partial sum when the grid covers the day.
    public var iceMmByDay: [String: Double]
    /// 144 hour-ending characters. `?` is uncovered, `n` is a covered none.
    public var kinds: String
    /// Local day whose ice used the display-only relaxation. Nil when today was fully qualified.
    public var iceFromNowDay: String?

    public init(key: String, fetchedAt: Date, firstHourEnding: Date, iceMmByDay: [String: Double],
                kinds: String, iceFromNowDay: String?) {
        self.key = key
        self.fetchedAt = fetchedAt
        self.firstHourEnding = firstHourEnding
        self.iceMmByDay = iceMmByDay
        self.kinds = kinds
        self.iceFromNowDay = iceFromNowDay
    }

    /// Kind for an hour-ending inside the stored window. Nil for `?`, `n`, or an hour outside the window,
    /// so the caller falls through to the next source.
    public func kind(atHourEnding hourEnding: Date) -> PrecipKind? {
        let delta = hourEnding.timeIntervalSince(firstHourEnding)
        guard delta >= -0.5 else { return nil }
        let index = Int((delta / 3600).rounded())
        guard index >= 0, index < kinds.count else { return nil }
        let ch = kinds[kinds.index(kinds.startIndex, offsetBy: index)]
        guard ch != "?", ch != "n" else { return nil }
        return PrecipKind.parse(ch)
    }
}

/// Lock box so the forecast path can read the overlay without awaiting the provider.
public final class WinterOverlayBox: @unchecked Sendable {
    private let lock = NSLock()
    private var overlays: [String: WinterGridOverlay] = [:]

    public func set(_ overlay: WinterGridOverlay) {
        lock.lock()
        overlays[overlay.key] = overlay
        lock.unlock()
    }

    public func get(_ key: String) -> WinterGridOverlay? {
        lock.lock()
        defer { lock.unlock() }
        return overlays[key]
    }

    public func reset() {
        lock.lock()
        overlays = [:]
        lock.unlock()
    }
}

/// Visible storm text and the VoiceOver sentence built from the same days.
public struct WinterSpoken: Equatable, Sendable {
    public var text: String
    public var accessibility: String
}

/// Storm totals, mixed-day kinds, ice captions, and the layout QA overlay.
public enum WinterDisplay {
    /// ASCII hyphen in the core string. Views may show an en dash.
    public static let rangeHyphen = "-"
    public static let rangeEnDash = "–"

    public static func displayText(_ core: String) -> String {
        core.replacingOccurrences(of: rangeHyphen, with: rangeEnDash)
    }

    /// `lo`/`hi` include the mix, so the range contains the shown total even when NBM is missing hours (A1).
    public static func bounds(kuchera: Double?, nbm: Double?, mix: Double) -> (low: Double, high: Double) {
        var values = [mix]
        if let kuchera { values.append(kuchera) }
        if let nbm { values.append(nbm) }
        return (values.min() ?? mix, values.max() ?? mix)
    }

    public static func kindString(_ grid: NWSGridParsed, firstHourEnding: Date, count: Int) -> String {
        String((0..<count).map { i in
            let sample = firstHourEnding.addingTimeInterval(Double(i) * 3600 - 1800)
            if let kind = grid.kindIfCovered(at: sample) { return kind.character }
            return "?"
        })
    }

    // MARK: Hours

    /// Short-forecast phrases, most specific first. Nil means this source didn't speak.
    public static func kind(fromShortForecast text: String) -> PrecipKind? {
        let t = text.lowercased()
        func has(_ phrase: String) -> Bool { t.contains(phrase) }
        if has("freezing rain") || has("freezing drizzle") { return .freezing }
        if has("sleet") || has("ice pellets") { return .sleet }
        if has("wintry mix") || has("rain and snow") || has("snow and rain") || has("rain/snow") { return .mix }
        let rainWord = has("rain")
        if !rainWord && (has("snow") || has("flurries") || has("blizzard")) { return .snow }
        if has("rain") || has("drizzle") || has("showers") { return .rain }
        return nil
    }

    /// One wet hour's type, or nil when the hour is dry or the chain excludes it.
    /// Grid `n` and `?` fall through. Code 66/67 is the blended code and counts as freezing when NWS didn't speak.
    public static func classifyHour(precipMM: Double?, snowCm: Double?, tempC: Double?, weatherCode: Int,
                                   shortForecast: String?, grid: Character?) -> PrecipKind? {
        let precip = precipMM ?? 0
        let snow = snowCm ?? 0
        guard precip > WinterConstants.gatePrecipMm || snow > 0 else { return nil }
        if let grid, grid != "?", grid != "n", let kind = PrecipKind.parse(grid), kind != .none {
            return kind
        }
        if let shortForecast, let kind = kind(fromShortForecast: shortForecast) {
            return kind
        }
        if weatherCode == 56 || weatherCode == 57 || weatherCode == 66 || weatherCode == 67 {
            return .freezing
        }
        let model = WinterTotals.modelKind(precipMM: precipMM, snowCm: snowCm, tempC: tempC)
        if model == .none {
            return snow > 0 ? .snow : nil
        }
        return model
    }

    public struct DayClass: Equatable, Sendable {
        public var kind: WinterDayKind?
        public var includesSnow: Bool
        public var wetHours: Int
    }

    /// z > p > m > (snow and rain) > snow. A single freezing hour counts when the day has ice.
    public static func dayKind(counts: [PrecipKind: Int], iceMm: Double?,
                              tuning: WinterDisplayTuning = .default) -> DayClass {
        let wet = counts.values.reduce(0, +)
        func meets(_ kind: PrecipKind, oneHour: Bool = false) -> Bool {
            let n = counts[kind] ?? 0
            if oneHour && n >= 1 { return true }
            guard wet > 0 else { return false }
            return n >= tuning.typeMinWetHours || Double(n) / Double(wet) >= tuning.typeMinWetShare
        }
        let ice = iceMm.map { $0 >= tuning.iceMinMm } ?? false
        let snowCounted = (counts[.snow] ?? 0) > 0
        let kind: WinterDayKind?
        if meets(.freezing, oneHour: ice) {
            kind = .freezingRain
        } else if meets(.sleet) {
            kind = .sleet
        } else if meets(.mix) || (meets(.snow) && meets(.rain)) {
            kind = .rainSnow
        } else if meets(.snow) {
            kind = .snow
        } else {
            kind = nil
        }
        return DayClass(kind: kind, includesSnow: snowCounted, wetHours: wet)
    }

    /// Spoken label for codes 66 and 67 once hours were analysed. Nil keeps the condition's own words.
    public static func conditionLabel(weatherCode: Int, winter: WinterDayDisplay?, analysed: Bool) -> String? {
        guard weatherCode == 66 || weatherCode == 67 else { return nil }
        guard analysed || winter != nil else { return nil }
        switch winter?.kind {
        case .freezingRain: return "Freezing Rain"
        case .sleet: return winter?.includesSnow == true ? "Snow and Sleet" : "Sleet"
        case .rainSnow: return "Rain and Snow"
        case .snow: return "Snow"
        case nil: return analysed ? "Rain" : nil
        }
    }

    // MARK: Assemble

    public static func assemble(daily: [DailyForecast], hourly: [HourlyForecast],
                               candidates: [WinterDayCandidate], nwsHourly: [NWSPeriod],
                               overlay: WinterGridOverlay?, timeZone: TimeZone,
                               factory: WinterCalendarFactory = WinterCalendarFactory(),
                               tuning: WinterDisplayTuning = .default) -> (daily: [DailyForecast], storm: WinterStormTotal?) {
        var daily = daily
        var nwsByEnd: [Int: String] = [:]
        for period in nwsHourly {
            let key = Int(period.endTime.timeIntervalSince1970.rounded())
            if nwsByEnd[key] == nil { nwsByEnd[key] = period.shortForecast }
        }
        let limit = min(7, daily.count)
        for index in 0..<limit {
            let ymd = WinterDates.dayString(daily[index].date, timeZone: timeZone, factory: factory)
            let hours = hourly.filter {
                WinterDates.dayOfHourEnding($0.time, timeZone: timeZone, factory: factory) == ymd
            }
            guard !hours.isEmpty else { continue }
            let rawIce = overlay?.iceMmByDay[ymd]
            let ice = rawIce.flatMap { $0 >= tuning.iceMinMm ? $0 : nil }
            let fromNow = overlay?.iceFromNowDay == ymd && ice != nil
            var counts: [PrecipKind: Int] = [:]
            for hour in hours {
                let stamp = Int(hour.time.timeIntervalSince1970.rounded())
                let grid = overlay.flatMap { character(in: $0, atHourEnding: hour.time) }
                guard let kind = classifyHour(precipMM: hour.precipitation, snowCm: hour.snowfall,
                                              tempC: hour.temperature, weatherCode: hour.weatherCode,
                                              shortForecast: nwsByEnd[stamp], grid: grid) else { continue }
                counts[kind, default: 0] += 1
            }
            let classified = dayKind(counts: counts, iceMm: ice, tuning: tuning)
            daily[index].winterAnalysed = true
            if let kind = classified.kind {
                daily[index].winter = WinterDayDisplay(kind: kind, iceMm: ice, wetHours: classified.wetHours,
                                                       includesSnow: classified.includesSnow, iceFromNow: fromNow)
            } else {
                daily[index].winter = nil
            }
        }
        let storm = storm(daily: daily, candidates: candidates, timeZone: timeZone, factory: factory, tuning: tuning)
        return (daily, storm)
    }

    /// Character stored for this hour-ending, including `?` and `n`. Nil when the hour is outside the overlay.
    static func character(in overlay: WinterGridOverlay, atHourEnding hourEnding: Date) -> Character? {
        let delta = hourEnding.timeIntervalSince(overlay.firstHourEnding)
        guard delta >= -0.5 else { return nil }
        let index = Int((delta / 3600).rounded())
        guard index >= 0, index < overlay.kinds.count else { return nil }
        return overlay.kinds[overlay.kinds.index(overlay.kinds.startIndex, offsetBy: index)]
    }

    private struct Slot {
        var date: Date
        var snow: Double
        var snowy: Bool
        var applied: Bool
        var low: Double
        var high: Double
        var ice: Double?
        var iceFromNow: Bool
    }

    public static func storm(daily: [DailyForecast], candidates: [WinterDayCandidate], timeZone: TimeZone,
                            factory: WinterCalendarFactory = WinterCalendarFactory(),
                            tuning: WinterDisplayTuning = .default) -> WinterStormTotal? {
        let limit = min(5, daily.count)
        var slots: [Slot] = []
        for index in 0..<limit {
            let ymd = WinterDates.dayString(daily[index].date, timeZone: timeZone, factory: factory)
            let candidate = candidates.first { $0.day == ymd }
            let applied = candidate?.applied == true
            let shown = daily[index].snowfallSum ?? candidate?.shown ?? 0
            let mix = candidate?.mix ?? shown
            let span = bounds(kuchera: candidate?.kuchera, nbm: candidate?.nbm, mix: mix)
            let ice = daily[index].winter?.iceMm
            slots.append(Slot(date: daily[index].date, snow: shown,
                              snowy: shown >= tuning.stormDayMinCm, applied: applied,
                              low: min(span.low, shown), high: max(span.high, shown),
                              ice: ice, iceFromNow: daily[index].winter?.iceFromNow == true))
        }
        var index = 0
        while index < slots.count {
            if slots[index].snowy && slots[index].applied {
                let start = index
                while index < slots.count && slots[index].snowy && slots[index].applied { index += 1 }
                if let storm = snowStorm(slots: slots, range: start..<index, daily: daily, timeZone: timeZone,
                                        factory: factory, tuning: tuning) {
                    return storm
                }
            } else {
                index += 1
            }
        }
        return iceStorm(slots: slots, tuning: tuning)
    }

    private static func snowStorm(slots: [Slot], range: Range<Int>, daily: [DailyForecast], timeZone: TimeZone,
                                 factory: WinterCalendarFactory, tuning: WinterDisplayTuning) -> WinterStormTotal? {
        if range.lowerBound > 0 && !slots[range.lowerBound - 1].applied { return nil }
        if range.upperBound < slots.count && !slots[range.upperBound].applied { return nil }
        let days = range.count
        guard days >= tuning.stormMinDays else { return nil }
        let window = Array(slots[range])
        let point = window.reduce(0) { $0 + $1.snow }
        let low = window.reduce(0) { $0 + $1.low }
        let high = window.reduce(0) { $0 + $1.high }
        let reachesEnd = range.contains(4)
        let day5 = daily.count > 5 ? (daily[5].snowfallSum ?? 0) : 0
        let open = reachesEnd && day5 >= tuning.stormDayMinCm
        guard point >= tuning.stormMinTotalCm else { return nil }
        let ices = window.map(\.ice)
        let ice: Double? = ices.allSatisfy({ $0 != nil }) ? ices.compactMap { $0 }.reduce(0, +) : nil
        let shownIce = ice.flatMap { $0 >= tuning.iceMinMm ? $0 : nil }
        return WinterStormTotal(firstDay: window[0].date, lastDay: window[window.count - 1].date, days: days,
                                pointCm: point, lowCm: low, highCm: high, openEnded: open, iceMm: shownIce,
                                standAloneIce: false, iceFromNow: window.contains { $0.iceFromNow })
    }

    private static func iceStorm(slots: [Slot], tuning: WinterDisplayTuning) -> WinterStormTotal? {
        var index = 0
        while index < slots.count {
            if slots[index].ice != nil {
                let start = index
                while index < slots.count && slots[index].ice != nil { index += 1 }
                let window = Array(slots[start..<index])
                let sum = window.compactMap(\.ice).reduce(0, +)
                if sum >= tuning.iceStormMinMm {
                    return WinterStormTotal(firstDay: window[0].date, lastDay: window[window.count - 1].date,
                                            days: window.count, pointCm: 0, lowCm: 0, highCm: 0, openEnded: false,
                                            iceMm: sum, standAloneIce: true,
                                            iceFromNow: window.contains { $0.iceFromNow })
                }
            } else {
                index += 1
            }
        }
        return nil
    }

    // MARK: Text

    public static func snowAmount(lowCm: Double, highCm: Double, pointCm: Double, openEnded: Bool,
                                 units: DisplayUnits, tuning: WinterDisplayTuning = .default) -> (text: String, spoken: String) {
        let imperial = units.precipitation == .inches
        let unit = imperial ? "in" : "cm"
        let spokenUnit = imperial ? "inches" : "centimeters"
        func converted(_ cm: Double) -> Double { imperial ? cm / 2.54 : cm }
        if openEnded {
            let n = wholeDown(converted(pointCm))
            return ("\(n)+ \(unit)", "\(n) or more \(spokenUnit)")
        }
        let pointIn = pointCm / 2.54
        let spreadIn = (highCm - lowCm) / 2.54
        let threshold = max(tuning.rangeMinSpreadIn, tuning.rangeMinSpreadShare * pointIn)
        let lo = wholeAway(converted(lowCm))
        let hi = wholeAway(converted(highCm))
        let point = wholeAway(converted(pointCm))
        if !tuning.showRange || spreadIn < threshold || lo == hi {
            return ("about \(point) \(unit)", "about \(point) \(spokenUnit)")
        }
        return ("\(lo)\(rangeHyphen)\(hi) \(unit)", "\(lo) to \(hi) \(spokenUnit)")
    }

    public static func iceAmount(mm: Double, units: DisplayUnits) -> (text: String, spoken: String) {
        if units.precipitation == .inches {
            let hundredths = Int((mm / 25.4 * 100).rounded(.toNearestOrAwayFromZero))
            let text = "\(hundredths / 100).\(String(format: "%02d", abs(hundredths) % 100)) in"
            let spoken = "\(hundredths / 100).\(String(format: "%02d", abs(hundredths) % 100)) inches"
            return (text, spoken)
        }
        if mm < 1 {
            let tenths = Int((mm * 10).rounded(.toNearestOrAwayFromZero))
            let text = "\(tenths / 10).\(abs(tenths) % 10) mm"
            return (text, "\(tenths / 10).\(abs(tenths) % 10) millimeters")
        }
        let whole = Int(mm.rounded(.toNearestOrAwayFromZero))
        return ("\(whole) mm", "\(whole) millimeters")
    }

    public static func iceCaption(millimetres: Double, units: DisplayUnits) -> String {
        iceAmount(mm: millimetres, units: units).text + " ice"
    }

    public static func stormLine(_ storm: WinterStormTotal, units: DisplayUnits, now: Date, timeZone: TimeZone,
                                weekday: (Date, TimeZone) -> String,
                                spokenWeekday: (Date, TimeZone) -> String,
                                factory: WinterCalendarFactory = WinterCalendarFactory(),
                                tuning: WinterDisplayTuning = .default) -> WinterSpoken {
        line(storm, units: units, now: now, timeZone: timeZone, weekday: weekday, spokenWeekday: spokenWeekday,
             budget: WinterConstants.maxStormLineChars, includeIce: true, factory: factory, tuning: tuning)
    }

    public static func widgetLine(_ storm: WinterStormTotal, units: DisplayUnits, now: Date, timeZone: TimeZone,
                                 weekday: (Date, TimeZone) -> String,
                                 spokenWeekday: (Date, TimeZone) -> String,
                                 stale: Bool, factory: WinterCalendarFactory = WinterCalendarFactory(),
                                 tuning: WinterDisplayTuning = .default) -> WinterSpoken? {
        guard !stale else { return nil }
        let today = WinterDates.startOfDay(now, timeZone: timeZone, factory: factory)
        let last = WinterDates.startOfDay(storm.lastDay, timeZone: timeZone, factory: factory)
        guard last >= today else { return nil }
        return line(storm, units: units, now: now, timeZone: timeZone, weekday: weekday, spokenWeekday: spokenWeekday,
                    budget: WinterConstants.maxWidgetStormChars, includeIce: storm.standAloneIce,
                    factory: factory, tuning: tuning)
    }

    private static func line(_ storm: WinterStormTotal, units: DisplayUnits, now: Date, timeZone: TimeZone,
                            weekday: (Date, TimeZone) -> String, spokenWeekday: (Date, TimeZone) -> String,
                            budget: Int, includeIce: Bool, factory: WinterCalendarFactory,
                            tuning: WinterDisplayTuning) -> WinterSpoken {
        let days = dayRange(first: storm.firstDay, last: storm.lastDay, now: now, timeZone: timeZone,
                            weekday: weekday, factory: factory)
        let spokenDays = dayRange(first: storm.firstDay, last: storm.lastDay, now: now, timeZone: timeZone,
                                  weekday: spokenWeekday, factory: factory).replacingOccurrences(of: rangeHyphen, with: " to ")
        if storm.standAloneIce, let mm = storm.iceMm {
            let ice = iceAmount(mm: mm, units: units)
            let full = "Ice \(days) · \(ice.text)"
            let text = full.count <= budget ? full : "Ice · \(ice.text)"
            let fromNow = storm.iceFromNow ? "from now, " : ""
            return WinterSpoken(text: text, accessibility: "Ice \(fromNow)\(spokenDays), \(ice.spoken)")
        }
        let amount = snowAmount(lowCm: storm.lowCm, highCm: storm.highCm, pointCm: storm.pointCm,
                               openEnded: storm.openEnded, units: units, tuning: tuning)
        var parts = ["Storm total \(amount.text)", days]
        var spoken = "Storm total \(amount.spoken), \(spokenDays)"
        if includeIce, let mm = storm.iceMm {
            let ice = iceAmount(mm: mm, units: units)
            parts.append("ice \(ice.text)")
            spoken += storm.iceFromNow ? ", ice from now, \(ice.spoken)" : ", ice \(ice.spoken)"
        }
        return WinterSpoken(text: fit(parts, separator: " · ", budget: budget), accessibility: spoken)
    }

    static func fit(_ parts: [String], separator: String, budget: Int) -> String {
        var kept: [String] = []
        for part in parts {
            let next = (kept + [part]).joined(separator: separator)
            if next.count <= budget { kept.append(part) }
        }
        if kept.isEmpty, let first = parts.first {
            return String(first.prefix(budget))
        }
        return kept.joined(separator: separator)
    }

    public static func dayRange(first: Date, last: Date, now: Date, timeZone: TimeZone,
                               weekday: (Date, TimeZone) -> String,
                               factory: WinterCalendarFactory = WinterCalendarFactory()) -> String {
        let start = dayWord(first, now: now, timeZone: timeZone, weekday: weekday, factory: factory)
        let end = dayWord(last, now: now, timeZone: timeZone, weekday: weekday, factory: factory)
        let cal = factory.locationCalendar(timeZone)
        if cal.isDate(first, inSameDayAs: last) { return start }
        return "\(start)\(rangeHyphen)\(end)"
    }

    private static func dayWord(_ date: Date, now: Date, timeZone: TimeZone, weekday: (Date, TimeZone) -> String,
                               factory: WinterCalendarFactory) -> String {
        let cal = factory.locationCalendar(timeZone)
        let diff = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 99
        if diff == 0 { return "Today" }
        if diff == 1 { return "Tomorrow" }
        return weekday(date, timeZone)
    }

    private static func wholeAway(_ value: Double) -> Int {
        max(1, Int(value.rounded(.toNearestOrAwayFromZero)))
    }

    private static func wholeDown(_ value: Double) -> Int {
        max(1, Int(value.rounded(.down)))
    }

    // MARK: QA

    /// Synthetic storm on the returned report only. Callers must build history and the scorecard first.
    public static func applyQA(_ report: WeatherReport, now: Date,
                              factory: WinterCalendarFactory = WinterCalendarFactory()) -> WeatherReport {
        var report = report
        let tz = report.timeZone
        let count = min(3, report.daily.count)
        guard count >= 2 else { return report }
        var candidates: [WinterDayCandidate] = []
        for index in report.daily.indices {
            let ymd = WinterDates.dayString(report.daily[index].date, timeZone: tz, factory: factory)
            if index < count {
                report.daily[index].snowfallSum = 6
                report.daily[index].weatherCode = 66
                report.daily[index].winterAnalysed = true
                if index == count - 1 {
                    report.daily[index].winter = WinterDayDisplay(kind: .freezingRain, iceMm: 6.35, wetHours: 4,
                                                                 includesSnow: false, iceFromNow: false)
                } else if index == 1 {
                    report.daily[index].winter = WinterDayDisplay(kind: .rainSnow, iceMm: nil, wetHours: 4,
                                                                 includesSnow: true, iceFromNow: false)
                } else {
                    report.daily[index].winter = WinterDayDisplay(kind: .snow, iceMm: nil, wetHours: 4,
                                                                 includesSnow: true, iceFromNow: false)
                }
                candidates.append(WinterDayCandidate(day: ymd, lead: index, old7: 6, nbm: 6, kuchera: 6,
                                                    kucheraSfc: nil, mix: 6, shown: 6, validHours: 24, applied: true))
            } else if index < 5 {
                candidates.append(WinterDayCandidate(day: ymd, lead: index, old7: report.daily[index].snowfallSum,
                                                    nbm: nil, kuchera: nil, kucheraSfc: nil, mix: nil,
                                                    shown: report.daily[index].snowfallSum, validHours: 24, applied: true))
            }
        }
        report.winterStorm = storm(daily: report.daily, candidates: candidates, timeZone: tz, factory: factory)
        _ = now
        return report
    }
}
