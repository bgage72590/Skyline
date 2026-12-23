import Foundation

/// How many pixels a radar bitmap may use, and how much extra RAM the loop may spend on them.
///
/// A still frame keeps the screen's backing scale, capped at `restMaxPixels` (about 24 MB). While the
/// loop is moving, each frame is capped at `playbackMaxPixels` (about 6 MB) so a 13-frame loop plus one
/// still frame stays inside `extraBytes`. Pausing paints the frame on screen at the still-frame cap.
public enum RadarPaintBudget {
    /// Painted bitmaps on top of the sweep data and the map. Not a process-wide limit.
    public static let extraBytes = 150 * 1024 * 1024
    /// Playback bitmap cap. One pixel per point on the expanded Miami view is about 1.5 Mpx; the extra
    /// room is for a slightly larger window before the picture is shrunk.
    public static let playbackMaxPixels = 1_600_000
    /// Still-frame bitmap cap. Unchanged from the filtered renderer.
    public static let restMaxPixels = 6_000_000
    public static let playbackFrameBytes = playbackMaxPixels * 4
    public static let restFrameBytes = restMaxPixels * 4
}

/// Which painted frame a cache entry belongs to. `generation` is the map's frame-set id, so a new
/// scan does not reuse the previous set's pictures.
public struct RadarFrameToken: Hashable, Sendable {
    public var generation: UUID
    public var index: Int

    public init(generation: UUID, index: Int) {
        self.generation = generation
        self.index = index
    }
}

/// A picture the cache already holds, and the request it was painted for.
public struct RadarCachedPaint<Picture: Sendable>: Sendable {
    public var request: RadarRenderRequest
    public var picture: Picture
    public var bytes: Int
}

/// Painted loop frames. The second pass over the same frames and the same view returns the stored
/// picture instead of painting again. Least-recently-used entries are dropped to stay within the
/// byte budget; a still-frame picture is dropped before a playback one.
///
/// A picture painted before its frame's MRMS snow and hail mask was ready is stored with that mask's
/// slot (`pendingPrecip`): it is right for now, but wrong once the mask lands. `dropPending` removes
/// exactly those pictures when the mask arrives, so the next pass paints them with snow and hail.
public final class RadarFrameCache<Picture: Sendable>: @unchecked Sendable {
    private struct Slot {
        var token: RadarFrameToken
        var request: RadarRenderRequest
        var picture: Picture
        var bytes: Int
        var use: Int
        var pendingPrecip: Date?
    }

    private let lock = NSLock()
    private var budget: Int
    private var slots: [Slot] = []
    private var clock = 0

    public init(byteBudget: Int = RadarPaintBudget.extraBytes) {
        budget = byteBudget
    }

    /// What the pictures may use together. `RadarPaintBudget.extraBytes` while the loop is held, and
    /// `restFrameBytes` while it isn't, or every pan and zoom of a paused map would leave its full-size picture here.
    public var byteBudget: Int {
        get {
            lock.lock(); defer { lock.unlock() }
            return budget
        }
        set {
            lock.lock(); defer { lock.unlock() }
            budget = newValue
            evictLocked()
        }
    }

    public var occupiedBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return slots.reduce(0) { $0 + $1.bytes }
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return slots.count
    }

    /// The stored picture whose request can stand in for `request`, if there is one.
    public func picture(token: RadarFrameToken, covering request: RadarRenderRequest) -> RadarCachedPaint<Picture>? {
        lock.lock(); defer { lock.unlock() }
        var best: Int?
        var bestDistance = Double.greatestFiniteMagnitude
        for index in slots.indices {
            guard slots[index].token == token, slots[index].request.covers(request) else { continue }
            let ratio = slots[index].request.mapPointsPerPixel / max(request.mapPointsPerPixel, 1e-12)
            let distance = abs(log(ratio))
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        guard let best else { return nil }
        clock += 1
        slots[best].use = clock
        let slot = slots[best]
        return RadarCachedPaint(request: slot.request, picture: slot.picture, bytes: slot.bytes)
    }

    /// Returns a stored picture, or paints one and stores it. `paint` runs only on a miss.
    public func picture(token: RadarFrameToken, covering request: RadarRenderRequest, bytes: (Picture) -> Int,
                        paint: () -> Picture?) -> Picture? {
        if let hit = picture(token: token, covering: request) { return hit.picture }
        guard let painted = paint() else { return nil }
        store(painted, token: token, request: request, bytes: bytes(painted))
        return painted
    }

    /// `pendingPrecip`: the snow and hail slot this picture was painted without, if its mask was not
    /// ready. Nil when it was painted with the mask, or the frame has none.
    public func store(_ picture: Picture, token: RadarFrameToken, request: RadarRenderRequest, bytes: Int,
                      pendingPrecip: Date? = nil) {
        guard bytes > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        clock += 1
        if let index = slots.firstIndex(where: { $0.token == token && $0.request == request }) {
            slots[index].picture = picture
            slots[index].bytes = bytes
            slots[index].use = clock
            slots[index].pendingPrecip = pendingPrecip
        } else {
            slots.append(Slot(token: token, request: request, picture: picture, bytes: bytes, use: clock,
                              pendingPrecip: pendingPrecip))
        }
        evictLocked()
    }

    /// The mask for `slot` arrived: drops the pictures painted without it. Returns how many.
    @discardableResult
    public func dropPending(precipSlot slot: Date) -> Int {
        lock.lock(); defer { lock.unlock() }
        let before = slots.count
        slots.removeAll { $0.pendingPrecip == slot }
        return before - slots.count
    }

    /// The loop is no longer held: keeps only the most recently used picture of `token` (the frame on
    /// screen), or nothing when it is nil.
    public func trim(keeping token: RadarFrameToken?) {
        lock.lock(); defer { lock.unlock() }
        let kept = slots.filter { $0.token == token }.max { $0.use < $1.use }
        slots = kept.map { [$0] } ?? []
    }

    public func removeAll() {
        lock.lock(); defer { lock.unlock() }
        slots.removeAll()
    }

    private func evictLocked() {
        while slots.reduce(0, { $0 + $1.bytes }) > budget, slots.count > 1 {
            let newest = slots.map(\.use).max() ?? 0
            let rest = slots.indices.filter { slots[$0].bytes > RadarPaintBudget.playbackFrameBytes && slots[$0].use < newest }
            let pool = rest.isEmpty ? slots.indices.filter { slots[$0].use < newest } : Array(rest)
            guard let victim = pool.min(by: { slots[$0].use < slots[$1].use }) else { break }
            slots.remove(at: victim)
        }
    }
}
