import Foundation

/// Winter totals: request C and the NWS grid overlay, fetched beside the forecast.
extension WeatherService {
    /// Request C. An 8 s cap lives inside this task. The forecast waits for it only with no copy to show, and then
    /// `WinterConstants.firstLookWait` at most: the report returns with the legacy total when C has not landed yet
    /// (A1). C does not take the Open-Meteo turn and does not probe a daily limit (A2).
    func startWinterC(_ url: URL) {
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
    func savedWinterC(_ url: URL, at time: Date) async -> Fetched? {
        if let held = winterCReady[url.absoluteString], time.timeIntervalSince(held.storedAt) <= WinterConstants.staleMax {
            return held
        }
        guard let entry = await cache.entry(url.absoluteString, maxAge: WinterConstants.staleMax) else { return nil }
        return Fetched(data: entry.data, storedAt: entry.storedAt,
                       isFallback: time.timeIntervalSince(entry.storedAt) > WinterConstants.cacheTTL)
    }

    static func winterGridKey(_ key: String) -> String { "winter-grid:" + key }

    /// The last ice and precipitation types from the NWS grid. A launch starts with the copy on disk.
    func savedWinterGrid(_ key: String, at time: Date) async -> WinterGridOverlay? {
        if let overlay = gridProvider.overlayIfFresh(key: key, now: time) { return overlay }
        guard let entry = await cache.entry(Self.winterGridKey(key), maxAge: WinterConstants.overlayMaxAge),
              let overlay = try? JSONDecoder().decode(WinterGridOverlay.self, from: entry.data),
              time.timeIntervalSince(overlay.fetchedAt) <= WinterConstants.overlayMaxAge else { return nil }
        return overlay
    }

    /// Refreshes the NWS grid (at most hourly) and saves what the display needs from it.
    func startWinterGrid(_ url: URL, key: String, timeZone: TimeZone) -> Task<Void, Never> {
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
    static func wait(for tasks: [Task<Void, Never>], atMost seconds: TimeInterval) async {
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
}
