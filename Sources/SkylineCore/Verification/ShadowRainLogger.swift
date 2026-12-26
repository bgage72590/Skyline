import Foundation

/// Shadow records of two short-range rain inputs Skyline doesn't use yet (rain-model review, R10):
///
/// * the chance of precipitation from NOAA's National Blend of Models, which is not one of the blended models; and
/// * what the radar shows over the forecast pin, which nothing checks before "Rain" goes in the header or a rain
///   notice goes out.
///
/// Both are written down and nothing else. No forecast, blend, icon, alert or notification reads them, so they
/// can be wrong, missing or switched off without anything on screen changing. They exist to be scored later
/// against what the stations measured, beside the forecasts already kept for that.
public enum ShadowRain {
    public static let defaultsKey = "SkylineShadowRain"

    /// `-SkylineShadowRain NO` records nothing and downloads nothing. So does switching accuracy measurement off.
    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        AccuracyMeasurement.isEnabled(defaults: defaults) && DefaultsFlag.value(defaults, defaultsKey, default: true)
    }

    /// One NBM download per place in this long: as often as a forecast is recorded for scoring.
    public static let nbmInterval: TimeInterval = 3 * 3600
    /// After one that failed, the next try waits this long.
    public static let nbmRetry: TimeInterval = 3600
    /// One radar record per pin in this long. A station scans about every 5 minutes.
    public static let radarInterval: TimeInterval = 5 * 60
    /// A scan older than this isn't "now". A loop that plays decodes its older frames too, and those are left out.
    public static let radarMaxScanAge: TimeInterval = 20 * 60
    /// Records older than this are dropped: the 45 days the verification log keeps.
    public static let retention: TimeInterval = 45 * 86400
    /// A file past this size is cut back to its newer half. About 3,500 NBM records or 9,000 radar ones.
    public static let maxFileBytes = 1 << 20
    /// The throttles remember this many places at most.
    static let maxPlaces = 256

    public static let nbmFile = "nbm-chance.jsonl"
    public static let radarFile = "radar-pin.jsonl"

    /// `…/verification/shadow`, beside the verification log.
    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return SkylineIdentity.verificationDirectory(identity: SkylineIdentity.bundleID, base: base)
            .appendingPathComponent("shadow", isDirectory: true)
    }
}

/// One NBM download: its chance of precipitation for the hours ahead, as it stood at `issued`.
public struct NBMChanceRecord: Codable, Equatable, Sendable {
    /// The place, by the key its forecasts are verified under (`VerificationKey`).
    public var key: String
    public var issued: Date
    /// The end of the first hour in `chances`. The rest follow an hour apart. Open-Meteo's hourly chance at a
    /// time is for the hour that ends then, the same as the blended models'.
    public var first: Date
    /// Whole percents. Nil where the NBM gave none.
    public var chances: [Int?]

    enum CodingKeys: String, CodingKey {
        case key = "k", issued = "i", first = "f", chances = "p"
    }

    public init(key: String, issued: Date, first: Date, chances: [Int?]) {
        self.key = key
        self.issued = issued
        self.first = first
        self.chances = chances
    }

    /// The hours that end after `issued`, by the hour, from a parsed answer. Nil when there are none.
    public init?(key: String, issued: Date, series: [(time: Date, chance: Double)]) {
        let ahead = series.filter { $0.time > issued }.sorted { $0.time < $1.time }
        guard let first = ahead.first?.time else { return nil }
        var chances = [Int?](repeating: nil, count: Endpoints.nbmChanceHours)
        var last = -1
        for hour in ahead {
            let offset = hour.time.timeIntervalSince(first) / 3600
            guard offset == offset.rounded(), offset < Double(chances.count) else { continue }
            chances[Int(offset)] = Int(hour.chance.rounded())
            last = max(last, Int(offset))
        }
        self.init(key: key, issued: issued, first: first, chances: Array(chances.prefix(last + 1)))
    }

    /// The chance for the hour that ends at `valid`.
    public func chance(endingAt valid: Date) -> Int? {
        let offset = valid.timeIntervalSince(first) / 3600
        guard offset >= 0, offset == offset.rounded(), Int(offset) < chances.count else { return nil }
        return chances[Int(offset)]
    }
}

/// What the radar showed over a pin, when one of its scans was decoded for a map on screen.
public struct RadarPinRecord: Codable, Equatable, Sendable {
    /// The pin's cell of about 1 km (`RadarPinEcho.key`), never the pin itself: it may be where the Mac is.
    public var key: String
    /// When it was looked at.
    public var at: Date
    /// When the radar scanned.
    public var scan: Date
    public var source: RadarPinEcho.Source
    public var station: String?
    /// dBZ over the pin, to a tenth. Nil for no echo.
    public var dbz: Double?
    /// The strongest within `RadarPinEcho.nearMeters`, to a tenth.
    public var near: Double?
    /// From the station to the pin, for a single site, to the kilometre. That is enough for how high the beam is,
    /// and too little to place the pin within its cell.
    public var rangeKm: Double?
    /// `near` is at least `RadarPinEcho.echoDBZ`.
    public var hasEcho: Bool

    enum CodingKeys: String, CodingKey {
        case key = "k", at = "t", scan = "s", source = "src", station = "st", dbz = "d", near = "n", rangeKm = "km", hasEcho = "e"
    }

    public init(key: String, at: Date, echo: RadarPinEcho) {
        func tenth(_ value: Double?) -> Double? { value.map { ($0 * 10).rounded() / 10 } }
        self.key = key
        self.at = at
        scan = echo.scan
        source = echo.source
        station = echo.station
        dbz = tenth(echo.dbz)
        near = tenth(echo.near)
        rangeKm = echo.rangeKm.map { $0.rounded() }
        hasEcho = echo.hasEcho
    }
}

/// Writes the shadow records, and makes the one request they need.
///
/// Bounded on every side. One NBM request per place every 3 hours, one radar record per pin every 5 minutes, two
/// files of at most 1 MB each with nothing older than 45 days, and throttles that remember 256 places. A request
/// that fails, a file that can't be written and a scan that says nothing about the pin all end the same way: no
/// record, and nothing else happens.
public actor ShadowRainLogger {
    /// The app's. It keeps nothing and downloads nothing in a unit test (`RRFSBackfill.automaticallyFetch`).
    public static let shared = ShadowRainLogger(directory: RRFSBackfill.automaticallyFetch ? ShadowRain.defaultDirectory() : nil)

    private let directory: URL?
    private let now: @Sendable () -> Date
    private let isEnabled: @Sendable () -> Bool
    private let fetches: @Sendable () -> Bool
    private let maxFileBytes: Int

    /// When each place's NBM was last asked for, and whether an answer was recorded.
    private var nbmAttempts: [String: (at: Date, recorded: Bool)] = [:]
    private var nbmInFlight: Set<String> = []
    private var nbmLoaded = false
    /// The last radar record of each pin.
    private var radarLast: [String: (at: Date, scan: Date)] = [:]
    private var sizes: [String: Int] = [:]
    private var agePruned: [String: Date] = [:]

    /// - Parameters:
    ///   - directory: nil keeps nothing on disk.
    ///   - fetches: false makes no request. The default is false in a unit test.
    public init(directory: URL?, now: @escaping @Sendable () -> Date = { Date() },
                isEnabled: @escaping @Sendable () -> Bool = { ShadowRain.isEnabled() },
                fetches: @escaping @Sendable () -> Bool = { RRFSBackfill.automaticallyFetch },
                maxFileBytes: Int = ShadowRain.maxFileBytes) {
        self.directory = directory
        self.now = now
        self.isEnabled = isEnabled
        self.fetches = fetches
        self.maxFileBytes = maxFileBytes
    }

    // MARK: NBM chance

    /// Downloads and records the NBM's chance for a place, unless one was recorded in the last 3 hours. For the
    /// lower 48 only. Call it after a forecast refresh that used the network.
    ///
    /// The request is its own: nothing waits for it, and an error (a refused model, a 429, no network, an answer
    /// that doesn't parse) is swallowed here. It can't reach the forecast's own requests or their fallbacks.
    /// - Parameters:
    ///   - key: `VerificationKey.key(for:)` of the place, so the record lines up with its verified forecasts.
    ///   - client: the forecast's own client, so a test or QA client is honoured here too.
    ///   - isHeld: true while Open-Meteo has asked Skyline to slow down or its daily limit is used up. Asked just
    ///     before the request. A held request isn't made and doesn't count as a try.
    /// - Returns: the record written, if one was.
    @discardableResult
    public func recordNBMIfDue(key: String, coordinate: Coordinate, client: any HTTPClient,
                               isHeld: @Sendable () async -> Bool = { false }) async -> NBMChanceRecord? {
        guard isEnabled(), fetches(), let url = Endpoints.openMeteoNBMChance(coordinate) else { return nil }
        loadNBMAttempts()
        if let last = nbmAttempts[key],
           now().timeIntervalSince(last.at) < (last.recorded ? ShadowRain.nbmInterval : ShadowRain.nbmRetry) { return nil }
        // Before the first suspension, so a second refresh of the same place can't start a second download.
        guard nbmInFlight.insert(key).inserted else { return nil }
        defer { nbmInFlight.remove(key) }
        guard await !isHeld() else { return nil }
        nbmAttempts[key] = (now(), false)
        trim(&nbmAttempts) { $0.at }
        guard let data = try? await client.get(url, headers: [:]),
              let answer = try? OpenMeteoResponse.decode(data),
              let record = NBMChanceRecord(key: key, issued: now(), series: answer.nbmChance()) else { return nil }
        nbmAttempts[key] = (record.issued, true)
        append(record, to: ShadowRain.nbmFile)
        return record
    }

    /// A relaunch doesn't download again what the file already has.
    private func loadNBMAttempts() {
        guard !nbmLoaded else { return }
        nbmLoaded = true
        for record in nbmRecords() where record.issued > (nbmAttempts[record.key]?.at ?? .distantPast) {
            nbmAttempts[record.key] = (record.issued, true)
        }
    }

    // MARK: Radar at the pin

    /// From a radar map, on the main thread: `scan` is in, for a map whose forecast pin is at `pin`. Returns at
    /// once. The loop's older frames stop here, and the nine lookups for a current one run off the main thread.
    public nonisolated func radarScanShown(_ scan: RadarScan, pin: Coordinate) {
        let seen = now()
        guard Self.isCurrent(scan.time, at: seen) else { return }
        Task.detached(priority: .utility) { _ = await self.record(scan, pin: pin, at: seen) }
    }

    /// Records what `scan` shows over `pin`, unless this pin has a record from the last 5 minutes or from a scan
    /// as new as this one. Two maps showing the same scan, and a loop coming round again, write one record.
    @discardableResult
    public func record(_ scan: RadarScan, pin: Coordinate, at seen: Date) -> RadarPinRecord? {
        guard wantsRadar(pin: pin, scan: scan.time, at: seen), let echo = RadarPinEcho.sample(scan, at: pin) else { return nil }
        return write(echo, pin: pin, at: seen)
    }

    /// The same for an echo sampled elsewhere (a RIDGE raster: `RadarPinEcho.sample(_:station:scan:at:)`).
    @discardableResult
    public func record(_ echo: RadarPinEcho, pin: Coordinate, at seen: Date) -> RadarPinRecord? {
        guard wantsRadar(pin: pin, scan: echo.scan, at: seen) else { return nil }
        return write(echo, pin: pin, at: seen)
    }

    /// Not a frame from earlier in the loop, and not one from a clock that is far ahead.
    static func isCurrent(_ scan: Date, at now: Date) -> Bool {
        let age = now.timeIntervalSince(scan)
        return age <= ShadowRain.radarMaxScanAge && age >= -5 * 60
    }

    private func wantsRadar(pin: Coordinate, scan: Date, at seen: Date) -> Bool {
        guard isEnabled(), Self.isCurrent(scan, at: seen) else { return false }
        guard let last = radarLast[RadarPinEcho.key(pin)] else { return true }
        return scan > last.scan && seen.timeIntervalSince(last.at) >= ShadowRain.radarInterval
    }

    private func write(_ echo: RadarPinEcho, pin: Coordinate, at seen: Date) -> RadarPinRecord {
        let record = RadarPinRecord(key: RadarPinEcho.key(pin), at: seen, echo: echo)
        radarLast[record.key] = (seen, echo.scan)
        trim(&radarLast) { $0.at }
        append(record, to: ShadowRain.radarFile)
        return record
    }

    /// Forgets every throttle and deletes both files ("Reset Accuracy Data"). A download that is out may
    /// still write its one line afterwards.
    public func reset() {
        nbmLoaded = true
        nbmAttempts = [:]
        radarLast = [:]
        sizes = [:]
        agePruned = [:]
        guard let directory else { return }
        for name in [ShadowRain.nbmFile, ShadowRain.radarFile] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Keeps a throttle from growing with every place ever looked at: past `maxPlaces`, the older half goes.
    private func trim<Value>(_ places: inout [String: Value], time: (Value) -> Date) {
        guard places.count > ShadowRain.maxPlaces else { return }
        let newest = places.sorted { time($0.value) > time($1.value) }.prefix(ShadowRain.maxPlaces / 2)
        places = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }

    // MARK: Reading

    public func nbmRecords() -> [NBMChanceRecord] { read(ShadowRain.nbmFile) }
    public func radarRecords() -> [RadarPinRecord] { read(ShadowRain.radarFile) }

    private func read<Record: Decodable>(_ name: String) -> [Record] {
        guard let directory, let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return [] }
        let decoder = Self.decoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Record.self, from: Data($0)) }
    }

    // MARK: The files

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

    /// When a line was written: an NBM record's `i`, a radar record's `t`.
    private struct Stamp: Decodable {
        var i: Date?
        var t: Date?
    }

    private func append<Record: Encodable>(_ record: Record, to name: String) {
        guard let directory, var line = try? Self.encoder().encode(record) else { return }
        line.append(0x0A)
        let url = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if sizes[name] == nil {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
                sizes[name] = size ?? 0
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try line.write(to: url, options: .atomic)
            }
            sizes[name, default: 0] += line.count
        } catch {
            return // a record lost, and nothing else
        }
        let isLarge = sizes[name, default: 0] > maxFileBytes
        let isDue = now().timeIntervalSince(agePruned[name] ?? .distantPast) >= 86400
        if isLarge || isDue { prune(name, url: url, toHalf: isLarge) }
    }

    /// Drops what is older than `retention`, and the older lines of a file that is too large until half the limit
    /// is left. Lines are in the order they were written, so the oldest come first.
    private func prune(_ name: String, url: URL, toHalf: Bool) {
        agePruned[name] = now()
        guard let data = try? Data(contentsOf: url) else { return }
        let cutoff = now().addingTimeInterval(-ShadowRain.retention)
        let decoder = Self.decoder()
        var lines = data.split(separator: 0x0A).filter { line in
            guard let stamp = try? decoder.decode(Stamp.self, from: Data(line)), let written = stamp.i ?? stamp.t else { return false }
            return written >= cutoff
        }
        var size = lines.reduce(0) { $0 + $1.count + 1 }
        if toHalf {
            var dropped = 0
            while dropped < lines.count, size > maxFileBytes / 2 {
                size -= lines[dropped].count + 1
                dropped += 1
            }
            lines.removeFirst(dropped)
        }
        guard size != data.count else { return }
        var kept = Data(capacity: size)
        for line in lines {
            kept.append(contentsOf: line)
            kept.append(0x0A)
        }
        guard (try? kept.write(to: url, options: .atomic)) != nil else { return }
        sizes[name] = kept.count
    }
}
