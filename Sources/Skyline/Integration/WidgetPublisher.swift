import Foundation
import SkylineCore
import WidgetKit

/// Writes the widget's snapshots (T22) and asks WidgetKit to reload, only when what a widget shows actually
/// changed (WidgetKit budgets reloads for apps in the background).
///
/// The file is written whenever its contents change, which is most refreshes, because it carries the time the
/// data was fetched. A reload is asked for only when `WidgetReload.isNeeded` says the widget would draw
/// something different: a new temperature, a warning that began or ended, a different rain line.
@MainActor
final class WidgetPublisher {
    /// The widget that has always been there: the menu-bar city.
    static let menuBarKind = "SkylineWeather"
    /// The widget with a city of its own (`SkylineCityWidget` in the extension).
    static let cityKind = "SkylineCityWeather"

    /// Whether this copy of Skyline carries the city picker. The extension only offers the per-city widget when
    /// its App Intents metadata was built into it (see `WidgetCityIntent`), so without that there is nobody to
    /// read a snapshot per city and none are written.
    nonisolated static let offersCityWidget: Bool = {
        guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
        let metadata = plugins.appendingPathComponent("SkylineWidget.appex/Contents/Resources/Metadata.appintents")
        return FileManager.default.fileExists(atPath: metadata.path)
    }()

    private var lastContent: Data?
    /// The snapshot the menu-bar widget's timeline was last built from.
    private var shown: WidgetSnapshot?
    private var cityContent: [String: Data] = [:]
    private var cityShown: [String: WidgetSnapshot] = [:]
    private var cityLatest: [String: WidgetSnapshot] = [:]
    private var listContent: Data?
    /// Why the last write failed (nil after a success). Shown in Settings, so a widget stuck on old data
    /// has a visible reason before it turns "stale" 2 h later (CR batch 6).
    private(set) var lastError: String?
    private let home: URL
    private let writesCities: Bool

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, writesCities: Bool = WidgetPublisher.offersCityWidget) {
        self.home = home
        self.writesCities = writesCities
    }

    var fileURL: URL { WidgetSnapshot.fileURL(home: home) }

    private var isHeld: Bool {
        // The layout QA storm must not land in a snapshot.
        UserDefaults.standard.bool(forKey: "SkylineSimulateOffline") || WinterConstants.displayQA()
    }

    func publish(_ report: WeatherReport, name: String, units: DisplayUnits, now: Date = Date()) {
        guard !isHeld else { return }
        var snap = WidgetSnapshot(report: report, locationName: name, units: units, now: now)
        // Compare without the write time, so an identical forecast isn't written twice.
        var probe = snap; probe.writtenAt = .distantPast
        let content = try? probe.encoded()
        guard content != lastContent else { return }
        snap.writtenAt = now
        guard let data = try? snap.encoded() else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            lastContent = content
            lastError = nil
            // Written, and the widget reads it the next time it builds a timeline. Telling it to do so now is
            // only worth it when it would look different.
            guard WidgetReload.isNeeded(shown: shown, next: snap, now: now) else { return }
            shown = snap
            WidgetCenter.shared.reloadTimelines(ofKind: Self.menuBarKind)
            // A per-city widget with no city chosen shows this file too.
            if writesCities { WidgetCenter.shared.reloadTimelines(ofKind: Self.cityKind) }
        } catch {
            NSLog("Skyline: widget snapshot not written: %@", error.localizedDescription)
            lastError = error.localizedDescription // retried on the next update (lastContent unchanged)
        }
    }

    /// One snapshot per city that has a forecast, and the list the widget's city picker reads. A copy for the
    /// widget, made from what is already loaded: nothing is fetched, and the app's own saved list isn't touched.
    func publishCities(_ locations: [WeatherLocation], reports: [String: WeatherReport], menuBarID: String?,
                       units: DisplayUnits, now: Date = Date()) {
        guard writesCities, !isHeld else { return }
        let folder = fileURL.deletingLastPathComponent()
        var reload = false
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let list = WidgetCityList(locations: locations, menuBarID: menuBarID)
            let listData = try list.encoded()
            if listData != listContent {
                try listData.write(to: WidgetCityList.fileURL(home: home), options: .atomic)
                listContent = listData
                // A widget whose city was removed falls back to the menu-bar city, and has to be told.
                reload = true
                removeStrayCityFiles(keeping: Set(list.cities.map { WidgetSnapshot.cityFileName(id: $0.id) }), in: folder)
                let ids = Set(list.cities.map(\.id))
                for id in cityContent.keys where !ids.contains(id) {
                    cityContent[id] = nil; cityShown[id] = nil; cityLatest[id] = nil
                }
            }
            for location in locations {
                guard let report = reports[location.id] else { continue }
                let name = location.isCurrentLocation ? "My Location" : location.name
                var snap = WidgetSnapshot(report: report, locationName: name, units: units, now: now)
                var probe = snap; probe.writtenAt = .distantPast
                let content = try probe.encoded()
                guard content != cityContent[location.id] else { continue }
                snap.writtenAt = now
                try snap.encoded().write(to: WidgetSnapshot.cityFileURL(id: location.id, home: home), options: .atomic)
                cityContent[location.id] = content
                cityLatest[location.id] = snap
                if WidgetReload.isNeeded(shown: cityShown[location.id], next: snap, now: now) { reload = true }
            }
        } catch {
            NSLog("Skyline: per-city widget snapshots not written: %@", error.localizedDescription)
        }
        guard reload else { return }
        // One reload reaches every per-city widget, so each of them now holds its city's newest snapshot.
        cityShown = cityLatest
        WidgetCenter.shared.reloadTimelines(ofKind: Self.cityKind)
    }

    /// Snapshots of cities that are no longer saved. Only files this publisher names are ever removed.
    private func removeStrayCityFiles(keeping names: Set<String>, in folder: URL) {
        let found = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in found where name.hasPrefix(WidgetSnapshot.cityFilePrefix) && name.hasSuffix(".json") && !names.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
