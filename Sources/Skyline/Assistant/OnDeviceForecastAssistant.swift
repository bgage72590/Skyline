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

@available(macOS 26.0, *)
struct OnDeviceForecastAssistant: ForecastAssistantProvider {
    var kind: ForecastAssistantKind { .onDevice }

    func availability() -> ForecastAssistantAvailability {
        ForecastAssistantGate.availability(OnDeviceModelProbe.read())
    }

    /// The model picks from fixed choices, so there is no sentence of its own to check. Skyline writes the answer.
    func read(_ question: String) async throws -> AskReading {
        let session = LanguageModelSession(instructions: Instructions { "\(AskReading.instructions)" })
        let needs = try await session.respond(to: Prompt { "\(question)" }, generating: Needs.self,
                                              options: GenerationOptions(sampling: .greedy)).content
        return AskReading(subject: .init(rawValue: needs.subject) ?? .other, isOutdoors: needs.isOutdoors, needsCalm: needs.needsCalm,
                          needsClearSky: needs.needsClearSky, warmth: .init(rawValue: needs.warmth) ?? .any, light: .init(rawValue: needs.light) ?? .any)
    }

    func risk(_ question: String) async throws -> AskRisk {
        let session = LanguageModelSession(instructions: Instructions { "\(AskRisk.instructions)" })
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
