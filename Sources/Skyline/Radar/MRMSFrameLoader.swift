import Foundation
import SkylineCore

/// Finds and decodes NOAA MRMS composite reflectivity for national frames. `RadarGridJob` paints it for the visible map.
/// IEM `USCOMP-N0Q` tiles stay up until a field arrives, and stay up if the listing or the decode fails.
enum MRMSFrameLoader {
    private static let http = URLSessionHTTPClient()
    private static let index = MRMSIndex { await list(day: $0) }

    static func isComposite(_ template: String) -> Bool {
        template.contains("USCOMP-N0Q")
    }

    /// The scan file of each observed national frame, by index. Reads the day's list of files, and none of the files:
    /// each is downloaded when the map asks for it.
    static func files(for frames: [RadarFrame]) async -> [Int: RadarScanFile] {
        let national = frames.indices.filter { isComposite(frames[$0].urlTemplate) && !frames[$0].isForecast }
        let times = national.map { frames[$0].time }
        var volumes: [MRMSCatalog.Volume] = []
        for day in Set(times.map(dayString)).sorted() {
            if Task.isCancelled { return [:] }
            volumes += await index.volumes(day: day)
        }
        let matched = MRMSCatalog.match(times: times, volumes: volumes)
        var found: [Int: RadarScanFile] = [:]
        for frame in national {
            guard let volume = matched[frames[frame].time] else { continue }
            found[frame] = RadarScanFile.reading(volume.key) {
                // No download: worth another try. A file that is all there and too big to hold never changes, so
                // it is refused for good and its frame keeps the IEM tiles, instead of being decoded every minute.
                guard let data = await fetch(volume) else { return .failed }
                guard data.count <= 8 << 20 else { return .refused }
                switch MRMSDecoder.read(data) {
                case .field(let field): return .scan(RadarScan(file: volume.key, grid: .field(field)))
                case .tooBig: return .refused
                case .unreadable: return .failed
                }
            }
        }
        return found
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
        return try? await RadarDisk.cache.radarFile(url) { try await http.get(url, headers: [:]) }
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
