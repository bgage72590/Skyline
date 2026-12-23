import Foundation

/// Civil sunrise / sunset for a lat/lon on a local calendar day (NOAA solar approximation).
/// Accurate to a few minutes — enough for the backup sources' daily rows when Open-Meteo is unavailable.
public enum Astronomy {
    public struct SunTimes: Hashable, Sendable {
        public var sunrise: Date?
        public var sunset: Date?
        public init(sunrise: Date?, sunset: Date?) { self.sunrise = sunrise; self.sunset = sunset }
    }

    /// Sunrise and sunset for the local calendar day of `day` at `coordinate` in `timeZone`. Both nil when
    /// the sun stays up, or stays down, all day.
    ///
    /// The events are placed around that day's solar noon, never by their UTC hour alone: a summer sunset in
    /// New York is already tomorrow in UTC, and a sunrise in Tokyo is still yesterday.
    public static func sunTimes(on day: Date, coordinate: Coordinate, timeZone: TimeZone) -> SunTimes {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let civilNoon = cal.startOfDay(for: day).addingTimeInterval(12 * 3600)
        let noon = solarNoon(nearest: civilNoon, longitude: coordinate.longitude)
        guard case .risesAndSets(let rise, let set) = sun(around: noon, latitude: coordinate.latitude) else {
            return SunTimes(sunrise: nil, sunset: nil)
        }
        return SunTimes(sunrise: rise, sunset: set)
    }

    /// True while the sun is up at `time`. It needs no time zone: it looks at the solar noon nearest `time`,
    /// so a sunset after midnight (Fairbanks in June) still counts as that evening's.
    public static func isDaylight(at time: Date, coordinate: Coordinate) -> Bool {
        switch sun(around: solarNoon(nearest: time, longitude: coordinate.longitude), latitude: coordinate.latitude) {
        case .risesAndSets(let rise, let set): time >= rise && time < set
        case .upAllDay: true
        case .downAllDay: false
        }
    }

    private enum Sun { case risesAndSets(rise: Date, set: Date), upAllDay, downAllDay }
    private enum Kind { case rise, set }

    /// Mean solar noon at `longitude`, the one within 12 hours of `date`. Clocks stay within about 4 hours of
    /// the sun, so near a local civil noon it's always that date's, on either side of the date line.
    private static func solarNoon(nearest date: Date, longitude: Double) -> Date {
        let first = (12 - longitude / 15) * 3600
        let days = ((date.timeIntervalSince1970 - first) / 86_400).rounded()
        return Date(timeIntervalSince1970: first + days * 86_400)
    }

    private static func sun(around noon: Date, latitude: Double) -> Sun {
        switch (event(.rise, around: noon, latitude: latitude), event(.set, around: noon, latitude: latitude)) {
        case let (.success(rise), .success(set)): .risesAndSets(rise: rise, set: set)
        case (.failure(.upAllDay), _), (_, .failure(.upAllDay)): .upAllDay
        default: .downAllDay
        }
    }

    private enum NoEvent: Error { case upAllDay, downAllDay }

    private static func event(_ kind: Kind, around noon: Date, latitude: Double) -> Result<Date, NoEvent> {
        // NOAA SPA-lite: zenith 90.833° (civil), one-pass from the UTC day of the year, about six hours either
        // side of solar noon.
        let zenith = 90.833
        let t = dayOfYear(noon.addingTimeInterval(kind == .rise ? -6 * 3600 : 6 * 3600))
        let M = (0.9856 * t) - 3.289
        var L = M + (1.916 * sin(rad(M))) + (0.020 * sin(rad(2 * M))) + 282.634
        L = norm360(L)
        var RA = deg(atan(0.91764 * tan(rad(L))))
        RA = norm360(RA)
        let Lq = floor(L / 90) * 90
        let RAq = floor(RA / 90) * 90
        RA = RA + (Lq - RAq)
        RA /= 15
        let sinDec = 0.39782 * sin(rad(L))
        let cosDec = cos(asin(sinDec))
        let cosH = (cos(rad(zenith)) - (sinDec * sin(rad(latitude)))) / (cosDec * cos(rad(latitude)))
        if cosH > 1 { return .failure(.downAllDay) }
        if cosH < -1 { return .failure(.upAllDay) }
        var H = kind == .rise ? 360 - deg(acos(cosH)) : deg(acos(cosH))
        H /= 15
        // T is the event's local solar time without a day, so measure it from noon: before it for a sunrise,
        // after it for a sunset.
        let T = H + RA - (0.06571 * t) - 6.622
        let middle = kind == .rise ? -6.0 : 6.0
        let hoursFromNoon = middle + (T - 12 - middle).remainder(dividingBy: 24)
        return .success(noon.addingTimeInterval(hoursFromNoon * 3600))
    }

    /// Days into the UTC year, counting from 1.0 at midnight on January 1.
    private static func dayOfYear(_ date: Date) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = cal.dateInterval(of: .year, for: date)?.start ?? date
        return 1 + date.timeIntervalSince(start) / 86_400
    }

    private static func rad(_ d: Double) -> Double { d * .pi / 180 }
    private static func deg(_ r: Double) -> Double { r * 180 / .pi }
    private static func norm360(_ d: Double) -> Double {
        var x = d.truncatingRemainder(dividingBy: 360)
        if x < 0 { x += 360 }
        return x
    }
}

/// Moon phase from the mean synodic month (accurate to a few hours, plenty for a weather app).
public struct MoonPhase: Hashable, Sendable {
    /// 0 = new, 0.25 = first quarter, 0.5 = full, 0.75 = last quarter.
    public let fraction: Double

    public static let synodicMonth = 29.530588853
    /// Reference new moon: 2000-01-06 18:14 UTC.
    static let referenceNewMoon = Date(timeIntervalSince1970: 947_182_440)

    public init(date: Date) {
        let days = date.timeIntervalSince(Self.referenceNewMoon) / 86_400
        let f = (days / Self.synodicMonth).truncatingRemainder(dividingBy: 1)
        fraction = f < 0 ? f + 1 : f
    }

    /// Illuminated fraction of the disc, 0…1.
    public var illumination: Double { (1 - cos(2 * .pi * fraction)) / 2 }

    public var name: String {
        switch fraction {
        case ..<0.0339, 0.9661...: return "New Moon"
        case ..<0.216: return "Waxing Crescent"
        case ..<0.284: return "First Quarter"
        case ..<0.466: return "Waxing Gibbous"
        case ..<0.534: return "Full Moon"
        case ..<0.716: return "Waning Gibbous"
        case ..<0.784: return "Last Quarter"
        default: return "Waning Crescent"
        }
    }

    public var symbolName: String {
        switch name {
        case "New Moon": return "moonphase.new.moon"
        case "Waxing Crescent": return "moonphase.waxing.crescent"
        case "First Quarter": return "moonphase.first.quarter"
        case "Waxing Gibbous": return "moonphase.waxing.gibbous"
        case "Full Moon": return "moonphase.full.moon"
        case "Waning Gibbous": return "moonphase.waning.gibbous"
        case "Last Quarter": return "moonphase.last.quarter"
        default: return "moonphase.waning.crescent"
        }
    }

    /// Days until the next full moon (0 if it's full now).
    public var daysUntilFull: Double {
        if name == "Full Moon" { return 0 }
        let d = (0.5 - fraction) * Self.synodicMonth
        return d >= 0 ? d : d + Self.synodicMonth
    }
}

/// Slippy-map tile math in MapKit "map points" (MKMapSize.world is 2^28 points square).
public struct TileKey: Hashable, Sendable, CustomStringConvertible {
    public let z: Int, x: Int, y: Int
    public init(z: Int, x: Int, y: Int) { self.z = z; self.x = x; self.y = y }
    public var description: String { "\(z)/\(x)/\(y)" }
}

public struct MapRectValue: Hashable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
}

public enum TileMath {
    public static let worldSize: Double = 268_435_456

    public static func tileSize(_ z: Int) -> Double { worldSize / Double(1 << z) }

    /// Zoom level whose tiles render at roughly `targetPoints` on screen (radar data is coarse, so tiles are
    /// allowed to be upscaled ~1.5× to keep tile counts and memory low), clamped to the provider's native range.
    public static func zoom(visibleWidth: Double, viewWidth: Double, maxZ: Int, targetPoints: Double = 384) -> Int {
        guard visibleWidth > 0, viewWidth > 0 else { return 1 }
        let worldPoints = viewWidth * worldSize / visibleWidth
        let z = Int(log2(worldPoints / targetPoints).rounded())
        return min(max(z, 1), maxZ)
    }

    /// Like `zoom(...)`, but steps the zoom down until `frames × tiles` fits `tileBudget`, which caps the
    /// decoded-image memory a radar map can hold (each 256² RGBA tile is 256 KB).
    public static func zoom(fitting visible: MapRectValue, viewWidth: Double, maxZ: Int, frames: Int,
                            tileBudget: Int, targetPoints: Double = 384) -> Int {
        var z = zoom(visibleWidth: visible.width, viewWidth: viewWidth, maxZ: maxZ, targetPoints: targetPoints)
        while z > 1, tiles(covering: visible, z: z).count * max(frames, 1) > tileBudget { z -= 1 }
        return z
    }

    /// Tiles covering `visible` (+ `margin` tiles around it), nearest to the centre first.
    public static func tiles(covering visible: MapRectValue, z: Int, margin: Int = 0) -> [TileKey] {
        let ts = tileSize(z), n = 1 << z
        let x0 = max(0, Int(floor(visible.x / ts)) - margin), x1 = min(n - 1, Int(ceil((visible.x + visible.width) / ts)) - 1 + margin)
        let y0 = max(0, Int(floor(visible.y / ts)) - margin), y1 = min(n - 1, Int(ceil((visible.y + visible.height) / ts)) - 1 + margin)
        guard x0 <= x1, y0 <= y1 else { return [] }
        var keys: [TileKey] = []
        for x in x0...x1 { for y in y0...y1 { keys.append(TileKey(z: z, x: x, y: y)) } }
        let cx = visible.midX / ts, cy = visible.midY / ts
        return keys.sorted {
            let a = pow(Double($0.x) + 0.5 - cx, 2) + pow(Double($0.y) + 0.5 - cy, 2)
            let b = pow(Double($1.x) + 0.5 - cx, 2) + pow(Double($1.y) + 0.5 - cy, 2)
            return a < b
        }
    }

    public static func rect(_ key: TileKey) -> MapRectValue {
        let ts = tileSize(key.z)
        return MapRectValue(x: Double(key.x) * ts, y: Double(key.y) * ts, width: ts, height: ts)
    }
}

/// Coalesces a stream of values (e.g. tile-load progress reported from layout code) so the observer only
/// sees real changes, quantised to `step`. Pure logic so it can be unit-tested.
public struct ChangeGate: Sendable {
    public let step: Double
    public private(set) var lastDelivered: Double?

    public init(step: Double) { self.step = step }

    /// Returns the value to deliver, or nil if it would be a no-op.
    public mutating func filter(_ value: Double) -> Double? {
        let q = (value / step).rounded() * step
        guard q != lastDelivered else { return nil }
        lastDelivered = q
        return q
    }

    public mutating func reset() { lastDelivered = nil }
}
