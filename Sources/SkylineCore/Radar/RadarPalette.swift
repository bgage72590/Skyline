import Foundation

/// Reflectivity colours. Level II, the MRMS composite, the NEXRAD legend and the IEM placeholder
/// tiles all paint from one ramp for the map style in use, so a loop never changes colour scheme
/// when a frame's source changes.
///
/// `rain` / `snow` are for the dark basemap. The NWS N0B table they replace was made for a light map:
/// on the dark map its moderate rain went darker as it got heavier (dark green at 35 dBZ, maroon at
/// 60 dBZ), and every bin down to −31.5 dBZ was painted as grey fog. A heavier echo is never less
/// visible than a lighter one, colours blend continuously between stops, and light echoes fade in
/// through alpha instead of greys.
///
/// `lightRain` / `lightSnow` are the same scale for a light basemap. The dark ramp's light rain is a
/// translucent teal and its snow runs to white, both of which disappear on a white or pale-blue map.
/// The light ramps stay saturated and mostly opaque there, and the legend uses those same stops.
public enum RadarPalette {
    /// One colour stop. RGB is straight (not premultiplied); `alpha` is 0…1.
    public struct Stop: Sendable, Equatable {
        public var dbz: Double
        public var red: UInt8
        public var green: UInt8
        public var blue: UInt8
        public var alpha: Double

        public init(_ dbz: Double, _ red: UInt8, _ green: UInt8, _ blue: UInt8, _ alpha: Double = 1) {
            self.dbz = dbz
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }
    }

    /// Rain (and untyped echo). Transparent at 5 dBZ, so clear-air return and clutter stay off the map.
    public static let rain: [Stop] = [
        Stop(5, 130, 240, 160, 0),
        Stop(10, 130, 240, 160, 0.42),
        Stop(15, 118, 242, 132, 0.68),
        Stop(20, 100, 240, 100, 0.84),
        Stop(25, 80, 234, 66, 0.94),
        Stop(30, 118, 236, 48, 0.98),
        Stop(35, 186, 232, 40),
        Stop(38, 248, 228, 40),
        Stop(42, 255, 196, 32),
        Stop(46, 255, 138, 32),
        Stop(50, 244, 64, 42),
        Stop(55, 210, 24, 64),
        Stop(60, 224, 52, 172),
        Stop(65, 176, 92, 240),
        Stop(70, 228, 200, 255),
        Stop(75, 255, 255, 255),
    ]

    /// Snow returns less power than rain at the same rate, so the ramp starts lower and is opaque by
    /// 25 dBZ. Heavy snow turns white rather than dark blue, which the dark map would swallow.
    public static let snow: [Stop] = [
        Stop(0, 180, 210, 255, 0),
        Stop(5, 170, 205, 255, 0.45),
        Stop(10, 145, 190, 255, 0.65),
        Stop(15, 115, 172, 255, 0.80),
        Stop(20, 88, 150, 255, 0.90),
        Stop(25, 70, 128, 252),
        Stop(30, 120, 150, 255),
        Stop(35, 200, 215, 255),
        Stop(45, 255, 255, 255),
    ]

    /// Rain on a light basemap. Same stops as `rain`, with the pale translucent end replaced by a
    /// darker, mostly opaque teal-green so light rain stays visible on white land and pale water.
    /// Heavier colours stay saturated rather than fading to white.
    public static let lightRain: [Stop] = [
        Stop(5, 0, 118, 102, 0),
        Stop(10, 0, 118, 102, 0.92),
        Stop(15, 0, 122, 64, 0.98),
        Stop(20, 16, 132, 48),
        Stop(25, 28, 128, 36),
        Stop(30, 90, 120, 20),
        Stop(35, 140, 110, 16),
        Stop(38, 160, 90, 12),
        Stop(42, 176, 64, 16),
        Stop(46, 200, 48, 36),
        Stop(50, 200, 40, 50),
        Stop(55, 190, 36, 90),
        Stop(60, 200, 40, 140),
        Stop(65, 180, 40, 160),
        Stop(70, 160, 50, 180),
        Stop(75, 170, 55, 185),
    ]

    /// Snow on a light basemap. The dark ramp's light blue and white disappear there, so heavier snow
    /// runs from blue through indigo to purple instead: each step stays readable on white, pale land
    /// and pale water, and none is dark enough to disappear on the dark legend chip.
    public static let lightSnow: [Stop] = [
        Stop(0, 34, 104, 194, 0),
        Stop(5, 34, 104, 194, 0.95),
        Stop(10, 34, 100, 199, 0.98),
        Stop(15, 38, 92, 206),
        Stop(20, 52, 82, 210),
        Stop(25, 72, 68, 208),
        Stop(30, 96, 56, 200),
        Stop(35, 118, 44, 188),
        Stop(45, 142, 28, 160),
    ]

    public static func rainStops(for style: RadarMapStyle) -> [Stop] {
        style == .light ? lightRain : rain
    }

    public static func snowStops(for style: RadarMapStyle) -> [Stop] {
        style == .light ? lightSnow : snow
    }

    /// Hail keeps the committed pink ramp (`PrecipTypeRecolor.hailTable`, 2.5 dBZ bins), opaque.
    public static let hail: [Stop] = PrecipTypeRecolor.hailTable.enumerated().map { i, c in
        Stop(Double(i) * 2.5, c.0, c.1, c.2, 1)
    }

    /// Echo below this is treated as no echo by the renderers (both ramps are transparent there).
    public static let echoFloorDBZ = 0.0

    /// Straight RGBA for a reflectivity. `precipClass` is the MRMS PrecipFlag class: 2 snow, 3 hail,
    /// anything else rain.
    public static func color(dbz: Double, precipClass: UInt8 = 0,
                             style: RadarMapStyle = .dark) -> (UInt8, UInt8, UInt8, UInt8) {
        let p = premultiplied(dbz: dbz, precipClass: precipClass, style: style)
        let a = Int(p >> 24)
        guard a > 0 else { return (0, 0, 0, 0) }
        func un(_ v: UInt32) -> UInt8 { UInt8(min(255, (Int(v & 0xFF) * 255 + a / 2) / a)) }
        return (un(p), un(p >> 8), un(p >> 16), UInt8(a))
    }

    /// Premultiplied RGBA packed little-endian (R in the low byte), for writing straight into a
    /// premultiplied-last bitmap. Looked up in 0.1 dBZ steps.
    @inline(__always)
    public static func premultiplied(dbz: Double, precipClass: UInt8 = 0, style: RadarMapStyle = .dark) -> UInt32 {
        guard dbz.isFinite else { return 0 }
        // Clamped before it is an Int: a damaged file can hold a value too big for one, and that traps.
        let step = ((dbz - lutMinDBZ) * lutStepsPerDBZ).rounded()
        let clamped = Int(min(max(step, 0), Double(lutCount - 1)))
        switch (style, precipClass) {
        case (.light, 2): return lightSnowLUT[clamped]
        case (.light, 3): return hailLUT[clamped]
        case (.light, _): return lightRainLUT[clamped]
        case (_, 2): return snowLUT[clamped]
        case (_, 3): return hailLUT[clamped]
        default: return rainLUT[clamped]
        }
    }

    /// Straight colour of a ramp at `dbz`, interpolated between stops (linear in sRGB, which is close
    /// enough with stops this near each other). Below the first stop it is transparent; above the
    /// last it holds the last colour.
    public static func interpolate(_ stops: [Stop], dbz: Double) -> (r: Double, g: Double, b: Double, a: Double) {
        guard let first = stops.first, let last = stops.last, dbz.isFinite else { return (0, 0, 0, 0) }
        if dbz <= first.dbz { return (Double(first.red), Double(first.green), Double(first.blue), 0) }
        if dbz >= last.dbz { return (Double(last.red), Double(last.green), Double(last.blue), last.alpha) }
        for i in 1..<stops.count where dbz <= stops[i].dbz {
            let a = stops[i - 1], b = stops[i]
            let t = (dbz - a.dbz) / max(b.dbz - a.dbz, 1e-9)
            func mix(_ x: UInt8, _ y: UInt8) -> Double { Double(x) + (Double(y) - Double(x)) * t }
            return (mix(a.red, b.red), mix(a.green, b.green), mix(a.blue, b.blue), a.alpha + (b.alpha - a.alpha) * t)
        }
        return (Double(last.red), Double(last.green), Double(last.blue), last.alpha)
    }

    // MARK: Lookup tables

    static let lutMinDBZ = -10.0
    static let lutMaxDBZ = 90.0
    static let lutStepsPerDBZ = 10.0
    static let lutCount = Int(((lutMaxDBZ - lutMinDBZ) * lutStepsPerDBZ).rounded()) + 1

    static let rainLUT = table(rain)
    static let snowLUT = table(snow)
    static let lightRainLUT = table(lightRain)
    static let lightSnowLUT = table(lightSnow)
    static let hailLUT = table(hail)

    private static func table(_ stops: [Stop]) -> [UInt32] {
        (0..<lutCount).map { i in
            let dbz = lutMinDBZ + Double(i) / lutStepsPerDBZ
            let c = interpolate(stops, dbz: dbz)
            let a = (c.a * 255).rounded()
            guard a >= 1 else { return 0 }
            func pre(_ v: Double) -> UInt32 { UInt32(min(255, max(0, (v * a / 255).rounded()))) }
            return pre(c.r) | pre(c.g) << 8 | pre(c.b) << 16 | UInt32(a) << 24
        }
    }

    // MARK: Legend

    /// Ticks under the NEXRAD legend bar, and the range the bar spans.
    public static let legendRange: ClosedRange<Double> = 5...75
    public static let legendTicks: [Int] = [10, 20, 30, 40, 50, 60, 70]

    /// Evenly spaced opaque colours for a gradient bar (the map's alpha ramp is left out so light
    /// echoes stay readable on the legend chip).
    /// `stops` defaults to the rain ramp for `style`, so the legend and the paint stay on the same ramp.
    public static func legendColors(_ stops: [Stop]? = nil, count: Int = 29,
                                    range: ClosedRange<Double> = legendRange,
                                    style: RadarMapStyle = .dark) -> [(UInt8, UInt8, UInt8)] {
        let ramp = stops ?? rainStops(for: style)
        guard count > 1 else { return [] }
        return (0..<count).map { i in
            let dbz = range.lowerBound + (range.upperBound - range.lowerBound) * Double(i) / Double(count - 1)
            let c = interpolate(ramp, dbz: max(dbz, (ramp.first?.dbz ?? 0) + 0.01))
            return (UInt8(c.r.rounded()), UInt8(c.g.rounded()), UInt8(c.b.rounded()))
        }
    }

    // MARK: Placeholder tiles

    /// Repaints an IEM N0Q/N0B tile (8-bit RGBA) from its palette colours into this ramp, so the
    /// placeholder shown before a Level II sweep or MRMS field, or for a frame that never gets one,
    /// matches them. Pixels whose colour is not an IEM reflectivity colour (snow and hail recolours)
    /// keep theirs. `premultiplied` buffers are repainted where alpha is 255, the only place their
    /// palette colour is exact (a QC-mask edge keeps its colour). Returns the pixels repainted.
    @discardableResult
    public static func repaintIEM(rgba: inout [UInt8], premultiplied: Bool = false,
                                 style: RadarMapStyle = .dark) -> Int {
        var changed = 0
        var i = 0
        while i + 3 < rgba.count {
            let pixel = i
            defer { i += 4 }
            let alpha = Int(rgba[pixel + 3])
            guard alpha > 0, !premultiplied || alpha == 255 else { continue }
            let red = rgba[pixel], green = rgba[pixel + 1], blue = rgba[pixel + 2]
            // Light-map snow cannot keep the pale blue recolour: that is the colour that vanishes on
            // a light basemap. Hail stays on the committed pink ramp.
            if style == .light, let bin = snowTableIndex[pack(red, green, blue)] {
                let c = color(dbz: Double(bin) * 2.5, precipClass: 2, style: .light)
                store(&rgba, at: pixel, color: c, cover: alpha, premultiplied: premultiplied)
                changed += 1
                continue
            }
            guard let half = PrecipTypeRecolor.halfSteps(r: red, g: green, b: blue) else { continue }
            let c = color(dbz: Double(half) / 2, style: style)
            // The tile's alpha is the N0B light-echo ramp times its edge coverage and QC mask. Keep
            // the coverage, and let this ramp's alpha replace the N0B one.
            let interior = max(1, Int(RidgeRaster.echoAlpha(level: half + 65, cover: 1)))
            let cover = min(255, alpha * 255 / interior)
            store(&rgba, at: pixel, color: c, cover: cover, premultiplied: premultiplied)
            changed += 1
        }
        return changed
    }

    /// Snow-table RGB → 2.5 dBZ bin. Only consulted for the light map, where those pale blues are
    /// repainted onto `lightSnow`.
    private static let snowTableIndex: [UInt32: Int] = {
        var map: [UInt32: Int] = [:]
        map.reserveCapacity(PrecipTypeRecolor.snowTable.count)
        for (bin, c) in PrecipTypeRecolor.snowTable.enumerated() where map[pack(c.0, c.1, c.2)] == nil {
            map[pack(c.0, c.1, c.2)] = bin
        }
        return map
    }()

    private static func pack(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> UInt32 {
        UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }

    private static func store(_ rgba: inout [UInt8], at i: Int, color c: (UInt8, UInt8, UInt8, UInt8),
                              cover: Int, premultiplied: Bool) {
        let a = (min(255, max(0, cover)) * Int(c.3) + 127) / 255
        if premultiplied {
            rgba[i] = UInt8((Int(c.0) * a + 127) / 255)
            rgba[i + 1] = UInt8((Int(c.1) * a + 127) / 255)
            rgba[i + 2] = UInt8((Int(c.2) * a + 127) / 255)
        } else {
            rgba[i] = c.0
            rgba[i + 1] = c.1
            rgba[i + 2] = c.2
        }
        rgba[i + 3] = UInt8(a)
    }
}
