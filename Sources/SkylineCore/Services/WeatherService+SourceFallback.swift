import Foundation

/// The reports built without Open-Meteo: NWS in the United States, MET Norway elsewhere.
extension WeatherService {
    /// NWS (US) or MET Norway (elsewhere) when the forecast host is degraded and the OM pair is not live.
    /// Returns nil when neither source is live, so the caller can keep a < 12 h pair or throw.
    func assembleLiveAlternate(location: WeatherLocation, coord: Coordinate, nws: NWSBundle?,
                                       alerts: [WeatherAlert], air: AirQuality?, outlooks: [SevereOutlook],
                                       cause: FallbackCause, omAsOf: Date?) async -> WeatherReport? {
        if cause == .dailyLimit { return nil }
        if location.isLikelyInNWSCoverage {
            guard let nws, nws.liveHourly,
                  let parts = NWSOnlyForecast.build(periods: nws.periods, hourlyPeriods: nws.hourly,
                                                    coordinate: coord, timeZone: location.timeZone, now: now())
            else { return nil }
            return finishAlternate(location: location, coord: coord, alerts: alerts, air: air, outlooks: outlooks,
                                   cause: cause, omAsOf: omAsOf, nws: nws,
                                   current: parts.current, hourly: parts.hourly, daily: parts.daily, metAt: nil)
        }
        let fetchedAt = now()
        guard let outcome = await METNorwayClient.fetch(coordinate: coord, loc: location.id, client: client,
                                                        cached: nil, now: fetchedAt) else { return nil }
        let decoded = MetNorwayDisplay.decode(outcome.body)
        let hours = decoded.isEmpty ? MetNorwayDisplay.hours(from: outcome.hours) : decoded
        guard let parts = MetNorwayDisplay.build(hours: hours, coordinate: coord, timeZone: location.timeZone,
                                                 now: fetchedAt) else { return nil }
        return finishAlternate(location: location, coord: coord, alerts: alerts, air: air, outlooks: outlooks,
                               cause: cause, omAsOf: omAsOf, nws: nil,
                               current: parts.current, hourly: parts.hourly, daily: parts.daily, metAt: fetchedAt)
    }

    private func finishAlternate(location: WeatherLocation, coord: Coordinate, alerts: [WeatherAlert],
                                 air: AirQuality?, outlooks: [SevereOutlook], cause: FallbackCause,
                                 omAsOf: Date?, nws: NWSBundle?,
                                 current: CurrentConditions, hourly: [HourlyForecast], daily: [DailyForecast],
                                 metAt: Date?) -> WeatherReport {
        let shownAt = metAt ?? (nws?.forecastStoredAt.min() ?? now())
        let tzID = location.timeZoneIdentifier ?? location.timeZone.identifier
        let mode: ForecastMode = metAt == nil ? .nwsOnly : .metNorwayOnly
        var sources: [String] = []
        if let nws, metAt == nil { sources.append("NWS \(nws.point.gridID)") }
        if metAt != nil { sources.append("MET Norway") }
        let office: String? = {
            guard metAt == nil, let nws else { return nil }
            let label = [nws.point.city, nws.point.state].compactMap { $0 }.joined(separator: ", ")
            return label.isEmpty ? nil : label
        }()
        var report = WeatherReport(location: location, fetchedAt: now(), timeZoneIdentifier: tzID,
                                   current: current, hourly: hourly, daily: daily,
                                   minutely: [], alerts: alerts, airQuality: air, sources: sources,
                                   nwsOffice: office,
                                   dataAsOf: shownAt, isOfflineFallback: false)
        report.nwsGridID = metAt == nil ? nws?.point.gridID : nil
        report.forecastAsOf = omAsOf
        report.fallbackCause = cause
        report.severeOutlooks = metAt == nil ? outlooks : []
        report.forecastMode = mode
        report.modelSeries = []
        report.nwsAsOf = metAt == nil ? shownAt : nil
        report.metAsOf = metAt
        report.openMeteoDegraded = true
        let zone = location.timeZone
        if let metAt {
            report.sourceNotice = SourceFallbackCopy.showingMET(updated: metAt, timeZone: zone, locale: .current)
        } else {
            report.sourceNotice = SourceFallbackCopy.showingNWS(updated: shownAt, timeZone: zone, locale: .current)
        }
        if let verifier {
            let key = VerificationKey.key(for: location)
            let stations = nws?.point.observationStations
            let near = coord
            sourceVerifyTask = Task.detached(priority: .utility) {
                await verifier.verifyIfDue(key: key, stationsURL: stations, near: near, cityElevationM: nil)
            }
        }
        return report
    }

    func waitForSourceFallbackVerificationForTesting() async {
        await sourceVerifyTask?.value
    }

    /// NWS-only (or throw) when OM is unavailable due to daily limit / pair miss while limited.
    func buildNWSOnlyOrThrow(location: WeatherLocation, coord: Coordinate, nws: NWSBundle?,
                                     alerts: [WeatherAlert], air: AirQuality?, outlooks: [SevereOutlook],
                                     error: Error) async throws -> WeatherReport {
        let until = dailyLimit(for: OpenMeteoQuota.forecastHost)
            ?? OpenMeteoQuota.until(after: now(), jitter: dailyLimitJitter[OpenMeteoQuota.forecastHost] ?? 0)
        if location.isLikelyInNWSCoverage,
           let nws, !(nws.periods.isEmpty && nws.hourly.isEmpty),
           let parts = NWSOnlyForecast.build(periods: nws.periods, hourlyPeriods: nws.hourly,
                                             coordinate: coord, timeZone: location.timeZone, now: now()) {
            let tzID = location.timeZoneIdentifier ?? location.timeZone.identifier
            let dataAsOf = (nws.forecastStoredAt.min() ?? now())
            var report = WeatherReport(location: location, fetchedAt: now(), timeZoneIdentifier: tzID,
                                       current: parts.current, hourly: parts.hourly, daily: parts.daily,
                                       minutely: [], alerts: alerts, airQuality: air,
                                       sources: ["NWS \(nws.point.gridID)"],
                                       nwsOffice: [nws.point.city, nws.point.state].compactMap { $0 }.joined(separator: ", "),
                                       dataAsOf: dataAsOf, isOfflineFallback: false)
            report.nwsGridID = nws.point.gridID
            report.forecastAsOf = nil
            report.fallbackCause = .dailyLimit
            report.severeOutlooks = outlooks
            report.forecastMode = .nwsOnly
            // verifyIfDue still runs; no issuance / measurement / history / BiasCorrection (no OM).
            if let verifier {
                let key = VerificationKey.key(for: location)
                let stations = nws.point.observationStations
                Task.detached(priority: .utility) {
                    await verifier.verifyIfDue(key: key, stationsURL: stations, near: coord,
                                               cityElevationM: nil)
                }
            }
            _ = until // store builds OpenMeteoQuota.nwsOnlyMessage from dailyLimit(for:)
            return report
        }
        // Non-US (or empty NWS): no usable forecast.
        if case HTTPError.dailyLimit = error { throw error }
        throw HTTPError.dailyLimit(host: OpenMeteoQuota.forecastHost)
    }
}
