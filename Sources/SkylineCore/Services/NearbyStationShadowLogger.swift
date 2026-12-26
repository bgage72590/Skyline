import Foundation

/// Shadow log of the non-airport stations near a city (station review, Part 2, phase 1).
///
/// Skyline scores against one airport per city and shows nothing measured anywhere else. Before any nearby
/// station is shown, this writes down what they report, beside what the official station said at the same
/// time: which networks turn up, how late they are, how often three of them agree, and how far their median
/// sits from the airport by time of day.
///
/// Written down and nothing else. No forecast, headline, weight, correction or score reads it, so it can be
/// wrong, missing or switched off without anything on screen changing.
public enum NearbyStationShadow {
    public static let defaultsKey = "SkylineShadowNearbyStations"

    /// `-SkylineShadowNearbyStations NO` records nothing and downloads nothing. So does switching accuracy
    /// measurement off.
    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        AccuracyMeasurement.isEnabled(defaults: defaults) && DefaultsFlag.value(defaults, defaultsKey, default: true)
    }

    /// One round of requests per place in this long.
    public static let interval: TimeInterval = 45 * 60
    /// A place's station list is read again after this long. Stations come and go slowly.
    public static let stationListMaxAge: TimeInterval = 24 * 3600
    /// Records older than this are dropped: the 45 days the verification log keeps.
    public static let retention: TimeInterval = 45 * 86400
    /// A file past this size is cut back to its newer half. About 1,500 rounds of six stations.
    public static let maxFileBytes = 1 << 20
    /// The throttles remember this many places at most.
    static let maxPlaces = 256
    /// How far back a station's own reports are kept for the step and stuck checks.
    static let historySpan: TimeInterval = 4 * 3600
    /// The only host asked. Already one of `KnownHosts`.
    static let host = "api.weather.gov"

    public static let file = "nearby-stations.jsonl"

    /// `…/verification/shadow`, beside the rain shadow records.
    public static func defaultDirectory() -> URL { ShadowRain.defaultDirectory() }

    /// `/stations/{id}/observations/latest`. Nil for an identifier that isn't plain letters and digits.
    public static func latestURL(stationID: String) -> URL? {
        guard NearbyStationQC.isStationID(stationID) else { return nil }
        return URL(string: "https://\(host)/stations/\(stationID.uppercased())/observations/latest")
    }
}

/// One round: what each nearby station reported, what the official station said, and whether they agree.
public struct NearbyStationShadowRecord: Codable, Equatable, Sendable {
    /// One station in the round.
    public struct Station: Codable, Equatable, Sendable {
        public var stationID: String
        public var provider: String
        public var subProvider: String
        public var distanceKm: Double
        /// Station minus pin, to the metre. Nil when the pin's elevation was unknown.
        public var elevationDiffM: Double?
        /// To a tenth. Nil when there was no report, or it had no temperature.
        public var tempC: Double?
        public var qualityControl: String?
        /// Whole seconds between the report and the round. Nil when there was no report.
        public var ageSec: Int?
        public var qcStatus: NearbyStationQCStatus
        public var rejectionReason: NearbyStationRejection?

        enum CodingKeys: String, CodingKey {
            case stationID = "st", provider = "pv", subProvider = "sp", distanceKm = "km", elevationDiffM = "dz"
            case tempC = "c", qualityControl = "qc", ageSec = "age", qcStatus = "s", rejectionReason = "r"
        }
    }

    /// The place, by the key its forecasts are verified under (`VerificationKey`).
    public var key: String
    public var at: Date
    public var officialStationID: String?
    /// The official reading the stations were compared with, to a tenth. Nil when it had none young enough.
    public var officialTempC: Double?
    public var officialAgeSec: Int?
    public var stations: [Station]
    /// The buddy-checked median, held within 3 °C of the official reading. Nil with fewer than 3 survivors.
    public var consensusC: Double?
    /// The same median before it was held there.
    public var medianC: Double?
    public var survivors: Int

    enum CodingKeys: String, CodingKey {
        case key = "k", at = "t", officialStationID = "os", officialTempC = "oc", officialAgeSec = "oa"
        case stations = "s", consensusC = "m", medianC = "mr", survivors = "n"
    }

    /// - Parameter coarse: true rounds each distance to the kilometre. For a pin that may be where the Mac
    ///   is: tenths of a kilometre to several stations would place it.
    public init(key: String, at: Date, officialStationID: String?, outcome: NearbyStationQC.Outcome, coarse: Bool) {
        func tenth(_ value: Double?) -> Double? { value.map { ($0 * 10).rounded() / 10 } }
        self.key = key
        self.at = at
        self.officialStationID = officialStationID
        officialTempC = tenth(outcome.officialTemperatureC)
        officialAgeSec = outcome.officialAgeSec.map { Int($0.rounded()) }
        stations = outcome.verdicts.map { verdict in
            Station(stationID: verdict.candidate.stationID, provider: verdict.candidate.provider,
                    subProvider: verdict.candidate.subProvider,
                    distanceKm: coarse ? verdict.candidate.distanceKm.rounded() : tenth(verdict.candidate.distanceKm) ?? 0,
                    elevationDiffM: verdict.candidate.elevationDiffM.map { $0.rounded() },
                    tempC: tenth(verdict.reading?.temperatureC), qualityControl: verdict.reading?.qualityControl,
                    ageSec: verdict.ageSec.map { Int($0.rounded()) }, qcStatus: verdict.status,
                    rejectionReason: verdict.rejection)
        }
        consensusC = tenth(outcome.consensus?.temperatureC)
        medianC = tenth(outcome.consensus?.medianC)
        survivors = outcome.consensus?.survivors ?? outcome.verdicts.filter { $0.status != .rejected }.count
    }
}

/// Writes the nearby-station shadow records, and makes the requests they need.
///
/// Bounded on every side. One round per place every 45 minutes: at most six requests for a latest report,
/// plus the station list once a day. One file of at most 1 MB with nothing older than 45 days, and throttles
/// that remember 256 places. A request that fails, an answer with no temperature and a file that can't be
/// written all end the same way: a line that says so or no line, and nothing else happens.
public actor NearbyStationShadowLogger {
    /// The app's. It keeps nothing and downloads nothing in a unit test (`RRFSBackfill.automaticallyFetch`).
    public static let shared = NearbyStationShadowLogger(
        directory: RRFSBackfill.automaticallyFetch ? NearbyStationShadow.defaultDirectory() : nil)

    private let directory: URL?
    private let now: @Sendable () -> Date
    private let isEnabled: @Sendable () -> Bool
    private let fetches: @Sendable () -> Bool
    private let maxFileBytes: Int

    /// When each place's round was last started.
    private var attempts: [String: Date] = [:]
    private var inFlight: Set<String> = []
    /// Each place's stations, and when and for which official station they were chosen.
    private var stationLists: [String: (at: Date, official: String?, candidates: [NearbyStationCandidate])] = [:]
    /// Each station's own recent reports.
    private var history: [String: [NearbyStationSample]] = [:]
    private var loaded = false
    private var size: Int?
    private var agePruned = Date.distantPast

    /// - Parameters:
    ///   - directory: nil keeps nothing on disk.
    ///   - fetches: false makes no request. The default is false in a unit test.
    public init(directory: URL?, now: @escaping @Sendable () -> Date = { Date() },
                isEnabled: @escaping @Sendable () -> Bool = { NearbyStationShadow.isEnabled() },
                fetches: @escaping @Sendable () -> Bool = { RRFSBackfill.automaticallyFetch },
                maxFileBytes: Int = NearbyStationShadow.maxFileBytes) {
        self.directory = directory
        self.now = now
        self.isEnabled = isEnabled
        self.fetches = fetches
        self.maxFileBytes = maxFileBytes
    }

    /// Asks the stations near a place for their latest reports and writes the round down, unless one was
    /// started in the last 45 minutes. Call it detached, after a forecast refresh that used the network.
    ///
    /// The requests are its own: nothing waits for them, and an error is swallowed here.
    /// - Parameters:
    ///   - key: `VerificationKey.key(for:)` of the place.
    ///   - stationsURL: the `observationStations` list of the place's `/points` answer.
    ///   - official: the official station's recent readings, for comparison only. Nil records the round
    ///     without one, and then nothing unflagged can pass.
    ///   - isHeld: true while api.weather.gov has asked Skyline to slow down. A held round isn't started and
    ///     doesn't count as a try.
    /// - Returns: the record written, if one was.
    @discardableResult
    public func recordIfDue(key: String, pin: Coordinate, pinElevationM: Double?, stationsURL: URL,
                            official: OfficialObservations?, client: any HTTPClient,
                            isHeld: @Sendable () async -> Bool = { false }) async -> NearbyStationShadowRecord? {
        guard isEnabled(), fetches(), KnownHosts.isAllowed(stationsURL),
              stationsURL.host?.lowercased() == NearbyStationShadow.host else { return nil }
        loadHistory()
        if let last = attempts[key], now().timeIntervalSince(last) < NearbyStationShadow.interval { return nil }
        // Before the first suspension, so a second refresh of the same place can't start a second round.
        guard inFlight.insert(key).inserted else { return nil }
        defer { inFlight.remove(key) }
        guard await !isHeld() else { return nil }
        attempts[key] = now()
        trim(&attempts) { $0 }

        let candidates = await stations(key: key, pin: pin, pinElevationM: pinElevationM, stationsURL: stationsURL,
                                        officialStationID: official?.stationID, client: client)
        guard !candidates.isEmpty else { return nil }
        var inputs: [NearbyStationQC.Input] = []
        for candidate in candidates {
            var reading: NearbyStationReading?
            if let url = NearbyStationShadow.latestURL(stationID: candidate.stationID),
               let data = try? await client.get(url, headers: ["Accept": "application/geo+json"]) {
                reading = NearbyStationQC.decodeLatest(data, stationID: candidate.stationID)
            }
            inputs.append(NearbyStationQC.Input(candidate: candidate, reading: reading,
                                                history: history[candidate.stationID.uppercased()] ?? []))
        }
        let t = now()
        let officialSamples = (official?.readings ?? []).map {
            NearbyStationQC.OfficialSample(time: $0.time, temperatureC: $0.temperatureC)
        }
        let outcome = NearbyStationQC.evaluate(inputs, official: officialSamples, now: t)
        let record = NearbyStationShadowRecord(key: key, at: t, officialStationID: official?.stationID,
                                               outcome: outcome, coarse: key.hasPrefix("here@"))
        for input in inputs {
            guard let reading = input.reading, let temperature = reading.temperatureC else { continue }
            remember(NearbyStationSample(time: reading.observedAt, temperatureC: temperature),
                     station: reading.stationID, at: t)
        }
        append(record)
        return record
    }

    /// The place's stations: from memory for a day, else from its station list.
    private func stations(key: String, pin: Coordinate, pinElevationM: Double?, stationsURL: URL,
                          officialStationID: String?, client: any HTTPClient) async -> [NearbyStationCandidate] {
        if let saved = stationLists[key], now().timeIntervalSince(saved.at) < NearbyStationShadow.stationListMaxAge,
           saved.official?.uppercased() == officialStationID?.uppercased() {
            return saved.candidates
        }
        guard let data = try? await client.get(stationsURL, headers: ["Accept": "application/geo+json"]) else { return [] }
        let candidates = NearbyStationQC.candidates(from: data, pin: pin, pinElevationM: pinElevationM,
                                                    officialStationID: officialStationID)
        stationLists[key] = (now(), officialStationID, candidates)
        trim(&stationLists) { $0.at }
        return candidates
    }

    private func remember(_ sample: NearbyStationSample, station: String, at t: Date) {
        let id = station.uppercased()
        var samples = history[id] ?? []
        // A report read back from the file is stamped to the second.
        guard !samples.contains(where: { abs($0.time.timeIntervalSince(sample.time)) < 1 }) else { return }
        samples.append(sample)
        let cutoff = t.addingTimeInterval(-NearbyStationShadow.historySpan)
        history[id] = samples.filter { $0.time >= cutoff }.sorted { $0.time < $1.time }
        if history.count > NearbyStationShadow.maxPlaces * NearbyStationQC.maxStations {
            history = history.filter { ($0.value.last?.time ?? .distantPast) >= cutoff }
        }
    }

    /// A relaunch keeps its throttle and the stations' recent reports: both are in the file.
    private func loadHistory() {
        guard !loaded else { return }
        loaded = true
        let t = now()
        let cutoff = t.addingTimeInterval(-NearbyStationShadow.historySpan)
        for record in records() {
            if record.at <= t, record.at > (attempts[record.key] ?? .distantPast) { attempts[record.key] = record.at }
            guard record.at >= cutoff else { continue }
            for station in record.stations {
                guard let temperature = station.tempC, let age = station.ageSec else { continue }
                remember(NearbyStationSample(time: record.at.addingTimeInterval(-Double(age)), temperatureC: temperature),
                         station: station.stationID, at: t)
            }
        }
        trim(&attempts) { $0 }
    }

    /// Forgets every round, station list and throttle, and deletes the file ("Reset Accuracy Data").
    /// A round that is out may still write its one line afterwards.
    public func reset() {
        loaded = true
        attempts = [:]
        stationLists = [:]
        history = [:]
        size = nil
        agePruned = .distantPast
        if let directory {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(NearbyStationShadow.file))
        }
    }

    /// Keeps a throttle from growing with every place ever looked at: past `maxPlaces`, the older half goes.
    private func trim<Value>(_ places: inout [String: Value], time: (Value) -> Date) {
        guard places.count > NearbyStationShadow.maxPlaces else { return }
        let newest = places.sorted { time($0.value) > time($1.value) }.prefix(NearbyStationShadow.maxPlaces / 2)
        places = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }

    // MARK: Reading

    public func records() -> [NearbyStationShadowRecord] {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return [] }
        let decoder = Self.decoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(NearbyStationShadowRecord.self, from: Data($0)) }
    }

    // MARK: The file

    private var fileURL: URL? { directory?.appendingPathComponent(NearbyStationShadow.file) }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    /// When a line was written.
    private struct Stamp: Decodable { var t: Date }

    private func append(_ record: NearbyStationShadowRecord) {
        guard let directory, let url = fileURL, var line = try? Self.encoder().encode(record) else { return }
        line.append(0x0A)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if size == nil {
                size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try line.write(to: url, options: .atomic)
            }
            size = (size ?? 0) + line.count
        } catch {
            return // a record lost, and nothing else
        }
        let isLarge = (size ?? 0) > maxFileBytes
        let isDue = now().timeIntervalSince(agePruned) >= 86400
        if isLarge || isDue { prune(url, toHalf: isLarge) }
    }

    /// Drops what is older than `retention`, and the older lines of a file that is too large until half the
    /// limit is left. Lines are in the order they were written, so the oldest come first.
    private func prune(_ url: URL, toHalf: Bool) {
        agePruned = now()
        guard let data = try? Data(contentsOf: url) else { return }
        let cutoff = now().addingTimeInterval(-NearbyStationShadow.retention)
        let decoder = Self.decoder()
        var lines = data.split(separator: 0x0A).filter { line in
            guard let stamp = try? decoder.decode(Stamp.self, from: Data(line)) else { return false }
            return stamp.t >= cutoff
        }
        var kept = lines.reduce(0) { $0 + $1.count + 1 }
        if toHalf {
            var dropped = 0
            while dropped < lines.count, kept > maxFileBytes / 2 {
                kept -= lines[dropped].count + 1
                dropped += 1
            }
            lines.removeFirst(dropped)
        }
        guard kept != data.count else { return }
        var out = Data(capacity: kept)
        for line in lines {
            out.append(contentsOf: line)
            out.append(0x0A)
        }
        guard (try? out.write(to: url, options: .atomic)) != nil else { return }
        size = out.count
    }
}
