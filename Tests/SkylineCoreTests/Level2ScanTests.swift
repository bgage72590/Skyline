import Foundation
import Testing
@testable import SkylineCore

/// A scan is used whole or not at all: a slice that never arrived looks like dry weather.
struct Level2WholeScanTests {
    private static let opened = Level2Fixture.time("20:30:47")

    /// The lowest pass, then the one after it that measures wind. Compressed, as the bucket sends it.
    private func bucket() throws -> ChunkBucket {
        try ChunkBucket(opened: Self.opened, passes: [
            .init(began: Self.opened, dbz: 20),
            .init(began: Self.opened + 15, dbz: 55, isSurveillance: false),
        ], compressed: true)
    }

    private func load(_ bucket: ChunkBucket) async throws -> Level2Sweep {
        let scan = Level2Catalog.Scan(volume: bucket.volume, minute: Level2Fixture.time("20:30:00"), isOpening: true)
        return try await bucket.loader.load(scan, latitude: 0, longitude: 0)
    }

    @Test func aFailedDownloadIsAskedForAgain() async throws {
        let bucket = try bucket()
        await bucket.fail(4, with: [Level2Error.badResponse(503), URLError(.networkConnectionLost)])
        let sweep = try await load(bucket)
        #expect(sweep.isWhole)
        #expect(sweep.radialCount == 720)
        let downloads = await bucket.downloads
        #expect(downloads == [1, 2, 3, 4, 4, 4, 5, 6, 7], "and nothing past the end of the pass")
    }

    @Test func aChunkThatKeepsFailingLeavesNoScan() async throws {
        let bucket = try bucket()
        await bucket.fail(4, with: Array(repeating: Level2Error.badResponse(503), count: 3))
        await #expect(throws: Level2Error.badResponse(503)) { try await load(bucket) }
    }

    @Test func aChunkTheFeedSkippedLeavesNoScan() async throws {
        let bucket = try bucket()
        await bucket.change(4) { _ in nil }
        await #expect(throws: Level2ScanLoader.Failure.missingChunk(4)) { try await load(bucket) }
    }

    @Test func aDamagedOrCutOffChunkLeavesNoScan() async throws {
        let damaged = try bucket()
        await damaged.change(4) { file in
            var file = file
            file[file.count / 2] ^= 0xFF
            return file
        }
        await #expect(throws: Level2ScanLoader.Failure.incomplete) { try await load(damaged) }
        let short = try bucket()
        await short.change(7) { $0.prefix($0.count / 2) }
        await #expect(throws: (any Error).self) { try await load(short) }
    }

    /// Waiting can't bring back a file that isn't there, or a load nobody wants any more.
    @Test func onlyPassingFailuresAreAskedAgain() async throws {
        let bucket = try bucket()
        await bucket.fail(4, with: [Level2Error.badResponse(404)])
        await #expect(throws: Level2Error.badResponse(404)) { try await load(bucket) }
        let downloads = await bucket.downloads
        #expect(downloads == [1, 2, 3, 4])
        for status in [408, 429, 500, 503] { #expect(Level2ScanLoader.mayPass(Level2Error.badResponse(status))) }
        #expect(Level2ScanLoader.mayPass(URLError(.timedOut)))
        #expect(!Level2ScanLoader.mayPass(URLError(.cancelled)))
        #expect(!Level2ScanLoader.mayPass(CancellationError()))
        #expect(!Level2ScanLoader.mayPass(Level2Error.tooLarge))
    }

    /// The radar's own status, between two radials, used to hide the rest of its record.
    @Test func aStatusReportBetweenRadialsHidesNothing() throws {
        let messages = Level2Fixture.message(.init(azimuth: 10)) + Level2Fixture.slot(type: 2)
            + Level2Fixture.message(.init(azimuth: 10.5)) + Level2Fixture.zeros(2_432) + Level2Fixture.message(.init(azimuth: 11, status: 2))
        let file = try Level2Fixture.header(opened: Self.opened) + Level2Fixture.record(messages)
        let sweep = try #require(Level2Decoder.decode(Data(file), fallbackLatitude: 0, fallbackLongitude: 0))
        #expect(sweep.radialCount == 3)
        #expect(sweep.complete)
    }

    @Test(arguments: [([], 0.0), ([100, 101], 1.0), ([100, 101, 102, 103], 2.0), ([718, 719, 0, 1], 2.0), (Array(0..<120), 60.0),
                      (Array(0..<720), 360.0)])
    func aGapIsMeasuredAllTheWayRound(missing: [Int], degrees: Double) {
        var filled = [UInt8](repeating: 1, count: 720)
        for bin in missing { filled[bin] = 0 }
        let sweep = Level2Sweep(site: "KOKX", latitude: 0, longitude: 0, time: Self.opened, gateCount: 1, firstGateMeters: 0,
                                gateSpacingMeters: 250, scale: 2, offset: 66, gates: [UInt8](repeating: 0, count: 720),
                                filled: filled, radialCount: 720 - missing.count, complete: true)
        #expect(sweep.widestGapDegrees == degrees)
        #expect(sweep.isWhole == (degrees < 2), "a beam or two can go missing, a slice can't")
    }
}

/// The picture is the scan its label says, also in storms, when the radar repeats its lowest pass.
struct Level2ScanTimeTests {
    private static let opened = Level2Fixture.time("20:30:47")

    /// A volume with two repeats, stored between passes at other heights. Each reads a different strength.
    private func storm() throws -> ChunkBucket {
        let start = Self.opened
        return try ChunkBucket(opened: start, passes: [
            .init(began: start, dbz: 20), .init(began: start + 15, dbz: 55, isSurveillance: false),
            .init(began: start + 30, dbz: 56, angle: 0.88), .init(began: start + 45, dbz: 57, angle: 0.88, isSurveillance: false),
            .init(began: start + 60, dbz: 58, angle: 1.3, isSuperRes: false),
            .init(began: start + 112, dbz: 30), .init(began: start + 127, dbz: 59, isSurveillance: false),
            .init(began: start + 145, dbz: 60, angle: 1.8, isSuperRes: false),
            .init(began: start + 226, dbz: 40), .init(began: start + 241, dbz: 61, isSurveillance: false),
        ])
    }

    private func match(_ label: String, _ volumes: [Level2Catalog.Volume]) -> Level2Catalog.Scan? {
        let time = Level2Fixture.time(label)
        return Level2Catalog.match(times: [time], volumes: volumes)[time]
    }

    private func volume(_ clock: String) throws -> Level2Catalog.Volume {
        try #require(Level2Catalog.parseKey("KOKX/384/20261216-\(clock.filter(\.isNumber))-001-S")).volume
    }

    /// The label is the volume's start with the seconds cut off. Past :30 it used to get the volume before.
    @Test(arguments: ["20:30:00", "20:30:29", "20:30:31", "20:30:47", "20:30:59"])
    func aVolumeBelongsToTheMinuteItOpenedIn(start: String) throws {
        let volumes = try [volume("20:24:50"), volume(start), volume("20:35:10")]
        let scan = try #require(match("20:30:00", volumes))
        #expect(scan.volume == volumes[1])
        #expect(scan.isOpening)
    }

    @Test func aRepeatIsNotTheOpeningPass() throws {
        let volumes = try [volume("20:24:50"), volume("20:30:47")]
        let labels = ["20:30:00", "20:32:00", "20:34:00"].compactMap { match($0, volumes) }
        #expect(labels.map(\.volume.prefix) == Array(repeating: "KOKX/384/20261216-203047", count: 3))
        #expect(labels.map(\.isOpening) == [true, false, false])
        // Scans are kept by this from one list of frames to the next. By volume, all three were one picture.
        #expect(Set(labels.map(\.id)).count == 3)
        #expect(match("20:40:00", volumes) == nil, "too long after the last volume")
        #expect(match("20:20:00", volumes) == nil, "before the first")
    }

    @Test(arguments: [("20:30:00", 20.0, Array(2...7)), ("20:32:00", 30.0, Array(29...34)), ("20:34:00", 40.0, [29] + Array(44...49))])
    func eachLabelGetsThePassThatBeganInItsMinute(label: String, dbz: Double, chunks: [Int]) async throws {
        let bucket = try storm()
        let scan = try #require(match(label, [bucket.volume]))
        let sweep = try await bucket.loader.load(scan, latitude: 0, longitude: 0)
        #expect(sweep.isWhole)
        #expect(Set(sweep.gates) == [UInt8(dbz * 2 + 66)])
        #expect(scan.holds(passBeganAt: sweep.time))
        // Chunk 1 is the plan. It says where the repeats are, so the rest of the volume isn't downloaded.
        let downloads = await bucket.downloads
        #expect(downloads == [1] + chunks)
    }

    /// Better IEM's own picture for that minute than an older scan under its label.
    @Test func aMinuteNoLowPassBeganInGetsNoScan() async throws {
        let bucket = try storm()
        let scan = try #require(match("20:33:00", [bucket.volume]))
        await #expect(throws: Level2ScanLoader.Failure.noSuchPass) {
            try await bucket.loader.load(scan, latitude: 0, longitude: 0)
        }
    }

    /// KOKX sent two status reports as chunks 38 and 39, so the repeat planned for chunk 38 began in chunk 40.
    @Test(arguments: [("20:32:00", 30.0, Array(17...24)), ("20:34:00", 40.0, [17, 18, 19] + Array(32...40))])
    func aRepeatIsFoundBehindStatusReports(label: String, dbz: Double, chunks: [Int]) async throws {
        let start = Self.opened
        let bucket = try ChunkBucket(opened: start, passes: [
            .init(began: start, dbz: 20), .init(began: start + 15, dbz: 55, isSurveillance: false),
            .init(began: start + 60, dbz: 58, angle: 1.3, isSuperRes: false),
            .init(began: start + 112, dbz: 30, reportsBefore: 2), .init(began: start + 127, dbz: 59, isSurveillance: false),
            .init(began: start + 145, dbz: 60, angle: 1.8, isSuperRes: false),
            // Planned for chunk 32, which is still the pass before it.
            .init(began: start + 226, dbz: 40, reportsBefore: 1),
        ])
        let scan = try #require(match(label, [bucket.volume]))
        let sweep = try await bucket.loader.load(scan, latitude: 0, longitude: 0)
        #expect(sweep.isWhole)
        #expect(Set(sweep.gates) == [UInt8(dbz * 2 + 66)])
        #expect(scan.holds(passBeganAt: sweep.time))
        #expect(await bucket.downloads == [1] + chunks)
    }

    @Test func aRepeatWithNoReadableClockIsNotUsed() async throws {
        let bucket = try storm()
        await bucket.change(29) { chunk in
            var chunk = chunk
            chunk.replaceSubrange(40..<42, with: [0, 0]) // the day of its first radial
            return chunk
        }
        let scan = try #require(match("20:32:00", [bucket.volume]))
        await #expect(throws: Level2ScanLoader.Failure.incomplete) {
            try await bucket.loader.load(scan, latitude: 0, longitude: 0)
        }
    }

    /// IEM has listed a pass that began at 20:35:59.6 under 20:36.
    @Test func aRepeatRoundedUpToTheNextMinuteIsFound() async throws {
        let bucket = try ChunkBucket(opened: Self.opened, passes: [
            .init(began: Self.opened, dbz: 20), .init(began: Level2Fixture.time("20:35:59") + 0.6, dbz: 40),
        ])
        let scan = try #require(match("20:36:00", [bucket.volume]))
        let sweep = try await bucket.loader.load(scan, latitude: 0, longitude: 0)
        #expect(Set(sweep.gates) == [UInt8(40 * 2 + 66)])
    }

    private actor Counter {
        private(set) var count = 0
        func add() { count += 1 }
    }

    /// The bucket's list is kept for 90 s, which used to include lists from before the newest scan was in it.
    @Test func aNewerFrameGetsAFreshList() async throws {
        let lists = Counter()
        let known = try volume("20:30:47")
        let index = Level2Index(ttl: 90) { _ in
            await lists.add()
            return [known]
        }
        let frame = Level2Fixture.time("20:30:00")
        func listed(newest: Date?, at now: Date) async -> Int {
            _ = await index.volumes(icao: "KOKX", newest: newest, now: now)
            return await lists.count
        }
        #expect(await listed(newest: frame, at: frame + 50) == 1)
        #expect(await listed(newest: nil, at: frame + 60) == 1)
        #expect(await listed(newest: frame - 300, at: frame + 60) == 1, "an older frame's volume was in it")
        #expect(await listed(newest: frame, at: frame + 80) == 2)
        #expect(await listed(newest: frame, at: frame + 100) == 2)
        #expect(await listed(newest: frame, at: frame + 171) == 3, "older than 90 s")
    }
}

/// Damaged files. One bad number used to be able to take the whole app down.
struct Level2DamageTests {
    private static let good = Level2Fixture.Radial(azimuth: 90)
    private static let request: RadarRenderRequest = {
        let size = TileMath.worldSize / 20_000
        return RadarRenderRequest(mapX: Level2Mercator.x(longitude: Level2Fixture.longitude) - size / 2,
                                  mapY: Level2Mercator.y(latitude: Level2Fixture.latitude) - size / 2,
                                  mapWidth: size, mapHeight: size, width: 16, height: 16, smooth: true)
    }()

    /// Reads a file and does with it what the app would. Any trap in here ends the test run.
    @discardableResult
    private func use(_ file: [UInt8]) -> Level2Sweep? {
        guard let sweep = Level2Decoder.decode(Data(file), fallbackLatitude: Level2Fixture.latitude,
                                               fallbackLongitude: Level2Fixture.longitude) else { return nil }
        #expect(sweep.gates.count == sweep.azimuthCount * sweep.gateCount)
        #expect(sweep.filled.count == sweep.azimuthCount)
        _ = sweep.isWhole
        _ = Level2Renderer.render(sweep, request: Self.request)
        let tile = Level2QC.tilesCovering(latitude: sweep.latitude, longitude: sweep.longitude, rangeMeters: 1, zoom: 6)[0]
        _ = Level2QC.suppress(sweep, masks: [Level2MaskTile(z: tile.z, x: tile.x, y: tile.y, alpha: [])])
        return sweep
    }

    /// The length is negative when the record is compressed, and the lowest number has no positive.
    @Test func aRecordWithAnImpossibleLengthIsRefused() {
        let header = Level2Fixture.header(opened: Date())
        for length: [UInt8] in [[0x80, 0, 0, 0], [0x7F, 0xFF, 0xFF, 0xFF], [0xFF, 0xFF, 0xFF, 0xFF], [0, 0, 0, 0]] {
            #expect(use(header + length + Level2Fixture.zeros(64)) == nil)
        }
    }

    /// The compression mark is looked for at the start and 4 bytes in, which went past the end of these.
    @Test func aRecordOfAFewBytesIsSkipped() throws {
        for count in 1...8 {
            for filler: UInt8 in [0, 0x42] {
                let file = try Level2Fixture.header(opened: Date()) + Level2Fixture.record([UInt8](repeating: filler, count: count))
                    + Level2Fixture.record(Level2Fixture.message(Self.good))
                #expect(use(file)?.radialCount == 1, "\(count) bytes of \(filler)")
            }
        }
    }

    @Test func aDamagedRecordDoesNotHideTheNextOne() throws {
        var damaged = try Level2Fixture.record(Level2Fixture.message(.init(azimuth: 45)), compressed: true)
        damaged[damaged.count / 2] ^= 0xFF
        let file = try Level2Fixture.header(opened: Date()) + damaged
            + Level2Fixture.record(Level2Fixture.message(Self.good), compressed: true)
        #expect(use(file)?.radialCount == 1)
    }

    /// Numbers no radar sends. The radial is left out, wherever it comes.
    @Test func anImpossibleRadialIsLeftOut() throws {
        var bad: [Level2Fixture.Radial] = []
        for azimuth: Float in [-1, 361, 1e30, .nan, .infinity] { bad.append(.init(azimuth: azimuth)) }
        for gates: UInt16 in [0, 2_001, .max] { bad.append(.init(azimuth: 45, gates: gates)) }
        for step: UInt16 in [0, 1, .max] { bad.append(.init(azimuth: 45, step: step)) }
        for scale: Float in [0, -2, 1e-38, 1e38, .nan, .infinity] { bad.append(.init(azimuth: 45, scale: scale)) }
        for offset: Float in [1e38, -1e38, .nan, .infinity] { bad.append(.init(azimuth: 45, offset: offset)) }
        for radial in bad {
            for order in [[radial, Self.good], [Self.good, radial]] {
                let sweep = try use(Level2Fixture.archive(order))
                #expect(sweep?.radialCount == 1, "\(radial)")
                #expect(sweep?.gateCount == 8 && sweep?.gateSpacingMeters == 250, "\(radial)")
            }
        }
    }

    @Test func aDamagedPlanIsNoPlan() throws {
        for count: UInt16 in [0, 60, .max] {
            var plan = Level2Fixture.plan([.init(began: Date(), dbz: 0)])
            plan.replaceSubrange(34..<36, with: Level2Fixture.be(count))
            var reader = Level2VolumeReader(fallbackLatitude: 0, fallbackLongitude: 0)
            try reader.append(Data(Level2Fixture.header(opened: Date()) + Level2Fixture.record(plan)))
            #expect(reader.plan.isEmpty)
        }
    }

    /// Any value at all has a colour. Turning one this big into a whole number is what crashed.
    @Test(arguments: [RadarMapStyle.dark, .light])
    func anImpossibleStrengthIsTheEndOfTheScale(style: RadarMapStyle) {
        for precip: UInt8 in 0...3 {
            for huge in [1e18, 1e300, Double.greatestFiniteMagnitude] {
                #expect(RadarPalette.premultiplied(dbz: huge, precipClass: precip, style: style)
                    == RadarPalette.premultiplied(dbz: 90, precipClass: precip, style: style))
                #expect(RadarPalette.premultiplied(dbz: -huge, precipClass: precip, style: style)
                    == RadarPalette.premultiplied(dbz: -10, precipClass: precip, style: style))
            }
            for nothing in [Double.nan, .infinity, -.infinity] {
                #expect(RadarPalette.premultiplied(dbz: nothing, precipClass: precip, style: style) == 0)
            }
        }
    }

    /// The same damage every run, so a failure can be repeated.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test func noDamageCrashesTheReader() throws {
        var dice = Dice(state: 289)
        let radials = (0..<12).map { Level2Fixture.Radial(azimuth: Float($0) * 30, status: $0 == 11 ? 2 : 1) }
        let messages = Level2Fixture.plan([.init(began: Date(), dbz: 0)]) + radials.flatMap(Level2Fixture.message)
        let whole = try Level2Fixture.header(opened: Date()) + Level2Fixture.record(Array(messages[..<3_000]))
            + Level2Fixture.record(radials.flatMap(Level2Fixture.message)) + Level2Fixture.record(messages, compressed: true)
        var read = 0
        for _ in 0..<600 {
            var file = whole
            for _ in 0..<Int.random(in: 1...6, using: &dice) {
                let at = Int.random(in: 24..<file.count, using: &dice)
                switch Int.random(in: 0..<5, using: &dice) {
                case 0: file[at] ^= 1 << UInt8.random(in: 0..<8, using: &dice)
                case 1: file[at] = [0, 0x7F, 0x80, 0xFF].randomElement(using: &dice)!
                case 2: file.replaceSubrange(at..<min(at + 4, file.count), with: [0x7F, 0xFF, 0xFF, 0xFF])
                case 3: file.removeSubrange(at..<min(at + Int.random(in: 1...9, using: &dice), file.count))
                default: file.removeLast(Int.random(in: 0..<file.count / 4, using: &dice))
                }
            }
            if use(file) != nil { read += 1 }
        }
        #expect(read > 100, "most of the damage should get past the first check")
    }
}
