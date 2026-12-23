import Foundation
import SkylineCore

/// Loads the low-level scan for each frame of a site loop. `RadarGridJob` paints it for the visible map.
/// The IEM tiles stay the fallback: a missing volume, a chunk that won't download, or a scan with a slice
/// missing leaves them up.
enum Level2FrameLoader {
    struct Loaded: Sendable {
        var index: Int
        var sweep: Level2Sweep
        /// The scan it is (`Level2Catalog.Scan.id`), so the next list of frames can use it again.
        var scan: String
    }

    private static let loader = Level2ScanLoader()

    static func siteID(_ template: String) -> String? {
        guard let range = template.range(of: "ridge::") else { return nil }
        let id = template[range.upperBound...].prefix { $0.isLetter }
        guard (3...4).contains(id.count) else { return nil }
        return String(id)
    }

    /// `known` is what the last list of frames already downloaded, by scan. Only the new scans are fetched.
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
        let order = RadarPolicy.scanOrder(frames, shown: shown)
        let volumes = await Level2Index.shared.volumes(icao: icao, newest: order.map { frames[$0].time }.max())
        if Task.isCancelled { return }
        let matched = Level2Catalog.match(times: order.map { frames[$0].time }, volumes: volumes)
        SkylineLog.radarLevel2("radar level2 site=\(icao) frames=\(frames.count) volumes=\(volumes.count) matched=\(matched.count)")
        let masks = await MainActor.run { RadarImageCache.shared.maskStore }
        await withTaskGroup(of: Loaded?.self) { group in
            var cursor = 0
            var inflight = 0
            func pump() {
                while inflight < 2, cursor < order.count {
                    let index = order[cursor]
                    cursor += 1
                    inflight += 1
                    let frame = frames[index]
                    let scan = matched[frame.time]
                    group.addTask {
                        guard let scan else {
                            let delta = volumes.map { Int(abs($0.time.timeIntervalSince(frame.time))) }.min() ?? -1
                            SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=iem reason=no-volume delta=\(delta)")
                            return nil
                        }
                        do {
                            let sweep: Level2Sweep
                            if let hit = known[scan.id] { sweep = hit } else {
                                sweep = try await loader.load(scan, latitude: latitude, longitude: longitude)
                            }
                            let clean = await Level2QC.filtered(sweep, for: frame, store: masks)
                            SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=level2 scan=\(scan.id) radials=\(clean.radialCount) masked=\(clean.mask != nil)")
                            return Loaded(index: index, sweep: clean, scan: scan.id)
                        } catch {
                            SkylineLog.radarLevel2("radar level2 site=\(icao) index=\(index) source=iem reason=\(error) scan=\(scan.id)")
                            return nil
                        }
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
}
