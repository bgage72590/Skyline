import AppKit
import ServiceManagement
import SwiftUI
import SkylineCore

/// Settings (⌘, or the gear in the dropdown): menu-bar basics (T10), units and clock (T20), refresh.
struct SettingsView: View {
    @Environment(WeatherStore.self) private var store
    @AppStorage(DockIcon.key) private var showInDock = true
    @AppStorage(GlobalHotkey.key) private var globalHotkey = false
    @State private var hotkeyError: String? = GlobalHotkey.lastError
    @State private var loginItem = LoginItem.status()
    @State private var loginError: String?

    var body: some View {
        @Bindable var store = store
        TabView {
            Form {
                Section("General") {
                    Toggle("Open Skyline at login", isOn: Binding(
                        get: { loginItem == .enabled || loginItem == .requiresApproval },
                        set: { on in
                            loginError = LoginItem.set(on)
                            loginItem = LoginItem.status()
                        }))
                    if loginItem == .requiresApproval {
                        HStack {
                            Text("Allow Skyline in System Settings › General › Login Items.")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Open") { SMAppService.openSystemSettingsLoginItems() }
                                .controlSize(.small)
                        }
                    }
                    if let loginError {
                        Text(loginError).font(.caption).foregroundStyle(.orange)
                    }
                    Toggle("Show Skyline in the Dock", isOn: $showInDock)
                        .onChange(of: showInDock) { _, _ in DockIcon.apply() }
                    if !showInDock {
                        Text("Skyline stays in the menu bar (no Dock icon). While the main window or Settings is open, Skyline’s menus appear in the system menu bar; Update Skyline… is also in the menu-bar dropdown. Closing the window or ⌘Q hides the Dock icon again; use Quit Skyline in the dropdown to exit.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Open the menu-bar forecast with \(GlobalHotkey.label) from any app", isOn: $globalHotkey)
                        .onChange(of: globalHotkey) { _, on in
                            if on {
                                // Taken by another app: show why and flip the toggle back off (QA batch 6 H1).
                                if GlobalHotkey.apply() { hotkeyError = nil } else { hotkeyError = GlobalHotkey.lastError; globalHotkey = false }
                            } else {
                                GlobalHotkey.apply() // keeps a failure message visible after the flip back
                            }
                        }
                    if let hotkeyError {
                        Text(hotkeyError).font(.caption).foregroundStyle(.orange)
                    }
                    Picker("Menu bar shows", selection: $store.menuBarPinID) {
                        Text(store.currentLocation == nil ? "Automatic (first city)" : "Automatic (My Location)")
                            .tag(String?.none)
                        Divider()
                        if store.currentLocation != nil {
                            Text("My Location").tag(Optional(WeatherLocation.currentLocationID))
                        }
                        ForEach(store.savedLocations) { location in
                            Text(location.name).tag(Optional(location.id))
                        }
                    }
                }

                Section("Refresh") {
                    Picker("Refresh every", selection: $store.refreshMinutes) {
                        Text("10 minutes").tag(10)
                        Text("15 minutes").tag(15)
                        Text("30 minutes").tag(30)
                        Text("60 minutes").tag(60)
                    }
                    Text("With only the menu bar open, Skyline refreshes the menu-bar city about half as often.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                NotificationSettings()
            }
            .formStyle(.grouped)
            .tabItem { Label("Notifications", systemImage: "bell") }

            Form {
                Section("Units") {
                    Picker("Preset", selection: $store.unitPreset) {
                        ForEach(UnitPreference.allCases) { Text($0.label).tag($0) }
                    }
                    unitPicker("Temperature", $store.temperatureUnit, preset: store.unitPreset.units.temperature)
                    unitPicker("Wind", $store.speedUnit, preset: store.unitPreset.units.speed)
                    unitPicker("Rain", $store.precipitationUnit, preset: store.unitPreset.units.precipitation)
                    unitPicker("Pressure", $store.pressureUnit, preset: store.unitPreset.units.pressure)
                    unitPicker("Visibility", $store.distanceUnit, preset: store.unitPreset.units.distance)
                    Picker("Time", selection: $store.clockStyle) {
                        ForEach(ClockStyle.allCases) { Text($0.label).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Units", systemImage: "ruler") }

            Form {
                #if SKYLINE_SHARE
                ShareSyncSection()
                #elseif SKYLINE_QA_IDENTITY
                QASyncSection()
                #else
                SyncSection()
                #endif

                PrivacyEnergySection()

                Section("Data sources") {
                    Text(DataSourceCopy.settingsSentence)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Sync & Privacy", systemImage: "icloud") }
        }
        .frame(width: 500, height: 480)
        .padding(.top, 8)
        .onAppear { loginItem = LoginItem.status() }
        // Approving Skyline in System Settings happens in another app: re-check when Skyline is active again.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem = LoginItem.status()
        }
    }

    /// "Automatic (°F)" follows the preset; any other choice overrides just this dimension.
    private func unitPicker<U: Hashable & Identifiable & CaseIterable>(
        _ title: String, _ selection: Binding<U?>, preset: U
    ) -> some View where U.AllCases: RandomAccessCollection, U: UnitLabelled {
        Picker(title, selection: selection) {
            Text("Automatic (\(preset.label))").tag(U?.none)
            ForEach(Array(U.allCases)) { unit in Text(unit.label).tag(Optional(unit)) }
        }
    }
}

/// Settings → Notifications (T8, L19). Everything starts off; the first switch turned on asks macOS for
/// permission. Severe warnings cover the point (storm polygons are checked), rain notices come from the
/// 15-minute nowcast, and quiet hours hold back everything except extreme warnings.
struct NotificationSettings: View {
    @Environment(WeatherStore.self) private var store
    @State private var showCitiesSheet = false

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Weather warnings", isOn: on(\.alerts))
            if store.notificationPrefs.alerts {
                Picker("Notify for", selection: $store.notificationPrefs.minimumSeverity) {
                    Text("Extreme only (e.g. tornado warnings)").tag(AlertSeverity.extreme)
                    Text("Severe and extreme").tag(AlertSeverity.severe)
                    Text("Moderate and up (wind, winter advisories)").tag(AlertSeverity.moderate)
                    Text("All alerts (incl. frost, flood advisories)").tag(AlertSeverity.minor)
                }
            }
            Toggle("Rain starting or stopping", isOn: on(\.rain))
            Toggle("Rain overnight (evening notice)", isOn: on(\.rainOvernight))
            Toggle("Morning briefing", isOn: on(\.morningBriefing))
            if store.notificationPrefs.morningBriefing {
                DatePicker("Briefing time", selection: minutes(\.briefingMinutes), displayedComponents: .hourAndMinute)
            }
            Toggle("Quiet hours", isOn: $store.notificationPrefs.quietHours)
            if store.notificationPrefs.quietHours {
                DatePicker("From", selection: minutes(\.quietStartMinutes), displayedComponents: .hourAndMinute)
                DatePicker("Until", selection: minutes(\.quietEndMinutes), displayedComponents: .hourAndMinute)
            }
            if store.notificationPrefs.alerts || store.notificationPrefs.rain || store.notificationPrefs.rainOvernight {
                let notifySet = Set(store.allLocations.filter(store.notifies).map(\.id))
                HStack {
                    Text("Cities")
                    Spacer()
                    Text(NotifyCities.summary(store.allLocations, notifying: notifySet))
                        .foregroundStyle(.secondary)
                    Button("Cities…") { showCitiesSheet = true }
                }
            }
            if store.notificationPermission == false {
                HStack {
                    Text("Notifications for Skyline are turned off in System Settings.")
                        .font(.caption).foregroundStyle(.orange)
                    Button("Open") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Weather warnings are checked every few minutes. Rain notices use the 15-minute nowcast, and Rain overnight sends one evening notice (6–10 PM) if rain or snow is likely before morning. Quiet hours hold back everything except Severe and Extreme warnings, which still come through at night. A macOS Focus can silence those too unless Skyline is allowed in it. The morning briefing comes for the menu-bar city.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showCitiesSheet) {
            NotifyCitiesSheet()
                .environment(store)
        }
    }

    /// A switch that asks for permission when it's turned on.
    private func on(_ key: WritableKeyPath<NotificationPrefs, Bool>) -> Binding<Bool> {
        Binding(get: { store.notificationPrefs[keyPath: key] }, set: { value in
            store.notificationPrefs[keyPath: key] = value
            if value { Task { await store.ensureNotificationPermission() } }
        })
    }

    /// Minutes after midnight shown as a time of day.
    private func minutes(_ key: WritableKeyPath<NotificationPrefs, Int>) -> Binding<Date> {
        Binding(get: {
            // Wall-clock hour and minute (not "midnight + N minutes"), so 10 PM still reads 10 PM on the
            // DST change days (Code Reviewer / QA batch 4).
            let m = store.notificationPrefs[keyPath: key]
            return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            store.notificationPrefs[keyPath: key] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        })
    }
}

private struct NotifyCitiesSheet: View {
    @Environment(WeatherStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Notify for Cities").font(.headline)
                Spacer()
                Button("All") { store.setNotifyAll(true) }
                    .disabled(store.allLocations.allSatisfy(store.notifies))
                Button("None") { store.setNotifyAll(false) }
                    .disabled(store.allLocations.noneSatisfy(store.notifies))
            }
            List(store.allLocations) { location in
                Toggle(isOn: Binding(get: { store.notifies(location) }, set: { store.setNotifies(location, $0) })) {
                    Text(NotifyCities.label(location))
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .frame(minHeight: 180, maxHeight: 300)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

private extension Collection {
    func noneSatisfy(_ predicate: (Element) -> Bool) -> Bool { !contains(where: predicate) }
}

protocol UnitLabelled { var label: String { get } }
extension TemperatureUnit: UnitLabelled {}
extension SpeedUnit: UnitLabelled {}
extension PrecipitationUnit: UnitLabelled {}
extension PressureUnit: UnitLabelled {}
extension DistanceUnit: UnitLabelled {}

/// "Show in Dock" (T10): `.accessory` hides the Dock icon when Skyline is menu-bar-only. While the
/// main window or Settings is up we switch to `.regular` so the system menu bar shows Skyline's menus
/// (Update Skyline…, Weather, …) even with the Dock icon preference off; closing the window goes
/// back to `.accessory` (Brian, Oct 14).
@MainActor
enum DockIcon {
    static let key = "showInDock"

    /// True when Show-in-Dock is on (default). A launch argument overrides this read only;
    /// the stored setting is left alone. `-showInDock NO` arrives as the string "NO", which
    /// `object(forKey:) as? Bool` would ignore and treat as on.
    static var prefersDockIcon: Bool {
        if let override = LaunchArguments.bool(key) { return override }
        return UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// Keeps `.regular` for a moment while a window or Settings is being asked to appear.
    /// An accessory app drops back to `.accessory` if policy is recomputed before the window exists.
    private static var regularHold = false

    static func holdRegularForPresentation() {
        regularHold = true
        apply(openMainWindow: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if !needsMenuBar() { regularHold = false }
            apply()
        }
    }

    static func releaseRegularHold() {
        regularHold = false
    }

    /// Windows that need the app menu bar (main Skyline window or Settings).
    static func needsMenuBar(openMainWindow: Bool? = nil) -> Bool {
        if let openMainWindow, openMainWindow { return true }
        for w in NSApp.windows where w.isVisible {
            if AppExit.isAppWindow(w) { return true }
            // SwiftUI Settings window titles vary; the Settings scene uses this bundle's settings.
            if w.frameAutosaveName.contains("com_apple_SwiftUI_Settings") || w.title == "Settings"
                || w.title.hasPrefix("Settings") { return true }
        }
        return false
    }

    static func apply(openMainWindow: Bool? = nil) {
        let wantRegular = prefersDockIcon || regularHold || needsMenuBar(openMainWindow: openMainWindow)
        let policy: NSApplication.ActivationPolicy = wantRegular ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Switching policy can drop the window behind other apps; bring Skyline back when we just
        // became regular for a window. Going accessory: don't activate (nothing to show).
        if wantRegular {
            DispatchQueue.main.async { NSApp.activate() }
        }
    }
}

/// Open at login via SMAppService (T10). Off unless Brian turns it on in Settings.
enum LoginItem {
    static func status() -> SMAppService.Status { SMAppService.mainApp.status }

    /// Returns a readable error, or nil on success.
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return "Couldn’t change the login item: \(error.localizedDescription)"
        }
    }
}

/// Settings › Privacy & energy (L23): what Skyline keeps, a reset, and how much it's doing.
/// Polish 1 and 2: where cities and settings sync, and updating from the build Mac's iCloud zip.
struct AutomaticUpdateRow: View {
    @State private var automatic = AutoUpdater.isEnabled
    private let updates = UpdateActivity.shared

    var body: some View {
        Toggle("Install updates automatically", isOn: $automatic)
            .onChange(of: automatic) { _, on in AutoUpdater.setEnabled(on) }
        // A sentence, never a reason code (`AutoUpdateStatus`). A real failure keeps its own orange line.
        let status = AutoUpdater.status
        Text(updates.failure ?? status.text)
            .font(.caption)
            .foregroundStyle(updates.failure != nil || status.tone == .problem ? Color.orange : Color.secondary)
        Button(updates.busyTitle ?? "Update Skyline…") { UpdateAlerts.check() }
            .disabled(updates.isPending)
    }
}

#if SKYLINE_SHARE
struct ShareSyncSection: View {
    var body: some View {
        Section("This Mac") {
            Text("Cities stay on this Mac. Updates come from iCloud Drive/Skyline-Releases, a releases-only folder. Nothing here reads or writes the Skyline sync or accuracy files.")
                .font(.callout).foregroundStyle(.secondary)
            AutomaticUpdateRow()
        }
    }
}
#endif

#if SKYLINE_QA_IDENTITY
struct QASyncSection: View {
    var body: some View {
        Section("This Mac") {
            Text("Cities stay on this Mac. Updates come from \(ReleaseFeed.qaReleasesDirectoryName()). This copy does not sync.")
                .font(.callout).foregroundStyle(.secondary)
            AutomaticUpdateRow()
        }
    }
}
#endif

struct SyncSection: View {
    @Environment(WeatherStore.self) private var store

    var body: some View {
        // Pass the singleton into a child so @Observable tracks lastSynced / lastError (QA #7).
        if let sync = SyncCoordinator.shared {
            SyncSectionBody(store: store, sync: sync)
        } else {
            Section("Sync & updates") {
                Text("iCloud Drive is off on this Mac; cities stay on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
                AutomaticUpdateRow()
            }
        }
    }
}

struct SyncSectionBody: View {
    var store: WeatherStore
    var sync: SyncCoordinator

    var body: some View {
        Section("Sync & updates") {
            Text("Your cities, units, clock, refresh interval, menu-bar city and notification choices sync through iCloud Drive (Skyline/sync.json) to every Mac signed in to your Apple Account. Nothing is lost when two Macs change things: cities are merged. Status updates when another Mac writes (or on Sync Now); relative time refreshes below.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Group {
                        if let error = sync.lastError {
                            Text(error).font(.caption).foregroundStyle(.orange)
                        } else if let date = sync.lastSynced {
                            Text("Synced \(date.formatted(.relative(presentation: .named))) · \(store.savedLocations.count) cities")
                                .font(.caption).foregroundStyle(.secondary)
                                .id(context.date) // refresh the relative phrase
                        }
                    }
                }
                Spacer()
                Button("Sync Now") { sync.pushNow() }
                    .disabled(sync.fileURL == nil)
            }
            Text("Build \(Updater.installedBuild)").font(.caption).foregroundStyle(.secondary)
            AutomaticUpdateRow()
        }
    }
}

struct PrivacyEnergySection: View {
    @Environment(WeatherStore.self) private var store
    @State private var confirmReset = false
    @State private var didReset = false

    var body: some View {
        Section("Privacy & energy") {
            Text("Skyline keeps about 45 days of forecast-accuracy history for your cities (city-level, about 1 km), what it has learned from it, the latest readings from each city’s official weather station, and a 14-day download cache, in your user Library. Time Machine backs them up. Nothing is sent anywhere except the weather services listed below; there is no tracking.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(didReset ? "Accuracy data reset" : "Reset Accuracy Data…") { confirmReset = true }
                    .disabled(didReset)
                Spacer()
            }
            .confirmationDialog("Reset accuracy data?", isPresented: $confirmReset) {
                Button("Reset", role: .destructive) {
                    Task { await store.resetAccuracyData(); didReset = true }
                }
            } message: {
                Text("Skyline deletes its forecast-accuracy history and everything it has learned from it for every city: source weights, temperature, rain and wind corrections, and saved station readings. Forecasts use equal weights until about 3 days are collected. The download cache is kept.")
            }
            if let error = store.widgetError {
                Text("Widgets can’t get new data: \(error)").font(.caption).foregroundStyle(.orange)
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(EnergyLine.text(now: context.date)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// "142 requests since launch (about 18 an hour) · CPU 0.1% on average · Memory 187 MB" from this process's own counters.
enum EnergyLine {
    static func text(now: Date) -> String {
        let stats = RequestStats.shared
        return UsageLine.text(requests: stats.total, perHour: stats.perHour(now: now),
                              averageCPU: averageCPU(), footprintBytes: MemoryFootprint.bytes())
    }

    /// CPU time used / time since launch, in % of one core.
    static func averageCPU() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        let wall = Date().timeIntervalSince(RequestStats.shared.since)
        return wall > 60 ? cpu / wall * 100 : nil
    }
}
