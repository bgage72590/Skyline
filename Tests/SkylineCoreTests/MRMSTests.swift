import Foundation
import Testing
@testable import SkylineCore

/// MRMS composite reflectivity: 16-bit PNG in GRIB2, gate geometry, and the compact run store.
struct MRMSTests {
    @Test func catalogParsesTheCompositeKey() {
        let key = "CONUS/MergedReflectivityQCComposite_00.50/20261216/MRMS_MergedReflectivityQCComposite_00.50_20261216-000041.grib2.gz"
        let volume = MRMSCatalog.parseKey(key)
        #expect(volume?.key == key)
        #expect(volume?.time.timeIntervalSince1970 == DateComponents.utc(2026, 12, 16, 0, 0, 41))
        #expect(MRMSCatalog.parseKey("CONUS/MergedReflectivityQCComposite_00.50/../etc/passwd") == nil)
        #expect(MRMSCatalog.parseKey("CONUS/PrecipFlag_00.00/20261216/MRMS_PrecipFlag_00.00_20261216-000041.grib2.gz") == nil)
    }

    @Test func matchUsesEachFileOnceInsideThreeMinutes() {
        let a = volume("20261216-000200")
        let b = volume("20261216-000400")
        let times = [date(0, 0), date(0, 3), date(0, 5)]
        let hits = MRMSCatalog.match(times: times, volumes: [b, a])
        #expect(hits[times[0]]?.key == a.key)
        #expect(hits[times[1]]?.key == b.key)
        #expect(hits[times[2]] == nil)
    }

    @Test func cellCenterAndNeighbor() throws {
        let field = try #require(MRMSDecoder.decode(Data(synthetic())))
        let spec = field.spec
        #expect(field.reflectivity(latitude: spec.lat0, longitude: spec.lon0) == nil)
        let echoLon = spec.lon0 + spec.delta
        #expect(field.reflectivity(latitude: spec.lat0, longitude: echoLon) == 11.5)
        // 0.004° stays in the same 0.01° cell. 0.006° is the next cell, which this row leaves empty.
        #expect(field.reflectivity(latitude: spec.lat0, longitude: echoLon + 0.004) == 11.5)
        #expect(field.reflectivity(latitude: spec.lat0, longitude: echoLon + 0.006) == nil)
        #expect(field.reflectivity(latitude: spec.lat0 - spec.delta, longitude: spec.lon0) == 1.0)
        #expect(field.heldBytes < 4_000)
        #expect(field.runCount == 5)
    }

    @Test func subFilterUsesTwoBytePixels() throws {
        let field = try #require(MRMSDecoder.decode(Data(synthetic())))
        // Row 1 is a Sub filter. bpp=1 would reconstruct a different second sample.
        let lon = field.spec.lon0 + 3 * field.spec.delta
        let lat = field.spec.lat0 - field.spec.delta
        #expect(field.reflectivity(latitude: lat, longitude: lon) == 10.1)
    }

    @Test func category6AndWrongReferenceAreRejected() {
        var grib = synthetic()
        // Section 4 category sits at a fixed offset in this fixture: section 0 (16) + section 1 (21) + section 3 (72) + 9.
        let category = 16 + 21 + 72 + 9
        grib[category] = 6
        #expect(MRMSDecoder.decode(Data(grib)) == nil)
        grib = synthetic()
        let reference = 16 + 21 + 72 + 34 + 11
        grib[reference] = 0xC0
        #expect(MRMSDecoder.decode(Data(grib)) == nil)
    }

    @Test func rasterPaintsTheEchoAndLeavesTheGap() throws {
        let field = try #require(MRMSDecoder.decode(Data(synthetic())))
        let spec = field.spec
        let north = spec.lat0 + spec.delta
        let south = spec.lat0 - 2 * spec.delta
        let west = spec.lon0 - spec.delta
        let east = spec.lon0 + 5 * spec.delta
        let raw = try #require(MRMSRasterizer.render(field: field, north: north, west: west, south: south, east: east))
        let smooth = try #require(MRMSRasterizer.render(field: field, north: north, west: west, south: south, east: east, smooth: true))
        let rawOpaque = opaque(raw)
        let smoothOpaque = opaque(smooth)
        #expect(rawOpaque > 0)
        #expect(smoothOpaque > rawOpaque)
        #expect(raw.rgba.contains { $0 != 0 })
    }

    @Test func gzipWrapperRoundTrips() throws {
        let raw = synthetic()
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mrms-synth.grib2")
        try Data(raw).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", "-n", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        #expect(process.terminationStatus == 0)
        let field = try #require(MRMSDecoder.decode(data))
        #expect(field.reflectivity(latitude: field.spec.lat0, longitude: field.spec.lon0 + field.spec.delta) == 11.5)
    }

    @Test func knownHostAlreadyAllowsTheBucket() {
        let url = URL(string: "https://noaa-mrms-pds.s3.amazonaws.com/CONUS/MergedReflectivityQCComposite_00.50/x")!
        #expect(KnownHosts.isAllowed(url))
    }

    @Test func realCompositeIfPresent() throws {
        let url = URL(fileURLWithPath: "/tmp/mrms.grib2.gz")
        guard let data = try? Data(contentsOf: url), data.count > 4, data[0] == 0x1f, data[1] == 0x8b else { return }
        let started = Date()
        let field = try #require(MRMSDecoder.decode(data))
        let decodeMs = Date().timeIntervalSince(started) * 1000
        #expect(field.spec == PrecipGridSpec.production)
        #expect(field.runCount > 100_000)
        #expect(field.runCount <= MRMSDecoder.maxRuns)
        #expect(field.heldBytes < 20_000_000)
        var maxTenths: Int16 = -32_768
        var maxRow = 0
        var maxCol = 0
        for row in 0..<field.spec.height {
            let start = Int(field.rowStart[row])
            let end = Int(field.rowStart[row + 1])
            for run in start..<end where field.runTenths[run] > maxTenths {
                maxTenths = field.runTenths[run]
                maxRow = row
                maxCol = Int(field.runStart[run])
            }
        }
        let dbz = Double(maxTenths) / 10
        #expect(dbz > 40)
        #expect(dbz < 80)
        let lat = field.spec.lat0 - Double(maxRow) * field.spec.delta
        let lon = field.spec.lon0 + Double(maxCol) * field.spec.delta
        #expect(field.reflectivity(latitude: lat, longitude: lon) == dbz)
        let span = 0.4
        let rasterStarted = Date()
        let raster = try #require(MRMSRasterizer.render(
            field: field, north: lat + span, west: lon - span, south: lat - span, east: lon + span))
        let rasterMs = Date().timeIntervalSince(rasterStarted) * 1000
        let sharp = opaque(raster)
        let blocky = opaque(blockify(raster, factor: 4))
        #expect(sharp > 0)
        #expect(blocky >= sharp)
        let bench = "decodeMs=\(decodeMs) rasterMs=\(rasterMs) runs=\(field.runCount) held=\(field.heldBytes) dbz=\(dbz) px=\(raster.width)x\(raster.height) sharp=\(sharp) blocky=\(blocky) lat=\(lat) lon=\(lon)\n"
        try? bench.write(toFile: "/opt/cursor/artifacts/mrms-bench.txt", atomically: true, encoding: .utf8)
        writePPM(raster, "/opt/cursor/artifacts/mrms-after.ppm")
        writePPM(blockify(raster, factor: 4), "/opt/cursor/artifacts/mrms-before.ppm")
    }

    private func volume(_ stamp: String) -> MRMSCatalog.Volume {
        let key = "CONUS/MergedReflectivityQCComposite_00.50/20261216/MRMS_MergedReflectivityQCComposite_00.50_\(stamp).grib2.gz"
        return MRMSCatalog.parseKey(key)!
    }

    private func date(_ hour: Int, _ minute: Int) -> Date {
        Date(timeIntervalSince1970: DateComponents.utc(2026, 12, 16, hour, minute, 0))
    }

    /// 4×2 grid. Row 0 is filter None, row 1 is filter Sub (bpp = 2).
    private func synthetic() -> [UInt8] {
        let samples: [[UInt16]] = [
            [0, 10105, 9000, 10015],
            [10000, 10020, 0, 10091],
        ]
        let filters: [UInt8] = [0, 1]
        var previous = [UInt8](repeating: 0, count: 8)
        var filtered: [[UInt8]] = []
        for (row, values) in samples.enumerated() {
            var raw: [UInt8] = []
            for sample in values {
                raw.append(UInt8(sample >> 8))
                raw.append(UInt8(sample & 0xff))
            }
            var scan = [filters[row]]
            for i in 0..<raw.count {
                let left: UInt8 = i >= 2 ? raw[i - 2] : 0
                let up = previous[i]
                let value: UInt8
                if filters[row] == 1 { value = raw[i] &- left }
                else { value = raw[i] &- up }
                scan.append(value)
            }
            filtered.append(scan)
            previous = raw
        }
        let png = png(width: 4, height: 2, rows: filtered)
        return grib(width: 4, height: 2, lat0: 40_005_000, lon0: -74_005_000 + 360_000_000, delta: 10_000, png: png)
    }

    private func png(width: Int, height: Int, rows: [[UInt8]]) -> [UInt8] {
        var ihdr = be32(UInt32(width)) + be32(UInt32(height))
        ihdr.append(contentsOf: [16, 0, 0, 0, 0])
        var body: [UInt8] = []
        for row in rows { body.append(contentsOf: row) }
        let idat = zlibStore(body)
        var out: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        out.append(contentsOf: chunk("IHDR", ihdr))
        out.append(contentsOf: chunk("IDAT", idat))
        out.append(contentsOf: chunk("IEND", []))
        return out
    }

    private func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
        let kind = Array(type.utf8)
        var out = be32(UInt32(data.count))
        out.append(contentsOf: kind)
        out.append(contentsOf: data)
        out.append(contentsOf: be32(pngCRC(type: kind, data: data[...])) )
        return out
    }

    private func zlibStore(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0x01, 0x01]
        let n = UInt16(data.count)
        out.append(UInt8(n & 0xff))
        out.append(UInt8(n >> 8))
        let nlen = ~n
        out.append(UInt8(nlen & 0xff))
        out.append(UInt8(nlen >> 8))
        out.append(contentsOf: data)
        let sum = adler32(data)
        out.append(UInt8((sum >> 24) & 0xff))
        out.append(UInt8((sum >> 16) & 0xff))
        out.append(UInt8((sum >> 8) & 0xff))
        out.append(UInt8(sum & 0xff))
        return out
    }

    private func adler32(_ data: [UInt8]) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return b << 16 | a
    }

    private func grib(width: Int, height: Int, lat0: Int, lon0: Int, delta: Int, png: [UInt8]) -> [UInt8] {
        let s1 = section(1, count: 21) { b in
            b[11] = 3
            put16(&b, 12, 2026)
            b[14] = 12; b[15] = 16; b[16] = 0; b[17] = 0; b[18] = 41
        }
        let s3 = section(3, count: 72) { b in
            put32(&b, 6, UInt32(width * height))
            put32(&b, 30, UInt32(width))
            put32(&b, 34, UInt32(height))
            put32(&b, 46, UInt32(bitPattern: Int32(lat0)))
            put32(&b, 50, UInt32(bitPattern: Int32(lon0)))
            put32(&b, 63, UInt32(delta))
            put32(&b, 67, UInt32(delta))
        }
        let s4 = section(4, count: 34) { b in
            b[9] = 10
        }
        let s5 = section(5, count: 21) { b in
            put32(&b, 5, UInt32(width * height))
            put16(&b, 9, 41)
            b[11] = 0xC6; b[12] = 0x1C; b[13] = 0x18; b[14] = 0x00
            put16(&b, 17, 1)
            b[19] = 16
        }
        let s6 = section(6, count: 6) { b in b[5] = 255 }
        var s7 = be32(UInt32(5 + png.count))
        s7.append(7)
        s7.append(contentsOf: png)
        var message = Array("GRIB".utf8) + [0, 0, 209, 2]
        let total = 16 + s1.count + s3.count + s4.count + s5.count + s6.count + s7.count + 4
        message.append(contentsOf: be64(UInt64(total)))
        message.append(contentsOf: s1)
        message.append(contentsOf: s3)
        message.append(contentsOf: s4)
        message.append(contentsOf: s5)
        message.append(contentsOf: s6)
        message.append(contentsOf: s7)
        message.append(contentsOf: Array("7777".utf8))
        return message
    }

    private func section(_ number: UInt8, count: Int, fill: (inout [UInt8]) -> Void) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: count)
        put32(&b, 0, UInt32(count))
        b[4] = number
        fill(&b)
        return b
    }

    private func put16(_ b: inout [UInt8], _ i: Int, _ v: UInt16) {
        b[i] = UInt8(v >> 8); b[i + 1] = UInt8(v & 0xff)
    }

    private func put32(_ b: inout [UInt8], _ i: Int, _ v: UInt32) {
        b[i] = UInt8((v >> 24) & 0xff); b[i + 1] = UInt8((v >> 16) & 0xff)
        b[i + 2] = UInt8((v >> 8) & 0xff); b[i + 3] = UInt8(v & 0xff)
    }

    private func be32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
    }

    private func be64(_ v: UInt64) -> [UInt8] {
        be32(UInt32(v >> 32)) + be32(UInt32(v & 0xffff_ffff))
    }

    private func opaque(_ raster: Level2Raster) -> Int {
        var n = 0
        var i = 3
        while i < raster.rgba.count {
            if raster.rgba[i] > 0 { n += 1 }
            i += 4
        }
        return n
    }

    private func blockify(_ raster: Level2Raster, factor: Int) -> Level2Raster {
        var out = raster
        let w = raster.width, h = raster.height
        for y in stride(from: 0, to: h, by: factor) {
            for x in stride(from: 0, to: w, by: factor) {
                var best = 0
                var color = (UInt8(0), UInt8(0), UInt8(0), UInt8(0))
                for dy in 0..<factor where y + dy < h {
                    for dx in 0..<factor where x + dx < w {
                        let i = ((y + dy) * w + (x + dx)) * 4
                        if Int(raster.rgba[i + 3]) > best {
                            best = Int(raster.rgba[i + 3])
                            color = (raster.rgba[i], raster.rgba[i + 1], raster.rgba[i + 2], raster.rgba[i + 3])
                        }
                    }
                }
                for dy in 0..<factor where y + dy < h {
                    for dx in 0..<factor where x + dx < w {
                        let i = ((y + dy) * w + (x + dx)) * 4
                        out.rgba[i] = color.0
                        out.rgba[i + 1] = color.1
                        out.rgba[i + 2] = color.2
                        out.rgba[i + 3] = color.3
                    }
                }
            }
        }
        return out
    }

    private func writePPM(_ raster: Level2Raster, _ path: String) {
        var data = Data("P6\n\(raster.width) \(raster.height)\n255\n".utf8)
        var i = 0
        while i < raster.rgba.count {
            let a = Int(raster.rgba[i + 3])
            data.append(UInt8(Int(raster.rgba[i]) * a / 255))
            data.append(UInt8(Int(raster.rgba[i + 1]) * a / 255))
            data.append(UInt8(Int(raster.rgba[i + 2]) * a / 255))
            i += 4
        }
        try? data.write(to: URL(fileURLWithPath: path))
    }
}

private extension DateComponents {
    static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> TimeInterval {
        var parts = DateComponents()
        parts.calendar = Calendar(identifier: .gregorian)
        parts.timeZone = TimeZone(identifier: "UTC")
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = hour
        parts.minute = minute
        parts.second = second
        return parts.date?.timeIntervalSince1970 ?? -1
    }
}
