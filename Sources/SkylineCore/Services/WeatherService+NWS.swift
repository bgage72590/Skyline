import Foundation

/// NWS: the point and its forecasts, the warnings, and the SPC outlooks.
extension WeatherService {
    struct NWSBundle: Sendable {
        var point: NWSPoint
        var periods: [NWSPeriod]
        var hourly: [NWSPeriod]
        /// Download times of the NWS forecasts that were used.
        var forecastStoredAt: [Date] = []
        /// Hourly periods came from a non-fallback download (a TTL hit or a 200), so they can replace OM.
        var liveHourly: Bool = false
    }

    /// Everything NWS for a point; nil when the point is outside NWS coverage or the API is down.
    func fetchNWS(_ c: Coordinate, force: Bool) async -> NWSBundle? {
        let pointURL = Endpoints.nwsPoint(c)
        let pointData: Data
        do {
            pointData = try await fetch(pointURL, ttl: TTL.nwsPoint, force: false)
        } catch HTTPError.status(404, _) {
            // Not an NWS point: remember it (on disk) so we stop asking on every refresh.
            await cache.store(Data("404".utf8), for: Self.nwsMissingKey(pointURL))
            return nil
        } catch {
            return nil
        }
        guard let point = try? NWSPoint.decode(pointData) else { return nil }
        let headers = ["Accept": "application/geo+json"]
        async let f = optionalFetchEntry(point.forecastURL, ttl: TTL.nwsForecast, force: force, headers: headers,
                                         maxStale: MaxStale.nwsForecast)
        async let h = optionalFetchEntry(point.forecastHourlyURL, ttl: TTL.nwsForecast, force: force, headers: headers,
                                         maxStale: MaxStale.nwsForecast)
        let t = now()
        // Out-of-date NWS forecasts (old cached copies, or a "stuck" NWS grid) are ignored, not blended.
        func recentPeriods(_ e: Fetched?) -> [NWSPeriod]? {
            guard let e, NWSPeriod.isRecent(NWSPeriod.issuance(e.data), downloadedAt: e.storedAt, now: t) else { return nil }
            return try? NWSPeriod.decodeList(e.data)
        }
        let fEntry = await f, hEntry = await h
        let periods = recentPeriods(fEntry) ?? []
        let hourly = recentPeriods(hEntry) ?? []
        var storedAt: [Date] = []
        if !periods.isEmpty, let fEntry { storedAt.append(fEntry.storedAt) }
        if !hourly.isEmpty, let hEntry { storedAt.append(hEntry.storedAt) }
        let liveHourly = (hEntry?.isFallback == false) && !hourly.isEmpty
        return NWSBundle(point: point, periods: periods, hourly: hourly, forecastStoredAt: storedAt,
                         liveHourly: liveHourly)
    }

    /// SPC Day 1 and Day 2 outlooks at the point (marginal risk or higher). Failures just mean no line.
    func fetchOutlooks(_ c: Coordinate) async -> [SevereOutlook] {
        var out: [SevereOutlook] = []
        for day in 1...2 {
            guard let data = await optionalFetch(Endpoints.spcOutlook(day: day), ttl: TTL.spcOutlook, force: false,
                                                 maxStale: 6 * 3600),
                  let o = try? SPCOutlookParser.outlook(data, day: day, point: c), o.isSevere, o.validUntil > now()
            else { continue }
            out.append(o)
        }
        return out
    }

    static func nwsMissingKey(_ pointURL: URL) -> String { "nws-404:" + pointURL.absoluteString }

    /// True when NWS said 404 for this point within the last week.
    func nwsKnownMissing(_ c: Coordinate) async -> Bool {
        await cache.entry(Self.nwsMissingKey(Endpoints.nwsPoint(c)), maxAge: TTL.nwsMissing) != nil
    }

    /// Warnings have a back-off of their own. One 503 for a forecast used to pause the whole weather service, and with it
    /// every city's warnings.
    static let alertLane = "api.weather.gov/alerts"
    /// Asked for this recently, warnings count as current even when the last try failed.
    static let alertGrace: TimeInterval = 20 * 60

    /// Active NWS warnings for a point (with zone outlines for zone-based ones), and whether they could be checked.
    /// Independent of `/points`.
    func fetchAlerts(_ c: Coordinate, force: Bool,
                             ttl: TimeInterval = TTL.alerts) async -> (alerts: [WeatherAlert], check: AlertCheck) {
        func get(_ force: Bool) async -> (alerts: [WeatherAlert], storedAt: Date)? {
            guard let hit = try? await fetchEntry(Endpoints.nwsAlerts(c), ttl: ttl, force: force,
                                                  headers: ["Accept": "application/geo+json"], maxStale: MaxStale.alerts, lane: Self.alertLane),
                  let alerts = try? NWSAlertParser.decode(hit.data, now: now()) else { return nil }
            return (alerts, hit.storedAt)
        }
        // A refresh by hand that has to wait falls back to the last copy, like any other.
        var hit = await get(force)
        if hit == nil, force { hit = await get(false) }
        guard let hit else { return ([], .failed(nil)) }
        let isCurrent = now().timeIntervalSince(hit.storedAt) < Self.alertGrace
        return (await withZoneOutlines(hit.alerts), isCurrent ? .checked(hit.storedAt) : .failed(hit.storedAt))
    }

    /// Zone-based alerts (no polygon of their own) get their forecast zones' outlines, so the map can
    /// draw them. Zone shapes rarely change, so they're cached for a week; at most 8 zones per refresh.
    private func withZoneOutlines(_ alerts: [WeatherAlert]) async -> [WeatherAlert] {
        let zones = Array(Set(alerts.filter { $0.polygons.isEmpty }.flatMap { $0.affectedZones.prefix(4) }).prefix(8))
        guard !zones.isEmpty else { return alerts }
        var outlines: [URL: [[Coordinate]]] = [:]
        await withTaskGroup(of: (URL, [[Coordinate]]).self) { group in
            for zone in zones {
                guard let url = Endpoints.nwsZone(zone) else { continue }
                group.addTask {
                    let data = await self.optionalFetch(url, ttl: 7 * 24 * 3600, force: false,
                                                        headers: ["Accept": "application/geo+json"])
                    return (zone, data.flatMap { try? NWSZoneParser.decode($0) } ?? [])
                }
            }
            for await (zone, rings) in group { outlines[zone] = rings }
        }
        return alerts.map { alert in
            guard alert.polygons.isEmpty else { return alert }
            var a = alert
            a.polygons = alert.affectedZones.flatMap { outlines[$0] ?? [] }
            a.outlineIsZone = !a.polygons.isEmpty
            return a
        }
    }
}
