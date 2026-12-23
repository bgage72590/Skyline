import XCTest
@testable import SkylineCore

/// `corrections.json` stopped being written once it passed 64 KB, at about 50 places. Whatever was learned after
/// that lived in memory only, and the next launch went back to the old corrections.
final class CorrectionsFileCapTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_764_000_000)
    private let oldCap = 64 * 1024

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("corrections-cap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// A new store in the same folder is what a relaunch sees.
    private func open(_ directory: URL) -> BenchmarkStore {
        let time = now
        return BenchmarkStore(directory: directory, client: MockHTTPClient(), now: { time })
    }

    private func bytes(_ directory: URL) throws -> Int {
        try Data(contentsOf: directory.appendingPathComponent("corrections.json")).count
    }

    /// One place with every field filled in.
    private func place(_ name: String, usedDaysAgo days: Double) -> [CorrectionEntry] {
        CorrectionTarget.allCases.map {
            CorrectionEntry(loc: name, target: $0, appliedC: -0.2345, targetC: -0.5432,
                            appliedOn: now.addingTimeInterval(-days * 86_400), autoOff: true,
                            autoOffReason: "worse on recent days", autoOffAt: now, n: 1234, heldOutDays: 14,
                            heldOutRawMAEC: 1.2345, heldOutCorrMAEC: 1.1111,
                            todAppliedC: $0.isHourly ? ["0": -0.1234, "6": 0.1234, "12": 0.2345, "18": -0.2345] : nil)
        }
    }

    private func places(_ count: Int) -> CorrectionsFile {
        CorrectionsFile(entries: (0..<count).flatMap { place(String(format: "%.4f,-100.1234", 30 + Double($0) / 100), usedDaysAgo: Double($0)) })
    }

    private func names(_ file: CorrectionsFile) -> Set<String> { Set(file.entries.map(\.loc)) }

    func testSixtyPlacesAreThereAfterARelaunch() async throws {
        let directory = try scratch()
        let file = places(60)
        await open(directory).saveCorrections(file)
        XCTAssertGreaterThan(try bytes(directory), oldCap, "enough places to pass the old cap")
        let reread = await open(directory).correctionsSnapshot()
        XCTAssertEqual(names(reread), names(file))
        XCTAssertEqual(reread.entries.count, 60 * CorrectionTarget.allCases.count)
    }

    func testAPlaceLearnedAfterTheOldCapIsSaved() async throws {
        let directory = try scratch()
        await open(directory).saveCorrections(places(60))
        let store = open(directory), added = "39.9526,-75.1652"
        await store.seedTraining((1...25).map {
            TrainingRow(loc: added, localDay: now.addingTimeInterval(Double(-$0) * 86_400), target: .dailyHigh, sumE: 1, n: 1)
        })
        let applied = await store.refreshCorrections(key: added, timeZoneIdentifier: "America/New_York", sitingOK: true)
        XCTAssertNotEqual(applied[.dailyHigh] ?? 0, 0, "there is something to save")
        let reread = await open(directory).correctionsSnapshot()
        XCTAssertEqual(reread.entry(loc: added, target: .dailyHigh)?.appliedC ?? 0, applied[.dailyHigh] ?? 1, accuracy: 1e-9)
        XCTAssertEqual(names(reread).count, 61, "nobody had to leave")
    }

    func testHundredsOfPlacesFit() async throws {
        let directory = try scratch()
        await open(directory).saveCorrections(places(200))
        let reread = await open(directory).correctionsSnapshot()
        XCTAssertEqual(names(reread).count, 200)
        XCTAssertLessThanOrEqual(try bytes(directory), BiasCorrection.correctionsMaxBytes)
    }

    func testThePlacesUsedLongestAgoMakeRoom() async throws {
        let directory = try scratch()
        await open(directory).saveCorrections(places(4))
        let room = try bytes(directory)

        let store = open(directory)
        await store.saveCorrections(places(7), maxBytes: room)
        let kept = await store.correctionsSnapshot()
        XCTAssertEqual(names(kept), names(places(4)), "the four used most recently")
        XCTAssertEqual(kept.entries.count, 4 * CorrectionTarget.allCases.count, "a place stays or goes as a whole")
        XCTAssertLessThanOrEqual(try bytes(directory), room)
        let reread = await open(directory).correctionsSnapshot()
        XCTAssertEqual(names(reread), names(kept), "a relaunch sees what was in memory")
    }

    func testThePlaceBeingSavedStays() async throws {
        let directory = try scratch()
        await open(directory).saveCorrections(places(4))
        let room = try bytes(directory)
        let file = places(7), oldest = try XCTUnwrap(file.entries.last).loc
        await open(directory).saveCorrections(file, keeping: oldest, maxBytes: room)
        let reread = await open(directory).correctionsSnapshot()
        XCTAssertEqual(names(reread), names(places(3)).union([oldest]))
    }

    func testEqualAgesAlwaysLoseTheSamePlaces() {
        func survivors(_ order: [String]) -> Set<String> {
            var file = CorrectionsFile(entries: order.flatMap { place($0, usedDaysAgo: 2) })
            file.dropOldestPlaces(keeping: nil) { Set($0.entries.map(\.loc)).count <= 2 }
            return names(file)
        }
        XCTAssertEqual(survivors(["a", "b", "c", "d"]), ["c", "d"])
        XCTAssertEqual(survivors(["d", "b", "a", "c"]), ["c", "d"])
    }

    /// Nothing but the place being saved, and still too big: the last good file is worth more than half of one.
    func testAFileThatCannotFitLeavesTheOldOneAlone() async throws {
        let directory = try scratch()
        await open(directory).saveCorrections(places(2))
        let before = try Data(contentsOf: directory.appendingPathComponent("corrections.json"))
        await open(directory).saveCorrections(places(3), keeping: places(1).entries[0].loc, maxBytes: 100)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("corrections.json")), before)
    }
}
