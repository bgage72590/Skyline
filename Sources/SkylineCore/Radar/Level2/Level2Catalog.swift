import Foundation

/// Chunk-bucket keys and the `#l2=` fragment that ties an IEM scan to one volume.
public enum Level2Catalog {
    /// `KOKX/384/20261216-022426`. Chunks are `{prefix}-{ccc}-{S|I|E}`.
    public struct Volume: Hashable, Sendable {
        public var site: String
        public var id: String
        public var time: Date
        public var prefix: String

        public init(site: String, id: String, time: Date, prefix: String) {
            self.site = site
            self.id = id
            self.time = time
            self.prefix = prefix
        }
    }

    /// The low-level scan one frame shows. IEM lists a scan under the minute its antenna pass began, seconds
    /// cut off. In storms (SAILS, MRLE) the radar repeats the lowest pass partway through a volume, and each
    /// repeat is listed too, so one volume can hold several frames.
    public struct Scan: Hashable, Sendable {
        public var volume: Volume
        public var minute: Date
        /// The pass the volume opened with. False for a repeat.
        public var isOpening: Bool
        /// Unlike the volume's name, never the same for two passes of it.
        public var id: String { "\(volume.prefix)@\(Int(minute.timeIntervalSince1970))" }

        public init(volume: Volume, minute: Date, isOpening: Bool) {
            self.volume = volume
            self.minute = minute
            self.isOpening = isOpening
        }

        /// Whether a pass that began at `date` is this one. IEM has rounded 20:35:59.6 up to 20:36.
        public func holds(passBeganAt date: Date) -> Bool {
            let offset = date.timeIntervalSince(minute)
            return offset >= -2 && offset < 60
        }
    }

    public struct ParsedKey: Equatable, Sendable {
        public var volume: Volume
        public var chunk: Int
        public var kind: Character
    }

    /// `KOKX/384/20261216-022426-001-S`.
    public static func parseKey(_ key: String) -> ParsedKey? {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[0].allSatisfy({ $0.isASCII && $0.isUppercase }),
              (1...3).contains(parts[1].count), parts[1].allSatisfy(\.isNumber) else { return nil }
        let name = parts[2]
        // YYYYMMDD-HHMMSS-CCC-K
        // YYYYMMDD-HHMMSS-CCC-K is 21 characters.
        guard name.count == 21, name[name.index(name.startIndex, offsetBy: 8)] == "-",
              name[name.index(name.startIndex, offsetBy: 15)] == "-",
              name[name.index(name.startIndex, offsetBy: 19)] == "-" else { return nil }
        let stamp = name.prefix(15)
        let chunkText = name.dropFirst(16).prefix(3)
        let kind = name.last!
        guard kind == "S" || kind == "I" || kind == "E", let chunk = Int(chunkText),
              let time = date(String(stamp)) else { return nil }
        let site = String(parts[0])
        let id = String(parts[1])
        let prefix = "\(site)/\(id)/\(stamp)"
        return ParsedKey(volume: Volume(site: site, id: id, time: time, prefix: prefix), chunk: chunk, kind: kind)
    }

    /// One volume per prefix. A start chunk is not required: a mid-volume listing still carries the time.
    public static func volumes(from keys: [String]) -> [Volume] {
        var seen: [String: Volume] = [:]
        for key in keys {
            guard let parsed = parseKey(key) else { continue }
            if seen[parsed.volume.prefix] == nil || parsed.kind == "S" {
                seen[parsed.volume.prefix] = parsed.volume
            }
        }
        return seen.values.sorted { $0.time < $1.time }
    }

    /// How long after a volume opens its last low-level pass can begin. The longest seen is 5 minutes.
    public static let matchTolerance: TimeInterval = 360

    /// The scan each frame's time stands for. A volume that opened in that very minute is the answer: its key
    /// carries the same start time IEM cuts the seconds from. Otherwise it is a repeat inside the volume that
    /// was running. Taking whichever volume opened nearest drew a picture up to 5 minutes older than its label.
    public static func match(times: [Date], volumes: [Volume], tolerance: TimeInterval = matchTolerance) -> [Date: Scan] {
        var out: [Date: Scan] = [:]
        for time in times {
            let minute = Date(timeIntervalSince1970: (time.timeIntervalSince1970 / 60).rounded(.down) * 60)
            let started = volumes.filter { $0.time < minute.addingTimeInterval(60) }
            guard let volume = started.max(by: { $0.time < $1.time }),
                  minute.timeIntervalSince(volume.time) <= tolerance else { continue }
            out[time] = Scan(volume: volume, minute: minute, isOpening: volume.time >= minute)
        }
        return out
    }

    /// Appends `#l2=` / `&l2=` on observed frames that have a volume. Forecast frames are unchanged.
    /// The fragment is never sent to IEM (`RadarQC.fragment` strips it). Unknown keys already survive retag.
    public static func attach(_ frames: [RadarFrame], volumes: [Volume], tolerance: TimeInterval = matchTolerance) -> [RadarFrame] {
        let hits = match(times: frames.map(\.time), volumes: volumes, tolerance: tolerance)
        return frames.map { frame in
            guard !frame.isForecast, let scan = hits[frame.time], !frame.urlTemplate.contains("l2=") else { return frame }
            var copy = frame
            copy.urlTemplate += (frame.urlTemplate.contains("#") ? "&" : "#") + "l2=" + scan.volume.prefix
            return copy
        }
    }

    public struct ListPage: Equatable, Sendable {
        public var keys: [String]
        public var prefixes: [String]
        public var truncated: Bool
        public var token: String?
    }

    /// S3 ListObjectsV2. A small scanner, not a general XML parser: only `<Key>`, `<IsTruncated>` and
    /// `<NextContinuationToken>` are read.
    public static func parseList(_ xml: String) -> ListPage {
        ListPage(keys: values("Key", in: xml), prefixes: values("Prefix", in: xml),
                 truncated: values("IsTruncated", in: xml).last == "true",
                 token: values("NextContinuationToken", in: xml).last)
    }

    /// Volume ids from a delimiter listing (`KOKX/398/`). The search prefix itself (`KOKX/`) is skipped.
    /// Ids increase with time and wrap (999 → 1); callers sort numerically, not lexicographically.
    public static func volumeIDs(site: String, prefixes: [String]) -> [Int] {
        let head = site.uppercased() + "/"
        var seen: Set<Int> = []
        var ids: [Int] = []
        for raw in prefixes {
            guard raw.uppercased().hasPrefix(head) else { continue }
            var rest = raw.dropFirst(head.count)
            if rest.hasSuffix("/") { rest = rest.dropLast() }
            guard !rest.isEmpty, rest.allSatisfy(\.isNumber), let id = Int(rest), seen.insert(id).inserted else { continue }
            ids.append(id)
        }
        ids.sort()
        return ids
    }

    /// Index of the newest time. Numeric volume order is increasing, then drops once where the id wraps.
    public static func indexOfNewest(_ times: [Date]) -> Int? {
        guard let first = times.first else { return nil }
        var lo = 0
        var hi = times.count - 1
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let next = mid + 1 <= hi ? times[mid + 1] : nil
            switch newestClimb(first: first, mid: mid, hi: hi, midTime: times[mid], nextTime: next) {
            case .low(let value): lo = value
            case .high(let value): hi = value
            }
        }
        return lo
    }

    enum Climb { case low(Int), high(Int) }

    static func newestClimb(first: Date, mid: Int, hi: Int, midTime: Date, nextTime: Date?) -> Climb {
        if mid != 0, midTime < first { return .high(mid) }
        if mid + 1 <= hi, let nextTime, midTime <= nextTime { return .low(mid + 1) }
        return .high(mid)
    }

    /// `limit` ids beginning at `newestIndex`, walking backward through numeric order and wrapping once.
    public static func recentIDs(_ ids: [Int], newestIndex: Int, limit: Int) -> [Int] {
        guard ids.indices.contains(newestIndex), limit > 0 else { return [] }
        var out: [Int] = []
        var i = newestIndex
        while out.count < limit && out.count < ids.count {
            out.append(ids[i])
            let prev = i == 0 ? ids.count - 1 : i - 1
            if prev == newestIndex { break }
            i = prev
        }
        return out
    }

    static func date(_ stamp: String) -> Date? {
        // YYYYMMDD-HHMMSS
        guard stamp.count == 15, stamp[stamp.index(stamp.startIndex, offsetBy: 8)] == "-" else { return nil }
        func n(_ from: Int, _ count: Int) -> Int? {
            let start = stamp.index(stamp.startIndex, offsetBy: from)
            return Int(stamp[start..<stamp.index(start, offsetBy: count)])
        }
        guard let year = n(0, 4), let month = n(4, 2), let day = n(6, 2),
              let hour = n(9, 2), let minute = n(11, 2), let second = n(13, 2) else { return nil }
        var parts = DateComponents()
        parts.calendar = Calendar(identifier: .gregorian)
        parts.timeZone = TimeZone(identifier: "UTC")
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = hour
        parts.minute = minute
        parts.second = second
        return parts.date
    }

    private static func values(_ tag: String, in xml: String) -> [String] {
        var out: [String] = []
        var rest = xml[...]
        let open = "<\(tag)>"
        let close = "</\(tag)>"
        while let start = rest.range(of: open) {
            rest = rest[start.upperBound...]
            guard let end = rest.range(of: close) else { break }
            out.append(unescape(String(rest[..<end.lowerBound])))
            rest = rest[end.upperBound...]
        }
        return out
    }

    private static func unescape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }
}
