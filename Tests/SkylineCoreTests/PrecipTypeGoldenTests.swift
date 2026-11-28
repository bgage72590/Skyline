import Foundation
import XCTest
@testable import SkylineCore
#if canImport(Compression) && canImport(ImageIO) && canImport(CryptoKit)
import Compression
import CoreGraphics
import CryptoKit
import ImageIO
#endif

/// Real-fixture goldens. Compression, ImageIO and CryptoKit exist on the macOS CI runner and not on Linux,
/// so the whole class skips there. A Linux pass is not evidence for these hashes.
final class PrecipTypeGoldenTests: XCTestCase {
    private final class FieldCache: @unchecked Sendable {
        let lock = NSLock()
        var snow: PrecipFlagField?
        var hail: PrecipFlagField?
    }
    private static let cache = FieldCache()

    func testSnowAndHailGoldens() throws {
        #if canImport(Compression) && canImport(ImageIO) && canImport(CryptoKit)
        let expected = try Self.expected()
        let snow = try Self.field(file: "MRMS_PrecipFlag_00.00_20261128-184400.grib2", valid: "2026-11-28T18:44:00Z", cache: true)
        let hail = try Self.field(file: "MRMS_PrecipFlag_00.00_20260702-220000.grib2", valid: "2026-07-02T22:00:00Z", cache: false)
        try Self.check(snow, against: expected["snow"] as? [String: Any] ?? [:], valid: "2026-11-28T18:44:00Z")
        try Self.check(hail, against: expected["hail"] as? [String: Any] ?? [:], valid: "2026-07-02T22:00:00Z")
        XCTAssertLessThan(snow.heldBytes, 1_500_000)
        XCTAssertLessThan(hail.heldBytes, 1_500_000)
        let wrong = PrecipSynthetic.utc(2026, 11, 28, 18, 42)
        let snowBytes = try PrecipFixture.data("MRMS_PrecipFlag_00.00_20261128-184400.grib2", ext: "gz")
        XCTAssertNil(PrecipFlagDecoder.decode(snowBytes, requestedSlot: wrong))
        #else
        throw XCTSkip("PrecipFlag goldens need Compression, ImageIO and CryptoKit (macOS). Skipped on Linux.")
        #endif
    }

    func testGoldenTilesAndBombs() throws {
        #if canImport(Compression) && canImport(ImageIO) && canImport(CryptoKit)
        let expected = try Self.expected()
        let snow = try Self.field(file: "MRMS_PrecipFlag_00.00_20261128-184400.grib2", valid: "2026-11-28T18:44:00Z", cache: true)
        let hail = try Self.field(file: "MRMS_PrecipFlag_00.00_20260702-220000.grib2", valid: "2026-07-02T22:00:00Z", cache: false)
        let tiles = try XCTUnwrap(expected["goldenTiles"] as? [[String: Any]])
        for tile in tiles { try Self.checkTile(tile, field: snow) }
        try Self.checkTile(XCTUnwrap(expected["goldenHailTile"] as? [String: Any]), field: hail)
        try Self.bombs()
        #else
        throw XCTSkip("PrecipFlag tile goldens and bomb cases need Compression, ImageIO and CryptoKit (macOS). Skipped on Linux.")
        #endif
    }

    #if canImport(Compression) && canImport(ImageIO) && canImport(CryptoKit)
    private static func expected() throws -> [String: Any] {
        let data = try PrecipFixture.data("expected", ext: "json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func field(file: String, valid: String, cache snow: Bool) throws -> PrecipFlagField {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if snow, let cached = cache.snow { return cached }
        if !snow, let cached = cache.hail { return cached }
        let when = try XCTUnwrap(ISO8601DateFormatter().date(from: valid))
        let data = try PrecipFixture.data(file, ext: "gz")
        let decoded = try XCTUnwrap(PrecipFlagDecoder.decode(data, requestedSlot: when))
        if snow { cache.snow = decoded } else { cache.hail = decoded }
        return decoded
    }

    private static func check(_ field: PrecipFlagField, against json: [String: Any], valid: String) throws {
        XCTAssertEqual(field.valid, ISO8601DateFormatter().date(from: valid))
        XCTAssertEqual(field.runCount, (json["rleRuns"] as? NSNumber)?.intValue)
        let flags = try XCTUnwrap(Self.intMap(json["flagCounts"]))
        for (key, count) in flags {
            XCTAssertEqual(field.flagCounts[Int(key)!], count, key)
        }
        var classCounts: [Int: Int] = [:]
        var hasher = SHA256()
        field.withEachClassRow { row in
            hasher.update(data: Data(row))
            for value in row { classCounts[Int(value), default: 0] += 1 }
        }
        XCTAssertEqual(Self.hex(hasher.finalize()), json["classGridSha256"] as? String)
        let classes = try XCTUnwrap(Self.intMap(json["classCounts"]))
        for (key, count) in classes { XCTAssertEqual(classCounts[Int(key)!, default: 0], count, key) }
        let samples = try XCTUnwrap(json["samples"] as? [[String: Any]])
        XCTAssertEqual(samples.count, 20)
        for sample in samples {
            let lat = try XCTUnwrap(sample["lat"] as? Double)
            let lon = try XCTUnwrap(sample["lon"] as? Double)
            XCTAssertEqual(Int(field.sample(latitude: lat, longitude: lon)), sample["class"] as? Int, sample["name"] as? String ?? "")
        }
    }

    private static func checkTile(_ json: [String: Any], field: PrecipFlagField) throws {
        let name = try XCTUnwrap(json["input"] as? String)
        let stem = (name as NSString).deletingPathExtension
        let data = try PrecipFixture.data(stem, ext: "png")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let z = try XCTUnwrap(json["z"] as? Int)
        let x = try XCTUnwrap(json["x"] as? Int)
        let y = try XCTUnwrap(json["y"] as? Int)
        let types = field.typeTile(z: z, x: x, y: y)
        XCTAssertEqual(Self.sha(types), json["typeTileSha256"] as? String)
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpaceCreateDeviceRGB()
        var px = RadarTilePacker.render(image, space: space)
        XCTAssertEqual(Self.sha(px), json["inputRGBASha256"] as? String)
        let alpha = stride(from: 3, to: px.count, by: 4).map { px[$0] }
        let stats = PrecipTypeRecolor.apply(rgba: &px, types: types, palette: .n0q)
        XCTAssertEqual(stride(from: 3, to: px.count, by: 4).map { px[$0] }, alpha)
        XCTAssertEqual(stats.lutMisses, json["lutMisses"] as? Int)
        XCTAssertEqual(Self.sha(px), json["outputRGBASha256"] as? String)
        var recoloured = 0
        var colours = Set<UInt32>()
        for i in 0..<(px.count / 4) {
            let o = i * 4
            if px[o + 3] > 0, types[i] >= 2 { recoloured += 1 }
            // make_golden's uniq is the set of RGBA tuples over every pixel, including transparent ones.
            let key = UInt32(px[o]) << 24 | UInt32(px[o + 1]) << 16 | UInt32(px[o + 2]) << 8 | UInt32(px[o + 3])
            colours.insert(key)
        }
        XCTAssertEqual(recoloured, json["recoloredPixels"] as? Int)
        XCTAssertLessThanOrEqual(colours.count, 256)
        XCTAssertEqual(colours.count, json["outputUniqueColors"] as? Int)
        if !types.contains(where: { $0 >= 2 }) {
            var copy = RadarTilePacker.render(image, space: space)
            _ = PrecipTypeRecolor.apply(rgba: &copy, types: [UInt8](repeating: 0, count: types.count), palette: .n0q)
            XCTAssertEqual(copy, RadarTilePacker.render(image, space: space))
        }
        let bridged = PrecipTypeCG.recolorComposite(image, tile: .init(z: z, x: x, y: y), types: types, mask: nil)
        if types.contains(where: { $0 >= 2 }) {
            XCTAssertNotNil(bridged)
            XCTAssertEqual(bridged?.lutMisses, 0)
        } else {
            XCTAssertNil(bridged)
        }
    }

    private static func bombs() throws {
        let data = try PrecipFixture.data("MRMS_PrecipFlag_00.00_20261128-184400.grib2", ext: "gz")
        let bytes = [UInt8](data)
        XCTAssertNil(PrecipFlagDecoder.decode(Data(bytes.dropLast(8)), requestedSlot: nil))
        var flipped = bytes
        flipped[80] ^= 0xFF
        XCTAssertNil(PrecipFlagDecoder.decode(Data(flipped), requestedSlot: nil))
        var crc = bytes
        crc[crc.count - 8] ^= 0xFF
        XCTAssertNil(PrecipFlagDecoder.decode(Data(crc), requestedSlot: nil))
        var huge = bytes
        let big = UInt32(PrecipFlagDecoder.maxInflatedBytes + 1)
        huge[huge.count - 4] = UInt8(big & 0xFF)
        huge[huge.count - 3] = UInt8((big >> 8) & 0xFF)
        huge[huge.count - 2] = UInt8((big >> 16) & 0xFF)
        huge[huge.count - 1] = UInt8((big >> 24) & 0xFF)
        XCTAssertNil(PrecipFlagDecoder.decode(Data(huge), requestedSlot: nil))
        let member = try PrecipGzip.parse(bytes)
        var grib = [UInt8](repeating: 0, count: member.isize)
        let produced = grib.withUnsafeMutableBytes { dst in
            member.deflate.withUnsafeBytes { src in
                compression_decode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self), dst.count,
                                          src.baseAddress!.assumingMemoryBound(to: UInt8.self), src.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        XCTAssertEqual(produced, member.isize)
        XCTAssertNil(PrecipFlagDecoder.decode(Self.regzip(Self.withFDICT(grib)), requestedSlot: nil))
        let bomb = Self.withExtraRow(grib)
        XCTAssertNotEqual(bomb, grib)
        XCTAssertNil(PrecipFlagDecoder.decode(Self.regzip(bomb), requestedSlot: nil))
    }

    /// Sets the zlib FDICT bit inside the first IDAT and repairs that chunk's CRC. IHDR stays 3500×7000.
    private static func withFDICT(_ grib: [UInt8]) -> [UInt8] {
        var bytes = grib
        guard let range = idatPayload(bytes) else { return bytes }
        var flg = bytes[range.lowerBound + 1] | 0x20
        let cmf = bytes[range.lowerBound]
        var spins = 0
        while (UInt16(cmf) << 8 | UInt16(flg)) % 31 != 0, spins < 64 {
            flg = (flg &+ 1) | 0x20
            spins += 1
        }
        bytes[range.lowerBound + 1] = flg
        writeCRC(&bytes, payload: range)
        return bytes
    }

    /// Recompresses every IDAT, concatenated, plus one extra row, as a single chunk.
    /// IHDR stays 3500×7000 so the overflow probe fires.
    private static func withExtraRow(_ grib: [UInt8]) -> [UInt8] {
        guard let span = idatSpan(grib), span.payload.count > 6 else { return grib }
        let payload = span.payload
        let deflate = Array(payload[2..<(payload.count - 4)])
        let expected = 3500 * 7001
        var rows = [UInt8](repeating: 0, count: expected + 7001)
        let n = rows.withUnsafeMutableBytes { dst in
            deflate.withUnsafeBytes { src in
                compression_decode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self), expected,
                                          src.baseAddress!.assumingMemoryBound(to: UInt8.self), src.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        XCTAssertEqual(n, expected)
        guard n == expected else { return grib }
        var compressed = [UInt8](repeating: 0, count: rows.count)
        let wrote = compressed.withUnsafeMutableBytes { dst in
            rows.withUnsafeBytes { src in
                compression_encode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self), dst.count,
                                          src.baseAddress!.assumingMemoryBound(to: UInt8.self), rows.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        XCTAssertGreaterThan(wrote, 0)
        guard wrote > 0 else { return grib }
        var idat = [UInt8](payload[0..<2])
        idat.append(contentsOf: compressed.prefix(wrote))
        var adler = PrecipAdler()
        rows.withUnsafeBufferPointer { adler.update($0) }
        idat.append(contentsOf: PrecipBytes.be32(adler.finish()))
        var bytes = grib
        bytes.replaceSubrange(span.chunks, with: PrecipSynthetic.chunk("IDAT", idat))
        let sectionAt = 170
        // section 7 length includes its own header; the end marker is the last 4 bytes.
        let s7 = UInt32((bytes.count - 4) - sectionAt)
        bytes[sectionAt] = UInt8((s7 >> 24) & 0xFF)
        bytes[sectionAt + 1] = UInt8((s7 >> 16) & 0xFF)
        bytes[sectionAt + 2] = UInt8((s7 >> 8) & 0xFF)
        bytes[sectionAt + 3] = UInt8(s7 & 0xFF)
        let total = UInt64(bytes.count)
        for (i, shift) in stride(from: 56, through: 0, by: -8).enumerated() {
            bytes[8 + i] = UInt8((total >> shift) & 0xFF)
        }
        return bytes
    }

    /// All IDAT payloads in order, and the span from the first chunk's length field through the last chunk's CRC.
    private static func idatSpan(_ bytes: [UInt8]) -> (chunks: Range<Int>, payload: [UInt8])? {
        let sig: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        guard let png = indexOf(sig, in: bytes) else { return nil }
        var i = png + 8
        var start: Int?
        var end = 0
        var payload: [UInt8] = []
        let idat = Array("IDAT".utf8)
        let iend = Array("IEND".utf8)
        while i + 12 <= bytes.count {
            let length = Int(UInt32(bytes[i]) << 24 | UInt32(bytes[i + 1]) << 16 | UInt32(bytes[i + 2]) << 8 | UInt32(bytes[i + 3]))
            let data = i + 8
            let next = data + length + 4
            guard length >= 0, next <= bytes.count else { return nil }
            let name = Array(bytes[(i + 4)..<data])
            if name == idat {
                if start == nil { start = i }
                end = next
                payload.append(contentsOf: bytes[data..<(data + length)])
            } else if start != nil {
                break
            }
            if name == iend { break }
            i = next
        }
        guard let start, end > start else { return nil }
        return (start..<end, payload)
    }

    private static func idatPayload(_ bytes: [UInt8]) -> Range<Int>? {
        guard let at = indexOf(Array("IDAT".utf8), in: bytes) else { return nil }
        let start = at..<(at + 4)
        let lengthAt = start.lowerBound - 4
        let length = Int(UInt32(bytes[lengthAt]) << 24 | UInt32(bytes[lengthAt + 1]) << 16 | UInt32(bytes[lengthAt + 2]) << 8 | UInt32(bytes[lengthAt + 3]))
        let data = start.upperBound
        return data..<(data + length)
    }

    private static func writeCRC(_ bytes: inout [UInt8], payload: Range<Int>) {
        let crc = PalettePNG.crc32(bytes[(payload.lowerBound - 4)..<payload.upperBound])
        let at = payload.upperBound
        bytes[at] = UInt8((crc >> 24) & 0xFF)
        bytes[at + 1] = UInt8((crc >> 16) & 0xFF)
        bytes[at + 2] = UInt8((crc >> 8) & 0xFF)
        bytes[at + 3] = UInt8(crc & 0xFF)
    }

    private static func regzip(_ raw: [UInt8]) -> Data {
        var dst = [UInt8](repeating: 0, count: raw.count)
        let n = dst.withUnsafeMutableBytes { out in
            raw.withUnsafeBytes { src in
                compression_encode_buffer(out.baseAddress!.assumingMemoryBound(to: UInt8.self), out.count,
                                          src.baseAddress!.assumingMemoryBound(to: UInt8.self), src.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        var gz: [UInt8] = [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255]
        gz.append(contentsOf: dst.prefix(n))
        let crc = PalettePNG.crc32(raw[...])
        let size = UInt32(raw.count)
        gz.append(UInt8(crc & 0xFF)); gz.append(UInt8((crc >> 8) & 0xFF))
        gz.append(UInt8((crc >> 16) & 0xFF)); gz.append(UInt8((crc >> 24) & 0xFF))
        gz.append(UInt8(size & 0xFF)); gz.append(UInt8((size >> 8) & 0xFF))
        gz.append(UInt8((size >> 16) & 0xFF)); gz.append(UInt8((size >> 24) & 0xFF))
        return Data(gz)
    }

    private static func indexOf(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard !needle.isEmpty, needle.count <= haystack.count else { return nil }
        let last = haystack.count - needle.count
        for i in 0...last where Array(haystack[i..<(i + needle.count)]) == needle { return i }
        return nil
    }

    private static func intMap(_ value: Any?) -> [String: Int]? {
        guard let raw = value as? [String: Any] else { return nil }
        var out: [String: Int] = [:]
        for (key, item) in raw {
            guard let number = item as? NSNumber else { return nil }
            out[key] = number.intValue
        }
        return out
    }

    private static func sha(_ bytes: [UInt8]) -> String { hex(SHA256.hash(data: Data(bytes))) }
    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
    #endif
}
