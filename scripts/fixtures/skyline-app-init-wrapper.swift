import SwiftUI

@main
struct SkylineApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State(initialValue: AppStores.make()) private var store: WeatherStore
    @State private var updates = UpdateActivity.shared

    init() {
        if CommandLine.arguments.contains("-SkylineStartProbe") {
            StartProbeRunner.exit()
        }
    }
}
