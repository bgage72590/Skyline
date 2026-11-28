import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
import ImageIO

/// Composite-tile bridge. Lives outside `RadarQC` so that file stays untouched.
/// Pixels are already premultiplied by `RadarTilePacker.render`; NEXRAD alpha is 0 or 255, so the
/// RGB the LUT sees is the legend colour. The QC mask is applied after the recolour, the same way
/// `RadarQC.masked` builds its image (premultiplied last, not `RadarQC.image`, which would multiply again).
public enum PrecipTypeCG {
    public static func recolorComposite(_ image: CGImage, tile: RadarQCMask.TileID, types: [UInt8],
                                       mask: [UInt8]?) -> (image: CGImage, png: Data, lutMisses: Int)? {
        guard types.contains(where: { $0 >= 2 }) else { return nil }
        let w = image.width, h = image.height
        guard w == RadarQC.tileSize, h == RadarQC.tileSize, types.count == w * h else { return nil }
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpaceCreateDeviceRGB()
        var px = RadarTilePacker.render(image, space: space)
        let stats = PrecipTypeRecolor.apply(rgba: &px, types: types, palette: .n0q)
        if let mask { RadarQCMask.apply(rgba: &px, tile: tile, mask: mask) }
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let out = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let png = RadarQC.png(out) else { return nil }
        return (out, png, stats.lutMisses)
    }
}
#endif
