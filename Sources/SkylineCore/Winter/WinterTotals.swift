import Foundation

/// One hour-ending snow total. Invalid hours (no GFS/ICON snow, or no temperature) stay out of the daily sum.
public struct WinterHour: Sendable, Equatable {
    public var time: Date
    public var eq7Cm: Double?
    public var nbmCm: Double?
    public var kucheraCm: Double?
    public var kucheraSfcCm: Double?
    public var mixCm: Double?
    public var valid: Bool
}

public struct WinterDayTotal: Sendable, Equatable {
    public var day: String
    public var eq7: Double
    public var nbm: Double?
    public var kuchera: Double
    public var kucheraSfc: Double
    public var mix: Double
    public var validHours: Int
}

public enum WinterDayOutcome: Sendable, Equatable {
    /// At least one hour landed on the day, but fewer than 20 of them were valid. Do not replace the legacy total.
    case insufficient(validHours: Int)
    case ready(WinterDayTotal)
}

public struct WinterApplyResult: Sendable {
    public var daily: [DailyForecast]
    public var candidates: [WinterDayCandidate]
}

/// Kuchera-style SLR, the 50/50 NBM mix, and the date-keyed apply onto the blended daily array.
public enum WinterTotals {
    /// Profiles that may vote on the column max. NBM's pressure-level temperatures are not in this list.
    public static let profileModels = ["gfs_seamless", "icon_seamless", "ecmwf_ifs025"]
    /// ECMWF snowfall is not part of the 7:1 liquid. GFS and ICON only.
    public static let snowModels = ["gfs_seamless", "icon_seamless"]

    public static func slr(tmaxC: Double) -> Double {
        let k = tmaxC + 273.15
        let raw: Double
        if k > WinterConstants.kucheraPivotK {
            raw = 12 + WinterConstants.kucheraWarmSlope * (WinterConstants.kucheraPivotK - k)
        } else {
            raw = 12 + WinterConstants.kucheraColdSlope * (WinterConstants.kucheraPivotK - k)
        }
        return min(WinterConstants.slrMax, max(WinterConstants.slrMin, raw))
    }

    /// Max of a complete 850/700/500 triple. A nil or a short row is not a vote.
    public static func columnMax(_ triple: [Double?]) -> Double? {
        guard triple.count >= 3, let a = triple[0], let b = triple[1], let c = triple[2] else { return nil }
        return max(a, b, c)
    }

    /// `profiles` maps a model id to [T850, T700, T500] in °C. Missing models are skipped.
    public static func hour(time: Date, gfsSnow: Double?, iconSnow: Double?, nbmSnow: Double?,
                            profiles: [String: [Double?]], blendT2m: Double?, inCONUS: Bool) -> WinterHour {
        let snows = [gfsSnow, iconSnow].compactMap { $0 }
        guard !snows.isEmpty else {
            return WinterHour(time: time, eq7Cm: nil, nbmCm: nbmSnow, kucheraCm: nil,
                              kucheraSfcCm: nil, mixCm: nil, valid: false)
        }
        let eq7 = snows.reduce(0, +) / Double(snows.count)
        let liquid = eq7 / WinterConstants.cmSnowPerMmLiquid
        var column: [Double] = []
        var columnSfc: [Double] = []
        for model in profileModels {
            guard let triple = profiles[model], let mx = columnMax(triple) else { continue }
            column.append(mx)
            if let blendT2m {
                columnSfc.append(max(mx, blendT2m))
            } else {
                columnSfc.append(mx)
            }
        }
        let tmax: Double
        let tmaxSfc: Double
        if !column.isEmpty {
            tmax = column.reduce(0, +) / Double(column.count)
            tmaxSfc = columnSfc.reduce(0, +) / Double(columnSfc.count)
        } else if let blendT2m {
            tmax = blendT2m - WinterConstants.profileFallbackOffsetC
            tmaxSfc = tmax
        } else {
            return WinterHour(time: time, eq7Cm: eq7, nbmCm: nbmSnow, kucheraCm: nil,
                              kucheraSfcCm: nil, mixCm: nil, valid: false)
        }
        let kuchera = liquid * slr(tmaxC: tmax) / 10
        let kucheraSfc = liquid * slr(tmaxC: tmaxSfc) / 10
        let mix: Double
        if inCONUS, let nbmSnow {
            mix = WinterConstants.nbmShare * nbmSnow + (1 - WinterConstants.nbmShare) * kuchera
        } else {
            mix = kuchera
        }
        return WinterHour(time: time, eq7Cm: eq7, nbmCm: nbmSnow, kucheraCm: kuchera,
                          kucheraSfcCm: kucheraSfc, mixCm: mix, valid: true)
    }

    /// Sums valid hours onto the local day of (t − 1 h). A day with fewer than 20 valid hours is `.insufficient`.
    public static func daily(hours: [WinterHour], timeZone: TimeZone, factory: WinterCalendarFactory = WinterCalendarFactory()) -> [String: WinterDayOutcome] {
        var groups: [String: [WinterHour]] = [:]
        for hour in hours {
            let day = WinterDates.dayOfHourEnding(hour.time, timeZone: timeZone, factory: factory)
            groups[day, default: []].append(hour)
        }
        var out: [String: WinterDayOutcome] = [:]
        for (day, rows) in groups {
            let valid = rows.filter(\.valid)
            if valid.count < WinterConstants.minValidHoursPerDay {
                out[day] = .insufficient(validHours: valid.count)
                continue
            }
            let nbmPresent = valid.contains { $0.nbmCm != nil }
            let nbm = nbmPresent ? valid.reduce(0.0) { $0 + ($1.nbmCm ?? 0) } : nil
            out[day] = .ready(WinterDayTotal(
                day: day,
                eq7: valid.reduce(0) { $0 + ($1.eq7Cm ?? 0) },
                nbm: nbm,
                kuchera: valid.reduce(0) { $0 + ($1.kucheraCm ?? 0) },
                kucheraSfc: valid.reduce(0) { $0 + ($1.kucheraSfcCm ?? 0) },
                mix: valid.reduce(0) { $0 + ($1.mixCm ?? 0) },
                validHours: valid.count))
        }
        return out
    }

    /// Cold and wet in the same hour, inside (now − 1 h, now + 120 h], using models already fetched by A/B.
    /// HRRR may open the gate. RRFS may not: it overpredicts convective coverage, and a wet hour here
    /// would turn on snow totals the other models did not ask for. Neither enters the snow total.
    public static func gate(openMeteo: OpenMeteoResponse, now: Date) -> Bool {
        let times = openMeteo.hourly?["time"] ?? []
        let lo = now.addingTimeInterval(-3600).timeIntervalSince1970
        let hi = now.addingTimeInterval(120 * 3600).timeIntervalSince1970
        for i in times.indices {
            guard let raw = times[i], raw >= lo, raw <= hi else { continue }
            var cold = false
            var wet = false
            for model in ForecastModel.allCases where model != .rrfs {
                if let col = openMeteo.hourlyColumn("temperature_2m", model: model),
                   i < col.count, let v = col[i], v <= WinterConstants.gateMaxTempC {
                    cold = true
                }
                if let col = openMeteo.hourlyColumn("precipitation", model: model),
                   i < col.count, let v = col[i], v > WinterConstants.gatePrecipMm {
                    wet = true
                }
                if let col = openMeteo.hourlyColumn("snowfall", model: model),
                   i < col.count, let v = col[i], v > 0 {
                    wet = true
                }
            }
            if cold && wet { return true }
        }
        return false
    }

    /// Maps request-C hours onto `daily` by the location's calendar date. Index is never the key (A3).
    /// Only the first `windowDays` entries can change. `legacySnowfallSum` stays nil when nothing was replaced.
    public static func apply(daily: [DailyForecast], outcomes: [String: WinterDayOutcome], timeZone: TimeZone,
                             issued: Date, gate: Bool, factory: WinterCalendarFactory = WinterCalendarFactory()) -> WinterApplyResult {
        var daily = daily
        var candidates: [WinterDayCandidate] = []
        let limit = min(WinterConstants.windowDays, daily.count)
        for i in 0..<limit {
            let day = WinterDates.dayString(daily[i].date, timeZone: timeZone, factory: factory)
            let lead = WinterDates.lead(from: issued, toDayStart: daily[i].date, timeZone: timeZone, factory: factory)
            let legacy = daily[i].snowfallSum
            if gate, case .ready(let total)? = outcomes[day] {
                daily[i].snowfallSum = total.mix
                if legacy != nil { daily[i].legacySnowfallSum = legacy }
                candidates.append(WinterDayCandidate(
                    day: day, lead: lead, old7: legacy, nbm: total.nbm, kuchera: total.kuchera,
                    kucheraSfc: total.kucheraSfc, mix: total.mix, shown: total.mix,
                    validHours: total.validHours, applied: true))
            } else {
                candidates.append(WinterDayCandidate(
                    day: day, lead: lead, old7: legacy, nbm: nil, kuchera: nil, kucheraSfc: nil,
                    mix: nil, shown: legacy, validHours: nil, applied: false))
            }
        }
        return WinterApplyResult(daily: daily, candidates: candidates)
    }

    /// Blended 2 m temperature at the same unix hour as a request-C timestamp.
    public static func blendTemperature(at time: Date, hourly: [HourlyForecast]) -> Double? {
        let target = time.timeIntervalSince1970
        return hourly.first { abs($0.time.timeIntervalSince1970 - target) < 1 }?.temperature
    }

    public static func hours(from request: WinterRequestC, blendHourly: [HourlyForecast], inCONUS: Bool) -> [WinterHour] {
        request.times.indices.compactMap { i in
            guard let time = request.times[i] else { return nil }
            var profiles: [String: [Double?]] = [:]
            for model in profileModels {
                let t850 = value(request.t850[model], i)
                let t700 = value(request.t700[model], i)
                let t500 = value(request.t500[model], i)
                if t850 != nil || t700 != nil || t500 != nil {
                    profiles[model] = [t850, t700, t500]
                }
            }
            return hour(time: time,
                        gfsSnow: value(request.snow["gfs_seamless"], i),
                        iconSnow: value(request.snow["icon_seamless"], i),
                        nbmSnow: value(request.snow["ncep_nbm_conus"], i),
                        profiles: profiles,
                        blendT2m: blendTemperature(at: time, hourly: blendHourly),
                        inCONUS: inCONUS)
        }
    }

    private static func value(_ series: [Double?]?, _ index: Int) -> Double? {
        guard let series, index < series.count else { return nil }
        return series[index]
    }

    /// Next 48 hour-ending model kinds. A missing hour is `n`. z/p are never produced here.
    public static func modelKindString(hourly: [HourlyForecast], issued: Date) -> String {
        let first = nextHourEnding(issued)
        var chars: [Character] = []
        chars.reserveCapacity(48)
        for i in 0..<48 {
            let end = first.addingTimeInterval(Double(i) * 3600)
            let start = end.addingTimeInterval(-3600)
            let match = hourly.first { abs($0.time.timeIntervalSince(end)) < 1 }
                ?? hourly.first { abs($0.time.timeIntervalSince(start)) < 1 }
            if let match {
                chars.append(modelKind(precipMM: match.precipitation, snowCm: match.snowfall, tempC: match.temperature).character)
            } else {
                chars.append("n")
            }
        }
        return String(chars)
    }

    static func nextHourEnding(_ issued: Date) -> Date {
        let t = issued.timeIntervalSince1970
        let rem = t.truncatingRemainder(dividingBy: 3600)
        if rem == 0 { return issued.addingTimeInterval(3600) }
        return Date(timeIntervalSince1970: t + (3600 - rem))
    }

    /// Wet-bulb-free type used only for the model string. Nil temperature fails both comparisons, so a
    /// snowy share with no temperature is mix rather than snow or rain.
    public static func modelKind(precipMM: Double?, snowCm: Double?, tempC: Double?) -> PrecipKind {
        let precip = precipMM ?? 0
        guard precip > WinterConstants.gatePrecipMm else { return .none }
        let share = min(1, (snowCm ?? 0) * 10 / 7 / precip)
        if share >= 0.6, let tempC, tempC <= 2.8 { return .snow }
        if share < 0.2 || (tempC != nil && tempC! > 2.8) { return .rain }
        return .mix
    }
}

/// Parsed request C. Column names stay strings so NBM never becomes a `ForecastModel` case.
public struct WinterRequestC: Sendable, Equatable {
    public var timezone: String
    public var times: [Date?]
    public var snow: [String: [Double?]]
    public var t850: [String: [Double?]]
    public var t700: [String: [Double?]]
    public var t500: [String: [Double?]]
    public var hasNBM: Bool
}
