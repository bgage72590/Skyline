import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import SkylineCore

/// Radar volumes as the chunk bucket stores them: chunk 1 is the scan plan, then 120 radials to a chunk.
enum Level2Fixture {
    /// KOKX.
    static let latitude = 40.865528
    static let longitude = -72.863914

    /// One turn of the antenna. Every gate of it reads `dbz`, so a test can tell which one it was given.
    struct Pass: Sendable {
        var began: Date
        var dbz: Double
        var angle = 0.48
        /// False for the pass that measures wind.
        var isSurveillance = true
        /// 720 radials to the circle. Otherwise 360.
        var isSuperRes = true
        /// Chunks in front of it that hold a status report and nothing else.
        var reportsBefore = 0

        var chunkCount: Int { isSuperRes ? 6 : 3 }
    }

    /// One beam (message 31). Its gates are always healthy. A test damages the numbers that describe them.
    struct Radial: Sendable {
        var azimuth: Float
        var pass: UInt8 = 1
        /// 0 starts a pass, 1 is inside it, 2 ends it.
        var status: UInt8 = 1
        var dbz = 30.0
        var at = Date(timeIntervalSince1970: 1_797_000_000)
        var isSuperRes = true
        var gates: UInt16 = 8
        var step: UInt16 = 250
        var scale: Float = 2
        var offset: Float = 66
    }

    /// "20:30:47" on the day the tests use.
    static func time(_ clock: String) -> Date { ISO8601DateFormatter().date(from: "2026-12-16T\(clock)Z")! }

    static func be(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    static func be(_ v: UInt32) -> [UInt8] { be(UInt16(v >> 16)) + be(UInt16(v & 0xFFFF)) }
    static func f32(_ v: Float) -> [UInt8] { be(v.bitPattern) }
    static func zeros(_ count: Int) -> [UInt8] { [UInt8](repeating: 0, count: count) }

    /// Days counted from 1 on 1970-01-01, and the milliseconds since that midnight.
    private static func stamp(_ date: Date) -> (day: Int, ms: Int) {
        let ms = Int((date.timeIntervalSince1970 * 1_000).rounded())
        return (ms / 86_400_000 + 1, ms % 86_400_000)
    }

    /// Every message has 12 unused bytes in front of its header.
    private static func message(type: UInt8, body: [UInt8]) -> [UInt8] {
        zeros(12) + be(UInt16((16 + body.count) / 2)) + [0, type] + zeros(12) + body
    }

    static func message(_ r: Radial) -> [UInt8] {
        let sample = UInt8(clamping: Int((r.dbz * 2 + 66).rounded()))
        var body = zeros(88) + [UInt8](repeating: sample, count: 8)
        func put(_ bytes: [UInt8], at start: Int) { body.replaceSubrange(start..<start + bytes.count, with: bytes) }
        let (day, ms) = stamp(r.at)
        put(Array("KOKX".utf8) + be(UInt32(ms)) + be(UInt16(day)), at: 0)
        put(f32(r.azimuth), at: 12)
        put([r.isSuperRes ? 1 : 2, r.status, r.pass], at: 20)
        put(be(UInt16(2)) + be(UInt32(40)) + be(UInt32(60)), at: 30) // two blocks, and where they are
        put(Array("RVOL".utf8), at: 40)
        put(f32(Float(latitude)) + f32(Float(longitude)), at: 48)
        put(Array("DREF".utf8), at: 60)
        put(be(r.gates) + be(UInt16(2_125)) + be(r.step), at: 68)
        put([8] + f32(r.scale) + f32(r.offset), at: 79)
        return message(type: 31, body: body)
    }

    /// Any other message sits in a slot of fixed size, most of it unused.
    static func slot(type: UInt8, body: [UInt8] = zeros(24)) -> [UInt8] {
        let used = message(type: type, body: body)
        return used + zeros(2_432 - used.count)
    }

    /// Message 5: 22 bytes, then 46 for each pass.
    static func plan(_ passes: [Pass]) -> [UInt8] {
        var body = zeros(6) + be(UInt16(passes.count)) + zeros(14)
        for pass in passes {
            let waveform: UInt8 = pass.isSurveillance ? 1 : 2
            let superRes: UInt8 = pass.isSuperRes ? 1 : 0
            body += be(UInt16((pass.angle * 32_768 / 180).rounded()))
            body += [0, waveform, superRes]
            body += zeros(41)
        }
        return slot(type: 5, body: body)
    }

    /// The length, then the messages. The bucket sends them compressed.
    static func record(_ messages: [UInt8], compressed: Bool = false) throws -> [UInt8] {
        let stored = try compressed ? bzip2(messages) : messages
        return be(UInt32(stored.count)) + stored
    }

    static func header(opened: Date) -> [UInt8] {
        let (day, ms) = stamp(opened)
        return Array("AR2V0006.001".utf8) + be(UInt32(day)) + be(UInt32(ms)) + Array("KOKX".utf8)
    }

    /// A short file: these radials in one record.
    static func archive(_ radials: [Radial], compressed: Bool = false) throws -> [UInt8] {
        try header(opened: radials.first?.at ?? Date()) + record(radials.flatMap(message), compressed: compressed)
    }

    /// Every chunk of a volume, by number.
    static func chunks(opened: Date, passes: [Pass], compressed: Bool = false) throws -> [Int: Data] {
        let first = zeros(2_432) + slot(type: 2) + plan(passes) + zeros(2_432)
        var chunks = try [1: Data(header(opened: opened) + record(first, compressed: compressed))]
        for (index, pass) in passes.enumerated() {
            for _ in 0..<pass.reportsBefore { chunks[chunks.count + 1] = try Data(record(slot(type: 2), compressed: compressed)) }
            let count = pass.chunkCount * 120
            for start in stride(from: 0, to: count, by: 120) {
                var messages: [UInt8] = []
                for i in start..<start + 120 {
                    let status: UInt8 = i == 0 ? 0 : i == count - 1 ? 2 : 1
                    messages += message(Radial(azimuth: (Float(i) + 0.5) * 360 / Float(count), pass: UInt8(index + 1), status: status,
                                               dbz: pass.dbz, at: pass.began.addingTimeInterval(Double(i) * 0.02), isSuperRes: pass.isSuperRes))
                    // The radar reports its own status a few times a volume, right between two radials.
                    if i % 240 == 50 { messages += slot(type: 2) }
                }
                chunks[chunks.count + 1] = try Data(record(messages, compressed: compressed))
            }
        }
        return chunks
    }

    /// Through the system library the decoder loads. The command-line tool isn't installed everywhere.
    static func bzip2(_ bytes: [UInt8]) throws -> [UInt8] {
        typealias Compress = @convention(c) (UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<UInt32>?,
                                             UnsafeMutablePointer<CChar>?, UInt32, Int32, Int32, Int32) -> Int32
        let names: [String] = ["libbz2.so.1", "libbz2.so.1.0", "/usr/lib/libbz2.dylib"]
        let library = try #require(names.lazy.compactMap { dlopen($0, RTLD_NOW) }.first)
        let symbol = try #require(dlsym(library, "BZ2_bzBuffToBuffCompress"))
        let compress = unsafeBitCast(symbol, to: Compress.self)
        var source = bytes.map { CChar(bitPattern: $0) }
        var out = [CChar](repeating: 0, count: bytes.count + bytes.count / 100 + 600) // the worst case it documents
        var size = UInt32(out.count)
        let status = compress(&out, &size, &source, UInt32(source.count), 1, 0, 0)
        try #require(status == 0)
        return out.prefix(Int(size)).map { UInt8(bitPattern: $0) }
    }
}

/// A chunk bucket with one volume in it. Files can be damaged or missing, and downloads can fail.
actor ChunkBucket {
    let volume: Level2Catalog.Volume
    private var files: [Int: Data]
    private var failures: [Int: [any Error]] = [:]
    /// Chunk numbers in the order they were asked for.
    private(set) var downloads: [Int] = []

    init(opened: Date, passes: [Level2Fixture.Pass], compressed: Bool = false) throws {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd-HHmmss"
        volume = try #require(Level2Catalog.parseKey("KOKX/384/\(format.string(from: opened))-001-S")).volume
        files = try Level2Fixture.chunks(opened: opened, passes: passes, compressed: compressed)
    }

    /// Nil takes the chunk out of the listing.
    func change(_ chunk: Int, _ edit: @Sendable (Data) -> Data?) { files[chunk] = files[chunk].flatMap(edit) }

    /// One error for each time the chunk is asked for, then it downloads.
    func fail(_ chunk: Int, with errors: [any Error]) { failures[chunk] = errors }

    nonisolated var loader: Level2ScanLoader {
        Level2ScanLoader(retryDelays: [.zero, .zero], list: { await self.keys(prefix: $0) }, get: { try await self.file($0) })
    }

    private func keys(prefix: String) -> [String] {
        files.keys.sorted()
            .map { volume.prefix + String(format: "-%03d-", $0) + ($0 == 1 ? "S" : "I") }
            .filter { $0.hasPrefix(prefix) }
    }

    private func file(_ key: String) throws -> Data {
        guard let chunk = Level2Catalog.parseKey(key)?.chunk, let file = files[chunk] else { throw Level2Error.badResponse(404) }
        downloads.append(chunk)
        if failures[chunk]?.isEmpty == false { throw failures[chunk]!.removeFirst() }
        return file
    }
}
