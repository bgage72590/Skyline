import CoreGraphics
import Foundation
import MapKit
import SkylineCore

/// A painted Level II sweep or MRMS field: the bitmap and the map rect (map points) it covers.
/// `CGImage` is immutable once made, so handing one between threads is safe.
struct RadarGridPicture: @unchecked Sendable {
    let image: CGImage
    let rect: MKMapRect

    /// Wraps the renderer's premultiplied RGBA in a `CGImage` without another pass over the pixels.
    init?(_ painted: RadarImage) {
        guard painted.width > 0, painted.height > 0, painted.pixels.count == painted.width * painted.height * 4,
              let provider = CGDataProvider(data: Data(painted.pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: painted.width, height: painted.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: painted.width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        self.image = image
        rect = MKMapRect(x: painted.mapX, y: painted.mapY, width: painted.mapWidth, height: painted.mapHeight)
    }
}

/// Which queued paint of a frame is still the one to run. A new paint of that frame, or dropping the
/// generation, makes the previous one report false before it starts.
final class RadarPaintEpoch: @unchecked Sendable {
    private let lock = NSLock()
    private var epoch = 0
    private var live: [RadarFrameToken: Int] = [:]

    func begin(_ token: RadarFrameToken) -> Int {
        lock.lock(); defer { lock.unlock() }
        epoch += 1
        live[token] = epoch
        return epoch
    }

    func isLive(_ token: RadarFrameToken, _ stamp: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return live[token] == stamp
    }

    func invalidateAll() {
        lock.lock(); defer { lock.unlock() }
        live.removeAll()
    }
}

/// What a background paint needs from one frame, copied so the paint never touches the view.
struct RadarGridJob: Sendable {
    let sweep: Level2Sweep?
    let field: MRMSField?
    let template: String

    var source: RadarPictureSource { sweep != nil ? .level2 : .mrms }
    var site: String { sweep?.site ?? "USCOMP" }

    /// One paint at a time. The renderer already spreads its rows across every core; two paints at
    /// once only fight for those cores.
    private static let queue = DispatchQueue(label: "skyline.radar.grid", qos: .userInitiated)

    /// Paints off the main thread and off Swift's cooperative pool. Nil when `wanted` is false before
    /// the paint starts, or when the frame has nothing to paint.
    func paint(_ request: RadarRenderRequest, wanted: @escaping @Sendable () -> Bool) async -> RadarGridPicture? {
        let precip = await Self.precipField(template)
        guard wanted() else { return nil }
        let job = self
        return await withCheckedContinuation { done in
            Self.queue.async {
                guard wanted() else { done.resume(returning: nil); return }
                done.resume(returning: job.render(request, precip: precip).flatMap(RadarGridPicture.init))
            }
        }
    }

    private func render(_ request: RadarRenderRequest, precip: PrecipFlagField?) -> RadarImage? {
        if let sweep { return Level2Renderer.render(sweep, request: request, precip: precip) }
        if let field { return MRMSRenderer.render(field, request: request, precip: precip) }
        return nil
    }

    /// The frame's snow and hail classes when that MRMS mask is cached; a miss starts its fetch and
    /// paints rain colours until the next paint.
    private static func precipField(_ template: String) async -> PrecipFlagField? {
        guard let url = URL(string: template), let slot = RadarPrecipTag.slot(in: url) else { return nil }
        let store = await MainActor.run { RadarImageCache.shared.precipStore }
        await store.demand(slot: slot)
        return await store.fieldIfReady(slot: slot)
    }
}
