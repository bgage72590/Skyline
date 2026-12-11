import SwiftUI

@main
struct SkylineApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #if SKYLINE_SHARE
    @State private var store: WeatherStore
    #else
    @State private var store = WeatherStore.forApp()
    #endif
    @State private var updates = UpdateActivity.shared

    init() {
        #if SKYLINE_SHARE
        if CommandLine.arguments.contains("-SkylineStartProbe") {
            ShareStartProbe.exit()
        }
        #endif
        _ = RequestStats.shared
    }
}
