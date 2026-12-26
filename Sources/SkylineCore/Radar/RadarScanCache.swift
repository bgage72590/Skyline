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
    /// How reading a file ended.
    public enum Reading: Sendable {
        case scan(RadarScan)
        /// Not this time: the download or the read failed. Worth asking again.
        case failed
        /// Never: the file is all there and can't be held (a national field over `MRMSDecoder.maxFieldBytes`). A file
        /// doesn't change once it has a name, so asking again would end the same way. Its frame keeps its tiles.
        case refused
    }

    /// The same name is the same scan.
    public let name: String
    public let read: @Sendable () async -> Reading

    private init(name: String, read: @escaping @Sendable () async -> Reading) {
        self.name = name
        self.read = read
    }

    /// A file that is either read or worth another try.
    public init(name: String, load: @escaping @Sendable () async -> RadarScan?) {
        self.init(name: name, read: {
            guard let scan = await load() else { return .failed }
            return .scan(scan)
        })
    }

    /// A file whose read can also say that it will never fit. Not an `init`, so that a trailing closure after
    /// `RadarScanFile(name:)` has one meaning.
    public static func reading(_ name: String, _ read: @escaping @Sendable () async -> Reading) -> RadarScanFile {
        RadarScanFile(name: name, read: read)
    }
}

/// The scans in memory, shared by every radar map.
///
/// They used to belong to the map and the list of frames that downloaded them. Another loop length, the big map, or a
/// city and back started with none, and the same files were downloaded again.
///
/// - The scans of the loop that plays, or did a moment ago, stay up to `loopByteLimit` (`holdLoop`). A station's
///   loop and an ordinary national one fit whole. Past it, the ones nearest the playhead stay.
/// - Others stay up to `byteLimit`. The oldest weather goes first: a station's newest scan is the one to come back to.
/// - A scan that a map still holds is always found. The cache only points at it.
/// - Maps that ask for the same file share one download. It stops when none of them wants it any more.
/// - A file that was refused isn't read again, and what a scan weighed is remembered, so a new list of frames doesn't
///   decode a field only to find out again that it has no room for it.
public final class RadarScanCache: @unchecked Sendable {
    public static let shared = RadarScanCache()
    /// The newest scans of a dozen stations (1.3 MB each), or a few national fields (1 to 5 MB) and a few stations.
    public static let defaultByteLimit = 16 * 1024 * 1024
    /// What the loop in use may hold. Thirteen station scans are 17 MB. Thirteen national fields were 56 MB on a busy
    /// day measured in December 2026 (4.3 MB each) and 14 MB on a quiet one. Before this limit the loop was held
    /// however big it was, and its fields were 9 to 21 MB each.
    public static let defaultLoopByteLimit = 64 * 1024 * 1024
    /// How many files' weights and refusals are remembered: a day of national files is 720, a loop is 13.
    static let rememberedFiles = 256

    private struct Held {
        weak var scan: RadarScan?
    }

    /// What is known of a file that isn't in memory.
    private enum Note {
        case bytes(Int)
        case refused
    }

    private struct Load {
        var id: Int
        var task: Task<RadarScan?, Never>
        var waiting: Int
    }

    private enum Answer {
        case scan(RadarScan)
        case load(Task<RadarScan?, Never>, id: Int)
        case refused
    }

    private let lock = NSLock()
    private let byteLimit: Int
    private let loopByteLimit: Int
    private var kept: [String: RadarScan] = [:]
    private var held: [String: Held] = [:]
    /// The files of the loop in use, nearest the playhead first.
    private var loop: [String] = []
    private var loads: [String: Load] = [:]
    private var lastLoad = 0
    /// Counts `removeAll`, so a scan that was still on its way then isn't kept when it lands.
    private var emptied = 0
    private var notes: [String: Note] = [:]
    /// The names in `notes`, oldest first.
    private var noted: [String] = []

    public init(byteLimit: Int = RadarScanCache.defaultByteLimit, loopByteLimit: Int = RadarScanCache.defaultLoopByteLimit) {
        self.byteLimit = byteLimit
        self.loopByteLimit = loopByteLimit
    }

    /// Bytes this cache keeps alive by itself. A map can hold more.
    public var keptBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return kept.values.reduce(0) { $0 + $1.heldBytes }
    }

    /// The part of `keptBytes` that is the loop in use, held past `byteLimit`. At most `loopByteLimit`, unless the
    /// scan nearest the playhead is bigger than that by itself.
    public var loopBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return heldLoopLocked().reduce(0) { $0 + (kept[$1]?.heldBytes ?? 0) }
    }

    /// What the file's scan weighed when it was last in, if that is still remembered.
    public func bytes(ofFile name: String) -> Int? {
        lock.lock(); defer { lock.unlock() }
        if let scan = inMemoryLocked(name) { return scan.heldBytes }
        if case .bytes(let bytes) = notes[name] { return bytes }
        return nil
    }

    /// The file was read and can never be held (`RadarScanFile.Reading.refused`). It isn't read again.
    public func isRefused(_ name: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return isRefusedLocked(name)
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
        case .refused:
            return nil
        case .load(let task, let id):
            return await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                self.stopWaiting(for: file.name, id: id)
            }
        }
    }

    /// The files of the loop in use, nearest the playhead first. A map that opens, closes or gets a new list of frames
    /// meanwhile finds their scans here. They stay past `byteLimit`, up to `loopByteLimit`: when they weigh more than
    /// that together, the ones from the first that doesn't fit count towards `byteLimit` like any other scan, and
    /// their frames show tiles. None: the loop is over, and all its scans count towards the limit.
    public func holdLoop(_ files: [String]) {
        lock.lock(); defer { lock.unlock() }
        guard files != loop else { return }
        loop = files
        for name in files where kept[name] == nil { kept[name] = held[name]?.scan }
        evictLocked()
    }

    /// The window closed, or memory is short: lets go of every scan that no map is holding. What is known of the
    /// files stays: it is a few bytes each, and it saves reading a field again to learn the same thing.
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
        if isRefusedLocked(file.name) { return .refused }
        if let load = loads[file.name] {
            loads[file.name]?.waiting += 1
            return .load(load.task, id: load.id)
        }
        lastLoad += 1
        let id = lastLoad, emptiedBefore = emptied
        let task = Task { () -> RadarScan? in
            let reading = await file.read()
            self.finish(file.name, id: id, reading: reading, emptiedBefore: emptiedBefore)
            if case .scan(let scan) = reading { return scan }
            return nil
        }
        loads[file.name] = Load(id: id, task: task, waiting: 1)
        return .load(task, id: id)
    }

    private func finish(_ name: String, id: Int, reading: RadarScanFile.Reading, emptiedBefore: Int) {
        lock.lock(); defer { lock.unlock() }
        if loads[name]?.id == id { loads[name] = nil }
        if case .refused = reading { noteLocked(name, .refused) }
        // One with a slice missing is only good for the map that asked. The rest of it may be there next time.
        guard case .scan(let scan) = reading, scan.isWhole else { return }
        noteLocked(name, .bytes(scan.heldBytes))
        held = held.filter { $0.value.scan != nil }
        held[name] = Held(scan: scan)
        guard emptiedBefore == emptied else { return }
        kept[name] = scan
        evictLocked()
    }

    private func isRefusedLocked(_ name: String) -> Bool {
        if case .refused = notes[name] { return true }
        return false
    }

    private func noteLocked(_ name: String, _ note: Note) {
        if notes.updateValue(note, forKey: name) == nil { noted.append(name) }
        while noted.count > Self.rememberedFiles { notes[noted.removeFirst()] = nil }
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

    /// The loop's files that stay past `byteLimit`: in the loop's order, for as long as their scans fit
    /// `loopByteLimit` together. The first that is in always stays, or a loop of scans bigger than the limit would
    /// hold none. A file that isn't in yet weighs nothing here, and is judged when it lands.
    private func heldLoopLocked() -> Set<String> {
        var names: Set<String> = []
        var bytes = 0
        for name in loop where !names.contains(name) {
            guard let scan = kept[name] else { continue }
            if !names.isEmpty, bytes + scan.heldBytes > loopByteLimit { break }
            bytes += scan.heldBytes
            names.insert(name)
        }
        return names
    }

    private func evictLocked() {
        let loop = heldLoopLocked()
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
