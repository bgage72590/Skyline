import Foundation
import Testing
@testable import SkylineCore

/// A national field used to be a run for every stretch of one value, down to −32 dBZ: 6 bytes a cell in textured
/// rain, 9 to 21 MB a field, in arrays with room to spare that wasn't counted. It is now only what can be drawn,
/// each row packed the smallest way, in arrays of their own size.
struct MRMSFieldMemoryTests {
    // MARK: Echo under 0 dBZ

    @Test func echoUnderZeroIsNotStored() throws {
        #expect(MRMSDecoder.floorTenths == Int16(RadarPalette.echoFloorDBZ * 10))
        #expect(MRMSDecoder.floorTenths == 0)
        // Outside the domain, 0.0, −0.5, −10.0, −32.0, 0.5, 16.0, and the product's "no echo" (−99.9).
        let samples: [UInt16] = [0, 9990, 9985, 9890, 9670, 9995, 10150, 8991]
        let wanted: [Int16?] = [nil, 0, nil, nil, nil, 5, 160, nil]
        #expect(samples.map { MRMSDecoder.tenths(sample: $0) } == wanted)

        // The second row has nothing but echo under zero.
        let weak: [UInt16] = [9985, 9985, 9890, 9890, 9670, 9670, 9989, 9989]
        let field = try #require(MRMSDecoder.decode(Data(MRMSTests().synthetic([samples, weak]))))
        #expect(field.runCount == 3)
        // The two touching cells are packed into one stretch.
        #expect(field.rowStart == [0, 2, 2])
        for col in 0..<8 {
            #expect(field.tenths(row: 0, col: col) == wanted[col], "col \(col)")
            #expect(field.tenths(row: 1, col: col) == nil, "col \(col)")
        }
        let spec = field.spec
        #expect(field.reflectivity(latitude: spec.lat0, longitude: spec.lon0 + 1 * spec.delta) == 0.0)
        #expect(field.reflectivity(latitude: spec.lat0, longitude: spec.lon0 + 2 * spec.delta) == nil)
        #expect(field.reflectivity(latitude: spec.lat0, longitude: spec.lon0 + 6 * spec.delta) == 16.0)
        // What it was: the three weak cells of the first row and all of the second were runs too.
        let before = RadarLoopMemoryFixture.before([samples, weak], spec: spec)
        #expect(before.runCount == 10)
        #expect(before.tenths(row: 0, col: 3) == -100)
    }

    /// The shadow log reads a field under the pin. "The radar covers the pin and shows nothing" must stay apart from
    /// "the radar says nothing about the pin", and rain (15 dBZ) must read as it did.
    @Test func noEchoAndOffTheGridStillReadApartUnderThePin() throws {
        let pin = Coordinate(latitude: 40.71, longitude: -74.01) // New York, row 20, column 20
        let spec = PrecipGridSpec(width: 40, height: 40, lat0: pin.latitude + 20 * 0.01, lon0: pin.longitude - 20 * 0.01, delta: 0.01)
        let away = Coordinate(latitude: 45.0, longitude: -74.5)
        // Every cell the same: −10, 0, 5, 14.5, 15 and 16 dBZ, then outside the domain.
        let cases: [(sample: UInt16, dbz: Double?)] = [(9890, nil), (9990, 0.0), (10040, 5.0), (10135, 14.5),
                                                       (10140, 15.0), (10150, 16.0), (0, nil)]
        for (sample, dbz) in cases {
            let rows = [[UInt16]](repeating: [UInt16](repeating: sample, count: spec.width), count: spec.height)
            let field = try #require(RadarLoopMemoryFixture.after(rows, spec: spec))
            let before = RadarLoopMemoryFixture.before(rows, spec: spec)
            let echo = try #require(RadarPinEcho.sample(field, at: pin), "sample \(sample)")
            let old = try #require(RadarPinEcho.sample(before, at: pin), "sample \(sample)")
            #expect(echo.source == .mrms)
            #expect(echo.dbz == dbz, "sample \(sample)")
            #expect(echo.near == dbz, "sample \(sample)")
            #expect(echo.hasEcho == old.hasEcho, "sample \(sample)")
            #expect(echo.hasEcho == ((dbz ?? -1) >= RadarPinEcho.echoDBZ), "sample \(sample)")
            // From 0 dBZ up the numbers are the same. Under it, the old field had one and this has none.
            if let dbz { #expect(old.dbz == dbz && old.near == dbz) }
            #expect(RadarPinEcho.sample(field, at: away) == nil)
            #expect(RadarPinEcho.sample(RadarScan(file: "MRMS/1", grid: .field(field)), at: pin) == echo)
        }
        #expect(RadarPinEcho.sample(RadarLoopMemoryFixture.before([[9890]], spec: PrecipGridSpec(width: 1, height: 1, lat0: pin.latitude, lon0: pin.longitude, delta: 0.01)),
                                    at: pin)?.dbz == -10.0)
    }

    // MARK: What a field weighs

    @Test func heldBytesCountsWhatIsAllocatedNotWhatIsUsed() {
        let spec = PrecipGridSpec(width: 3, height: 1, lat0: 40.0, lon0: -74.0, delta: 0.01)
        let values: [Int16] = [50, 100, 150]
        var roomy: [Int16] = []
        roomy.reserveCapacity(100_000)
        roomy.append(contentsOf: values)
        let tight = MRMSField(valid: RadarLoopMemoryFixture.valid, spec: spec, rowStart: [0, 3], runStart: [0, 1, 2], runEnd: [1, 2, 3], runTenths: values)
        let loose = MRMSField(valid: RadarLoopMemoryFixture.valid, spec: spec, rowStart: [0, 3], runStart: [0, 1, 2], runEnd: [1, 2, 3], runTenths: roomy)
        #expect(tight.heldBytes < 1_000)
        #expect(loose.heldBytes >= 100_000 * MemoryLayout<Int16>.stride)
        #expect(loose.heldBytes == tight.heldBytes - values.capacity * 2 + roomy.capacity * 2)
        #expect((0..<3).map { loose.tenths(row: 0, col: $0) } == (0..<3).map { tight.tenths(row: 0, col: $0) })
        // The cache and the loop count a scan by this number.
        #expect(RadarScan(file: "MRMS/1", grid: .field(loose)).heldBytes == loose.heldBytes)
    }

    @Test func aDecodedFieldCarriesNoSpareRoom() throws {
        func roomy<Element>(_ values: [Element]) -> [Element] {
            var out: [Element] = []
            out.reserveCapacity(20_000)
            out.append(contentsOf: values)
            return out
        }
        let grown = roomy([Int16](repeating: 7, count: 10))
        let exact = MRMSPNG.exactSized(grown)
        #expect(grown.capacity >= 20_000)
        #expect(exact == grown)
        #expect(exact.capacity < 64)
        #expect(MRMSPNG.exactSized(exact).capacity == exact.capacity)
        #expect(MRMSPNG.exactSized(roomy([UInt8]())).capacity == 0)

        // What the builder hands over grew by appending. The field copies each array to its own size.
        let spec = PrecipGridSpec(width: 10, height: 1, lat0: 40.0, lon0: -74.0, delta: 0.01)
        let rows = MRMSPNG.Rows(runCount: 2, rowStart: roomy([0, 2]), rowValue: roomy([0]), rowPacking: roomy([MRMSField.Packing.runs]),
                                segStart: roomy([0, 5]), segEnd: roomy([2, 9]), wide: roomy([10, 20]), narrow: roomy([]))
        let field = rows.field(valid: RadarLoopMemoryFixture.valid, spec: spec)
        #expect(field.heldBytes < 1_000)
        #expect((0..<10).map { field.tenths(row: 0, col: $0) } == [10, 10, nil, nil, nil, 20, 20, 20, 20, nil])

        // And a field the decoder made holds what it uses. An allocation is rounded up a little.
        let samples = RadarLoopMemoryFixture.textured(width: 200, height: 60, seed: 7)
        let decoded = try #require(MRMSDecoder.decode(Data(MRMSTests().synthetic(samples))))
        let used = RadarLoopMemoryFixture.usedBytes(decoded)
        #expect(used > 10_000)
        #expect(decoded.heldBytes >= used)
        #expect(decoded.heldBytes <= used + 7 * 1_024)
    }

    // MARK: Packing

    @Test func eachRowIsStoredTheSmallestWay() throws {
        let width = 64
        var flat = [UInt16](repeating: 0, count: width)
        for col in 0..<20 { flat[col] = 10090 }  // 10.0 dBZ
        for col in 30..<50 { flat[col] = 10195 } // 20.5 dBZ
        // No two neighbours alike. On the half-dBZ step, and one tenth off it.
        var onStep: [UInt16] = []
        for col in 0..<width {
            let step = (col * 37) % 120
            onStep.append(UInt16(9990 + step * 5))
        }
        var offStep: [UInt16] = []
        for col in 0..<width {
            let step = (col * 37) % 120
            offStep.append(UInt16(9990 + step * 5 + 1))
        }
        var pair = [UInt16](repeating: 0, count: width)
        pair[9] = 10090; pair[10] = 10090
        var single = [UInt16](repeating: 0, count: width)
        single[40] = 10091
        var dots = [UInt16](repeating: 0, count: width)
        dots[3] = 10090; dots[12] = 10140
        let rows: [[UInt16]] = [[UInt16](repeating: 0, count: width), flat, onStep, offStep, pair, single, dots]

        var builder = MRMSPNG.RowBuilder(width: width, height: rows.count, maxBytes: Int.max)
        var bytes: [Int] = []
        for row in rows {
            let before = builder.bytes
            let added = builder.add(row)
            #expect(added)
            bytes.append(builder.bytes - before)
        }
        #expect(builder.finished && !builder.isTooBig)
        // Nothing; two runs; a stretch of bytes; a stretch of 16-bit cells; a tie, which goes to runs, twice; and two
        // lone cells, which are a byte smaller as stretches.
        #expect(bytes == [0, 12, 4 + 64, 4 + 128, 6, 6, 10])
        let spec = PrecipGridSpec(width: width, height: rows.count, lat0: 40.0, lon0: -74.0, delta: 0.01)
        let field = builder.result.field(valid: RadarLoopMemoryFixture.valid, spec: spec)
        let runs = MRMSField.Packing.runs, wide = MRMSField.Packing.wide, narrow = MRMSField.Packing.narrow
        #expect(field.rowPacking == [runs, runs, narrow, wide, runs, runs, narrow])
        #expect(field.runCount == 0 + 2 + 64 + 64 + 1 + 1 + 2)
        #expect(RadarLoopMemoryFixture.differences(field, RadarLoopMemoryFixture.before(rows, spec: spec)) == 0)
        // It adds up to what was counted: the segments and their values. The three row tables come on top.
        #expect(RadarLoopMemoryFixture.usedBytes(field) == bytes.reduce(0, +) + (rows.count + 1) * 4 + rows.count * 5)
    }

    @Test func aFieldPastItsLimitIsTooBigAndADamagedOneIsUnreadable() throws {
        let width = 64
        var busy: [UInt16] = [] // 68 bytes a row
        for col in 0..<width {
            let step = (col * 37) % 120
            busy.append(UInt16(9990 + step * 5))
        }
        var builder = MRMSPNG.RowBuilder(width: width, height: 4, maxBytes: 100)
        let firstAdd = builder.add(busy)
        #expect(firstAdd)
        let secondAdd = builder.add(busy)
        #expect(!secondAdd)
        #expect(builder.isTooBig && !builder.finished)
        let thirdAdd = builder.add(busy)
        #expect(!thirdAdd)

        let grib = MRMSTests().synthetic([[UInt16]](repeating: busy, count: 4))
        #expect(RadarLoopMemoryFixture.kind(MRMSDecoder.readGRIB(grib, maxBytes: 4 * 68)) == "field")
        #expect(RadarLoopMemoryFixture.kind(MRMSDecoder.readGRIB(grib, maxBytes: 4 * 68 - 1)) == "tooBig")
        #expect(RadarLoopMemoryFixture.kind(MRMSDecoder.read(Data(grib))) == "field")
        #expect(MRMSDecoder.decode(Data(grib))?.runCount == 4 * width)

        // Damaged, cut short, or nothing at all: worth another try, so never "too big".
        var damaged = grib
        damaged[grib.count - 40] ^= 0x55
        #expect(RadarLoopMemoryFixture.kind(MRMSDecoder.read(Data(damaged))) == "unreadable")
        #expect(RadarLoopMemoryFixture.kind(MRMSDecoder.readGRIB(damaged, maxBytes: 1)) == "unreadable")
        #expect(RadarLoopMemoryFixture.kind(MRMSDecoder.read(Data(grib.dropLast(9)))) == "unreadable")
        #expect(RadarLoopMemoryFixture.kind(MRMSDecoder.read(Data())) == "unreadable")
        #expect(MRMSDecoder.decode(Data(damaged)) == nil)
        // A busy CONUS volume packs to 4–5 MB, and what was refused before (2.5 million runs) weighed this much.
        #expect(MRMSDecoder.maxFieldBytes == 2_500_000 * 6)
    }

    // MARK: The same picture

    /// Every way a row is packed reads and paints as the runs it replaces, for all that the painter draws.
    @Test func packedRowsReadAndPaintLikeTheRunsTheyReplace() throws {
        let spec = PrecipGridSpec(width: 400, height: 96, lat0: 42.995, lon0: -74.995, delta: 0.01)
        let samples = RadarLoopMemoryFixture.textured(width: spec.width, height: spec.height, seed: 2026)
        let before = RadarLoopMemoryFixture.before(samples, spec: spec)
        let after = try #require(RadarLoopMemoryFixture.after(samples, spec: spec))
        #expect(Set(after.rowPacking) == [MRMSField.Packing.runs, MRMSField.Packing.wide, MRMSField.Packing.narrow])
        #expect(Set(before.rowPacking) == [MRMSField.Packing.runs])
        #expect(RadarLoopMemoryFixture.differences(after, before) == 0)
        #expect(after.runCount < before.runCount)
        #expect(after.heldBytes * 3 < before.heldBytes)

        var painted = 0
        for request in RadarLoopMemoryFixture.requests(spec) {
            let old = try #require(MRMSRenderer.render(before, request: request))
            let new = try #require(MRMSRenderer.render(after, request: request))
            #expect(new.pixels == old.pixels, "\(request)")
            #expect(new.hasEcho == old.hasEcho, "\(request)")
            #expect((new.width, new.height) == (old.width, old.height))
            painted += RadarLoopMemoryFixture.opaque(new)
        }
        #expect(painted > 100_000)
    }

    /// The file as it is downloaded gives the same field as its rows packed one by one.
    @Test func theDecoderPacksAWholeFileTheSameWay() throws {
        let samples = RadarLoopMemoryFixture.textured(width: 200, height: 60, seed: 11)
        let decoded = try #require(MRMSDecoder.decode(Data(MRMSTests().synthetic(samples))))
        let spec = decoded.spec
        #expect((spec.width, spec.height) == (200, 60))
        let packed = try #require(RadarLoopMemoryFixture.after(samples, spec: spec))
        #expect(decoded.rowPacking == packed.rowPacking)
        #expect(decoded.segStart == packed.segStart && decoded.segEnd == packed.segEnd)
        #expect(decoded.wide == packed.wide && decoded.narrow == packed.narrow)
        #expect(decoded.runCount == packed.runCount)
        #expect(RadarLoopMemoryFixture.differences(decoded, RadarLoopMemoryFixture.before(samples, spec: spec)) == 0)
        for request in RadarLoopMemoryFixture.requests(spec) {
            let old = try #require(MRMSRenderer.render(RadarLoopMemoryFixture.before(samples, spec: spec), request: request))
            #expect(MRMSRenderer.render(decoded, request: request)?.pixels == old.pixels, "\(request)")
        }
    }

    /// In raw mode a cell is painted in its own colour, so the picture can be checked against the samples themselves.
    @Test func everyCellFromZeroUpIsPaintedInItsOwnColour() throws {
        let spec = PrecipGridSpec(width: 60, height: 24, lat0: 42.995, lon0: -74.995, delta: 0.01)
        let samples = RadarLoopMemoryFixture.textured(width: spec.width, height: spec.height, seed: 5)
        let field = try #require(RadarLoopMemoryFixture.after(samples, spec: spec))
        // The whole grid and half a cell around it, 12 pixels to a cell across.
        let x0 = Level2Mercator.x(longitude: spec.lon0 - spec.delta)
        let size = Level2Mercator.x(longitude: spec.lon0 + Double(spec.width) * spec.delta) - x0
        let y0 = Level2Mercator.y(latitude: spec.lat0 + spec.delta)
        let request = RadarRenderRequest(mapX: x0, mapY: y0, mapWidth: size, mapHeight: size, width: 732, height: 732, smooth: false)
        let image = try #require(MRMSRenderer.render(field, request: request))
        var echoes = 0, weak = 0
        for row in 0..<spec.height {
            for col in 0..<spec.width {
                let x = Int((Level2Mercator.x(longitude: spec.lon0 + Double(col) * spec.delta) - x0) / size * Double(image.width))
                let y = Int((Level2Mercator.y(latitude: spec.lat0 - Double(row) * spec.delta) - y0) / size * Double(image.height))
                let i = (y * image.width + x) * 4
                let pixel = Array(image.pixels[i..<i + 4])
                let tenths = Int(samples[row][col]) - 9990
                if samples[row][col] != 0, tenths >= 0, tenths <= 960 {
                    let c = RadarPalette.premultiplied(dbz: Double(tenths) / 10)
                    #expect(pixel == [UInt8(c & 0xFF), UInt8((c >> 8) & 0xFF), UInt8((c >> 16) & 0xFF), UInt8(c >> 24)], "row \(row) col \(col)")
                    echoes += 1
                } else {
                    #expect(pixel[3] == 0, "row \(row) col \(col)")
                    if samples[row][col] != 0, tenths >= -320 { weak += 1 }
                }
            }
        }
        #expect(echoes > 300 && weak > 50)
    }
}

/// While a loop played, was scrubbed, or had been up to 45 seconds ago, every one of its scans was held whatever
/// they weighed, and a field too big to hold was downloaded and decoded again every minute.
struct RadarLoopBudgetTests {
    // MARK: The shared cache

    @Test func aLoopPastItsLimitKeepsTheScansNearestThePlayhead() async {
        let nearest = [6, 7, 5, 8, 4, 9, 3, 10, 2, 11, 1, 12, 0]
        // However the scans come in, the same five stay.
        for order in [Array(0..<13), Array((0..<13).reversed()), nearest, [3, 12, 7, 0, 9, 5, 1, 11, 6, 2, 10, 4, 8]] {
            let cache = RadarScanCache(byteLimit: 0, loopByteLimit: 5 * scanBytes)
            let files = (0..<13).map { SlowFile("OKX/\($0)", minute: $0 * 5, finished: true) }
            cache.holdLoop(nearest.map { files[$0].name })
            for i in order { _ = await cache.scan(files[i].file) }
            #expect((0..<13).filter { cache.scanInMemory(files[$0].name) != nil } == [4, 5, 6, 7, 8], "\(order)")
            #expect(cache.keptBytes == 5 * scanBytes)
            #expect(cache.loopBytes == 5 * scanBytes)
            #expect(files.map(\.starts) == [Int](repeating: 1, count: 13))
        }
    }

    @Test func whenThePlayheadRestsElsewhereTheLoopFollowsIt() async {
        let cache = RadarScanCache(byteLimit: 0, loopByteLimit: 5 * scanBytes)
        let files = (0..<13).map { SlowFile("OKX/\($0)", minute: $0 * 5, finished: true) }
        cache.holdLoop([6, 7, 5, 8, 4, 9, 3, 10, 2, 11, 1, 12, 0].map { files[$0].name })
        for file in files { _ = await cache.scan(file.file) }
        // Now on the newest frame. Until newer scans arrive, the existing scans still fit and stay.
        let newestFirst = (0..<13).reversed().map { files[$0].name }
        cache.holdLoop(newestFirst)
        #expect((0..<13).filter { cache.scanInMemory(files[$0].name) != nil } == [4, 5, 6, 7, 8])
        #expect(cache.loopBytes == 5 * scanBytes)
        _ = await cache.scan(files[12].file)
        #expect((0..<13).filter { cache.scanInMemory(files[$0].name) != nil } == [5, 6, 7, 8, 12])
        #expect(cache.loopBytes == 5 * scanBytes)
        for i in [11, 10, 9] { _ = await cache.scan(files[i].file) }
        #expect((0..<13).filter { cache.scanInMemory(files[$0].name) != nil } == [8, 9, 10, 11, 12])
        #expect(cache.loopBytes == 5 * scanBytes && cache.keptBytes == 5 * scanBytes)
        // The same list again changes nothing, and the loop ending lets all of it go.
        cache.holdLoop(newestFirst)
        #expect(cache.keptBytes == 5 * scanBytes)
        cache.holdLoop([])
        #expect(cache.keptBytes == 0 && cache.loopBytes == 0)
    }

    @Test func scansPastTheLoopLimitCountLikeAnyOtherScan() async {
        let cache = RadarScanCache(byteLimit: 2 * scanBytes, loopByteLimit: 3 * scanBytes)
        let files = (0..<8).map { SlowFile("OKX/\($0)", minute: $0 * 5, finished: true) }
        cache.holdLoop([0, 1, 2, 3, 4, 5, 6, 7].map { files[$0].name })
        for file in files { _ = await cache.scan(file.file) }
        // Three for the loop, nearest the playhead. Of the rest, the two with the newest weather.
        #expect((0..<8).filter { cache.scanInMemory(files[$0].name) != nil } == [0, 1, 2, 6, 7])
        #expect(cache.loopBytes == 3 * scanBytes)
        #expect(cache.keptBytes == 5 * scanBytes)
    }

    @Test func theScanNearestThePlayheadStaysHoweverBigItIs() async {
        let cache = RadarScanCache(byteLimit: 0, loopByteLimit: scanBytes - 1)
        let files = (0..<3).map { SlowFile("OKX/\($0)", minute: $0 * 5, finished: true) }
        cache.holdLoop([1, 2, 0].map { files[$0].name })
        for file in files { _ = await cache.scan(file.file) }
        #expect((0..<3).filter { cache.scanInMemory(files[$0].name) != nil } == [1])
        #expect(cache.loopBytes == scanBytes)
    }

    /// An ordinary national loop is thirteen fields of 1 to 4.3 MB. It is held whole, as it was.
    @Test func aNationalLoopThatFitsIsHeldWholeAndABiggerOneIsCut() async {
        let ordinary = RadarLoopMemoryFixture.weighing(3_000_000) // stays well under 4 MiB even after macOS Array.capacity rounding so 13 fields fit in 64 MiB
        let heavy = RadarLoopMemoryFixture.weighing(8_000_000)
        #expect(13 * ordinary.heldBytes <= RadarScanCache.defaultLoopByteLimit)
        #expect(13 * heavy.heldBytes > RadarScanCache.defaultLoopByteLimit)
        let fits = RadarScanCache.defaultLoopByteLimit / heavy.heldBytes
        #expect((1..<13).contains(fits)) // macOS Array.capacity rounding can push heavy.heldBytes above 8 MiB
        for (field, kept) in [(ordinary, 13), (heavy, fits)] {
            let cache = RadarScanCache()
            let names = (0..<13).map { "MRMS/\($0)" }
            cache.holdLoop(names.reversed())
            for (i, name) in names.enumerated() {
                // The same arrays under thirteen names: thirteen fields to the cache, one field of memory to the test.
                let scan = RadarScan(file: name, grid: .field(RadarLoopMemoryFixture.at(minute: i * 2, field)))
                _ = await cache.scan(RadarScanFile(name: name) { scan })
            }
            // Under the default limits the ones past the loop's share fall under the ordinary limit: two of these fit.
            let spare = kept == 13 ? 0 : RadarScanCache.defaultByteLimit / field.heldBytes
            #expect(names.filter { cache.scanInMemory($0) != nil } == Array(names.suffix(kept + spare)))
            #expect(cache.loopBytes == kept * field.heldBytes)
            #expect(cache.loopBytes <= RadarScanCache.defaultLoopByteLimit)
        }
    }

    @Test func aRefusedFileIsReadOnceAndAFailedOneAgain() async {
        let cache = RadarScanCache()
        let big = Reads(), late = Reads()
        let refused = RadarScanFile.reading("MRMS/big") { big.add(); return .refused }
        let failed = RadarScanFile.reading("MRMS/late") { late.add(); return .failed }
        for _ in 0..<3 {
            #expect(await cache.scan(refused) == nil)
            #expect(await cache.scan(failed) == nil)
        }
        #expect(big.count == 1)
        #expect(late.count == 3)
        #expect(cache.isRefused("MRMS/big") && !cache.isRefused("MRMS/late"))
        #expect(cache.bytes(ofFile: "MRMS/big") == nil)
        // Closing the window forgets the scans, not what is known of the files.
        cache.removeAll()
        #expect(await cache.scan(refused) == nil)
        #expect(big.count == 1)
        // A file that is read later the usual way is found the usual way.
        let scan = RadarScan(file: "MRMS/late", grid: .sweep(sweep()))
        #expect(await cache.scan(RadarScanFile.reading("MRMS/late") { .scan(scan) }) === scan)
        #expect(cache.scanInMemory("MRMS/late") === scan)
    }

    @Test func whatAScanWeighedIsRememberedAfterItIsGone() async {
        let cache = RadarScanCache(byteLimit: 0)
        #expect(cache.bytes(ofFile: "OKX/first") == nil)
        _ = await cache.scan(SlowFile("OKX/first", finished: true).file)
        #expect(cache.scanInMemory("OKX/first") == nil)
        #expect(cache.bytes(ofFile: "OKX/first") == scanBytes)
        cache.removeAll()
        #expect(cache.bytes(ofFile: "OKX/first") == scanBytes)
        // Only so many files are remembered. The one known longest is forgotten first.
        for i in 1..<RadarScanCache.rememberedFiles { _ = await cache.scan(SlowFile("OKX/\(i)", finished: true).file) }
        #expect(cache.bytes(ofFile: "OKX/first") == scanBytes)
        _ = await cache.scan(SlowFile("OKX/last", finished: true).file)
        #expect(cache.bytes(ofFile: "OKX/first") == nil)
        #expect(cache.bytes(ofFile: "OKX/1") == scanBytes && cache.bytes(ofFile: "OKX/last") == scanBytes)
    }

    // MARK: One list of frames

    @Test func aLoopThatFitsHoldsEveryFrame() async {
        var map = BudgetedMap(frames: 13, budget: 13 * scanBytes)
        // Before anything is in, nothing is known to be too big.
        #expect(map.scans.held(around: 12, budget: map.budget) == Array((0..<13).reversed()))
        await map.fetch(shown: 12)
        #expect(map.fetched == [12, 0, 1, 2, 11, 10, 9, 8, 7, 6, 5, 4, 3]) // as before the budget
        #expect(map.inMemory == Array(0..<13))
        #expect(map.scans.held(around: 12, budget: map.budget) == Array((0..<13).reversed()))
        #expect(map.scans.held(around: 12).count == 13) // and under the real budget
        #expect(map.scans.held(around: 6, budget: map.budget) == [6, 7, 5, 8, 4, 9, 3, 10, 2, 11, 1, 12, 0])
        #expect(map.cache.loopBytes == 13 * scanBytes)
    }

    @Test func overBudgetTheFramesNearestThePlayheadStay() async {
        var map = BudgetedMap(frames: 13, budget: 13 * scanBytes)
        await map.fetch(shown: 12)
        let scans = map.scans
        #expect(scans.held(around: 12, budget: 5 * scanBytes) == [12, 11, 10, 9, 8])
        #expect(scans.held(around: 6, budget: 5 * scanBytes) == [6, 7, 5, 8, 4])
        #expect(scans.held(around: 0, budget: 5 * scanBytes) == [0, 1, 2, 3, 4])
        #expect(scans.held(around: 1, budget: 4 * scanBytes) == [1, 2, 0, 3]) // of two as near, the newer
        #expect(scans.held(around: 6, budget: 5 * scanBytes - 1) == [6, 7, 5, 8])
        #expect(scans.held(around: 6, budget: 0) == [6]) // never none
        #expect(scans.held(around: 40, budget: 2 * scanBytes) == [12, 11])
        #expect(RadarLoopScans().held(around: 3).isEmpty)
        #expect(RadarLoopScans.byteBudget == RadarScanCache.defaultLoopByteLimit)
    }

    @Test func aScanThatWasLetGoStillWeighsWhatItDid() async {
        var map = BudgetedMap(frames: 13, budget: 13 * scanBytes)
        await map.fetch(shown: 12)
        #expect(map.scans.release(keeping: [12]).isEmpty)
        #expect(map.scans[11] == nil)
        // Otherwise the frames it had let go would all weigh nothing, and all be fetched again.
        #expect(map.scans.held(around: 12, budget: 5 * scanBytes) == [12, 11, 10, 9, 8])
    }

    @Test func framesWithoutAFileOrWithARefusedOneTakeNoRoom() {
        var scans = RadarLoopScans()
        let files = (0..<6).map { SlowFile("OKX/\($0)", minute: $0 * 5, finished: true) }
        // Frame 3 has no file (a gap, or a forecast frame). Frames 0 and 1 show the same one.
        scans.found([0: files[1].file, 1: files[1].file, 2: files[2].file, 4: files[4].file, 5: files[5].file])
        for frame in [0, 1, 2, 4, 5] {
            #expect(scans.start([frame], slots: 1).count == 1)
            scans.arrived(RadarScan(file: scans.name(of: frame) ?? "", grid: .sweep(sweep())), frame: frame)
        }
        #expect(scans.held(around: 5, budget: 2 * scanBytes) == [5, 4])
        #expect(scans.held(around: 3, budget: 2 * scanBytes) == [4, 2])
        // The file two frames share is counted once: three frames in the room of two scans.
        #expect(scans.held(around: 0, budget: 2 * scanBytes) == [0, 1, 2])
        #expect(scans.name(of: 3) == nil && scans.name(of: 0) == "OKX/1")

        var other = RadarLoopScans()
        other.found([0: files[0].file, 1: files[1].file, 2: files[2].file])
        #expect(other.start([2], slots: 1).count == 1)
        other.arrived(nil, frame: 2, refused: true)
        #expect(other.isRefused(2) && !other.isRefused(1))
        #expect(other.held(around: 2) == [1, 0])
    }

    // MARK: Refused, and failed

    @Test func aFrameWhoseFileWasRefusedIsNeverAskedForAgain() {
        var scans = RadarLoopScans()
        let files = (0..<3).map { SlowFile("MRMS/\($0)", minute: $0 * 2, finished: true) }
        scans.found(Dictionary(uniqueKeysWithValues: files.enumerated().map { ($0.offset, $0.element.file) }))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(scans.start([2, 1], slots: 2, now: start).map(\.frame) == [2, 1])
        scans.arrived(nil, frame: 2, refused: true, now: start) // over the cap
        scans.arrived(nil, frame: 1, now: start)                // the download failed
        #expect(scans.loadingCount == 0)
        #expect(scans.isRefused(2) && !scans.isRefused(1))
        // Inside the minute neither is asked for.
        #expect(scans.start([2, 1], slots: 2, now: start.addingTimeInterval(59)).isEmpty)
        // After it the failed one is, as before. The refused one never: not a minute on, an hour on, or a day on.
        #expect(scans.start([2, 1], slots: 2, now: start.addingTimeInterval(60)).map(\.frame) == [1])
        scans.arrived(nil, frame: 1, now: start.addingTimeInterval(60))
        for later in [120.0, 3_600.0, 86_400.0] {
            let now = start.addingTimeInterval(later)
            #expect(scans.start([2, 1, 0], slots: 3, now: now).map(\.frame) == [1, 0], "\(later)")
            scans.arrived(nil, frame: 1, now: now)
            scans.arrived(nil, frame: 0, now: now)
            #expect(scans.release(keeping: []).isEmpty)
        }
        #expect(scans.isRefused(2))
        // A scan that does arrive isn't taken for a refusal by the flag alone.
        var other = RadarLoopScans()
        other.found([0: files[0].file])
        _ = other.start([0], slots: 1, now: start)
        other.arrived(RadarScan(file: "MRMS/0", grid: .sweep(sweep())), frame: 0, refused: true, now: start)
        #expect(!other.isRefused(0) && other[0] != nil)
    }

    /// A minute, an hour: the map asks its loop again and again. A file over the cap is downloaded and decoded once.
    @Test func anOverCapFileIsReadOnceHoweverLongTheLoopIsUp() async {
        let big = Reads(), late = Reads()
        var map = BudgetedMap(frames: 4, budget: 64 * scanBytes) { frame, file in
            switch frame {
            case 1: RadarScanFile.reading(file.name) { big.add(); return .refused }
            case 2: RadarScanFile.reading(file.name) { late.add(); return .failed }
            default: file
            }
        }
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<10 {
            await map.fetch(shown: 3, now: now)
            now.addTimeInterval(RadarLoopScans.retryAfter)
        }
        #expect(big.count == 1)
        #expect(late.count == 10)
        #expect(map.scans.isRefused(1) && !map.scans.isRefused(2))
        #expect(map.inMemory == [0, 3])
        // The next list of frames with that file knows without reading it.
        var next = BudgetedMap(frames: 4, budget: 64 * scanBytes, cache: map.cache) { frame, file in
            frame == 1 ? RadarScanFile.reading(file.name) { big.add(); return .refused } : file
        }
        #expect(!next.scans.isRefused(1))
        await next.fetch(shown: 3, now: now)
        #expect(next.scans.isRefused(1))
        #expect(big.count == 1)
        #expect(next.inMemory == [0, 2, 3])
    }

    // MARK: A loop over its budget, as a map runs it

    @Test func anOverBudgetLoopSettlesOnTheFramesAroundWhereItRests() async {
        var map = BudgetedMap(frames: 13, budget: 5 * scanBytes)
        await map.fetch(shown: 12)
        // It can't know what a scan weighs before it has one. The frames that play next came first, as always, and
        // were let go again when the ones around the playhead took the room.
        // Two frames load at once, so frame 6 starts alongside frame 7 before the budget is known to be full.
        #expect(map.fetched == [12, 0, 1, 2, 11, 10, 9, 8, 7, 6])
        #expect(map.inMemory == [8, 9, 10, 11, 12])
        #expect(map.scans.heldBytes == 5 * scanBytes)
        #expect(map.cache.loopBytes == 5 * scanBytes && map.cache.keptBytes == 5 * scanBytes)
        #expect(map.mostHeld <= 6 * scanBytes) // the budget, and the one that had just landed
        // Asking again, as every step of a playing loop does, fetches nothing: no frame is decoded twice.
        for _ in 0..<5 { await map.fetch(shown: 12) }
        #expect(map.fetched.count == 10)
        #expect(map.reads == [Int](repeating: 1, count: 3) + [0, 0, 0] + [Int](repeating: 1, count: 7))

        // A new list of frames: the same files, one step on. It knows what they weigh and fetches only what it keeps.
        var next = BudgetedMap(frames: 13, budget: 5 * scanBytes, cache: map.cache, files: Array(map.files.dropFirst()) + [SlowFile("OKX/13", minute: 65, finished: true)])
        await next.fetch(shown: 12)
        #expect(next.fetched == [12])
        #expect(next.inMemory == [8, 9, 10, 11, 12])
        #expect(next.cache.loopBytes == 5 * scanBytes)

        // Paused on an older frame, the loop moves there.
        await map.fetch(shown: 3)
        #expect(map.inMemory == [1, 2, 3, 4, 5])
        #expect(map.cache.loopBytes == 5 * scanBytes && map.cache.keptBytes == 5 * scanBytes)
        // Frames 3, 4 and 5 had unknown sizes, so frame 6 may also start before those sizes fill the budget.
        let moved = Array(map.fetched.dropFirst(10))
        let movedSet = Set(moved)
        #expect(Set([1, 2, 3, 4, 5]).isSubset(of: movedSet))
        #expect(movedSet.isSubset(of: Set([1, 2, 3, 4, 5, 6])))
        #expect(moved.count == movedSet.count)
    }
}

// MARK: - Helpers

/// How often a file was read.
private final class Reads: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

/// A map's side of a kept loop, the way `RadarLayerView.loadScans` runs it: the frames that fit the budget around
/// where the loop rests are held, fetched two at a time, and named to the shared cache nearest first.
private struct BudgetedMap {
    var scans = RadarLoopScans()
    let cache: RadarScanCache
    let budget: Int
    let files: [SlowFile]
    private let sources: [Int: RadarScanFile]
    private(set) var fetched: [Int] = []
    private(set) var mostHeld = 0
    private var running: [(frame: Int, file: RadarScanFile)] = []

    init(frames: Int, budget: Int, cache: RadarScanCache? = nil, files: [SlowFile]? = nil,
         source: (Int, RadarScanFile) -> RadarScanFile = { $1 }) {
        self.budget = budget
        self.cache = cache ?? RadarScanCache(byteLimit: 0, loopByteLimit: budget)
        self.files = files ?? (0..<frames).map { SlowFile("OKX/\($0)", minute: $0 * 5, finished: true) }
        sources = Dictionary(uniqueKeysWithValues: self.files.enumerated().map { ($0.offset, source($0.offset, $0.element.file)) })
        scans.found(sources)
    }

    /// The frames whose scans are in.
    var inMemory: [Int] { files.indices.filter { scans[$0] != nil } }
    /// How often each file was read.
    var reads: [Int] { files.map(\.starts) }

    /// A playing loop resting on `shown`, until nothing is left to fetch.
    mutating func fetch(shown: Int, now: Date = Date()) async {
        step(shown: shown, now: now)
        while let next = running.first {
            running.removeFirst()
            let scan = await cache.scan(next.file)
            scans.arrived(scan, frame: next.frame, refused: scan == nil && cache.isRefused(next.file.name), now: now)
            mostHeld = max(mostHeld, scans.heldBytes)
            step(shown: shown, now: now)
        }
    }

    private mutating func step(shown: Int, now: Date) {
        scans.learn(from: cache)
        let held = scans.held(around: shown, budget: budget)
        cache.holdLoop(held.compactMap { scans.name(of: $0) })
        let kept = Set(held)
        _ = scans.release(keeping: kept)
        _ = scans.adopt(kept, from: cache)
        let needed = RadarPolicy.loadOrder(count: files.count, shown: shown, holdsLoop: true).filter { kept.contains($0) }
        for (frame, file) in scans.start(needed, slots: RadarLoopScans.atOnce - scans.loadingCount, now: now) {
            fetched.append(frame)
            running.append((frame, file))
        }
    }
}

private enum RadarLoopMemoryFixture {
    static let valid = Date(timeIntervalSince1970: 1_800_000_000)

    /// The decoder's reading of a sample before echo under 0 dBZ was dropped: anything on the N0B legend.
    static func oldTenths(_ sample: UInt16) -> Int16? {
        if sample == 0 { return nil }
        let value = Int(sample) - 9990
        return value >= -320 && value <= 960 ? Int16(value) : nil
    }

    /// The field as it was built before: a run for every stretch of one value, down to −32 dBZ.
    static func before(_ samples: [[UInt16]], spec: PrecipGridSpec) -> MRMSField {
        var rowStart: [UInt32] = [0], runStart: [UInt16] = [], runEnd: [UInt16] = [], tenths: [Int16] = []
        for row in samples {
            var col = 0
            while col < row.count {
                guard let value = oldTenths(row[col]) else { col += 1; continue }
                var end = col + 1
                while end < row.count, oldTenths(row[end]) == value { end += 1 }
                runStart.append(UInt16(col))
                runEnd.append(UInt16(end))
                tenths.append(value)
                col = end
            }
            rowStart.append(UInt32(tenths.count))
        }
        return MRMSField(valid: valid, spec: spec, rowStart: rowStart, runStart: runStart, runEnd: runEnd, runTenths: tenths)
    }

    /// The field as the decoder builds it now, from the same samples.
    static func after(_ samples: [[UInt16]], spec: PrecipGridSpec, maxBytes: Int = Int.max) -> MRMSField? {
        var builder = MRMSPNG.RowBuilder(width: spec.width, height: spec.height, maxBytes: maxBytes)
        for row in samples where !builder.add(row) { return nil }
        return builder.finished ? builder.result.field(valid: valid, spec: spec) : nil
    }

    /// Cells where `field` doesn't read what `before` reads from 0 dBZ up, or reads anything where `before` has less.
    static func differences(_ field: MRMSField, _ before: MRMSField) -> Int {
        var count = 0
        for row in 0..<field.spec.height {
            for col in 0..<field.spec.width {
                let old = before.tenths(row: row, col: col)
                let wanted: Int16? = (old ?? -1) >= 0 ? old : nil
                if field.tenths(row: row, col: col) != wanted { count += 1 }
            }
        }
        return count
    }

    static func usedBytes(_ field: MRMSField) -> Int {
        (field.rowStart.count + field.rowValue.count) * 4 + field.rowPacking.count
            + (field.segStart.count + field.segEnd.count + field.wide.count) * 2 + field.narrow.count
    }

    static func kind(_ reading: MRMSDecoder.Reading) -> String {
        switch reading {
        case .field: "field"
        case .tooBig: "tooBig"
        case .unreadable: "unreadable"
        }
    }

    static func opaque(_ image: RadarImage) -> Int {
        var count = 0
        var i = 3
        while i < image.pixels.count {
            if image.pixels[i] > 0 { count += 1 }
            i += 4
        }
        return count
    }

    /// A field that weighs about `bytes`. It has no echo to read: only the cache's sums look at it.
    static func weighing(_ bytes: Int) -> MRMSField {
        MRMSField(valid: valid, spec: PrecipGridSpec(width: 1, height: 1, lat0: 40.0, lon0: -74.0, delta: 0.01),
                  rowStart: [0, 0], runStart: [], runEnd: [], runTenths: [Int16](repeating: 0, count: bytes / 2))
    }

    /// The same field, and the same arrays, with another time.
    static func at(minute: Int, _ field: MRMSField) -> MRMSField {
        MRMSField(valid: valid.addingTimeInterval(Double(minute) * 60), spec: field.spec, runCount: field.runCount,
                  rowStart: field.rowStart, rowValue: field.rowValue, rowPacking: field.rowPacking,
                  segStart: field.segStart, segEnd: field.segEnd, wide: field.wide, narrow: field.narrow)
    }

    /// Views of the grid: all of it, part of it, and one that hangs off its corner; coarser and finer than a cell;
    /// raw and smooth; both ramps.
    static func requests(_ spec: PrecipGridSpec) -> [RadarRenderRequest] {
        let west = spec.lon0, north = spec.lat0
        let across = Double(spec.width) * spec.delta, down = Double(spec.height) * spec.delta
        func request(lon: Double, lat: Double, degrees: Double, pixels: Int, smooth: Bool, style: RadarMapStyle) -> RadarRenderRequest {
            let x0 = Level2Mercator.x(longitude: lon), size = Level2Mercator.x(longitude: lon + degrees) - x0
            return RadarRenderRequest(mapX: x0, mapY: Level2Mercator.y(latitude: lat), mapWidth: size, mapHeight: size,
                                      width: pixels, height: pixels, smooth: smooth, mapStyle: style)
        }
        var out: [RadarRenderRequest] = []
        for smooth in [false, true] {
            for style in [RadarMapStyle.dark, RadarMapStyle.light] {
                out.append(request(lon: west - 0.1, lat: north + 0.1, degrees: across + 0.2, pixels: 420, smooth: smooth, style: style))
                out.append(request(lon: west + across * 0.31, lat: north - down * 0.22, degrees: across * 0.17, pixels: 300, smooth: smooth, style: style))
                out.append(request(lon: west - across * 0.2, lat: north + down * 0.4, degrees: across * 0.5, pixels: 160, smooth: smooth, style: style))
            }
        }
        return out
    }

    /// A grid with every kind of row in turn: none, flat patches, textured rain on the half-dBZ step and off it, with
    /// and without gaps and echo under zero, lone cells, and long stretches.
    static func textured(width: Int, height: Int, seed: UInt64) -> [[UInt16]] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 1
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        var rows: [[UInt16]] = []
        for row in 0..<height {
            var cells = [UInt16](repeating: 0, count: width)
            switch row % 8 {
            case 0:
                for col in 0..<width where col % 3 == 0 { cells[col] = 8991 } // the product's "no echo"
            case 1:
                // Flat patches, one of them under zero.
                var col = next(10)
                while col < width {
                    let length = 5 + next(30)
                    let sample = UInt16(9990 + (next(8) == 0 ? -50 : next(100) * 5))
                    for c in col..<min(col + length, width) { cells[c] = sample }
                    col += length + next(40)
                }
            case 2:
                for col in 0..<width { cells[col] = UInt16(9990 + next(121) * 5) }
            case 3:
                // On the step, with gaps and echo down to −30 dBZ.
                for col in 0..<width where next(6) != 0 { cells[col] = UInt16(9990 - 300 + next(181) * 5) }
            case 4:
                for col in 0..<width { cells[col] = UInt16(9990 + next(700)) }
            case 5:
                // Off the step, with gaps, echo under zero, and values off both ends of the scale.
                for col in 0..<width where next(5) != 0 { cells[col] = UInt16(9990 - 340 + next(1320)) }
            case 6:
                for col in 0..<width where next(25) == 0 { cells[col] = UInt16(9990 + next(100) * 5) }
            default:
                // Long stretches of one value beside textured ones.
                var col = 0
                while col < width {
                    let length = 1 + next(12)
                    let sample = UInt16(9990 + next(110) * 5)
                    for c in col..<min(col + length, width) { cells[c] = next(3) == 0 ? UInt16(9990 + next(110) * 5) : sample }
                    col += length
                }
            }
            rows.append(cells)
        }
        return rows
    }
}
