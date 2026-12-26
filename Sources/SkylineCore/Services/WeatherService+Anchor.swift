import Foundation

/// The display-only stage: the official station's readings and the learned wind scale, and what they move on
/// screen. Everything here runs after measurement has taken its copies. Never scoring.
extension WeatherService {
    /// The city's truth station and its readings for today, for the display anchor. Nil when the anchor is
    /// switched off, or the city has no station yet. The readings are nil when none were ever fetched.
    ///
    /// A station that fails the siting rule is returned without readings and none are asked for. No request
    /// is made on a cache-only load, or while the station's host has asked for a pause.
    func officialObservations(key: String, timeZone: TimeZone, cityElevationM: Double?,
                                      allowNetwork: Bool?) async -> (station: OfficialStation, observations: OfficialObservations?)? {
        guard ObservationAnchor.isEnabled(), let verifier,
              let station = await verifier.officialStationIfKnown(for: key, cityElevationM: cityElevationM) else { return nil }
        guard station.sitingOK else { return (station, nil) }
        let host = station.feed == .nwsStation ? "api.weather.gov" : "aviationweather.gov"
        let mayFetch = allowNetwork != false && backoff(for: host) == nil
        let observations = await observationFeed.observations(key: key, station: station, timeZone: timeZone,
                                                              client: client, allowNetwork: mayFetch)
        return (station, observations)
    }

    /// T1 then T3, on the displayed hours and days only.
    ///
    /// T1 needs a reading at most 90 minutes old from the city's own station. T3 needs only today's readings
    /// from it: a maximum measured four hours ago is still today's.
    /// - Returns: what the anchor did, or nil when there was no reading to anchor on.
    func anchorToOfficial(_ official: (station: OfficialStation, observations: OfficialObservations?)?,
                                  key: String, hourly: inout [HourlyForecast], daily: inout [DailyForecast],
                                  current: CurrentConditions, now: Date, timeZone: TimeZone) async -> ObservationAnchor.Applied? {
        guard let official, let observations = official.observations else { return nil }
        guard case .success(let reading) = ObservationAnchor.usableReading(observations, station: official.station, now: now) else {
            // No fresh reading, or not this station's. Only the first leaves today's extremes usable.
            if official.station.sitingOK, observations.stationID.caseInsensitiveCompare(official.station.id) == .orderedSame {
                ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observations.readings, now: now,
                                                        timeZone: timeZone, hourly: hourly)
            }
            return nil
        }
        let parameters = await anchorDecay.parameters(for: key, resolvingWith: observations.readings, now: now)
        let unanchored = hourly
        let applied = ObservationAnchor.apply(hourly: &hourly, daily: &daily, current: current, reading: reading,
                                              now: now, timeZone: timeZone, parameters: parameters)
        if let applied {
            await anchorDecay.note(key: key, issued: now, anchorC: applied.anchorC, unanchored: unanchored)
        }
        // With the anchored hours: once they show the day's peak is behind, the high is the measured one.
        ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observations.readings, now: now,
                                                timeZone: timeZone, hourly: hourly)
        return applied
    }

    /// The station's other measurements on "now" (wind, gust, humidity, dew point, pressure, visibility), and
    /// its temperature at today's hours that have passed, for the day chart. From the readings already in
    /// hand: no request is made here. Call it once the headline's temperature is final.
    ///
    /// The same guardrails as the temperature anchor: the city's own station, passing the siting rule, and
    /// for "now" a reading at most 90 minutes old (`ObservedConditions`).
    func applyObservedConditions(_ official: (station: OfficialStation, observations: OfficialObservations?)?,
                                 to current: inout CurrentConditions, hourly: [HourlyForecast], now: Date,
                                 timeZone: TimeZone) -> (now: ObservedNow?, past: [HourlyValue]) {
        guard let official, let observations = official.observations, official.station.sitingOK,
              observations.stationID.caseInsensitiveCompare(official.station.id) == .orderedSame else { return (nil, []) }
        let observed = ObservedConditions.apply(to: &current, observations: observations, station: official.station,
                                                hourly: hourly, now: now)
        let past = ObservedConditions.pastTemperatures(readings: observations.readings, hourly: hourly, now: now,
                                                       timeZone: timeZone)
        return (observed, past)
    }

    /// The learned wind scale on the displayed hours and days (`WindCorrection`), and a refresh of it in the
    /// background when new pairs are in. Display only: call it after `rawHourly` and the un-anchored copies.
    func applyLearnedWind(key: String, hourly: inout [HourlyForecast], daily: inout [DailyForecast],
                          issued: Date, timeZone: TimeZone) async {
        guard let verifier else { return }
        if let factors = await verifier.windCorrectionIfLoaded(key) {
            WindCorrection.apply(hourly: &hourly, daily: &daily, factors: factors, issued: issued, timeZone: timeZone)
        }
        if await verifier.windCorrectionNeedsRefresh(key) {
            let zone = timeZone.identifier
            Task.detached(priority: .utility) {
                await verifier.refreshWindCorrection(key, timeZoneIdentifier: zone)
            }
        }
    }
}
