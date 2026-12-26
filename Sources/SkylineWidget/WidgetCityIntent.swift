import AppIntents
import Foundation
import SkylineCore

// The per-city widget's settings (audit item 12): "Edit Widget" offers the cities saved in Skyline.
//
// The list comes from `widget-cities.json`, a copy the app writes beside the snapshots in the one folder this
// sandboxed extension may read. The query runs here, in the extension, so it never needs the app to be open
// and never touches the app's own saved list.
//
// macOS builds that picker from App Intents metadata (`Metadata.appintents`) in this extension's bundle. Xcode
// writes it; a SwiftPM build doesn't, so the build script has to (`scripts/widget-appintents-metadata.sh`).
// `WidgetIntentMetadata.isBundled` is true only when it is there, and the per-city widget is offered only then
// (`main.swift`). Without it the extension is exactly what it was: one widget, the menu-bar city.

/// A saved city, as the widget's settings list it.
struct WidgetCityEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "City"
    static var defaultQuery = WidgetCityQuery()

    var id: String
    var name: String
    var detail: String?

    init(_ city: WidgetCityList.City) {
        id = city.id
        name = city.name
        detail = city.detail
    }

    var displayRepresentation: DisplayRepresentation {
        if let detail { return DisplayRepresentation(title: "\(name)", subtitle: "\(detail)") }
        return DisplayRepresentation(title: "\(name)")
    }
}

struct WidgetCityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetCityEntity] {
        SnapshotStore.cities().filter { identifiers.contains($0.id) }.map(WidgetCityEntity.init)
    }

    func suggestedEntities() async throws -> [WidgetCityEntity] {
        SnapshotStore.cities().map(WidgetCityEntity.init)
    }
}

/// The per-city widget's one setting. Left empty, the widget follows the menu-bar city.
struct WidgetCityIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose City"
    static var description = IntentDescription("Pick which saved city this widget shows. Leave it empty to follow the menu-bar city.")

    @Parameter(title: "City", description: "Leave empty for the menu-bar city")
    var city: WidgetCityEntity?
}

enum WidgetIntentMetadata {
    /// Whether this extension was built with the metadata macOS needs to show `WidgetCityIntent`'s city picker.
    static var isBundled: Bool {
        Bundle.main.url(forResource: "Metadata", withExtension: "appintents") != nil
    }
}
