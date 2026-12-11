import SwiftUI

@main
struct SkylineApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = AppStores.make()
    @State private var updates = UpdateActivity.shared

    init() {
        if CommandLine.arguments.contains("-SkylineStartProbe") {
            StartProbeRunner.exit()
        }
    }
}
