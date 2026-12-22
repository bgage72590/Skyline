import Dispatch
import Foundation

/// A rendered radar picture over a Web Mercator rect: premultiplied RGBA, north-up, ready to wrap in
/// a `CGImage` (premultipliedLast, sRGB) without another pass.
public struct RadarImage: Sendable {
    public var width: Int
    public var height: Int
    public var pixels: [UInt8]
    /// Map points (2^28 world, MapKit's) the pixels cover.
    public var mapX: Double
    public var mapY: Double
    public var mapWidth: Double
    public var mapHeight: Double
    /// False when nothing in the rect is above the colour ramp's floor.
    public var hasEcho: Bool
}

/// The map rect to paint and the bitmap size to paint it at. `smooth` interpolates reflectivity
/// between gates or cells before colouring; Raw keeps each gate or cell's own value. Both are
/// filtered over the pixel's footprint, so neither aliases when zoomed out.
public struct RadarRenderRequest: Sendable, Equatable {
    public var mapX: Double
    public var mapY: Double
    public var mapWidth: Double
    public var mapHeight: Double
    public var width: Int
    public var height: Int
    public var smooth: Bool
    /// Fraction of the visible size added on every side (0 when the rect is exactly what is seen).
    public var margin: Double
    /// Which reflectivity ramp painted this picture. A dark picture cannot stand in for a light one.
    public var mapStyle: RadarMapStyle

    public init(mapX: Double, mapY: Double, mapWidth: Double, mapHeight: Double, width: Int, height: Int, smooth: Bool,
                margin: Double = 0, mapStyle: RadarMapStyle = .dark) {
        self.mapX = mapX
        self.mapY = mapY
        self.mapWidth = mapWidth
        self.mapHeight = mapHeight
        self.width = width
        self.height = height
        self.smooth = smooth
        self.margin = margin
        self.mapStyle = mapStyle
    }

    /// The visible rect padded by `margin` of its size on every side, at `pixelsPerPoint` bitmap pixels
    /// per view point, shrunk if needed to stay under `maxPixels`.
    public static func padded(visibleX: Double, visibleY: Double, visibleWidth: Double, visibleHeight: Double,
                              viewWidth: Double, viewHeight: Double, pixelsPerPoint: Double,
                              margin: Double = 0.2, maxPixels: Int = 6_000_000, smooth: Bool,
                              mapStyle: RadarMapStyle = .dark) -> RadarRenderRequest? {
        guard visibleWidth > 0, visibleHeight > 0, viewWidth > 0, viewHeight > 0, pixelsPerPoint > 0,
              visibleWidth.isFinite, visibleHeight.isFinite else { return nil }
        let factor = 1 + 2 * margin
        var w = viewWidth * factor * pixelsPerPoint
        var h = viewHeight * factor * pixelsPerPoint
        if w * h > Double(maxPixels) {
            let shrink = (Double(maxPixels) / (w * h)).squareRoot()
            w *= shrink
            h *= shrink
        }
        let width = max(1, Int(w.rounded()))
        let height = max(1, Int(h.rounded()))
        return RadarRenderRequest(mapX: visibleX - visibleWidth * margin, mapY: visibleY - visibleHeight * margin,
                                  mapWidth: visibleWidth * factor, mapHeight: visibleHeight * factor,
                                  width: width, height: height, smooth: smooth, margin: margin, mapStyle: mapStyle)
    }

    /// Bitmap pixels per view point. Raw keeps the screen's backing scale so gate edges stay crisp.
    /// Smooth uses it too while the data is finer than a point (zoomed out, where it shows more
    /// detail), and 1 once a gate or cell is bigger than a point: the interpolated picture is smooth
    /// there, and a quarter of the pixels keeps a still, zoomed-in frame cheap.
    ///
    /// `playing` is the moving loop (playback or a scrub). It uses at most one pixel per point. The
    /// frame on screen is painted again at the still-frame scale when the loop stops, so a paused map
    /// does not stay soft.
    public static func pixelsPerPoint(dataMeters: Double, pointMeters: Double, backingScale: Double, smooth: Bool,
                                      playing: Bool = false) -> Double {
        let scale = backingScale.isFinite ? min(3, max(1, backingScale)) : 2
        let rest = smooth ? (pointMeters > dataMeters ? scale : 1) : scale
        return playing ? min(rest, 1) : rest
    }

    /// Ground metres per map point at a latitude (MapKit's `MKMetersPerMapPointAtLatitude`).
    public static func metersPerMapPoint(latitude: Double) -> Double {
        2 * Double.pi * Level2Geometry.earthRadiusMeters * cos(latitude * Double.pi / 180) / TileMath.worldSize
    }

    /// Map points per bitmap pixel.
    public var mapPointsPerPixel: Double { mapWidth / Double(max(width, 1)) }

    /// The part of the rect that is on screen: the rect without its margin.
    public var visible: (x: Double, y: Double, width: Double, height: Double) {
        let f = max(0, margin) / (1 + 2 * max(0, margin))
        return (mapX + mapWidth * f, mapY + mapHeight * f, mapWidth * (1 - 2 * f), mapHeight * (1 - 2 * f))
    }

    /// True when this picture can stand in for `other` without a visible change: it covers what
    /// `other` shows on screen (a pan inside the margin), its pixels are within 25% of the size
    /// `other` asks for (not a zoom), and it is smoothed the same way.
    public func covers(_ other: RadarRenderRequest) -> Bool {
        guard smooth == other.smooth, mapStyle == other.mapStyle else { return false }
        let seen = other.visible
        let tolerance = mapPointsPerPixel * 0.5
        guard mapX <= seen.x + tolerance, mapY <= seen.y + tolerance,
              mapX + mapWidth >= seen.x + seen.width - tolerance,
              mapY + mapHeight >= seen.y + seen.height - tolerance else { return false }
        let ratio = mapPointsPerPixel / max(other.mapPointsPerPixel, 1e-12)
        return ratio > 0.8 && ratio < 1.25
    }
}

/// Shared pixel pipeline. Each pixel weighs the gates or cells under it with a separable kernel;
/// the weighted echo fraction and mean dBZ become a colour from `RadarPalette`, with the echo edge
/// anti-aliased at about one pixel.
enum RadarPixel {
    /// Widest kernel radius, in cells. Past it a pixel is undersampled, which only happens far outside
    /// the zooms the map allows, or within a few km of a radar site.
    static let maxRadius = 8.0
    /// Weights one axis can need: a smooth kernel spans 2 × `maxRadius` + 1 cells.
    static let tapCapacity = 20

    /// Weights along one axis for a pixel centred at `x` (cell centres at integers) that covers
    /// `foot` cells. Smooth: a tent of half-width max(1, foot), which is linear interpolation when
    /// zoomed in and an average with no aliasing when zoomed out, and changes smoothly between them.
    /// Raw: how much of each cell the pixel covers, so a cell keeps its own value and its edges are
    /// exactly anti-aliased. Writes the weights to `w`; returns the first cell and the weight count.
    @inline(__always)
    static func taps(_ x: Double, foot: Double, smooth: Bool, into w: UnsafeMutablePointer<Double>) -> (first: Int, count: Int) {
        if smooth {
            let h = min(maxRadius, max(1, foot))
            let lo = Int((x - h).rounded(.up)), hi = Int((x + h).rounded(.down))
            var n = 0
            if lo <= hi {
                for k in lo...hi where n < tapCapacity {
                    w[n] = max(0, 1 - abs(Double(k) - x) / h)
                    n += 1
                }
            }
            return (lo, n)
        }
        let half = min(maxRadius, max(foot, 1e-3)) / 2
        let a = x - half, b = x + half
        let lo = Int((a + 0.5).rounded(.down)), hi = Int((b + 0.5).rounded(.down))
        var n = 0
        if lo <= hi {
            for k in lo...hi where n < tapCapacity {
                w[n] = max(0, min(b, Double(k) + 0.5) - max(a, Double(k) - 0.5))
                n += 1
            }
        }
        return (lo, n)
    }

    /// Scratch for one band: weights for the two axes, and one row of precipitation classes.
    static func withBandScratch<T>(width: Int, _ body: (UnsafeMutablePointer<Double>, UnsafeMutablePointer<Double>,
                                                        UnsafeMutablePointer<UInt8>) -> T) -> T {
        let first = UnsafeMutablePointer<Double>.allocate(capacity: tapCapacity)
        let second = UnsafeMutablePointer<Double>.allocate(capacity: tapCapacity)
        let classes = UnsafeMutablePointer<UInt8>.allocate(capacity: max(width, 1))
        classes.initialize(repeating: 0, count: max(width, 1))
        defer { first.deallocate(); second.deallocate(); classes.deallocate() }
        return body(first, second, classes)
    }

    /// `cover` is the echo fraction of the pixel (0…1), `dbz` the mean over its echo, `edge` how much
    /// the cover changes across one pixel. Writes premultiplied RGBA; leaves no-echo pixels clear.
    @inline(__always)
    static func write(_ out: UnsafeMutablePointer<UInt8>, cover: Double, dbz: Double, edge: Double, precipClass: UInt8,
                      style: RadarMapStyle = .dark) -> Bool {
        guard cover > 0 else { return false }
        // About one pixel of transition around the half-cover contour; a pixel bigger than a gate
        // already averaged its samples, so its cover is used as is.
        let w = min(0.5, max(0.02, edge * 0.5))
        let ramp = min(1, max(0, (cover - 0.5) / (2 * w) + 0.5))
        guard ramp > 0 else { return false }
        let c = RadarPalette.premultiplied(dbz: dbz, precipClass: precipClass, style: style)
        guard c != 0 else { return false }
        if ramp >= 1 {
            out[0] = UInt8(truncatingIfNeeded: c)
            out[1] = UInt8(truncatingIfNeeded: c >> 8)
            out[2] = UInt8(truncatingIfNeeded: c >> 16)
            out[3] = UInt8(truncatingIfNeeded: c >> 24)
        } else {
            out[0] = UInt8((Double(c & 0xFF) * ramp).rounded())
            out[1] = UInt8((Double((c >> 8) & 0xFF) * ramp).rounded())
            out[2] = UInt8((Double((c >> 16) & 0xFF) * ramp).rounded())
            out[3] = UInt8((Double(c >> 24) * ramp).rounded())
        }
        return out[3] > 0
    }

    /// Rows per band handed to one core.
    static let bandRows = 16

    /// Paints `height` rows in bands on every core. `body` gets a band's rows and the image's first
    /// byte, writes only those rows, and returns whether it painted any echo.
    static func paintBands(width: Int, height: Int,
                           _ body: @Sendable (Range<Int>, UnsafeMutablePointer<UInt8>) -> Bool) -> (pixels: [UInt8], hasEcho: Bool) {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let bands = (height + bandRows - 1) / bandRows
        let flags = UnsafeMutablePointer<Bool>.allocate(capacity: max(bands, 1))
        flags.initialize(repeating: false, count: max(bands, 1))
        defer { flags.deallocate() }
        pixels.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            let shared = SharedPointers(pixels: base, flags: flags)
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                let rows = band * bandRows..<min(height, (band + 1) * bandRows)
                shared.flags[band] = body(rows, shared.pixels)
            }
        }
        var any = false
        for band in 0..<bands where flags[band] { any = true; break }
        return (pixels, any)
    }

    /// Raw pointers handed to the bands; every band touches disjoint bytes.
    private struct SharedPointers: @unchecked Sendable {
        let pixels: UnsafeMutablePointer<UInt8>
        let flags: UnsafeMutablePointer<Bool>
    }

    /// Runs `body` over `count` items in chunks on every core, for building lookup grids.
    static func parallel(_ count: Int, chunk: Int = 32, _ body: @Sendable (Range<Int>) -> Void) {
        let chunks = (count + chunk - 1) / chunk
        DispatchQueue.concurrentPerform(iterations: chunks) { i in
            body(i * chunk..<min(count, (i + 1) * chunk))
        }
    }

    /// A Float buffer shared by `parallel` chunks that write disjoint ranges of it.
    final class FloatGrid: @unchecked Sendable {
        let count: Int
        let values: UnsafeMutablePointer<Float>
        init(count: Int, repeating value: Float) {
            self.count = count
            values = .allocate(capacity: max(count, 1))
            values.initialize(repeating: value, count: max(count, 1))
        }
        deinit { values.deallocate() }
    }
}

/// Paints a Level II lowest-tilt sweep. Every bitmap pixel is located in the radar's own polar
/// coordinates and sampled there, so 250 m gates neither turn into wedges and blocks when zoomed in
/// nor alias into streaks when several of them share one pixel.
public enum Level2Renderer {
    /// Widest range average, in gates either side, for the smooth display grid.
    static let maxRangeHalfWindow = 3

    public static func render(_ sweep: Level2Sweep, request r: RadarRenderRequest, precip: PrecipFlagField? = nil) -> RadarImage? {
        let azimuths = sweep.azimuthCount, gateCount = sweep.gateCount
        guard r.width > 0, r.height > 0, r.mapWidth > 0, r.mapHeight > 0, azimuths > 0, gateCount > 0,
              sweep.gateSpacingMeters > 0, sweep.scale != 0, sweep.filled.count == azimuths,
              sweep.gates.count >= azimuths * gateCount else { return nil }
        let width = r.width, height = r.height
        let rad = Double.pi / 180
        let earth = Level2Geometry.earthRadiusMeters
        let stepX = r.mapWidth / Double(width)
        let stepY = r.mapHeight / Double(height)
        let phi1 = sweep.latitude * rad
        let sinPhi1 = sin(phi1), cosPhi1 = cos(phi1)
        let spacing = sweep.gateSpacingMeters, first = sweep.firstGateMeters
        let binDegrees = 360.0 / Double(azimuths)
        let binRadians = binDegrees * rad
        let lastRange = min(Level2Geometry.maxRangeMeters, first + Double(gateCount) * spacing)
        let maxHav = pow(sin(min(lastRange + spacing, .pi * earth) / earth / 2), 2)

        let lons = (0..<width).map { Level2Mercator.longitude(x: r.mapX + (Double($0) + 0.5) * stepX) }
        let sinDL = lons.map { sin(($0 - sweep.longitude) * rad) }
        let cosDL = lons.map { cos(($0 - sweep.longitude) * rad) }
        let havDL = cosDL.map { (1 - $0) / 2 }
        let lats = (0..<height).map { Level2Mercator.latitude(y: r.mapY + (Double($0) + 0.5) * stepY) }
        let sinPhi2 = lats.map { sin($0 * rad) }
        let cosPhi2 = lats.map { cos($0 * rad) }
        let havDP = lats.map { (1 - cos($0 * rad - phi1)) / 2 }
        // Mercator is conformal, so a pixel is this many ground metres on both axes at that row.
        let pixelMeters = cosPhi2.map { stepX / TileMath.worldSize * 2 * .pi * earth * $0 }
        let grid = displayGrid(sweep, smooth: r.smooth)
        let smooth = r.smooth
        let palette = r.mapStyle
        let precipCols = precip.map { field in lons.map { field.gridColumn(longitude: $0) } }

        let painted = RadarPixel.paintBands(width: width, height: height) { rows, image in
            let gp = grid.values
            return RadarPixel.withBandScratch(width: width) { wg, wa, classes in
                var any = false
                for py in rows {
                    let row = image + py * width * 4
                    if let precip, let precipCols { precip.classes(latitude: lats[py], cols: precipCols, into: classes) }
                    let cp2 = cosPhi2[py], sp2 = sinPhi2[py], hdp = havDP[py], meters = pixelMeters[py]
                    let footG = meters / spacing
                    for px in 0..<width {
                        let hav = hdp + cosPhi1 * cp2 * havDL[px]
                        if hav > maxHav { continue }
                        let range = 2 * earth * asin(min(1, hav.squareRoot()))
                        var az = atan2(sinDL[px] * cp2, cosPhi1 * sp2 - sinPhi1 * cp2 * cosDL[px]) / rad
                        if az < 0 { az += 360 }
                        // Gate centres and bin centres at integers.
                        let footA = meters / max(range, 1) / binRadians
                        let tg = RadarPixel.taps((range - first) / spacing, foot: footG, smooth: smooth, into: wg)
                        let ta = RadarPixel.taps(az / binDegrees - 0.5, foot: footA, smooth: smooth, into: wa)
                        var total = 0.0, cover = 0.0, sum = 0.0
                        for j in 0..<ta.count where wa[j] > 0 {
                            var b = (ta.first + j) % azimuths
                            if b < 0 { b += azimuths }
                            let base = b * gateCount
                            for i in 0..<tg.count where wg[i] > 0 {
                                let w = wg[i] * wa[j]
                                total += w
                                // Smooth carries the first gate in over the 2 km blind zone at the site,
                                // which would otherwise draw as a dark dot; Raw leaves it as received.
                                let k = smooth ? max(tg.first + i, 0) : tg.first + i
                                guard k >= 0, k < gateCount else { continue }
                                let v = gp[base + k]
                                if !v.isNaN { cover += w; sum += w * Double(v) }
                            }
                        }
                        guard cover > 0, total > 0 else { continue }
                        let edge = smooth ? max(footG, footA) : 1
                        if RadarPixel.write(row + px * 4, cover: cover / total, dbz: sum / cover, edge: edge,
                                            precipClass: classes[px], style: palette) {
                            any = true
                        }
                    }
                }
                return any
            }
        }
        return RadarImage(width: width, height: height, pixels: painted.pixels, mapX: r.mapX, mapY: r.mapY,
                          mapWidth: r.mapWidth, mapHeight: r.mapHeight, hasEcho: painted.hasEcho)
    }

    /// Reflectivity per gate (azimuth-major), NaN for no echo: below threshold, range folded, under
    /// the colour ramp's floor, or an azimuth that was never received.
    ///
    /// `smooth` first evens out gate noise. A gate is 250 m along the beam but 0.5° across it (870 m
    /// at 100 km), and bilinear interpolation stretches that noise into streaks along the beam. So
    /// each echo gate is averaged with its echo neighbours along the radial over about one bin width,
    /// then 1-2-1 across neighbouring radials. Gates without echo stay empty: no echo is grown.
    static func displayGrid(_ sweep: Level2Sweep, smooth: Bool) -> RadarPixel.FloatGrid {
        let azimuths = sweep.azimuthCount, gateCount = sweep.gateCount
        let count = azimuths * gateCount
        let dbzOf: [Float] = (0..<256).map { raw in
            guard raw > 1 else { return .nan }
            let dbz = (Double(raw) - sweep.offset) / sweep.scale
            return dbz >= RadarPalette.echoFloorDBZ ? Float(dbz) : .nan
        }
        let gates = sweep.gates, filled = sweep.filled
        let grid = RadarPixel.FloatGrid(count: count, repeating: .nan)
        RadarPixel.parallel(azimuths) { bins in
            for b in bins where filled[b] != 0 {
                let row = b * gateCount
                for g in 0..<gateCount { grid.values[row + g] = dbzOf[Int(gates[row + g])] }
            }
        }
        guard smooth else { return grid }
        fillBlockedRadials(sweep, grid: grid)

        let spacing = sweep.gateSpacingMeters, first = sweep.firstGateMeters
        let binRadians = 2 * Double.pi / Double(azimuths)
        // Gates either side to average at each range: about one azimuth-bin width in all.
        let half: [Int] = (0..<gateCount).map { g in
            let across = (first + Double(g) * spacing) * binRadians / spacing
            return min(maxRangeHalfWindow, max(0, Int(((across - 1) / 2).rounded())))
        }
        let ranged = RadarPixel.FloatGrid(count: count, repeating: .nan)
        RadarPixel.parallel(azimuths) { bins in
            var sums = [Double](repeating: 0, count: gateCount + 1)
            var hits = [Int](repeating: 0, count: gateCount + 1)
            for b in bins {
                let row = b * gateCount
                for g in 0..<gateCount {
                    let v = grid.values[row + g]
                    sums[g + 1] = sums[g] + (v.isNaN ? 0 : Double(v))
                    hits[g + 1] = hits[g] + (v.isNaN ? 0 : 1)
                }
                for g in 0..<gateCount where !grid.values[row + g].isNaN {
                    let lo = max(0, g - half[g]), hi = min(gateCount, g + half[g] + 1)
                    ranged.values[row + g] = Float((sums[hi] - sums[lo]) / Double(max(1, hits[hi] - hits[lo])))
                }
            }
        }
        RadarPixel.parallel(azimuths) { bins in
            for b in bins {
                let row = b * gateCount
                let before = ((b - 1 + azimuths) % azimuths) * gateCount
                let after = ((b + 1) % azimuths) * gateCount
                for g in 0..<gateCount {
                    let center = ranged.values[row + g]
                    guard !center.isNaN else { continue }
                    var sum = 2 * Double(center), weight = 2.0
                    let l = ranged.values[before + g], r = ranged.values[after + g]
                    if !l.isNaN { sum += Double(l); weight += 1 }
                    if !r.isNaN { sum += Double(r); weight += 1 }
                    grid.values[row + g] = Float(sum / weight)
                }
            }
        }
        return grid
    }
}

extension Level2Renderer {
    /// A run of weak radials is only treated as blockage if one of them is at least this far (dB)
    /// under its neighbourhood. Weather does not do that to one 0.5° radial along 130 km.
    static let blockedCoreDB = 15.0
    /// Radials this far under, next to such a core, belong to the same blocked run.
    static let blockedEdgeDB = 6.0
    /// A radial just outside the run this far under gets the shortfall added back instead.
    static let blockedShoulderDB = 2.0
    /// Widest blocked run that is filled (bins). A wider gap is left as it is.
    static let maxBlockedRun = 8
    /// Radials either side whose median level is the reference.
    static let blockReferenceHalf = 10

    /// Fills narrow partial beam blockage. A tower or ridge near a site can take 20–30 dB out of a few
    /// radials for their whole length (KOKX loses about 305.5°–307.5°, straight over Fairfield County),
    /// which draws as a dark spoke through the rain. Each radial's mean over 20–150 km is compared with
    /// the median of its ±5° neighbourhood. A run of at most 4° that is `blockedEdgeDB` under, with a
    /// core `blockedCoreDB` under, is replaced gate by gate by interpolating across it; the radial just
    /// outside on each side, if it is `blockedShoulderDB` under, gets that shortfall added back first.
    static func fillBlockedRadials(_ sweep: Level2Sweep, grid: RadarPixel.FloatGrid) {
        let azimuths = sweep.azimuthCount, gateCount = sweep.gateCount
        guard azimuths >= 4 * blockReferenceHalf, gateCount > 0 else { return }
        let lo = max(0, Int(((20_000 - sweep.firstGateMeters) / sweep.gateSpacingMeters).rounded()))
        let hi = min(gateCount, Int(((150_000 - sweep.firstGateMeters) / sweep.gateSpacingMeters).rounded()))
        guard hi - lo > 40 else { return }
        // Mean level per radial over every gate with a return, including returns under the colour
        // ramp's floor: a blocked radial still returns, only weaker. Nil if too little returned.
        let level: [Double?] = (0..<azimuths).map { b in
            guard sweep.filled[b] != 0 else { return nil }
            var sum = 0.0, n = 0
            let row = b * gateCount
            for g in lo..<hi where sweep.gates[row + g] > 1 {
                sum += (Double(sweep.gates[row + g]) - sweep.offset) / sweep.scale
                n += 1
            }
            return n * 3 >= hi - lo ? sum / Double(n) : nil
        }
        // How far each radial sits under the median of its neighbourhood (nil: unknown).
        let deficit: [Double?] = (0..<azimuths).map { b in
            guard let own = level[b] else { return nil }
            var around: [Double] = []
            for k in -blockReferenceHalf...blockReferenceHalf where k != 0 {
                if let v = level[(b + k + azimuths) % azimuths] { around.append(v) }
            }
            guard around.count >= blockReferenceHalf else { return nil }
            around.sort()
            return around[around.count / 2] - own
        }
        let weak = deficit.map { ($0 ?? 0) >= blockedEdgeDB }
        guard weak.contains(true), !weak.allSatisfy({ $0 }),
              let start = (0..<azimuths).first(where: { !weak[$0] }) else { return }
        var b = 0
        while b < azimuths {
            let first = (start + b) % azimuths
            guard weak[first] else { b += 1; continue }
            var length = 0
            while length < azimuths, weak[(first + length) % azimuths] { length += 1 }
            b += length
            let run = (0..<length).map { (first + $0) % azimuths }
            let left = (first - 1 + azimuths) % azimuths, right = (first + length) % azimuths
            guard length <= maxBlockedRun, run.contains(where: { (deficit[$0] ?? 0) >= blockedCoreDB }),
                  level[left] != nil, level[right] != nil else { continue }
            for shoulder in [left, right] {
                guard let short = deficit[shoulder], short >= blockedShoulderDB else { continue }
                let row = shoulder * gateCount
                for g in 0..<gateCount where !grid.values[row + g].isNaN {
                    grid.values[row + g] += Float(short)
                }
            }
            for (step, bin) in run.enumerated() {
                let t = Double(step + 1) / Double(length + 1)
                for g in 0..<gateCount {
                    let l = grid.values[left * gateCount + g], r = grid.values[right * gateCount + g]
                    let value: Float
                    switch (l.isNaN, r.isNaN) {
                    case (false, false): value = Float(Double(l) * (1 - t) + Double(r) * t)
                    case (false, true): value = t < 0.5 ? l : .nan
                    case (true, false): value = t > 0.5 ? r : .nan
                    case (true, true): value = .nan
                    }
                    grid.values[bin * gateCount + g] = value
                }
            }
        }
    }
}

/// Paints the MRMS 0.01° composite the same way: each pixel samples the grid over its own footprint,
/// so the national view is not one cell in five hundred and a metro view is not a wall of squares.
public enum MRMSRenderer {
    public static func render(_ field: MRMSField, request r: RadarRenderRequest, precip: PrecipFlagField? = nil) -> RadarImage? {
        let spec = field.spec
        guard r.width > 0, r.height > 0, r.mapWidth > 0, r.mapHeight > 0, spec.width > 0, spec.height > 0,
              spec.delta > 0, field.rowStart.count == spec.height + 1 else { return nil }
        let width = r.width, height = r.height
        let stepX = r.mapWidth / Double(width)
        let stepY = r.mapHeight / Double(height)
        let lons = (0..<width).map { Level2Mercator.longitude(x: r.mapX + (Double($0) + 0.5) * stepX) }
        let cols = lons.map { ($0 - spec.lon0) / spec.delta }
        let lats = (0..<height).map { Level2Mercator.latitude(y: r.mapY + (Double($0) + 0.5) * stepY) }
        let rows = lats.map { (spec.lat0 - $0) / spec.delta }
        let footR = (0..<height).map { py in
            abs(Level2Mercator.latitude(y: r.mapY + Double(py) * stepY) - Level2Mercator.latitude(y: r.mapY + Double(py + 1) * stepY)) / spec.delta
        }
        let footC = stepX / TileMath.worldSize * 360 / spec.delta
        let reachC = min(RadarPixel.maxRadius, max(1, footC)) + 1
        let c0 = max(0, Int(((cols.first ?? 0) - reachC).rounded(.down)))
        let c1 = min(spec.width - 1, Int(((cols.last ?? 0) + reachC).rounded(.up)))
        let smooth = r.smooth
        let palette = r.mapStyle
        let none = Int16.min
        let floorTenths = Int16(RadarPalette.echoFloorDBZ * 10)
        guard c0 <= c1 else {
            return RadarImage(width: width, height: height, pixels: [UInt8](repeating: 0, count: width * height * 4),
                              mapX: r.mapX, mapY: r.mapY, mapWidth: r.mapWidth, mapHeight: r.mapHeight, hasEcho: false)
        }
        let windowW = c1 - c0 + 1
        let precipCols = precip.map { field in lons.map { field.gridColumn(longitude: $0) } }

        let painted = RadarPixel.paintBands(width: width, height: height) { band, image in
            guard let top = band.first, let bottom = band.last else { return false }
            // Just the grid rows this band can touch, decoded densely so sampling is indexing.
            let r0 = max(0, Int((rows[top] - min(RadarPixel.maxRadius, max(1, footR[top])) - 1).rounded(.down)))
            let r1 = min(spec.height - 1, Int((rows[bottom] + min(RadarPixel.maxRadius, max(1, footR[bottom])) + 1).rounded(.up)))
            guard r0 <= r1 else { return false }
            let windowH = r1 - r0 + 1
            var cells = [Int16](repeating: none, count: windowW * windowH)
            var anyCell = false
            for row in r0...r1 {
                let base = (row - r0) * windowW
                for run in Int(field.rowStart[row])..<Int(field.rowStart[row + 1]) {
                    let tenths = field.runTenths[run]
                    guard tenths >= floorTenths else { continue }
                    let s = max(Int(field.runStart[run]), c0), e = min(Int(field.runEnd[run]), c1 + 1)
                    if s < e {
                        anyCell = true
                        for c in s..<e { cells[base + c - c0] = tenths }
                    }
                }
            }
            guard anyCell else { return false }
            return cells.withUnsafeBufferPointer { wp in
                RadarPixel.withBandScratch(width: width) { wr, wc, classes in
                    var any = false
                    for py in band {
                        let row = image + py * width * 4
                        if let precip, let precipCols { precip.classes(latitude: lats[py], cols: precipCols, into: classes) }
                        let tr = RadarPixel.taps(rows[py], foot: footR[py], smooth: smooth, into: wr)
                        let edge = smooth ? max(footR[py], footC) : 1
                        for px in 0..<width {
                            let tc = RadarPixel.taps(cols[px], foot: footC, smooth: smooth, into: wc)
                            var total = 0.0, cover = 0.0, sum = 0.0
                            for i in 0..<tr.count where wr[i] > 0 {
                                let wrow = tr.first + i - r0
                                for j in 0..<tc.count where wc[j] > 0 {
                                    let w = wr[i] * wc[j]
                                    total += w
                                    let wcol = tc.first + j - c0
                                    guard wrow >= 0, wrow < windowH, wcol >= 0, wcol < windowW else { continue }
                                    let t = wp[wrow * windowW + wcol]
                                    if t != none { cover += w; sum += w * Double(t) / 10 }
                                }
                            }
                            guard cover > 0, total > 0 else { continue }
                            if RadarPixel.write(row + px * 4, cover: cover / total, dbz: sum / cover, edge: edge,
                                                precipClass: classes[px], style: palette) {
                                any = true
                            }
                        }
                    }
                    return any
                }
            }
        }
        return RadarImage(width: width, height: height, pixels: painted.pixels, mapX: r.mapX, mapY: r.mapY,
                          mapWidth: r.mapWidth, mapHeight: r.mapHeight, hasEcho: painted.hasEcho)
    }
}
