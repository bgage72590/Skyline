import Foundation
import Observation
import SkylineCore

/// Radar timeline state shared by the inline radar card and its expanded in-window view.
///
/// Playback rules (smooth + cheap):
/// * Every frame's tiles are prefetched first; the clock only starts once `progress` reaches ~100 %.
/// * A steady clock advances one frame every `frameInterval`, holding on the newest scan.
/// * The clock exists only while `isPlaying` (user intent) **and** `isVisible` (window on screen and
///   not occluded) **and** the frames are loaded, so a hidden window costs no CPU.
/// * The map layer cross-fades between frame layers on the GPU; nothing is re-downloaded per frame.
@MainActor
@Observable
final class RadarPlayback {
    /// Last source the user picked (or the default for the first city). Persisted so switching cities
    /// and relaunching keep RainViewer vs NEXRAD (QA #6). NEXRAD is still forced off outside CONUS.
    private(set) var provider: RadarProvider = RadarProvider(stored: UserDefaults.standard.string(forKey: "radarProvider"))
    private(set) var frames: [RadarFrame] = []
    /// Loop length (NEXRAD). Persisted; RainViewer ignores it (its free tier is fixed at ~2 h).
    private(set) var range: RadarRange = RadarRange(rawValue: UserDefaults.standard.string(forKey: "radarRange") ?? "") ?? .oneHour
    /// Future radar (T12): HRRR forecast frames after "now" (NEXRAD only). Persisted; off by default
    /// (radar-features §4) so a first launch stays on observed scans until the user opts in.
    private(set) var showsFuture: Bool = UserDefaults.standard.object(forKey: "radarFuture") as? Bool ?? false
    /// Snow and hail recolour. On unless the user turned it off. `-SkylinePrecipType NO` forces it off
    /// without writing the preference. Read once; never written at launch.
    private let precipTypeForcedOff: Bool
    private(set) var precipType: Bool
    /// Loop playback speed (½×…4×). Persisted.
    private(set) var playbackSpeed: RadarPlaybackSpeed = {
        let raw = UserDefaults.standard.double(forKey: "radarPlaybackSpeed")
        return RadarPlaybackSpeed(rawValue: raw) ?? .one
    }()
    /// Reflectivity loop, or a rainfall-total overlay (L21, NEXRAD/US only). Not persisted: each launch
    /// starts on the radar.
    private(set) var layer: RadarLayer = .reflectivity
    /// Smoothing level shared by the compact and expanded maps (0 Raw … 1 smooth). Applied to frames
    /// in place; a slider move does not reload the index or zero progress.
    private(set) var smoothing: Double = RadarSmoothing.stored()
    @ObservationIgnored private var smoothingTask: Task<Void, Never>?
    /// Level the debounce is already waiting to apply, so a second write of the same notch doesn't restart it.
    @ObservationIgnored private var pendingSmoothing: Double?
    /// NEXRAD view: nearest site (default), the national composite, or a site the user picked. Persisted.
    private(set) var siteChoice = RadarSiteChoice(stored: UserDefaults.standard.string(forKey: "radarSite"))
    /// The single site being shown (nil: national composite or not NEXRAD).
    private(set) var station: NexradStation?
    /// Why the composite is showing instead of the chosen site (no recent scans).
    private(set) var siteNote: String?
    @ObservationIgnored private var coordinate: Coordinate?
    /// Whether the place is in the lower 48 (NEXRAD, future radar and rainfall totals available).
    private(set) var inCONUS = true
    /// Observed only by the small time label / scrubber. Map layers are driven directly (see `sinks`),
    /// so a frame change never re-renders the map's SwiftUI parent or touches layout.
    var index: Int = 0 {
        didSet {
            SwiftUIUpdatePass.assertOutside("radar index")
            if index != oldValue { notifySinks() }
        }
    }
    var isPlaying = false {
        didSet {
            updateHoldsLoop()
            updateClock()
            if isPlaying != oldValue { notifyMotion() }
        }
    }
    var isVisible = false {
        didSet {
            updateHoldsLoop(); updateClock(); updateStormPoll(); updateFreshness()
            // Tile retries pause while the window is hidden; catch up once it's back (next main-queue turn).
            if isVisible && !oldValue { RadarImageCache.shared.requestRetryWhenVisible() }
        }
    }
    /// Strong nearby storm cells for motion arrows (polled only while the radar is visible).
    private(set) var stormCells: [StormCell] = []
    /// True while the user drags the radar scrubber (frames are loaded for scrubbing).
    var isScrubbingRadar = false {
        didSet {
            guard isScrubbingRadar != oldValue else { return }
            updateHoldsLoop()
            notifyMotion()
        }
    }
    /// Whether map views hold every frame of the loop. Only while playing (or queued to play), scrubbing,
    /// or for `releaseLoopAfter` after that; otherwise just the shown frame's tiles stay in memory.
    @ObservationIgnored private(set) var holdsLoop = false
    @ObservationIgnored private var releaseTask: Task<Void, Never>?
    static let releaseLoopAfter: Duration = .seconds(45)
    /// Fraction (0…1) of all frames' visible tiles that are loaded, reported by the map view.
    private(set) var progress: Double = 0
    private(set) var isLoadingIndex = false
    private(set) var errorMessage: String?
    /// The source of the frame the following map last painted. Nil until that paint, so the legend
    /// keeps the provider line while IEM tiles are still the picture.
    private(set) var pictureSource: RadarPictureSource?

    func notePicture(_ source: RadarPictureSource) {
        if pictureSource != source { pictureSource = source }
    }
    /// While the user drags the scrubber, frames switch without cross-fading.
    @ObservationIgnored var crossfade = true
    @ObservationIgnored private let sinks = NSHashTable<AnyObject>.weakObjects()
    /// QA hook: the expanded map registers a zoom handler so the stress test can zoom programmatically.
    @ObservationIgnored var debugZoomHandler: ((Double) -> Void)?
    /// Measurement hooks (build 42 pan test): pan the expanded map by a fraction of its width/height,
    /// and read (visible holes in the shown frame, missing ring tiles, held tiles).
    @ObservationIgnored var debugPanHandler: ((Double, Double) -> Void)?
    @ObservationIgnored var debugRadarStats: (() -> (holes: Int, ringMissing: Int, held: Int))?
    /// Measurement hook: the expanded map's radar tile zoom.
    @ObservationIgnored var debugRadarZoom: (() -> Int)?

    @ObservationIgnored private let service: WeatherService
    /// The play clock. A TaskSlot so a clock task that resumes after being replaced can't orphan its successor.
    @ObservationIgnored private let clock = TaskSlot()
    /// Storm-attribute poll (~2 min) — only while `isVisible` and in CONUS.
    @ObservationIgnored private let stormPoll = TaskSlot()
    /// Keeps an open map current (`RadarFreshness`), only while `isVisible`.
    @ObservationIgnored private let freshness = TaskSlot()
    /// False when the newest picture is too old to be called "Now".
    private(set) var isCurrent = true
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var generation = RequestGeneration()

    static let baseFrameMs: Double = 550
    static let baseHoldOnLatestMs: Double = 1600
    static let baseHoldOnNowMs: Double = 900
    static let frameInterval: Duration = .milliseconds(550)
    static let holdOnLatest: Duration = .milliseconds(1600)
    /// A short pause on "now" before the forecast frames, so the hand-off is visible.
    static let holdOnNow: Duration = .milliseconds(900)
    /// Frames are re-indexed at most this often (new scans arrive every 5–10 min).
    static let indexMaxAge: TimeInterval = RadarFreshness.reloadAfter

    init(service: WeatherService) {
        self.service = service
        let forcedOff = LaunchArguments.bool(RadarPrecipTag.launchArgument) == false
        precipTypeForcedOff = forcedOff
        let stored = UserDefaults.standard.object(forKey: RadarPrecipTag.defaultsKey) as? Bool
        precipType = RadarPrecipTag.isEnabled(stored: stored, forcedOff: forcedOff)
    }

    /// Shown for NEXRAD reflectivity inside the lower 48. Hidden, and never fetched, under the kill switch.
    var showsPrecipTypeToggle: Bool {
        provider == .nexrad && inCONUS && layer == .reflectivity && !precipTypeForcedOff
    }

    var currentFrame: RadarFrame? { frames.indices.contains(index) ? frames[index] : nil }
    /// Index of the newest observed scan ("now"); later frames are model forecasts.
    var nowIndex: Int { frames.lastIndex { !$0.isForecast } ?? max(0, frames.count - 1) }
    var hasForecastFrames: Bool { frames.last?.isForecast == true }
    var isReady: Bool { !frames.isEmpty && progress >= RadarPolicy.readyProgress }
    /// Play was pressed but the loop is still loading: playback starts by itself when it's ready (R2).
    var isWaitingToPlay: Bool { isPlaying && !isReady && frames.count > 1 }
    var isRunning: Bool { clock.isOccupied }

    /// Settles the source, site and layer for a place (`RadarSelection`) and loads the frame index if stale.
    /// Keeps the user's last choice across cities and relaunches (QA #6); RainViewer outside CONUS, where
    /// NEXRAD has holes. `load: false` when the caller awaits `loadFrames()` itself (L7: two index loads raced).
    func configure(for location: WeatherLocation, load: Bool = true) {
        inCONUS = location.isInCONUS
        // Wipe storm arrows immediately on a city change so the old place's cells never linger.
        let next = location.coordinate
        stormCells = StormMotion.cellsAfterLocationChange(previous: coordinate, new: next, cells: stormCells)
        coordinate = next
        updateFreshness()
        let nearest = inCONUS ? NexradStation.nearest(to: next) : nil
        if nearest != nearestStation { nearestStation = nearest }
        updateStormPoll()
        let old = RadarSelection(provider: provider, station: station, layer: layer)
        // The persisted preference. It isn't written back when RainViewer stands in outside CONUS.
        let saved = RadarProvider(stored: UserDefaults.standard.string(forKey: "radarProvider"))
        let new = RadarSelection.resolved(saved: saved, site: siteChoice, layer: layer, coordinate: next, inCONUS: inCONUS)
        if new.provider != old.provider { provider = new.provider }
        if new.station != old.station { station = new.station; siteNote = nil }
        if new.layer != old.layer { layer = new.layer }
        let replaces = !frames.isEmpty && new.needsNewFrames(after: old)
        if replaces {
            setPlaying(false)
            resetFrames()
        }
        if load { Task { await loadFrames(force: replaces) } }
    }

    private func resetFrames() {
        frames = []
        progress = 0
        progressGate.reset()
        loadedAt = nil
        pictureSource = nil // or the legend credits the last place's radar until the next paint
    }

    func setPrecipType(_ on: Bool) {
        guard !precipTypeForcedOff, on != precipType else { return }
        precipType = on
        UserDefaults.standard.set(on, forKey: RadarPrecipTag.defaultsKey)
        // In place, like smoothing: the index is not reloaded and the newest-scan check is not involved.
        frames = RadarPrecipTag.apply(frames, on: on)
    }

    func setShowsFuture(_ on: Bool) {
        guard on != showsFuture else { return }
        showsFuture = on
        UserDefaults.standard.set(on, forKey: "radarFuture")
        guard provider == .nexrad, layer == .reflectivity else { return }
        setPlaying(false)
        resetFrames()
        Task { await loadFrames(force: true) }
    }

    func setLayer(_ l: RadarLayer) {
        guard l != layer, l == .reflectivity || (provider == .nexrad && inCONUS) else { return }
        layer = l
        setPlaying(false)
        resetFrames()
        Task { await loadFrames(force: true) }
    }

    /// The user picked a source. Saved for US cities only when it was picked for one.
    func switchProvider(_ p: RadarProvider) {
        guard p != provider else { return }
        provider = p
        if RadarProvider.remembersPick(inCONUS: inCONUS) { UserDefaults.standard.set(p.rawValue, forKey: "radarProvider") }
        if p != .nexrad { layer = .reflectivity }
        resetFrames()
        Task { await loadFrames(force: true) }
    }

    func setSiteChoice(_ choice: RadarSiteChoice) {
        guard choice != siteChoice else { return }
        siteChoice = choice
        UserDefaults.standard.set(choice.stored, forKey: "radarSite")
        let newStation = coordinate.flatMap { choice.resolvedStation(for: $0, inCONUS: inCONUS) }
        siteNote = nil
        guard newStation != station else { return }
        station = newStation
        guard provider == .nexrad, layer == .reflectivity else { return }
        setPlaying(false)
        resetFrames()
        Task { await loadFrames(force: true) }
    }

    /// The nearest site for the current place (shown next to "Nearest" in the picker). Stored and
    /// observed: it used to be computed from an unobserved coordinate, so with a picked site (station
    /// unchanged) the label kept the previous city's site (KOTX while Fairfield was selected).
    private(set) var nearestStation: NexradStation?

    func setRange(_ r: RadarRange) {
        guard r != range else { return }
        range = r
        UserDefaults.standard.set(r.rawValue, forKey: "radarRange")
        guard provider == .nexrad else { return }
        setPlaying(false)
        frames = []
        progress = 0
        progressGate.reset()
        loadedAt = nil
        Task { await loadFrames(force: true) }
    }

    @ObservationIgnored private var rasterWatch: Task<Void, Never>?

    /// CR #7: while the newest scan is blocky (raster not archived yet), check every 15 s (up to 10 min)
    /// and reload as soon as it is, so the swap to smooth follows the archive with no lag.
    private func watchNewestRaster(site: String?) {
        rasterWatch?.cancel(); rasterWatch = nil
        guard let site, IEMRidge.isPendingSmooth(frames), let newest = frames.last(where: { !$0.isForecast }) else { return }
        rasterWatch = Task { [weak self, service] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                if await service.rasterArchived(site: site, time: newest.time) {
                    guard let self, !Task.isCancelled else { return }
                    self.rasterWatch = nil
                    await self.loadFrames(force: true)
                    return
                }
            }
        }
    }

    func loadFrames(force: Bool = false) async {
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < Self.indexMaxAge, !frames.isEmpty { return }
        // L7: a newer request supersedes this one; a slower, older answer is dropped, not applied.
        let token = generation.next()
        isLoadingIndex = true
        defer { if generation.isCurrent(token) { isLoadingIndex = false } }
        let requested = provider, requestedRange = range, requestedLayer = layer, requestedStation = station
        let site = requested == .nexrad && requestedLayer == .reflectivity ? requestedStation?.id : nil
        let future = showsFuture && requested == .nexrad
        do {
            let new: [RadarFrame]
            if requestedLayer.isRainfallTotal {
                new = IEMMRMS.frame(requestedLayer, now: Date()).map { [$0] } ?? []
            } else {
                // The service returns today's URLs. indexUpdate applies the live level before comparing
                // ids, so a slider move during this fetch is not a second code path and not a reset.
                var loaded = site == nil ? [] : ((try? await service.radarFrames(requested, range: requestedRange, future: future, site: site, forceRefresh: force)) ?? [])
                if loaded.isEmpty {
                    loaded = try await service.radarFrames(requested, range: requestedRange, future: future, forceRefresh: force)
                }
                new = loaded
                if let s = requestedStation, site != nil, generation.isCurrent(token) {
                    let note: String? = loaded.first?.urlTemplate.contains("ridge::\(s.id)-") == true ? nil
                        : "\(s.icao) has no recent scans. Showing the national composite."
                    if note != siteNote { siteNote = note }
                }
            }
            guard generation.isCurrent(token), requested == provider, requestedRange == range, requestedLayer == layer,
                  requestedStation == station else { return }
            loadedAt = Date()
            if new.isEmpty, !frames.isEmpty {
                errorMessage = "Radar unavailable."
                return
            }
            errorMessage = new.isEmpty ? "No radar frames available." : nil
            // Retag / RainViewer option before the upgrade check and the id compare (A4a). A same-level
            // refresh is not a new set. The masked blocky→smooth case still resets, matching today.
            // Strip `pt=` before the prefix check, then put it back on an upgrade or a reset.
            switch RadarPrecipTag.framesAfterIndexUpdate(current: frames, fetched: new, on: precipType,
                                                         q: smoothing, index: index, isPlaying: isPlaying) {
            case .unchanged:
                break
            case .upgrade(let next):
                // CR #7: the newest scan's raster arrived; swap that one frame in place. Index and
                // progress stay. The map keeps the blocky tiles up until the smooth ones are drawn.
                frames = next
            case .reset(let next, let newIndex):
                frames = next
                if newIndex != index { index = newIndex }
                progress = 0
                progressGate.reset()
            }
            noteCurrent()
            watchNewestRaster(site: site) // after `frames` is updated
        } catch {
            guard generation.isCurrent(token) else { return }
            errorMessage = "Radar unavailable: \(UserFacingError.message(error))"
        }
    }

    /// Called asynchronously (never from inside layout) by the map that owns progress reporting.
    func reportProgress(_ value: Double) {
        SwiftUIUpdatePass.assertOutside("radar progress")
        guard let delivered = progressGate.filter(value), delivered != progress else { return }
        let wasReady = isReady
        progress = delivered
        if isReady != wasReady { updateClock() }
    }

    @ObservationIgnored private var progressGate = ChangeGate(step: 0.02)

    // MARK: Direct frame delivery to map layers

    func addSink(_ sink: RadarLayerView) { sinks.add(sink) }
    func removeSink(_ sink: RadarLayerView) { sinks.remove(sink) }

    private func updateHoldsLoop() {
        let wanted = isVisible && (isPlaying || isScrubbingRadar)
        if wanted {
            releaseTask?.cancel(); releaseTask = nil
            guard !holdsLoop else { return }
            holdsLoop = true
            // The loop isn't loaded until the map says so: not "ready", so the clock can't step onto
            // blank frames before the first progress report.
            progress = 0
            progressGate.reset()
            notifyLoopHold()
        } else if holdsLoop, releaseTask == nil {
            // Keep the loop briefly (pause → play again is instant), then free all but the shown frame.
            releaseTask = Task { [weak self] in
                try? await Task.sleep(for: Self.releaseLoopAfter)
                guard !Task.isCancelled, let self else { return }
                self.releaseTask = nil
                guard !(self.isVisible && (self.isPlaying || self.isScrubbingRadar)) else { return }
                self.holdsLoop = false
                self.notifyLoopHold()
                MemoryRelief.soon()
            }
            if !isVisible { releaseTask?.cancel(); releaseTask = nil; holdsLoop = false; notifyLoopHold() }
        }
    }

    private func notifyLoopHold() {
        for case let sink as RadarLayerView in sinks.allObjects { sink.loopHoldChanged() }
    }

    /// Play, pause, or a scrub changed whether the frame on screen should be the cheap loop picture
    /// or the full still-frame picture.
    private func notifyMotion() {
        for case let sink as RadarLayerView in sinks.allObjects { sink.playbackMotionChanged() }
    }

    private func notifySinks() {
        let animated = crossfade
        for case let sink as RadarLayerView in sinks.allObjects {
            sink.playbackIndexChanged(index, animated: animated)
        }
    }

    func togglePlay() { isPlaying.toggle() }

    /// Writes only real changes: an @Observable setter notifies observers even when the value is equal,
    /// and every notification schedules another SwiftUI update pass.
    func setPlaying(_ playing: Bool) {
        if isPlaying != playing { isPlaying = playing }
    }

    func step(_ delta: Int) {
        guard !frames.isEmpty else { return }
        let next = (index + delta + frames.count) % frames.count
        if next != index { index = next }
    }

    func scrub(to i: Int) {
        setPlaying(false)
        let next = min(max(0, i), max(0, frames.count - 1))
        if next != index { index = next }
    }

    /// Jump the scrubber to the newest observed scan ("Now").
    func jumpToNow() {
        scrub(to: nowIndex)
    }

    /// Slider moved. The value is stored immediately; frames and the display filter update after a
    /// short pause so a drag doesn't rebuild every notch. Does not call `loadFrames`.
    func setSmoothing(_ t: Double) {
        let q = RadarSmoothing.quantize(t)
        if UserDefaults.standard.object(forKey: RadarSmoothing.key) as? Double != q {
            UserDefaults.standard.set(q, forKey: RadarSmoothing.key)
        }
        if q == smoothing {
            // Back on the level already showing: drop a notch that hasn't been applied yet.
            pendingSmoothing = nil
            smoothingTask?.cancel()
            smoothingTask = nil
            return
        }
        if pendingSmoothing == q { return }
        pendingSmoothing = q
        smoothingTask?.cancel()
        smoothingTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(RadarSmoothing.debounceMilliseconds))
            guard !Task.isCancelled else { return }
            self?.applySmoothing(q)
        }
    }

    /// Applies `q` to the loaded frames in place. No index reload, and index and progress stay put.
    /// Composite / HRRR / MRMS keep their URLs; the map redraws from `smoothing` alone.
    func applySmoothing(_ t: Double) {
        let q = RadarSmoothing.quantize(t)
        pendingSmoothing = nil
        smoothingTask = nil
        if q != smoothing { smoothing = q }
        guard !frames.isEmpty else { return }
        let next = RadarLoopState(frames: frames, index: index, progress: progress).withSmoothing(q)
        if next.frames.map(\.id) != frames.map(\.id) { frames = next.frames }
    }

    func setPlaybackSpeed(_ speed: RadarPlaybackSpeed) {
        guard speed != playbackSpeed else { return }
        playbackSpeed = speed
        UserDefaults.standard.set(speed.rawValue, forKey: "radarPlaybackSpeed")
        // Restart the clock so the new interval applies immediately.
        if clock.isOccupied {
            clock.cancel()
            updateClock()
        }
    }

    private func updateClock() {
        let shouldRun = isPlaying && isVisible && isReady && frames.count > 1
        if shouldRun == clock.isOccupied { return }
        clock.cancel()
        guard shouldRun else { return }
        clock.start { [weak self] token in
            while !Task.isCancelled {
                guard let self else { return }
                let atLatest = self.index >= self.frames.count - 1
                let atNow = self.hasForecastFrames && self.index == self.nowIndex
                try? await Task.sleep(for: atLatest ? self.holdOnLatestInterval
                                       : (atNow ? self.holdOnNowInterval : self.frameInterval))
                if Task.isCancelled || !self.clock.owns(token) { return }
                if atLatest, let loadedAt = self.loadedAt, Date().timeIntervalSince(loadedAt) > Self.indexMaxAge {
                    // New scans: the map keeps showing the old frames until the new ones are prefetched.
                    await self.loadFrames(force: true)
                    // Paused, hidden or replaced while reloading: stop, and never touch a successor's slot.
                    if Task.isCancelled || !self.clock.owns(token) { return }
                    if !self.isReady { self.clock.clear(token: token); return }
                }
                self.step(1)
            }
        }
    }

    private func noteCurrent() {
        let current = frames.isEmpty || RadarFreshness.isCurrent(frames, now: Date())
        if current != isCurrent { isCurrent = current }
    }

    /// While the window is on screen, load new pictures as they come: when it's shown, after sleep, when the network is
    /// back, and every few minutes in between.
    private func updateFreshness() {
        let should = isVisible && coordinate != nil
        guard should != freshness.isOccupied else { return }
        freshness.cancel()
        guard should else { return }
        freshness.start { [weak self] token in
            // The map asks for its own first load.
            try? await Task.sleep(for: .seconds(2))
            while !Task.isCancelled {
                guard let self, self.freshness.owns(token) else { return }
                if !self.isLoadingIndex, RadarFreshness.isDue(loadedAt: self.loadedAt, now: Date(), isPlaying: self.isPlaying, isScrubbing: self.isScrubbingRadar) {
                    await self.loadFrames(force: true)
                    if Task.isCancelled || !self.freshness.owns(token) { return }
                }
                self.noteCurrent()
                try? await Task.sleep(for: .seconds(RadarFreshness.checkEvery), tolerance: .seconds(10))
            }
        }
    }

    /// ⌘R.
    func refresh() {
        guard isVisible, coordinate != nil else { return }
        Task { await loadFrames(force: true) }
    }

    /// Poll IEM storm attributes ~every 2 min only while the radar is on screen (CONUS).
    private func updateStormPoll() {
        let should = isVisible && inCONUS && coordinate != nil
        if should == stormPoll.isOccupied {
            if !should, !stormCells.isEmpty { stormCells = [] }
            return
        }
        stormPoll.cancel()
        if !should {
            if !stormCells.isEmpty { stormCells = [] }
            return
        }
        stormPoll.start { [weak self] token in
            while !Task.isCancelled {
                guard let self, self.stormPoll.owns(token), let c = self.coordinate else { return }
                let cells = await self.service.stormCells(near: c)
                if Task.isCancelled || !self.stormPoll.owns(token) { return }
                // Drop a response that arrived after the user switched cities (we already cleared).
                guard self.coordinate == c else { continue }
                if cells != self.stormCells { self.stormCells = cells }
                try? await Task.sleep(for: .seconds(StormMotion.pollInterval))
                if Task.isCancelled || !self.stormPoll.owns(token) { return }
            }
        }
    }

    /// Effective frame interval at the current playback speed.
    private var frameInterval: Duration {
        .milliseconds(Int(playbackSpeed.frameMilliseconds(baseMs: Self.baseFrameMs).rounded()))
    }
    private var holdOnLatestInterval: Duration {
        .milliseconds(Int(playbackSpeed.holdMilliseconds(baseMs: Self.baseHoldOnLatestMs).rounded()))
    }
    private var holdOnNowInterval: Duration {
        let ms = playbackSpeed.holdMilliseconds(baseMs: Self.baseHoldOnNowMs,
                                                minimumMs: RadarPlaybackSpeed.minHoldOnNowMs)
        return .milliseconds(Int(ms.rounded()))
    }
}
