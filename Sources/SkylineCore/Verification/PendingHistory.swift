import Foundation

/// Pending forecasts awaiting observations, packed per city in flat arrays instead of keeping thousands of
/// `[String: SourceValues]` dictionaries in memory. Nothing is rounded, and `pending.jsonl` stays unchanged.
struct PendingHistory: Sendable {
    private var cities: [String: PendingCity] = [:]

    var count: Int { cities.values.reduce(0) { $0 + $1.masks.count } }
    var keys: [String] { cities.keys.sorted() }
    var isEmpty: Bool { cities.isEmpty }

    func count(for key: String) -> Int { cities[key]?.masks.count ?? 0 }

    mutating func append(_ record: ForecastRecord) {
        cities[record.loc, default: PendingCity()].append(record)
    }

    mutating func append(contentsOf records: [ForecastRecord]) {
        for record in records { append(record) }
    }

    /// Caps a single city to at most `limit` newest records (by valid time). Returns true if any were dropped.
    mutating func capCity(_ key: String, limit: Int) -> Bool {
        guard let city = cities[key], city.masks.count > limit else { return false }
        let kept = city.keepingNewest(limit: limit)
        cities[key] = kept.masks.isEmpty ? nil : kept
        return true
    }

    /// Returns one city's pending records whose valid time is `<= cutoff`.
    func records(for key: String, validAtOrBefore cutoff: Date) -> [ForecastRecord] {
        cities[key]?.records(loc: key, validAtOrBefore: cutoff) ?? []
    }

    /// Streams all pending records in deterministic city order.
    func forEach(_ body: (ForecastRecord) -> Void) {
        for key in keys {
            cities[key]?.forEach(loc: key, body)
        }
    }

    /// All pending records (for tests / rewrite).
    func allRecords() -> [ForecastRecord] {
        var out: [ForecastRecord] = []
        out.reserveCapacity(count)
        forEach { out.append($0) }
        return out
    }

    /// Filters a single city's pending records in place. Returns true if any record was dropped.
    @discardableResult
    mutating func filterCity(_ key: String, keeping predicate: (ForecastRecord) -> Bool) -> Bool {
        guard let city = cities[key] else { return false }
        guard let kept = city.filtering(loc: key, keeping: predicate) else { return false }
        cities[key] = kept.masks.isEmpty ? nil : kept
        return true
    }

    /// Drops pending records issued before `cutoff` across all cities. Returns true if any were dropped.
    @discardableResult
    mutating func removeAll(issuedBefore cutoff: Date) -> Bool {
        let cut = cutoff.timeIntervalSinceReferenceDate
        var changed = false
        for key in Array(cities.keys) {
            guard let city = cities[key], let kept = city.keeping(where: { issued, _ in issued >= cut }) else { continue }
            cities[key] = kept.masks.isEmpty ? nil : kept
            changed = true
        }
        return changed
    }

    /// Reads `pending.jsonl` line-by-line into packed storage.
    static func read(_ url: URL) -> PendingHistory {
        var history = PendingHistory()
        guard let file = try? Data(contentsOf: url, options: .mappedIfSafe) else { return history }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let newline = UInt8(ascii: "\n")
        file.withUnsafeBytes { bytes in
            for line in bytes.split(separator: newline) {
                guard let record = try? decoder.decode(ForecastRecord.self, from: Data(line)) else { continue }
                history.append(record)
            }
        }
        return history
    }
}

private struct PendingCity {
    var times: [Double] = []
    var masks: [UInt64] = []
    var values: [Double] = []
    var others: [Int: [String: SourceValues]] = [:]

    private enum Bit {
        static let names = VerificationSource.allCases.prefix(11).map(\.rawValue)
        static let known = Set(names)
        static let numbers: UInt64 = {
            var bits: UInt64 = 0
            for source in names.indices { bits |= 0b11110 << UInt64(5 * source) }
            return bits
        }()

        static func isSet(_ mask: UInt64, _ bit: Int) -> Bool { mask & (1 << UInt64(bit)) != 0 }
    }

    private static func numbers(in mask: UInt64) -> Int { (mask & Bit.numbers).nonzeroBitCount }

    mutating func append(_ record: ForecastRecord) {
        var mask: UInt64 = 0
        var numbers: [Double] = []
        func add(_ value: Double?, _ bit: Int) {
            guard let value else { return }
            mask |= 1 << UInt64(bit)
            numbers.append(value)
        }
        var known = 0
        for (source, name) in Bit.names.enumerated() {
            guard let v = record.f[name] else { continue }
            known += 1
            let bit = 5 * source
            mask |= 1 << UInt64(bit)
            add(v.t, bit + 1); add(v.pop, bit + 2); add(v.p, bit + 3); add(v.w, bit + 4)
        }
        if record.f.count > known { others[masks.count] = record.f.filter { !Bit.known.contains($0.key) } }
        times.append(record.issued.timeIntervalSinceReferenceDate)
        times.append(record.valid.timeIntervalSinceReferenceDate)
        masks.append(mask)
        values.append(contentsOf: numbers)
    }

    private func record(_ row: Int, valuesAt start: Int, loc: String) -> ForecastRecord {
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
        return ForecastRecord(
            loc: loc,
            issued: Date(timeIntervalSinceReferenceDate: times[2 * row]),
            valid: Date(timeIntervalSinceReferenceDate: times[2 * row + 1]),
            f: f
        )
    }

    func forEach(loc: String, _ body: (ForecastRecord) -> Void) {
        var at = 0
        for row in masks.indices {
            body(record(row, valuesAt: at, loc: loc))
            at += Self.numbers(in: masks[row])
        }
    }

    func records(loc: String, validAtOrBefore cutoff: Date) -> [ForecastRecord] {
        let cut = cutoff.timeIntervalSinceReferenceDate
        var out: [ForecastRecord] = []
        var at = 0
        for row in masks.indices {
            if times[2 * row + 1] <= cut {
                out.append(record(row, valuesAt: at, loc: loc))
            }
            at += Self.numbers(in: masks[row])
        }
        return out
    }

    func keeping(where wanted: (_ issued: Double, _ valid: Double) -> Bool) -> PendingCity? {
        let keep = masks.indices.map { wanted(times[2 * $0], times[2 * $0 + 1]) }
        guard keep.contains(false) else { return nil }
        return copyRows(where: { keep[$0] })
    }

    func filtering(loc: String, keeping predicate: (ForecastRecord) -> Bool) -> PendingCity? {
        var keep = Array(repeating: false, count: masks.count)
        var dropped = false
        var at = 0
        for row in masks.indices {
            let ok = predicate(record(row, valuesAt: at, loc: loc))
            keep[row] = ok
            if !ok { dropped = true }
            at += Self.numbers(in: masks[row])
        }
        guard dropped else { return nil }
        return copyRows(where: { keep[$0] })
    }

    func keepingNewest(limit: Int) -> PendingCity {
        guard limit > 0 else { return PendingCity() }
        let dropCount = masks.count - limit
        guard dropCount > 0 else { return self }
        let sortedByValid = masks.indices.sorted { times[2 * $0 + 1] < times[2 * $1 + 1] }
        let drop = Set(sortedByValid.prefix(dropCount))
        return copyRows(where: { !drop.contains($0) })
    }

    private func copyRows(where keep: (Int) -> Bool) -> PendingCity {
        var out = PendingCity()
        var at = 0
        for row in masks.indices {
            let end = at + Self.numbers(in: masks[row])
            if keep(row) {
                if let other = others[row] { out.others[out.masks.count] = other }
                out.times.append(contentsOf: times[(2 * row)..<(2 * row + 2)])
                out.masks.append(masks[row])
                out.values.append(contentsOf: values[at..<end])
            }
            at = end
        }
        return out
    }
}
