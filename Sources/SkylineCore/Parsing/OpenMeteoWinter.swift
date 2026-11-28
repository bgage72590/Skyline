import Foundation

/// Request C body. Dynamic `variable_model` columns, including NBM null profile temperatures.
/// Does not add `ForecastModel.nbm`.
public enum OpenMeteoWinter {
    public static func parse(_ data: Data) -> WinterRequestC? {
        guard let om = try? OpenMeteoResponse.decode(data), let hourly = om.hourly else { return nil }
        let times = (hourly["time"] ?? []).map { $0.map { Date(timeIntervalSince1970: $0) } }
        func pull(_ variable: String) -> [String: [Double?]] {
            var out: [String: [Double?]] = [:]
            let prefix = variable + "_"
            for (key, values) in hourly where key.hasPrefix(prefix) {
                let model = String(key.dropFirst(prefix.count))
                if !model.isEmpty { out[model] = values }
            }
            return out
        }
        let snow = pull("snowfall")
        let hasNBM = hourly.keys.contains { $0.contains("ncep_nbm_conus") }
        if snow["gfs_seamless"] == nil && snow["icon_seamless"] == nil && !hasNBM && pull("temperature_850hPa").isEmpty {
            return nil
        }
        return WinterRequestC(timezone: om.timezone, times: times, snow: snow,
                              t850: pull("temperature_850hPa"), t700: pull("temperature_700hPa"),
                              t500: pull("temperature_500hPa"), hasNBM: hasNBM)
    }
}
