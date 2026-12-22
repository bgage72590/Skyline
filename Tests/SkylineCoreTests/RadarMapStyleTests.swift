import Foundation
import Testing
@testable import SkylineCore

/// Basemap choice and the light-map reflectivity ramp. The dark ramp is unchanged.
struct RadarMapStyleTests {
    @Test func preferenceDefaultsToTheBrighterDarkMapAndDoesNotWrite() {
        let name = "skyline.radarMapStyle.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }
        #expect(RadarMapStyle.key == "radarMapStyle.v1")
        #expect(RadarMapStyle.defaultStyle == .dark)
        #expect(RadarMapStyle.stored(in: suite) == .dark)
        #expect(suite.object(forKey: RadarMapStyle.key) == nil)
    }

    @Test func preferenceRoundTripAndUnknownValues() {
        let name = "skyline.radarMapStyle.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }
        suite.set(RadarMapStyle.light.rawValue, forKey: RadarMapStyle.key)
        #expect(RadarMapStyle.stored(in: suite) == .light)
        suite.set(RadarMapStyle.dark.rawValue, forKey: RadarMapStyle.key)
        #expect(RadarMapStyle.stored(in: suite) == .dark)
        suite.set("nope", forKey: RadarMapStyle.key)
        #expect(RadarMapStyle.stored(in: suite) == .dark)
        suite.set("", forKey: RadarMapStyle.key)
        #expect(RadarMapStyle.stored(in: suite) == .dark)
    }

    @Test func lightLegendMatchesWhatIsPainted() {
        let colors = RadarPalette.legendColors(style: .light)
        #expect(colors.count == 29)
        let range = RadarPalette.legendRange
        for dbz in [10.0, 25, 40, 55, 70] {
            let i = Int(((dbz - range.lowerBound) / (range.upperBound - range.lowerBound) * 28).rounded())
            let painted = RadarPalette.color(dbz: dbz, style: .light)
            #expect(abs(Int(colors[i].0) - Int(painted.0)) <= 1)
            #expect(abs(Int(colors[i].1) - Int(painted.1)) <= 1)
            #expect(abs(Int(colors[i].2) - Int(painted.2)) <= 1)
            let ramp = RadarPalette.interpolate(RadarPalette.lightRain, dbz: dbz)
            #expect(abs(Int(colors[i].0) - Int(ramp.r.rounded())) <= 1)
            #expect(abs(Int(colors[i].1) - Int(ramp.g.rounded())) <= 1)
            #expect(abs(Int(colors[i].2) - Int(ramp.b.rounded())) <= 1)
        }
        let snow = RadarPalette.legendColors(RadarPalette.snowStops(for: .light), count: 5, range: 5...35)
        #expect(snow.count == 5)
        let snowRange: ClosedRange<Double> = 5...35
        for i in snow.indices {
            let dbz = snowRange.lowerBound + (snowRange.upperBound - snowRange.lowerBound) * Double(i) / 4
            let painted = RadarPalette.color(dbz: dbz, precipClass: 2, style: .light)
            #expect(abs(Int(snow[i].0) - Int(painted.0)) <= 1, "snow legend \(i) red")
            #expect(abs(Int(snow[i].1) - Int(painted.1)) <= 1, "snow legend \(i) green")
            #expect(abs(Int(snow[i].2) - Int(painted.2)) <= 1, "snow legend \(i) blue")
        }
    }

    /// Light rain and snow stay readable on a light basemap (white, pale land, pale water).
    @Test func lightRainAndSnowStayReadableOnALightBackground() {
        let white = (255.0, 255.0, 255.0)
        let land = (242.0, 240.0, 235.0)
        let water = (174.0, 211.0, 230.0)
        for dbz in [10.0, 15, 20, 25, 35] {
            let color = RadarPalette.color(dbz: dbz, style: .light)
            #expect(color.3 > 0)
            for background in [white, land, water] {
                let ratio = Self.contrast(Self.composite(color, over: background), background)
                #expect(ratio >= 3, "rain \(dbz) dBZ contrast \(ratio)")
            }
        }
        for dbz in [5.0, 10, 15, 20, 35, 45] {
            let color = RadarPalette.color(dbz: dbz, precipClass: 2, style: .light)
            #expect(color.3 > 0)
            for background in [white, land, water] {
                let ratio = Self.contrast(Self.composite(color, over: background), background)
                #expect(ratio >= 3, "snow \(dbz) dBZ contrast \(ratio)")
            }
        }
        let light = RadarPalette.color(dbz: 10, style: .light)
        let dark = RadarPalette.color(dbz: 10)
        #expect(light.0 != dark.0 || light.1 != dark.1 || light.2 != dark.2)
    }

    /// The brighter dark map's land is teal-green (sampled from the app on macOS 27), close to the old
    /// light-rain green. Build 225 measured 2.17:1 for light rain over inland Florida.
    @Test func lightRainStandsOutOnTheDarkMapsGreenLand() {
        let forest = (16.0, 111.0, 103.0)
        let opacity = 0.8 // the app's default radar opacity
        var last = 0.0
        for dbz in stride(from: 10.0, through: 35, by: 1) {
            let c = RadarPalette.color(dbz: dbz)
            let a = Double(c.3) / 255 * opacity
            let painted = (Double(c.0) * a + forest.0 * (1 - a), Double(c.1) * a + forest.1 * (1 - a),
                           Double(c.2) * a + forest.2 * (1 - a))
            let ratio = Self.contrast(painted, forest)
            if dbz >= 15 { #expect(ratio >= 2.2, "rain \(dbz) dBZ contrast \(ratio)") }
            #expect(ratio > last - 0.01, "rain \(dbz) dBZ is fainter than lighter rain")
            last = ratio
        }
    }

    /// A flurry and a heavy band must not be the same blue: each 5 dBZ of snow looks different, and
    /// heavier snow is never lighter.
    @Test func heavierSnowLooksHeavierOnTheLightMap() {
        func color(_ dbz: Double) -> (Double, Double, Double) {
            let c = RadarPalette.color(dbz: dbz, precipClass: 2, style: .light)
            return (Double(c.0), Double(c.1), Double(c.2))
        }
        func distance(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
            let red = a.0 - b.0, green = a.1 - b.1, blue = a.2 - b.2
            return (red * red + green * green + blue * blue).squareRoot()
        }
        for dbz in stride(from: 10.0, through: 35, by: 5) {
            #expect(distance(color(dbz - 5), color(dbz)) >= 5, "\(dbz - 5) and \(dbz) dBZ look the same")
            #expect(Self.luminance(color(dbz)) <= Self.luminance(color(dbz - 5)) + 0.001, "\(dbz) dBZ is lighter")
        }
        #expect(distance(color(5), color(35)) >= 80)
    }

    @Test func lightRampKeepsClearAirOffAndNeverFadesAsEchoGrows() {
        #expect(RadarPalette.color(dbz: 4.9, style: .light).3 == 0)
        var last = 0
        for tenth in stride(from: 50, through: 800, by: 5) {
            let alpha = Int(RadarPalette.color(dbz: Double(tenth) / 10, style: .light).3)
            #expect(alpha >= last)
            last = alpha
        }
        var lastSnow = 0
        for tenth in stride(from: 0, through: 450, by: 5) {
            let alpha = Int(RadarPalette.color(dbz: Double(tenth) / 10, precipClass: 2, style: .light).3)
            #expect(alpha >= lastSnow)
            lastSnow = alpha
        }
    }

    @Test func aPictureForOneBasemapDoesNotCoverTheOther() {
        let dark = RadarRenderRequest(mapX: 0, mapY: 0, mapWidth: 1000, mapHeight: 800,
                                      width: 200, height: 160, smooth: true)
        let light = RadarRenderRequest(mapX: 0, mapY: 0, mapWidth: 1000, mapHeight: 800,
                                       width: 200, height: 160, smooth: true, mapStyle: .light)
        #expect(dark.mapStyle == .dark)
        #expect(dark.covers(dark))
        #expect(light.covers(light))
        #expect(!dark.covers(light))
        #expect(!light.covers(dark))
    }

    @Test func lightPlaceholderSnowTakesTheLightRamp() {
        let snow = PrecipTypeRecolor.snowTable[8]
        var px: [UInt8] = [snow.0, snow.1, snow.2, 255]
        #expect(RadarPalette.repaintIEM(rgba: &px, style: .light) == 1)
        let want = RadarPalette.color(dbz: 20, precipClass: 2, style: .light)
        #expect(Array(px[0..<4]) == [want.0, want.1, want.2, want.3])
        let ratio = Self.contrast(Self.composite(want, over: (255, 255, 255)), (255, 255, 255))
        #expect(ratio >= 3)

        let hail = PrecipTypeRecolor.hailTable[8]
        var hailPixels: [UInt8] = [hail.0, hail.1, hail.2, 255]
        #expect(RadarPalette.repaintIEM(rgba: &hailPixels, style: .light) == 0)
        #expect(Array(hailPixels[0..<4]) == [hail.0, hail.1, hail.2, 255])
    }

    private static func composite(_ color: (UInt8, UInt8, UInt8, UInt8),
                                  over background: (Double, Double, Double)) -> (Double, Double, Double) {
        let alpha = Double(color.3) / 255
        func mix(_ channel: UInt8, _ base: Double) -> Double { Double(channel) * alpha + base * (1 - alpha) }
        return (mix(color.0, background.0), mix(color.1, background.1), mix(color.2, background.2))
    }

    /// WCAG relative-luminance contrast, sRGB.
    private static func contrast(_ foreground: (Double, Double, Double),
                                 _ background: (Double, Double, Double)) -> Double {
        let a = luminance(foreground)
        let b = luminance(background)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func luminance(_ color: (Double, Double, Double)) -> Double {
        func linear(_ channel: Double) -> Double {
            let s = channel / 255
            if s <= 0.04045 { return s / 12.92 }
            return pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.0) + 0.7152 * linear(color.1) + 0.0722 * linear(color.2)
    }
}
