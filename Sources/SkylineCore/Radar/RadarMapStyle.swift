import Foundation

/// Base map under the radar. The default is the normal dark Apple map (not the muted basemap, which
/// reads as dim at full screen brightness). Light is an explicit choice. A new key, so nothing else
/// moves when this is read or written.
public enum RadarMapStyle: String, CaseIterable, Identifiable, Sendable {
    case dark
    case light

    public static let key = "radarMapStyle.v1"
    /// Brighter dark map: standard dark basemap, not the muted emphasis.
    public static let defaultStyle = RadarMapStyle.dark

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        }
    }

    /// Stored choice, or the brighter dark map when the key is missing or not one of the two styles.
    /// Does not write.
    public static func stored(in defaults: UserDefaults = .standard) -> RadarMapStyle {
        guard let raw = defaults.string(forKey: key) else { return defaultStyle }
        return RadarMapStyle(rawValue: raw) ?? defaultStyle
    }
}
