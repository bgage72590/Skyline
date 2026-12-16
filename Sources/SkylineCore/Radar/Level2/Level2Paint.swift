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
    ///
    /// `pixelWidth` and `pixelHeight` paint each gate as its polar wedge at that many pixels, which is
    /// the screen's device size of this rect. The `maxSide` sampler is the comparison path and the
    /// tests; a screen-sized image is what the map draws.
    public static func render(sweep: Level2Sweep, north: Double, west: Double, south: Double, east: Double,
                              precip: PrecipFlagField? = nil, maxSide: Int = 768, cellDegrees: Double? = nil,
                              pixelWidth: Int = 0, pixelHeight: Int = 0) -> Level2Raster? {
        guard north > south, east > west, maxSide > 0 else { return nil }
        let x0 = Level2Mercator.x(longitude: west)
        let x1 = Level2Mercator.x(longitude: east)
        let y0 = Level2Mercator.y(latitude: north)
        let y1 = Level2Mercator.y(latitude: south)
        guard x1 > x0, y1 > y0 else { return nil }
        if pixelWidth > 0, pixelHeight > 0, cellDegrees == nil {
            return paintGates(sweep: sweep, precip: precip, width: pixelWidth, height: pixelHeight,
                              x0: x0, y0: y0, x1: x1, y1: y1, north: north, west: west, south: south, east: east)
        }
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

    /// Shrinks a requested bitmap so one on-screen frame stays under about 40 MB.
    public static func fittedPixels(width: Int, height: Int, maxSide: Int = 4096, maxPixels: Int = 10_000_000) -> (Int, Int) {
        var w = max(1, width)
        var h = max(1, height)
        let side = max(w, h)
        if side > maxSide {
            let scale = Double(maxSide) / Double(side)
            w = max(1, Int((Double(w) * scale).rounded()))
            h = max(1, Int((Double(h) * scale).rounded()))
        }
        let pixels = w * h
        if pixels > maxPixels {
            let scale = (Double(maxPixels) / Double(pixels)).squareRoot()
            w = max(1, Int((Double(w) * scale).rounded()))
            h = max(1, Int((Double(h) * scale).rounded()))
        }
        return (w, h)
    }

    /// Each echo gate is a 0.5° × 250 m wedge. Painting the wedge, instead of sampling a coarse
    /// mercator grid and enlarging it, keeps the gate's polar edges at the bitmap's own pixels.
    private static func paintGates(sweep: Level2Sweep, precip: PrecipFlagField?, width: Int, height: Int,
                                   x0: Double, y0: Double, x1: Double, y1: Double,
                                   north: Double, west: Double, south: Double, east: Double) -> Level2Raster {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let mapW = x1 - x0
        let mapH = y1 - y0
        let siteLat = sweep.latitude
        let siteLon = sweep.longitude
        let spacing = sweep.gateSpacingMeters
        let halfR = spacing / 2
        let count = max(sweep.azimuthCount, 1)
        let dAz = 360.0 / Double(count)
        let clampLat = min(max(siteLat, south), north)
        let clampLon = min(max(siteLon, west), east)
        let near = Level2Geometry.rangeAzimuth(fromLat: siteLat, fromLon: siteLon, latitude: clampLat, longitude: clampLon).range
        let far = [north, south].flatMap { lat in [west, east].map { lon in
            Level2Geometry.rangeAzimuth(fromLat: siteLat, fromLon: siteLon, latitude: lat, longitude: lon).range
        } }.max() ?? near
        let minRange = max(0, near - spacing)
        let maxRange = far + spacing
        func project(azimuth: Double, range: Double) -> (Double, Double) {
            let point = Level2Geometry.destination(latitude: siteLat, longitude: siteLon, azimuthDegrees: azimuth, rangeMeters: range)
            let mx = Level2Mercator.x(longitude: point.longitude)
            let my = Level2Mercator.y(latitude: point.latitude)
            return ((mx - x0) / mapW * Double(width), (my - y0) / mapH * Double(height))
        }
        for bin in 0..<sweep.azimuthCount where sweep.filled.indices.contains(bin) && sweep.filled[bin] != 0 {
            let az0 = Double(bin) * dAz
            let row = bin * sweep.gateCount
            for gate in 0..<sweep.gateCount {
                let raw = sweep.gates[row + gate]
                if raw <= 1 { continue }
                let range = sweep.firstGateMeters + Double(gate) * spacing
                if range + halfR < minRange || range - halfR > maxRange { continue }
                guard sweep.scale != 0 else { continue }
                let dbz = (Double(raw) - sweep.offset) / sweep.scale
                let cls: UInt8
                if let precip {
                    let center = Level2Geometry.destination(latitude: siteLat, longitude: siteLon,
                                                           azimuthDegrees: az0 + dAz / 2, rangeMeters: range)
                    cls = precip.sample(latitude: center.latitude, longitude: center.longitude)
                } else {
                    cls = 0
                }
                let color = Level2Paint.color(dbz: dbz, precipClass: cls)
                if color.3 == 0 { continue }
                let quad = [
                    project(azimuth: az0, range: max(0, range - halfR)),
                    project(azimuth: az0 + dAz, range: max(0, range - halfR)),
                    project(azimuth: az0 + dAz, range: range + halfR),
                    project(azimuth: az0, range: range + halfR),
                ]
                fill(quad, color: color, rgba: &rgba, width: width, height: height)
            }
        }
        return Level2Raster(width: width, height: height, rgba: rgba, mapX: x0, mapY: y0, mapWidth: mapW, mapHeight: mapH)
    }

    /// Half a pixel of overlap so neighbouring wedges don't leave a clear crack.
    private static func fill(_ quad: [(Double, Double)], color: (UInt8, UInt8, UInt8, UInt8),
                             rgba: inout [UInt8], width: Int, height: Int) {
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        for point in quad {
            minX = min(minX, Int(floor(point.0)))
            maxX = max(maxX, Int(floor(point.0)))
            minY = min(minY, Int(floor(point.1)))
            maxY = max(maxY, Int(floor(point.1)))
        }
        minX = max(0, minX - 1)
        minY = max(0, minY - 1)
        maxX = min(width - 1, maxX + 1)
        maxY = min(height - 1, maxY + 1)
        guard minX <= maxX, minY <= maxY else { return }
        if (maxX - minX + 1) * (maxY - minY + 1) > 80_000 { return }
        let slop = 0.6
        for y in minY...maxY {
            for x in minX...maxX {
                let px = Double(x) + 0.5
                let py = Double(y) + 0.5
                var sign = 0.0
                var outside = false
                for i in 0..<4 {
                    let a = quad[i]
                    let b = quad[(i + 1) % 4]
                    let cross = (b.0 - a.0) * (py - a.1) - (b.1 - a.1) * (px - a.0)
                    if sign == 0 { sign = cross }
                    else if sign > 0, cross < -slop { outside = true; break }
                    else if sign < 0, cross > slop { outside = true; break }
                }
                if outside { continue }
                let i = (y * width + x) * 4
                rgba[i] = color.0
                rgba[i + 1] = color.1
                rgba[i + 2] = color.2
                rgba[i + 3] = color.3
            }
        }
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
