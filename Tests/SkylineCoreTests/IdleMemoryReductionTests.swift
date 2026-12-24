import Foundation
import XCTest
@testable import SkylineCore

final class IdleMemoryReductionTests: XCTestCase {
    private var dir = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-idle-mem-(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeRecord(loc: String, issued: Date, valid: Date, temp: Double, obsTemp: Double,
                            extraModel: String? = nil) -> VerifiedRecord {
        var f: [String: SourceValues] = [
            VerificationSource.blend.rawValue: SourceValues(t: temp, pop: 40, p: 1.2, w: 5.5),
            VerificationSource.nws.rawValue: SourceValues(t: temp + 0.5, pop: 35, p: 0.8, w: 4.0),
            VerificationSource.bestMatch.rawValue: SourceValues(t: temp - 0.3, pop: 50, p: 1.5, w: 6.1),
        ]
        if let extraModel {
            f[extraModel] = SourceValues(t: temp + 1.25, pop: nil, p: nil, w: 3.3)
        }
        return VerifiedRecord(
            ForecastRecord(loc: loc, issued: issued, valid: valid, f: f),
            ObservedHour(t: obsTemp, w: 5.0, wet: true, p: 0.5)
        )
    }

    // MARK: 3.1 & 3.2 — VerifiedHistory binary shards, idle eviction, and streaming

    func testVerifiedHistoryShardsEvictResidentMemoryAndReloadLosslessly() throws {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
        let cutoff = now.addingTimeInterval(-45 * 86400)
        let nyc = "40.7100,-74.0100"
        let london = "51.5000,-0.1200"

        var records: [VerifiedRecord] = []
        for i in 0..<40 {
            let issued = now.addingTimeInterval(-Double(i + 2) * 3600 * 3)
            let valid = issued.addingTimeInterval(6 * 3600)
            records.append(makeRecord(loc: nyc, issued: issued, valid: valid, temp: 10.0 + Double(i) * 0.25,
                                      obsTemp: 10.5 + Double(i) * 0.2, extraModel: i == 5 ? "future_model" : nil))
            records.append(makeRecord(loc: london, issued: issued, valid: valid, temp: 8.0 + Double(i) * 0.1,
                                      obsTemp: 8.2 + Double(i) * 0.1))
        }

        let jsonlURL = dir.appendingPathComponent("verified.jsonl")
        let shardsDir = dir.appendingPathComponent("verified-shards", isDirectory: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        var fileData = Data()
        for r in records {
            fileData.append(try enc.encode(r))
            fileData.append(UInt8(ascii: "\n"))
        }
        try fileData.write(to: jsonlURL)

        // First load builds shards and immediately evicts all resident cities.
        let built = VerifiedHistory.loadOrBuild(jsonlURL: jsonlURL, shardDirectory: shardsDir, since: cutoff)
        XCTAssertEqual(built.history.residentCityCount, 0)
        XCTAssertEqual(built.history.count, records.count)
        XCTAssertEqual(built.history.count(for: nyc), 40)
        XCTAssertEqual(built.history.count(for: london), 40)

        // Second load hits the manifest fast-path with 0 resident cities.
        let fast = VerifiedHistory.loadOrBuild(jsonlURL: jsonlURL, shardDirectory: shardsDir, since: cutoff)
        XCTAssertEqual(fast.history.residentCityCount, 0)
        XCTAssertEqual(fast.history.count, records.count)

        // Streaming forEach and collapsedForScoring match exact records without leaving cities resident.
        var streamedNYC: [VerifiedRecord] = []
        fast.history.forEach(for: nyc) { streamedNYC.append($0) }
        let expectedNYC = records.filter { $0.r.loc == nyc }
        XCTAssertEqual(streamedNYC, expectedNYC)
        XCTAssertEqual(fast.history.collapsedForScoring(for: nyc), AccuracySync.collapsedForScoring(expectedNYC))
        XCTAssertEqual(fast.history.residentCityCount, 0)

        // Deleting a shard falls back transparently to verified.jsonl.
        let shardFiles = try FileManager.default.contentsOfDirectory(at: shardsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "vbin" }
        XCTAssertEqual(shardFiles.count, 2)
        try FileManager.default.removeItem(at: shardFiles[0])
        XCTAssertEqual(fast.history.records(for: nyc), expectedNYC)
        XCTAssertEqual(fast.history.records(for: london), records.filter { $0.r.loc == london })
    }

    func testInMemoryOnlySeededRecordsSurviveEviction() {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
        let jsonlURL = dir.appendingPathComponent("verified.jsonl")
        let shardsDir = dir.appendingPathComponent("verified-shards", isDirectory: true)
        var history = VerifiedHistory.loadOrBuild(jsonlURL: jsonlURL, shardDirectory: shardsDir,
                                                  since: now.addingTimeInterval(-45 * 86400)).history
        let rec = makeRecord(loc: "40.0000,-75.0000", issued: now, valid: now.addingTimeInterval(3600), temp: 12, obsTemp: 11)
        history.appendInMemoryOnly(rec)
        history.evictResident()
        XCTAssertEqual(history.records(for: "40.0000,-75.0000"), [rec])
    }

    // MARK: 3.4 — Packed PendingHistory and per-city cap

    func testPendingHistoryPackingAndCap() {
        let base = Date(timeIntervalSince1970: 1_770_000_000)
        let key = "40.7100,-74.0100"
        var pending = PendingHistory()
        var input: [ForecastRecord] = []
        for i in 0..<800 {
            let rec = ForecastRecord(
                loc: key,
                issued: base.addingTimeInterval(Double(i / 20) * 3 * 3600),
                valid: base.addingTimeInterval(Double(i) * 3600),
                f: [
                    VerificationSource.blend.rawValue: SourceValues(t: 15.0 + Double(i) * 0.01, pop: 20, p: 0.1, w: 3.2),
                    "custom_model": SourceValues(t: 14.5, pop: nil, p: nil, w: nil),
                ]
            )
            input.append(rec)
            pending.append(rec)
        }
        XCTAssertEqual(pending.count(for: key), 800)
        XCTAssertEqual(pending.allRecords(), input)

        XCTAssertEqual(ForecastVerifier.maxPendingPerCity, 750)
        XCTAssertTrue(pending.capCity(key, limit: ForecastVerifier.maxPendingPerCity))
        XCTAssertEqual(pending.count(for: key), 750)
        // Oldest 50 valid hours were dropped; newest 750 remain in order.
        XCTAssertEqual(pending.allRecords(), Array(input.suffix(750)))
    }

    // MARK: 3.3 — BenchmarkStore lazy metadata load, idle history release, and packed metarVerified

    func testBenchmarkStoreMetadataDoesNotLoadHistoryAndReleaseDropsIt() async {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
        let key = "51.5000,-0.1200"
        let store1 = BenchmarkStore(directory: dir, client: ClosedHTTP(), now: { now })
        await store1.seedStation(
            MetarStationPick(stationID: "EGLL", name: "Heathrow", coordinate: Coordinate(latitude: 51.47, longitude: -0.45),
                             elevationM: 25, distanceKm: 12, pickedAt: now),
            key: key
        )
        let mv = makeRecord(loc: key, issued: now.addingTimeInterval(-6 * 3600), valid: now, temp: 9.0, obsTemp: 9.5)
        await store1.recordMetarVerified([mv])
        await store1.releaseIdleHistory()
        let loadedAfterRelease = await store1.isHistoryLoadedForTesting
        XCTAssertFalse(loadedAfterRelease)

        // Fresh store: reading station / summary loads metadata only, NOT the 7 jsonl files.
        let store2 = BenchmarkStore(directory: dir, client: ClosedHTTP(), now: { now })
        let picked = await store2.station(for: key)
        XCTAssertEqual(picked?.stationID, "EGLL")
        let loadedAfterStation = await store2.isHistoryLoadedForTesting
        XCTAssertFalse(loadedAfterStation)

        // Reading metarVerified loads on demand and returns the exact packed record.
        let records = await store2.metarVerifiedRecords(for: key)
        XCTAssertEqual(records, [mv])
        let loadedAfterRecords = await store2.isHistoryLoadedForTesting
        XCTAssertTrue(loadedAfterRecords)
        await store2.releaseIdleHistory()
        let loadedAfterSecondRelease = await store2.isHistoryLoadedForTesting
        XCTAssertFalse(loadedAfterSecondRelease)
    }
}

private struct ClosedHTTP: HTTPClient {
    func get(_ url: URL, headers: [String: String]) async throws -> Data { throw URLError(.notConnectedToInternet) }
}
