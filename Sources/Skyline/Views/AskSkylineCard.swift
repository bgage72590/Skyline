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

    private var exchanges: [AskSkylineThread.Exchange] {
        model.exchanges(about: report.location.id)
    }

    private var showsPresets: Bool {
        isFieldFocused && exchanges.isEmpty && !model.starterPrompts.isEmpty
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
        .padding(.vertical, isFieldFocused || !exchanges.isEmpty ? 12 : 10)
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
                Button(question) { ask(question) }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.10)))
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
        model.submit(question: text, report: report, units: units, accuracy: store.accuracy[report.location.id])
        isFieldFocused = true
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

    func submit(question: String, report: WeatherReport, units: DisplayUnits, accuracy: AccuracyReport?) {
        let placeID = report.location.id
        let earlier = thread.placeID == placeID ? thread.earlier : []
        guard let exchangeID = thread.ask(question, about: placeID) else { return }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        task?.cancel()
        let snapshot = ForecastGroundingSnapshot(report: report, units: units, now: Date(), accuracy: accuracy)
        let preference = ForecastAssistantPreferenceStore.read(.standard)
        let providers = AskSkylineAvailabilityReader.providers()
        task = Task { @MainActor in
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
