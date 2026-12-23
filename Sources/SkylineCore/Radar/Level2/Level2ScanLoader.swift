import Foundation

/// Downloads one low-level scan from the chunk bucket, whole or not at all.
///
/// A slice that never arrived looks exactly like dry weather, and it would stay in the loop for as long as
/// the frame does. A frame without a scan keeps IEM's picture, which is the full circle.
public struct Level2ScanLoader: Sendable {
    public enum Failure: Error, Equatable {
        /// Not in the volume's listing: skipped by the feed, or not uploaded yet.
        case missingChunk(Int)
        /// No low-level pass of the volume began in the frame's minute.
        case noSuchPass
        /// Everything arrived, and part of the circle still isn't there.
        case incomplete
    }

    private let list: @Sendable (_ prefix: String) async throws -> [String]
    private let get: @Sendable (_ key: String) async throws -> Data
    /// Waits before asking again for something that failed.
    private let retryDelays: [Duration]

    /// A pass is 6 chunks, and a few that only hold a status report can come first. Reading stops here if its
    /// end is never found.
    static let maxChunks = 16
    static let maxBytes = 8 << 20

    public init(client: Level2Client = Level2Client()) {
        self.init(retryDelays: [.milliseconds(500), .milliseconds(1_500)],
                  list: { try await client.listKeys(prefix: $0, maxPages: 2) },
                  get: { try await client.get(key: $0) })
    }

    init(retryDelays: [Duration], list: @escaping @Sendable (_ prefix: String) async throws -> [String],
         get: @escaping @Sendable (_ key: String) async throws -> Data) {
        self.retryDelays = retryDelays
        self.list = list
        self.get = get
    }

    /// The location is used until the volume gives its own.
    public func load(_ scan: Level2Catalog.Scan, latitude: Double, longitude: Double) async throws -> Level2Sweep {
        let keys = try await retrying { try await list(scan.volume.prefix + "-") }
        var chunks: [Int: String] = [:]
        for key in keys {
            guard let parsed = Level2Catalog.parseKey(key), parsed.volume.prefix == scan.volume.prefix else { continue }
            chunks[parsed.chunk] = key
        }
        guard let start = chunks[1] else { throw Failure.missingChunk(1) }
        var opened = Level2VolumeReader(fallbackLatitude: latitude, fallbackLongitude: longitude)
        opened.append(try await retrying { try await get(start) })
        if scan.isOpening {
            guard let sweep = try await pass(of: scan, from: 2, chunks: chunks, reader: opened) else { throw Failure.noSuchPass }
            return sweep
        }
        guard let lowest = opened.plan.first?.angleDegrees else { throw Failure.noSuchPass }
        for repeated in opened.plan.dropFirst() where repeated.isSurveillance && abs(repeated.angleDegrees - lowest) < 0.1 {
            // A volume can end before its plan does.
            guard chunks[repeated.firstChunk] != nil else { break }
            var reader = opened
            reader.seek(pass: repeated.number)
            if let sweep = try await pass(of: scan, from: repeated.firstChunk, chunks: chunks, reader: reader) { return sweep }
        }
        throw Failure.noSuchPass
    }

    /// Reads chunks from `first` until the pass ends. Nil when it turns out to be a different repeat.
    private func pass(of scan: Level2Catalog.Scan, from first: Int, chunks: [Int: String],
                      reader opened: Level2VolumeReader) async throws -> Level2Sweep? {
        var reader = opened
        var bytes = 0
        for number in first..<first + Self.maxChunks {
            try Task.checkCancellation()
            guard let key = chunks[number] else { throw Failure.missingChunk(number) }
            let data = try await retrying { try await get(key) }
            bytes += data.count
            guard bytes <= Self.maxBytes else { throw Level2Error.tooLarge }
            reader.append(data)
            // The plan says where to start looking for a repeat. Only its own clock says which minute it belongs to.
            if !scan.isOpening, let began = reader.began, !scan.holds(passBeganAt: began) { return nil }
            if reader.elevationDone { break }
        }
        // A repeat without a readable clock has its volume's time, which is never in the frame's minute.
        guard let sweep = reader.finish(), sweep.isWhole,
              scan.isOpening || scan.holds(passBeganAt: sweep.time) else { throw Failure.incomplete }
        return sweep
    }

    private func retrying<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        for delay in retryDelays {
            do { return try await work() } catch where Self.mayPass(error) { try await Task.sleep(for: delay) }
        }
        return try await work()
    }

    /// A dropped connection or a busy server is worth asking again. A missing file or a cancelled load isn't.
    static func mayPass(_ error: any Error) -> Bool {
        switch error {
        case Level2Error.badResponse(let status): status >= 500 || status == 429 || status == 408
        case let error as URLError: error.code != .cancelled
        default: false
        }
    }
}
