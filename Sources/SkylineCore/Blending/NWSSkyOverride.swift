import Foundation

/// Replaces a clear/cloudy WMO code with the sky cover named in an NWS hourly `shortForecast`.
/// Precipitation, snow, thunder and fog codes are left alone. Wording comes from
/// `WeatherCondition.nwsCodes` (the same reader the daily icon uses). No network.
enum NWSSkyOverride {
    /// Sky codes the override may read or write. Anything else (rain, snow, thunder, fog) passes through.
    private static let skyCodes: Set<Int> = [0, 1, 2, 3]

    static func skyCode(existing: Int, nwsShortForecast: String?) -> Int {
        guard skyCodes.contains(existing) else { return existing }
        guard let text = nwsShortForecast,
              let sky = WeatherCondition.nwsCodes(text)?.sky,
              skyCodes.contains(sky) else { return existing }
        return sky
    }

    /// The hourly period that contains `now` (`start <= now < end`). No nearest-period fallback:
    /// a gap returns nil and the caller leaves the code unchanged.
    static func periodCovering(_ periods: [NWSPeriod], now: Date) -> NWSPeriod? {
        periods.first { $0.startTime <= now && now < $0.endTime }
    }
}

extension ForecastBlender {
    /// Writes NWS sky wording onto hourly `weatherCode` only, for rows whose time is the start of an
    /// on-the-hour NWS period. An off-hour start, a gap, or an empty list leaves every row unchanged.
    /// Matches `hourKey` (absolute epoch hour), the same key the blend uses for instantaneous fields.
    static func applyNWSSky(hourly: inout [HourlyForecast], nwsHourly: [NWSPeriod]) {
        guard !nwsHourly.isEmpty else { return }
        var pairs: [(Int, NWSPeriod)] = []
        pairs.reserveCapacity(nwsHourly.count)
        for period in nwsHourly where startsOnTheHour(period.startTime) {
            pairs.append((hourKey(period.startTime), period))
        }
        guard !pairs.isEmpty else { return }
        let byHour = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        for index in hourly.indices {
            guard let period = byHour[hourKey(hourly[index].time)] else { continue }
            hourly[index].weatherCode = NWSSkyOverride.skyCode(existing: hourly[index].weatherCode,
                                                               nwsShortForecast: period.shortForecast)
        }
    }

    /// True when `date` falls on a UTC hour boundary. A period that starts at :30 shares an epoch hour
    /// with the :00 row and must not override it.
    private static func startsOnTheHour(_ date: Date) -> Bool {
        let seconds = date.timeIntervalSince1970
        let whole = seconds.rounded()
        guard abs(seconds - whole) < 1e-3 else { return false }
        return Int(whole) % 3600 == 0
    }
}
