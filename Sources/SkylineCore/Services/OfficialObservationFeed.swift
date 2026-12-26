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
///   itself, and the next refresh has its answer;
/// * the readings are also kept in one small file, `official-readings.json`, so the first forecast after a
///   launch, painted from the cache before anything is fetched, already has today's measured high and low,
///   and the reading for "now" when it is still young enough.
public actor OfficialObservationFeed {
    /// The app's. It asks for nothing, and keeps nothing on disk, in a unit test
    /// (`RRFSBackfill.automaticallyFetch`).
    public static let shared = OfficialObservationFeed(
        directory: RRFSBackfill.automaticallyFetch ? ObservationAnchorDecayStore.defaultDirectory() : nil)

    public static let fileName = "official-readings.json"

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
    private let directory: URL?
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<Void, Never>] = [:]
    private var loaded = false
    /// Raised by `reset()`, so a request that was out when the readings were cleared doesn't put them back.
    private var generation = 0

    /// - Parameters:
    ///   - fetches: false makes no request. The default is false in a unit test.
    ///   - directory: where the readings are kept between launches. Nil keeps them in memory only.
    public init(now: @escaping @Sendable () -> Date = { Date() },
                isEnabled: @escaping @Sendable () -> Bool = { ObservationAnchor.isEnabled() },
                fetches: @escaping @Sendable () -> Bool = { RRFSBackfill.automaticallyFetch },
                directory: URL? = nil) {
        self.now = now
        self.isEnabled = isEnabled
        self.fetches = fetches
        self.directory = directory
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
        load()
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

    /// What is in hand for a city, from memory or the saved file, without asking for anything.
    public func snapshot(_ key: String) -> OfficialObservations? {
        load()
        guard let entry = entries[key], let fetchedAt = entry.fetchedAt else { return nil }
        return OfficialObservations(stationID: entry.stationID, readings: entry.readings, fetchedAt: fetchedAt)
    }

    /// Forgets every city's readings and deletes the saved file ("Reset Accuracy Data"). A request that is
    /// out leaves nothing behind.
    public func reset() {
        loaded = true
        generation += 1
        entries = [:]
        if let directory {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.fileName))
        }
    }

    /// Test seam: readings as a fetch would have left them.
    func seed(_ observations: OfficialObservations, key: String) {
        load()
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
        let started = generation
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
        // The station may have changed, or the readings been reset, while the request was out.
        guard generation == started, var entry = entries[key],
              entry.stationID.caseInsensitiveCompare(station.id) == .orderedSame else { return }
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
        save()
    }

    /// api.weather.gov `/stations/{id}/observations?start=`, the request scoring makes. The whole reply is
    /// kept: wind, gust, dew point, humidity, pressure and visibility beside the temperature.
    static func nwsReadings(station: String, start: Date, client: any HTTPClient) async -> [OfficialReading]? {
        guard let url = ForecastVerifier.observationsURL(station: station, start: start), KnownHosts.isAllowed(url),
              let data = try? await client.get(url, headers: ["Accept": "application/geo+json"]) else { return nil }
        return try? OfficialReadingDecoder.nwsReadings(data)
    }

    /// aviationweather.gov METARs for one station. An empty answer (204) is no readings, not a failure.
    static func metarReadings(station: String, start: Date, now: Date, client: any HTTPClient) async -> [OfficialReading]? {
        let hours = min(36, max(1, (now.timeIntervalSince(start) / 3600).rounded(.up)))
        let url = Endpoints.awcMetar(ids: [station], hours: hours)
        guard KnownHosts.isAllowed(url),
              let result = try? await client.fetch(url, headers: ["Accept": "application/json"]) else { return nil }
        if result.isNoContent { return [] }
        guard result.statusCode == 200 else { return nil }
        return OfficialReadingDecoder.metarReadings(result.data, station: station, reference: now)
    }

    // MARK: The file

    private struct SavedCity: Codable {
        var s: String
        var f: Date
        var r: [OfficialReading]
    }

    private struct File: Codable {
        var version = 1
        var cities: [String: SavedCity]
    }

    /// Reads the saved readings once. A saved city has not been asked about in this launch, so its first
    /// refresh makes a request whatever the file's age: only what is still young anchors "now".
    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let directory,
              let data = try? Data(contentsOf: directory.appendingPathComponent(Self.fileName)) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let file = try? decoder.decode(File.self, from: data), file.version == 1 else { return }
        let t = now()
        let cutoff = t.addingTimeInterval(-Self.keepFor)
        for (key, saved) in file.cities where entries[key] == nil && !saved.s.isEmpty {
            let readings = saved.r.filter {
                $0.time >= cutoff && $0.time <= t.addingTimeInterval(ObservationAnchor.maxFutureSkew)
                    && ObservationAnchor.isPlausible($0.temperatureC)
            }.sorted { $0.time < $1.time }
            guard !readings.isEmpty, saved.f <= t.addingTimeInterval(ObservationAnchor.maxFutureSkew) else { continue }
            entries[key] = Entry(stationID: saved.s, readings: readings, fetchedAt: saved.f, attemptedAt: nil,
                                 touched: saved.f)
        }
    }

    private func save() {
        guard let directory else { return }
        var cities: [String: SavedCity] = [:]
        for (key, entry) in entries {
            guard let fetchedAt = entry.fetchedAt, !entry.readings.isEmpty else { continue }
            cities[key] = SavedCity(s: entry.stationID, f: fetchedAt, r: entry.readings)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(File(cities: cities)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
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
    /// Reads what is already saved and asks the network for nothing. Nil for a city with no station yet.
    ///
    /// Until the history is in memory the answer is the one given before the app last quit, which is kept
    /// with the small state (`savedAnchorStation`): the benchmark store, which holds the station's distance
    /// and elevation, may be busy reading its files until then. So the first forecast after a launch is
    /// anchored too. Nil when nothing has been read at all, and for a city that had no answer saved.
    public func officialStationIfKnown(for key: String, cityElevationM: Double?) async -> OfficialStation? {
        guard isLoaded else { return savedAnchorStation(for: key) }
        guard let station = await winterStationIfLoaded(for: key), !station.id.isEmpty else {
            noteAnchorStation(nil, key: key)
            return nil
        }
        let pick = await benchmarkStation(for: key)
        // The benchmark pick holds the distance and elevation. One for another station says nothing here.
        let described = pick.flatMap { $0.stationID.caseInsensitiveCompare(station.id) == .orderedSame ? $0 : nil }
        let siting = described.map {
            $0.verified != false && BiasCorrection.sitingPasses(distanceKm: $0.distanceKm,
                                                                stationElevationM: $0.elevationM,
                                                                cityElevationM: cityElevationM)
        } ?? false
        let isUS = AppliedTemperatureWeightStore.isUSALocationKey(key)
        let official = OfficialStation(id: station.id, name: described?.name, feed: isUS ? .nwsStation : .metarReport,
                                       sitingOK: siting)
        noteAnchorStation(official, key: key)
        return official
    }
}
