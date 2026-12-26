import AppIntents
import SwiftUI
import WidgetKit
import SkylineCore

/// Reads the app's snapshot. The widget is sandboxed with no network access; its only file access is a
/// read-only exception for the snapshot folder, addressed through the *real* home directory (inside the
/// sandbox `homeDirectoryForCurrentUser` is the container).
enum SnapshotStore {
    static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return URL(fileURLWithPath: String(cString: dir)) }
        return FileManager.default.homeDirectoryForCurrentUser
    }
    static func load() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: WidgetSnapshot.fileURL(home: realHome)) else { return nil }
        return WidgetSnapshot.decode(data)
    }

    /// The saved cities, from the copy the app writes for the city picker. Nil when it isn't there.
    static func cityList() -> WidgetCityList? {
        guard let data = try? Data(contentsOf: WidgetCityList.fileURL(home: realHome)) else { return nil }
        return WidgetCityList.decode(data)
    }

    static func cities() -> [WidgetCityList.City] { cityList()?.cities ?? [] }

    /// The snapshot for a widget's chosen city, or the menu-bar city's when it has none (`WidgetCityChoice`).
    static func load(cityID: String?) -> WidgetSnapshot? {
        WidgetCityChoice.resolve(chosenID: cityID, list: cityList(), snapshot: { id in
            guard let data = try? Data(contentsOf: WidgetSnapshot.cityFileURL(id: id, home: realHome)) else { return nil }
            return WidgetSnapshot.decode(data)
        }, menuBar: load).snapshot
    }
}

struct SkylineEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct SkylineProvider: TimelineProvider {
    func placeholder(in context: Context) -> SkylineEntry { SkylineEntry(date: Date(), snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (SkylineEntry) -> Void) {
        completion(SkylineEntry(date: Date(), snapshot: SnapshotStore.load()))
    }

    /// One entry per quarter hour for 2 h (the rain countdown and the hourly strip move on their own),
    /// then WidgetKit asks again; the app also reloads the widget whenever it writes a new snapshot.
    func getTimeline(in context: Context, completion: @escaping (Timeline<SkylineEntry>) -> Void) {
        let snap = SnapshotStore.load()
        let entries = WidgetSnapshot.entryDates(from: Date(), alertEnds: snap?.alertEnds).map { SkylineEntry(date: $0, snapshot: snap) }
        completion(Timeline(entries: entries, policy: .after(entries.last?.date ?? Date().addingTimeInterval(7200))))
    }
}

struct SkylineWeatherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkylineWeather", provider: SkylineProvider()) { entry in
            SkylineWidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetSky(snapshot: entry.snapshot, date: entry.date) }
        }
        .configurationDisplayName("Skyline Weather")
        .description("The menu-bar city: now, the next two hours of rain, and the next days.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

/// The same timeline as `SkylineProvider`, for the city chosen in the widget's settings.
struct SkylineCityProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SkylineEntry { SkylineEntry(date: Date(), snapshot: nil) }

    func snapshot(for configuration: WidgetCityIntent, in context: Context) async -> SkylineEntry {
        SkylineEntry(date: Date(), snapshot: SnapshotStore.load(cityID: configuration.city?.id))
    }

    func timeline(for configuration: WidgetCityIntent, in context: Context) async -> Timeline<SkylineEntry> {
        let snap = SnapshotStore.load(cityID: configuration.city?.id)
        let entries = WidgetSnapshot.entryDates(from: Date(), alertEnds: snap?.alertEnds).map { SkylineEntry(date: $0, snapshot: snap) }
        return Timeline(entries: entries, policy: .after(entries.last?.date ?? Date().addingTimeInterval(7200)))
    }
}

/// A widget with a city of its own, picked in "Edit Widget". A separate kind, so a widget placed before this
/// existed ("SkylineWeather") is left exactly as it was.
struct SkylineCityWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "SkylineCityWeather", intent: WidgetCityIntent.self, provider: SkylineCityProvider()) { entry in
            SkylineWidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetSky(snapshot: entry.snapshot, date: entry.date) }
        }
        .configurationDisplayName("Skyline City")
        .description("Any saved city: now, the next two hours of rain, and the next days. Edit the widget to pick the city.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

/// What the extension offers without the city picker's metadata: the one widget it has always had.
struct SkylineWidgets: WidgetBundle {
    var body: some Widget { SkylineWeatherWidget() }
}

/// With the metadata built in (`WidgetIntentMetadata.isBundled`): the same widget, and the per-city one.
struct SkylineCityWidgets: WidgetBundle {
    var body: some Widget {
        SkylineWeatherWidget()
        SkylineCityWidget()
    }
}
