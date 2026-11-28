import Foundation

/// One NWS grid interval after the narrow decode. `valueMM` nil means the interval does not count
/// toward coverage or the sum (A10). A zero value does count.
public struct NWSGridInterval: Sendable, Equatable {
    public var start: Date
    public var end: Date
    public var valueMM: Double?
}

public struct NWSGridSeries: Sendable, Equatable {
    public var rawByDay: [String: Double]
    public var coveredHours: [String: Double]
    public var acceptedUnit: Bool

    /// Days whose intervals cover at least `minHours`. Anything shorter is nil, never a partial sum.
    public func qualified(minHours: Double = WinterConstants.gridMinCoveredHours) -> [String: Double] {
        guard acceptedUnit else { return [:] }
        var out: [String: Double] = [:]
        for (day, hours) in coveredHours where hours + 1e-6 >= minHours {
            out[day] = rawByDay[day] ?? 0
        }
        return out
    }
}

public struct NWSGridWeatherInterval: Sendable, Equatable {
    public var start: Date
    public var end: Date
    public var kind: PrecipKind
}

public struct NWSGridParsed: Sendable, Equatable {
    public var snow: NWSGridSeries
    public var ice: NWSGridSeries
    public var qpf: NWSGridSeries
    public var weather: [NWSGridWeatherInterval]

    /// Point-in-time kind. Half-open [start, end). An interval that starts on the query wins a tie.
    /// An uncovered time is `.none`, which is not the same as "the grid did not speak".
    public func kind(at time: Date) -> PrecipKind {
        kindIfCovered(at: time) ?? .none
    }

    /// Nil when no weather interval covers `time`. A covered null interval is `.none`, a real "no precip".
    public func kindIfCovered(at time: Date) -> PrecipKind? {
        let hits = weather.filter { $0.start <= time && time < $0.end }
        if let exact = hits.first(where: { abs($0.start.timeIntervalSince(time)) < 0.5 }) { return exact.kind }
        return hits.first?.kind
    }

    /// Ice the chip and captions may show. Non-today days stay on the ≥20 h rule.
    /// Today uses the allocated sum when the grid covers any of the local day, even under 20 h (D2).
    /// `qualified()` is unchanged so the scorecard still drops a late-morning grid.
    public func displayIce(today: String) -> (millimetres: [String: Double], fromNowDay: String?) {
        var values = ice.qualified()
        guard values[today] == nil, ice.acceptedUnit, (ice.coveredHours[today] ?? 0) > 0 else {
            return (values, nil)
        }
        values[today] = ice.rawByDay[today] ?? 0
        return (values, today)
    }
}

/// Narrow reader for `forecastGridData`. Keeps snowfall, ice, QPF, and weather. Drops the rest of the payload.
public enum NWSGrid {
    public static let acceptedUnit = "wmoUnit:mm"

    public static func parse(_ data: Data, timeZone: TimeZone, factory: WinterCalendarFactory = WinterCalendarFactory()) -> NWSGridParsed? {
        guard let root = jsonObject(data), let props = dictionary(root["properties"]) else { return nil }
        return NWSGridParsed(
            snow: series(props["snowfallAmount"], scale: 0.1, timeZone: timeZone, factory: factory),
            ice: series(props["iceAccumulation"], scale: 1, timeZone: timeZone, factory: factory),
            qpf: series(props["quantitativePrecipitation"], scale: 1, timeZone: timeZone, factory: factory),
            weather: weather(props["weather"]))
    }

    public static func series(_ raw: Any?, scale: Double, timeZone: TimeZone, factory: WinterCalendarFactory) -> NWSGridSeries {
        guard let obj = dictionary(raw) else {
            return NWSGridSeries(rawByDay: [:], coveredHours: [:], acceptedUnit: false)
        }
        let unit = obj["uom"] as? String
        guard unit == acceptedUnit else {
            return NWSGridSeries(rawByDay: [:], coveredHours: [:], acceptedUnit: false)
        }
        let intervals = intervals(obj["values"])
        var sums: [String: Double] = [:]
        var hours: [String: Double] = [:]
        for interval in intervals {
            allocate(interval, timeZone: timeZone, factory: factory, sums: &sums, hours: &hours)
        }
        var scaled: [String: Double] = [:]
        for (day, mm) in sums { scaled[day] = mm * scale }
        return NWSGridSeries(rawByDay: scaled, coveredHours: hours, acceptedUnit: true)
    }

    static func intervals(_ raw: Any?) -> [NWSGridInterval] {
        guard let rows = array(raw) else { return [] }
        return rows.compactMap { item in
            guard let row = dictionary(item), let span = span(row["validTime"]) else { return nil }
            return NWSGridInterval(start: span.0, end: span.1, valueMM: number(row["value"]))
        }
    }

    static func weather(_ raw: Any?) -> [NWSGridWeatherInterval] {
        guard let obj = dictionary(raw), let rows = array(obj["values"]) else { return [] }
        return rows.compactMap { item in
            guard let row = dictionary(item), let span = span(row["validTime"]) else { return nil }
            return NWSGridWeatherInterval(start: span.0, end: span.1, kind: kind(row["value"]))
        }
    }

    static func kind(_ raw: Any?) -> PrecipKind {
        guard let items = array(raw), !items.isEmpty else { return .none }
        var kinds: [PrecipKind] = []
        for item in items.compactMap(dictionary) {
            let name = (item["weather"] as? String)?.lowercased() ?? ""
            switch name {
            case "freezing_rain", "freezing_drizzle": kinds.append(.freezing)
            case "sleet", "ice_pellets": kinds.append(.sleet)
            case "snow", "snow_showers": kinds.append(.snow)
            case "rain", "rain_showers": kinds.append(.rain)
            default: break
            }
        }
        if kinds.isEmpty { return .none }
        return PrecipKind.worst(kinds)
    }

    static func span(_ raw: Any?) -> (Date, Date)? {
        guard let text = raw as? String else { return nil }
        let parts = text.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let start = NWSDate.parse(parts[0]), let seconds = duration(parts[1]), seconds > 0 else { return nil }
        return (start, start.addingTimeInterval(seconds))
    }

    /// ISO-8601 duration: `PT6H`, `PT30M`, `P1DT12H`.
    static func duration(_ text: String) -> TimeInterval? {
        guard text.first == "P" else { return nil }
        var rest = text.dropFirst()
        var days = 0.0, hours = 0.0, minutes = 0.0, seconds = 0.0
        func number(_ s: inout Substring) -> Double? {
            var n = ""
            while let c = s.first, c.isNumber || c == "." {
                n.append(c)
                s.removeFirst()
            }
            return n.isEmpty ? nil : Double(n)
        }
        if let t = rest.firstIndex(of: "T") {
            var date = rest[..<t]
            if date.contains("D") {
                guard let v = number(&date), date.first == "D" else { return nil }
                days = v
            }
            rest = rest[rest.index(after: t)...]
        } else if rest.contains("D") {
            var date = rest
            guard let v = number(&date), date.first == "D" else { return nil }
            return v * 86400
        }
        while let unit = rest.first {
            if unit == "T" { rest.removeFirst(); continue }
            var slice = rest
            guard let v = number(&slice), let u = slice.first else { return nil }
            switch u {
            case "H": hours = v
            case "M": minutes = v
            case "S": seconds = v
            default: return nil
            }
            slice.removeFirst()
            rest = slice
        }
        let total = days * 86400 + hours * 3600 + minutes * 60 + seconds
        return total > 0 ? total : nil
    }

    static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)).flatMap(dictionary)
    }

    static func dictionary(_ raw: Any?) -> [String: Any]? {
        if let d = raw as? [String: Any] { return d }
        if let d = raw as? NSDictionary {
            var out: [String: Any] = [:]
            for (k, v) in d {
                guard let key = k as? String else { continue }
                out[key] = v
            }
            return out
        }
        return nil
    }

    static func array(_ raw: Any?) -> [Any]? {
        if let a = raw as? [Any] { return a }
        if let a = raw as? NSArray { return a.map { $0 } }
        return nil
    }

    /// JSON numbers arrive as Double, Int, or NSNumber depending on the platform's Foundation.
    static func number(_ raw: Any?) -> Double? {
        if raw is NSNull { return nil }
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        return nil
    }

    static func allocate(_ interval: NWSGridInterval, timeZone: TimeZone, factory: WinterCalendarFactory,
                         sums: inout [String: Double], hours: inout [String: Double]) {
        guard let value = interval.valueMM else { return }
        let length = interval.end.timeIntervalSince(interval.start)
        guard length > 0 else { return }
        let cal = factory.locationCalendar(timeZone)
        var cursor = interval.start
        while cursor < interval.end {
            let day = WinterDates.dayString(cursor, timeZone: timeZone, factory: factory)
            guard let dayStart = WinterDates.startOfDay(day, timeZone: timeZone, factory: factory),
                  let next = cal.date(byAdding: .day, value: 1, to: dayStart) else { return }
            let sliceEnd = min(interval.end, next)
            let slice = sliceEnd.timeIntervalSince(cursor)
            if slice <= 0 { return }
            hours[day, default: 0] += slice / 3600
            sums[day, default: 0] += value * (slice / length)
            cursor = sliceEnd
        }
    }
}
