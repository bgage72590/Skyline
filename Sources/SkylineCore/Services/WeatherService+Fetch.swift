import Foundation

/// Fetch with cache, each host's back-off, the one-at-a-time Open-Meteo turn and the daily limit.
extension WeatherService {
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
    func prepareForceFetch(_ host: String) async throws {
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
    func withOpenMeteoTurn<T>(_ host: String, priority: FetchPriority = .background, key: String? = nil,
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
    func promote(_ key: String) {
        inFlightPriority[key] = .interactive
        for i in openMeteoWaiters.indices where openMeteoWaiters[i].key == key { openMeteoWaiters[i].priority = .interactive }
    }

    /// Test seam: how many GETs are queued for the Open-Meteo lock (ordering tests wait on this, not sleeps).
    func openMeteoQueueDepth() -> Int { openMeteoWaiters.count }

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
    func noteThrottled(_ host: String, retryAfter: TimeInterval?) {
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

    func loadDailyLimitMarkerIfNeeded(_ host: String) async {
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
    func mayProbeDailyLimit(host: String, force: Bool, allowNetwork: Bool?) -> Bool {
        let h = host.lowercased()
        guard let until = dailyLimitUntil[h], until > now() else { return true }
        if force { return false }
        if let probe = nextProbeAt[h], now() >= probe { return true }
        // Stagger after a successful clear uses allowNetwork with no active until (handled above).
        _ = allowNetwork
        return false
    }
}
