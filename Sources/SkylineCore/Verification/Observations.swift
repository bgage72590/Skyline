import Foundation

/// One station observation: an NWS station reading (api.weather.gov `/stations/{id}/observations`) or one
/// METAR report from aviationweather.gov.
public struct StationObservation: Hashable, Sendable {
    /// Where a reading came from, which decides how many of them an hour needs before it gets a rain label
    /// (see `ObservationAggregator.observe`).
    public enum Feed: String, Hashable, Sendable {
        /// The NWS station feed: every 5 or 20 minutes at most US airports, plus the hourly report.
        case nwsStation
        /// A METAR or SPECI report from aviationweather.gov. Most stations abroad send one every half hour.
        case metarReport
    }

    public var time: Date
    public var temperatureC: Double?
    public var windKmh: Double?
    /// Precipitation for the last hour (mm), reported only by some (hourly) METARs.
    public var precipLastHourMM: Double?
    /// True when present weather names precipitation falling at the station (rain, drizzle, snow, ice pellets,
    /// hail, unknown precipitation). Blowing or drifting snow, ice crystals, thunder with no precipitation and
    /// anything "in the vicinity" are not.
    public var precipitating: Bool
    public var feed: Feed
    /// False when the station could not tell what the weather was: an automatic station's METAR with `//`
    /// where the present weather goes (`METARParser.weatherIsMissing`). The reading keeps its temperature and
    /// wind, and is not one of the readings an hour's rain label is made from.
    public var weatherObserved: Bool
    /// The station the reading came from (`KJFK`), when the feed says. It goes into the pair made from the
    /// reading (`ObservedHour.stationID`).
    public var stationID: String?

    public init(time: Date, temperatureC: Double?, windKmh: Double?, precipLastHourMM: Double?, precipitating: Bool,
                feed: Feed = .nwsStation, weatherObserved: Bool = true, stationID: String? = nil) {
        self.time = time; self.temperatureC = temperatureC; self.windKmh = windKmh
        self.precipLastHourMM = precipLastHourMM; self.precipitating = precipitating
        self.feed = feed; self.weatherObserved = weatherObserved
        self.stationID = TruthStation.normalized(stationID)
    }
}

/// One METAR present-weather group such as `-SHRA`, `VCTS`, `FZFG` or `BLSN`, split by its parts (WMO code
/// table 4678): intensity, vicinity, one or more descriptors, then the weather itself.
///
/// The parts decide whether the group means precipitation at the station. Looking for letters anywhere in the
/// token does not: `BLSN` (blowing snow), `DRSN` (drifting snow) and `FZFG` (freezing fog) contain a
/// precipitation or "wet" code and are not precipitation, and `SNOCLO` (runway closed) is not weather at all.
public struct METARWeatherGroup: Hashable, Sendable {
    public enum Intensity: Hashable, Sendable { case light, moderate, heavy }

    public var intensity: Intensity
    /// `VC`: within about 8 to 16 km of the station, not at it.
    public var inVicinity: Bool
    /// `RE`: weather that ended before the report (`RERA`).
    public var isRecent: Bool
    /// `MI`, `PR`, `BC`, `DR`, `BL`, `SH`, `TS`, `FZ`, in the order written.
    public var descriptors: [String]
    /// Precipitation, obscuration and other codes, in the order written. Empty for a bare `TS`.
    public var phenomena: [String]

    public static let descriptorCodes: Set<String> = ["MI", "PR", "BC", "DR", "BL", "SH", "TS", "FZ"]
    public static let precipitationCodes: Set<String> = ["DZ", "RA", "SN", "SG", "IC", "PL", "GR", "GS", "UP"]
    public static let obscurationCodes: Set<String> = ["BR", "FG", "FU", "VA", "DU", "SA", "HZ", "PY"]
    public static let otherCodes: Set<String> = ["PO", "SQ", "FC", "SS", "DS"]
    /// Precipitation that falls and reaches the ground, so it makes an hour wet. Ice crystals (`IC`, diamond
    /// dust) are left out: they fall from a clear sky and measure nothing.
    public static let fallingCodes: Set<String> = ["DZ", "RA", "SN", "SG", "PL", "GR", "GS", "UP"]
    /// Descriptors for something the wind lifted off the ground, which is not precipitation whatever it lifted.
    public static let windLiftedDescriptors: Set<String> = ["BL", "DR"]

    /// Nil unless the whole token is a present-weather group. Cloud, wind, visibility and runway groups, station
    /// identifiers and words like `AUTO`, `NSW` and `CAVOK` all return nil.
    public init?(_ token: String) {
        var rest = Substring(token.uppercased())
        var intensity = Intensity.moderate
        if rest.hasPrefix("+") { intensity = .heavy; rest = rest.dropFirst() }
        else if rest.hasPrefix("-") { intensity = .light; rest = rest.dropFirst() }
        var vicinity = false
        var recent = false
        if rest.hasPrefix("VC") { vicinity = true; rest = rest.dropFirst(2) }
        else if rest.hasPrefix("RE"), intensity == .moderate { recent = true; rest = rest.dropFirst(2) }
        guard !rest.isEmpty, rest.count % 2 == 0, rest.count <= 10,
              rest.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        var descriptors: [String] = []
        var phenomena: [String] = []
        while !rest.isEmpty {
            let code = String(rest.prefix(2))
            rest = rest.dropFirst(2)
            if Self.descriptorCodes.contains(code) {
                // Descriptors come first: `SNSH` is not a group.
                guard phenomena.isEmpty else { return nil }
                descriptors.append(code)
            } else if Self.precipitationCodes.contains(code) || Self.obscurationCodes.contains(code)
                        || Self.otherCodes.contains(code) {
                phenomena.append(code)
            } else {
                return nil
            }
        }
        self.intensity = intensity; self.inVicinity = vicinity; self.isRecent = recent
        self.descriptors = descriptors; self.phenomena = phenomena
    }

    /// True when the group reports precipitation falling at the station at the time of the report.
    ///
    /// - `RA`, `-SN`, `+SHRA`, `TSRA`, `FZDZ`, `RASN`, `UP`: yes.
    /// - `BLSN`, `DRSN`: no, the wind lifted it. Snow falling at the same time is reported as its own `SN` group.
    /// - `FZFG`, `BR`, `HZ`, `IC`, `SQ`: no, not falling precipitation.
    /// - a bare `TS`: no, thunder is not rain. `TSRA` is.
    /// - `VCSH`, `VCTS`: no, not at the station. `RERA`: no, it had ended.
    /// - a bare `SH` (showers of a type the station did not give): yes. A shower is precipitation.
    public var isPrecipitating: Bool {
        guard !inVicinity, !isRecent else { return false }
        guard !descriptors.contains(where: Self.windLiftedDescriptors.contains) else { return false }
        if phenomena.contains(where: Self.fallingCodes.contains) { return true }
        return phenomena.isEmpty && descriptors == ["SH"]
    }
}

public enum NWSObservationParser {
    struct Raw: Decodable {
        /// One measured value. Every field is read leniently, like `Weather` below: a flag or unit of an
        /// unexpected type becomes nil instead of failing the whole list of observations.
        struct Value: Decodable {
            var value: Double?
            var unitCode: String?
            /// The MADIS quality-control flag, see `rejectedQualityFlags`.
            var qualityControl: String?

            enum CodingKeys: String, CodingKey { case value, unitCode, qualityControl }

            init(value: Double? = nil, unitCode: String? = nil, qualityControl: String? = nil) {
                self.value = value; self.unitCode = unitCode; self.qualityControl = qualityControl
            }

            init(from decoder: Decoder) throws {
                guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
                value = try? c.decodeIfPresent(Double.self, forKey: .value)
                unitCode = try? c.decodeIfPresent(String.self, forKey: .unitCode)
                qualityControl = try? c.decodeIfPresent(String.self, forKey: .qualityControl)
            }

            /// The value, unless quality control threw it out or it is not a number.
            var accepted: Double? {
                guard let value, value.isFinite, NWSObservationParser.passesQualityControl(qualityControl) else { return nil }
                return value
            }
        }
        /// One entry of `presentWeather` (the API's `MetarPhenomenon`). Every field is read leniently: a field
        /// of an unexpected type becomes nil instead of failing the whole list of observations.
        struct Weather: Decodable {
            var intensity: String?
            var modifier: String?
            var weather: String?
            var rawString: String?
            var inVicinity: Bool?

            enum CodingKeys: String, CodingKey { case intensity, modifier, weather, rawString, inVicinity }

            init(intensity: String? = nil, modifier: String? = nil, weather: String? = nil,
                 rawString: String? = nil, inVicinity: Bool? = nil) {
                self.intensity = intensity; self.modifier = modifier; self.weather = weather
                self.rawString = rawString; self.inVicinity = inVicinity
            }

            init(from decoder: Decoder) throws {
                guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
                intensity = try? c.decodeIfPresent(String.self, forKey: .intensity)
                modifier = try? c.decodeIfPresent(String.self, forKey: .modifier)
                weather = try? c.decodeIfPresent(String.self, forKey: .weather)
                rawString = try? c.decodeIfPresent(String.self, forKey: .rawString)
                inVicinity = try? c.decodeIfPresent(Bool.self, forKey: .inVicinity)
            }
        }
        struct Props: Decodable {
            var timestamp: String
            var temperature: Value?
            var windSpeed: Value?
            var precipitationLastHour: Value?
            var presentWeather: [Weather]?
            /// `KORD`. Older replies carry only `station`, the station's URL, which ends in the same id.
            var stationId: String?
            var station: String?

            enum CodingKeys: String, CodingKey {
                case timestamp, temperature, windSpeed, precipitationLastHour, presentWeather, stationId, station
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                timestamp = try c.decode(String.self, forKey: .timestamp)
                temperature = try c.decodeIfPresent(Value.self, forKey: .temperature)
                windSpeed = try c.decodeIfPresent(Value.self, forKey: .windSpeed)
                precipitationLastHour = try c.decodeIfPresent(Value.self, forKey: .precipitationLastHour)
                presentWeather = try c.decodeIfPresent([Weather].self, forKey: .presentWeather)
                stationId = try? c.decodeIfPresent(String.self, forKey: .stationId)
                station = try? c.decodeIfPresent(String.self, forKey: .station)
            }

            var stationID: String? {
                TruthStation.normalized(stationId) ?? TruthStation.normalized(station?.split(separator: "/").last.map(String.init))
            }
        }
        struct Feature: Decodable { var properties: Props }
        var features: [Feature]
    }

    /// `weather` values that mean precipitation falling at the station. The first eight are the API's own
    /// (`MetarPhenomenon.weather` in api.weather.gov's OpenAPI document, checked December 2026): `unknown` is
    /// its name for METAR `UP`, unknown precipitation from an automated station. The rest are names the list
    /// carried before that check; the API does not send them, and they stay so nothing that counted stops.
    ///
    /// Left out on purpose: `ice_crystals` (diamond dust, measures nothing) and `thunderstorms` (thunder alone
    /// is not rain; a storm with rain is caught by its report text, see `isPrecipitation`).
    static let precipitationKinds: Set<String> = [
        "rain", "drizzle", "snow", "snow_grains", "ice_pellets", "hail", "snow_pellets", "unknown",
        "unknown_precipitation", "small_hail", "rain_showers", "snow_showers", "freezing_rain", "freezing_drizzle",
    ]
    /// The two names for unknown precipitation, which is counted more carefully than the rest.
    static let unknownPrecipitationKinds: Set<String> = ["unknown", "unknown_precipitation"]
    /// `modifier` values for something the wind lifted off the ground: blowing snow, drifting snow.
    static let windLiftedModifiers: Set<String> = ["blowing", "low_drifting"]

    /// Whether one `presentWeather` entry means precipitation falling at the station.
    ///
    /// 1. Never when the entry is in the vicinity, or its modifier is blowing or drifting.
    /// 2. When the entry carries its METAR text (`rawString`) and that reads as present-weather groups, the
    ///    text decides, by `METARWeatherGroup.isPrecipitating`. That keeps `TSRA` wet however the API names it,
    ///    and keeps a bare `TS`, `IC`, `FZFG`, `BLSN` and `VCSH` dry.
    /// 3. Otherwise the `weather` name decides, by `precipitationKinds`. Unknown precipitation counts here only
    ///    when there is no report text at all: text that is there and can't be read, next to a weather the API
    ///    calls unknown, is too little to call an hour wet.
    static func isPrecipitation(_ entry: Raw.Weather) -> Bool {
        if entry.inVicinity == true { return false }
        if let modifier = entry.modifier?.lowercased(), windLiftedModifiers.contains(modifier) { return false }
        let text = (entry.rawString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = text.split(whereSeparator: \.isWhitespace).compactMap { METARWeatherGroup(String($0)) }
        if !groups.isEmpty { return groups.contains(where: \.isPrecipitating) }
        guard let kind = entry.weather?.lowercased(), precipitationKinds.contains(kind) else { return false }
        if unknownPrecipitationKinds.contains(kind) { return text.isEmpty }
        return true
    }

    /// MADIS quality-control flags that throw a value out. api.weather.gov sends one with each value as
    /// `qualityControl` (its OpenAPI document lists `Z C S V X Q G B T`, checked December 2026; the meanings
    /// are MADIS's):
    ///
    /// - `X`: rejected, failed the validity (range) check.
    /// - `Q`: questioned, passed that check and failed the check against the station's own last hours or
    ///   against its neighbours.
    /// - `B`: called bad by a person.
    ///
    /// Everything else is kept: `V` verified, `S` screened, `C` coarse pass, `G` called good by a person,
    /// `Z` not checked yet (every 5-minute reading starts as `Z`), `T` (the air temperature passed), no flag
    /// at all, and a letter this list has never seen. A new letter must not silently end all checking.
    static let rejectedQualityFlags: Set<String> = ["X", "Q", "B"]

    /// Whether a value with this quality-control flag may be used as truth.
    public static func passesQualityControl(_ flag: String?) -> Bool {
        guard let flag = flag?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !flag.isEmpty else { return true }
        return !rejectedQualityFlags.contains(flag)
    }

    /// Oldest first. Wind in m/s or knots is converted to km/h. A temperature, wind or hourly amount that
    /// quality control threw out (`rejectedQualityFlags`) is read as missing; the reading keeps its other
    /// values. Each reading carries the station it names.
    public static func decode(_ data: Data) throws -> [StationObservation] {
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        return raw.features.compactMap { f -> StationObservation? in
            let p = f.properties
            guard let time = NWSDate.parse(p.timestamp) else { return nil }
            var wind = p.windSpeed?.accepted
            if let w = wind, let unit = p.windSpeed?.unitCode {
                if unit.hasSuffix("m_s-1") { wind = w * 3.6 } else if unit.hasSuffix("kn") || unit.hasSuffix("knot") { wind = w * 1.852 }
            }
            let precipitating = (p.presentWeather ?? []).contains(where: isPrecipitation)
            return StationObservation(time: time, temperatureC: p.temperature?.accepted, windKmh: wind,
                                      precipLastHourMM: p.precipitationLastHour?.accepted, precipitating: precipitating,
                                      stationID: p.stationID)
        }
        .sorted { $0.time < $1.time }
    }

    struct GridpointStation {
        var id: String
        var name: String?
        var provider: String?
        var coordinate: Coordinate?
    }

    /// First station id on a gridpoint `/stations` list, whatever its network. Never truth: see
    /// `verificationStation`.
    public static func firstStation(_ data: Data) throws -> (id: String, name: String?)? {
        let list = try gridpointStations(data)
        return list.first.map { ($0.id, $0.name) }
    }

    /// A truth station is never further than this from the place it checks. The same 50 km a METAR station
    /// abroad is held to (`METARClient.maxStationDistanceKm`). The list of a remote gridpoint can open with an
    /// airport a valley or a mountain range away, and the nearest one used to be taken however far it was.
    /// Learning asks for more: 25 km and 100 m (`BiasCorrection.sitingPasses`).
    public static let maxVerificationStationKm = METARClient.maxStationDistanceKm

    /// The official station a place's forecasts are checked against, or nil when the list has none.
    ///
    /// 1. The nearest ASOS airport within `maxVerificationStationKm` (great-circle to `point`). An ASOS
    ///    airport has an ICAO-style METAR id, an NWS provider of `ASOS` / `ASOS-…`, and an airport name.
    /// 2. With no such airport, the nearest other airport that reports METARs (`isAviationStation`: AWOS and
    ///    the like), under the same cap.
    /// 3. With neither, nil. The first entry of the list used to stand in, whatever network it belonged to
    ///    (a river gauge, a fire-weather mast, a backyard station). A place with no official station has no
    ///    truth: its forecasts go unchecked and its weights stay as shipped.
    ///
    /// `preferred` is the station the city's checked pairs already use (`TruthStation`). When it is one of the
    /// stations rule 1 or 2 could pick, it is picked, so a Mac choosing a station again joins the others
    /// instead of starting a second series.
    ///
    /// Without `point`, or when no candidate has coordinates, distance can't be measured and the list's own
    /// order (nearest the gridpoint first) decides.
    public static func verificationStation(_ data: Data, near point: Coordinate?,
                                           preferring preferred: String? = nil) throws -> (id: String, name: String?)? {
        let list = try gridpointStations(data)
        let asos = candidates(list.filter { isASOSAirport($0) }, near: point)
        let others = candidates(list.filter { isAviationStation($0) && !isASOSAirport($0) }, near: point)
        if let preferred = TruthStation.normalized(preferred),
           let match = (asos + others).first(where: { $0.id.uppercased() == preferred }) {
            return (match.id, match.name)
        }
        guard let chosen = asos.first ?? others.first else { return nil }
        return (chosen.id, chosen.name)
    }

    /// `stations` nearest first and inside the distance cap. In list order when distance can't be measured.
    static func candidates(_ stations: [GridpointStation], near point: Coordinate?) -> [GridpointStation] {
        guard let point else { return stations }
        let located = stations.compactMap { station -> (station: GridpointStation, km: Double)? in
            guard let c = station.coordinate else { return nil }
            return (station, NexradStation.distanceKm(point, c))
        }
        guard !located.isEmpty else { return stations }
        // A stable order: two stations at the same distance stay in list order.
        return located.enumerated()
            .filter { $0.element.km <= maxVerificationStationKm }
            .sorted { a, b in a.element.km != b.element.km ? a.element.km < b.element.km : a.offset < b.offset }
            .map(\.element.station)
    }

    /// Four characters, a letter first (`KLGA`, `PAFA`, `K12N`): the shape of every id an airport reports
    /// METARs under. HADS, RAWS and CWOP ids (`SFOC1`, `FHMC1`) are longer.
    public static func hasICAOStyleID(_ id: String) -> Bool {
        id.uppercased().range(of: "^[A-Z][A-Z0-9]{3}$", options: .regularExpression) != nil
    }

    /// ICAO-style METAR id (`KNYC`, `KLGA`, `K12N`) whose NWS `provider` is ASOS and whose name is an airport.
    /// Central Park (`KNYC`, ASOS, not an airport) and HADS/RAWS ids (`SFOC1`) do not qualify.
    public static func isASOSAirport(id: String, provider: String?, name: String?) -> Bool {
        guard hasICAOStyleID(id) else { return false }
        let prov = (provider ?? "").uppercased()
        guard prov == "ASOS" || prov.hasPrefix("ASOS-") || prov.hasPrefix("ASOS ") else { return false }
        return isAirportName(name ?? "")
    }

    static func isASOSAirport(_ station: GridpointStation) -> Bool {
        isASOSAirport(id: station.id, provider: station.provider, name: station.name)
    }

    /// An airport that reports METARs, ASOS or not: an ICAO-style id, an airport name, and a provider that is
    /// ASOS, an AWOS (`NonFedAWOS`), or the API's label for other METAR sites (`OTHER-MTR`). Those are the
    /// provider names api.weather.gov sent in December 2026. HADS, RAWS, CWOP and road-weather stations have
    /// other providers and other ids.
    public static func isAviationStation(id: String, provider: String?, name: String?) -> Bool {
        guard hasICAOStyleID(id) else { return false }
        let prov = (provider ?? "").uppercased()
        guard prov == "ASOS" || prov.hasPrefix("ASOS-") || prov.hasPrefix("ASOS ") || prov.contains("AWOS")
                || prov == "OTHER-MTR" else { return false }
        return isAirportName(name ?? "")
    }

    static func isAviationStation(_ station: GridpointStation) -> Bool {
        isAviationStation(id: station.id, provider: station.provider, name: station.name)
    }

    /// Airport wording used by api.weather.gov station names (plus naval air stations and airparks).
    static func isAirportName(_ name: String) -> Bool {
        let n = name.lowercased()
        let phrases = ["airport", "airpark", "airfield", "air field", "air force", "air station", "airbase", "air base", "flight"]
        if phrases.contains(where: { n.contains($0) }) { return true }
        let words = n.split { !$0.isLetter }.map(String.init)
        return words.contains("field") || words.contains("afb") || words.contains("aaf")
    }

    static func gridpointStations(_ data: Data) throws -> [GridpointStation] {
        struct List: Decodable {
            struct Geom: Decodable { var coordinates: [Double]? }
            struct F: Decodable {
                struct P: Decodable {
                    var stationIdentifier: String?
                    var name: String?
                    var provider: String?
                }
                var properties: P
                var geometry: Geom?
            }
            var features: [F]
        }
        let list = try JSONDecoder().decode(List.self, from: data)
        return list.features.compactMap { f in
            guard let id = f.properties.stationIdentifier, !id.isEmpty else { return nil }
            var coordinate: Coordinate?
            if let c = f.geometry?.coordinates, c.count >= 2 {
                coordinate = Coordinate(latitude: c[1], longitude: c[0])
            }
            return GridpointStation(id: id, name: f.properties.name, provider: f.properties.provider, coordinate: coordinate)
        }
    }
}

/// Turns raw station observations into one `ObservedHour` per forecast valid hour.
public enum ObservationAggregator {
    /// Window used for instantaneous values (temperature, wind) around the valid time.
    public static let instantTolerance: TimeInterval = 20 * 60
    /// How far past a valid hour the observations must run before that hour's rain label is final.
    ///
    /// The label reads the observations up to 10 minutes after the hour and the hourly amount up to 15 minutes
    /// after it, and stations publish some of those late. A label made the moment the hour passed was made
    /// from part of them, and it was kept: the same hour then showed up wet in one record and dry in another.
    public static let labelSettleDelay: TimeInterval = 45 * 60
    /// Readings an hour needs before it gets a rain label without a measured amount.
    public static let minReadingsPerHour = 3
    /// The same for METAR reports, which come every half hour at most stations abroad and carry no hourly
    /// amount: two of them is all such an hour ever has.
    public static let minMETARReportsPerHour = 2
    /// Two METAR reports label an hour only when they are at least this far apart. A report and a correction a
    /// few minutes later are one look at the hour, not two.
    public static let minMETARReportSpan: TimeInterval = 20 * 60

    /// True once observations that run to `latest` have settled the label of the hour ending at `validTime`.
    public static func labelIsSettled(validTime: Date, latestObservation latest: Date) -> Bool {
        latest >= validTime.addingTimeInterval(labelSettleDelay)
    }

    /// - Parameter stationID: the station the readings were asked of, for readings that don't name theirs.
    /// - Returns: nil when there are no usable observations near this hour. The hour carries the station of
    ///   the reading its temperature came from (else its wind's, else `stationID`).
    public static func observe(_ obs: [StationObservation], validTime v: Date, stationID: String? = nil) -> ObservedHour? {
        func nearest(_ value: (StationObservation) -> Double?) -> StationObservation? {
            obs.filter { abs($0.time.timeIntervalSince(v)) <= instantTolerance && value($0) != nil }
                .min { abs($0.time.timeIntervalSince(v)) < abs($1.time.timeIntervalSince(v)) }
        }
        let temperatureReading = nearest(\.temperatureC), windReading = nearest(\.windKmh)
        let t = temperatureReading?.temperatureC
        let w = windReading?.windKmh
        // Precipitation for the hour ending at v (Open-Meteo convention). A reading from a station that could
        // not tell the weather says nothing about rain either way, so it is not one of the hour's readings.
        let hour = obs.filter {
            $0.weatherObserved && $0.time > v.addingTimeInterval(-3600) && $0.time <= v.addingTimeInterval(10 * 60)
        }
        let amount = obs.filter { abs($0.time.timeIntervalSince(v)) <= 15 * 60 }.compactMap(\.precipLastHourMM).max()
        var wet: Bool?
        if hasEnoughReadings(hour) || amount != nil {
            let fraction = hour.isEmpty ? 0 : Double(hour.filter(\.precipitating).count) / Double(hour.count)
            wet = (amount ?? 0) >= ObservedHour.measurableMM || fraction >= 0.25
        }
        guard t != nil || w != nil || wet != nil else { return nil }
        let station = (temperatureReading ?? windReading)?.stationID ?? stationID
        return ObservedHour(t: t, w: w, wet: wet, p: amount, stationID: station)
    }

    /// Whether the readings inside one hour's window are enough to say it was wet or dry from present weather.
    static func hasEnoughReadings(_ hour: [StationObservation]) -> Bool {
        if hour.count >= minReadingsPerHour { return true }
        guard hour.count >= minMETARReportsPerHour, hour.allSatisfy({ $0.feed == .metarReport }),
              let first = hour.map(\.time).min(), let last = hour.map(\.time).max() else { return false }
        return last.timeIntervalSince(first) >= minMETARReportSpan
    }
}

// MARK: Accuracy PR 1 — METAR text + local-day high/low (feeds the isolated benchmark store only)

/// Parses METAR / SPECI raw text into fields used by the benchmark store. Never crashes on garbage.
public enum METARParser {
    public struct Parsed: Hashable, Sendable {
        public var temperatureC: Double?
        public var windKmh: Double?
        /// True when a present-weather group reports precipitation falling at the station. False when the
        /// report speaks of the weather and none of it is that (`CAVOK`, `NSW`, `BR`, `BLSN`, `VCSH`, a bare
        /// `TS`). Nil when it says nothing about the weather.
        public var wet: Bool?
        public var stationID: String?
        public var time: Date?
    }

    /// Words that may come before the station identifier, in either order (`METAR COR LFPG`, `COR METAR LFPG`).
    static let reportPrefixes: Set<String> = ["METAR", "SPECI", "COR"]
    /// Words that end the observation. What follows is remarks or a forecast of change (`TEMPO SHRA`,
    /// `INTER 0930/1230 SHRA` in an Australian report), which describe other times and places.
    static let observationEnds: Set<String> = ["RMK", "TEMPO", "BECMG", "NOSIG", "INTER"]
    /// What an automatic station writes where the present weather goes when it cannot tell what it is.
    static let missingWeather = "//"

    /// True for the first token past the observation: one of `observationEnds`, or a change group that starts
    /// at a time (`FM0930`).
    static func endsObservation(_ tok: String) -> Bool {
        if observationEnds.contains(tok) { return true }
        return tok.count == 6 && tok.hasPrefix("FM") && tok.dropFirst(2).allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// True when the report has `//` in place of its present weather: an automatic station with no working
    /// weather sensor. Such a report says nothing about rain, unlike a report with no weather group at all,
    /// which means there was no weather to report. Runs of more or fewer slashes belong to other groups
    /// (`////` visibility, `//////` cloud).
    public static func weatherIsMissing(_ raw: String) -> Bool {
        guard raw.contains(missingWeather) else { return false }
        for tok in raw.split(whereSeparator: { $0.isWhitespace }) {
            if endsObservation(String(tok)) { return false }
            if tok == missingWeather { return true }
        }
        return false
    }

    /// Parse one raw METAR/SPECI string. Missing / `////` / garbled fields → nil; record may still be kept.
    public static func parse(_ raw: String, reference: Date = Date()) -> Parsed {
        var out = Parsed()
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return out }
        var tokens = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // The identifier has to come off before the weather is read: read as a weather group, `VAPO` is
        // volcanic ash and dust whirls.
        while let first = tokens.first, reportPrefixes.contains(first) { tokens.removeFirst() }
        if let id = tokens.first, id.range(of: "^[A-Z][A-Z0-9]{3}$", options: .regularExpression) != nil {
            out.stationID = id
            tokens.removeFirst()
        }
        if let t = tokens.first, t.count >= 6, t.hasSuffix("Z"), let day = Int(t.prefix(2)),
           let hour = Int(t.dropFirst(2).prefix(2)), let minute = Int(t.dropFirst(4).prefix(2)),
           (0...31).contains(day), (0...23).contains(hour), (0...59).contains(minute) {
            out.time = metarTime(day: day, hour: hour, minute: minute, reference: reference)
            tokens.removeFirst()
        }
        if tokens.first == "AUTO" { tokens.removeFirst() }

        for tok in tokens {
            // Review fix: remarks and trend groups describe other times/places, not the observation.
            if endsObservation(tok) { break }
            if out.windKmh == nil, let w = parseWind(tok) { out.windKmh = w }
            if out.temperatureC == nil, let t = parseTempDew(tok) { out.temperatureC = t }
            if tok == "CAVOK" { if out.wet == nil { out.wet = false } }
            if tok == "NSW" { out.wet = false; continue }
            // Each group is read by its parts. Vicinity (`VCSH`) and recent weather (`RERA`) are groups too,
            // and like fog or blowing snow they say the weather was looked at and nothing was falling.
            if let group = METARWeatherGroup(tok) {
                if group.isPrecipitating { out.wet = true } else if out.wet == nil { out.wet = false }
            }
        }
        return out
    }

    /// True when `tok` is a present-weather group that reports precipitation falling at the station.
    /// See `METARWeatherGroup.isPrecipitating` for what does and doesn't count.
    public static func isWetToken(_ tok: String) -> Bool {
        METARWeatherGroup(tok)?.isPrecipitating ?? false
    }

    /// Wind group → mean speed in km/h. Gusts ignored. `00000KT` = 0; `VRB` direction accepted.
    public static func parseWind(_ tok: String) -> Double? {
        let u = tok.uppercased()
        let unit: Double
        let body: String
        if u.hasSuffix("KT") { unit = 1.852; body = String(u.dropLast(2)) }
        else if u.hasSuffix("MPS") { unit = 3.6; body = String(u.dropLast(3)) }
        else if u.hasSuffix("KMH") { unit = 1.0; body = String(u.dropLast(3)) }
        else { return nil }
        // dddss or VRBss, optional Ggg gust (ignored for the mean).
        let core = body.split(separator: "G", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? body
        guard core.count >= 5 else { return nil }
        let dir = String(core.prefix(3))
        let spd = String(core.dropFirst(3))
        guard dir == "VRB" || (Int(dir) != nil) else { return nil }
        guard let speed = Double(spd), speed.isFinite else { return nil }
        return speed * unit
    }

    /// `tt/dd` with `M` for negatives; `////` → nil.
    public static func parseTempDew(_ tok: String) -> Double? {
        // Review fix: only a real `tt/dd` group (two digits, optional M) — not `1/2SM`, RVR or `999/99`.
        let parts = tok.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts[0].range(of: "^M?[0-9]{2}$", options: .regularExpression) != nil,
              parts[1].isEmpty || parts[1] == "//" || parts[1].range(of: "^M?[0-9]{2}$", options: .regularExpression) != nil
        else { return nil }
        return parseTempToken(parts[0])
    }

    public static func parseTempToken(_ s: String) -> Double? {
        if s.isEmpty || s.contains("/") || s.allSatisfy({ $0 == "/" }) { return nil }
        var t = s
        var sign = 1.0
        if t.hasPrefix("M") { sign = -1; t = String(t.dropFirst()) }
        guard let v = Double(t), v.isFinite else { return nil }
        return sign * v
    }

    static func metarTime(day: Int, hour: Int, minute: Int, reference: Date) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        var c = cal.dateComponents([.year, .month, .day], from: reference)
        c.day = day; c.hour = hour; c.minute = minute; c.second = 0
        guard var d = cal.date(from: c) else { return nil }
        // METAR day-of-month can wrap relative to reference month.
        if d > reference.addingTimeInterval(2 * 86400) { d = cal.date(byAdding: .month, value: -1, to: d) ?? d }
        if d < reference.addingTimeInterval(-40 * 86400) { d = cal.date(byAdding: .month, value: 1, to: d) ?? d }
        return d
    }
}

/// Aggregates observations into a city's local-calendar-day high/low (Accuracy PR 1).
public enum LocalDayAggregator {
    /// Minimum distinct local hours with a temperature before a day can be scored.
    public static let minDistinctHours = 20
    /// Extra margin after local midnight before scoring the finished day.
    public static let endMargin: TimeInterval = 30 * 60

    public struct Window: Hashable, Sendable {
        public var start: Date
        public var end: Date
        public var localDay: Date
    }

    /// Local midnight … next local midnight for `day` in `timeZone`. Handles 23 h / 25 h DST days.
    public static func window(forDay day: Date, timeZone: TimeZone) -> Window {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        return Window(start: start, end: end, localDay: start)
    }

    /// True when the local day has fully ended (plus margin) relative to `now`.
    public static func isComplete(_ window: Window, now: Date) -> Bool {
        now >= window.end.addingTimeInterval(endMargin)
    }

    /// Distinct local hours that have at least one temperature sample (5-minute NWS / half-hourly METAR
    /// cannot inflate the count).
    public static func distinctHours(temps: [(Date, Double)], window: Window, timeZone: TimeZone) -> Set<Int> {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var hours: Set<Int> = []
        for (t, _) in temps where t >= window.start && t < window.end {
            let h = cal.component(.hour, from: t)
            hours.insert(h)
        }
        return hours
    }

    /// High/low from temperatures in the local day window. Requires ≥ `minDistinctHours` distinct hours.
    public static func extremes(temps: [(Date, Double)], day: Date, timeZone: TimeZone,
                                now: Date) -> (high: Double, low: Double, hours: Int)? {
        let w = window(forDay: day, timeZone: timeZone)
        guard isComplete(w, now: now) else { return nil }
        let inDay = temps.filter { $0.0 >= w.start && $0.0 < w.end }
        let hours = distinctHours(temps: inDay, window: w, timeZone: timeZone)
        guard hours.count >= minDistinctHours else { return nil }
        let values = inDay.map(\.1).filter(\.isFinite)
        guard let hi = values.max(), let lo = values.min() else { return nil }
        return (hi, lo, hours.count)
    }

    // MARK: Was the day wet (truth for the daily rain chance)

    /// A day's rain chance covers 6 AM to midnight, as in `ForecastBlender.blendDaily` and
    /// `raiseDailyChances`: the night before belongs to the day before.
    public static let rainDayStartHour = 6
    /// A day is called wet or dry only when at most this many of its hours have no label. That holds for a
    /// wet day too, although one wet hour is enough to know it rained: a station that reports only once an
    /// hour gets a label when it measured rain and none when it didn't, so its wet days would be counted and
    /// its dry days dropped, and every forecast of rain would look right.
    public static let maxUnlabeledHoursPerRainDay = 2

    /// What the observations say about rain in one local day's 6 AM to midnight.
    public struct RainDay: Hashable, Sendable {
        /// True when at least one hour was wet, false when none was. Nil when too many hours have no label
        /// for the day to be called either.
        public var wet: Bool?
        /// Hours that have a wet-or-dry label.
        public var labeledHours: Int
        public var wetHours: Int
        /// Hours in the window: 18, except across a daylight-saving change after 6 AM.
        public var hours: Int
    }

    /// The on-the-hour times whose hour falls inside a local day's 6 AM to midnight: 7 AM (the hour that ends
    /// then began at 6) through midnight.
    public static func rainDayHours(day: Date, timeZone: TimeZone) -> [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let w = window(forDay: day, timeZone: timeZone)
        guard let six = cal.date(bySettingHour: rainDayStartHour, minute: 0, second: 0, of: w.start) else { return [] }
        var out: [Date] = []
        var t = six.addingTimeInterval(3600)
        while t <= w.end {
            out.append(t)
            t = t.addingTimeInterval(3600)
        }
        return out
    }

    /// Labels each hour of the day's 6 AM to midnight the way a forecast hour is labelled
    /// (`ObservationAggregator.observe`) and says whether any was wet.
    ///
    /// - Returns: nil until the observations run far enough past midnight to settle the last hour, and when
    ///   the window is empty.
    public static func rainDay(_ obs: [StationObservation], day: Date, timeZone: TimeZone) -> RainDay? {
        let hours = rainDayHours(day: day, timeZone: timeZone)
        guard let last = hours.last, let latest = obs.map(\.time).max(),
              ObservationAggregator.labelIsSettled(validTime: last, latestObservation: latest) else { return nil }
        // Only the day's own readings are scanned for each hour, not the whole history.
        let from = hours[0].addingTimeInterval(-3600), to = last.addingTimeInterval(ObservationAggregator.instantTolerance)
        let inDay = obs.filter { $0.time > from && $0.time <= to }
        let labels = hours.compactMap { ObservationAggregator.observe(inDay, validTime: $0)?.wet }
        let wetHours = labels.filter { $0 }.count
        let covered = hours.count - labels.count <= maxUnlabeledHoursPerRainDay
        return RainDay(wet: covered ? wetHours > 0 : nil, labeledHours: labels.count, wetHours: wetHours,
                       hours: hours.count)
    }
}
