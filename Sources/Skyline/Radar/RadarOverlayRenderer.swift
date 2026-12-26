import AppKit
import MapKit
import QuartzCore
import SkylineCore

/// The radar as one world-sized MapKit overlay (build 35) whose renderer paints the shown frame's
/// decoded tiles, so MapKit draws the radar in the same render pass as the base map (no lag or edge pop
/// while panning). The overlay is `.aboveRoads`: rain covers roadways, and Apple's city labels and road
/// shields draw above it. Frame changes are hard cuts in that renderer. Nothing is added above the map.
final class RadarOverlay: NSObject, MKOverlay {
    // Centre of the world rect (review L6); not an annotation and never geocoded.
    let coordinate = MKMapPoint(x: MKMapRect.world.midX, y: MKMapRect.world.midY).coordinate
    let boundingMapRect = MKMapRect.world
    func canReplaceMapContent() -> Bool { false }
}

/// What a renderer draws, swapped atomically from the main thread and read on MapKit's draw threads.
/// Tiles are stored already in draw order (sorted once per change, not per draw call; review M4/L5).
final class RadarDrawState: @unchecked Sendable {
    private let lock = NSLock()
    private var tiles: [(TileKey, CGImage)] = []
    /// True only while a frame is being cleared. The overlay draws nothing in that moment.
    private var hidden = false
    /// Expanded (drawable RGBA) images of the frame on screen; only this frame (plus up to two
    /// expanded ahead off the main thread) is expanded, every other held frame stays packed.
    private var expanded: [TileKey: CGImage] = [:]
    private var frameToken: AnyHashable?
    /// Per committed frame: nearest-neighbour magnification while that tile is enlarged. Under the lock
    /// because `draw` runs on MapKit's threads. Minification stays linear regardless.
    private var rawMagnification = false
    /// Level II sweep or MRMS field for the frame on screen, already painted for the visible map rect.
    /// One image, not a tile pyramid, so a pan cannot mix zooms. Nil while the IEM fallback is showing.
    private var sweepImage: CGImage?
    private var sweepRect: MKMapRect?
    /// The rect and bitmap size `sweepImage` was painted for, to tell when a zoom needs a new one.
    private var sweepRequest: RadarRenderRequest?

    /// Main thread. `token` identifies the frame (generation + index); expansions are reused within it.
    /// `prebuilt`: images already expanded in the background for this frame.
    /// `expandMissing: false` leaves tiles without a prebuilt image out (returned) for the caller to
    /// expand in the background: the off-screen ring around a frame prepared ahead (build 48, M2).
    /// `nearest` is stored with the tiles so a draw can't see one without the other.
    @discardableResult
    func set(_ new: [TileKey: RadarTile], zoom: Int, token: AnyHashable, prebuilt: [TileKey: CGImage]? = nil,
             expandMissing: Bool = true, nearest: Bool? = nil) -> [TileKey: RadarTile] {
        lock.lock()
        let keepSweep = RadarPolicy.keepsScan(tiles: new.count, scanShown: sweepImage != nil, sameFrame: token == frameToken)
        lock.unlock()
        // A late pass over this frame's tiles, which were dropped when its sweep arrived.
        if keepSweep { return [:] }
        if token != frameToken { expanded = prebuilt ?? [:]; frameToken = token }
        else if let prebuilt { expanded.merge(prebuilt) { old, _ in old } }
        expanded = expanded.filter { new[$0.key] != nil }
        var missing: [TileKey: RadarTile] = [:]
        for (key, tile) in new where expanded[key] == nil {
            if expandMissing { expanded[key] = tile.image() } else { missing[key] = tile }
        }
        let ordered = RadarPolicy.drawOrder(Array(expanded.keys), currentZoom: zoom).map { ($0, expanded[$0]!) }
        lock.lock()
        tiles = ordered
        sweepImage = nil
        sweepRect = nil
        sweepRequest = nil
        if let nearest { rawMagnification = nearest }
        lock.unlock()
        return missing
    }
    /// Replaces the tile frame. The image is in map points, so it stays locked while the map moves.
    func setSweep(_ image: CGImage, rect: MKMapRect, request: RadarRenderRequest, token: AnyHashable) {
        expanded = [:]
        frameToken = token
        lock.lock()
        tiles = []
        sweepImage = image
        sweepRect = rect
        sweepRequest = request
        hidden = false
        lock.unlock()
    }
    var token: AnyHashable? { frameToken }
    func clear() {
        expanded = [:]
        frameToken = nil
        lock.lock()
        tiles = []
        sweepImage = nil
        sweepRect = nil
        sweepRequest = nil
        rawMagnification = false
        lock.unlock()
    }
    /// What the renderer draws: the frame on screen, or nothing while hidden behind the crossfade copies.
    func snapshot() -> (tiles: [(TileKey, CGImage)], nearest: Bool, sweep: CGImage?, sweepRect: MKMapRect) {
        lock.lock(); defer { lock.unlock() }
        if hidden { return ([], rawMagnification, nil, .null) }
        return (tiles, rawMagnification, sweepImage, sweepRect ?? .null)
    }
    var isSweep: Bool { lock.lock(); defer { lock.unlock() }; return sweepImage != nil }
    func sweepContains(_ rect: MKMapRect) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let sweepRect else { return false }
        return sweepRect.contains(rect)
    }
    /// True when the picture on screen already covers `request` at about its resolution.
    func sweepCovers(_ request: RadarRenderRequest) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return sweepRequest?.covers(request) == true
    }
    var prefersNearest: Bool { lock.lock(); defer { lock.unlock() }; return rawMagnification }
    func setPrefersNearest(_ value: Bool) { lock.lock(); rawMagnification = value; lock.unlock() }
    /// The frame's tiles even while hidden (for the copies).
    func drawable() -> [(TileKey, CGImage)] { lock.lock(); defer { lock.unlock() }; return tiles }
    var isHidden: Bool { lock.lock(); defer { lock.unlock() }; return hidden }
    func setHidden(_ h: Bool) { lock.lock(); hidden = h; lock.unlock() }
}

final class RadarOverlayRenderer: MKOverlayRenderer {
    let state: RadarDrawState

    init(overlay: RadarOverlay, state: RadarDrawState) {
        self.state = state
        super.init(overlay: overlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let snap = state.snapshot()
        if let image = snap.sweep, snap.sweepRect.intersects(mapRect) {
            let cg = rect(for: snap.sweepRect)
            // Painted at about the screen's resolution. Linear filtering keeps it smooth while a pinch
            // magnifies it, until the settled zoom paints it again.
            context.interpolationQuality = .medium
            context.saveGState()
            context.translateBy(x: cg.minX, y: cg.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: cg.size))
            context.restoreGState()
            return
        }
        guard !snap.tiles.isEmpty else { return }
        for (key, image) in snap.tiles {
            let r = TileMath.rect(key)
            let tileRect = MKMapRect(x: r.x, y: r.y, width: r.width, height: r.height)
            guard tileRect.intersects(mapRect) else { continue }
            let cg = rect(for: tileRect)
            // One context quality covers both directions. `.none` only when this tile is magnified, so
            // zooming out (and a higher-zoom placeholder drawn small) stays smooth and doesn't shimmer.
            let transform = context.ctm
            let scale = hypot(transform.a, transform.c)
            let magnified = abs(cg.width * scale) > CGFloat(image.width) + 0.5
            context.interpolationQuality = (snap.nearest && magnified) ? .none : .medium
            context.saveGState()
            // MapKit's context is y-down; CGImage draws y-up.
            context.translateBy(x: cg.minX, y: cg.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: cg.size))
            context.restoreGState()
        }
    }
}
