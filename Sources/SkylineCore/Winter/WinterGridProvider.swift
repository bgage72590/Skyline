import Foundation

/// NWS grid fetch shared by the scorecard and the display. The forecast path never awaits this actor itself: it reads
/// `overlayIfFresh`, starts `ensure` on a detached task, and with no overlay in hand gives that task
/// `WinterConstants.firstLookWait` at most.
public actor WinterGridProvider {
    private struct Flight {
        var id: UUID
        var task: Task<NWSGridParsed?, Never>
    }

    private let client: HTTPClient
    private let now: @Sendable () -> Date
    private let settings: WinterSettings
    private var epoch = 0
    private var gridAt: [String: Date] = [:]
    private var gridNegativeUntil: [String: Date] = [:]
    private var gridGood: [String: (at: Date, parsed: NWSGridParsed)] = [:]
    private var inFlight: [String: Flight] = [:]
    nonisolated let box = WinterOverlayBox()

    public init(client: HTTPClient, now: @escaping @Sendable () -> Date = { Date() },
                settings: WinterSettings = WinterSettings()) {
        self.client = client
        self.now = now
        self.settings = settings
    }

    /// Parsed grid, from the cache when the last fetch is still inside the hour. Nil on a negative cache
    /// or a failure with nothing fresh enough to reuse. Does not refresh the overlay's `fetchedAt` on reuse.
    public func ensure(url: URL, key: String, timeZone: TimeZone) async -> NWSGridParsed? {
        if let flight = inFlight[key] {
            return await flight.task.value
        }
        guard url.host == "api.weather.gov" else { return nil }
        let started = now()
        if let until = gridNegativeUntil[key], started < until {
            SkylineLog.winterGridNegative(keyHash: Self.digest(key))
            return nil
        }
        if let at = gridAt[key], started.timeIntervalSince(at) < WinterConstants.gridInterval, let good = gridGood[key] {
            return good.parsed
        }
        let token = UUID()
        let epoch = self.epoch
        gridAt[key] = started
        // Detached so this task does not inherit the actor and deadlock against `await task.value`.
        let task = Task.detached { () -> NWSGridParsed? in
            await self.load(url: url, key: key, timeZone: timeZone, started: started, epoch: epoch)
        }
        inFlight[key] = Flight(id: token, task: task)
        let result = await task.value
        if inFlight[key]?.id == token { inFlight[key] = nil }
        return result
    }

    public nonisolated func overlayIfFresh(key: String, now: Date) -> WinterGridOverlay? {
        guard let overlay = box.get(key) else { return nil }
        guard now.timeIntervalSince(overlay.fetchedAt) <= WinterConstants.overlayMaxAge else { return nil }
        return overlay
    }

    public func reset() {
        epoch += 1
        gridAt = [:]
        gridNegativeUntil = [:]
        gridGood = [:]
        for flight in inFlight.values { flight.task.cancel() }
        inFlight = [:]
        box.reset()
    }

    private func load(url: URL, key: String, timeZone: TimeZone, started: Date, epoch: Int) async -> NWSGridParsed? {
        SkylineLog.winterGridFetch(keyHash: Self.digest(key))
        let result = await fetch(url)
        guard epoch == self.epoch else { return nil }
        switch result {
        case .success(let data):
            guard let parsed = NWSGrid.parse(data, timeZone: timeZone, factory: settings.factory) else { return nil }
            gridGood[key] = (started, parsed)
            publish(parsed, key: key, at: started, timeZone: timeZone)
            return parsed
        case .failure(let error):
            if case HTTPError.status(404, _) = error {
                gridNegativeUntil[key] = started.addingTimeInterval(WinterConstants.gridNegativeTTL)
                return nil
            }
            if let good = gridGood[key], started.timeIntervalSince(good.at) <= WinterConstants.gridStaleMax {
                return good.parsed
            }
            return nil
        }
    }

    private func publish(_ grid: NWSGridParsed, key: String, at: Date, timeZone: TimeZone) {
        let today = WinterDates.dayString(at, timeZone: timeZone, factory: settings.factory)
        let ice = grid.displayIce(today: today)
        let first = WinterTotals.nextHourEnding(at)
        let overlay = WinterGridOverlay(key: key, fetchedAt: at, firstHourEnding: first,
                                        iceMmByDay: ice.millimetres,
                                        kinds: WinterDisplay.kindString(grid, firstHourEnding: first,
                                                                        count: WinterConstants.overlayKindHours),
                                        iceFromNowDay: ice.fromNowDay)
        box.set(overlay)
        SkylineLog.winterGridPublish(keyHash: Self.digest(key))
    }

    /// Same 15 s cap the collector used for this fetch. A timeout is an invalid response, not a 404.
    private func fetch(_ url: URL) async -> Result<Data, Error> {
        let client = self.client
        return await withTaskGroup(of: Result<Data, Error>?.self) { group in
            group.addTask {
                do { return .success(try await client.get(url, headers: [:])) }
                catch { return .failure(error) }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(WinterConstants.observationTimeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if let first { return first }
            return .failure(HTTPError.invalidResponse)
        }
    }

    static func digest(_ key: String) -> String {
        var hash: UInt32 = 2166136261
        for byte in key.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return String(hash, radix: 16)
    }
}
