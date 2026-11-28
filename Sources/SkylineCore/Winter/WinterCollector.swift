import Foundation

/// Stage 1 collector. Owns no forecast work. The forecast path calls `collect` from a detached task
/// and does not wait for it (A1, A5).
public actor WinterCollector {
    public nonisolated let store: WinterStore
    private let client: HTTPClient
    private let now: @Sendable () -> Date
    private let settings: WinterSettings
    private let scorecardInterval: TimeInterval
    private var gridAt: [String: Date] = [:]
    private var gridNegativeUntil: [String: Date] = [:]
    private var gridGood: [String: (at: Date, parsed: NWSGridParsed)] = [:]
    private var networks: [String: String] = [:]
    private var obsAt: [String: Date] = [:]

    public init(directory: URL, client: HTTPClient, now: @escaping @Sendable () -> Date = { Date() },
                settings: WinterSettings = WinterSettings(), caps: WinterCaps = .production,
                scorecardInterval: TimeInterval = WinterConstants.scorecardInterval) {
        self.store = WinterStore(directory: directory, now: now, caps: caps)
        self.client = client
        self.now = now
        self.settings = settings
        self.scorecardInterval = scorecardInterval
    }

    public func reset() async {
        gridAt = [:]; gridNegativeUntil = [:]; gridGood = [:]; networks = [:]; obsAt = [:]
        await store.reset()
    }

    public func collect(_ snapshot: WinterSnapshot, station: @escaping @Sendable (String) async -> WinterStationRef?) async {
        guard snapshot.measurementEnabled, settings.scorecardEnabled else { return }
        let gen = store.generation.current()
        guard await store.prepare(expectedGeneration: gen) else { return }
        guard store.generation.current() == gen else { return }
        let tz = TimeZone(identifier: snapshot.timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)!
        await store.beginBatch()
        for day in snapshot.days {
            let elapsed = WinterDates.hoursElapsed(issued: snapshot.issuedAt, day: day.day, timeZone: tz, factory: settings.factory)
            let row = WinterDailyRow(key: snapshot.key, day: day.day, lead: day.lead, issuedAt: snapshot.issuedAt,
                                     hoursElapsed: elapsed, qa: snapshot.qa, old7: day.old7, nbm: day.nbm,
                                     kuchera: day.kuchera, kucheraSfc: day.kucheraSfc, mix: day.mix, shown: day.shown,
                                     nws: nil, nwsQpfMm: nil, nwsIceMm: nil, validHours: day.validHours, applied: day.applied)
            await store.upsertDaily(row, expectedGeneration: gen)
        }
        if !snapshot.modelKinds.isEmpty {
            let hour = Int(snapshot.issuedAt.timeIntervalSince1970 / 3600)
            let row = WinterHourlyRow(key: snapshot.key, hour: hour, issuedAt: snapshot.issuedAt,
                                      model: snapshot.modelKinds, nws: String(repeating: "n", count: 48),
                                      qa: snapshot.qa)
            await store.upsertHourly(row, expectedGeneration: gen)
        }
        let nonZero = await store.hasNonZeroDaily(key: snapshot.key)
        if snapshot.gate || nonZero {
            await fillGrid(snapshot, timeZone: tz, generation: gen)
        }
        let today = WinterDates.dayString(now(), timeZone: tz, factory: settings.factory)
        let pending = await store.pendingObservationDays(key: snapshot.key, today: today, timeZone: tz,
                                                        now: now(), factory: settings.factory)
        if !pending.isEmpty, observationsDue(snapshot.key),
           let ref = await station(snapshot.key),
           let candidates = WinterObservations.stationIDCandidates(ref.id) {
            obsAt[snapshot.key] = now()
            await fillObservations(snapshot, days: pending, icao: ref.id, candidates: candidates,
                                   timeZone: tz, generation: gen)
        }
        await store.endBatch(expectedGeneration: gen)
        guard store.generation.current() == gen else { return }
        await rewriteScorecardIfDue(timeZone: tz, generation: gen)
    }

    private func observationsDue(_ key: String) -> Bool {
        guard let at = obsAt[key] else { return true }
        return now().timeIntervalSince(at) >= WinterConstants.observationInterval
    }

    private func fillGrid(_ snapshot: WinterSnapshot, timeZone: TimeZone, generation: Int) async {
        guard let url = snapshot.forecastGridData, url.host == "api.weather.gov" else { return }
        let key = snapshot.key
        let t = now()
        if let until = gridNegativeUntil[key], t < until { return }
        if let at = gridAt[key], t.timeIntervalSince(at) < WinterConstants.gridInterval, gridGood[key] != nil { return }
        gridAt[key] = t
        let result = await fetch(url)
        switch result {
        case .success(let data):
            guard let parsed = NWSGrid.parse(data, timeZone: timeZone, factory: settings.factory) else { return }
            gridGood[key] = (t, parsed)
            await applyGrid(parsed, snapshot: snapshot, generation: generation)
        case .failure(let error):
            if case HTTPError.status(404, _) = error {
                gridNegativeUntil[key] = t.addingTimeInterval(WinterConstants.gridNegativeTTL)
                return
            }
            if let good = gridGood[key], t.timeIntervalSince(good.at) <= WinterConstants.gridStaleMax {
                await applyGrid(good.parsed, snapshot: snapshot, generation: generation)
            }
        }
    }

    private func applyGrid(_ grid: NWSGridParsed, snapshot: WinterSnapshot, generation: Int) async {
        let snow = grid.snow.qualified()
        let ice = grid.ice.qualified()
        let qpf = grid.qpf.qualified()
        let rows = await store.dailyRows().filter { $0.key == snapshot.key }
        for row in rows {
            var copy = row
            copy.nws = snow[row.day]
            copy.nwsIceMm = ice[row.day]
            copy.nwsQpfMm = qpf[row.day]
            if copy.nws == nil && copy.nwsIceMm == nil && copy.nwsQpfMm == nil { continue }
            await store.upsertDaily(copy, expectedGeneration: generation)
        }
        // Only this issuance hour. Older rows keep the NWS string they were given, including all `n`.
        let hour = Int(snapshot.issuedAt.timeIntervalSince1970 / 3600)
        let nwsKind = nwsKindString(grid, issued: snapshot.issuedAt)
        await store.fillHourlyNWS(key: snapshot.key, hour: hour, nws: nwsKind, expectedGeneration: generation)
    }

    private func nwsKindString(_ grid: NWSGridParsed, issued: Date) -> String {
        let first = WinterTotals.nextHourEnding(issued)
        return String((0..<48).map { i in
            grid.kind(at: first.addingTimeInterval(Double(i) * 3600 - 1800)).character
        })
    }

    private func fillObservations(_ snapshot: WinterSnapshot, days: [String], icao: String, candidates: [String], timeZone: TimeZone, generation: Int) async {
        guard let network = await asosNetwork(candidates) else { return }
        for day in days {
            let when = WinterObservations.timing(day: day, timeZone: timeZone, now: now(), factory: settings.factory)
            if when == .tooSoon { continue }
            let parsed = await dailyRow(candidates: candidates, network: network, day: day)
            switch parsed {
            case .row(let snow, let precip):
                let final = snow != nil || when == .deadline
                let row = WinterObsDailyRow(key: snapshot.key, day: day, snowIn: snow, precipIn: precip,
                                            final: final, issuedAt: now())
                await store.upsertObsDaily(row, expectedGeneration: generation)
            case .empty, nil:
                // An empty or unparseable answer at the deadline is final and unscoreable (§3.1 C).
                guard when == .deadline else { continue }
                let row = WinterObsDailyRow(key: snapshot.key, day: day, snowIn: nil, precipIn: nil,
                                            final: true, issuedAt: now())
                await store.upsertObsDaily(row, expectedGeneration: generation)
            }
        }
        let metarURL = Endpoints.awcMetar(ids: [icao], hours: 36)
        if case .success(let data) = await fetch(metarURL) {
            let obs = WinterObservations.parseMetars(data)
            var hours: [String: String] = [:]
            for (end, kind) in WinterObservations.hourlyKinds(obs) {
                hours[String(Int(end.timeIntervalSince1970))] = String(kind.character)
            }
            if !hours.isEmpty {
                await store.mergeObsHourly(key: snapshot.key, issuedAt: now(), hours: hours, expectedGeneration: generation)
            }
        }
    }

    private func asosNetwork(_ candidates: [String]) async -> String? {
        for id in candidates {
            if let cached = networks[id] { return cached }
            guard let url = Endpoints.iemStation(id) else { continue }
            guard case .success(let data) = await fetch(url), let network = WinterObservations.asosNetwork(data) else { continue }
            networks[id] = network
            return network
        }
        return nil
    }

    /// Empty `data` tries the next id (FAI, then PAFA). A row, even with null snow, stops the search.
    private func dailyRow(candidates: [String], network: String, day: String) async -> IEMDailyFetch? {
        for id in candidates {
            guard let url = Endpoints.iemDaily(station: id, network: network, date: day) else { continue }
            guard case .success(let data) = await fetch(url), let parsed = WinterObservations.parseDaily(data) else { continue }
            if case .empty = parsed { continue }
            return parsed
        }
        return nil
    }

    private func rewriteScorecardIfDue(timeZone: TimeZone, generation: Int) async {
        let t = now()
        if let age = await store.scorecardAge(now: t), age < scorecardInterval { return }
        let samples = await samples()
        let ice = await iceSamples(timeZone: timeZone)
        let types = WinterScorer.typeHours(forecasts: await store.hourlyRows(), observations: await store.obsHourlyRows())
        let report = WinterScorer.report(samples: samples, ice: ice, types: types)
        let lineCount = report.text.split(whereSeparator: \.isNewline).count
        guard lineCount <= 80 else { return }
        let file = WinterScorecardFile(v: 1, at: t.timeIntervalSince1970, nQA: report.nQA,
                                       nUnscoreable: report.nUnscoreable,
                                       variant: "Kuchera-style SLR from the 850/700/500 hPa max (surface layer excluded)",
                                       lines: lineCount, pooled: report.pooled, perKey: report.perKey)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(file) else { return }
        await store.writeScorecard(json: data, text: report.text, at: t, expectedGeneration: generation)
    }

    private func samples() async -> [WinterScoreSample] {
        let obs = await store.obsDailyRows()
        let obsBy = Dictionary(uniqueKeysWithValues: obs.map { ($0.id, $0) })
        return await store.dailyRows().compactMap { row in
            guard let observed = obsBy["\(row.key)|\(row.day)"], observed.final else { return nil }
            var values: [String: Double] = [:]
            func put(_ name: String, _ cm: Double?) {
                if let cm { values[name] = cm / 2.54 }
            }
            put("old7", row.old7)
            put("kuchera", row.kuchera)
            put("kucheraSfc", row.kucheraSfc)
            put("nbm", row.nbm)
            put("mix", row.mix)
            put("shown", row.shown)
            put("nws", row.nws)
            return WinterScoreSample(lead: row.lead, key: row.key, day: row.day, obsIn: observed.snowIn,
                                     qa: row.qa, hoursElapsed: row.hoursElapsed, values: values)
        }
    }

    private func iceSamples(timeZone: TimeZone) async -> [WinterIceSample] {
        let hourly = await store.obsHourlyRows()
        let byKey = Dictionary(uniqueKeysWithValues: hourly.map { ($0.key, $0) })
        return await store.dailyRows().filter { !$0.qa }.map { row in
            let freezing = (byKey[row.key]?.hours ?? [:]).contains { unix, kind in
                guard kind == "z", let t = Double(unix) else { return false }
                let day = WinterDates.dayString(Date(timeIntervalSince1970: t), timeZone: timeZone, factory: settings.factory)
                return day == row.day
            }
            return WinterIceSample(nwsIceMm: row.nwsIceMm, observedFreezing: freezing)
        }
    }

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
}

struct WinterScorecardFile: Codable {
    var v: Int
    var at: TimeInterval
    var nQA: Int
    var nUnscoreable: Int
    var variant: String
    var lines: Int
    var pooled: [String: [String: Double]]
    var perKey: [String: [String: [String: Double]]]

    enum CodingKeys: String, CodingKey {
        case v, at, variant, lines, pooled, perKey
        case nQA = "n_qa"
        case nUnscoreable = "n_unscoreable"
    }
}
