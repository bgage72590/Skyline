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
    /// Fetched at once. Decoding one takes a good part of a second.
    public static let atOnce = 2
    /// A scan that failed is asked for again after this long, if it is still wanted. Its tiles stand in until then.
    public static let retryAfter: TimeInterval = 60
    /// What the scans a loop holds may weigh together: what the shared cache keeps of a loop.
    public static let byteBudget = RadarScanCache.defaultLoopByteLimit

    private var files: [Int: RadarScanFile] = [:]
    private var scans: [Int: RadarScan] = [:]
    private var loading: Set<Int> = []
    private var failed: [Int: Date] = [:]
    /// Frames whose file was refused: it can't be held however often it is read. They keep their tiles and are never
    /// asked for again. Before, such a file was downloaded and decoded again every minute.
    private var refused: Set<Int> = []
    /// What each frame's scan weighs, from when it was last in. Kept when the scan is let go, so that a frame the
    /// budget has no room for isn't fetched again just to be let go again.
    private var sizes: [Int: Int] = [:]
    /// Whether the files have been looked up. They may turn out to be none.
    public private(set) var isListed = false

    public init() {}

    public subscript(frame: Int) -> RadarScan? { scans[frame] }
    /// The names of all its files, whether or not their scans are in.
    public var names: Set<String> { Set(files.values.map(\.name)) }
    public var loadingCount: Int { loading.count }
    var heldBytes: Int { scans.values.reduce(0) { $0 + $1.heldBytes } }

    /// The file of a frame, if it has one.
    public func name(of frame: Int) -> String? { files[frame]?.name }
    /// The frame's file was refused, and it shows tiles for good.
    public func isRefused(_ frame: Int) -> Bool { refused.contains(frame) }

    /// The files are known, by frame. A frame without one keeps its tiles.
    public mutating func found(_ files: [Int: RadarScanFile]) {
        self.files = files
        isListed = true
    }

    /// Takes what the cache remembers of the files: what a scan weighed, and that a file was refused. A new list of
    /// frames is mostly the files of the list before it.
    public mutating func learn(from cache: RadarScanCache) {
        for (frame, file) in files {
            if sizes[frame] == nil, let bytes = cache.bytes(ofFile: file.name) { sizes[frame] = bytes }
            if !refused.contains(frame), cache.isRefused(file.name) { refused.insert(frame) }
        }
    }

    /// The frames whose scans the loop holds, nearest `anchor` first: all that have a file when they fit `budget`
    /// together, and otherwise the ones nearest `anchor`, up to the first that doesn't fit. The rest keep their tiles.
    ///
    /// - `anchor` is the frame the loop rests on. Of two frames as far from it, the newer comes first.
    /// - The nearest always stays, however big, or a loop of scans bigger than the budget would show none.
    /// - A scan that hasn't been in yet weighs nothing: it is fetched to find out. Once the budget is used up by
    ///   nearer frames, the ones beyond aren't fetched at all.
    /// - Frames that show the same file share one scan, and it is counted once.
    public func held(around anchor: Int, budget: Int = RadarLoopScans.byteBudget) -> [Int] {
        let order = files.keys.filter { !refused.contains($0) }.sorted { a, b in
            let da = abs(a - anchor), db = abs(b - anchor)
            return da != db ? da < db : a > b
        }
        var kept: [Int] = []
        var counted: Set<String> = []
        var bytes = 0
        for frame in order {
            guard let name = files[frame]?.name else { continue }
            let size = counted.contains(name) ? 0 : (scans[frame]?.heldBytes ?? sizes[frame] ?? 0)
            if !kept.isEmpty, bytes + size > budget { break }
            bytes += size
            counted.insert(name)
            kept.append(frame)
        }
        return kept
    }

    /// Takes the scans of `frames` that are in memory already. Returns the frames that got one.
    public mutating func adopt(_ frames: Set<Int>, from cache: RadarScanCache) -> [Int] {
        frames.sorted().filter { frame in
            guard scans[frame] == nil, let name = files[frame]?.name, let scan = cache.scanInMemory(name) else { return false }
            scans[frame] = scan
            sizes[frame] = scan.heldBytes
            return true
        }
    }

    /// The next scans to fetch, from `needed` in that order. Each counts as on its way until `arrived` or `release`.
    /// A frame whose file was refused is never among them.
    public mutating func start(_ needed: [Int], slots: Int, now: Date = Date()) -> [(frame: Int, file: RadarScanFile)] {
        var next: [(frame: Int, file: RadarScanFile)] = []
        for frame in needed where next.count < slots {
            guard let file = files[frame], scans[frame] == nil, !loading.contains(frame), !refused.contains(frame) else { continue }
            if let at = failed[frame], now.timeIntervalSince(at) < Self.retryAfter { continue }
            loading.insert(frame)
            next.append((frame, file))
        }
        return next
    }

    /// A fetch ended, with a scan or without.
    /// - Parameter refused: there is no scan because the file can't be held (`RadarScanCache.isRefused`), not because
    ///   the fetch failed. The frame isn't asked for again.
    public mutating func arrived(_ scan: RadarScan?, frame: Int, refused isRefused: Bool = false, now: Date = Date()) {
        loading.remove(frame)
        scans[frame] = scan
        if let scan { sizes[frame] = scan.heldBytes }
        if scan == nil, isRefused {
            refused.insert(frame)
            failed[frame] = nil
        } else {
            failed[frame] = scan == nil ? now : nil
        }
    }

    /// Lets go of every frame's scan except those of `frames`. Returns the frames whose fetch should stop.
    public mutating func release(keeping frames: Set<Int>) -> [Int] {
        scans = scans.filter { frames.contains($0.key) }
        let stopped = loading.subtracting(frames)
        loading.subtract(stopped)
        return stopped.sorted()
    }
}
