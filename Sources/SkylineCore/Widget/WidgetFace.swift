import Foundation

// Three things the widget and the app both need to agree on (audit item 12):
//  * what "now" is, so the header and the hourly strip can't show two different temperatures;
//  * whether a new snapshot would look any different, so a refresh that changed nothing doesn't spend a reload;
//  * which city a widget shows, when it has been given one of its own.

extension WidgetSnapshot {
    /// What "now" is at `now`, for the header and for the first column of the hourly strip alike.
    ///
    /// The header used to print the snapshot's own temperature for ever, while the strip's "Now" switched to
    /// the forecast for the hour under way once the data was an hour old. With the app quit, the widget then
    /// showed two different temperatures for the same moment. Both now read this, so they move together.
    /// With no hours left to show, it is the snapshot's own reading and the footer says how old that is.
    public func nowHour(at now: Date) -> Hour {
        strip(from: now, count: 1).first
            ?? Hour(time: now, temperature: temperature, weatherCode: weatherCode, isDay: isDay)
    }

    /// Everything the widget draws from this snapshot at `now`, as it is printed: whole degrees in the chosen
    /// unit, the rain line's words, the caption under each day. Two snapshots with the same face look the same.
    public func face(at now: Date) -> WidgetFace {
        let current = nowHour(at: now)
        let stale = isStale(at: now)
        let storm = storm.flatMap {
            WinterDisplay.widgetLine($0, units: units, now: now, timeZone: timeZone,
                                     weekday: ForecastClock.weekdayLong, spokenWeekday: ForecastClock.weekdayLong,
                                     stale: stale)?.text
        }
        return WidgetFace(
            locationName: locationName,
            timeZoneIdentifier: timeZoneIdentifier,
            temperature: units.temperatureString(current.temperature),
            weatherCode: current.weatherCode,
            isDay: current.isDay,
            highLow: highLow(at: now).map { "\(units.temperatureString($0.high))/\(units.temperatureString($0.low))" },
            alert: alert(at: now),
            rainLine: WidgetFace.settled(rainLine(at: now)),
            storm: storm,
            // The age itself ("Updated 130 min ago") moves with the clock, not with the data.
            isStale: stale,
            strip: strip(from: now, count: WidgetFace.stripCount).enumerated().map { index, hour in
                WidgetFace.StripHour(
                    // "Now" has no time of its own. The rest are labelled by the hour.
                    hour: index == 0 ? nil : Int((hour.time.timeIntervalSince1970 / 3600).rounded(.down)),
                    temperature: units.temperatureString(hour.temperature), weatherCode: hour.weatherCode, isDay: hour.isDay)
            },
            days: days(from: now).map { day in
                WidgetFace.DayRow(date: day.date, weatherCode: day.weatherCode,
                                  high: units.temperatureString(day.high), low: units.temperatureString(day.low),
                                  caption: HourlyDisplay.dailyCaption(day, units: units),
                                  spokenCondition: WinterDisplay.conditionLabel(weatherCode: day.weatherCode, winter: day.winterDisplay,
                                                                                analysed: day.winterAnalysed == true),
                                  iceFromNow: day.iceFromNow == true)
            })
    }
}

/// What a widget shows at one moment. See `WidgetSnapshot.face(at:)`.
public struct WidgetFace: Equatable, Sendable {
    /// The medium and large widgets draw six columns. The small one draws none.
    public static let stripCount = 6

    public struct StripHour: Equatable, Sendable {
        public var hour: Int?
        public var temperature: String
        public var weatherCode: Int
        public var isDay: Bool
    }

    public struct DayRow: Equatable, Sendable {
        public var date: Date
        public var weatherCode: Int
        public var high: String
        public var low: String
        public var caption: DailyPrecipCaption?
        public var spokenCondition: String?
        public var iceFromNow: Bool
    }

    /// The rain line, less the part that moves with every download.
    ///
    /// The calm line says how far the 15-minute forecast reaches ("No rain in the next 90 minutes"), and each
    /// download reaches a quarter of an hour further. Compared word for word, a dry afternoon would look like a
    /// change every time. So the calm line counts as nothing to say, and "continuing for the next hour" as
    /// continuing. A widget left alone then claims a shorter dry spell than the newest data would, never a longer
    /// one, and `WidgetReload.maxDataLag` bounds for how long. Rain starting or stopping is kept word for word.
    static func settled(_ line: String) -> String {
        let window = "(?:2 hours|90 minutes|hour|30 minutes|few minutes)"
        if line.range(of: "^No .+ in the next \(window)$", options: .regularExpression) != nil { return "" }
        return line.replacingOccurrences(of: " the next \(window)$", with: "", options: .regularExpression)
    }

    public var locationName: String
    public var timeZoneIdentifier: String
    public var temperature: String
    public var weatherCode: Int
    public var isDay: Bool
    public var highLow: String?
    public var alert: String?
    /// See `settled`: not the line as printed.
    public var rainLine: String
    public var storm: String?
    public var isStale: Bool
    public var strip: [StripHour]
    public var days: [DayRow]
}

/// Whether a newly written snapshot is worth a timeline reload.
///
/// WidgetKit budgets reloads. The publisher used to compare whole snapshots, and those carry the time the data
/// was fetched, so every refresh looked like a change and every refresh spent one. Now the file is still written
/// each time (the widget reads it whenever it builds a timeline by itself, every two hours), and a reload is
/// asked for only when the widget would draw something else.
public enum WidgetReload {
    /// The widget changes what it shows as its data ages: "Now" becomes the forecast hour at one hour, and
    /// "Updated…" appears at two. So the data time it holds is kept within this of the newest, even when
    /// nothing else moved. At most two reloads an hour come from this.
    public static let maxDataLag: TimeInterval = 30 * 60

    /// - Parameters:
    ///   - shown: the snapshot the widget's timeline was last built from. Nil when it has never been told.
    ///   - next: the snapshot just written.
    ///   - now: when. The comparison covers the two hours of entries a reload at `now` would produce.
    public static func isNeeded(shown: WidgetSnapshot?, next: WidgetSnapshot, now: Date) -> Bool {
        guard let shown else { return true }
        guard shown.version == next.version, shown.units == next.units else { return true }
        // Older data than the widget holds (a saved copy shown while offline): it has to say so.
        if next.dataTime < shown.dataTime { return true }
        if next.dataTime.timeIntervalSince(shown.dataTime) >= maxDataLag { return true }
        // Compare as if both were fetched at the same time, so only the content counts.
        var aged = shown
        aged.dataTime = next.dataTime
        aged.writtenAt = next.writtenAt
        return entryDates(shown: shown, next: next, now: now).contains { aged.face(at: $0) != next.face(at: $0) }
    }

    /// The moments both timelines draw: the quarter hours ahead, and the end of either one's warning.
    static func entryDates(shown: WidgetSnapshot, next: WidgetSnapshot, now: Date) -> [Date] {
        let dates = WidgetSnapshot.entryDates(from: now, alertEnds: next.alertEnds)
        guard let last = dates.last, let other = shown.alertEnds, other > now, other < last, !dates.contains(other) else { return dates }
        return (dates + [other]).sorted()
    }
}

/// The saved cities, as the widget's city picker sees them. The app writes this beside the snapshots, in the one
/// folder the sandboxed widget may read. It is a copy for the widget: the app's own list (`savedLocations.v1`)
/// is never read from here, and nothing in this file is ever written back to it.
public struct WidgetCityList: Codable, Equatable, Sendable {
    public static let version = 1
    public static let fileName = "widget-cities.json"

    public struct City: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// "New York, United States". Nil for My Location.
        public var detail: String?

        public init(id: String, name: String, detail: String? = nil) {
            self.id = id
            self.name = name
            self.detail = detail.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    public var version = WidgetCityList.version
    /// The city the menu bar shows, which a widget with no city of its own follows.
    public var menuBarID: String?
    public var cities: [City]

    public init(menuBarID: String?, cities: [City]) {
        self.menuBarID = menuBarID
        var seen = Set<String>()
        self.cities = cities.filter { seen.insert($0.id).inserted }
    }

    /// The list for the app's cities, in sidebar order.
    public init(locations: [WeatherLocation], menuBarID: String?) {
        self.init(menuBarID: menuBarID, cities: locations.map {
            City(id: $0.id, name: $0.isCurrentLocation ? "My Location" : $0.name,
                 detail: $0.isCurrentLocation ? nil : $0.subtitle)
        })
    }

    public func contains(_ id: String) -> Bool { cities.contains { $0.id == id } }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    /// Nil for a missing, unreadable or newer-format file.
    public static func decode(_ data: Data) -> WidgetCityList? {
        guard let list = try? JSONDecoder().decode(WidgetCityList.self, from: data), list.version <= version else { return nil }
        return list
    }

    public static func fileURL(home: URL) -> URL {
        home.appendingPathComponent(WidgetSnapshot.relativeDirectory, isDirectory: true).appendingPathComponent(fileName)
    }
}

extension WidgetSnapshot {
    /// Every per-city snapshot's name starts with this, so the app can tell its own files from anything else.
    public static let cityFilePrefix = "widget-city-"

    /// The file one city's snapshot is kept in. A city's id is its coordinates or `current-location`; the name
    /// keeps the readable part and adds a hash of the whole id, so two ids can't share a file.
    public static func cityFileName(id: String) -> String {
        let safe = String(id.unicodeScalars.prefix(40).map { scalar -> Character in
            let c = Character(scalar)
            return scalar.isASCII && (c.isLetter || c.isNumber || c == "." || c == "-") ? c : "_"
        }).replacingOccurrences(of: #"\.{2,}"#, with: "_", options: .regularExpression)
        // FNV-1a, 64 bit: the same on every launch, unlike `hashValue`.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let hex = String(hash, radix: 16)
        return "\(cityFilePrefix)\(safe)-\(String(repeating: "0", count: max(0, 16 - hex.count)) + hex).json"
    }

    public static func cityFileURL(id: String, home: URL) -> URL {
        home.appendingPathComponent(relativeDirectory, isDirectory: true).appendingPathComponent(cityFileName(id: id))
    }
}

/// Which snapshot a widget shows.
public enum WidgetCityChoice {
    public enum Source: Equatable, Sendable {
        /// No city was chosen: the menu-bar city, as the widget has always shown.
        case menuBar
        /// The chosen city's own snapshot.
        case chosen
        /// The chosen city is no longer in Skyline, so the widget shows the menu-bar city instead of an empty tile.
        case removed
        /// The chosen city is in Skyline and has no forecast yet. The widget says to open Skyline.
        case waiting
    }

    public struct Resolution: Equatable, Sendable {
        public var snapshot: WidgetSnapshot?
        public var source: Source
    }

    /// - Parameters:
    ///   - chosenID: the city picked in the widget's settings. Nil or empty for "the menu-bar city".
    ///   - list: the app's city list, or nil when it can't be read.
    ///   - snapshot: one city's snapshot by id, or nil when there is none.
    ///   - menuBar: the menu-bar city's snapshot, the file the widget has always read.
    public static func resolve(chosenID: String?, list: WidgetCityList?,
                               snapshot: (String) -> WidgetSnapshot?,
                               menuBar: () -> WidgetSnapshot?) -> Resolution {
        guard let id = chosenID, !id.isEmpty else { return Resolution(snapshot: menuBar(), source: .menuBar) }
        // A list that doesn't name the city means it was removed, whatever file is still lying there.
        if let list, !list.contains(id) { return Resolution(snapshot: menuBar(), source: .removed) }
        if let own = snapshot(id) { return Resolution(snapshot: own, source: .chosen) }
        // The same city by another road: its snapshot is the menu-bar one.
        if let list, list.menuBarID == id { return Resolution(snapshot: menuBar(), source: .chosen) }
        // Without a list there is no telling whether the city still exists. The menu-bar city beats a blank tile.
        guard list != nil else { return Resolution(snapshot: menuBar(), source: .removed) }
        return Resolution(snapshot: nil, source: .waiting)
    }
}
