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
    private var transientRetryDelay: TimeInterval = 0.5
    func setTransientRetryDelay(_ seconds: TimeInterval) { transientRetryDelay = seconds }

    private let client: HTTPClient
    private let cache: ResponseCache
    private let now: @Sendable () -> Date
    /// When false (QA hook), never write the `om-daily-limit:<host>` ResponseCache marker.
    private let persistQuotaMarker: Bool
    private var inFlight: [String: Task<WeatherReport, Error>] = [:]
    /// Hosts that answered 429/503: no requests to them until this time (Retry-After, else 1 → 2 → 4 … min).
    private var backoffUntil: [String: Date] = [:]
    private var backoffStrikes: [String: Int] = [:]
    /// Bumped each time a host throttles us. A success only clears the back-off if no throttle was noted
    /// while it was in flight: NWS requests run concurrently, and a slower success must not cancel a 503
    /// that arrived meanwhile (QA batch 2).
    private var throttleEpoch: [String: Int] = [:]
    /// Free-tier daily limit resume time (separate from `backoffUntil`).
    private var dailyLimitUntil: [String: Date] = [:]
    private var nextProbeAt: [String: Date] = [:]
    private var dailyLimitJitter: [String: TimeInterval] = [:]
    private var dailyLimitLoaded: Set<String> = []
    /// The pause a forced refresh uses to wait out a short Retry-After. Production sleeps; tests that
    /// drive `now` jump their clock by the same interval so the suite doesn't wait on the wall clock.
    private var backoffSleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// One Open-Meteo forecast GET at a time, so a shared back-off ending doesn't stampede the host.
    private var openMeteoBusy = false
    /// No search for a refused model name before this: the last one found nothing Open-Meteo would answer.
    private var nextModelSearchAt = Date.distantPast
    /// Item 2: interactive turns (a city with nothing on screen yet, a forced Retry) go ahead of
    /// queued background refreshes; FIFO within each class. Still one GET at a time.
    private var openMeteoWaiters: [(priority: FetchPriority, key: String?, cont: CheckedContinuation<Void, Never>)] = []
    /// Follow-up M1: priority of each shared GET, so a new city joining a background one promotes it.
    private var inFlightPriority: [String: FetchPriority] = [:]
    /// Item 2: one network GET per URL; a second caller (add + sync apply + refresh) joins it.
    private var inFlightGets: [String: Task<Fetched, Error>] = [:]
    /// One in-flight OM A+B pair per forecast-A URL key (same coordinate under different city ids joins).
    private var inFlightPairGets: [String: Task<OpenMeteoPairResult, Error>] = [:]
    /// Forecast verification + adaptive weights (nil = fixed weights, nothing recorded; used by tests).
    public nonisolated let verifier: ForecastVerifier?
    /// Recent daily-forecast snapshots for "why the forecast changed" (nil = none kept; used by tests).
    public nonisolated let history: ForecastHistory?
    private let winterSettings: WinterSettings
    /// Last meteorological gate, not the QA override (A7).
    private var winterGateMemory: [String: Bool] = [:]
    private var winterCTasks: [String: Task<Void, Never>] = [:]
    private var winterCReady: [String: Fetched] = [:]
    private var winterCollectTask: Task<Void, Never>?
    private var winterDisplayTask: Task<Void, Never>?
    private let ownedGridProvider: WinterGridProvider
    /// Test seam. Forces the shown total to stay on the legacy blend even when request C is ready.
    var testForceWinterGateClosed = false
    /// Test seam. Lets a suite pretend the previous refresh already opened the gate, so C starts up front.
    var testAssumeLastWinterGate = false
    func setTestAssumeLastWinterGate(_ on: Bool) { testAssumeLastWinterGate = on }
    /// Launch-arg kill switch (`-SkylineSourceFallback NO` restores the 12 h stale blend). Default on.
    private let sourceFallbackEnabled: @Sendable () -> Bool
    /// The verify task started for a source-fallback report, so tests can wait without sleeping.
    private var sourceVerifyTask: Task<Void, Never>?
    /// The official station's readings for the display anchor. Never read by measurement.
    private let observationFeed: OfficialObservationFeed
    /// Each city's own anchor decay and horizon.
    private let anchorDecay: ObservationAnchorDecayStore
    /// Shadow log of the non-airport stations nearby. Nothing on screen reads it.
    private let nearbyStations: NearbyStationShadowLogger
    private var nearbyStationsTask: Task<Void, Never>?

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
                nearbyStations: NearbyStationShadowLogger = .shared) {
        self.observationFeed = observationFeed
        self.anchorDecay = anchorDecay
        self.nearbyStations = nearbyStations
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

    private var gridProvider: WinterGridProvider {
        verifier?.winter.gridProvider ?? ownedGridProvider
    }

    // MARK: Public API

    public func report(for location: WeatherLocation, forceRefresh: Bool = false,
                       priority: FetchPriority = .background,
                       allowNetwork: Bool? = nil,
                       role: RefreshPlanner.Role? = nil,
                       windowVisible: Bool = true,
                       isNotifyCity: Bool = false,
                       lightBackground: Bool? = nil) async throws -> WeatherReport {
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
            + (forceRefresh ? "!" : "") + netTag + roleTag + reuseTag + lightTag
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

    // MARK: Daily limit (Open-Meteo free tier)

    /// When requests to `host` may resume after a daily-limit 429 (nil = not limited).
    public func dailyLimit(for host: String) -> Date? {
        let h = host.lowercased()
        guard let until = dailyLimitUntil[h], until > now() else { return nil }
        return until
    }

    public func isDailyLimited(host: String) -> Bool { dailyLimit(for: host) != nil }

    /// Clears in-memory daily-limit state and deletes the ResponseCache marker.
    public func clearDailyLimit(host: String) async {
        let h = host.lowercased()
        dailyLimitUntil[h] = nil
        nextProbeAt[h] = nil
        dailyLimitJitter[h] = nil
        dailyLimitLoaded.insert(h)
        await cache.remove(OpenMeteoQuota.markerKey(host: h))
    }

    /// Records a daily-limit hit: sets `until` (00:00 UTC + jitter) and persists the marker when allowed.
    public func noteDailyLimit(host: String) async {
        let h = host.lowercased()
        await loadDailyLimitMarkerIfNeeded(h)
        let jitter = dailyLimitJitter[h] ?? OpenMeteoQuota.drawJitter()
        dailyLimitJitter[h] = jitter
        let t = now()
        let until = OpenMeteoQuota.until(after: t, jitter: jitter)
        dailyLimitUntil[h] = until
        nextProbeAt[h] = OpenMeteoQuota.nextProbeAt(lastProbeAt: t)
        SkylineLog.quotaDailyLimit(host: h, until: until)
        guard persistQuotaMarker else { return }
        let marker = OpenMeteoQuota.Marker(until: until, lastProbeAt: t, jitter: jitter)
        if let data = try? OpenMeteoQuota.encode(marker) {
            await cache.store(data, for: OpenMeteoQuota.markerKey(host: h))
        }
    }

    /// Test seam: seed daily-limit state without a network 429.
    func setDailyLimitForTesting(_ host: String, until: Date, lastProbeAt: Date? = nil, jitter: TimeInterval = 0) {
        let h = host.lowercased()
        dailyLimitUntil[h] = until
        dailyLimitJitter[h] = jitter
        nextProbeAt[h] = OpenMeteoQuota.nextProbeAt(lastProbeAt: lastProbeAt ?? now())
        dailyLimitLoaded.insert(h)
    }

    /// When the next probe GET is allowed for `host` (nil = not limited / unknown).
    func nextDailyLimitProbe(for host: String) -> Date? {
        let h = host.lowercased()
        guard dailyLimitUntil[h] != nil else { return nil }
        return nextProbeAt[h]
    }

    private func loadDailyLimitMarkerIfNeeded(_ host: String) async {
        let h = host.lowercased()
        guard !dailyLimitLoaded.contains(h) else { return }
        dailyLimitLoaded.insert(h)
        guard let entry = await cache.entry(OpenMeteoQuota.markerKey(host: h), maxAge: .infinity),
              let marker = OpenMeteoQuota.decode(entry.data),
              OpenMeteoQuota.isSane(marker, now: now()) else { return }
        dailyLimitUntil[h] = marker.until
        dailyLimitJitter[h] = marker.jitter
        nextProbeAt[h] = OpenMeteoQuota.nextProbeAt(lastProbeAt: marker.lastProbeAt)
    }

    /// True when a network probe is allowed despite an active daily limit.
    /// ⌘R / force never hits OM while limited (does not consume the probe). Only the retry-owner's
    /// non-forced load at `nextProbeAt` (or after `until`) may probe.
    private func mayProbeDailyLimit(host: String, force: Bool, allowNetwork: Bool?) -> Bool {
        let h = host.lowercased()
        guard let until = dailyLimitUntil[h], until > now() else { return true }
        if force { return false }
        if let probe = nextProbeAt[h], now() >= probe { return true }
        // Stagger after a successful clear uses allowNetwork with no active until (handled above).
        _ = allowNetwork
        return false
    }

    // MARK: Assembly

    private func buildReport(for location: WeatherLocation, forceRefresh force: Bool,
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
        let official = await officialObservations(key: key, timeZone: tz, cityElevationM: om.elevation,
                                                  allowNetwork: allowNetwork)
        let anchored = await anchorToOfficial(official, key: key, hourly: &hourly, daily: &daily,
                                              current: current, now: issuedNow, timeZone: tz)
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
        if let anchored { ObservationAnchor.applyHeadline(anchored, to: &current) }
        // Dew point never above the corrected headline temperature (B8). Only when corrected: PR 1 bytes unchanged.
        if corrected, let dp = current.dewPoint { current.dewPoint = min(dp, current.temperature) }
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
        // Shadow only, for a city on screen: what the non-airport stations nearby report. Nothing waits for it.
        if role != .background, allowNetwork != false, let stations = nws?.point.observationStations {
            let logger = nearbyStations, client = client, elevation = om.elevation, service = self
            let officialReadings = official?.observations
            nearbyStationsTask = Task.detached(priority: .utility) {
                await logger.recordIfDue(key: key, pin: coord, pinElevationM: elevation, stationsURL: stations,
                                         official: officialReadings, client: client) {
                    await service.backoff(for: NearbyStationShadow.host) != nil
                }
            }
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

    /// The city's truth station and its readings for today, for the display anchor. Nil when the anchor is
    /// switched off, or the city has no station yet. The readings are nil when none were ever fetched.
    ///
    /// A station that fails the siting rule is returned without readings and none are asked for. No request
    /// is made on a cache-only load, or while the station's host has asked for a pause.
    private func officialObservations(key: String, timeZone: TimeZone, cityElevationM: Double?,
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
    private func anchorToOfficial(_ official: (station: OfficialStation, observations: OfficialObservations?)?,
                                  key: String, hourly: inout [HourlyForecast], daily: inout [DailyForecast],
                                  current: CurrentConditions, now: Date, timeZone: TimeZone) async -> ObservationAnchor.Applied? {
        guard let official, let observations = official.observations else { return nil }
        guard case .success(let reading) = ObservationAnchor.usableReading(observations, station: official.station, now: now) else {
            // No fresh reading, or not this station's. Only the first leaves today's extremes usable.
            if official.station.sitingOK, observations.stationID.caseInsensitiveCompare(official.station.id) == .orderedSame {
                ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observations.readings, now: now, timeZone: timeZone)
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
        ObservationAnchor.applyObservedExtremes(daily: &daily, readings: observations.readings, now: now, timeZone: timeZone)
        return applied
    }

    /// Tests that need the nearby-station round to finish.
    func waitForNearbyStationsForTesting() async {
        await nearbyStationsTask?.value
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

    /// NWS (US) or MET Norway (elsewhere) when the forecast host is degraded and the OM pair is not live.
    /// Returns nil when neither source is live, so the caller can keep a < 12 h pair or throw.
    private func assembleLiveAlternate(location: WeatherLocation, coord: Coordinate, nws: NWSBundle?,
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
    private func buildNWSOnlyOrThrow(location: WeatherLocation, coord: Coordinate, nws: NWSBundle?,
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

    // MARK: Open-Meteo A+B pair (CR M1)

    /// Fetches (or reads) the A+B forecast pair as one unit inside a single Open-Meteo turn.
    /// Decision 2 L: when `lightBackground` and cached A age < blendMaxAge, only B is fetched.
    func fetchOpenMeteoPair(_ coord: Coordinate, models: [ForecastModel], ttl: TimeInterval,
                            force: Bool, maxStale: TimeInterval, priority: FetchPriority,
                            allowNetwork: Bool?, lightBackground: Bool = false) async throws -> OpenMeteoPairResult {
        let urlA = Endpoints.openMeteoForecastA(coord, models: models)
        let urlB = Endpoints.openMeteoForecastB(coord)
        let keyA = urlA.absoluteString
        let keyB = urlB.absoluteString
        let host = OpenMeteoQuota.forecastHost
        await loadDailyLimitMarkerIfNeeded(host)

        let bypassFreshness = allowNetwork == true
        if !force, !bypassFreshness, allowNetwork != false,
           let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: ttl) {
            return cached
        }

        // Cache-only: never hit the network.
        if allowNetwork == false {
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                let age = now().timeIntervalSince(cached.storedAt)
                if age >= ttl {
                    return asFallbackPair(cached,
                                               cause: isDailyLimited(host: host) ? .dailyLimit : .unreachable,
                                               markHalves: false)
                }
                return cached
            }
            if isDailyLimited(host: host) { throw HTTPError.dailyLimit(host: host) }
            throw HTTPError.invalidResponse
        }

        // Daily-limited: prefer stale pair; probe only when due / forced / allowNetwork.
        if isDailyLimited(host: host), !mayProbeDailyLimit(host: host, force: force, allowNetwork: allowNetwork) {
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: .dailyLimit)
            }
            throw HTTPError.dailyLimit(host: host)
        }

        // Short back-off: interactive / force waits it out (same as fetchEntry); otherwise stale or throw.
        var waits = force
        if !force, let until = backoffUntil[host], until > now() {
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: .busy)
            }
            guard priority == .interactive else { throw HTTPError.backingOff(host: host, until: until) }
            waits = true
        }
        if waits { try await prepareForceFetch(host) }

        let pairKey = "om-pair:" + keyA + (lightBackground ? "+L" : "")
        // Same coordinate already fetching: join (add + sync under another id).
        if !force, let shared = inFlightPairGets[pairKey] {
            joinedGets += 1
            if priority == .interactive { promote(pairKey) }
            return try await shared.value
        }

        func attempt() async throws -> OpenMeteoPairResult {
            do {
                return try await withOpenMeteoTurn(host, priority: force ? priority : (inFlightPriority[pairKey] ?? priority),
                                                   key: pairKey) {
                    try await self.loadOpenMeteoPairNetwork(urlA: urlA, urlB: urlB, keyA: keyA, keyB: keyB,
                                                            host: host, force: force, maxStale: maxStale,
                                                            freshTTL: ttl, allowNetwork: allowNetwork,
                                                            lightBackground: lightBackground)
                }
            } catch let error as HTTPError {
                guard waits, case .backingOff = error else { throw error }
                try await prepareForceFetch(host)
                return try await withOpenMeteoTurn(host, priority: priority, key: pairKey) {
                    try await self.loadOpenMeteoPairNetwork(urlA: urlA, urlB: urlB, keyA: keyA, keyB: keyB,
                                                            host: host, force: force, maxStale: maxStale,
                                                            freshTTL: ttl, allowNetwork: allowNetwork,
                                                            lightBackground: lightBackground)
                }
            }
        }

        if force { return try await attempt() }
        let task = Task { try await attempt() }
        inFlightPairGets[pairKey] = task
        inFlightPriority[pairKey] = priority
        defer { inFlightPairGets[pairKey] = nil; inFlightPriority[pairKey] = nil }
        return try await task.value
    }

    /// Network half of the pair fetch; caller holds the Open-Meteo turn.
    /// `freshTTL` is the lifetime the caller already used for its fresh-cache read.
    private func loadOpenMeteoPairNetwork(urlA: URL, urlB: URL, keyA: String, keyB: String,
                                          host: String, force: Bool, maxStale: TimeInterval,
                                          freshTTL: TimeInterval, allowNetwork: Bool?,
                                          lightBackground: Bool = false) async throws -> OpenMeteoPairResult {
        // Re-read after the turn is ours. A force fetch that finished while this call waited
        // has already stored a fresh pair; use the caller's own freshness rule and do not GET again.
        // Force itself always fetches. Back-off and the daily-limit table are unchanged below.
        if !force, allowNetwork != true, allowNetwork != false,
           let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: freshTTL) {
            return cached
        }
        if isDailyLimited(host: host), !mayProbeDailyLimit(host: host, force: force, allowNetwork: allowNetwork) {
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: .dailyLimit)
            }
            throw HTTPError.dailyLimit(host: host)
        }
        if let until = backoffUntil[host], until > now() {
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: .busy)
            }
            throw HTTPError.backingOff(host: host, until: until)
        }

        let wasLimited = isDailyLimited(host: host)

        // Decision 2 L: B-only while cached A is younger than blendMaxAge.
        if lightBackground,
           let cachedA = await cache.entry(keyA, maxAge: TTL.blendMaxAge),
           now().timeIntervalSince(cachedA.storedAt) < TTL.blendMaxAge,
           let decodedA = try? OpenMeteoResponse.decode(cachedA.data) {
            if let bOnly = try await loadBOnly(cachedA: cachedA, decodedA: decodedA, urlB: urlB, keyB: keyB,
                                               keyA: keyA, host: host, wasLimited: wasLimited, maxStale: maxStale) {
                return bOnly
            }
            // Content mismatch → fall through to full A+B.
        }

        // Decision 2 L (blendMaxAge path): fetch B before A so a later A 429 can show single-model B
        // without a second GET. Never call fetchSingleModelB after noteDailyLimit / noteThrottled.
        if lightBackground {
            return try await loadFullPairBFirst(urlA: urlA, urlB: urlB, keyA: keyA, keyB: keyB,
                                                host: host, wasLimited: wasLimited, maxStale: maxStale)
        }

        // Interactive / force: A then B (unchanged PR #20 order).
        return try await loadFullPairAThenB(urlA: urlA, urlB: urlB, keyA: keyA, keyB: keyB,
                                            host: host, wasLimited: wasLimited, maxStale: maxStale)
    }

    /// Background ≥ blendMaxAge: B first, then A. A quota failure → single-model B already in hand.
    private func loadFullPairBFirst(urlA: URL, urlB: URL, keyA: String, keyB: String,
                                    host: String, wasLimited: Bool,
                                    maxStale: TimeInterval) async throws -> OpenMeteoPairResult {
        let dataB: Data
        do {
            dataB = try await rawGet(urlB)
        } catch HTTPError.dailyLimit(let h) {
            await noteDailyLimit(host: h)
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: .dailyLimit)
            }
            throw HTTPError.dailyLimit(host: h)
        } catch {
            if case HTTPError.throttled(_, _, let retryAfter) = error {
                noteThrottled(host, retryAfter: retryAfter)
            }
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: FallbackCause(error))
            }
            throw error
        }

        let dataA: Data
        do {
            dataA = try await getForecastA(urlA)
        } catch HTTPError.dailyLimit(let h) {
            await noteDailyLimit(host: h)
            // Already have B — show single-model B; no further GET (never after a 429).
            return try await singleModelB(from: dataB, keyB: keyB)
        } catch {
            if case HTTPError.throttled(_, _, let retryAfter) = error {
                noteThrottled(host, retryAfter: retryAfter)
                return try await singleModelB(from: dataB, keyB: keyB)
            }
            // Non-quota A failure with B in hand → single-model B (Decision 2 L fallback).
            return try await singleModelB(from: dataB, keyB: keyB)
        }
        return try await finishPair(dataA: dataA, dataB: dataB, keyA: keyA, keyB: keyB,
                                    host: host, wasLimited: wasLimited, maxStale: maxStale)
    }

    /// Interactive A-then-B pair. Quota errors fall back to the cached pair only (no post-429 B GET).
    private func loadFullPairAThenB(urlA: URL, urlB: URL, keyA: String, keyB: String,
                                    host: String, wasLimited: Bool,
                                    maxStale: TimeInterval) async throws -> OpenMeteoPairResult {
        let dataA: Data
        do {
            dataA = try await getForecastA(urlA)
        } catch HTTPError.dailyLimit(let h) {
            await noteDailyLimit(host: h)
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: .dailyLimit)
            }
            throw HTTPError.dailyLimit(host: h)
        } catch {
            if case HTTPError.throttled(_, _, let retryAfter) = error {
                noteThrottled(host, retryAfter: retryAfter)
            }
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: FallbackCause(error))
            }
            throw error
        }

        let dataB: Data
        do {
            dataB = try await rawGet(urlB)
        } catch HTTPError.dailyLimit(let h) {
            await noteDailyLimit(host: h)
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: .dailyLimit)
            }
            throw HTTPError.dailyLimit(host: h)
        } catch {
            if case HTTPError.throttled(_, _, let retryAfter) = error {
                noteThrottled(host, retryAfter: retryAfter)
            }
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: FallbackCause(error))
            }
            throw error
        }
        return try await finishPair(dataA: dataA, dataB: dataB, keyA: keyA, keyB: keyB,
                                    host: host, wasLimited: wasLimited, maxStale: maxStale)
    }

    private func finishPair(dataA: Data, dataB: Data, keyA: String, keyB: String,
                            host: String, wasLimited: Bool,
                            maxStale: TimeInterval) async throws -> OpenMeteoPairResult {
        let stored = now()
        // M1: both halves must decode and agree (time axes / tz / offset) before either is cached;
        // a fetch straddling local midnight is a pair miss, never a skewed merge or accuracy sample.
        guard let decodedA = try? OpenMeteoResponse.decode(dataA),
              let decodedB = try? OpenMeteoResponse.decode(dataB),
              OpenMeteoResponse.pairConsistent(decodedA, storedAtA: stored, decodedB, storedAtB: stored) else {
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: .unreachable)
            }
            throw HTTPError.invalidResponse
        }
        await cache.store(dataA, for: keyA)
        await cache.store(dataB, for: keyB)
        if wasLimited { await clearDailyLimit(host: host) }
        backoffUntil[host] = nil
        backoffStrikes[host] = nil
        let halfA = Fetched(data: dataA, storedAt: stored, isFallback: false)
        let halfB = Fetched(data: dataB, storedAt: stored, isFallback: false)
        let merged = OpenMeteoResponse.mergePair(a: decodedA, b: decodedB)
        return OpenMeteoPairResult(response: merged, storedAt: stored, isFallback: false, cause: nil,
                                   halfA: halfA, halfB: halfB)
    }

    /// Decision 2 L: fetch B and merge with cached A. Returns nil on content mismatch (caller does A+B).
    /// On any B network error: return the cached pair as isFallback (no further GETs).
    /// Same acceptance rule as `readCachedPair` B-newer path: A age < blendMaxAge + pairContentConsistent.
    /// Writes only keyB — never writes, re-stamps, deletes or prunes keyA.
    private func loadBOnly(cachedA: ResponseCache.Entry, decodedA: OpenMeteoResponse,
                           urlB: URL, keyB: String, keyA: String, host: String, wasLimited: Bool,
                           maxStale: TimeInterval) async throws -> OpenMeteoPairResult? {
        do {
            let dataB = try await rawGet(urlB)
            let storedB = now()
            guard now().timeIntervalSince(cachedA.storedAt) < TTL.blendMaxAge,
                  let decodedB = try? OpenMeteoResponse.decode(dataB),
                  OpenMeteoResponse.pairContentConsistent(decodedA, decodedB) else {
                return nil
            }
            await cache.store(dataB, for: keyB)
            if wasLimited { await clearDailyLimit(host: host) }
            backoffUntil[host] = nil
            backoffStrikes[host] = nil
            let halfA = Fetched(data: cachedA.data, storedAt: cachedA.storedAt, isFallback: false)
            let halfB = Fetched(data: dataB, storedAt: storedB, isFallback: false)
            let merged = OpenMeteoResponse.mergePair(a: decodedA, b: decodedB)
            return OpenMeteoPairResult(response: merged, storedAt: storedB, isFallback: false, cause: nil,
                                       halfA: halfA, halfB: halfB, isBOnly: true)
        } catch HTTPError.dailyLimit(let h) {
            await noteDailyLimit(host: h)
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: .dailyLimit)
            }
            throw HTTPError.dailyLimit(host: h)
        } catch {
            if case HTTPError.throttled(_, _, let retryAfter) = error {
                noteThrottled(host, retryAfter: retryAfter)
            }
            if let cached = await readCachedPair(keyA: keyA, keyB: keyB, maxAge: maxStale) {
                return asFallbackPair(cached, cause: FallbackCause(error))
            }
            throw error
        }
    }

    /// Decision 2 L: build single-model B from bytes already fetched (never GETs; never clears backoff).
    private func singleModelB(from dataB: Data, keyB: String) async throws -> OpenMeteoPairResult {
        let stored = now()
        guard let decodedB = try? OpenMeteoResponse.decode(dataB) else { throw HTTPError.invalidResponse }
        await cache.store(dataB, for: keyB)
        let halfB = Fetched(data: dataB, storedAt: stored, isFallback: false)
        return OpenMeteoPairResult(response: decodedB, storedAt: stored, isFallback: false, cause: nil,
                                   halfA: halfB, halfB: halfB, isBOnly: true, isSingleModelB: true)
    }

    private func fallbackHalf(_ h: Fetched, _ cause: FallbackCause) -> Fetched {
        Fetched(data: h.data, storedAt: h.storedAt, isFallback: true, cause: cause)
    }

    /// Wrap a cached pair as fallback while preserving Form4b `isBOnly` / `isSingleModelB`.
    private func asFallbackPair(_ cached: OpenMeteoPairResult, cause: FallbackCause,
                                markHalves: Bool = true) -> OpenMeteoPairResult {
        OpenMeteoPairResult(response: cached.response, storedAt: cached.storedAt,
                            isFallback: true, cause: cause,
                            halfA: markHalves ? fallbackHalf(cached.halfA, cause) : cached.halfA,
                            halfB: markHalves ? fallbackHalf(cached.halfB, cause) : cached.halfB,
                            isBOnly: cached.isBOnly, isSingleModelB: cached.isSingleModelB)
    }

    /// Reads both halves from cache.
    /// Normal pair (|ΔstoredAt| ≤ pairStoredAtSlack): `pairConsistent`, storedAt = min(A,B), isBOnly = false.
    /// B-newer beyond slack: accepted only when A age < TTL.blendMaxAge and pairContentConsistent;
    /// returns storedAt = B, isBOnly = true, halfA.storedAt = A's real time.
    /// B older than A by > slack, A ≥ blendMaxAge, or content mismatch → nil.
    private func readCachedPair(keyA: String, keyB: String, maxAge: TimeInterval) async -> OpenMeteoPairResult? {
        guard let eA = await cache.entry(keyA, maxAge: maxAge),
              let eB = await cache.entry(keyB, maxAge: maxAge),
              let a = try? OpenMeteoResponse.decode(eA.data),
              let b = try? OpenMeteoResponse.decode(eB.data)
        else { return nil }

        let slack = OpenMeteoResponse.pairStoredAtSlack
        let bMinusA = eB.storedAt.timeIntervalSince(eA.storedAt)

        if abs(bMinusA) <= slack {
            guard OpenMeteoResponse.pairConsistent(a, storedAtA: eA.storedAt, b, storedAtB: eB.storedAt)
            else { return nil }
            let older = min(eA.storedAt, eB.storedAt)
            let halfA = Fetched(data: eA.data, storedAt: eA.storedAt, isFallback: false)
            let halfB = Fetched(data: eB.data, storedAt: eB.storedAt, isFallback: false)
            return OpenMeteoPairResult(response: OpenMeteoResponse.mergePair(a: a, b: b), storedAt: older,
                                       isFallback: false, cause: nil, halfA: halfA, halfB: halfB,
                                       isBOnly: false)
        }

        // B-newer beyond slack: Decision 2 L readback after a B-only refresh.
        if bMinusA > slack {
            guard now().timeIntervalSince(eA.storedAt) < TTL.blendMaxAge,
                  OpenMeteoResponse.pairContentConsistent(a, b) else { return nil }
            let halfA = Fetched(data: eA.data, storedAt: eA.storedAt, isFallback: false)
            let halfB = Fetched(data: eB.data, storedAt: eB.storedAt, isFallback: false)
            return OpenMeteoPairResult(response: OpenMeteoResponse.mergePair(a: a, b: b),
                                       storedAt: eB.storedAt, isFallback: false, cause: nil,
                                       halfA: halfA, halfB: halfB, isBOnly: true)
        }

        // B older than A by > slack → reject (unchanged).
        return nil
    }

    static let refusedModelsKey = "om-refused-models"

    /// Models left out because Open-Meteo refused them by name. On disk, so a relaunch doesn't search again.
    private func refusedModels() async -> Set<ForecastModel> {
        guard let saved = await cache.entry(Self.refusedModelsKey, maxAge: TTL.refusedModels) else { return [] }
        return Set(String(decoding: saved.data, as: UTF8.self).split(separator: ",").compactMap { ForecastModel(rawValue: String($0)) })
    }

    /// The multi-model half. One model name Open-Meteo no longer knows is a 400 for the whole request, which sent
    /// every US city to the backup source. So after a 400 it's asked again with fewer models until it answers, and
    /// the ones that had to go are left out for every city for a while. The caller holds the Open-Meteo turn, so
    /// these go one at a time. Any other error, a quota reply above all, ends the search.
    private func getForecastA(_ url: URL) async throws -> Data {
        let refused = await refusedModels()
        let models = Endpoints.models(in: url).filter { !refused.contains($0) }
        do {
            return try await rawGet(Endpoints.forecast(url, models: models))
        } catch HTTPError.status(400, let refusedURL) where now() >= nextModelSearchAt {
            for fewer in ForecastModel.smallerRequests(than: models) {
                do {
                    let data = try await rawGet(Endpoints.forecast(url, models: fewer))
                    let left = refused.union(models).subtracting(fewer).map(\.rawValue).sorted().joined(separator: ",")
                    SkylineLog.quotaRefusedModels(left)
                    await cache.store(Data(left.utf8), for: Self.refusedModelsKey)
                    return data
                } catch HTTPError.status(400, _) {
                    continue
                }
            }
            nextModelSearchAt = now().addingTimeInterval(TTL.modelSearchPause)
            throw HTTPError.status(400, refusedURL)
        }
    }

    /// Direct GET with one transient retry; no cache, no Open-Meteo turn (caller holds the turn).
    private func rawGet(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        do {
            return try await client.get(url, headers: headers)
        } catch let error where FallbackCause.retriesOnce(error) {
            try await Task.sleep(for: .seconds(transientRetryDelay))
            return try await client.get(url, headers: headers)
        }
    }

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
    private func fetchNWS(_ c: Coordinate, force: Bool) async -> NWSBundle? {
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
    private func fetchOutlooks(_ c: Coordinate) async -> [SevereOutlook] {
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
    private func fetchAlerts(_ c: Coordinate, force: Bool,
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

    // MARK: Fetch with cache

    /// How long a forced refresh (banner Retry, toolbar Refresh) may sleep. Longer than this, the
    /// store schedules a retry and leaves Refresh usable instead of pinning the spinner.
    static let forceWaitCap: TimeInterval = 30

    /// Fresh cache → network → stale cache no older than `maxStale` (offline fallback) → error.
    /// The result carries the data's real download time, so a cached copy is never passed off as new.
    func fetchEntry(_ url: URL, ttl: TimeInterval, force: Bool = false, headers: [String: String] = [:],
                    maxStale: TimeInterval = .infinity, priority: FetchPriority = .background,
                    allowNetwork: Bool? = nil, joinOpenMeteoQueue: Bool = true,
                    allowDailyLimitProbe: Bool = true, lane ownLane: String? = nil) async throws -> Fetched {
        let key = url.absoluteString
        let host = (url.host ?? "").lowercased()
        // What a "slow down" applies to: the host, unless this request keeps its own.
        let lane = ownLane ?? host
        let isQuotaHost = OpenMeteoQuota.exactHosts.contains(host)
        if isQuotaHost { await loadDailyLimitMarkerIfNeeded(host) }

        let bypassFreshness = allowNetwork == true
        if !force, !bypassFreshness, let hit = await cache.entry(key, maxAge: ttl), now().timeIntervalSince(hit.storedAt) < ttl {
            return Fetched(data: hit.data, storedAt: hit.storedAt, isFallback: false)
        }

        if allowNetwork == false {
            if let stale = await cache.entry(key, maxAge: maxStale) {
                let age = now().timeIntervalSince(stale.storedAt)
                if age < ttl {
                    return Fetched(data: stale.data, storedAt: stale.storedAt, isFallback: false)
                }
                return Fetched(data: stale.data, storedAt: stale.storedAt, isFallback: true,
                               cause: isDailyLimited(host: host) ? .dailyLimit : .unreachable)
            }
            if isQuotaHost, isDailyLimited(host: host) { throw HTTPError.dailyLimit(host: host) }
            throw HTTPError.invalidResponse
        }

        // Daily-limited quota host: prefer stale; only probe when due (AQ never probes).
        if isQuotaHost, isDailyLimited(host: host) {
            let canProbe = allowDailyLimitProbe && host == OpenMeteoQuota.forecastHost
                && mayProbeDailyLimit(host: host, force: force, allowNetwork: allowNetwork)
            if !canProbe {
                if let stale = await cache.entry(key, maxAge: maxStale) {
                    return Fetched(data: stale.data, storedAt: stale.storedAt, isFallback: true, cause: .dailyLimit)
                }
                throw HTTPError.dailyLimit(host: host)
            }
        }

        // Non-force traffic never sleeps through a back-off; the stale copy (or the error) is enough.
        // Item 2: a first fetch (nothing cached to show) waits out a short back-off like Retry does,
        // instead of failing at once with a banner and a retry minutes later.
        var waits = force
        if !force, let until = backoffUntil[lane], until > now() {
            if let stale = await cache.entry(key, maxAge: maxStale) {
                return Fetched(data: stale.data, storedAt: stale.storedAt, isFallback: true, cause: .busy)
            }
            guard priority == .interactive else { throw HTTPError.backingOff(host: lane, until: until) }
            waits = true
        }
        // A short window is waited out, then fetched once. A long one throws so the UI can schedule
        // "retrying at h:mm" without holding `loadingIDs` for the rest of Retry-After.
        if waits { try await prepareForceFetch(lane) }
        // Same URL already on the wire (not forced): share its answer, no second GET or queue slot.
        if !force, let shared = inFlightGets[key] {
            joinedGets += 1
            if priority == .interactive { promote(key) }
            return try await shared.value
        }

        func network() async throws -> Fetched {
            do {
                // Re-read after the wait and after queueing behind another city. A sibling 429 may
                // have pushed the deadline out; don't hit the network on a stale "clear" decision.
                if let until = backoffUntil[lane], until > now() {
                    throw HTTPError.backingOff(host: lane, until: until)
                }
                if isQuotaHost, isDailyLimited(host: host),
                   !allowDailyLimitProbe || host == OpenMeteoQuota.airQualityHost
                    || !mayProbeDailyLimit(host: host, force: force, allowNetwork: allowNetwork) {
                    throw HTTPError.dailyLimit(host: host)
                }
                let epoch = throttleEpoch[lane, default: 0]
                let wasLimited = isDailyLimited(host: host)
                let data: Data
                do {
                    data = try await client.get(url, headers: headers)
                } catch let error where FallbackCause.retriesOnce(error) {
                    // Root cause of the false "Offline" banner after Refresh (QA, build 88): a forced
                    // burst often meets one dropped request (-1005 on a keep-alive connection the server
                    // had closed, or a 502). That fell straight back to the saved copy and the banner
                    // called it "Offline". Try once more, still inside this host's turn.
                    try await Task.sleep(for: .seconds(transientRetryDelay))
                    data = try await client.get(url, headers: headers)
                }
                if throttleEpoch[lane, default: 0] == epoch {
                    backoffUntil[lane] = nil
                    backoffStrikes[lane] = nil
                }
                if wasLimited, isQuotaHost { await clearDailyLimit(host: host) }
                await cache.store(data, for: key)
                return Fetched(data: data, storedAt: now(), isFallback: false)
            } catch {
                if waits, case HTTPError.backingOff = error { throw error }
                if case HTTPError.dailyLimit(let h) = error {
                    await noteDailyLimit(host: h)
                    if let stale = await cache.entry(key, maxAge: maxStale) {
                        return Fetched(data: stale.data, storedAt: stale.storedAt, isFallback: true, cause: .dailyLimit)
                    }
                    throw error
                }
                if case HTTPError.throttled(_, _, let retryAfter) = error { noteThrottled(lane, retryAfter: retryAfter) }
                if let stale = await cache.entry(key, maxAge: maxStale) {
                    return Fetched(data: stale.data, storedAt: stale.storedAt, isFallback: true, cause: FallbackCause(error))
                }
                throw error
            }
        }

        // A forced fetch runs on its own (not joined), so it keeps its own priority rather than inheriting
        // whatever a background GET for the same key had registered (deferred #5 note).
        func turnPriority() -> FetchPriority { force ? priority : (inFlightPriority[key] ?? priority) }
        func attempt() async throws -> Fetched {
            if !joinOpenMeteoQueue { return try await network() }
            do {
                return try await withOpenMeteoTurn(host, priority: turnPriority(), key: key, network)
            } catch let error as HTTPError {
                // The city ahead of us in line was throttled. Wait only if the new window still fits.
                guard waits, case .backingOff = error else { throw error }
                try await prepareForceFetch(lane)
                return try await withOpenMeteoTurn(host, priority: turnPriority(), key: key, network)
            }
        }
        if force { return try await attempt() }
        let task = Task { try await attempt() }
        inFlightGets[key] = task
        inFlightPriority[key] = priority
        defer { inFlightGets[key] = nil; inFlightPriority[key] = nil }
        return try await task.value
    }

    /// Sleeps out a back-off only while the remaining time fits in `forceWaitCap` (total, across
    /// re-checks). Each sleep is followed by another read of `backoffUntil`.
    private func prepareForceFetch(_ host: String) async throws {
        var budget = Self.forceWaitCap
        while let until = backoffUntil[host], until > now() {
            let remaining = until.timeIntervalSince(now())
            if remaining > budget {
                throw HTTPError.backingOff(host: host, until: until)
            }
            try await waitOutBackoff(until)
            budget -= remaining
        }
    }

    /// Sleeps until `until` on the service clock.
    private func waitOutBackoff(_ until: Date) async throws {
        let delay = until.timeIntervalSince(now())
        guard delay > 0 else { return }
        try Task.checkCancellation()
        try await backoffSleep(delay)
    }

    /// Serializes `api.open-meteo.com` GETs. Other hosts run straight through.
    private func withOpenMeteoTurn<T>(_ host: String, priority: FetchPriority = .background, key: String? = nil,
                                      _ body: () async throws -> T) async throws -> T {
        let gate = host == RefreshBookkeeping.openMeteoHost || host == OpenMeteoQuota.forecastHost
        if gate { await acquireOpenMeteo(priority, key: key) }
        do {
            let value = try await body()
            if gate { releaseOpenMeteo() }
            return value
        } catch {
            if gate { releaseOpenMeteo() }
            throw error
        }
    }

    /// Follow-up M1: an interactive caller joined this shared GET; if it is still queued, move it up.
    private func promote(_ key: String) {
        inFlightPriority[key] = .interactive
        for i in openMeteoWaiters.indices where openMeteoWaiters[i].key == key { openMeteoWaiters[i].priority = .interactive }
    }

    /// Request C. An 8 s cap lives inside this task. The forecast waits for it only with no copy to show, and then
    /// `WinterConstants.firstLookWait` at most: the report returns with the legacy total when C has not landed yet
    /// (A1). C does not take the Open-Meteo turn and does not probe a daily limit (A2).
    private func startWinterC(_ url: URL) {
        let key = url.absoluteString
        if winterCTasks[key] != nil { return }
        winterCTasks[key] = Task { await self.runWinterC(url) }
    }

    private func runWinterC(_ url: URL) async {
        let key = url.absoluteString
        defer { winterCTasks[key] = nil }
        let fetched: Fetched? = await withTaskGroup(of: Fetched?.self) { group in
            group.addTask {
                try? await self.fetchEntry(url, ttl: WinterConstants.cacheTTL, force: false,
                                           maxStale: WinterConstants.staleMax, priority: .background,
                                           joinOpenMeteoQueue: false, allowDailyLimitProbe: false)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(WinterConstants.requestCTimeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? nil
        }
        if let fetched { winterCReady[key] = fetched }
    }

    /// The last request C that may still fill a total.
    private func savedWinterC(_ url: URL, at time: Date) async -> Fetched? {
        if let held = winterCReady[url.absoluteString], time.timeIntervalSince(held.storedAt) <= WinterConstants.staleMax {
            return held
        }
        guard let entry = await cache.entry(url.absoluteString, maxAge: WinterConstants.staleMax) else { return nil }
        return Fetched(data: entry.data, storedAt: entry.storedAt,
                       isFallback: time.timeIntervalSince(entry.storedAt) > WinterConstants.cacheTTL)
    }

    static func winterGridKey(_ key: String) -> String { "winter-grid:" + key }

    /// The last ice and precipitation types from the NWS grid. A launch starts with the copy on disk.
    private func savedWinterGrid(_ key: String, at time: Date) async -> WinterGridOverlay? {
        if let overlay = gridProvider.overlayIfFresh(key: key, now: time) { return overlay }
        guard let entry = await cache.entry(Self.winterGridKey(key), maxAge: WinterConstants.overlayMaxAge),
              let overlay = try? JSONDecoder().decode(WinterGridOverlay.self, from: entry.data),
              time.timeIntervalSince(overlay.fetchedAt) <= WinterConstants.overlayMaxAge else { return nil }
        return overlay
    }

    /// Refreshes the NWS grid (at most hourly) and saves what the display needs from it.
    private func startWinterGrid(_ url: URL, key: String, timeZone: TimeZone) -> Task<Void, Never> {
        let provider = gridProvider, cache = cache, now = now
        let before = provider.overlayIfFresh(key: key, now: now())
        let task = Task.detached(priority: .utility) {
            _ = await provider.ensure(url: url, key: key, timeZone: timeZone)
            guard let overlay = provider.overlayIfFresh(key: key, now: now()), overlay != before,
                  let data = try? JSONEncoder().encode(overlay) else { return }
            await cache.store(data, for: Self.winterGridKey(key))
        }
        winterDisplayTask = task
        return task
    }

    /// Waits for background work, but not past `seconds`. What isn't done by then goes on by itself.
    private static func wait(for tasks: [Task<Void, Never>], atMost seconds: TimeInterval) async {
        let (done, signal) = AsyncStream<Void>.makeStream()
        Task {
            for task in tasks { await task.value }
            signal.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            signal.finish()
        }
        for await _ in done {}
        timer.cancel()
    }

    /// Tests that need C or the collector to finish. The hung-C test must not call this.
    func waitForWinterBackgroundForTesting() async {
        for task in winterCTasks.values { await task.value }
        await winterCollectTask?.value
        await winterDisplayTask?.value
    }

    /// Test seam: how many GETs are queued for the Open-Meteo lock (ordering tests wait on this, not sleeps).
    func openMeteoQueueDepth() -> Int { openMeteoWaiters.count }
    /// Tests: how many callers joined an in-flight GET (deterministic instead of a sleep, CR #8 low).
    private(set) var joinedGets = 0
    func joinedGetCount() -> Int { joinedGets }

    private func acquireOpenMeteo(_ priority: FetchPriority, key: String? = nil) async {
        if !openMeteoBusy {
            openMeteoBusy = true
            return
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            openMeteoWaiters.append((priority, key, cont))
        }
    }

    private func releaseOpenMeteo() {
        if !openMeteoWaiters.isEmpty {
            let i = openMeteoWaiters.firstIndex { $0.priority == .interactive } ?? 0
            openMeteoWaiters.remove(at: i).cont.resume()
        } else {
            openMeteoBusy = false
        }
    }

    /// A host said "slow down": honour its Retry-After (5 s – 1 h), else back off 1, 2, 4 … 30 min.
    private func noteThrottled(_ host: String, retryAfter: TimeInterval?) {
        let strikes = backoffStrikes[host, default: 0]
        backoffStrikes[host] = strikes + 1
        throttleEpoch[host, default: 0] += 1
        let delay = retryAfter.map { min(max($0, 5), 3600) } ?? min(60 * pow(2, Double(min(strikes, 5))), 1800)
        let until = now().addingTimeInterval(delay)
        backoffUntil[host] = until
        SkylineLog.quotaThrottled(host: host, until: until)
    }

    /// When requests to `host` may resume (nil = not backing off). Lets the store time its retry.
    public func backoff(for host: String) -> Date? {
        guard let until = backoffUntil[host], until > now() else { return nil }
        return until
    }

    /// Replaces the pause a forced refresh uses to wait out a short Retry-After.
    func setBackoffSleep(_ sleep: @escaping @Sendable (TimeInterval) async throws -> Void) {
        backoffSleep = sleep
    }

    /// Test seam: move a host's back-off deadline, including extending it while a wait is in progress.
    func setBackoffForTesting(_ host: String, until: Date) {
        backoffUntil[host] = until
    }

    /// Drops download-cache entries older than `maxAge` (memory and disk). Called once at launch.
    public func pruneCache(olderThan maxAge: TimeInterval = 14 * 86400) async {
        await cache.prune(olderThan: maxAge)
    }

    func fetch(_ url: URL, ttl: TimeInterval, force: Bool = false, headers: [String: String] = [:],
               maxStale: TimeInterval = .infinity, allowNetwork: Bool? = nil) async throws -> Data {
        try await fetchEntry(url, ttl: ttl, force: force, headers: headers, maxStale: maxStale,
                             allowNetwork: allowNetwork).data
    }

    func optionalFetch(_ url: URL, ttl: TimeInterval, force: Bool, headers: [String: String] = [:],
                       maxStale: TimeInterval = .infinity, allowNetwork: Bool? = nil) async -> Data? {
        try? await fetch(url, ttl: ttl, force: force, headers: headers, maxStale: maxStale,
                         allowNetwork: allowNetwork)
    }

    func optionalFetchEntry(_ url: URL, ttl: TimeInterval, force: Bool, headers: [String: String] = [:],
                            maxStale: TimeInterval = .infinity, allowNetwork: Bool? = nil) async -> Fetched? {
        try? await fetchEntry(url, ttl: ttl, force: force, headers: headers, maxStale: maxStale,
                              allowNetwork: allowNetwork)
    }
}
