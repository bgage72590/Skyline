import AppKit
import Observation
import SwiftUI
import SkylineCore

/// Compact Ask Skyline bar for the selected city. Available on every Mac: Skyline's own rules settle most questions
/// on-device without requiring Apple Intelligence, and when the on-device model is available it prewarms on focus.
struct AskSkylineCard: View {
    let report: WeatherReport
    let units: DisplayUnits
    @Bindable var model: AskSkylineModel
    @Environment(WeatherStore.self) private var store
    @FocusState private var isFieldFocused: Bool
    @State private var isPressingPreset = false

    private var exchanges: [AskSkylineThread.Exchange] {
        model.exchanges(about: report.location.id)
    }

    private var showsPresets: Bool {
        (isFieldFocused || isPressingPreset) && exchanges.isEmpty && !model.starterPrompts.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            inputBar
            if showsPresets {
                presetsGrid
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if !exchanges.isEmpty {
                exchangesSection
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isFieldFocused || isPressingPreset || !exchanges.isEmpty ? 12 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .animation(.easeOut(duration: 0.16), value: isFieldFocused)
        .animation(.easeOut(duration: 0.16), value: exchanges.count)
        .onAppear {
            refreshPresets()
        }
        .onChange(of: report.location.id) {
            refreshPresets()
        }
        .onChange(of: report.fetchedAt) {
            refreshPresets()
        }
        .onChange(of: isFieldFocused) { _, focused in
            if focused {
                refreshPresets()
                model.prewarm()
            }
        }
    }

    private var inputBar: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "sparkles")
                .font(.callout.weight(.medium))
                .foregroundStyle(Glass.secondaryText)
            TextField("Ask Skyline about \(report.location.name)…", text: $model.draft)
                .textFieldStyle(.plain)
                .foregroundStyle(.white)
                .focused($isFieldFocused)
                .onSubmit { ask(model.draft) }
                .accessibilityIdentifier("ask-skyline-field")
            if !exchanges.isEmpty {
                Button("Clear") {
                    model.clear()
                    isFieldFocused = true
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(Glass.secondaryText)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .accessibilityIdentifier("ask-skyline-clear")
            }
            Button("Ask") { ask(model.draft) }
                .buttonStyle(.plain)
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.16)))
                .disabled(model.isWaiting || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("ask-skyline-submit")
        }
    }

    private var presetsGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
            alignment: .leading,
            spacing: 8
        ) {
            ForEach(model.starterPrompts, id: \.self) { question in
                Button { ask(question) } label: {
                    Text(question)
                        .font(.caption)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.10)))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .background(PresetPressObserver(enabled: !model.isWaiting) { pressing in
                    isPressingPreset = pressing
                })
                .disabled(model.isWaiting)
            }
        }
    }

    @ViewBuilder
    private var exchangesSection: some View {
        Rectangle().fill(.white.opacity(0.16)).frame(height: 0.5)
        if exchanges.count > 3 {
            ScrollViewReader { proxy in
                ScrollView {
                    exchangesList
                        .padding(.trailing, 4)
                }
                .frame(height: 240)
                .onChange(of: exchanges.last?.id) { _, id in
                    if let id {
                        withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
                .onChange(of: exchanges.last?.answer) { _, _ in
                    if let id = exchanges.last?.id {
                        withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
            }
        } else {
            exchangesList
        }
    }

    private var exchangesList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(exchanges) { exchange in
                VStack(alignment: .leading, spacing: 4) {
                    Text(exchange.question)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Glass.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if exchange.isPending {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Checking the forecast…")
                                .font(.callout)
                                .foregroundStyle(Glass.secondaryText)
                        }
                        .accessibilityIdentifier("ask-skyline-loading")
                    } else if let answer = exchange.answer {
                        Text(answer)
                            .font(.callout)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("ask-skyline-answer")
                        if let note = exchange.note {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(Glass.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(exchange.id)
            }
        }
    }

    private func refreshPresets() {
        model.refreshStarterPrompts(report: report, units: units, accuracy: store.accuracy[report.location.id])
    }

    private func ask(_ text: String) {
        model.submit(question: text, report: report, units: units, accuracy: store.accuracy[report.location.id],
                     others: AskSkylineModel.otherCities(store, besides: report.location),
                     verifier: store.service.verifier)
        isFieldFocused = true
    }
}

/// Pressing a suggestion takes focus away from the text field before the mouse is released.
/// Keep the button mounted until that press ends, without intercepting its mouse, keyboard, or accessibility events.
private struct PresetPressObserver: NSViewRepresentable {
    let enabled: Bool
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.enabled = enabled
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.enabled = enabled
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.stop()
    }

    final class ProbeView: NSView {
        var enabled = true
        var onChange: ((Bool) -> Void)?
        private var monitor: Any?
        private var observers: [NSObjectProtocol] = []
        private var pressing = false
        private var pressGeneration = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handle(event)
                }
                return event
            }
            let center = NotificationCenter.default
            for (name, object) in [
                (NSWindow.willCloseNotification, window as AnyObject),
                (NSWindow.didResignKeyNotification, window as AnyObject),
                (NSApplication.didResignActiveNotification, NSApp as AnyObject)
            ] {
                observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.finish() }
                })
            }
        }

        private func handle(_ event: NSEvent) {
            switch event.type {
            case .leftMouseDown:
                finish()
                guard enabled, let window, event.window === window,
                      !isHiddenOrHasHiddenAncestor else { return }
                let point = convert(event.locationInWindow, from: nil)
                guard bounds.contains(point), visibleRect.contains(point),
                      RoundedRectangle(cornerRadius: 8, style: .continuous).path(in: bounds).contains(point) else { return }
                pressing = true
                pressGeneration += 1
                onChange?(true)
            case .leftMouseUp:
                guard pressing else { return }
                // The monitor runs before the event reaches the button. End tracking after delivery.
                let generation = pressGeneration
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pressGeneration == generation else { return }
                    self.finish()
                }
            default:
                break
            }
        }

        private func finish() {
            guard pressing else { return }
            pressing = false
            onChange?(false)
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
            if pressing {
                pressing = false
                let callback = onChange
                DispatchQueue.main.async { callback?(false) }
            }
        }
    }
}

/// In-memory question state for one open city. Nothing here is written to UserDefaults.
@MainActor
@Observable
final class AskSkylineModel {
    var draft = ""
    var thread = AskSkylineThread()
    var starterPrompts: [String] = []
    private var task: Task<Void, Never>?
    private var prewarmTask: Task<Void, Never>?

    var isWaiting: Bool { thread.isWaiting }

    func exchanges(about placeID: String) -> [AskSkylineThread.Exchange] {
        thread.exchanges(about: placeID)
    }

    func refreshStarterPrompts(report: WeatherReport, units: DisplayUnits, accuracy: AccuracyReport?) {
        let snapshot = ForecastGroundingSnapshot(report: report, units: units, now: Date(), accuracy: accuracy)
        starterPrompts = AskSkylinePresets.starterPrompts(for: snapshot)
    }

    func prewarm() {
        guard prewarmTask == nil else { return }
        let preference = ForecastAssistantPreferenceStore.read(.standard)
        let providers = AskSkylineAvailabilityReader.providers()
        prewarmTask = Task {
            await ForecastAssistantSession.prewarm(providers: providers, preference: preference)
            await MainActor.run { self.prewarmTask = nil }
        }
    }

    func clear() {
        task?.cancel()
        task = nil
        thread.clear()
    }

    /// The other saved cities and the forecasts the app already holds for them, for a question across cities.
    /// Nothing is fetched. A city with no forecast yet is left out.
    static func otherCities(_ store: WeatherStore, besides here: WeatherLocation) -> [ForecastGroundingSnapshot.City] {
        store.allLocations.compactMap { city in
            guard city.id != here.id, city.name.caseInsensitiveCompare(here.name) != .orderedSame,
                  let report = store.reports[city.id] else { return nil }
            return ForecastGroundingSnapshot.City(name: city.name, report: report)
        }
    }

    /// What this city's station measured over the last two days, from what is already on this Mac: the readings
    /// behind the "now" temperature and the ones saved for checking forecasts. No request is made.
    private static func observed(at location: WeatherLocation, verifier: ForecastVerifier?, now: Date) async -> ObservedWeather? {
        let key = VerificationKey.key(for: location)
        let since = now.addingTimeInterval(-ObservedWeather.lookBack)
        let official = await OfficialObservationFeed.shared.snapshot(key)
        let stored = await verifier?.storedObservations(key, since: since) ?? []
        let station = await verifier?.officialStationIfKnown(for: key, cityElevationM: nil)
        return ObservedWeather.merged(official: official, stored: stored, station: station, since: since)
    }

    func submit(question: String, report: WeatherReport, units: DisplayUnits, accuracy: AccuracyReport?,
                others: [ForecastGroundingSnapshot.City] = [], verifier: ForecastVerifier? = nil) {
        let placeID = report.location.id
        let earlier = thread.placeID == placeID ? thread.earlier : []
        guard let exchangeID = thread.ask(question, about: placeID) else { return }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        task?.cancel()
        let now = Date()
        let location = report.location
        let preference = ForecastAssistantPreferenceStore.read(.standard)
        let providers = AskSkylineAvailabilityReader.providers()
        task = Task { @MainActor in
            var snapshot = ForecastGroundingSnapshot(report: report, units: units, now: now, accuracy: accuracy, others: others)
            // The saved readings are read only for a question that could be about the weather so far.
            if ObservedWeather.mayBeAsked(trimmed) || earlier.last.map(ObservedWeather.mayBeAsked) == true {
                snapshot.observed = await Self.observed(at: location, verifier: verifier, now: now)
                guard !Task.isCancelled else { return }
            }
            let outcome = await ForecastAssistantSession.ask(
                question: trimmed,
                earlier: earlier,
                snapshot: snapshot,
                providers: providers,
                preference: preference
            )
            guard !Task.isCancelled else { return }
            switch outcome {
            case .empty:
                self.thread.withdraw(exchangeID)
            case .answered(let turn, _):
                self.thread.answer(exchangeID, with: turn.text, note: turn.note)
            }
        }
    }
}
