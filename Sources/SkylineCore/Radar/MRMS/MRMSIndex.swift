import Foundation

/// The composite files of a day. Shared, because the listing is about 300 KB and every new list of frames asks for it.
public actor MRMSIndex {
    public typealias List = @Sendable (_ day: String) async -> [MRMSCatalog.Volume]

    private let list: List
    private let ttl: TimeInterval
    private var known: [String: (at: Date, volumes: [MRMSCatalog.Volume])] = [:]
    private var reading: [String: Task<[MRMSCatalog.Volume], Never>] = [:]

    /// A new file comes every two minutes.
    public init(ttl: TimeInterval = 90, list: @escaping List) {
        self.ttl = ttl
        self.list = list
    }

    /// `day` is `YYYYMMDD` in UTC. A listing that can't be read gives the last one, however old.
    public func volumes(day: String, now: Date = Date()) async -> [MRMSCatalog.Volume] {
        if let hit = known[day], now.timeIntervalSince(hit.at) < ttl { return hit.volumes }
        if let task = reading[day] { return await task.value }
        let list = self.list
        let task = Task { await list(day) }
        reading[day] = task
        let volumes = await task.value
        reading[day] = nil
        guard !volumes.isEmpty else { return known[day]?.volumes ?? [] }
        // Two days at most: a loop can start before midnight.
        if known.count > 1, known[day] == nil, let oldest = known.keys.min() { known[oldest] = nil }
        known[day] = (now, volumes)
        return volumes
    }
}
