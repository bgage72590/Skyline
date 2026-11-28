import Foundation

public enum IEMDailyFetch: Sendable, Equatable {
    /// `data: []`. Try the next station id. FAI for PAFA is this case.
    case empty
    /// A row. `snowIn` nil means the element has not reported yet (never store 0).
    case row(snowIn: Double?, precipIn: Double?)
}

public enum WinterObsTiming: Sendable, Equatable {
    case tooSoon
    case retry
    case deadline
}

public struct WinterMetarOb: Sendable, Equatable {
    public var stationID: String
    public var time: Date
    public var raw: String
    public var kind: PrecipKind
}

/// IEM daily snow and METAR present-weather. Does not touch `METARParser` or `StationObservation`.
public enum WinterObservations {
    /// 4-letter id starting with K tries the id without K first (KBDR → BDR, then KBDR).
    /// Alaska, Hawaii, and Puerto Rico keep the full id (PAFA). Anything else is unscoreable.
    public static func stationIDCandidates(_ id: String) -> [String]? {
        let s = id.trimmingCharacters(in: .whitespaces).uppercased()
        guard s.count == 4, s.allSatisfy(\.isLetter) else { return nil }
        if s.hasPrefix("K") { return [String(s.dropFirst()), s] }
        return [s]
    }

    /// Network whose name ends in `_ASOS`, from `{data:[{network}]}`, a top-level array, or `{network}`.
    public static func asosNetwork(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let rows: [[String: Any]]
        if let dict = NWSGrid.dictionary(obj), let dataRows = NWSGrid.array(dict["data"]) {
            rows = dataRows.compactMap(NWSGrid.dictionary)
        } else if let list = NWSGrid.array(obj) {
            rows = list.compactMap(NWSGrid.dictionary)
        } else if let dict = NWSGrid.dictionary(obj) {
            rows = [dict]
        } else {
            return nil
        }
        for row in rows {
            if let network = row["network"] as? String, network.hasSuffix("_ASOS") { return network }
        }
        return nil
    }

    public static func parseDaily(_ data: Data) -> IEMDailyFetch? {
        guard let root = NWSGrid.dictionary(try? JSONSerialization.jsonObject(with: data)) else { return nil }
        guard let rows = NWSGrid.array(root["data"]) else { return nil }
        if rows.isEmpty { return .empty }
        guard let row = NWSGrid.dictionary(rows[0]) else { return nil }
        return .row(snowIn: NWSGrid.number(row["snow"]), precipIn: NWSGrid.number(row["precip"]))
    }

    /// Local day D is fetched no earlier than D+1 06:00 local. At the start of D+3 a null snow is final.
    public static func timing(day: String, timeZone: TimeZone, now: Date,
                              factory: WinterCalendarFactory = WinterCalendarFactory()) -> WinterObsTiming {
        guard let start = WinterDates.startOfDay(day, timeZone: timeZone, factory: factory) else { return .tooSoon }
        let cal = factory.locationCalendar(timeZone)
        guard let next = cal.date(byAdding: .day, value: 1, to: start),
              let deadline = cal.date(byAdding: .day, value: 3, to: start) else { return .tooSoon }
        var parts = cal.dateComponents([.year, .month, .day], from: next)
        parts.hour = 6
        parts.minute = 0
        parts.second = 0
        guard let earliest = cal.date(from: parts) else { return .tooSoon }
        if now < earliest { return .tooSoon }
        if now >= deadline { return .deadline }
        return .retry
    }

    /// The fetch window closes at the start of local day D+5. Older days are not requested.
    public static func withinObservationHorizon(day: String, timeZone: TimeZone, now: Date,
                                               factory: WinterCalendarFactory = WinterCalendarFactory()) -> Bool {
        guard let start = WinterDates.startOfDay(day, timeZone: timeZone, factory: factory) else { return false }
        guard let limit = factory.locationCalendar(timeZone).date(byAdding: .day, value: 5, to: start) else { return false }
        return now < limit
    }

    /// Present weather in `rawOb`, stopping at RMK. `VC*` and `RE*` are ignored. NSW is explicit none.
    /// Nil only when the string has no observation body.
    public static func precipKind(rawOb: String) -> PrecipKind? {
        let body = rawOb.components(separatedBy: " RMK").first ?? rawOb
        let tokens = body.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return nil }
        var kinds: [PrecipKind] = []
        var sawNSW = false
        for token in tokens {
            switch weatherToken(token) {
            case .ignore: continue
            case .nsw: sawNSW = true
            case .kind(let kind): kinds.append(kind)
            }
        }
        if kinds.isEmpty {
            return sawNSW || tokens.count > 3 ? PrecipKind.none : nil
        }
        return PrecipKind.worst(kinds)
    }

    private enum TokenClass {
        case ignore
        case nsw
        case kind(PrecipKind)
    }

    private static func weatherToken(_ raw: String) -> TokenClass {
        var t = raw.uppercased()
        if t.hasPrefix("VC") || t.hasPrefix("RE") { return .ignore }
        if t == "NSW" { return .nsw }
        if t.hasPrefix("-") || t.hasPrefix("+") { t.removeFirst() }
        if t.contains("FZRA") || t.contains("FZDZ") { return .kind(.freezing) }
        if t.contains("PL") || t == "GS" || t == "IC" { return .kind(.sleet) }
        let snow = t.contains("SN") || t.contains("SG") || t == "BLSN"
        let rain = t.contains("RA") || t.contains("DZ")
        if snow && rain { return .kind(.mix) }
        if snow { return .kind(.snow) }
        if rain { return .kind(.rain) }
        return .ignore
    }

    /// AWC METAR JSON: an array of `{rawOb, obsTime, icaoId}`. `obsTime` may be unix seconds or an ISO string.
    /// SPECI rows are kept. An unreadable row is skipped.
    public static func parseMetars(_ data: Data) -> [WinterMetarOb] {
        guard let rows = NWSGrid.array(try? JSONSerialization.jsonObject(with: data)) else { return [] }
        return rows.compactMap { item in
            guard let row = NWSGrid.dictionary(item),
                  let raw = row["rawOb"] as? String,
                  let time = metarTime(row["obsTime"]),
                  let kind = precipKind(rawOb: raw) else { return nil }
            let id = (row["icaoId"] as? String)?.uppercased() ?? ""
            return WinterMetarOb(stationID: id, time: time, raw: raw, kind: kind)
        }
    }

    private static func metarTime(_ raw: Any?) -> Date? {
        if let n = NWSGrid.number(raw) { return Date(timeIntervalSince1970: n) }
        if let s = raw as? String { return NWSDate.parse(s) }
        return nil
    }

    /// Hour-ending bucket → kind. An exact hour stays in that bucket. Several obs in one bucket keep the worst kind.
    public static func hourlyKinds(_ obs: [WinterMetarOb]) -> [Date: PrecipKind] {
        var out: [Date: PrecipKind] = [:]
        for ob in obs {
            let end = WinterDates.hourEnding(ob.time)
            if let existing = out[end] {
                out[end] = PrecipKind.worst([existing, ob.kind])
            } else {
                out[end] = ob.kind
            }
        }
        return out
    }
}
