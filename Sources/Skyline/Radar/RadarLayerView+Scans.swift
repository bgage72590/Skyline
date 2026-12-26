import AppKit
import MapKit
import QuartzCore
import SkylineCore

/// The loop's scans (a station's Level II sweeps, or national MRMS fields): which to fetch and keep, and painting
/// the one on screen for the visible map.
extension RadarLayerView {
    /// The MRMS snow and hail mask for `slot` arrived. Pictures painted without it are dropped, so the
    /// frame on screen is painted again now (`retryMissingTiles`) and the others on their next pass.
    func precipMaskArrived(_ slot: Date) {
        precipArrivals[slot, default: 0] += 1
        frameCache.dropPending(precipSlot: slot)
    }

    /// Looks up the scan file of each frame: Level II for a site, MRMS for the national view. Tiles stay up until a
    /// scan arrives, and stay up if there is none or it can't be read.
    func findScans(_ g: Generation) {
        let frames = g.frames
        guard !frames.isEmpty else { return }
        g.listing = Task { [weak self, weak g] in
            var files = await Level2FrameLoader.files(for: frames)
            if files.isEmpty { files = await MRMSFrameLoader.files(for: frames) }
            guard !Task.isCancelled, let self, let g else { return }
            g.scans.found(files)
            self.loadScans()
        }
    }

    /// On the next main-queue turn: a scan that is in memory goes up at once, and that must not happen inside a
    /// SwiftUI update.
    func loadScansSoon() {
        guard !scansScheduled else { return }
        scansScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scansScheduled = false
            self?.loadScans()
        }
    }

    /// Fetches the scans this map needs, two at a time, and lets go of the ones it doesn't. Paused, that is the frame on
    /// screen; the rest of the loop comes with Play or a scrub. A loop too big to hold whole (`RadarLoopScans.byteBudget`)
    /// keeps the scans nearest where it rests, and its other frames keep their tiles.
    private func loadScans() {
        guard playback != nil else { return } // closed since; the loop is another map's now
        let sets = [pending, active].compactMap { $0 } // the refreshed set first: it shows next
        // A loop that plays or is scrubbed comes round to every frame, so what it keeps stays put meanwhile: following
        // the playhead would decode a field at every step of a loop that doesn't fit.
        if scanAnchor == nil || !hold.fetchesLoop { scanAnchor = index }
        for g in sets { g.scans.learn(from: .shared) }
        if follows, !hold.keepsScans {
            RadarScanCache.shared.holdLoop([])
        } else if follows, sets.first?.scans.isListed == true {
            RadarScanCache.shared.holdLoop(sets.flatMap { g in loopScans(g).compactMap { g.scans.name(of: $0) } })
        }
        var found: [(Generation, Int)] = []
        var letGo = false
        for g in sets {
            let kept = keptScans(g)
            let had = g.frames.indices.filter { g.hasGrid($0) }
            for i in g.scans.release(keeping: kept) { g.loads.removeValue(forKey: i)?.cancel() }
            if had.contains(where: { !g.hasGrid($0) }) { letGo = true }
            found += g.scans.adopt(kept, from: .shared).map { (g, $0) }
        }
        var free = RadarLoopScans.atOnce - sets.reduce(0) { $0 + $1.scans.loadingCount }
        for g in sets where free > 0 {
            let kept = keptScans(g)
            for (i, file) in g.scans.start(neededFrames(g).filter { kept.contains($0) }, slots: free) {
                free -= 1
                g.loads[i] = Task { [weak self, weak g] in
                    let scan = await RadarScanCache.shared.scan(file)
                    guard !Task.isCancelled, let self, let g else { return }
                    g.loads[i] = nil
                    g.scans.arrived(scan, frame: i, refused: scan == nil && RadarScanCache.shared.isRefused(file.name))
                    if scan != nil {
                        // No room for it in a loop that is over its budget: the frame keeps its tiles, and the next
                        // line lets the scan go. Its weight is known now, so it isn't fetched again.
                        if self.hold.keepsScans, !self.keptScans(g).contains(i) { self.notePinEcho(g, i) } else { self.gridArrived(g, i) }
                    }
                    self.loadScans()
                }
            }
        }
        for (g, i) in found { gridArrived(g, i) }
        // Only a loop over its budget lets a scan go while it is kept. That frame needs its tiles back before the
        // playhead reaches it.
        if letGo, hold.keepsScans { updateTilesSoon() }
    }

    /// The frames of a kept loop whose scans fit `RadarLoopScans.byteBudget`, nearest first to where the loop rests:
    /// every frame that has a file, unless the loop is a national one on a very busy day.
    private func loopScans(_ g: Generation) -> [Int] {
        g.scans.held(around: min(max(scanAnchor ?? index, 0), max(g.frames.count - 1, 0)))
    }

    /// While the loop is kept, the frames whose scans fit its budget, and the one on screen for as long as it is up.
    /// Otherwise the one wanted, and the one on screen until that shows.
    private func keptScans(_ g: Generation) -> Set<Int> {
        if hold.keepsScans {
            var kept = Set(loopScans(g))
            if g === active, let shownFrame, g.hasGrid(shownFrame) { kept.insert(shownFrame) }
            return kept
        }
        var kept: Set<Int> = [shownIndex(g)]
        if g === active, let shownFrame { kept.insert(shownFrame) }
        return kept
    }

    func setPin(_ pin: Coordinate) { self.pin = pin }

    /// Measurement only: hands an observed frame's scan to the shadow log, which writes down what it shows over the
    /// pin at most once in 5 minutes. The scan is already decoded, so this asks the network for nothing, and the log
    /// turns away the loop's older frames before doing any work.
    private func notePinEcho(_ g: Generation, _ i: Int) {
        guard let pin, g.frames.indices.contains(i), !g.frames[i].isForecast, let scan = g.scans[i] else { return }
        ShadowRainLogger.shared.radarScanShown(scan, pin: pin)
    }

    /// A scan takes the place of its frame's tiles, and goes up if that frame is the one wanted: on screen as tiles, or
    /// still waiting for them while the frame before it shows.
    private func gridArrived(_ g: Generation, _ i: Int) {
        notePinEcho(g, i)
        let removed = g.tiles[i].count
        g.tiles[i] = [:]
        g.requested[i] = []
        g.missing[i] = []
        g.provisional[i] = []
        Self.liveTiles -= removed
        scheduleProgressReport()
        guard g === active else { return promotePendingIfReady() }
        if shownFrame == i || shownIndex(g) == i { presentGrid(g, i) }
    }

    /// Paints a Level II sweep or MRMS field for the visible map off the main thread, then hard-cuts
    /// to it inside the overlay. Nothing is added above the map. A picture already painted for this
    /// frame and this view is shown at once; the loop does not paint it again.
    func presentGrid(_ g: Generation, _ i: Int) {
        guard g.hasGrid(i), let request = gridRequest(g, i) else { return }
        states[0].setHidden(false)
        fade.show(i, at: CACurrentMediaTime(), animated: false)
        shownFrame = i
        fade.finish()
        let token = paintToken(g, i)
        if let hit = frameCache.picture(token: token, covering: request) {
            show(hit.picture, request: hit.request, source: pictureSource(g, i), token: Self.token(g, i),
                 generation: g, index: i, cached: true)
            prepareNextGrid(after: i, in: g)
            return
        }
        // The same frame for about the same view is already painting (a resize and the settle after it,
        // or the frame prepared ahead). Its completion shows it.
        if let flying = inFlight[token], flying.covers(request) { return }
        startPaint(g, i, request: request)
    }

    /// Play, pause, or the end of a scrub changed how many pixels the frame on screen should use.
    func playbackMotionChanged() {
        guard follows, let g = active, let i = shownFrame, g.hasGrid(i) else { return }
        presentGrid(g, i)
    }

    private func show(_ picture: RadarGridPicture, request: RadarRenderRequest, source: RadarPictureSource,
                      token: AnyHashable, generation g: Generation, index i: Int, cached: Bool) {
        let kind = source == .mrms ? "source=mrms draw=field" : "source=level2 draw=sweep"
        SkylineLog.radarLevel2("radar level2 site=\(g.scans[i]?.sweep?.site ?? "USCOMP") index=\(i) \(kind) px=\(picture.image.width)x\(picture.image.height) smooth=\(request.smooth) cached=\(cached ? "hit" : "miss")")
        publish(source)
        states[0].setSweep(picture.image, rect: picture.rect, request: request, token: token)
        renderers[0]?.setNeedsDisplay()
    }

    /// While the loop plays, paints the next uncached frame for the same view so the step to it is a
    /// swap. One frame ahead; the cache keeps every frame of this view after the first pass.
    private func prepareNextGrid(after i: Int, in g: Generation) {
        guard playback?.isRunning == true, follows, g.frames.count > 1 else { return }
        let next = (i + 1) % g.frames.count
        guard g.hasGrid(next), let request = gridRequest(g, next) else { return }
        let token = paintToken(g, next)
        if frameCache.picture(token: token, covering: request) != nil { return }
        if let flying = inFlight[token], flying.covers(request) { return }
        startPaint(g, next, request: request)
    }

    /// Starts one paint for `i`. A newer paint of the same frame, or a dropped generation, makes
    /// `wanted` false so a queued paint does not run.
    private func startPaint(_ g: Generation, _ i: Int, request: RadarRenderRequest) {
        let token = paintToken(g, i)
        let epoch = paintEpoch.begin(token)
        inFlight[token] = request
        let job = gridJob(g, i)
        let arrivals = job.precipSlot.map { precipArrivals[$0, default: 0] } ?? 0
        let site = job.site
        let source = job.source
        let epochs = paintEpoch
        Task { [weak self, weak g] in
            let painted = await job.paint(request) { epochs.isLive(token, epoch) }
            DispatchQueue.main.async { [weak self, weak g] in
                guard let self, let g else { return }
                self.finishPaint(painted, token: token, request: request, epoch: epoch, arrivals: arrivals,
                                 generation: g, index: i, site: site, source: source)
            }
        }
    }

    private func finishPaint(_ paint: RadarGridPaint, token: RadarFrameToken, request: RadarRenderRequest,
                             epoch: Int, arrivals: Int, generation g: Generation, index i: Int, site: String,
                             source: RadarPictureSource) {
        guard paintEpoch.isLive(token, epoch) else { return }
        inFlight[token] = nil
        guard let painted = paint.picture else {
            if active === g, shownFrame == i {
                SkylineLog.radarLevel2("radar level2 site=\(site) index=\(i) source=\(source == .mrms ? "mrms" : "level2") draw=failed")
                // This frame has nothing to put up. An older picture of it can stay; another frame's can't.
                if states[0].token != Self.token(g, i) {
                    states[0].clear()
                    renderers[0]?.setNeedsDisplay()
                }
            }
            return
        }
        // The snow and hail mask landed while this was painting without it. Show it for now, but paint
        // the frame once more with the mask instead of keeping this picture.
        let late = paint.pendingPrecip.map { precipArrivals[$0, default: 0] != arrivals } ?? false
        let again = late && precipRepaints.insert(token).inserted
        if !again {
            frameCache.store(painted, token: token, request: request,
                             bytes: painted.image.width * painted.image.height * 4, pendingPrecip: paint.pendingPrecip)
        }
        guard active === g, shownFrame == i else { return }
        show(painted, request: request, source: source, token: Self.token(g, i), generation: g, index: i, cached: false)
        if again { presentGrid(g, i) } else { prepareNextGrid(after: i, in: g) }
    }

    private func pictureSource(_ g: Generation, _ i: Int) -> RadarPictureSource {
        g.scans[i]?.sweep != nil ? .level2 : .mrms
    }

    func paintToken(_ g: Generation, _ i: Int) -> RadarFrameToken {
        RadarFrameToken(generation: g.level2ID, index: i)
    }

    /// Everything a background paint needs from frame `i`, copied so the paint never touches the view.
    private func gridJob(_ g: Generation, _ i: Int) -> RadarGridJob {
        RadarGridJob(sweep: g.scans[i]?.sweep, field: g.scans[i]?.field, template: g.frames[i].urlTemplate)
    }

    /// The visible map plus a margin, at the bitmap size the zoom calls for. Nil before layout.
    private func gridRequest(_ g: Generation, _ i: Int) -> RadarRenderRequest? {
        guard let map, g.frames.indices.contains(i), bounds.width > 1, bounds.height > 1 else { return nil }
        let visible = visibleRect(map.visibleMapRect)
        let viewWidth = Double(max(bounds.width - 2 * horizontalInset, 1))
        let viewHeight = Double(bounds.height)
        let smooth = !filterIsRaw(g.frames[i])
        let centre = MKMapPoint(x: visible.x + visible.width / 2, y: visible.y + visible.height / 2).coordinate
        let pointMeters = visible.width / viewWidth * RadarRenderRequest.metersPerMapPoint(latitude: centre.latitude)
        // Split into typed steps: the one-line form timed out the macOS type checker.
        let scan = g.scans[i]
        let sweepMeters: Double? = scan?.sweep?.gateSpacingMeters
        var fieldMeters: Double = 1_000
        if let field = scan?.field {
            fieldMeters = field.spec.delta * 111_000 * cos(centre.latitude * .pi / 180)
        }
        let dataMeters = sweepMeters ?? fieldMeters
        let scale = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        // A moving loop paints at most one pixel per point and under the playback cap. Pausing or
        // finishing a scrub paints the frame on screen at the still-frame scale. Play pressed while
        // the loop is still loading is not moving yet: the frame waiting on screen stays sharp.
        let moving = follows && (playback?.isRunning == true || playback?.isScrubbingRadar == true)
        let ppp = RadarRenderRequest.pixelsPerPoint(dataMeters: dataMeters, pointMeters: pointMeters,
                                                    backingScale: scale, smooth: smooth, playing: moving)
        let cap = moving ? RadarPaintBudget.playbackMaxPixels : RadarPaintBudget.restMaxPixels
        return RadarRenderRequest.padded(visibleX: visible.x, visibleY: visible.y, visibleWidth: visible.width,
                                         visibleHeight: visible.height, viewWidth: viewWidth, viewHeight: viewHeight,
                                         pixelsPerPoint: ppp, maxPixels: cap, smooth: smooth, mapStyle: mapStyle)
    }

    /// A pan that leaves the painted margin, or (once settled) a zoom that changes the resolution the
    /// view needs, paints the picture again. Mid-gesture only the margin is checked, so a pinch does
    /// not paint every step; MapKit scales the current picture until it settles.
    func refreshSweepCoverage(settled: Bool) {
        guard let g = active, let i = shownFrame, g.hasGrid(i), states[0].isSweep, let map else { return }
        if !settled {
            // One paint at a time while a gesture moves the map; the margin covers the rest of it.
            guard inFlight[paintToken(g, i)] == nil else { return }
            let seen = visibleRect(map.visibleMapRect)
            if !states[0].sweepContains(MKMapRect(x: seen.x, y: seen.y, width: seen.width, height: seen.height)) {
                presentGrid(g, i)
            }
            return
        }
        guard let request = gridRequest(g, i), !states[0].sweepCovers(request) else { return }
        presentGrid(g, i)
    }

    static func token(_ g: Generation, _ i: Int) -> AnyHashable { AnyHashable([ObjectIdentifier(g).hashValue, i]) }
}
