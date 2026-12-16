import CoreGraphics
import Foundation
import MapKit
import SkylineCore

/// Loads NOAA MRMS composite reflectivity for national frames and rasterizes the visible map rect.
/// IEM `USCOMP-N0Q` tiles stay up until a field arrives, and stay up if the listing or the decode fails.
enum MRMSFrameLoader {
    struct Loaded: Sendable {
        var index: Int
        var field: MRMSField
    }

    private static let http = URLSessionHTTPClient()

    static func isComposite(_ template: String) -> Bool {
        template.contains("USCOMP-N0Q")
    }

    static func fields(frames: [RadarFrame], shown: Int) -> AsyncStream<Loaded> {
        AsyncStream { continuation in
            let task = Task {
                await produce(frames: frames, shown: shown, continuation: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One image for the visible map plus a screen of margin, in map points.
    static func raster(field: MRMSField, visible: MKMapRect, precip: PrecipFlagField?, smooth: Bool) -> (image: CGImage, rect: MKMapRect)? {
        guard visible.size.width > 0, visible.size.height > 0 else { return nil }
        let padded = MKMapRect(x: visible.origin.x - visible.size.width, y: visible.origin.y - visible.size.height,
                               width: visible.size.width * 3, height: visible.size.height * 3)
        let northWest = MKMapPoint(x: padded.minX, y: padded.minY).coordinate
        let southEast = MKMapPoint(x: padded.maxX, y: padded.maxY).coordinate
        guard let rendered = MRMSRasterizer.render(
            field: field, north: northWest.latitude, west: northWest.longitude,
            south: southEast.latitude, east: southEast.longitude, precip: precip, smooth: smooth)
        else { return nil }
        guard let image = cgImage(rendered) else { return nil }
        let rect = MKMapRect(x: rendered.mapX, y: rendered.mapY, width: rendered.mapWidth, height: rendered.mapHeight)
        return (image, rect)
    }

    private static func produce(frames: [RadarFrame], shown: Int, continuation: AsyncStream<Loaded>.Continuation) async {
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
                        guard let volume, let data = await fetch(volume), data.count <= 8 << 20,
                              let field = MRMSDecoder.decode(data) else { return nil }
                        return Loaded(index: index, field: field)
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

    private static func cgImage(_ raster: Level2Raster) -> CGImage? {
        let count = raster.width * raster.height
        guard raster.width > 0, raster.height > 0, raster.rgba.count == count * 4 else { return nil }
        var premul = [UInt8](repeating: 0, count: raster.rgba.count)
        var i = 0
        while i < raster.rgba.count {
            let a = Int(raster.rgba[i + 3])
            premul[i] = UInt8(Int(raster.rgba[i]) * a / 255)
            premul[i + 1] = UInt8(Int(raster.rgba[i + 1]) * a / 255)
            premul[i + 2] = UInt8(Int(raster.rgba[i + 2]) * a / 255)
            premul[i + 3] = raster.rgba[i + 3]
            i += 4
        }
        guard let provider = CGDataProvider(data: Data(premul) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: raster.width, height: raster.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: raster.width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
