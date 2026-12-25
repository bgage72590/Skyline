import Foundation

/// What a decoded radar scan shows over the forecast pin.
///
/// Measurement only. It is written down (`ShadowRainLogger`) to find out, later and against what the stations
/// measured, whether an echo over the pin is a better "raining now" than the 15-minute model, and whether it would
/// have caught the rain the start notice missed. Nothing reads it back: not the forecast, the header's condition,
/// the icons or a notification.
///
/// It costs nine lookups in a scan the map has decoded anyway. No request is made for it.
public struct RadarPinEcho: Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        /// A station's lowest tilt (Level II).
        case level2
        /// The national composite (MRMS).
        case mrms
        /// A station's picture from IEM (the RIDGE N0B raster).
        case ridge
    }

    public var source: Source
    /// The station, for a single site.
    public var station: String?
    /// When the radar scanned.
    public var scan: Date
    /// Reflectivity over the pin, in dBZ. Nil when the scan covers the pin and has no echo there.
    public var dbz: Double?
    /// The strongest within `nearMeters`, the pin included. Nil when none of that has an echo.
    public var near: Double?
    /// How far the pin is from the station, in km. The lowest beam is about 1 km up at 60 km and 5 km up at 230 km,
    /// so a far echo may never reach the ground. Nil for the composite and the raster.
    public var rangeKm: Double?

    /// From here up an echo counts as precipitation: about where light rain shows. Weaker return is mostly drizzle,
    /// virga or clutter. The number is recorded too, so another cut can be tried on the same records.
    public static let echoDBZ = 15.0
    /// "Near the pin". A gate is 250 m to 1 km long, and the edge of a shower moves this far in a few minutes.
    public static let nearMeters = 3000.0

    public init(source: Source, station: String? = nil, scan: Date, dbz: Double?, near: Double?, rangeKm: Double? = nil) {
        self.source = source
        self.station = station
        self.scan = scan
        self.dbz = dbz
        self.near = near
        self.rangeKm = rangeKm
    }

    /// An echo of at least `echoDBZ` over the pin or near it.
    public var hasEcho: Bool { (near ?? dbz).map { $0 >= Self.echoDBZ } ?? false }

    /// The pin, then eight points around it, `nearMeters` out.
    static func points(around pin: Coordinate) -> [Coordinate] {
        [pin] + stride(from: 0.0, to: 360, by: 45).map { RangeRings.destination(from: pin, meters: nearMeters, bearingDegrees: $0) }
    }

    /// Nil when the scan says nothing about the pin: out of range, too close to the station, or in a slice of the
    /// circle that hasn't arrived.
    public static func sample(_ scan: RadarScan, at pin: Coordinate) -> RadarPinEcho? {
        switch scan.grid {
        case .sweep(let sweep): sample(sweep, at: pin)
        case .field(let field): sample(field, at: pin)
        }
    }

    public static func sample(_ sweep: Level2Sweep, at pin: Coordinate) -> RadarPinEcho? {
        let look = Level2Geometry.rangeAzimuth(fromLat: sweep.latitude, fromLon: sweep.longitude,
                                               latitude: pin.latitude, longitude: pin.longitude)
        guard Level2Geometry.gateIndex(rangeMeters: look.range, first: sweep.firstGateMeters,
                                       spacing: sweep.gateSpacingMeters, count: sweep.gateCount) != nil else { return nil }
        let values = points(around: pin).map { sweep.reflectivity(latitude: $0.latitude, longitude: $0.longitude) }
        // A slice that hasn't arrived reads the same as no echo. Only a whole sweep can say the pin is dry.
        guard values[0] != nil || sweep.isWhole else { return nil }
        return RadarPinEcho(source: .level2, station: sweep.site, scan: sweep.time, dbz: values[0],
                            near: values.compactMap { $0 }.max(), rangeKm: look.range / 1000)
    }

    public static func sample(_ field: MRMSField, at pin: Coordinate) -> RadarPinEcho? {
        guard field.gridIndex(latitude: pin.latitude, longitude: pin.longitude) != nil else { return nil }
        let values = points(around: pin).map { field.reflectivity(latitude: $0.latitude, longitude: $0.longitude) }
        return RadarPinEcho(source: .mrms, scan: field.valid, dbz: values[0], near: values.compactMap { $0 }.max())
    }

    /// - Parameters:
    ///   - station: the site the raster is of.
    ///   - scan: its scan time. The raster doesn't carry one.
    public static func sample(_ raster: RidgeRaster, station: String?, scan: Date, at pin: Coordinate) -> RadarPinEcho? {
        guard raster.dLon != 0, raster.dLat != 0 else { return nil }
        let column = (pin.longitude - raster.lon0) / raster.dLon, row = (pin.latitude - raster.lat0) / raster.dLat
        guard column >= 0, row >= 0, column <= Double(raster.width - 1), row <= Double(raster.height - 1) else { return nil }
        let values = points(around: pin).map { point in
            raster.sampleEcho(lon: point.longitude, lat: point.latitude).map { dbz(ridgeLevel: $0.level) }
        }
        return RadarPinEcho(source: .ridge, station: station, scan: scan, dbz: values[0], near: values.compactMap { $0 }.max())
    }

    /// IEM's N0B index in dBZ, as `RidgeRaster.echoAlpha` reads it: −32 + 0.5 × (level − 1).
    public static func dbz(ridgeLevel level: UInt8) -> Double { -32 + 0.5 * (Double(level) - 1) }

    /// The pin's cell of about 1 km (`Coordinate.coarse`), which is all Skyline keeps of where the Mac is. A map
    /// can't tell whether its pin is a saved city or the Mac's own location, so every pin is kept that coarsely. A
    /// saved city's id rounds to the same cell, which is how a record is put beside that city's forecasts.
    public static func key(_ pin: Coordinate) -> String {
        let cell = pin.coarse
        return String(format: "%.2f,%.2f", cell.latitude, cell.longitude)
    }
}
