import XCTest
@testable import SkylineCore

/// Settings › Privacy & energy: requests, CPU and now the app's memory on one line.
final class UsageLineTests: XCTestCase {
    private let mb: UInt64 = 1_048_576

    func testTheFullLineReadsRequestsThenCPUThenMemory() {
        XCTAssertEqual(UsageLine.text(requests: 142, perHour: 17.6, averageCPU: 0.14, footprintBytes: 187 * mb),
                       "142 requests since launch (about 18 an hour) · CPU 0.1% on average · Memory 187 MB")
    }

    func testTheLineBeforeTheChangeIsStillThePrefix() {
        // What Settings showed before memory was added, word for word.
        let before = "142 requests since launch (about 18 an hour) · CPU 0.1% on average"
        XCTAssertEqual(UsageLine.text(requests: 142, perHour: 17.6, averageCPU: 0.14, footprintBytes: nil), before)
        XCTAssertTrue(UsageLine.text(requests: 142, perHour: 17.6, averageCPU: 0.14, footprintBytes: 216 * mb).hasPrefix(before + " · "))
    }

    func testEachUnknownPartIsLeftOutOnItsOwn() {
        XCTAssertEqual(UsageLine.text(requests: 0, perHour: nil, averageCPU: nil, footprintBytes: nil),
                       "0 requests since launch")
        // The first minute after launch: no hourly rate and no CPU average yet, but memory is known at once.
        XCTAssertEqual(UsageLine.text(requests: 9, perHour: nil, averageCPU: nil, footprintBytes: 96 * mb),
                       "9 requests since launch · Memory 96 MB")
        XCTAssertEqual(UsageLine.text(requests: 9, perHour: nil, averageCPU: 2.26, footprintBytes: 96 * mb),
                       "9 requests since launch · CPU 2.3% on average · Memory 96 MB")
        XCTAssertEqual(UsageLine.text(requests: 9, perHour: 108, averageCPU: nil, footprintBytes: 96 * mb),
                       "9 requests since launch (about 108 an hour) · Memory 96 MB")
    }

    func testNumbersThatAreNotNumbersAreLeftOutRatherThanShown() {
        XCTAssertEqual(UsageLine.text(requests: 3, perHour: .nan, averageCPU: .infinity, footprintBytes: 0),
                       "3 requests since launch")
        XCTAssertEqual(UsageLine.text(requests: 3, perHour: -.infinity, averageCPU: -1, footprintBytes: 64 * mb),
                       "3 requests since launch · Memory 64 MB")
        // A rate too large for an Int must not crash the Settings window.
        XCTAssertEqual(UsageLine.text(requests: 3, perHour: 1e300, averageCPU: nil, footprintBytes: nil),
                       "3 requests since launch (about 1000000000000000 an hour)")
    }

    func testMemoryIsInActivityMonitorsUnits() {
        XCTAssertNil(UsageLine.memory(nil))
        XCTAssertNil(UsageLine.memory(0))
        XCTAssertEqual(UsageLine.memory(1), "0 MB")
        XCTAssertEqual(UsageLine.memory(mb), "1 MB")
        // 216 MB is 226,492,416 bytes: binary megabytes, as Activity Monitor and `footprint` count them.
        XCTAssertEqual(UsageLine.memory(226_492_416), "216 MB")
        XCTAssertEqual(UsageLine.memory(216 * mb + mb / 2 - 1), "216 MB")
        XCTAssertEqual(UsageLine.memory(216 * mb + mb / 2), "217 MB", "rounded to the nearest, not cut")
        XCTAssertEqual(UsageLine.memory(1023 * mb), "1023 MB")
    }

    func testMemoryTurnsToGigabytesAtOne() {
        XCTAssertEqual(UsageLine.memory(1024 * mb), "1.00 GB")
        XCTAssertEqual(UsageLine.memory(1280 * mb), "1.25 GB")
        // 1,023.6 MB would otherwise read "1024 MB".
        XCTAssertEqual(UsageLine.memory(1023 * mb + 600 * 1024), "1.00 GB")
        XCTAssertEqual(UsageLine.memory(1023 * mb + 400 * 1024), "1023 MB")
        XCTAssertEqual(UsageLine.memory(16 * 1024 * mb), "16.00 GB")
        XCTAssertEqual(UsageLine.memory(.max), "17179869184.00 GB", "any value formats without trapping")
    }

    func testTheLineMatchesTheLiveCounters() {
        // The same calls Settings makes: a counter of its own, an hour after its launch.
        let stats = RequestStats()
        for _ in 0..<36 { stats.note() }
        let later = stats.since.addingTimeInterval(2 * 3600)
        let line = UsageLine.text(requests: stats.total, perHour: stats.perHour(now: later),
                                  averageCPU: 0.04, footprintBytes: 150 * mb)
        XCTAssertEqual(line, "36 requests since launch (about 18 an hour) · CPU 0.0% on average · Memory 150 MB")
        // In the first five minutes the rate is hidden, as before.
        let early = UsageLine.text(requests: stats.total, perHour: stats.perHour(now: stats.since.addingTimeInterval(120)),
                                   averageCPU: nil, footprintBytes: 150 * mb)
        XCTAssertEqual(early, "36 requests since launch · Memory 150 MB")
    }
}
