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
/// loosened to accept it. The 7000×3500 bitmap is never stored: only the echo that can be drawn is, each
/// row in whichever of three packings is smallest (`MRMSField`).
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

/// One CONUS composite. Only echo is stored; missing cells (no echo, outside the domain, or too weak to draw) are
/// the gaps.
///
/// A row is a list of segments, left to right, and is stored the smallest of three ways:
/// - runs: a segment is one value repeated. 6 bytes a run. Smallest for a few flat patches.
/// - narrow: a segment is a stretch of touching echo cells, one byte a cell (the value in half-dBZ steps, which is
///   what the product sends). 4 bytes a stretch and 1 a cell.
/// - wide: the same with two bytes a cell, for a row that holds a value off the half-dBZ step.
///
/// Textured rain is close to one run per cell, so runs alone cost 6 bytes a cell there. A busy volume measured
/// 21 MB as runs and 4.3 MB packed this way; a quiet one 4.8 MB and 1.1 MB.
public struct MRMSField: Sendable {
    enum Packing {
        static let runs: UInt8 = 0
        static let wide: UInt8 = 1
        static let narrow: UInt8 = 2
        /// A narrow cell is its value in tenths of a dBZ divided by this.
        static let narrowStep: Int16 = 5
    }

    public let valid: Date
    public let spec: PrecipGridSpec
    /// Stretches of one repeated value that the decoder kept, however the rows are packed.
    public let runCount: Int
    /// Bytes kept for the field: what its arrays have allocated, which is what the process pays for, not just what
    /// they use. The gzip, the GRIB, and the inflated PNG are not retained.
    public let heldBytes: Int
    /// `rowStart[row]` is the row's first segment. `rowStart[height]` is the segment count.
    let rowStart: [UInt32]
    /// Where the row's values begin: in `wide` for runs and wide rows, in `narrow` for narrow rows.
    let rowValue: [UInt32]
    /// `Packing` of each row.
    let rowPacking: [UInt8]
    let segStart: [UInt16]
    let segEnd: [UInt16]
    let wide: [Int16]
    let narrow: [UInt8]

    init(valid: Date, spec: PrecipGridSpec, runCount: Int, rowStart: [UInt32], rowValue: [UInt32], rowPacking: [UInt8],
         segStart: [UInt16], segEnd: [UInt16], wide: [Int16], narrow: [UInt8]) {
        self.valid = valid
        self.spec = spec
        self.runCount = runCount
        self.rowStart = rowStart
        self.rowValue = rowValue
        self.rowPacking = rowPacking
        self.segStart = segStart
        self.segEnd = segEnd
        self.wide = wide
        self.narrow = narrow
        heldBytes = rowStart.capacity * MemoryLayout<UInt32>.stride
            + rowValue.capacity * MemoryLayout<UInt32>.stride
            + rowPacking.capacity * MemoryLayout<UInt8>.stride
            + segStart.capacity * MemoryLayout<UInt16>.stride
            + segEnd.capacity * MemoryLayout<UInt16>.stride
            + wide.capacity * MemoryLayout<Int16>.stride
            + narrow.capacity * MemoryLayout<UInt8>.stride
    }

    /// Every row as runs, exactly as given: nothing is dropped and nothing is packed. The decoder doesn't build its
    /// fields this way. It is what a field was before rows were packed, kept to check the packed one against.
    init(valid: Date, spec: PrecipGridSpec, rowStart: [UInt32], runStart: [UInt16], runEnd: [UInt16], runTenths: [Int16]) {
        let rows = max(rowStart.count - 1, 0)
        self.init(valid: valid, spec: spec, runCount: runTenths.count, rowStart: rowStart,
                  rowValue: Array(rowStart.prefix(rows)), rowPacking: [UInt8](repeating: Packing.runs, count: rows),
                  segStart: runStart, segEnd: runEnd, wide: runTenths, narrow: [])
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
        let first = Int(rowStart[row])
        var lo = first
        let end = Int(rowStart[row + 1])
        var hi = end
        while lo < hi {
            let mid = (lo + hi) / 2
            if Int(segEnd[mid]) <= col { lo = mid + 1 } else { hi = mid }
        }
        guard lo < end, Int(segStart[lo]) <= col else { return nil }
        let packing = rowPacking[row]
        if packing == Packing.runs { return wide[Int(rowValue[row]) + lo - first] }
        // A stretch's cells follow those of the stretches before it. A lookup is rare (nine for a pin), so they
        // are counted here instead of being stored for every stretch.
        var cell = Int(rowValue[row]) + col - Int(segStart[lo])
        for seg in first..<lo { cell += Int(segEnd[seg]) - Int(segStart[seg]) }
        return packing == Packing.narrow ? Int16(narrow[cell]) * Packing.narrowStep : wide[cell]
    }

    /// Writes the echo of `row` between columns `c0` and `c1`, both included, into `out`, whose first cell is column
    /// `c0`. A cell with no echo, or with less than `floor`, is left as it was. Returns whether any cell was written.
    ///
    /// The painter's inner loop. A packed row is a copy per stretch, which is less work than a run per cell.
    @inline(__always)
    func copyRow(_ row: Int, from c0: Int, through c1: Int, floor: Int16, into out: UnsafeMutablePointer<Int16>) -> Bool {
        let first = Int(rowStart[row]), end = Int(rowStart[row + 1])
        guard first < end else { return false }
        let limit = c1 + 1
        var any = false
        let packing = rowPacking[row]
        if packing == Packing.runs {
            let value = Int(rowValue[row]) - first
            for seg in first..<end {
                let tenths = wide[value + seg]
                guard tenths >= floor else { continue }
                let s = max(Int(segStart[seg]), c0), e = min(Int(segEnd[seg]), limit)
                if s < e {
                    any = true
                    for c in s..<e { out[c - c0] = tenths }
                }
            }
            return any
        }
        var cell = Int(rowValue[row])
        if packing == Packing.narrow {
            narrow.withUnsafeBufferPointer { values in
                for seg in first..<end {
                    let start = Int(segStart[seg]), stop = Int(segEnd[seg])
                    if start >= limit { break }
                    let s = max(start, c0), e = min(stop, limit)
                    if s < e {
                        var i = cell + s - start
                        for c in s..<e {
                            let tenths = Int16(values[i]) * Packing.narrowStep
                            if tenths >= floor { out[c - c0] = tenths; any = true }
                            i += 1
                        }
                    }
                    cell += stop - start
                }
            }
            return any
        }
        wide.withUnsafeBufferPointer { values in
            for seg in first..<end {
                let start = Int(segStart[seg]), stop = Int(segEnd[seg])
                if start >= limit { break }
                let s = max(start, c0), e = min(stop, limit)
                if s < e {
                    var i = cell + s - start
                    for c in s..<e {
                        let tenths = values[i]
                        if tenths >= floor { out[c - c0] = tenths; any = true }
                        i += 1
                    }
                }
                cell += stop - start
            }
        }
        return any
    }
}

public enum MRMSDecoder {
    /// What 2.5 million runs cost before rows were packed, and still the most a field may hold. A busy CONUS volume
    /// packs to 4–5 MB. Above this the file isn't a picture of weather: keep the IEM composite.
    public static let maxFieldBytes = 15_000_000
    /// The weakest echo kept, in tenths of a dBZ: the painter's floor (`RadarPalette.echoFloorDBZ`), read the way
    /// `MRMSRenderer` reads it. The painter draws nothing under it, so nothing under it is stored. Never under the
    /// N0B legend (−32 dBZ), which was the floor while weaker echo was still kept.
    static let floorTenths = max(Int16(-320), Int16(RadarPalette.echoFloorDBZ * 10))
    static let maxTenths = 960

    /// How reading a file ended.
    public enum Reading: Sendable {
        case field(MRMSField)
        /// A well-formed composite with more echo than `maxFieldBytes` holds. The file doesn't change, so reading it
        /// again ends the same way: its frame keeps the IEM composite for good.
        case tooBig
        /// Not this product, cut short, or damaged.
        case unreadable
    }

    public static func decode(_ data: Data) -> MRMSField? {
        if case .field(let field) = read(data) { return field }
        return nil
    }

    /// `decode`, telling a file that is too big from one that can't be read.
    public static func read(_ data: Data) -> Reading {
        let bytes = [UInt8](data)
        let grib: [UInt8]
        if bytes.count >= 2, bytes[0] == 0x1f, bytes[1] == 0x8b {
            guard let inflated = MRMSZlib.inflate(bytes, limit: 8 << 20) else { return .unreadable }
            grib = inflated
        } else {
            grib = bytes
        }
        return readGRIB(grib, maxBytes: maxFieldBytes)
    }

    static func readGRIB(_ data: [UInt8], maxBytes: Int) -> Reading {
        guard let message = message(data) else { return .unreadable }
        let packed = MRMSPNG.decode(message.png, spec: message.spec, maxBytes: maxBytes)
        if packed.tooBig { return .tooBig }
        guard let rows = packed.rows else { return .unreadable }
        return .field(rows.field(valid: message.valid, spec: message.spec))
    }

    /// The GRIB2 message taken apart, once every section has been checked.
    private static func message(_ data: [UInt8]) -> (valid: Date, spec: PrecipGridSpec, png: [UInt8])? {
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
        return (valid, spec, Array(s7.dropFirst(5)))
    }

    /// Tenths of a dBZ from a 16-bit sample. `nil` is not stored: outside the domain (sample 0), no echo, or echo
    /// under `floorTenths`, which reads as no echo everywhere a field is read.
    static func tenths(sample: UInt16) -> Int16? {
        if sample == 0 { return nil }
        let value = Int(sample) - 9990
        guard value >= Int(floorTenths), value <= maxTenths else { return nil }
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
    /// The rows of one image, packed. The arrays grew as rows came in, so they hold room that was never used.
    struct Rows {
        var runCount: Int
        var rowStart: [UInt32]
        var rowValue: [UInt32]
        var rowPacking: [UInt8]
        var segStart: [UInt16]
        var segEnd: [UInt16]
        var wide: [Int16]
        var narrow: [UInt8]

        /// The field, with each array copied to its own size. An array that grew by appending can have allocated
        /// twice what it uses, and a field is kept for as long as its loop is.
        func field(valid: Date, spec: PrecipGridSpec) -> MRMSField {
            MRMSField(valid: valid, spec: spec, runCount: runCount, rowStart: exactSized(rowStart),
                      rowValue: exactSized(rowValue), rowPacking: exactSized(rowPacking), segStart: exactSized(segStart),
                      segEnd: exactSized(segEnd), wide: exactSized(wide), narrow: exactSized(narrow))
        }
    }

    /// The same elements in an array with no spare room.
    static func exactSized<Element>(_ array: [Element]) -> [Element] {
        guard array.capacity > array.count else { return array }
        return [Element](unsafeUninitializedCapacity: array.count) { buffer, count in
            _ = buffer.initialize(from: array)
            count = array.count
        }
    }

    /// The image's rows. `tooBig`: there are none because they came to more than `maxBytes`, and reading stopped there.
    static func decode(_ png: [UInt8], spec: PrecipGridSpec, maxBytes: Int) -> (rows: Rows?, tooBig: Bool) {
        guard let idat = chunks(png, spec: spec) else { return (nil, false) }
        let rowBytes = 1 + spec.width * 2
        let expected = spec.height * rowBytes
        var pump = RowPump(spec: spec, maxBytes: maxBytes)
        let ok = MRMSZlib.inflate(idat, limit: expected) { chunk in
            pump.feed(chunk)
        }
        if pump.builder.isTooBig { return (nil, true) }
        guard ok, pump.finish(expectedBytes: expected) else { return (nil, false) }
        return (pump.builder.result, false)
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
        var builder: RowBuilder
        var failed = false

        init(spec: PrecipGridSpec, maxBytes: Int) {
            self.spec = spec
            rowBytes = 1 + spec.width * 2
            previous = [UInt8](repeating: 0, count: spec.width * 2)
            current = [UInt8](repeating: 0, count: spec.width * 2)
            builder = RowBuilder(width: spec.width, height: spec.height, maxBytes: maxBytes)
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

    /// Packs the image a row at a time. `add` takes a row's samples, finds its runs, and stores the row whichever
    /// way is smallest.
    struct RowBuilder {
        let width: Int
        let height: Int
        /// The most the packed rows may come to. A row past it fails the image.
        let maxBytes: Int
        private(set) var bytes = 0
        private var runCount = 0
        private var rowStart: [UInt32]
        private var rowValue: [UInt32] = []
        private var rowPacking: [UInt8] = []
        private var segStart: [UInt16] = []
        private var segEnd: [UInt16] = []
        private var wide: [Int16] = []
        private var narrow: [UInt8] = []
        /// The runs of the row in hand. A row has at most `width` of them, so these stop growing.
        private var starts: [UInt16] = []
        private var ends: [UInt16] = []
        private var values: [Int16] = []
        private var rows = 0
        private var failed = false
        /// The rows came to more than `maxBytes`. The image is well formed as far as it was read.
        private(set) var isTooBig = false

        init(width: Int, height: Int, maxBytes: Int) {
            self.width = width
            self.height = height
            self.maxBytes = maxBytes
            rowStart = [0]
            rowStart.reserveCapacity(height + 1)
            rowValue.reserveCapacity(height)
            rowPacking.reserveCapacity(height)
        }

        var finished: Bool { !failed && rows == height }

        var result: Rows {
            Rows(runCount: runCount, rowStart: rowStart, rowValue: rowValue, rowPacking: rowPacking,
                 segStart: segStart, segEnd: segEnd, wide: wide, narrow: narrow)
        }

        mutating func add(_ samples: [UInt16]) -> Bool {
            guard !failed, samples.count == width, rows < height else { return false }
            starts.removeAll(keepingCapacity: true)
            ends.removeAll(keepingCapacity: true)
            values.removeAll(keepingCapacity: true)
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
            }
            if let open { close(start: start, end: width, tenths: open) }
            store()
            rowStart.append(UInt32(segStart.count))
            rows += 1
            if bytes > maxBytes {
                failed = true
                isTooBig = true
            }
            return !failed
        }

        private mutating func close(start: Int, end: Int, tenths: Int16) {
            guard end > start else { return }
            starts.append(UInt16(start))
            ends.append(UInt16(end))
            values.append(tenths)
        }

        /// Appends the row in hand, packed the smallest way. Runs win a tie: they are the least work to read.
        private mutating func store() {
            let runs = values.count
            runCount += runs
            var stretches = 0, cells = 0
            var onStep = true
            for i in 0..<runs {
                if i == 0 || starts[i] != ends[i - 1] { stretches += 1 }
                cells += Int(ends[i]) - Int(starts[i])
                let value = values[i]
                if value < 0 || value % MRMSField.Packing.narrowStep != 0 || value / MRMSField.Packing.narrowStep > 255 { onStep = false }
            }
            let asRuns = runs * 6
            let asWide = stretches * 4 + cells * 2
            let asNarrow = onStep ? stretches * 4 + cells : Int.max
            if asRuns <= asWide, asRuns <= asNarrow {
                rowPacking.append(MRMSField.Packing.runs)
                rowValue.append(UInt32(wide.count))
                segStart.append(contentsOf: starts)
                segEnd.append(contentsOf: ends)
                wide.append(contentsOf: values)
                bytes += asRuns
                return
            }
            let isNarrow = asNarrow <= asWide
            rowPacking.append(isNarrow ? MRMSField.Packing.narrow : MRMSField.Packing.wide)
            rowValue.append(UInt32(isNarrow ? narrow.count : wide.count))
            for i in 0..<runs {
                if i == 0 || starts[i] != ends[i - 1] {
                    segStart.append(starts[i])
                    segEnd.append(ends[i])
                } else {
                    segEnd[segEnd.count - 1] = ends[i]
                }
                let length = Int(ends[i]) - Int(starts[i])
                if isNarrow {
                    narrow.append(contentsOf: repeatElement(UInt8(values[i] / MRMSField.Packing.narrowStep), count: length))
                } else {
                    wide.append(contentsOf: repeatElement(values[i], count: length))
                }
            }
            bytes += isNarrow ? asNarrow : asWide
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
