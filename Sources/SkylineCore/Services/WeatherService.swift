import Foundation

/// Fetches, caches and blends weather for a location. Thread-safe (actor); de-duplicates
/// concurrent requests for the same location (e.g. menu bar + main window).
/// Item 2: who is waiting for an Open-Meteo turn. A city with nothing on screen yet and a forced
/// Retry are interactive; scheduled and background refreshes are not.
public enum FetchPriority: Sendable, Equatable { case interactive, background }

public actor WeatherService {
    /// Cache lifetimes. Forecast data only changes when models run, so ~10 min is plenty.
    public enum TTL {
        public static let forecast: TimeInterval = 10 * 60
        /// Fresh lifetime of request C. A copy younger than `WinterConstants.staleMax` may still fill a total.
        public static let winterRequestC: TimeInterval = WinterConstants.cacheTTL
        /// Background cities (not viewed / menu-bar / notify): longer OM + AQ cache. Single constant
        /// for AQ background TTL, background stale (+15 min), RefreshPlanner, tests and QA (Decision 2: 3 h).
        public static let background: TimeInterval = 10_800
        /// Decision 2 L: while cached multi-model A is younger than this, background refreshes send B only.
        public static let blendMaxAge: TimeInterval = 43_200
        /// Decision 2 N: while the window is hidden, notify cities reuse the OM pair up to this age.
        public static let notifyReuseHidden: TimeInterval = 1_800
        public static let nwsForecast: TimeInterval = 15 * 60
        public static let alerts: TimeInterval = 5 * 60
        public static let nwsPoint: TimeInterval = 7 * 24 * 3600
        public static let airQuality: TimeInterval = 30 * 60
        public static let geocoding: TimeInterval = 30 * 24 * 3600
        public static let radarIndex: TimeInterval = 2 * 60
        /// The forecast office's discussion list (new ones come out a few times a day).
        public static let afdList: TimeInterval = 30 * 60
        /// A text product never changes once issued.
        public static let product: TimeInterval = 7 * 86400
        /// A point NWS answered 404 for (outside its grids: Canadian border towns, offshore) isn't asked
        /// again for a day. Before, a failure wasn't cached, so it was re-requested on every refresh.
        public static let nwsMissing: TimeInterval = 24 * 3600 // a day: a one-off NWS hiccup heals soon (CR batch 6)
        /// How long a model Open-Meteo refused by name is left out, and how long the search for the name rests when
        /// it found none.
        public static let refusedModels: TimeInterval = 6 * 3600
        public static let modelSearchPause: TimeInterval = 3600
        /// SPC updates its outlooks a handful of times a day; one file serves every US city.
        public static let spcOutlook: TimeInterval = 30 * 60
        public static let hrrrRun: TimeInterval = 10 * 60
        /// Storm-attribute GeoJSON (~2 min poll while radar is visible).
        public static let stormAttr: TimeInterval = 2 * 60

        /// Inert QA override: `-SkylineQABackgroundTTLMinutes <N>`. Launch-arg only (never written to
        /// defaults). Invalid / ≤0 → `background`. Without the arg, byte-identical to `background`.
        public enum QABackgroundTTLMinutes {
            public static let argument = "-SkylineQABackgroundTTLMinutes"
            public static func minutes(arguments: [String] = ProcessInfo.processInfo.arguments) -> Int? {
                guard let i = arguments.lastIndex(of: argument), arguments.indices.contains(i + 1) else { return nil }
                let raw = arguments[i + 1].trimmingCharacters(in: .whitespaces)
                guard let n = Int(raw), n > 0 else { return nil }
                return n
            }
        }

        /// Effective background TTL used at runtime. Override is `N * 60` seconds when the QA arg is set.
        public static func effectiveBackground(arguments: [String] = ProcessInfo.processInfo.arguments) -> TimeInterval {
            if let n = QABackgroundTTLMinutes.minutes(arguments: arguments) {
                return TimeInterval(n) * 60
            }
            return background
        }
    }

    /// The oldest cached copy that may stand in when the network fails ("offline fallback").
    /// Older than this, the data is too old to show as weather and the request fails instead.
    public enum MaxStale {
        public static let forecast: TimeInterval = 12 * 3600
        public static let nwsForecast: TimeInterval = NWSPeriod.maxForecastAge
        /// Warnings carry their own end times and are dropped when they pass, so an old copy still beats none.
        public static let alerts: TimeInterval = 12 * 3600
        public static let airQuality: TimeInterval = 6 * 3600
    }

    /// A response plus when it was actually downloaded, and whether it is an offline fallback.
    struct Fetched: Sendable {
        var data: Data
        var storedAt: Date
        var isFallback: Bool
        /// Why the stale copy was used.
        var cause: FallbackCause? = nil
    }

    /// Merged Open-Meteo A+B pair (CR M1).
    struct OpenMeteoPairResult: Sendable {
        var response: OpenMeteoResponse
        /// Pair age / dataAsOf / forecastAsOf. For a B-only refresh this is B's storedAt (Decision 2).
        var storedAt: Date
        var isFallback: Bool
        var cause: FallbackCause?
        var halfA: Fetched
        var halfB: Fetched
        /// Decision 2 L: B refreshed while A was reused (no issuance / accuracy sample).
        var isBOnly: Bool = false
        /// Decision 2 L fallback: A refetch failed; display is single-model B only.
        var isSingleModelB: Bool = false
    }

    /// Pause before the one immediate re-try of a GET that died in flight (`FallbackCause.retriesOnce`).
    var transientRetryDelay: TimeInterval = 0.5
    func setTransientRetryDelay(_ seconds: TimeInterval) { transientRetryDelay = seconds }

    // The members below are internal, not private: the service is split over `WeatherService+….swift`
    // extensions, and those read them. Nothing outside the service's own files does.
    let client: HTTPClient
    let cache: ResponseCache
    let now: @Sendable () -> Date
    /// When false (QA hook), never write the `om-daily-limit:<host>` ResponseCache marker.
    let persistQuotaMarker: Bool
    var inFlight: [String: Task<WeatherReport, Error>] = [:]
    /// Hosts that answered 429/503: no requests to them until this time (Retry-After, else 1 → 2 → 4 … min).
    var backoffUntil: [String: Date] = [:]
    var backoffStrikes: [String: Int] = [:]
    /// Bumped each time a host throttles us. A success only clears the back-off if no throttle was noted
    /// while it was in flight: NWS requests run concurrently, and a slower success must not cancel a 503
    /// that arrived meanwhile (QA batch 2).
    var throttleEpoch: [String: Int] = [:]
    /// Free-tier daily limit resume time (separate from `backoffUntil`).
    var dailyLimitUntil: [String: Date] = [:]
    var nextProbeAt: [String: Date] = [:]
    var dailyLimitJitter: [String: TimeInterval] = [:]
    var dailyLimitLoaded: Set<String> = []
    /// The pause a forced refresh uses to wait out a short Retry-After. Production sleeps; tests that
    /// drive `now` jump their clock by the same interval so the suite doesn't wait on the wall clock.
    var backoffSleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// One Open-Meteo forecast GET at a time, so a shared back-off ending doesn't stampede the host.
    var openMeteoBusy = false
    /// No search for a refused model name before this: the last one found nothing Open-Meteo would answer.
    var nextModelSearchAt = Date.distantPast
    /// Item 2: interactive turns (a city with nothing on screen yet, a forced Retry) go ahead of
    /// queued background refreshes; FIFO within each class. Still one GET at a time.
    var openMeteoWaiters: [(priority: FetchPriority, key: String?, cont: CheckedContinuation<Void, Never>)] = []
    /// Follow-up M1: priority of each shared GET, so a new city joining a background one promotes it.
    var inFlightPriority: [String: FetchPriority] = [:]
    /// Item 2: one network GET per URL; a second caller (add + sync apply + refresh) joins it.
    var inFlightGets: [String: Task<Fetched, Error>] = [:]
    /// One in-flight OM A+B pair per forecast-A URL key (same coordinate under different city ids joins).
    var inFlightPairGets: [String: Task<OpenMeteoPairResult, Error>] = [:]
    /// Forecast verification + adaptive weights (nil = fixed weights, nothing recorded; used by tests).
    public nonisolated let verifier: ForecastVerifier?
    /// Recent daily-forecast snapshots for "why the forecast changed" (nil = none kept; used by tests).
    public nonisolated let history: ForecastHistory?
    let winterSettings: WinterSettings
    /// Last meteorological gate, not the QA override (A7).
    var winterGateMemory: [String: Bool] = [:]
    var winterCTasks: [String: Task<Void, Never>] = [:]
    var winterCReady: [String: Fetched] = [:]
    var winterCollectTask: Task<Void, Never>?
    var winterDisplayTask: Task<Void, Never>?
    let ownedGridProvider: WinterGridProvider
    /// Test seam. Forces the shown total to stay on the legacy blend even when request C is ready.
    var testForceWinterGateClosed = false
    /// Test seam. Lets a suite pretend the previous refresh already opened the gate, so C starts up front.
    var testAssumeLastWinterGate = false
    func setTestAssumeLastWinterGate(_ on: Bool) { testAssumeLastWinterGate = on }
    /// Launch-arg kill switch (`-SkylineSourceFallback NO` restores the 12 h stale blend). Default on.
    let sourceFallbackEnabled: @Sendable () -> Bool
    /// The verify task started for a source-fallback report, so tests can wait without sleeping.
    var sourceVerifyTask: Task<Void, Never>?
    /// The official station's readings for the display anchor. Never read by measurement.
    let observationFeed: OfficialObservationFeed
    /// Each city's own anchor decay and horizon.
    let anchorDecay: ObservationAnchorDecayStore
    /// Shadow log of the non-airport stations nearby. Nothing on screen reads it.
    let nearbyStations: NearbyStationShadowLogger
    var nearbyStationsTask: Task<Void, Never>?
    /// Clears the display-only stores above and the rain shadow log ("Reset Accuracy Data"). The verifier
    /// runs the same closure when it is reset, here or from another Mac (`ForecastVerifier.onReset`).
    let clearDisplayStores: @Sendable () async -> Void
    /// A report was built while the verifier's history was still loading (`waitForAccuracyHistory`).
    var builtBeforeHistory = false

    public init(client: HTTPClient = URLSessionHTTPClient(),
                cache: ResponseCache = ResponseCache(directory: ResponseCache.defaultDirectory()),
                verifier: ForecastVerifier? = nil,
                history: ForecastHistory? = nil,
                persistQuotaMarker: Bool = true,
                now: @escaping @Sendable () -> Date = { Date() },
                winterSettings: WinterSettings? = nil,
                sourceFallbackEnabled: @escaping @Sendable () -> Bool = { SourceFallbackSwitch.isEnabled() },
                observationFeed: OfficialObservationFeed = .shared,
                anchorDecay: ObservationAnchorDecayStore = .shared,
                nearbyStations: NearbyStationShadowLogger = .shared,
                shadowRain: ShadowRainLogger = .shared) {
        self.observationFeed = observationFeed
        self.anchorDecay = anchorDecay
        self.nearbyStations = nearbyStations
        let clear: @Sendable () async -> Void = {
            await observationFeed.reset()
            await anchorDecay.reset()
            await nearbyStations.reset()
            await shadowRain.reset()
        }
        self.clearDisplayStores = clear
        // One hook per set of stores: a second service on the same ones replaces it and adds nothing.
        let stores: [AnyObject] = [observationFeed, anchorDecay, nearbyStations, shadowRain]
        let hookID = "display-stores:" + stores.map { String(describing: ObjectIdentifier($0)) }.joined(separator: ",")
        verifier?.onReset(id: hookID, clear)
        self.client = client
        self.cache = cache
        self.verifier = verifier
        self.history = history
        self.persistQuotaMarker = persistQuotaMarker
        self.now = now
        self.sourceFallbackEnabled = sourceFallbackEnabled
        let settings = winterSettings ?? WinterSettings()
        self.winterSettings = settings
        self.ownedGridProvider = WinterGridProvider(client: client, now: now, settings: settings)
    }

    var gridProvider: WinterGridProvider {
        verifier?.winter.gridProvider ?? ownedGridProvider
    }

    // MARK: Public API

    /// - Parameter afterHistoryLoad: true for the one rebuild a host asks for when the accuracy history has
    ///   finished loading (`waitForAccuracyHistory`). It builds its own report and never joins a build that
    ///   started before the history was in, which could not know the city's station. Nothing else changes:
    ///   the forecast is answered from the download cache as usual.
    public func report(for location: WeatherLocation, forceRefresh: Bool = false,
                       priority: FetchPriority = .background,
                       allowNetwork: Bool? = nil,
                       role: RefreshPlanner.Role? = nil,
                       windowVisible: Bool = true,
                       isNotifyCity: Bool = false,
                       lightBackground: Bool? = nil,
                       afterHistoryLoad: Bool = false) async throws -> WeatherReport {
        // The coordinate is part of the key: My Location keeps its id while it moves, and a second fix
        // during a slow load must not get the old place's report (QA #13).
        let netTag: String = {
            switch allowNetwork {
            case .none: return ""
            case .some(true): return "+net"
            case .some(false): return "+cache"
            }
        }()
        let roleTag = role == .background ? "+bg" : ""
        let reuseTag = (!windowVisible && isNotifyCity) ? "+nr" : ""
        let lightTag: String = {
            switch lightBackground {
            case .some(true): return "+L"
            case .some(false): return "+AB"
            case .none: return ""
            }
        }()
        let key = location.id + "@\(location.coordinate.latitude),\(location.coordinate.longitude)"
            + (forceRefresh ? "!" : "") + netTag + roleTag + reuseTag + lightTag + (afterHistoryLoad ? "+H" : "")
        if let existing = inFlight[key] { return try await existing.value }
        let task = Task {
            try await self.buildReport(for: location, forceRefresh: forceRefresh, priority: priority,
                                       allowNetwork: allowNetwork, role: role,
                                       windowVisible: windowVisible, isNotifyCity: isNotifyCity,
                                       lightBackground: lightBackground)
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }

    /// Waits until the verifier's saved history is in memory.
    ///
    /// The first forecasts after a launch are built before that. They use the station and readings saved by
    /// the last run when there are any, and go without the display anchor when there are none (a first
    /// launch, a new city). A host calls this once after launch and, when it answers true, rebuilds the
    /// cities on screen (`report(for:afterHistoryLoad:)`), so they don't wait for the next scheduled refresh.
    /// - Returns: true when the history was still loading when asked, or a report has been built without it
    ///   since the last call. False with no verifier.
    public func waitForAccuracyHistory() async -> Bool {
        guard let verifier else { return false }
        let waited = await verifier.waitForHistory()
        // A small history can finish between a report's build and this call: that report still went without.
        let built = builtBeforeHistory
        builtBeforeHistory = false
        return waited || built
    }

    /// Settings › Reset Accuracy Data. Everything learned goes, in memory and on disk: the verifier's
    /// forecasts, pairs, weights, corrections, rain and wind learning (which also clears the display-only
    /// stores through its reset hook), and the saved outlooks behind "why the forecast changed".
    public func resetAccuracyData() async {
        if let verifier {
            await verifier.reset()
        } else {
            await clearDisplayStores()
        }
        await history?.reset()
    }

    /// The warnings alone, for the pass between full refreshes (`RefreshPlanner.AlertPoll`): one request to NWS
    /// with the warnings' own back-off, and a copy younger than `AlertPoll.recent` answers without one. The
    /// forecast, air quality and radar are not asked for. Nil where NWS issues no warnings.
    public func alerts(for location: WeatherLocation) async -> (alerts: [WeatherAlert], check: AlertCheck)? {
        guard location.isLikelyInNWSCoverage else { return nil }
        // The same point a full refresh asks about, so the two share one saved copy.
        let coord = location.isCurrentLocation ? location.coordinate.coarse : location.coordinate.rounded
        return await fetchAlerts(coord, force: false, ttl: RefreshPlanner.AlertPoll.recent)
    }

    public func search(_ query: String) async throws -> [PlaceSearchResult] {
        let (name, qualifier) = PlaceSearch.parse(query)
        guard name.count >= 2 else { return [] }
        let url = Endpoints.geocoding(name, count: qualifier == nil ? 8 : 20)
        var entry = try await fetchEntry(url, ttl: TTL.geocoding)
        var results = try OpenMeteoGeocodingResponse.decode(entry.data)
        // An empty answer isn't kept for 30 days: a geocoder hiccup (or a new place) would read as
        // "No places found" for a month.
        if results.isEmpty, now().timeIntervalSince(entry.storedAt) >= PlaceSearch.emptyResultTTL {
            entry = try await fetchEntry(url, ttl: TTL.geocoding, force: true)
            results = try OpenMeteoGeocodingResponse.decode(entry.data)
        }
        let ranked = PlaceSearch.ranked(results, qualifier: qualifier)
        return qualifier == nil ? ranked : Array(ranked.prefix(8))
    }

    /// Key messages from the NWS office's latest Area Forecast Discussion (T17). Two small requests,
    /// cached (list 30 min, product a week); nil when the office has none or NWS is unreachable.
    public func forecasterNotes(office: String) async -> ForecasterNotes? {
        let headers = ["Accept": "application/ld+json"]
        guard let listURL = Endpoints.nwsAFDList(office: office),
              let list = await optionalFetch(listURL, ttl: TTL.afdList, force: false, headers: headers, maxStale: 12 * 3600),
              let id = try? AFDParser.latestID(list), let productURL = Endpoints.nwsProduct(id: id),
              let product = await optionalFetch(productURL, ttl: TTL.product, force: false, headers: headers)
        else { return nil }
        return try? AFDParser.notes(product, office: office.uppercased())
    }

    /// - Parameter future: append HRRR future-radar frames after the newest scan (NEXRAD only, T12). If the
    ///   HRRR run time can't be fetched, the observed loop is returned on its own.
    /// `site` (NEXRAD only): a single WSR-88D site id ("OKX"); nil for the national composite. A site
    /// with no recent scans returns no frames, and the caller falls back to the composite.
    public func radarFrames(_ provider: RadarProvider, range: RadarRange = .oneHour, future: Bool = false,
                            site: String? = nil, forceRefresh: Bool = false) async throws -> [RadarFrame] {
        switch provider {
        case .rainViewer:
            let data = try await fetch(Endpoints.rainViewerMaps, ttl: TTL.radarIndex, force: forceRefresh)
            return try RainViewerParser.decode(data)
        case .nexrad:
            let latest: Date
            var past: [RadarFrame]
            if let site {
                // Window on a 5-minute grid so the cached scan list's URL is stable between scans.
                let end = Date(timeIntervalSince1970: ((now().timeIntervalSince1970 / 300).rounded(.down) + 1) * 300)
                let start = end.addingTimeInterval(-Double(range.totalMinutes * 60 + 900))
                let data = try await fetch(IEMRidge.scanListURL(site: site, start: start, end: end), ttl: TTL.radarIndex, force: forceRefresh)
                let scans = try IEMRidge.decodeScans(data)
                // Stale site (down for maintenance): nothing in the last 30 min means no loop.
                guard let last = scans.last, now().timeIntervalSince(last) < 30 * 60 else { return [] }
                latest = last
                past = await smoothSiteFrames(site: site, scans: scans, range: range, force: forceRefresh)
            } else {
                let data = try await fetch(Endpoints.iemLatest, ttl: TTL.radarIndex, force: forceRefresh)
                latest = try IEMNexrad.latestValidTime(data) ?? now()
                past = IEMNexrad.frames(latest: latest, range: range)
            }
            // False-green fix: mask raw reflectivity with MRMS QC'd echoes. Best effort: no mask, no change.
            if let qc = await optionalFetch(Endpoints.iemLCRefLatest, ttl: TTL.radarIndex, force: forceRefresh, maxStale: 15 * 60),
               let maskLatest = try? RadarQC.latestValid(qc) {
                past = RadarQC.masked(past, latestMask: maskLatest)
            }
            guard future,
                  let run = await optionalFetch(Endpoints.iemHRRRLatest, ttl: TTL.hrrrRun, force: false, maxStale: 6 * 3600),
                  let initTime = try? IEMHRRR.initTime(run) else { return past }
            return past + IEMHRRR.frames(initTime: initTime, after: latest)
        }
    }

    /// True once IEM has archived `time`'s scan raster for `site` (its world file parses). A miss isn't
    /// cached, so callers can poll it.
    public func rasterArchived(site: String, time: Date) async -> Bool {
        guard let url = URL(string: IEMRidge.rasterBase(site: site, time: time) + ".wld") else { return false }
        return await optionalFetch(url, ttl: 24 * 3600, force: false).flatMap { String(data: $0, encoding: .ascii) }
            .flatMap(RidgeRaster.parseWorldFile) != nil
    }

    /// CR #7 (final): the newest scan's raster often trails the scan list by a minute or two. That scan is
    /// shown at once from IEM's tile (blocky) and RadarPlayback swaps it to smooth as soon as the raster is
    /// archived (`IEMRidge.isPendingSmooth`). Every older frame is smooth, so only the newest can differ.
    /// If the previous scan isn't archived either (archive down), the whole loop uses IEM's tiles.
    func smoothSiteFrames(site: String, scans: [Date], range: RadarRange, force: Bool) async -> [RadarFrame] {
        guard let last = scans.last else { return [] }
        if await rasterArchived(site: site, time: last) { return IEMRidge.frames(site: site, scans: scans, range: range) }
        let frames = IEMRidge.frames(site: site, scans: scans, range: range)
        if frames.count > 1, await rasterArchived(site: site, time: frames[frames.count - 2].time) {
            return IEMRidge.newestBlocky(frames, site: site)
        }
        return IEMRidge.frames(site: site, scans: scans, range: range, smooth: false)
    }

    /// Latest NEXRAD storm attributes near `location` (strong moving cells only). Cheap GeoJSON; nil on failure.
    public func stormCells(near location: Coordinate, forceRefresh: Bool = false) async -> [StormCell] {
        guard let data = await optionalFetch(Endpoints.iemNexradAttr, ttl: TTL.stormAttr, force: forceRefresh,
                                             maxStale: 10 * 60),
              let all = try? StormMotion.parse(data) else { return [] }
        return StormMotion.relevant(all, near: location)
    }

    /// Shadow only, for a city on screen: what the non-airport stations nearby report. Nothing waits for it.
    /// Here and not with the report assembly, so the nearby-station types are named in this one file.
    func startNearbyStationRound(key: String, pin: Coordinate, pinElevationM: Double?, stationsURL: URL,
                                 official: OfficialObservations?) {
        let logger = nearbyStations, client = client, service = self
        nearbyStationsTask = Task.detached(priority: .utility) {
            await logger.recordIfDue(key: key, pin: pin, pinElevationM: pinElevationM, stationsURL: stationsURL,
                                     official: official, client: client) {
                await service.backoff(for: NearbyStationShadow.host) != nil
            }
        }
    }

    /// Tests that need the nearby-station round to finish.
    func waitForNearbyStationsForTesting() async {
        await nearbyStationsTask?.value
    }

    /// Tests: how many callers joined an in-flight GET (deterministic instead of a sleep, CR #8 low).
    var joinedGets = 0
    func joinedGetCount() -> Int { joinedGets }

    /// Drops download-cache entries older than `maxAge` (memory and disk). Called once at launch.
    public func pruneCache(olderThan maxAge: TimeInterval = 14 * 86400) async {
        await cache.prune(olderThan: maxAge)
    }
}
