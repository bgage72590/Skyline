import Foundation

/// `pt=<slot>` on observed CONUS NEXRAD frames. The slot is the frame time floored to an even UTC minute.
/// RainViewer, HRRR, rainfall totals, and Alaska / Hawaii / Puerto Rico / Guam sites are never tagged.
public enum RadarPrecipTag {
    public static let defaultsKey = "radarPrecipType.v1"
    public static let launchArgument = "SkylinePrecipType"
    public static let toggleTitle = "Precipitation type (rain / snow / hail)"
    public static let toggleHelp = "Colours snow blue and hail pink using NOAA MRMS. Rain keeps the usual colours. Freezing rain and sleet aren't identified."
    public static let legendCaption = "Snow and hail: NOAA MRMS"
    public static let caveat = "Freezing rain and sleet aren't identified."
    public static let snowLabel = "Snow"
    public static let hailLabel = "Hail"

    /// Five stops across the snow ramp the map paints (`RadarPalette.snow`, light to heavy snow), and
    /// one hail swatch, for the legend row.
    public static let legendSnow: [(UInt8, UInt8, UInt8)] = RadarPalette.legendColors(RadarPalette.snow, count: 5, range: 5...35)
    public static let legendHail: (UInt8, UInt8, UInt8) = PrecipTypeRecolor.hailTable[14]

    /// `nil` stored value is on. `forcedOff` (`-SkylinePrecipType NO`) wins and is not written back.
    public static func isEnabled(stored: Bool?, forcedOff: Bool) -> Bool {
        forcedOff ? false : (stored ?? true)
    }

    public static func slotDate(_ time: Date) -> Date {
        let step = 120.0
        let floored = (time.timeIntervalSince1970 / step).rounded(.down) * step
        return Date(timeIntervalSince1970: floored)
    }

    public static func slotString(_ date: Date) -> String {
        let c = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d%02d%02d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }

    /// `yyyyMMddHHmm` on an even minute. Anything else is not a slot.
    public static func date(fromSlot raw: String) -> Date? {
        guard raw.count == 12, raw.allSatisfy(\.isNumber) else { return nil }
        guard let year = Int(raw.prefix(4)),
              let month = Int(raw.dropFirst(4).prefix(2)),
              let day = Int(raw.dropFirst(6).prefix(2)),
              let hour = Int(raw.dropFirst(8).prefix(2)),
              let minute = Int(raw.dropFirst(10).prefix(2)),
              (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(hour), (0...59).contains(minute), minute % 2 == 0 else { return nil }
        var parts = DateComponents()
        parts.calendar = utcCalendar
        parts.timeZone = utcCalendar.timeZone
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        return utcCalendar.date(from: parts)
    }

    public static func slot(in url: URL) -> Date? {
        let (_, params) = RadarQC.fragment(url)
        guard let raw = params["pt"] else { return nil }
        return date(fromSlot: raw)
    }

    /// Adds `pt=` (always last) or strips it. Idempotent. Does not change `time` or `isForecast`.
    public static func apply(_ frames: [RadarFrame], on: Bool) -> [RadarFrame] {
        frames.map { frame in
            let bare = removingTag(frame.urlTemplate)
            let next = on && eligible(frame) ? appending(bare, "pt=\(slotString(slotDate(frame.time)))") : bare
            guard next != frame.urlTemplate else { return frame }
            var copy = frame
            copy.urlTemplate = next
            return copy
        }
    }

    /// What `loadFrames` does: compare without `pt=` (so the newest-scan prefix check still holds),
    /// then put `pt=` back on an upgrade or a reset. `.unchanged` leaves the caller's frames alone.
    public static func framesAfterIndexUpdate(current: [RadarFrame], fetched: [RadarFrame], on: Bool,
                                              q: Double, index: Int, isPlaying: Bool) -> RadarIndexUpdate {
        let bare = apply(current, on: false)
        switch RadarSmoothing.indexUpdate(current: bare, fetched: fetched, q: q, index: index, isPlaying: isPlaying) {
        case .unchanged:
            return .unchanged
        case .upgrade(let next):
            return .upgrade(frames: apply(next, on: on))
        case .reset(let next, let newIndex):
            return .reset(frames: apply(next, on: on), index: newIndex)
        }
    }

    static func eligible(_ frame: RadarFrame) -> Bool {
        guard !frame.isForecast, frame.urlTemplate.contains("ridge::"), !frame.urlTemplate.contains("hrrr::") else { return false }
        for token in outsideSiteTokens where frame.urlTemplate.contains(token) { return false }
        return true
    }

    private static let outsideSiteTokens: [String] = NexradStation.all.compactMap { station in
        let state = station.state.trimmingCharacters(in: .whitespaces)
        guard ["AK", "HI", "PR", "GU"].contains(state) else { return nil }
        return "ridge::\(station.id)-"
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static func removingTag(_ template: String) -> String {
        guard let hash = template.firstIndex(of: "#") else { return template }
        let base = String(template[..<hash])
        let fragment = template[template.index(after: hash)...]
        var kept: [String] = []
        for part in fragment.split(separator: "&", omittingEmptySubsequences: false) {
            let piece = String(part)
            if piece == "pt" || piece.hasPrefix("pt=") { continue }
            kept.append(piece)
        }
        guard !kept.isEmpty else { return base }
        return base + "#" + kept.joined(separator: "&")
    }

    private static func appending(_ template: String, _ piece: String) -> String {
        template.contains("#") ? template + "&" + piece : template + "#" + piece
    }
}
