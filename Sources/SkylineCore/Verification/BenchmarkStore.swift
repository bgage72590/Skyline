import Foundation

/// Isolated, unsynced measurement store for Accuracy PR 1.
/// Path: Application Support / SkylineIdentity / verification/benchmark/.
/// Never writes to verified.jsonl, accuracy.json, or sync.json. Caps retention and total size.
///
/// Saves only append their own rows. Once a day (or an hour after the files pass `maxTotalBytes`) `prune` drops
/// what `BenchmarkRetention` no longer needs and rewrites the files that lost rows.
public actor BenchmarkStore {
    public static let retentionDays = 45.0
    /// Rows per city in each file. Hourly pairs count per source, so a source checked 20 times an hour
    /// can't push out the others.
    public static let maxRecordsPerCity = 4_000
    public static let maxTotalBytes = 10 * 1024 * 1024
    public static let metNorwayIssueInterval: TimeInterval = 3 * 3600
    /// Fix 4: record MET samples only when cache fetchedAt is this fresh (derived; no new hour literal).
    public static var metNorwaySampleMaxAge: TimeInterval { metNorwayIssueInterval }
    /// One day in seconds (named so Form4 expiry / negative-cache literals stay readable).
    public static let secondsPerDay: TimeInterval = 86_400
    /// Fix 4: drop pending whose valid is older than this without an observation.
    public static let metPendingExpiry: TimeInterval = 2 * secondsPerDay
    /// Fix 4: hard cap on met-pending.jsonl rows (global backstop).
    public static let metPendingCap = 10_000
    /// H1: per-city pending cap (~12 fetches × 120 hours). Non-binding, but at least six fetches.
    public static let metPendingPerCityCap = 1_500
    /// H1: cap eviction never drops a row whose valid time is inside this many hours.
    public static let metPendingProtectHours: Double = 6
    /// H2: a station with no METAR rows after this long is retired on the next successful batch.
    static let metarDeadStationAfter: TimeInterval = 3 * 3600
    /// H2: unverified picks (and network failures) recheck after this long, not the 7-day cache.
    static let unverifiedStationRecheck: TimeInterval = 6 * 3600
    /// H2: liveness check covers the nearest this-many METAR candidates in one AWC request.
    static let livenessCandidateCount = 5

    public struct Meta: Codable, Sendable {
        var station: MetarStationPick?
        var lastMetNorwayFetch: Date?
        var lastMetarBatch: Date?
        var lastSummaryAt: Date?
        var cityElevationM: Double?
        /// Review fix: negative / failure cache for the AWC station search.
        var noStationUntil: Date?
        var lastDailyIssue: Date?
        /// Fix 3: 24 h negative cache after a failed US NWS stations seed.
        var noUSStationSeedUntil: Date?
        /// H2: station IDs that returned no METARs, with the time they were marked dead (TTL 7 days).
        var deadStationIDs: [String: Date]?
        init(station: MetarStationPick? = nil, lastMetNorwayFetch: Date? = nil, lastMetarBatch: Date? = nil,
             lastSummaryAt: Date? = nil, cityElevationM: Double? = nil,
             noStationUntil: Date? = nil, lastDailyIssue: Date? = nil,
             noUSStationSeedUntil: Date? = nil, deadStationIDs: [String: Date]? = nil) {
            self.station = station; self.lastMetNorwayFetch = lastMetNorwayFetch
            self.lastMetarBatch = lastMetarBatch; self.lastSummaryAt = lastSummaryAt
            self.cityElevationM = cityElevationM
            self.noStationUntil = noStationUntil; self.lastDailyIssue = lastDailyIssue
            self.noUSStationSeedUntil = noUSStationSeedUntil
            self.deadStationIDs = deadStationIDs
        }
    }

    public struct GlobalMeta: Codable, Equatable, Sendable {
        var lastAWCBatchAt: Date?
        var knownStationIDs: [String] = []
        var requestCountWindowStart: Date?
        var requestCountInWindow: Int = 0
        /// When the on-disk prune last ran. Optional so older builds ignore it.
        var lastPruneAt: Date?
        init(lastAWCBatchAt: Date? = nil, knownStationIDs: [String] = [],
             requestCountWindowStart: Date? = nil, requestCountInWindow: Int = 0,
             lastPruneAt: Date? = nil) {
            self.lastAWCBatchAt = lastAWCBatchAt; self.knownStationIDs = knownStationIDs
            self.requestCountWindowStart = requestCountWindowStart
            self.requestCountInWindow = requestCountInWindow
            self.lastPruneAt = lastPruneAt
        }
    }

    private let directory: URL
    private let client: HTTPClient
    private let now: @Sendable () -> Date
    private var metadataLoaded = false
    private var historyLoaded = false
    private var didStartupMaintenance = false
    /// Files that don't match memory: rows were dropped, a line didn't decode, the file isn't there yet, or a
    /// finished day got its rain filled in (`scoreCompletedDays`). `prune` and `releaseIdleHistory` rewrite
    /// them. A dropped row that is read again after a crash is dropped again, and a day is filled in again.
    private var stale: Set<String> = []
    private var meta: [String: Meta] = [:]
    private var global = GlobalMeta()
    private var metars: [MetarObservationRecord] = []
    private var dailyIssues: [DailyForecastIssue] = []
    private var dailyObs: [DailyObservedExtremes] = []
    private var metCache: [String: MetNorwayCacheEntry] = [:]
    private var summaries: [String: BenchmarkSummary] = [:]
    /// Hourly Skyline/NWS/Best Match/MET Norway temps recorded for benchmark MAE (isolated).
    private var hourlyBench: [BenchmarkHourlyPair] = []
    /// Fix 4: MET Norway forecasts awaiting observations (additive file).
    private var metPending: [MetPendingSample] = []
    /// Compact training rows (Accuracy PR 2). Cap 200/city×target, 180 d, 2 MB hard ceiling.
    private var training: [TrainingRow] = []
    private var lastTrainingPruneAt: Date?
    /// METAR→AdaptiveWeighting pairs (non-US only; never written to verified.jsonl), packed to save heap.
    private var metarVerified = VerifiedHistory()
    /// Eagerly-loaded correction state (tiny); must not pull large jsonl history.
    private var correctionsFile = CorrectionsFile()
    private var correctionsLoaded = false
    /// Test seam: bytes written since last reset of the counter (append path only).
    private var bytesWrittenSeam = 0

    public init(directory: URL = BenchmarkStore.defaultDirectory(), client: HTTPClient = URLSessionHTTPClient(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.client = client
        self.now = now
    }

    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return SkylineIdentity.benchmarkDirectory(identity: SkylineIdentity.bundleID, base: base)
    }

    /// Parent of the classic verification directory → sibling `benchmark/`.
    public static func directoryAlongside(verification: URL) -> URL {
        verification.appendingPathComponent("benchmark", isDirectory: true)
    }

    // MARK: Public API

    public func summary(for key: String) -> BenchmarkSummary? {
        loadMetadata()
        // Summaries saved before `pairedHourly` existed get it from the one-time startup backfill, which reads the
        // hourly pairs. Once that has run, a summary is answered from metadata alone.
        if !didStartupMaintenance, summaries.isEmpty || summaries.values.contains(where: { $0.pairedHourly == nil }) {
            load()
        }
        return summaries[key]
    }

    public func station(for key: String) -> MetarStationPick? {
        loadMetadata()
        return meta[key]?.station
    }

    /// Flushes any dirty history files and releases all 7 in-memory jsonl collections so idle heap drops near zero.
    /// Metadata (`summaries`, `meta`, `global`, `metCache`, `correctionsFile`) stays resident.
    public func releaseIdleHistory() {
        guard historyLoaded else { return }
        writeStale()
        metars.removeAll(keepingCapacity: false)
        dailyIssues.removeAll(keepingCapacity: false)
        dailyObs.removeAll(keepingCapacity: false)
        hourlyBench.removeAll(keepingCapacity: false)
        metPending.removeAll(keepingCapacity: false)
        training.removeAll(keepingCapacity: false)
        metarVerified = VerifiedHistory()
        historyLoaded = false
    }

    var isHistoryLoadedForTesting: Bool { historyLoaded }

    public func metarCount(for key: String) -> Int {
        load()
        return metars.filter { $0.loc == key }.count
    }

    public func metarObservations(for key: String) -> [StationObservation] {
        load()
        return METARClient.asStationObservations(metars.filter { $0.loc == key })
    }

    /// Persist NWS temperatures (already fetched by verifyIfDue) so US daily high/low can reach 20 distinct hours.
    /// Each reading keeps whether it was precipitating and its hourly amount, so a finished day's hours can be
    /// labelled wet or dry the way a forecast hour is (`scoreCompletedDays`).
    public func recordNWSTemps(key: String, stationID: String?, obs: [StationObservation]) {
        load()
        assertOffMain()
        let have = Set(metars.filter { $0.loc == key }.map(\.time))
        var seen = have
        let rows = obs.compactMap { o -> MetarObservationRecord? in
            guard let t = o.temperatureC, seen.insert(o.time).inserted else { return nil }
            return MetarObservationRecord(loc: key, stationID: o.stationID ?? stationID ?? METARClient.unknownNWSStationID, time: o.time, temperatureC: t,
                                          windKmh: o.windKmh, wet: o.precipitating, precipMM: o.precipLastHourMM)
        }
        guard !rows.isEmpty else { return }
        metars.append(contentsOf: rows)
        append(rows, to: "metars.jsonl")
        pruneIfDue()
    }

    public func dailyObsCount(for key: String) -> Int {
        load()
        return dailyObs.filter { $0.loc == key }.count
    }

    /// Daily forecast issues retained for `key` (after DST scrub on load/prune).
    public func dailyIssues(for key: String) -> [DailyForecastIssue] {
        load()
        return dailyIssues.filter { $0.loc == key }
    }

    public func dailyIssueCount(for key: String) -> Int {
        load()
        return dailyIssues.filter { $0.loc == key }.count
    }

    public func hourlyBenchCount(for key: String) -> Int {
        load()
        return hourlyBench.filter { $0.loc == key }.count
    }

    /// Stored hourly pairs for one city. Read-only: does not compact, prune, or rewrite.
    public func hourlyPairs(for key: String) -> [BenchmarkHourlyPair] {
        load()
        return hourlyBench.filter { $0.loc == key }
    }

    public func totalByteSize() -> Int {
        load()
        return Self.fileNames.reduce(0) { $0 + fileSize($1) }
    }

    private static let fileNames = ["metars.jsonl", "daily-issues.jsonl", "daily-obs.jsonl", "hourly.jsonl",
                                    "met-cache.json", "meta.json", "global.json", "summaries.json",
                                    "training.jsonl", "corrections.json", "metar-verified.jsonl", "met-pending.jsonl"]

    /// Bytes appended via `append` since the last `resetBytesWrittenSeam()` (B3 test seam).
    public func bytesWrittenSinceSeamReset() -> Int { bytesWrittenSeam }
    public func resetBytesWrittenSeam() { bytesWrittenSeam = 0 }

    public func trainingCount(for key: String) -> Int {
        load(); loadCorrectionsOnly()
        return training.filter { $0.loc == key }.count
    }

    public func trainingRows(for key: String, target: CorrectionTarget? = nil) -> [TrainingRow] {
        load()
        return training.filter { $0.loc == key && (target == nil || $0.target == target) }
    }

    public func metarVerifiedCount(for key: String) -> Int {
        load()
        return metarVerified.count(for: key)
    }

    public func metarVerifiedRecords(for key: String) -> [VerifiedRecord] {
        load()
        return metarVerified.records(for: key)
    }

    public func distinctMetarDays(for key: String) -> Int {
        load()
        let days = Set(metars.filter { $0.loc == key }.map { Int($0.time.timeIntervalSince1970 / 86400) })
        return days.count
    }

    /// Eager corrections.json only — never loads large jsonl (B16).
    public func loadCorrectionsOnly() {
        guard !correctionsLoaded else { return }
        correctionsLoaded = true
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: directory.appendingPathComponent("corrections.json")),
           let f = try? Self.decoder.decode(CorrectionsFile.self, from: data) {
            correctionsFile = f
        }
    }

    public func correctionsSnapshot() -> CorrectionsFile {
        loadCorrectionsOnly()
        return correctionsFile
    }

    public func correctionEntry(loc: String, target: CorrectionTarget) -> CorrectionEntry? {
        loadCorrectionsOnly()
        return correctionsFile.entry(loc: loc, target: target)
    }

    /// Writes the learned corrections. Past the size cap the places used longest ago are dropped, never `loc`
    /// (the one just updated). The save used to be skipped instead, so past about 50 places nothing learned
    /// reached the disk and every relaunch went back to the corrections of the day the file filled up.
    public func saveCorrections(_ file: CorrectionsFile, keeping loc: String? = nil,
                                maxBytes: Int = BiasCorrection.correctionsMaxBytes) {
        assertOffMain()
        loadCorrectionsOnly()
        var file = file
        var data: Data?
        file.dropOldestPlaces(keeping: loc) { candidate in
            data = try? Self.encoder.encode(candidate)
            return data.map { $0.count <= maxBytes } ?? true // unencodable: dropping places wouldn't help
        }
        correctionsFile = file
        guard let data, data.count <= maxBytes else { return }
        try? data.write(to: directory.appendingPathComponent("corrections.json"), options: .atomic)
    }

    /// Clears every benchmark / correction / training file (B15).
    public func reset() {
        assertOffMain()
        metars = []; dailyIssues = []; dailyObs = []; hourlyBench = []; metPending = []
        training = []; metarVerified = VerifiedHistory(); metCache = [:]; summaries = [:]
        meta = [:]; global = GlobalMeta()
        correctionsFile = CorrectionsFile(); correctionsLoaded = true
        metadataLoaded = true; historyLoaded = true; didStartupMaintenance = true
        lastPruneAt = nil; lastTrainingPruneAt = nil; bytesWrittenSeam = 0
        stale = []
        for name in Self.fileNames {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: Fix 3 — US station seed helpers

    public func shouldSkipUSStationSeed(key: String, now: Date) -> Bool {
        loadMetadata()
        if let until = meta[key]?.noUSStationSeedUntil, now < until { return true }
        return false
    }

    /// A US place turned out to have no official station (`ForecastVerifier.forgetStation`). The station
    /// that stood in for one goes, so the siting rule fails and nothing is corrected against it.
    public func forgetStation(key: String) {
        loadMetadata()
        guard meta[key]?.station != nil else { return }
        meta[key]?.station = nil
        saveMeta()
    }

    public func noteUSStationSeedFailure(key: String, until: Date) {
        loadMetadata()
        meta[key, default: Meta()].noUSStationSeedUntil = until
        saveMeta()
    }

    /// A station was found for the place after all (`ForecastVerifier.adoptFallbackStation`): the list is
    /// looked at again when the station is due, not a day after the failure.
    public func clearUSStationSeedFailure(key: String) {
        loadMetadata()
        guard meta[key]?.noUSStationSeedUntil != nil else { return }
        meta[key]?.noUSStationSeedUntil = nil
        saveMeta()
    }

    /// The airport that can stand in for a US place whose gridpoint list has no official station on it.
    /// Nothing is saved here: the caller seeds what it takes (`seedStation`).
    ///
    /// A station has to report METARs and pass the siting rule (`BiasCorrection.sitingPasses`: 25 km and
    /// 100 m, or 15 km while the city's elevation isn't known), which keeps it inside the 50 km any truth
    /// station is held to. `preferred` is the station the city's pairs are already scored against. It is
    /// taken when it passes, so the truth series goes on unbroken. Otherwise the nearest one that has
    /// reported in the last 6 hours is, and the nearest of all when none has or AWC can't say.
    ///
    /// No request when the station already seeded is the preferred one and passes. Otherwise one for the
    /// stations around the point, and a second, for their METARs, only to choose between several.
    /// Nil when nothing passes or the stations can't be asked for.
    public func usFallbackStation(key: String, near point: Coordinate, cityElevationM: Double?,
                                  preferring preferred: String?) async -> MetarStationPick? {
        loadMetadata()
        assertOffMain()
        let cityZ = cityElevationM ?? meta[key]?.cityElevationM
        func passes(_ distanceKm: Double, _ elevationM: Double?) -> Bool {
            distanceKm <= METARClient.maxStationDistanceKm
                && BiasCorrection.sitingPasses(distanceKm: distanceKm, stationElevationM: elevationM, cityElevationM: cityZ)
        }
        let preferred = TruthStation.normalized(preferred)
        if let seeded = meta[key]?.station, seeded.stationID.uppercased() == preferred,
           NWSObservationParser.hasICAOStyleID(seeded.stationID), passes(seeded.distanceKm, seeded.elevationM) {
            return seeded
        }
        let box = METARClient.searchBBox(around: point)
        guard noteRequest(),
              let result = try? await client.fetch(Endpoints.awcStationInfo(bbox: box.0, box.1, box.2, box.3),
                                                   headers: ["Accept": "application/json"]),
              (200..<300).contains(result.statusCode), !result.isNoContent else { return nil }
        let dead = activeDeadStationIDs(key: key)
        let eligible = METARClient.rankCandidates(METARClient.decodeStations(result.data), near: point).filter {
            !dead.contains($0.id) && passes(NexradStation.distanceKm(point, $0.coordinate), $0.elevationM)
        }
        guard var chosen = eligible.first else { return nil }
        if let match = eligible.first(where: { $0.id == preferred }) {
            chosen = match
        } else if eligible.count > 1 {
            let top = Array(eligible.prefix(Self.livenessCandidateCount))
            if noteRequest(),
               let live = try? await client.fetch(Endpoints.awcMetar(ids: top.map(\.id), hours: 6),
                                                  headers: ["Accept": "application/json"]),
               (200..<300).contains(live.statusCode), !live.isNoContent {
                let reported = Set(METARClient.decodeMetars(live.data, loc: key, reference: now()).map(\.stationID))
                chosen = top.first { reported.contains($0.id) } ?? chosen
            }
        }
        let distance = NexradStation.distanceKm(point, chosen.coordinate)
        let delta = cityZ.flatMap { city in chosen.elevationM.map { $0 - city } }
        return MetarStationPick(stationID: chosen.id, name: chosen.name, coordinate: chosen.coordinate,
                                elevationM: chosen.elevationM, distanceKm: distance, elevationDeltaM: delta,
                                pickedAt: now())
    }

    // MARK: Fix 4 — MET Norway pending

    public func metNorwayFetchedAt(for key: String) -> Date? {
        loadMetadata()
        return metCache[key]?.fetchedAt
    }

    /// Pending rows for one city (tests and migration checks).
    public func metPendingSamples(for key: String? = nil) -> [MetPendingSample] {
        load()
        guard let key else { return metPending }
        return metPending.filter { $0.loc == key }
    }

    /// Append MET pending samples once per MET fetch. Freshness guard is unchanged.
    /// New rows store `issued` = `fetchedAt` (when the forecast was obtained), not the refresh clock.
    /// Dedupe key is (loc, fetchedAt, valid hour). An unchanged value from an earlier fetch within 1 h is skipped.
    public func recordMetPending(key: String, issued: Date, hours: [MetNorwayHour], fetchedAt: Date?) {
        load()
        assertOffMain()
        guard let fetchedAt, issued.timeIntervalSince(fetchedAt) <= Self.metNorwaySampleMaxAge,
              issued.timeIntervalSince(fetchedAt) >= 0 else { return }
        let aligned = ForecastSampler.metNorwayHourlyValues(fetchedAt: fetchedAt, hours: hours)
        // Lead-ladder samples (valid = issued + lead, often off the hour) are kept only when the
        // series has no on-the-hour times. Live MET hours are on the hour, so this is the pre-H1 path.
        let values: [(valid: Date, t: Double)] = aligned.isEmpty
            ? ForecastSampler.metNorwayLeadValues(location: key, issued: issued, hours: hours).filter { $0.valid > issued }
            : aligned
        let mine = metPending.filter { $0.loc == key }
        struct FK: Hashable { var fetched: Date; var hour: Int }
        var seen = Set(mine.compactMap { row -> FK? in
            guard let f = row.fetchedAt else { return nil }
            return FK(fetched: f, hour: ForecastSampler.hourBucket(row.valid))
        })
        var fresh: [MetPendingSample] = []
        for (valid, t) in values {
            let hour = ForecastSampler.hourBucket(valid)
            let fetchKey = FK(fetched: fetchedAt, hour: hour)
            guard seen.insert(fetchKey).inserted else { continue }
            let sameValueRecently = mine.contains { existing in
                guard let earlier = existing.fetchedAt else { return false }
                guard ForecastSampler.hourBucket(existing.valid) == hour, existing.forecastC == t else { return false }
                let delta = fetchedAt.timeIntervalSince(earlier)
                return delta > 0 && delta <= 3600
            }
            if sameValueRecently { continue }
            fresh.append(MetPendingSample(loc: key, issued: fetchedAt, valid: valid, forecastC: t, fetchedAt: fetchedAt))
        }
        guard !fresh.isEmpty else { return }
        metPending.append(contentsOf: fresh)
        append(fresh, to: "met-pending.jsonl")
        pruneMetPending()
    }

    /// Score due MET pending against observations; remove scored/expired samples.
    public func scoreMetPending(key: String, observations obs: [StationObservation],
                                now: Date) -> [BenchmarkHourlyPair] {
        load()
        assertOffMain()
        var pairs: [BenchmarkHourlyPair] = []
        var keep: [MetPendingSample] = []
        var removed = false
        let dueCutoff = now.addingTimeInterval(-20 * 60)
        let expiryCutoff = now.addingTimeInterval(-Self.metPendingExpiry)
        for s in metPending {
            guard s.loc == key else { keep.append(s); continue }
            if s.valid <= expiryCutoff { removed = true; continue }
            if s.valid <= dueCutoff, let o = ObservationAggregator.observe(obs, validTime: s.valid),
               let ot = o.t {
                pairs.append(BenchmarkHourlyPair(loc: s.loc, issued: s.fetchedAt ?? s.issued, valid: s.valid,
                                                 kind: .metNorway, forecastC: s.forecastC, observedC: ot))
                removed = true
                continue
            }
            keep.append(s)
        }
        if removed {
            metPending = keep
            stale.insert("met-pending.jsonl")
        }
        return pairs
    }

    private func pruneMetPending() {
        let t = now()
        let expiryCutoff = t.addingTimeInterval(-Self.metPendingExpiry)
        let kept = applyMetPendingCaps(migrateMetPending(metPending.filter { $0.valid > expiryCutoff }), now: t)
        guard kept.count != metPending.count else { return }
        metPending = kept
        stale.insert("met-pending.jsonl")
    }

    /// Drop off-hour legacy rows (no fetchedAt) and collapse the rest to one per (loc, hour, value).
    private func migrateMetPending(_ rows: [MetPendingSample]) -> [MetPendingSample] {
        let modern = rows.filter { $0.fetchedAt != nil }
        let legacy = rows.filter { $0.fetchedAt == nil && ForecastSampler.isOnTheHour($0.valid) }
        struct LK: Hashable { var loc: String; var hour: Int; var forecastC: Double }
        var best: [LK: MetPendingSample] = [:]
        for row in legacy {
            let k = LK(loc: row.loc, hour: ForecastSampler.hourBucket(row.valid), forecastC: row.forecastC)
            if let cur = best[k] {
                if row.issued > cur.issued { best[k] = row }
            } else {
                best[k] = row
            }
        }
        return modern + best.values
    }

    private func applyMetPendingCaps(_ rows: [MetPendingSample], now t: Date) -> [MetPendingSample] {
        let protectUntil = t.addingTimeInterval(Self.metPendingProtectHours * 3600)
        var byCity = Dictionary(grouping: rows, by: \.loc)
        for city in byCity.keys {
            byCity[city] = capMetPendingCity(byCity[city] ?? [], protectUntil: protectUntil)
        }
        var all = byCity.values.flatMap { $0 }
        if all.count > Self.metPendingCap {
            all = capMetPendingGlobal(all, protectUntil: protectUntil)
        }
        return all
    }

    /// Evict unprotected rows until the city is within the cap. Protected rows are never dropped (I2).
    private func capMetPendingCity(_ rows: [MetPendingSample], protectUntil: Date) -> [MetPendingSample] {
        let protectedCount = rows.reduce(0) { $0 + ($1.valid <= protectUntil ? 1 : 0) }
        let unprotectedCount = rows.count - protectedCount
        let room = max(Self.metPendingPerCityCap, protectedCount)
        let allowedUnprotected = room - protectedCount
        guard unprotectedCount > allowedUnprotected else { return rows }
        let dropCount = unprotectedCount - allowedUnprotected
        let unprotected = rows.enumerated().filter { $0.element.valid > protectUntil }
        let drop = Set(metPendingEvictionOrder(unprotected).prefix(dropCount))
        return rows.enumerated().compactMap { drop.contains($0.offset) ? nil : $0.element }
    }

    /// Same eviction order as a city, taking from the largest city first, never a protected row.
    private func capMetPendingGlobal(_ rows: [MetPendingSample], protectUntil: Date) -> [MetPendingSample] {
        var byCity = Dictionary(grouping: rows, by: \.loc)
        func total() -> Int { byCity.values.reduce(0) { $0 + $1.count } }
        var spins = rows.count + 1
        while total() > Self.metPendingCap && spins > 0 {
            spins -= 1
            let cities = byCity.keys.sorted { a, b in
                let ca = byCity[a]?.count ?? 0, cb = byCity[b]?.count ?? 0
                return ca == cb ? a < b : ca > cb
            }
            var evicted = false
            for city in cities {
                var cityRows = byCity[city] ?? []
                let unprotected = cityRows.enumerated().filter { $0.element.valid > protectUntil }
                guard let victim = metPendingEvictionOrder(unprotected).first else { continue }
                cityRows.remove(at: victim)
                byCity[city] = cityRows
                evicted = true
                break
            }
            if !evicted { break }
        }
        return byCity.values.flatMap { $0 }
    }

    /// Indices to evict first: superseded (oldest issued) copies, then farthest-future rows.
    private func metPendingEvictionOrder(_ rows: [(offset: Int, element: MetPendingSample)]) -> [Int] {
        let groups = Dictionary(grouping: rows) { ForecastSampler.hourBucket($0.element.valid) }
        var superseded: [(offset: Int, element: MetPendingSample)] = []
        var keepers: [(offset: Int, element: MetPendingSample)] = []
        for (_, group) in groups {
            let sorted = group.sorted { a, b in
                let ia = a.element.fetchedAt ?? a.element.issued
                let ib = b.element.fetchedAt ?? b.element.issued
                if ia != ib { return ia < ib }
                return a.offset < b.offset
            }
            if sorted.count > 1 {
                superseded.append(contentsOf: sorted.dropLast())
                if let last = sorted.last { keepers.append(last) }
            } else {
                keepers.append(contentsOf: sorted)
            }
        }
        superseded.sort { a, b in
            let ia = a.element.fetchedAt ?? a.element.issued
            let ib = b.element.fetchedAt ?? b.element.issued
            if ia != ib { return ia < ib }
            return a.offset < b.offset
        }
        keepers.sort { a, b in
            if a.element.valid != b.element.valid { return a.element.valid > b.element.valid }
            return a.offset < b.offset
        }
        return (superseded + keepers).map(\.offset)
    }

    /// US cities keep the NWS/ASOS path; non-US cities pick a METAR within 50 km that has reported recently.
    public func ensureStation(key: String, near point: Coordinate, isUS: Bool,
                              cityElevationM: Double? = nil) async -> MetarStationPick? {
        load()
        assertOffMain()
        if isUS { return nil }
        if let s = meta[key]?.station {
            let fresh = now().timeIntervalSince(s.pickedAt) < METARClient.stationCacheDays * Self.secondsPerDay
            let recheckDue = s.verified == false && s.verifiedRecheckAt.map { now() >= $0 } == true
            if fresh && !recheckDue { return s }
        }
        if meta[key]?.station == nil, let until = meta[key]?.noStationUntil, now() < until { return nil }
        let box = METARClient.searchBBox(around: point)
        let url = Endpoints.awcStationInfo(bbox: box.0, box.1, box.2, box.3)
        guard noteRequest(),
              let result = try? await client.fetch(url, headers: ["Accept": "application/json"]),
              (200..<300).contains(result.statusCode) || result.isNoContent else {
            noteStationNetworkFailure(key: key)
            return meta[key]?.station
        }
        let stations = result.isNoContent ? [] : METARClient.decodeStations(result.data)
        let dead = activeDeadStationIDs(key: key)
        let ranked = METARClient.rankCandidates(stations, near: point).filter { !dead.contains($0.id) }
        guard !ranked.isEmpty else {
            var m = meta[key] ?? Meta()
            m.station = nil
            m.noStationUntil = now().addingTimeInterval(METARClient.stationCacheDays * Self.secondsPerDay)
            m.cityElevationM = cityElevationM
            meta[key] = m
            saveMeta()
            return nil
        }
        let top = Array(ranked.prefix(Self.livenessCandidateCount))
        guard noteRequest(),
              let live = try? await client.fetch(Endpoints.awcMetar(ids: top.map(\.id), hours: 6),
                                                 headers: ["Accept": "application/json"]),
              (200..<300).contains(live.statusCode) || live.isNoContent else {
            noteStationNetworkFailure(key: key)
            return meta[key]?.station
        }
        let reported = Set(METARClient.decodeMetars(live.isNoContent ? Data() : live.data, loc: key, reference: now()).map(\.stationID))
        let chosen = top.first { reported.contains($0.id) } ?? ranked[0]
        let verified = reported.contains(chosen.id)
        let pick = stationPick(chosen, near: point, cityElevationM: cityElevationM,
                               verified: verified,
                               recheck: verified ? nil : now().addingTimeInterval(Self.unverifiedStationRecheck))
        var m = meta[key] ?? Meta()
        m.station = pick
        m.cityElevationM = cityElevationM
        m.noStationUntil = nil
        meta[key] = m
        if !global.knownStationIDs.contains(pick.stationID) {
            global.knownStationIDs.append(pick.stationID)
            saveGlobal()
        }
        saveMeta()
        return pick
    }

    /// Network failure keeps today's retry (6 h) and does not start the 7-day station cache.
    private func noteStationNetworkFailure(key: String) {
        if meta[key]?.station == nil {
            meta[key, default: Meta()].noStationUntil = now().addingTimeInterval(Self.unverifiedStationRecheck)
        } else if meta[key]?.station?.verified == false {
            meta[key]?.station?.verifiedRecheckAt = now().addingTimeInterval(Self.unverifiedStationRecheck)
        }
        saveMeta()
    }

    private func stationPick(_ station: METARClient.StationInfo, near point: Coordinate, cityElevationM: Double?,
                             verified: Bool, recheck: Date?) -> MetarStationPick {
        let dist = NexradStation.distanceKm(point, station.coordinate)
        let elevDelta = cityElevationM.flatMap { c in station.elevationM.map { $0 - c } }
        return MetarStationPick(stationID: station.id, name: station.name, coordinate: station.coordinate,
                                elevationM: station.elevationM, distanceKm: dist, elevationDeltaM: elevDelta,
                                pickedAt: now(), verified: verified, verifiedRecheckAt: recheck)
    }

    /// Dead IDs younger than the 7-day TTL. Expired entries are dropped.
    private func activeDeadStationIDs(key: String) -> Set<String> {
        let t = now()
        let ttl = METARClient.stationCacheDays * Self.secondsPerDay
        let dead = meta[key]?.deadStationIDs ?? [:]
        let live = dead.filter { t.timeIntervalSince($0.value) < ttl }
        if live.count != dead.count {
            meta[key]?.deadStationIDs = live.isEmpty ? nil : live
            saveMeta()
        }
        return Set(live.keys)
    }

    /// One batched AWC METAR request per hour for all known non-US stations.
    @discardableResult
    public func fetchMetarsIfDue(for key: String) async -> [MetarObservationRecord] {
        load()
        assertOffMain()
        guard let station = meta[key]?.station else { return [] }
        let t = now()
        let jitter = METARClient.jitter(for: key)
        if let last = global.lastAWCBatchAt, t.timeIntervalSince(last) < METARClient.batchInterval + jitter {
            return metars.filter { $0.loc == key && $0.stationID == station.stationID }
        }
        let ids = Array(Set(meta.values.compactMap(\.station?.stationID) + [station.stationID])).sorted()
        guard !ids.isEmpty, noteRequest() else { return [] }
        let url = Endpoints.awcMetar(ids: ids, hours: 6)
        guard let result = try? await client.fetch(url, headers: ["Accept": "application/json"]) else {
            return []
        }
        global.lastAWCBatchAt = t
        saveGlobal()
        if result.statusCode == 429 || result.statusCode >= 500 || result.statusCode == 403 { return [] }
        if result.isNoContent { return [] }
        if result.isDeprecated { /* logged by caller if needed */ }
        // Decode once; assign each row to every city that shares that station.
        let byStation = Dictionary(grouping: METARClient.decodeMetars(result.data, loc: "", reference: t), by: \.stationID)
        var added: [MetarObservationRecord] = []
        for (city, m) in meta {
            guard let sid = m.station?.stationID, let rows = byStation[sid] else { continue }
            for r in rows {
                let rec = MetarObservationRecord(loc: city, stationID: r.stationID, time: r.time,
                                                 temperatureC: r.temperatureC, windKmh: r.windKmh,
                                                 wet: r.wet, raw: r.raw)
                if !metars.contains(where: { $0.loc == city && $0.stationID == rec.stationID
                    && abs($0.time.timeIntervalSince(rec.time)) < 30 }) {
                    metars.append(rec)
                    added.append(rec)
                }
            }
        }
        if !added.isEmpty {
            append(added, to: "metars.jsonl")
            pruneIfDue()
            recomputeSummaries(for: Set(added.map(\.loc)))
        }
        if (try? JSONSerialization.jsonObject(with: result.data)) is [Any] {
            retireDeadStations(now: t)
        }
        return added.filter { $0.loc == key }
    }

    /// A station with no METAR rows 3 h after it was picked is dead. The next ensureStation skips it.
    private func retireDeadStations(now t: Date) {
        var retired: [String] = []
        var updates: [String: Meta] = [:]
        let ttl = METARClient.stationCacheDays * Self.secondsPerDay
        for (city, m) in meta {
            guard let station = m.station else { continue }
            guard t.timeIntervalSince(station.pickedAt) >= Self.metarDeadStationAfter else { continue }
            let hasRow = metars.contains { $0.loc == city && $0.stationID == station.stationID }
            if hasRow { continue }
            var dead = (m.deadStationIDs ?? [:]).filter { t.timeIntervalSince($0.value) < ttl }
            dead[station.stationID] = t
            var updated = m
            updated.deadStationIDs = dead
            updated.station = nil
            updates[city] = updated
            retired.append(station.stationID)
        }
        for (city, updated) in updates { meta[city] = updated }
        guard !retired.isEmpty else { return }
        let stillUsed = Set(meta.values.compactMap(\.station?.stationID))
        global.knownStationIDs.removeAll { retired.contains($0) && !stillUsed.contains($0) }
        saveMeta()
        saveGlobal()
    }

    /// Fetch MET Norway at most once per city per 3 h issuance; honour Expires / If-Modified-Since.
    @discardableResult
    public func fetchMetNorwayIfDue(key: String, coordinate: Coordinate) async -> [MetNorwayHour] {
        load()
        assertOffMain()
        let t = now()
        // Jitter the due time (0…4 min) so cities don't fire together on the hour.
        let dueAfter = Self.metNorwayIssueInterval + METARClient.jitter(for: key)
        if let last = meta[key]?.lastMetNorwayFetch, t.timeIntervalSince(last) < dueAfter {
            return metCache[key]?.hourly ?? []
        }
        guard noteRequest() else { return metCache[key]?.hourly ?? [] }
        let outcome = await METNorwayClient.fetch(coordinate: coordinate, loc: key, client: client,
                                                  cached: metCache[key], now: t)
        guard let outcome else { return metCache[key]?.hourly ?? [] }
        meta[key, default: Meta()].lastMetNorwayFetch = t
        saveMeta()
        // The decoded hours are all that is read back. The raw answer was most of this file.
        let entry = MetNorwayCacheEntry(loc: key, fetchedAt: t, lastModified: outcome.lastModified,
                                        expires: outcome.expires, body: Data(), hourly: outcome.hours)
        metCache[key] = entry
        saveMetCache()
        return outcome.hours
    }

    public func recordDailyIssues(_ issues: [DailyForecastIssue]) {
        load()
        assertOffMain()
        // Review fix: at most one issuance per city per 3 h, and only days that haven't started yet
        // (a same-day "forecast" is mostly observation and makes the daily MAE meaningless).
        var keep: [DailyForecastIssue] = []
        for (loc, rows) in Dictionary(grouping: issues, by: \.loc) {
            guard let issued = rows.map(\.issued).min() else { continue }
            if let last = meta[loc]?.lastDailyIssue, issued.timeIntervalSince(last) < Self.metNorwayIssueInterval { continue }
            let future = rows.filter { $0.localDay > $0.issued }
            guard !future.isEmpty else { continue }
            meta[loc, default: Meta()].lastDailyIssue = issued
            keep.append(contentsOf: future)
        }
        guard !keep.isEmpty else { return }
        saveMeta()
        dailyIssues.append(contentsOf: keep)
        append(keep, to: "daily-issues.jsonl")
        pruneIfDue()
    }

    public func recordHourlyPairs(_ pairs: [BenchmarkHourlyPair]) {
        load()
        assertOffMain()
        let cities = Set(pairs.map(\.loc))
        let stored = hourlyBench.filter { cities.contains($0.loc) }
        // Review fix: the same (city, source, issue, valid) pair is offered on every refresh; keep it once.
        struct K: Hashable { var loc: String; var kind: BenchmarkForecastKind; var issued: Date; var valid: Date }
        var seen = Set(stored.map { K(loc: $0.loc, kind: $0.kind, issued: $0.issued, valid: $0.valid) })
        let offered = pairs.filter { seen.insert(K(loc: $0.loc, kind: $0.kind, issued: $0.issued, valid: $0.valid)).inserted }
        // An hour that was just checked brings every earlier forecast for it along (up to 20 from MET Norway).
        let replaced = BenchmarkRetention.replaced(stored + offered, learning: learningPairs(in: cities))
        let fresh = zip(offered, replaced.suffix(offered.count)).compactMap { $1 ? nil : $0 }
        guard !fresh.isEmpty else { return }
        hourlyBench.append(contentsOf: fresh)
        append(fresh, to: "hourly.jsonl")
        pruneIfDue()
        recomputeSummaries(for: cities)
    }

    /// Tells which pairs hourly correction still learns from: the recent Skyline pairs of a city without a verified
    /// history. A US city learns from verified.jsonl instead, and its pairs here are only for the comparison.
    private func learningPairs(in cities: Set<String>) -> (BenchmarkHourlyPair) -> Bool {
        let checkedByMetar = Set(metarVerified.keys)
        let learners = cities.filter { checkedByMetar.contains($0) || !AppliedTemperatureWeightStore.isUSALocationKey($0) }
        let since = now().addingTimeInterval(-Double(BenchmarkRetention.learningDays) * Self.secondsPerDay)
        return { $0.kind == .skyline && $0.valid >= since && learners.contains($0.loc) }
    }

    /// Score completed local days from METAR (or injected NWS) temperatures, and say whether each was wet
    /// (any wet hour from 6 AM to midnight) so its rain chance can be checked.
    public func scoreCompletedDays(key: String, timeZoneIdentifier: String,
                                   extraTemps: [(Date, Double)] = []) {
        load()
        assertOffMain()
        guard let tz = TimeZone(identifier: timeZoneIdentifier) else { return }
        let t = now()
        let stationRows = metars.filter { $0.loc == key }
        var temps = stationRows.compactMap { r -> (Date, Double)? in
            guard let c = r.temperatureC else { return nil }
            return (r.time, c)
        }
        temps.append(contentsOf: extraTemps)
        guard let earliest = temps.map(\.0).min() else { return }
        // The stored readings as observations, made only if some day's rain still has to be worked out.
        var madeReadings: [StationObservation]?
        func readings() -> [StationObservation] {
            if let madeReadings { return madeReadings }
            let made = METARClient.asStationObservations(stationRows)
            madeReadings = made
            return made
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        var day = cal.startOfDay(for: earliest)
        let last = cal.startOfDay(for: t)
        var newObs: [DailyObservedExtremes] = []
        while day < last {
            defer { day = cal.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86400) }
            if dailyObs.contains(where: { $0.loc == key && abs($0.localDay.timeIntervalSince(day)) < 1 }) { continue }
            guard let ext = LocalDayAggregator.extremes(temps: temps, day: day, timeZone: tz, now: t) else { continue }
            // Nil this soon after midnight more often than not: the day's last hours haven't settled.
            let rain = LocalDayAggregator.rainDay(readings(), day: day, timeZone: tz)
            let obs = DailyObservedExtremes(loc: key, localDay: day, timeZoneIdentifier: timeZoneIdentifier,
                                            highC: ext.high, lowC: ext.low, distinctHours: ext.hours,
                                            stationID: meta[key]?.station?.stationID,
                                            source: extraTemps.isEmpty ? "metar" : "nws_or_metar",
                                            wetDaytime: rain?.wet, rainLabeledHours: rain?.labeledHours)
            dailyObs.append(obs)
            newObs.append(obs)
        }
        if !newObs.isEmpty { append(newObs, to: "daily-obs.jsonl") }
        // A day scored before its last hours had settled gets its rain now. The row changes, so the file is
        // rewritten with the next flush (once per city per day). Only days young enough that every reading
        // is still stored are looked at; an older row from before rain was recorded stays as it is.
        let young = t.addingTimeInterval(-Double(BenchmarkRetention.everyMetarDays - 1) * Self.secondsPerDay)
        var filled = false
        for i in dailyObs.indices where dailyObs[i].loc == key && dailyObs[i].rainLabeledHours == nil
            && dailyObs[i].localDay >= young {
            guard let rain = LocalDayAggregator.rainDay(readings(), day: dailyObs[i].localDay, timeZone: tz) else { continue }
            dailyObs[i].wetDaytime = rain.wet
            dailyObs[i].rainLabeledHours = rain.labeledHours
            filled = true
        }
        if filled { stale.insert("daily-obs.jsonl") }
        if !newObs.isEmpty || filled { recomputeSummaries(for: [key]) }
    }

    /// Seed helpers for tests (bypass network).
    public func seedStation(_ pick: MetarStationPick, key: String) {
        load()
        meta[key, default: Meta()].station = pick
        if !global.knownStationIDs.contains(pick.stationID) { global.knownStationIDs.append(pick.stationID) }
        saveMeta(); saveGlobal()
    }

    public func seedMetars(_ rows: [MetarObservationRecord]) {
        load()
        metars.append(contentsOf: rows)
        append(rows, to: "metars.jsonl")
        prune(); recomputeSummaries()
    }

    public func seedDailyObs(_ rows: [DailyObservedExtremes]) {
        load()
        dailyObs.append(contentsOf: rows)
        append(rows, to: "daily-obs.jsonl")
        recomputeSummaries()
    }

    public func seedHourly(_ rows: [BenchmarkHourlyPair]) {
        load()
        hourlyBench.append(contentsOf: rows)
        append(rows, to: "hourly.jsonl")
        prune(); recomputeSummaries()
    }

    public func seedMetCache(_ entry: MetNorwayCacheEntry) {
        load()
        metCache[entry.loc] = entry
        saveMetCache()
    }

    public func forceRecomputeSummaries() {
        load()
        recomputeSummaries()
    }

    public func seedTraining(_ rows: [TrainingRow]) {
        load()
        recordTrainingRows(rows)
    }

    public func seedMetarVerified(_ rows: [VerifiedRecord]) {
        load()
        recordMetarVerified(rows)
    }

    public func seedCityElevation(_ m: Double?, key: String) {
        load()
        meta[key, default: Meta()].cityElevationM = m
        saveMeta()
    }

    // MARK: Accuracy PR 2 — training / METAR-verified / learn

    /// Append-only, idempotent on (loc, localDay, target). Prune at most once per day (B1 / B3 / c1).
    public func recordTrainingRows(_ rows: [TrainingRow]) {
        load()
        assertOffMain()
        var seen = Set(training.map(\.key))
        let fresh = rows.filter { seen.insert($0.key).inserted }
        guard !fresh.isEmpty else { return }
        training.append(contentsOf: fresh)
        append(fresh, to: "training.jsonl")
        pruneTrainingIfDue()
    }

    /// METAR-verified records for AdaptiveWeighting inputs. Key (loc, issued, valid). Never verified.jsonl.
    public func recordMetarVerified(_ rows: [VerifiedRecord]) {
        load()
        assertOffMain()
        struct K: Hashable { var loc: String; var issued: Date; var valid: Date }
        let cities = Set(rows.map(\.r.loc))
        var seen = Set<K>()
        for city in cities {
            metarVerified.forEach(for: city) { rec in
                seen.insert(K(loc: rec.r.loc, issued: rec.r.issued, valid: rec.r.valid))
            }
        }
        let fresh = rows.filter {
            $0.r.leadHours >= BiasCorrection.minLeadHoursForLearning
                && seen.insert(K(loc: $0.r.loc, issued: $0.r.issued, valid: $0.r.valid)).inserted
        }
        guard !fresh.isEmpty else { return }
        for rec in fresh { metarVerified.append(rec) }
        append(fresh, to: "metar-verified.jsonl")
        pruneIfDue()
    }

    /// Upsert hourly-target rows built from the verified pool (C1). Daily rows, `seedTraining`,
    /// and the foreign skyline path stay on first-wins `recordTrainingRows`.
    /// Replaces a same-key row only when it differs and `new.n >= old.n`. Rewrites `training.jsonl`
    /// once when any row was replaced; appends when rows were only added; writes nothing when unchanged.
    func upsertHourlyTrainingRows(_ rows: [TrainingRow]) {
        load()
        assertOffMain()
        var index: [String: Int] = [:]
        for (i, row) in training.enumerated() where index[row.key] == nil {
            index[row.key] = i
        }
        var replaced = false
        var added: [TrainingRow] = []
        for row in rows where row.target.isHourly {
            if let i = index[row.key] {
                let old = training[i]
                let differs = old.n != row.n || old.distinct != row.distinct || abs(old.sumE - row.sumE) > 1e-9
                if differs, row.n >= old.n {
                    training[i] = row
                    replaced = true
                }
            } else {
                index[row.key] = training.count
                training.append(row)
                added.append(row)
            }
        }
        if replaced {
            writeAll(training, to: "training.jsonl")
        } else if !added.isEmpty {
            append(added, to: "training.jsonl")
        }
        if replaced || !added.isEmpty { pruneTrainingIfDue() }
    }

    /// Build compact training rows from completed local days (uncorrected only). Idempotent.
    /// `verifiedHourlyRows == nil` keeps the tip skyline source (foreign / no verified pairs, C4).
    /// A non-nil array, even empty, means this key learns hourly targets from the verified pool only (C1).
    public func learnTraining(key: String, timeZoneIdentifier: String,
                              verifiedHourlyRows: [TrainingRow]? = nil) {
        // WeatherService calls corrections() with measurement off. Learning must not write
        // training.jsonl on that path (F2).
        guard AccuracyMeasurement.isEnabled() else { return }
        load()
        assertOffMain()
        guard let tz = TimeZone(identifier: timeZoneIdentifier) else { return }
        let t = now()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        var newRows: [TrainingRow] = []

        if let verifiedHourlyRows {
            upsertHourlyTrainingRows(verifiedHourlyRows)
        } else {
            // Hourly targets from skyline benchmark pairs (learningForecastC = uncorrected).
            let sky = hourlyBench.filter { $0.loc == key && $0.kind == .skyline
                && $0.valid.timeIntervalSince($0.issued) / 3600 >= BiasCorrection.minLeadHoursForLearning }
            let byDay = Dictionary(grouping: sky) { cal.startOfDay(for: $0.valid) }
            let today = cal.startOfDay(for: t)
            for (day, pairs) in byDay where day < today {
                let w = LocalDayAggregator.window(forDay: day, timeZone: tz)
                guard LocalDayAggregator.isComplete(w, now: t) else { continue }
                // Dedupe on the lock's key (loc, kind, issued, valid) — loc/kind are fixed above — so every
                // lead bucket keeps its own pairs for the same valid hour (review fix M4, B1/B2).
                struct PairKey: Hashable { var issued: Date; var valid: Date }
                var seenPairs = Set<PairKey>()
                let deduped = pairs.filter { seenPairs.insert(PairKey(issued: $0.issued, valid: $0.valid)).inserted }
                let byBucket = Dictionary(grouping: deduped) { CorrectionTarget(bucket: LeadBucket(leadHours: $0.valid.timeIntervalSince($0.issued) / 3600)) }
                for (target, rows) in byBucket {
                    let sumE = rows.reduce(0.0) { $0 + ($1.learningForecastC - $1.observedC) }
                    newRows.append(TrainingRow(loc: key, localDay: day, target: target,
                                               sumE: sumE, n: rows.count, distinct: Set(rows.map { Int($0.valid.timeIntervalSince1970 / 3600) }).count))
                    let byBlock = Dictionary(grouping: rows) { BiasCorrection.localHourBlock($0.valid, timeZone: tz) }
                    for (block, blockRows) in byBlock {
                        let blockSum = blockRows.reduce(0.0) { $0 + ($1.learningForecastC - $1.observedC) }
                        newRows.append(TrainingRow(loc: key, localDay: day, target: target,
                                                   sumE: blockSum, n: blockRows.count,
                                                   distinct: Set(blockRows.map { Int($0.valid.timeIntervalSince1970 / 3600) }).count,
                                                   hourBlock: block))
                    }
                }
            }
        }

        // Daily high/low: D+1 issue raw hourly max/min vs observed hourly-slot max/min (B2).
        let temps = metars.filter { $0.loc == key }.compactMap { r -> (Date, Double)? in
            guard let c = r.temperatureC else { return nil }
            return (r.time, c)
        }
        for obs in dailyObs where obs.loc == key {
            guard let slots = BiasCorrection.hourlySlotExtremes(temps: temps, day: obs.localDay,
                                                                timeZone: tz, now: t) else { continue }
            let issue = dailyIssues.filter {
                $0.loc == key && abs($0.localDay.timeIntervalSince(obs.localDay)) < 1 && $0.issued < obs.localDay
            }.max(by: { $0.issued < $1.issued })
            guard let issue else { continue }
            if let rawHi = issue.rawHourlyMaxC {
                newRows.append(TrainingRow(loc: key, localDay: obs.localDay, target: .dailyHigh,
                                           sumE: rawHi - slots.high, n: 1))
            }
            if let rawLo = issue.rawHourlyMinC {
                newRows.append(TrainingRow(loc: key, localDay: obs.localDay, target: .dailyLow,
                                           sumE: rawLo - slots.low, n: 1))
            }
        }
        if !newRows.isEmpty { recordTrainingRows(newRows) }
    }

    /// In-memory pair errors for a key whose verified pool is empty (C4). Last 15 local days only.
    /// Deduped skyline pairs, lead ≥ 1 h, `learningForecastC − observedC`. Never persisted.
    func skylineGradingErrors(key: String, timeZoneIdentifier: String) -> [CorrectionTarget: [HeldOutError]] {
        load()
        guard let tz = TimeZone(identifier: timeZoneIdentifier) else { return [:] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let today = cal.startOfDay(for: now())
        let recent = cal.date(byAdding: .day, value: -14, to: today) ?? today
        let sky = hourlyBench.filter { $0.loc == key && $0.kind == .skyline
            && $0.valid.timeIntervalSince($0.issued) / 3600 >= BiasCorrection.minLeadHoursForLearning }
        struct PairKey: Hashable { var issued: Date; var valid: Date }
        var seen = Set<PairKey>()
        var out: [CorrectionTarget: [HeldOutError]] = [:]
        for target in CorrectionTarget.allCases where target.isHourly { out[target] = [] }
        for pair in sky {
            guard seen.insert(PairKey(issued: pair.issued, valid: pair.valid)).inserted else { continue }
            let day = cal.startOfDay(for: pair.valid)
            guard day >= recent else { continue }
            let err = pair.learningForecastC - pair.observedC
            guard err.isFinite else { continue }
            let target = CorrectionTarget(bucket: LeadBucket(leadHours: pair.valid.timeIntervalSince(pair.issued) / 3600))
            out[target, default: []].append(HeldOutError(day: day, error: err,
                                                         localHour: BiasCorrection.localHour(pair.valid, timeZone: tz)))
        }
        return out
    }

    /// Daily: one error per row (`sumE`). Hourly: only the pair-error map. No pair errors
    /// (nil map or a missing target) grades nothing, so the target stays collecting (F1 / C5).
    private func gradingSamples(target: CorrectionTarget, rows: [TrainingRow],
                                gradingErrors: [CorrectionTarget: [HeldOutError]]?) -> [HeldOutError] {
        if target.isDaily {
            return rows.compactMap { r in
                guard r.sumE.isFinite else { return nil }
                return HeldOutError(day: r.localDay, error: r.sumE)
            }
        }
        return gradingErrors?[target] ?? []
    }

    /// Time-of-day offsets for one lead bucket. A block under the sample gate is omitted so display
    /// falls back to the lead offset. The stored value is the block's own correction; display adds
    /// the residual versus the lead offset.
    private func todOffsets(key: String, target: CorrectionTarget, localDay: Date,
                            leadApplied: Double, sameDay: Bool, halfLife: Double, recentStart: Date,
                            shrinkPrior: Double,
                            previous: [String: Double]?) -> [String: Double]? {
        guard target.isHourly else { return nil }
        var out: [String: Double] = [:]
        for block in [0, 6, 12, 18] {
            let rows = training.filter {
                $0.loc == key && $0.target == target && $0.hourBlock == block && $0.localDay < localDay
            }
            let days = Set(rows.map { Int($0.localDay.timeIntervalSince1970) }).count
            let pairs = rows.reduce(0) { $0 + max(0, $1.n) }
            guard days >= BiasCorrection.todMinDays, pairs >= BiasCorrection.todMinPairs else { continue }
            let (est, _) = BiasCorrection.estimate(rows: rows, asOf: localDay, halfLifeDays: halfLife,
                                                   shrinkPrior: shrinkPrior)
            let recentRows = rows.filter { $0.localDay >= recentStart }
            let recentN = recentRows.reduce(0) { $0 + max(0, $1.n) }
            let recentSum = recentRows.reduce(0.0) { $0 + $1.sumE }
            let recentBias = recentN > 0 ? recentSum / Double(recentN) : nil
            let prior = previous?[String(block)] ?? leadApplied
            let applied = BiasCorrection.rateLimited(previous: prior, targetC: -est,
                                                     sameLocalDay: sameDay, forceZero: false,
                                                     recentBiasC: recentBias, recentPairs: recentN)
            if abs(applied - leadApplied) > 1e-6 {
                out[String(block)] = applied
            }
        }
        return out.isEmpty ? nil : out
    }

    /// Persisted time-of-day offsets for display. Empty when the city has none.
    public func todOffsets(for key: String) -> [CorrectionTarget: [Int: Double]] {
        loadCorrectionsOnly()
        var out: [CorrectionTarget: [Int: Double]] = [:]
        for entry in correctionsFile.entries where entry.loc == key {
            let blocks = BiasCorrection.todOffsets(from: entry.todAppliedC)
            if !blocks.isEmpty { out[entry.target] = blocks }
        }
        return out
    }

    /// Recompute applied offsets for a city (rate limit, auto-off). Returns offsets to apply (0 if gated off).
    /// `qaOverrideC` comes from the launch arguments only (ForecastVerifier), never from defaults or data.
    /// Hourly targets grade only `gradingErrors` (an empty or nil map leaves them collecting).
    /// Daily targets always grade one error per day, the row's `sumE` (C5).
    public func refreshCorrections(key: String, timeZoneIdentifier: String,
                                   sitingOK: Bool, qaOverrideC: Double? = nil,
                                   gradingErrors: [CorrectionTarget: [HeldOutError]]? = nil) -> [CorrectionTarget: Double] {
        load()
        loadCorrectionsOnly()
        assertOffMain()
        let switchOn = BiasCorrection.Switch.isEnabled()
        let measurementOn = AccuracyMeasurement.isEnabled()
        guard let tz = TimeZone(identifier: timeZoneIdentifier) else { return [:] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let t = now()
        let localDay = cal.startOfDay(for: t)
        var file = correctionsFile
        var out: [CorrectionTarget: Double] = [:]

        if let qaRaw = qaOverrideC, qaRaw.isFinite {
            let qa = BiasCorrection.clamp(qaRaw)
            // QA override: force applied offset for gated targets; never write corrections.json.
            for target in CorrectionTarget.allCases {
                let rows = training.filter {
                    $0.loc == key && $0.target == target && $0.hourBlock == nil && $0.localDay < localDay
                }
                let gated = BiasCorrection.gate(rows: rows, target: target, sitingOK: sitingOK,
                                                switchOn: switchOn, measurementOn: measurementOn)
                out[target] = gated ? qa : 0
            }
            return out
        }

        var changed = false
        let gradedAsOf = t
        let dayStamp = localDay
        // dayKey relies on training-row and pair-error dates already being local midnight (Note 3).
        // It only remaps `now` onto today's midnight. Any other instant is left unchanged, so a
        // date that is not already midnight would be graded on the wrong day.
        let dayKey: @Sendable (Date) -> Date = { d in d == gradedAsOf ? dayStamp : d }
        let halfLife = BiasCorrection.fastHalfLifeDays
        let recentStart = cal.date(byAdding: .day, value: -BiasCorrection.signGuardWindowDays, to: localDay) ?? localDay
        for target in CorrectionTarget.allCases {
            let rows = training.filter {
                $0.loc == key && $0.target == target && $0.hourBlock == nil && $0.localDay < localDay
            }
            let before = file.entry(loc: key, target: target)
                ?? CorrectionEntry(loc: key, target: target)
            var entry = before
            let errors = gradingSamples(target: target, rows: rows, gradingErrors: gradingErrors)
            let shrink = BiasCorrection.fastShrink
            // The held-out check grades what an hour is shown with, its time-of-day offset included.
            let blockRows = target.isHourly ? training.filter {
                $0.loc == key && $0.target == target && $0.hourBlock != nil && $0.localDay < localDay
            } : []
            let (eval, log) = BiasCorrection.evaluateAutoOff(entry: entry, rows: rows, pairErrors: errors,
                                                            asOf: gradedAsOf, dayKey: dayKey,
                                                            halfLifeDays: halfLife, shrinkPrior: shrink,
                                                            blockRows: blockRows)
            entry = eval
            // No steady bias to remove where the daily-mean error swings too much from day to day.
            // Judged on the rounded figure that is saved, so the saved entry and this refresh always agree.
            let spread = target.isHourly
                ? BiasCorrection.roundedHeldOutMAE(BiasCorrection.dailyErrorSpread(rows: rows)) : nil
            entry.spreadC = spread
            let steady = !entry.isUnsteady
            if steady != !before.isUnsteady {
                var line = CorrectionLogEntry(state: steady ? "on" : "off",
                                              reason: steady ? "daily error steady again" : "daily error varies too much",
                                              n: rows.count, date: gradedAsOf)
                line.loc = key; line.target = target
                file.appendLog(line)
                BiasCorrection.accuracyLog("correction \(steady ? "steady" : "unsteady") \(key)/\(target.rawValue) spread=\(spread ?? .nan)")
                changed = true
            }
            if let log {
                var l = log; l.loc = key; l.target = target
                file.appendLog(l)
                changed = true
            }
            let gated = BiasCorrection.gate(rows: rows, target: target, sitingOK: sitingOK,
                                            switchOn: switchOn, measurementOn: measurementOn)
            let on = BiasCorrection.heldOutPhase(of: entry) == .on
            let forceZero = !switchOn || !measurementOn || !sitingOK || !gated || !on || !steady
            let (est, n) = BiasCorrection.estimate(rows: rows, asOf: localDay, halfLifeDays: halfLife,
                                                   shrinkPrior: shrink)
            // Applied correction = −bias (warm forecasts get a negative offset).
            let targetC = forceZero ? 0 : -est
            let sameDay = entry.appliedOn.map { cal.isDate($0, inSameDayAs: localDay) } ?? false
            let recent = errors.filter { $0.day >= recentStart && $0.error.isFinite }
            let recentBias = recent.isEmpty ? nil : recent.reduce(0.0) { $0 + $1.error } / Double(recent.count)
            let guardMin = target.isHourly ? BiasCorrection.signGuardMinPairs : BiasCorrection.signGuardMinDaily
            let applied = BiasCorrection.rateLimited(previous: entry.appliedC, targetC: targetC,
                                                     sameLocalDay: sameDay && !forceZero, forceZero: forceZero,
                                                     recentBiasC: recentBias, recentPairs: recent.count,
                                                     guardMinPairs: guardMin)
            let tod = forceZero ? nil : todOffsets(key: key, target: target, localDay: localDay,
                                                   leadApplied: applied, sameDay: sameDay,
                                                   halfLife: halfLife, recentStart: recentStart,
                                                   shrinkPrior: shrink,
                                                   previous: before.todAppliedC)
            if abs(applied - before.appliedC) > 1e-12 || abs(before.targetC - targetC) > 1e-12 || before.n != n
                || before.autoOff != entry.autoOff || before.autoOffReason != entry.autoOffReason
                || before.autoOffAt != entry.autoOffAt
                || before.heldOutDays != entry.heldOutDays
                || before.heldOutRawMAEC != entry.heldOutRawMAEC
                || before.heldOutCorrMAEC != entry.heldOutCorrMAEC
                || before.spreadC != entry.spreadC
                || before.todAppliedC != tod {
                changed = true
            }
            entry.appliedC = applied
            entry.targetC = targetC
            entry.n = n
            entry.todAppliedC = tod
            if !sameDay || forceZero { entry.appliedOn = localDay }
            file.upsert(entry)
            out[target] = (gated && !forceZero) ? applied : 0
        }
        if changed { saveCorrections(file, keeping: key) }
        else { correctionsFile = file }
        return out
    }

    public func sitingOK(for key: String) -> Bool {
        sitingOK(for: key, cityElevationM: nil)
    }

    /// Persists city elevation when provided, then evaluates the c2 siting rule.
    public func sitingOK(for key: String, cityElevationM: Double?) -> Bool {
        load()
        if let cityElevationM {
            meta[key, default: Meta()].cityElevationM = cityElevationM
            saveMeta()
        }
        let m = meta[key]
        let station = m?.station
        let cityZ = m?.cityElevationM ?? cityElevationM
        return BiasCorrection.sitingPasses(distanceKm: station?.distanceKm,
                                           stationElevationM: station?.elevationM,
                                           cityElevationM: cityZ)
    }

    // MARK: Internals

    /// Scores for `cities` (and any known city that has none yet), or for every city.
    private func recomputeSummaries(for cities: Set<String>? = nil) {
        let keys = cities?.union(meta.keys.filter { summaries[$0] == nil }) ?? Set(meta.keys)
            .union(metars.map(\.loc))
            .union(hourlyBench.map(\.loc))
            .union(dailyObs.map(\.loc))
        for key in keys {
            let hourly = hourlyBench.filter { $0.loc == key }
            var summary = BenchmarkScorer.summary(
                hourly: hourly,
                dailyIssues: dailyIssues.filter { $0.loc == key },
                dailyObs: dailyObs.filter { $0.loc == key },
                station: meta[key]?.station,
                training: training.filter { $0.loc == key && $0.target.isDaily }
            )
            summary.pairedHourly = BenchmarkScorer.pairedHourly(hourly, loc: key)
            summaries[key] = summary
        }
        saveSummaries()
    }

    private var lastPruneAt: Date?
    /// Once a day. Files over the size limit don't wait that long, but still an hour, so nothing makes every
    /// save rewrite them.
    private func pruneIfDue() {
        let wait = totalByteSize() > Self.maxTotalBytes ? 3600 : Self.secondsPerDay
        if let last = global.lastPruneAt ?? lastPruneAt {
            let age = now().timeIntervalSince(last)
            if age >= 0, age < wait { return }
        }
        prune()
    }

    private func fileSize(_ name: String) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)[.size] as? NSNumber)?.intValue ?? 0
    }

    private func prune() {
        let stamp = now()
        lastPruneAt = stamp
        let scored = [dailyIssues.count, dailyObs.count, hourlyBench.count]
        let cutoff = stamp.addingTimeInterval(-Self.retentionDays * Self.secondsPerDay)
        let metarCutoff = stamp.addingTimeInterval(-Double(BenchmarkRetention.metarDays) * Self.secondsPerDay)
        keep(&metars, in: "metars.jsonl") { $0.time >= metarCutoff }
        keep(&dailyIssues, in: "daily-issues.jsonl") { $0.issued >= cutoff }
        keep(&dailyObs, in: "daily-obs.jsonl") { $0.localDay >= cutoff }
        keep(&hourlyBench, in: "hourly.jsonl") { $0.valid >= cutoff }
        keepMetarVerified { $0.r.valid >= cutoff }
        // DST daily-date compat: drop pre-ship skewed issue days (and their daily training rows). It compares the
        // days of one issue, so it goes before any of them is dropped as replaced.
        applyDSTDailyDateCompatScrub()
        let learning = learningPairs(in: Set(hourlyBench.map(\.loc)))
        drop(BenchmarkRetention.replaced(metars, now: stamp), from: &metars, in: "metars.jsonl")
        drop(BenchmarkRetention.replaced(dailyIssues), from: &dailyIssues, in: "daily-issues.jsonl")
        drop(BenchmarkRetention.replaced(hourlyBench, learning: learning), from: &hourlyBench, in: "hourly.jsonl")
        cap(&metars, in: "metars.jsonl", per: \.loc, time: \.time)
        cap(&dailyIssues, in: "daily-issues.jsonl", per: \.loc, time: \.issued)
        cap(&dailyObs, in: "daily-obs.jsonl", per: \.loc, time: \.localDay)
        cap(&hourlyBench, in: "hourly.jsonl", per: { "\($0.loc)|\($0.kind.rawValue)" }, time: \.valid)
        capMetarVerified()
        pruneMetPending()
        writeStale()
        trimToSize(learning: learning, at: stamp)
        global.lastPruneAt = stamp
        saveGlobal()
        if scored != [dailyIssues.count, dailyObs.count, hourlyBench.count] { recomputeSummaries() }
    }

    /// Still over the limit without the rows nobody reads: every kind gives up its oldest days together, down to
    /// `BenchmarkRetention.lowWater`. It used to take hourly pairs until none were left, and to stop just under the
    /// limit, so hourly correction abroad never had its days and the next save trimmed again.
    private func trimToSize(learning: (BenchmarkHourlyPair) -> Bool, at stamp: Date) {
        let total = totalByteSize()
        guard total > Self.maxTotalBytes else { return }
        func age(_ time: Date) -> Int { max(0, Int(stamp.timeIntervalSince(time) / Self.secondsPerDay)) }
        func rowSize(_ name: String, _ rows: Int) -> Double { Double(fileSize(name)) / Double(max(1, rows)) }
        let pairSize = rowSize("hourly.jsonl", hourlyBench.count)
        let stationRows = BenchmarkRetention.Kind(
            ages: metars.map { age($0.time) }, bytesPerRow: rowSize("metars.jsonl", metars.count), neededDays: 8, leastDays: 3)
        var checkedAges: [Int] = []
        checkedAges.reserveCapacity(metarVerified.count)
        metarVerified.forEachAll { checkedAges.append(age($0.r.valid)) }
        let checkedRows = BenchmarkRetention.Kind(
            ages: checkedAges,
            bytesPerRow: rowSize("metar-verified.jsonl", metarVerified.count), neededDays: 10)
        let learningRows = BenchmarkRetention.Kind(
            ages: hourlyBench.filter(learning).map { age($0.valid) }, bytesPerRow: pairSize,
            neededDays: BenchmarkRetention.learningDays)
        let comparisonRows = BenchmarkRetention.Kind(
            ages: hourlyBench.filter { !learning($0) }.map { age($0.valid) }, bytesPerRow: pairSize)
        let trimmed = ["metars.jsonl", "metar-verified.jsonl", "hourly.jsonl"].reduce(0) { $0 + fileSize($1) }
        let room = Double(Self.maxTotalBytes) * BenchmarkRetention.lowWater - Double(total - trimmed)
        let window = BenchmarkRetention.window(for: [stationRows, checkedRows, learningRows, comparisonRows], room: room)
        keep(&metars, in: "metars.jsonl") { age($0.time) < stationRows.days(window) }
        keepMetarVerified { age($0.r.valid) < checkedRows.days(window) }
        keep(&hourlyBench, in: "hourly.jsonl") {
            age($0.valid) < (learning($0) ? learningRows : comparisonRows).days(window)
        }
        writeStale()
    }

    /// Keeps the rows that pass, in their order, and notes that the file now holds more than memory.
    private func keep<T>(_ rows: inout [T], in name: String, where passes: (T) -> Bool) {
        let kept = rows.filter(passes)
        guard kept.count != rows.count else { return }
        rows = kept
        stale.insert(name)
    }

    private func drop<T>(_ dropped: [Bool], from rows: inout [T], in name: String) {
        guard dropped.contains(true) else { return }
        rows = zip(rows, dropped).compactMap { $1 ? nil : $0 }
        stale.insert(name)
    }

    /// Drops the oldest rows of every group that has more than `limit`.
    private func cap<T>(_ rows: inout [T], in name: String, per group: (T) -> String, time: (T) -> Date,
                        limit: Int = BenchmarkStore.maxRecordsPerCity) {
        var dropped = Array(repeating: false, count: rows.count)
        for members in Dictionary(grouping: rows.indices, by: { group(rows[$0]) }).values where members.count > limit {
            for i in members.sorted(by: { time(rows[$0]) < time(rows[$1]) }).prefix(members.count - limit) { dropped[i] = true }
        }
        drop(dropped, from: &rows, in: name)
    }

    /// Track AWC/MET request rate; refuse when a tight loop would exceed 100/min.
    private func noteRequest() -> Bool {
        let t = now()
        if let start = global.requestCountWindowStart, t.timeIntervalSince(start) < 60 {
            if global.requestCountInWindow >= METARClient.maxRequestsPerMinute { return false }
            global.requestCountInWindow += 1
        } else {
            global.requestCountWindowStart = t
            global.requestCountInWindow = 1
        }
        saveGlobal()
        return true
    }

    private func assertOffMain() {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
    }

    private func loadMetadata() {
        guard !metadataLoaded else { return }
        metadataLoaded = true
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: directory.appendingPathComponent("meta.json")),
           let m = try? Self.decoder.decode([String: Meta].self, from: data) { meta = m }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("global.json")),
           let g = try? Self.decoder.decode(GlobalMeta.self, from: data) { global = g }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("met-cache.json")),
           let c = try? Self.decoder.decode([String: MetNorwayCacheEntry].self, from: data) { metCache = c }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("summaries.json")),
           let s = try? Self.decoder.decode([String: BenchmarkSummary].self, from: data) { summaries = s }
    }

    private func load() {
        loadMetadata()
        guard !historyLoaded else { return }
        historyLoaded = true
        metars = readAll(MetarObservationRecord.self, from: "metars.jsonl")
        dailyIssues = readAll(DailyForecastIssue.self, from: "daily-issues.jsonl")
        dailyObs = readAll(DailyObservedExtremes.self, from: "daily-obs.jsonl")
        hourlyBench = readAll(BenchmarkHourlyPair.self, from: "hourly.jsonl")
        metPending = readAll(MetPendingSample.self, from: "met-pending.jsonl")
        training = readAll(TrainingRow.self, from: "training.jsonl")
        metarVerified = readPackedVerified(from: "metar-verified.jsonl")
        if !didStartupMaintenance {
            didStartupMaintenance = true
            dropRepeatedRows()
            applyDSTDailyDateCompatScrub()
            pruneTrainingIfDue(force: true)
            if stale.isEmpty { pruneIfDue() } else { prune() }
            // 147 summaries omit pairedHourly. Rebuild from hourly pairs already on disk so the
            // comparison box does not stay hidden until the next observation.
            backfillPairedHourlyIfNeeded()
        }
    }

    private func readPackedVerified(from name: String) -> VerifiedHistory {
        var history = VerifiedHistory()
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return history }
        let lines = data.split(separator: UInt8(ascii: "\n"))
        var decoded = 0
        for line in lines {
            if let rec = try? Self.decoder.decode(VerifiedRecord.self, from: Data(line)) {
                history.append(rec)
                decoded += 1
            }
        }
        if decoded < lines.count { stale.insert(name) }
        return history
    }

    private func keepMetarVerified(where passes: (VerifiedRecord) -> Bool) {
        let before = metarVerified.count
        var rebuilt = VerifiedHistory()
        metarVerified.forEachAll { rec in
            if passes(rec) { rebuilt.append(rec) }
        }
        guard rebuilt.count != before else { return }
        metarVerified = rebuilt
        stale.insert("metar-verified.jsonl")
    }

    private func capMetarVerified() {
        let limit = BenchmarkStore.maxRecordsPerCity
        var changed = false
        var rebuilt = VerifiedHistory()
        for key in metarVerified.keys {
            let count = metarVerified.count(for: key)
            if count <= limit {
                metarVerified.forEach(for: key) { rebuilt.append($0) }
            } else {
                changed = true
                let kept = metarVerified.records(for: key).sorted { $0.r.valid < $1.r.valid }.suffix(limit)
                for rec in kept { rebuilt.append(rec) }
            }
        }
        guard changed else { return }
        metarVerified = rebuilt
        stale.insert("metar-verified.jsonl")
    }

    /// One-time upgrade: any summary still missing `pairedHourly`, or hourly pairs with no such summary.
    private func backfillPairedHourlyIfNeeded() {
        let summaryMissing = summaries.values.contains { $0.pairedHourly == nil }
        let pairsWithout = hourlyBench.contains { summaries[$0.loc]?.pairedHourly == nil }
        if summaryMissing || pairsWithout {
            recomputeSummaries()
        }
    }

    /// Apply ForecastSampler DST scrub to in-memory daily issues + daily training (load/prune hook).
    private func applyDSTDailyDateCompatScrub() {
        let scrubbed = ForecastSampler.scrubDSTSkewedDailyIssues(dailyIssues)
        guard !scrubbed.dropped.isEmpty else { return }
        dailyIssues = scrubbed.kept.sorted { ($0.loc, $0.issued, $0.localDay) < ($1.loc, $1.issued, $1.localDay) }
        stale.insert("daily-issues.jsonl")
        let kept = ForecastSampler.scrubDSTSkewedTraining(training, dropped: scrubbed.dropped)
        guard kept.count != training.count else { return }
        training = kept
        stale.insert("training.jsonl")
    }

    private func dropRepeatedRows() {
        var trained = Set<String>()
        keep(&training, in: "training.jsonl") { trained.insert($0.key).inserted }
        struct K: Hashable { var loc: String; var issued: Date; var valid: Date }
        var checked = Set<K>()
        keepMetarVerified {
            checked.insert(K(loc: $0.r.loc, issued: $0.r.issued, valid: $0.r.valid)).inserted
        }
    }

    /// Training prune at most once per day, one pass (B3 / c1).
    private func pruneTrainingIfDue(force: Bool = false) {
        if !force, let last = lastTrainingPruneAt, now().timeIntervalSince(last) < 86400,
           fileSize("training.jsonl") <= BiasCorrection.trainingMaxBytes { return }
        lastTrainingPruneAt = now()
        let cutoff = now().addingTimeInterval(-BiasCorrection.trainingRetentionDays * 86400)
        keep(&training, in: "training.jsonl") { $0.localDay >= cutoff }
        cap(&training, in: "training.jsonl", per: { "\($0.loc)|\($0.target.rawValue)" }, time: \.localDay,
            limit: BiasCorrection.trainingCapPerCityTarget)
        writeStale(only: "training.jsonl")
        // Hard 2 MB ceiling inside the 10 MB total: the oldest rows of all cities go, down to the low-water mark.
        let size = fileSize("training.jsonl")
        if size > BiasCorrection.trainingMaxBytes, !training.isEmpty {
            let share = Double(BiasCorrection.trainingMaxBytes) * BenchmarkRetention.lowWater / Double(size)
            cap(&training, in: "training.jsonl", per: { _ in "" }, time: \.localDay, limit: Int(Double(training.count) * share))
            writeStale(only: "training.jsonl")
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }()

    private func readAll<T: Decodable>(_ type: T.Type, from name: String) -> [T] {
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else {
            if !FileManager.default.fileExists(atPath: url.path) { stale.insert(name) }
            return []
        }
        // Corrupt lines are skipped, and go with the next rewrite.
        var used = 0
        let rows = data.split(separator: UInt8(ascii: "\n")).compactMap { line -> T? in
            guard let row = try? Self.decoder.decode(T.self, from: Data(line)) else { return nil }
            used += line.count + 1
            return row
        }
        if used != data.count { stale.insert(name) }
        return rows
    }

    private func lines<T: Encodable>(_ items: [T]) -> Data {
        var out = Data()
        for item in items {
            guard let d = try? Self.encoder.encode(item) else { continue }
            out.append(d); out.append(UInt8(ascii: "\n"))
        }
        return out
    }

    private func append<T: Encodable>(_ items: [T], to name: String) {
        let url = directory.appendingPathComponent(name)
        let data = lines(items)
        bytesWrittenSeam += data.count
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func writeAll<T: Encodable>(_ items: [T], to name: String) {
        guard (try? lines(items).write(to: directory.appendingPathComponent(name), options: .atomic)) != nil else { return }
        stale.remove(name)
    }

    /// Rewrites the files that don't match memory.
    private func writeStale(only wanted: String? = nil) {
        func write<T: Encodable>(_ items: [T], _ name: String) {
            if stale.contains(name), wanted == nil || wanted == name { writeAll(items, to: name) }
        }
        write(metars, "metars.jsonl")
        write(dailyIssues, "daily-issues.jsonl")
        write(dailyObs, "daily-obs.jsonl")
        write(hourlyBench, "hourly.jsonl")
        write(metPending, "met-pending.jsonl")
        write(training, "training.jsonl")
        if stale.contains("metar-verified.jsonl") && (wanted == nil || wanted == "metar-verified.jsonl") {
            stale.remove("metar-verified.jsonl")
            var out = Data()
            metarVerified.forEachAll { item in
                guard let d = try? Self.encoder.encode(item) else { return }
                out.append(d); out.append(UInt8(ascii: "\n"))
            }
            try? out.write(to: directory.appendingPathComponent("metar-verified.jsonl"), options: .atomic)
        }
    }

    private func saveMeta() {
        if let d = try? Self.encoder.encode(meta) {
            try? d.write(to: directory.appendingPathComponent("meta.json"), options: .atomic)
        }
    }

    private func saveGlobal() {
        _ = saveGlobalIfChanged()
    }

    @discardableResult
    private func saveGlobalIfChanged() -> Bool {
        guard let d = try? Self.encoder.encode(global) else { return false }
        let url = directory.appendingPathComponent("global.json")
        if let existing = try? Data(contentsOf: url) {
            if existing == d { return false }
            if (try? Self.decoder.decode(GlobalMeta.self, from: existing)) == global { return false }
        }
        try? d.write(to: url, options: .atomic)
        return true
    }

    private func saveMetCache() {
        if let d = try? Self.encoder.encode(metCache) {
            try? d.write(to: directory.appendingPathComponent("met-cache.json"), options: .atomic)
        }
    }

    private func saveSummaries() {
        if let d = try? Self.encoder.encode(summaries) {
            try? d.write(to: directory.appendingPathComponent("summaries.json"), options: .atomic)
        }
    }
}

/// Fix 4: one MET Norway forecast hour awaiting an observation.
public struct MetPendingSample: Codable, Hashable, Sendable {
    public var loc: String
    public var issued: Date
    public var valid: Date
    public var forecastC: Double
    /// When the MET forecast was fetched. Nil on rows written before H1.
    public var fetchedAt: Date?

    public init(loc: String, issued: Date, valid: Date, forecastC: Double, fetchedAt: Date? = nil) {
        self.loc = loc; self.issued = issued; self.valid = valid; self.forecastC = forecastC
        self.fetchedAt = fetchedAt
    }
}

/// One hourly forecast vs observation pair kept only in the benchmark store.
public struct BenchmarkHourlyPair: Codable, Hashable, Sendable {
    public var loc: String
    public var issued: Date
    public var valid: Date
    public var kind: BenchmarkForecastKind
    public var forecastC: Double
    public var observedC: Double
    /// Uncorrected blend temperature used for learning (B5). Falls back to `forecastC` when nil (PR 1 rows).
    public var uncorrectedC: Double?

    public init(loc: String, issued: Date, valid: Date, kind: BenchmarkForecastKind,
                forecastC: Double, observedC: Double, uncorrectedC: Double? = nil) {
        self.loc = loc; self.issued = issued; self.valid = valid
        self.kind = kind; self.forecastC = forecastC; self.observedC = observedC
        self.uncorrectedC = uncorrectedC
    }

    /// Value learning must use — never the corrected display temperature.
    public var learningForecastC: Double { uncorrectedC ?? forecastC }
}
