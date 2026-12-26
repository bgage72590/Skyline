import Foundation
import Testing
@testable import SkylineCore

struct AskUnavailableStormDetailsTests {
    private static let forecast = ForecastRepliesTests.december

    private func answer(_ question: String, after earlier: [String] = [],
                        forecast: ForecastGroundingSnapshot = Self.forecast) async -> String {
        let outcome = await ForecastAssistantSession.ask(question: question, earlier: earlier, snapshot: forecast,
                                                         providers: [], preference: .onDevice)
        switch outcome {
        case .answered(let turn, let provider):
            #expect(provider == nil)
            return turn.text
        case .empty:
            Issue.record("No answer to \(question)")
            return ""
        }
    }

    @Test(arguments: [
        "what is the storm's track?",
        "what’s the storm’s track?",
        "where is the storm heading?",
        "what path is the storm taking?",
        "what is the hurricane's category?",
        "what is Hurricane Milton's category?",
        "what is hurricane milton's category?",
        "where is the storm coming from?",
        "where will the storm go next?",
        "which direction is the storm moving?",
        "show me the storm's trajectory",
        "what is the storm's name?",
        "where is the eye of the hurricane?",
        "what is the hurricane's central pressure?",
        "what is the pressure at the center of the hurricane?",
        "am I in the hurricane's cone?",
        "which other cities will the storm hit?",
        "when will the hurricane make landfall?",
        "how far away is the storm?",
        "how fast is the storm moving?",
        "how far away is the lightning?",
        "what is the lightning strike distance?",
        "how big will the hail be?",
        "where is the rain coming from?",
        "what is the storm's rotation?"
    ])
    func unavailableDetailsAreSaidPlainly(_ question: String) async {
        let first = await answer("is there a storm coming?")
        #expect(first.hasPrefix("Yes."), "\(first)")
        let summary = String(first.dropFirst("Yes. ".count))
        for earlier in [[], ["is there a storm coming?"]] {
            let reply = await answer(question, after: earlier)
            #expect(reply.hasPrefix("Skyline only has the local point forecast for New York"), "\(question) → \(reply)")
            #expect(!reply.contains(summary), "\(question) → \(reply)")
            #expect(!reply.contains("The worst of it"), "\(question) → \(reply)")
            #expect(!reply.hasPrefix("Yes") && !reply.hasPrefix("No"), "\(question) → \(reply)")
        }
    }

    @Test(arguments: [
        "where is it heading?",
        "and where is it coming from?",
        "what's its path?",
        "what is its category?",
        "which direction is it moving?"
    ])
    func followUpPronounsReferToTheStorm(_ question: String) async {
        let reply = await answer(question, after: ["is there a storm coming?"])
        #expect(reply.hasPrefix("Skyline only has the local point forecast"), "\(question) → \(reply)")
    }

    @Test func trackSuggestsRadarAndTimeFollowUpKeepsTheQuestion() async {
        let track = await answer("what is the storm's track?", after: ["is there a storm coming?"])
        #expect(track.contains("not the storm's track or path"))
        #expect(track.contains("Radar tab"))
        let later = await answer("what about tomorrow?", after: ["is there a storm coming?", "what is the storm's track?"])
        #expect(later == track, "\(later)")
        let settled = ForecastAnswers.answer(AskQuestion("what is the storm's track?", Self.forecast), Self.forecast)
        #expect(settled.isSettled)
    }

    @Test(arguments: [
        "is there a storm coming?",
        "when will the storm start?",
        "when will the storm be over?",
        "will the storm miss us?",
        "how bad is the storm?",
        "is the storm heading our way?",
        "which direction is the wind blowing during the storm?",
        "will it rain tomorrow?",
        "what is the storm's worst time?"
    ])
    func localForecastQuestionsStillGetLocalAnswers(_ question: String) async {
        let reply = await answer(question, after: ["is there a storm coming?"])
        #expect(!reply.contains("only has the local point forecast"), "\(question) → \(reply)")
        #expect(!reply.isEmpty)
    }

    @Test func safetyAdviceStillComesFirst() async {
        let reply = await answer("is it safe to swim during a thunderstorm", forecast: ForecastRepliesTests.july)
        #expect(reply.contains("30 minutes"), "\(reply)")
        let tornado = await answer("there's a tornado, where is it heading?")
        #expect(tornado.contains("basement"), "\(tornado)")
    }
}
