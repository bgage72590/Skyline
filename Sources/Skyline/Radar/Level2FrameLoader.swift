import Foundation
import SkylineCore

/// Finds the low-level scan for each frame of a site loop. `RadarGridJob` paints it for the visible map.
/// The IEM tiles stay the fallback: a missing volume, a chunk that won't download, or a scan with a slice
/// missing leaves them up.
enum Level2FrameLoader {
    /// Chunks are kept on the radar disk cache, so a scan that had to leave memory isn't downloaded again.
    private static let loader = Level2ScanLoader(client: Level2Client(disk: RadarDisk.cache))

    static func siteID(_ template: String) -> String? {
        guard let range = template.range(of: "ridge::") else { return nil }
        let id = template[range.upperBound...].prefix { $0.isLetter }
        guard (3...4).contains(id.count) else { return nil }
        return String(id)
    }

    /// The scan file of each observed frame, by index. Reads the station's list of volumes, and none of the volumes:
    /// each is downloaded when the map asks for it. Frames that show the same pass share one.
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
        let volumes = await Level2Index.shared.volumes(icao: icao, newest: observed.map { frames[$0].time }.max())
        if Task.isCancelled { return [:] }
        let matched = Level2Catalog.match(times: observed.map { frames[$0].time }, volumes: volumes)
        SkylineLog.radarLevel2("radar level2 site=\(icao) frames=\(frames.count) volumes=\(volumes.count) matched=\(matched.count)")
        let masks = await MainActor.run { RadarImageCache.shared.maskStore }
        var files: [Int: RadarScanFile] = [:]
        for index in observed {
            let frame = frames[index]
            guard let scan = matched[frame.time] else {
                let delta = volumes.map { Int(abs($0.time.timeIntervalSince(frame.time))) }.min() ?? -1
                SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=iem reason=no-volume delta=\(delta)")
                continue
            }
            files[index] = RadarScanFile(name: scan.id) {
                do {
                    let sweep = try await loader.load(scan, latitude: station.latitude, longitude: station.longitude)
                    let clean = await Level2QC.filtered(sweep, for: frame, store: masks)
                    SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=level2 scan=\(scan.id) radials=\(clean.radialCount) masked=\(clean.mask != nil)")
                    return RadarScan(file: scan.id, grid: .sweep(clean))
                } catch {
                    SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=iem reason=\(error) scan=\(scan.id)")
                    return nil
                }
            }
        }
        return files
    }
}
