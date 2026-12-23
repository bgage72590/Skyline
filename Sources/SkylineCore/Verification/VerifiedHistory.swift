import Foundation

/// Every city's checked forecasts, packed. A `VerifiedRecord` takes about 1.7 KB in memory, because its forecasts
/// sit in a dictionary of optionals; packed, it takes about 270 bytes. Nothing is rounded, and a city's records come
/// back in the order they were added.
///
/// A value type, so a copy can be read off the verifier's actor while the actor adds to its own.
struct VerifiedHistory: Sendable {
    private var cities: [String: City] = [:]

    var count: Int { cities.values.reduce(0) { $0 + $1.masks.count } }
    /// The cities with records, in a fixed order.
    var keys: [String] { cities.keys.sorted() }

    func count(for key: String) -> Int { cities[key]?.masks.count ?? 0 }

    mutating func append(_ record: VerifiedRecord) {
        cities[record.r.loc, default: City()].append(record)
    }

    /// One city's records, all of them or those valid from `since` on.
    func records(for key: String, since: Date = .distantPast) -> [VerifiedRecord] {
        cities[key]?.records(loc: key, since: since) ?? []
    }

    /// The newest `limit` records of all cities valid from `since` on, plus any others valid in the oldest hour of those.
    func newest(_ limit: Int, since: Date) -> [VerifiedRecord] {
        var from = since
        let hours = cities.values.flatMap { $0.validTimes(from: since) }
        if hours.count > limit, limit > 0 {
            from = Date(timeIntervalSinceReferenceDate: hours.sorted()[hours.count - limit])
        }
        return keys.flatMap { records(for: $0, since: from) }
    }

    func earliestIssued(for key: String) -> Date? { cities[key]?.earliestIssued }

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
        for key in cities.keys {
            guard let kept = cities[key]?.keeping(wanted) else { continue }
            cities[key] = kept.masks.isEmpty ? nil : kept
            changed.insert(key)
        }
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
            let (added, rewrote) = cities[key, default: City()].merge(records, loc: key)
            if rewrote { out.rewrote = true }
            if rewrote || !added.isEmpty { out.cities.insert(key) }
            out.added += added
        }
        return out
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
}

/// One city's records, side by side in three arrays.
private struct City {
    /// Issued and valid, two numbers a record, as `Date` holds them.
    var times: [Double] = []
    /// Which values a record has, see `Bit`.
    var masks: [UInt64] = []
    /// The values themselves, only those a record has.
    var values: [Double] = []
    /// Sources this build doesn't know, by record: a newer build on another Mac may share some.
    var others: [Int: [String: SourceValues]] = [:]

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
        return VerifiedRecord(ForecastRecord(loc: loc, issued: Date(timeIntervalSinceReferenceDate: times[2 * row]),
                                             valid: Date(timeIntervalSinceReferenceDate: times[2 * row + 1]), f: f), o)
    }

    func records(loc: String, since: Date = .distantPast) -> [VerifiedRecord] {
        var out: [VerifiedRecord] = []
        var at = 0
        for row in masks.indices {
            if times[2 * row + 1] >= since.timeIntervalSinceReferenceDate { out.append(record(row, valuesAt: at, loc: loc)) }
            at += Self.numbers(in: masks[row])
        }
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
}
