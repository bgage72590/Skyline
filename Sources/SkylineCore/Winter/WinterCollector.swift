import Foundation

/// Stage 1 collector. Owns no forecast work. The forecast path calls `collect` from a detached task
/// and does not wait for it (A1, A5).
public actor WinterCollector {
    public nonisolated let store: WinterStore
    public nonisolated let gridProvider: WinterGridProvider
    private let client: HTTPClient
    private let now: @Sendable () -> Date
    private let settings: WinterSettings
    private let scorecardInterval: TimeInterval
    private let log: @Sendable (String) -> Void
    private var networks: [String: String] = [:]
    private var obsAt: [String: Date] = [:]

    public init(directory: URL, client: HTTPClient, now: @escaping @Sendable () -> Date = { Date() },
                settings: WinterSettings = WinterSettings(), caps: WinterCaps = .production,
                scorecardInterval: TimeInterval = WinterConstants.scorecardInterval,
                gridProvider: WinterGridProvider? = nil,
                log: @escaping @Sendable (String) -> Void = { BiasCorrection.accuracyLog($0) }) {
        self.store = WinterStore(directory: directory, now: now, caps: caps)
        self.client = client
        self.now = now
        self.settings = settings
        self.scorecardInterval = scorecardInterval
        self.log = log
        self.gridProvider = gridProvider ?? WinterGridProvider(client: client, now: now, settings: settings)
    }

    public func reset() async {
        await gridProvider.reset()
        networks = [:]; obsAt = [:]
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
        let today = WinterDates.dayString(now(), timeZone: tz, factory: settings.factory)
        let since = WinterDates.dayByAdding(-5, to: today, timeZone: tz, factory: settings.factory) ?? today
        let nonZero = await store.hasNonZeroDaily(key: snapshot.key, sinceDay: since)
        if snapshot.gate || nonZero {
            await fillGrid(snapshot, timeZone: tz, generation: gen)
        }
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
        guard let parsed = await gridProvider.ensure(url: url, key: snapshot.key, timeZone: timeZone) else { return }
        await applyGrid(parsed, snapshot: snapshot, generation: generation)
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
        return WinterDisplay.kindString(grid, firstHourEnding: first, count: 48)
    }

    /// What went wrong in one pass is logged in one line at its end (`failureLine`). The observed side of
    /// the scorecard once stayed empty for weeks with nothing to show why.
    private func fillObservations(_ snapshot: WinterSnapshot, days: [String], icao: String, candidates: [String], timeZone: TimeZone, generation: Int) async {
        var failures: [String] = []
        defer {
            if let line = Self.failureLine(station: icao, failures: failures) { log(line) }
        }
        guard let network = await asosNetwork(candidates, failures: &failures) else { return }
        for day in days {
            let when = WinterObservations.timing(day: day, timeZone: timeZone, now: now(), factory: settings.factory)
            if when == .tooSoon { continue }
            let parsed = await dailyRow(candidates: candidates, network: network, day: day, failures: &failures)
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
        switch await fetch(metarURL) {
        case .failure(let error):
            failures.append("METARs: \(Self.failureReason(error))")
        case .success(let data):
            // An empty body is a station with nothing to report. Anything else that is not a list is an error page.
            if !data.isEmpty, !((try? JSONSerialization.jsonObject(with: data)) is [Any]) {
                failures.append("METARs: answer not readable")
            }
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

    /// `failures` gets a note per id only when no id gave a network: an id IEM doesn't know (PHL is known,
    /// KPHL is a 404) is not a failure while another one answers.
    private func asosNetwork(_ candidates: [String], failures: inout [String]) async -> String? {
        var notes: [String] = []
        for id in candidates {
            if let cached = networks[id] { return cached }
            guard let url = Endpoints.iemStation(id) else { continue }
            switch await fetch(url) {
            case .failure(let error):
                notes.append("IEM station \(id): \(Self.failureReason(error))")
            case .success(let data):
                guard let network = WinterObservations.asosNetwork(data) else {
                    notes.append("IEM station \(id): no _ASOS network in the answer")
                    continue
                }
                networks[id] = network
                return network
            }
        }
        failures.append(contentsOf: notes.isEmpty ? ["IEM station: no usable id"] : notes)
        return nil
    }

    /// Empty `data` tries the next id (FAI, then PAFA). A row, even with null snow, stops the search.
    private func dailyRow(candidates: [String], network: String, day: String,
                          failures: inout [String]) async -> IEMDailyFetch? {
        for id in candidates {
            guard let url = Endpoints.iemDaily(station: id, network: network, date: day) else { continue }
            switch await fetch(url) {
            case .failure(let error):
                failures.append("IEM daily \(id) \(day): \(Self.failureReason(error))")
            case .success(let data):
                guard let parsed = WinterObservations.parseDaily(data) else {
                    failures.append("IEM daily \(id) \(day): answer not readable")
                    continue
                }
                if case .empty = parsed { continue }
                return parsed
            }
        }
        return nil
    }

    /// One log line for everything that failed while collecting a station's observations, or nil when
    /// nothing did. The first few failures are spelled out and the rest counted, so a pass over five days
    /// and two ids stays one short line.
    static func failureLine(station: String, failures: [String]) -> String? {
        guard !failures.isEmpty else { return nil }
        let shown = failures.prefix(3).joined(separator: "; ")
        let rest = failures.count > 3 ? "; and \(failures.count - 3) more" : ""
        return "winter observations \(station) incomplete: \(shown)\(rest)"
    }

    /// A few words for the log. No URL: the line already names the station.
    static func failureReason(_ error: Error) -> String {
        if let error = error as? HTTPError {
            switch error {
            case .status(let code, _), .throttled(let code, _, _): return "HTTP \(code)"
            case .invalidResponse: return "no usable answer in time"
            case .backingOff: return "host is backing off"
            case .dailyLimit, .disallowedHost: return "request refused"
            }
        }
        if let error = error as? URLError { return "network error \(error.code.rawValue)" }
        return "request failed"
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
