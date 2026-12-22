import Foundation

/// api.weather.gov `/points/{lat},{lon}` metadata.
public struct NWSPoint: Codable, Hashable, Sendable {
    public var forecastURL: URL
    public var forecastHourlyURL: URL
    public var gridID: String
    public var city: String?
    public var state: String?
    public var timeZone: String?
    /// Gridpoint stations list (nearest first), used for forecast verification.
    public var observationStations: URL?
    /// `forecastGridData` from `/points`. Nil on cached points saved before winter totals. The collector
    /// fetches it; the forecast path never does.
    public var forecastGridData: URL? = nil

    public init(forecastURL: URL, forecastHourlyURL: URL, gridID: String, city: String? = nil,
                state: String? = nil, timeZone: String? = nil, observationStations: URL? = nil,
                forecastGridData: URL? = nil) {
        self.forecastURL = forecastURL
        self.forecastHourlyURL = forecastHourlyURL
        self.gridID = gridID
        self.city = city
        self.state = state
        self.timeZone = timeZone
        self.observationStations = observationStations
        self.forecastGridData = forecastGridData
    }

    struct Raw: Decodable {
        struct Props: Decodable {
            var forecast: URL
            var forecastHourly: URL
            var gridId: String
            var timeZone: String?
            var observationStations: URL?
            var forecastGridData: URL?
            var relativeLocation: RelLoc?
        }
        struct RelLoc: Decodable {
            struct P: Decodable { var city: String?; var state: String? }
            var properties: P
        }
        var properties: Props
    }

    public static func decode(_ data: Data) throws -> NWSPoint {
        let p = try JSONDecoder().decode(Raw.self, from: data).properties
        return NWSPoint(forecastURL: p.forecast, forecastHourlyURL: p.forecastHourly, gridID: p.gridId,
                        city: p.relativeLocation?.properties.city, state: p.relativeLocation?.properties.state,
                        timeZone: p.timeZone, observationStations: p.observationStations,
                        forecastGridData: p.forecastGridData)
    }

    private enum CodingKeys: String, CodingKey {
        case forecastURL, forecastHourlyURL, gridID, city, state, timeZone, observationStations, forecastGridData
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        forecastURL = try c.decode(URL.self, forKey: .forecastURL)
        forecastHourlyURL = try c.decode(URL.self, forKey: .forecastHourlyURL)
        gridID = try c.decode(String.self, forKey: .gridID)
        city = try c.decodeIfPresent(String.self, forKey: .city)
        state = try c.decodeIfPresent(String.self, forKey: .state)
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone)
        observationStations = try c.decodeIfPresent(URL.self, forKey: .observationStations)
        forecastGridData = try c.decodeIfPresent(URL.self, forKey: .forecastGridData)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(forecastURL, forKey: .forecastURL)
        try c.encode(forecastHourlyURL, forKey: .forecastHourlyURL)
        try c.encode(gridID, forKey: .gridID)
        try c.encode(city, forKey: .city)
        try c.encode(state, forKey: .state)
        try c.encode(timeZone, forKey: .timeZone)
        try c.encode(observationStations, forKey: .observationStations)
        if let forecastGridData { try c.encode(forecastGridData, forKey: .forecastGridData) }
    }
}

/// One period of an NWS `/forecast` (12 h day/night) or `/forecast/hourly` response.
public struct NWSPeriod: Codable, Hashable, Sendable {
    public var name: String
    public var startTime: Date
    public var endTime: Date
    public var isDaytime: Bool
    /// Nil when NWS sent a blank temperature for this period (its other values are still used).
    public var temperatureC: Double?
    public var probabilityOfPrecipitation: Double?
    public var relativeHumidity: Double?
    public var windSpeedKmh: Double?
    public var windDirection: Double?
    public var shortForecast: String
    public var detailedForecast: String

    struct Raw: Decodable {
        struct Value: Decodable { var value: Double? }
        struct Props: Decodable { var periods: [Lossy<Period>] }
        struct Period: Decodable {
            var name: String?
            var startTime: String
            var endTime: String
            var isDaytime: Bool
            var temperature: Double?
            var temperatureUnit: String?
            var probabilityOfPrecipitation: Value?
            var relativeHumidity: Value?
            var windSpeed: String?
            var windDirection: String?
            var shortForecast: String?
            var detailedForecast: String?
        }
        var properties: Props
    }

    public static func decodeList(_ data: Data) throws -> [NWSPeriod] {
        // Per period and per value: a malformed period is skipped and a blank value is nil, instead of
        // one bad field making the whole forecast fail to decode (NWS then silently vanished from the blend).
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        return raw.properties.periods.compactMap { lossy in
            guard let p = lossy.value,
                  let start = NWSDate.parse(p.startTime), let end = NWSDate.parse(p.endTime) else { return nil }
            let tempC = p.temperature.map { (p.temperatureUnit ?? "F").uppercased() == "F" ? ($0 - 32) * 5 / 9 : $0 }
            return NWSPeriod(
                name: p.name ?? "",
                startTime: start, endTime: end, isDaytime: p.isDaytime,
                temperatureC: tempC,
                probabilityOfPrecipitation: p.probabilityOfPrecipitation?.value,
                relativeHumidity: p.relativeHumidity?.value,
                windSpeedKmh: p.windSpeed.flatMap(parseWindSpeedKmh),
                windDirection: p.windDirection.flatMap(Compass.degrees),
                shortForecast: p.shortForecast ?? "",
                detailedForecast: p.detailedForecast ?? "")
        }
    }

    /// When NWS produced this forecast: `generatedAt` (API render time) and `updateTime` (last forecaster
    /// edit of the grid). Both nil when the response doesn't carry them.
    public struct Issuance: Sendable, Equatable {
        public var generatedAt: Date?
        public var updateTime: Date?
    }

    public static func issuance(_ data: Data) -> Issuance {
        struct Raw: Decodable {
            struct Props: Decodable { var generatedAt: String?; var updateTime: String? }
            var properties: Props
        }
        guard let p = try? JSONDecoder().decode(Raw.self, from: data).properties else { return Issuance() }
        return Issuance(generatedAt: p.generatedAt.flatMap(NWSDate.parse), updateTime: p.updateTime.flatMap(NWSDate.parse))
    }

    /// NWS forecasts older than this (since NWS generated them, or since Skyline downloaded them) are ignored.
    public static let maxForecastAge: TimeInterval = 6 * 3600
    /// A grid whose forecaster `updateTime` is older than this is a known NWS "stuck grid" hiccup: ignored too.
    public static let maxGridAge: TimeInterval = 24 * 3600

    /// True when a forecast downloaded at `downloadedAt` is still recent enough to blend at `now`.
    public static func isRecent(_ issuance: Issuance, downloadedAt: Date, now: Date) -> Bool {
        let produced = min(downloadedAt, issuance.generatedAt ?? downloadedAt)
        guard now.timeIntervalSince(produced) <= maxForecastAge else { return false }
        if let updated = issuance.updateTime, now.timeIntervalSince(updated) > maxGridAge { return false }
        return true
    }

    /// Parses "13 mph" or "13 to 17 mph" into km/h. A range gives its midpoint: NWS ranges span the
    /// period, and the models it's blended and verified against give mean wind, so the upper bound
    /// biased blended wind high (and NWS's verified wind error up).
    public static func parseWindSpeedKmh(_ s: String) -> Double? {
        let numbers = s.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
        guard let lo = numbers.min(), let hi = numbers.max() else { return nil }
        let v = (lo + hi) / 2
        if s.lowercased().contains("km/h") { return v }
        if s.lowercased().contains("kt") { return v * 1.852 }
        return v * 1.609344
    }
}

public enum NWSAlertParser {
    struct Raw: Decodable {
        struct Feature: Decodable { var properties: Props; var geometry: Lossy<GeoJSONGeometry>? }
        struct Props: Decodable {
            var affectedZones: Lossy<[String]>?
            var id: String?
            var event: String?
            var headline: String?
            var severity: String?
            var urgency: String?
            var areaDesc: String?
            var description: String?
            var instruction: String?
            var effective: String?
            var onset: String?
            var expires: String?
            var ends: String?
            var senderName: String?
            var status: String?
            var messageType: String?
            var references: Lossy<[Lossy<Reference>]>?
            var parameters: Lossy<Parameters>?
        }
        struct Reference: Decodable { var identifier: String }
        struct Parameters: Decodable { var VTEC: [String]? }
        var features: [Lossy<Feature>]
    }

    /// Parses `/alerts/active` GeoJSON. A record that can't be read is skipped, so it can't hide the others. Drops test/exercise messages and alerts that have already ended
    /// at `now` (a cached response can outlive its warnings), sorts most severe first.
    public static func decode(_ data: Data, now: Date = Date()) throws -> [WeatherAlert] {
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        return raw.features.compactMap(\.value)
            .filter { ($0.properties.status ?? "Actual") == "Actual" }
            .map { f in
                let p = f.properties
                var alert = WeatherAlert(id: p.id ?? "\(p.event ?? "")|\(p.effective ?? "")|\(p.areaDesc ?? "")", event: p.event ?? "Weather Alert", headline: p.headline,
                             severity: AlertSeverity(rawValue: p.severity ?? "") ?? .unknown,
                             urgency: p.urgency, areaDescription: p.areaDesc,
                             description: p.description, instruction: p.instruction,
                             effective: p.effective.flatMap(NWSDate.parse),
                             expires: p.expires.flatMap(NWSDate.parse),
                             ends: p.ends.flatMap(NWSDate.parse), senderName: p.senderName)
                alert.onset = p.onset.flatMap(NWSDate.parse)
                alert.polygons = f.geometry?.value?.rings ?? []
                alert.affectedZones = (p.affectedZones?.value ?? []).compactMap(URL.init(string:))
                alert.references = (p.references?.value ?? []).compactMap { $0.value?.identifier }
                let vtec = (p.parameters?.value?.VTEC ?? []).compactMap(VTEC.init)
                // Same warning across updates: office.phenomenon.significance.number of the lines that are
                // still in force (an upgrade's new warning gets a new key; the replaced watch line is skipped).
                alert.trackingKeys = vtec.filter { !VTEC.ended.contains($0.action) && $0.action != "UPG" }.map(\.key)
                alert.isCancellation = p.messageType == "Cancel"
                    || (!vtec.isEmpty && vtec.allSatisfy { VTEC.ended.contains($0.action) || $0.action == "UPG" })
                return alert
            }
            .filter { $0.isActive(at: now) }
            .sorted { $0.severity == $1.severity ? ($0.effective ?? .distantPast) > ($1.effective ?? .distantPast)
                                                  : $0.severity > $1.severity }
    }
}

/// One P-VTEC string, e.g. "/O.CON.KOKX.FL.W.0006.261011T1325Z-261014T0600Z/".
struct VTEC {
    static let ended: Set<String> = ["CAN", "EXP"]
    var action: String
    var key: String
    init?(_ s: String) {
        let f = s.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).split(separator: ".").map(String.init)
        guard f.count >= 6, f[1].count == 3 else { return nil }
        action = f[1]
        key = f[2...5].joined(separator: ".")
    }
}

/// Minimal GeoJSON geometry: Polygon / MultiPolygon outer rings as coordinates (holes ignored).
public struct GeoJSONGeometry: Decodable, Sendable {
    public var rings: [[Coordinate]]

    enum CodingKeys: String, CodingKey { case type, coordinates }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        func ring(_ points: [[Double]]) -> [Coordinate] {
            points.compactMap { $0.count >= 2 ? Coordinate(latitude: $0[1], longitude: $0[0]) : nil }
        }
        switch type {
        case "Polygon":
            let polygon = try c.decode([[[Double]]].self, forKey: .coordinates)
            rings = polygon.prefix(1).map(ring)
        case "MultiPolygon":
            let multi = try c.decode([[[[Double]]]].self, forKey: .coordinates)
            rings = multi.compactMap { $0.first.map(ring) }
        default:
            rings = []
        }
        rings = rings.map { GeoJSONGeometry.simplify($0, maxPoints: 400) }.filter { $0.count >= 3 }
    }

    /// Keeps every n-th point so detailed zone outlines stay cheap to draw.
    public static func simplify(_ ring: [Coordinate], maxPoints: Int) -> [Coordinate] {
        guard ring.count > maxPoints, maxPoints > 3 else { return ring }
        let step = Double(ring.count) / Double(maxPoints)
        var out: [Coordinate] = []
        var i = 0.0
        while Int(i) < ring.count { out.append(ring[Int(i)]); i += step }
        if let last = ring.last, out.last != last { out.append(last) }
        return out
    }
}

/// `/zones/forecast/{id}` → the zone outline.
public enum NWSZoneParser {
    struct Raw: Decodable { var geometry: GeoJSONGeometry? }
    public static func decode(_ data: Data) throws -> [[Coordinate]] {
        try JSONDecoder().decode(Raw.self, from: data).geometry?.rings ?? []
    }
}

enum NWSDate {
    /// ISO-8601 with offset, e.g. "2026-10-11T09:00:00-04:00". Formatter created per call
    /// (cheap relative to network I/O) to stay Sendable-clean.
    static func parse(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }
}


/// Decodes an array element without failing the whole array: a malformed element becomes `value == nil`.
struct Lossy<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
