import Foundation

/// Every city's checked forecasts, packed. A `VerifiedRecord` takes about 1.7 KB in memory, because its forecasts
/// sit in a dictionary of optionals; packed, it takes about 270 bytes. Nothing is rounded, and a city's records come
/// back in the order they were added.
///
/// When backed by a per-city shard cache (`loadOrBuild`), only tiny per-city metadata (`count`, `earliestIssued`)
/// stays resident at idle, while individual city arrays load on demand from raw binary shards and are released
/// immediately after use or via `evictResident()`. `verified.jsonl` remains the source of truth on disk.
///
/// A value type, so a copy can be read off the verifier's actor while the actor adds to its own.
struct VerifiedHistory: Sendable {
    private struct CityMeta: Codable, Sendable, Equatable {
        var count: Int
        var earliestIssued: Double?
    }

    private struct ShardManifest: Codable, Sendable {
        /// 2 since a pair keeps its station. Shards written by a build that didn't keep it (version 1) are
        /// built again from `verified.jsonl`, and an older build does the same with these.
        static let currentVersion = 2
        var version: Int = ShardManifest.currentVersion
        var jsonlSize: UInt64
        var jsonlMtime: Double
        var cutoff: Double
        var cities: [String: CityMeta]
    }

    private var resident: [String: City] = [:]
    private var meta: [String: CityMeta] = [:]
    /// Keys whose records exist only in memory (e.g. test-seeded via `seedVerified`); never evicted to disk.
    private var unpersistedKeys: Set<String> = []
    private var shardDirectory: URL?
    private var sourceJSONL: URL?
    private var manifestCutoff: Double = 0

    var count: Int { meta.values.reduce(0) { $0 + $1.count } }
    /// The cities with records, in a fixed order.
    var keys: [String] { meta.keys.sorted() }
    /// Number of cities currently holding packed arrays in memory (exposed for tests/diagnostics).
    var residentCityCount: Int { resident.count }

    func count(for key: String) -> Int { meta[key]?.count ?? 0 }

    mutating func append(_ record: VerifiedRecord) {
        let key = record.r.loc
        var city = cityForMutation(key)
        city.append(record)
        storeMutatedCity(city, for: key)
    }

    /// Appends an in-memory-only record (for test seeding) that is never written to shards or evicted.
    mutating func appendInMemoryOnly(_ record: VerifiedRecord) {
        let key = record.r.loc
        var city = cityForMutation(key)
        unpersistedKeys.insert(key)
        city.append(record)
        resident[key] = city
        meta[key] = CityMeta(count: city.masks.count, earliestIssued: city.earliestIssued?.timeIntervalSinceReferenceDate)
    }

    /// Streams one city's records without allocating an intermediate `[VerifiedRecord]` array.
    /// With `truth`, only the records scoring reads: those from the city's station at the time, and those
    /// that name no station (`TruthStation.Timeline.accepts`).
    func forEach(for key: String, since: Date = .distantPast, truth: TruthStation.Timeline? = nil,
                 _ body: (VerifiedRecord) -> Void) {
        guard meta[key] != nil, let city = cityForRead(key) else { return }
        city.forEach(loc: key, since: since, truth: truth, body)
    }

    /// The city's truth station over time, worked out from every record held for it.
    func truthTimeline(for key: String) -> TruthStation.Timeline {
        guard meta[key] != nil, let city = cityForRead(key) else { return TruthStation.Timeline() }
        return TruthStation.timeline(city.sightings())
    }

    /// Streams all cities' records in deterministic key order, one city at a time.
    func forEachAll(_ body: (VerifiedRecord) -> Void) {
        for key in keys {
            forEach(for: key, body)
        }
    }

    /// One city's records, all of them or those valid from `since` on. With `truth`, only those scoring reads.
    func records(for key: String, since: Date = .distantPast, truth: TruthStation.Timeline? = nil) -> [VerifiedRecord] {
        guard meta[key] != nil, let city = cityForRead(key) else { return [] }
        return city.records(loc: key, since: since, truth: truth)
    }

    /// Cross-Mac collapsed records for scoring, streamed directly from the packed city without allocating an
    /// uncollapsed `[VerifiedRecord]` array first.
    ///
    /// One truth station first, then the collapse: the collapse keeps the observation of whichever copy was
    /// issued first, so another station's copy has to be gone before it runs. `truth` is the city's timeline
    /// when the caller already has it; otherwise it is worked out here.
    func collapsedForScoring(for key: String, truth: TruthStation.Timeline? = nil) -> [VerifiedRecord] {
        guard meta[key] != nil, let city = cityForRead(key) else { return [] }
        let timeline = truth ?? TruthStation.timeline(city.sightings())
        return AccuracySync.collapsedForScoring { yield in
            city.forEach(loc: key, since: .distantPast, truth: timeline, yield)
        }
    }

    /// The newest `limit` records of all cities valid from `since` on, plus any others valid in the oldest hour of those.
    func newest(_ limit: Int, since: Date) -> [VerifiedRecord] {
        var from = since
        var hours: [Double] = []
        for key in keys {
            guard let city = cityForRead(key) else { continue }
            hours.append(contentsOf: city.validTimes(from: since))
        }
        if hours.count > limit, limit > 0 {
            from = Date(timeIntervalSinceReferenceDate: hours.sorted()[hours.count - limit])
        }
        return keys.flatMap { records(for: $0, since: from) }
    }

    func earliestIssued(for key: String) -> Date? {
        meta[key]?.earliestIssued.map { Date(timeIntervalSinceReferenceDate: $0) }
    }

    /// Drops records valid before `cutoff`.
    mutating func removeAll(validBefore cutoff: Date) {
        _ = keep { _, valid in valid >= cutoff.timeIntervalSinceReferenceDate }
    }

    /// Drops records issued before a reset, by the whole second as `AccuracySync.merge` does. Returns the cities that lost any.
    mutating func removeAll(issuedBefore reset: Date) -> Set<String> {
        keep { issued, _ in City.wholeSecond(issued) >= reset.timeIntervalSince1970 }
    }

    private mutating func keep(_ wanted: (_ issued: Double, _ valid: Double) -> Bool) -> Set<String> {
        var changed = Set<String>()
        for key in Array(meta.keys) {
            let city = cityForMutation(key)
            guard let kept = city.keeping(wanted) else { continue }
            if kept.masks.isEmpty {
                resident[key] = nil
                meta[key] = nil
                unpersistedKeys.remove(key)
                removeShard(for: key)
            } else {
                storeMutatedCity(kept, for: key)
            }
            changed.insert(key)
        }
        if !changed.isEmpty { persistManifestIfBacked() }
        return changed
    }

    struct Merged {
        /// Records that weren't here yet.
        var added: [VerifiedRecord] = []
        /// Cities with a new or a changed record.
        var cities = Set<String>()
        /// A record that was already here gained models, so adding `added` to the saved file isn't enough.
        var rewrote = false
    }

    /// Folds in another Mac's copies by the rules of `AccuracySync.merge`: one record per city, valid hour and
    /// second of issue, with the models one copy lacks filled in from the other.
    mutating func merge(_ incoming: [VerifiedRecord]) -> Merged {
        var out = Merged()
        for (key, records) in Dictionary(grouping: incoming, by: \.r.loc) {
            var city = cityForMutation(key)
            let (added, rewrote) = city.merge(records, loc: key)
            if rewrote { out.rewrote = true }
            if rewrote || !added.isEmpty {
                out.cities.insert(key)
                storeMutatedCity(city, for: key)
            }
            out.added += added
        }
        return out
    }

    /// Forgets one city entirely (in-memory METAR weight inputs that no longer apply).
    mutating func removeCity(_ key: String) {
        resident[key] = nil
        meta[key] = nil
        unpersistedKeys.remove(key)
        removeShard(for: key)
    }

    /// Releases all shard-backed cities' packed arrays from memory while keeping metadata and any unpersisted
    /// (test-seeded) cities intact.
    mutating func evictResident() {
        guard shardDirectory != nil else { return }
        if unpersistedKeys.isEmpty {
            resident.removeAll(keepingCapacity: false)
        } else {
            for key in Array(resident.keys) where !unpersistedKeys.contains(key) {
                resident[key] = nil
            }
        }
    }

    /// Updates the shard manifest's `verified.jsonl` file stamp after appending or rewriting `verified.jsonl`,
    /// so the next launch can open directly from shards without re-parsing JSONL.
    mutating func updateManifestStamp(for jsonlURL: URL, cutoff: Date) {
        self.sourceJSONL = jsonlURL
        self.manifestCutoff = cutoff.timeIntervalSinceReferenceDate
        persistManifestIfBacked()
    }

    // MARK: - Shard backing helpers

    private func cityForRead(_ key: String) -> City? {
        if let city = resident[key] { return city }
        guard let dir = shardDirectory else { return nil }
        if let loaded = City.readBinary(from: Self.shardURL(for: key, in: dir)) {
            return loaded
        }
        // Fault-tolerant fallback if a shard file was deleted externally: stream just this city from verified.jsonl.
        if let jsonl = sourceJSONL, let rebuilt = Self.readSingleCity(key, from: jsonl, since: Date(timeIntervalSinceReferenceDate: manifestCutoff)) {
            return rebuilt
        }
        return nil
    }

    private mutating func cityForMutation(_ key: String) -> City {
        if let city = resident[key] { return city }
        if let loaded = cityForRead(key) { return loaded }
        return City()
    }

    private mutating func storeMutatedCity(_ city: City, for key: String) {
        resident[key] = city
        meta[key] = CityMeta(count: city.masks.count, earliestIssued: city.earliestIssued?.timeIntervalSinceReferenceDate)
        if let dir = shardDirectory, !unpersistedKeys.contains(key) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = Self.shardURL(for: key, in: dir)
            if !city.writeBinary(to: url) { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func removeShard(for key: String) {
        guard let dir = shardDirectory else { return }
        try? FileManager.default.removeItem(at: Self.shardURL(for: key, in: dir))
    }

    private func persistManifestIfBacked() {
        guard let dir = shardDirectory, let jsonl = sourceJSONL, unpersistedKeys.isEmpty else { return }
        let stamp = Self.fileStamp(for: jsonl)
        let manifest = ShardManifest(
            version: ShardManifest.currentVersion,
            jsonlSize: stamp.size,
            jsonlMtime: stamp.mtime,
            cutoff: manifestCutoff,
            cities: meta
        )
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(manifest) {
            try? data.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
        }
    }

    private static func fileStamp(for url: URL) -> (size: UInt64, mtime: Double) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return (0, 0) }
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        return (size, mtime)
    }

    private static func shardURL(for key: String, in directory: URL) -> URL {
        // Deterministic 64-bit FNV-1a hash so city coordinates/keys are safe filenames.
        var hash: UInt64 = 14695981039346656037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return directory.appendingPathComponent(String(format: "%016llx.vbin", hash))
    }

    private static func readSingleCity(_ key: String, from url: URL, since cutoff: Date) -> City? {
        guard let file = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let newline = UInt8(ascii: "\n")
        var city = City()
        file.withUnsafeBytes { bytes in
            for line in bytes.split(separator: newline) {
                guard let record = try? decoder.decode(VerifiedRecord.self, from: Data(line)),
                      record.r.loc == key,
                      record.r.valid >= cutoff else { continue }
                city.append(record)
            }
        }
        return city.masks.isEmpty ? nil : city
    }
}

extension VerifiedHistory {
    /// Reads `verified.jsonl` a line at a time, so its records are never all unpacked at once. Records valid before
    /// `cutoff` are left out. `trimmed` is the file without its old and unreadable lines, once those are a tenth of it.
    static func read(_ url: URL, since cutoff: Date) -> (history: VerifiedHistory, trimmed: Data?) {
        var history = VerifiedHistory()
        guard let file = try? Data(contentsOf: url, options: .mappedIfSafe) else { return (history, nil) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let newline = UInt8(ascii: "\n")
        let trimmed: Data? = file.withUnsafeBytes { bytes in
            let lines = bytes.split(separator: newline)
            let kept = lines.filter { line in
                guard let record = try? decoder.decode(VerifiedRecord.self, from: Data(line)),
                      record.r.valid >= cutoff else { return false }
                history.append(record)
                return true
            }
            let dropped = lines.count - kept.count
            guard dropped > 0, dropped * 10 >= lines.count else { return nil }
            var trimmed = Data()
            for line in kept { trimmed.append(contentsOf: line); trimmed.append(newline) }
            return trimmed
        }
        return (history, trimmed)
    }

    /// Loads per-city binary shard metadata when `verified.jsonl` is unchanged since the last build (0 MB resident
    /// heap, no JSON parsing), or streams `verified.jsonl` once to build per-city `.vbin` shards and immediately
    /// evicts all resident city arrays.
    static func loadOrBuild(jsonlURL: URL, shardDirectory: URL, since cutoff: Date) -> (history: VerifiedHistory, trimmed: Data?) {
        let fm = FileManager.default
        let stamp = fileStamp(for: jsonlURL)
        let manifestURL = shardDirectory.appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifestURL),
           let manifest = try? JSONDecoder().decode(ShardManifest.self, from: data),
           manifest.version == ShardManifest.currentVersion,
           manifest.jsonlSize == stamp.size,
           abs(manifest.jsonlMtime - stamp.mtime) < 0.001,
           abs(manifest.cutoff - cutoff.timeIntervalSinceReferenceDate) < 1 {
            let allShardsExist = manifest.cities.keys.allSatisfy {
                fm.fileExists(atPath: shardURL(for: $0, in: shardDirectory).path)
            }
            if allShardsExist {
                var history = VerifiedHistory()
                history.meta = manifest.cities
                history.shardDirectory = shardDirectory
                history.sourceJSONL = jsonlURL
                history.manifestCutoff = manifest.cutoff
                return (history, nil)
            }
        }

        // Rebuild shards from verified.jsonl (source of truth).
        var (history, trimmed) = read(jsonlURL, since: cutoff)
        try? fm.createDirectory(at: shardDirectory, withIntermediateDirectories: true)
        history.shardDirectory = shardDirectory
        history.sourceJSONL = jsonlURL
        history.manifestCutoff = cutoff.timeIntervalSinceReferenceDate
        for (key, city) in history.resident {
            let url = shardURL(for: key, in: shardDirectory)
            if !city.writeBinary(to: url) { try? FileManager.default.removeItem(at: url) }
        }
        history.persistManifestIfBacked()
        history.evictResident()
        return (history, trimmed)
    }
}

/// One city's records, side by side in four arrays.
private struct City {
    /// Issued and valid, two numbers a record, as `Date` holds them.
    var times: [Double] = []
    /// Which values a record has, see `Bit`.
    var masks: [UInt64] = []
    /// The values themselves, only those a record has.
    var values: [Double] = []
    /// Sources this build doesn't know, by record: a newer build on another Mac may share some.
    var others: [Int: [String: SourceValues]] = [:]
    /// The station each record's observation came from, one byte a record: 0 for none, else one more than its
    /// place in `stationNames`. A city has a handful of stations in 45 days. Past 255 a record keeps none,
    /// which scoring treats like a record saved before the station was kept.
    var stationRows: [UInt8] = []
    var stationNames: [String] = []

    private mutating func stationCode(_ id: String?) -> UInt8 {
        guard let id else { return 0 }
        if let known = stationNames.firstIndex(of: id) { return UInt8(known + 1) }
        guard stationNames.count < Int(UInt8.max) else { return 0 }
        stationNames.append(id)
        return UInt8(stationNames.count)
    }

    private func station(_ row: Int) -> String? {
        let code = Int(stationRows[row])
        return code == 0 ? nil : stationNames[code - 1]
    }

    /// Every record that names its station, as that station and the hour it was valid.
    func sightings() -> [TruthStation.Sighting] {
        masks.indices.compactMap { row in
            station(row).map {
                TruthStation.Sighting(stationID: $0, valid: Date(timeIntervalSinceReferenceDate: times[2 * row + 1]))
            }
        }
    }

    /// Five bits a source: listed at all, then temperature, chance, amount and wind. The observation has the top five:
    /// temperature, wind, amount, whether it's known to be wet or dry, and wet.
    private enum Bit {
        static let names = VerificationSource.allCases.prefix(11).map(\.rawValue)
        static let known = Set(names)
        static let observed = 59, wetKnown = 62, wet = 63
        /// The bits that stand for a number in `values`.
        static let numbers: UInt64 = {
            var bits: UInt64 = 0b111 << UInt64(observed)
            for source in names.indices { bits |= 0b11110 << UInt64(5 * source) }
            return bits
        }()

        static func isSet(_ mask: UInt64, _ bit: Int) -> Bool { mask & (1 << UInt64(bit)) != 0 }
    }

    private static func numbers(in mask: UInt64) -> Int { (mask & Bit.numbers).nonzeroBitCount }

    static func wholeSecond(_ time: Double) -> Double {
        Date(timeIntervalSinceReferenceDate: time).timeIntervalSince1970.rounded(.down)
    }

    mutating func append(_ record: VerifiedRecord) {
        var mask: UInt64 = 0
        var numbers: [Double] = []
        func add(_ value: Double?, _ bit: Int) {
            guard let value else { return }
            mask |= 1 << UInt64(bit)
            numbers.append(value)
        }
        var known = 0
        for (source, name) in Bit.names.enumerated() {
            guard let v = record.r.f[name] else { continue }
            known += 1
            let bit = 5 * source
            mask |= 1 << UInt64(bit)
            add(v.t, bit + 1); add(v.pop, bit + 2); add(v.p, bit + 3); add(v.w, bit + 4)
        }
        add(record.o.t, Bit.observed); add(record.o.w, Bit.observed + 1); add(record.o.p, Bit.observed + 2)
        if let wet = record.o.wet {
            mask |= 1 << UInt64(Bit.wetKnown)
            if wet { mask |= 1 << UInt64(Bit.wet) }
        }
        if record.r.f.count > known { others[masks.count] = record.r.f.filter { !Bit.known.contains($0.key) } }
        times.append(record.r.issued.timeIntervalSinceReferenceDate)
        times.append(record.r.valid.timeIntervalSinceReferenceDate)
        masks.append(mask)
        values.append(contentsOf: numbers)
        stationRows.append(stationCode(record.o.stationID))
    }

    private func record(_ row: Int, valuesAt start: Int, loc: String) -> VerifiedRecord {
        let mask = masks[row]
        var at = start
        func number(_ bit: Int) -> Double? {
            guard Bit.isSet(mask, bit) else { return nil }
            defer { at += 1 }
            return values[at]
        }
        var f = others[row] ?? Dictionary(minimumCapacity: Bit.names.count)
        for (source, name) in Bit.names.enumerated() where Bit.isSet(mask, 5 * source) {
            var v = SourceValues()
            v.t = number(5 * source + 1); v.pop = number(5 * source + 2)
            v.p = number(5 * source + 3); v.w = number(5 * source + 4)
            f[name] = v
        }
        var o = ObservedHour()
        o.t = number(Bit.observed); o.w = number(Bit.observed + 1); o.p = number(Bit.observed + 2)
        if Bit.isSet(mask, Bit.wetKnown) { o.wet = Bit.isSet(mask, Bit.wet) }
        o.stationID = station(row)
        return VerifiedRecord(ForecastRecord(loc: loc, issued: Date(timeIntervalSinceReferenceDate: times[2 * row]),
                                             valid: Date(timeIntervalSinceReferenceDate: times[2 * row + 1]), f: f), o)
    }

    func forEach(loc: String, since: Date = .distantPast, truth: TruthStation.Timeline? = nil,
                 _ body: (VerifiedRecord) -> Void) {
        let cutoff = since.timeIntervalSinceReferenceDate
        // An empty timeline accepts everything, so the check is skipped.
        let truth = truth.flatMap { $0.isEmpty ? nil : $0 }
        var at = 0
        for row in masks.indices {
            let valid = times[2 * row + 1]
            let scored = truth?.accepts(stationID: station(row), valid: Date(timeIntervalSinceReferenceDate: valid)) ?? true
            if valid >= cutoff, scored { body(record(row, valuesAt: at, loc: loc)) }
            at += Self.numbers(in: masks[row])
        }
    }

    func records(loc: String, since: Date = .distantPast, truth: TruthStation.Timeline? = nil) -> [VerifiedRecord] {
        var out: [VerifiedRecord] = []
        forEach(loc: loc, since: since, truth: truth) { out.append($0) }
        return out
    }

    func validTimes(from since: Date) -> [Double] {
        masks.indices.map { times[2 * $0 + 1] }.filter { $0 >= since.timeIntervalSinceReferenceDate }
    }

    var earliestIssued: Date? {
        masks.indices.map { times[2 * $0] }.min().map { Date(timeIntervalSinceReferenceDate: $0) }
    }

    /// The city with only the wanted records, or nil when that's all of them.
    func keeping(_ wanted: (_ issued: Double, _ valid: Double) -> Bool) -> City? {
        let keep = masks.indices.map { wanted(times[2 * $0], times[2 * $0 + 1]) }
        guard keep.contains(false) else { return nil }
        var out = City()
        var at = 0
        for row in masks.indices {
            let end = at + Self.numbers(in: masks[row])
            if keep[row] {
                if let other = others[row] { out.others[out.masks.count] = other }
                out.times.append(contentsOf: times[(2 * row)..<(2 * row + 2)])
                out.masks.append(masks[row])
                out.values.append(contentsOf: values[at..<end])
                out.stationRows.append(out.stationCode(station(row)))
            }
            at = end
        }
        return out
    }

    private struct Hour: Hashable {
        var issued: Double
        var valid: Double
    }

    mutating func merge(_ incoming: [VerifiedRecord], loc: String) -> (added: [VerifiedRecord], rewrote: Bool) {
        var places: [Hour: (row: Int, valuesAt: Int)] = [:]
        places.reserveCapacity(masks.count + incoming.count)
        var at = 0
        for row in masks.indices {
            places[Hour(issued: Self.wholeSecond(times[2 * row]), valid: Self.wholeSecond(times[2 * row + 1]))] = (row, at)
            at += Self.numbers(in: masks[row])
        }
        var added: [VerifiedRecord] = []
        var changed: [Int: VerifiedRecord] = [:]
        for raw in incoming {
            let theirs = AccuracySync.normalized(raw)
            let hour = Hour(issued: theirs.r.issued.timeIntervalSince1970, valid: theirs.r.valid.timeIntervalSince1970)
            guard let place = places[hour] else {
                places[hour] = (masks.count, values.count)
                append(theirs)
                added.append(theirs)
                continue
            }
            let mine = changed[place.row]
                ?? AccuracySync.normalized(record(place.row, valuesAt: place.valuesAt, loc: loc))
            guard mine != theirs, let both = AccuracySync.merge([mine], [theirs]).first, both != mine else { continue }
            changed[place.row] = both
        }
        guard !changed.isEmpty else { return (added, false) }
        let all = records(loc: loc)
        self = City()
        for (row, record) in all.enumerated() { append(changed[row] ?? record) }
        return (added, true)
    }

    // MARK: - Binary shard serialization (exact Double / UInt64 layout)

    /// "VHC2": six counts, then issue and valid times, masks, values, one station byte a record, and a JSON
    /// tail with the station names and the sources this build doesn't know. "VHC1" had no stations. Its
    /// shards are not read: their manifest is version 1, and the history is built again from `verified.jsonl`.
    private static let binaryMagic: UInt32 = 0x56484332

    private struct Tail: Codable {
        var others: [Int: [String: SourceValues]]?
        var stations: [String]?
    }

    func writeBinary(to url: URL) -> Bool {
        let tailData: Data
        if others.isEmpty, stationNames.isEmpty {
            tailData = Data()
        } else {
            let tail = Tail(others: others.isEmpty ? nil : others, stations: stationNames.isEmpty ? nil : stationNames)
            guard let encoded = try? JSONEncoder().encode(tail) else { return false }
            tailData = encoded
        }
        let headerBytes = 6 * MemoryLayout<UInt32>.size
        let timesBytes = times.count * MemoryLayout<Double>.size
        let masksBytes = masks.count * MemoryLayout<UInt64>.size
        let valuesBytes = values.count * MemoryLayout<Double>.size
        var data = Data(capacity: headerBytes + timesBytes + masksBytes + valuesBytes + stationRows.count + tailData.count)
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        appendU32(Self.binaryMagic)
        appendU32(UInt32(times.count))
        appendU32(UInt32(masks.count))
        appendU32(UInt32(values.count))
        appendU32(UInt32(stationRows.count))
        appendU32(UInt32(tailData.count))
        times.withUnsafeBytes { data.append(contentsOf: $0) }
        masks.withUnsafeBytes { data.append(contentsOf: $0) }
        values.withUnsafeBytes { data.append(contentsOf: $0) }
        data.append(contentsOf: stationRows)
        if !tailData.isEmpty { data.append(tailData) }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func readBinary(from url: URL) -> City? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let headerBytes = 6 * MemoryLayout<UInt32>.size
        guard data.count >= headerBytes else { return nil }
        return data.withUnsafeBytes { raw -> City? in
            guard let base = raw.baseAddress else { return nil }
            func readU32(_ index: Int) -> UInt32 {
                var val: UInt32 = 0
                memcpy(&val, base.advanced(by: index * 4), 4)
                return UInt32(littleEndian: val)
            }
            guard readU32(0) == Self.binaryMagic else { return nil }
            let timesCount = Int(readU32(1))
            let masksCount = Int(readU32(2))
            let valuesCount = Int(readU32(3))
            let stationsCount = Int(readU32(4))
            let tailCount = Int(readU32(5))
            guard timesCount == masksCount * 2, stationsCount == masksCount else { return nil }
            let timesBytes = timesCount * MemoryLayout<Double>.size
            let masksBytes = masksCount * MemoryLayout<UInt64>.size
            let valuesBytes = valuesCount * MemoryLayout<Double>.size
            let expected = headerBytes + timesBytes + masksBytes + valuesBytes + stationsCount + tailCount
            guard data.count == expected else { return nil }

            var city = City()
            var offset = headerBytes
            if timesCount > 0 {
                city.times = Array(repeating: 0, count: timesCount)
                _ = city.times.withUnsafeMutableBytes { dst in
                    memcpy(dst.baseAddress!, base.advanced(by: offset), timesBytes)
                }
                offset += timesBytes
            }
            if masksCount > 0 {
                city.masks = Array(repeating: 0, count: masksCount)
                _ = city.masks.withUnsafeMutableBytes { dst in
                    memcpy(dst.baseAddress!, base.advanced(by: offset), masksBytes)
                }
                offset += masksBytes
            }
            if valuesCount > 0 {
                city.values = Array(repeating: 0, count: valuesCount)
                _ = city.values.withUnsafeMutableBytes { dst in
                    memcpy(dst.baseAddress!, base.advanced(by: offset), valuesBytes)
                }
                offset += valuesBytes
            }
            if stationsCount > 0 {
                city.stationRows = Array(repeating: 0, count: stationsCount)
                _ = city.stationRows.withUnsafeMutableBytes { dst in
                    memcpy(dst.baseAddress!, base.advanced(by: offset), stationsCount)
                }
                offset += stationsCount
            }
            if tailCount > 0 {
                let slice = Data(bytes: base.advanced(by: offset), count: tailCount)
                guard let tail = try? JSONDecoder().decode(Tail.self, from: slice) else { return nil }
                city.others = tail.others ?? [:]
                city.stationNames = tail.stations ?? []
            }
            // A station byte with no name behind it is a damaged shard.
            guard city.stationRows.allSatisfy({ Int($0) <= city.stationNames.count }) else { return nil }
            return city
        }
    }
}
