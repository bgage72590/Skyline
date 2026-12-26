import AppKit
import SwiftUI
import SkylineCore

/// Status item: icon + temperature. Re-renders only when the report changes.
/// Drawn as a template image (the menu bar tints it like any other item) so the layout can be fixed:
/// the digits are tabular and the temperature always reserves the width of "88°F" or "88°C", so
/// 9°F → 10°F or a different digit doesn't nudge the neighbouring menu-bar icons (L11). When the data is stale or
/// offline the image is drawn at reduced strength.
struct MenuBarLabel: View {
    let store: WeatherStore

    struct Spec: Equatable {
        var symbol: String
        var text: String
        var dimmed: Bool
        var warning = false
        var key: String { symbol + "|" + text + (dimmed ? "|d" : "") + (warning ? "|w" : "") }
    }

    @ViewBuilder var body: some View {
        if let image = store.menuBarImage {
            Image(nsImage: image)
        } else if let spec = store.menuBarLabelSpec {
            Label(spec.text, systemImage: spec.symbol)
                .labelStyle(.titleAndIcon)
        } else {
            Label("Skyline", systemImage: "cloud.sun")
                .labelStyle(.iconOnly)
        }
    }

    /// Renders "symbol + temperature" into a template image (45 % alpha if dimmed). Called by the store
    /// outside any view update, only when the spec changes.
    @MainActor static func render(_ spec: Spec) -> NSImage? {
        let content = HStack(spacing: 4) {
            Image(systemName: spec.symbol)
            ZStack(alignment: .leading) {
                // Two digits plus the unit letter actually in use, so the extra character isn't clipped
                // and a digit change still doesn't move the icons beside this item.
                Text(Self.reservedWidth(spec.text)).hidden()
                Text(spec.text)
            }
            .monospacedDigit()
            if spec.warning {
                Image(systemName: "exclamationmark.triangle.fill")
            }
        }
        .font(.system(size: 13, weight: .regular))
        .foregroundStyle(Color.black.opacity(spec.dimmed ? 0.45 : 1))
        .padding(.horizontal, 1)
        let renderer = ImageRenderer(content: content)
        // Always 2×: sharp on Retina, cleanly downsampled on a 1× display, so moving between displays
        // never leaves a soft image (Code Reviewer batch 3).
        renderer.scale = 2
        guard let image = renderer.nsImage else { return nil }
        image.isTemplate = true
        return image
    }

    /// Width stand-in for a two-digit temperature in the same unit as `text` ("72°F" → "88°F").
    static func reservedWidth(_ text: String) -> String {
        if text.hasSuffix("C") { return "88°C" }
        if text.hasSuffix("F") { return "88°F" }
        return "88°"
    }
}

struct MenuBarContentView: View {
    @Environment(WeatherStore.self) private var store
    private let updates = UpdateActivity.shared
    /// The other-cities list starts collapsed (Brian, Oct 17: keep it, but collapsed).
    @AppStorage("menuCitiesExpanded") private var citiesExpanded = false
    @State private var detailsScroll: DropdownScroll = .fits

    var body: some View {
        let report = store.menuBarReport
        DropdownStack(spacing: 10, maxTotalHeight: max(0, GlobalHotkey.maxPanelHeight - 28),
                      forcedScrollMax: Self.forcedDetailsHeight) {
            if let report {
                header(report)
                if let alert = report.activeAlerts().first {
                    let alertCount = report.activeAlerts().count
                    let tint = AlertsCard.color(alert.severity)
                    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                    // Opens the main window on this location with the full alert text.
                    Button {
                        store.selectedID = report.location.id
                        store.activeModule = nil
                        store.closeRadarMap()
                        store.pendingAlertID = alert.id
                        AppExit.showMainWindow(); GlobalHotkey.closePanel()
                        NSApp.activate()
                    } label: {
                        HStack(spacing: 6) {
                            Label(MenuSummary.alertTitle(event: alert.event, count: alertCount),
                                  systemImage: "exclamationmark.triangle.fill")
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold)).opacity(0.8)
                        }
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(shape.fill(tint.opacity(0.18)))
                        .overlay(shape.strokeBorder(tint.opacity(0.45), lineWidth: 0.75))
                        .contentShape(shape)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(MenuSummary.alertAccessibilityLabel(event: alert.event, count: alertCount))
                    .help("Read the full alert")
                }
                if let note = AlertCheckText.note(report) {
                    Label(note, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // SPC level 2+ gets its own amber row instead of a sentence at the end of the headline.
                if let severe = MenuSummary.severeRow(report, now: Date()) {
                    Label(severe, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Self.amber)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("Storm Prediction Center outlook for this place")
                }
                if let storm = report.winterStorm {
                    let spoken = WinterDisplay.stormLine(storm, units: store.units, now: Date(),
                                                         timeZone: report.timeZone, weekday: Fmt.weekday,
                                                         spokenWeekday: Self.stormWeekday)
                    Label {
                        Text(WinterDisplay.displayText(spoken.text))
                    } icon: {
                        Image(systemName: "snowflake").accessibilityHidden(true)
                    }
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(2)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(spoken.accessibility)
                }
                // The rain sentence lives in the rain card (one shared RainTiming line), so the headline
                // keeps only the rest ("Tomorrow is 13° cooler.").
                let headline = Briefing.headline(report, now: Date(),
                                                 hourLabel: { Fmt.hour($0, report.timeZone) },
                                                 units: store.units,
                                                 includeRain: false, includeSevere: false)
                if !headline.isEmpty {
                    Text(headline)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let change = InsightFormat.changes(report, units: store.units).first {
                    // "Tomorrow's high is down 5° since this morning" (T11).
                    Label(change, systemImage: change.contains(" up ") ? "arrow.up.right" : "arrow.down.right")
                        .font(.caption.weight(.medium))
                        .opacity(0.9)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Everything below the headline scrolls if the dropdown would be taller than the screen (T21).
                // DropdownStack measures the fixed rows above and below, then caps this section to whatever
                // remains on the status item's screen (DropdownPlacement.scrollHeight).
                ScrollView { details(report) }
                    .scrollIndicators(detailsScroll.overflows ? .visible : .automatic)
                    .scrollBounceBehavior(.basedOnSize)
                    .onScrollGeometryChange(for: DropdownScroll.self) { geo in
                        DropdownScroll(contentHeight: Double(geo.contentSize.height),
                                       viewportHeight: Double(geo.visibleRect.height),
                                       visibleBottom: Double(geo.visibleRect.maxY))
                    } action: { _, next in
                        if detailsScroll != next { detailsScroll = next }
                    }
                    .mask {
                        if detailsScroll.hasMoreBelow {
                            VStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 28)
                            }
                        } else {
                            Color.black
                        }
                    }
                    .layoutValue(key: DropdownScrollSectionKey.self, value: true)
                updatedLine(report)
            } else if let location = store.menuBarLocation {
                if let error = store.errors[location.id], !store.isLoading(location) {
                    // First load failed (e.g. started offline): say so and offer a retry, like the main window.
                    VStack(spacing: 8) {
                        Image(systemName: "wifi.exclamationmark").font(.system(size: 26))
                        Text("Couldn’t load \(location.isCurrentLocation ? "My Location" : location.name)")
                            .font(.headline)
                        Text(error).font(.caption).opacity(0.8)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                        Button("Try Again") { Task { await store.load(location, force: true) } }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Loading \(location.name)…")
                    }
                    .frame(maxWidth: .infinity, minHeight: 80)
                }
            } else {
                Text("Open Skyline to add a location.").frame(maxWidth: .infinity, minHeight: 80)
            }
            if updates.failure != nil {
                Label("Skyline couldn’t install its last update. Settings says why.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(.white.opacity(0.25)).frame(height: 0.5)
            // Build 35 footer (UI/UX spec "Footer layout fix"): seven controls no longer fit 316 pt, so the
            // daily ones stay visible as 28 pt icons and the rare ones move into a "…" menu.
            HStack(spacing: 0) {
                Button {
                    AppExit.showMainWindow(); GlobalHotkey.closePanel(); NSApp.activate()
                } label: {
                    Label("Open Skyline", systemImage: "macwindow")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.white.opacity(0.14)))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .fixedSize()
                Spacer(minLength: 16)
                HStack(spacing: 8) {
                    FooterIcon("map", help: "Show radar map") {
                        if let l = store.menuBarLocation { store.selectedID = l.id }
                        store.activeModule = nil; store.radarExpanded = true
                        AppExit.showMainWindow(); GlobalHotkey.closePanel(); NSApp.activate()
                    }
                    if store.loadingIDs.isEmpty {
                        FooterIcon("arrow.clockwise", help: "Refresh weather") { Task { await store.refreshAll(force: true) } }
                    } else {
                        ProgressView().controlSize(.small).frame(width: 28, height: 28).help("Refreshing…")
                            .accessibilityLabel("Refreshing weather")
                    }
                    Menu {
                        // SettingsLink is inert in the ⌃⌥W HotkeyPanel, so Settings opens the AppKit way (QA #3).
                        // Each item also closes the ⌃⌥W hotkey panel (QA build-41 F1).
                        Button(MenuSummary.unitToggleTitle(current: store.units.temperature)) {
                            store.toggleTemperatureUnit()
                        }
                        Divider()
                        Button("Settings…") { GlobalHotkey.closePanel(); AppExit.openSettings() }
                        Button(updates.busyTitle ?? "Check for Updates…") {
                            GlobalHotkey.closePanel()
                            UpdateAlerts.check()
                        }
                            .disabled(updates.isPending)
                        Divider()
                        Button("Quit Skyline") { GlobalHotkey.closePanel(); AppExit.perform(.menuBarQuit) }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(minWidth: 28, minHeight: 28).contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More: Temperature unit, Settings, Updates, Quit")
                    .accessibilityLabel("More options")
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.regular)
            .padding(.top, 8)
        }
        .padding(14)
        .frame(width: 344)
        // Hug the forecast. A flexible child (the scrolling hours) would otherwise grow to the
        // window, and the window would never be allowed to get shorter.
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size, initial: true) { _, new in
                        GlobalHotkey.noteContentSize(new)
                    }
            }
        }
        .id(store.clockStyle)
        .foregroundStyle(.white)
        .dropdownSurface(report: report)
        .environment(\.colorScheme, .dark)
        .background(DropdownWindowConfigurator(
            cornerRadius: DropdownShape.radius,
            onBecomeKey: {
                store.applyMenuExtra(.becameKey)
                Task { await store.dropdownOpened() }
            },
            onDismiss: { store.applyMenuExtra($0) },
            onPanelProbe: { store.menuExtraPanelPresence = $0 },
            onLayout: { GlobalHotkey.scheduleReanchor() }))
        .task { await store.dropdownOpened() }
        .onAppear { store.applyMenuExtra(.appeared) }
        .onDisappear { store.applyMenuExtra(.disappeared) }
    }

    static let amber = Color(red: 1.0, green: 0.76, blue: 0.24)

    private static func stormWeekday(_ date: Date, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEEE"
        return f.string(from: date)
    }

    /// QA hook: `-SkylineMenuMaxHeight 220` forces the scrolling case on a normal screen.
    private static var forcedDetailsHeight: CGFloat? {
        let forced = UserDefaults.standard.double(forKey: "SkylineMenuMaxHeight")
        return forced > 0 ? CGFloat(forced) : nil
    }

    @ViewBuilder
    private func details(_ report: WeatherReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            rainCard(report)
            hourly(report)
            conditionsGrid(report)
            daily(report).menuGlass()
            otherLocations(report)
        }
    }

    /// When rain is next expected, with the 2-hour curve when it's close.
    private func rainCard(_ report: WeatherReport) -> some View {
        let now = Date()
        let soon = Briefing.rainDueSoon(report, now: now)
        let text = MenuSummary.rainTiming(report, now: now, hourLabel: { Fmt.hour($0, report.timeZone) })
        return VStack(alignment: .leading, spacing: 6) {
            if let text {
                Label(text, systemImage: MenuSummary.rainSymbol(report, now: now))
                    .font(.callout.weight(.medium))
                    .symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Only when the quarters ahead are wet (a quarter that already ended drew an empty axis).
            if soon { MiniNowcast(report: report).frame(height: 46) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuGlass()
    }

    /// "Updated 5 min ago" (ticks while the dropdown is open), or "Offline · Updated 2 h ago".
    private func updatedLine(_ report: WeatherReport) -> some View {
        let offline = store.isOffline(report)
        let stale = store.isStale(report)
        return TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 4) {
                if offline { Image(systemName: "wifi.slash") }
                Text((offline ? "Offline · " : "") + DataAge.updatedText(report, now: context.date))
            }
            .font(.caption.weight(stale ? .semibold : .regular))
            .foregroundStyle(stale ? Color.orange : Color.white.opacity(0.75))
            .help(store.errors[report.location.id] ?? "Data from \(Fmt.dataTime(report.freshnessDate))")
        }
    }

    private func header(_ report: WeatherReport) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if report.location.isCurrentLocation { Image(systemName: "location.fill").font(.caption) }
                    Text(report.location.isCurrentLocation ? "My Location" : report.location.name).font(.headline)
                        .lineLimit(1)
                }
                if report.location.isCurrentLocation && report.location.name != "My Location" {
                    Text(report.location.name).font(.caption).opacity(0.85).lineLimit(1)
                }
                Text(report.current.condition.description).font(.callout.weight(.medium))
                // Only when it's at least 3° off (67° "feels like 68°" was noise).
                if let feels = MenuSummary.feelsLikeText(temperature: report.current.temperature,
                                                          apparent: report.current.apparentTemperature, units: store.units,
                                                          withUnit: true) {
                    Text(feels).font(.callout).opacity(0.9)
                }
                if let today = report.today {
                    Text("H:\(store.units.temperatureString(today.high, withUnit: true))  L:\(store.units.temperatureString(today.low, withUnit: true))")
                        .font(.callout.weight(.medium)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                // "Observed at KNYC, 12 min ago": the station reading "now" was anchored to. Hidden without one.
                if let badge = report.officialObservation {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        if let caption = badge.caption(at: context.date) {
                            Text(caption)
                                .font(.caption)
                                .opacity(0.75)
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .accessibilityLabel(badge.accessibilityText(at: context.date) ?? caption)
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 0) {
                WeatherSymbol(condition: report.current.condition, isDay: report.current.isDay, size: 34)
                Text(store.units.temperatureString(report.current.temperature, withUnit: true))
                    .font(.system(size: 50, weight: .thin))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .padding(.horizontal, 2)
    }

    private func hourly(_ report: WeatherReport) -> some View {
        let hours = Array(report.upcomingHours(count: 8).dropFirst().prefix(6))
        return HStack(spacing: 0) {
            ForEach(hours) { hour in
                VStack(spacing: 4) {
                    Text(Fmt.hour(hour.time, report.timeZone)).font(.caption2.weight(.semibold)).opacity(0.9)
                    WeatherSymbol(condition: hour.condition, isDay: hour.isDay, size: 18)
                        .frame(height: 20)
                    Text(store.units.temperatureString(hour.temperature, withUnit: true))
                        .font(.callout.weight(.semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.75)
                    // Columns are named by the hour's END time (Brian, Oct 17), like the rain line.
                    // A rain icon always shows its % (one cutoff, `HourlyDisplay`).
                    let pop = HourlyDisplay.popText(hour)
                    Text(pop ?? " ").font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.popBlue)
                        .accessibilityHidden(pop == nil)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 2)
        .menuGlass()
    }

    static let popBlue = Color(red: 0.55, green: 0.80, blue: 1.0)

    /// Wind, humidity, UV (or Rain today after dark), air quality, sunrise/sunset and pressure in a 3 × 2 grid.
    private func conditionsGrid(_ report: WeatherReport) -> some View {
        let tz = report.timeZone
        let tiles = MenuSummary.tiles(report, units: store.units, now: Date(), timeLabel: { Fmt.time($0, tz) })
        let rows = MenuSummary.tileRows(tiles)
        return Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(row) { tile in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Image(systemName: tile.symbol)
                                    .frame(width: 14, alignment: .center)
                                    .accessibilityHidden(true)
                                Text(tile.title).lineLimit(1)
                            }
                            .font(.caption2.weight(.semibold))
                            .opacity(0.85)
                            Text(tile.value)
                                .font(.callout.weight(.semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(tile.caption.isEmpty ? " " : tile.caption)
                                .font(.caption2)
                                .opacity(0.85)
                                .lineLimit(2)
                                .minimumScaleFactor(0.75)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 58, maxHeight: .infinity, alignment: .topLeading)
                        .menuGlass(cornerRadius: 14, padding: 8)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tile.spoken)
                    }
                    if row.count < MenuSummary.tileColumns {
                        ForEach(row.count..<MenuSummary.tileColumns, id: \.self) { _ in
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .gridCellUnsizedAxes(.vertical)
                        }
                    }
                }
            }
        }
    }

    /// The other saved locations, collapsed by default; one tap opens a city in the main window. A row
    /// whose data is stale is dimmed and says how old it is (they refresh on open when stale).
    @ViewBuilder
    private func otherLocations(_ report: WeatherReport) -> some View {
        let allOthers = store.allLocations.filter { $0.id != report.location.id }
        let others = allOthers.prefix(MenuSummary.otherCitiesLimit)
        if !others.isEmpty {
            VStack(spacing: 2) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { citiesExpanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text("Other cities").font(.callout.weight(.medium))
                        Text(MenuSummary.otherCitiesBadge(total: allOthers.count))
                            .font(.caption.weight(.semibold)).opacity(0.7)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).opacity(0.8)
                            .rotationEffect(.degrees(citiesExpanded ? 90 : 0))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel((citiesExpanded ? "Hide " : "Show ") + MenuSummary.otherCitiesSpoken(total: allOthers.count))
                if citiesExpanded {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        VStack(spacing: 2) {
                            ForEach(Array(others)) { location in
                                cityRow(location, now: context.date)
                            }
                            if allOthers.count > MenuSummary.otherCitiesLimit {
                                Button {
                                    AppExit.showMainWindow(); GlobalHotkey.closePanel(); NSApp.activate()
                                } label: {
                                    HStack {
                                        Text("Show all \(allOthers.count) in Skyline…")
                                        Spacer()
                                        Image(systemName: "arrow.up.forward").font(.caption2.weight(.semibold))
                                    }
                                    .font(.caption.weight(.medium))
                                    .opacity(0.8)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .menuGlass(padding: 4)
        }
    }

    private func cityRow(_ location: WeatherLocation, now: Date) -> some View {
        let r = store.reports[location.id]
        let age = r.flatMap { MenuSummary.rowAge($0, now: now, staleAfter: store.displayStaleAge(for: location.id)) }
        return Button {
            store.selectedID = location.id
            AppExit.showMainWindow(); GlobalHotkey.closePanel()
            NSApp.activate()
        } label: {
            HStack(spacing: 8) {
                Text(location.isCurrentLocation ? "My Location" : location.name).lineLimit(1)
                Spacer()
                if let age {
                    Label(age, systemImage: "clock").labelStyle(.titleAndIcon)
                        .font(.caption2.weight(.medium)).foregroundStyle(.orange)
                        .help("Data from \(r.map { Fmt.dataTime($0.freshnessDate) } ?? "")")
                }
                if let r { WeatherSymbol(condition: r.current.condition, isDay: r.current.isDay, size: 13) }
                Text(store.units.temperatureString(r?.current.temperature, withUnit: true)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(width: 52, alignment: .trailing)
            }
            .font(.callout)
            .opacity(age == nil ? 1 : 0.6)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func daily(_ report: WeatherReport) -> some View {
        let days = Array(report.upcomingDays().prefix(5))
        let low = days.map(\.low).min() ?? 0
        let high = days.map(\.high).max() ?? 1
        let now = Date()
        return VStack(spacing: 6) {
            ForEach(Array(days.enumerated()), id: \.element.id) { _, day in
                let label = DailyDateLabel.label(day: day.date, now: now, timeZone: report.timeZone)
                let caption = HourlyDisplay.dailyCaption(day, in: report, units: store.units, now: now)
                HStack(spacing: 6) {
                    Text(label.compactTitle)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: 52, alignment: .leading)
                    WeatherSymbol(condition: day.condition, isDay: true, size: 14)
                        .frame(width: 22)
                    Group {
                        if let caption {
                            switch caption {
                            case .snow(let text), .mix(let text):
                                Text(text).foregroundStyle(.white)
                            case .ice(let text), .chance(let text):
                                Text(text).foregroundStyle(Self.popBlue)
                            }
                        } else {
                            Text("")
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 34, alignment: .leading)
                    Text(store.units.temperatureString(day.low, withUnit: true)).opacity(0.8)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: 46, alignment: .trailing)
                    TemperatureRangeBar(rangeLow: low, rangeHigh: high, low: day.low, high: day.high,
                                        current: label.isToday ? report.current.temperature : nil)
                    Text(store.units.temperatureString(day.high, withUnit: true))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: 46, alignment: .trailing)
                }
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(MenuSummary.dailyRowSpoken(day, label: label, caption: caption, units: store.units))
                .onAppear { DailyDateLog.line(timeZone: report.timeZone, now: now, label: label) }
            }
        }
    }
}

/// Compact next-2-hours rain curve for the menu-bar dropdown (same interpolation as the main card).
struct MiniNowcast: View {
    let report: WeatherReport

    var body: some View {
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60)
        let samples = NowcastCurve.samples(report.minutely, from: start, minutes: 120, step: 2)
        VStack(spacing: 2) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                let pts = samples.enumerated().map { i, s in
                    CGPoint(x: w * CGFloat(i) / CGFloat(max(samples.count - 1, 1)), y: h - h * CGFloat(NowcastCurve.miniLevel(s.rate) / 3))
                }
                ZStack {
                    ForEach([1.0, 2.0], id: \.self) { l in
                        Rectangle().fill(.white.opacity(0.15)).frame(height: 0.5).position(x: w / 2, y: h - h * l / 3)
                    }
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: h))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: w, y: h))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.72, blue: 1.0).opacity(0.9),
                                                  Color(red: 0.36, green: 0.72, blue: 1.0).opacity(0.15)],
                                         startPoint: .top, endPoint: .bottom))
                }
            }
            HStack {
                Text("Now"); Spacer(); Text("1 h"); Spacer(); Text("2 h")
            }
            .font(.caption2.weight(.medium)).opacity(0.9)
        }
        .accessibilityLabel(MenuSummary.rainTiming(report, now: Date(), hourLabel: { Fmt.hour($0, report.timeZone) }) ?? "Rain chart")
    }
}

enum DropdownShape {
    /// Outer corners of the dropdown (MenuBarExtra panel and hotkey panel), Brian's 22 pt.
    static let radius: CGFloat = 22
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }
}

extension View {
    /// The dropdown's surface: one tinted Liquid Glass layer on macOS 26+, the sky gradient with its
    /// black wash before that. Either way clipped to 22 pt corners; the window itself is transparent
    /// (DropdownWindowConfigurator), so these are the corners you see.
    @ViewBuilder
    func dropdownSurface(report: WeatherReport?) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.tint(SkyPalette.glassTint(for: report)), in: DropdownShape.shape)
                .clipShape(DropdownShape.shape)
        } else {
            self.background {
                // Black wash keeps white text ≥ 4.5:1 on every sky (T6; tested via SkyColors.dropdownScrim).
                ZStack {
                    SkyPalette.gradient(for: report)
                    Color.black.opacity(SkyColors.dropdownScrim)
                }
            }
            .clipShape(DropdownShape.shape)
        }
    }

    /// Dropdown card: Liquid Glass on macOS 26 and later, a frosted material on older systems (polish 3).
    /// Static (no animation), so it costs nothing while the dropdown just sits open.
    @ViewBuilder
    func menuGlass(cornerRadius: CGFloat = 18, padding: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            // Build 57: the whole dropdown is one Liquid Glass surface; cards are flat on it (no glass
            // on glass, per Apple's guidance and the spec).
            self.padding(padding)
                .background(shape.fill(.white.opacity(0.08)))
                .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        } else {
            self.padding(padding)
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(Color.black.opacity(0.22))
                    }
                }
                .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        }
    }
}

private struct DropdownScrollSectionKey: LayoutValueKey {
    static let defaultValue = false
}

/// Vertical stack for the dropdown that measures every fixed row (header, alert, headline, footer) first,
/// then gives the single scrolling section its natural height when it fits on the status item's screen or
/// caps it via `DropdownPlacement.scrollHeight`. Pure layout: no state is written while measuring, so the
/// dropdown window never sizes itself from a stale height.
struct DropdownStack: Layout {
    var spacing: CGFloat
    var maxTotalHeight: CGFloat
    var forcedScrollMax: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 316
        let sizes = measure(subviews: subviews, width: width)
        let totalHeight = sizes.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, subviews.count - 1))
        return CGSize(width: width, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measure(subviews: subviews, width: bounds.width)
        var y = bounds.minY
        for (subview, size) in zip(subviews, sizes) {
            subview.place(at: CGPoint(x: bounds.minX, y: y),
                          proposal: ProposedViewSize(width: bounds.width, height: size.height))
            y += size.height + spacing
        }
    }

    private func measure(subviews: Subviews, width: CGFloat) -> [CGSize] {
        let itemProposal = ProposedViewSize(width: width, height: nil)
        var heights = [CGFloat](repeating: 0, count: subviews.count)
        var scrollIndex: Int?
        var fixedHeight: CGFloat = spacing * CGFloat(max(0, subviews.count - 1))

        for (i, subview) in subviews.enumerated() {
            let natural = subview.sizeThatFits(itemProposal).height
            heights[i] = natural
            if subview[DropdownScrollSectionKey.self] {
                scrollIndex = i
            } else {
                fixedHeight += natural
            }
        }

        if let i = scrollIndex {
            let natural = heights[i]
            if let forced = forcedScrollMax {
                heights[i] = min(natural, forced)
            } else {
                heights[i] = CGFloat(DropdownPlacement.scrollHeight(
                    natural: Double(natural),
                    fixed: Double(fixedHeight),
                    maxHeight: Double(maxTotalHeight)
                ))
            }
        }
        return heights.map { CGSize(width: width, height: $0) }
    }
}

/// 28 pt icon button for the dropdown footer (build 35).
private struct FooterIcon: View {
    let symbol: String, help: String, action: () -> Void
    init(_ symbol: String, help: String, action: @escaping () -> Void) { self.symbol = symbol; self.help = help; self.action = action }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).frame(minWidth: 28, minHeight: 28).contentShape(Rectangle())
        }
        .help(help)
        .accessibilityLabel(help)
    }
}
