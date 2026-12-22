import Foundation
import Testing
@testable import SkylineCore

/// The moving loop must not repaint a frame it already painted for this view, and a playback-sized
/// frame has to stay cheap. Still frames keep the full pixel cap.
struct RadarLoopPaintTests {
    private static let siteLat = 25.611
    private static let siteLon = -80.413

    @Test func movingLoopDropsToOnePixelPerPoint() {
        // The expanded Miami window: ~400 km across 1092 pt, so a 250 m gate is finer than a point
        // and a still frame asks for the Retina scale. Playback does not.
        let pointMeters = 400_000.0 / 1092
        #expect(pointMeters > 250)
        let still = RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: pointMeters, backingScale: 2, smooth: true)
        let moving = RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: pointMeters, backingScale: 2, smooth: true, playing: true)
        #expect(still == 2)
        #expect(moving == 1)
        // Zoomed in, both are already one pixel per point.
        #expect(RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: 25, backingScale: 2, smooth: true, playing: true) == 1)
        // Raw keeps the backing scale when paused, and drops to one pixel per point while moving.
        #expect(RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: pointMeters, backingScale: 2, smooth: false) == 2)
        #expect(RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: pointMeters, backingScale: 2, smooth: false, playing: true) == 1)
    }

    @Test func expandedMiamiPlaybackIsUnderTheCapAndTheStillFrameIsNot() throws {
        let play = try #require(Self.miami(playing: true))
        let rest = try #require(Self.miami(playing: false))
        #expect(play.width * play.height <= RadarPaintBudget.playbackMaxPixels)
        // Rounding can land a pixel or two over the cap; the shrink still targets it.
        #expect(rest.width * rest.height <= RadarPaintBudget.restMaxPixels + rest.width + rest.height)
        #expect(rest.width * rest.height > play.width * play.height * 3,
                "playback \(play.width)x\(play.height) should be about a quarter of still \(rest.width)x\(rest.height)")
        #expect(!rest.covers(play))
        #expect(!play.covers(rest))
    }

    @Test func fullLoopPlusAStillFrameFitsInTheExtraBudget() {
        let frames = RadarRange.allCases.map { $0.totalMinutes / $0.stepMinutes + 1 }.max() ?? 0
        #expect(frames == 13)
        let bytes = frames * RadarPaintBudget.playbackFrameBytes + RadarPaintBudget.restFrameBytes
        #expect(bytes <= RadarPaintBudget.extraBytes)
        #expect(RadarPaintBudget.extraBytes <= 150 * 1024 * 1024)
    }

    @Test func secondPassOverTheLoopDoesNotRepaint() {
        let cache = RadarFrameCache<RadarImage>()
        let request = RadarRenderRequest(mapX: 0, mapY: 0, mapWidth: 1000, mapHeight: 640, width: 32, height: 20, smooth: true)
        let generation = UUID()
        var paints = 0
        for _ in 0..<2 {
            for index in 0..<13 {
                let token = RadarFrameToken(generation: generation, index: index)
                let image = cache.picture(token: token, covering: request, bytes: { _ in 32 * 20 * 4 }) {
                    paints += 1
                    return RadarImage(width: 32, height: 20, pixels: [UInt8](repeating: UInt8(index), count: 32 * 20 * 4),
                                      mapX: 0, mapY: 0, mapWidth: 1000, mapHeight: 640, hasEcho: index > 0)
                }
                #expect(image?.pixels.first == UInt8(index))
            }
        }
        #expect(paints == 13)
        #expect(cache.count == 13)
    }

    @Test func secondRenderOfTheSameFrameIsTheCachedPicture() throws {
        let sweep = Self.sweep { _, gate in (80..<160).contains(gate) ? 40 : nil }
        let request = Self.request(azimuth: 90, gate: 120, meters: 8_000, pixels: 48, smooth: true)
        let cache = RadarFrameCache<RadarImage>()
        let token = RadarFrameToken(generation: UUID(), index: 3)
        var paints = 0
        func paint() -> RadarImage? {
            paints += 1
            return Level2Renderer.render(sweep, request: request)
        }
        let first = cache.picture(token: token, covering: request, bytes: { $0.pixels.count }, paint: paint)
        let second = cache.picture(token: token, covering: request, bytes: { $0.pixels.count }, paint: paint)
        #expect(paints == 1)
        let image = try #require(first)
        #expect(image.hasEcho)
        #expect(image.pixels == second?.pixels)
    }

    @Test func aPanHitsTheCacheAndAZoomDoesNot() throws {
        let cache = RadarFrameCache<Int>()
        let base = try #require(RadarRenderRequest.padded(visibleX: 1000, visibleY: 2000, visibleWidth: 500, visibleHeight: 300,
                                                          viewWidth: 1000, viewHeight: 600, pixelsPerPoint: 1, smooth: true))
        let token = RadarFrameToken(generation: UUID(), index: 0)
        cache.store(1, token: token, request: base, bytes: 128)
        let panned = try #require(RadarRenderRequest.padded(visibleX: 1080, visibleY: 2040, visibleWidth: 500, visibleHeight: 300,
                                                            viewWidth: 1000, viewHeight: 600, pixelsPerPoint: 1, smooth: true))
        #expect(cache.picture(token: token, covering: panned)?.picture == 1)
        let zoomed = try #require(RadarRenderRequest.padded(visibleX: 1100, visibleY: 2060, visibleWidth: 250, visibleHeight: 150,
                                                            viewWidth: 1000, viewHeight: 600, pixelsPerPoint: 1, smooth: true))
        #expect(cache.picture(token: token, covering: zoomed) == nil)
    }

    @Test func aLateSnowMaskRepaintsOnlyTheFramesPaintedWithoutIt() {
        let cache = RadarFrameCache<Int>()
        let request = RadarRenderRequest(mapX: 0, mapY: 0, mapWidth: 1000, mapHeight: 640, width: 32, height: 20, smooth: true)
        let generation = UUID()
        let early = Date(timeIntervalSince1970: 1_800_000_000), late = early.addingTimeInterval(120)
        func token(_ i: Int) -> RadarFrameToken { RadarFrameToken(generation: generation, index: i) }
        // First pass: frames 0 and 1 painted before their masks, frame 2 with its mask, 3 has none.
        cache.store(100, token: token(0), request: request, bytes: 8, pendingPrecip: early)
        cache.store(101, token: token(1), request: request, bytes: 8, pendingPrecip: late)
        cache.store(102, token: token(2), request: request, bytes: 8)
        cache.store(103, token: token(3), request: request, bytes: 8)
        // The mask for frame 0 lands. Only frame 0 needs painting again.
        #expect(cache.dropPending(precipSlot: early) == 1)
        #expect(cache.picture(token: token(0), covering: request) == nil)
        #expect(cache.picture(token: token(1), covering: request)?.picture == 101)
        #expect(cache.picture(token: token(2), covering: request)?.picture == 102)
        #expect(cache.picture(token: token(3), covering: request)?.picture == 103)
        // Painted again with the mask, it stays when the same slot is reported again.
        cache.store(200, token: token(0), request: request, bytes: 8)
        #expect(cache.dropPending(precipSlot: early) == 0)
        #expect(cache.picture(token: token(0), covering: request)?.picture == 200)
        #expect(cache.dropPending(precipSlot: late) == 1)
    }

    @Test func anIdleMapKeepsOnlyTheFrameOnScreen() {
        let cache = RadarFrameCache<Int>()
        let generation = UUID()
        let playback = RadarRenderRequest(mapX: 0, mapY: 0, mapWidth: 1000, mapHeight: 640, width: 1600, height: 1000, smooth: true)
        let rest = RadarRenderRequest(mapX: 0, mapY: 0, mapWidth: 1000, mapHeight: 640, width: 3000, height: 2000, smooth: true)
        for index in 0..<13 {
            cache.store(index, token: RadarFrameToken(generation: generation, index: index), request: playback,
                        bytes: RadarPaintBudget.playbackFrameBytes)
        }
        let shown = RadarFrameToken(generation: generation, index: 5)
        cache.store(50, token: shown, request: rest, bytes: RadarPaintBudget.restFrameBytes) // the paused, sharp picture
        cache.trim(keeping: shown)
        #expect(cache.count == 1)
        #expect(cache.picture(token: shown, covering: rest)?.picture == 50)
        #expect(cache.occupiedBytes == RadarPaintBudget.restFrameBytes)
        cache.trim(keeping: nil)
        #expect(cache.count == 0)
    }

    @Test func stillFramesAreEvictedBeforeTheLoop() {
        let cache = RadarFrameCache<Int>(byteBudget: RadarPaintBudget.extraBytes)
        let generation = UUID()
        let playback = RadarRenderRequest(mapX: 0, mapY: 0, mapWidth: 1000, mapHeight: 640,
                                          width: 1600, height: 1000, smooth: true)
        let rest = RadarRenderRequest(mapX: 0, mapY: 0, mapWidth: 1000, mapHeight: 640,
                                      width: 3000, height: 2000, smooth: true)
        #expect(playback.width * playback.height == RadarPaintBudget.playbackMaxPixels)
        #expect(rest.width * rest.height == RadarPaintBudget.restMaxPixels)
        for index in 0..<13 {
            cache.store(index, token: RadarFrameToken(generation: generation, index: index),
                        request: playback, bytes: RadarPaintBudget.playbackFrameBytes)
        }
        for index in 0..<4 {
            cache.store(100 + index, token: RadarFrameToken(generation: generation, index: index),
                        request: rest, bytes: RadarPaintBudget.restFrameBytes)
        }
        #expect(cache.occupiedBytes <= RadarPaintBudget.extraBytes)
        for index in 0..<13 {
            let hit = cache.picture(token: RadarFrameToken(generation: generation, index: index), covering: playback)
            #expect(hit?.picture == index)
        }
        // The oldest still frame was the one dropped. The newest still frame is kept.
        #expect(cache.picture(token: RadarFrameToken(generation: generation, index: 0), covering: rest) == nil)
        #expect(cache.picture(token: RadarFrameToken(generation: generation, index: 3), covering: rest)?.picture == 103)
    }

    /// Playback-resolution cost of one Level II frame for the expanded Miami view.
    ///
    /// The clock is asserted on Linux only. A debug build on the macOS CI runner spent about 9 s on
    /// this bitmap, so a wall-clock bound there does not pin anything. Release on a 4-core Linux box
    /// is the number in the paint-time note: about 39 ms at the playback size, about 121 ms at the
    /// still-frame size this change used to paint every frame.
    @Test func playbackFramePaintsUnderTheBound() throws {
        let play = try #require(Self.miami(playing: true))
        #expect(play.width * play.height <= RadarPaintBudget.playbackMaxPixels)
        #if os(Linux)
        let sweep = Self.ring()
        var image: RadarImage?
        let playMs = Self.milliseconds { image = Level2Renderer.render(sweep, request: play) }
        let painted = try #require(image)
        #expect(painted.hasEcho)
        #expect(painted.width * painted.height <= RadarPaintBudget.playbackMaxPixels)
        var restMs = -1.0
        var restPixels = 0
        // A debug build can spend several seconds on the still frame. Measure it when playback was
        // quick, which a release build is, and always record what we did measure.
        if playMs < 1_500 {
            let rest = try #require(Self.miami(playing: false))
            restPixels = rest.width * rest.height
            restMs = Self.milliseconds { _ = Level2Renderer.render(sweep, request: rest) }
            #expect(restMs > playMs)
        }
        let note = "cores=\(ProcessInfo.processInfo.activeProcessorCount) playbackPx=\(play.width)x\(play.height) playbackMs=\(playMs) restPx=\(restPixels) restMs=\(restMs)\n"
        print(note)
        if FileManager.default.fileExists(atPath: "/opt/cursor/artifacts") {
            try? note.write(toFile: "/opt/cursor/artifacts/radar-paint-times.txt", atomically: true, encoding: .utf8)
        }
        #expect(playMs < 8_000, "playback paint took \(playMs) ms")
        #endif
    }

    // MARK: Fixtures

    /// Expanded-map rect around the Miami site. `playing` selects the loop's pixel cap.
    private static func miami(playing: Bool) -> RadarRenderRequest? {
        let lat = siteLat
        let lon = siteLon
        let meters = RadarRenderRequest.metersPerMapPoint(latitude: lat)
        let visibleW = 400_000 / meters
        let visibleH = 250_000 / meters
        let cx = Level2Mercator.x(longitude: lon)
        let cy = Level2Mercator.y(latitude: lat)
        let pointMeters = 400_000 / 1092.0
        let ppp = RadarRenderRequest.pixelsPerPoint(dataMeters: 250, pointMeters: pointMeters, backingScale: 2, smooth: true, playing: playing)
        let cap = playing ? RadarPaintBudget.playbackMaxPixels : RadarPaintBudget.restMaxPixels
        return RadarRenderRequest.padded(visibleX: cx - visibleW / 2, visibleY: cy - visibleH / 2,
                                         visibleWidth: visibleW, visibleHeight: visibleH,
                                         viewWidth: 1092, viewHeight: 701, pixelsPerPoint: ppp,
                                         maxPixels: cap, smooth: true)
    }

    /// A ring of echo a few tens of kilometres out, the shape of a rain band around the site.
    private static func ring() -> Level2Sweep {
        sweep { _, gate in (80..<420).contains(gate) ? 35 : nil }
    }

    private static func sweep(_ value: (Int, Int) -> Double?) -> Level2Sweep {
        let azimuths = 720
        let gates = 1832
        var grid = [UInt8](repeating: 0, count: azimuths * gates)
        for bin in 0..<azimuths {
            let row = bin * gates
            for gate in 0..<gates {
                if let dbz = value(bin, gate) {
                    grid[row + gate] = UInt8(max(2, min(255, Int((dbz * 2 + 66).rounded()))))
                }
            }
        }
        return Level2Sweep(site: "KAMX", latitude: siteLat, longitude: siteLon, time: Date(timeIntervalSince1970: 0),
                           azimuthCount: azimuths, gateCount: gates, firstGateMeters: 2125, gateSpacingMeters: 250,
                           scale: 2, offset: 66, gates: grid, filled: [UInt8](repeating: 1, count: azimuths),
                           radialCount: azimuths, complete: true)
    }

    private static func request(azimuth: Double, gate: Double, meters: Double, pixels: Int, smooth: Bool) -> RadarRenderRequest {
        let centre = Level2Geometry.destination(latitude: siteLat, longitude: siteLon, azimuthDegrees: azimuth,
                                                rangeMeters: 2125 + gate * 250)
        let size = meters / RadarRenderRequest.metersPerMapPoint(latitude: centre.latitude)
        let x = Level2Mercator.x(longitude: centre.longitude), y = Level2Mercator.y(latitude: centre.latitude)
        return RadarRenderRequest(mapX: x - size / 2, mapY: y - size / 2, mapWidth: size, mapHeight: size,
                                  width: pixels, height: pixels, smooth: smooth)
    }

    private static func milliseconds(_ body: () -> Void) -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        body()
        let elapsed = start.duration(to: clock.now)
        return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
    }
}
