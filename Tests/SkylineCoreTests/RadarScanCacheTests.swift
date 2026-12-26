import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import SkylineCore

/// The same radar scans used to be downloaded again for every city, every map and most settings. They are now shared,
/// and a file is only read again once nothing in memory has it.
final class RadarScanCacheTests {
    /// Where a test's disk cache lives. Each test has its own, gone when it ends.
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-radar-\(UUID().uuidString)")
    deinit { try? FileManager.default.removeItem(at: folder) }

    // MARK: One download

    @Test func mapsThatWantTheSameScanShareOneDownload() async throws {
        let cache = RadarScanCache()
        let file = SlowFile("OKX/1")
        async let small = cache.scan(file.file)
        async let big = cache.scan(file.file)
        try await #require(eventually { file.starts == 1 })
        file.finish()
        let (a, b) = try await (#require(small), #require(big))
        #expect(a === b)
        #expect(file.starts == 1)
        #expect(cache.scanInMemory("OKX/1") === a)
        #expect(await cache.scan(file.file) === a)
        #expect(file.starts == 1)
    }

    @Test func anotherCityAndBackDownloadsNothingTwice() async {
        let cache = RadarScanCache()
        let files = ["OKX/1", "LOT/1"].map { SlowFile($0, finished: true) }
        for i in [0, 1, 0, 1, 0] { #expect(await cache.scan(files[i].file) != nil) }
        #expect(files.map(\.starts) == [1, 1])
    }

    @Test func aDownloadStopsOnlyWhenTheLastMapLeaves() async throws {
        let cache = RadarScanCache()
        let file = SlowFile("OKX/1")
        let first = Task { await cache.scan(file.file) }
        try await #require(eventually { file.starts == 1 })
        let second = Task { await cache.scan(file.file) }
        try await Task.sleep(for: .milliseconds(30)) // it has joined by now
        first.cancel()
        try await Task.sleep(for: .milliseconds(30))
        #expect(!file.wasCancelled)
        second.cancel()
        try await #require(eventually { file.wasCancelled })
        #expect(await second.value == nil)
        // The next map that wants it starts over.
        file.finish()
        #expect(await cache.scan(file.file) != nil)
        #expect(file.starts == 2)
    }

    @Test func aFileThatCouldNotBeReadIsReadAgain() async {
        let cache = RadarScanCache()
        let broken = SlowFile("OKX/1", scan: nil, finished: true)
        #expect(await cache.scan(broken.file) == nil)
        #expect(await cache.scan(SlowFile("OKX/1", finished: true).file) != nil)
        #expect(cache.scanInMemory("OKX/1") != nil)
    }

    /// The station was still sending it. By the next list of frames the rest may be there.
    @Test func aSweepWithASliceMissingIsReadAgain() async {
        let cache = RadarScanCache()
        let part = SlowFile("OKX/1", scan: .sweep(sweep(complete: false)), finished: true)
        let shown = await cache.scan(part.file)
        #expect(shown?.sweep?.complete == false)
        #expect(cache.scanInMemory("OKX/1") == nil)
        let whole = SlowFile("OKX/1", finished: true)
        #expect(await cache.scan(whole.file)?.sweep?.complete == true)
        #expect(whole.starts == 1)
        #expect(cache.scanInMemory("OKX/1")?.sweep?.complete == true)
    }

    // MARK: What stays

    @Test func theOldestWeatherGoesFirst() async {
        let cache = RadarScanCache(byteLimit: 3 * scanBytes)
        // A loop loads newest first, so going by when a scan was used would drop the newest: the one to come back to.
        for minute in [60, 55, 50, 45, 40] { _ = await cache.scan(SlowFile("OKX/\(minute)", minute: minute, finished: true).file) }
        #expect([60, 55, 50, 45, 40].map { cache.scanInMemory("OKX/\($0)") != nil } == [true, true, true, false, false])
        #expect(cache.keptBytes == 3 * scanBytes)
    }

    @Test func aScanOnScreenIsFoundEvenWithoutRoomForIt() async {
        let cache = RadarScanCache(byteLimit: 0)
        let file = SlowFile("OKX/1", finished: true)
        var shown = await cache.scan(file.file)
        #expect(cache.keptBytes == 0)
        #expect(cache.scanInMemory("OKX/1") === shown)
        shown = nil
        #expect(cache.scanInMemory("OKX/1") == nil)
        #expect(file.starts == 1)
    }

    /// The big map opens or closes, or the loop gets longer: the next map finds all of it here.
    @Test func theLoopInUseStaysPastTheLimitForOtherScans() async {
        let cache = RadarScanCache(byteLimit: 2 * scanBytes)
        let loop = (0..<13).map { SlowFile("OKX/\($0)", minute: $0 * 5, finished: true) }
        _ = await cache.scan(SlowFile("LOT/60", minute: 60, finished: true).file)
        cache.holdLoop(loop.map(\.name))
        for file in loop.reversed() { _ = await cache.scan(file.file) }
        #expect(loop.allSatisfy { cache.scanInMemory($0.name) != nil })
        #expect(cache.scanInMemory("LOT/60") != nil)
        #expect(cache.keptBytes == 14 * scanBytes)
        // Over: the newest of each station are what is left.
        cache.holdLoop([])
        #expect(cache.keptBytes == 2 * scanBytes)
        #expect(cache.scanInMemory("LOT/60") != nil && cache.scanInMemory("OKX/12") != nil)
        #expect(cache.scanInMemory("OKX/11") == nil)
    }

    @Test func holdingALoopTakesInWhatAMapHasAlready() async {
        let cache = RadarScanCache(byteLimit: 0)
        var map = [await cache.scan(SlowFile("OKX/1", finished: true).file)]
        cache.holdLoop(["OKX/1", "OKX/2"])
        map.removeAll()
        #expect(cache.scanInMemory("OKX/1") != nil)
        cache.holdLoop([])
        #expect(cache.scanInMemory("OKX/1") == nil)
    }

    @Test func aScanThatLandsAfterTheWindowClosedIsNotKept() async throws {
        let cache = RadarScanCache()
        _ = await cache.scan(SlowFile("LOT/1", finished: true).file)
        let file = SlowFile("OKX/1")
        let map = Task { await cache.scan(file.file) }
        try await #require(eventually { file.starts == 1 })
        cache.removeAll()
        #expect(cache.keptBytes == 0)
        file.finish()
        #expect(await map.value != nil) // whoever still waits gets it
        #expect(cache.keptBytes == 0)
        #expect(cache.scanInMemory("LOT/1") == nil)
    }

    // MARK: The files themselves

    /// A loop that was let go comes back from the disk. The listing changes with every scan, so it never does.
    @Test func aChunkIsDownloadedOnceAndAListingEveryTime() async throws {
        let client = Level2Client(session: Bucket.session(cache: disk()))
        let key = "KOKX/001/20261222-010203-001-S"
        let first = try await client.get(key: key)
        #expect(first == Data("reply 1 to /\(key)".utf8))
        #expect(try await client.get(key: key) == first)
        #expect(Bucket.requests("/\(key)") == 1)
        _ = try await client.get(key: "KOKX/001/20261222-010203-002-I")
        #expect(Bucket.requests("/KOKX/001/20261222-010203-002-I") == 1)
        for _ in 0..<2 { _ = try await client.listKeys(prefix: "KOKX/001/20261222-010203-", maxPages: 1) }
        #expect(Bucket.requests("/") == 2)
    }

    @Test func withoutADiskEveryChunkIsDownloaded() async throws {
        let client = Level2Client(session: Bucket.session(cache: nil))
        for _ in 0..<2 { _ = try await client.get(key: "KDIX/001/20261222-010203-001-S") }
        #expect(Bucket.requests("/KDIX/001/20261222-010203-001-S") == 2)
    }

    @Test func aFailedDownloadIsTriedAgain() async throws {
        let disk = disk(), url = URL(string: "https://example.com/scan.grib2.gz")!
        await #expect(throws: Level2Error.badResponse(503)) {
            try await disk.radarFile(url) { throw Level2Error.badResponse(503) }
        }
        #expect(await disk.radarFile(url) { Data("scan".utf8) } == Data("scan".utf8))
        #expect(await disk.radarFile(url) { Data("again".utf8) } == Data("scan".utf8))
    }

    /// A session may keep the page that came with a 404. That isn't the file.
    @Test func anErrorPageIsNotTheFile() async throws {
        let disk = disk(), url = URL(string: "https://example.com/scan.grib2.gz")!
        let missing = try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil))
        disk.storeCachedResponse(CachedURLResponse(response: missing, data: Data("<Error/>".utf8)), for: URLRequest(url: url))
        #expect(await disk.radarFile(url) { Data("scan".utf8) } == Data("scan".utf8))
        #expect(await disk.radarFile(url) { Data("again".utf8) } == Data("scan".utf8))
    }

    private func disk() -> URLCache {
        URLCache(memoryCapacity: 20 << 20, diskCapacity: 20 << 20, diskPath: folder.path)
    }

    @Test func theListOfNationalScansIsReadOnceForAWhile() async {
        let bucket = Days()
        let index = MRMSIndex(ttl: 90) { await bucket.list($0) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        async let a = index.volumes(day: "20270115", now: start)
        async let b = index.volumes(day: "20270115", now: start)
        #expect(await a.count == 1)
        #expect(await b.count == 1)
        #expect(await index.volumes(day: "20270115", now: start.addingTimeInterval(89)).count == 1)
        #expect(await bucket.reads == ["20270115"])
        #expect(await index.volumes(day: "20270115", now: start.addingTimeInterval(91)).count == 2)
        // Offline: the last one will do. It is asked for again next time.
        await bucket.goOffline()
        #expect(await index.volumes(day: "20270115", now: start.addingTimeInterval(300)).count == 2)
        #expect(await index.volumes(day: "20270115", now: start.addingTimeInterval(301)).count == 2)
        #expect(await bucket.reads.count == 4)
    }

    @Test func onlyTwoDaysOfNationalScansAreKept() async {
        let bucket = Days()
        let index = MRMSIndex(ttl: 3600) { await bucket.list($0) }
        for day in ["20270114", "20270115", "20270116", "20270115", "20270116"] { _ = await index.volumes(day: day) }
        #expect(await bucket.reads == ["20270114", "20270115", "20270116"])
        _ = await index.volumes(day: "20270114")
        #expect(await bucket.reads.count == 4)
    }
}

// MARK: - Helpers

func eventually(_ body: @Sendable () -> Bool) async -> Bool {
    for _ in 0..<5000 {
        if body() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return body()
}

func sweep(minute: Int = 0, complete: Bool = true) -> Level2Sweep {
    Level2Sweep(site: "OKX", latitude: 40.87, longitude: -72.86, time: Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60),
                gateCount: 1, firstGateMeters: 2125, gateSpacingMeters: 250, scale: 2, offset: 66,
                gates: [UInt8](repeating: 0, count: 720), filled: [UInt8](repeating: 1, count: 720), radialCount: 720, complete: complete)
}

let scanBytes = sweep().heldBytes

/// A scan file that takes until `finish()`, and knows how often it was read.
final class SlowFile: @unchecked Sendable {
    let name: String
    private let grid: RadarScan.Grid?
    private let lock = NSLock()
    private var finished: Bool
    private var readings = 0
    private var cancelled = false

    init(_ name: String, scan: RadarScan.Grid?, finished: Bool = false) {
        self.name = name
        grid = scan
        self.finished = finished
    }

    convenience init(_ name: String, minute: Int = 0, finished: Bool = false) {
        self.init(name, scan: .sweep(sweep(minute: minute)), finished: finished)
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var starts: Int { locked { readings } }
    var wasCancelled: Bool { locked { cancelled } }
    func finish() { locked { finished = true } }

    var file: RadarScanFile {
        RadarScanFile(name: name) {
            self.locked { self.readings += 1 }
            while !self.locked({ self.finished }) {
                if Task.isCancelled { self.locked { self.cancelled = true }; return nil }
                try? await Task.sleep(for: .milliseconds(1))
            }
            return self.grid.map { RadarScan(file: self.name, grid: $0) }
        }
    }
}

private actor Days {
    private(set) var reads: [String] = []
    private var offline = false
    func goOffline() { offline = true }
    /// One more file each time it is read.
    func list(_ day: String) async -> [MRMSCatalog.Volume] {
        reads.append(day)
        let count = reads.filter { $0 == day }.count
        try? await Task.sleep(for: .milliseconds(20))
        return offline ? [] : (0..<count).map { MRMSCatalog.Volume(key: "\(day)-\($0)", time: Date(timeIntervalSince1970: Double($0))) }
    }
}

/// Stands in for the server: a listing at `/`, and the request's number and path for anything else.
private final class Bucket: URLProtocol {
    static func session(cache: URLCache?) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Bucket.self]
        config.urlCache = cache
        return URLSession(configuration: config)
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [String: Int] = [:]
    static func requests(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return seen[path] ?? 0 }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
        Self.lock.lock()
        Self.seen[url.path, default: 0] += 1
        let count = Self.seen[url.path] ?? 0
        Self.lock.unlock()
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((url.path == "/" ? "<ListBucketResult></ListBucketResult>" : "reply \(count) to \(url.path)").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
