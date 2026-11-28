import Foundation
import Testing
@testable import SkylineCore

struct PrecipFlagDecoderTests {
    @Test func productionGridConstants() {
        let spec = PrecipGridSpec.production
        #expect(spec.width == 7000 && spec.height == 3500 && spec.pointCount == 24_500_000)
        #expect(spec.microLa1 == 54_995_000)
        #expect(spec.microLo1 == 230_005_000)
        #expect(spec.microDelta == 10_000)
        #expect(spec.inflatedPNGBytes == 3500 * 7001)
    }

    @Test func smallGridRoundTripsClassesAndTime() throws {
        let field = try #require(PrecipSynthetic.decode(PrecipSynthetic.wrapped()))
        #expect(field.valid == PrecipSynthetic.valid)
        #expect(field.runCount == 6)
        #expect(field.class(row: 0, col: 2) == 2)
        #expect(field.class(row: 1, col: 0) == 3)
        #expect(field.class(row: 1, col: 1) == 1)
        #expect(field.class(row: 1, col: 2) == 0)
        #expect(field.flagCounts[3] == 1)
        #expect(field.flagCounts[7] == 1)
        #expect(field.flagCounts[-3] == 1)
        #expect(field.heldBytes < 1_500_000)
        #expect(field.sample(latitude: 54.995, longitude: -129.975) == 2)
        #expect(field.sample(latitude: 80, longitude: 0) == 0)
        var assembler = PrecipRowAssembler(width: 4, height: 2)
        let row = [UInt8](repeating: 0, count: 5)
        let fed = row.withUnsafeBufferPointer { assembler.feed($0) { _ in true } }
        #expect(fed)
        #expect(assembler.retainedBytes == 2 * 5)
    }

    @Test func allFiveFiltersRoundTrip() throws {
        for filter: UInt8 in 0...4 {
            let field = try #require(PrecipSynthetic.decode(PrecipSynthetic.wrapped(filters: [filter, filter])))
            #expect(field.class(row: 0, col: 2) == 2, "filter \(filter)")
            #expect(field.class(row: 1, col: 0) == 3, "filter \(filter)")
        }
    }

    @Test func filterByteAboveFourIsRejected() {
        var rows = PrecipSynthetic.samples.map { [0] + $0 }
        rows[0][0] = 5
        let message = PrecipSynthetic.grib(png: PrecipSynthetic.png(rows: rows))
        #expect(PrecipSynthetic.decode(Data(PrecipSynthetic.gzip(message))) == nil)
    }

    @Test func wrongRowCountIsRejected() {
        let one = [PrecipSynthetic.samples[0]]
        let short = PrecipSynthetic.grib(png: PrecipSynthetic.png(rows: one.map { [0] + $0 }))
        #expect(PrecipSynthetic.decode(Data(PrecipSynthetic.gzip(short))) == nil)
        var extra = PrecipSynthetic.samples.map { [0] + $0 }
        extra.append([0, 3, 3, 3, 3])
        let long = PrecipSynthetic.grib(png: PrecipSynthetic.png(rows: extra))
        #expect(PrecipSynthetic.decode(Data(PrecipSynthetic.gzip(long))) == nil)
    }

    @Test func runCapRejectsTheFrame() {
        #expect(PrecipSynthetic.decode(PrecipSynthetic.wrapped(), maxRuns: 2) == nil)
        #expect(PrecipSynthetic.decode(PrecipSynthetic.wrapped(), maxRuns: 6) != nil)
    }

    @Test func bankersRoundingMatchesPython() {
        let spec = PrecipGridSpec.production
        let field = PrecipFlagField(valid: PrecipSynthetic.valid, spec: spec,
                                   rowStart: [UInt32](repeating: 0, count: spec.height + 1), runEnd: [], runClass: [])
        // These are the values `np.rint` returns. 3.5 in decimal is 3.4999… in Float64, so it rounds to 3.
        #expect(field.gridIndex(latitude: 54.97, longitude: -129.97)?.row == 2)
        #expect(field.gridIndex(latitude: 54.97, longitude: -129.97)?.col == 3)
        #expect(field.gridIndex(latitude: 54.96, longitude: -129.96)?.row == 3)
        #expect(field.gridIndex(latitude: 54.96, longitude: -129.96)?.col == 3)
        #expect(field.gridIndex(latitude: 54.99, longitude: -129.99)?.row == 0)
        #expect(field.gridIndex(latitude: 54.99, longitude: -129.99)?.col == 0)
        #expect(field.gridIndex(latitude: 54.98, longitude: -129.98)?.col == 2)
        #expect(field.gridIndex(latitude: 90, longitude: 0) == nil)
    }

    @Test func streamingAdlerMatchesPalettePNG() {
        var bytes = [UInt8](repeating: 0, count: 6000)
        for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: i &* 17) }
        var rolling = PrecipAdler()
        bytes.withUnsafeBufferPointer { rolling.update($0) }
        #expect(rolling.finish() == PalettePNG.adler32(bytes))
    }

    @Test func gzipFlagCombinationsAndRejections() throws {
        let payload = Array(PrecipSynthetic.wrapped())
        let combos: [(UInt8, [UInt8], [UInt8]?)] = [
            (0, [], nil),
            (0x04, [1, 2, 3], nil),
            (0x08, [], Array("MRMS.grib2".utf8) + [0]),
            (0x10, [], Array("comment".utf8) + [0]),
            (0x02, [], nil),
            (0x1E, [9], Array("n".utf8) + [0]),
        ]
        for (flg, extra, text) in combos {
            let name = flg & 0x08 != 0 ? text : nil
            let comment = flg & 0x10 != 0 ? text : nil
            let wrapped = PrecipSynthetic.gzip(payload, flg: flg, extra: extra, name: name, comment: comment)
            let member = try PrecipGzip.parse(wrapped)
            #expect(member.deflate == payload)
            #expect(member.crc == PalettePNG.crc32(payload[...]))
        }
        #expect(throws: Error.self) { try PrecipGzip.parse(PrecipSynthetic.gzip(payload, flg: 0xE0)) }
        #expect(throws: Error.self) { try PrecipGzip.parse([0x1F, 0x8B, 8, 0]) }
        // A member missing its last trailer byte fails the CRC check once inflated.
        #expect(PrecipSynthetic.decode(Data(Array(PrecipSynthetic.wrapped()).dropLast())) == nil)
        let longName = [UInt8](repeating: 0x41, count: 1024)
        #expect(throws: Error.self) { try PrecipGzip.parse(PrecipSynthetic.gzip(payload, flg: 0x08, name: longName)) }
        let capped = [UInt8](repeating: 0x41, count: 1023) + [0]
        _ = try PrecipGzip.parse(PrecipSynthetic.gzip(payload, flg: 0x08, name: capped))
        #expect(throws: Error.self) {
            try PrecipGzip.parse(PrecipSynthetic.gzip(payload, isize: UInt32(PrecipFlagDecoder.maxInflatedBytes + 1)))
        }
        let badCRC = PrecipSynthetic.gzip(payload, crc: 0x12345678)
        #expect(PrecipFlagDecoder.decode(Data(badCRC), requestedSlot: nil, using: IdentityInflate(), spec: PrecipSynthetic.spec) == nil)
    }

    @Test func identityRejectionsCoverTheGribContract() throws {
        let base = PrecipSynthetic.wrapped()
        #expect(PrecipSynthetic.decode(base, slot: PrecipSynthetic.valid.addingTimeInterval(60)) == nil)
        func flipped(_ index: Int, _ value: UInt8) -> Data {
            var raw = Array(base)
            // base is gzip(grib). Payload starts after a 10-byte header.
            raw[10 + index] = value
            let payload = Array(raw[10..<(raw.count - 8)])
            return Data(PrecipSynthetic.gzip(payload))
        }
        // Significance of reference time, section 1 index 11, section starts at 16.
        #expect(PrecipSynthetic.decode(flipped(16 + 11, 1)) == nil)
        // Section number 3 changed to 2: not the required order.
        #expect(PrecipSynthetic.decode(flipped(16 + 21 + 4, 2)) == nil)
        // Category.
        #expect(PrecipSynthetic.decode(flipped(16 + 21 + 72 + 9, 1)) == nil)
        // Forecast time high byte.
        #expect(PrecipSynthetic.decode(flipped(16 + 21 + 72 + 18, 1)) == nil)
        // Reference-value byte (not exactly −3.0f).
        let refAt = 16 + 21 + 72 + 34 + 11
        #expect(PrecipSynthetic.decode(flipped(refAt, 0xC1)) == nil)
        // A byte after the end marker. Rebuild with a longer total length.
        var message = PrecipSynthetic.grib(png: PrecipSynthetic.png(rows: PrecipSynthetic.samples.map { [0] + $0 }))
        message.append(0)
        message[8] = 0 // total length no longer matches; either mismatch rejects
        #expect(PrecipSynthetic.decode(Data(PrecipSynthetic.gzip(message))) == nil)
        // zlib FDICT bit, checksum repaired so the rejection is the dictionary flag.
        var flg: UInt8 = 0x20
        var spins = 0
        while (UInt16(0x78) << 8 | UInt16(flg)) % 31 != 0, spins < 64 {
            flg = (flg &+ 1) | 0x20
            spins += 1
        }
        #expect(flg & 0x20 != 0)
        let dictated = PrecipSynthetic.png(rows: PrecipSynthetic.samples.map { [0] + $0 }, flg: flg)
        #expect(PrecipSynthetic.decode(Data(PrecipSynthetic.gzip(PrecipSynthetic.grib(png: dictated)))) == nil)
        // Adler trailer that does not match the streamed sum.
        let badAdler = PrecipSynthetic.png(rows: PrecipSynthetic.samples.map { [0] + $0 }, adler: 1)
        #expect(PrecipSynthetic.decode(Data(PrecipSynthetic.gzip(PrecipSynthetic.grib(png: badAdler)))) == nil)
    }

    @Test func typeTileReadsTheCellUnderThePixel() throws {
        let field = try #require(PrecipSynthetic.decode(PrecipSynthetic.wrapped()))
        let hit = field.sample(latitude: 54.995, longitude: PrecipSynthetic.spec.lon0 + 2 * PrecipSynthetic.spec.delta)
        #expect(hit == 2)
        let tile = field.typeTile(z: 7, x: 0, y: 0, size: 8)
        #expect(tile.count == 64)
    }

    @Test func linuxPublicDecodeReturnsNil() throws {
        #if canImport(Compression)
        #expect(Bool(true))
        #else
        let data = try PrecipFixture.data("MRMS_PrecipFlag_00.00_20261128-184400.grib2", ext: "gz")
        #expect(PrecipFlagDecoder.decode(data, requestedSlot: nil) == nil)
        let hail = try PrecipFixture.data("MRMS_PrecipFlag_00.00_20260702-220000.grib2", ext: "gz")
        #expect(PrecipFlagDecoder.decode(hail, requestedSlot: PrecipSynthetic.valid) == nil)
        #endif
    }
}
