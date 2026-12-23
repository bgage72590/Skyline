import Foundation
import Testing
@testable import SkylineCore

/// Opening a city used to download the whole radar loop (about 20 MB), playing or not, and keep it for as long as the
/// city was selected. Paused, one scan is fetched now, and the loop is let go a while after it was last used.
struct RadarLoopScansTests {
    // MARK: What the maps hold

    @Test func aPausedRadarNeverHoldsTheLoop() {
        var hold = RadarLoopHold()
        hold.update(isVisible: true, isPlaying: false, isScrubbing: false)
        #expect(!hold.fetchesLoop && !hold.keepsScans && !hold.keepsPictures && !hold.awaitsRelease)
    }

    @Test func playAndScrubbingFetchTheLoopAndAPauseKeepsItForAWhile() {
        for (playing, scrubbing) in [(true, false), (false, true), (true, true)] {
            var hold = RadarLoopHold()
            hold.update(isVisible: true, isPlaying: playing, isScrubbing: scrubbing)
            #expect(hold.fetchesLoop && hold.keepsScans && hold.keepsPictures && !hold.awaitsRelease)
            hold.update(isVisible: true, isPlaying: false, isScrubbing: false)
            #expect(!hold.fetchesLoop && hold.keepsScans && hold.keepsPictures && hold.awaitsRelease)
            // Playing again before that is up: nothing was lost, and nothing is due.
            var again = hold
            again.update(isVisible: true, isPlaying: true, isScrubbing: false)
            #expect(again.fetchesLoop && again.keepsPictures && !again.awaitsRelease)
            hold.release()
            #expect(hold == RadarLoopHold())
        }
    }

    @Test func aHiddenWindowDropsItsPicturesAtOnceAndItsScansLater() {
        var hold = RadarLoopHold()
        hold.update(isVisible: true, isPlaying: true, isScrubbing: false)
        hold.update(isVisible: false, isPlaying: true, isScrubbing: false)
        #expect(!hold.fetchesLoop && hold.keepsScans && !hold.keepsPictures && hold.awaitsRelease)
        var back = hold
        back.update(isVisible: true, isPlaying: true, isScrubbing: false)
        #expect(back.fetchesLoop && back.keepsPictures && !back.awaitsRelease)
        hold.release()
        #expect(!hold.keepsScans && !hold.awaitsRelease)
    }

    /// Nothing played, but the tiles and scans of the cities visited can go too.
    @Test func aWindowThatIsHiddenWithoutPlayingIsStillDue() {
        var hold = RadarLoopHold()
        hold.update(isVisible: false, isPlaying: false, isScrubbing: false)
        #expect(hold.awaitsRelease && !hold.keepsScans)
        hold.update(isVisible: true, isPlaying: false, isScrubbing: false)
        #expect(hold == RadarLoopHold())
    }

    // MARK: What is fetched

    @Test func pausedOnlyTheFrameOnScreenIsFetched() async {
        var loop = Loop(frames: 13)
        await loop.fetch(playing: false, shown: 12)
        #expect(loop.fetched == [12])
        // A step back and forth: one more, and the map still holds one.
        for shown in [12, 11, 12, 11] { await loop.fetch(playing: false, shown: shown) }
        #expect(loop.fetched == [12, 11])
        #expect(loop.scans.heldBytes == scanBytes)
    }

    @Test func playingFetchesTheRestTwoAtATimeFromTheFrameOnScreen() async {
        var loop = Loop(frames: 13)
        await loop.fetch(playing: false, shown: 12)
        await loop.fetch(playing: true, shown: 12)
        // The ones that play next, then the newest.
        #expect(loop.fetched == [12, 0, 1, 2, 11, 10, 9, 8, 7, 6, 5, 4, 3])
        #expect(loop.mostAtOnce == 2)
        #expect(loop.scans.heldBytes == 13 * scanBytes)
        await loop.fetch(playing: true, shown: 5)
        #expect(loop.fetched.count == 13)
    }

    @Test func aPauseHalfwayStartsNoMoreAndTheReleaseStopsTheRest() async {
        var loop = Loop(frames: 13)
        loop.start(playing: true, shown: 12)
        #expect(loop.running == [12, 0])
        loop.start(playing: false, shown: 12)
        #expect(loop.running == [12, 0])
        await loop.finish(12)
        #expect(loop.scans[12] != nil)
        #expect(loop.scans.release(keeping: [12]) == [0])
        #expect(loop.scans.loadingCount == 0)
        #expect(loop.scans.heldBytes == scanBytes)
    }

    @Test func framesWithoutAFileKeepTheirTiles() async {
        var loop = Loop(frames: 6, without: [1, 4, 5]) // a gap in the scans, and two forecast frames
        #expect(loop.scans.isListed && loop.scans.names == ["OKX/0", "OKX/2", "OKX/3"])
        await loop.fetch(playing: true, shown: 3)
        #expect(Set(loop.fetched) == [0, 2, 3])
        #expect(loop.scans[1] == nil && loop.scans[5] == nil)
        #expect(!RadarLoopScans().isListed)
    }

    @Test func aScanThatFailedIsAskedForAgainAMinuteLater() {
        var loop = Loop(frames: 2)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(loop.scans.start([1], slots: 2, now: start).map(\.frame) == [1])
        loop.scans.arrived(nil, frame: 1, now: start)
        #expect(loop.scans[1] == nil && loop.scans.loadingCount == 0)
        #expect(loop.scans.start([1], slots: 2, now: start.addingTimeInterval(59)).isEmpty)
        #expect(loop.scans.start([1, 0], slots: 2, now: start.addingTimeInterval(59)).map(\.frame) == [0])
        #expect(loop.scans.start([1], slots: 2, now: start.addingTimeInterval(60)).map(\.frame) == [1])
    }

    // MARK: What is not fetched again

    @Test func aNewListTakesOverTheScansInMemory() async {
        let cache = RadarScanCache()
        let files = (0..<14).map { SlowFile("OKX/\($0)", minute: $0 * 5, finished: true) }
        cache.holdLoop(Set(files.map(\.name)))
        var old: [RadarScan?] = []
        for file in files.dropLast() { old.append(await cache.scan(file.file)) }
        // A new scan came: the same loop, one frame later.
        var next = RadarLoopScans()
        next.found(Dictionary(uniqueKeysWithValues: (0..<13).map { ($0, files[$0 + 1].file) }))
        #expect(next.adopt(Set(0..<13), from: cache) == Array(0..<12))
        #expect((0..<12).allSatisfy { next[$0] === old[$0 + 1] })
        #expect(next.adopt(Set(0..<13), from: cache).isEmpty)
        #expect(next.start(Array(0..<13), slots: 2).map(\.file.name) == ["OKX/13"])
    }

    @Test func framesThatShareAFileDownloadItOnce() async {
        let cache = RadarScanCache()
        let file = SlowFile("OKX/1", finished: true)
        var scans = RadarLoopScans()
        scans.found([0: file.file, 1: file.file])
        let started = scans.start([0, 1], slots: 2)
        #expect(started.map(\.frame) == [0, 1])
        for (frame, file) in started { scans.arrived(await cache.scan(file), frame: frame) }
        #expect(scans[0] === scans[1])
        #expect(file.starts == 1)
    }

    // MARK: Painted pictures

    /// Every pan and zoom of a paused map used to leave its full-size picture (up to 24 MB) in the loop's budget.
    @Test func aPausedMapKeepsOnePictureHoweverMuchItMoves() {
        let cache = RadarFrameCache<Int>(byteBudget: RadarPaintBudget.restFrameBytes)
        let shown = RadarFrameToken(generation: UUID(), index: 12)
        for zoom in 1...8 {
            cache.store(zoom, token: shown, request: view(zoom), bytes: RadarPaintBudget.restFrameBytes)
            #expect(cache.occupiedBytes <= RadarPaintBudget.restFrameBytes)
        }
        #expect(cache.count == 1)
        #expect(cache.picture(token: shown, covering: view(8))?.picture == 8)
    }

    @Test func theLoopGetsItsBudgetWhilePlayingAndGivesItBackAfterwards() {
        let cache = RadarFrameCache<Int>(byteBudget: RadarPaintBudget.restFrameBytes)
        let generation = UUID()
        cache.byteBudget = RadarPaintBudget.extraBytes
        for index in 0..<13 {
            cache.store(index, token: RadarFrameToken(generation: generation, index: index), request: view(1), bytes: RadarPaintBudget.playbackFrameBytes)
        }
        // A second pass paints nothing: every frame is there.
        for index in 0..<13 {
            #expect(cache.picture(token: RadarFrameToken(generation: generation, index: index), covering: view(1))?.picture == index)
        }
        cache.byteBudget = RadarPaintBudget.restFrameBytes
        #expect(cache.byteBudget == RadarPaintBudget.restFrameBytes)
        #expect(cache.occupiedBytes <= RadarPaintBudget.restFrameBytes)
        #expect(cache.picture(token: RadarFrameToken(generation: generation, index: 12), covering: view(1))?.picture == 12)
    }

    private func view(_ zoom: Int) -> RadarRenderRequest {
        RadarRenderRequest(mapX: 0, mapY: 0, mapWidth: 1000 / Double(zoom), mapHeight: 640 / Double(zoom), width: 1600, height: 1000, smooth: true)
    }
}

/// A map's side of the fetching: it asks for what its frames need, and reads each file through the shared cache.
private struct Loop {
    var scans = RadarLoopScans()
    private let cache = RadarScanCache()
    private let files: [Int: RadarScanFile]
    private let count: Int
    private(set) var fetched: [Int] = []
    private(set) var running: [Int] = []
    private(set) var mostAtOnce = 0

    init(frames: Int, without missing: Set<Int> = []) {
        count = frames
        let known = (0..<frames).filter { !missing.contains($0) }
        files = Dictionary(uniqueKeysWithValues: known.map { ($0, SlowFile("OKX/\($0)", minute: $0 * 5, finished: true).file) })
        scans.found(files)
    }

    mutating func start(playing: Bool, shown: Int) {
        let needed = RadarPolicy.loadOrder(count: count, shown: shown, holdsLoop: playing)
        for (frame, _) in scans.start(needed, slots: RadarLoopScans.atOnce - scans.loadingCount) {
            fetched.append(frame)
            running.append(frame)
        }
        mostAtOnce = max(mostAtOnce, scans.loadingCount)
    }

    mutating func finish(_ frame: Int) async {
        running.removeAll { $0 == frame }
        guard let file = files[frame] else { return }
        scans.arrived(await cache.scan(file), frame: frame)
    }

    /// Until nothing is left to fetch. A paused map lets go of the frames it no longer shows.
    mutating func fetch(playing: Bool, shown: Int) async {
        let kept = playing ? Set(0..<count) : [shown]
        _ = scans.release(keeping: kept)
        _ = scans.adopt(kept, from: cache)
        start(playing: playing, shown: shown)
        while let frame = running.first {
            await finish(frame)
            start(playing: playing, shown: shown)
        }
    }
}
