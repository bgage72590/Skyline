import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct WinterCaps: Sendable, Equatable {
    public var daily: Int
    public var hourly: Int
    public var obs: Int

    public init(daily: Int, hourly: Int, obs: Int) {
        self.daily = daily
        self.hourly = hourly
        self.obs = obs
    }

    public static let production = WinterCaps(daily: WinterConstants.dailyCapBytes,
                                              hourly: WinterConstants.hourlyCapBytes,
                                              obs: WinterConstants.obsCapBytes)
}

struct WinterDailyRow: Sendable, Equatable {
    var key: String
    var day: String
    var lead: Int
    var issuedAt: Date
    var hoursElapsed: Double
    var qa: Bool
    var old7: Double?
    var nbm: Double?
    var kuchera: Double?
    var kucheraSfc: Double?
    var mix: Double?
    var shown: Double?
    var nws: Double?
    var nwsQpfMm: Double?
    var nwsIceMm: Double?
    var validHours: Int?
    var applied: Bool

    var id: String { "\(key)|\(day)|\(lead)" }
}

struct WinterHourlyRow: Sendable, Equatable {
    var key: String
    var hour: Int
    var issuedAt: Date
    var model: String
    var nws: String
    var qa: Bool

    var id: String { "\(key)|\(hour)" }
    var allNone: Bool { model.allSatisfy { $0 == "n" } && nws.allSatisfy { $0 == "n" } }
}

struct WinterObsDailyRow: Sendable, Equatable {
    var key: String
    var day: String
    var snowIn: Double?
    var precipIn: Double?
    var final: Bool
    var issuedAt: Date

    var id: String { "\(key)|\(day)" }
}

struct WinterObsHourlyRow: Sendable, Equatable {
    var key: String
    var issuedAt: Date
    /// Hour-ending unix → precip kind character. Absent hours are missing keys, not `n`.
    var hours: [String: String]

    var id: String { key }
}

/// Versioned winter files beside `verified.jsonl`. Not part of accuracy.json and not synced.
public actor WinterStore {
    public nonisolated let generation = WinterGeneration()
    private let directory: URL
    private let now: @Sendable () -> Date
    private let caps: WinterCaps
    private var daily: [String: WinterDailyRow] = [:]
    private var hourly: [String: WinterHourlyRow] = [:]
    private var obsDaily: [String: WinterObsDailyRow] = [:]
    private var obsHourly: [String: WinterObsHourlyRow] = [:]
    private var frozen: Set<String> = []
    private var loaded = false
    private var disabled = false
    private var loadCount = 0
    private var latchArmed = false
    private var entered = false
    private var latchWaiter: CheckedContinuation<Void, Never>?
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var scorecardAt: Date?
    private var batching = false
    private var dirty: Set<String> = []
    private var writeCount = 0

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }, caps: WinterCaps = .production) {
        self.directory = directory
        self.now = now
        self.caps = caps
    }

    public func testingArmLatch() {
        latchArmed = true
        entered = false
    }

    public func testingWaitUntilLatched() async {
        if entered { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            if entered { c.resume() } else { enteredWaiter = c }
        }
    }

    public func testingReleaseLatch() {
        latchArmed = false
        latchWaiter?.resume()
        latchWaiter = nil
    }

    public func testingLoadCount() -> Int { loadCount }

    public func isDisabled() -> Bool { disabled }

    public func testingDailyCount() -> Int { daily.count }
    public func testingHourlyCount() -> Int { hourly.count }
    public func testingWriteCount() -> Int { writeCount }

    /// Reads the files once. A latched collector stops here, before the read, so the forecast path can
    /// be shown to have returned without waiting (A5).
    public func prepare(expectedGeneration: Int) async -> Bool {
        await awaitLatch()
        guard generation.current() == expectedGeneration, !disabled else { return false }
        loadCount += 1
        if !loaded {
            loadFromDisk()
            loaded = true
        }
        return generation.current() == expectedGeneration && !disabled
    }

    public func reset() {
        generation.bump()
        daily = [:]; hourly = [:]; obsDaily = [:]; obsHourly = [:]
        frozen = []; loaded = true; disabled = false; scorecardAt = nil
        batching = false
        dirty = []
        for name in WinterFiles.all {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Deletes files without bumping. `absorb` bumps the generation itself, then calls this off the verifier.
    public func discardFiles() {
        daily = [:]; hourly = [:]; obsDaily = [:]; obsHourly = [:]
        loaded = true
        scorecardAt = nil
        batching = false
        dirty = []
        for name in WinterFiles.all {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    public func hasDaily(key: String, day: String) -> Bool {
        daily.values.contains { $0.key == key && $0.day == day }
    }

    /// A compact zero row does not count. The grid stays quiet until the gate is on or some total is above zero.
    func hasNonZeroDaily(key: String) -> Bool {
        hasNonZeroDaily(key: key, sinceDay: "0000-01-01")
    }

    /// Non-zero snowfall on or after `sinceDay` (`YYYY-MM-DD`). No upper bound: a future row still counts (A17).
    func hasNonZeroDaily(key: String, sinceDay: String) -> Bool {
        daily.values.contains { row in
            guard row.key == key, row.day >= sinceDay else { return false }
            let values = [row.old7, row.nbm, row.kuchera, row.kucheraSfc, row.mix, row.shown, row.nws]
            return values.contains { ($0 ?? 0) > 0 }
        }
    }

    /// Past issuance days that are inside the observation window and still lack a final obs row.
    func pendingObservationDays(key: String, today: String, timeZone: TimeZone, now: Date,
                                factory: WinterCalendarFactory) -> [String] {
        let days = Set(daily.values.filter { $0.key == key && $0.day < today }.map(\.day))
        return days.filter { day in
            let when = WinterObservations.timing(day: day, timeZone: timeZone, now: now, factory: factory)
            if when == .tooSoon { return false }
            if !WinterObservations.withinObservationHorizon(day: day, timeZone: timeZone, now: now, factory: factory) {
                return false
            }
            if let existing = obsDaily["\(key)|\(day)"], existing.final { return false }
            return true
        }.sorted()
    }

    /// Collect calls this so each changed file is written once, at `endBatch`.
    func beginBatch() {
        batching = true
    }

    func endBatch(expectedGeneration: Int) {
        let names = dirty
        batching = false
        dirty = []
        guard generation.current() == expectedGeneration else { return }
        persist(names, expectedGeneration: expectedGeneration)
    }

    public func scorecardAge(now: Date) -> TimeInterval? {
        scorecardAt.map { now.timeIntervalSince($0) }
    }

    func dailyRows() -> [WinterDailyRow] { Array(daily.values) }
    func obsDailyRows() -> [WinterObsDailyRow] { Array(obsDaily.values) }
    func obsHourlyRows() -> [WinterObsHourlyRow] { Array(obsHourly.values) }
    func hourlyRows() -> [WinterHourlyRow] { Array(hourly.values) }

    public func fileBytes() -> (daily: Int, hourly: Int, obs: Int) {
        let d = size(WinterFiles.daily)
        let h = size(WinterFiles.hourly)
        let o = size(WinterFiles.obsDaily) + size(WinterFiles.obsHourly)
        return (d, h, o)
    }

    func upsertDaily(_ row: WinterDailyRow, expectedGeneration: Int) {
        guard generation.current() == expectedGeneration else { return }
        ensureLoaded()
        guard !frozen.contains(WinterFiles.daily), !disabled else { return }
        if let existing = daily[row.id] {
            var kept = existing
            var changed = false
            if kept.nws == nil, row.nws != nil { kept.nws = row.nws; changed = true }
            if kept.nwsQpfMm == nil, row.nwsQpfMm != nil { kept.nwsQpfMm = row.nwsQpfMm; changed = true }
            if kept.nwsIceMm == nil, row.nwsIceMm != nil { kept.nwsIceMm = row.nwsIceMm; changed = true }
            guard changed else { return }
            daily[row.id] = kept
        } else {
            daily[row.id] = row
        }
        trimDaily()
        mark(WinterFiles.daily, expectedGeneration: expectedGeneration)
    }

    func upsertHourly(_ row: WinterHourlyRow, expectedGeneration: Int) {
        guard generation.current() == expectedGeneration else { return }
        ensureLoaded()
        guard !frozen.contains(WinterFiles.hourly), !disabled else { return }
        if row.allNone || hourly[row.id] != nil { return }
        hourly[row.id] = row
        trimHourly()
        mark(WinterFiles.hourly, expectedGeneration: expectedGeneration)
    }

    /// Fills the NWS string of one issuance hour. An all-`n` string is a real forecast and is left alone.
    public func fillHourlyNWS(key: String, hour: Int, nws: String, expectedGeneration: Int) {
        guard generation.current() == expectedGeneration else { return }
        guard !frozen.contains(WinterFiles.hourly), !disabled else { return }
        guard var row = hourly["\(key)|\(hour)"], row.nws.allSatisfy({ $0 == "n" }), !nws.allSatisfy({ $0 == "n" }) else { return }
        row.nws = nws
        hourly[row.id] = row
        mark(WinterFiles.hourly, expectedGeneration: expectedGeneration)
    }

    func upsertObsDaily(_ row: WinterObsDailyRow, expectedGeneration: Int) {
        guard generation.current() == expectedGeneration else { return }
        ensureLoaded()
        guard !frozen.contains(WinterFiles.obsDaily), !disabled else { return }
        if let existing = obsDaily[row.id], existing.final { return }
        obsDaily[row.id] = row
        trimObs()
        mark(WinterFiles.obsDaily, expectedGeneration: expectedGeneration)
    }

    public func mergeObsHourly(key: String, issuedAt: Date, hours: [String: String], expectedGeneration: Int) {
        guard generation.current() == expectedGeneration else { return }
        ensureLoaded()
        guard !frozen.contains(WinterFiles.obsHourly), !disabled else { return }
        var row = obsHourly[key] ?? WinterObsHourlyRow(key: key, issuedAt: issuedAt, hours: [:])
        var changed = obsHourly[key] == nil
        for (hour, kind) in hours where row.hours[hour] != kind {
            row.hours[hour] = kind
            changed = true
        }
        guard changed else { return }
        row.issuedAt = issuedAt
        obsHourly[key] = row
        trimObs()
        mark(WinterFiles.obsHourly, expectedGeneration: expectedGeneration)
    }

    public func writeScorecard(json: Data, text: String, at: Date, expectedGeneration: Int) {
        guard generation.current() == expectedGeneration else { return }
        guard !disabled else { return }
        scorecardAt = at
        write(json, name: WinterFiles.scorecardJSON, expectedGeneration: expectedGeneration)
        write(Data(text.utf8), name: WinterFiles.scorecardText, expectedGeneration: expectedGeneration)
    }

    private func ensureLoaded() {
        if !loaded {
            loadFromDisk()
            loaded = true
        }
    }

    private func awaitLatch() async {
        guard latchArmed else { return }
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            if !latchArmed { c.resume(); return }
            latchWaiter = c
        }
    }

    private func loadFromDisk() {
        sweepTempFiles()
        load(WinterFiles.daily) { obj in
            guard let row = Self.dailyRow(obj) else { return }
            daily[row.id] = row
        }
        load(WinterFiles.hourly) { obj in
            guard let row = Self.hourlyRow(obj) else { return }
            hourly[row.id] = row
        }
        load(WinterFiles.obsDaily) { obj in
            guard let row = Self.obsDailyRow(obj) else { return }
            obsDaily[row.id] = row
        }
        load(WinterFiles.obsHourly) { obj in
            guard let row = Self.obsHourlyRow(obj) else { return }
            obsHourly[row.id] = row
        }
        if let data = try? Data(contentsOf: directory.appendingPathComponent(WinterFiles.scorecardJSON)),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let at = NWSGrid.number(obj["at"]) {
            scorecardAt = Date(timeIntervalSince1970: at)
        }
        retain()
    }

    private func load(_ name: String, keep: ( [String: Any]) -> Void) {
        let url = directory.appendingPathComponent(name)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var sawUnknown = false
        var rows: [[String: Any]] = []
        for line in text.split(whereSeparator: \.isNewline) where !line.isEmpty {
            guard let data = String(line).data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if obj["v"] == nil { continue }
            if NWSGrid.number(obj["v"]) != 1 { sawUnknown = true; continue }
            rows.append(obj)
        }
        if sawUnknown {
            frozen.insert(name)
            return
        }
        for obj in rows { keep(obj) }
    }

    private func retain() {
        let cutoffDaily = now().addingTimeInterval(-WinterConstants.dailyRetentionDays * 86400)
        daily = daily.filter { _, row in
            guard let start = WinterDates.startOfDay(row.day, timeZone: TimeZone(secondsFromGMT: 0)!) else { return true }
            return start >= cutoffDaily.addingTimeInterval(-2 * 86400)
        }
        let cutoffHourly = now().addingTimeInterval(-WinterConstants.hourlyRetentionDays * 86400)
        hourly = hourly.filter { $0.value.issuedAt >= cutoffHourly }
        obsDaily = obsDaily.filter { _, row in
            guard let start = WinterDates.startOfDay(row.day, timeZone: TimeZone(secondsFromGMT: 0)!) else { return true }
            return start >= cutoffDaily.addingTimeInterval(-2 * 86400)
        }
    }

    private func trimDaily() {
        trim(&daily, cap: caps.daily, issued: { $0.issuedAt }, encode: Self.dailyJSON)
    }

    private func trimHourly() {
        trim(&hourly, cap: caps.hourly, issued: { $0.issuedAt }, encode: Self.hourlyJSON)
    }

    private func trimObs() {
        var guardCount = obsDaily.count + obsHourly.count + 2
        while guardCount > 0 {
            guardCount -= 1
            let bytes = encoded(obsDaily.values.map(Self.obsDailyJSON)).count + encoded(obsHourly.values.map(Self.obsHourlyJSON)).count
            if bytes <= caps.obs { return }
            let oldestDaily = obsDaily.values.min { $0.issuedAt < $1.issuedAt }
            let oldestHourly = obsHourly.values.min { $0.issuedAt < $1.issuedAt }
            switch (oldestDaily, oldestHourly) {
            case let (d?, h?) where d.issuedAt <= h.issuedAt: obsDaily[d.id] = nil
            case let (_, h?): obsHourly[h.id] = nil
            case let (d?, _): obsDaily[d.id] = nil
            case (nil, nil): return
            }
        }
    }

    private func trim<T>(_ rows: inout [String: T], cap: Int, issued: (T) -> Date, encode: (T) -> [String: Any]) {
        var guardCount = rows.count + 2
        while guardCount > 0 {
            guardCount -= 1
            if encoded(rows.values.map(encode)).count <= cap { return }
            guard let oldest = rows.min(by: { issued($0.value) < issued($1.value) }) else { return }
            rows[oldest.key] = nil
        }
    }

    private func mark(_ name: String, expectedGeneration: Int) {
        dirty.insert(name)
        guard !batching else { return }
        persist([name], expectedGeneration: expectedGeneration)
        dirty.remove(name)
    }

    private func persist(_ names: Set<String>, expectedGeneration: Int) {
        if names.contains(WinterFiles.daily) { writeDaily(expectedGeneration) }
        if names.contains(WinterFiles.hourly) { writeHourly(expectedGeneration) }
        if names.contains(WinterFiles.obsDaily) {
            write(encoded(obsDaily.values.sorted { $0.issuedAt < $1.issuedAt }.map(Self.obsDailyJSON)),
                  name: WinterFiles.obsDaily, expectedGeneration: expectedGeneration)
        }
        if names.contains(WinterFiles.obsHourly) {
            write(encoded(obsHourly.values.sorted { $0.issuedAt < $1.issuedAt }.map(Self.obsHourlyJSON)),
                  name: WinterFiles.obsHourly, expectedGeneration: expectedGeneration)
        }
    }

    private func writeDaily(_ expected: Int) {
        write(encoded(daily.values.sorted { $0.issuedAt < $1.issuedAt }.map(Self.dailyJSON)),
              name: WinterFiles.daily, expectedGeneration: expected)
    }

    private func writeHourly(_ expected: Int) {
        write(encoded(hourly.values.sorted { $0.issuedAt < $1.issuedAt }.map(Self.hourlyJSON)),
              name: WinterFiles.hourly, expectedGeneration: expected)
    }

    private func encoded(_ objects: [[String: Any]]) -> Data {
        var lines: [String] = []
        for obj in objects {
            guard JSONSerialization.isValidJSONObject(obj),
                  let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                  let line = String(data: data, encoding: .utf8) else { continue }
            lines.append(line)
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    /// Temp file in the same directory, then POSIX `rename`, which replaces the destination on APFS and ext4.
    private func write(_ data: Data, name: String, expectedGeneration: Int) {
        guard generation.current() == expectedGeneration else { return }
        guard !frozen.contains(name) else { return }
        let tmp = directory.appendingPathComponent("\(name).tmp-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: tmp)
            guard generation.current() == expectedGeneration else {
                try? FileManager.default.removeItem(at: tmp)
                return
            }
            let url = directory.appendingPathComponent(name)
            let replaced = tmp.path.withCString { src in
                url.path.withCString { dst in
                    rename(src, dst) == 0
                }
            }
            if !replaced {
                try? FileManager.default.removeItem(at: tmp)
                disabled = true
                return
            }
            writeCount += 1
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            disabled = true
        }
    }

    private func sweepTempFiles() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix("winter-") && name.contains(".tmp-") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private func size(_ name: String) -> Int {
        let url = directory.appendingPathComponent(name)
        let n = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return n
    }

    private static func dailyJSON(_ row: WinterDailyRow) -> [String: Any] {
        var o: [String: Any] = ["v": 1, "k": row.key, "day": row.day, "lead": row.lead,
                                "issued": row.issuedAt.timeIntervalSince1970, "hoursElapsed": row.hoursElapsed,
                                "applied": row.applied]
        if row.qa { o["qa"] = true }
        num(&o, "old7", row.old7)
        num(&o, "nbm", row.nbm)
        num(&o, "kuchera", row.kuchera)
        num(&o, "kucheraSfc", row.kucheraSfc)
        num(&o, "mix", row.mix)
        num(&o, "shown", row.shown)
        num(&o, "nws", row.nws)
        num(&o, "nwsQpfMm", row.nwsQpfMm)
        num(&o, "nwsIceMm", row.nwsIceMm)
        if let h = row.validHours { o["validHours"] = h }
        return o
    }

    private static func hourlyJSON(_ row: WinterHourlyRow) -> [String: Any] {
        var o: [String: Any] = ["v": 1, "k": row.key, "hour": row.hour,
                                "issued": row.issuedAt.timeIntervalSince1970,
                                "model": row.model, "nws": row.nws]
        if row.qa { o["qa"] = true }
        return o
    }

    private static func obsDailyJSON(_ row: WinterObsDailyRow) -> [String: Any] {
        var o: [String: Any] = ["v": 1, "k": row.key, "day": row.day, "final": row.final,
                                "issued": row.issuedAt.timeIntervalSince1970]
        num(&o, "snowIn", row.snowIn)
        num(&o, "precipIn", row.precipIn)
        return o
    }

    private static func obsHourlyJSON(_ row: WinterObsHourlyRow) -> [String: Any] {
        ["v": 1, "k": row.key, "issued": row.issuedAt.timeIntervalSince1970, "hours": row.hours]
    }

    private static func num(_ o: inout [String: Any], _ key: String, _ value: Double?) {
        if let value { o[key] = value }
    }

    private static func dailyRow(_ o: [String: Any]) -> WinterDailyRow? {
        guard let key = o["k"] as? String, let day = o["day"] as? String,
              let lead = NWSGrid.number(o["lead"]), let issued = NWSGrid.number(o["issued"]) else { return nil }
        return WinterDailyRow(key: key, day: day, lead: Int(lead), issuedAt: Date(timeIntervalSince1970: issued),
                              hoursElapsed: NWSGrid.number(o["hoursElapsed"]) ?? 0, qa: (o["qa"] as? Bool) ?? false,
                              old7: NWSGrid.number(o["old7"]), nbm: NWSGrid.number(o["nbm"]),
                              kuchera: NWSGrid.number(o["kuchera"]), kucheraSfc: NWSGrid.number(o["kucheraSfc"]),
                              mix: NWSGrid.number(o["mix"]), shown: NWSGrid.number(o["shown"]),
                              nws: NWSGrid.number(o["nws"]), nwsQpfMm: NWSGrid.number(o["nwsQpfMm"]),
                              nwsIceMm: NWSGrid.number(o["nwsIceMm"]),
                              validHours: NWSGrid.number(o["validHours"]).map { Int($0) },
                              applied: (o["applied"] as? Bool) ?? false)
    }

    private static func hourlyRow(_ o: [String: Any]) -> WinterHourlyRow? {
        guard let key = o["k"] as? String, let hour = NWSGrid.number(o["hour"]),
              let issued = NWSGrid.number(o["issued"]),
              let model = o["model"] as? String, let nws = o["nws"] as? String else { return nil }
        return WinterHourlyRow(key: key, hour: Int(hour), issuedAt: Date(timeIntervalSince1970: issued),
                               model: model, nws: nws, qa: (o["qa"] as? Bool) ?? false)
    }

    private static func obsDailyRow(_ o: [String: Any]) -> WinterObsDailyRow? {
        guard let key = o["k"] as? String, let day = o["day"] as? String,
              let issued = NWSGrid.number(o["issued"]) else { return nil }
        return WinterObsDailyRow(key: key, day: day, snowIn: NWSGrid.number(o["snowIn"]),
                                 precipIn: NWSGrid.number(o["precipIn"]), final: (o["final"] as? Bool) ?? false,
                                 issuedAt: Date(timeIntervalSince1970: issued))
    }

    private static func obsHourlyRow(_ o: [String: Any]) -> WinterObsHourlyRow? {
        guard let key = o["k"] as? String, let issued = NWSGrid.number(o["issued"]) else { return nil }
        let hours = (o["hours"] as? [String: String]) ?? stringMap(o["hours"])
        return WinterObsHourlyRow(key: key, issuedAt: Date(timeIntervalSince1970: issued), hours: hours)
    }

    private static func stringMap(_ raw: Any?) -> [String: String] {
        guard let dict = NWSGrid.dictionary(raw) else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in dict { if let s = v as? String { out[k] = s } }
        return out
    }
}
