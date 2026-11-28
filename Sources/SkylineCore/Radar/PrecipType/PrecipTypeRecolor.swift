import Foundation
#if canImport(os)
import os
#endif

/// Which reflectivity palette a pixel was coloured with. The LUT is N0Q, then the N0B-only colours.
public enum PrecipTypePalette: Sendable {
    case n0q, n0b
}

public struct PrecipRecolorStats: Sendable, Equatable {
    public var lutMisses: Int
    public init(lutMisses: Int) { self.lutMisses = lutMisses }
}

/// Snow and hail ramps. The 25 colours are the committed table (2.5 dBZ bins), not interpolated at runtime.
public enum PrecipTypeRecolor {
    public static let snowTable: [(UInt8, UInt8, UInt8)] = [
        (200, 220, 255), (188, 214, 255), (175, 208, 255), (163, 201, 255), (150, 195, 255),
        (135, 185, 255), (120, 175, 255), (105, 165, 255), (90, 155, 255), (79, 144, 251),
        (68, 133, 248), (56, 121, 244), (45, 110, 240), (40, 100, 233), (35, 90, 225),
        (30, 80, 218), (25, 70, 210), (24, 63, 198), (23, 55, 185), (21, 48, 173),
        (20, 40, 160), (30, 35, 158), (40, 30, 155), (50, 25, 153), (60, 20, 150),
    ]
    public static let hailTable: [(UInt8, UInt8, UInt8)] = [
        (255, 170, 220), (255, 170, 220), (255, 170, 220), (255, 170, 220), (255, 170, 220),
        (255, 170, 220), (255, 170, 220), (255, 170, 220), (255, 170, 220), (253, 157, 214),
        (252, 143, 208), (250, 130, 203), (248, 117, 197), (247, 103, 191), (245, 90, 185),
        (240, 78, 178), (235, 67, 170), (230, 55, 163), (225, 43, 155), (220, 32, 148),
        (215, 20, 140), (215, 20, 140), (215, 20, 140), (215, 20, 140), (215, 20, 140),
    ]

    /// `floor(dbz / 2.5)` clamped to 0...24. `halfSteps` is `dbz * 2`, so the divide is exact.
    static func bin(halfSteps: Int) -> Int {
        guard halfSteps > 0 else { return 0 }
        return min(24, halfSteps / 5)
    }

    /// dBZ in half-steps for a straight RGB, or nil when the colour is not in the merged palette.
    static func halfSteps(r: UInt8, g: UInt8, b: UInt8) -> Int? {
        lut[pack(r, g, b)]
    }

    /// Replaces RGB of alpha > 0 snow (2) and hail (3) pixels. Alpha is left alone. A LUT miss stays as it was.
    public static func apply(rgba: inout [UInt8], types: [UInt8], palette: PrecipTypePalette) -> PrecipRecolorStats {
        _ = palette // one merged LUT; the argument records which tile the pixels came from
        let pixels = min(types.count, rgba.count / 4)
        var misses = 0
        for i in 0..<pixels {
            let cls = types[i]
            guard cls == 2 || cls == 3 else { continue }
            let p = i * 4
            guard rgba[p + 3] > 0 else { continue }
            guard let half = lut[pack(rgba[p], rgba[p + 1], rgba[p + 2])] else {
                misses += 1
                continue
            }
            let colour = (cls == 2 ? snowTable : hailTable)[bin(halfSteps: half)]
            rgba[p] = colour.0
            rgba[p + 1] = colour.1
            rgba[p + 2] = colour.2
        }
        if misses > 0 { PrecipLUTMissLog.shared.note(misses) }
        return PrecipRecolorStats(lutMisses: misses)
    }

    private static func pack(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> UInt32 {
        UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }

    /// N0Q first (lowest index wins), then N0B colours that N0Q does not already contain.
    /// Value is dBZ in half-steps: N0Q `index - 62`, N0B `index - 65`.
    private static let lut: [UInt32: Int] = {
        var map: [UInt32: Int] = [:]
        map.reserveCapacity(260)
        for i in 0..<PrecipTypePalettes.n0q.count {
            let c = PrecipTypePalettes.n0q[i]
            let key = pack(c.0, c.1, c.2)
            if map[key] == nil { map[key] = i - 62 }
        }
        for i in 0..<PrecipTypePalettes.n0b.count {
            let c = PrecipTypePalettes.n0b[i]
            let key = pack(c.0, c.1, c.2)
            if map[key] == nil { map[key] = i - 65 }
        }
        return map
    }()
}

/// One line per session when a tile has colours the palette LUT does not know. No per-tile spam.
final class PrecipLUTMissLog: @unchecked Sendable {
    static let shared = PrecipLUTMissLog()
    private let lock = NSLock()
    private var logged = false

    func note(_ misses: Int) {
        guard misses > 0 else { return }
        lock.lock()
        let first = !logged
        logged = true
        lock.unlock()
        guard first else { return }
        #if canImport(os)
        Logger(subsystem: "com.briangage.Skyline", category: "precip")
            .error("precip-type LUT misses=\(misses, privacy: .public) (once per session)")
        #else
        print("Skyline precip-type LUT misses=\(misses) (once per session)")
        #endif
    }
}
