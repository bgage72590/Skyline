import Foundation
#if canImport(Compression)
import Compression
#endif

/// Raw DEFLATE (RFC 1951), no gzip or zlib wrapper. The production implementation is Apple
/// Compression. Tests supply an identity stand-in; that stand-in is not an inflater and is not shipped.
protocol PrecipRawInflating {
    /// Delivers exactly `exactly` output bytes, in reused chunks of at most `chunkBytes`.
    /// Returns false on a short stream, an error, or any output past `exactly`.
    func inflate(input: [UInt8], exactly: Int, chunkBytes: Int, consume: (UnsafeBufferPointer<UInt8>) -> Bool) -> Bool
}

/// MRMS PrecipFlag (.grib2.gz): gzip, then one GRIB2 message, then a grayscale PNG in section 7.
/// Both inflate layers go through `compression_stream` / `COMPRESSION_ZLIB`. There is no custom inflater.
/// On platforms without Compression, `decode` returns nil and the radar stays on today's colours.
public enum PrecipFlagDecoder {
    public static let maxInputBytes = 1 << 20
    public static let maxInflatedBytes = 1 << 20
    public static let maxRuns = 400_000
    static let chunkBytes = 64 * 1024

    /// Discipline 209 local-use product. Both shipped fixtures use these section-4 values.
    static let parameterCategory = 6
    static let parameterNumber = 0

    public static func decode(_ gzData: Data, requestedSlot: Date?) -> PrecipFlagField? {
        #if canImport(Compression)
        return decode(gzData, requestedSlot: requestedSlot, using: PrecipCompressionInflate(), spec: .production, maxRuns: maxRuns)
        #else
        _ = (gzData, requestedSlot)
        return nil
        #endif
    }

    static func decode(_ gzData: Data, requestedSlot: Date?, using inflater: any PrecipRawInflating,
                       spec: PrecipGridSpec = .production, maxRuns: Int = PrecipFlagDecoder.maxRuns) -> PrecipFlagField? {
        guard spec.width > 0, spec.height > 0, spec.width <= 7000, spec.height <= 3500,
              spec.inflatedPNGBytes > 0, spec.pointCount <= 24_500_000 else { return nil }
        do {
            return try decodeThrowing(gzData, requestedSlot: requestedSlot, using: inflater, spec: spec, maxRuns: maxRuns)
        } catch {
            return nil
        }
    }

    private static func decodeThrowing(_ gzData: Data, requestedSlot: Date?, using inflater: any PrecipRawInflating,
                                      spec: PrecipGridSpec, maxRuns: Int) throws -> PrecipFlagField {
        let bytes = [UInt8](gzData)
        let member = try PrecipGzip.parse(bytes)
        var grib = [UInt8]()
        grib.reserveCapacity(member.isize)
        let gunzipped = inflater.inflate(input: member.deflate, exactly: member.isize, chunkBytes: chunkBytes) { chunk in
            grib.append(contentsOf: chunk)
            return grib.count <= member.isize
        }
        guard gunzipped, grib.count == member.isize, PalettePNG.crc32(grib[...]) == member.crc else { throw DecodeFailure() }
        let message = try GRIBMessage.parse(grib, spec: spec, requestedSlot: requestedSlot)
        let png = try PrecipPNG.decode(message.png, spec: spec, using: inflater, maxRuns: maxRuns)
        return PrecipFlagField(valid: message.valid, spec: spec, rowStart: png.rowStart, runEnd: png.runEnd,
                               runClass: png.runClass, flagCounts: png.flagCounts)
    }

    struct DecodeFailure: Error {}
}

// MARK: - gzip (the trailer is the last 8 bytes; Compression does not understand this wrapper)

enum PrecipGzip {
    struct Member {
        var deflate: [UInt8]
        var crc: UInt32
        var isize: Int
    }

    static func parse(_ data: [UInt8]) throws -> Member {
        guard data.count >= 18, data.count <= PrecipFlagDecoder.maxInputBytes,
              data[0] == 0x1F, data[1] == 0x8B, data[2] == 8 else { throw PrecipFlagDecoder.DecodeFailure() }
        let flg = data[3]
        guard flg & 0xE0 == 0 else { throw PrecipFlagDecoder.DecodeFailure() }
        var i = 10
        if flg & 0x04 != 0 {
            guard i + 2 <= data.count else { throw PrecipFlagDecoder.DecodeFailure() }
            let extra = Int(data[i]) | Int(data[i + 1]) << 8
            i += 2
            guard extra >= 0, i + extra <= data.count else { throw PrecipFlagDecoder.DecodeFailure() }
            i += extra
        }
        if flg & 0x08 != 0 { try skipCString(data, &i) }
        if flg & 0x10 != 0 { try skipCString(data, &i) }
        if flg & 0x02 != 0 {
            guard i + 2 <= data.count - 8 else { throw PrecipFlagDecoder.DecodeFailure() }
            i += 2
        }
        guard i <= data.count - 8 else { throw PrecipFlagDecoder.DecodeFailure() }
        let trailer = data.count - 8
        let crc = UInt32(data[trailer]) | UInt32(data[trailer + 1]) << 8 | UInt32(data[trailer + 2]) << 16 | UInt32(data[trailer + 3]) << 24
        let isize = Int(UInt32(data[trailer + 4]) | UInt32(data[trailer + 5]) << 8 | UInt32(data[trailer + 6]) << 16 | UInt32(data[trailer + 7]) << 24)
        guard isize > 0, isize <= PrecipFlagDecoder.maxInflatedBytes else { throw PrecipFlagDecoder.DecodeFailure() }
        return Member(deflate: Array(data[i..<trailer]), crc: crc, isize: isize)
    }

    private static func skipCString(_ data: [UInt8], _ i: inout Int) throws {
        var seen = 0
        while seen < 1024 {
            guard i < data.count - 8 else { throw PrecipFlagDecoder.DecodeFailure() }
            let byte = data[i]
            i += 1
            seen += 1
            if byte == 0 { return }
        }
        throw PrecipFlagDecoder.DecodeFailure()
    }
}

// MARK: - Adler-32, updated per chunk (same blocks as PalettePNG.adler32)

struct PrecipAdler {
    private var a: UInt32 = 1
    private var s: UInt32 = 0
    private var pending = 0

    mutating func update(_ bytes: UnsafeBufferPointer<UInt8>) {
        for byte in bytes {
            a += UInt32(byte)
            s += a
            pending += 1
            if pending == 5552 {
                a %= 65521
                s %= 65521
                pending = 0
            }
        }
    }

    mutating func finish() -> UInt32 {
        a %= 65521
        s %= 65521
        pending = 0
        return s << 16 | a
    }
}

// MARK: - GRIB2 identity

struct GRIBMessage {
    var valid: Date
    var png: [UInt8]

    static func parse(_ data: [UInt8], spec: PrecipGridSpec, requestedSlot: Date?) throws -> GRIBMessage {
        guard data.count >= 16, data[0] == 0x47, data[1] == 0x52, data[2] == 0x49, data[3] == 0x42,
              data[6] == 209, data[7] == 2 else { throw PrecipFlagDecoder.DecodeFailure() }
        let total = readU64(data, 8)
        guard total == UInt64(data.count) else { throw PrecipFlagDecoder.DecodeFailure() }
        var pos = 16
        let order = [1, 3, 4, 5, 6, 7]
        var sections: [Int: ArraySlice<UInt8>] = [:]
        for number in order {
            guard data.count - pos >= 5 else { throw PrecipFlagDecoder.DecodeFailure() }
            let length = readU32(data, pos)
            guard length >= 5, UInt64(length) <= UInt64(data.count - pos), data[pos + 4] == UInt8(number) else { throw PrecipFlagDecoder.DecodeFailure() }
            let lengthInt = Int(length)
            sections[number] = data[pos..<(pos + lengthInt)]
            pos += lengthInt
        }
        guard pos + 4 == data.count, data[pos] == 0x37, data[pos + 1] == 0x37, data[pos + 2] == 0x37, data[pos + 3] == 0x37,
              let s1 = sections[1], let s3 = sections[3], let s4 = sections[4], let s5 = sections[5],
              let s6 = sections[6], let s7 = sections[7] else { throw PrecipFlagDecoder.DecodeFailure() }
        let valid = try identification(s1, requestedSlot: requestedSlot)
        try grid(s3, spec: spec)
        try product(s4)
        try packing(s5, spec: spec)
        guard s6.count == 6, s6[s6.startIndex + 5] == 255 else { throw PrecipFlagDecoder.DecodeFailure() }
        guard s7.count >= 5 else { throw PrecipFlagDecoder.DecodeFailure() }
        return GRIBMessage(valid: valid, png: Array(s7.dropFirst(5)))
    }

    private static func identification(_ raw: ArraySlice<UInt8>, requestedSlot: Date?) throws -> Date {
        let b = Array(raw)
        guard b.count >= 21, b[11] == 3 else { throw PrecipFlagDecoder.DecodeFailure() }
        let year = u16(b, 12)
        let month = Int(b[14]), day = Int(b[15]), hour = Int(b[16]), minute = Int(b[17]), second = Int(b[18])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var parts = DateComponents()
        parts.calendar = calendar
        parts.timeZone = calendar.timeZone
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = hour
        parts.minute = minute
        parts.second = second
        guard let valid = calendar.date(from: parts) else { throw PrecipFlagDecoder.DecodeFailure() }
        if let requestedSlot, valid != requestedSlot { throw PrecipFlagDecoder.DecodeFailure() }
        return valid
    }

    private static func grid(_ raw: ArraySlice<UInt8>, spec: PrecipGridSpec) throws {
        let b = Array(raw)
        guard b.count >= 72, u16(b, 12) == 0 else { throw PrecipFlagDecoder.DecodeFailure() }
        guard eq(readU32(b, 6), spec.pointCount), eq(readU32(b, 30), spec.width), eq(readU32(b, 34), spec.height) else { throw PrecipFlagDecoder.DecodeFailure() }
        guard i32(b, 46) == spec.microLa1, i32(b, 50) == spec.microLo1 else { throw PrecipFlagDecoder.DecodeFailure() }
        guard eq(readU32(b, 63), spec.microDelta), eq(readU32(b, 67), spec.microDelta), b[71] == 0 else { throw PrecipFlagDecoder.DecodeFailure() }
    }

    private static func product(_ raw: ArraySlice<UInt8>) throws {
        let b = Array(raw)
        // Template 4.0: category and number at octets 10–11, forecast time (uint32) at octets 19–22.
        guard b.count >= 23, u16(b, 7) == 0 else { throw PrecipFlagDecoder.DecodeFailure() }
        guard b[9] == UInt8(PrecipFlagDecoder.parameterCategory), b[10] == UInt8(PrecipFlagDecoder.parameterNumber) else {
            throw PrecipFlagDecoder.DecodeFailure()
        }
        guard readU32(b, 18) == 0 else { throw PrecipFlagDecoder.DecodeFailure() }
    }

    private static func packing(_ raw: ArraySlice<UInt8>, spec: PrecipGridSpec) throws {
        let b = Array(raw)
        guard b.count >= 21, eq(readU32(b, 5), spec.pointCount), u16(b, 9) == 41 else { throw PrecipFlagDecoder.DecodeFailure() }
        // Reference value bits must be exactly −3.0f. A float compare would accept a different encoding.
        guard b[11] == 0xC0, b[12] == 0x40, b[13] == 0x00, b[14] == 0x00 else { throw PrecipFlagDecoder.DecodeFailure() }
        guard i16(b, 15) == 0, i16(b, 17) == 0, b[19] == 8 else { throw PrecipFlagDecoder.DecodeFailure() }
    }
}

// MARK: - PNG (grayscale, 8-bit, not interlaced) streamed into two row buffers

enum PrecipPNG {
    struct Runs {
        var rowStart: [UInt32]
        var runEnd: [UInt16]
        var runClass: [UInt8]
        var flagCounts: [Int: Int]
    }

    static func decode(_ png: [UInt8], spec: PrecipGridSpec, using inflater: any PrecipRawInflating, maxRuns: Int) throws -> Runs {
        guard spec.inflatedPNGBytes <= PrecipFlagDecoder.maxInflatedBytes || spec.pointCount == PrecipGridSpec.production.pointCount else {
            throw PrecipFlagDecoder.DecodeFailure()
        }
        let idat = try chunks(png, spec: spec)
        guard idat.count >= 6 else { throw PrecipFlagDecoder.DecodeFailure() }
        let cmf = idat[0], flg = idat[1]
        guard cmf & 0x0F == 8, cmf >> 4 <= 7, (UInt16(cmf) << 8 | UInt16(flg)) % 31 == 0, flg & 0x20 == 0 else {
            throw PrecipFlagDecoder.DecodeFailure()
        }
        let expectedAdler = UInt32(idat[idat.count - 4]) << 24 | UInt32(idat[idat.count - 3]) << 16
            | UInt32(idat[idat.count - 2]) << 8 | UInt32(idat[idat.count - 1])
        let deflate = Array(idat[2..<(idat.count - 4)])
        // Dimensions are already checked. The only row storage is the assembler's two buffers.
        var assembler = PrecipRowAssembler(width: spec.width, height: spec.height)
        let builder = RunBuilder(width: spec.width, height: spec.height, cap: maxRuns)
        var adler = PrecipAdler()
        let inflated = inflater.inflate(input: deflate, exactly: spec.inflatedPNGBytes, chunkBytes: PrecipFlagDecoder.chunkBytes) { chunk in
            adler.update(chunk)
            return assembler.feed(chunk) { samples in builder.add(samples) }
        }
        guard inflated, assembler.isComplete, adler.finish() == expectedAdler, builder.finished else { throw PrecipFlagDecoder.DecodeFailure() }
        return Runs(rowStart: builder.rowStart, runEnd: builder.runEnd, runClass: builder.runClass, flagCounts: builder.flagCounts)
    }

    private static func chunks(_ png: [UInt8], spec: PrecipGridSpec) throws -> [UInt8] {
        let sig: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        guard png.count >= 8, png.prefix(8).elementsEqual(sig) else { throw PrecipFlagDecoder.DecodeFailure() }
        var i = 8
        var sawIHDR = false
        var sawIEND = false
        var idat: [UInt8] = []
        while i < png.count {
            guard png.count - i >= 12 else { throw PrecipFlagDecoder.DecodeFailure() }
            let lengthU = readU32(png, i)
            let room = png.count - i - 12
            guard room >= 0, UInt64(lengthU) <= UInt64(room) else { throw PrecipFlagDecoder.DecodeFailure() }
            let length = Int(lengthU)
            let typeStart = i + 4
            let dataStart = i + 8
            let dataEnd = dataStart + length
            let type = png[typeStart..<dataStart]
            let crc = PalettePNG.crc32(png[typeStart..<dataEnd])
            guard crc == readU32(png, dataEnd) else { throw PrecipFlagDecoder.DecodeFailure() }
            let name = String(bytes: type, encoding: .ascii) ?? ""
            if !sawIHDR, name != "IHDR" { throw PrecipFlagDecoder.DecodeFailure() }
            switch name {
            case "IHDR":
                guard !sawIHDR, length == 13 else { throw PrecipFlagDecoder.DecodeFailure() }
                sawIHDR = true
                guard eq(readU32(png, dataStart), spec.width), eq(readU32(png, dataStart + 4), spec.height) else { throw PrecipFlagDecoder.DecodeFailure() }
                guard png[dataStart + 8] == 8, png[dataStart + 9] == 0, png[dataStart + 10] == 0,
                      png[dataStart + 11] == 0, png[dataStart + 12] == 0 else { throw PrecipFlagDecoder.DecodeFailure() }
            case "IDAT":
                guard sawIHDR, idat.count <= PrecipFlagDecoder.maxInflatedBytes,
                      length <= PrecipFlagDecoder.maxInflatedBytes - idat.count else { throw PrecipFlagDecoder.DecodeFailure() }
                idat.append(contentsOf: png[dataStart..<dataEnd])
            case "IEND":
                sawIEND = true
            case "PLTE", "tRNS":
                break
            default:
                if let first = name.utf8.first, first >= 65, first <= 90 { throw PrecipFlagDecoder.DecodeFailure() }
            }
            i = dataEnd + 4
            if sawIEND { break }
        }
        guard sawIHDR, sawIEND, i == png.count else { throw PrecipFlagDecoder.DecodeFailure() }
        return idat
    }
}

/// Previous decoded row + the row being filled. Nothing else. `retainedBytes` is always `2 * (width + 1)`.
struct PrecipRowAssembler {
    let width: Int
    let height: Int
    private var previous: [UInt8]
    private var current: [UInt8]
    private var filled = 0
    private(set) var rows = 0

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        previous = [UInt8](repeating: 0, count: width + 1)
        current = [UInt8](repeating: 0, count: width + 1)
    }

    var retainedBytes: Int { previous.count + current.count }
    var isComplete: Bool { rows == height && filled == 0 }

    mutating func feed(_ bytes: UnsafeBufferPointer<UInt8>, onRow: (UnsafeBufferPointer<UInt8>) -> Bool) -> Bool {
        for byte in bytes {
            guard filled <= width else { return false }
            current[filled] = byte
            filled += 1
            if filled == width + 1 {
                if !finishRow(onRow) { return false }
            }
        }
        return true
    }

    private mutating func finishRow(_ onRow: (UnsafeBufferPointer<UInt8>) -> Bool) -> Bool {
        guard rows < height else { return false }
        let filter = current[0]
        guard filter <= 4 else { return false }
        for x in 0..<width {
            let raw = current[x + 1]
            let left: UInt8 = x > 0 ? current[x] : 0
            let up = previous[x + 1]
            let upLeft: UInt8 = x > 0 ? previous[x] : 0
            let pred: UInt8
            switch filter {
            case 0: pred = 0
            case 1: pred = left
            case 2: pred = up
            case 3: pred = UInt8((Int(left) + Int(up)) / 2)
            default:
                let p = Int(left) + Int(up) - Int(upLeft)
                let pa = abs(p - Int(left)), pb = abs(p - Int(up)), pc = abs(p - Int(upLeft))
                pred = (pa <= pb && pa <= pc) ? left : (pb <= pc ? up : upLeft)
            }
            current[x + 1] = raw &+ pred
        }
        swap(&previous, &current)
        rows += 1
        filled = 0
        return previous.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return false }
            return onRow(UnsafeBufferPointer(start: base + 1, count: width))
        }
    }
}

private final class RunBuilder {
    let width: Int
    let height: Int
    let cap: Int
    var rowStart: [UInt32]
    var runEnd: [UInt16] = []
    var runClass: [UInt8] = []
    var flagCounts: [Int: Int] = [:]
    private var rows = 0
    private(set) var failed = false

    init(width: Int, height: Int, cap: Int) {
        self.width = width
        self.height = height
        self.cap = cap
        rowStart = [0]
        rowStart.reserveCapacity(height + 1)
    }

    var finished: Bool { rows == height && !failed }

    func add(_ samples: UnsafeBufferPointer<UInt8>) -> Bool {
        guard !failed, rows < height, samples.count == width, width <= Int(UInt16.max) else { failed = true; return false }
        var x = 0
        while x < width {
            let flag = Int(samples[x]) - 3
            flagCounts[flag, default: 0] += 1
            let cls = Self.map(samples[x])
            var end = x + 1
            while end < width {
                let next = Int(samples[end]) - 3
                if Self.map(samples[end]) != cls { break }
                flagCounts[next, default: 0] += 1
                end += 1
            }
            guard runClass.count < cap else { failed = true; return false }
            runEnd.append(UInt16(end))
            runClass.append(cls)
            x = end
        }
        rows += 1
        rowStart.append(UInt32(runClass.count))
        return true
    }

    /// PNG sample minus the GRIB reference (−3). Only flag 3 is snow and flag 7 is hail.
    private static func map(_ byte: UInt8) -> UInt8 {
        switch Int(byte) - 3 {
        case 1, 6, 10, 91, 96: return 1
        case 3: return 2
        case 7: return 3
        default: return 0
        }
    }
}

#if canImport(Compression)
/// `COMPRESSION_ZLIB` is raw DEFLATE. Gzip and zlib framing are stripped before this runs.
struct PrecipCompressionInflate: PrecipRawInflating {
    func inflate(input: [UInt8], exactly: Int, chunkBytes: Int, consume: (UnsafeBufferPointer<UInt8>) -> Bool) -> Bool {
        guard exactly > 0, chunkBytes > 0, !input.isEmpty else { return false }
        var window = [UInt8](repeating: 0, count: min(chunkBytes, exactly))
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { scratch.deallocate() }
        var stream = compression_stream(dst_ptr: scratch, dst_size: 0, src_ptr: UnsafePointer(scratch), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return false }
        defer { compression_stream_destroy(&stream) }
        var produced = 0
        var ended = false
        let ok: Bool = input.withUnsafeBufferPointer { src in
            guard let sp = src.baseAddress else { return false }
            stream.src_ptr = sp
            stream.src_size = src.count
            while produced < exactly && !ended {
                let want = min(window.count, exactly - produced)
                let step: Int? = window.withUnsafeMutableBufferPointer { dst in
                    guard let dp = dst.baseAddress else { return nil }
                    stream.dst_ptr = dp
                    stream.dst_size = want
                    let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    if status == COMPRESSION_STATUS_ERROR { return nil }
                    let n = want - stream.dst_size
                    if n > 0, !consume(UnsafeBufferPointer(start: dp, count: n)) { return nil }
                    if status == COMPRESSION_STATUS_END { ended = true }
                    return n
                }
                guard let n = step else { return false }
                if n == 0, !ended { return false }
                produced += n
            }
            guard produced == exactly else { return false }
            if ended { return true }
            var probe: UInt8 = 0
            let overflow = withUnsafeMutablePointer(to: &probe) { pointer -> Bool in
                stream.dst_ptr = pointer
                stream.dst_size = 1
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                if status == COMPRESSION_STATUS_END { return false }
                return stream.dst_size == 0
            }
            return !overflow
        }
        return ok
    }
}
#endif

private func u16(_ b: [UInt8], _ i: Int) -> Int { Int(UInt16(b[i]) << 8 | UInt16(b[i + 1])) }
private func readU32(_ b: [UInt8], _ i: Int) -> UInt32 {
    UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
}
private func readU64(_ b: [UInt8], _ i: Int) -> UInt64 {
    var value: UInt64 = 0
    for offset in 0..<8 { value = (value << 8) | UInt64(b[i + offset]) }
    return value
}
private func i16(_ b: [UInt8], _ i: Int) -> Int { Int(Int16(bitPattern: UInt16(b[i]) << 8 | UInt16(b[i + 1]))) }
private func i32(_ b: [UInt8], _ i: Int) -> Int {
    Int(Int32(bitPattern: readU32(b, i)))
}
/// True when `value` is the unsigned form of a non-negative `expected`. Never traps on a wide field.
private func eq(_ value: UInt32, _ expected: Int) -> Bool {
    expected >= 0 && UInt64(value) == UInt64(expected)
}
