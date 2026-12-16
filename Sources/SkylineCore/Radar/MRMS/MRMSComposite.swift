import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// NOAA MRMS MergedReflectivityQCComposite, the CONUS national reflectivity source.
///
/// This is not the PrecipFlag product. PrecipFlag stays category 6, 8-bit, reference −3.
/// This product is category 10, a 16-bit PNG, reference −9990. `PrecipFlagDecoder` is not
/// loosened to accept it. The 7000×3500 bitmap is never stored: echoes are runs of tenths of a dBZ.
public enum MRMSCatalog {
    /// Already on `HTTPClient.KnownHosts`, so the fetch uses that client. No new host list.
    public static let host = "noaa-mrms-pds.s3.amazonaws.com"
    public static let product = "MergedReflectivityQCComposite_00.50"
    public static let prefix = "CONUS/\(product)/"

    public struct Volume: Hashable, Sendable {
        public var key: String
        public var time: Date
    }

    /// `…/MRMS_MergedReflectivityQCComposite_00.50_YYYYMMDD-HHMMSS.grib2.gz`. Rejects `..`.
    public static func parseKey(_ key: String) -> Volume? {
        guard !key.contains(".."), !key.hasPrefix("/"), key.hasPrefix(prefix), key.hasSuffix(".grib2.gz") else { return nil }
        let name = key.split(separator: "/").last.map(String.init) ?? ""
        let stampEnd = name.index(name.endIndex, offsetBy: -".grib2.gz".count)
        guard name.distance(from: name.startIndex, to: stampEnd) >= 15 else { return nil }
        let stampStart = name.index(stampEnd, offsetBy: -15)
        guard let time = date(String(name[stampStart..<stampEnd])) else { return nil }
        return Volume(key: key, time: time)
    }

    /// Closest file within `tolerance`. A file is used once. IEM frames are 5 minutes; MRMS is about 2.
    public static func match(times: [Date], volumes: [Volume], tolerance: TimeInterval = 180) -> [Date: Volume] {
        var used: Set<String> = []
        var out: [Date: Volume] = [:]
        for time in times {
            let best = volumes
                .filter { !used.contains($0.key) && abs($0.time.timeIntervalSince(time)) <= tolerance }
                .min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
            guard let best else { continue }
            used.insert(best.key)
            out[time] = best
        }
        return out
    }

    static func date(_ stamp: String) -> Date? {
        guard stamp.count == 15, stamp[stamp.index(stamp.startIndex, offsetBy: 8)] == "-" else { return nil }
        func n(_ from: Int, _ count: Int) -> Int? {
            let start = stamp.index(stamp.startIndex, offsetBy: from)
            return Int(stamp[start..<stamp.index(start, offsetBy: count)])
        }
        guard let year = n(0, 4), let month = n(4, 2), let day = n(6, 2),
              let hour = n(9, 2), let minute = n(11, 2), let second = n(13, 2) else { return nil }
        var parts = DateComponents()
        parts.calendar = Calendar(identifier: .gregorian)
        parts.timeZone = TimeZone(identifier: "UTC")
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = hour
        parts.minute = minute
        parts.second = second
        return parts.date
    }
}

/// One CONUS composite. Echo runs only; missing cells (no echo, outside the domain) are the gaps.
public struct MRMSField: Sendable {
    public let valid: Date
    public let spec: PrecipGridSpec
    let rowStart: [UInt32]
    let runStart: [UInt16]
    let runEnd: [UInt16]
    let runTenths: [Int16]

    public var runCount: Int { runTenths.count }

    /// Bytes kept for the field. The gzip, the GRIB, and the inflated PNG are not retained.
    public var heldBytes: Int {
        rowStart.count * MemoryLayout<UInt32>.stride
            + runStart.count * MemoryLayout<UInt16>.stride
            + runEnd.count * MemoryLayout<UInt16>.stride
            + runTenths.count * MemoryLayout<Int16>.stride
    }

    /// Nearest 0.01° cell, in dBZ. Nil outside the grid and where the product has no echo.
    public func reflectivity(latitude: Double, longitude: Double) -> Double? {
        guard let index = gridIndex(latitude: latitude, longitude: longitude),
              let tenths = tenths(row: index.row, col: index.col) else { return nil }
        return Double(tenths) / 10
    }

    func gridIndex(latitude: Double, longitude: Double) -> (row: Int, col: Int)? {
        guard latitude.isFinite, longitude.isFinite else { return nil }
        let row = ((spec.lat0 - latitude) / spec.delta).rounded(.toNearestOrEven)
        let col = ((longitude - spec.lon0) / spec.delta).rounded(.toNearestOrEven)
        guard row.isFinite, col.isFinite else { return nil }
        let r = Int(row), c = Int(col)
        guard r >= 0, r < spec.height, c >= 0, c < spec.width else { return nil }
        return (r, c)
    }

    func tenths(row: Int, col: Int) -> Int16? {
        guard row >= 0, row < spec.height, col >= 0, col < spec.width else { return nil }
        var lo = Int(rowStart[row])
        let end = Int(rowStart[row + 1])
        var hi = end
        while lo < hi {
            let mid = (lo + hi) / 2
            if Int(runEnd[mid]) <= col { lo = mid + 1 } else { hi = mid }
        }
        guard lo < end, Int(runStart[lo]) <= col else { return nil }
        return runTenths[lo]
    }
}

public enum MRMSDecoder {
    /// A real CONUS volume is about 1.5–1.8 million echo runs. Above this, keep the IEM composite.
    public static let maxRuns = 2_500_000
    /// Sample 0 and anything below the N0B legend (−32 dBZ) is no echo.
    static let missingBelowTenths = -320
    static let maxTenths = 960

    public static func decode(_ data: Data) -> MRMSField? {
        let bytes = [UInt8](data)
        let grib: [UInt8]
        if bytes.count >= 2, bytes[0] == 0x1f, bytes[1] == 0x8b {
            guard let inflated = MRMSZlib.inflate(bytes, limit: 8 << 20) else { return nil }
            grib = inflated
        } else {
            grib = bytes
        }
        return decodeGRIB(grib)
    }

    static func decodeGRIB(_ data: [UInt8]) -> MRMSField? {
        guard data.count >= 16, data[0] == 0x47, data[1] == 0x52, data[2] == 0x49, data[3] == 0x42,
              data[6] == 209, data[7] == 2 else { return nil }
        guard readU64(data, 8) == UInt64(data.count) else { return nil }
        var pos = 16
        var sections: [Int: ArraySlice<UInt8>] = [:]
        for number in [1, 3, 4, 5, 6, 7] {
            guard data.count - pos >= 5 else { return nil }
            let length = readU32(data, pos)
            guard length >= 5, UInt64(length) <= UInt64(data.count - pos), data[pos + 4] == UInt8(number) else { return nil }
            let lengthInt = Int(length)
            sections[number] = data[pos..<(pos + lengthInt)]
            pos += lengthInt
        }
        guard pos + 4 == data.count, data[pos] == 0x37, data[pos + 1] == 0x37, data[pos + 2] == 0x37, data[pos + 3] == 0x37,
              let s1 = sections[1], let s3 = sections[3], let s4 = sections[4], let s5 = sections[5],
              let s6 = sections[6], let s7 = sections[7] else { return nil }
        guard let valid = identification(s1), let spec = grid(s3), product(s4), packing(s5, spec: spec),
              s6.count == 6, s6[s6.startIndex + 5] == 255, s7.count >= 5 else { return nil }
        let png = Array(s7.dropFirst(5))
        guard let runs = MRMSPNG.decode(png, spec: spec, maxRuns: maxRuns) else { return nil }
        return MRMSField(valid: valid, spec: spec, rowStart: runs.rowStart, runStart: runs.runStart,
                         runEnd: runs.runEnd, runTenths: runs.runTenths)
    }

    /// Tenths of a dBZ from a 16-bit sample. `nil` is no echo (not stored).
    static func tenths(sample: UInt16) -> Int16? {
        if sample == 0 { return nil }
        let value = Int(sample) - 9990
        guard value >= missingBelowTenths, value <= maxTenths else { return nil }
        return Int16(value)
    }

    private static func identification(_ raw: ArraySlice<UInt8>) -> Date? {
        let b = Array(raw)
        guard b.count >= 21, b[11] == 3 else { return nil }
        let year = Int(u16(b, 12))
        var parts = DateComponents()
        parts.calendar = Calendar(identifier: .gregorian)
        parts.timeZone = TimeZone(identifier: "UTC")
        parts.year = year
        parts.month = Int(b[14])
        parts.day = Int(b[15])
        parts.hour = Int(b[16])
        parts.minute = Int(b[17])
        parts.second = Int(b[18])
        return parts.date
    }

    private static func grid(_ raw: ArraySlice<UInt8>) -> PrecipGridSpec? {
        let b = Array(raw)
        guard b.count >= 72, u16(b, 12) == 0 else { return nil }
        let width = Int(readU32(b, 30)), height = Int(readU32(b, 34))
        guard width > 0, height > 0, width <= PrecipGridSpec.production.width,
              height <= PrecipGridSpec.production.height,
              width * height <= PrecipGridSpec.production.pointCount,
              readU32(b, 6) == UInt32(width * height), b[71] == 0 else { return nil }
        let lat0 = Double(i32(b, 46)) / 1_000_000
        var lon0 = Double(i32(b, 50)) / 1_000_000
        if lon0 > 180 { lon0 -= 360 }
        let delta = Double(readU32(b, 63)) / 1_000_000
        let deltaY = Double(readU32(b, 67)) / 1_000_000
        guard delta > 0, delta == deltaY else { return nil }
        return PrecipGridSpec(width: width, height: height, lat0: lat0, lon0: lon0, delta: delta)
    }

    /// Template 4.0, category 10 number 0, analysis (forecast time 0). Not PrecipFlag's category 6.
    private static func product(_ raw: ArraySlice<UInt8>) -> Bool {
        let b = Array(raw)
        guard b.count >= 23, u16(b, 7) == 0 else { return false }
        return b[9] == 10 && b[10] == 0 && readU32(b, 18) == 0
    }

    /// Template 5.41, 16-bit, reference exactly −9990 (bytes C6 1C 18 00).
    /// Binary scale 0 and decimal scale 1: dBZ = (sample − 9990) / 10. Sample 0 is outside the domain.
    private static func packing(_ raw: ArraySlice<UInt8>, spec: PrecipGridSpec) -> Bool {
        let b = Array(raw)
        guard b.count >= 21, readU32(b, 5) == UInt32(spec.pointCount), u16(b, 9) == 41 else { return false }
        guard b[11] == 0xC6, b[12] == 0x1C, b[13] == 0x18, b[14] == 0x00 else { return false }
        return i16(b, 15) == 0 && i16(b, 17) == 1 && b[19] == 16
    }
}

/// 16-bit grayscale PNG. Bytes per pixel is 2: a "Sub" filter looks two bytes back, not one.
enum MRMSPNG {
    struct Runs {
        var rowStart: [UInt32]
        var runStart: [UInt16]
        var runEnd: [UInt16]
        var runTenths: [Int16]
    }

    static func decode(_ png: [UInt8], spec: PrecipGridSpec, maxRuns: Int) -> Runs? {
        guard let idat = chunks(png, spec: spec) else { return nil }
        let rowBytes = 1 + spec.width * 2
        let expected = spec.height * rowBytes
        var pump = RowPump(spec: spec, maxRuns: maxRuns)
        let ok = MRMSZlib.inflate(idat, limit: expected) { chunk in
            pump.feed(chunk)
        }
        guard ok, pump.finish(expectedBytes: expected) else { return nil }
        return pump.runs
    }

    /// IHDR must be 16-bit grayscale, and the dimensions must match section 3. IDAT CRC is checked.
    private static func chunks(_ png: [UInt8], spec: PrecipGridSpec) -> [UInt8]? {
        let sig: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        guard png.count >= sig.count + 8 + 13 + 4, png.starts(with: sig) else { return nil }
        var pos = sig.count
        var idat: [UInt8] = []
        var sawIHDR = false
        while pos + 12 <= png.count {
            let length = Int(readU32(png, pos))
            guard length >= 0, pos + 12 + length <= png.count else { return nil }
            let type = Array(png[(pos + 4)..<(pos + 8)])
            let dataStart = pos + 8
            let dataEnd = dataStart + length
            let crc = readU32(png, dataEnd)
            guard pngCRC(type: type, data: png[dataStart..<dataEnd]) == crc else { return nil }
            if type == Array("IHDR".utf8) {
                guard length == 13, readU32(png, dataStart) == UInt32(spec.width),
                      readU32(png, dataStart + 4) == UInt32(spec.height),
                      png[dataStart + 8] == 16, png[dataStart + 9] == 0,
                      png[dataStart + 10] == 0, png[dataStart + 11] == 0, png[dataStart + 12] == 0 else { return nil }
                sawIHDR = true
            } else if type == Array("IDAT".utf8) {
                idat.append(contentsOf: png[dataStart..<dataEnd])
            } else if type == Array("IEND".utf8) {
                break
            }
            pos = dataEnd + 4
        }
        guard sawIHDR, !idat.isEmpty else { return nil }
        return idat
    }

    private struct RowPump {
        let spec: PrecipGridSpec
        let rowBytes: Int
        var partial: [UInt8] = []
        var previous: [UInt8]
        var current: [UInt8]
        var rows = 0
        var consumed = 0
        var builder: RunBuilder
        var failed = false

        init(spec: PrecipGridSpec, maxRuns: Int) {
            self.spec = spec
            rowBytes = 1 + spec.width * 2
            previous = [UInt8](repeating: 0, count: spec.width * 2)
            current = [UInt8](repeating: 0, count: spec.width * 2)
            builder = RunBuilder(width: spec.width, height: spec.height, cap: maxRuns)
        }

        mutating func feed(_ chunk: UnsafeBufferPointer<UInt8>) -> Bool {
            guard !failed else { return false }
            var i = 0
            while i < chunk.count {
                let need = rowBytes - partial.count
                let take = min(need, chunk.count - i)
                partial.append(contentsOf: chunk[i..<(i + take)])
                i += take
                consumed += take
                if partial.count == rowBytes {
                    if !commit() { failed = true; return false }
                    partial.removeAll(keepingCapacity: true)
                }
            }
            return true
        }

        mutating func finish(expectedBytes: Int) -> Bool {
            !failed && rows == spec.height && partial.isEmpty && consumed == expectedBytes && builder.finished
        }

        var runs: Runs {
            Runs(rowStart: builder.rowStart, runStart: builder.runStart, runEnd: builder.runEnd, runTenths: builder.runTenths)
        }

        private mutating func commit() -> Bool {
            let filter = partial[0]
            guard filter <= 4 else { return false }
            let bpp = 2
            for i in 0..<current.count {
                let raw = partial[i + 1]
                let left: UInt8 = i >= bpp ? current[i - bpp] : 0
                let up = previous[i]
                let upLeft: UInt8 = i >= bpp ? previous[i - bpp] : 0
                switch filter {
                case 0: current[i] = raw
                case 1: current[i] = raw &+ left
                case 2: current[i] = raw &+ up
                case 3: current[i] = raw &+ UInt8((Int(left) + Int(up)) / 2)
                default: current[i] = raw &+ paeth(left, up, upLeft)
                }
            }
            var samples = [UInt16](repeating: 0, count: spec.width)
            for col in 0..<spec.width {
                let o = col * 2
                samples[col] = UInt16(current[o]) << 8 | UInt16(current[o + 1])
            }
            guard builder.add(samples) else { return false }
            previous = current
            rows += 1
            return true
        }
    }

    private struct RunBuilder {
        let width: Int
        let height: Int
        let cap: Int
        var rowStart: [UInt32]
        var runStart: [UInt16] = []
        var runEnd: [UInt16] = []
        var runTenths: [Int16] = []
        var rows = 0
        var failed = false

        init(width: Int, height: Int, cap: Int) {
            self.width = width
            self.height = height
            self.cap = cap
            rowStart = [0]
            rowStart.reserveCapacity(height + 1)
        }

        var finished: Bool { !failed && rows == height }

        mutating func add(_ samples: [UInt16]) -> Bool {
            guard samples.count == width, rows < height else { return false }
            var open: Int16?
            var start = 0
            for col in 0..<width {
                let value = MRMSDecoder.tenths(sample: samples[col])
                if value == open {
                    continue
                }
                if let open { close(start: start, end: col, tenths: open) }
                open = value
                start = col
                if runTenths.count > cap { failed = true; return false }
            }
            if let open { close(start: start, end: width, tenths: open) }
            if runTenths.count > cap { failed = true; return false }
            rowStart.append(UInt32(runTenths.count))
            rows += 1
            return !failed
        }

        private mutating func close(start: Int, end: Int, tenths: Int16) {
            guard end > start else { return }
            runStart.append(UInt16(start))
            runEnd.append(UInt16(end))
            runTenths.append(tenths)
        }
    }

    private static func paeth(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        let p = Int(a) + Int(b) - Int(c)
        let pa = abs(p - Int(a)), pb = abs(p - Int(b)), pc = abs(p - Int(c))
        if pa <= pb, pa <= pc { return a }
        if pb <= pc { return b }
        return c
    }
}

/// Visible-window raster. One pixel per 0.01° cell until `maxSide`. Raw is the nearest cell.
/// `smooth` bilinear-samples the four surrounding cells (the slider above Raw).
public enum MRMSRasterizer {
    public static func render(field: MRMSField, north: Double, west: Double, south: Double, east: Double,
                              precip: PrecipFlagField? = nil, maxSide: Int = 768, smooth: Bool = false) -> Level2Raster? {
        guard north > south, east > west, maxSide > 0, north.isFinite, south.isFinite, east.isFinite, west.isFinite else { return nil }
        let x0 = Level2Mercator.x(longitude: west)
        let x1 = Level2Mercator.x(longitude: east)
        let y0 = Level2Mercator.y(latitude: north)
        let y1 = Level2Mercator.y(latitude: south)
        guard x1 > x0, y1 > y0 else { return nil }
        let worldPerCell = field.spec.delta / 360 * TileMath.worldSize
        guard worldPerCell.isFinite, worldPerCell > 0 else { return nil }
        let rawWidth = ((x1 - x0) / worldPerCell).rounded(.up)
        let rawHeight = ((y1 - y0) / worldPerCell).rounded(.up)
        guard rawWidth.isFinite, rawHeight.isFinite, rawWidth < 100_000, rawHeight < 100_000 else { return nil }
        var width = max(1, Int(rawWidth))
        var height = max(1, Int(rawHeight))
        if smooth { width *= 4; height *= 4 }
        if width > maxSide || height > maxSide {
            let scale = Double(maxSide) / Double(max(width, height))
            width = max(1, Int((Double(width) * scale).rounded()))
            height = max(1, Int((Double(height) * scale).rounded()))
        }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let stepX = (x1 - x0) / Double(width)
        let stepY = (y1 - y0) / Double(height)
        if smooth {
            fillSmooth(&rgba, field: field, precip: precip, width: width, height: height, x0: x0, y0: y0, stepX: stepX, stepY: stepY)
        } else {
            fillNearest(&rgba, field: field, precip: precip, width: width, height: height, x0: x0, y0: y0, stepX: stepX, stepY: stepY)
        }
        return Level2Raster(width: width, height: height, rgba: rgba, mapX: x0, mapY: y0, mapWidth: x1 - x0, mapHeight: y1 - y0)
    }

    private static func fillNearest(_ rgba: inout [UInt8], field: MRMSField, precip: PrecipFlagField?,
                                    width: Int, height: Int, x0: Double, y0: Double, stepX: Double, stepY: Double) {
        var cols = [Int](repeating: -1, count: width)
        for px in 0..<width {
            let lon = Level2Mercator.longitude(x: x0 + (Double(px) + 0.5) * stepX)
            cols[px] = Int(((lon - field.spec.lon0) / field.spec.delta).rounded(.toNearestOrEven))
        }
        for py in 0..<height {
            let lat = Level2Mercator.latitude(y: y0 + (Double(py) + 0.5) * stepY)
            let row = Int(((field.spec.lat0 - lat) / field.spec.delta).rounded(.toNearestOrEven))
            guard row >= 0, row < field.spec.height else { continue }
            var run = Int(field.rowStart[row])
            let end = Int(field.rowStart[row + 1])
            for px in 0..<width {
                let col = cols[px]
                guard col >= 0, col < field.spec.width else { continue }
                while run < end, Int(field.runEnd[run]) <= col { run += 1 }
                guard run < end, Int(field.runStart[run]) <= col else { continue }
                paint(&rgba, index: (py * width + px) * 4, tenths: field.runTenths[run],
                      latitude: lat, longitude: Level2Mercator.longitude(x: x0 + (Double(px) + 0.5) * stepX), precip: precip)
            }
        }
    }

    private static func fillSmooth(_ rgba: inout [UInt8], field: MRMSField, precip: PrecipFlagField?,
                                   width: Int, height: Int, x0: Double, y0: Double, stepX: Double, stepY: Double) {
        for py in 0..<height {
            let lat = Level2Mercator.latitude(y: y0 + (Double(py) + 0.5) * stepY)
            let rowF = (field.spec.lat0 - lat) / field.spec.delta
            let r0 = Int(floor(rowF))
            let fy = rowF - Double(r0)
            for px in 0..<width {
                let lon = Level2Mercator.longitude(x: x0 + (Double(px) + 0.5) * stepX)
                let colF = (lon - field.spec.lon0) / field.spec.delta
                let c0 = Int(floor(colF))
                let fx = colF - Double(c0)
                var acc = 0.0
                var weight = 0.0
                for (row, wy) in [(r0, 1 - fy), (r0 + 1, fy)] {
                    for (col, wx) in [(c0, 1 - fx), (c0 + 1, fx)] {
                        guard let tenths = field.tenths(row: row, col: col) else { continue }
                        let w = wy * wx
                        acc += Double(tenths) / 10 * w
                        weight += w
                    }
                }
                guard weight > 0 else { continue }
                let dbz = acc / weight
                let cls = precip?.sample(latitude: lat, longitude: lon) ?? 0
                let c = Level2Paint.color(dbz: dbz, precipClass: cls)
                let i = (py * width + px) * 4
                rgba[i] = c.0
                rgba[i + 1] = c.1
                rgba[i + 2] = c.2
                rgba[i + 3] = c.3
            }
        }
    }

    private static func paint(_ rgba: inout [UInt8], index: Int, tenths: Int16, latitude: Double, longitude: Double, precip: PrecipFlagField?) {
        let cls = precip?.sample(latitude: latitude, longitude: longitude) ?? 0
        let c = Level2Paint.color(dbz: Double(tenths) / 10, precipClass: cls)
        rgba[index] = c.0
        rgba[index + 1] = c.1
        rgba[index + 2] = c.2
        rgba[index + 3] = c.3
    }
}

/// libz, loaded at runtime so Package.swift stays unchanged.
enum MRMSZlib {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var ready = false
        var unavailable = false
        var inflateInit2: InitFn?
        var inflate: InflateFn?
        var inflateEnd: EndFn?

        typealias InitFn = @convention(c) (UnsafeMutableRawPointer, Int32, UnsafePointer<CChar>?, Int32) -> Int32
        typealias InflateFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
        typealias EndFn = @convention(c) (UnsafeMutableRawPointer) -> Int32

        func open() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if ready { return true }
            if unavailable { return false }
            let names = ["libz.so.1", "libz.dylib", "/usr/lib/libz.dylib", "/usr/lib/libz.1.dylib"]
            for name in names {
                guard let handle = dlopen(name, RTLD_NOW),
                      let initSym = dlsym(handle, "inflateInit2_"),
                      let inflateSym = dlsym(handle, "inflate"),
                      let endSym = dlsym(handle, "inflateEnd") else { continue }
                inflateInit2 = unsafeBitCast(initSym, to: InitFn.self)
                inflate = unsafeBitCast(inflateSym, to: InflateFn.self)
                inflateEnd = unsafeBitCast(endSym, to: EndFn.self)
                ready = true
                return true
            }
            unavailable = true
            return false
        }
    }

    private static let box = Box()
    /// LP64 `z_stream` (Linux x86_64 and macOS). next_in 0, avail_in 8, total_in 16, next_out 24, avail_out 32.
    private static let streamBytes = 112
    private static let windowBits: Int32 = 15 + 32

    static func inflate(_ src: [UInt8], limit: Int) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(min(limit, max(src.count * 2, 64)))
        let ok = inflate(src, limit: limit) { chunk in
            if out.count + chunk.count > limit { return false }
            out.append(contentsOf: chunk)
            return true
        }
        return ok ? out : nil
    }

    static func inflate(_ src: [UInt8], limit: Int, consume: (UnsafeBufferPointer<UInt8>) -> Bool) -> Bool {
        guard box.open(), !src.isEmpty, limit > 0, let initFn = box.inflateInit2, let inflateFn = box.inflate,
              let endFn = box.inflateEnd else { return false }
        let stream = UnsafeMutableRawPointer.allocate(byteCount: streamBytes, alignment: 8)
        defer { stream.deallocate() }
        stream.initializeMemory(as: UInt8.self, repeating: 0, count: streamBytes)
        let version = Array("1.2.11".utf8CString)
        let opened = version.withUnsafeBufferPointer { initFn(stream, windowBits, $0.baseAddress, Int32(streamBytes)) }
        guard opened == 0 else { return false }
        defer { _ = endFn(stream) }
        var produced = 0
        let ok: Bool = src.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress, src.count <= Int(UInt32.max) else { return false }
            stream.storeBytes(of: base, toByteOffset: 0, as: UnsafePointer<UInt8>?.self)
            stream.storeBytes(of: UInt32(src.count), toByteOffset: 8, as: UInt32.self)
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let chunkCount = chunk.count
            while true {
                let rc: Int32 = chunk.withUnsafeMutableBytes { outRaw in
                    guard let outBase = outRaw.bindMemory(to: UInt8.self).baseAddress else { return -2 }
                    stream.storeBytes(of: outBase, toByteOffset: 24, as: UnsafeMutablePointer<UInt8>?.self)
                    stream.storeBytes(of: UInt32(chunkCount), toByteOffset: 32, as: UInt32.self)
                    return inflateFn(stream, 4) // Z_FINISH: the whole buffer is already in next_in
                }
                let avail = stream.load(fromByteOffset: 32, as: UInt32.self)
                let n = chunk.count - Int(avail)
                if n > 0 {
                    produced += n
                    if produced > limit { return false }
                    let accepted = chunk.withUnsafeBufferPointer { consume(UnsafeBufferPointer(rebasing: $0.prefix(n))) }
                    if !accepted { return false }
                }
                if rc == 1 { return true } // Z_STREAM_END
                if rc == 0 || (rc == -5 && n > 0) { continue } // Z_OK, or Z_BUF_ERROR with output left
                return false
            }
        }
        return ok
    }
}

private func readU32(_ b: [UInt8], _ i: Int) -> UInt32 {
    UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
}

private func readU64(_ b: [UInt8], _ i: Int) -> UInt64 {
    UInt64(readU32(b, i)) << 32 | UInt64(readU32(b, i + 4))
}

private func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) << 8 | UInt16(b[i + 1]) }

private func i16(_ b: [UInt8], _ i: Int) -> Int16 { Int16(bitPattern: u16(b, i)) }

private func i32(_ b: [UInt8], _ i: Int) -> Int32 { Int32(bitPattern: readU32(b, i)) }

func pngCRC(type: [UInt8], data: ArraySlice<UInt8>) -> UInt32 {
    var c: UInt32 = 0xffff_ffff
    for byte in type {
        c = pngCRCStep(c, byte)
    }
    for byte in data {
        c = pngCRCStep(c, byte)
    }
    return c ^ 0xffff_ffff
}

private func pngCRCStep(_ crc: UInt32, _ byte: UInt8) -> UInt32 {
    var c = crc ^ UInt32(byte)
    for _ in 0..<8 {
        c = (c & 1) != 0 ? (c >> 1) ^ 0xedb8_8320 : c >> 1
    }
    return c
}
