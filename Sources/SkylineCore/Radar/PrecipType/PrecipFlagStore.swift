import Foundation

/// Where a PrecipFlag file lives. Seconds are always 00; the minute is the mask's valid time.
public enum PrecipFlagEndpoints {
    public static let awsHost = "noaa-mrms-pds.s3.amazonaws.com"
    public static let ncepHost = "mrms.ncep.noaa.gov"

    public static func filename(_ valid: Date) -> String {
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: valid)
        let day = String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let clock = String(format: "%02d%02d%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        return "MRMS_PrecipFlag_00.00_\(day)-\(clock).grib2.gz"
    }

    public static func day(_ valid: Date) -> String {
        let c = utc.dateComponents([.year, .month, .day], from: valid)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func aws(_ valid: Date) -> URL? {
        URL(string: "https://\(awsHost)/CONUS/PrecipFlag_00.00/\(day(valid))/\(filename(valid))")
    }

    public static func ncep(_ valid: Date) -> URL? {
        URL(string: "https://\(ncepHost)/2D/PrecipFlag/\(filename(valid))")
    }

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }
}

/// One decode at a time, off the tile decode queue and off the actor. `OperationQueue` is not
/// `Sendable`; this wrapper is the only thing that touches it, and each operation captures `Sendable` values.
final class PrecipDecodeLane: @unchecked Sendable {
    private let queue: OperationQueue

    init() {
        let queue = OperationQueue()
        queue.name = "skyline.precipflag.decode"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        self.queue = queue
    }

    func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.addOperation { continuation.resume(returning: body()) }
        }
    }
}

/// MRMS PrecipFlag masks for radar frames. A tile never waits on this: `fieldIfReady` only looks.
/// A miss with echo on the tile calls `demand`, which fetches in the background.
///
/// One mask is pinned per frame slot (the file time that decoded), and the pin survives LRU eviction.
/// `purge` bumps a generation so a decode that finishes afterwards is dropped, not inserted.
public actor PrecipFlagStore {
    public typealias Fetch = @Sendable (URL) async throws -> Data?
    public typealias Decode = @Sendable (Data, Date) -> PrecipFlagField?

    public static let byteCap = 16 << 20
    public static let slotCap = 40
    /// How far behind the frame a mask may be. 0...360 seconds, inclusive. A future mask is rejected.
    public static let maxLag: TimeInterval = 360

    private let fetch: Fetch
    private let decode: Decode
    private let now: @Sendable () -> Date
    private let requestTimeout: TimeInterval
    private let resolveTimeout: TimeInterval
    private let onResolved: (@Sendable (Date) -> Void)?
    private let lane = PrecipDecodeLane()

    private var fields: [Date: PrecipFlagField] = [:]
    private var order: [Date] = []
    private var pinned: [Date: Date] = [:]
    private var tasks: [Date: Task<PrecipFlagField?, Never>] = [:]
    private var failures: [Date: (at: Date, attempts: Int)] = [:]
    private var limit = PrecipFlagStore.slotCap
    private var generation: UInt64 = 0
    public private(set) var fetches = 0

    public init(fetch: @escaping Fetch, now: @escaping @Sendable () -> Date = { Date() },
                requestTimeout: TimeInterval = 10, resolveTimeout: TimeInterval = 20,
                onResolved: (@Sendable (Date) -> Void)? = nil, decode: Decode? = nil) {
        self.fetch = fetch
        self.now = now
        self.requestTimeout = requestTimeout
        self.resolveTimeout = resolveTimeout
        self.onResolved = onResolved
        self.decode = decode ?? { data, slot in PrecipFlagDecoder.decode(data, requestedSlot: slot) }
    }

    public static func backoff(attempts: Int) -> TimeInterval {
        min(10 * pow(2, Double(max(attempts - 1, 0))), 300)
    }

    public func lagAllows(frame: Date, maskValid: Date) -> Bool {
        let delta = frame.timeIntervalSince(maskValid)
        return delta >= 0 && delta <= Self.maxLag
    }

    public func isBackingOff(_ slot: Date) -> Bool {
        guard let failure = failures[slot] else { return false }
        return now().timeIntervalSince(failure.at) < Self.backoff(attempts: failure.attempts)
    }

    public var heldBytes: Int { fields.values.reduce(0) { $0 + $1.heldBytes } }
    public var count: Int { fields.count }

    /// Cache lookup only. Does not fetch, decode, or start a fetch.
    public func fieldIfReady(slot: Date) -> PrecipFlagField? {
        guard let field = fields[slot] else { return nil }
        touch(slot)
        return field
    }

    /// Starts a resolve if this slot is not cached and not already in flight. Returns immediately.
    public func demand(slot: Date) {
        guard fields[slot] == nil, tasks[slot] == nil, !isBackingOff(slot) else { return }
        let task = Task { await self.perform(slot: slot) }
        tasks[slot] = task
    }

    /// Waits for the field. Concurrent callers share one fetch. Nil means "not available" (back-off included).
    public func resolve(slot: Date) async -> PrecipFlagField? {
        if let field = fields[slot] { touch(slot); return field }
        if isBackingOff(slot) { return nil }
        if let existing = tasks[slot] { return await existing.value }
        let task = Task { await self.perform(slot: slot) }
        tasks[slot] = task
        return await task.value
    }

    public func trim(keep: Int) {
        limit = max(0, keep)
        evict()
    }

    public func restore() { limit = Self.slotCap }

    /// Drops every field and pin, and invalidates a decode that has not inserted yet.
    public func purge() {
        generation &+= 1
        fields.removeAll()
        order.removeAll()
        pinned.removeAll()
    }

    private func perform(slot: Date) async -> PrecipFlagField? {
        let started = generation
        let began = now()
        let targets = pinned[slot].map { [$0] } ?? [0.0, 120, 240].map { slot.addingTimeInterval(-$0) }
        for target in targets {
            if now().timeIntervalSince(began) >= resolveTimeout { break }
            guard lagAllows(frame: slot, maskValid: target) else { continue }
            for url in [PrecipFlagEndpoints.aws(target), PrecipFlagEndpoints.ncep(target)].compactMap({ $0 }) {
                let elapsed = now().timeIntervalSince(began)
                if elapsed >= resolveTimeout { break }
                let budget = min(requestTimeout, resolveTimeout - elapsed)
                guard let data = await fetchOne(url, timeout: budget) else { continue }
                let decode = self.decode
                let field = await lane.run { decode(data, target) }
                guard started == generation else { tasks[slot] = nil; return nil }
                guard let field, lagAllows(frame: slot, maskValid: field.valid) else { continue }
                fields[slot] = field
                pinned[slot] = field.valid
                failures[slot] = nil
                touch(slot)
                evict()
                tasks[slot] = nil
                // The caller still receives the mask it just fetched. Eviction only drops the
                // cache copy (a trim to zero during the fetch must not look like a failure).
                if fields[slot] != nil { onResolved?(slot) }
                return field
            }
        }
        guard started == generation else { tasks[slot] = nil; return nil }
        failures[slot] = (now(), (failures[slot]?.attempts ?? 0) + 1)
        if failures.count > 200 { failures = failures.filter { isBackingOff($0.key) } }
        tasks[slot] = nil
        return nil
    }

    private func fetchOne(_ url: URL, timeout: TimeInterval) async -> Data? {
        fetches += 1
        let fetch = self.fetch
        return await withTaskGroup(of: Data?.self) { group in
            group.addTask {
                do { return try await fetch(url) } catch { return nil }
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(max(0, Int(timeout * 1000))))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func touch(_ slot: Date) {
        order.removeAll { $0 == slot }
        order.append(slot)
    }

    private func evict() {
        while !order.isEmpty, order.count > limit || heldBytes > Self.byteCap {
            fields[order.removeFirst()] = nil
        }
    }
}
