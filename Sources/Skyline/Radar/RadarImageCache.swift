import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Network
import SkylineCore

/// The radar files on disk: tiles, and the scan files (Level II, MRMS), so a scan that had to leave memory isn't
/// downloaded again.
enum RadarDisk {
    /// The disk does the real work; RAM only for the last few bursts (L8 / E1).
    static let cache: URLCache = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            .map { SkylineIdentity.radarTilesDirectory(identity: SkylineIdentity.bundleID, base: $0) }
        return URLCache(memoryCapacity: 4 << 20, diskCapacity: 300 << 20, directory: dir)
    }()
}

/// Decoded radar tiles shared by every radar map. Downloads go through a disk-backed URLCache
/// (tile servers send `max-age`), decoding happens off the main thread, and concurrent requests
/// for the same tile are coalesced.
@MainActor
final class RadarImageCache {
    static let shared = RadarImageCache()

    private let session: URLSession
    private let images = NSCache<NSString, RadarTile>()
    private struct Waiter {
        /// Still needed? (false once the requesting map/zoom/frame set is gone) — checked before starting.
        let wanted: () -> Bool
        let completion: (RadarTile?) -> Void
        let cancelled: () -> Void
    }
    private var waiters: [String: [Waiter]] = [:]
    /// Tiles the server says don't exist (404, or an empty/undecodable 200): "resolved, nothing to draw"
    /// for `missingTTL`, then asked again. Pruned by age so it can't grow without bound.
    private var failures: [String: Date] = [:]
    /// Tiles that failed for a transient reason (offline, timeout, 5xx): retried with back-off
    /// (5 s, 10 s, 20 s … 60 s), and immediately after wake or when the network comes back.
    private var transient: [String: (at: Date, attempts: Int)] = [:]
    static let missingTTL: TimeInterval = 120
    /// Posted (main queue) when failed tiles should be requested again: wake, network back, back-off over.
    static let retryNotification = Notification.Name("SkylineRadarRetryTiles")
    /// `userInfo` key: the slot (`Date`) of an MRMS snow and hail mask that just arrived.
    nonisolated static let precipSlotKey = "precipSlot"
    private var retryScheduled = false
    private let pathMonitor = NWPathMonitor()
    private var lastPathSatisfied = true
    private var wakeObserver: NSObjectProtocol?

    /// What a download produced.
    enum Outcome: Sendable {
        case image(RadarTile), missing, transientFailure
        /// CR #6.3: drawn unmasked because its QC mask isn't available yet. Never cached; asked again.
        case provisional(RadarTile)
    }
    /// Tiles last delivered as `.provisional`: the radar view keeps showing them and re-requests them
    /// once their back-off is over, replacing them with the masked tile.
    private var provisional: Set<String> = []
    func isProvisional(_ url: URL) -> Bool { provisional.contains(url.absoluteString) }
    /// Provisional tiles that used up their retries; cleared by `retryFailedNow`.
    private var gaveUp: Set<String> = []
    /// The last unmasked copy of a provisional tile, for views that ask during its back-off. Not in
    /// `images`, so it is never mistaken for the final (masked) tile.
    private let provisionalImages = NSCache<NSString, RadarTile>()
    func provisionalImage(for url: URL, style: RadarMapStyle = .dark) -> RadarTile? {
        provisionalImages.object(forKey: Self.paintedKey(url, style) as NSString)
    }
    /// MRMS QC masks, cached per (time, mask tile) and shared by every display tile under them (CR #6.4).
    nonisolated let maskStore: RadarQCMaskStore
    /// Item 4: one N0B scan raster per frame, shared by every local-site tile and zoom.
    nonisolated let rasterStore: RadarRasterStoreBox
    /// MRMS PrecipFlag masks. Tiles look and move on; a miss starts a fetch that does not hold a tile slot.
    nonisolated let precipStore: PrecipFlagStore

    private init() {
        let config = URLSessionConfiguration.default
        config.urlCache = RadarDisk.cache
        config.requestCachePolicy = .useProtocolCachePolicy
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 15
        // Tile hosts (IEM, RainViewer) get the plain User-Agent; only api.weather.gov gets the contact.
        config.httpAdditionalHeaders = ["User-Agent": URLSessionHTTPClient.genericUserAgent]
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        session = URLSession(configuration: config)
        provisionalImages.totalCostLimit = 8 << 20
        let s = session
        maskStore = RadarQCMaskStore { url in await Self.fetchMaskAlpha(session: s, url: url) }
        rasterStore = RadarRasterStoreBox(RidgeRasterStore { url in await Self.fetchData(session: s, url: url) })
        precipStore = PrecipFlagStore(fetch: { url in await Self.fetchData(session: s, url: url, maxBytes: 1 << 20) },
                                      onResolved: { slot in
            DispatchQueue.main.async { MainActor.assumeIsolated { RadarImageCache.shared.precipMaskArrived(slot) } }
        })
        // Decoded RGBA bytes; live tiles are held by the radar view anyway, so this bridges tiles pruned
        // after a pan and re-requested on pan-back without a network trip (24 MB ≈ 96 tiles; restored
        // from 8 MB in build 35, radar-pan-diagnosis fix 3). `-SkylineDecodedCacheMB N` is a measurement hook.
        images.totalCostLimit = Self.normalCacheBytes
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.networkChanged(satisfied: ok) } }
        }
        pathMonitor.start(queue: DispatchQueue(label: "Skyline.radar.path", qos: .utility))
        startPressureMonitor()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // Give Wi-Fi a moment, then re-request anything that failed while asleep.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { self?.retryFailedNow() } }
        }
    }

    private func networkChanged(satisfied: Bool) {
        let wasSatisfied = lastPathSatisfied
        lastPathSatisfied = satisfied // set first: the retry below checks `isOnline`
        if satisfied && !wasSatisfied { retryFailedNow() }
    }

    /// Forget transient failures (and recent "missing" verdicts, which may have been caused by the same
    /// outage) and tell the radar views to request their missing tiles again.
    func retryFailedNow() {
        transient.removeAll()
        failures.removeAll()
        gaveUp.removeAll()
        NotificationCenter.default.post(name: Self.retryNotification, object: nil)
    }

    /// Window closed: drop decoded tiles and scans nobody is drawing, and the encoded-response RAM cache.
    func trim() {
        dropUnused()
        pruneFailures()
        // Scan rasters (~1 MB each, up to 40) and QC masks are only needed to cut new tiles.
        let rasters = rasterStore.store, masks = maskStore, precip = precipStore
        Task {
            await rasters.purge(); await masks.purge(); await precip.purge()
            MemoryRelief.soon() // now that there is something to hand back
        }
    }

    /// Nothing has played the loop for a while (`RadarLoopHold`): what only its other frames needed goes. The frame on
    /// screen keeps its raster and its snow and hail mask, so a pan or zoom doesn't have to wait for them.
    /// `hidden`: nobody can see the window either, so the tiles and scans kept for a quick return go too.
    func releaseLoop(hidden: Bool) {
        if hidden { dropUnused() }
        let rasters = rasterStore.store, masks = maskStore, precip = precipStore
        Task {
            await rasters.trim(keep: 2); await rasters.restore()
            await precip.trim(keep: 2); await precip.restore()
            await masks.purge()
            MemoryRelief.soon()
        }
    }

    private func dropUnused() {
        RadarScanCache.shared.removeAll()
        images.removeAllObjects()
        // Shrinking the RAM capacity evicts the in-memory copies; the disk cache is untouched.
        RadarDisk.cache.memoryCapacity = 0
        RadarDisk.cache.memoryCapacity = 4 << 20
    }

    private func pruneFailures() {
        let now = Date()
        failures = failures.filter { now.timeIntervalSince($0.value) < Self.missingTTL }
        transient = transient.filter { now.timeIntervalSince($0.value.at) < 600 }
    }

    /// Seconds before a transiently failed tile may be asked again.
    private static func backoff(attempts: Int) -> TimeInterval { min(5 * pow(2, Double(max(attempts - 1, 0))), 60) }

    /// False while the Mac has no network. Retry ticks stop then; the network coming back triggers one.
    var isOnline: Bool { lastPathSatisfied }

    /// The radar window became visible again: re-request tiles whose back-off expired while it was hidden.
    /// A precip mask landed. Provisional tiles that have not given up are asked again, so the typed
    /// tile replaces the normal-coloured one. A tile that already exhausted its retries stays untyped.
    func precipMaskArrived(_ slot: Date) {
        for key in provisional where !gaveUp.contains(key) && key.contains("pt=") {
            transient[key] = nil
        }
        NotificationCenter.default.post(name: Self.retryNotification, object: nil, userInfo: [Self.precipSlotKey: slot])
    }

    func precipHeldBytes() async -> Int { await precipStore.heldBytes }

    func requestRetryWhenVisible() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.retryNotification, object: nil)
        }
    }

    private func scheduleRetryTick(after delay: TimeInterval) {
        // Offline: no point waking every minute; `networkChanged` retries when the path is back.
        guard !retryScheduled, lastPathSatisfied else { return }
        retryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.retryScheduled = false
                NotificationCenter.default.post(name: Self.retryNotification, object: nil)
            }
        }
    }

    // MARK: Memory pressure (build 42): shrink the cache first, never frames, zoom or resolution.

    private var pressureSource: DispatchSourceMemoryPressure?
    private var restoreTask: Task<Void, Never>?
    static let normalCacheBytes = max(4, UserDefaults.standard.object(forKey: "SkylineDecodedCacheMB") as? Int ?? 24) << 20

    func startPressureMonitor() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.memoryPressure(critical: source.data.contains(.critical)) }
        }
        source.resume()
        pressureSource = source
    }

    func memoryPressure(critical: Bool) {
        // Tiles the radar is drawing are held by the radar view, not by this cache, so nothing on
        // screen changes; only re-attach-without-network after a pan-back gets slower.
        images.totalCostLimit = critical ? 1 << 20 : Self.normalCacheBytes / 4
        if critical { images.removeAllObjects() }
        RadarScanCache.shared.removeAll()
        // CR #7.5: scan rasters (~1 MB each) shrink too; the shown loop re-fetches what it needs.
        let rasters = rasterStore.store, precip = precipStore
        let keep = critical ? 2 : 12
        Task { await rasters.trim(keep: keep); await precip.trim(keep: keep) }
        RadarDisk.cache.memoryCapacity = 0
        RadarDisk.cache.memoryCapacity = 1 << 20
        restoreTask?.cancel()
        restoreTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, let self else { return }
            self.images.totalCostLimit = Self.normalCacheBytes
            RadarDisk.cache.memoryCapacity = 4 << 20
            await self.rasterStore.store.restore()
            await self.precipStore.restore()
        }
    }

    func image(for url: URL, style: RadarMapStyle = .dark) -> RadarTile? {
        images.object(forKey: Self.paintedKey(url, style) as NSString)
    }

    /// Decoded tiles are painted into the ramp for `style`. The dark map keeps the bare URL as its
    /// key; the light map is stored beside it so switching styles does not show the other ramp.
    private static func paintedKey(_ url: URL, _ style: RadarMapStyle) -> String {
        switch style {
        case .dark: url.absoluteString
        case .light: url.absoluteString + "\nlight"
        }
    }

    /// True if this tile failed recently (404/blank, or a transient failure still inside its back-off);
    /// callers treat it as "resolved for now" and ask again once this turns false.
    func recentlyFailed(_ url: URL) -> Bool {
        let key = url.absoluteString
        let now = Date()
        if let at = failures[key], now.timeIntervalSince(at) < Self.missingTTL { return true }
        if gaveUp.contains(key) { return true }
        if let t = transient[key], now.timeIntervalSince(t.at) < Self.backoff(attempts: t.attempts) { return true }
        return false
    }

    /// True when the server answered and there is nothing in this tile. A failed download doesn't say that.
    func isKnownEmpty(_ url: URL) -> Bool {
        guard let at = failures[url.absoluteString] else { return false }
        return Date().timeIntervalSince(at) < Self.missingTTL
    }

    func load(_ url: URL, style: RadarMapStyle = .dark, wanted: @escaping () -> Bool = { true },
              cancelled: @escaping () -> Void = {}, completion: @escaping (RadarTile?) -> Void) {
        let key = Self.paintedKey(url, style)
        if let hit = images.object(forKey: key as NSString) { return completion(hit) }
        let waiter = Waiter(wanted: wanted, completion: completion, cancelled: cancelled)
        if waiters[key] != nil {
            waiters[key]?.append(waiter)
            return
        }
        waiters[key] = [waiter]
        queue.append((url, style))
        pump()
    }

    /// At most `maxInFlight` downloads+decodes at once, in request order (the radar view asks for the
    /// visible frame first). Bounds transient memory (encoded + decoded buffers) during bursts.
    private var queue: [(url: URL, style: RadarMapStyle)] = []
    private var inFlight = 0
    private let maxInFlight = 6

    private func pump() {
        while inFlight < maxInFlight, !queue.isEmpty {
            let item = queue.removeFirst()
            let key = Self.paintedKey(item.url, item.style)
            // Drop requests nobody needs any more (map collapsed, zoom changed, new scans), so stale
            // work can't starve the tiles that are on screen now.
            let all = waiters[key] ?? []
            let live = all.filter { $0.wanted() }
            if live.isEmpty {
                waiters[key] = nil
                all.forEach { $0.cancelled() }
                continue
            }
            waiters[key] = live
            all.filter { !$0.wanted() }.forEach { $0.cancelled() }
            inFlight += 1
            start(item.url, style: item.style)
        }
    }

    private func start(_ url: URL, style: RadarMapStyle) {
        let key = Self.paintedKey(url, style)
        let netKey = url.absoluteString
        let session = self.session
        Task {
            let fetched = await Self.fetchDecoded(session: session, url: url, masks: maskStore,
                                                  rasters: rasterStore.store, precip: precipStore, style: style)
            let outcome = await Self.inMapColours(fetched, url: url, style: style)
            inFlight -= 1
            defer { pump() }
            var image: RadarTile?
            switch outcome {
            case .image(let decoded):
                image = decoded
                images.setObject(decoded, forKey: key as NSString, cost: decoded.heldBytes)
                failures[netKey] = nil
                transient[netKey] = nil
                provisional.remove(netKey)
                gaveUp.remove(netKey)
                provisionalImages.removeObject(forKey: key as NSString)
            case .provisional(let unmasked):
                image = unmasked
                provisional.insert(netKey)
                provisionalImages.setObject(unmasked, forKey: key as NSString, cost: unmasked.heldBytes)
                let attempts = (transient[netKey]?.attempts ?? 0) + 1
                transient[netKey] = (Date(), attempts)
                if RadarProvisionalRetry.shouldRetry(attempts: attempts) {
                    scheduleRetryTick(after: Self.backoff(attempts: attempts))
                } else {
                    gaveUp.insert(netKey)
                }
            case .missing:
                failures[netKey] = Date()
            case .transientFailure:
                // Not a hole: the tile exists, the network/server hiccupped. Ask again after a back-off.
                let attempts = (transient[netKey]?.attempts ?? 0) + 1
                transient[netKey] = (Date(), attempts)
                scheduleRetryTick(after: Self.backoff(attempts: attempts))
            }
            if failures.count + transient.count > 2_000 { pruneFailures() }
            let callbacks = waiters.removeValue(forKey: key) ?? []
            callbacks.forEach { $0.completion(image) }
        }
    }

    nonisolated private static func fetchDecoded(session: URLSession, url: URL, masks: RadarQCMaskStore,
                                                 rasters: RidgeRasterStore, precip: PrecipFlagStore,
                                                 style: RadarMapStyle) async -> Outcome {
        // False-green fix: a NEXRAD tile may carry an MRMS QC mask in its fragment (RadarQC).
        let (imageURL, maskTemplate, tile, rasterBase, smoothing) = RadarQC.split(url)
        // `pt=` is absent on RainViewer, HRRR, rainfall totals, outside-CONUS sites, and when the toggle is off.
        let slot = RadarPrecipTag.slot(in: url)
        // Item 4: local-site frames render smoothly from the scan raster; IEM's tile is the fallback.
        if let rasterBase, let tile {
            // CR #7.6: a frame that renders smooth never falls back to blocky tiles (no mixed loop): if
            // its raster isn't available, the tile is retried with back-off and the frame is held.
            guard let raster = await rasters.raster(base: rasterBase) else { return .transientFailure }
            guard let slot else {
                return await untypedRaster(raster: raster, tile: tile, smoothing: smoothing, maskTemplate: maskTemplate,
                                           masks: masks, style: style)
            }
            return await typedRaster(raster: raster, tile: tile, smoothing: smoothing, maskTemplate: maskTemplate,
                                     masks: masks, precip: precip, slot: slot, style: style)
        }
        let outcome = await fetchRaw(session: session, url: imageURL)
        guard let slot else {
            guard let maskTemplate, let tile, case .image(let decoded, let data) = outcome else { return outcome.decodedOutcome }
            return await untypedComposite(decoded: decoded, data: data, tile: tile, maskTemplate: maskTemplate, masks: masks)
        }
        guard let tile, case .image(let decoded, let data) = outcome else { return outcome.decodedOutcome }
        return await typedComposite(decoded: decoded, data: data, tile: tile, maskTemplate: maskTemplate,
                                    masks: masks, precip: precip, slot: slot)
    }

    /// Today's raster tile, byte for byte. No precip lookup.
    nonisolated private static func untypedRaster(raster: RidgeRaster, tile: RadarQCMask.TileID, smoothing: Double?,
                                                  maskTemplate: String?, masks: RadarQCMaskStore,
                                                  style: RadarMapStyle) async -> Outcome {
        let mask: [UInt8]? = if let maskTemplate {
            await masks.mask(template: maskTemplate, tile: RadarQCMask.maskTile(for: tile).tile)
        } else { nil }
        let wantsMask = maskTemplate != nil
        let rendered: RadarTile? = await onDecodeQueue {
            var px = raster.renderTile(z: tile.z, x: tile.x, y: tile.y, t: smoothing ?? 1)
            RadarPalette.repaintIEM(rgba: &px, style: style)
            // Straight legend RGB. Scale alpha only; RadarQC.image premultiplies once for Quartz.
            if let mask { RadarQCMask.apply(rgba: &px, tile: tile, mask: mask, straightAlpha: true) }
            guard px.contains(where: { $0 != 0 }) else { return nil }
            guard let img = RadarQC.image(rgba: px), let png = RadarQC.png(img) else { return nil }
            return pack(img, encoded: png)
        }
        // An empty render is "nothing here", like IEM's blank tile.
        guard let rendered else { return .missing }
        return wantsMask && mask == nil ? .provisional(rendered) : .image(rendered)
    }

    nonisolated private static func typedRaster(raster: RidgeRaster, tile: RadarQCMask.TileID, smoothing: Double?,
                                                maskTemplate: String?, masks: RadarQCMaskStore,
                                                precip: PrecipFlagStore, slot: Date, style: RadarMapStyle) async -> Outcome {
        let field = await precip.fieldIfReady(slot: slot)
        let types = field?.typeTile(z: tile.z, x: tile.x, y: tile.y) ?? []
        let snow = types.contains { $0 >= 2 }
        if field == nil || !snow {
            let today = await untypedRaster(raster: raster, tile: tile, smoothing: smoothing, maskTemplate: maskTemplate,
                                            masks: masks, style: style)
            guard field == nil else { return today } // cached mask with no snow or hail: today's bytes
            switch today {
            case .missing, .transientFailure:
                return today // clear sky does not start an MRMS fetch
            case .image(let rendered), .provisional(let rendered):
                await precip.demand(slot: slot)
                return .provisional(rendered)
            }
        }
        let mask: [UInt8]? = if let maskTemplate {
            await masks.mask(template: maskTemplate, tile: RadarQCMask.maskTile(for: tile).tile)
        } else { nil }
        let rendered: RadarTile? = await onDecodeQueue {
            var px = raster.renderTile(z: tile.z, x: tile.x, y: tile.y, t: smoothing ?? 1)
            _ = PrecipTypeRecolor.apply(rgba: &px, types: types, palette: .n0b)
            RadarPalette.repaintIEM(rgba: &px, style: style) // hail keeps its colour; light-map snow is remapped
            if let mask { RadarQCMask.apply(rgba: &px, tile: tile, mask: mask, straightAlpha: true) }
            guard px.contains(where: { $0 != 0 }) else { return nil }
            guard let img = RadarQC.image(rgba: px), let png = RadarQC.png(img) else { return nil }
            return pack(img, encoded: png)
        }
        if let rendered {
            return maskTemplate != nil && mask == nil ? .provisional(rendered) : .image(rendered)
        }
        // Encode failed: normal colours, never a blank tile.
        return await untypedRaster(raster: raster, tile: tile, smoothing: smoothing, maskTemplate: maskTemplate,
                                   masks: masks, style: style)
    }

    /// Today's composite tile. No precip lookup.
    nonisolated private static func untypedComposite(decoded: CGImage, data: Data, tile: RadarQCMask.TileID,
                                                    maskTemplate: String, masks: RadarQCMaskStore) async -> Outcome {
        let m = RadarQCMask.maskTile(for: tile)
        // CR #6.3: no mask (503 for a missing slot, offline…) → show unmasked for now, retry later.
        guard let mask = await masks.mask(template: maskTemplate, tile: m.tile) else {
            return .provisional(await onDecodeQueue { pack(decoded, encoded: data) })
        }
        // CR #6.4: masking and re-encoding run under the same 2-wide decode cap, and the result is
        // stored PNG-compressed like any other tile.
        return await onDecodeQueue {
            guard let masked = RadarQC.masked(decoded, tile: tile, mask: mask) else { return .provisional(pack(decoded, encoded: data)) }
            return .image(pack(masked.image, encoded: masked.png))
        }
    }

    nonisolated private static func typedComposite(decoded: CGImage, data: Data, tile: RadarQCMask.TileID,
                                                  maskTemplate: String?, masks: RadarQCMaskStore,
                                                  precip: PrecipFlagStore, slot: Date) async -> Outcome {
        let field = await precip.fieldIfReady(slot: slot)
        let types = field?.typeTile(z: tile.z, x: tile.x, y: tile.y) ?? []
        if field != nil, types.contains(where: { $0 >= 2 }) {
            let mask: [UInt8]? = if let maskTemplate {
                await masks.mask(template: maskTemplate, tile: RadarQCMask.maskTile(for: tile).tile)
            } else { nil }
            let painted: RadarTile? = await onDecodeQueue {
                guard let out = PrecipTypeCG.recolorComposite(decoded, tile: tile, types: types, mask: mask) else { return nil }
                return pack(out.image, encoded: out.png)
            }
            if let painted {
                return maskTemplate != nil && mask == nil ? .provisional(painted) : .image(painted)
            }
        }
        let today: Outcome
        if let maskTemplate {
            today = await untypedComposite(decoded: decoded, data: data, tile: tile, maskTemplate: maskTemplate, masks: masks)
        } else {
            today = .image(pack(decoded, encoded: data))
        }
        guard field == nil else { return today }
        let echo = await onDecodeQueue { (RadarQC.alpha(of: decoded) ?? []).contains { $0 > 0 } }
        guard echo else { return today }
        await precip.demand(slot: slot)
        if case .image(let tile) = today { return .provisional(tile) }
        return today
    }

    /// IEM reflectivity tiles (the national composite, and a site's own tile before its raster is
    /// archived) stand in for the Level II or MRMS picture, so they are repainted in its colours
    /// (`RadarPalette`). Site tiles rendered from the raster were repainted as they were rendered.
    /// HRRR, rainfall totals and RainViewer keep their own.
    nonisolated private static func inMapColours(_ outcome: Outcome, url: URL, style: RadarMapStyle) async -> Outcome {
        let text = url.absoluteString
        guard text.contains("ridge::"), !text.contains("#raw=") else { return outcome }
        switch outcome {
        case .image(let tile): return .image(await repainted(tile, style: style))
        case .provisional(let tile): return .provisional(await repainted(tile, style: style))
        case .missing, .transientFailure: return outcome
        }
    }

    nonisolated private static func repainted(_ tile: RadarTile, style: RadarMapStyle) async -> RadarTile {
        await onDecodeQueue {
            guard let image = tile.image(), image.width > 0, image.height > 0 else { return tile }
            let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpaceCreateDeviceRGB()
            var px = RadarTilePacker.render(image, space: space)
            guard RadarPalette.repaintIEM(rgba: &px, premultiplied: true, style: style) > 0,
                  let provider = CGDataProvider(data: Data(px) as CFData),
                  let out = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: image.width * 4, space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { return tile }
            return pack(out, encoded: RadarQC.png(out))
        }
    }

    nonisolated private static func onDecodeQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in decodeQueue.addOperation { done.resume(returning: autoreleasepool { work() }) } }
    }

    /// A mask tile's alpha (256²), `[]` when it has no echoes at all, nil on any failure.
    nonisolated private static func fetchMaskAlpha(session: URLSession, url: URL) async -> [UInt8]? {
        guard case .image(let img, _) = await fetchRaw(session: session, url: url) else { return nil }
        return await onDecodeQueue { RadarQC.alpha(of: img) }
    }

    /// Download outcome before packing.
    enum RawOutcome: @unchecked Sendable {
        case image(CGImage, Data), missing, transientFailure
        var decodedOutcome: Outcome {
            switch self {
            case .image(let img, let data): .image(RadarImageCache.pack(img, encoded: data))
            case .missing: .missing
            case .transientFailure: .transientFailure
            }
        }
    }

    /// Body of a 200 response from a known host, nil otherwise (raster and world files). Streams and
    /// gives up past `maxBytes` (CR #7.1: capped download).
    nonisolated private static func fetchData(session: URLSession, url: URL, maxBytes: Int = PalettePNG.maxFileBytes) async -> Data? {
        guard KnownHosts.isAllowed(url) else { return nil }
        RequestStats.shared.note()
        guard let (bytes, response) = try? await session.bytes(from: url), let http = response as? HTTPURLResponse,
              KnownHosts.isAllowed(http.url ?? url), http.statusCode == 200 else { return nil }
        if http.expectedContentLength > Int64(maxBytes) { bytes.task.cancel(); return nil }
        var data = Data()
        do {
            for try await chunk in bytes {
                data.append(chunk)
                if data.count > maxBytes { bytes.task.cancel(); return nil }
            }
        } catch { return nil }
        return data.isEmpty ? nil : data
    }

    nonisolated private static func fetchRaw(session: URLSession, url: URL) async -> RawOutcome {
        // Tile hosts come from responses (RainViewer's `host`): known servers only (L28).
        guard KnownHosts.isAllowed(url) else { return .missing }
        RequestStats.shared.note() // includes tiles served from the disk cache
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(from: url) } catch { return .transientFailure }
        guard let http = response as? HTTPURLResponse else { return .transientFailure }
        guard KnownHosts.isAllowed(http.url ?? url) else { return .missing }
        switch http.statusCode {
        case 200: break
        case 404, 410: return .missing
        default: return .transientFailure // 5xx, 429, odd redirects: retry later
        }
        // Decode inside an autorelease pool so ImageIO's temporaries are freed per tile, not per burst
        // (less heap growth/fragmentation while a loop of ~100 tiles decodes).
        let image: CGImage? = await withCheckedContinuation { done in
            decodeQueue.addOperation { done.resume(returning: decode(data)) }
        }
        return image.map { .image($0, data) } ?? .missing
    }

    /// Review M2 (build 47): at most two PNG decodes at once. Downloads still run 6 wide; the peak
    /// during the first fill no longer holds six full-size RGBA decodes plus their packing buffers.
    nonisolated private static let decodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "skyline.radar.decode"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()

    nonisolated private static func decode(_ data: Data) -> CGImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            return CGImageSourceCreateImageAtIndex(source, 0, options)
        }
    }

    nonisolated static func pack(_ decoded: CGImage, encoded: Data?) -> RadarTile {
        autoreleasepool {
            // Build 42: 8-bit palette indices, pixel-identical, ~4× smaller (RadarTilePacker).
            let tile = RadarTilePacker.pack(decoded, encoded: encoded)
            RequestStats.shared.notePacked(tile.isPacked, compressed: tile.isCompressed)
            return tile
        }
    }
}

/// Holds the raster actor for the main-actor cache.
final class RadarRasterStoreBox: Sendable {
    let store: RidgeRasterStore
    init(_ store: RidgeRasterStore) { self.store = store }
}
