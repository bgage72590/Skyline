import Foundation
import XCTest
@testable import SkylineCore

/// The response cache kept its 48 most recent bodies in memory whatever their size. A city's forecast is hundreds of
/// kilobytes (some were 2 MB), it is on disk as well, and by then it has been decoded into a report. The memory tier
/// now has a byte budget, and a body over `memoryEntryByteLimit` is read from the disk each time.
final class ResponseCacheBudgetTests: XCTestCase {
    private var dir = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-cache-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func body(_ bytes: Int, _ fill: UInt8 = 7) -> Data { Data(repeating: fill, count: bytes) }

    func testTheLimitsAreTheOnesTheSettingsWereChosenFor() {
        XCTAssertEqual(ResponseCache.memoryLimit, 48)
        XCTAssertEqual(ResponseCache.memoryByteLimit, 4 * 1024 * 1024)
        XCTAssertEqual(ResponseCache.memoryEntryByteLimit, 256 * 1024)
        XCTAssertGreaterThan(ResponseCache.memoryByteLimit / ResponseCache.memoryEntryByteLimit, 8,
                             "the largest body it keeps must not be most of the budget")
    }

    func testMemoryStaysUnderTheByteBudgetAndTheDiskKeepsTheRest() async throws {
        let cache = ResponseCache(directory: dir)
        let size = 200 * 1024 // under the limit for one body, and 40 of them are twice the budget
        for i in 0..<40 { await cache.store(body(size, UInt8(i)), for: "k\(i)") }
        let bytes = await cache.memoryByteCount
        let count = await cache.memoryCount
        XCTAssertLessThanOrEqual(bytes, ResponseCache.memoryByteLimit)
        XCTAssertEqual(bytes, count * size)
        XCTAssertEqual(count, ResponseCache.memoryByteLimit / size, "as many as fit, and no fewer")
        XCTAssertLessThan(count, ResponseCache.memoryLimit, "the bytes ran out before the count did")
        for i in 0..<40 {
            let read = await cache.stale("k\(i)")
            XCTAssertEqual(read, body(size, UInt8(i)), "k\(i)")
        }
        let after = await cache.memoryByteCount
        XCTAssertLessThanOrEqual(after, ResponseCache.memoryByteLimit, "reading them back in doesn't pass it either")
    }

    func testTheLeastRecentlyUsedGoFirst() async throws {
        let cache = ResponseCache(directory: dir)
        let size = 250 * 1024
        let fits = ResponseCache.memoryByteLimit / size
        for i in 0..<fits { await cache.store(body(size, UInt8(i)), for: "k\(i)") }
        let full = await cache.memoryCount
        XCTAssertEqual(full, fits)
        _ = await cache.stale("k0") // used again, so now the newest
        await cache.store(body(size, 200), for: "new")
        try FileManager.default.removeItem(at: dir) // whatever is still answered now is in memory
        let kept = await cache.stale("k0")
        let dropped = await cache.stale("k1")
        let newest = await cache.stale("new")
        XCTAssertEqual(kept, body(size, 0))
        XCTAssertNil(dropped, "the oldest unused one made room")
        XCTAssertEqual(newest, body(size, 200))
    }

    func testALargeBodyIsServedFromDiskAndNeverHeld() async throws {
        let cache = ResponseCache(directory: dir)
        let large = body(ResponseCache.memoryEntryByteLimit + 1)
        await cache.store(large, for: "forecast")
        var count = await cache.memoryCount
        var bytes = await cache.memoryByteCount
        XCTAssertEqual(count, 0)
        XCTAssertEqual(bytes, 0)
        for _ in 0..<3 {
            let read = await cache.entry("forecast", maxAge: 60)
            XCTAssertEqual(read?.data, large)
        }
        let fresh = await cache.fresh("forecast", maxAge: 60)
        XCTAssertEqual(fresh, large)
        count = await cache.memoryCount
        bytes = await cache.memoryByteCount
        XCTAssertEqual(count, 0, "reading it doesn't bring it into memory")
        XCTAssertEqual(bytes, 0)

        // Another cache on the same folder (the next launch) reads it the same way.
        let next = ResponseCache(directory: dir)
        let again = await next.stale("forecast")
        XCTAssertEqual(again, large)
        let nextCount = await next.memoryCount
        XCTAssertEqual(nextCount, 0)
    }

    func testABodyExactlyAtTheLimitIsHeld() async throws {
        let cache = ResponseCache(directory: dir)
        await cache.store(body(ResponseCache.memoryEntryByteLimit), for: "at")
        await cache.store(body(ResponseCache.memoryEntryByteLimit + 1), for: "over")
        let count = await cache.memoryCount
        let bytes = await cache.memoryByteCount
        XCTAssertEqual(count, 1)
        XCTAssertEqual(bytes, ResponseCache.memoryEntryByteLimit)
    }

    /// The same key can hold a small answer and then a large one (a quiet day's alerts, then a storm's).
    func testALargeBodyReplacesTheSmallOneThatWasInMemory() async throws {
        let cache = ResponseCache(directory: dir)
        await cache.store(body(100, 1), for: "alerts")
        var bytes = await cache.memoryByteCount
        XCTAssertEqual(bytes, 100)
        let large = body(ResponseCache.memoryEntryByteLimit * 2, 2)
        await cache.store(large, for: "alerts")
        bytes = await cache.memoryByteCount
        let count = await cache.memoryCount
        XCTAssertEqual(bytes, 0, "the older, smaller body is gone from memory")
        XCTAssertEqual(count, 0)
        let read = await cache.stale("alerts")
        XCTAssertEqual(read, large, "and is not what a read finds")

        await cache.store(body(50, 3), for: "alerts")
        bytes = await cache.memoryByteCount
        let small = await cache.stale("alerts")
        XCTAssertEqual(bytes, 50)
        XCTAssertEqual(small, body(50, 3))
    }

    func testReplacingABodyCountsItsNewSizeOnly() async throws {
        let cache = ResponseCache(directory: dir)
        await cache.store(body(1_000), for: "a")
        await cache.store(body(3_000), for: "b")
        await cache.store(body(10), for: "a")
        var bytes = await cache.memoryByteCount
        XCTAssertEqual(bytes, 3_010)
        await cache.remove("b")
        bytes = await cache.memoryByteCount
        var count = await cache.memoryCount
        XCTAssertEqual(bytes, 10)
        XCTAssertEqual(count, 1)
        await cache.remove("b") // not there any more
        await cache.remove("never stored")
        bytes = await cache.memoryByteCount
        XCTAssertEqual(bytes, 10)
        await cache.remove("a")
        bytes = await cache.memoryByteCount
        count = await cache.memoryCount
        XCTAssertEqual(bytes, 0)
        XCTAssertEqual(count, 0)
    }

    func testPruningOldEntriesGivesTheirBytesBack() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_790_000_000))
        let cache = ResponseCache(directory: dir, now: { clock.now })
        await cache.store(body(5_000), for: "old")
        clock.now += 20 * 86400
        await cache.store(body(700), for: "new")
        await cache.prune()
        let bytes = await cache.memoryByteCount
        let count = await cache.memoryCount
        XCTAssertEqual(bytes, 700)
        XCTAssertEqual(count, 1)
        let old = await cache.stale("old")
        XCTAssertNil(old)
        // The budget still works after a prune: the count it keeps is the real one.
        let size = 200 * 1024
        for i in 0..<30 { await cache.store(body(size), for: "k\(i)") }
        let after = await cache.memoryByteCount
        XCTAssertLessThanOrEqual(after, ResponseCache.memoryByteLimit)
        XCTAssertGreaterThan(after, ResponseCache.memoryByteLimit - size)
    }

    /// A cache without a folder (tests, the offline hook) has nowhere else to keep a body.
    func testAMemoryOnlyCacheKeepsEverything() async throws {
        let cache = ResponseCache(directory: nil)
        let large = body(ResponseCache.memoryEntryByteLimit * 3)
        for i in 0..<(ResponseCache.memoryLimit + 5) { await cache.store(large, for: "k\(i)") }
        let count = await cache.memoryCount
        let bytes = await cache.memoryByteCount
        XCTAssertEqual(count, ResponseCache.memoryLimit + 5)
        XCTAssertEqual(bytes, count * large.count)
        XCTAssertGreaterThan(bytes, ResponseCache.memoryByteLimit)
        let first = await cache.stale("k0")
        XCTAssertEqual(first, large)
    }

    /// With the disk full or the folder gone, memory holds the only copy, so a large body stays after all.
    func testALargeBodyThatCouldNotBeWrittenStaysInMemory() async throws {
        let cache = ResponseCache(directory: dir)
        try FileManager.default.removeItem(at: dir)
        try Data("not a folder".utf8).write(to: dir) // every write into it now fails
        let large = body(ResponseCache.memoryEntryByteLimit * 2, 9)
        await cache.store(large, for: "forecast")
        let count = await cache.memoryCount
        XCTAssertEqual(count, 1)
        let read = await cache.entry("forecast", maxAge: 60)
        XCTAssertEqual(read?.data, large)

        // And one larger than the whole budget is still there for the caller that just stored it.
        let huge = body(ResponseCache.memoryByteLimit + 1, 4)
        await cache.store(huge, for: "huge")
        let hugeRead = await cache.stale("huge")
        XCTAssertEqual(hugeRead, huge)
        let left = await cache.memoryCount
        XCTAssertEqual(left, 1, "the others made way for it")
    }

    func testTheCountCapStillHolds() async throws {
        let cache = ResponseCache(directory: dir)
        for i in 0..<(ResponseCache.memoryLimit + 30) { await cache.store(Data("\(i)".utf8), for: "k\(i)") }
        let count = await cache.memoryCount
        XCTAssertEqual(count, ResponseCache.memoryLimit)
        let bytes = await cache.memoryByteCount
        let expected = ((30)..<(ResponseCache.memoryLimit + 30)).reduce(0) { $0 + "\($1)".utf8.count }
        XCTAssertEqual(bytes, expected, "the bytes are those of the entries that stayed")
    }

    /// What the service does on every refresh: a forecast pair over the limit, small answers under it.
    func testAServiceStillReadsItsLargeForecastBack() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_790_000_000))
        let cache = ResponseCache(directory: dir, now: { clock.now })
        let forecast = body(380 * 1024, 1)
        await cache.store(forecast, for: "https://api.open-meteo.com/v1/forecast?a")
        await cache.store(Data("{}".utf8), for: "https://api.weather.gov/points/40.71,-74.01")
        clock.now += 5 * 60
        let hit = await cache.entry("https://api.open-meteo.com/v1/forecast?a", maxAge: 10 * 60)
        XCTAssertEqual(hit?.data, forecast)
        XCTAssertEqual(hit?.storedAt, Date(timeIntervalSince1970: 1_790_000_000), "with the time it was downloaded")
        clock.now += 10 * 60
        let expired = await cache.fresh("https://api.open-meteo.com/v1/forecast?a", maxAge: 10 * 60)
        XCTAssertNil(expired)
        let stale = await cache.stale("https://api.open-meteo.com/v1/forecast?a")
        XCTAssertEqual(stale, forecast, "the offline fallback still has it")
        let bytes = await cache.memoryByteCount
        XCTAssertEqual(bytes, 2, "only the small answer is in memory")
    }
}
