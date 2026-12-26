import AppKit
import MapKit
import QuartzCore
import SkylineCore

/// The tiles of each frame: which to load for the visible map, which to drop, when a refreshed set of frames takes
/// over, and the progress reported to the playback.
extension RadarLayerView {
    func retryMissingTiles() {
        guard playback?.isVisible == true, RadarImageCache.shared.isOnline else { return }
        var changed = false
        for g in [active, pending].compactMap({ $0 }) {
            for i in g.frames.indices where !g.missing[i].isEmpty {
                let frame = g.frames[i]
                let before = g.missing[i].count
                g.missing[i] = g.missing[i].filter { key in
                    guard let url = frame.url(z: key.z, x: key.x, y: key.y) else { return true }
                    return RadarImageCache.shared.recentlyFailed(url)
                }
                if g.missing[i].count != before { changed = true }
            }
            for i in g.frames.indices where !g.provisional[i].isEmpty {
                let frame = g.frames[i]
                if g.provisional[i].contains(where: { key in
                    frame.url(z: key.z, x: key.x, y: key.y).map { !RadarImageCache.shared.recentlyFailed($0) } ?? false
                }) { changed = true }
            }
        }
        if changed { updateTiles(allowZoomChange: false) }
        if let g = active, let i = shownFrame, g.hasGrid(i) { presentGrid(g, i) }
        loadScansSoon()
    }

    // MARK: Tiles

    func visibleRect(_ v: MKMapRect) -> MapRectValue {
        let frac = bounds.width > 1 ? min(max(Double(horizontalInset / bounds.width), 0), 0.45) : 0
        let dx = v.size.width * frac
        return MapRectValue(x: v.origin.x + dx, y: v.origin.y, width: v.size.width - 2 * dx, height: v.size.height)
    }

    func ringTiles() -> [TileKey] {
        guard let map else { return [] }
        return TileMath.tiles(covering: visibleRect(map.visibleMapRect), z: zoom, margin: 1)
    }

    /// Frames a generation needs, in load order (shown, next 3, rest). A fresh-scan generation loading
    /// while the old one plays holds only the shown frame and the next 3 until it is swapped in.
    func neededFrames(_ g: Generation) -> [Int] { frames(of: g, wholeLoop: hold.fetchesLoop) }

    private func frames(of g: Generation, wholeLoop: Bool) -> [Int] {
        let limit = g === pending && active?.frames.isEmpty == false
        return RadarPolicy.loadOrder(count: g.frames.count, shown: shownIndex(g), holdsLoop: wholeLoop, limitToAhead: limit)
    }

    /// Mid-gesture: MapKit already moves the radar with the map. Edge loading is coalesced to at most
    /// one pass per 150 ms, and nothing is pruned until the gesture settles.
    func gestureMoved() {
        // The overlay is in map points, so it moves with the map. Edge tiles load below; nothing is pruned.
        refreshSweepCoverage(settled: false)
        guard !gestureWorkScheduled else { return }
        gestureWorkScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.gestureWorkScheduled = false
            self.updateTiles(allowZoomChange: false, prune: false)
        }
    }

    func updateTiles(allowZoomChange: Bool, prune doPrune: Bool = true) {
        guard let map, bounds.width > 1, bounds.height > 1 else { return }
        let v = map.visibleMapRect
        guard v.size.width > 0 else { return }
        let visible = visibleRect(v)
        let proposed = RadarPolicy.zoom(visible: visible, viewWidth: Double(max(bounds.width - 2 * horizontalInset, 1)), maxZ: maxZ,
                                        perFrameBudget: Self.tileBudget)
        let before = zoom
        let gridShown: Bool = {
            guard let g = active, let i = shownFrame else { return false }
            return g.hasGrid(i)
        }()
        func commitProposed() {
            if self.zoom == 0 { self.zoom = proposed; return }
            guard allowZoomChange, proposed != self.zoom else { return }
            if gridShown { self.zoom = proposed; return }
            let proposedVisible = TileMath.tiles(covering: visible, z: proposed, margin: 0)
            self.zoom = RadarPolicy.commitZoom(shown: self.zoom, proposed: proposed, have: self.shownTileKeys(),
                                               resolved: self.shownResolved(), visible: proposedVisible)
        }
        commitProposed()
        func stageRings() -> (ring: [TileKey], preload: [TileKey]) {
            self.pendingZoom = proposed == self.zoom ? 0 : proposed
            self.desired = TileMath.tiles(covering: visible, z: self.zoom, margin: 0)
            let ring = TileMath.tiles(covering: visible, z: self.zoom, margin: 1)
            let preload = self.pendingZoom == 0 ? [] : TileMath.tiles(covering: visible, z: self.pendingZoom, margin: 1)
            self.keep = Set(ring)
            self.proposedKeep = Set(preload)
            return (ring, preload)
        }
        let staged = stageRings()
        for g in [active, pending].compactMap({ $0 }) {
            // The drawn ring, plus the next zoom's ring so a settled pan can switch without a hole.
            request(staged.ring + staged.preload, in: g, frames: neededFrames(g))
        }
        // Cache hits land during request. Commit once those tiles are actually held, then prune.
        commitProposed()
        _ = stageRings()
        var shownChanged = zoom != before
        if doPrune {
            for g in [active, pending].compactMap({ $0 }) {
                let kept = Set(frames(of: g, wholeLoop: hold.keepsPictures))
                for i in g.frames.indices where prune(g, i, needed: kept.contains(i)) && g === active && i == shownFrame {
                    shownChanged = true
                }
            }
        }
        if shownChanged { refreshShown() }
        refreshSweepCoverage(settled: allowZoomChange)
        promotePendingIfReady()
        if shownFrame != active.map(shownIndex) { showTarget(animated: false) }
        scheduleProgressReport()
    }

    func request(_ keys: [TileKey], in g: Generation?, frames: [Int]) {
        guard let g else { return }
        for i in frames where g.frames.indices.contains(i) {
            if g.hasGrid(i) { continue }
            let frame = g.frames[i]
            for key in keys where (g.tiles[i][key] == nil || g.provisional[i].contains(key))
                && !g.missing[i].contains(key) && !g.requested[i].contains(key) {
                guard let url = frame.url(z: key.z, x: key.x, y: key.y) else { continue }
                // Only IEM reflectivity tiles are painted per basemap. RainViewer and HRRR tiles look
                // the same on both, so a style change must neither cancel nor ignore their downloads.
                let perStyle = frame.urlTemplate.contains("ridge::")
                let style = perStyle ? mapStyle : .dark
                // A provisional (unmasked) tile stays on screen until its back-off is over.
                if g.tiles[i][key] != nil, RadarImageCache.shared.recentlyFailed(url), !reloadingForMapStyle { continue }
                if let image = RadarImageCache.shared.image(for: url, style: style) {
                    addTile(image, key: key, frame: i, in: g)
                } else if RadarImageCache.shared.recentlyFailed(url), !reloadingForMapStyle {
                    if let unmasked = RadarImageCache.shared.provisionalImage(for: url, style: style) {
                        addTile(unmasked, key: key, frame: i, in: g, provisional: true)
                    } else { g.missing[i].insert(key) }
                } else {
                    g.requested[i].insert(key)
                    RadarImageCache.shared.load(url, style: style, wanted: { [weak self, weak g] in
                        guard let self, !perStyle || self.mapStyle == style, let g, self.active === g || self.pending === g else { return false }
                        let zoomOK = key.z == self.zoom || key.z == self.pendingZoom
                        return zoomOK && !g.hasGrid(i) && self.neededFrames(g).contains(i)
                    }, cancelled: { [weak g] in
                        g?.requested[i].remove(key)
                    }) { [weak self, weak g] image in
                        guard let self, let g else { return }
                        guard !perStyle || self.mapStyle == style else { return }
                        g.requested[i].remove(key)
                        if let image {
                            self.addTile(image, key: key, frame: i, in: g, provisional: RadarImageCache.shared.isProvisional(url))
                        } else if g.tiles[i][key] == nil { g.missing[i].insert(key) }
                        if key.z == self.pendingZoom { self.updateTiles(allowZoomChange: true) }
                        self.promotePendingIfReady()
                        // The playback's frame may have become complete: show it now.
                        if g === self.active, i == self.shownIndex(g), self.shownFrame != i { self.showTarget(animated: false) }
                        self.scheduleProgressReport()
                    }
                }
            }
        }
    }

    private func addTile(_ image: RadarTile, key: TileKey, frame i: Int, in g: Generation, provisional: Bool = false) {
        if g.hasGrid(i) { return }
        let replacing = g.tiles[i][key] != nil
        let acceptedZoom = key.z == zoom || key.z == pendingZoom
        guard (!replacing || g.provisional[i].contains(key)) && acceptedZoom else { return }
        if provisional { g.provisional[i].insert(key) } else { g.provisional[i].remove(key) }
        g.tiles[i][key] = image
        if !replacing { Self.liveTiles += 1 }
        Self.addedTiles += 1
        if g === active, i == shownFrame { refreshShown(key) }
    }

    /// Drops tiles outside the drawn ring and the preloaded next-zoom ring, and frames no longer
    /// needed. Only runs once a gesture settles. Returns whether anything went.
    @discardableResult
    private func prune(_ g: Generation, _ i: Int, needed: Bool) -> Bool {
        // Never empty the frame on screen (or fading in): it stays until its replacement shows.
        let onScreen = g === active && i == shownFrame
        let held = keep.union(proposedKeep)
        var removed = 0
        for key in Array(g.tiles[i].keys) {
            // Keep the drawn ring and the preloaded next-zoom ring. Drop anything else once settled.
            let stale = (!needed && !onScreen) || !held.contains(key)
            if stale { g.tiles[i][key] = nil; g.provisional[i].remove(key); removed += 1 }
        }
        Self.liveTiles -= removed
        g.missing[i] = g.missing[i].filter { $0.z == zoom }
        return removed > 0
    }

    /// Whether a refreshed set can take over the screen: its frame has loaded, and it is a picture. A dry one
    /// counts, so the old rain goes when the rain does.
    private func canTakeOver(_ p: Generation) -> Bool {
        let i = shownIndex(p)
        guard p.frames.indices.contains(i), p.isComplete(i, desired: desired) else { return false }
        let frame = p.frames[i]
        let knownEmpty = !desired.isEmpty && desired.allSatisfy { key in
            frame.url(z: key.z, x: key.x, y: key.y).map { RadarImageCache.shared.isKnownEmpty($0) } ?? false
        }
        return RadarPolicy.hasDrawable(tiles: p.tiles[i].count, grid: p.hasGrid(i), knownEmpty: knownEmpty)
    }

    func promotePendingIfReady() {
        guard let p = pending, canTakeOver(p) else { return }
        // Swap: the old set is released here, then the new one fills the rest of its loop.
        // A1b: a new scan or newest-frame upgrade bypasses `RadarPlayback.crossfade`. While the
        // loop is playing the swap is a hard cut; when it is not, one fade then the hand-back.
        let wasShowing = shownFrame != nil && !states[0].drawable().isEmpty
        // The new generation was rendered at the level the slider settled on.
        shownSmoothing = targetSmoothing
        active = p
        pending = nil
        dropAhead()
        shownFrame = nil
        showTarget(animated: wasShowing && playback?.isPlaying != true)
        updateTilesSoon()
        loadScansSoon()
    }

    func updateTilesSoon() {
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.updateScheduled = false
            self?.updateTiles(allowZoomChange: false)
        }
    }

    func scheduleProgressReport() {
        guard reportsProgress, !progressScheduled else { return }
        progressScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.progressScheduled = false
            self?.reportProgress()
        }
    }

    func reportProgress() {
        guard reportsProgress, let playback, let value = currentProgress() else { return }
        playback.reportProgress(value)
    }

    /// Same times and forecast flags: a smoothing change or the newest-scan upgrade. Keep reporting the
    /// playing set so `progress` doesn't drop and the clock doesn't pause (R3-3). A new scan has different
    /// times and still waits on the pending set.
    private func progressGeneration() -> Generation? {
        if let pending, let active, !active.frames.isEmpty,
           pending.frames.count == active.frames.count,
           zip(pending.frames, active.frames).allSatisfy({ $0.time == $1.time && $0.isForecast == $1.isForecast }) {
            return active
        }
        return pending ?? active
    }

    /// Nil when this map has no tile list yet, so it does not overwrite a loop another map already loaded.
    /// A frame with a decoded sweep counts as finished: its tiles were cleared on purpose.
    private func currentProgress() -> Double? {
        guard let g = progressGeneration(), !g.frames.isEmpty, !desired.isEmpty else { return nil }
        let needed = neededFrames(g)
        guard !needed.isEmpty else { return nil }
        var resolved = 0
        for i in needed {
            if g.hasGrid(i) {
                resolved += desired.count
            } else {
                resolved += desired.reduce(0) { $0 + ((g.tiles[i][$1] != nil || g.missing[i].contains($1)) ? 1 : 0) }
            }
        }
        return RadarPolicy.reportedProgress(Double(resolved) / Double(needed.count * desired.count),
                                            oldPictureUp: g === pending && !canTakeOver(g))
    }

    // MARK: Measurement (pan test, memory log)

    /// On-screen tiles of the frame being shown that are neither loaded nor known-missing.
    func visibleHolesInShownFrame() -> Int {
        guard let g = active, let f = shownFrame else { return desired.count }
        return desired.filter { g.tiles[f][$0] == nil && !g.missing[f].contains($0) }.count
    }

    /// Ring tiles not yet loaded, over every needed frame (edge readiness for a pan).
    func missingRingTiles() -> Int {
        guard let g = active else { return 0 }
        return neededFrames(g).reduce(0) { n, i in n + keep.filter { g.tiles[i][$0] == nil && !g.missing[i].contains($0) }.count }
    }

    var currentZoom: Int { zoom }
    var heldTileCount: Int { [active, pending].compactMap { $0 }.reduce(0) { $0 + $1.tiles.reduce(0) { $0 + $1.count } } }
}
