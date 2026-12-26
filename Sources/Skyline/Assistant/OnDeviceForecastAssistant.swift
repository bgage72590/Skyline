import Foundation
import SkylineCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Reads on-device model availability without letting a missing framework crash the app.
enum AskSkylineAvailabilityReader {
    static func state() -> OnDeviceModelState {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return OnDeviceModelProbe.read()
        }
        #endif
        return .unsupportedOS
    }

    static func providers() -> [any ForecastAssistantProvider] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return [OnDeviceForecastAssistant()]
        }
        #endif
        return []
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
enum OnDeviceModelProbe {
    static func read() -> OnDeviceModelState {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return .deviceNotEligible
            case .appleIntelligenceNotEnabled: return .appleIntelligenceNotEnabled
            case .modelNotReady: return .modelNotReady
            @unknown default: return .unknown
            }
        @unknown default:
            return .unknown
        }
    }
}

/// Holds a prewarmed single-turn session ready for the next question that needs the on-device model.
@available(macOS 26.0, *)
private actor OnDeviceSessionCache {
    static let shared = OnDeviceSessionCache()

    private var readingSession: LanguageModelSession?
    private var riskSession: LanguageModelSession?

    func prewarm() {
        guard OnDeviceModelProbe.read() == .available else { return }
        if readingSession == nil {
            let session = LanguageModelSession(instructions: Instructions { "\(AskReading.instructions)" })
            session.prewarm()
            readingSession = session
        }
        if riskSession == nil {
            let session = LanguageModelSession(instructions: Instructions { "\(AskRisk.instructions)" })
            session.prewarm()
            riskSession = session
        }
    }

    func takeReadingSession() -> LanguageModelSession {
        if let session = readingSession {
            readingSession = nil
            return session
        }
        return LanguageModelSession(instructions: Instructions { "\(AskReading.instructions)" })
    }

    func takeRiskSession() -> LanguageModelSession {
        if let session = riskSession {
            riskSession = nil
            return session
        }
        return LanguageModelSession(instructions: Instructions { "\(AskRisk.instructions)" })
    }

    /// Gets the next pair of sessions ready once a question has used one, so a second question doesn't pay for
    /// loading again. A session is single-turn and is never reused: each question still starts from the
    /// instructions alone.
    func restock() {
        prewarm()
    }
}

@available(macOS 26.0, *)
struct OnDeviceForecastAssistant: ForecastAssistantProvider {
    var kind: ForecastAssistantKind { .onDevice }

    func availability() -> ForecastAssistantAvailability {
        ForecastAssistantGate.availability(OnDeviceModelProbe.read())
    }

    func prewarm() async {
        await OnDeviceSessionCache.shared.prewarm()
    }

    /// Runs after an answer (or a failure), off to the side: nothing waits for it.
    private static func restock() {
        Task.detached(priority: .utility) { await OnDeviceSessionCache.shared.restock() }
    }

    /// The model picks from fixed choices, so there is no sentence of its own to check. Skyline writes the answer.
    func read(_ question: String) async throws -> AskReading {
        let session = await OnDeviceSessionCache.shared.takeReadingSession()
        defer { Self.restock() }
        let needs = try await session.respond(to: Prompt { "\(question)" }, generating: Needs.self,
                                              options: GenerationOptions(sampling: .greedy)).content
        return AskReading(subject: .init(rawValue: needs.subject) ?? .other, isOutdoors: needs.isOutdoors, needsCalm: needs.needsCalm,
                          needsClearSky: needs.needsClearSky, warmth: .init(rawValue: needs.warmth) ?? .any, light: .init(rawValue: needs.light) ?? .any)
    }

    func risk(_ question: String) async throws -> AskRisk {
        let session = await OnDeviceSessionCache.shared.takeRiskSession()
        defer { Self.restock() }
        return .init(rawValue: try await session.respond(to: Prompt { "\(question)" }, generating: Look.self,
                                                         options: GenerationOptions(sampling: .greedy)).content.kind) ?? .danger
    }
}

@available(macOS 26.0, *)
@Generable
private struct Look {
    @Guide(.anyOf(AskRisk.allCases.map(\.rawValue)))
    let kind: String
}

/// `AskReading` in the form the model fills in. The instructions explain each part.
@available(macOS 26.0, *)
@Generable
private struct Needs {
    @Guide(.anyOf(AskReading.Subject.allCases.map(\.rawValue)))
    let subject: String
    let isOutdoors: Bool
    let needsCalm: Bool
    let needsClearSky: Bool
    @Guide(.anyOf(AskReading.Warmth.allCases.map(\.rawValue)))
    let warmth: String
    @Guide(.anyOf(AskReading.Light.allCases.map(\.rawValue)))
    let light: String
}
#endif
