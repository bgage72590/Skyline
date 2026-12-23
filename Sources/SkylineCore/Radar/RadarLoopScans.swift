import Foundation

/// How much of the radar loop the maps fetch, and how much they keep.
///
/// Paused, a map shows one picture, so one picture is all it fetches. What a playing loop fetched stays for a while
/// after a pause, so playing again starts at once.
public struct RadarLoopHold: Equatable, Sendable {
    /// How long a loop is kept once nothing plays it.
    public static let releaseAfter: Duration = .seconds(45)

    /// Fetch every frame: the loop plays, is about to, or is being scrubbed.
    public private(set) var fetchesLoop = false
    /// Keep the scan of every frame.
    public private(set) var keepsScans = false
    /// Keep the tiles and painted pictures of every frame too. They go as soon as the window is hidden: a picture is
    /// quick to paint again, and a scan isn't quick to download.
    public private(set) var keepsPictures = false
    /// `release()` is due `releaseAfter` after this turns true.
    public private(set) var awaitsRelease = false

    public init() {}

    public mutating func update(isVisible: Bool, isPlaying: Bool, isScrubbing: Bool) {
        fetchesLoop = isVisible && (isPlaying || isScrubbing)
        if fetchesLoop { keepsScans = true }
        keepsPictures = keepsScans && isVisible
        awaitsRelease = !fetchesLoop && (keepsScans || !isVisible)
    }

    /// From here on only the picture on screen is kept.
    public mutating func release() {
        keepsScans = false
        keepsPictures = false
        awaitsRelease = false
    }
}

/// The scans of one list of frames: which are in, which are on their way, and which to fetch or let go next.
public struct RadarLoopScans: Sendable {
    /// Fetched at once. Decoding one takes a good part of a second, and a national field inflates to 49 MB on the way.
    public static let atOnce = 2
    /// A scan that failed is asked for again after this long, if it is still wanted. Its tiles stand in until then.
    public static let retryAfter: TimeInterval = 60

    private var files: [Int: RadarScanFile] = [:]
    private var scans: [Int: RadarScan] = [:]
    private var loading: Set<Int> = []
    private var failed: [Int: Date] = [:]
    /// Whether the files have been looked up. They may turn out to be none.
    public private(set) var isListed = false

    public init() {}

    public subscript(frame: Int) -> RadarScan? { scans[frame] }
    /// The names of all its files, whether or not their scans are in.
    public var names: Set<String> { Set(files.values.map(\.name)) }
    public var loadingCount: Int { loading.count }
    var heldBytes: Int { scans.values.reduce(0) { $0 + $1.heldBytes } }

    /// The files are known, by frame. A frame without one keeps its tiles.
    public mutating func found(_ files: [Int: RadarScanFile]) {
        self.files = files
        isListed = true
    }

    /// Takes the scans of `frames` that are in memory already. Returns the frames that got one.
    public mutating func adopt(_ frames: Set<Int>, from cache: RadarScanCache) -> [Int] {
        frames.sorted().filter { frame in
            guard scans[frame] == nil, let name = files[frame]?.name, let scan = cache.scanInMemory(name) else { return false }
            scans[frame] = scan
            return true
        }
    }

    /// The next scans to fetch, from `needed` in that order. Each counts as on its way until `arrived` or `release`.
    public mutating func start(_ needed: [Int], slots: Int, now: Date = Date()) -> [(frame: Int, file: RadarScanFile)] {
        var next: [(frame: Int, file: RadarScanFile)] = []
        for frame in needed where next.count < slots {
            guard let file = files[frame], scans[frame] == nil, !loading.contains(frame) else { continue }
            if let at = failed[frame], now.timeIntervalSince(at) < Self.retryAfter { continue }
            loading.insert(frame)
            next.append((frame, file))
        }
        return next
    }

    /// A fetch ended, with a scan or without.
    public mutating func arrived(_ scan: RadarScan?, frame: Int, now: Date = Date()) {
        loading.remove(frame)
        scans[frame] = scan
        failed[frame] = scan == nil ? now : nil
    }

    /// Lets go of every frame's scan except those of `frames`. Returns the frames whose fetch should stop.
    public mutating func release(keeping frames: Set<Int>) -> [Int] {
        scans = scans.filter { frames.contains($0.key) }
        let stopped = loading.subtracting(frames)
        loading.subtract(stopped)
        return stopped.sorted()
    }
}
