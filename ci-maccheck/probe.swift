// Temporary: can this CI Mac run Apple's on-device model?
import Foundation
import FoundationModels

let model = SystemLanguageModel.default
print("MODEL availability: \(model.availability)")
let started = Date()
do {
    let session = LanguageModelSession(instructions: "Answer in one short sentence.")
    let reply = try await session.respond(to: "It is 38 degrees and raining. Do I need an umbrella?")
    print("MODEL reply in \(String(format: "%.1f", Date().timeIntervalSince(started)))s: \(reply.content)")
} catch {
    print("MODEL error: \(String(reflecting: error).prefix(400))")
}
