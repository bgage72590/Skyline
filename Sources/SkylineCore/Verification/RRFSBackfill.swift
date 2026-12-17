import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Hosts for RRFS history that are not on `HTTPClient.KnownHosts`. `HTTPClient.swift` stays
/// byte-identical; this client is the only one that talks to the historical-forecast host.
///
/// Open-Meteo's previous-runs API accepts `model=ncep_rrfs_conus` but, checked 2026-12-17,
/// returns the same temperature series for ECMWF, ICON, GFS, best match, and RRFS (and that
/// series matches live GFS, not live RRFS). It does not serve a distinct RRFS run. The
/// historical-forecast API does: the same hour differs across `ncep_rrfs_conus`, `gfs_seamless`,
/// and `ecmwf_ifs025`. Backfill uses that host only.
public enum RRFSBackfillHosts {
    public static let historical = "historical-forecast-api.open-meteo.com"

    public static func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == historical
    }
}

public struct RRFSBackfillPoint: Codable, Hashable, Sendable {
    public var valid: Date
    /// Temperature (°C) from the stitched historical RRFS hour.
    public var t: Double?
    /// Precipitation amount (mm) for that hour.
    public var p: Double?

    public init(valid: Date, t: Double? = nil, p: Double? = nil) {
        self.valid = valid
        self.t = t.flatMap { $0.isFinite ? $0 : nil }
        self.p = p.flatMap { $0.isFinite ? $0 : nil }
    }
}

public enum RRFSBackfill {
    /// Unit tests load XCTest (macOS) or run under the package test runner (Linux). The app does
    /// neither, so a forecast refresh may fetch. A test must not open this host on its own.
    public static var automaticallyFetch: Bool {
        if NSClassFromString("XCTestCase") != nil { return false }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return false }
        let executable = (CommandLine.arguments.first ?? "").lowercased()
        if executable.contains("xctest") || executable.contains("test-runner") { return false }
        return true
    }

    /// Historical RRFS for `start`…`end` (inclusive dates, UTC). `models=ncep_rrfs_conus`.
    public static func historicalURL(coordinate: Coordinate, start: Date, end: Date) -> URL? {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(identifier: "UTC")
        day.dateFormat = "yyyy-MM-dd"
        var u = URLComponents()
        u.scheme = "https"
        u.host = RRFSBackfillHosts.historical
        u.path = "/v1/forecast"
        u.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", coordinate.longitude)),
            URLQueryItem(name: "hourly", value: "temperature_2m,precipitation"),
            URLQueryItem(name: "models", value: VerificationSource.rrfs.rawValue),
            URLQueryItem(name: "start_date", value: day.string(from: start)),
            URLQueryItem(name: "end_date", value: day.string(from: end)),
            URLQueryItem(name: "timezone", value: "UTC"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
        ]
        guard let url = u.url, RRFSBackfillHosts.allows(url) else { return nil }
        return url
    }

    /// One historical-forecast body. Hours without a finite value are dropped.
    public static func parse(_ data: Data) -> [RRFSBackfillPoint] {
        struct Body: Decodable {
            struct Hourly: Decodable {
                var time: [Double]
                var temperature_2m: [Double?]?
                var precipitation: [Double?]?
            }
            var hourly: Hourly?
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: data), let hourly = body.hourly else { return [] }
        let temps = hourly.temperature_2m ?? []
        let precips = hourly.precipitation ?? []
        var out: [RRFSBackfillPoint] = []
        out.reserveCapacity(hourly.time.count)
        for (i, stamp) in hourly.time.enumerated() {
            guard stamp.isFinite else { continue }
            let t = i < temps.count ? temps[i] : nil
            let p = i < precips.count ? precips[i] : nil
            let point = RRFSBackfillPoint(valid: Date(timeIntervalSince1970: stamp), t: t, p: p)
            if point.t != nil || point.p != nil { out.append(point) }
        }
        return out
    }

    /// Fills RRFS only where the verified row does not already have it, and only on the row whose
    /// lead is closest to 3 h for that valid hour. The historical series is the first hours of each
    /// run stitched together, so it is a short-lead sample, not a day-2 forecast.
    public static func merge(_ records: [VerifiedRecord], points: [RRFSBackfillPoint]) -> [VerifiedRecord] {
        guard !points.isEmpty, !records.isEmpty else { return records }
        var byValid: [Int: RRFSBackfillPoint] = [:]
        for point in points {
            byValid[Int(point.valid.timeIntervalSince1970.rounded())] = point
        }
        var bestIndex: [Int: (index: Int, distance: Double)] = [:]
        for (i, rec) in records.enumerated() {
            let stamp = Int(rec.r.valid.timeIntervalSince1970.rounded())
            guard byValid[stamp] != nil else { continue }
            if rec.r.values(.rrfs)?.t != nil || rec.r.values(.rrfs)?.p != nil { continue }
            let lead = rec.r.leadHours
            guard lead >= 1, lead <= 6 else { continue }
            let distance = abs(lead - 3)
            if let cur = bestIndex[stamp], cur.distance <= distance { continue }
            bestIndex[stamp] = (i, distance)
        }
        guard !bestIndex.isEmpty else { return records }
        var out = records
        for (stamp, pick) in bestIndex {
            guard let point = byValid[stamp] else { continue }
            var values = out[pick.index].r.f[VerificationSource.rrfs.rawValue] ?? SourceValues()
            if values.t == nil { values.t = point.t }
            if values.p == nil { values.p = point.p }
            out[pick.index].r.f[VerificationSource.rrfs.rawValue] = values.isEmpty ? nil : values
        }
        return out
    }
}

public enum RRFSBackfillStore {
    public static let fileName = "rrfs-backfill.json"
    public static let refreshInterval: TimeInterval = 24 * 3600

    struct File: Codable {
        var fetchedAt: Date?
        var locations: [String: [RRFSBackfillPoint]]
    }

    public static func points(in directory: URL, key: String) -> [RRFSBackfillPoint] {
        load(directory).locations[key] ?? []
    }

    public static func isFresh(_ directory: URL, now: Date) -> Bool {
        guard let at = load(directory).fetchedAt else { return false }
        return now.timeIntervalSince(at) < refreshInterval
    }

    public static func save(points: [RRFSBackfillPoint], key: String, directory: URL, now: Date) {
        var file = load(directory)
        file.fetchedAt = now
        file.locations[key] = points
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(file) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(fileName), options: .atomic)
    }

    static func load(_ directory: URL) -> File {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return File(fetchedAt: nil, locations: [:]) }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return (try? dec.decode(File.self, from: data)) ?? File(fetchedAt: nil, locations: [:])
    }
}

/// HTTPS GET for the historical-forecast host only. Redirects off the allow-list are refused.
public struct RRFSBackfillClient: Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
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
    }

    public func fetch(coordinate: Coordinate, start: Date, end: Date) async throws -> [RRFSBackfillPoint] {
        guard let url = RRFSBackfill.historicalURL(coordinate: coordinate, start: start, end: end),
              RRFSBackfillHosts.allows(url) else { throw HTTPError.disallowedHost(RRFSBackfillHosts.historical) }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw HTTPError.invalidResponse }
        guard RRFSBackfillHosts.allows(http.url ?? url) else {
            throw HTTPError.disallowedHost(http.url?.host ?? "?")
        }
        guard http.statusCode == 200 else { throw HTTPError.status(http.statusCode, url) }
        return RRFSBackfill.parse(data)
    }
}
