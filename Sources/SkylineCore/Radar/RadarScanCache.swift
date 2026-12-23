import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One decoded scan, as the map paints it: a station's lowest tilt, or a national field. A class, so every
/// map and every list of frames that shows it holds the same copy.
public final class RadarScan: Sendable {
    public enum Grid: Sendable {
        case sweep(Level2Sweep)
        case field(MRMSField)
    }

    /// The file it came from.
    public let file: String
    public let grid: Grid

    public init(file: String, grid: Grid) {
        self.file = file
        self.grid = grid
    }

    public var sweep: Level2Sweep? {
        if case .sweep(let sweep) = grid { return sweep }
        return nil
    }

    public var field: MRMSField? {
        if case .field(let field) = grid { return field }
        return nil
    }

    public var time: Date {
        switch grid {
        case .sweep(let sweep): sweep.time
        case .field(let field): field.valid
        }
    }

    public var heldBytes: Int {
        switch grid {
        case .sweep(let sweep): sweep.heldBytes
        case .field(let field): field.heldBytes
        }
    }

    /// False when the station was still sending the tilt, so a slice of it is missing.
    var isWhole: Bool { sweep?.complete ?? true }
}

/// Where a frame's scan comes from.
public struct RadarScanFile: Sendable {
    /// The same name is the same scan.
    public let name: String
    public let load: @Sendable () async -> RadarScan?

    public init(name: String, load: @escaping @Sendable () async -> RadarScan?) {
        self.name = name
        self.load = load
    }
}

/// The scans in memory, shared by every radar map.
///
/// They used to belong to the map and the list of frames that downloaded them. Another loop length, the big map, or a
/// city and back started with none, and the same files were downloaded again.
///
/// - The scans of the loop that plays, or did a moment ago, all stay (`holdLoop`).
/// - Others stay up to `byteLimit`. The oldest weather goes first: a station's newest scan is the one to come back to.
/// - A scan that a map still holds is always found. The cache only points at it.
/// - Maps that ask for the same file share one download. It stops when none of them wants it any more.
public final class RadarScanCache: @unchecked Sendable {
    public static let shared = RadarScanCache()
    /// The newest scans of a dozen stations (1.3 MB each), or a national field (about 9 MB) and a few stations.
    public static let defaultByteLimit = 16 * 1024 * 1024

    private struct Held {
        weak var scan: RadarScan?
    }

    private struct Load {
        var id: Int
        var task: Task<RadarScan?, Never>
        var waiting: Int
    }

    private enum Answer {
        case scan(RadarScan)
        case load(Task<RadarScan?, Never>, id: Int)
    }

    private let lock = NSLock()
    private let byteLimit: Int
    private var kept: [String: RadarScan] = [:]
    private var held: [String: Held] = [:]
    private var loop: Set<String> = []
    private var loads: [String: Load] = [:]
    private var lastLoad = 0
    /// Counts `removeAll`, so a scan that was still on its way then isn't kept when it lands.
    private var emptied = 0

    public init(byteLimit: Int = RadarScanCache.defaultByteLimit) {
        self.byteLimit = byteLimit
    }

    /// Bytes this cache keeps alive by itself. A map can hold more.
    public var keptBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return kept.values.reduce(0) { $0 + $1.heldBytes }
    }

    /// The scan, when it is already in memory.
    public func scanInMemory(_ name: String) -> RadarScan? {
        lock.lock(); defer { lock.unlock() }
        return inMemoryLocked(name)
    }

    /// The scan, from memory or from its file. Nil when the file can't be read, or when the caller was cancelled and
    /// nobody else wanted it.
    public func scan(_ file: RadarScanFile) async -> RadarScan? {
        switch answer(file) {
        case .scan(let scan):
            return scan
        case .load(let task, let id):
            return await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                self.stopWaiting(for: file.name, id: id)
            }
        }
    }

    /// The files of the loop in use, however big. A map that opens, closes or gets a new list of frames meanwhile finds
    /// their scans here. None: the loop is over, and its scans count towards the limit like any other.
    public func holdLoop(_ files: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        guard files != loop else { return }
        loop = files
        for name in files where kept[name] == nil { kept[name] = held[name]?.scan }
        evictLocked()
    }

    /// The window closed, or memory is short: lets go of every scan that no map is holding.
    public func removeAll() {
        lock.lock(); defer { lock.unlock() }
        kept.removeAll()
        loop.removeAll()
        emptied += 1
    }

    // The lock is only taken in the plain functions below, never across an `await`.

    private func answer(_ file: RadarScanFile) -> Answer {
        lock.lock(); defer { lock.unlock() }
        if let scan = inMemoryLocked(file.name) { return .scan(scan) }
        if let load = loads[file.name] {
            loads[file.name]?.waiting += 1
            return .load(load.task, id: load.id)
        }
        lastLoad += 1
        let id = lastLoad, emptiedBefore = emptied
        let task = Task {
            let scan = await file.load()
            self.finish(file.name, id: id, scan: scan, emptiedBefore: emptiedBefore)
            return scan
        }
        loads[file.name] = Load(id: id, task: task, waiting: 1)
        return .load(task, id: id)
    }

    private func finish(_ name: String, id: Int, scan: RadarScan?, emptiedBefore: Int) {
        lock.lock(); defer { lock.unlock() }
        if loads[name]?.id == id { loads[name] = nil }
        // One with a slice missing is only good for the map that asked. The rest of it may be there next time.
        guard let scan, scan.isWhole else { return }
        held = held.filter { $0.value.scan != nil }
        held[name] = Held(scan: scan)
        guard emptiedBefore == emptied else { return }
        kept[name] = scan
        evictLocked()
    }

    private func stopWaiting(for name: String, id: Int) {
        lock.lock()
        guard let load = loads[name], load.id == id else { return lock.unlock() }
        let isLast = load.waiting == 1
        if isLast { loads[name] = nil } else { loads[name]?.waiting -= 1 }
        lock.unlock()
        if isLast { load.task.cancel() }
    }

    private func inMemoryLocked(_ name: String) -> RadarScan? { kept[name] ?? held[name]?.scan }

    private func evictLocked() {
        var spare = kept.filter { !loop.contains($0.key) }
        var bytes = spare.values.reduce(0) { $0 + $1.heldBytes }
        while bytes > byteLimit, let oldest = spare.min(by: { $0.value.time < $1.value.time }) {
            spare[oldest.key] = nil
            kept[oldest.key] = nil
            bytes -= oldest.value.heldBytes
        }
    }
}

extension URLCache {
    /// A radar file: the copy kept here, or a download that leaves one. The file never changes once it has a name.
    /// Kept by hand, because the buckets send no caching headers and nothing says a session keeps a file without them.
    public func radarFile(_ url: URL, download: () async throws -> Data) async rethrows -> Data {
        let request = URLRequest(url: url)
        if let copy = cachedResponse(for: request), (copy.response as? HTTPURLResponse)?.statusCode == 200 { return copy.data }
        let data = try await download()
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
            storeCachedResponse(CachedURLResponse(response: response, data: data), for: request)
        }
        return data
    }
}
