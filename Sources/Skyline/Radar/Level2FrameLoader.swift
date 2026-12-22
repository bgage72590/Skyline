import Foundation
import SkylineCore

/// Loads the lowest tilt for one site loop. `RadarGridJob` paints it for the visible map.
/// The IEM tiles stay the fallback: a missing volume, a short read, or a decode failure leaves them up.
enum Level2FrameLoader {
    struct Loaded: Sendable {
        var index: Int
        var sweep: Level2Sweep
        /// The volume it came from, so the next list of frames can use it again.
        var volume: String
    }

    private static let client = Level2Client()

    static func siteID(_ template: String) -> String? {
        guard let range = template.range(of: "ridge::") else { return nil }
        let id = template[range.upperBound...].prefix { $0.isLetter }
        guard (3...4).contains(id.count) else { return nil }
        return String(id)
    }

    /// `known` is what the last list of frames already downloaded, by volume. Only the new scans are fetched.
    static func sweeps(frames: [RadarFrame], icao: String, latitude: Double, longitude: Double, shown: Int, known: [String: Level2Sweep]) -> AsyncStream<Loaded> {
        AsyncStream { continuation in
            let task = Task {
                await produce(frames: frames, icao: icao, latitude: latitude, longitude: longitude,
                              shown: shown, known: known, continuation: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func produce(frames: [RadarFrame], icao: String, latitude: Double, longitude: Double,
                                shown: Int, known: [String: Level2Sweep], continuation: AsyncStream<Loaded>.Continuation) async {
        let volumes = await Level2Index.shared.volumes(icao: icao)
        if Task.isCancelled { return }
        let matched = Level2Catalog.match(times: frames.map(\.time), volumes: volumes)
        SkylineLog.radarLevel2("radar level2 site=\(icao) frames=\(frames.count) volumes=\(volumes.count) matched=\(matched.count)")
        var order: [Int] = []
        if frames.indices.contains(shown) { order.append(shown) }
        for i in frames.indices where i != shown && !frames[i].isForecast { order.append(i) }
        let cache = SweepCache(known)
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
                            return Loaded(index: index, sweep: hit, volume: volume.prefix)
                        }
                        guard let sweep = await load(volume: volume, latitude: latitude, longitude: longitude, qc: qcTemplate(frame)) else {
                            SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=iem reason=decode-failed volume=\(volume.prefix)")
                            return nil
                        }
                        await cache.set(volume.prefix, sweep)
                        SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=level2 volume=\(volume.prefix) radials=\(sweep.radialCount)")
                        return Loaded(index: index, sweep: sweep, volume: volume.prefix)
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
        private var sweeps: [String: Level2Sweep]
        init(_ known: [String: Level2Sweep]) { sweeps = known }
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
}
