import Foundation
import SkylineCore

// Entry point of the widget extension. `--selftest` (run by build-app.sh and the QA hook, never by
// WidgetKit) reads the snapshot through the sandbox exactly as the widget does and prints one line.
if CommandLine.arguments.contains("--selftest") {
    let s = SnapshotStore.load()
    print("[widget] snapshot=\(s != nil) city=\(s?.locationName ?? "-") age=\(s.map { Int(Date().timeIntervalSince($0.dataTime) / 60) } ?? -1)min "
          + "sandboxed=\(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil) "
          + "cities=\(SnapshotStore.cities().count) cityPicker=\(WidgetIntentMetadata.isBundled)")
    exit(0)
}
// The per-city widget needs its settings metadata in this bundle (`WidgetCityIntent`). Without it, offering
// that widget would put one in the gallery whose city can't be picked, so the extension stays as it was.
if WidgetIntentMetadata.isBundled {
    SkylineCityWidgets.main()
} else {
    SkylineWidgets.main()
}
