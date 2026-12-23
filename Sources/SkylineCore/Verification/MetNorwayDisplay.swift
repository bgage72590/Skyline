import Foundation

/// Display-only map from MET Norway compact hours to the forecast the UI can show when Open-Meteo
/// is down and the city is outside NWS coverage. Does not feed the blender, issuance, or snowfall.
public enum MetNorwayDisplay {
    public struct Hour: Sendable, Equatable {
        public var time: Date
        public var temperatureC: Double?
        public var windKmh: Double?
        public var precipMM: Double?
        public var highC: Double?
        public var lowC: Double?
        /// `next_1_hours.summary.symbol_code`, kept off the measurement type.
        public var symbolCode: String?

        public init(time: Date, temperatureC: Double? = nil, windKmh: Double? = nil, precipMM: Double? = nil,
                    highC: Double? = nil, lowC: Double? = nil, symbolCode: String? = nil) {
            self.time = time
            self.temperatureC = temperatureC
            self.windKmh = windKmh
            self.precipMM = precipMM
            self.highC = highC
            self.lowC = lowC
            self.symbolCode = symbolCode
        }
    }

    public struct Parts: Sendable, Equatable {
        public var current: CurrentConditions
        public var hourly: [HourlyForecast]
        public var daily: [DailyForecast]
    }

    /// Compact JSON, including `symbol_code`. Malformed input is an empty list.
    public static func decode(_ data: Data) -> [Hour] {
        guard !data.isEmpty else { return [] }
        struct Root: Decodable {
            struct Props: Decodable { var timeseries: [Series]? }
            struct Series: Decodable {
                var time: String
                var data: Payload?
            }
            struct Payload: Decodable {
                var instant: Instant?
                var next_1_hours: Period?
                var next_6_hours: Period?
            }
            struct Instant: Decodable { var details: Details? }
            struct Period: Decodable {
                var summary: Summary?
                var details: Details?
            }
            struct Summary: Decodable { var symbol_code: String? }
            struct Details: Decodable {
                var air_temperature: Double?
                var wind_speed: Double?
                var precipitation_amount: Double?
                var air_temperature_max: Double?
                var air_temperature_min: Double?
            }
            var properties: Props?
        }
        guard let root = try? JSONDecoder().decode(Root.self, from: data) else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]
        return (root.properties?.timeseries ?? []).compactMap { series -> Hour? in
            let time = iso.date(from: series.time) ?? isoBasic.date(from: series.time) ?? NWSDate.parse(series.time)
            guard let time else { return nil }
            let instant = series.data?.instant?.details
            let next1 = series.data?.next_1_hours?.details
            let next6 = series.data?.next_6_hours?.details
            let wind = instant?.wind_speed.map { $0 * 3.6 }
            return Hour(time: time, temperatureC: instant?.air_temperature, windKmh: wind,
                        precipMM: next1?.precipitation_amount,
                        highC: next6?.air_temperature_max, lowC: next6?.air_temperature_min,
                        symbolCode: series.data?.next_1_hours?.summary?.symbol_code)
        }
    }

    /// Measurement hours have no symbol. Icons stay on the generic cloudy code only when the symbol is missing.
    public static func hours(from measured: [MetNorwayHour]) -> [Hour] {
        measured.map {
            Hour(time: $0.time, temperatureC: $0.temperatureC, windKmh: $0.windKmh, precipMM: $0.precipMM,
                 highC: $0.highC, lowC: $0.lowC, symbolCode: nil)
        }
    }

    public static func build(hours: [Hour], coordinate: Coordinate, timeZone: TimeZone, now: Date) -> Parts? {
        let sorted = hours.sorted { $0.time < $1.time }
        guard let currentHour = covering(sorted, now: now) ?? sorted.last,
              let temp = currentHour.temperatureC else { return nil }
        let current = CurrentConditions(
            time: currentHour.time,
            temperature: temp,
            apparentTemperature: FeelsLike.celsius(temp, humidity: nil, windKmh: currentHour.windKmh),
            humidity: nil,
            dewPoint: nil,
            weatherCode: weatherCode(symbol: currentHour.symbolCode),
            isDay: isDay(symbol: currentHour.symbolCode, time: currentHour.time, coordinate: coordinate),
            precipitation: currentHour.precipMM,
            cloudCover: nil,
            pressure: nil,
            windSpeed: currentHour.windKmh,
            windDirection: nil,
            windGust: nil,
            visibility: nil,
            uvIndex: nil)
        let start = now.addingTimeInterval(-3600)
        let hourly: [HourlyForecast] = sorted.compactMap { hour in
            guard hour.time > start || hour.time == currentHour.time, let t = hour.temperatureC else { return nil }
            return HourlyForecast(
                time: hour.time,
                temperature: t,
                apparentTemperature: FeelsLike.celsius(t, humidity: nil, windKmh: hour.windKmh),
                precipitationProbability: nil,
                precipitation: hour.precipMM,
                weatherCode: weatherCode(symbol: hour.symbolCode),
                isDay: isDay(symbol: hour.symbolCode, time: hour.time, coordinate: coordinate),
                windSpeed: hour.windKmh)
        }
        let daily = dailyForecasts(hours: sorted, coordinate: coordinate, timeZone: timeZone)
        guard !hourly.isEmpty || !daily.isEmpty else { return nil }
        return Parts(current: current, hourly: hourly, daily: daily)
    }

    /// WMO code for a MET Norway symbol. Missing symbol stays on the generic cloudy code the NWS helper uses.
    public static func weatherCode(symbol: String?) -> Int {
        guard let symbol, !symbol.isEmpty else { return 3 }
        let base = symbol.lowercased()
            .replacingOccurrences(of: "_day", with: "")
            .replacingOccurrences(of: "_night", with: "")
            .replacingOccurrences(of: "_polartwilight", with: "")
        if base.contains("thunder") { return 95 }
        if base.contains("sleetshowers") { return base.contains("light") ? 83 : 84 }
        if base.contains("sleet") { return base.contains("light") ? 68 : 69 }
        if base.contains("snowshowers") { return base.contains("heavy") ? 86 : 85 }
        if base.contains("heavysnow") { return 75 }
        if base.contains("lightsnow") { return 71 }
        if base.contains("snow") { return 73 }
        if base.contains("heavyrain") { return 65 }
        if base.contains("lightrain") { return 61 }
        if base.contains("rain") { return 63 }
        if base.contains("fog") { return 45 }
        switch base {
        case "clearsky": return 0
        case "fair": return 1
        case "partlycloudy": return 2
        case "cloudy": return 3
        default: return 3
        }
    }

    /// Only the clear and shower symbols say day or night. For the rest ("cloudy", "rain") the sun does.
    public static func isDay(symbol: String?, time: Date, coordinate: Coordinate) -> Bool {
        if let symbol {
            if symbol.hasSuffix("_night") { return false }
            if symbol.hasSuffix("_day") { return true }
        }
        return Astronomy.isDaylight(at: time, coordinate: coordinate)
    }

    private static func covering(_ hours: [Hour], now: Date) -> Hour? {
        if let hit = hours.first(where: { $0.time <= now && now < $0.time.addingTimeInterval(3600) }) {
            return hit
        }
        return hours.first(where: { $0.time >= now }) ?? hours.last
    }

    private static func dailyForecasts(hours: [Hour], coordinate: Coordinate, timeZone: TimeZone) -> [DailyForecast] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let metHours = hours.map {
            MetNorwayHour(time: $0.time, temperatureC: $0.temperatureC, windKmh: $0.windKmh,
                          precipMM: $0.precipMM, highC: $0.highC, lowC: $0.lowC)
        }
        var days: [Date] = []
        for hour in hours {
            let day = calendar.startOfDay(for: hour.time)
            if days.last != day { days.append(day) }
        }
        var result: [DailyForecast] = []
        for day in days {
            guard let extremes = METNorwayClient.dailyExtremes(hours: metHours, day: day, timeZone: timeZone) else { continue }
            let noon = day.addingTimeInterval(12 * 3600)
            let symbol = hours.min(by: { abs($0.time.timeIntervalSince(noon)) < abs($1.time.timeIntervalSince(noon)) })?.symbolCode
            let sun = Astronomy.sunTimes(on: day, coordinate: coordinate, timeZone: timeZone)
            var hi = extremes.high
            var lo = extremes.low
            // The shared extremes stay on the local calendar day (measurement uses that). A night low
            // that falls after midnight would otherwise copy the afternoon temperature into the low.
            let window = LocalDayAggregator.window(forDay: day, timeZone: timeZone)
            let overnightEnd = calendar.date(byAdding: .hour, value: 6, to: window.end)
                ?? window.end.addingTimeInterval(6 * 3600)
            let overnight = hours.compactMap { hour -> Double? in
                guard hour.time >= window.end && hour.time < overnightEnd else { return nil }
                return hour.lowC ?? hour.temperatureC
            }.min()
            if let overnight { lo = min(lo, overnight) }
            if lo > hi { swap(&lo, &hi) }
            var forecast = DailyForecast(
                date: day,
                weatherCode: weatherCode(symbol: symbol),
                high: hi,
                low: lo,
                precipitationProbability: nil,
                precipitationSum: nil,
                sunrise: sun.sunrise,
                sunset: sun.sunset)
            forecast.sources = [
                SourceReading(name: "MET Norway", high: hi, low: lo, weight: 1)
            ]
            result.append(forecast)
        }
        return Array(result.prefix(10))
    }
}
