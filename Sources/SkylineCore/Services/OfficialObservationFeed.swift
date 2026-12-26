import Foundation

/// The official station's readings for the display anchor (temperature review, T1 and T3).
///
/// Scoring fetches the same station at most every 55 minutes and only when a forecast is waiting to be
/// checked, which is too seldom for "now". This asks on its own, for what is shown and nothing else: its
/// readings never reach the verification log, the weights or the bias correction.
///
/// Kept fast and bounded:
/// * readings are held in memory per city, and a refresh that finds one young enough returns at once;
/// * one request per city in 10 minutes (20 for METAR stations), and after one that failed, none for 10;
/// * a request only ever asks for what is newer than the readings in hand;
/// * only a city with no usable reading waits, and for `firstLookWait` at most. The request carries on by
///   itself, and the next refresh has its answer.
public actor OfficialObservationFeed {
    /// The app's. It asks for nothing in a unit test (`RRFSBackfill.automaticallyFetch`).
    public static let shared = OfficialObservationFeed()

    /// An NWS station publishes every 5 to 20 minutes at an airport.
    public static let refreshInterval: TimeInterval = 10 * 60
    /// A METAR station reports once or twice an hour.
    public static let metarRefreshInterval: TimeInterval = 20 * 60
    public static let failureRetry: TimeInterval = 10 * 60
    /// The longest a refresh waits for a first reading.
    public static let firstLookWait: TimeInterval = 2
    /// The first request reaches back to local midnight (for today's high and low), and at least this far.
    static let minLookBack: TimeInterval = 3 * 3600
    /// A later request starts this long before the newest reading in hand, for ones published late.
    static let overlap: TimeInterval = 30 * 60
    /// Readings older than this are dropped: more than a calendar day anywhere.
    static let keepFor: TimeInterval = 30 * 3600
    static let maxPlaces = 256

    private struct Entry {
        var stationID: String
        var readings: [OfficialReading] = []
        var fetchedAt: Date?
        var attemptedAt: Date?
        var failed = false
        var touched: Date
    }

    private let now: @Sendable () -> Date
    private let isEnabled: @Sendable () -> Bool
    private let fetches: @Sendable () -> Bool
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<Void, Never>] = [:]

    /// - Parameter fetches: false makes no request. The default is false in a unit test.
    public init(now: @escaping @Sendable () -> Date = { Date() },
                isEnabled: @escaping @Sendable () -> Bool = { ObservationAnchor.isEnabled() },
                fetches: @escaping @Sendable () -> Bool = { RRFSBackfill.automaticallyFetch }) {
        self.now = now
        self.isEnabled = isEnabled
        self.fetches = fetches
    }

    /// The station's readings since local midnight, as far as they are known.
    ///
    /// - Parameters:
    ///   - allowNetwork: false answers from memory only (a launch that paints from the cache, a host that
    ///     asked for a pause).
    ///   - waitAtMost: how long a city with no reading young enough to anchor on may wait for one.
    /// - Returns: nil when nothing has been fetched for this station yet.
    public func observations(key: String, station: OfficialStation, timeZone: TimeZone, client: any HTTPClient,
                             allowNetwork: Bool = true,
                             waitAtMost: TimeInterval = OfficialObservationFeed.firstLookWait) async -> OfficialObservations? {
        guard isEnabled(), !station.id.isEmpty else { return nil }
        let t = now()
        if let entry = entries[key], entry.stationID.caseInsensitiveCompare(station.id) != .orderedSame {
            // Another station's readings say nothing about this one.
            entries[key] = nil
        }
        entries[key, default: Entry(stationID: station.id, touched: t)].touched = t
        trim()
        if allowNetwork, fetches(), inFlight[key] == nil, isDue(key, station: station, at: t) {
            entries[key]?.attemptedAt = t
            inFlight[key] = Task { await self.refresh(key: key, station: station, timeZone: timeZone, client: client) }
        }
        if allowNetwork, waitAtMost > 0, !hasFreshReading(key, at: t), let task = inFlight[key] {
            await Self.wait(for: task, atMost: waitAtMost)
        }
        return snapshot(key)
    }

    /// What is in memory for a city, without asking for anything.
    public func snapshot(_ key: String) -> OfficialObservations? {
        guard let entry = entries[key], let fetchedAt = entry.fetchedAt else { return nil }
        return OfficialObservations(stationID: entry.stationID, readings: entry.readings, fetchedAt: fetchedAt)
    }

    /// Test seam: readings as a fetch would have left them.
    func seed(_ observations: OfficialObservations, key: String) {
        entries[key] = Entry(stationID: observations.stationID, readings: observations.readings,
                             fetchedAt: observations.fetchedAt, attemptedAt: observations.fetchedAt,
                             touched: observations.fetchedAt)
    }

    /// Test seam: the request under way for a city, if any, has finished.
    func waitForRefresh(_ key: String) async {
        await inFlight[key]?.value
    }

    private func isDue(_ key: String, station: OfficialStation, at t: Date) -> Bool {
        guard let entry = entries[key], let last = entry.attemptedAt else { return true }
        let interval = entry.failed ? Self.failureRetry
            : (station.feed == .metarReport ? Self.metarRefreshInterval : Self.refreshInterval)
        return t.timeIntervalSince(last) >= interval
    }

    private func hasFreshReading(_ key: String, at t: Date) -> Bool {
        guard let newest = entries[key]?.readings.last?.time else { return false }
        return t.timeIntervalSince(newest) <= ObservationAnchor.maxReadingAge
    }

    private func refresh(key: String, station: OfficialStation, timeZone: TimeZone, client: any HTTPClient) async {
        defer { inFlight[key] = nil }
        let t = now()
        let dayStart = LocalDayAggregator.window(forDay: t, timeZone: timeZone).start
        var start = min(dayStart, t.addingTimeInterval(-Self.minLookBack))
        if let newest = entries[key]?.readings.last?.time, newest > start {
            start = max(start, newest.addingTimeInterval(-Self.overlap))
        }
        let fetched: [OfficialReading]?
        switch station.feed {
        case .nwsStation: fetched = await Self.nwsReadings(station: station.id, start: start, client: client)
        case .metarReport: fetched = await Self.metarReadings(station: station.id, start: start, now: t, client: client)
        }
        // The station may have changed while the request was out.
        guard var entry = entries[key], entry.stationID.caseInsensitiveCompare(station.id) == .orderedSame else { return }
        guard let fetched else {
            entry.failed = true
            entries[key] = entry
            return
        }
        var byTime: [Date: OfficialReading] = [:]
        for reading in entry.readings + fetched { byTime[reading.time] = reading }
        let done = now()
        let cutoff = done.addingTimeInterval(-Self.keepFor)
        entry.readings = byTime.values.filter { $0.time >= cutoff }.sorted { $0.time < $1.time }
        entry.fetchedAt = done
        entry.failed = false
        entries[key] = entry
    }

    /// api.weather.gov `/stations/{id}/observations?start=`, the request and parser scoring uses.
    static func nwsReadings(station: String, start: Date, client: any HTTPClient) async -> [OfficialReading]? {
        guard let url = ForecastVerifier.observationsURL(station: station, start: start), KnownHosts.isAllowed(url),
              let data = try? await client.get(url, headers: ["Accept": "application/geo+json"]),
              let observations = try? NWSObservationParser.decode(data) else { return nil }
        return observations.compactMap { observation in
            guard let temperature = observation.temperatureC, ObservationAnchor.isPlausible(temperature) else { return nil }
            return OfficialReading(time: observation.time, temperatureC: temperature)
        }
    }

    /// aviationweather.gov METARs for one station. An empty answer (204) is no readings, not a failure.
    static func metarReadings(station: String, start: Date, now: Date, client: any HTTPClient) async -> [OfficialReading]? {
        let hours = min(36, max(1, (now.timeIntervalSince(start) / 3600).rounded(.up)))
        let url = Endpoints.awcMetar(ids: [station], hours: hours)
        guard KnownHosts.isAllowed(url),
              let result = try? await client.fetch(url, headers: ["Accept": "application/json"]) else { return nil }
        if result.isNoContent { return [] }
        guard result.statusCode == 200 else { return nil }
        return METARClient.decodeMetars(result.data, loc: "", reference: now).compactMap { report in
            guard report.stationID.caseInsensitiveCompare(station) == .orderedSame,
                  let temperature = report.temperatureC, ObservationAnchor.isPlausible(temperature) else { return nil }
            return OfficialReading(time: report.time, temperatureC: temperature)
        }
    }

    /// Past `maxPlaces`, the cities asked about longest ago go.
    private func trim() {
        guard entries.count > Self.maxPlaces else { return }
        let newest = entries.sorted { $0.value.touched > $1.value.touched }.prefix(Self.maxPlaces / 2)
        entries = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }

    /// Waits for `task`, but not past `seconds`. It goes on by itself after that.
    private static func wait(for task: Task<Void, Never>, atMost seconds: TimeInterval) async {
        let (done, signal) = AsyncStream<Void>.makeStream()
        let watcher = Task {
            await task.value
            signal.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            signal.finish()
        }
        for await _ in done {}
        timer.cancel()
        watcher.cancel()
    }
}

extension ForecastVerifier {
    /// The station this city's forecasts are scored against, with the siting verdict the bias correction
    /// uses for it (`BiasCorrection.sitingPasses`). For the display anchor.
    ///
    /// Reads what is already saved and asks the network for nothing. Nil until the history is in memory, as
    /// for the winter scorecard's station abroad: the benchmark store may be busy reading its files before
    /// that. Nil for a city with no station yet.
    public func officialStationIfKnown(for key: String, cityElevationM: Double?) async -> OfficialStation? {
        guard isLoaded, let station = await winterStationIfLoaded(for: key), !station.id.isEmpty else { return nil }
        let pick = await benchmarkStation(for: key)
        // The benchmark pick holds the distance and elevation. One for another station says nothing here.
        let described = pick.flatMap { $0.stationID.caseInsensitiveCompare(station.id) == .orderedSame ? $0 : nil }
        let siting = described.map {
            $0.verified != false && BiasCorrection.sitingPasses(distanceKm: $0.distanceKm,
                                                                stationElevationM: $0.elevationM,
                                                                cityElevationM: cityElevationM)
        } ?? false
        let isUS = AppliedTemperatureWeightStore.isUSALocationKey(key)
        return OfficialStation(id: station.id, name: described?.name, feed: isUS ? .nwsStation : .metarReport,
                               sitingOK: siting)
    }
}
