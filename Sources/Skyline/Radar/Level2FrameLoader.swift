import CoreGraphics
import Foundation
import MapKit
import SkylineCore

/// Loads the lowest tilt for one site loop and rasterizes the visible map rect.
/// The IEM tiles stay the fallback: a missing volume, a short read, or a decode failure leaves them up.
enum Level2FrameLoader {
    struct Loaded: Sendable {
        var index: Int
        var sweep: Level2Sweep
    }

    private static let client = Level2Client()

    static func siteID(_ template: String) -> String? {
        guard let range = template.range(of: "ridge::") else { return nil }
        let id = template[range.upperBound...].prefix { $0.isLetter }
        guard (3...4).contains(id.count) else { return nil }
        return String(id)
    }

    static func sweeps(frames: [RadarFrame], icao: String, latitude: Double, longitude: Double, shown: Int) -> AsyncStream<Loaded> {
        AsyncStream { continuation in
            let task = Task {
                await produce(frames: frames, icao: icao, latitude: latitude, longitude: longitude,
                              shown: shown, continuation: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One image for the visible map plus a margin, in the view's device pixels. Each gate is painted
    /// as its wedge, so a 250 m gate that covers several screen pixels keeps a polar edge.
    /// `pixelWidth` and `pixelHeight` are the visible map's device pixels (points × backing scale).
    static func raster(sweep: Level2Sweep, visible: MKMapRect, precip: PrecipFlagField?,
                       pixelWidth: Int, pixelHeight: Int) -> (image: CGImage, rect: MKMapRect)? {
        guard visible.size.width > 0, visible.size.height > 0 else { return nil }
        let margin = 0.2
        let factor = 1 + margin * 2
        let padded = MKMapRect(x: visible.origin.x - visible.size.width * margin,
                               y: visible.origin.y - visible.size.height * margin,
                               width: visible.size.width * factor, height: visible.size.height * factor)
        let northWest = MKMapPoint(x: padded.minX, y: padded.minY).coordinate
        let southEast = MKMapPoint(x: padded.maxX, y: padded.maxY).coordinate
        let fitted = Level2Rasterizer.fittedPixels(
            width: Int((Double(max(pixelWidth, 1)) * factor).rounded()),
            height: Int((Double(max(pixelHeight, 1)) * factor).rounded()))
        guard let rendered = Level2Rasterizer.render(
            sweep: sweep, north: northWest.latitude, west: northWest.longitude,
            south: southEast.latitude, east: southEast.longitude, precip: precip,
            pixelWidth: fitted.0, pixelHeight: fitted.1)
        else { return nil }
        guard let image = cgImage(rendered) else { return nil }
        let rect = MKMapRect(x: rendered.mapX, y: rendered.mapY, width: rendered.mapWidth, height: rendered.mapHeight)
        return (image, rect)
    }

    private static func produce(frames: [RadarFrame], icao: String, latitude: Double, longitude: Double,
                                shown: Int, continuation: AsyncStream<Loaded>.Continuation) async {
        let volumes = await Level2Index.shared.volumes(icao: icao)
        if Task.isCancelled { return }
        let matched = Level2Catalog.match(times: frames.map(\.time), volumes: volumes)
        SkylineLog.radarLevel2("radar level2 site=\(icao) frames=\(frames.count) volumes=\(volumes.count) matched=\(matched.count)")
        var order: [Int] = []
        if frames.indices.contains(shown) { order.append(shown) }
        for i in frames.indices where i != shown && !frames[i].isForecast { order.append(i) }
        let cache = SweepCache()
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
                        guard let volume else {
                            let delta = volumes.map { Int(abs($0.time.timeIntervalSince(frame.time))) }.min() ?? -1
                            SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=iem reason=no-volume delta=\(delta)")
                            return nil
                        }
                        if let hit = await cache.get(volume.prefix) {
                            SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=level2 volume=\(volume.prefix)")
                            return Loaded(index: index, sweep: hit)
                        }
                        guard let sweep = await load(volume: volume, latitude: latitude, longitude: longitude, qc: qcTemplate(frame)) else {
                            SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=iem reason=decode-failed volume=\(volume.prefix)")
                            return nil
                        }
                        await cache.set(volume.prefix, sweep)
                        SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=level2 volume=\(volume.prefix) radials=\(sweep.radialCount)")
                        return Loaded(index: index, sweep: sweep)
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

    private actor SweepCache {
        private var sweeps: [String: Level2Sweep] = [:]
        func get(_ prefix: String) -> Level2Sweep? { sweeps[prefix] }
        func set(_ prefix: String, _ sweep: Level2Sweep) { sweeps[prefix] = sweep }
    }

    private static func qcTemplate(_ frame: RadarFrame) -> String? {
        guard let url = URL(string: frame.urlTemplate) else { return nil }
        return RadarQC.fragment(url).params["qc"]
    }

    /// Chunks in order until the lowest tilt ends. A partial tilt is kept; no radials is a failure.
    private static func load(volume: Level2Catalog.Volume, latitude: Double, longitude: Double, qc: String?) async -> Level2Sweep? {
        guard let keys = try? await client.listKeys(prefix: volume.prefix + "-", maxPages: 2) else { return nil }
        let chunks = keys.compactMap { key -> (Int, String)? in
            guard let parsed = Level2Catalog.parseKey(key), parsed.volume.prefix == volume.prefix else { return nil }
            return (parsed.chunk, key)
        }.sorted { $0.0 < $1.0 }
        var reader = Level2VolumeReader(fallbackLatitude: latitude, fallbackLongitude: longitude)
        var total = 0
        for (_, key) in chunks.prefix(16) {
            if Task.isCancelled || reader.elevationDone { break }
            guard let data = try? await client.get(key: key) else { break }
            total += data.count
            if total > 8 << 20 { break }
            reader.append(data)
        }
        guard let sweep = reader.finish() else { return nil }
        guard let qc else { return sweep }
        return await applyQC(sweep, template: qc)
    }

    /// Fail-open: a mask that doesn't arrive leaves those gates alone, same as a provisional tile.
    private static func applyQC(_ sweep: Level2Sweep, template: String) async -> Level2Sweep {
        let tiles = Level2QC.tilesCovering(latitude: sweep.latitude, longitude: sweep.longitude,
                                           rangeMeters: Level2Geometry.maxRangeMeters, zoom: 6)
        var masks: [Level2MaskTile] = []
        for tile in tiles {
            let id = RadarQCMask.TileID(z: tile.z, x: tile.x, y: tile.y)
            let store = await MainActor.run { RadarImageCache.shared.maskStore }
            guard let alpha = await store.mask(template: template, tile: id) else { continue }
            masks.append(Level2MaskTile(z: tile.z, x: tile.x, y: tile.y, alpha: alpha))
        }
        guard !masks.isEmpty else { return sweep }
        return Level2QC.suppress(sweep, masks: masks)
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
