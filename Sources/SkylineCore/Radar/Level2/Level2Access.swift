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
    case badResponse
    case tooLarge
}

/// HTTPS GET for the chunk bucket only. Redirects that leave the allow-list are refused.
public struct Level2Client: Sendable {
    private let session: URLSession
    public var maxObjectBytes: Int
    public var maxListBytes: Int

    public init(session: URLSession? = nil, maxObjectBytes: Int = 2 << 20, maxListBytes: Int = 3 << 20) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 12
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.httpCookieAcceptPolicy = .never
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            self.session = URLSession(configuration: config)
        }
        self.maxObjectBytes = maxObjectBytes
        self.maxListBytes = maxListBytes
    }

    public func listKeys(prefix: String, maxPages: Int = 40) async throws -> [String] {
        var token: String?
        var keys: [String] = []
        var pages = 0
        while pages < maxPages {
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = Level2Hosts.chunkBucket
            parts.path = "/"
            var items = [
                URLQueryItem(name: "list-type", value: "2"),
                URLQueryItem(name: "prefix", value: prefix),
                URLQueryItem(name: "max-keys", value: "1000"),
            ]
            if let token { items.append(URLQueryItem(name: "continuation-token", value: token)) }
            parts.queryItems = items
            guard let url = parts.url else { throw Level2Error.disallowedHost }
            let data = try await get(url, limit: maxListBytes)
            guard let xml = String(data: data, encoding: .utf8) else { throw Level2Error.badResponse }
            let page = Level2Catalog.parseList(xml)
            keys.append(contentsOf: page.keys)
            pages += 1
            guard page.truncated, let next = page.token, !next.isEmpty else { break }
            token = next
        }
        return keys
    }

    public func get(key: String) async throws -> Data {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = Level2Hosts.chunkBucket
        parts.path = "/" + key
        guard let url = parts.url else { throw Level2Error.disallowedHost }
        return try await get(url, limit: maxObjectBytes)
    }

    private func get(_ url: URL, limit: Int) async throws -> Data {
        guard Level2Hosts.allows(url) else { throw Level2Error.disallowedHost }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(URLSessionHTTPClient.genericUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Level2Error.badResponse }
        guard Level2Hosts.allows(http.url ?? url) else { throw Level2Error.disallowedHost }
        guard (200..<300).contains(http.statusCode) else { throw Level2Error.badResponse }
        guard data.count <= limit else { throw Level2Error.tooLarge }
        return data
    }
}

/// One station's volume list, shared so a loop doesn't list the bucket once per frame.
public actor Level2Index {
    public static let shared = Level2Index()
    private var cache: [String: (at: Date, volumes: [Level2Catalog.Volume])] = [:]
    private var inflight: [String: Task<[Level2Catalog.Volume], Never>] = [:]
    private let client: Level2Client
    public var ttl: TimeInterval

    public init(client: Level2Client = Level2Client(), ttl: TimeInterval = 90) {
        self.client = client
        self.ttl = ttl
    }

    public func volumes(icao: String, now: Date = Date()) async -> [Level2Catalog.Volume] {
        if let hit = cache[icao], now.timeIntervalSince(hit.at) < ttl { return hit.volumes }
        if let task = inflight[icao] { return await task.value }
        let client = self.client
        let task = Task<[Level2Catalog.Volume], Never> {
            guard let keys = try? await client.listKeys(prefix: icao + "/") else { return [] }
            return Level2Catalog.volumes(from: keys)
        }
        inflight[icao] = task
        let volumes = await task.value
        inflight[icao] = nil
        if !volumes.isEmpty { cache[icao] = (now, volumes) }
        return volumes.isEmpty ? (cache[icao]?.volumes ?? []) : volumes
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
