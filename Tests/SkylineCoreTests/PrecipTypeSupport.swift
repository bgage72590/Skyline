import Foundation
@testable import SkylineCore

/// Stand-in for the inflate step. It is not an inflater: the bytes between the gzip header and the
/// trailer, and between the zlib header and the Adler trailer, are already the output.
struct IdentityInflate: PrecipRawInflating {
    func inflate(input: [UInt8], exactly: Int, chunkBytes: Int, consume: (UnsafeBufferPointer<UInt8>) -> Bool) -> Bool {
        guard exactly >= 0, input.count == exactly else { return false }
        var offset = 0
        while offset < input.count {
            let n = min(max(chunkBytes, 1), input.count - offset)
            let ok = input.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return false }
                return consume(UnsafeBufferPointer(start: base + offset, count: n))
            }
            if !ok { return false }
            offset += n
        }
        return true
    }
}

/// Holds a fetch until `open()`, so a test can purge or call `fieldIfReady` mid-request.
final class PrecipGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened {
                lock.unlock()
                cont.resume()
                return
            }
            waiters.append(cont)
            lock.unlock()
        }
    }
    func open() {
        lock.lock()
        opened = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        pending.forEach { $0.resume() }
    }
}

final class PrecipClock: @unchecked Sendable {
    var time: Date
    init(_ time: Date) { self.time = time }
    func now() -> Date { time }
}

enum PrecipFixture {
    static func url(_ name: String, ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/PrecipType")
    }
    static func data(_ name: String, ext: String) throws -> Data {
        guard let url = url(name, ext: ext) else {
            throw NSError(domain: "PrecipFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "missing \(name).\(ext)"])
        }
        return try Data(contentsOf: url)
    }
}

enum PrecipBytes {
    static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
    static func put(_ v: UInt32, into b: inout [UInt8], at i: Int) {
        b[i] = UInt8((v >> 24) & 0xFF); b[i + 1] = UInt8((v >> 16) & 0xFF)
        b[i + 2] = UInt8((v >> 8) & 0xFF); b[i + 3] = UInt8(v & 0xFF)
    }
    static func put(_ v: Int32, into b: inout [UInt8], at i: Int) { put(UInt32(bitPattern: v), into: &b, at: i) }
}

/// A tiny valid PrecipFlag message whose "deflate" payloads are raw bytes, for the identity inflater.
enum PrecipSynthetic {
    static let spec = PrecipGridSpec(width: 4, height: 2, lat0: 54.995, lon0: -129.995, delta: 0.01)

    static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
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
        return calendar.date(from: parts)!
    }

    static let valid = utc(2026, 11, 28, 18, 44, 0)

    /// PNG samples (flag + 3) for two rows. Row 0: untyped, untyped, snow, untyped. Row 1: hail, rain, missing, untyped.
    static let samples: [[UInt8]] = [
        [3, 3, 6, 3],
        [10, 4, 0, 3],
    ]

    static func encodeRow(filter: UInt8, samples: [UInt8], previous: [UInt8]) -> [UInt8] {
        var out = [filter]
        for x in samples.indices {
            let left: UInt8 = x > 0 ? samples[x - 1] : 0
            let up = x < previous.count ? previous[x] : 0
            let upLeft: UInt8 = x > 0 && x - 1 < previous.count ? previous[x - 1] : 0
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
            out.append(samples[x] &- pred)
        }
        return out
    }

    static func filteredRows(filters: [UInt8]) -> [[UInt8]] {
        var previous = [UInt8](repeating: 0, count: spec.width)
        return samples.enumerated().map { i, row in
            let encoded = encodeRow(filter: filters[i], samples: row, previous: previous)
            previous = row
            return encoded
        }
    }

    static func chunk(_ name: String, _ data: [UInt8]) -> [UInt8] {
        var body = Array(name.utf8)
        body.append(contentsOf: data)
        let crc = PalettePNG.crc32(body[...])
        return PrecipBytes.be32(UInt32(data.count)) + body + PrecipBytes.be32(crc)
    }

    static func png(rows: [[UInt8]], spec: PrecipGridSpec = spec, cmf: UInt8 = 0x78, flg: UInt8 = 0x9C,
                    adler: UInt32? = nil, height: Int? = nil) -> [UInt8] {
        var raw: [UInt8] = []
        for row in rows { raw.append(contentsOf: row) }
        let sum = adler ?? PalettePNG.adler32(raw)
        var idat = [cmf, flg]
        idat.append(contentsOf: raw)
        idat.append(contentsOf: PrecipBytes.be32(sum))
        var ihdr = PrecipBytes.be32(UInt32(spec.width)) + PrecipBytes.be32(UInt32(height ?? spec.height))
        ihdr.append(contentsOf: [8, 0, 0, 0, 0])
        let sig: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        return sig + chunk("IHDR", ihdr) + chunk("IDAT", idat) + chunk("IEND", [])
    }

    static func grib(png: [UInt8], spec: PrecipGridSpec = spec, valid: Date = valid) -> [UInt8] {
        var s1 = [UInt8](repeating: 0, count: 21)
        PrecipBytes.put(UInt32(21), into: &s1, at: 0)
        s1[4] = 1
        s1[11] = 3
        let c = Calendar(identifier: .gregorian)
        var calendar = c
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: valid)
        s1[12] = UInt8(((parts.year ?? 0) >> 8) & 0xFF)
        s1[13] = UInt8((parts.year ?? 0) & 0xFF)
        s1[14] = UInt8(parts.month ?? 0)
        s1[15] = UInt8(parts.day ?? 0)
        s1[16] = UInt8(parts.hour ?? 0)
        s1[17] = UInt8(parts.minute ?? 0)
        s1[18] = UInt8(parts.second ?? 0)

        var s3 = [UInt8](repeating: 0, count: 72)
        PrecipBytes.put(UInt32(72), into: &s3, at: 0)
        s3[4] = 3
        PrecipBytes.put(UInt32(spec.pointCount), into: &s3, at: 6)
        PrecipBytes.put(UInt32(spec.width), into: &s3, at: 30)
        PrecipBytes.put(UInt32(spec.height), into: &s3, at: 34)
        PrecipBytes.put(Int32(spec.microLa1), into: &s3, at: 46)
        PrecipBytes.put(Int32(spec.microLo1), into: &s3, at: 50)
        PrecipBytes.put(UInt32(spec.microDelta), into: &s3, at: 63)
        PrecipBytes.put(UInt32(spec.microDelta), into: &s3, at: 67)

        var s4 = [UInt8](repeating: 0, count: 34)
        PrecipBytes.put(UInt32(34), into: &s4, at: 0)
        s4[4] = 4
        s4[9] = UInt8(PrecipFlagDecoder.parameterCategory)
        s4[10] = UInt8(PrecipFlagDecoder.parameterNumber)

        var s5 = [UInt8](repeating: 0, count: 21)
        PrecipBytes.put(UInt32(21), into: &s5, at: 0)
        s5[4] = 5
        PrecipBytes.put(UInt32(spec.pointCount), into: &s5, at: 5)
        s5[10] = 41
        s5[11] = 0xC0; s5[12] = 0x40; s5[13] = 0; s5[14] = 0
        s5[19] = 8

        let s6: [UInt8] = [0, 0, 0, 6, 6, 255]
        var s7 = PrecipBytes.be32(UInt32(5 + png.count))
        s7.append(7)
        s7.append(contentsOf: png)

        let sections = [s1, s3, s4, s5, s6, s7]
        var body = sections.flatMap { $0 }
        body.append(contentsOf: [0x37, 0x37, 0x37, 0x37])
        var out = Array("GRIB".utf8)
        out.append(contentsOf: [0, 0, 209, 2])
        let total = UInt64(16 + body.count)
        for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((total >> shift) & 0xFF)) }
        out.append(contentsOf: body)
        return out
    }

    static func wrapped(filters: [UInt8] = [0, 0], spec: PrecipGridSpec = spec) -> Data {
        let rows = filters == [0, 0] && spec.width == Self.spec.width
            ? samples.map { [0] + $0 }
            : filteredRows(filters: filters)
        let message = grib(png: png(rows: rows, spec: spec), spec: spec)
        return Data(gzip(message))
    }

    static func gzip(_ payload: [UInt8], flg: UInt8 = 0, extra: [UInt8] = [], name: [UInt8]? = nil,
                     comment: [UInt8]? = nil, crc: UInt32? = nil, isize: UInt32? = nil) -> [UInt8] {
        var out: [UInt8] = [0x1F, 0x8B, 8, flg, 0, 0, 0, 0, 0, 255]
        if flg & 0x04 != 0 {
            out.append(UInt8(extra.count & 0xFF))
            out.append(UInt8((extra.count >> 8) & 0xFF))
            out.append(contentsOf: extra)
        }
        if let name, flg & 0x08 != 0 { out.append(contentsOf: name) }
        if let comment, flg & 0x10 != 0 { out.append(contentsOf: comment) }
        if flg & 0x02 != 0 { out.append(0); out.append(0) }
        out.append(contentsOf: payload)
        let sum = crc ?? PalettePNG.crc32(payload[...])
        let size = isize ?? UInt32(payload.count)
        out.append(UInt8(sum & 0xFF)); out.append(UInt8((sum >> 8) & 0xFF))
        out.append(UInt8((sum >> 16) & 0xFF)); out.append(UInt8((sum >> 24) & 0xFF))
        out.append(UInt8(size & 0xFF)); out.append(UInt8((size >> 8) & 0xFF))
        out.append(UInt8((size >> 16) & 0xFF)); out.append(UInt8((size >> 24) & 0xFF))
        return out
    }

    static func decode(_ data: Data, slot: Date? = valid, spec: PrecipGridSpec = spec, maxRuns: Int = 400_000) -> PrecipFlagField? {
        PrecipFlagDecoder.decode(data, requestedSlot: slot, using: IdentityInflate(), spec: spec, maxRuns: maxRuns)
    }
}

func precipTinyField(valid: Date, runs: Int = 1, cls: UInt8 = 0) -> PrecipFlagField {
    let spec = PrecipGridSpec(width: 4, height: 1, lat0: 1, lon0: 1, delta: 1)
    return PrecipFlagField(valid: valid, spec: spec,
                           rowStart: [0, UInt32(runs)],
                           runEnd: [UInt16](repeating: 4, count: runs),
                           runClass: [UInt8](repeating: cls, count: runs))
}
