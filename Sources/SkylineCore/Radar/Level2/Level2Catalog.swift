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

    /// Closest volume within `tolerance` (IEM scan times are whole minutes). A volume is used once.
    public static func match(times: [Date], volumes: [Volume], tolerance: TimeInterval = 90) -> [Date: Volume] {
        var used: Set<String> = []
        var out: [Date: Volume] = [:]
        for time in times {
            guard let best = volumes
                .filter({ !used.contains($0.prefix) && abs($0.time.timeIntervalSince(time)) <= tolerance })
                .min(by: { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) })
            else { continue }
            used.insert(best.prefix)
            out[time] = best
        }
        return out
    }

    /// Appends `#l2=` / `&l2=` on observed frames that have a volume. Forecast frames are unchanged.
    /// The fragment is never sent to IEM (`RadarQC.fragment` strips it). Unknown keys already survive retag.
    public static func attach(_ frames: [RadarFrame], volumes: [Volume], tolerance: TimeInterval = 90) -> [RadarFrame] {
        let hits = match(times: frames.map(\.time), volumes: volumes, tolerance: tolerance)
        return frames.map { frame in
            guard !frame.isForecast, let volume = hits[frame.time], !frame.urlTemplate.contains("l2=") else { return frame }
            var copy = frame
            copy.urlTemplate += (frame.urlTemplate.contains("#") ? "&" : "#") + "l2=" + volume.prefix
            return copy
        }
    }

    public struct ListPage: Equatable, Sendable {
        public var keys: [String]
        public var truncated: Bool
        public var token: String?
    }

    /// S3 ListObjectsV2. A small scanner, not a general XML parser: only `<Key>`, `<IsTruncated>` and
    /// `<NextContinuationToken>` are read.
    public static func parseList(_ xml: String) -> ListPage {
        ListPage(keys: values("Key", in: xml), truncated: values("IsTruncated", in: xml).last == "true",
                 token: values("NextContinuationToken", in: xml).last)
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
