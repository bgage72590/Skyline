import Foundation

/// What Skyline says to a question.
public struct ForecastAnswerDraft: Sendable, Equatable {
    public var spoken: String
    /// False when the forecast itself is missing.
    public var canAnswer: Bool

    public init(spoken: String, canAnswer: Bool) {
        self.spoken = spoken
        self.canAnswer = canAnswer
    }
}

/// Skyline's own answers.
public enum ForecastAnswers {
    public static func draft(question: String, snapshot: ForecastGroundingSnapshot) -> ForecastAnswerDraft {
        answer(AskQuestion(question, snapshot), snapshot).draft
    }

    /// Skyline's own answer, and whether it settles the question. When it doesn't, the on-device model reads what the
    /// person has in mind, and this answer is what shows if the model can't.
    static func answer(_ question: AskQuestion, _ snapshot: ForecastGroundingSnapshot) -> (draft: ForecastAnswerDraft, isSettled: Bool) {
        let replies = ForecastReplies(question), hasForecast = !snapshot.report.hourly.isEmpty
        if let reply = replies.answer() { return (ForecastAnswerDraft(spoken: reply.text, canAnswer: hasForecast), reply.isSpecific) }
        if let reply = replies.unknownPlan() { return (ForecastAnswerDraft(spoken: reply.text, canAnswer: hasForecast), true) }
        if replies.isGrave { return (ForecastAnswerDraft(spoken: ForecastAssistantCopy.notWeather, canAnswer: hasForecast), true) }
        guard hasForecast else { return (ForecastAnswerDraft(spoken: replies.withoutForecast(), canAnswer: false), true) }
        // Flight times and closings are settled too, because the model can't see those either.
        return (ForecastAnswerDraft(spoken: ForecastAssistantCopy.uncovered(), canAnswer: true), QuestionSketchParser.isUnanswerable(question.original))
    }
}
