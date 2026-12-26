import Foundation

/// Report assembly: one city's downloads blended, calibrated, corrected and anchored into a `WeatherReport`.
extension WeatherService {
    // MARK: Assembly

    func buildReport(for location: WeatherLocation, forceRefresh force: Bool,
                             priority: FetchPriority = .background,
                             allowNetwork: Bool? = nil,
                             role: RefreshPlanner.Role? = nil,
                             windowVisible: Bool = true,
                             isNotifyCity: Bool = false,
                             lightBackground lightOverride: Bool? = nil) async throws -> WeatherReport {
        // "My Location" goes out at ~1 km (the store already coarsens the fix; this is defense in depth).
        let coord = location.isCurrentLocation ? location.coordinate.coarse : location.coordinate.rounded
        // US-only sources (HRRR, NWS) follow the border outlines and the saved city's country (QA 4).
        let models = ForecastModel.models(inCONUS: location.isInCONUS)
        let backgroundTTL = TTL.effectiveBackground()
        // Decision 2 N: hidden notify cities reuse OM up to notifyReuseHidden; alerts keep 5-min TTL.
        let omTTL: TimeInterval = {
            if role == .background { return backgroundTTL }
            if !windowVisible, isNotifyCity { return TTL.notifyReuseHidden }
            return TTL.forecast
        }()
        let aqTTL = (role == .background) ? backgroundTTL : TTL.airQuality
        let omPriority = force ? FetchPriority.interactive : priority
        // Decision 2 L: background (non-force) may send B-only while A < blendMaxAge.
        // Issuance-due background loads pass lightOverride = false so A+B runs and can record.
        let lightBackground = lightOverride ?? (role == .background && !force)
        let winterKey = VerificationKey.key(for: location)
        // A forecast-host backoff must not start another request-C GET on the same host.
        let forecastHostBackingOff = backoff(for: OpenMeteoQuota.forecastHost) != nil
        if winterSettings.totalsEnabled && !(sourceFallbackEnabled() && forecastHostBackingOff) {
            let cURL = Endpoints.openMeteoWinter(coord, inCONUS: location.isInCONUS)
            let remembered = winterGateMemory[winterKey] == true || testAssumeLastWinterGate
            let cached = await cache.entry(cURL.absoluteString, maxAge: WinterConstants.staleMax) != nil
            if remembered || cached || winterSettings.gateOverride {
                startWinterC(cURL)
            }
        }

        async let omPairFetch: Result<OpenMeteoPairResult, Error> = {
            do {
                return .success(try await fetchOpenMeteoPair(
                    coord, models: models, ttl: omTTL, force: force, maxStale: MaxStale.forecast,
                    priority: omPriority, allowNetwork: allowNetwork, lightBackground: lightBackground))
            } catch {
                return .failure(error)
            }
        }()
        async let aqData = optionalFetch(Endpoints.openMeteoAirQuality(coord), ttl: aqTTL, force: force,
                                         maxStale: MaxStale.airQuality, allowNetwork: allowNetwork)
        // A remembered /points 404 skips only the forecast lookup; warnings are asked for regardless (L2).
        let inNWSArea = location.isLikelyInNWSCoverage
        let inNWS = inNWSArea ? !(await nwsKnownMissing(coord)) : false
        async let nwsBundle = inNWS ? fetchNWS(coord, force: force) : nil
        // Warnings don't need the /points lookup: fetched on their own so a /points failure (first
        // launch during an NWS hiccup) can't hide them (L2).
        async let alertsFetch = inNWSArea ? fetchAlerts(coord, force: force) : (alerts: [], check: .notCovered)
        async let outlooksFetch = location.isInCONUS ? fetchOutlooks(coord) : []

        let pairOutcome = await omPairFetch
        let nws = await nwsBundle
        let (alerts, alertCheck) = await alertsFetch
        func checked(_ report: WeatherReport) -> WeatherReport { var report = report; report.alertCheck = alertCheck; return report }
        let air = await aqData.flatMap { try? OpenMeteoAirQualityResponse.decode($0) }
        let outlooks = await outlooksFetch

        let pair: OpenMeteoPairResult?
        switch pairOutcome {
        case .success(let p): pair = p
        case .failure(let error):
            let limited: Bool = {
                if case HTTPError.dailyLimit = error { return true }
                return isDailyLimited(host: OpenMeteoQuota.forecastHost)
            }()
            if limited {
                return checked(try await buildNWSOnlyOrThrow(location: location, coord: coord, nws: nws,
                                                             alerts: alerts, air: air, outlooks: outlooks,
                                                             error: error))
            }
            // No usable OM pair (nothing cached, or older than 12 h). NWS or MET can still be the report.
            if sourceFallbackEnabled(), FallbackCause(error) != .dailyLimit,
               let alternate = await assembleLiveAlternate(location: location, coord: coord, nws: nws,
                                                           alerts: alerts, air: air, outlooks: outlooks,
                                                           cause: FallbackCause(error), omAsOf: nil) {
                return checked(alternate)
            }
            throw error
        }

        guard let pair else { throw HTTPError.invalidResponse }
        // Degraded is host state, not only `pair.isFallback`: a TTL hit never looks at backoffUntil.
        let forecastHost = OpenMeteoQuota.forecastHost
        let decisionAge = now().timeIntervalSince(pair.storedAt)
        let backoffDeadline = backoff(for: forecastHost)
        let degraded = sourceFallbackEnabled()
            && pair.cause != .dailyLimit
            && (backoffDeadline != nil || pair.isFallback)
        let pastLiveThreshold = decisionAge >= TTL.forecast
        if degraded && pastLiveThreshold {
            let cause = pair.cause ?? .busy
            if cause != .dailyLimit,
               let alternate = await assembleLiveAlternate(location: location, coord: coord, nws: nws,
                                                           alerts: alerts, air: air, outlooks: outlooks,
                                                           cause: cause, omAsOf: pair.storedAt) {
                return checked(alternate)
            }
        }
        let stripStaleSnow = degraded && pastLiveThreshold
        let noteDegradedBlend = degraded && !pastLiveThreshold
        let om = pair.response
        guard var current = om.currentConditions() else { throw HTTPError.invalidResponse }

        let tz = TimeZone(identifier: om.timezone) ?? location.timeZone
        let key = VerificationKey.key(for: location)
        // The scorecard may use a station only when the verifier is already loaded (A4).
        // Reading it after the weight and correction tasks start races their load(), and the
        // collector then fetches IEM on whichever side wins. Capture the station first.
        var winterStation: WinterStationRef?
        if let verifier {
            winterStation = await verifier.winterStationIfLoaded(for: key)
        }
        var learned = BlendWeights.neutral
        if let verifier {
            // Small files only. Not before the station is asked for: with these read, the verifier offers one.
            await verifier.prepare()
            if let w = await verifier.weightsIfLoaded(key, timeZoneIdentifier: om.timezone) { learned = w }
            if await !verifier.isLoaded {
                // The history is read in the background, and what it teaches is in the next refresh.
                builtBeforeHistory = true
                let tzid = om.timezone
                Task.detached(priority: .utility) { _ = await verifier.weights(key, timeZoneIdentifier: tzid) }
            }
        }
        let minutely = om.minutelyPrecipitation()
        // The blend's lead and the headline use the clock, not the Open-Meteo valid time.
        let issuedNow = now()
        // One cutoff for a rain icon, on the blended chance here and on the calibrated one below.
        let iconMinPoP = ForecastBlender.hourlyPrecipitationIconMinPoP
        var hourly = ForecastBlender.blendHourly(openMeteo: om, nwsHourly: nws?.hourly ?? [], now: issuedNow,
                                                 weights: learned, minutely: minutely,
                                                 iconMinPoP: iconMinPoP, inCONUS: location.isInCONUS)
        // Daily is built from the RAW hourly (lock §2); correction applies after.
        var daily = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: nws?.periods ?? [], timeZone: tz,
                                               weights: learned, hourly: hourly, now: issuedNow)
        // Accuracy PR 2: one apply point after blendDaily, before headline. Raw series go to measurement.
        let rawHourly = hourly
        let rawDaily = daily
        var corrected = false
        var liftOff: Set<LeadBucket> = []
        if let verifier {
            // Calibration is after the raw series is captured, so measurement stays on the weights-only blend.
            // The icons then go by the chance the row shows, not the one it was blended from: the hours'
            // by their calibrated chance, and the days', drawn again from those hours, by the chance
            // `raiseDailyChances` will print. Temperatures are still uncorrected here, so that second
            // daily blend differs from the first in its icons alone (lock §2 holds).
            if let curve = await verifier.popCalibrationIfLoaded(key) {
                PopCalibration.apply(hourly: &hourly, curve: curve, issued: issuedNow)
                ForecastBlender.reconcileIcons(&hourly, openMeteo: om, now: issuedNow, iconMinPoP: iconMinPoP)
                daily = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: nws?.periods ?? [], timeZone: tz,
                                                   weights: learned, hourly: hourly, now: issuedNow,
                                                   iconOnShownChance: true)
            }
            liftOff = await verifier.rainLiftSuppressionIfLoaded(key)
            if await verifier.popCalibrationNeedsRefresh(key) {
                let tzid = om.timezone
                Task.detached(priority: .utility) {
                    await verifier.refreshPopCalibration(key, timeZoneIdentifier: tzid)
                }
            }
            let offsets = await verifier.correctionIfLoaded(key) ?? [:]
            let tod = await verifier.todCorrectionIfLoaded(key)
            let hasLead = offsets.values.contains { abs($0) > 1e-12 }
            let hasTod = tod.values.contains { blocks in blocks.values.contains { abs($0) > 1e-12 } }
            if hasLead || hasTod {
                BiasCorrection.apply(hourly: &hourly, daily: &daily, current: &current,
                                     issued: issuedNow, timeZone: tz, offsets: offsets, todOffsets: tod)
                corrected = true
            } else if await verifier.shouldKickCorrections(key, now: now()) {
                Task.detached(priority: .utility) {
                    _ = await verifier.corrections(key, timeZoneIdentifier: om.timezone,
                                                   cityElevationM: om.elevation)
                }
            }
            if AppliedTemperatureWeightStore.isUSALocationKey(key) {
                let backfillKey = key
                let backfillCoord = coord
                Task.detached(priority: .utility) {
                    await verifier.backfillRRFSIfNeeded(key: backfillKey, coordinate: backfillCoord)
                }
            }
        }
        // After calibration and its icons, before anything is recorded. A high chance with an empty amount
        // becomes light rain, except at the leads where this city's gauge has rarely agreed; measurement
        // still sees `rawHourly`.
        RainAmountAgreement.apply(hourly: &hourly, issued: issuedNow, suppress: liftOff)
        // NWS sky wording on top of the blend, after calibration and after rawHourly is captured.
        applyNWSSkyOverride(&hourly, current: &current, nws: nws, location: location, currentOnly: false)
        // The hours are final now, so the days can agree with them.
        ForecastBlender.raiseDailyChances(&daily, hourly: hourly, timeZone: tz, now: issuedNow)
        let totalsOn = winterSettings.totalsEnabled
        let gateMet = WinterTotals.gate(openMeteo: om, now: issuedNow)
        if totalsOn { winterGateMemory[key] = gateMet }
        let winterOverride = winterSettings.gateOverride
        let winterGate = totalsOn && (gateMet || winterOverride) && !testForceWinterGateClosed && !stripStaleSnow
        let winterURL = Endpoints.openMeteoWinter(coord, inCONUS: location.isInCONUS)
        let displayOn = totalsOn && winterSettings.displayEnabled
        var winterReady: Fetched?
        var winterGrid: WinterGridOverlay?
        if winterGate {
            winterReady = await savedWinterC(winterURL, at: issuedNow)
            let fresh = winterReady.map { issuedNow.timeIntervalSince($0.storedAt) <= WinterConstants.cacheTTL } ?? false
            if !fresh { startWinterC(winterURL) }
            var missing = winterReady == nil ? [winterCTasks[winterURL.absoluteString]] : []
            if displayOn {
                winterGrid = await savedWinterGrid(key, at: issuedNow)
                if let gridURL = nws?.point.forecastGridData, gridURL.host == "api.weather.gov" {
                    let refresh = startWinterGrid(gridURL, key: key, timeZone: tz)
                    if winterGrid == nil { missing.append(refresh) }
                }
            }
            // The first look after launch or a long sleep has no snow or ice in hand, and the next one can be hours
            // away. So these get a moment to arrive; the saved forecast that a launch paints first doesn't wait.
            if allowNetwork != false, !missing.isEmpty {
                await Self.wait(for: missing.compactMap { $0 }, atMost: WinterConstants.firstLookWait)
                if winterReady == nil { winterReady = await savedWinterC(winterURL, at: issuedNow) }
                if winterGrid == nil { winterGrid = await savedWinterGrid(key, at: issuedNow) }
            }
        }
        let winterOutcomes: [String: WinterDayOutcome]
        if winterGate, let data = winterReady?.data, let parsed = OpenMeteoWinter.parse(data) {
            let winterHours = WinterTotals.hours(from: parsed, blendHourly: hourly, inCONUS: location.isInCONUS)
            winterOutcomes = WinterTotals.daily(hours: winterHours, timeZone: tz, factory: winterSettings.factory)
        } else {
            winterOutcomes = [:]
        }
        let winterApplied = WinterTotals.apply(daily: daily, outcomes: winterOutcomes, timeZone: tz,
                                               issued: issuedNow, gate: winterGate, factory: winterSettings.factory)
        daily = winterApplied.daily
        let winterCandidates = winterApplied.candidates
        // T1 / T3: the hours and today's row are pulled toward what the official station measured. Display
        // only. Measurement took `rawHourly` and `rawDaily` above, and the winter scorecard reads
        // `unanchoredHourly`, so no score, weight or correction ever sees a reading through this.
        let unanchoredHourly = hourly
        // The days as the bias correction left them, before the display anchor, for the shown daily
        // high/low measurement (T5): the anchor is display only and stays out of every record.
        let unanchoredDaily = daily
        // The learned wind scale: display only, like the anchor, and after every copy measurement takes.
        await applyLearnedWind(key: key, hourly: &hourly, daily: &daily, issued: issuedNow, timeZone: tz)
        let official = await officialObservations(key: key, timeZone: tz, cityElevationM: om.elevation,
                                                  allowNetwork: allowNetwork)
        let anchored = await anchorToOfficial(official, key: key, hourly: &hourly, daily: &daily,
                                              current: current, now: issuedNow, timeZone: tz)
        // The correction and the anchor moved temperatures and left the humidity where it was. Each hour that
        // moved gets the humidity that goes with its new temperature, the dew point held.
        Humidity.reconcile(&hourly, before: rawHourly)
        // The headline is the blend at the issued clock, not the Open-Meteo valid time.
        // "Feels like" keeps its offset from the air temperature. Header fields that the blend
        // actually has replace the single-model current; cloud, UV, precip amount, day flag and
        // the code stay on the model current (the code is reconciled just below).
        if let blended = ForecastBlender.temperature(at: issuedNow, hourly: hourly) {
            current.apparentTemperature += blended.temperature - current.temperature
            current.temperature = blended.temperature
        }
        if let header = ForecastBlender.blendedCurrent(at: issuedNow, hourly: hourly) {
            if let windSpeed = header.windSpeed { current.windSpeed = windSpeed }
            if let windGust = header.windGust { current.windGust = windGust }
            if let windDirection = header.windDirection { current.windDirection = windDirection }
            if let humidity = header.humidity { current.humidity = humidity }
            if let dewPoint = header.dewPoint { current.dewPoint = dewPoint }
            if let pressure = header.pressure { current.pressure = pressure }
            if let visibility = header.visibility { current.visibility = visibility }
        }
        // The reading plus the forecast's own change since it, in place of the interpolated blend.
        let interpolatedNow = current.temperature
        if let anchored { ObservationAnchor.applyHeadline(anchored, to: &current) }
        // Dew point never above the corrected headline temperature (B8). Only when corrected: PR 1 bytes unchanged.
        if corrected, let dp = current.dewPoint { current.dewPoint = min(dp, current.temperature) }
        // The headline's humidity came from the hours. Where the anchor then moved the headline further, the
        // humidity follows it.
        Humidity.reconcile(&current, was: interpolatedNow)
        // What the station measured beside the temperature, on "now" only. Display only: measurement took
        // its copies above, and none of this is written back to the hours.
        let observed = applyObservedConditions(official, to: &current, hourly: hourly, now: issuedNow, timeZone: tz)
        current.windGust = ForecastBlender.gustAtLeastWind(current.windGust, wind: current.windSpeed)
        // The header's "Rain" agrees with the 15-minute nowcast (dropdown review S3).
        // reconcileCurrent sees the corrected temperature (B8 knock-on).
        current.weatherCode = Nowcast.reconcileCurrent(code: current.weatherCode, minutely: minutely, now: now(),
                                                       temperature: current.temperature,
                                                       hours: hourly.map { ($0.time, $0.weatherCode) })
        // After nowcast, so a nowcast rain code stays and a nowcast-demoted cloudy code can follow NWS sky.
        applyNWSSkyOverride(&hourly, current: &current, nws: nws, location: location, currentOnly: true)

        // "Why the forecast changed": compare with the outlook from ~12 h ago, then save this one.
        // history.record stores what the user saw (corrected). Only when OM is live (not fallback),
        // and only once corrections have settled (switch off, measurement off, or offsets loaded).
        var earlier: ForecastSnapshot?
        if let history, !pair.isFallback {
            let t = now()
            earlier = await history.earlier(key, now: t)
            let settled = if let verifier {
                await verifier.correctionsSettled(key)
            } else {
                true
            }
            if settled {
                await history.record(key, daily: daily, now: t)
            }
        }

        // Accuracy guard (§4.5): issuance only when neither half is fallback and pair age ≤ TTL.forecast.
        // Decision 2 L: a B-only refresh records no issuance and no accuracy sample.
        // runMeasurement always when OM exists; empty series when not fresh. verifyIfDue ungated.
        let pairAge = now().timeIntervalSince(pair.storedAt)
        let halvesFresh = !pair.halfA.isFallback && !pair.halfB.isFallback
        let issuanceOK = halvesFresh && pairAge <= TTL.forecast && !pair.isBOnly && !pair.isSingleModelB
        let measureFresh = issuanceOK
        if stripStaleSnow, let verifier {
            let key = VerificationKey.key(for: location)
            let stations = nws?.point.observationStations
            let near = coord
            sourceVerifyTask = Task.detached(priority: .utility) {
                await verifier.verifyIfDue(key: key, stationsURL: stations, near: near, cityElevationM: nil)
            }
        } else if let verifier {
            let issued = issuedNow
            let nwsHourly = nws?.hourly ?? []
            let stations = nws?.point.observationStations
            let measureTZ = om.timezone
            let measureDaily = measureFresh ? rawDaily : []
            let measureHourly = measureFresh ? rawHourly : []
            // The days as they are shown: nothing after the correction moves a high or a low. Measured
            // next to the uncorrected ones, never learned from.
            let measureShown = measureFresh ? unanchoredDaily : []
            let measureCoord = coord
            let measureIsUS = location.isLikelyInNWSCoverage
            let measureElev = om.elevation
            let omForVerify = om
            if winterSettings.scorecardEnabled {
                let gridURL = nws?.point.forecastGridData.flatMap { url -> URL? in
                    url.host == "api.weather.gov" ? url : nil
                }
                let snapshot = WinterSnapshot(key: key, timeZoneIdentifier: tz.identifier, issuedAt: issuedNow,
                                              gate: gateMet, qa: winterOverride, coordinate: coord,
                                              forecastGridData: gridURL,
                                              isUSA: AppliedTemperatureWeightStore.isUSALocationKey(key),
                                              measurementEnabled: true, days: winterCandidates,
                                              modelKinds: WinterTotals.modelKindString(hourly: unanchoredHourly, issued: issuedNow))
                let collector = verifier.winter
                let station = winterStation
                winterCollectTask = Task.detached(priority: .utility) {
                    await collector.collect(snapshot) { _ in station }
                }
            }
            Task.detached(priority: .utility) {
                if issuanceOK, await verifier.wantsIssuance(key) {
                    let records = ForecastSampler.records(location: key, issued: issued, openMeteo: omForVerify,
                                                          nwsHourly: nwsHourly, blended: rawHourly)
                    await verifier.record(records, key: key)
                }
                await verifier.verifyIfDue(key: key, stationsURL: stations, near: coord,
                                           cityElevationM: measureElev)
                await verifier.runMeasurement(key: key, coordinate: measureCoord, timeZoneIdentifier: measureTZ,
                                              daily: measureDaily, openMeteo: omForVerify, blended: measureHourly,
                                              isUS: measureIsUS, cityElevationM: measureElev,
                                              shownDaily: measureShown)
            }
        }

        var winterStormForReport: WinterStormTotal?
        if displayOn && winterGate {
            let assembled = WinterDisplay.assemble(daily: daily, hourly: hourly, candidates: winterCandidates,
                                                   nwsHourly: nws?.hourly ?? [], overlay: winterGrid,
                                                   timeZone: tz, factory: winterSettings.factory)
            daily = assembled.daily
            winterStormForReport = assembled.storm
        }

        var sources = om.modelsWithData.map(\.displayName)
        if let nws, !(nws.periods.isEmpty && nws.hourly.isEmpty) { sources.append("NWS \(nws.point.gridID)") }
        if air != nil { sources.append("Open-Meteo Air Quality (CAMS)") }

        var loc = location
        if loc.timeZoneIdentifier == nil { loc.timeZoneIdentifier = om.timezone }

        // The data is as old as its oldest forecast input (a cached copy keeps its download time).
        let dataAsOf = ([pair.storedAt] + (nws?.forecastStoredAt ?? [])).min() ?? pair.storedAt
        var report = WeatherReport(location: loc, fetchedAt: now(), timeZoneIdentifier: om.timezone,
                             current: current, hourly: hourly, daily: daily,
                             minutely: minutely, alerts: alerts,
                             airQuality: air, sources: sources,
                             nwsOffice: nws.map { [$0.point.city, $0.point.state].compactMap { $0 }.joined(separator: ", ") },
                             dataAsOf: dataAsOf, isOfflineFallback: pair.isFallback)
        report.nwsGridID = nws?.point.gridID
        report.forecastAsOf = pair.storedAt
        report.alertCheck = alertCheck
        report.fallbackCause = pair.isFallback ? (pair.cause ?? .unreachable) : nil
        report.earlierOutlook = earlier
        report.severeOutlooks = outlooks
        report.modelSeries = ForecastBlender.modelSeries(openMeteo: om, nwsHourly: nws?.hourly ?? [], blended: hourly,
                                                         now: current.time)
        report.forecastMode = .blend
        report.winterStorm = winterStormForReport
        if let anchored, let station = official?.station {
            report.officialObservation = OfficialObservationBadge(
                observedAtStation: station.id, stationName: station.name,
                observedTemperatureC: anchored.reading.temperatureC, observedAt: anchored.reading.time,
                anchorShiftC: anchored.anchorC)
        }
        report.observedNow = observed.now
        report.observedHourlyTemperatures = observed.past.isEmpty ? nil : observed.past
        // Shadow only, for a city on screen: what the non-airport stations nearby report. Nothing waits for it.
        if role != .background, allowNetwork != false, let stations = nws?.point.observationStations {
            startNearbyStationRound(key: key, pin: coord, pinElevationM: om.elevation, stationsURL: stations,
                                    official: official?.observations)
        }
        if displayOn && winterSettings.displayQA && !stripStaleSnow {
            report = WinterDisplay.applyQA(report, now: issuedNow, factory: winterSettings.factory)
        }
        if sourceFallbackEnabled() {
            report.nwsAsOf = nws?.forecastStoredAt.min()
        }
        if noteDegradedBlend {
            report.isOfflineFallback = false
            report.openMeteoDegraded = true
            if let backoffDeadline, backoffDeadline > now() {
                report.sourceNotice = SourceFallbackCopy.busy(until: backoffDeadline, timeZone: tz, locale: .current)
            } else {
                report.sourceNotice = SourceFallbackCopy.unavailable(updated: pair.storedAt, timeZone: tz, locale: .current)
            }
        }
        if stripStaleSnow {
            clearStaleSnow(&report)
            report.openMeteoDegraded = true
            report.modelSeries = []
        }
        return report
    }
    /// Sky-only NWS override. Reuses the hourly forecast already fetched. Missing, stale, gapped
    /// and non-US data change nothing. Does not write `rawHourly` (the caller already copied it).
    private func applyNWSSkyOverride(_ hourly: inout [HourlyForecast], current: inout CurrentConditions,
                                     nws: NWSBundle?, location: WeatherLocation, currentOnly: Bool) {
        guard location.isLikelyInNWSCoverage, let periods = nws?.hourly, !periods.isEmpty else { return }
        if currentOnly {
            if let text = NWSSkyOverride.periodCovering(periods, now: now())?.shortForecast {
                current.weatherCode = NWSSkyOverride.skyCode(existing: current.weatherCode, nwsShortForecast: text)
            }
        } else {
            ForecastBlender.applyNWSSky(hourly: &hourly, nwsHourly: periods)
        }
    }

    /// Drops Open-Meteo / request-C snowfall and model curves from a last-resort saved pair.
    private func clearStaleSnow(_ report: inout WeatherReport) {
        for index in report.daily.indices {
            report.daily[index].snowfallSum = nil
            report.daily[index].legacySnowfallSum = nil
            report.daily[index].winter = nil
            report.daily[index].winterAnalysed = nil
        }
        for index in report.hourly.indices {
            report.hourly[index].snowfall = nil
        }
        report.winterStorm = nil
    }
}
