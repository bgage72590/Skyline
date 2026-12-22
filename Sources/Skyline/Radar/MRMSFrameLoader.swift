import Foundation
import SkylineCore

/// Loads NOAA MRMS composite reflectivity for national frames. `RadarGridJob` paints it for the visible map.
/// IEM `USCOMP-N0Q` tiles stay up until a field arrives, and stay up if the listing or the decode fails.
enum MRMSFrameLoader {
    struct Loaded: Sendable {
        var index: Int
        var field: MRMSField
        /// The file it came from, so the next list of frames can use it again.
        var volume: String
    }

    private static let http = URLSessionHTTPClient()

    static func isComposite(_ template: String) -> Bool {
        template.contains("USCOMP-N0Q")
    }

    /// `known` is what the last list of frames already downloaded, by file. Only the new ones are fetched.
    static func fields(frames: [RadarFrame], shown: Int, known: [String: MRMSField]) -> AsyncStream<Loaded> {
        AsyncStream { continuation in
            let task = Task {
                await produce(frames: frames, shown: shown, known: known, continuation: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func produce(frames: [RadarFrame], shown: Int, known: [String: MRMSField], continuation: AsyncStream<Loaded>.Continuation) async {
        let days = Array(Set(frames.map { dayString($0.time) })).sorted()
        var volumes: [MRMSCatalog.Volume] = []
        for day in days {
            if Task.isCancelled { return }
            volumes.append(contentsOf: await list(day: day))
        }
        let matched = MRMSCatalog.match(times: frames.map(\.time), volumes: volumes)
        var order: [Int] = []
        if frames.indices.contains(shown), isComposite(frames[shown].urlTemplate), !frames[shown].isForecast {
            order.append(shown)
        }
        for i in frames.indices where i != shown && isComposite(frames[i].urlTemplate) && !frames[i].isForecast {
            order.append(i)
        }
        await withTaskGroup(of: Loaded?.self) { group in
            var cursor = 0
            var inflight = 0
            func pump() {
                while inflight < 2, cursor < order.count {
                    let index = order[cursor]
                    cursor += 1
                    inflight += 1
                    let frame = frames[index]
                    let volume = matched[frame.time]
                    group.addTask {
                        guard let volume else { return nil }
                        if let hit = known[volume.key] { return Loaded(index: index, field: hit, volume: volume.key) }
                        guard let data = await fetch(volume), data.count <= 8 << 20,
                              let field = MRMSDecoder.decode(data) else { return nil }
                        return Loaded(index: index, field: field, volume: volume.key)
                    }
                }
            }
            pump()
            for await item in group {
                inflight -= 1
                if let item { continuation.yield(item) }
                if Task.isCancelled { break }
                pump()
            }
        }
    }

    private static func list(day: String) async -> [MRMSCatalog.Volume] {
        var token: String?
        var keys: [String] = []
        for _ in 0..<3 {
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = MRMSCatalog.host
            parts.path = "/"
            var items = [
                URLQueryItem(name: "list-type", value: "2"),
                URLQueryItem(name: "prefix", value: MRMSCatalog.prefix + day + "/"),
                URLQueryItem(name: "max-keys", value: "1000"),
            ]
            if let token { items.append(URLQueryItem(name: "continuation-token", value: token)) }
            parts.queryItems = items
            guard let url = parts.url, let data = try? await http.get(url, headers: [:]),
                  let xml = String(data: data, encoding: .utf8) else { break }
            let page = Level2Catalog.parseList(xml)
            keys.append(contentsOf: page.keys)
            guard page.truncated, let next = page.token, !next.isEmpty else { break }
            token = next
        }
        return keys.compactMap(MRMSCatalog.parseKey)
    }

    private static func fetch(_ volume: MRMSCatalog.Volume) async -> Data? {
        guard let url = URL(string: "https://\(MRMSCatalog.host)/\(volume.key)") else { return nil }
        return try? await http.get(url, headers: [:])
    }

    private static func dayString(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 0
        let month = parts.month ?? 0
        let day = parts.day ?? 0
        return String(format: "%04d%02d%02d", year, month, day)
    }
}
