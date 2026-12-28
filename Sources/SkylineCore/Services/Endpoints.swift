import Foundation

/// URL builders for every free API Skyline uses. None require keys.
public enum Endpoints {
    /// A (multi-model): the 13 hourly variables the blender samples across models.
    static let hourlyVarsA = "temperature_2m,apparent_temperature,precipitation_probability,precipitation,weather_code,uv_index,wind_speed_10m,relative_humidity_2m,dew_point_2m,pressure_msl,visibility,wind_gusts_10m,snowfall"
    /// A: the 7 daily variables blended across models.
    static let dailyVarsA = "temperature_2m_max,temperature_2m_min,precipitation_probability_max,precipitation_sum,snowfall_sum,wind_speed_10m_max,wind_gusts_10m_max"
    /// B (`best_match`): current block (14).
    static let currentVars = "temperature_2m,relative_humidity_2m,apparent_temperature,is_day,precipitation,weather_code,cloud_cover,pressure_msl,wind_speed_10m,wind_direction_10m,wind_gusts_10m,visibility,uv_index,dew_point_2m"
    /// B: hourly columns read only from best_match.
    static let hourlyVarsB = "is_day,wind_direction_10m"
    /// B: daily columns read only from best_match (`firstValue`).
    static let dailyVarsB = "weather_code,sunrise,sunset,uv_index_max,wind_direction_10m_dominant"

    /// Multi-model half of the OM forecast pair (no current / minutely / best_match-only columns).
    public static func openMeteoForecastA(_ c: Coordinate, models: [ForecastModel]) -> URL {
        var u = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        u.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", c.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", c.longitude)),
            .init(name: "hourly", value: hourlyVarsA),
            .init(name: "daily", value: dailyVarsA),
            .init(name: "models", value: models.map(\.rawValue).joined(separator: ",")),
            .init(name: "timezone", value: "auto"),
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "forecast_days", value: "10"),
            .init(name: "wind_speed_unit", value: "kmh"),
        ]
        return u.url!
    }

    /// The models a forecast URL asks for.
    static func models(in url: URL) -> [ForecastModel] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let names = items?.first { $0.name == "models" }?.value?.split(separator: ",") ?? []
        return names.compactMap { ForecastModel(rawValue: String($0)) }
    }

    /// The same request for other models.
    static func forecast(_ url: URL, models: [ForecastModel]) -> URL {
        guard var u = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = u.queryItems else { return url }
        let names = models.map(\.rawValue).joined(separator: ",")
        u.queryItems = items.map { $0.name == "models" ? URLQueryItem(name: $0.name, value: names) : $0 }
        return u.url ?? url
    }

    /// How many 15-minute values request B asks for. The first is the quarter that has just ended (its time is
    /// the request's own quarter hour, rounded down), so 8 values end 105 minutes after that: 90 to 105 minutes
    /// ahead of the clock when fresh. `RainTiming` goes by what it gets and claims no more
    /// (`RainTiming.nowcastCoveredUntil`).
    ///
    /// Two hours would take 10 (120 to 135 minutes), and 12 to still have them when the data is 30 minutes old.
    /// Open-Meteo answers both, at the same request weight. They stay out because the list is also the hourly
    /// blend's (`ForecastBlender.blendHourly`), which leans on the nowcast for any clock hour with 3 or more of
    /// its quarters. Of 8, the hour ending 2 to 3 hours ahead never has more than 2. Of 12 it always has 3 or
    /// 4, and that hour's chance and amount would start to follow the 15-minute model at a share of 20 to 40%
    /// (10 values: 30 to 40%, in the second half of each clock hour). `NowcastCoverageTests` pins both numbers.
    public static let nowcastQuarters = 8

    /// `models=best_match` half: current, minutely_15, and the bare hourly/daily columns.
    public static func openMeteoForecastB(_ c: Coordinate) -> URL {
        var u = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        u.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", c.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", c.longitude)),
            .init(name: "current", value: currentVars),
            .init(name: "hourly", value: hourlyVarsB),
            .init(name: "daily", value: dailyVarsB),
            .init(name: "minutely_15", value: "precipitation"),
            .init(name: "forecast_minutely_15", value: String(nowcastQuarters)),
            .init(name: "models", value: ForecastModel.bestMatch.rawValue),
            .init(name: "timezone", value: "auto"),
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "forecast_days", value: "10"),
            .init(name: "wind_speed_unit", value: "kmh"),
        ]
        return u.url!
    }

    public static func openMeteoAirQuality(_ c: Coordinate) -> URL {
        var u = URLComponents(string: "https://air-quality-api.open-meteo.com/v1/air-quality")!
        u.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", c.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", c.longitude)),
            .init(name: "current", value: "us_aqi,pm2_5,pm10,ozone"),
            .init(name: "hourly", value: "us_aqi"),
            .init(name: "forecast_days", value: "2"),
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "timezone", value: "auto"),
        ]
        return u.url!
    }

    public static func geocoding(_ query: String, count: Int = 8) -> URL {
        var u = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        u.queryItems = [
            .init(name: "name", value: query),
            .init(name: "count", value: String(count)),
            .init(name: "language", value: "en"),
            .init(name: "format", value: "json"),
        ]
        return u.url!
    }

    public static func nwsPoint(_ c: Coordinate) -> URL {
        URL(string: String(format: "https://api.weather.gov/points/%.4f,%.4f", c.latitude, c.longitude))!
    }

    /// Forecast-zone metadata incl. its outline geometry (e.g. https://api.weather.gov/zones/forecast/NYZ072).
    public static func nwsZone(_ url: URL) -> URL? {
        guard url.host == "api.weather.gov" else { return nil }
        return url
    }

    public static func nwsAlerts(_ c: Coordinate) -> URL {
        URL(string: String(format: "https://api.weather.gov/alerts/active?point=%.4f,%.4f", c.latitude, c.longitude))!
    }

    /// Latest Area Forecast Discussions issued by an NWS office (e.g. "OKX").
    public static func nwsAFDList(office: String) -> URL? {
        guard office.count <= 4, office.allSatisfy({ $0.isLetter && $0.isASCII }) else { return nil }
        return URL(string: "https://api.weather.gov/products/types/AFD/locations/\(office.uppercased())")
    }

    /// One NWS text product by id.
    public static func nwsProduct(id: String) -> URL? {
        guard !id.isEmpty, id.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
        return URL(string: "https://api.weather.gov/products/\(id)")
    }

    /// SPC categorical convective outlook (GeoJSON), day 1 or 2.
    public static func spcOutlook(day: Int) -> URL {
        URL(string: "https://www.spc.noaa.gov/products/outlook/day\(day)otlk_cat.lyr.geojson")!
    }
    /// Run time of the newest HRRR on IEM (future radar; REFP precip-type product).
    public static let iemHRRRLatest = URL(string: "https://mesonet.agron.iastate.edu/data/gis/images/4326/hrrr/refp_0000.json")!

    public static let rainViewerMaps = URL(string: "https://api.rainviewer.com/public/weather-maps.json")!
    public static let iemLatest = URL(string: "https://mesonet.agron.iastate.edu/data/gis/images/4326/USCOMP/n0q_0.json")!
    /// Newest MRMS lowest-altitude composite reflectivity (QC mask for NEXRAD tiles, RadarQC).
    public static let iemLCRefLatest = URL(string: "https://mesonet.agron.iastate.edu/data/gis/images/4326/mrms/lcref.json")!
    /// Latest NEXRAD storm attributes (GeoJSON) for storm-motion arrows.
    public static let iemNexradAttr = URL(string: "https://mesonet.agron.iastate.edu/geojson/nexrad_attr.py")!

    // MARK: Accuracy PR 1 (measurement only)

    /// Request C: pressure-level temperatures plus model snowfall. NBM is added only inside the lower 48.
    /// The column names stay dynamic; NBM is not a `ForecastModel` case.
    public static func openMeteoWinter(_ c: Coordinate, inCONUS: Bool) -> URL {
        var u = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        let models = inCONUS
            ? "gfs_seamless,icon_seamless,ecmwf_ifs025,ncep_nbm_conus"
            : "gfs_seamless,icon_seamless,ecmwf_ifs025"
        u.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", c.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", c.longitude)),
            .init(name: "hourly", value: "snowfall,temperature_850hPa,temperature_700hPa,temperature_500hPa"),
            .init(name: "models", value: models),
            .init(name: "timezone", value: "auto"),
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "forecast_days", value: "5"),
        ]
        return u.url!
    }

    // MARK: Shadow records (measurement only)

    /// NOAA's National Blend of Models, by its Open-Meteo name. Not a `ForecastModel` on purpose: those are the
    /// models of request A, which is retried with fewer of them when Open-Meteo refuses one
    /// (`ForecastModel.smallerRequests`), and every one of them is blended. This one is asked for on its own and
    /// only written down (`ShadowRainLogger`).
    public static let nbmModel = "ncep_nbm_conus"
    /// How far ahead the shadow request asks. The first two days are where the NBM is hourly.
    public static let nbmChanceHours = 48

    /// The NBM's hourly chance of precipitation, in a request of its own: one variable of one model, so it costs
    /// the least a request can, and nothing the forecast needs depends on its answer. Nil outside the lower 48,
    /// where the model has no data and Open-Meteo answers 400.
    public static func openMeteoNBMChance(_ c: Coordinate) -> URL? {
        guard c.isInCONUS else { return nil }
        var u = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        u.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", c.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", c.longitude)),
            .init(name: "hourly", value: "precipitation_probability"),
            .init(name: "models", value: nbmModel),
            .init(name: "forecast_hours", value: String(nbmChanceHours)),
            .init(name: "timezone", value: "GMT"),
            .init(name: "timeformat", value: "unixtime"),
        ]
        return u.url
    }

    /// One local day of IEM daily climate. `station` is the id IEM expects (PHL, or PAFA for Alaska).
    public static func iemDaily(station: String, network: String, date: String) -> URL? {
        guard date.count == 10, station.allSatisfy({ $0.isLetter || $0.isNumber }), network.allSatisfy({ $0.isLetter || $0 == "_" }) else { return nil }
        var u = URLComponents(string: "https://mesonet.agron.iastate.edu/api/1/daily.json")!
        u.queryItems = [
            .init(name: "station", value: station),
            .init(name: "network", value: network),
            .init(name: "date", value: date),
        ]
        return u.url
    }

    /// Station metadata used to find the `_ASOS` network. Cached by the collector per station.
    /// The id is part of the path (`/api/1/station/PANC.json`): the older `/api/1/stations?station=` form
    /// answers 404 for every id. An id IEM doesn't know is a 404 here as well.
    public static func iemStation(_ id: String) -> URL? {
        guard id.allSatisfy({ $0.isLetter || $0.isNumber }), !id.isEmpty else { return nil }
        return URL(string: "https://mesonet.agron.iastate.edu/api/1/station/\(id).json")
    }

    /// Batched METARs from aviationweather.gov. `ids` is a comma-separated ICAO list (≤ 400).
    /// Winter observations call this with `hours: 36`.
    ///
    /// `hours` is sent as a whole number: AWC answers 400 "Invalid value for hours" to `hours=6.0`. A
    /// fraction is rounded up, so the window is never shorter than the one asked for.
    public static func awcMetar(ids: [String], hours: Double = 3) -> URL {
        var u = URLComponents(string: "https://aviationweather.gov/api/data/metar")!
        u.queryItems = [
            .init(name: "ids", value: ids.joined(separator: ",")),
            .init(name: "format", value: "json"),
            .init(name: "hours", value: String(awcWholeHours(hours))),
        ]
        return u.url!
    }

    /// At least one hour, and one hour for a value that is not a number. Capped at 30 days, far past
    /// anything AWC keeps, so the conversion can't overflow.
    static func awcWholeHours(_ hours: Double) -> Int {
        guard hours.isFinite, hours > 1 else { return 1 }
        return Int(min(hours, 24 * 30).rounded(.up))
    }

    /// Station metadata by ICAO ids.
    public static func awcStationInfo(ids: [String]) -> URL {
        var u = URLComponents(string: "https://aviationweather.gov/api/data/stationinfo")!
        u.queryItems = [
            .init(name: "ids", value: ids.joined(separator: ",")),
            .init(name: "format", value: "json"),
        ]
        return u.url!
    }

    /// Station metadata in a bounding box (degrees). Used to pick the nearest METAR within 50 km.
    public static func awcStationInfo(bbox minLat: Double, _ minLon: Double, _ maxLat: Double, _ maxLon: Double) -> URL {
        var u = URLComponents(string: "https://aviationweather.gov/api/data/stationinfo")!
        u.queryItems = [
            .init(name: "bbox", value: String(format: "%.4f,%.4f,%.4f,%.4f", minLat, minLon, maxLat, maxLon)),
            .init(name: "format", value: "json"),
        ]
        return u.url!
    }

    /// MET Norway Locationforecast 2.0 compact. Coordinates at most 4 decimals (MET ToS).
    public static func metNorwayCompact(_ c: Coordinate) -> URL {
        let r = c.rounded
        var u = URLComponents(string: "https://api.met.no/weatherapi/locationforecast/2.0/compact")!
        u.queryItems = [
            .init(name: "lat", value: String(format: "%.4f", r.latitude)),
            .init(name: "lon", value: String(format: "%.4f", r.longitude)),
        ]
        return u.url!
    }
}
