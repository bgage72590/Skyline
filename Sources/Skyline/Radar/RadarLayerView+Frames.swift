import AppKit
import MapKit
import QuartzCore
import SkylineCore

/// Showing a frame of tiles: every change is a hard cut in the overlay, with the tiles expanded off the main thread.
extension RadarLayerView {
    func shownIndex(_ g: Generation) -> Int { min(max(index, 0), max(g.frames.count - 1, 0)) }

    func shownTileKeys() -> Set<TileKey> {
        guard let g = active, let i = shownFrame, g.tiles.indices.contains(i) else { return [] }
        return Set(g.tiles[i].keys)
    }

    func shownResolved() -> Set<TileKey> {
        guard let g = active, let i = shownFrame, g.missing.indices.contains(i) else { return [] }
        return g.missing[i]
    }

    // MARK: Showing frames
    // Every frame change is a hard cut in the overlay, paused or playing, so place names stay above
    // the rain and the image stays locked to the map.

    /// Shows the playback's frame once every on-screen tile of it is resolved (or after
    /// `RadarPolicy.incompleteTimeout`); until then the previous frame stays on screen. Frames come
    /// expanded from a background queue. `animated` is ignored: every change is a hard cut.
    func showTarget(animated: Bool) {
        guard let g = active, !g.frames.isEmpty else {
            cancelFade()
            states[0].clear()
            renderers[0]?.setNeedsDisplay()
            shownFrame = nil
            return
        }
        let target = shownIndex(g)
        if target == shownFrame {
            if g.hasGrid(target), !states[0].isSweep { presentGrid(g, target) }
            waitTarget = nil
            return
        }
        if g.hasGrid(target) {
            presentGrid(g, target)
            waitTarget = nil
            return
        }
        let token0 = Self.token(g, target)
        if waitTarget?.token != token0 { waitTarget = (token0, CACurrentMediaTime()) }
        guard RadarPolicy.shouldShow(complete: g.isComplete(target, desired: desired), nothingShown: shownFrame == nil,
                                     waited: CACurrentMediaTime() - waitTarget!.since) else {
            // Review L2: a tile stuck neither loaded nor missing must not freeze the display while the
            // index moves on. Show the frame anyway after a short wait (its missing tiles fill in).
            let retryAfter = RadarPolicy.incompleteTimeout + 0.05
            DispatchQueue.main.asyncAfter(deadline: .now() + retryAfter) { [weak self] in
                self?.showTargetIfStillWaiting(token0)
            }
            return
        }
        waitTarget = nil
        let token = Self.token(g, target)
        let onScreen = !states[0].drawable().isEmpty
        // Review M1 (build 47): frames are expanded off the main thread. On a miss the current frame
        // stays on screen and the switch happens once the background expansion lands.
        guard let images = takeExpanded(token) ?? (onScreen ? nil : expandNow(g.tiles[target].filter { desiredSet.contains($0.key) })) else {
            expand(g, target) { [weak self] in
                guard let self, let g2 = self.active, g2 === g, self.shownIndex(g2) == target, self.shownFrame != target else { return }
                self.showTarget(animated: animated)
            }
            return
        }
        // Hard cut inside the overlay. A layer above the map would cover place names and drift on a pan.
        _ = animated
        fade.show(target, at: CACurrentMediaTime(), animated: false)
        shownFrame = target
        commit(g, target, token: token, images: images)
        fade.finish()
        expandAhead()
    }

    /// Shows the waited frame again only while `token` is still the one being waited on.
    private func showTargetIfStillWaiting(_ token: AnyHashable) {
        guard waitTarget?.token == token else { return }
        showTarget(animated: true)
    }

    /// Hands a frame to the overlay renderer. One zoom, in map space, so a pan cannot shift it.
    private func commit(_ g: Generation, _ i: Int, token: AnyHashable, images: [TileKey: CGImage]) {
        states[0].setHidden(false)
        let nearest = g.frames.indices.contains(i) && filterIsRaw(g.frames[i])
        let ring = states[0].set(g.tiles[i], zoom: zoom, token: token, prebuilt: images, expandMissing: false, nearest: nearest)
        if !states[0].isSweep {
            if g.frames.indices.contains(i), let site = Level2FrameLoader.siteID(g.frames[i].urlTemplate) {
                let label = NexradStation.station(id: site)?.icao ?? site
                SkylineLog.radarLevel2("radar level2 site=\(label) index=\(i) source=iem draw=tiles")
            }
            publish(playback?.provider == .rainViewer ? .rainViewer : .iem)
        }
        renderers[0]?.setNeedsDisplay()
        expandInBackground(ring, g, i, token: token)
    }

    /// Tiles of the shown frame without an image yet: expanded (PNG decode) on the expand queue, then
    /// drawn, so the main thread never decodes a batch (review M2, build 56).
    private func expandInBackground(_ ring: [TileKey: RadarTile], _ g: Generation, _ i: Int, token: AnyHashable) {
        guard !ring.isEmpty else { return }
        ringWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak g] in
            var images: [TileKey: CGImage] = [:]
            autoreleasepool { for (key, tile) in ring { images[key] = tile.image() } }
            DispatchQueue.main.async {
                guard let self, let g, self.states[0].token == token, g.tiles.indices.contains(i) else { return }
                self.states[0].set(g.tiles[i], zoom: self.zoom, token: token, prebuilt: images, expandMissing: false)
                for key in images.keys {
                    let r = TileMath.rect(key)
                    self.renderers[0]?.setNeedsDisplay(MKMapRect(x: r.x, y: r.y, width: r.width, height: r.height))
                }
            }
        }
        ringWork = work
        Self.expandQueue.async(execute: work)
    }

    /// A resize or a backing-scale change asks MapKit to redraw, and paints a sweep or field again
    /// at the new size.
    func sizeDidChange() {
        renderers[0]?.setNeedsDisplay()
        paintEpoch.invalidateAll()
        inFlight.removeAll()
        guard let g = active, let i = shownFrame, g.hasGrid(i) else { return }
        presentGrid(g, i)
    }

    func publish(_ source: RadarPictureSource) {
        guard follows else { return }
        playback?.notePicture(source)
    }

    /// Drops a frame-change in progress. The overlay is already the only thing drawing the radar.
    func cancelFade() {
        fade.finish()
        if states[0].isHidden {
            states[0].setHidden(false)
            renderers[0]?.setNeedsDisplay()
        }
    }

    // MARK: Expanding frames off the main thread (review M1/M3)

    private static let expandQueue = DispatchQueue(label: "skyline.radar.expand", qos: .userInitiated)

    private func takeExpanded(_ token: AnyHashable) -> [TileKey: CGImage]? {
        guard let images = ahead.removeValue(forKey: token) else { return nil }
        aheadOrder.removeAll { $0 == token }
        return images
    }

    /// First frame only (nothing on screen to hold): the visible tiles are expanded at once; the pan
    /// ring follows from the background via `commit` (review M2, build 56).
    private func expandNow(_ tiles: [TileKey: RadarTile]) -> [TileKey: CGImage] {
        tiles.compactMapValues { $0.image() }
    }

    /// Expands the next two frames in the background, so a switch only swaps images.
    private func expandAhead() {
        guard let g = active, g.frames.count > 1, let shown = shownFrame else { return }
        for step in 1...min(aheadLimit, g.frames.count - 1) {
            let i = (shown + step) % g.frames.count
            if g.isComplete(i, desired: desired) { expand(g, i, then: nil) }
        }
    }

    private func expand(_ g: Generation, _ i: Int, then done: (() -> Void)?) {
        let token = Self.token(g, i)
        if ahead[token] != nil { done.map { DispatchQueue.main.async(execute: $0) }; return }
        if aheadInFlight[token] != nil { if let done { aheadInFlight[token]!.append(done) }; return }
        aheadInFlight[token] = done.map { [$0] } ?? []
        // The whole frame with its pan ring (review M2: no blank edges after a switch).
        let tiles = g.tiles[i]
        Self.expandQueue.async { [weak self] in
            var images: [TileKey: CGImage] = [:]
            autoreleasepool { for (key, tile) in tiles { images[key] = tile.image() } }
            DispatchQueue.main.async {
                guard let self else { return }
                let callbacks = self.aheadInFlight.removeValue(forKey: token) ?? []
                guard self.active === g else { return }
                // Tiles that arrived while expanding are added on the next show (RadarDrawState.set).
                self.ahead[token] = images
                self.aheadOrder.removeAll { $0 == token }
                self.aheadOrder.append(token)
                // Two prepared frames at most (each ~12-25 MB expanded).
                while self.aheadOrder.count > self.aheadLimit { self.ahead[self.aheadOrder.removeFirst()] = nil }
                callbacks.forEach { $0() }
            }
        }
    }

    /// Frames prepared ahead: 2, or 1 on large windows (full screen on a 1440p/4K display), where each
    /// prepared frame with its ring is 40-80 MB. Memory only: the prepared frame is still ready in time.
    private var aheadLimit: Int { bounds.width * bounds.height > 2_000_000 ? 1 : 2 }

    /// Also drops painted frames and forgets an in-flight paint. The next generation has its own id.
    func dropAhead() {
        ahead = [:]
        aheadOrder = []
        paintEpoch.invalidateAll()
        inFlight.removeAll()
        frameCache.removeAll()
        precipArrivals.removeAll()
        precipRepaints.removeAll()
    }

    func applyAlphas() {
        renderers[0]?.alpha = CGFloat(opacity)
    }

    /// The frame on screen gained or lost tiles (loading, pruning, zoom change): redraw it in place.
    func refreshShown(_ key: TileKey? = nil) {
        guard let g = active, let f = shownFrame, g.tiles.indices.contains(f), !g.hasGrid(f) else { return }
        let token = Self.token(g, f)
        if let key, let image = g.tiles[f][key]?.image() {
            // Only the arriving tile is expanded here; a ring still expanding in the background joins later.
            states[0].set(g.tiles[f], zoom: zoom, token: token, prebuilt: [key: image], expandMissing: false)
        } else {
            let missing = states[0].set(g.tiles[f], zoom: zoom, token: token, prebuilt: [:], expandMissing: false)
            expandInBackground(missing, g, f, token: token)
        }
        if let key {
            let r = TileMath.rect(key)
            renderers[0]?.setNeedsDisplay(MKMapRect(x: r.x, y: r.y, width: r.width, height: r.height))
        } else {
            renderers[0]?.setNeedsDisplay()
        }
    }
}
