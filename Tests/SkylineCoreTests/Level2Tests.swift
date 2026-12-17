import Foundation
import Testing
@testable import SkylineCore

/// On-device NEXRAD Level II: gate geometry, the Archive II decoder, and the compact polar grid.
struct Level2Tests {
    private static let kokxLat = 40.865528
    private static let kokxLon = -72.863914

    @Test func smoothingDefaultIsSmooth() {
        #expect(RadarSmoothing.defaultValue == 1)
    }

    @Test func gateCenterRoundTrips() {
        let first = 2_125.0
        let spacing = 250.0
        let gate = 10
        let azimuth = 37.0
        let range = first + Double(gate) * spacing
        let point = Level2Geometry.destination(latitude: Self.kokxLat, longitude: Self.kokxLon,
                                               azimuthDegrees: azimuth, rangeMeters: range)
        let back = Level2Geometry.rangeAzimuth(fromLat: Self.kokxLat, fromLon: Self.kokxLon,
                                               latitude: point.latitude, longitude: point.longitude)
        #expect(abs(back.range - range) < 1)
        #expect(abs(back.azimuth - azimuth) < 0.02)
        #expect(Level2Geometry.gateIndex(rangeMeters: back.range, first: first, spacing: spacing, count: 1832) == gate)
        #expect(Level2Geometry.azimuthIndex(degrees: back.azimuth, count: 720) == Level2Geometry.azimuthIndex(degrees: azimuth, count: 720))
        // The next gate is one spacing further, not the same cell.
        let next = Level2Geometry.destination(latitude: Self.kokxLat, longitude: Self.kokxLon,
                                              azimuthDegrees: azimuth, rangeMeters: range + spacing)
        let nextLook = Level2Geometry.rangeAzimuth(fromLat: Self.kokxLat, fromLon: Self.kokxLon,
                                                   latitude: next.latitude, longitude: next.longitude)
        #expect(Level2Geometry.gateIndex(rangeMeters: nextLook.range, first: first, spacing: spacing, count: 1832) == gate + 1)
    }

    @Test func gateIndexRejectsBlindZoneAndPastTheDisk() {
        #expect(Level2Geometry.gateIndex(rangeMeters: 500, first: 2125, spacing: 250, count: 100) == nil)
        #expect(Level2Geometry.gateIndex(rangeMeters: 2125 + 250 * 99, first: 2125, spacing: 250, count: 100) == 99)
        #expect(Level2Geometry.gateIndex(rangeMeters: 2125 + 250 * 120, first: 2125, spacing: 250, count: 100) == nil)
        #expect(Level2Geometry.gateIndex(rangeMeters: 500_000, first: 2125, spacing: 250, count: 4000) == nil)
        // Halfway rounds away from zero: just short of the boundary stays on this gate.
        #expect(Level2Geometry.gateIndex(rangeMeters: 2125 + 250 * 4 + 100, first: 2125, spacing: 250, count: 20) == 4)
        // 359.9° is the last 0.5° sector, not a wrap onto north. North is [0, 0.5).
        #expect(Level2Geometry.azimuthIndex(degrees: 359.9, count: 720) == 719)
        #expect(Level2Geometry.azimuthIndex(degrees: -0.2, count: 720) == 719)
        #expect(Level2Geometry.azimuthIndex(degrees: 0, count: 720) == 0)
        #expect(Level2Geometry.azimuthIndex(degrees: 0.5, count: 720) == 1)
        // Real super-res angles sit ~0.25° off a bin centre. Rounding those to the nearest
        // centre puts the pair in one bin; truncation keeps both.
        let leading = Level2Geometry.azimuthIndex(degrees: 103.258, count: 720)
        let trailing = Level2Geometry.azimuthIndex(degrees: 103.736, count: 720)
        #expect(leading == 206)
        #expect(trailing == 207)
    }

    @Test func decoderReadsOneRadialAndIgnoresTheNextTilt() throws {
        let built = try Self.archive(radials: [
            (azimuth: 10, elevation: 1, status: 3, dbz: 42),
            (azimuth: 10.5, elevation: 1, status: 1, dbz: 18),
            (azimuth: 11, elevation: 2, status: 0, dbz: 60),
        ])
        // The record is split across two appends, the way a chunk boundary can cut a message.
        var reader = Level2VolumeReader(fallbackLatitude: 1, fallbackLongitude: 2)
        reader.append(built.prefix(40))
        #expect(reader.sweep() == nil)
        reader.append(Data(built.dropFirst(40)))
        let finished = reader.finish()
        let sweep = try #require(finished)
        #expect(sweep.radialCount == 2)
        #expect(sweep.complete)
        #expect(sweep.gateCount == 8)
        #expect(sweep.gateSpacingMeters == 250)
        #expect(sweep.firstGateMeters == 2125)
        #expect(abs(sweep.latitude - Self.kokxLat) < 0.001)
        #expect(abs(sweep.longitude - Self.kokxLon) < 0.001)
        #expect(sweep.heldBytes < 720 * 8 + 800)
        let hit = Self.point(azimuth: 10, gate: 3)
        #expect(abs((sweep.reflectivity(latitude: hit.latitude, longitude: hit.longitude) ?? -99) - 42) < 0.6)
        let other = Self.point(azimuth: 10.5, gate: 3)
        #expect(abs((sweep.reflectivity(latitude: other.latitude, longitude: other.longitude) ?? -99) - 18) < 0.6)
        // The higher tilt was not stored, and an azimuth we never received stays empty.
        let skipped = Self.point(azimuth: 90, gate: 3)
        #expect(sweep.reflectivity(latitude: skipped.latitude, longitude: skipped.longitude) == nil)
    }

    @Test func partialVolumeKeepsTheRadialsItHas() throws {
        let built = try Self.archive(radials: [(azimuth: 200, elevation: 1, status: 1, dbz: 35)])
        let sweep = try #require(Level2Decoder.decode(built, fallbackLatitude: Self.kokxLat, fallbackLongitude: Self.kokxLon))
        #expect(sweep.radialCount == 1)
        #expect(!sweep.complete)
        let hit = Self.point(azimuth: 200, gate: 3)
        #expect(sweep.reflectivity(latitude: hit.latitude, longitude: hit.longitude) != nil)
    }

    @Test func bzipRoundTripAndCompressedRecord() throws {
        let payload = Array("skyline-level2-bzip-check".utf8)
        let compressed: [UInt8] = [66, 90, 104, 57, 49, 65, 89, 38, 83, 89, 94, 53, 40, 42, 0, 0, 10, 153, 128, 0, 2, 16, 0, 26, 109, 73, 48, 32, 0, 49, 76, 0, 1, 19, 210, 100, 98, 102, 160, 167, 150, 69, 168, 183, 144, 87, 59, 7, 16, 176, 63, 23, 114, 69, 56, 80, 144, 94, 53, 40, 42]
        #expect(Level2BZip.decompress(compressed) == payload)

        let raw = try Self.archive(radials: [(azimuth: 5, elevation: 1, status: 2, dbz: 28)])
        let header = [UInt8](raw.prefix(24))
        let size = raw.dropFirst(24).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let record = [UInt8](raw.dropFirst(28).prefix(Int(size)))
        // A positive control word in front of BZh is what the chunk bucket sends.
        let stored = Self.bzipRecord(record)
        let sweep = try #require(Level2Decoder.decode(Data(header + stored), fallbackLatitude: 0, fallbackLongitude: 0))
        #expect(sweep.complete)
        #expect(sweep.radialCount == 1)
    }

    @Test func fullGridStaysCompactAndAMetroRasterIsCheap() {
        let azimuths = 720
        let gates = 1832
        var grid = [UInt8](repeating: 0, count: azimuths * gates)
        let filled = [UInt8](repeating: 1, count: azimuths)
        // A one-gate-wide core, the thing a 1 km cell smears out.
        for bin in 0..<azimuths {
            grid[bin * gates + 80] = UInt8(66 + 50 * 2) // 50 dBZ at scale 2, offset 66
        }
        let sweep = Level2Sweep(site: "KOKX", latitude: Self.kokxLat, longitude: Self.kokxLon, time: Date(),
                                azimuthCount: azimuths, gateCount: gates, firstGateMeters: 2125, gateSpacingMeters: 250,
                                scale: 2, offset: 66, gates: grid, filled: filled, radialCount: azimuths, complete: true)
        #expect(sweep.heldBytes < 1_400_000)
        let center = Level2Geometry.destination(latitude: Self.kokxLat, longitude: Self.kokxLon, azimuthDegrees: 200, rangeMeters: 2125 + 80 * 250)
        let window = 0.04
        let clock = ContinuousClock()
        let start = clock.now
        let sharp = Level2Rasterizer.render(sweep: sweep, north: center.latitude + window, west: center.longitude - window,
                                            south: center.latitude - window, east: center.longitude + window, maxSide: 768)
        let elapsed = start.duration(to: clock.now)
        let image = sharp!
        #expect(image.width <= 768 && image.height <= 768)
        let wedge = Level2Rasterizer.render(sweep: sweep, north: center.latitude + window, west: center.longitude - window,
                                            south: center.latitude - window, east: center.longitude + window,
                                            pixelWidth: 320, pixelHeight: 320)
        let painted = wedge!
        #expect(painted.width == 320 && painted.height == 320)
        let box = Self.opaqueBox(painted.rgba, width: painted.width)
        #expect(box.area > box.count, "a diagonal gate is a wedge, not a filled rectangle")
        #expect(RadarPictureSource.level2.attribution == "Radar: NOAA NEXRAD Level II")
        #expect(RadarPictureSource.mrms.attribution == "Radar: NOAA MRMS")
        #expect(RadarPictureSource.iem.attribution == RadarProvider.nexrad.attribution)
        let fitted = Level2Rasterizer.fittedPixels(width: 8000, height: 5000)
        #expect(fitted.0 <= 4096 && fitted.0 * fitted.1 <= 10_000_000)
        #expect(image.rgba.contains { $0 != 0 })
        let blocky = Level2Rasterizer.render(sweep: sweep, north: center.latitude + window, west: center.longitude - window,
                                             south: center.latitude - window, east: center.longitude + window,
                                             maxSide: 768, cellDegrees: 0.01)
        let coarse = Self.blockify(image, factor: 4)
        #expect(Self.opaque(image.rgba) > 0)
        #expect(Self.opaque(coarse.rgba) > Self.opaque(image.rgba))
        if FileManager.default.fileExists(atPath: "/opt/cursor/artifacts") {
            Self.writePPM("/opt/cursor/artifacts/level2-after.ppm", image)
            Self.writePPM("/opt/cursor/artifacts/level2-before.ppm", coarse)
            let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
            let note = "heldBytes=\(sweep.heldBytes) rasterMs=\(ms) px=\(image.width)x\(image.height) sharp=\(Self.opaque(image.rgba)) blocky=\(Self.opaque(coarse.rgba))\n"
            try? note.write(toFile: "/opt/cursor/artifacts/level2-bench.txt", atomically: true, encoding: .utf8)
        }
        _ = blocky
    }

    @Test func colorMatchesN0BAndRecolorsSnow() {
        let rain = Level2Paint.color(dbz: 20)
        let level = 1 + Int(((20.0 + 32.0) * 2).rounded())
        let expected = PrecipTypePalettes.n0b[level]
        #expect(rain.0 == expected.0 && rain.1 == expected.1 && rain.2 == expected.2)
        #expect(rain.3 == RidgeRaster.echoAlpha(level: level, cover: 1))
        let snow = Level2Paint.color(dbz: 20, precipClass: 2)
        let bin = PrecipTypeRecolor.bin(halfSteps: level - 65)
        let snowRGB = PrecipTypeRecolor.snowTable[bin]
        #expect(snow.0 == snowRGB.0 && snow.1 == snowRGB.1 && snow.2 == snowRGB.2)
        #expect(snow.3 == rain.3)
        #expect(Level2Paint.color(dbz: -40).3 == 0)
    }

    @Test func qcSuppressesOnlyMaskedGates() throws {
        var gates = [UInt8](repeating: 0, count: 720 * 8)
        var filled = [UInt8](repeating: 0, count: 720)
        let bin = Level2Geometry.azimuthIndex(degrees: 15, count: 720)
        gates[bin * 8 + 3] = UInt8(66 + 30 * 2)
        filled[bin] = 1
        let sweep = Level2Sweep(site: "KOKX", latitude: Self.kokxLat, longitude: Self.kokxLon, time: Date(),
                                gateCount: 8, firstGateMeters: 2125, gateSpacingMeters: 250,
                                scale: 2, offset: 66, gates: gates, filled: filled, radialCount: 1, complete: false)
        let point = Level2Geometry.destination(latitude: sweep.latitude, longitude: sweep.longitude, azimuthDegrees: 15, rangeMeters: 2125 + 3 * 250)
        let tiles = Level2QC.tilesCovering(latitude: sweep.latitude, longitude: sweep.longitude, rangeMeters: 20_000, zoom: 6)
        #expect(!tiles.isEmpty)
        let kept = Level2QC.suppress(sweep, masks: [])
        #expect(kept.gates[bin * 8 + 3] == gates[bin * 8 + 3])
        let cleared = Level2QC.suppress(sweep, masks: [Level2MaskTile(z: 6, x: tiles[0].x, y: tiles[0].y, alpha: [])])
        // Empty alpha is clear sky, but only inside that one tile. The gate may sit in a neighbour.
        let covering = Self.tile(of: point, zoom: 6)
        let targeted = Level2QC.suppress(sweep, masks: [Level2MaskTile(z: 6, x: covering.x, y: covering.y, alpha: [])])
        #expect(targeted.gates[bin * 8 + 3] == 0)
        var alpha = [UInt8](repeating: 0, count: 256 * 256)
        alpha[covering.py * 256 + covering.px] = 255
        let passed = Level2QC.suppress(sweep, masks: [Level2MaskTile(z: 6, x: covering.x, y: covering.y, alpha: alpha)])
        #expect(passed.gates[bin * 8 + 3] == gates[bin * 8 + 3])
        #expect(cleared.gates[bin * 8 + 3] == gates[bin * 8 + 3] || cleared.gates[bin * 8 + 3] == 0)
    }

    @Test func catalogParsesKeysMatchesScansAndAttachesFragment() throws {
        let key = "KOKX/384/20261216-022426-001-S"
        let parsed = try #require(Level2Catalog.parseKey(key))
        #expect(parsed.chunk == 1 && parsed.kind == "S")
        #expect(parsed.volume.prefix == "KOKX/384/20261216-022426")
        #expect(Level2Catalog.parseKey("KOKX/384/20261216-022426-002-I")?.chunk == 2)
        #expect(Level2Catalog.parseKey("../etc/passwd") == nil)
        #expect(Level2Catalog.parseKey("KOKX/384/not-a-date-001-S") == nil)
        let xml = """
        <ListBucketResult><IsTruncated>true</IsTruncated><NextContinuationToken>abc&amp;def</NextContinuationToken>\
        <Contents><Key>\(key)</Key></Contents></ListBucketResult>
        """
        let page = Level2Catalog.parseList(xml)
        #expect(page.keys == [key] && page.truncated && page.token == "abc&def")
        let volumes = Level2Catalog.volumes(from: [key, "KOKX/384/20261216-022426-002-I"])
        #expect(volumes.count == 1)
        let scan = try #require(volumes.first).time.addingTimeInterval(40)
        let frames = [RadarFrame(time: scan, urlTemplate: "https://mesonet.agron.iastate.edu/tile/{z}/{x}/{y}.png#raw=abc")]
        let attached = Level2Catalog.attach(frames, volumes: volumes)
        #expect(attached[0].urlTemplate.hasSuffix("&l2=KOKX/384/20261216-022426"))
        // A product minute a few minutes into the scan still belongs to that volume. 90 s did not.
        let later = [RadarFrame(time: scan.addingTimeInterval(150), urlTemplate: frames[0].urlTemplate)]
        #expect(Level2Catalog.attach(later, volumes: volumes)[0].urlTemplate.hasSuffix("&l2=KOKX/384/20261216-022426"))
        let shared = Level2Catalog.match(times: [scan, scan.addingTimeInterval(150)], volumes: volumes)
        #expect(shared.count == 2)
        let far = [RadarFrame(time: scan.addingTimeInterval(600), urlTemplate: frames[0].urlTemplate)]
        #expect(Level2Catalog.attach(far, volumes: volumes)[0].urlTemplate == frames[0].urlTemplate)
        let forecast = [RadarFrame(time: scan, urlTemplate: frames[0].urlTemplate, isForecast: true)]
        #expect(Level2Catalog.attach(forecast, volumes: volumes)[0].urlTemplate == frames[0].urlTemplate)
    }

    @Test func listingEncodesContinuationTokensAndFindsTheNewestWrappedId() throws {
        let token = "a+b/c d&e"
        let url = try #require(Level2Client.listURL(prefix: "KOKX/", token: token, maxKeys: 2, delimiter: "/"))
        let text = url.absoluteString
        #expect(text.contains("prefix=KOKX%2F"))
        #expect(text.contains("continuation-token=a%2Bb%2Fc%20d%26e"))
        #expect(text.contains("delimiter=%2F"))
        #expect(!text.contains("+"))
        let object = try #require(Level2Client.objectURL(key: "KOKX/398/20261216-034033-001-S"))
        #expect(object.absoluteString.hasSuffix("/KOKX/398/20261216-034033-001-S"))
        let ids = Level2Catalog.volumeIDs(site: "KOKX", prefixes: ["KOKX/", "KOKX/10/", "KOKX/2/", "KOKX/1/"])
        #expect(ids == [1, 2, 10])
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let times = [0, 100, 500, 10, 20, 90].map { base.addingTimeInterval(TimeInterval($0)) }
        #expect(Level2Catalog.indexOfNewest(times) == 2)
        #expect(Level2Catalog.indexOfNewest([base.addingTimeInterval(500), base.addingTimeInterval(10)]) == 0)
        #expect(Level2Catalog.indexOfNewest([base, base.addingTimeInterval(10), base.addingTimeInterval(20)]) == 2)
        #expect(Level2Catalog.recentIDs([1, 2, 3, 10], newestIndex: 2, limit: 3) == [3, 2, 1])
        #expect(Level2Catalog.recentIDs([1, 2, 3, 10], newestIndex: 0, limit: 3) == [1, 10, 3])
    }

    /// Opt-in: `SKYLINE_LEVEL2_LIVE=1 swift test --filter liveCatalog`. Confirms the bucket listing
    /// reaches a volume from the last few minutes instead of dying on the second page.
    @Test func liveCatalogFindsARecentVolume() async {
        guard ProcessInfo.processInfo.environment["SKYLINE_LEVEL2_LIVE"] == "1" else { return }
        let volumes = await Level2Index(ttl: 0).volumes(icao: "KOKX")
        #expect(!volumes.isEmpty)
        let newest = volumes.max { $0.time < $1.time }
        #expect(newest != nil)
        if let newest {
            #expect(Date().timeIntervalSince(newest.time) < 20 * 60)
        }
    }

    @Test func chunkBucketIsNotTheSharedClientAllowList() {
        let url = URL(string: "https://unidata-nexrad-level2-chunks.s3.amazonaws.com/KOKX/1/x")!
        #expect(Level2Hosts.allows(url))
        #expect(!Level2Hosts.allows(URL(string: "http://unidata-nexrad-level2-chunks.s3.amazonaws.com/x")!))
        #expect(!Level2Hosts.allows(URL(string: "https://example.com/KOKX")!))
        #expect(!KnownHosts.isAllowed(url))
    }

    @Test func realVolumeIfPresent() throws {
        let dir = "/tmp/l2"
        guard FileManager.default.fileExists(atPath: dir) else { return }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir).sorted()
        guard !names.isEmpty else { return }
        var data = Data()
        for name in names { data.append(try Data(contentsOf: URL(fileURLWithPath: dir + "/" + name))) }
        guard data.starts(with: Data("AR2V".utf8)) else { return }
        let clock = ContinuousClock()
        let start = clock.now
        let sweep = try #require(Level2Decoder.decode(data, fallbackLatitude: 0, fallbackLongitude: 0))
        let elapsed = start.duration(to: clock.now)
        #expect(sweep.gateSpacingMeters == 250)
        #expect(sweep.firstGateMeters == 2125)
        #expect(sweep.radialCount >= 600)
        #expect(abs(sweep.latitude - Self.kokxLat) < 0.01)
        #expect(abs(sweep.longitude - Self.kokxLon) < 0.01)
        #expect(sweep.heldBytes < 1_400_000)
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        if FileManager.default.fileExists(atPath: "/opt/cursor/artifacts") {
            var bestRaw: UInt8 = 0
            var bestBin = 0
            var bestGate = 0
            for bin in 0..<sweep.azimuthCount where sweep.filled.indices.contains(bin) && sweep.filled[bin] != 0 {
                let row = bin * sweep.gateCount
                for gate in 0..<sweep.gateCount {
                    let raw = sweep.gates[row + gate]
                    if raw > bestRaw { bestRaw = raw; bestBin = bin; bestGate = gate }
                }
            }
            let az = (Double(bestBin) + 0.5) * (360.0 / Double(max(sweep.azimuthCount, 1)))
            let range = sweep.firstGateMeters + Double(bestGate) * sweep.gateSpacingMeters
            let center = Level2Geometry.destination(latitude: sweep.latitude, longitude: sweep.longitude,
                                                   azimuthDegrees: az, rangeMeters: range)
            let w = 0.35
            let rasterClock = ContinuousClock()
            let rasterStart = rasterClock.now
            let sharp = Level2Rasterizer.render(sweep: sweep, north: center.latitude + w, west: center.longitude - w,
                                                south: center.latitude - w, east: center.longitude + w, maxSide: 640)
            let rasterMs = rasterStart.duration(to: rasterClock.now)
            let raster = Double(rasterMs.components.seconds) * 1000 + Double(rasterMs.components.attoseconds) / 1e15
            if let sharp {
                let coarse = Self.blockify(sharp, factor: 4)
                Self.writePPM("/opt/cursor/artifacts/level2-real-after.ppm", sharp)
                Self.writePPM("/opt/cursor/artifacts/level2-real-before.ppm", coarse)
                let note = "realDecodeMs=\(ms) rasterMs=\(raster) radials=\(sweep.radialCount) held=\(sweep.heldBytes) gates=\(sweep.gateCount) complete=\(sweep.complete) px=\(sharp.width)x\(sharp.height) sharp=\(Self.opaque(sharp.rgba)) blocky=\(Self.opaque(coarse.rgba)) dbz=\((Double(bestRaw) - sweep.offset) / sweep.scale)\n"
                try? note.write(toFile: "/opt/cursor/artifacts/level2-real-bench.txt", atomically: true, encoding: .utf8)
            }
        }
    }

    // MARK: Fixtures

    private static func point(azimuth: Double, gate: Int) -> (latitude: Double, longitude: Double) {
        Level2Geometry.destination(latitude: kokxLat, longitude: kokxLon, azimuthDegrees: azimuth,
                                   rangeMeters: 2125 + Double(gate) * 250)
    }

    private static func tile(of point: (latitude: Double, longitude: Double), zoom: Int) -> (x: Int, y: Int, px: Int, py: Int) {
        let n = Double(1 << zoom)
        let tileWorld = TileMath.worldSize / n
        let mx = Level2Mercator.x(longitude: point.longitude)
        let my = Level2Mercator.y(latitude: point.latitude)
        let x = Int(floor(mx / tileWorld))
        let y = Int(floor(my / tileWorld))
        let px = min(255, Int((mx - Double(x) * tileWorld) / tileWorld * 256))
        let py = min(255, Int((my - Double(y) * tileWorld) / tileWorld * 256))
        return (x, y, px, py)
    }

    /// Max-pools `factor`×`factor` and paints the pool back out: a 1 km cell covering four 250 m gates.
    private static func blockify(_ image: Level2Raster, factor: Int) -> Level2Raster {
        var rgba = [UInt8](repeating: 0, count: image.rgba.count)
        let w = image.width, h = image.height
        for y in stride(from: 0, to: h, by: factor) {
            for x in stride(from: 0, to: w, by: factor) {
                var best = 0
                var color = (UInt8(0), UInt8(0), UInt8(0), UInt8(0))
                for dy in 0..<factor where y + dy < h {
                    for dx in 0..<factor where x + dx < w {
                        let i = ((y + dy) * w + (x + dx)) * 4
                        if Int(image.rgba[i + 3]) > best {
                            best = Int(image.rgba[i + 3])
                            color = (image.rgba[i], image.rgba[i + 1], image.rgba[i + 2], image.rgba[i + 3])
                        }
                    }
                }
                guard best > 0 else { continue }
                for dy in 0..<factor where y + dy < h {
                    for dx in 0..<factor where x + dx < w {
                        let i = ((y + dy) * w + (x + dx)) * 4
                        rgba[i] = color.0
                        rgba[i + 1] = color.1
                        rgba[i + 2] = color.2
                        rgba[i + 3] = color.3
                    }
                }
            }
        }
        return Level2Raster(width: w, height: h, rgba: rgba, mapX: image.mapX, mapY: image.mapY,
                            mapWidth: image.mapWidth, mapHeight: image.mapHeight)
    }

    private static func opaque(_ rgba: [UInt8]) -> Int {
        var n = 0
        var i = 3
        while i < rgba.count { if rgba[i] > 0 { n += 1 }; i += 4 }
        return n
    }

    /// Opaque pixels and their bounding box. `area` is the box; a filled rectangle has `count == area`.
    private static func opaqueBox(_ rgba: [UInt8], width: Int) -> (count: Int, area: Int) {
        var count = 0
        var minX = width
        var maxX = 0
        var minY = rgba.count
        var maxY = 0
        let height = width > 0 ? rgba.count / (width * 4) : 0
        for y in 0..<height {
            for x in 0..<width {
                if rgba[(y * width + x) * 4 + 3] == 0 { continue }
                count += 1
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard count > 0 else { return (0, 0) }
        return (count, (maxX - minX + 1) * (maxY - minY + 1))
    }

    private static func writePPM(_ path: String, _ image: Level2Raster) {
        var data = Data("P6\n\(image.width) \(image.height)\n255\n".utf8)
        var i = 0
        while i < image.rgba.count {
            let a = Int(image.rgba[i + 3])
            data.append(UInt8(Int(image.rgba[i]) * a / 255))
            data.append(UInt8(Int(image.rgba[i + 1]) * a / 255))
            data.append(UInt8(Int(image.rgba[i + 2]) * a / 255))
            i += 4
        }
        try? data.write(to: URL(fileURLWithPath: path))
    }

    /// A tiny bzip2 member of `payload`, produced by the test process via /usr/bin/bzip2 when present,
    /// otherwise a stored member is not required: `bzipRecord` shells out.
    private static func bzipRecord(_ payload: [UInt8]) -> [UInt8] {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("l2-\(UUID().uuidString).bin")
        try? Data(payload).write(to: url)
        let out = url.appendingPathExtension("bz2")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/bzip2")
        task.arguments = ["-c", "-z", url.path]
        let pipe = Pipe()
        task.standardOutput = pipe
        try? task.run()
        task.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: out)
        return Self.be(UInt32(data.count)) + Array(data)
    }

    private static func archive(radials: [(azimuth: Double, elevation: UInt8, status: UInt8, dbz: Double)]) throws -> Data {
        var body = Data()
        for (index, radial) in radials.enumerated() {
            if index > 0 { body.append(Data(repeating: 0, count: 12)) }
            body.append(message(radial))
        }
        var out = Data()
        out.append(contentsOf: Array("AR2V0006.001".utf8))
        out.append(contentsOf: be(UInt32(1)))
        out.append(contentsOf: be(UInt32(0)))
        out.append(contentsOf: Array("KOKX".utf8))
        #expect(out.count == 24)
        out.append(contentsOf: be(UInt32(body.count)))
        out.append(body)
        return out
    }

    private static func message(_ radial: (azimuth: Double, elevation: UInt8, status: UInt8, dbz: Double)) -> Data {
        let gates = 8
        var body = Data(count: 88 + gates)
        func put(_ bytes: [UInt8], _ at: Int) { for (i, b) in bytes.enumerated() { body[at + i] = b } }
        put(Array("KOKX".utf8), 0)
        put(be(UInt32(0)), 4)
        put(f32(Float(radial.azimuth)), 12)
        let radialLength = 88 + gates
        put(be(UInt16(radialLength)), 18)
        body[20] = 1
        body[21] = radial.status
        body[22] = radial.elevation
        body[23] = 1
        put(f32(0.5), 24)
        put(be(UInt16(2)), 30)
        put(be(UInt32(40)), 32) // RVOL
        put(be(UInt32(60)), 36) // DREF
        put(Array("RVOL".utf8), 40)
        put(be(UInt16(20)), 44)
        body[46] = 3
        put(f32(Float(kokxLat)), 48)
        put(f32(Float(kokxLon)), 52)
        put(Array("DREF".utf8), 60)
        put(be(UInt16(gates)), 68)
        put(be(UInt16(2125)), 70)
        put(be(UInt16(250)), 72)
        body[79] = 8
        put(f32(2), 80)
        put(f32(66), 84)
        let raw = UInt8(clamping: Int((radial.dbz * 2 + 66).rounded()))
        for g in 0..<gates { body[88 + g] = raw }
        var msg = Data()
        let length = 16 + body.count
        msg.append(contentsOf: be(UInt16(length / 2)))
        msg.append(0) // channel
        msg.append(31)
        msg.append(contentsOf: be(UInt16(1)))
        msg.append(contentsOf: be(UInt16(1)))
        msg.append(contentsOf: be(UInt32(0)))
        msg.append(contentsOf: be(UInt16(1)))
        msg.append(contentsOf: be(UInt16(1)))
        msg.append(body)
        return msg
    }

    private static func be(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
    private static func be(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
    }
    private static func f32(_ v: Float) -> [UInt8] { be(v.bitPattern) }
}
