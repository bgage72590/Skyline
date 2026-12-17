import Foundation
import Testing
@testable import SkylineCore

/// The colour ramp and the renderer the map paints Level II sweeps and the MRMS composite with.
struct RadarRenderTests {
    private static let siteLat = 40.865528
    private static let siteLon = -72.863914

    // MARK: Palette

    @Test func heavierEchoIsNeverFainter() {
        var lastAlpha = 0
        for tenth in stride(from: 50, through: 800, by: 5) {
            let alpha = Int(RadarPalette.color(dbz: Double(tenth) / 10).3)
            #expect(alpha >= lastAlpha, "alpha drops at \(Double(tenth) / 10) dBZ")
            lastAlpha = alpha
        }
        #expect(RadarPalette.color(dbz: 35).3 == 255)
    }

    /// The N0B table went to near-black green at 35 dBZ and maroon at 60 dBZ, which the dark map swallowed.
    @Test func noDarkColoursOnTheDarkMap() {
        for tenth in stride(from: 100, through: 800, by: 5) {
            let c = RadarPalette.color(dbz: Double(tenth) / 10)
            #expect(max(c.0, c.1, c.2) >= 170, "\(Double(tenth) / 10) dBZ is too dark: \(c)")
            let snow = RadarPalette.color(dbz: Double(tenth) / 10, precipClass: 2)
            #expect(max(snow.0, snow.1, snow.2) >= 170, "snow at \(Double(tenth) / 10) dBZ is too dark: \(snow)")
        }
    }

    @Test func clearAirStaysOffTheMap() {
        #expect(RadarPalette.color(dbz: 4.9).3 == 0)
        #expect(RadarPalette.color(dbz: -20).3 == 0)
        #expect(RadarPalette.color(dbz: 12).3 > 0)
        // Light snow is weak echo, so the snow ramp starts lower.
        #expect(RadarPalette.color(dbz: 4, precipClass: 2).3 > 0)
        #expect(RadarPalette.premultiplied(dbz: .nan) == 0)
        #expect(RadarPalette.premultiplied(dbz: .infinity) == 0)
    }

    @Test func premultipliedMatchesStraight() {
        for dbz in stride(from: 5.0, through: 85, by: 0.7) {
            for cls: UInt8 in [0, 2, 3] {
                let p = RadarPalette.premultiplied(dbz: dbz, precipClass: cls)
                let s = RadarPalette.color(dbz: dbz, precipClass: cls)
                let a = Int(p >> 24)
                #expect(a == Int(s.3))
                #expect(abs(Int(p & 0xFF) - Int(s.0) * a / 255) <= 1)
                #expect(abs(Int((p >> 8) & 0xFF) - Int(s.1) * a / 255) <= 1)
                #expect(abs(Int((p >> 16) & 0xFF) - Int(s.2) * a / 255) <= 1)
            }
        }
    }

    @Test func legendMatchesWhatIsPainted() {
        let colors = RadarPalette.legendColors()
        #expect(colors.count == 29)
        let range = RadarPalette.legendRange
        for dbz in [10.0, 25, 40, 55, 70] {
            let i = Int(((dbz - range.lowerBound) / (range.upperBound - range.lowerBound) * 28).rounded())
            let painted = RadarPalette.interpolate(RadarPalette.rain, dbz: dbz)
            #expect(abs(Int(colors[i].0) - Int(painted.r.rounded())) <= 1)
            #expect(abs(Int(colors[i].1) - Int(painted.g.rounded())) <= 1)
            #expect(abs(Int(colors[i].2) - Int(painted.b.rounded())) <= 1)
        }
        #expect(RadarPrecipTag.legendSnow.count == 5)
    }

    @Test func placeholderTilesTakeTheMapColours() {
        let level = 1 + Int((30.0 + 32) * 2) // N0B index for 30 dBZ
        let n0b = PrecipTypePalettes.n0b[level]
        let snow = PrecipTypeRecolor.snowTable[8]
        var px: [UInt8] = [n0b.0, n0b.1, n0b.2, 255, snow.0, snow.1, snow.2, 255, 0, 0, 0, 0]
        #expect(RadarPalette.repaintIEM(rgba: &px) == 1)
        let want = RadarPalette.color(dbz: 30)
        #expect(Array(px[0..<4]) == [want.0, want.1, want.2, want.3])
        #expect(Array(px[4..<8]) == [snow.0, snow.1, snow.2, 255], "a snow recolour keeps its colour")
        #expect(Array(px[8..<12]) == [0, 0, 0, 0])

        // Under the ramp's floor the placeholder clears, like the painted picture.
        let weak = PrecipTypePalettes.n0b[1 + Int((-10.0 + 32) * 2)]
        var faint: [UInt8] = [weak.0, weak.1, weak.2, 200]
        RadarPalette.repaintIEM(rgba: &faint)
        #expect(faint[3] == 0)

        // Premultiplied: only opaque pixels hold an exact palette colour, so only those change.
        var pre: [UInt8] = [n0b.0, n0b.1, n0b.2, 255, n0b.0 / 2, n0b.1 / 2, n0b.2 / 2, 128]
        #expect(RadarPalette.repaintIEM(rgba: &pre, premultiplied: true) == 1)
        #expect(pre[3] == want.3 && Int(pre[1]) == (Int(want.1) * Int(want.3) + 127) / 255)
        #expect(pre[7] == 128)
    }

    // MARK: Request

    @Test func requestPadsAndCapsThePicture() throws {
        let r = try #require(RadarRenderRequest.padded(visibleX: 1000, visibleY: 2000, visibleWidth: 500, visibleHeight: 300,
                                                       viewWidth: 1000, viewHeight: 600, pixelsPerPoint: 2, smooth: true))
        #expect(abs(r.mapX - 900) < 1e-9 && abs(r.mapWidth - 700) < 1e-9)
        #expect(abs(r.mapY - 1940) < 1e-9 && abs(r.mapHeight - 420) < 1e-9)
        #expect(r.width == 2800 && r.height == 1680)
        let seen = r.visible
        #expect(abs(seen.x - 1000) < 1e-9 && abs(seen.width - 500) < 1e-9)
        let big = try #require(RadarRenderRequest.padded(visibleX: 0, visibleY: 0, visibleWidth: 900, visibleHeight: 600,
                                                         viewWidth: 3000, viewHeight: 2000, pixelsPerPoint: 2, smooth: true))
        #expect(big.width * big.height <= 6_000_000)
        #expect(RadarRenderRequest.padded(visibleX: 0, visibleY: 0, visibleWidth: 0, visibleHeight: 1,
                                          viewWidth: 10, viewHeight: 10, pixelsPerPoint: 1, smooth: true) == nil)
    }

    @Test func aPanInsideTheMarginKeepsThePictureAZoomDoesNot() throws {
        let r = try #require(RadarRenderRequest.padded(visibleX: 1000, visibleY: 2000, visibleWidth: 500, visibleHeight: 300,
                                                       viewWidth: 1000, viewHeight: 600, pixelsPerPoint: 2, smooth: true))
        #expect(r.covers(r))
        let panned = try #require(RadarRenderRequest.padded(visibleX: 1080, visibleY: 2040, visibleWidth: 500, visibleHeight: 300,
                                                            viewWidth: 1000, viewHeight: 600, pixelsPerPoint: 2, smooth: true))
        #expect(r.covers(panned), "a pan inside the 20% margin is still covered")
        let far = try #require(RadarRenderRequest.padded(visibleX: 1200, visibleY: 2000, visibleWidth: 500, visibleHeight: 300,
                                                         viewWidth: 1000, viewHeight: 600, pixelsPerPoint: 2, smooth: true))
        #expect(!r.covers(far))
        let zoomed = try #require(RadarRenderRequest.padded(visibleX: 1100, visibleY: 2060, visibleWidth: 250, visibleHeight: 150,
                                                            viewWidth: 1000, viewHeight: 600, pixelsPerPoint: 2, smooth: true))
        #expect(!r.covers(zoomed), "zooming in needs twice the pixels")
        var raw = r
        raw.smooth = false
        #expect(!r.covers(raw))
    }

    @Test func resolutionFollowsTheData() {
        // Zoomed out, 250 m gates are finer than a 700 m point: paint every device pixel.
        #expect(RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: 700, backingScale: 2, smooth: true) == 2)
        // Zoomed in, a gate spans many points and the interpolated picture is smooth: one pixel a point.
        #expect(RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: 25, backingScale: 2, smooth: true) == 1)
        // Raw keeps the screen's scale so gate edges stay crisp.
        #expect(RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: 25, backingScale: 2, smooth: false) == 2)
        #expect(RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: 700, backingScale: .nan, smooth: true) == 2)
        let equator = RadarRenderRequest.metersPerMapPoint(latitude: 0)
        #expect(abs(equator * TileMath.worldSize - 2 * .pi * Level2Geometry.earthRadiusMeters) < 1)
    }

    // MARK: Level II

    /// A KOKX-like sweep: `value(bin, gate)` in dBZ, nil for no echo. Scale 2, offset 66 like Level II.
    private static func sweep(gates: Int = 800, _ value: (Int, Int) -> Double?) -> Level2Sweep {
        let azimuths = 720
        var grid = [UInt8](repeating: 0, count: azimuths * gates)
        for b in 0..<azimuths {
            for g in 0..<gates {
                if let v = value(b, g) { grid[b * gates + g] = UInt8(max(2, min(255, Int((v * 2 + 66).rounded())))) }
            }
        }
        return Level2Sweep(site: "KOKX", latitude: siteLat, longitude: siteLon, time: Date(timeIntervalSince1970: 0),
                           azimuthCount: azimuths, gateCount: gates, firstGateMeters: 2125, gateSpacingMeters: 250,
                           scale: 2, offset: 66, gates: grid, filled: [UInt8](repeating: 1, count: azimuths),
                           radialCount: azimuths, complete: true)
    }

    /// A square `meters` across around the gate centre at `azimuth` and `gate`, `pixels` wide.
    private static func request(azimuth: Double, gate: Double, meters: Double, pixels: Int, smooth: Bool) -> RadarRenderRequest {
        let centre = Level2Geometry.destination(latitude: siteLat, longitude: siteLon, azimuthDegrees: azimuth,
                                                rangeMeters: 2125 + gate * 250)
        let size = meters / RadarRenderRequest.metersPerMapPoint(latitude: centre.latitude)
        let x = Level2Mercator.x(longitude: centre.longitude), y = Level2Mercator.y(latitude: centre.latitude)
        return RadarRenderRequest(mapX: x - size / 2, mapY: y - size / 2, mapWidth: size, mapHeight: size,
                                  width: pixels, height: pixels, smooth: smooth)
    }

    private static func pixel(_ image: RadarImage, _ x: Int, _ y: Int) -> [UInt8] {
        let i = (y * image.width + x) * 4
        return Array(image.pixels[i..<i + 4])
    }

    @Test func zoomedInSmoothIsAGradientAndRawIsAStep() throws {
        // 30 dBZ inside gate 100, 50 dBZ beyond: a step along the beam (east at 90°).
        let step = Self.sweep { _, g in g < 100 ? 30 : 50 }
        let smooth = try #require(Level2Renderer.render(step, request: Self.request(azimuth: 90, gate: 100, meters: 2_000, pixels: 200, smooth: true)))
        let raw = try #require(Level2Renderer.render(step, request: Self.request(azimuth: 90, gate: 100, meters: 2_000, pixels: 200, smooth: false)))
        #expect(smooth.hasEcho && raw.hasEcho)
        let row = 100
        let smoothColours = Set((0..<200).map { Self.pixel(smooth, $0, row) })
        let rawColours = Set((0..<200).map { Self.pixel(raw, $0, row) })
        #expect(smoothColours.count >= 15, "a 25-pixel-wide gate interpolates into a gradient")
        #expect(rawColours.count <= 4, "raw keeps each gate's colour, plus its anti-aliased edge")
        // The far ends are the two gates' own colours.
        let west = RadarPalette.premultiplied(dbz: 30), east = RadarPalette.premultiplied(dbz: 50)
        #expect(Self.pixel(raw, 2, row)[0] == UInt8(west & 0xFF) && Self.pixel(raw, 197, row)[0] == UInt8(east & 0xFF))
    }

    @Test func zoomedOutGatesAverageInsteadOfAliasing() throws {
        // Alternating 20 / 50 dBZ gates. Point sampling would paint a random mix of both colours;
        // a pixel four gates wide must be their mean, in Raw as well as Smooth.
        let stripes = Self.sweep { _, g in g % 2 == 0 ? 20 : 50 }
        let mean = RadarPalette.color(dbz: 35)
        for smooth in [false, true] {
            let image = try #require(Level2Renderer.render(stripes, request: Self.request(azimuth: 90, gate: 400, meters: 20_000, pixels: 20, smooth: smooth)))
            for x in 2..<18 {
                let p = Self.pixel(image, x, 10)
                #expect(p[3] == 255)
                #expect(abs(Int(p[0]) - Int(mean.0)) <= 40 && abs(Int(p[1]) - Int(mean.1)) <= 40,
                        "smooth=\(smooth) x=\(x) \(p) is not the mean colour \(mean)")
            }
        }
    }

    @Test func echoEdgeIsAntiAliasedAndNeverGrows() throws {
        let band = Self.sweep { _, g in (100..<200).contains(g) ? 40 : nil }
        let image = try #require(Level2Renderer.render(band, request: Self.request(azimuth: 90, gate: 200, meters: 1_000, pixels: 200, smooth: true)))
        // Along the beam: inside, then the edge at the last gate's centre, then clear.
        let alphas = (0..<200).map { Int(Self.pixel(image, $0, 100)[3]) }
        #expect(alphas[10] == 255)
        #expect(alphas.contains { $0 > 0 && $0 < 255 }, "the edge is blended, not a staircase")
        let edge = try #require(alphas.lastIndex { $0 > 0 })
        // Gate 199's centre is 250 m (50 px) west of gate 200's, which is the request's centre, so the
        // half-cover contour is at x = 75. Allow a couple of pixels of blend, no more.
        #expect(edge <= 78, "echo spread \(edge - 75) px past the half-cover contour")
        #expect(alphas[(edge + 1)...].allSatisfy { $0 == 0 })
    }

    @Test func narrowBeamBlockageIsFilledOnlyWhenSmooth() throws {
        // 30 dBZ everywhere except four radials (306°–308°) 25 dB down, like KOKX's blocked wedge.
        let blocked = Self.sweep { b, _ in (612..<616).contains(b) ? 5 : 30 }
        let request = Self.request(azimuth: 307, gate: 240, meters: 2_000, pixels: 40, smooth: true)
        let smooth = try #require(Level2Renderer.render(blocked, request: request))
        var rawRequest = request
        rawRequest.smooth = false
        let raw = try #require(Level2Renderer.render(blocked, request: rawRequest))
        let full = RadarPalette.premultiplied(dbz: 30)
        let centre = Self.pixel(smooth, 20, 20)
        #expect(Int(centre[3]) == Int(full >> 24) && abs(Int(centre[1]) - Int((full >> 8) & 0xFF)) <= 3,
                "the blocked wedge is filled from its neighbours")
        #expect(Self.pixel(raw, 20, 20)[3] == 0, "Raw shows the radials as received")
    }

    @Test func smoothClosesTheBlindZoneAtTheSite() throws {
        let rain = Self.sweep { _, _ in 30 }
        // 1 km around the radar itself, inside the first gate (2.1 km).
        let size = 1_000 / RadarRenderRequest.metersPerMapPoint(latitude: Self.siteLat)
        let x = Level2Mercator.x(longitude: Self.siteLon), y = Level2Mercator.y(latitude: Self.siteLat)
        var request = RadarRenderRequest(mapX: x - size / 2, mapY: y - size / 2, mapWidth: size, mapHeight: size,
                                         width: 20, height: 20, smooth: true)
        let smooth = try #require(Level2Renderer.render(rain, request: request))
        #expect(Self.pixel(smooth, 10, 10)[3] == RadarPalette.color(dbz: 30).3)
        request.smooth = false
        let raw = try #require(Level2Renderer.render(rain, request: request))
        #expect(Self.pixel(raw, 10, 10)[3] == 0, "Raw shows the blind zone as received")
    }

    @Test func realWeatherIsNotMistakenForBlockage() throws {
        // A 3° band of weaker rain is weather, not a blocked radial: no core 15 dB under its neighbours.
        let band = Self.sweep { b, _ in (612..<618).contains(b) ? 22 : 30 }
        let image = try #require(Level2Renderer.render(band, request: Self.request(azimuth: 307.5, gate: 240, meters: 2_000, pixels: 40, smooth: true)))
        let weak = RadarPalette.premultiplied(dbz: 22)
        let p = Self.pixel(image, 20, 20)
        #expect(abs(Int(p[1]) - Int((weak >> 8) & 0xFF)) <= 6 && abs(Int(p[3]) - Int(weak >> 24)) <= 6)
    }

    // MARK: Precipitation type

    /// Snow (2) and hail (3) runs over a small grid, rain (1) elsewhere; some rows have more runs.
    private static func precipField(lat0: Double, lon0: Double, width: Int = 200, height: Int = 100,
                                    _ cuts: (Int) -> [(end: Int, cls: UInt8)]) -> PrecipFlagField {
        let spec = PrecipGridSpec(width: width, height: height, lat0: lat0, lon0: lon0, delta: 0.01)
        var rowStart: [UInt32] = [0], runEnd: [UInt16] = [], runClass: [UInt8] = []
        for r in 0..<height {
            for cut in cuts(r) {
                runEnd.append(UInt16(cut.end))
                runClass.append(cut.cls)
            }
            rowStart.append(UInt32(runClass.count))
        }
        return PrecipFlagField(valid: Date(timeIntervalSince1970: 0), spec: spec, rowStart: rowStart,
                               runEnd: runEnd, runClass: runClass)
    }

    @Test func precipRowWalkMatchesPointSamples() {
        let field = Self.precipField(lat0: 41.995, lon0: -73.995) { r in
            r % 7 == 0 ? [(30, 0), (90, 2), (140, 3), (200, 1)] : [(60, 2), (61, 0), (200, 1)]
        }
        // Wider than the grid on both sides, so off-grid columns are covered too.
        let lons = (0..<300).map { -74.2 + Double($0) * 0.0083 }
        let cols = lons.map { field.gridColumn(longitude: $0) }
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: lons.count)
        defer { out.deallocate() }
        for lat in stride(from: 40.9, through: 42.1, by: 0.0137) {
            field.classes(latitude: lat, cols: cols, into: out)
            for (i, lon) in lons.enumerated() where out[i] != field.sample(latitude: lat, longitude: lon) {
                Issue.record("lat \(lat) lon \(lon): row walk \(out[i]), point \(field.sample(latitude: lat, longitude: lon))")
            }
        }
    }

    @Test func snowPaintsWithTheSnowRamp() throws {
        let rain = Self.sweep { _, _ in 30 }
        let snow = Self.precipField(lat0: 41.5, lon0: -73.5, width: 120, height: 120) { _ in [(120, 2)] }
        let request = Self.request(azimuth: 307, gate: 240, meters: 2_000, pixels: 20, smooth: true)
        let image = try #require(Level2Renderer.render(rain, request: request, precip: snow))
        let want = RadarPalette.premultiplied(dbz: 30, precipClass: 2)
        let p = Self.pixel(image, 10, 10)
        #expect(p == [UInt8(want & 0xFF), UInt8((want >> 8) & 0xFF), UInt8((want >> 16) & 0xFF), UInt8(want >> 24)])
        #expect(want != RadarPalette.premultiplied(dbz: 30))
    }

    // MARK: MRMS

    /// A small composite: 0.01° cells, `value(row, col)` in dBZ or nil.
    private static func field(_ value: (Int, Int) -> Double?) -> MRMSField {
        let spec = PrecipGridSpec(width: 400, height: 300, lat0: 42.995, lon0: -74.995, delta: 0.01)
        var rowStart: [UInt32] = [0], runStart: [UInt16] = [], runEnd: [UInt16] = [], tenths: [Int16] = []
        for r in 0..<spec.height {
            for c in 0..<spec.width {
                guard let v = value(r, c) else { continue }
                runStart.append(UInt16(c))
                runEnd.append(UInt16(c + 1))
                tenths.append(Int16((v * 10).rounded()))
            }
            rowStart.append(UInt32(tenths.count))
        }
        return MRMSField(valid: Date(timeIntervalSince1970: 0), spec: spec, rowStart: rowStart,
                         runStart: runStart, runEnd: runEnd, runTenths: tenths)
    }

    private static func request(lat: Double, lon: Double, degrees: Double, pixels: Int, smooth: Bool) -> RadarRenderRequest {
        let x0 = Level2Mercator.x(longitude: lon - degrees / 2), x1 = Level2Mercator.x(longitude: lon + degrees / 2)
        let yc = Level2Mercator.y(latitude: lat)
        let size = x1 - x0
        return RadarRenderRequest(mapX: x0, mapY: yc - size / 2, mapWidth: size, mapHeight: size,
                                  width: pixels, height: pixels, smooth: smooth)
    }

    @Test func compositeIsFilteredAtEveryZoom() throws {
        // A checkerboard of 20 / 50 dBZ cells: zoomed out, pixels are the mean; zoomed in, smooth blends.
        let checks = Self.field { r, c in (r + c) % 2 == 0 ? 20 : 50 }
        let mean = RadarPalette.color(dbz: 35)
        let out = try #require(MRMSRenderer.render(checks, request: Self.request(lat: 41.5, lon: -73, degrees: 0.8, pixels: 20, smooth: false)))
        for x in 2..<18 {
            let p = Self.pixel(out, x, 10)
            #expect(abs(Int(p[0]) - Int(mean.0)) <= 40 && abs(Int(p[1]) - Int(mean.1)) <= 40, "x=\(x) \(p)")
        }
        let zoomedIn = try #require(MRMSRenderer.render(checks, request: Self.request(lat: 41.5, lon: -73, degrees: 0.05, pixels: 100, smooth: true)))
        let colours = Set((0..<100).flatMap { y in (0..<100).map { Self.pixel(zoomedIn, $0, y) } })
        #expect(colours.count >= 30, "cells blend instead of drawing as squares")
        // Outside the grid there is nothing to draw, and that is not a failure.
        let away = try #require(MRMSRenderer.render(checks, request: Self.request(lat: 30, lon: -100, degrees: 1, pixels: 10, smooth: true)))
        #expect(!away.hasEcho)
    }
}
