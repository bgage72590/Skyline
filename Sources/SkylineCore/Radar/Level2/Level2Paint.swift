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

/// N0B colours, the same alpha ramp as the IEM raster, and the snow/hail tables.
public enum Level2Paint {
    /// Straight RGBA. Below the first echo bin is transparent. Snow and hail replace RGB only.
    public static func color(dbz: Double, precipClass: UInt8 = 0) -> (UInt8, UInt8, UInt8, UInt8) {
        guard dbz.isFinite else { return (0, 0, 0, 0) }
        let level = 1 + Int(((dbz + 32) * 2).rounded())
        let palette = PrecipTypePalettes.n0b
        guard level >= 2, !palette.isEmpty else { return (0, 0, 0, 0) }
        let index = min(palette.count - 1, level)
        let alpha = RidgeRaster.echoAlpha(level: min(level, 255), cover: 1)
        guard alpha > 0 else { return (0, 0, 0, 0) }
        var rgb = palette[index]
        if precipClass == 2 || precipClass == 3 {
            let half = level - 65 // N0B index to dBZ half-steps
            let bin = PrecipTypeRecolor.bin(halfSteps: half)
            rgb = precipClass == 2 ? PrecipTypeRecolor.snowTable[bin] : PrecipTypeRecolor.hailTable[bin]
        }
        return (rgb.0, rgb.1, rgb.2, alpha)
    }
}

public struct Level2Raster: Sendable {
    public var width: Int
    public var height: Int
    public var rgba: [UInt8]
    /// Mercator rect (MapKit map points) the pixels cover, north-up.
    public var mapX: Double
    public var mapY: Double
    public var mapWidth: Double
    public var mapHeight: Double
}

public enum Level2Rasterizer {
    /// Nearest gate, one pixel per gate until `maxSide`. `cellDegrees` quantizes the sample to a coarser
    /// grid (the 0.01° national cell) so a comparison image shows today's block size. Level II itself
    /// always passes nil: the smoothing slider does not blur these gates.
    public static func render(sweep: Level2Sweep, north: Double, west: Double, south: Double, east: Double,
                              precip: PrecipFlagField? = nil, maxSide: Int = 768, cellDegrees: Double? = nil) -> Level2Raster? {
        guard north > south, east > west, maxSide > 0 else { return nil }
        let x0 = Level2Mercator.x(longitude: west)
        let x1 = Level2Mercator.x(longitude: east)
        let y0 = Level2Mercator.y(latitude: north)
        let y1 = Level2Mercator.y(latitude: south)
        guard x1 > x0, y1 > y0 else { return nil }
        let midLat = (north + south) / 2 * .pi / 180
        let metersPerWorld = 2 * .pi * Level2Geometry.earthRadiusMeters * cos(midLat) / TileMath.worldSize
        let spacing = max(sweep.gateSpacingMeters, 1)
        let worldPerGate = spacing / max(metersPerWorld, 0.001)
        guard worldPerGate.isFinite, worldPerGate > 0 else { return nil }
        let rawWidth = ((x1 - x0) / worldPerGate).rounded(.up)
        let rawHeight = ((y1 - y0) / worldPerGate).rounded(.up)
        guard rawWidth.isFinite, rawHeight.isFinite, rawWidth < 100_000, rawHeight < 100_000 else { return nil }
        var width = max(1, Int(rawWidth))
        var height = max(1, Int(rawHeight))
        let cap = maxSide
        if width > cap || height > cap {
            let scale = Double(cap) / Double(max(width, height))
            width = max(1, Int((Double(width) * scale).rounded()))
            height = max(1, Int((Double(height) * scale).rounded()))
        }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let stepX = (x1 - x0) / Double(width)
        let stepY = (y1 - y0) / Double(height)
        for py in 0..<height {
            let y = y0 + (Double(py) + 0.5) * stepY
            let lat = Level2Mercator.latitude(y: y)
            for px in 0..<width {
                let x = x0 + (Double(px) + 0.5) * stepX
                var lon = Level2Mercator.longitude(x: x)
                var sampleLat = lat
                if let cell = cellDegrees, cell > 0 {
                    sampleLat = (lat / cell).rounded() * cell
                    lon = (lon / cell).rounded() * cell
                }
                guard let dbz = sweep.reflectivity(latitude: sampleLat, longitude: lon) else { continue }
                let cls = precip?.sample(latitude: sampleLat, longitude: lon) ?? 0
                let c = Level2Paint.color(dbz: dbz, precipClass: cls)
                let i = (py * width + px) * 4
                rgba[i] = c.0
                rgba[i + 1] = c.1
                rgba[i + 2] = c.2
                rgba[i + 3] = c.3
            }
        }
        return Level2Raster(width: width, height: height, rgba: rgba, mapX: x0, mapY: y0, mapWidth: x1 - x0, mapHeight: y1 - y0)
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
