import Foundation

/// Combines several numerical models (via Open-Meteo) and the official NWS forecast into one forecast.
///
/// Strategy ("weighted consensus with a short-range specialist"):
/// * Averaging independent models beats any single model on average (the classic ensemble/consensus
///   result: errors partly cancel). We weight rather than plain-average so better sources count more.
/// * Open-Meteo `best_match` already selects the best regional model per location, so it gets a high base weight.
///   In the US it resolves to the same NOAA numbers as `gfs_seamless` (and `gfs_hrrr` for ~48 h), so identical
///   NOAA-family values are collapsed into one sample before averaging (`dedupedFamily`): one model, one vote.
/// * NOAA HRRR (3 km, hourly-updating, radar-assimilating) dominates the first ~18 h for wind and precip,
///   fading to 0.5 by 36 h. Temperature (and apparent temperature, dew point, daily high/low) keeps full
///   weight only through 12 h, then fades to 0.5 by 30 h.
/// * NOAA RRFS (3 km, CONUS, 84 h, updated every 6 h) is a low-weight second opinion. It stays under
///   HRRR at every lead, including HRRR's 0.5 floor, and its precipitation weight is lower still.
/// * The NWS gridded forecast (forecaster-edited National Blend of Models) gets the highest steady weight in
///   the US because it is bias-corrected against local observations.
/// * ECMWF IFS gets more weight than GFS. ICON's temperature weight is 1.5 in the US and 1.0 elsewhere;
///   inside a narrow Sint Maarten box its wind and gust weight is 6.0.
/// Categorical fields (weather code, sunrise...) are not averaged: they come from the best available single
/// source and are then reconciled with the blended precipitation probability so icons and numbers agree.
public enum ForecastBlender {

    public enum Source: Hashable, Sendable {
        case model(ForecastModel)
        case nws
    }

    /// Weight for a source at a given forecast lead time (hours from now).
    public static func weight(_ source: Source, leadHours: Double) -> Double {
        switch source {
        case .nws: return 2.5
        case .model(.bestMatch): return 2.0
        case .model(.ecmwf): return 1.5
        case .model(.gfs): return 1.0
        case .model(.icon): return 1.0
        case .model(.hrrr): return hrrrWindWeight(leadHours: leadHours)
        case .model(.rrfs): return rrfsWeight
        }
    }

    /// HRRR wind (and the precip-amount tail): full weight through 18 h, linear to 0.5 at 36 h.
    public static func hrrrWindWeight(leadHours: Double) -> Double {
        if leadHours <= 18 { return 3.0 }
        if leadHours >= 36 { return 0.5 }
        return 3.0 - (leadHours - 18) / 18 * 2.5
    }

    /// RRFS temperature, wind, humidity, and the other non-precip fields. Flat on purpose.
    /// HRRR is 3.0 through the short range and 0.5 after it fades; GFS is 1.0. 0.4 stays under
    /// HRRR at every lead, including that floor, and under the global models. RRFS updates every
    /// 6 hours (HRRR every hour).
    public static let rrfsWeight = 0.4

    /// RRFS precipitation amount. Below `rrfsWeight` because RRFS overpredicts heavy rain and
    /// convective coverage, so it must not pull the short-range rain blend. HRRR's precip weight
    /// is 5.0 for the first 3 h and still 0.5 after it fades. No 0–6 h boost: RRFS is not the
    /// radar-updated nowcast.
    public static let rrfsPrecipitationWeight = 0.25

    /// HRRR temperature, apparent temperature, dew point, and daily high/low: full weight through 12 h,
    /// linear to 0.5 at 30 h, then held at 0.5. Daily highs/lows evaluate this at lead `day * 24 + 12`.
    public static func hrrrTemperatureWeight(leadHours: Double) -> Double {
        if leadHours <= 12 { return 3.0 }
        if leadHours >= 30 { return 0.5 }
        return 3.0 - (leadHours - 12) / 18 * 2.5
    }

    /// Sint Maarten / Saint Martin and the immediately adjacent small islands. Not the wider Caribbean.
    public static func isSmallIslandWindGate(_ coordinate: Coordinate) -> Bool {
        coordinate.latitude >= 17.0 && coordinate.latitude <= 18.6
            && coordinate.longitude >= -63.5 && coordinate.longitude <= -62.5
    }

    /// Base weight for precipitation (probability and amount). In the first hours rain is a nowcasting
    /// problem: HRRR (radar-assimilating, 15-min output) and best_match (which uses HRRR/NBM-type
    /// short-range guidance in the US) get most of the weight and the coarse global models little;
    /// from 3 h to 6 h this fades linearly back to the normal weights.
    /// Note: Open-Meteo's `precipitation_probability_gfs_hrrr` is the GFS-family probability, not an HRRR
    /// product, and `precipitation_probability_ncep_rrfs_conus` comes back null, so neither probability
    /// is blended (see `ignores`). HRRR's weight here only applies to precipitation amount. RRFS amount
    /// uses `rrfsPrecipitationWeight` at every lead.
    public static func precipitationWeight(_ source: Source, leadHours: Double) -> Double {
        if case .model(.rrfs) = source { return rrfsPrecipitationWeight }
        let normal = weight(source, leadHours: leadHours)
        let short: Double = switch source {
        case .model(.hrrr): 5.0
        case .model(.bestMatch): 2.5
        case .nws: 2.0
        case .model(.ecmwf): 0.75
        case .model(.gfs), .model(.icon): 0.5
        case .model(.rrfs): rrfsPrecipitationWeight
        }
        if leadHours <= 3 { return short }
        if leadHours >= 6 { return normal }
        let f = (leadHours - 3) / 3
        return short + (normal - short) * f
    }

    /// Base weight for a variable (precipitation uses the short-range specialist weights).
    /// `coordinate` selects the US ICON temperature weight and the narrow-island ICON wind weight.
    /// Omit it and those location rules stay at the global defaults (ICON 1.0).
    public static func weight(_ source: Source, variable: String, leadHours: Double, coordinate: Coordinate? = nil) -> Double {
        switch variable {
        case "precipitation_probability", "precipitation", "snowfall",
             "precipitation_probability_max", "precipitation_sum", "snowfall_sum":
            return precipitationWeight(source, leadHours: leadHours)
        default:
            return locationWeight(source, variable: variable, leadHours: leadHours, coordinate: coordinate)
        }
    }

    /// Temperature-type HRRR curve, US ICON temperature, and the Sint Maarten ICON wind/gust bump.
    /// Wind and precip HRRR stay on `hrrrWindWeight` / `precipitationWeight`.
    static func locationWeight(_ source: Source, variable: String, leadHours: Double, coordinate: Coordinate?) -> Double {
        let kind = BlendWeights.kind(of: variable)
        if case .model(.hrrr) = source, kind == .temperature {
            return hrrrTemperatureWeight(leadHours: leadHours)
        }
        if case .model(.icon) = source, let coordinate {
            if kind == .temperature, coordinate.isLikelyInNWSCoverage { return 1.5 }
            if kind == .wind, isSmallIslandWindGate(coordinate) { return 6.0 }
        }
        return weight(source, leadHours: leadHours)
    }

    /// The 15-minute nowcast's share of the hour now under way. It was 0.6. Checked against what fell, the
    /// nowcast moved the chance the right way but about twice too far: the share that fit best was 0.15 to 0.3.
    public static let nowcastPeakShare = 0.3

    /// How much the 15-minute nowcast counts in an hour's precipitation (amount and probability):
    /// `nowcastPeakShare` for the hour now under way, fading to 0 by 3 h. Nothing outside the lower 48:
    /// only there is the 15-minute data HRRR's own. Elsewhere it is hourly model output spread over the
    /// quarters, and in Alaska leaning on it made the first two hours worse.
    public static func nowcastShare(leadHours: Double, inCONUS: Bool) -> Double {
        guard inCONUS, leadHours >= 0, leadHours < 3 else { return 0 }
        return nowcastPeakShare * (1 - leadHours / 3)
    }

    /// Weighted mean of (value, weight) pairs, ignoring nil values. Nil when nothing is available.
    public static func weightedMean(_ samples: [(value: Double?, weight: Double)]) -> Double? {
        var sum = 0.0, total = 0.0
        for s in samples {
            guard let v = s.value, v.isFinite, s.weight > 0 else { continue }
            sum += v * s.weight
            total += s.weight
        }
        return total > 0 ? sum / total : nil
    }

    // MARK: Numbers that can't be right

    /// Where a variable's values can lie. `range` is what's physically possible, with some room past the records
    /// (−89 to 57 °C, 305 mm in an hour, a 408 km/h gust, 870 to 1085 hPa); a hair below zero is a model's rounding.
    /// `reach` is how far from the middle source another can be and still be a forecast: far past the widest gaps in
    /// real replies (5 °C, 14 °C of dew point, 6 mm in an hour, 39 km/h of gusts), so one model's storm stays in and
    /// its weight decides how much it counts. Nil where sources may disagree completely, as on a rain chance.
    struct Limits: Sendable {
        var range: ClosedRange<Double>
        var reach: Double?
    }

    static func limits(_ variable: String) -> Limits? {
        switch variable {
        case "temperature_2m", "temperature_2m_max", "temperature_2m_min": Limits(range: -95...60, reach: 25)
        case "apparent_temperature": Limits(range: -120...90, reach: 30)
        case "dew_point_2m": Limits(range: -110...40, reach: 30)
        case "precipitation": Limits(range: -1...400, reach: 100)
        case "precipitation_sum": Limits(range: -1...1900, reach: 300)
        case "snowfall": Limits(range: -1...50, reach: 20)
        case "snowfall_sum": Limits(range: -1...300, reach: 75)
        case "wind_speed_10m", "wind_speed_10m_max": Limits(range: 0...350, reach: 100)
        case "wind_gusts_10m", "wind_gusts_10m_max": Limits(range: 0...450, reach: 120)
        case "pressure_msl": Limits(range: 850...1100, reach: 60)
        case "precipitation_probability", "precipitation_probability_max", "relative_humidity_2m", "cloud_cover": Limits(range: 0...100)
        case "wind_direction_10m", "wind_direction_10m_dominant": Limits(range: 0...360)
        case "visibility": Limits(range: 0...400_000)
        case "uv_index", "uv_index_max": Limits(range: 0...45)
        case "weather_code": Limits(range: 0...99)
        default: nil
        }
    }

    /// `value`, or nil when it's physically impossible: a broken number counts as a missing one.
    static func possible(_ value: Double?, _ variable: String) -> Double? {
        guard let value, let range = limits(variable)?.range else { return value }
        return range.contains(value) ? value : nil
    }

    /// One hour's or day's values without the ones that can't be right, so one model's 50 °C on a 10 °C day can't
    /// move the average. Out go impossible values, and any out of `reach` of the middle source when at least three
    /// sources have a number of their own and most of them agree: with fewer, or a split, nobody can say which is
    /// wrong. A copy isn't a number of its own: the NOAA models repeat each other in the US, and best_match
    /// repeats the model it picked anywhere.
    static func believable(_ variable: String, _ models: [(model: ForecastModel, value: Double?)],
                           nws: Double? = nil) -> (models: [ForecastModel: Double], nws: Double?) {
        let values = Dictionary(uniqueKeysWithValues: models.compactMap { row in possible(row.value, variable).map { (row.model, $0) } })
        let nws = possible(nws, variable)
        guard let reach = limits(variable)?.reach else { return (values, nws) }
        var own = Array(Set(values.filter { noaaFamily.contains($0.key) && $0.key != .bestMatch }.values))
        own += values.filter { !noaaFamily.contains($0.key) }.values
        if let nws { own.append(nws) }
        if let best = values[.bestMatch], !own.contains(best) { own.append(best) }
        guard own.count >= 3 else { return (values, nws) }
        own.sort()
        let middle = (own[(own.count - 1) / 2] + own[own.count / 2]) / 2
        func isNear(_ value: Double) -> Bool { abs(value - middle) <= reach }
        guard own.filter(isNear).count * 2 > own.count else { return (values, nws) }
        return (values.filter { isNear($0.value) }, nws.flatMap { isNear($0) ? $0 : nil })
    }

    /// Direction of Σ weight·speed·(sin θ, cos θ), θ clockwise from north.
    /// Same samples and weights as the wind-speed blend (`dedupedFamily`, then NWS).
    /// Under 0.5 km/h, or fewer than two directional samples, returns `fallback` (best_match).
    /// Never NaN. Result is in [0, 360).
    static func vectorWindDirection(
        speeds: [(model: ForecastModel, value: Double?, weight: Double)],
        directions: [ForecastModel: Double?],
        bestMatchIsCopy: Bool,
        nwsSpeed: Double?,
        nwsDirection: Double?,
        nwsWeight: Double,
        fallback: Double?
    ) -> Double? {
        struct Row {
            var speed: Double?
            var direction: Double?
            var weight: Double
        }
        var rows: [Row] = []
        var familyIndex: [Double: Int] = [:]
        for var sample in speeds {
            let direction = directions[sample.model] ?? nil
            if sample.model == .bestMatch && bestMatchIsCopy { sample.weight = 0 }
            if noaaFamily.contains(sample.model), sample.model != .bestMatch || bestMatchIsCopy, let speed = sample.value {
                if let j = familyIndex[speed] {
                    // The merged vote keeps the larger weight. A model with no direction column
                    // (request A does not ask for one; only best_match and NWS do) must not erase
                    // the direction already paired with this speed.
                    if sample.weight > rows[j].weight {
                        rows[j].weight = sample.weight
                        if let direction { rows[j].direction = direction }
                    }
                    continue
                }
                familyIndex[speed] = rows.count
            }
            rows.append(Row(speed: sample.value, direction: direction, weight: sample.weight))
        }
        if let nwsSpeed {
            rows.append(Row(speed: nwsSpeed, direction: nwsDirection, weight: nwsWeight))
        }

        var east = 0.0, north = 0.0, weightSum = 0.0
        var directional = 0
        for row in rows {
            guard let speed = row.speed, let direction = row.direction,
                  speed.isFinite, direction.isFinite, row.weight > 0 else { continue }
            let radians = direction * .pi / 180
            let eastUnit = sin(radians), northUnit = cos(radians)
            guard eastUnit.isFinite, northUnit.isFinite else { continue }
            east += row.weight * speed * eastUnit
            north += row.weight * speed * northUnit
            weightSum += row.weight
            directional += 1
        }
        let kept = normalizeDegrees(fallback)
        guard directional >= 2, weightSum > 0, east.isFinite, north.isFinite else { return kept }
        let resultant = hypot(east, north) / weightSum
        guard resultant.isFinite, resultant >= 0.5 else { return kept }
        return normalizeDegrees(atan2(east, north) * 180 / .pi)
    }

    /// Compass degrees in [0, 360). Nil when the input is missing or not finite.
    static func normalizeDegrees(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        var degrees = value.truncatingRemainder(dividingBy: 360)
        if degrees < 0 { degrees += 360 }
        if degrees >= 360 || degrees < 1e-9 || abs(degrees - 360) < 1e-9 { return 0 }
        return degrees
    }

    // MARK: Hourly

    /// - Parameters:
    ///   - weights: learned per-location multipliers on the base weights (`.neutral` = fixed weights).
    ///   - minutely: the 15-minute nowcast; blended into precipitation for the next ~3 h, in the lower 48 only.
    ///   - inCONUS: whether the place is in the lower 48 (see `nowcastShare`). Nil goes by the reply's
    ///     coordinate. The forecast path passes the saved place's own answer, which also knows its country.
    public static func blendHourly(openMeteo om: OpenMeteoResponse, nwsHourly: [NWSPeriod],
                                   now: Date, weights learned: BlendWeights = .neutral,
                                   minutely: [MinutelyPrecipitation] = [],
                                   iconMinPoP: Double = hourlyPrecipitationIconMinPoP,
                                   inCONUS: Bool? = nil) -> [HourlyForecast] {
        let times = om.hourlyTimes
        guard !times.isEmpty else { return [] }
        let coordinate = Coordinate(latitude: om.latitude, longitude: om.longitude)
        let nowcastCounts = inCONUS ?? coordinate.isInCONUS
        let models = om.modelsWithData
        let nwsByHour = Dictionary(nwsHourly.map { (hourKey($0.startTime), $0) }, uniquingKeysWith: { a, _ in a })
        // Open-Meteo's precipitation fields at time T cover the *preceding* hour (T-1, T]; the NWS hourly
        // period covering that same hour is the one that *ends* at T. Instantaneous values (temperature,
        // wind, humidity) pair with the period starting at T as before.
        let nwsByEndHour = Dictionary(nwsHourly.map { (hourKey($0.endTime), $0) }, uniquingKeysWith: { a, _ in a })

        func col(_ v: String, _ m: ForecastModel) -> [Double?] { (om.hourlyColumn(v, model: m) ?? []).map { possible($0, v) } }
        func at(_ c: [Double?], _ i: Int) -> Double? { i < c.count ? c[i] : nil }
        func modelValue(_ c: [Double?], _ i: Int, _ m: ForecastModel, _ variable: String) -> Double? {
            ignores(m, variable) ? nil : at(c, i)
        }

        // Pre-extract columns once.
        let variables = ["temperature_2m", "apparent_temperature", "precipitation_probability", "precipitation",
                         "weather_code", "is_day", "uv_index", "wind_speed_10m", "wind_direction_10m",
                         "relative_humidity_2m", "dew_point_2m", "pressure_msl", "visibility", "wind_gusts_10m", "snowfall"]
        var columns: [ForecastModel: [String: [Double?]]] = [:]
        for m in models { columns[m] = Dictionary(uniqueKeysWithValues: variables.map { ($0, col($0, m)) }) }
        // Per variable: is best_match just GFS/HRRR (US), or an independent model (elsewhere)?
        var bestMatchCopy: [String: Bool] = [:]
        for v in variables {
            bestMatchCopy[v] = bestMatchIsCopy(columns[.bestMatch]?[v] ?? [],
                                               of: [ForecastModel.gfs, .hrrr].filter { !ignores($0, v) }.map { columns[$0]?[v] ?? [] })
        }
        // The rain chance is tested on its own, against every model: outside the lower 48 best_match hands back
        // another model's chance (ECMWF's in Alaska) under a temperature that is nobody else's.
        let chanceTwins = bestMatchChanceTwins(columns[.bestMatch]?[hourlyChance] ?? [],
                                               among: chanceVoters(models).map { ($0, columns[$0]?[hourlyChance] ?? []) })

        var result: [HourlyForecast] = []
        result.reserveCapacity(times.count)

        for (i, time) in times.enumerated() {
            let lead = max(0, time.timeIntervalSince(now) / 3600)
            let nws = nwsByHour[hourKey(time)]
            let nwsPrecip = nwsByEndHour[hourKey(time)]

            func w(_ source: Source, _ variable: String) -> Double {
                weight(source, variable: variable, leadHours: lead, coordinate: coordinate)
                    * learned.multiplier(variable: variable, VerificationSource(source), leadHours: lead)
            }
            func isCopy(_ variable: String) -> Bool { (bestMatchCopy[variable] ?? false) && (bestMatchCopy["temperature_2m"] ?? false) }
            /// Every source's value for this hour, a missing one in place of a number that can't be right.
            func inputs(_ variable: String, nwsValue: Double?) -> (models: [(model: ForecastModel, value: Double?, weight: Double)], nws: Double?) {
                let kept = believable(variable, models.map { ($0, modelValue(columns[$0]?[variable] ?? [], i, $0, variable)) }, nws: nwsValue)
                return (models.map { ($0, kept.models[$0], w(.model($0), variable)) }, kept.nws)
            }
            func samples(_ variable: String, nwsValue: Double? = nil) -> [(value: Double?, weight: Double)] {
                var input = inputs(variable, nwsValue: nwsValue)
                if variable == hourlyChance { input.models = chanceCountedOnce(input.models, twins: chanceTwins) }
                var s = dedupedFamily(input.models, bestMatchIsCopy: isCopy(variable))
                if let nws = input.nws { s.append((nws, w(.nws, variable))) }
                return s
            }

            let tempSamples = samples("temperature_2m", nwsValue: nws?.temperatureC)
            guard let temp = weightedMean(tempSamples) else { continue }
            let temps = tempSamples.compactMap(\.value)
            let spread = temps.count > 1 ? (temps.max()! - temps.min()!) : nil

            let popSamples = samples(hourlyChance, nwsValue: nwsPrecip?.probabilityOfPrecipitation)
            var pop = weightedMean(popSamples)
            let pops = popSamples.compactMap(\.value)
            let popSpread = pops.count > 1 ? pops.max()! - pops.min()! : nil
            var precip = weightedMean(samples("precipitation"))
            // Short range: lean on the 15-minute nowcast for the hour ending at `time`.
            // `time` ends the hour; the hour under way (start before now) counts as lead 0.
            let share = time > now ? nowcastShare(leadHours: max(0, time.timeIntervalSince(now) / 3600 - 1),
                                                  inCONUS: nowcastCounts) : 0
            if share > 0 {
                let quarter = minutely.filter { $0.time > time.addingTimeInterval(-3600) && $0.time <= time }
                if quarter.count >= 3 {
                    let sum = quarter.map(\.precipitation).reduce(0, +)
                    precip = (precip ?? sum) * (1 - share) + sum * share
                    let wetQuarters = Double(quarter.filter { $0.precipitation >= Nowcast.threshold }.count) / Double(quarter.count)
                    let nowcastPop = sum >= 0.2 ? 70 + 25 * wetQuarters : (sum > 0 ? 35 : 5)
                    pop = (pop ?? nowcastPop) * (1 - share) + nowcastPop * share
                }
            }

            let rawCode = modelWeatherCode(hour: i, leadHours: lead, models: models) { columns[$0]?["weather_code"] ?? [] }
            let isDay = (models.lazy.compactMap { at(columns[$0]?["is_day"] ?? [], i) }.first ?? 1) >= 1
            let snow = weightedMean(samples("snowfall"))
            let code = hourlyIcon(modelCode: rawCode, precipitationProbability: pop, precipitation: precip,
                                  snowfall: snow, temperature: temp, leadHours: lead, iconMinPoP: iconMinPoP)

            // Same speed samples and weights as wind speed. Direction comes only from best_match:
            // request A does not ask for wind_direction, and the pair split drops every per-model
            // direction column, so a full fixture and the merged pair must see the same column.
            // NWS, when the hour has one, is the second sample.
            func blendedWindDirection() -> Double? {
                let variable = "wind_speed_10m"
                let input = inputs(variable, nwsValue: nws?.windSpeedKmh)
                let bestMatchDirection = at(columns[.bestMatch]?["wind_direction_10m"] ?? [], i)
                var directions: [ForecastModel: Double?] = [:]
                directions[.bestMatch] = bestMatchDirection
                return Self.vectorWindDirection(
                    speeds: input.models, directions: directions, bestMatchIsCopy: isCopy(variable),
                    nwsSpeed: input.nws, nwsDirection: nws?.windDirection,
                    nwsWeight: w(.nws, variable), fallback: bestMatchDirection)
            }

            // The gust is blended from the models alone and the wind from the models and NWS, so the mean
            // gust can come out under the mean wind. Clamped here, once, for everything that reads the hour.
            let windSpeed = weightedMean(samples("wind_speed_10m", nwsValue: nws?.windSpeedKmh))
            let windGust = Self.gustAtLeastWind(weightedMean(samples("wind_gusts_10m")), wind: windSpeed)
            result.append(HourlyForecast(
                time: time, temperature: temp,
                apparentTemperature: weightedMean(samples("apparent_temperature")),
                precipitationProbability: pop.map { min(100, max(0, $0)) },
                precipitation: precip,
                weatherCode: code, isDay: isDay,
                uvIndex: weightedMean(samples("uv_index")),
                windSpeed: windSpeed,
                windDirection: blendedWindDirection(),
                humidity: weightedMean(samples("relative_humidity_2m", nwsValue: nws?.relativeHumidity)),
                temperatureSpread: spread,
                dewPoint: weightedMean(samples("dew_point_2m")),
                pressure: weightedMean(samples("pressure_msl")),
                visibility: weightedMean(samples("visibility")),
                windGust: windGust))
            result[result.count - 1].precipitationProbabilitySpread = popSpread
            result[result.count - 1].snowfall = snow.map { max(0, $0) }
        }
        return result
    }

    /// The model's own weather code for an hour, before it is made to agree with the blended numbers.
    /// Categorical: HRRR in its sweet spot, else best_match, else first model with data.
    /// RRFS is left out: its convective coverage runs wet, so its weather code does not set the icon.
    static func modelWeatherCode(hour i: Int, leadHours lead: Double, models: [ForecastModel],
                                 codes: (ForecastModel) -> [Double?]) -> Int {
        let codeModels = models.filter { $0 != .rrfs }
        let codeOrder: [ForecastModel] = lead <= 18 ? [.hrrr, .bestMatch] + codeModels : [.bestMatch] + codeModels
        for model in codeOrder {
            let column = codes(model)
            if i < column.count, let code = column[i] { return Int(code) }
        }
        return 3
    }

    /// One hour's icon: the model's code made to agree with the hour's numbers (`reconcile`), then rain or
    /// snow from the blended amounts (`precipitationType`).
    static func hourlyIcon(modelCode: Int, precipitationProbability pop: Double?, precipitation: Double?,
                           snowfall: Double?, temperature: Double, leadHours: Double, iconMinPoP: Double) -> Int {
        precipitationType(reconcile(code: modelCode, precipitationProbability: pop, precipitation: precipitation,
                                    temperature: temperature, leadHours: leadHours, iconMinPoP: iconMinPoP),
                          snowfall: snowfall, precipitation: precipitation, temperature: temperature)
    }

    /// Decides every hour's icon again, from the model's own code and the hour's numbers as they are now.
    ///
    /// `blendHourly` settles the icons on the chance it blended. When that chance is then calibrated, the
    /// number under the icon moves and the icon didn't: Fairbanks showed rain on a third as many hours as were
    /// wet, Los Angeles on half as many again. Run this after the calibration and before anything else
    /// touches the hours. It starts from the model's code, not from the icon already there, so an hour whose
    /// chance fell loses a rain icon the first pass gave it and gets its own sky back, and an hour whose
    /// chance rose keeps the kind of rain the model named. Hours whose numbers haven't changed keep their icon.
    public static func reconcileIcons(_ hourly: inout [HourlyForecast], openMeteo om: OpenMeteoResponse, now: Date,
                                      iconMinPoP: Double = hourlyPrecipitationIconMinPoP) {
        let models = om.modelsWithData
        var codes: [ForecastModel: [Double?]] = [:]
        for model in models {
            codes[model] = (om.hourlyColumn("weather_code", model: model) ?? []).map { possible($0, "weather_code") }
        }
        var hourOf: [Date: Int] = [:]
        for (i, time) in om.hourlyTimes.enumerated() where hourOf[time] == nil { hourOf[time] = i }
        for h in hourly.indices {
            guard let i = hourOf[hourly[h].time] else { continue }
            let lead = max(0, hourly[h].time.timeIntervalSince(now) / 3600)
            hourly[h].weatherCode = hourlyIcon(
                modelCode: modelWeatherCode(hour: i, leadHours: lead, models: models) { codes[$0] ?? [] },
                precipitationProbability: hourly[h].precipitationProbability,
                precipitation: hourly[h].precipitation, snowfall: hourly[h].snowfall,
                temperature: hourly[h].temperature, leadHours: lead, iconMinPoP: iconMinPoP)
        }
    }

    /// Makes the categorical icon agree with the blended numbers.
    /// * precip icon but the chance is below the printed cutoff (20 %), or unlikely and dry → cloudy
    /// * dry icon (not fog) but the chance is at least `hourlyPrecipitationIconMinPoP` → rain / snow.
    ///   When `leadHours` is ≤ `nearTermPrecipIconMaxLeadHours`, that promote also needs radar echo
    ///   near the pin or blended amount ≥ `nearTermPrecipIconMinAmount`. A nil lead keeps the PoP-only rule.
    /// * snow icon but the temperature is above ~37 °F → the matching rain icon
    public static func reconcile(code: Int, precipitationProbability pop: Double?, precipitation: Double?,
                                 temperature: Double,
                                 leadHours: Double? = nil,
                                 radarEchoNearPin: Bool? = nil,
                                 iconMinPoP: Double = hourlyPrecipitationIconMinPoP) -> Int {
        let condition = WeatherCondition(wmoCode: code)
        let p = pop ?? 0, amount = precipitation ?? 0
        // Dropdown review: a precipitation icon needs a chance the row prints (`HourlyDisplay.popCutoff`),
        // whatever one model's amount says. Before, 15 % + 0.1 mm kept a rain icon with no % under it.
        if condition.isPrecipitation, let pop, pop.rounded() < Double(HourlyDisplay.popCutoff) { return 3 }
        if condition.isPrecipitation, p < 25, amount < 0.05 { return 3 }
        // NT1+NT2: lead ≤ 3 h does not promote on PoP alone. Nil lead and lead > 3 h stay PoP-only (PR #33).
        let nearTerm = leadHours.map { $0 <= nearTermPrecipIconMaxLeadHours } ?? false
        let nearTermAffirmed = radarEchoNearPin == true || amount >= nearTermPrecipIconMinAmount
        if !condition.isPrecipitation, condition.category != .fog, p >= iconMinPoP,
           !nearTerm || nearTermAffirmed {
            if temperature <= 0 { return amount >= 1 ? 73 : 71 }
            return amount >= 4 ? 65 : (amount >= 1 ? 63 : 61)
        }
        return rainIfWarm(code, temperature: temperature)
    }

    /// Above this (°C, ~37 °F) snow is shown as rain: it can't plausibly be snowing at the surface.
    public static let snowToRainAbove = 2.8
    /// At or above this hourly rain chance (%), a dry non-fog code may promote to a precipitation icon.
    /// The chance is the one the row shows: the blend's, or the calibrated one where a city has a curve
    /// (`reconcileIcons`). One cutoff for both. Against what fell, 35 on the shown chance scored best
    /// (CSI 0.461, a tenth too many icon hours); 40 gave 0.456 and a few too few.
    public static let hourlyPrecipitationIconMinPoP = 35.0
    /// Lead (hours) at or below which dry→precip promote needs radar echo OR short-range amount.
    public static let nearTermPrecipIconMaxLeadHours = 3.0
    /// Minimum blended precipitation (mm) to promote a dry hourly icon when lead ≤ `nearTermPrecipIconMaxLeadHours`
    /// and radar echo is not affirmed. Restores the 0.2 mm gate dropped in PR #33, **near-term only**.
    public static let nearTermPrecipIconMinAmount = 0.2
    /// Below this blended daily rain chance (%) the daily icon never shows precipitation.
    public static let dailyPrecipitationIconMinPoP = 30.0

    /// Rain vs. snow from the blended amounts (T13): Open-Meteo's snowfall is cm of snow, 7 cm ≈ 10 mm of
    /// water. When most of the precipitation falls as snow (and it's cold enough), a rain icon becomes
    /// the matching snow icon; when almost none does, a snow icon becomes rain. Thunder and freezing
    /// rain are left alone.
    public static func precipitationType(_ code: Int, snowfall: Double?, precipitation: Double?, temperature: Double) -> Int {
        guard let snow = snowfall, let water = precipitation, water > 0.05 else { return code }
        let snowShare = min(1, snow * 10 / 7 / water)
        if snowShare >= 0.6, temperature <= snowToRainAbove {
            switch code {
            case 51, 53, 61: return 71
            case 55, 63: return 73
            case 65: return 75
            case 80: return 85
            case 81, 82: return 86
            default: return code
            }
        }
        if snowShare < 0.2, temperature > 0.5 { return rainIfWarm(code, temperature: .infinity) }
        return code
    }

    /// Maps snow codes to the equivalent rain code when it's too warm for snow.
    public static func rainIfWarm(_ code: Int, temperature: Double) -> Int {
        guard temperature > snowToRainAbove else { return code }
        switch code {
        case 71, 77: return 61
        case 73: return 63
        case 75: return 65
        case 85: return 80
        case 86: return 81
        default: return code
        }
    }

    /// Final daily icon: the candidate code (from NWS wording, the blended hours or a model), reconciled with
    /// the blended numbers; precipitation needs at least `dailyPrecipitationIconMinPoP` blended rain chance,
    /// otherwise `dryFallback` (the sky part of the NWS wording, else Partly Cloudy) is shown.
    public static func dailyIcon(code: Int, dryFallback: Int?, precipitationProbability pop: Double?,
                                 precipitation: Double?, temperature: Double) -> Int {
        // Below the daily cutoff a precipitation code goes to the dry fallback (before `reconcile`, whose
        // own 20 % cutoff would otherwise turn it into plain cloudy first).
        if WeatherCondition(wmoCode: code).isPrecipitation, (pop ?? 0) < dailyPrecipitationIconMinPoP {
            return rainIfWarm(dryFallback ?? 2, temperature: temperature)
        }
        var c = reconcile(code: code, precipitationProbability: pop, precipitation: precipitation, temperature: temperature)
        if WeatherCondition(wmoCode: c).isPrecipitation, (pop ?? 0) < dailyPrecipitationIconMinPoP {
            c = dryFallback ?? 2
        }
        return rainIfWarm(c, temperature: temperature)
    }

    /// Representative code for a day from its blended daytime hours (7 AM–7 PM local): the most common
    /// precipitation code when at least 3 daytime hours are wet, else the most common dry code.
    /// `from` nil uses every daytime hour. When set (day 0), only hours at or after the start of that
    /// hour count; if none of those fall in 7 AM–7 PM, the remaining hours of the day are used instead.
    public static func dominantCode(_ hours: [HourlyForecast], timeZone: TimeZone, from: Date? = nil) -> Int? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let pool: [HourlyForecast]
        if let from {
            let cutoff = cal.dateInterval(of: .hour, for: from)?.start ?? from
            let remaining = hours.filter { $0.time >= cutoff }
            let daytime = remaining.filter { (7...19).contains(cal.component(.hour, from: $0.time)) }
            pool = daytime.isEmpty ? remaining : daytime
        } else {
            pool = hours.filter { (7...19).contains(cal.component(.hour, from: $0.time)) }
        }
        guard !pool.isEmpty else { return nil }
        func mode(_ codes: [Int]) -> Int? {
            let counts = Dictionary(codes.map { ($0, 1) }, uniquingKeysWith: +)
            return counts.max { a, b in a.value == b.value ? a.key < b.key : a.value < b.value }?.key
        }
        let wet = pool.map(\.weatherCode).filter { WeatherCondition(wmoCode: $0).isPrecipitation }
        if wet.count >= 3 { return mode(wet) }
        return mode(pool.map(\.weatherCode).filter { !WeatherCondition(wmoCode: $0).isPrecipitation })
    }

    // MARK: Daily

    /// - Parameter hourly: the blended hourly forecast. It supplies the daily icon when NWS wording
    ///   names no code and the day has at least six daytime hours, and it reconciles a full local
    ///   day's high and low with the hourly curve after that icon is chosen.
    /// - Parameter now: when set, the local day containing `now` scores rain chance and the icon
    ///   from the start of the current hour onward. Nil keeps the whole-day window.
    /// - Parameter iconOnShownChance: decide a day's icon on the chance its row will show, which
    ///   `raiseDailyChances` lifts to the wettest hour's, and not on the blended daily chance alone. For hours
    ///   whose chance has been calibrated: where that raises them past the daily blend, the blend would take
    ///   the rain icon off a day whose hours all carry one. The chance in the result is still the blend's.
    public static func blendDaily(openMeteo om: OpenMeteoResponse, nwsPeriods: [NWSPeriod],
                                  timeZone: TimeZone, weights learned: BlendWeights = .neutral,
                                  hourly: [HourlyForecast] = [], now: Date? = nil,
                                  iconOnShownChance: Bool = false) -> [DailyForecast] {
        let days = om.dailyTimes
        guard !days.isEmpty else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let models = om.modelsWithData

        // NWS: daytime period starting on day D → high(D); night period *ending* on D → low(D).
        // A night's low happens near its end (early morning), so "Tonight" (6 PM D-1 → 6 AM D) and the
        // "Overnight" period NWS issues after midnight (≈ 2–6 AM D) both belong to D.
        // Evening periods starting on D ("Tonight") are kept separately for D's rain chance when D has no
        // daytime period left (forecast issued in the evening).
        var nwsHigh: [Date: NWSPeriod] = [:], nwsNight: [Date: NWSPeriod] = [:], nwsEvening: [Date: NWSPeriod] = [:]
        for p in nwsPeriods {
            if p.isDaytime {
                let d = calendar.startOfDay(for: p.startTime)
                nwsHigh[d] = nwsHigh[d] ?? p
            } else {
                let d = calendar.startOfDay(for: p.endTime.addingTimeInterval(-1))
                nwsNight[d] = nwsNight[d] ?? p
                if calendar.component(.hour, from: p.startTime) >= 12 {
                    let start = calendar.startOfDay(for: p.startTime)
                    nwsEvening[start] = nwsEvening[start] ?? p
                }
            }
        }
        let coordinate = Coordinate(latitude: om.latitude, longitude: om.longitude)

        func col(_ v: String, _ m: ForecastModel) -> [Double?] { (om.dailyColumn(v, model: m) ?? []).map { possible($0, v) } }
        func at(_ c: [Double?], _ i: Int) -> Double? { i < c.count ? c[i] : nil }
        func modelValue(_ v: String, _ m: ForecastModel, _ i: Int) -> Double? { ignores(m, v) ? nil : at(col(v, m), i) }
        // Model rain chance for D from the hourly data for 6 AM → midnight: Open-Meteo's daily maximum
        // also covers midnight → 6 AM, i.e. the tail of the *previous* evening's rain (the same leak as
        // NWS night periods). Falls back to the daily maximum where hourly data doesn't cover the day.
        let hourTimes = om.hourlyTimes
        func maxInWindow(_ column: [Double?], after start: Date, through end: Date) -> Double? {
            guard let first = hourTimes.firstIndex(where: { $0 > start }) else { return nil }
            var best: Double?
            for k in first..<min(hourTimes.count, column.count) where hourTimes[k] <= end {
                if let v = possible(column[k], "precipitation_probability") { best = max(best ?? v, v) }
            }
            return best
        }
        // Model rain chance for one day. `start` is exclusive (the value at T covers (T−1, T]).
        func daytimePoP(_ m: ForecastModel, _ day: Date) -> Double? {
            guard !ignores(m, "precipitation_probability"),
                  let column = om.hourlyColumn("precipitation_probability", model: m) else { return nil }
            guard let six = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: day),
                  let end = calendar.date(byAdding: .day, value: 1, to: day),
                  hourTimes.last.map({ $0 >= end }) == true
            else { return nil }
            var start = six
            // Day 0 only: drop hours that have already ended. An empty remainder keeps 6 AM → midnight.
            if let now, calendar.isDate(now, inSameDayAs: day) {
                let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
                let shifted = max(six, hourStart)
                if hourTimes.contains(where: { $0 > shifted && $0 <= end }) { start = shifted }
            }
            return maxInWindow(column, after: start, through: end)
        }
        func baseDailyWeight(_ m: ForecastModel, _ dayIndex: Int, _ kind: BlendWeights.Kind) -> Double {
            let lead = Double(dayIndex) * 24 + 12
            if m == .hrrr {
                // Wind and precip keep today's step (3 / 1 / 0). Temperature uses the 12 h → 30 h curve
                // at this day's representative lead.
                if kind == .temperature { return hrrrTemperatureWeight(leadHours: lead) }
                return dayIndex == 0 ? 3.0 : (dayIndex == 1 ? 1.0 : 0)
            }
            if m == .rrfs {
                return kind == .rain ? rrfsPrecipitationWeight : rrfsWeight
            }
            if m == .icon {
                if kind == .temperature, coordinate.isLikelyInNWSCoverage { return 1.5 }
                if kind == .wind, isSmallIslandWindGate(coordinate) { return 6.0 }
            }
            return weight(.model(m), leadHours: lead)
        }
        // Day 0 is scored like the 6–24 h bucket, day 1 like day 2, later days like day 3+.
        func learnedLead(_ dayIndex: Int) -> Double { dayIndex == 0 ? 12 : Double(dayIndex) * 24 + 12 }
        func dailyWeight(_ m: ForecastModel, _ dayIndex: Int, _ kind: BlendWeights.Kind = .temperature) -> Double {
            baseDailyWeight(m, dayIndex, kind) * learned.multiplier(kind, VerificationSource(m), leadHours: learnedLead(dayIndex))
        }
        var copyCache: [String: Bool] = [:]
        func columnCopy(_ v: String) -> Bool {
            if let c = copyCache[v] { return c }
            let c = bestMatchIsCopy(col(v, .bestMatch), of: [ForecastModel.gfs, .hrrr].filter { !ignores($0, v) }.map { col(v, $0) })
            copyCache[v] = c
            return c
        }
        // Temperature decides whether best_match *is* GFS/HRRR (a continuous value can't match for days by
        // chance); rain columns full of 0 mm in a dry spell would otherwise look like a copy outside the US
        // (Code Reviewer batch 4, M4).
        func bmCopy(_ v: String) -> Bool { columnCopy(v) && columnCopy("temperature_2m_max") && columnCopy("temperature_2m_min") }
        // The rain chance goes by its own column (`bestMatchChanceTwins`). A model's chance for a day is the peak
        // of its hourly chances, so best_match repeats a model's day wherever it repeats that model's hours.
        func hourlyChances(_ m: ForecastModel) -> [Double?] {
            (om.hourlyColumn(hourlyChance, model: m) ?? []).map { possible($0, hourlyChance) }
        }
        let chanceTwins = bestMatchChanceTwins(hourlyChances(.bestMatch),
                                               among: chanceVoters(models).map { ($0, hourlyChances($0)) })
        func firstValue(_ v: String, _ i: Int) -> Double? {
            var order: [ForecastModel] = [.bestMatch] + models
            if v == "weather_code" { order.removeAll { $0 == .rrfs } }
            return order.lazy.compactMap { at(col(v, $0), i) }.first
        }

        var result: [DailyForecast] = []
        for (i, rawDay) in days.enumerated() {
            let day = calendar.startOfDay(for: rawDay)
            let highP = nwsHigh[day]
            let lowP = nwsNight[day]
            let nwsW = weight(.nws, leadHours: Double(i) * 24) * learned.multiplier(.temperature, .nws, leadHours: learnedLead(i))
            let nwsRainW = weight(.nws, leadHours: Double(i) * 24) * learned.multiplier(.rain, .nws, leadHours: learnedLead(i))

            func samples(_ v: String, _ from: [ForecastModel], _ values: [ForecastModel: Double],
                         _ kind: BlendWeights.Kind) -> [(value: Double?, weight: Double)] {
                dedupedFamily(from.map { (model: $0, value: values[$0], weight: dailyWeight($0, i, kind)) }, bestMatchIsCopy: bmCopy(v))
            }
            let highOf = believable("temperature_2m_max", models.map { ($0, modelValue("temperature_2m_max", $0, i)) }, nws: highP?.temperatureC)
            let lowOf = believable("temperature_2m_min", models.map { ($0, modelValue("temperature_2m_min", $0, i)) }, nws: lowP?.temperatureC)
            var highs = samples("temperature_2m_max", models, highOf.models, .temperature)
            if let h = highOf.nws { highs.append((h, nwsW)) }
            var lows = samples("temperature_2m_min", models, lowOf.models, .temperature)
            if let l = lowOf.nws { lows.append((l, nwsW)) }
            var pops = dedupedFamily(chanceCountedOnce(models.map { m in
                (model: m, value: daytimePoP(m, day) ?? modelValue("precipitation_probability_max", m, i),
                 weight: dailyWeight(m, i, .rain))
            }, twins: chanceTwins), bestMatchIsCopy: bmCopy("precipitation_probability_max"))
            // NWS rain chance for D: the daytime period's. The night that *ended* on D (mostly the evening
            // before) must not leak into D. With no daytime period left, use tonight's (starting on D).
            let nwsPop = highP?.probabilityOfPrecipitation ?? (highP == nil ? nwsEvening[day]?.probabilityOfPrecipitation : nil)
            if let nwsPop { pops.append((nwsPop, nwsRainW)) }
            // HRRR's daily sum covers only part of the day (its run ends at ~48 h). RRFS overpredicts
            // heavy rain, and an 84 h run can end mid-day, so neither sum is used.
            func daySamples(_ v: String, _ kind: BlendWeights.Kind, without left: Set<ForecastModel>) -> [(value: Double?, weight: Double)] {
                let from = models.filter { !left.contains($0) }
                return samples(v, from, believable(v, from.map { ($0, modelValue(v, $0, i)) }).models, kind)
            }
            let sums = daySamples("precipitation_sum", .rain, without: [.hrrr, .rrfs])
            let snowSums = daySamples("snowfall_sum", .rain, without: [.hrrr, .rrfs])

            guard var high = weightedMean(highs), var low = weightedMean(lows) else { continue }
            if low > high { swap(&low, &high) }
            let highValues = highs.compactMap(\.value)
            let pop = weightedMean(pops)
            let sum = weightedMean(sums)
            let snowSum = weightedMean(snowSums).map { max(0, $0) }
            // Icon before the high/low clamp, so snow/rain typing keeps the unclamped mean.
            // NWS wording wins when it names a code. Otherwise the blended daytime hours, once the day
            // has at least six of them; the model's worst-hour code is only the last resort.
            // On the local day of `now`, the icon uses hours from the start of the current hour on.
            let rawCode = Int(firstValue("weather_code", i) ?? 3)
            var candidate = rawCode, dryFallback: Int?
            let nwsText = highP.flatMap { WeatherCondition.nwsCodes($0.shortForecast) }
            let dayHours = DailyForecast(date: day, weatherCode: rawCode, high: 0, low: 0)
                .hours(from: hourly, timeZone: timeZone)
            let daytimeCount = dayHours.filter { (7...19).contains(calendar.component(.hour, from: $0.time)) }.count
            var iconFrom: Date?
            if let now, calendar.isDate(now, inSameDayAs: day) { iconFrom = now }
            if let nwsText, let c = nwsText.precipitation ?? nwsText.sky {
                candidate = c
                dryFallback = nwsText.sky
            } else if daytimeCount >= 6,
                      let c = dominantCode(dayHours, timeZone: timeZone, from: iconFrom) {
                candidate = c
            }
            let iconTemperature = (high + low) / 2
            var iconPop = pop
            if iconOnShownChance, let wettest = wettestHourChance(of: day, hourly: hourly, calendar: calendar, now: now),
               wettest > pop ?? 0 {
                iconPop = wettest
            }
            let icon = dailyIcon(code: candidate, dryFallback: dryFallback, precipitationProbability: iconPop,
                                 precipitation: sum, temperature: iconTemperature)
            // Rain vs. snow from the blended amounts, unless the NWS forecaster already named the type.
            let code = nwsText == nil ? precipitationType(icon, snowfall: snowSum, precipitation: sum,
                                                          temperature: iconTemperature) : icon
            // A full local day (23, 24, or 25 hours) expands to the hourly curve. Partial days stay put.
            let dayStart = calendar.startOfDay(for: day)
            if let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) {
                let expectedHours = Int((dayEnd.timeIntervalSince(dayStart) / 3600).rounded())
                var seenHours = Set<TimeInterval>()
                var dayTemps: [Double] = []
                for hour in hourly where hour.time >= dayStart && hour.time < dayEnd && hour.temperature.isFinite {
                    guard let hourStart = calendar.dateInterval(of: .hour, for: hour.time)?.start else { continue }
                    seenHours.insert(hourStart.timeIntervalSince1970)
                    dayTemps.append(hour.temperature)
                }
                if seenHours.count == expectedHours, let hourlyMax = dayTemps.max(), let hourlyMin = dayTemps.min() {
                    high = max(high, hourlyMax)
                    low = min(low, hourlyMin)
                    if low > high { swap(&low, &high) }
                }
            }

            // One row per distinct NOAA-family forecast (identical columns are the same model).
            var readings: [SourceReading] = []
            var noaaRows: Set<Int> = []
            var family: [Bool] = []
            let bmIsCopy = bmCopy("temperature_2m_max") && bmCopy("temperature_2m_min")
            for m in models {
                // A best_match that is GFS/HRRR carries no weight of its own (it's listed with the model it is).
                let copy = m == .bestMatch && bmIsCopy
                let w = copy ? 0 : dailyWeight(m, i)
                let h = highOf.models[m], l = lowOf.models[m]
                guard w > 0 || copy, h != nil || l != nil else { continue }
                let inFamily = noaaFamily.contains(m) && (m != .bestMatch || bmIsCopy)
                if inFamily,
                   let j = noaaRows.sorted().first(where: { readings[$0].high == h && readings[$0].low == l }) {
                    // The member with the largest weight is named first (it's the weight the blend uses).
                    readings[j].name = w > readings[j].weight ? "\(m.displayName) = \(readings[j].name)"
                                                              : "\(readings[j].name) = \(m.displayName)"
                    readings[j].weight = max(readings[j].weight, w)
                    continue
                }
                if inFamily { noaaRows.insert(readings.count) }
                readings.append(SourceReading(name: m.displayName, high: h, low: l, weight: w))
                family.append(inFamily)
            }
            if highP != nil || lowP != nil {
                readings.append(SourceReading(name: "National Weather Service", high: highOf.nws,
                                              low: lowOf.nws, weight: nwsW))
                family.append(false)
            }
            readings = SourceReading.withShares(readings, family: family)

            // Same NOAA de-dup as highs, and HRRR left out: its daily wind only covers part of the day
            // (the same reason `precipitation_sum` skips it). NWS wind is not a daily input.
            let windSpeedMax = weightedMean(daySamples("wind_speed_10m_max", .wind, without: [.hrrr]))
            let windGustMax = Self.gustAtLeastWind(weightedMean(daySamples("wind_gusts_10m_max", .wind, without: [.hrrr])),
                                                   wind: windSpeedMax)
            var forecast = DailyForecast(
                date: day, weatherCode: code, high: high, low: low,
                precipitationProbability: pop.map { min(100, max(0, $0)) },
                precipitationSum: sum,
                sunrise: firstValue("sunrise", i).map { Date(timeIntervalSince1970: $0) },
                sunset: firstValue("sunset", i).map { Date(timeIntervalSince1970: $0) },
                uvIndexMax: firstValue("uv_index_max", i),
                windSpeedMax: windSpeedMax,
                windGustMax: windGustMax,
                windDirectionDominant: firstValue("wind_direction_10m_dominant", i),
                summary: (highP ?? lowP).map { $0.detailedForecast.isEmpty ? $0.shortForecast : $0.detailedForecast },
                highSpread: highValues.count > 1 ? highValues.max()! - highValues.min()! : nil)
            forecast.sources = readings.sorted { $0.weight > $1.weight }
            forecast.snowfallSum = snowSum
            result.append(forecast)
        }
        return result
    }

    /// Raises a day's rain chance to its wettest hour's. The two are blended apart, and only the hours get the
    /// nowcast and what the app has learned about the city's rain, so a day could say 50% over hours at 82%.
    /// The icon stays: it goes by the forecaster's words and the hours' icons (and, where the hours' chance
    /// has been calibrated, `blendDaily` has already decided it on this raised chance).
    public static func raiseDailyChances(_ daily: inout [DailyForecast], hourly: [HourlyForecast], timeZone: TimeZone, now: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        for i in daily.indices {
            if let wettest = wettestHourChance(of: daily[i].date, hourly: hourly, calendar: calendar, now: now),
               wettest > daily[i].precipitationProbability ?? 0 {
                daily[i].precipitationProbability = wettest
            }
        }
    }

    /// The highest rain chance among a day's hours. A day is 6 AM to midnight here, as in `blendDaily`: Sunday
    /// night's rain mustn't make a dry Monday wet. Today is every hour still ahead.
    static func wettestHourChance(of day: Date, hourly: [HourlyForecast], calendar: Calendar, now: Date?) -> Double? {
        guard let six = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: day),
              let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) else { return nil }
        var start = six
        if let now, calendar.isDate(day, inSameDayAs: now) { start = now }
        // An hour's chance covers the hour that ends then, so the day's last one is midnight's.
        return hourly.filter { $0.time > start && $0.time <= midnight }.compactMap(\.precipitationProbability).max()
    }

    // MARK: Duplicate NOAA columns

    /// Open-Meteo's `best_match` and `gfs_seamless` are HRRR+GFS in the US, so for an hour they often return the
    /// very same number as `gfs_hrrr`. Count one NOAA value once (with the largest of their weights).
    public static let noaaFamily: Set<ForecastModel> = [.hrrr, .bestMatch, .gfs]

    /// - Parameter bestMatchIsCopy: true when best_match's column is GFS/HRRR (see `bestMatchIsCopy(_:of:)`).
    ///   Then it merges with the model it is and the merged vote keeps *that* model's weight, not
    ///   best_match's 2.0 (QA: GFS outweighed ECMWF). False (outside the US) makes best_match an independent
    ///   model that never merges with GFS on coincidentally equal values. Its rain chance is a case of its
    ///   own and is settled before this (`chanceCountedOnce`).
    public static func dedupedFamily(_ s: [(model: ForecastModel, value: Double?, weight: Double)],
                                     bestMatchIsCopy: Bool = true) -> [(value: Double?, weight: Double)] {
        var out: [(value: Double?, weight: Double)] = []
        var familyIndex: [Double: Int] = [:]
        for var x in s {
            if x.model == .bestMatch && bestMatchIsCopy { x.weight = 0 }
            if noaaFamily.contains(x.model), x.model != .bestMatch || bestMatchIsCopy, let v = x.value {
                if let j = familyIndex[v] { out[j].weight = max(out[j].weight, x.weight); continue }
                familyIndex[v] = out.count
            }
            out.append((x.value, x.weight))
        }
        return out
    }

    /// best_match is a copy of GFS/HRRR when every value it has equals one of theirs at the same index
    /// (in the US: 168/168 hours). A few coincidental matches (London rain amounts, mostly 0 mm) don't count.
    public static func bestMatchIsCopy(_ bestMatch: [Double?], of others: [[Double?]]) -> Bool {
        var n = 0
        for (i, value) in bestMatch.enumerated() {
            guard let value else { continue }
            guard others.contains(where: { i < $0.count && $0[i] == value }) else { return false }
            n += 1
        }
        return n >= 3
    }

    /// The hourly rain-chance variable.
    static let hourlyChance = "precipitation_probability"

    /// The models whose rain chance is blended beside best_match's: every one but best_match itself and
    /// those whose chance column isn't their own (`ignores`).
    static func chanceVoters(_ models: [ForecastModel]) -> [ForecastModel] {
        models.filter { $0 != .bestMatch && !ignores($0, hourlyChance) }
    }

    /// How long best_match must give another model's rain chance, hour after hour, before it counts as
    /// following that model, and how many different chances above zero that stretch must hold. Half a day
    /// of the same varying numbers is no accident. A dry spell where everybody says 0 %, or two models both
    /// stuck on 1 % overnight, shows nothing.
    static let chanceTwinMinRun = 12
    static let chanceTwinMinDistinct = 3

    /// The models whose hourly rain chance best_match hands back as its own.
    ///
    /// `bestMatchIsCopy` asks whether best_match is GFS/HRRR, and lets temperature decide. That misses the
    /// chance outside the lower 48, where best_match's chance is another model's under a temperature and a
    /// wind of its own. In Alaska it was ECMWF's in every checked forecast: counted again as a model, it gave
    /// ECMWF's number half the weight in the first three hours, where ECMWF's chance was the worst of the
    /// four. A reply for Paris had ICON's for five days and ECMWF's after that. So the chance column is tested
    /// alone, against each model in turn, for a stretch of `chanceTwinMinRun` hours in a row where the two
    /// are equal and at least `chanceTwinMinDistinct` different chances above zero appear.
    /// `chanceCountedOnce` then drops best_match's vote in the hours where it is one of those models' number.
    public static func bestMatchChanceTwins(_ bestMatch: [Double?],
                                            among others: [(model: ForecastModel, column: [Double?])]) -> Set<ForecastModel> {
        var twins: Set<ForecastModel> = []
        for other in others {
            var run = 0
            var seen: Set<Double> = []
            for (i, value) in bestMatch.enumerated() {
                guard let value else { continue }
                guard i < other.column.count, other.column[i] == value else {
                    run = 0
                    seen.removeAll(keepingCapacity: true)
                    continue
                }
                run += 1
                if value > 0 { seen.insert(value) }
                if run >= chanceTwinMinRun, seen.count >= chanceTwinMinDistinct {
                    twins.insert(other.model)
                    break
                }
            }
        }
        return twins
    }

    /// One hour's or day's rain-chance samples with best_match's number counted once: when it is the number
    /// of a model best_match follows (`bestMatchChanceTwins`), that model's sample stands, with its own
    /// weight, and best_match's is left with none. Where the two differ (the few hours in which best_match
    /// passes from one model to the next) best_match keeps its vote.
    static func chanceCountedOnce(_ samples: [(model: ForecastModel, value: Double?, weight: Double)],
                                  twins: Set<ForecastModel>) -> [(model: ForecastModel, value: Double?, weight: Double)] {
        guard !twins.isEmpty, let own = samples.firstIndex(where: { $0.model == .bestMatch }),
              let value = samples[own].value,
              samples.contains(where: { twins.contains($0.model) && $0.value == value }) else { return samples }
        var counted = samples
        counted[own].weight = 0
        return counted
    }

    /// Open-Meteo's `precipitation_probability_gfs_hrrr` (hourly and daily) is the GFS-family probability
    /// (identical in every hour), not an HRRR product: never use it as an HRRR signal.
    /// `precipitation_probability_ncep_rrfs_conus` is a separate column, but api.open-meteo.com returns
    /// it entirely null (the published variable matrix still leaves RRFS blank; probability is GFS025
    /// and NBM). A null column is not a probability, so RRFS is ignored the same way until that changes.
    static func ignores(_ m: ForecastModel, _ variable: String) -> Bool {
        (m == .hrrr || m == .rrfs) && variable.hasPrefix("precipitation_probability")
    }

    static func hourKey(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 3600) }

    /// The blended temperature at `date`, linearly interpolated between the surrounding blended hours,
    /// with the matching apparent temperature. Used for the headline "now" temperature so it benefits from
    /// the blend and NWS instead of being one model's (Open-Meteo best_match) current value.
    public static func temperature(at date: Date, hourly: [HourlyForecast]) -> (temperature: Double, apparent: Double?)? {
        guard let next = hourly.firstIndex(where: { $0.time >= date }) else { return nil }
        let b = hourly[next]
        if b.time == date || next == 0 {
            guard abs(b.time.timeIntervalSince(date)) <= 3600 else { return nil }
            return (b.temperature, b.apparentTemperature)
        }
        let a = hourly[next - 1]
        let span = b.time.timeIntervalSince(a.time)
        guard span > 0, span <= 2 * 3600 else { return nil }
        let f = date.timeIntervalSince(a.time) / span
        let apparent = a.apparentTemperature.flatMap { x in b.apparentTemperature.map { x + (($0 - x) * f) } }
        return (a.temperature + (b.temperature - a.temperature) * f, apparent)
    }

    /// Header wind, humidity, dew point, pressure and visibility at `date`.
    /// The bracket is the same as `temperature(at:hourly:)`: an exact hour, within an hour of the
    /// first or last row, or a span of at most two hours. Those fields are linear. Wind direction
    /// is the nearer hour's and is never interpolated; a tie keeps the earlier hour.
    /// A nil field stays nil so the caller can keep the single-model current value.
    public static func blendedCurrent(at date: Date, hourly: [HourlyForecast]) -> BlendedNow? {
        func linear(_ a: Double?, _ b: Double?, _ f: Double) -> Double? {
            guard let a, let b else { return nil }
            return a + (b - a) * f
        }
        guard let next = hourly.firstIndex(where: { $0.time >= date }) else { return nil }
        let b = hourly[next]
        if b.time == date || next == 0 {
            guard abs(b.time.timeIntervalSince(date)) <= 3600 else { return nil }
            return BlendedNow(hour: b)
        }
        let a = hourly[next - 1]
        let span = b.time.timeIntervalSince(a.time)
        guard span > 0, span <= 2 * 3600 else { return nil }
        let f = date.timeIntervalSince(a.time) / span
        let nearer = f <= 0.5 ? a : b
        return BlendedNow(
            windSpeed: linear(a.windSpeed, b.windSpeed, f),
            windGust: linear(a.windGust, b.windGust, f),
            windDirection: nearer.windDirection,
            humidity: linear(a.humidity, b.humidity, f),
            dewPoint: linear(a.dewPoint, b.dewPoint, f),
            pressure: linear(a.pressure, b.pressure, f),
            visibility: linear(a.visibility, b.visibility, f))
    }

    /// Blended header at one instant. Nil fields mean "keep the model current".
    public struct BlendedNow: Equatable, Sendable {
        public var windSpeed: Double?
        public var windGust: Double?
        public var windDirection: Double?
        public var humidity: Double?
        public var dewPoint: Double?
        public var pressure: Double?
        public var visibility: Double?

        init(hour: HourlyForecast) {
            self.init(windSpeed: hour.windSpeed, windGust: hour.windGust, windDirection: hour.windDirection,
                      humidity: hour.humidity, dewPoint: hour.dewPoint, pressure: hour.pressure,
                      visibility: hour.visibility)
        }

        init(windSpeed: Double?, windGust: Double?, windDirection: Double?, humidity: Double?,
             dewPoint: Double?, pressure: Double?, visibility: Double?) {
            self.windSpeed = windSpeed
            self.windGust = windGust
            self.windDirection = windDirection
            self.humidity = humidity
            self.dewPoint = dewPoint
            self.pressure = pressure
            self.visibility = visibility
        }
    }
}

public enum Nowcast {
    /// mm per 15 minutes considered "precipitating".
    public static let threshold = 0.1

    /// One rule for "when does rain start / stop", shared by the nowcast line (and so the briefing) and
    /// the rain notification, so they can't disagree (batch 5: the briefing said "in about 30 min" for
    /// rain the notification said starts in 15). Each value covers the 15 minutes *ending* at its time,
    /// so rain in a quarter starts at its beginning.
    static func quarters(_ minutely: [MinutelyPrecipitation], now: Date) -> [MinutelyPrecipitation] {
        minutely.filter { $0.time > now }.sorted { $0.time < $1.time }
    }

    public static func isWet(_ m: MinutelyPrecipitation) -> Bool { m.precipitation >= threshold }

    /// When rain starts: the first of two wet quarters in a row (or one heavier quarter). nil when it's
    /// already raining or no sustained rain is coming.
    public static func rainStart(_ minutely: [MinutelyPrecipitation], now: Date) -> Date? {
        let q = quarters(minutely, now: now)
        guard let first = q.first, !isWet(first) else { return nil }
        for (i, m) in q.enumerated() where isWet(m) {
            let sustained = (i + 1 < q.count && isWet(q[i + 1])) || m.precipitation >= 0.25
            if sustained { return m.time.addingTimeInterval(-15 * 60) }
        }
        return nil
    }

    /// When rain stops: the first dry quarter followed by at least 30 dry minutes (or the end of the
    /// nowcast). nil when it isn't raining now or doesn't stop within the nowcast.
    public static func rainEnd(_ minutely: [MinutelyPrecipitation], now: Date) -> Date? {
        let q = quarters(minutely, now: now)
        guard let first = q.first, isWet(first) else { return nil }
        for (i, m) in q.enumerated() where !isWet(m) {
            if q.dropFirst(i + 1).prefix(2).allSatisfy({ !isWet($0) }) { return m.time.addingTimeInterval(-15 * 60) }
        }
        return nil
    }

    /// The header's condition ("Rain"), checked against the nowcast (dropdown review S3). Open-Meteo's
    /// `current.weather_code` is a model value for the last quarter; when the quarter under way and the
    /// next one are both dry, it isn't raining now (precipitation icon → cloudy), and when both are wet a
    /// dry icon becomes rain, or whatever the next hours' icons show. Without nowcast quarters ahead the code is
    /// left alone.
    public static func reconcileCurrent(code: Int, minutely: [MinutelyPrecipitation], now: Date, temperature: Double,
                                        hours: [(time: Date, code: Int)] = []) -> Int {
        let q = quarters(minutely, now: now)
        guard q.count >= 2 else { return code }
        let condition = WeatherCondition(wmoCode: code)
        if condition.isPrecipitation, !isWet(q[0]), !isWet(q[1]) { return 3 }
        if !condition.isPrecipitation, condition.category != .fog, isWet(q[0]), isWet(q[1]) {
            let falling = WeatherCondition(wmoCode: wetCode(current: code, hours: hours, temperature: temperature, now: now))
            if falling.category == .snow { return falling.isSleet ? 68 : 71 }
            if falling.precipitationWord == "freezing rain" { return 66 }
            return q[0].precipitation >= 1 ? 63 : 61
        }
        return code
    }

    /// The code of what falls: the first wet one from now on, so the words and the symbol agree with the icons
    /// (at 1 °C the temperature alone called snow "rain"). It decides only when no code is wet.
    static func wetCode(current: Int, hours: [(time: Date, code: Int)], temperature: Double, now: Date) -> Int {
        let ahead = hours.filter { $0.time > now && $0.time <= now.addingTimeInterval(3 * 3600) }.map(\.code)
        return ([current] + ahead).first { WeatherCondition(wmoCode: $0).isPrecipitation } ?? (temperature <= 0 ? 73 : 63)
    }

    /// "Rain", "Snow", "Sleet" or "Freezing rain", for the nowcast line and the rain notification. A
    /// thunderstorm's is still rain here.
    static func kind(_ code: Int) -> String {
        let word = WeatherCondition(wmoCode: code).precipitationWord ?? "rain"
        return RainTiming.capitalized(word == "storms" ? "rain" : word)
    }

    /// Minutes from `now`, to the nearest 5 (at least 5).
    public static func minutes(until date: Date, now: Date) -> Int {
        max(5, Int((date.timeIntervalSince(now) / 60 / 5).rounded()) * 5)
    }

    /// - Parameter kind: what falls (`kind(_:)`). Nil goes by the temperature.
    public static func summary(_ minutely: [MinutelyPrecipitation], now: Date, temperature: Double, kind: String? = nil) -> String? {
        let q = quarters(minutely, now: now)
        guard let first = q.first else { return nil }
        let kind = kind ?? (temperature <= 0 ? "Snow" : "Rain")
        if isWet(first) {
            if let end = rainEnd(minutely, now: now) {
                return "\(kind) stopping in about \(minutes(until: end, now: now)) min"
            }
            return "\(kind) continuing for the next 2 hours"
        }
        if let start = rainStart(minutely, now: now) {
            return "\(kind) starting in about \(minutes(until: start, now: now)) min"
        }
        // A single light blip isn't rain starting: no line, just as no notification (QA batch 4).
        return nil
    }
}

extension ForecastBlender {
    /// A gust is never below the sustained wind it is a gust of. Nil stays nil, and a gust with no wind
    /// beside it is left as it is.
    public static func gustAtLeastWind(_ gust: Double?, wind: Double?) -> Double? {
        guard let gust else { return nil }
        guard let wind, wind.isFinite else { return gust }
        return max(gust, wind)
    }
}
