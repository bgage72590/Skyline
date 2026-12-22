import Observation
import SwiftUI
import SkylineCore

/// Question box for the selected city. Hidden when the on-device model cannot exist on this Mac.
struct AskSkylineCard: View {
    let report: WeatherReport
    let units: DisplayUnits
    @Bindable var model: AskSkylineModel
    @Environment(WeatherStore.self) private var store

    var body: some View {
        Group {
            switch model.gate {
            case .hidden:
                EmptyView()
            case .explain(let message):
                Card(title: "Ask Skyline", systemImage: "sparkles") {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .ready:
                questionCard
            }
        }
        .onAppear { model.refreshGate() }
    }

    private var questionCard: some View {
        Card(title: "Ask Skyline", systemImage: "sparkles") {
            VStack(alignment: .leading, spacing: 10) {
                Text(report.location.name)
                    .font(.caption)
                    .foregroundStyle(Glass.secondaryText)
                HStack(alignment: .center, spacing: 8) {
                    TextField("Ask about this forecast", text: $model.draft)
                        .textFieldStyle(.plain)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
                        .onSubmit { ask(model.draft) }
                        .disabled(model.running)
                        .accessibilityIdentifier("ask-skyline-field")
                    Button("Ask") { ask(model.draft) }
                        .buttonStyle(.plain)
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                        .disabled(model.running || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("ask-skyline-submit")
                }
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(AskSkylinePresets.questions, id: \.self) { question in
                        Button(question) { ask(question) }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.10)))
                            .disabled(model.running)
                    }
                }
                if model.running {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Checking the forecast…")
                            .font(.callout)
                            .foregroundStyle(Glass.secondaryText)
                    }
                    .accessibilityIdentifier("ask-skyline-loading")
                }
                if !model.answer.isEmpty {
                    Text(model.answer)
                        .font(.callout)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("ask-skyline-answer")
                }
            }
        }
    }

    private func ask(_ text: String) {
        model.submit(question: text, report: report, units: units, accuracy: store.accuracy[report.location.id])
    }
}

/// In-memory question state for one open city. Nothing here is written to UserDefaults.
@MainActor
@Observable
final class AskSkylineModel {
    var draft = ""
    var answer = ""
    var running = false
    var gate: ForecastAssistantGate.Presentation = .hidden
    /// What was already asked about this city, so "what about Thursday?" has something to follow.
    private var earlier: [String] = []
    private var generation = UUID()
    private var task: Task<Void, Never>?

    init() { refreshGate() }

    func refreshGate() {
        let preference = ForecastAssistantPreferenceStore.read(.standard)
        let providers = AskSkylineAvailabilityReader.providers()
        let selection = ForecastAssistantRouter.select(
            preference: preference,
            candidates: providers.map { ForecastAssistantCandidate(kind: $0.kind, availability: $0.availability()) }
        )
        gate = ForecastAssistantGate.presentation(selection)
    }

    func submit(question: String, report: WeatherReport, units: DisplayUnits, accuracy: AccuracyReport?) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        task?.cancel()
        let token = UUID()
        generation = token
        draft = trimmed
        answer = ""
        running = true
        let snapshot = ForecastGroundingSnapshot(report: report, units: units, now: Date(), accuracy: accuracy)
        let preference = ForecastAssistantPreferenceStore.read(.standard)
        let providers = AskSkylineAvailabilityReader.providers()
        let earlier = earlier
        self.earlier = (earlier + [trimmed]).suffix(6)
        task = Task { @MainActor in
            let outcome = await ForecastAssistantSession.ask(
                question: trimmed,
                earlier: earlier,
                snapshot: snapshot,
                providers: providers,
                preference: preference
            )
            guard token == self.generation else { return }
            self.running = false
            switch outcome {
            case .empty:
                break
            case .unavailable(let reason):
                self.answer = ForecastAssistantCopy.explanation(reason)
                self.gate = ForecastAssistantGate.presentation(.unavailable(reason))
            case .answered(let turn, _):
                self.answer = turn.text
            }
        }
    }
}
