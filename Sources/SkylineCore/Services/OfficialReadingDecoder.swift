import Foundation

/// Reads a station's whole reply into `OfficialReading`s for the display anchor.
///
/// The scoring parsers (`NWSObservationParser.decode`, `METARClient.decodeMetars`) keep what scoring needs:
/// a temperature, a wind and the weather. The same reply also carries the gust, the wind's direction, the
/// dew point, the humidity, the pressure and the visibility, and those used to be dropped. This reads them,
/// for what is shown only: nothing here returns a type scoring can take.
///
/// Every value is converted to the units the forecast uses (°C, km/h, hPa, metres), checked against what the
/// instrument can measure, and left nil otherwise. A reading with no usable temperature is skipped: the
/// temperature is what the anchor needs first.
public enum OfficialReadingDecoder {
    // MARK: api.weather.gov

    /// One measured value with its unit and MADIS quality flag. Read leniently: an unexpected type is nil.
    struct Quantity: Decodable {
        var value: Double?
        var unitCode: String?
        var qualityControl: String?

        enum CodingKeys: String, CodingKey { case value, unitCode, qualityControl }

        init(from decoder: Decoder) throws {
            guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
            value = try? c.decodeIfPresent(Double.self, forKey: .value)
            unitCode = try? c.decodeIfPresent(String.self, forKey: .unitCode)
            qualityControl = try? c.decodeIfPresent(String.self, forKey: .qualityControl)
        }

        /// The value, unless it isn't a number or quality control threw it out (`X`, `Q`, `B`).
        var accepted: Double? {
            guard let value, value.isFinite, NWSObservationParser.passesQualityControl(qualityControl) else { return nil }
            return value
        }

        /// The unit's name without its namespace, lower case: `wmoUnit:km_h-1` is `km_h-1`.
        var unit: String {
            (unitCode ?? "").split(separator: ":").last.map { $0.lowercased() } ?? ""
        }
    }

    struct NWSReply: Decodable {
        struct Properties: Decodable {
            var timestamp: String?
            var temperature: Quantity?
            var dewpoint: Quantity?
            var windSpeed: Quantity?
            var windGust: Quantity?
            var windDirection: Quantity?
            var relativeHumidity: Quantity?
            var seaLevelPressure: Quantity?
            var barometricPressure: Quantity?
            var visibility: Quantity?

            enum CodingKeys: String, CodingKey {
                case timestamp, temperature, dewpoint, windSpeed, windGust, windDirection, relativeHumidity
                case seaLevelPressure, barometricPressure, visibility
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                timestamp = try? c.decodeIfPresent(String.self, forKey: .timestamp)
                temperature = try? c.decodeIfPresent(Quantity.self, forKey: .temperature)
                dewpoint = try? c.decodeIfPresent(Quantity.self, forKey: .dewpoint)
                windSpeed = try? c.decodeIfPresent(Quantity.self, forKey: .windSpeed)
                windGust = try? c.decodeIfPresent(Quantity.self, forKey: .windGust)
                windDirection = try? c.decodeIfPresent(Quantity.self, forKey: .windDirection)
                relativeHumidity = try? c.decodeIfPresent(Quantity.self, forKey: .relativeHumidity)
                seaLevelPressure = try? c.decodeIfPresent(Quantity.self, forKey: .seaLevelPressure)
                barometricPressure = try? c.decodeIfPresent(Quantity.self, forKey: .barometricPressure)
                visibility = try? c.decodeIfPresent(Quantity.self, forKey: .visibility)
            }
        }
        struct Feature: Decodable { var properties: Properties }
        var features: [Feature]
    }

    /// `/stations/{id}/observations` GeoJSON, oldest first. Throws only when the reply isn't that at all.
    public static func nwsReadings(_ data: Data) throws -> [OfficialReading] {
        let reply = try JSONDecoder().decode(NWSReply.self, from: data)
        return reply.features.compactMap { feature -> OfficialReading? in
            let p = feature.properties
            guard let stamp = p.timestamp, let time = NWSDate.parse(stamp),
                  let temperature = celsius(p.temperature), ObservationAnchor.isPlausible(temperature) else { return nil }
            return reading(time: time, temperatureC: temperature,
                           windKmh: kmh(p.windSpeed), gustKmh: kmh(p.windGust),
                           direction: p.windDirection?.accepted,
                           humidity: p.relativeHumidity?.accepted, dewPointC: celsius(p.dewpoint),
                           pressureHPa: hPa(p.seaLevelPressure), altimeterHPa: hPa(p.barometricPressure),
                           visibilityM: metres(p.visibility))
        }
        .sorted { $0.time < $1.time }
    }

    /// °C. The API sends `degC`; `degF` and `K` are converted, and an unknown unit is not guessed at.
    static func celsius(_ quantity: Quantity?) -> Double? {
        guard let quantity, let value = quantity.accepted else { return nil }
        switch quantity.unit {
        case "degc", "": return value
        case "degf": return (value - 32) * 5 / 9
        case "k": return value - 273.15
        default: return nil
        }
    }

    /// km/h. The API sends `km_h-1`; metres a second and knots are converted.
    static func kmh(_ quantity: Quantity?) -> Double? {
        guard let quantity, let value = quantity.accepted else { return nil }
        let unit = quantity.unit
        if unit.hasSuffix("km_h-1") || unit.isEmpty { return value }
        if unit.hasSuffix("m_s-1") { return value * 3.6 }
        if unit.hasSuffix("kn") || unit.hasSuffix("knot") || unit.hasSuffix("kt") { return value * 1.852 }
        if unit.hasSuffix("mi_h-1") { return value * 1.609_344 }
        return nil
    }

    /// hPa. The API sends pascals.
    static func hPa(_ quantity: Quantity?) -> Double? {
        guard let quantity, let value = quantity.accepted else { return nil }
        switch quantity.unit {
        case "pa", "": return value / 100
        case "hpa", "mbar", "mb": return value
        case "kpa": return value * 10
        default: return nil
        }
    }

    /// Metres. The API sends metres.
    static func metres(_ quantity: Quantity?) -> Double? {
        guard let quantity, let value = quantity.accepted else { return nil }
        switch quantity.unit {
        case "m", "": return value
        case "km": return value * 1000
        case "mi", "[mi_us]", "[mi_i]": return value * 1609.344
        default: return nil
        }
    }

    // MARK: aviationweather.gov

    /// A number the feed may send as a number or as text (`"10+"`, `"VRB"`).
    struct Loose: Decodable {
        var number: Double?
        var text: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let d = try? c.decode(Double.self) {
                number = d.isFinite ? d : nil
            } else if let s = try? c.decode(String.self) {
                text = s
                number = Double(s.trimmingCharacters(in: CharacterSet(charactersIn: "+ ")))
            }
        }
    }

    struct MetarRow: Decodable {
        var icaoId: String?
        var obsTime: Loose?
        var reportTime: String?
        var rawOb: String?
        var temp: Loose?
        var dewp: Loose?
        var wdir: Loose?
        var wspd: Loose?
        var wgst: Loose?
        var visib: Loose?
        var altim: Loose?
        var slp: Loose?

        enum CodingKeys: String, CodingKey {
            case icaoId, obsTime, reportTime, rawOb, temp, dewp, wdir, wspd, wgst, visib, altim, slp
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            icaoId = try? c.decodeIfPresent(String.self, forKey: .icaoId)
            obsTime = try? c.decodeIfPresent(Loose.self, forKey: .obsTime)
            reportTime = try? c.decodeIfPresent(String.self, forKey: .reportTime)
            rawOb = try? c.decodeIfPresent(String.self, forKey: .rawOb)
            temp = try? c.decodeIfPresent(Loose.self, forKey: .temp)
            dewp = try? c.decodeIfPresent(Loose.self, forKey: .dewp)
            wdir = try? c.decodeIfPresent(Loose.self, forKey: .wdir)
            wspd = try? c.decodeIfPresent(Loose.self, forKey: .wspd)
            wgst = try? c.decodeIfPresent(Loose.self, forKey: .wgst)
            visib = try? c.decodeIfPresent(Loose.self, forKey: .visib)
            altim = try? c.decodeIfPresent(Loose.self, forKey: .altim)
            slp = try? c.decodeIfPresent(Loose.self, forKey: .slp)
        }
    }

    /// AWC METAR JSON for one station, oldest first. Rows for another station are left out. An empty or
    /// unreadable body is no readings.
    ///
    /// The feed's own fields are in °C, knots, statute miles and hPa. The temperature and wind come from the
    /// report text when it parses, as scoring reads them (`METARParser`), so both see the same numbers.
    public static func metarReadings(_ data: Data, station: String, reference: Date) -> [OfficialReading] {
        guard !data.isEmpty, let rows = try? JSONDecoder().decode([MetarRow].self, from: data) else { return [] }
        var byMinute: [Int: OfficialReading] = [:]
        for row in rows {
            let raw = row.rawOb ?? ""
            let parsed = METARParser.parse(raw, reference: reference)
            let id = (row.icaoId ?? parsed.stationID ?? "").uppercased()
            guard id == station.uppercased() else { continue }
            guard let time = metarTime(row) ?? parsed.time,
                  let temperature = parsed.temperatureC ?? row.temp?.number,
                  ObservationAnchor.isPlausible(temperature) else { continue }
            // Statute miles. `10+` and `6+` (a METAR's 9999) say "at least".
            var visibility: Double?
            if let miles = row.visib?.number, miles.isFinite, miles >= 0 {
                let atLeast = row.visib?.text?.contains("+") == true
                visibility = atLeast ? ObservedConditions.visibilityAtLeastM : miles * 1609.344
            }
            let made = reading(time: time, temperatureC: temperature,
                               windKmh: parsed.windKmh ?? row.wspd?.number.map { $0 * 1.852 },
                               gustKmh: row.wgst?.number.map { $0 * 1.852 },
                               direction: row.wdir?.number,
                               humidity: nil, dewPointC: row.dewp?.number,
                               pressureHPa: row.slp?.number, altimeterHPa: row.altim?.number,
                               visibilityM: visibility)
            // A METAR and a SPECI in the same minute: the first one stays, as in scoring.
            let minute = Int(time.timeIntervalSince1970 / 60)
            if byMinute[minute] == nil { byMinute[minute] = made }
        }
        return byMinute.values.sorted { $0.time < $1.time }
    }

    private static func metarTime(_ row: MetarRow) -> Date? {
        if let seconds = row.obsTime?.number {
            return Date(timeIntervalSince1970: seconds > 1e12 ? seconds / 1000 : seconds)
        }
        if let text = row.obsTime?.text ?? row.reportTime { return NWSDate.parse(text) ?? ISO8601DateFormatter().date(from: text) }
        return nil
    }

    // MARK: Guardrails

    /// One reading from values already in the forecast's units. Each is kept only inside its plausible range.
    /// The gust is never below the wind, the dew point never above the temperature, and a humidity is worked
    /// out from the two when the station sent none.
    static func reading(time: Date, temperatureC: Double, windKmh: Double?, gustKmh: Double?, direction: Double?,
                        humidity: Double?, dewPointC: Double?, pressureHPa: Double?, altimeterHPa: Double?,
                        visibilityM: Double?) -> OfficialReading {
        func tenth(_ value: Double?) -> Double? { value.map { ($0 * 10).rounded() / 10 } }
        let wind = ObservedConditions.plausible(windKmh, ObservedConditions.plausibleWindKmh)
        var gust = ObservedConditions.plausible(gustKmh, ObservedConditions.plausibleGustKmh)
        // A gust with no wind beside it can't be checked against one, and one below the wind is the wind.
        if let known = gust { gust = wind.map { max(known, $0) } }
        var heading: Double?
        if let direction, direction.isFinite, (0...360).contains(direction), (wind ?? 0) > 0 {
            heading = direction == 360 ? 0 : direction
        }
        // A dew point a little above the temperature is rounding: saturated. Further above is a fault.
        var dew = ObservedConditions.plausible(dewPointC, ObservedConditions.plausibleDewPointC)
        if let known = dew { dew = known <= temperatureC + 1 ? min(known, temperatureC) : nil }
        var relative = humidity.flatMap { $0.isFinite && (0...105).contains($0) ? min($0, 100) : nil }
        if relative == nil, let dew { relative = Humidity.relative(temperatureC: temperatureC, dewPointC: dew) }
        var visibility = ObservedConditions.plausible(visibilityM, ObservedConditions.plausibleVisibilityM)
        if let known = visibility, known >= ObservedConditions.visibilityCeilingM {
            visibility = ObservedConditions.visibilityAtLeastM
        }
        return OfficialReading(time: time, temperatureC: temperatureC,
                               windKmh: tenth(wind), windGustKmh: tenth(gust), windDirection: heading?.rounded(),
                               humidity: tenth(relative), dewPointC: tenth(dew),
                               pressureHPa: tenth(ObservedConditions.plausible(pressureHPa, ObservedConditions.plausiblePressureHPa)),
                               altimeterHPa: tenth(ObservedConditions.plausible(altimeterHPa, ObservedConditions.plausiblePressureHPa)),
                               visibilityM: visibility?.rounded())
    }
}
