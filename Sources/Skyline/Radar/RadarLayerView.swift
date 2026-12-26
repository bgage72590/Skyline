import AppKit
import MapKit
import QuartzCore
import SkylineCore

/// Radar tile manager: loads and holds each frame's decoded (losslessly packed) tiles and hands frames
/// to the overlay's renderer. Invisible and click-through; it only borrows the container's size.
final class RadarLayerView: NSView {
    nonisolated(unsafe) static var liveTiles = 0
    /// Tiles added since launch (measurement log: a steady loop should stop adding).
    nonisolated(unsafe) static var addedTiles = 0
    weak var map: MKMapView? {
        didSet { attachOverlays() }
    }

    /// Per-frame zoom budget. Playing never lowers the zoom (quality first).
    static let tileBudget = max(40, UserDefaults.standard.object(forKey: "SkylineTileBudget") as? Int ?? 160)

    let overlay = RadarOverlay()
    let states = [RadarDrawState()]
    var renderers: [RadarOverlayRenderer?] = [nil]
    /// Frame index (in `active`) on screen; may lag `index` while the target frame is still loading.
    var shownFrame: Int?
    /// Frame the playback is waiting on, and when that wait started. Nil once that frame is shown.
    var waitTarget: (token: AnyHashable, since: CFTimeInterval)?
    var fade = RadarCrossfade(shown: 0)

    /// One prefetched set of frames. A fresh-scan set loads as `pending` (shown frame + next 3 only,
    /// while the old set keeps playing) and is swapped in once its shown frame is complete; the old set
    /// is released at the swap.
    final class Generation {
        let frames: [RadarFrame]
        var tiles: [[TileKey: RadarTile]]
        var requested: [Set<TileKey>]
        var missing: [Set<TileKey>]
        /// Shown unmasked while their QC mask was unavailable (CR #6.3); re-requested after back-off.
        var provisional: [Set<TileKey>]
        let level2ID = UUID()
        /// Level II sweeps or MRMS fields, by frame.
        var scans = RadarLoopScans()
        var listing: Task<Void, Never>?
        var loads: [Int: Task<Void, Never>] = [:]

        deinit {
            listing?.cancel()
            loads.values.forEach { $0.cancel() }
            RadarLayerView.liveTiles -= tiles.reduce(0) { $0 + $1.count }
        }

        init(frames: [RadarFrame]) {
            self.frames = frames
            tiles = Array(repeating: [:], count: frames.count)
            requested = Array(repeating: [], count: frames.count)
            missing = Array(repeating: [], count: frames.count)
            provisional = Array(repeating: [], count: frames.count)
        }

        /// A Level II sweep or an MRMS field replaces that frame's tiles. The two are never drawn together.
        func hasGrid(_ i: Int) -> Bool { scans[i] != nil }

        func isComplete(_ i: Int, desired: [TileKey]) -> Bool {
            guard tiles.indices.contains(i) else { return true }
            if hasGrid(i) { return true }
            return RadarPolicy.isShowable(have: Set(tiles[i].keys), resolved: missing[i], desired: desired)
        }
    }

    var active: Generation?
    var pending: Generation?
    var maxZ = 7
    var zoom = 0
    /// Zoom whose edge ring is loading but not drawn yet. 0 when the drawn zoom is the one the camera wants.
    var pendingZoom = 0
    var desired: [TileKey] = [] { didSet { desiredSet = Set(desired) } }
    var desiredSet: Set<TileKey> = []
    var keep: Set<TileKey> = []
    /// Edge ring of the zoom that is loading but not drawn yet.
    var proposedKeep: Set<TileKey> = []
    var index = 0
    var opacity: Float = Float(RadarOpacity.defaultValue)
    /// Basemap the tiles and sweeps on screen were painted for.
    var mapStyle = RadarMapStyle.dark
    /// One pass of `request` ignores the failure cache so a style change can repaint tiles that are
    /// still inside a network back-off.
    var reloadingForMapStyle = false
    /// Level the slider has settled on. `shownSmoothing` is the level of the frame on screen; it lags
    /// while a new local or RainViewer generation is loading so raw pixels aren't blurred in the meantime.
    var targetSmoothing = RadarSmoothing.defaultValue
    var shownSmoothing = RadarSmoothing.defaultValue
    private var retryObserver: NSObjectProtocol?

    weak var playback: RadarPlayback?
    /// The forecast pin. Only for the shadow record of what a scan shows over it (`ShadowRainLogger`): nothing
    /// that is drawn depends on it.
    var pin: Coordinate?
    var follows = true
    var reportsProgress = false
    var progressScheduled = false
    var gestureWorkScheduled = false

    // State of the code in the extensions (a stored property can't live in one).
    // RadarLayerView+Scans.swift: the loop's scans and their painted pictures.
    var scansScheduled = false
    /// The frame the loop last rested on. When its scans don't all fit (`RadarLoopScans.byteBudget`), the ones
    /// nearest this frame are the ones kept. Nil until the scans are first looked at.
    var scanAnchor: Int?
    /// Painted frames for this view. A second pass over the loop reuses them.
    let frameCache = RadarFrameCache<RadarGridPicture>(byteBudget: RadarPaintBudget.restFrameBytes)
    /// Bumped per frame so a replaced paint does not run, and cleared when the generation is dropped.
    let paintEpoch = RadarPaintEpoch()
    /// Requests whose paint has been queued or is running.
    var inFlight: [RadarFrameToken: RadarRenderRequest] = [:]
    /// Times each snow and hail mask has arrived, so a paint can tell one landed while it ran.
    var precipArrivals: [Date: Int] = [:]
    /// Frames already painted again for a mask that landed mid-paint; once each per set of scans.
    var precipRepaints: Set<RadarFrameToken> = []
    // RadarLayerView+Frames.swift: tile frames expanded off the main thread.
    var ringWork: DispatchWorkItem?
    var ahead: [AnyHashable: [TileKey: CGImage]] = [:]
    var aheadOrder: [AnyHashable] = []
    var aheadInFlight: [AnyHashable: [() -> Void]] = [:]
    // RadarLayerView+Tiles.swift
    var horizontalInset: CGFloat = 0
    var updateScheduled = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        retryObserver = NotificationCenter.default.addObserver(forName: RadarImageCache.retryNotification, object: nil,
                                                               queue: .main) { [weak self] note in
            let slot = note.userInfo?[RadarImageCache.precipSlotKey] as? Date
            MainActor.assumeIsolated {
                if let slot { self?.precipMaskArrived(slot) }
                self?.retryMissingTiles()
            }
        }
    }

    deinit {
        if let retryObserver { NotificationCenter.default.removeObserver(retryObserver) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func attachOverlays() {
        guard let map else { return }
        // Above roadways, below city labels and road shields. Roads stay under the rain.
        if !map.overlays.contains(where: { $0 === overlay }) { map.addOverlay(overlay, level: .aboveRoads) }
    }

    func isRadarOverlay(_ overlay: any MKOverlay) -> Bool { overlay === self.overlay }

    /// The map delegate asks for the overlay's renderer.
    func makeRenderer(for overlay: any MKOverlay) -> RadarOverlayRenderer {
        let r = RadarOverlayRenderer(overlay: self.overlay, state: states[0])
        r.alpha = CGFloat(opacity)
        renderers[0] = r
        return r
    }

    /// What this map fetches and keeps of the loop. A map that doesn't follow the playback shows one frame.
    var hold: RadarLoopHold { (follows ? playback?.hold : nil) ?? RadarLoopHold() }

    /// Playback started/stopped needing the whole loop. The tile zoom is kept; only the bitmap size
    /// changes while the loop is moving. Once the loop is let go (`RadarLoopHold`), only the frame on
    /// screen stays: its scan, its tiles and its picture.
    func loopHoldChanged() {
        if !hold.keepsPictures {
            let shown = active.flatMap { g in shownFrame.map { paintToken(g, $0) } }
            frameCache.trim(keeping: shown)
            ahead = [:]
            aheadOrder = []
        }
        frameCache.byteBudget = hold.keepsPictures ? RadarPaintBudget.extraBytes : RadarPaintBudget.restFrameBytes
        loadScansSoon()
        updateTiles(allowZoomChange: false)
        // Now, not on the next turn: paused, the progress was that of one frame, and the clock is about to ask.
        reportProgress()
    }

    // MARK: Playback connection

    func connect(playback p: RadarPlayback, follows f: Bool, reportsProgress r: Bool) {
        let isNew = playback !== p || f != follows
        if playback !== p {
            playback?.removeSink(self)
            playback = p
        }
        reportsProgress = r
        follows = f
        if follows { p.addSink(self) } else { p.removeSink(self) }
        let wanted = follows ? p.index : lastIndex
        if wanted != index {
            index = wanted
            showTarget(animated: false)
        }
        if r { scheduleProgressReport() }
        // The big map opened or closed: this map takes the loop over, or lets go of it.
        if isNew { DispatchQueue.main.async { [weak self] in self?.loopHoldChanged() } }
    }

    func disconnect() {
        playback?.removeSink(self)
        playback = nil
        cancelFade()
    }

    /// Teardown (the container is going away): drop every held frame, prepared image and copy now.
    func releaseAll() {
        disconnect()
        dropAhead()
        aheadInFlight = [:]
        active = nil
        pending = nil
        shownFrame = nil
        states.forEach { $0.clear() }
        renderers = [nil]
        map = nil
    }

    private var lastIndex: Int { max(0, ((pending ?? active)?.frames.count ?? 1) - 1) }

    /// Called by RadarPlayback when its frame index changes (timer or scrubber) — never during layout.
    func playbackIndexChanged(_ newIndex: Int, animated: Bool) {
        guard follows, newIndex != index else { return }
        index = newIndex
        if !hold.fetchesLoop { scanAnchor = newIndex }
        if let g = active, !g.hasGrid(shownIndex(g)) {
            request(ringTiles(), in: g, frames: [shownIndex(g)])
            loadScansSoon()
        }
        showTarget(animated: animated)
    }

    /// Repaint when the basemap changes. Level II / MRMS pictures carry the style on the render
    /// request; IEM tiles are dropped and fetched again in the new ramp.
    func setMapStyle(_ style: RadarMapStyle) {
        guard style != mapStyle else { return }
        mapStyle = style
        // A paint for the other basemap is not wanted. Pictures already painted stay in the cache: a
        // request only matches a picture painted for its own style, so switching back is instant.
        paintEpoch.invalidateAll()
        inFlight.removeAll()
        var dropped = false
        for g in [active, pending].compactMap({ $0 }) where dropRidgeTiles(in: g) {
            dropped = true
        }
        if let g = active, let i = shownFrame, g.hasGrid(i) {
            presentGrid(g, i)
        }
        if dropped {
            reloadingForMapStyle = true
            updateTiles(allowZoomChange: false, prune: false)
            reloadingForMapStyle = false
        }
        renderers[0]?.setNeedsDisplay()
    }

    /// Clears IEM tiles (the ones painted with `RadarPalette`). RainViewer and HRRR keep their own colours.
    private func dropRidgeTiles(in g: Generation) -> Bool {
        var dropped = false
        for i in g.tiles.indices {
            guard g.frames[i].urlTemplate.contains("ridge::") else { continue }
            let count = g.tiles[i].count
            guard count > 0 || !g.missing[i].isEmpty || !g.requested[i].isEmpty || !g.provisional[i].isEmpty else { continue }
            Self.liveTiles -= count
            g.tiles[i] = [:]
            g.requested[i] = []
            g.missing[i] = []
            g.provisional[i] = []
            dropped = true
        }
        return dropped
    }

    /// Applied smoothing from playback. URL changes wait for the pending generation (the old frame stays).
    /// A level that doesn't change URLs (composite, HRRR, MRMS, RainViewer between 0 and 0.5) redraws now.
    func setSmoothing(_ q: Double) {
        let quantized = RadarSmoothing.quantize(q)
        guard quantized != targetSmoothing else { return }
        targetSmoothing = quantized
        guard let frames = active?.frames, !frames.isEmpty,
              RadarSmoothing.applying(frames, q: quantized).map(\.id) != frames.map(\.id) else {
            shownSmoothing = quantized
            applyShownFilter()
            return
        }
    }

    func filterIsRaw(_ frame: RadarFrame) -> Bool {
        RadarSmoothing.displayFilter(q: shownSmoothing, frame: frame, layer: playback?.layer ?? .reflectivity) == .raw
    }

    /// Redraw the frame on screen with this frame's filter.
    private func applyShownFilter() {
        if let g = active, let i = shownFrame, g.frames.indices.contains(i) {
            states[0].setPrefersNearest(filterIsRaw(g.frames[i]))
            if g.hasGrid(i) { presentGrid(g, i) }
        }
        renderers[0]?.setNeedsDisplay()
    }

    func setOpacity(_ value: Float) {
        guard value != opacity else { return }
        opacity = value
        applyAlphas()
    }

    // MARK: Frames

    func setFrames(_ frames: [RadarFrame], maxZ: Int) {
        let ids = frames.map(\.id)
        if ids == (pending ?? active)?.frames.map(\.id), maxZ == self.maxZ { return }
        self.maxZ = maxZ
        let generation = Generation(frames: frames)
        if active == nil || frames.isEmpty || active?.frames.isEmpty == true {
            pending = nil
            dropAhead()
            active = generation
            shownFrame = nil
        } else {
            pending = generation
        }
        index = follows ? min(playback?.index ?? lastIndex, max(0, frames.count - 1)) : lastIndex
        zoom = 0
        updateTiles(allowZoomChange: true)
        showTarget(animated: false)
        findScans(generation)
    }
}
