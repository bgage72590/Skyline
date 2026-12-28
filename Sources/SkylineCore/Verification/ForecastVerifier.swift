import Foundation

/// What the Accuracy screen shows for one location. Built only from verified pairs (or, behind the
/// `-SkylineDemoAccuracy` launch argument, from clearly flagged demo data).
public struct AccuracyReport: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case collecting, ready }

    public var status: Status
    /// Days since Skyline started recording forecasts for this location.
    public var daysCollected: Double
    /// Verified forecast hours (forecast/observation pairs).
    public var verifiedPairs: Int
    public var pendingForecasts: Int
    public var stationID: String?
    public var stationName: String?
    /// Age-weighted scores over everything verified (≤ 45 days).
    public var overall: [VerificationSource: SourceScore]
    public var byBucket: [LeadBucket: [VerificationSource: SourceScore]]
    /// Lowest temperature MAE over the last 7 days (leads < 48 h), when there's enough to say.
    public var recentWinner: VerificationSource?
    public var recentWinnerMAE: Double?
    /// The learned multipliers currently applied to the blend (neutral until there's enough data).
    public var weights: BlendWeights
    public var minDays: Double
    public var isDemo: Bool

    public init(status: Status, daysCollected: Double, verifiedPairs: Int, pendingForecasts: Int,
                stationID: String?, stationName: String?, overall: [VerificationSource: SourceScore],
                byBucket: [LeadBucket: [VerificationSource: SourceScore]], recentWinner: VerificationSource?,
                recentWinnerMAE: Double?, weights: BlendWeights, minDays: Double, isDemo: Bool = false) {
        self.status = status; self.daysCollected = daysCollected; self.verifiedPairs = verifiedPairs
        self.pendingForecasts = pendingForecasts; self.stationID = stationID; self.stationName = stationName
        self.overall = overall; self.byBucket = byBucket; self.recentWinner = recentWinner
        self.recentWinnerMAE = recentWinnerMAE; self.weights = weights; self.minDays = minDays; self.isDemo = isDemo
    }
}

public enum VerificationKey {
    /// Saved locations use their id. "My Location" is keyed by a ~20 km cell so travelling doesn't mix
    /// one place's errors into another's weights.
    public static func key(for location: WeatherLocation) -> String {
        guard location.isCurrentLocation else { return location.id }
        let c = location.coordinate
        return String(format: "here@%.1f,%.1f", (c.latitude * 5).rounded() / 5, (c.longitude * 5).rounded() / 5)
    }
}

/// Persists issued forecasts, fetches NWS station observations, pairs them, and serves scores and
/// adaptive weights. All work is small, throttled and off the main thread:
/// * at most one issuance per location every 3 h (~21 rows), at most one observation fetch per hour;
/// * JSONL files in Application Support, pruned to 45 days;
/// * they are read once, in the background, and what was verified stays in memory packed (`VerifiedHistory`);
/// * scores/weights are cached and recomputed only when new pairs arrive.
public actor ForecastVerifier {
    /// An hour's say halves every 14 days in the scores and every 6 in the learned weights, so older ones hardly count.
    public static let retentionDays = 45.0
    public static let issueInterval: TimeInterval = 3 * 3600
    public static let observationInterval: TimeInterval = 55 * 60
    /// Fix 3: 24 h negative cache after a failed US NWS stations seed (named Form4 day literal).
    public static let usStationSeedNegativeCache: TimeInterval = BenchmarkStore.secondsPerDay
    /// How long a verification station ID stays fresh without a re-fetch.
    public static let verificationStationMaxAge: TimeInterval = 7 * 86400

    struct Meta: Codable {
        var firstIssued: Date?
        var lastIssued: Date?
        var lastObsCheck: Date?
        var stationID: String?
        var stationName: String?
        var stationFetched: Date?
        /// The station this city's pairs are scored against (`TruthStation`), as last worked out here. Kept
        /// only to notice a change. Nil in files from before a pair kept its station.
        var truthStationID: String?
        /// The last changes of that station, oldest first, so a jump in a city's scores can be traced.
        var truthStationChanges: [TruthStationChange]?
        /// Whether the US station passes the siting rule learning needs (`BiasCorrection.sitingPasses`).
        /// Nil until the station's distance is known; the weights then learn as they did before the rule.
        /// False as well once the place is found to have no official station (`forgetStation`).
        var sitingOK: Bool?
        /// The station the display anchor last used for this city, with its siting verdict, so the first
        /// forecast after a launch can be anchored before the history is read (`officialStationIfKnown`).
        var anchor: AnchorStation?
        /// The truth station this Mac last looked for on its station list (`freshStationID`): one look per
        /// change of the city's truth station.
        var truthRepick: String?
    }

    /// What `officialStationIfKnown` last answered for a city, kept with the small state.
    struct AnchorStation: Codable, Hashable, Sendable {
        var id: String
        var name: String?
        /// True for a METAR station abroad, false for an NWS station.
        var metar: Bool
        var sitingOK: Bool
    }

    /// One change of a city's truth station, as this Mac noticed it.
    struct TruthStationChange: Codable, Hashable, Sendable {
        var from: String
        var to: String
        /// The old station's last pair. Hours after it are scored against `to`.
        var after: Date
        /// When this Mac noticed.
        var noted: Date
    }
    static let maxTruthStationChanges = 20

    private let directory: URL
    private let client: HTTPClient
    private let now: @Sendable () -> Date
    /// Display-only. Default reads `AccuracyHourlyPairing` (ON unless `-SkylineAccuracyHourlyPairing NO`).
    private let hourlyPairingIsEnabled: @Sendable () -> Bool
    private let config: AdaptiveWeighting.Config
    /// The small files are in memory: each city's station, issue times, applied weights and rain calibration.
    private var stateLoaded = false
    /// `pending` and `verified` are in memory.
    private var historyLoaded = false
    private var historyReading: Task<SavedHistory, Never>?
    private var historyHold: (@Sendable () async -> Void)?
    /// How far back `verified` was last cut.
    private var historyCutoff = Date.distantPast
    /// ~4.5 days of 3-hourly, 21-lead issuances waiting per city (21 × 8 × 4.5 ≈ 756).
    static let maxPendingPerCity = 750
    private var pending = PendingHistory()
    private var verified = VerifiedHistory()
    private var meta: [String: Meta] = [:]
    private var cachedScores: [String: AccuracyScorer.Scores] = [:]
    private var cachedWeights: [String: BlendWeights] = [:]
    /// Each city's truth station over time, worked out from its pairs and dropped when they change.
    private var truthTimelines: [String: TruthStation.Timeline] = [:]
    /// Isolated, unsynced store for METAR / MET Norway / daily benchmark (Accuracy PR 1).
    private let benchmark: BenchmarkStore
    /// Review fix: last NWS observations fetched by verifyIfDue, reused (in memory only) for the US
    /// daily high/low benchmark so it needs no extra request.
    private var lastNWSObs: [String: [StationObservation]] = [:]
    /// Accuracy PR 2: corrections.json loaded eagerly in the background; never pulls large jsonl (B16).
    private var correctionsReady = false
    private var cachedOffsets: [String: [CorrectionTarget: Double]] = [:]
    private var cachedTod: [String: [CorrectionTarget: [Int: Double]]] = [:]
    /// One historical-RRFS attempt per city per process. A failed fetch stays quiet.
    private var rrfsBackfillAttempted: Set<String> = []
    /// Last corrections kick per key. Actor-isolated, not written to disk.
    /// `shouldKickCorrections` reads and records it in the same call.
    private var lastCorrectionsKick: [String: Date] = [:]
    /// All-zero offsets, and a correction switch or measurement switch that is off.
    private static let correctionsKickInterval: TimeInterval = 6 * 3600
    /// Ready, switch on, but this key's offsets never landed (the first kick was lost).
    private static let lostCorrectionsKickRetry: TimeInterval = 10 * 60
    private var cachedStatuses: [String: [CorrectionStatus]] = [:]
    /// In-memory METAR→weights inputs (never verified.jsonl), packed like the verified history. Filled by
    /// runMeasurement and the test seam, and read by every weights path, including the synchronous
    /// `weightsIfLoaded`, which can't ask the benchmark store.
    private var metarWeightInputs = VerifiedHistory()
    private var metarWeightEligible: Set<String> = []
    /// Whether `cachedWeights[key]` was computed with the METAR merge; a mismatch (e.g. switch OFF) recomputes (H2).
    private var cachedWeightsMerged: [String: Bool] = [:]
    /// City-local day stamp that `cachedWeights[key]` was rate-limited for. USA only; empty for other keys.
    private var cachedAppliedDay: [String: String] = [:]
    /// Last applied temperature multipliers (`applied-temperature-weights.json`). Not corrections.
    private var appliedTemperature = AppliedTemperatureWeightStore()
    /// `-SkylineCorrectionQAOverride` from the launch arguments only (never defaults or data), clamped (H1).
    private let qaOverrideC: Double?
    /// In-memory: US keys that already tried a launch seed this process (sync insert before first await).
    private var seedAttempted: Set<String> = []
    /// Keys that already performed a stations GET for seed this process (budget ≤1).
    private var seedFetched: Set<String> = []
    /// In-flight launch seeds so concurrent verify awaits one GET.
    private var seedInFlight: [String: Task<Void, Never>] = [:]
    /// Keys seen with a non-nil `stationsURL` (US) this process — drives "(pending)" without touching WeatherService.
    private var usKeys: Set<String> = []
    /// Last time-zone id used to build `cachedStatuses` (in-memory; rebuild after seed).
    private var statusTimeZoneIdentifier: [String: String] = [:]
    /// Per-key verified pool for held-out learning (C3). Compact rows + last 15 local days of errors.
    private var heldOutPools: [String: HeldOutPoolCache] = [:]
    private var heldOutPoolBuilds = 0
    /// Last applied PoP multipliers (`applied-pop-weights.json`). Not temperature weights, not synced.
    private var appliedPop = AppliedPopWeightStore()
    private var popWeightsReadOnly = false
    private var cachedPopWeights: [String: [LeadBucket: [VerificationSource: Double]]] = [:]
    private var cachedPopApplied: [String: String] = [:]
    /// Held-out Platt state (`pop-calibration.json`). Not synced.
    private var popCal = PopCalibrationFile()
    private var popCalReadOnly = false
    private var cachedPopStatuses: [String: String] = [:]
    private var cachedPopPaused: [String: Bool] = [:]
    /// City-local day of the last calibration refresh, and the pair generation it consumed.
    private var cachedPopCalDay: [String: String] = [:]
    private var popPairGeneration: [String: Int] = [:]
    private var popRefreshGeneration: [String: Int] = [:]

    /// The learned wind scale (`wind-correction.json`). Display only, not synced.
    private var windFile = WindCorrectionFile()
    /// City-local day of the last wind refresh, and the pair generation it consumed.
    private var cachedWindDay: [String: String] = [:]
    private var windRefreshGeneration: [String: Int] = [:]

    /// Winter scorecard. Not forwarded through this actor, so a latched store cannot stall weights (A5).
    public nonisolated let winter: WinterCollector

    /// What a reset clears outside this actor (`onReset`).
    private nonisolated let resetHooks = AccuracyResetHooks()

    /// Registers something else a reset has to clear: the display-only stores the weather service owns (the
    /// station readings, the anchor's learned decay, the shadow logs). It runs on "Reset Accuracy Data" here
    /// and when a reset arrives from another Mac, so both clear the same things.
    /// - Parameter id: one hook per id. Registering the same id again replaces it.
    public nonisolated func onReset(id: String, _ hook: @escaping @Sendable () async -> Void) {
        resetHooks.set(id, hook)
    }

    public init(directory: URL = ForecastVerifier.defaultDirectory(), client: HTTPClient = URLSessionHTTPClient(),
                config: AdaptiveWeighting.Config = AdaptiveWeighting.Config(),
                now: @escaping @Sendable () -> Date = { Date() },
                benchmarkDirectory: URL? = nil,
                launchArguments: [String] = ProcessInfo.processInfo.arguments,
                winterSettings: WinterSettings? = nil,
                hourlyPairingEnabled: @escaping @Sendable () -> Bool = { AccuracyHourlyPairing.isEnabled() }) {
        self.directory = directory
        self.qaOverrideC = BiasCorrection.QAOverride.celsius(arguments: launchArguments)
        self.client = client
        self.config = config
        self.now = now
        self.hourlyPairingIsEnabled = hourlyPairingEnabled
        self.benchmark = BenchmarkStore(directory: benchmarkDirectory ?? BenchmarkStore.directoryAlongside(verification: directory),
                                        client: client, now: now)
        let settings = winterSettings ?? WinterSettings(arguments: launchArguments)
        self.winter = WinterCollector(directory: directory, client: client, now: now, settings: settings)
        let store = self.benchmark
        Task.detached(priority: .utility) {
            await store.loadCorrectionsOnly()
        }
    }

    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return SkylineIdentity.verificationDirectory(identity: SkylineIdentity.bundleID, base: base)
    }

    // MARK: Public API

    /// True when a new issuance for `key` would be recorded (cheap check before sampling).
    public func wantsIssuance(_ key: String) -> Bool {
        loadState()
        guard let last = meta[key]?.lastIssued else { return true }
        return now().timeIntervalSince(last) >= Self.issueInterval
    }

    public func record(_ records: [ForecastRecord], key: String) async {
        guard let issued = records.map(\.issued).min() else { return }
        await loadHistory()
        // QA SF1 (build 32): gate on the forecast's issue time, not on when this call runs. The issue time
        // is captured before the (detached, possibly delayed) recording task, so gating on `now()` let two
        // issuances land minutes apart, and the accuracy merge then collapsed them (pairs dropped).
        if let last = meta[key]?.lastIssued, issued.timeIntervalSince(last) < Self.issueInterval { return }
        let t = issued
        pending.append(contentsOf: records)
        // Cap: never keep more than ~4 days of issuances waiting per location.
        if pending.capCity(key, limit: Self.maxPendingPerCity) {
            writePending()
        } else {
            append(records, to: "pending.jsonl")
        }
        meta[key, default: Meta()].lastIssued = t
        if meta[key]?.firstIssued == nil { meta[key]?.firstIssued = t }
        saveMeta()
    }

    /// Fetches observations for due forecasts (hourly at most) and pairs them.
    public func verifyIfDue(key: String, stationsURL: URL?, near forecastPoint: Coordinate? = nil,
                            cityElevationM: Double? = nil) async {
        await loadHistory()
        if stationsURL != nil { usKeys.insert(key) }
        // Seed before the 55-min throttle / empty-due returns so fresh installs don't wait on verify.
        await seedBenchmarkStationIfMissing(key: key, stationsURL: stationsURL, near: forecastPoint,
                                            cityElevationM: cityElevationM)
        if let inflight = seedInFlight[key] { await inflight.value }

        let t = now()
        if let last = meta[key]?.lastObsCheck, t.timeIntervalSince(last) < Self.observationInterval { return }
        let due = pending.records(for: key, validAtOrBefore: t.addingTimeInterval(-20 * 60))
        guard !due.isEmpty else { return }
        meta[key, default: Meta()].lastObsCheck = t
        // Never start a fresh stations GET while a launch seed for this key is in flight.
        if let inflight = seedInFlight[key] { await inflight.value }
        guard let station = await station(for: key, stationsURL: stationsURL, near: forecastPoint,
                                          cityElevationM: cityElevationM) else { saveMeta(); return }
        let start = max(due.map(\.valid).min()!.addingTimeInterval(-70 * 60), t.addingTimeInterval(-3 * 86400))
        guard let url = Self.observationsURL(station: station, start: start),
              let data = try? await client.get(url, headers: ["Accept": "application/geo+json"]),
              let obs = try? NWSObservationParser.decode(data) else { saveMeta(); return }
        lastNWSObs[key] = obs
        pairPending(with: obs, key: key, stationID: station)
        saveMeta()
    }

    /// Pairs due forecasts with observations (also used by tests). `stationID` is the station the
    /// observations were asked of; a reading that names its own station keeps that.
    public func ingest(observations obs: [StationObservation], key: String, stationID: String? = nil) async {
        await loadHistory()
        pairPending(with: obs, key: key, stationID: stationID)
    }

    /// A forecast hour is paired once and its label is never looked at again, so it is not paired until the
    /// observations run `ObservationAggregator.labelSettleDelay` (45 minutes) past it. Paired the moment the
    /// hour passed, it got its label from whichever readings had been published by then: a dry label where
    /// the hourly amount arrived a few minutes later, and no label at all where too few readings were in.
    /// Until then the hour waits on the list, as it already did for up to 36 hours when a station was late.
    private func pairPending(with obs: [StationObservation], key: String, stationID: String? = nil) {
        let t = now()
        var newPairs: [VerifiedRecord] = []
        let latest = obs.map(\.time).max() ?? .distantPast
        let dueCutoff = t.addingTimeInterval(-20 * 60)
        let expiryCutoff = t.addingTimeInterval(-36 * 3600)
        let pendingChanged = pending.filterCity(key) { r in
            guard r.valid <= dueCutoff else { return true }
            if ObservationAggregator.labelIsSettled(validTime: r.valid, latestObservation: latest),
               let o = ObservationAggregator.observe(obs, validTime: r.valid, stationID: stationID) {
                newPairs.append(VerifiedRecord(r, o))
                return false
            }
            // Observations may still arrive. After 36 hours they won't: a station that has said nothing for
            // that long, or nothing near this hour, leaves it unpaired, and it is dropped.
            return r.valid > expiryCutoff
        }
        if pendingChanged { writePending() }
        if !newPairs.isEmpty {
            forgetOldHistory()
            for pair in newPairs { verified.append(pair) }
            append(newPairs, to: "verified.jsonl")
            verified.updateManifestStamp(for: directory.appendingPathComponent("verified.jsonl"), cutoff: historyCutoff)
            verified.evictResident()
            unsyncedPairs += newPairs.count
            notePairs(key)
        }
    }

    /// Reads the small saved state and leaves the history alone. The first forecast after launch calls this, so it
    /// has the weights and rain calibration of the last one before quitting.
    public func prepare() { loadState() }

    /// The learned weights without waiting for the history (L9). Until that is in memory this is what the city last
    /// applied, which only US cities save, and nil for the rest: they start neutral and learn on the next refresh.
    ///
    /// `timeZoneIdentifier`, when passed, is the city's IANA zone for the PoP rate-limit day.
    /// `.pop` is merged only for a US key while `SkylineRainLearning` and measurement are on.
    public func weightsIfLoaded(_ key: String, timeZoneIdentifier: String? = nil) -> BlendWeights? {
        guard historyLoaded else { return savedWeights(key) }
        var merged = learnedWeights(key, timeZoneIdentifier: timeZoneIdentifier)
        if RainLearning.Switch.isWeightsEnabled(), AppliedTemperatureWeightStore.isUSALocationKey(key) {
            let pop = popWeights(key)
            if !pop.isEmpty { merged.multipliers[.pop] = pop }
        }
        return merged
    }

    private func savedWeights(_ key: String) -> BlendWeights? {
        guard stateLoaded, AppliedTemperatureWeightStore.isUSALocationKey(key) else { return nil }
        let applied = appliedTemperature.locations[key]
        let pop = RainLearning.Switch.isWeightsEnabled() ? appliedPop.locations[key]?.multipliers ?? [:] : [:]
        guard applied != nil || !pop.isEmpty else { return nil }
        var weights = AdaptiveWeighting.blendWeights(temperature: applied?.multipliers ?? [:])
        if let rain = applied?.rainMultipliers, !rain.isEmpty { weights.multipliers[.rain] = rain }
        if !pop.isEmpty { weights.multipliers[.pop] = pop }
        return weights
    }

    /// True once the history is in memory.
    public var isLoaded: Bool { historyLoaded }

    /// Waits until the history is in memory.
    /// - Returns: true when it was not there yet, so forecasts built meanwhile went without it.
    @discardableResult
    public func waitForHistory() async -> Bool {
        if historyLoaded { return false }
        await loadHistory()
        return true
    }

    /// The station the display anchor last used for `key`, from the small state alone. Nil until that has
    /// been read (`prepare`), and for a city that never had one.
    func savedAnchorStation(for key: String) -> OfficialStation? {
        guard stateLoaded, let saved = meta[key]?.anchor, !saved.id.isEmpty else { return nil }
        return OfficialStation(id: saved.id, name: saved.name, feed: saved.metar ? .metarReport : .nwsStation,
                               sitingOK: saved.sitingOK)
    }

    /// Keeps what `officialStationIfKnown` answered, for the next launch. Written only when it changes.
    func noteAnchorStation(_ station: OfficialStation?, key: String) {
        let saved = station.map {
            AnchorStation(id: $0.id, name: $0.name, metar: $0.feed == .metarReport, sitingOK: $0.sitingOK)
        }
        guard meta[key]?.anchor != saved else { return }
        meta[key, default: Meta()].anchor = saved
        saveMeta()
    }

    /// US keys use the NWS obs station already on this verifier. Others use the benchmark pick.
    /// A verifier that has not loaded returns nil and reads no files (A4).
    public func winterStationIfLoaded(for key: String) async -> WinterStationRef? {
        if AppliedTemperatureWeightStore.isUSALocationKey(key) {
            guard stateLoaded, let id = meta[key]?.stationID, !id.isEmpty else { return nil }
            return WinterStationRef(id: id)
        }
        // Asking the benchmark store makes it read its files, which can wait until the history is in too.
        guard historyLoaded else { return nil }
        if let pick = await benchmark.station(for: key) {
            return WinterStationRef(id: pick.stationID, distanceKm: pick.distanceKm)
        }
        return nil
    }

    /// Test seam. Does not fetch. US rows sit on this verifier; other rows sit on the benchmark store.
    public func testingPrepareWinterStation(key: String, stationID: String, unitedStates: Bool,
                                           coordinate: Coordinate = Coordinate(latitude: 40.7, longitude: -74.0)) async {
        if unitedStates {
            var row = meta[key] ?? Meta(firstIssued: nil, lastIssued: nil, lastObsCheck: nil,
                                        stationID: nil, stationName: nil, stationFetched: nil)
            row.stationID = stationID
            meta[key] = row
        } else {
            let pick = MetarStationPick(stationID: stationID, coordinate: coordinate, distanceKm: 1, pickedAt: now())
            await benchmark.seedStation(pick, key: key)
        }
        stateLoaded = true
        historyLoaded = true
    }

    /// "Reset accuracy data" in Settings (L23): forgets every saved forecast and verified pair, on disk
    /// too. Learning starts over (neutral weights until 3 days are collected again).
    /// Accuracy PR 2 (B15): also clears benchmark/, corrections, training, metar-verified, and caches.
    public func reset() async {
        pending = PendingHistory(); verified = VerifiedHistory(); meta = [:]
        clearLearned()
        // A read still under way finds the history marked as loaded, and what it read is dropped.
        stateLoaded = true
        historyLoaded = true
        historyReading = nil
        for name in ["pending.jsonl", "verified.jsonl", "meta.json", "verified-shards"] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        await clearOutsideStores()
        await winter.reset()
        // The reset travels to the other Macs through accuracy.json as the next generation (H3).
        accuracyReset = AccuracyReset(generation: (accuracyReset?.generation ?? 0) + 1, at: now())
        resetNeedsPush = true
        unsyncedPairs = 0
        saveResetAt()
    }

    /// Everything worked out from the checked pairs, in memory and in this actor's own small files: scores,
    /// weights, bias offsets, METAR inputs, rain and wind learning, the RRFS backfill. The one list for
    /// `reset()` and for a reset that arrives from another Mac (`absorb`), so the two clear the same things.
    /// The pairs themselves, the saved forecasts and `meta` are the caller's: a synced reset keeps the newer ones.
    private func clearLearned() {
        cachedScores = [:]; cachedWeights = [:]
        truthTimelines = [:]
        cachedWeightsMerged = [:]; cachedAppliedDay = [:]
        appliedTemperature = AppliedTemperatureWeightStore()
        cachedOffsets = [:]; cachedTod = [:]; cachedStatuses = [:]; correctionsReady = false
        lastCorrectionsKick = [:]
        metarWeightInputs = VerifiedHistory(); metarWeightEligible = []
        heldOutPools = [:]
        lastNWSObs = [:]
        // The benchmark store's station goes with the rest of it, so a city may seed one again.
        seedAttempted = []; seedFetched = []
        clearPopLearning()
        clearWindLearning()
        for name in [AppliedTemperatureWeightStore.fileName, RRFSBackfillStore.fileName] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// The rest of a reset, in the stores that aren't this actor's: the benchmark store (corrections,
    /// training, METAR pairs) and whatever registered with `onReset`.
    private func clearOutsideStores() async {
        await benchmark.reset()
        for hook in resetHooks.all() { await hook() }
    }

    // MARK: Sharing between Macs (builds 31-32)

    /// The winning "Reset Accuracy Data" (this Mac's or another's); pairs issued earlier are dropped.
    private var accuracyReset: AccuracyReset?
    /// Pairs verified here since they were last written to accuracy.json (H1: push only when > 0).
    private var unsyncedPairs = 0
    /// A reset made here that accuracy.json doesn't have yet.
    private var resetNeedsPush = false

    /// Whether this Mac has something accuracy.json lacks.
    public var hasUnsyncedAccuracy: Bool { unsyncedPairs > 0 || resetNeedsPush }

    /// This Mac's recent pairs and reset, ready to merge with accuracy.json. Sorting out up to 30,000 pairs happens
    /// off this actor, which has forecasts to answer.
    public func syncFile() async -> AccuracyFile {
        await loadHistory()
        let history = verified, reset = accuracyReset, t = now()
        return await Task.detached(priority: .utility) {
            let recent = history.newest(AccuracySync.maxStoredRecords,
                                        since: t.addingTimeInterval(-AccuracySync.windowDays * 86400))
            return AccuracyFile(reset: reset, pairs: AccuracySync.merge(recent, [], resetAt: reset?.at, now: t))
        }.value
    }

    /// Pairs verified here that accuracy.json doesn't have yet.
    public var unsyncedPairCount: Int { unsyncedPairs }
    /// A reset made here that accuracy.json doesn't have yet.
    public var hasUnsyncedReset: Bool { resetNeedsPush }

    /// accuracy.json now holds what this Mac had when `syncFile()` was taken (`pairs` = the
    /// `unsyncedPairCount` read then, so pairs verified meanwhile still count as unsynced).
    public func markSynced(pairs: Int, reset: AccuracyReset?) {
        unsyncedPairs = max(0, unsyncedPairs - pairs)
        if reset == accuracyReset { resetNeedsPush = false }
    }

    /// Folds in pairs from the other Macs (de-duplicated, see `AccuracySync`) and a winning reset.
    /// Returns true when the local history changed.
    @discardableResult
    public func absorb(_ file: AccuracyFile) async -> Bool {
        await loadHistory()
        var changed = false
        var resetWon = false
        let t = now()
        if let incoming = file.reset?.clamped(now: t), AccuracyReset.winner(accuracyReset, incoming) != accuracyReset {
            accuracyReset = incoming
            saveResetAt()
            if pending.removeAll(issuedBefore: incoming.at) {
                writePending()
            }
            for key in meta.keys {
                if let f = meta[key]?.firstIssued, f < incoming.at { meta[key]?.firstIssued = nil }
            }
            changed = true
            resetWon = true
        }
        let cutoff = t.addingTimeInterval(-Self.retentionDays * 86400)
        var incoming = file.pairs.filter { $0.r.valid >= cutoff }
        var cities = Set<String>()
        if let at = accuracyReset?.at {
            incoming.removeAll { AccuracySync.normalized($0).r.issued < at }
            cities = verified.removeAll(issuedBefore: at)
        }
        let dropped = !cities.isEmpty
        let merged = verified.merge(incoming)
        cities.formUnion(merged.cities)
        if resetWon || dropped || merged.rewrote {
            writeVerified()
            verified.updateManifestStamp(for: directory.appendingPathComponent("verified.jsonl"), cutoff: historyCutoff)
        } else if !merged.added.isEmpty {
            append(merged.added, to: "verified.jsonl")
            verified.updateManifestStamp(for: directory.appendingPathComponent("verified.jsonl"), cutoff: historyCutoff)
        }
        verified.evictResident()
        if resetWon {
            clearLearned()
            // What the display anchor saved goes too. The station itself stays: the forecasts still waiting
            // are checked against it.
            for key in meta.keys { meta[key]?.anchor = nil }
            winter.store.generation.bump()
            let files = winter.store
            Task.detached { await files.discardFiles() }
        } else {
            for key in cities { notePairs(key) }
        }
        if !cities.isEmpty { changed = true }
        // "Days collected" counts from the earliest pair any Mac has for the location.
        for key in verified.keys {
            guard let earliest = verified.earliestIssued(for: key) else { continue }
            if meta[key]?.firstIssued.map({ earliest < $0 }) ?? true { meta[key, default: Meta()].firstIssued = earliest }
        }
        if changed { saveMeta() }
        // Last, because it waits on other stores: everything above is done in one turn of this actor.
        if resetWon { await clearOutsideStores() }
        return changed
    }

    private func saveResetAt() {
        guard let accuracyReset, let d = try? Self.encoder.encode(accuracyReset) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? d.write(to: directory.appendingPathComponent("sync-reset.json"), options: .atomic)
    }

    /// Learned blend multipliers for `key`.
    ///
    /// Temperature only. USA keys (`isLikelyInNWSCoverage`) also use the stricter long-lead gates and
    /// the persisted same-day rate limit. Other keys keep tip eligibility (n≥20, distinct days≥3)
    /// and are not rate-limited. US METAR→weights merge stays off: US cities are not in
    /// `metarWeightEligible`, so this path stays byte-identical to tip for that merge.
    /// `timeZoneIdentifier`, when passed, is the city zone for the rate-limit calendar day.
    public func weights(_ key: String, timeZoneIdentifier: String? = nil) async -> BlendWeights {
        await loadHistory()
        let extra = await metarExtraForWeights(key, timeZoneIdentifier: timeZoneIdentifier)
        return learnedWeights(key, timeZoneIdentifier: timeZoneIdentifier, metarExtra: extra)
    }

    /// Loads METAR→weights inputs on demand only when `cachedWeights[key]` would be recomputed, so `ForecastVerifier`
    /// does not retain a duplicate per-city `[VerifiedRecord]` array after weights are computed.
    private func metarExtraForWeights(_ key: String, timeZoneIdentifier: String? = nil) async -> [VerifiedRecord]? {
        if metarWeightInputs.count(for: key) > 0 { return metarWeightInputs.records(for: key) }
        guard BiasCorrection.Switch.isEnabled(), metarWeightEligible.contains(key) else { return nil }
        if let timeZoneIdentifier { statusTimeZoneIdentifier[key] = timeZoneIdentifier }
        let usa = AppliedTemperatureWeightStore.isUSALocationKey(key)
        let dayStamp = usa ? appliedLocalDay(for: key) : ""
        if cachedWeights[key] != nil, (cachedWeightsMerged[key] ?? false) == true,
           !usa || cachedAppliedDay[key] == dayStamp { return nil }
        let rows = await benchmark.metarVerifiedRecords(for: key)
        await benchmark.releaseIdleHistory()
        return rows
    }

    private func learnedWeights(_ key: String, timeZoneIdentifier: String? = nil,
                                metarExtra: [VerifiedRecord]? = nil) -> BlendWeights {
        if let timeZoneIdentifier { statusTimeZoneIdentifier[key] = timeZoneIdentifier }
        // Accuracy PR 2 (B17): non-US METAR pairs feed AdaptiveWeighting inputs when gated.
        // US cities stay byte-identical (no merge).
        let extra = metarExtra ?? metarWeightInputs.records(for: key)
        let merge = BiasCorrection.Switch.isEnabled() && metarWeightEligible.contains(key) && !extra.isEmpty
        let usa = AppliedTemperatureWeightStore.isUSALocationKey(key)
        let dayStamp = usa ? appliedLocalDay(for: key) : ""
        // A cache built with a different merge state (switch flipped, eligibility lost) is stale (H2).
        // USA also recomputes when the city-local day rolls, so the rate limit can take its step.
        if let w = cachedWeights[key], (cachedWeightsMerged[key] ?? false) == merge,
           !usa || cachedAppliedDay[key] == dayStamp { return w }
        // A US station that fails the siting rule teaches nothing, as a METAR station abroad that fails it
        // already didn't (`runMeasurement`): too far or too far up or down, it measures another place. The
        // proposal is then the weights as shipped, and the daily rate limit walks the applied ones back.
        let proposal: BlendWeights
        if usa, meta[key]?.sitingOK == false {
            proposal = .neutral
        } else {
            // Learn from every member's full record (see `dedupingNOAAFamily(dropDuplicates:)`); display stays de-duplicated.
            var records = verified.collapsedForScoring(for: key, truth: truthTimeline(key))
            if merge {
                records = AccuracySync.collapsedForScoring(records + TruthStation.filtered(extra))
            }
            records = RRFSBackfill.merge(records, points: RRFSBackfillStore.points(in: directory, key: key))
            let learning = AccuracyScorer.score(records, now: now(),
                                               halfLifeDays: AdaptiveWeighting.weightHalfLifeDays, dedupe: false)
            var cfg = config
            cfg.kinds = [.temperature, .rain]
            cfg.rrfsMinDays = AdaptiveWeighting.rrfsGraduateDays
            cfg.longLeadStricterGates = usa
            proposal = AdaptiveWeighting.weights(from: learning, config: cfg)
        }
        let w = usa ? rateLimitedUSAWeights(key: key, proposal: proposal, localDay: dayStamp) : proposal
        cachedWeights[key] = w
        cachedWeightsMerged[key] = merge
        cachedAppliedDay[key] = dayStamp
        return w
    }

    /// One quiet fetch of stitched historical RRFS for a US city that has not yet graduated.
    /// The verification log is not rewritten. The result lands in `rrfs-backfill.json` and the
    /// next weight computation merges it onto short-lead hours that have no RRFS of their own.
    /// Unit tests load XCTest, so this returns without a network call.
    public func backfillRRFSIfNeeded(key: String, coordinate: Coordinate) async {
        guard RRFSBackfill.automaticallyFetch else { return }
        guard AccuracyMeasurement.isEnabled() else { return }
        guard AppliedTemperatureWeightStore.isUSALocationKey(key) else { return }
        await loadHistory()
        if rrfsBackfillAttempted.contains(key) { return }
        let already = RRFSBackfillStore.points(in: directory, key: key)
        if RRFSBackfillStore.isFresh(directory, now: now()), !already.isEmpty { return }
        if rrfsDistinctDays(key) >= Int(AdaptiveWeighting.rrfsGraduateDays) { return }
        rrfsBackfillAttempted.insert(key)
        let end = now()
        let start = end.addingTimeInterval(-14 * 86400)
        do {
            let points = try await RRFSBackfillClient().fetch(coordinate: coordinate, start: start, end: end)
            guard !points.isEmpty else { return }
            RRFSBackfillStore.save(points: points, key: key, directory: directory, now: now())
            cachedWeights[key] = nil
        } catch {
            // The fixed RRFS base weight stays until a later launch.
        }
    }

    private func rrfsDistinctDays(_ key: String) -> Int {
        var days = Set<Int>()
        verified.forEach(for: key) { rec in
            guard rec.r.values(.rrfs)?.t != nil || rec.r.values(.rrfs)?.p != nil else { return }
            days.insert(Int(rec.r.valid.timeIntervalSince1970 / 86400))
        }
        return days.count
    }

    private func appliedLocalDay(for key: String) -> String {
        AppliedTemperatureWeightStore.localDayStamp(now(), timeZone: timeZone(forWeightKey: key))
    }

    /// Saved city zone, else the longitude-band fallback for a coordinate key.
    private func timeZone(forWeightKey key: String) -> TimeZone {
        if let id = statusTimeZoneIdentifier[key], let tz = TimeZone(identifier: id) { return tz }
        if let id = appliedTemperature.locations[key]?.timeZoneIdentifier, let tz = TimeZone(identifier: id) { return tz }
        if let id = appliedPop.locations[key]?.timeZoneIdentifier, let tz = TimeZone(identifier: id) { return tz }
        if let c = AppliedTemperatureWeightStore.coordinate(fromLocationKey: key) {
            return AppliedTemperatureWeightStore.inferredTimeZone(for: c)
        }
        return TimeZone(secondsFromGMT: 0)!
    }

    /// Persist the rate-limited temperature multipliers. Same local day returns the stored set.
    private func rateLimitedUSAWeights(key: String, proposal: BlendWeights, localDay: String) -> BlendWeights {
        let previous = appliedTemperature.locations[key]
        let same = previous?.localDay == localDay
        let limited = AdaptiveWeighting.rateLimitedTemperatureWeights(
            proposal: proposal, previous: previous?.multipliers, sameLocalDay: same)
        let rainLimited = AdaptiveWeighting.rateLimitedWeights(
            proposal: proposal.multipliers[.rain] ?? [:],
            previous: previous?.rainMultipliers, sameLocalDay: same)
        let tz = statusTimeZoneIdentifier[key] ?? appliedTemperature.locations[key]?.timeZoneIdentifier
            ?? AppliedTemperatureWeightStore.coordinate(fromLocationKey: key).map {
                AppliedTemperatureWeightStore.inferredTimeZone(for: $0).identifier
            }
        let entry = AppliedTemperatureWeightStore.Entry(localDay: localDay, timeZoneIdentifier: tz,
                                                        multipliers: limited,
                                                        rainMultipliers: rainLimited.isEmpty ? nil : rainLimited)
        if appliedTemperature.locations[key] != entry {
            appliedTemperature.locations[key] = entry
            appliedTemperature.save(to: directory)
        }
        var weights = AdaptiveWeighting.blendWeights(temperature: limited)
        if !rainLimited.isEmpty { weights.multipliers[.rain] = rainLimited }
        return weights
    }

    /// Same as `weightsIfLoaded` for correction offsets (B16). Nil until this key's offsets are in memory.
    /// Nil whenever the kill switch or measurement is OFF, so the very next report is PR 1 (H2).
    public func correctionIfLoaded(_ key: String) -> [CorrectionTarget: Double]? {
        guard correctionsReady, BiasCorrection.Switch.isEnabled(), AccuracyMeasurement.isEnabled() else { return nil }
        return cachedOffsets[key]
    }

    /// Time-of-day residuals already gated. Empty until corrections have loaded, or when the
    /// kill switch is off, so the next report stays on the lead-bucket offset.
    public func todCorrectionIfLoaded(_ key: String) -> [CorrectionTarget: [Int: Double]] {
        guard correctionsReady, BiasCorrection.Switch.isEnabled(), AccuracyMeasurement.isEnabled() else { return [:] }
        return cachedTod[key] ?? [:]
    }

    /// Whether "Why the forecast changed" may store this report (#12a).
    /// True when the correction switch is off, measurement is off, or this key's offsets are loaded
    /// (an all-zero map counts: `corrections` stores it). False while the first load is still outstanding.
    public func correctionsSettled(_ key: String) -> Bool {
        if !BiasCorrection.Switch.isEnabled() || !AccuracyMeasurement.isEnabled() { return true }
        return correctionsReady && cachedOffsets[key] != nil
    }

    /// Whether this report should start `corrections` (#12b, C-L1).
    ///
    /// Reads and records `lastCorrectionsKick` before returning, so two concurrent reports cannot both kick.
    /// The first kick for a key always runs. After that, all-zero offsets and a switch or measurement that
    /// is off wait 6 hours. A ready city whose offset map is still missing retries after 10 minutes.
    /// A loaded non-zero map does not kick.
    public func shouldKickCorrections(_ key: String, now: Date) -> Bool {
        let spacing = correctionsKickSpacing(for: key)
        if let last = lastCorrectionsKick[key], now.timeIntervalSince(last) < spacing {
            return false
        }
        guard spacing.isFinite else { return false }
        lastCorrectionsKick[key] = now
        return true
    }

    private func correctionsKickSpacing(for key: String) -> TimeInterval {
        if !BiasCorrection.Switch.isEnabled() || !AccuracyMeasurement.isEnabled() {
            return Self.correctionsKickInterval
        }
        if !correctionsReady || cachedOffsets[key] == nil {
            return Self.lostCorrectionsKickRetry
        }
        if cachedOffsets[key]?.values.contains(where: { abs($0) > 1e-12 }) == true {
            return .infinity
        }
        return Self.correctionsKickInterval
    }

    /// Ensures corrections are loaded / refreshed for `key`. Safe to call off-main / detached.
    /// `isUS`: test/UI seam for "(pending)" when `stationsURL` has not yet marked the key (WeatherService unchanged).
    @discardableResult
    public func corrections(_ key: String, timeZoneIdentifier: String = TimeZone.gmt.identifier,
                            cityElevationM: Double? = nil, isUS: Bool? = nil) async -> [CorrectionTarget: Double] {
        await loadHistory()
        await benchmark.loadCorrectionsOnly()
        correctionsReady = true
        if isUS == true { usKeys.insert(key) }
        statusTimeZoneIdentifier[key] = timeZoneIdentifier
        let pool = heldOutPool(key: key, timeZoneIdentifier: timeZoneIdentifier)
        // Measurement off still refreshes offsets, but must not write training.jsonl (F2).
        if AccuracyMeasurement.isEnabled() {
            if pool.qualifyingPairs > 0 {
                await benchmark.learnTraining(key: key, timeZoneIdentifier: timeZoneIdentifier,
                                              verifiedHourlyRows: pool.hourlyRows)
            } else {
                await benchmark.learnTraining(key: key, timeZoneIdentifier: timeZoneIdentifier)
            }
        }
        let siting = await benchmark.sitingOK(for: key, cityElevationM: cityElevationM)
        await noteUSSiting(siting, key: key)
        // Always a pair map. Nil used to fall back to sumE/n and turn hourly targets on (F1).
        let grading: [CorrectionTarget: [HeldOutError]]
        if pool.qualifyingPairs > 0 {
            grading = pool.errors
        } else {
            grading = await benchmark.skylineGradingErrors(key: key, timeZoneIdentifier: timeZoneIdentifier)
        }
        let offsets = await benchmark.refreshCorrections(key: key, timeZoneIdentifier: timeZoneIdentifier,
                                                         sitingOK: siting, qaOverrideC: qaOverrideC,
                                                         gradingErrors: grading)
        cachedOffsets[key] = offsets
        cachedTod[key] = qaOverrideC != nil ? [:] : await benchmark.todOffsets(for: key)
        cachedStatuses[key] = await buildStatuses(key: key, timeZoneIdentifier: timeZoneIdentifier,
                                                 sitingOK: siting, offsets: offsets, isUS: isUS)
        return offsets
    }

    public func correctionStatuses(_ key: String) -> [CorrectionStatus] {
        cachedStatuses[key] ?? []
    }

    private func buildStatuses(key: String, timeZoneIdentifier: String, sitingOK: Bool,
                              offsets: [CorrectionTarget: Double], isUS: Bool? = nil) async -> [CorrectionStatus] {
        let switchOn = BiasCorrection.Switch.isEnabled()
        let qa = qaOverrideC != nil
        var cal = Calendar(identifier: .gregorian)
        if let tz = TimeZone(identifier: timeZoneIdentifier) { cal.timeZone = tz }
        let localDay = cal.startOfDay(for: now())
        let stationNil = await benchmark.station(for: key) == nil
        let skip = await benchmark.shouldSkipUSStationSeed(key: key, now: now())
        let usContext: Bool = {
            if isUS == false { return false }
            if isUS == true { return true }
            return usKeys.contains(key) || meta[key]?.stationID != nil
        }()
        let stationPending = stationNil && usContext && !skip
        var out: [CorrectionStatus] = []
        for target in CorrectionTarget.allCases {
            let rows = await benchmark.trainingRows(for: key, target: target)
                .filter { $0.localDay < localDay && $0.hourBlock == nil }
            let nDays = Set(rows.map { Int($0.localDay.timeIntervalSince1970) }).count
            var entry = await benchmark.correctionEntry(loc: key, target: target)
            // The line shows what is actually applied (QA override is never written to corrections.json).
            if qa {
                entry = entry ?? CorrectionEntry(loc: key, target: target)
                entry?.appliedC = offsets[target] ?? 0
            }
            let nPairs = rows.reduce(0) { $0 + max(0, $1.n) }
            let gate = BiasCorrection.gate(rows: rows, target: target, sitingOK: sitingOK,
                                           switchOn: switchOn, measurementOn: AccuracyMeasurement.isEnabled())
            // Collecting (held-out days < 7) must not read as "correction in use" (C11).
            // QA override still shows the in-use line for a target that passes the day/pair gate.
            let heldDays = entry?.heldOutDays ?? -1
            let gated = qa ? gate : (gate && heldDays >= BiasCorrection.heldOutMinDays)
            // A QA override applies whatever the spread says, so its line says "in use".
            let line = BiasCorrection.statusLine(entry: entry, gated: gated, sitingOK: sitingOK,
                                                 switchOn: switchOn, nDays: nDays,
                                                 units: { $0 }, qaOverride: qa,
                                                 target: target, nPairs: nPairs,
                                                 stationPending: stationPending,
                                                 unsteady: !qa && (entry?.isUnsteady ?? false))
            out.append(CorrectionStatus(loc: key, target: target, line: line,
                                        appliedC: offsets[target] ?? 0, nDays: nDays, nPairs: nPairs,
                                        gated: gated, autoOff: entry?.autoOff ?? false, sitingOK: sitingOK))
        }
        return out
    }

    public func report(_ key: String) async -> AccuracyReport {
        await loadHistory()
        let s = scores(key)
        let t = now()
        let m = meta[key]
        let lastWeek = verified.records(for: key, since: t.addingTimeInterval(-7 * 86400), truth: truthTimeline(key))
        let recentRecords = AccuracySync.collapsedForScoring(lastWeek).filter { $0.r.leadHours < 48 }
        let recent = AccuracyScorer.score(recentRecords, now: t, halfLifeDays: 0)
        let candidates = recent.overall.values.filter { $0.source != .blend && $0.tempN >= config.minSamples }
        let winner = candidates.min { ($0.tempMAE ?? .infinity) < ($1.tempMAE ?? .infinity) }
        let days = m?.firstIssued.map { t.timeIntervalSince($0) / 86400 } ?? 0
        // "Ready" means exactly "the learned weights are in use" (same thresholds, same weighted n).
        let extra = await metarExtraForWeights(key)
        let w = learnedWeights(key, metarExtra: extra)
        let temperatureReady = w.multipliers[.temperature]?.values.contains { !$0.isEmpty } == true
        return AccuracyReport(status: temperatureReady ? .ready : .collecting, daysCollected: days, verifiedPairs: s.pairs,
                              pendingForecasts: pending.count(for: key),
                              stationID: m?.stationID, stationName: m?.stationName,
                              overall: s.overall, byBucket: s.byBucket,
                              recentWinner: winner?.source, recentWinnerMAE: winner?.tempMAE,
                              weights: w, minDays: config.minDays)
    }

    // MARK: Accuracy PR 1 — measurement only (isolated store)

    /// Cached benchmark summary for the Accuracy screen (reads only; never fetches).
    ///
    /// When hourly pairing is on, `pairedHourly` is replaced in memory with the union of stored
    /// pairs and pairs derived from `verified`. Nothing is written. `rows` stay as stored.
    /// The derived pairs are not fed to `recomputeSummaries`, `learnTraining`, or `skylineGradingErrors`.
    /// `hourlyPairingEnabled` overrides the stored flag for tests; nil uses that flag.
    /// Passing `false` returns `benchmark.summary(for:)` and does not read `verified.jsonl`.
    /// The cutoff is `now()`, never `Date()`.
    /// A later call reuses `verified` already held in memory; the file is read only once.
    public func benchmarkSummary(_ key: String, hourlyPairingEnabled: Bool? = nil) async -> BenchmarkSummary? {
        guard var summary = await benchmark.summary(for: key) else { return nil }
        let enabled = hourlyPairingEnabled ?? hourlyPairingIsEnabled()
        guard enabled else { return summary }
        await loadHistory()
        let stored = await benchmark.hourlyPairs(for: key)
        summary.pairedHourly = Self.derivedPairedHourly(stored: stored, verified: verified,
                                                        key: key, now: now(), truth: truthTimeline(key))
        await benchmark.releaseIdleHistory()
        return summary
    }

    /// Display-only pairing streamed directly from packed history without unpacking all records into an array.
    static func derivedPairedHourly(stored: [BenchmarkHourlyPair], verified: VerifiedHistory,
                                    key: String, now: Date,
                                    truth: TruthStation.Timeline? = nil) -> PairedHourly {
        let cutoff = now.addingTimeInterval(-BenchmarkStore.retentionDays * 86400)
        var derived: [BenchmarkHourlyPair] = []
        verified.forEach(for: key, since: cutoff, truth: truth ?? verified.truthTimeline(for: key)) { rec in
            guard let observed = rec.o.t else { return }
            if let forecast = rec.r.values(.blend)?.t {
                derived.append(BenchmarkHourlyPair(loc: key, issued: rec.r.issued, valid: rec.r.valid,
                                                   kind: .skyline, forecastC: forecast, observedC: observed,
                                                   uncorrectedC: forecast))
            }
            if let forecast = rec.r.values(.nws)?.t {
                derived.append(BenchmarkHourlyPair(loc: key, issued: rec.r.issued, valid: rec.r.valid,
                                                   kind: .nws, forecastC: forecast, observedC: observed))
            }
            if let forecast = rec.r.values(.bestMatch)?.t {
                derived.append(BenchmarkHourlyPair(loc: key, issued: rec.r.issued, valid: rec.r.valid,
                                                   kind: .bestMatch, forecastC: forecast, observedC: observed))
            }
        }
        return BenchmarkScorer.pairedHourly(stored + derived, loc: key)
    }

    /// Display-only pairing from history the caller already holds. No file read and no write.
    static func derivedPairedHourly(stored: [BenchmarkHourlyPair], verified: [VerifiedRecord],
                                    key: String, now: Date) -> PairedHourly {
        let cutoff = now.addingTimeInterval(-BenchmarkStore.retentionDays * 86400)
        var derived: [BenchmarkHourlyPair] = []
        derived.reserveCapacity(verified.count)
        for rec in verified {
            guard rec.r.loc == key, rec.r.valid >= cutoff, let observed = rec.o.t else { continue }
            if let forecast = rec.r.values(.blend)?.t {
                derived.append(BenchmarkHourlyPair(loc: key, issued: rec.r.issued, valid: rec.r.valid,
                                                   kind: .skyline, forecastC: forecast, observedC: observed,
                                                   uncorrectedC: forecast))
            }
            if let forecast = rec.r.values(.nws)?.t {
                derived.append(BenchmarkHourlyPair(loc: key, issued: rec.r.issued, valid: rec.r.valid,
                                                   kind: .nws, forecastC: forecast, observedC: observed))
            }
            if let forecast = rec.r.values(.bestMatch)?.t {
                derived.append(BenchmarkHourlyPair(loc: key, issued: rec.r.issued, valid: rec.r.valid,
                                                   kind: .bestMatch, forecastC: forecast, observedC: observed))
            }
        }
        return BenchmarkScorer.pairedHourly(stored + derived, loc: key)
    }

    public func benchmarkStoreDirectory() async -> URL {
        // Exposed for tests / QA size checks.
        BenchmarkStore.directoryAlongside(verification: directory)
    }

    /// Runs METAR / MET Norway / daily measurement + PR 2 training / corrections refresh.
    /// `daily` and `blended` are the uncorrected blend, which is what is scored and learned from.
    /// `shownDaily` is the days as they reached the screen; only their high and low are recorded, to
    /// measure the shown value (`DailyShownScore`).
    public func runMeasurement(key: String, coordinate: Coordinate, timeZoneIdentifier: String,
                               daily: [DailyForecast], openMeteo om: OpenMeteoResponse,
                               blended: [HourlyForecast], isUS: Bool,
                               nwsObservations: [StationObservation] = [],
                               cityElevationM: Double? = nil,
                               shownDaily: [DailyForecast] = []) async {
        guard AccuracyMeasurement.isEnabled() else { return }
        await loadHistory()
        let nwsObservations = nwsObservations.isEmpty ? (lastNWSObs[key] ?? []) : nwsObservations
        let tz = TimeZone(identifier: timeZoneIdentifier) ?? .gmt
        let issued = now()
        let elev = cityElevationM ?? om.elevation
        if !isUS {
            _ = await benchmark.ensureStation(key: key, near: coordinate, isUS: false, cityElevationM: elev)
            _ = await benchmark.fetchMetarsIfDue(for: key)
        } else if let elev {
            await benchmark.seedCityElevation(elev, key: key)
        }
        let metHours = await benchmark.fetchMetNorwayIfDue(key: key, coordinate: coordinate)
        if isUS, !nwsObservations.isEmpty {
            await benchmark.recordNWSTemps(key: key, stationID: meta[key]?.stationID, obs: nwsObservations)
        }
        let issues = ForecastSampler.dailyIssues(location: key, issued: issued, daily: daily, openMeteo: om,
                                                 timeZone: tz, metNorway: metHours, blendedHourly: blended,
                                                 shownDaily: shownDaily)
        await benchmark.recordDailyIssues(issues)

        var pairs: [BenchmarkHourlyPair] = []
        var metarPairs: [VerifiedRecord] = []
        var checked = Set<PendingHour>()
        var obs = isUS ? nwsObservations : await benchmark.metarObservations(for: key)
        if obs.isEmpty, !nwsObservations.isEmpty { obs = nwsObservations }
        if let newest = obs.map(\.time).max() {
            // A temperature has to be this close to the valid time, so later hours can't have one yet.
            let reach = newest.addingTimeInterval(ObservationAggregator.instantTolerance)
            for r in pending.records(for: key, validAtOrBefore: reach) {
                guard let o = ObservationAggregator.observe(obs, validTime: r.valid), let ot = o.t else { continue }
                // Abroad this loop is where a forecast is paired for good, as `pairPending` is for a US one,
                // so it waits the same way for the hour's rain label to settle. The temperature pairs below
                // don't wait: a temperature is read once, and offering the same pair again adds nothing.
                let settled = ObservationAggregator.labelIsSettled(validTime: r.valid, latestObservation: newest)
                if settled { checked.insert(PendingHour(issued: r.issued, valid: r.valid)) }
                if let bt = r.values(.blend)?.t {
                    pairs.append(BenchmarkHourlyPair(loc: key, issued: r.issued, valid: r.valid, kind: .skyline,
                                                     forecastC: bt, observedC: ot, uncorrectedC: bt))
                }
                if let nt = r.values(.nws)?.t {
                    pairs.append(BenchmarkHourlyPair(loc: key, issued: r.issued, valid: r.valid, kind: .nws,
                                                     forecastC: nt, observedC: ot))
                }
                if let mt = r.values(.bestMatch)?.t {
                    pairs.append(BenchmarkHourlyPair(loc: key, issued: r.issued, valid: r.valid, kind: .bestMatch,
                                                     forecastC: mt, observedC: ot))
                }
                if !isUS, settled, r.leadHours >= BiasCorrection.minLeadHoursForLearning {
                    metarPairs.append(VerifiedRecord(r, o))
                }
            }
            // Fix 4: score MET pending against observations (same 20-min rule); no immediate-future lookup.
            let scored = await benchmark.scoreMetPending(key: key, observations: obs, now: now())
            pairs.append(contentsOf: scored)
        }
        // Fix 4: record MET pending at this issuance for future valid hours (fresh MET only).
        let metFetchedAt = await benchmark.metNorwayFetchedAt(for: key)
        await benchmark.recordMetPending(key: key, issued: issued, hours: metHours, fetchedAt: metFetchedAt)
        if !pairs.isEmpty { await benchmark.recordHourlyPairs(pairs) }
        if !metarPairs.isEmpty { await benchmark.recordMetarVerified(metarPairs) }
        if !isUS { stopWaiting(for: checked, key: key) }

        let extraTemps = nwsObservations.compactMap { o -> (Date, Double)? in
            guard let t = o.temperatureC else { return nil }
            return (o.time, t)
        }
        await benchmark.scoreCompletedDays(key: key, timeZoneIdentifier: timeZoneIdentifier, extraTemps: extraTemps)
        // Hourly training is learned inside `corrections()` after the verified pool is known,
        // so a key with verified pairs does not also record hourly.jsonl rows (C4).

        if !isUS, BiasCorrection.Switch.isEnabled() {
            let siting = await benchmark.sitingOK(for: key, cityElevationM: elev)
            let days = await benchmark.distinctMetarDays(for: key)
            if siting, days >= 7 {
                metarWeightEligible.insert(key)
                metarWeightInputs.removeCity(key)
                cachedWeights[key] = nil
                invalidatePopCaches(key)
                let extra = await benchmark.metarVerifiedRecords(for: key)
                for rec in extra { metarWeightInputs.appendInMemoryOnly(rec) }
                _ = learnedWeights(key, timeZoneIdentifier: timeZoneIdentifier, metarExtra: extra)
            } else {
                if metarWeightEligible.remove(key) != nil {
                    cachedWeights[key] = nil
                    invalidatePopCaches(key)
                }
                metarWeightInputs.removeCity(key)
            }
        } else {
            if metarWeightEligible.remove(key) != nil {
                cachedWeights[key] = nil
                invalidatePopCaches(key)
            }
            metarWeightInputs.removeCity(key)
        }
        _ = await corrections(key, timeZoneIdentifier: timeZoneIdentifier, cityElevationM: elev)
        if popCalibrationNeedsRefresh(key) {
            calibrateRain(key, timeZoneIdentifier: timeZoneIdentifier)
        }
        verified.evictResident()
        await benchmark.releaseIdleHistory()
    }

    private struct PendingHour: Hashable { var issued: Date; var valid: Date }

    /// `ingest` takes US forecasts off the waiting list once they're checked. Forecasts abroad are checked above,
    /// against METARs, and used to stay: every refresh offered the same pairs to the benchmark store again.
    private func stopWaiting(for checked: Set<PendingHour>, key: String) {
        let tooOld = now().addingTimeInterval(-36 * 3600)
        let changed = pending.filterCity(key) {
            $0.valid > tooOld && !checked.contains(PendingHour(issued: $0.issued, valid: $0.valid))
        }
        guard changed else { return }
        writePending()
    }

    /// Test seam (B17/H2): METAR→weights inputs as `runMeasurement` would set them for an eligible city.
    func seedMetarWeightInputs(_ records: [VerifiedRecord], key: String) {
        metarWeightEligible.insert(key)
        metarWeightInputs.removeCity(key)
        for rec in records { metarWeightInputs.appendInMemoryOnly(rec) }
        cachedWeights[key] = nil
        invalidatePopCaches(key)
    }

    /// Whether a QA override was passed at launch (Accuracy line "(QA override)").
    public var isQAOverrideActive: Bool { qaOverrideC != nil }

    /// Test seam: seed the isolated store without touching verified.jsonl / weights.
    public func seedBenchmark(station: MetarStationPick? = nil, key: String,
                              metars: [MetarObservationRecord] = [],
                              hourly: [BenchmarkHourlyPair] = [],
                              daily: [DailyObservedExtremes] = [],
                              training: [TrainingRow] = [],
                              cityElevationM: Double? = nil) async {
        if let station { await benchmark.seedStation(station, key: key) }
        if let cityElevationM { await benchmark.seedCityElevation(cityElevationM, key: key) }
        if !metars.isEmpty { await benchmark.seedMetars(metars) }
        if !hourly.isEmpty { await benchmark.seedHourly(hourly) }
        if !daily.isEmpty { await benchmark.seedDailyObs(daily) }
        if !training.isEmpty { await benchmark.seedTraining(training) }
        await benchmark.forceRecomputeSummaries()
    }

    /// Test seam: write verification-station meta (existing fields only) without a stations GET.
    func seedVerificationStationMeta(key: String, stationID: String, stationName: String? = nil,
                                     fetched: Date, lastObsCheck: Date? = nil) {
        loadState()
        meta[key, default: Meta()].stationID = stationID
        meta[key]?.stationName = stationName
        meta[key]?.stationFetched = fetched
        if let lastObsCheck { meta[key]?.lastObsCheck = lastObsCheck }
        saveMeta()
    }

    func pendingCount(for key: String) async -> Int {
        await loadHistory(); return pending.count(for: key)
    }

    func verifiedCount(for key: String) async -> Int {
        await loadHistory(); return verified.count(for: key)
    }

    func verificationStationID(for key: String) -> String? {
        loadState(); return meta[key]?.stationID
    }

    func lastObsCheck(for key: String) -> Date? {
        loadState(); return meta[key]?.lastObsCheck
    }

    public func benchmarkMetarCount(_ key: String) async -> Int { await benchmark.metarCount(for: key) }
    public func benchmarkByteSize() async -> Int { await benchmark.totalByteSize() }
    func benchmarkStation(for key: String) async -> MetarStationPick? { await benchmark.station(for: key) }

    /// The station readings already on this Mac for a city since `since`, oldest first: the ones saved for
    /// checking forecasts, and the last batch fetched for that. For Ask Skyline's questions about the weather so
    /// far. It reads files and asks the network for nothing, and gives the history back afterwards the way the
    /// other readers do.
    public func storedObservations(_ key: String, since: Date) async -> [StationObservation] {
        var byTime: [Date: StationObservation] = [:]
        for o in await benchmark.metarObservations(for: key) where o.time >= since { byTime[o.time] = o }
        for o in lastNWSObs[key] ?? [] where o.time >= since { byTime[o.time] = o }
        await benchmark.releaseIdleHistory()
        return byTime.values.sorted { $0.time < $1.time }
    }
    func shouldSkipUSStationSeed(key: String, now: Date) async -> Bool {
        await benchmark.shouldSkipUSStationSeed(key: key, now: now)
    }
    func noteUSStationSeedFailure(key: String, until: Date) async {
        await benchmark.noteUSStationSeedFailure(key: key, until: until)
    }

    /// How many times the verified pool was built (C3 test seam). Cache hits do not increment it.
    public func heldOutPoolBuildCount() -> Int { heldOutPoolBuilds }

    /// In-memory verified pairs for tests. Does not write `verified.jsonl`.
    func testingSeedVerified(_ records: [VerifiedRecord]) async {
        await loadHistory()
        for rec in records {
            verified.appendInMemoryOnly(rec)
            heldOutPools[rec.r.loc] = nil
            truthTimelines[rec.r.loc] = nil
            cachedScores[rec.r.loc] = nil
            notePopPairs(rec.r.loc)
        }
    }

    func testingResidentVerifiedCityCount() -> Int { verified.residentCityCount }

    // MARK: Internals

    /// Compact per-key pool. Not persisted; invalidated with `cachedScores` and on local-day change (C3).
    private struct HeldOutPoolCache {
        var timeZoneIdentifier: String
        var localDay: Date
        var qualifyingPairs: Int
        var hourlyRows: [TrainingRow]
        var errors: [CorrectionTarget: [HeldOutError]]
    }

    /// One pass over the pairs scoring reads for `key`: one truth station, cross-Mac copies collapsed
    /// (`AccuracySync.collapsedForScoring`), lead ≥ 1 h, finite blend and observed temperatures. Training
    /// rows are complete local days inside the retention window. Pair errors are kept for the last 15 local
    /// days only (C2 / C3).
    ///
    /// The copies used to be dropped only when two had the same issue time to the second. Two Macs issue the
    /// same forecast minutes apart, so about a third of a two-Mac city's pairs were counted twice, and the
    /// 300-pair gate was reached on some 200 forecasts.
    private func heldOutPool(key: String, timeZoneIdentifier: String) -> HeldOutPoolCache {
        let tz = TimeZone(identifier: timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let today = cal.startOfDay(for: now())
        if let cached = heldOutPools[key], cached.timeZoneIdentifier == timeZoneIdentifier, cached.localDay == today {
            return cached
        }
        heldOutPoolBuilds += 1
        struct Pair {
            var issued: Date
            var valid: Date
            var day: Date
            var target: CorrectionTarget
            var error: Double
            var block: Int
            var localHour: Double
        }
        var pairs: [Pair] = []
        let minLead = BiasCorrection.minLeadHoursForLearning
        for rec in verified.collapsedForScoring(for: key, truth: truthTimeline(key)) {
            guard rec.r.leadHours >= minLead else { continue }
            guard let bt = rec.r.values(.blend)?.t, bt.isFinite, let ot = rec.o.t, ot.isFinite else { continue }
            let day = cal.startOfDay(for: rec.r.valid)
            let target = CorrectionTarget(bucket: LeadBucket(leadHours: rec.r.leadHours))
            let block = BiasCorrection.localHourBlock(rec.r.valid, timeZone: tz)
            pairs.append(Pair(issued: rec.r.issued, valid: rec.r.valid, day: day, target: target,
                              error: bt - ot, block: block,
                              localHour: BiasCorrection.localHour(rec.r.valid, timeZone: tz)))
        }
        let earliest = now().addingTimeInterval((-Self.retentionDays + 1) * 86400)
        let recent = cal.date(byAdding: .day, value: -14, to: today) ?? today
        var errors: [CorrectionTarget: [HeldOutError]] = [:]
        for target in CorrectionTarget.allCases where target.isHourly { errors[target] = [] }
        var rows: [TrainingRow] = []
        let groups = Dictionary(grouping: pairs) { "\($0.target.rawValue)|\($0.day.timeIntervalSince1970)" }
        for group in groups.values {
            let sorted = group.sorted { a, b in
                if a.issued != b.issued { return a.issued < b.issued }
                return a.valid < b.valid
            }
            guard let first = sorted.first else { continue }
            if first.day >= recent {
                errors[first.target, default: []].append(contentsOf: sorted.map {
                    HeldOutError(day: first.day, error: $0.error, localHour: $0.localHour)
                })
            }
            guard first.day < today else { continue }
            let window = LocalDayAggregator.window(forDay: first.day, timeZone: tz)
            guard LocalDayAggregator.isComplete(window, now: now()) else { continue }
            guard first.day >= earliest else { continue }
            let sumE = sorted.reduce(0.0) { $0 + $1.error }
            let distinct = Set(sorted.map { Int($0.valid.timeIntervalSince1970 / 3600) }).count
            rows.append(TrainingRow(loc: key, localDay: first.day, target: first.target,
                                    sumE: sumE, n: sorted.count, distinct: distinct))
            let byBlock = Dictionary(grouping: sorted, by: \.block)
            for (block, blockRows) in byBlock {
                let blockSum = blockRows.reduce(0.0) { $0 + $1.error }
                let blockDistinct = Set(blockRows.map { Int($0.valid.timeIntervalSince1970 / 3600) }).count
                rows.append(TrainingRow(loc: key, localDay: first.day, target: first.target,
                                        sumE: blockSum, n: blockRows.count, distinct: blockDistinct,
                                        hourBlock: block))
            }
        }
        let cache = HeldOutPoolCache(timeZoneIdentifier: timeZoneIdentifier, localDay: today,
                                     qualifyingPairs: pairs.count, hourlyRows: rows, errors: errors)
        heldOutPools[key] = cache
        return cache
    }

    private func scores(_ key: String) -> AccuracyScorer.Scores {
        if let s = cachedScores[key] { return s }
        let s = AccuracyScorer.score(verified.collapsedForScoring(for: key, truth: truthTimeline(key)), now: now())
        cachedScores[key] = s
        return s
    }

    // MARK: One truth station per city

    /// The city's truth station over time (`TruthStation`), from every pair held for it, this Mac's and the
    /// others'. Worked out once per change of the pairs. A change of the current station is logged and kept.
    private func truthTimeline(_ key: String) -> TruthStation.Timeline {
        if let cached = truthTimelines[key] { return cached }
        let timeline = verified.truthTimeline(for: key)
        truthTimelines[key] = timeline
        noteTruthStation(timeline, key: key)
        return timeline
    }

    private func noteTruthStation(_ timeline: TruthStation.Timeline, key: String) {
        guard let current = timeline.current, meta[key]?.truthStationID != current else { return }
        let previous = meta[key]?.truthStationID
        meta[key, default: Meta()].truthStationID = current
        if let previous {
            let after = timeline.switches.last { $0.to == current }?.after ?? now()
            var changes = meta[key]?.truthStationChanges ?? []
            changes.append(TruthStationChange(from: previous, to: current, after: after, noted: now()))
            meta[key]?.truthStationChanges = Array(changes.suffix(Self.maxTruthStationChanges))
            let hours = Int(TruthStation.silenceBeforeSwitch / 3600)
            BiasCorrection.accuracyLog("truth station \(key): \(previous) -> \(current) (\(previous) silent \(hours) h or more)")
        }
        saveMeta()
    }

    /// The station this city's pairs are scored against now. Nil while no pair names its station.
    func truthStationID(for key: String) async -> String? {
        await loadHistory()
        return truthTimeline(key).current
    }

    /// The changes of truth station this Mac has noticed for `key`, oldest first.
    func truthStationChanges(for key: String) async -> [TruthStationChange] {
        await loadHistory()
        _ = truthTimeline(key)
        return meta[key]?.truthStationChanges ?? []
    }

    /// Records whether a US city's station passes the siting rule, so the weights can respect it without
    /// asking the benchmark store (`learnedWeights` can't wait). Only once the station's distance is known:
    /// before that the answer would be "no" for every city on its first refresh.
    private func noteUSSiting(_ siting: Bool, key: String) async {
        guard AppliedTemperatureWeightStore.isUSALocationKey(key) else { return }
        guard await benchmark.station(for: key) != nil else { return }
        guard meta[key]?.sitingOK != siting else { return }
        meta[key, default: Meta()].sitingOK = siting
        cachedWeights[key] = nil
        saveMeta()
    }

    /// Whether the US station passes the siting rule, as last recorded. Nil when not known yet.
    func usStationSitingOK(for key: String) -> Bool? {
        loadState(); return meta[key]?.sitingOK
    }

    /// Launch/verify path: seed the US benchmark station when missing, before the obs throttle.
    private func seedBenchmarkStationIfMissing(key: String, stationsURL: URL?,
                                               near forecastPoint: Coordinate?,
                                               cityElevationM: Double?) async {
        // forecastPoint checked before any GET; non-US (nil stationsURL) never seeds here.
        guard let stationsURL, forecastPoint != nil else { return }
        if let inflight = seedInFlight[key] {
            await inflight.value
            return
        }
        if seedAttempted.contains(key) { return }
        // Sync insert before the first await (actor reentrancy).
        seedAttempted.insert(key)
        let point = forecastPoint
        let elev = cityElevationM
        let task = Task {
            await self.runUSStationSeed(key: key, stationsURL: stationsURL, near: point, cityElevationM: elev)
        }
        seedInFlight[key] = task
        await task.value
        seedInFlight[key] = nil
    }

    private func runUSStationSeed(key: String, stationsURL: URL, near forecastPoint: Coordinate?,
                                  cityElevationM: Double?) async {
        if await benchmark.station(for: key) != nil { return }
        if await benchmark.shouldSkipUSStationSeed(key: key, now: now()) { return }
        guard let forecastPoint else { return }

        if let id = freshStationID(key) {
            await seedUSBenchmarkStationIfNeeded(key: key, verifyingID: id, stationsURL: stationsURL,
                                                 near: forecastPoint, cityElevationM: cityElevationM)
            if await benchmark.station(for: key) != nil {
                await invalidateStatusesAfterSeed(key: key, cityElevationM: cityElevationM)
            }
            return
        }

        // Fresh install / expired ID: one stations GET; write existing meta fields + benchmark seed.
        if seedFetched.contains(key) { return }
        seedFetched.insert(key)
        guard let data = try? await client.get(stationsURL, headers: ["Accept": "application/geo+json"]),
              let picked = try? pickStation(data, key: key, near: forecastPoint) else {
            await benchmark.noteUSStationSeedFailure(key: key,
                                                     until: now().addingTimeInterval(Self.usStationSeedNegativeCache))
            return
        }
        guard let chosen = picked.station else {
            if await adoptFallbackStation(key: key, near: forecastPoint, cityElevationM: cityElevationM) != nil {
                await invalidateStatusesAfterSeed(key: key, cityElevationM: cityElevationM)
            } else {
                await forgetStation(key)
            }
            return
        }
        meta[key, default: Meta()].stationID = chosen.id
        meta[key]?.stationName = chosen.name
        meta[key]?.stationFetched = now()
        if let pick = Self.nwsStationPick(data: data, id: chosen.id, near: forecastPoint,
                                          cityElevationM: cityElevationM, at: now()) {
            await benchmark.seedStation(pick, key: key)
            if let cityElevationM { await benchmark.seedCityElevation(cityElevationM, key: key) }
            await invalidateStatusesAfterSeed(key: key, cityElevationM: cityElevationM)
        } else {
            await benchmark.noteUSStationSeedFailure(key: key,
                                                     until: now().addingTimeInterval(Self.usStationSeedNegativeCache))
        }
        saveMeta()
    }

    private func invalidateStatusesAfterSeed(key: String, cityElevationM: Double?) async {
        // Rebuild in place so correctionStatuses() does not briefly hide rows.
        guard cachedStatuses[key] != nil || cachedOffsets[key] != nil else { return }
        let tz = statusTimeZoneIdentifier[key] ?? TimeZone.gmt.identifier
        let siting = await benchmark.sitingOK(for: key, cityElevationM: cityElevationM)
        let offsets = cachedOffsets[key] ?? [:]
        cachedStatuses[key] = await buildStatuses(key: key, timeZoneIdentifier: tz,
                                                 sitingOK: siting, offsets: offsets)
    }

    private func station(for key: String, stationsURL: URL?, near forecastPoint: Coordinate?,
                         cityElevationM: Double? = nil) async -> String? {
        if let inflight = seedInFlight[key] { await inflight.value }
        if let id = freshStationID(key) {
            // Fix 3: even on a 7-day verification-station cache hit, seed/replace benchmark meta
            // when missing or pointing at a different station id.
            await seedUSBenchmarkStationIfNeeded(key: key, verifyingID: id, stationsURL: stationsURL,
                                                 near: forecastPoint, cityElevationM: cityElevationM)
            return id
        }
        // Skip a fresh stations GET only while the 24 h US seed back-off is active.
        if await benchmark.shouldSkipUSStationSeed(key: key, now: now()) { return lastOfficialStationID(key) }
        guard let stationsURL else { return lastOfficialStationID(key) }
        guard let data = try? await client.get(stationsURL, headers: ["Accept": "application/geo+json"]),
              let picked = try? pickStation(data, key: key, near: forecastPoint) else {
            await benchmark.noteUSStationSeedFailure(key: key,
                                                     until: now().addingTimeInterval(Self.usStationSeedNegativeCache))
            return lastOfficialStationID(key)
        }
        guard let chosen = picked.station else {
            if let id = await adoptFallbackStation(key: key, near: forecastPoint, cityElevationM: cityElevationM) {
                return id
            }
            await forgetStation(key)
            return nil
        }
        meta[key, default: Meta()].stationID = chosen.id
        meta[key]?.stationName = chosen.name
        meta[key]?.stationFetched = now()
        if let point = forecastPoint, let pick = Self.nwsStationPick(data: data, id: chosen.id, near: point,
                                                                     cityElevationM: cityElevationM, at: now()) {
            await benchmark.seedStation(pick, key: key)
            if let cityElevationM { await benchmark.seedCityElevation(cityElevationM, key: key) }
        }
        return chosen.id
    }

    /// The cached verification station, while it is under 7 days old. An id that no airport has (`SFOC1`)
    /// is never fresh: it was taken when the first entry of any network stood in for a missing airport,
    /// and the next look at the list replaces it or finds the place has no official station.
    private func freshStationID(_ key: String) -> String? {
        guard let id = meta[key]?.stationID, NWSObservationParser.hasICAOStyleID(id),
              let fetched = meta[key]?.stationFetched,
              now().timeIntervalSince(fetched) < Self.verificationStationMaxAge else { return nil }
        // The city's pairs are scored against another station: another Mac chose first, or chose the lower
        // id (`TruthStation`). This Mac then looks at its list again without waiting out the 7 days, and
        // takes that station when it is one it could pick (`pickStation`), so both Macs check, and anchor
        // "now", against the same one. One look per such station: when the list doesn't have it, this
        // Mac's own stays.
        if historyLoaded, let truth = truthTimeline(key).current, truth != TruthStation.normalized(id),
           meta[key]?.truthRepick != truth { return nil }
        return id
    }

    /// The cached station whatever its age, for when the list can't be asked. Never an id no airport has.
    private func lastOfficialStationID(_ key: String) -> String? {
        meta[key]?.stationID.flatMap { NWSObservationParser.hasICAOStyleID($0) ? $0 : nil }
    }

    /// A list that was read. `station` is nil when it has no official station on it.
    private struct StationPick { var station: (id: String, name: String?)? }

    /// The official station on a gridpoint list, the city's current truth station when it is one of the
    /// candidates. Throws when the list can't be read, which is not the same as a list with no station.
    private func pickStation(_ data: Data, key: String, near point: Coordinate?) throws -> StationPick {
        let truth = truthTimeline(key).current
        let pick = StationPick(station: try NWSObservationParser.verificationStation(data, near: point,
                                                                                    preferring: truth))
        // The list was read with this truth station in mind (`freshStationID`).
        if let truth, meta[key]?.truthRepick != truth { meta[key, default: Meta()].truthRepick = truth }
        return pick
    }

    /// The list was read and has no official station on it, which is not always a place without one:
    /// api.weather.gov can answer 200 with no stations at all for a gridpoint that has an airport 3 km away.
    /// Before the place is left with no truth (`forgetStation`), a nearby airport is looked for
    /// (`BenchmarkStore.usFallbackStation`), the city's own truth station first. An airport's METAR id is
    /// also the id api.weather.gov serves its readings under (`observationsURL`).
    ///
    /// The station is written the way a station from the list is: to this verifier's state and to the
    /// benchmark store. What `forgetStation` may have left behind earlier is undone: the day's back-off, and
    /// the failed siting verdict, which the station that stands in has just passed.
    /// - Returns: the station's id, or nil when none passes or none can be asked for.
    private func adoptFallbackStation(key: String, near forecastPoint: Coordinate?,
                                      cityElevationM: Double?) async -> String? {
        guard let forecastPoint else { return nil }
        let known = [truthTimeline(key).current, meta[key]?.truthStationID, meta[key]?.stationID]
        let preferred = known.compactMap { TruthStation.normalized($0) }.first(where: NWSObservationParser.hasICAOStyleID)
        guard let pick = await benchmark.usFallbackStation(key: key, near: forecastPoint, cityElevationM: cityElevationM,
                                                           preferring: preferred) else { return nil }
        await benchmark.seedStation(pick, key: key)
        if let cityElevationM { await benchmark.seedCityElevation(cityElevationM, key: key) }
        await benchmark.clearUSStationSeedFailure(key: key)
        let km = String(format: "%.1f", pick.distanceKm)
        BiasCorrection.accuracyLog("no official station on the list for \(key): checked against \(pick.stationID) nearby (\(km) km)")
        let kept = TruthStation.normalized(meta[key]?.stationID) == pick.stationID ? meta[key]?.stationName : nil
        meta[key, default: Meta()].stationID = pick.stationID
        meta[key]?.stationName = kept ?? pick.name
        meta[key]?.stationFetched = now()
        saveMeta()
        await noteUSSiting(await benchmark.sitingOK(for: key, cityElevationM: cityElevationM), key: key)
        return pick.stationID
    }

    /// The list was read and has no official station, and no airport nearby can stand in
    /// (`adoptFallbackStation`): this place has no truth. The cached station goes, so
    /// nothing is checked against it, and the list is looked at again after a day. What was learned from a
    /// station that stood in is let go as well: the weights go back to the shipped ones (`learnedWeights`),
    /// and with no benchmark station the siting rule fails, so no correction is applied.
    private func forgetStation(_ key: String) async {
        if meta[key]?.stationID != nil {
            BiasCorrection.accuracyLog("no official station on the list for \(key): forecasts go unchecked")
        }
        meta[key]?.stationID = nil
        meta[key]?.stationName = nil
        meta[key]?.stationFetched = nil
        if AppliedTemperatureWeightStore.isUSALocationKey(key), meta[key]?.sitingOK != false {
            meta[key, default: Meta()].sitingOK = false
            cachedWeights[key] = nil
        }
        saveMeta()
        await benchmark.forgetStation(key: key)
        await benchmark.noteUSStationSeedFailure(key: key,
                                                 until: now().addingTimeInterval(Self.usStationSeedNegativeCache))
    }

    /// Fix 3: for US keys, when benchmark has no station or a mismatched id, fetch stations once
    /// (24 h negative cache on failure) and seed from the verifying NWS station.
    private func seedUSBenchmarkStationIfNeeded(key: String, verifyingID: String, stationsURL: URL?,
                                                near forecastPoint: Coordinate?,
                                                cityElevationM: Double?) async {
        let existing = await benchmark.station(for: key)
        if let existing, existing.stationID.uppercased() == verifyingID.uppercased() { return }
        guard let stationsURL else { return }
        // Point must be known before GET (launch seed already gates this; keep the order here too).
        guard let point = forecastPoint else { return }
        if await benchmark.shouldSkipUSStationSeed(key: key, now: now()) { return }
        guard let data = try? await client.get(stationsURL, headers: ["Accept": "application/geo+json"]),
              let pick = Self.nwsStationPick(data: data, id: verifyingID, near: point,
                                             cityElevationM: cityElevationM, at: now()) else {
            await benchmark.noteUSStationSeedFailure(key: key, until: now().addingTimeInterval(Self.usStationSeedNegativeCache))
            return
        }
        await benchmark.seedStation(pick, key: key)
        if let cityElevationM { await benchmark.seedCityElevation(cityElevationM, key: key) }
    }

    /// Decode distance / elevation for one NWS station id from the gridpoint stations GeoJSON.
    /// Private to ForecastVerifier (allowed file); avoids changing off-limits Observations.swift.
    /// Elevation: accept only `wmoUnit:m` (Fix 3 / CR 4); missing or unknown unit → elevation nil.
    static func nwsStationPick(data: Data, id: String, near point: Coordinate,
                               cityElevationM: Double?, at pickedAt: Date) -> MetarStationPick? {
        struct List: Decodable {
            struct Geom: Decodable { var coordinates: [Double]? }
            struct Elev: Decodable {
                var value: Double?
                var unitCode: String?
            }
            struct P: Decodable {
                var stationIdentifier: String?
                var name: String?
                var elevation: Elev?
            }
            struct F: Decodable { var properties: P; var geometry: Geom? }
            var features: [F]
        }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { return nil }
        guard let f = list.features.first(where: { ($0.properties.stationIdentifier ?? "").uppercased() == id.uppercased() }),
              let coords = f.geometry?.coordinates, coords.count >= 2 else { return nil }
        let coord = Coordinate(latitude: coords[1], longitude: coords[0])
        let dist = NexradStation.distanceKm(point, coord)
        let elev: Double?
        if let e = f.properties.elevation, let v = e.value, e.unitCode == "wmoUnit:m" {
            elev = v
        } else {
            elev = nil
        }
        let delta = cityElevationM.flatMap { c in elev.map { $0 - c } }
        return MetarStationPick(stationID: id, name: f.properties.name, coordinate: coord,
                                elevationM: elev, distanceKm: dist, elevationDeltaM: delta, pickedAt: pickedAt)
    }

    static func observationsURL(station: String, start: Date) -> URL? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        var u = URLComponents(string: "https://api.weather.gov/stations/\(station)/observations")
        u?.queryItems = [URLQueryItem(name: "start", value: f.string(from: start))]
        return u?.url
    }

    // MARK: Rain learning (PoP weights + held-out calibration)

    /// True when a calibration refresh would do new work: not yet refreshed today, or new pairs
    /// arrived since the last refresh. A city that is merely off or paused, with today's stamp and
    /// no new pairs, returns false so a forecast refresh does not spawn one.
    public func popCalibrationNeedsRefresh(_ key: String) -> Bool {
        guard historyLoaded else { return false }
        guard AppliedTemperatureWeightStore.isUSALocationKey(key) else { return false }
        guard RainLearning.Switch.isCalibrationEnabled() else { return false }
        guard !popCalReadOnly else { return false }
        let day = appliedLocalDay(for: key)
        if cachedPopCalDay[key] != day { return true }
        return popRefreshGeneration[key] != (popPairGeneration[key] ?? 0)
    }

    /// The applied curve when the phase is on. Nil while off, paused, collecting, or switched off.
    public func popCalibrationIfLoaded(_ key: String) -> PopCurve? {
        guard stateLoaded else { return nil }
        guard RainLearning.Switch.isCalibrationEnabled() else { return nil }
        guard AppliedTemperatureWeightStore.isUSALocationKey(key) else { return nil }
        guard let entry = popCal.entry(for: key), entry.phase == .on, entry.curve.isFinite else { return nil }
        return entry.curve
    }

    /// The leads where this city's rain-amount lift is off (`RainAmountAgreement.suppressedLeads`).
    /// Whatever the calibration's phase. Empty until the city's record says so, and while switched off.
    public func rainLiftSuppressionIfLoaded(_ key: String) -> Set<LeadBucket> {
        guard stateLoaded, RainLearning.Switch.isCalibrationEnabled() else { return [] }
        return popCal.entry(for: key)?.liftSuppressedLeads ?? []
    }

    /// Read-only status line. Does not ramp and does not write the file.
    public func popCalibrationStatus(_ key: String) -> String? {
        loadState()
        guard AppliedTemperatureWeightStore.isUSALocationKey(key) else { return nil }
        if let line = cachedPopStatuses[key] { return line }
        return statusLine(for: key)
    }

    /// True only while the paused footnote should show.
    public func popCalibrationIsPaused(_ key: String) -> Bool {
        loadState()
        if let paused = cachedPopPaused[key] { return paused }
        guard let entry = popCal.entry(for: key) else { return false }
        return entry.phase == .paused && entry.trainWetHours >= PopCalibration.minWetHours
            && entry.trainPairs >= PopCalibration.minPairs
            && RainLearning.Switch.isCalibrationEnabled()
    }

    /// Fit, ramp at most once today, and update the held-out phase. Once the history is in memory this is
    /// synchronous on the actor, so two overlapping calls take one ramp step (the actor does not
    /// interleave a non-suspending call).
    public func refreshPopCalibration(_ key: String, timeZoneIdentifier: String? = nil) async {
        await loadHistory()
        calibrateRain(key, timeZoneIdentifier: timeZoneIdentifier)
    }

    private func calibrateRain(_ key: String, timeZoneIdentifier: String?) {
        if let timeZoneIdentifier { statusTimeZoneIdentifier[key] = timeZoneIdentifier }
        guard AppliedTemperatureWeightStore.isUSALocationKey(key) else { return }
        guard RainLearning.Switch.isCalibrationEnabled() else { return }
        let day = appliedLocalDay(for: key)
        if popCalReadOnly {
            cachedPopCalDay[key] = day
            popRefreshGeneration[key] = popPairGeneration[key] ?? 0
            return
        }
        let records = verified.collapsedForScoring(for: key, truth: truthTimeline(key))
        let tz = timeZone(forWeightKey: key)
        let assessed = PopCalibration.assess(records: records, timeZone: tz, now: now())
        let previous = popCal.entry(for: key)
        let wasOn = previous?.phase == .on
        let wasPaused = previous?.phase == .paused
        let phase = PopCalibration.nextPhase(wasOn: wasOn, wasPaused: wasPaused,
                                              days: assessed.gradedDays, gain: assessed.gain)
        var curve = previous?.curve ?? .identity
        if previous?.appliedOn != day, assessed.fitOK {
            curve = PopCalibration.step(from: curve, toward: assessed)
        }
        var entry = PopCalibration.Entry(
            loc: key, a: curve.a, b: curve.b, appliedOn: day, phase: phase,
            heldOutDays: assessed.gradedDays,
            heldOutRawBrier: assessed.windowPairs > 0 ? assessed.meanRaw : nil,
            heldOutCalBrier: assessed.windowPairs > 0 ? assessed.meanCal : nil,
            trainWetHours: assessed.trainWetHours, trainPairs: assessed.trainPairs,
            lead: curve.lead, lift: RainAmountAgreement.tallies(records, calibration: phase == .on ? curve : nil))
        if phase == .paused {
            entry.autoOffReason = "worse on recent days"
            entry.autoOffAt = previous?.phase == .paused ? (previous?.autoOffAt ?? day) : day
        }
        if previous?.phase != phase {
            let state: String
            let reason: String
            switch phase {
            case .on:
                state = "on"
                reason = "held-out gain"
            case .paused:
                state = "off"
                reason = "worse on recent days"
            case .collecting:
                state = "collecting"
                reason = assessed.gradedDays >= PopCalibration.heldOutMinDays
                    ? "no held-out gain" : "held-out days < 7"
            }
            popCal.log.append(PopCalibration.LogLine(
                loc: key, state: state, reason: reason, date: day, n: assessed.gradedDays,
                rawBrier: assessed.windowPairs > 0 ? assessed.meanRaw : nil,
                calBrier: assessed.windowPairs > 0 ? assessed.meanCal : nil))
        }
        popCal.upsert(entry)
        popCal.save(to: directory, readOnly: popCalReadOnly)
        cachedPopCalDay[key] = day
        popRefreshGeneration[key] = popPairGeneration[key] ?? 0
        cachedPopStatuses[key] = PopCalibration.statusLine(
            switchOn: true, trainingReady: assessed.trainingReady, phase: phase,
            days: assessed.gradedDays, rawBrier: assessed.meanRaw, calBrier: assessed.meanCal)
        cachedPopPaused[key] = phase == .paused && assessed.trainingReady
    }

    /// Install a pair without fitting, for tests. Stamps today so a second refresh does not step.
    func testingInstallPopCalibration(key: String, a: Double, b: Double, phase: PopCalibration.Phase,
                                      appliedOn: String? = nil) {
        loadState()
        let day = appliedOn ?? appliedLocalDay(for: key)
        let entry = PopCalibration.Entry(loc: key, a: a, b: b, appliedOn: day, phase: phase,
                                         heldOutDays: phase == .on ? PopCalibration.heldOutMinDays : 0,
                                         trainWetHours: PopCalibration.minWetHours,
                                         trainPairs: PopCalibration.minPairs)
        popCal.upsert(entry)
        popCal.save(to: directory, readOnly: false)
        cachedPopCalDay[key] = appliedLocalDay(for: key)
        popRefreshGeneration[key] = popPairGeneration[key] ?? 0
        cachedPopStatuses[key] = nil
        cachedPopPaused[key] = nil
    }

    func testingPendingRecords() async -> [ForecastRecord] {
        await loadHistory()
        return pending.allRecords()
    }

    /// Makes the read of the history wait for `hold`, so a test can see what is answered meanwhile.
    func testingHoldHistory(_ hold: @escaping @Sendable () async -> Void) { historyHold = hold }

    private func popWeights(_ key: String) -> [LeadBucket: [VerificationSource: Double]] {
        guard AppliedTemperatureWeightStore.isUSALocationKey(key) else { return [:] }
        guard !popWeightsReadOnly else { return [:] }
        let day = appliedLocalDay(for: key)
        if cachedPopApplied[key] == day, let cached = cachedPopWeights[key] { return cached }
        let records = verified.collapsedForScoring(for: key, truth: truthTimeline(key))
        let proposal = PopWeightLearner.proposal(records: records, now: now())
        let previous = appliedPop.locations[key]
        let limited = AdaptiveWeighting.rateLimitedWeights(
            proposal: proposal, previous: previous?.multipliers, sameLocalDay: previous?.localDay == day)
        let tz = statusTimeZoneIdentifier[key] ?? appliedPop.locations[key]?.timeZoneIdentifier
            ?? AppliedTemperatureWeightStore.coordinate(fromLocationKey: key).map {
                AppliedTemperatureWeightStore.inferredTimeZone(for: $0).identifier
            }
        let entry = AppliedPopWeightStore.Entry(localDay: day, timeZoneIdentifier: tz, multipliers: limited)
        if appliedPop.locations[key] != entry {
            appliedPop.locations[key] = entry
            appliedPop.save(to: directory, readOnly: popWeightsReadOnly)
        }
        cachedPopWeights[key] = limited
        cachedPopApplied[key] = day
        return limited
    }

    private func statusLine(for key: String) -> String {
        let entry = popCal.entry(for: key)
        let ready = (entry?.trainWetHours ?? 0) >= PopCalibration.minWetHours
            && (entry?.trainPairs ?? 0) >= PopCalibration.minPairs
        return PopCalibration.statusLine(
            switchOn: RainLearning.Switch.isCalibrationEnabled(), trainingReady: ready,
            phase: entry?.phase ?? .collecting, days: entry?.heldOutDays ?? 0,
            rawBrier: entry?.heldOutRawBrier ?? 0, calBrier: entry?.heldOutCalBrier ?? 0)
    }

    /// The city's verified pairs changed: whatever was worked out from them is worked out again.
    private func notePairs(_ key: String) {
        cachedScores[key] = nil
        cachedWeights[key] = nil
        truthTimelines[key] = nil
        heldOutPools[key] = nil
        notePopPairs(key)
    }

    private func notePopPairs(_ key: String) {
        popPairGeneration[key, default: 0] += 1
        invalidatePopCaches(key)
    }

    private func invalidatePopCaches(_ key: String) {
        cachedPopWeights[key] = nil
        cachedPopApplied[key] = nil
        cachedPopStatuses[key] = nil
        cachedPopPaused[key] = nil
        cachedPopCalDay[key] = nil
        popRefreshGeneration[key] = nil
    }

    /// Deletes both rain-learning files and zeroes their caches. `reset()` and a winning sync reset.
    private func clearPopLearning() {
        appliedPop = AppliedPopWeightStore()
        popWeightsReadOnly = false
        popCal = PopCalibrationFile()
        popCalReadOnly = false
        cachedPopWeights = [:]
        cachedPopApplied = [:]
        cachedPopStatuses = [:]
        cachedPopPaused = [:]
        cachedPopCalDay = [:]
        popPairGeneration = [:]
        popRefreshGeneration = [:]
        for name in [AppliedPopWeightStore.fileName, PopCalibrationFile.fileName] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: Wind learning (display only)

    /// The wind factors to show for `key`. Nil while the scale is collecting or paused, switched off, or the
    /// city's station doesn't pass the siting rule. From the small state, so it never waits for the history.
    public func windCorrectionIfLoaded(_ key: String) -> WindCorrection.Factors? {
        guard stateLoaded, WindCorrection.isEnabled(), AccuracyMeasurement.isEnabled() else { return nil }
        guard meta[key]?.sitingOK == true, let entry = windFile.entries[key], entry.phase == .on,
              !entry.factors.isIdentity else { return nil }
        return entry.factors
    }

    /// True when a wind refresh would do new work: not yet refreshed today, or new pairs since the last one.
    public func windCorrectionNeedsRefresh(_ key: String) -> Bool {
        guard historyLoaded, WindCorrection.isEnabled() else { return false }
        if cachedWindDay[key] != appliedLocalDay(for: key) { return true }
        return windRefreshGeneration[key] != (popPairGeneration[key] ?? 0)
    }

    /// Fits the wind factors from the checked pairs, grades them on held-out days, and moves the applied ones
    /// at most one step today. Once the history is in memory this doesn't suspend, so two overlapping calls
    /// take one step.
    public func refreshWindCorrection(_ key: String, timeZoneIdentifier: String? = nil) async {
        await loadHistory()
        if let timeZoneIdentifier { statusTimeZoneIdentifier[key] = timeZoneIdentifier }
        guard WindCorrection.isEnabled() else { return }
        let day = appliedLocalDay(for: key)
        cachedWindDay[key] = day
        windRefreshGeneration[key] = popPairGeneration[key] ?? 0
        let previous = windFile.entries[key]
        // A station that doesn't stand where the city does measures another place's wind.
        guard meta[key]?.sitingOK == true else {
            if previous != nil {
                windFile.entries[key] = nil
                windFile.save(to: directory)
            }
            return
        }
        let records = verified.collapsedForScoring(for: key, truth: truthTimeline(key))
        let assessed = WindCorrection.assess(records: records, timeZone: timeZone(forWeightKey: key), now: now())
        // A city with no checked wind at all gets no entry.
        guard previous != nil || assessed.trainHours > 0 else { return }
        let entry = WindCorrection.entry(key: key, previous: previous, assessed: assessed, day: day)
        guard entry != previous else { return }
        if previous?.phase != entry.phase {
            BiasCorrection.accuracyLog("wind scale \(key): \(WindCorrection.statusLine(switchOn: true, entry: entry))")
        }
        windFile.entries[key] = entry
        windFile.save(to: directory)
    }

    /// Read-only status line: collecting, on with its held-out error, or off and why.
    public func windCorrectionStatus(_ key: String) -> String {
        loadState()
        return WindCorrection.statusLine(switchOn: WindCorrection.isEnabled(), entry: windFile.entries[key])
    }

    /// The saved entry, for tests.
    func windCorrectionEntry(_ key: String) -> WindCorrection.Entry? {
        loadState()
        return windFile.entries[key]
    }

    /// Installs factors without fitting, for tests. Stamps today so a refresh doesn't step them.
    func testingInstallWindCorrection(key: String, factors: WindCorrection.Factors, phase: WindCorrection.Phase,
                                      sitingOK: Bool = true) {
        loadState()
        meta[key, default: Meta()].sitingOK = sitingOK
        windFile.entries[key] = WindCorrection.Entry(loc: key, factors: factors, appliedOn: appliedLocalDay(for: key),
                                                     phase: phase, heldOutDays: WindCorrection.heldOutMinDays,
                                                     heldOutRawMAE: nil, heldOutCorrectedMAE: nil, trainHours: 0)
        windFile.save(to: directory)
    }

    /// Deletes the wind file and zeroes its caches. `reset()` and a winning sync reset.
    private func clearWindLearning() {
        windFile = WindCorrectionFile()
        cachedWindDay = [:]
        windRefreshGeneration = [:]
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(WindCorrectionFile.fileName))
    }

    // MARK: Files

    private struct SavedHistory: Sendable {
        var pending: PendingHistory
        var verified: VerifiedHistory
        /// `verified.jsonl` without its old lines, when it's due a rewrite.
        var trimmed: Data?
    }

    /// Reads the saved forecasts off this actor. Tens of megabytes of JSON take seconds, and the first forecast after
    /// launch asks this actor for its weights and calibration meanwhile. Everyone who needs them shares one read.
    private func loadHistory() async {
        loadState()
        guard !historyLoaded else { return }
        let t = now()
        let cutoff = t.addingTimeInterval(-Self.retentionDays * 86400)
        let pendingCutoff = t.addingTimeInterval(-2 * 86400)
        let reading = historyReading ?? Task.detached(priority: .utility) { [directory, historyHold] in
            await historyHold?()
            var pending = PendingHistory.read(directory.appendingPathComponent("pending.jsonl"))
            for key in pending.keys {
                pending.filterCity(key) { $0.valid > pendingCutoff }
            }
            let saved = VerifiedHistory.loadOrBuild(
                jsonlURL: directory.appendingPathComponent("verified.jsonl"),
                shardDirectory: directory.appendingPathComponent("verified-shards", isDirectory: true),
                since: cutoff
            )
            return SavedHistory(pending: pending, verified: saved.history, trimmed: saved.trimmed)
        }
        historyReading = reading
        let saved = await reading.value
        // Another caller may have put it in place by now, or a reset thrown it away.
        guard !historyLoaded else { return }
        historyLoaded = true
        historyReading = nil
        historyCutoff = cutoff
        pending = saved.pending
        verified = saved.verified
        if let trimmed = saved.trimmed {
            let url = directory.appendingPathComponent("verified.jsonl")
            try? trimmed.write(to: url, options: .atomic)
            verified.updateManifestStamp(for: url, cutoff: cutoff)
        }
    }

    /// Once a day, lets go of pairs that have grown too old to use. The file is trimmed at the next launch.
    private func forgetOldHistory() {
        let cutoff = now().addingTimeInterval(-Self.retentionDays * 86400)
        guard cutoff.timeIntervalSince(historyCutoff) >= 86400 else { return }
        historyCutoff = cutoff
        verified.removeAll(validBefore: cutoff)
    }

    private func loadState() {
        guard !stateLoaded else { return }
        stateLoaded = true
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        appliedTemperature = AppliedTemperatureWeightStore.load(from: directory)
        let popWeights = AppliedPopWeightStore.load(from: directory)
        appliedPop = popWeights.store
        popWeightsReadOnly = popWeights.readOnly
        let popFile = PopCalibrationFile.load(from: directory)
        popCal = popFile.file
        popCalReadOnly = popFile.readOnly
        windFile = WindCorrectionFile.load(from: directory)
        if let data = try? Data(contentsOf: directory.appendingPathComponent("meta.json")),
           let m = try? Self.decoder.decode([String: Meta].self, from: data) { meta = m }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("sync-reset.json")) {
            if let r = try? Self.decoder.decode(AccuracyReset.self, from: data) {
                accuracyReset = r
            } else if let r = try? Self.decoder.decode([String: Date].self, from: data), let at = r["resetAt"] {
                accuracyReset = AccuracyReset(generation: 1, at: at) // build-31 file
            }
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }()

    private static func readAll<T: Decodable>(_ type: T.Type, from url: URL) -> [T] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? Self.decoder.decode(T.self, from: Data($0)) }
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
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func writeAll<T: Encodable>(_ items: [T], to name: String) {
        try? lines(items).write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    private func writePending() {
        var data = Data()
        pending.forEach { item in
            guard let d = try? Self.encoder.encode(item) else { return }
            data.append(d); data.append(UInt8(ascii: "\n"))
        }
        try? data.write(to: directory.appendingPathComponent("pending.jsonl"), options: .atomic)
    }

    private func writeVerified() {
        var data = Data()
        verified.forEachAll { item in
            guard let d = try? Self.encoder.encode(item) else { return }
            data.append(d); data.append(UInt8(ascii: "\n"))
        }
        try? data.write(to: directory.appendingPathComponent("verified.jsonl"), options: .atomic)
    }

    private func saveMeta() {
        if let d = try? Self.encoder.encode(meta) { try? d.write(to: directory.appendingPathComponent("meta.json"), options: .atomic) }
    }
}

/// The stores a reset clears outside the verifier, by id (`ForecastVerifier.onReset`).
final class AccuracyResetHooks: @unchecked Sendable {
    private let lock = NSLock()
    private var hooks: [String: @Sendable () async -> Void] = [:]

    func set(_ id: String, _ hook: @escaping @Sendable () async -> Void) {
        lock.lock()
        defer { lock.unlock() }
        hooks[id] = hook
    }

    /// In id order, so a reset does the same thing every time.
    func all() -> [@Sendable () async -> Void] {
        lock.lock()
        defer { lock.unlock() }
        return hooks.sorted { $0.key < $1.key }.map(\.value)
    }
}
