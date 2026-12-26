import Foundation

/// The Open-Meteo forecast pair: request A (the models) and request B, fetched and cached as one unit.
extension WeatherService {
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
}
