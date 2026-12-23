import Foundation

/// Web Mercator shared with `TileMath` (world size 2^28) and MapKit's map points.
public enum Level2Mercator {
    public static func x(longitude: Double) -> Double {
        (longitude + 180) / 360 * TileMath.worldSize
    }

    public static func y(latitude: Double) -> Double {
        let lat = min(85, max(-85, latitude)) * .pi / 180
        let norm = (1 - log(tan(lat) + 1 / cos(lat)) / .pi) / 2
        return norm * TileMath.worldSize
    }

    public static func longitude(x: Double) -> Double { x / TileMath.worldSize * 360 - 180 }

    public static func latitude(y: Double) -> Double {
        let norm = y / TileMath.worldSize
        return atan(sinh(.pi * (1 - 2 * norm))) * 180 / .pi
    }
}

/// One dilated MRMS `lcref` mask tile. Empty `alpha` is clear sky (suppress). A missing tile is fail-open.
public struct Level2MaskTile: Sendable, Equatable {
    public var z: Int
    public var x: Int
    public var y: Int
    public var alpha: [UInt8]

    public init(z: Int, x: Int, y: Int, alpha: [UInt8]) {
        self.z = z
        self.x = x
        self.y = y
        self.alpha = alpha
    }
}

public enum Level2QC {
    /// Takes birds, insects and ground clutter out of a scan, using the mask its frame carries.
    ///
    /// A new frame borrows the newest mask NOAA has until its own is published, and a mask tile can fail to
    /// load. Either way the scan keeps its gates as received, so the next list of frames cleans it again. A
    /// storm that a borrowed mask was too old to know about comes back then.
    public static func filtered(_ sweep: Level2Sweep, for frame: RadarFrame, store: RadarQCMaskStore) async -> Level2Sweep {
        guard let template = RadarQC.maskTemplate(in: frame.urlTemplate), sweep.mask != template else { return sweep }
        var raw = sweep
        if let received = sweep.received {
            raw.gates = received
            raw.received = nil
            raw.mask = nil
        } else if sweep.mask != nil {
            return sweep // already cleaned with the frame's own mask
        }
        let tiles = tilesCovering(latitude: raw.latitude, longitude: raw.longitude,
                                  rangeMeters: Level2Geometry.maxRangeMeters, zoom: RadarQCMask.maxMaskZoom)
        let masks = await withTaskGroup(of: Level2MaskTile?.self) { group in
            for tile in tiles {
                group.addTask {
                    let id = RadarQCMask.TileID(z: tile.z, x: tile.x, y: tile.y)
                    guard let alpha = await store.mask(template: template, tile: id) else { return nil }
                    return Level2MaskTile(z: tile.z, x: tile.x, y: tile.y, alpha: alpha)
                }
            }
            var arrived: [Level2MaskTile] = []
            for await tile in group { if let tile { arrived.append(tile) } }
            return arrived
        }
        // Fail-open: gates under a mask tile that didn't arrive are left alone.
        var clean = suppress(raw, masks: masks)
        let hasAll = masks.count == tiles.count
        if hasAll { clean.mask = template }
        if !hasAll || !RadarQC.isOwnMask(template, at: frame.time) { clean.received = raw.gates }
        return clean
    }

    /// Zeros gates whose centres fall in a mask pixel with no echo. Gates outside every provided tile
    /// are kept, matching the tile path's fail-open when a mask can't be fetched.
    public static func suppress(_ sweep: Level2Sweep, masks: [Level2MaskTile]) -> Level2Sweep {
        guard !masks.isEmpty, sweep.gateCount > 0 else { return sweep }
        let zoom = masks[0].z
        var byKey: [Int: Level2MaskTile] = [:]
        for mask in masks where mask.z == zoom { byKey[key(mask.x, mask.y)] = mask }
        var out = sweep
        let n = Double(1 << zoom)
        let tileWorld = TileMath.worldSize / n
        for bin in 0..<sweep.azimuthCount where sweep.filled[bin] != 0 {
            let azimuth = Double(bin) * (360.0 / Double(sweep.azimuthCount))
            let row = bin * sweep.gateCount
            for gate in 0..<sweep.gateCount where sweep.gates[row + gate] > 1 {
                let range = sweep.firstGateMeters + Double(gate) * sweep.gateSpacingMeters
                let point = Level2Geometry.destination(latitude: sweep.latitude, longitude: sweep.longitude,
                                                       azimuthDegrees: azimuth, rangeMeters: range)
                let mx = Level2Mercator.x(longitude: point.longitude)
                let my = Level2Mercator.y(latitude: point.latitude)
                let tx = Int(floor(mx / tileWorld))
                let ty = Int(floor(my / tileWorld))
                guard let mask = byKey[key(tx, ty)] else { continue }
                let keep: Bool
                if mask.alpha.isEmpty {
                    keep = false
                } else if mask.alpha.count != 256 * 256 {
                    continue
                } else {
                    let px = min(255, max(0, Int((mx - Double(tx) * tileWorld) / tileWorld * 256)))
                    let py = min(255, max(0, Int((my - Double(ty) * tileWorld) / tileWorld * 256)))
                    keep = mask.alpha[py * 256 + px] > 0
                }
                if !keep { out.gates[row + gate] = 0 }
            }
        }
        return out
    }

    /// Mask tiles (z ≤ 6) covering the radar disk, for the existing dilated-mask fetch.
    public static func tilesCovering(latitude: Double, longitude: Double, rangeMeters: Double, zoom: Int) -> [(z: Int, x: Int, y: Int)] {
        let z = min(6, max(0, zoom))
        let pad = rangeMeters / 110_000
        let north = min(85, latitude + pad)
        let south = max(-85, latitude - pad)
        let west = longitude - pad / max(0.2, cos(latitude * .pi / 180))
        let east = longitude + pad / max(0.2, cos(latitude * .pi / 180))
        let n = Double(1 << z)
        let tileWorld = TileMath.worldSize / n
        let x0 = Int(floor(Level2Mercator.x(longitude: west) / tileWorld))
        let x1 = Int(floor(Level2Mercator.x(longitude: east) / tileWorld))
        let y0 = Int(floor(Level2Mercator.y(latitude: north) / tileWorld))
        let y1 = Int(floor(Level2Mercator.y(latitude: south) / tileWorld))
        let limit = 1 << z
        var tiles: [(z: Int, x: Int, y: Int)] = []
        for x in x0...x1 {
            for y in y0...y1 where y >= 0 && y < limit {
                let wrapped = (x % limit + limit) % limit
                tiles.append((z, wrapped, y))
            }
        }
        return tiles
    }

    private static func key(_ x: Int, _ y: Int) -> Int { x &* 8192 &+ y }
}
