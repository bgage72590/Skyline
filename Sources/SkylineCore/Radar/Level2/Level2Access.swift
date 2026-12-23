import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Hosts for NEXRAD Level II that are not on `HTTPClient.KnownHosts`. `HTTPClient.swift` stays
/// unchanged, so this session is the only one that talks to the chunk bucket.
public enum Level2Hosts {
    /// Unidata's rolling AWS chunk bucket (registry.opendata.aws/noaa-nexrad). Anonymous HTTPS.
    public static let chunkBucket = "unidata-nexrad-level2-chunks.s3.amazonaws.com"

    public static func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == chunkBucket
    }
}

public enum Level2Error: Error, Equatable {
    case disallowedHost
    case badResponse(Int)
    case tooLarge
}

/// HTTPS GET for the chunk bucket only. Redirects that leave the allow-list are refused.
public struct Level2Client: Sendable {
    private let session: URLSession
    public var maxObjectBytes: Int
    public var maxListBytes: Int

    /// `disk` keeps the chunks, for the next time one is asked for.
    public init(session: URLSession? = nil, disk: URLCache? = nil, maxObjectBytes: Int = 2 << 20, maxListBytes: Int = 3 << 20) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 12
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = disk
            config.httpCookieAcceptPolicy = .never
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            self.session = URLSession(configuration: config)
        }
        self.maxObjectBytes = maxObjectBytes
        self.maxListBytes = maxListBytes
    }

    /// Query values are percent-encoded here. `URLComponents.queryItems` leaves `+` raw, and S3 reads
    /// that as a space, so the second listing page is HTTP 400 and the whole station list is dropped.
    static func listURL(prefix: String, token: String?, maxKeys: Int, delimiter: String?) -> URL? {
        var items = [
            ("list-type", "2"),
            ("prefix", prefix),
            ("max-keys", String(maxKeys)),
        ]
        if let delimiter { items.append(("delimiter", delimiter)) }
        if let token { items.append(("continuation-token", token)) }
        let query = items.map { "\($0.0)=\(percentEncode($0.1))" }.joined(separator: "&")
        return URL(string: "https://\(Level2Hosts.chunkBucket)/?\(query)")
    }

    static func objectURL(key: String) -> URL? {
        let path = key.split(separator: "/", omittingEmptySubsequences: false)
            .map { percentEncode(String($0)) }
            .joined(separator: "/")
        return URL(string: "https://\(Level2Hosts.chunkBucket)/\(path)")
    }

    static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    public func listKeys(prefix: String, maxPages: Int = 40, maxKeys: Int = 1000) async throws -> [String] {
        var token: String?
        var keys: [String] = []
        var pages = 0
        while pages < maxPages {
            let page = try await listPage(prefix: prefix, token: token, maxKeys: maxKeys, delimiter: nil)
            keys.append(contentsOf: page.keys)
            pages += 1
            guard page.truncated, let next = page.token, !next.isEmpty else { break }
            token = next
        }
        return keys
    }

    /// Volume folders under `KOKX/`. One page is a few hundred ids, not every chunk in the bucket.
    public func listCommonPrefixes(prefix: String, maxPages: Int = 8) async throws -> [String] {
        var token: String?
        var prefixes: [String] = []
        var pages = 0
        while pages < maxPages {
            let page = try await listPage(prefix: prefix, token: token, maxKeys: 1000, delimiter: "/")
            prefixes.append(contentsOf: page.prefixes)
            pages += 1
            guard page.truncated, let next = page.token, !next.isEmpty else { break }
            token = next
        }
        return prefixes
    }

    public func get(key: String) async throws -> Data {
        guard let url = Self.objectURL(key: key) else { throw Level2Error.disallowedHost }
        guard let disk = session.configuration.urlCache else { return try await get(url, limit: maxObjectBytes) }
        return try await disk.radarFile(url) { try await get(url, limit: maxObjectBytes) }
    }

    private func listPage(prefix: String, token: String?, maxKeys: Int, delimiter: String?) async throws -> Level2Catalog.ListPage {
        guard let url = Self.listURL(prefix: prefix, token: token, maxKeys: maxKeys, delimiter: delimiter) else {
            throw Level2Error.disallowedHost
        }
        let data = try await get(url, limit: maxListBytes)
        guard let xml = String(data: data, encoding: .utf8) else { throw Level2Error.badResponse(0) }
        return Level2Catalog.parseList(xml)
    }

    private func get(_ url: URL, limit: Int) async throws -> Data {
        guard Level2Hosts.allows(url) else { throw Level2Error.disallowedHost }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 12
        request.setValue(URLSessionHTTPClient.genericUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Level2Error.badResponse(0) }
        guard Level2Hosts.allows(http.url ?? url) else { throw Level2Error.disallowedHost }
        guard (200..<300).contains(http.statusCode) else { throw Level2Error.badResponse(http.statusCode) }
        guard data.count <= limit else { throw Level2Error.tooLarge }
        return data
    }
}

/// One station's volume list, shared so a loop doesn't list the bucket once per frame.
public actor Level2Index {
    public static let shared = Level2Index()
    private var cache: [String: (at: Date, volumes: [Level2Catalog.Volume])] = [:]
    private var inflight: [String: Task<[Level2Catalog.Volume], Never>] = [:]
    private let list: @Sendable (String) async -> [Level2Catalog.Volume]
    public var ttl: TimeInterval
    /// A volume that opens in a frame's minute is in the bucket this long after the minute starts.
    static let arrival: TimeInterval = 75

    public init(client: Level2Client = Level2Client(), ttl: TimeInterval = 90) {
        self.init(ttl: ttl) { await Level2Discovery.volumes(icao: $0, client: client) }
    }

    init(ttl: TimeInterval, list: @escaping @Sendable (String) async -> [Level2Catalog.Volume]) {
        self.list = list
        self.ttl = ttl
    }

    /// `newest` is the latest frame to match. A list from before that frame's volume could have arrived is
    /// not used again: the newest picture is the one people look at, and its scan would be missing.
    public func volumes(icao: String, newest: Date? = nil, now: Date = Date()) async -> [Level2Catalog.Volume] {
        if let hit = cache[icao], now.timeIntervalSince(hit.at) < ttl,
           newest.map({ hit.at.timeIntervalSince($0) >= Self.arrival }) ?? true { return hit.volumes }
        if let task = inflight[icao] { return await task.value }
        let list = self.list
        let task = Task<[Level2Catalog.Volume], Never> { await list(icao) }
        inflight[icao] = task
        let volumes = await task.value
        inflight[icao] = nil
        if !volumes.isEmpty { cache[icao] = (now, volumes) }
        return volumes.isEmpty ? (cache[icao]?.volumes ?? []) : volumes
    }
}

/// Recent volumes for one site. Listing `KOKX/` in lexicographic order starts at the oldest chunks
/// (about 35 pages, and page 2 used to 400). Volume folders are one request; the newest id is a
/// binary search because ids wrap at 999.
enum Level2Discovery {
    static func volumes(icao: String, client: Level2Client) async -> [Level2Catalog.Volume] {
        let prefixes: [String]
        do {
            prefixes = try await client.listCommonPrefixes(prefix: icao + "/")
        } catch {
            SkylineLog.radarLevel2("radar level2 site=\(icao) volumes=0 source=iem reason=list-failed error=\(error)")
            return []
        }
        let ids = Level2Catalog.volumeIDs(site: icao, prefixes: prefixes)
        guard !ids.isEmpty else {
            SkylineLog.radarLevel2("radar level2 site=\(icao) volumes=0 source=iem reason=no-prefixes")
            return []
        }
        let cache = ProbeCache()
        guard let newest = await indexOfNewest(ids: ids, site: icao, client: client, cache: cache) else {
            SkylineLog.radarLevel2("radar level2 site=\(icao) prefixes=\(ids.count) volumes=0 source=iem reason=no-newest")
            return []
        }
        guard let newestVolume = await probe(site: icao, id: ids[newest], client: client, cache: cache) else { return [] }
        let wanted = Level2Catalog.recentIDs(ids, newestIndex: newest, limit: 120)
        var selected: [Level2Catalog.Volume] = []
        var misses = 0
        var cursor = 0
        while cursor < wanted.count, misses < 3 {
            let end = min(cursor + 8, wanted.count)
            let batch = Array(wanted[cursor..<end])
            cursor = end
            var found: [Int: Level2Catalog.Volume] = [:]
            await withTaskGroup(of: (Int, Level2Catalog.Volume)?.self) { group in
                for id in batch {
                    group.addTask {
                        guard let volume = await probe(site: icao, id: id, client: client, cache: cache) else { return nil }
                        return (id, volume)
                    }
                }
                for await item in group {
                    if let item { found[item.0] = item.1 }
                }
            }
            for id in batch {
                guard let volume = found[id] else {
                    misses += 1
                    if misses >= 3 { break }
                    continue
                }
                misses = 0
                if newestVolume.time.timeIntervalSince(volume.time) > 200 * 60 { return finish(icao, ids: ids, newest: ids[newest], selected) }
                selected.append(volume)
            }
        }
        return finish(icao, ids: ids, newest: ids[newest], selected)
    }

    private static func finish(_ icao: String, ids: [Int], newest: Int, _ selected: [Level2Catalog.Volume]) -> [Level2Catalog.Volume] {
        let ordered = selected.sorted { $0.time < $1.time }
        SkylineLog.radarLevel2("radar level2 site=\(icao) prefixes=\(ids.count) newest=\(newest) volumes=\(ordered.count) source=level2")
        return ordered
    }

    private static func indexOfNewest(ids: [Int], site: String, client: Level2Client, cache: ProbeCache) async -> Int? {
        guard let first = await probe(site: site, id: ids[0], client: client, cache: cache) else { return nil }
        var lo = 0
        var hi = ids.count - 1
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            guard let midVolume = await probe(site: site, id: ids[mid], client: client, cache: cache) else { return nil }
            let nextVolume = mid + 1 <= hi ? await probe(site: site, id: ids[mid + 1], client: client, cache: cache) : nil
            switch Level2Catalog.newestClimb(first: first.time, mid: mid, hi: hi, midTime: midVolume.time, nextTime: nextVolume?.time) {
            case .low(let value): lo = value
            case .high(let value): hi = value
            }
        }
        return lo
    }

    private static func probe(site: String, id: Int, client: Level2Client, cache: ProbeCache) async -> Level2Catalog.Volume? {
        if let hit = await cache.get(id) { return hit }
        guard let keys = try? await client.listKeys(prefix: "\(site)/\(id)/", maxPages: 1, maxKeys: 1),
              let volume = keys.compactMap({ Level2Catalog.parseKey($0)?.volume }).first else { return nil }
        await cache.store(id, volume)
        return volume
    }

    private actor ProbeCache {
        private var known: [Int: Level2Catalog.Volume] = [:]
        func get(_ id: Int) -> Level2Catalog.Volume? { known[id] }
        func store(_ id: Int, _ volume: Level2Catalog.Volume) { known[id] = volume }
    }
}

/// libbz2, loaded at runtime so Package.swift stays unchanged (no C target).
enum Level2BZip {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var fn: BZ2Fn?
        var unavailable = false

        typealias BZ2Fn = @convention(c) (
            UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<UInt32>?,
            UnsafeMutablePointer<CChar>?, UInt32, Int32, Int32
        ) -> Int32

        func open() -> BZ2Fn? {
            lock.lock(); defer { lock.unlock() }
            if let fn { return fn }
            if unavailable { return nil }
            let names = ["libbz2.so.1", "libbz2.so.1.0", "libbz2.dylib", "/usr/lib/libbz2.dylib", "/usr/lib/libbz2.1.0.dylib"]
            for name in names {
                guard let handle = dlopen(name, RTLD_NOW), let sym = dlsym(handle, "BZ2_bzBuffToBuffDecompress") else { continue }
                let fn = unsafeBitCast(sym, to: BZ2Fn.self)
                self.fn = fn
                return fn
            }
            unavailable = true
            return nil
        }

        func decompress(_ src: [UInt8], limit: Int) -> [UInt8]? {
            guard let fn = open(), !src.isEmpty else { return nil }
            var cap = min(limit, max(src.count * 8, 65_536))
            while cap <= limit {
                var dest = [UInt8](repeating: 0, count: cap)
                var destLen = UInt32(cap)
                let rc: Int32 = dest.withUnsafeMutableBytes { destBuf in
                    src.withUnsafeBytes { srcBuf in
                        fn(destBuf.bindMemory(to: CChar.self).baseAddress, &destLen,
                           UnsafeMutablePointer(mutating: srcBuf.bindMemory(to: CChar.self).baseAddress),
                           UInt32(src.count), 0, 0)
                    }
                }
                if rc == 0 { return Array(dest.prefix(Int(destLen))) }
                if rc != -8 { return nil } // BZ_OUTBUFF_FULL grows; anything else is corrupt
                if cap == limit { return nil }
                cap = min(limit, cap * 2)
            }
            return nil
        }
    }

    private static let box = Box()

    static func decompress(_ src: [UInt8], limit: Int = 4 << 20) -> [UInt8]? {
        box.decompress(src, limit: limit)
    }
}
