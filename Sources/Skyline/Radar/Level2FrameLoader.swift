import Foundation
import SkylineCore

/// Finds and decodes the lowest tilt for each frame of a site loop. `RadarGridJob` paints it for the visible map.
/// The IEM tiles stay the fallback: a missing volume, a short read, or a decode failure leaves them up.
enum Level2FrameLoader {
    private static let client = Level2Client(disk: RadarDisk.cache)

    static func siteID(_ template: String) -> String? {
        guard let range = template.range(of: "ridge::") else { return nil }
        let id = template[range.upperBound...].prefix { $0.isLetter }
        guard (3...4).contains(id.count) else { return nil }
        return String(id)
    }

    /// The scan file of each observed frame, by index. Reads the station's list of volumes, and none of the volumes:
    /// each is downloaded when the map asks for it. Frames close together can share one.
    static func files(for frames: [RadarFrame]) async -> [Int: RadarScanFile] {
        let observed = frames.indices.filter { !frames[$0].isForecast }
        guard let site = observed.lazy.compactMap({ siteID(frames[$0].urlTemplate) }).first else {
            let composite = frames.contains { $0.urlTemplate.contains("USCOMP") }
            SkylineLog.radarLevel2("radar level2 source=iem reason=\(composite ? "composite" : "no-site")")
            return [:]
        }
        guard let station = NexradStation.station(id: site) else {
            SkylineLog.radarLevel2("radar level2 site=\(site) source=iem reason=unknown-site")
            return [:]
        }
        let icao = station.icao
        let volumes = await Level2Index.shared.volumes(icao: icao)
        let matched = Level2Catalog.match(times: observed.map { frames[$0].time }, volumes: volumes)
        SkylineLog.radarLevel2("radar level2 site=\(icao) frames=\(frames.count) volumes=\(volumes.count) matched=\(matched.count)")
        var files: [Int: RadarScanFile] = [:]
        for index in observed {
            let frame = frames[index]
            guard let volume = matched[frame.time] else {
                let delta = volumes.map { Int(abs($0.time.timeIntervalSince(frame.time))) }.min() ?? -1
                SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=iem reason=no-volume delta=\(delta)")
                continue
            }
            let qc = qcTemplate(frame)
            files[index] = RadarScanFile(name: volume.prefix) {
                guard let sweep = await load(volume: volume, latitude: station.latitude, longitude: station.longitude, qc: qc) else {
                    SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=iem reason=decode-failed volume=\(volume.prefix)")
                    return nil
                }
                SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=level2 volume=\(volume.prefix) radials=\(sweep.radialCount)")
                return RadarScan(file: volume.prefix, grid: .sweep(sweep))
            }
        }
        return files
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
        guard !Task.isCancelled, let sweep = reader.finish() else { return nil }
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
