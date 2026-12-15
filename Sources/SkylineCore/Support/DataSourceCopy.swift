import Foundation

/// Display copy for data sources. The User-Agent string is not here and is not branched by variant.
public enum DataSourceCopy {
    public static let metNorwayCopyright = "Weather data from MET Norway (CC BY 4.0)"
    public static let metNorwaySettings = "MET Norway is a display fallback when Open-Meteo is down"
    public static let copyright = "© 2026 Brian Gage. Weather data: Open-Meteo (CC BY 4.0), NOAA/NWS, Iowa Environmental Mesonet, RainViewer. \(metNorwayCopyright)."
    public static let settingsSentence = "Forecasts blend Open-Meteo models (best match, NOAA HRRR, NOAA RRFS, ECMWF IFS, NOAA GFS, DWD ICON) with the official National Weather Service forecast in the US. Alerts from NWS. Radar from NOAA NEXRAD via Iowa Environmental Mesonet (US) and RainViewer (global). NOAA MRMS precipitation type (AWS Open Data / NCEP). Accuracy checks also use aviationweather.gov METARs. \(metNorwaySettings). All free, no API keys."
}
