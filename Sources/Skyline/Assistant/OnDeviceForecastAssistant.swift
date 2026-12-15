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

    func answer(_ question: ForecastQuestion, onSnapshot: @escaping @Sendable (String) -> Void) async -> ForecastAssistantTurn {
        guard availability().isAvailable else {
            return finish(ForecastAssistantCopy.failure(.unavailable), grounded: false, onSnapshot: onSnapshot)
        }
        if question.context.sketch.tool == .unsupported {
            return finish(ForecastAssistantCopy.uncovered(), grounded: true, onSnapshot: onSnapshot)
        }
        let log = GroundingLog()
        let snapshot = question.snapshot
        let fixed = question.context.sketch.arguments
        let fact = ForecastGrounding.call(tool: question.context.sketch.tool, arguments: fixed, snapshot: snapshot)
        let tools = Self.tools(for: question.context.sketch, snapshot: snapshot, log: log, fixed: fixed)
        let instructionText = question.context.instructions
        let promptText = question.context.prompt
        let session = LanguageModelSession(tools: tools, instructions: Instructions {
            "\(instructionText)"
        })
        let prompt = Prompt { "\(promptText)" }
        var latest = ""
        do {
            let stream = session.streamResponse(to: prompt, generating: String.self, includeSchemaInPrompt: false)
            for try await partial in stream {
                try Task.checkCancellation()
                latest = partial.content
            }
        } catch is CancellationError {
            return ForecastAssistantTurn(text: "", grounded: false, snapshots: [])
        } catch {
            return finish(ForecastAssistantCopy.failure(Self.classify(error)), grounded: false, onSnapshot: onSnapshot)
        }
        let toolText = log.text.isEmpty ? fact.text : log.text
        let location = snapshot.report.location.name
        let trimmed = latest.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && ForecastAnswerGuard.measuresAreInToolText(answer: trimmed, toolText: toolText) {
            return finish(trimmed, grounded: true, onSnapshot: onSnapshot)
        }
        let spoken = ForecastGrounding.displayText(fact)
        if !spoken.isEmpty {
            return finish(spoken, grounded: fact.canAnswer, onSnapshot: onSnapshot)
        }
        return finish(ForecastAssistantCopy.ungrounded(location: location), grounded: false, onSnapshot: onSnapshot)
    }

    /// Only the tool the question asked for. A sun question cannot fetch the temperature window.
    private static func tools(for sketch: QuestionSketch, snapshot: ForecastGroundingSnapshot,
                              log: GroundingLog, fixed: ForecastToolArguments) -> [any Tool] {
        switch sketch.tool {
        case .hourlyWindow:
            return [HourlyWindowTool(snapshot: snapshot, log: log)]
        case .dailySummary:
            return [DailySummaryTool(snapshot: snapshot, log: log, focus: sketch.focus)]
        case .rainTiming:
            return [RainTimingTool(snapshot: snapshot, log: log)]
        case .confidence:
            return [ConfidenceTool(snapshot: snapshot, log: log)]
        case .sky, .wind, .snowIce, .humidity, .daylight, .uv:
            return [TopicTool(snapshot: snapshot, log: log, fixed: fixed, kind: sketch.tool)]
        case .unsupported:
            return []
        }
    }

    private func finish(_ text: String, grounded: Bool, onSnapshot: @escaping @Sendable (String) -> Void) -> ForecastAssistantTurn {
        onSnapshot(text)
        return ForecastAssistantTurn(text: text, grounded: grounded, snapshots: [text])
    }

    /// Avoid naming error cases that moved between OS releases. The user sees a short sentence either way.
    private static func classify(_ error: Error) -> ForecastModelFailure {
        let blob = String(reflecting: error).lowercased()
        if blob.contains("context") { return .contextTooLarge }
        if blob.contains("guardrail") || blob.contains("refusal") { return .refused }
        if blob.contains("unavailable") || blob.contains("notready") || blob.contains("assetsunavailable") {
            return .unavailable
        }
        return .other
    }
}

@available(macOS 26.0, *)
private final class GroundingLog: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [String] = []

    func append(_ text: String) {
        lock.lock()
        chunks.append(text)
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return chunks.joined(separator: "\n")
    }
}

@available(macOS 26.0, *)
private struct HourlyWindowTool: Tool {
    let snapshot: ForecastGroundingSnapshot
    let log: GroundingLog
    let name = "hourlyWindow"
    var description: String { ForecastToolCatalog.description(for: .hourlyWindow) }

    @Generable
    struct Arguments {
        @Guide(description: "Days after today. 0 is today.")
        let dayOffset: Int
        @Guide(description: "Local hour to start, 0 through 23.")
        let startHour: Int
        @Guide(description: "How many hours, 1 through 8.")
        let hours: Int
    }

    func call(arguments: Arguments) async throws -> String {
        let result = ForecastGrounding.call(
            tool: .hourlyWindow,
            arguments: ForecastToolArguments(dayOffset: arguments.dayOffset, startHour: arguments.startHour, hours: arguments.hours),
            snapshot: snapshot
        )
        log.append(result.text)
        return result.text
    }
}

@available(macOS 26.0, *)
private struct DailySummaryTool: Tool {
    let snapshot: ForecastGroundingSnapshot
    let log: GroundingLog
    let focus: String
    let name = "dailySummary"
    var description: String { ForecastToolCatalog.description(for: .dailySummary) }

    @Generable
    struct Arguments {
        @Guide(description: "Days after today. 0 is today.")
        let dayOffset: Int
        @Guide(description: "How many days, 1 through 7.")
        let dayCount: Int
    }

    func call(arguments: Arguments) async throws -> String {
        let result = ForecastGrounding.call(
            tool: .dailySummary,
            arguments: ForecastToolArguments(dayOffset: arguments.dayOffset, dayCount: arguments.dayCount, focus: focus),
            snapshot: snapshot
        )
        log.append(result.text)
        return result.text
    }
}

@available(macOS 26.0, *)
private struct RainTimingTool: Tool {
    let snapshot: ForecastGroundingSnapshot
    let log: GroundingLog
    let name = "rainTiming"
    var description: String { ForecastToolCatalog.description(for: .rainTiming) }

    @Generable
    struct Arguments {
        @Guide(description: "Days after today. 0 is today.")
        let dayOffset: Int
        @Guide(description: "Local hour to start, 0 through 23.")
        let startHour: Int
        @Guide(description: "How many hours, 1 through 8.")
        let hours: Int
    }

    func call(arguments: Arguments) async throws -> String {
        let result = ForecastGrounding.call(
            tool: .rainTiming,
            arguments: ForecastToolArguments(dayOffset: arguments.dayOffset, startHour: arguments.startHour, hours: arguments.hours),
            snapshot: snapshot
        )
        log.append(result.text)
        return result.text
    }
}

@available(macOS 26.0, *)
private struct ConfidenceTool: Tool {
    let snapshot: ForecastGroundingSnapshot
    let log: GroundingLog
    let name = "confidence"
    var description: String { ForecastToolCatalog.description(for: .confidence) }

    @Generable
    struct Arguments {
        @Guide(description: "Days after today. 0 is today.")
        let dayOffset: Int
    }

    func call(arguments: Arguments) async throws -> String {
        let result = ForecastGrounding.call(
            tool: .confidence,
            arguments: ForecastToolArguments(dayOffset: arguments.dayOffset),
            snapshot: snapshot
        )
        log.append(result.text)
        return result.text
    }
}

@available(macOS 26.0, *)
private struct TopicTool: Tool {
    let snapshot: ForecastGroundingSnapshot
    let log: GroundingLog
    /// The window and focus Skyline already chose. The model phrases this result; it does not pick a different fact.
    let fixed: ForecastToolArguments
    let kind: ForecastToolName
    var name: String { kind.rawValue }
    var description: String { ForecastToolCatalog.description(for: kind) }

    @Generable
    struct Arguments {
        @Guide(description: "Days after today. 0 is today.")
        let dayOffset: Int
    }

    func call(arguments: Arguments) async throws -> String {
        _ = arguments
        let result = ForecastGrounding.call(tool: kind, arguments: fixed, snapshot: snapshot)
        log.append(result.text)
        return result.text
    }
}
#endif
