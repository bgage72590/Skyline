import Foundation

/// The Ask Skyline conversation on screen: the last few questions about one place with their answers, oldest first.
///
/// It's a plain value, so what it keeps can be tested without a window: how many questions stay, what a follow-up
/// gets to see, and that one city's answers never show under another.
public struct AskSkylineThread: Sendable, Equatable {
    public struct Exchange: Identifiable, Sendable, Equatable {
        public let id: UUID
        public let question: String
        /// Nil while Skyline is still working it out.
        public fileprivate(set) var answer: String?
        /// A line for under the answer, when it is only the forecast. See `ForecastAssistantTurn.note`.
        public fileprivate(set) var note: String?

        public var isPending: Bool { answer == nil }
    }

    /// How many questions stay on screen. A follow-up can look back over the same ones.
    public static let limit = 6

    public private(set) var exchanges: [Exchange] = []
    /// The place these questions are about.
    public private(set) var placeID: String?

    public init() {}

    public var isEmpty: Bool { exchanges.isEmpty }

    /// The last question is still being answered. One at a time, so the answers stay in the order they were asked.
    public var isWaiting: Bool { exchanges.last?.isPending == true }

    /// What was asked and answered before, oldest first, so "what about Thursday?" has something to follow.
    public var earlier: [String] { exchanges.filter { !$0.isPending }.map(\.question) }

    /// What to show for a place: nothing, when the thread is about somewhere else.
    public func exchanges(about placeID: String) -> [Exchange] {
        self.placeID == placeID ? exchanges : []
    }

    /// Adds a question and returns its ID, for the answer to come back to. A question about another place starts the
    /// thread over. Nil when there is nothing to ask, or while the last question is still open.
    public mutating func ask(_ question: String, about placeID: String) -> Exchange.ID? {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else { return nil }
        if self.placeID != placeID {
            exchanges = []
            self.placeID = placeID
        }
        guard !isWaiting else { return nil }
        let exchange = Exchange(id: UUID(), question: asked)
        exchanges = Array((exchanges + [exchange]).suffix(Self.limit))
        return exchange.id
    }

    /// Fills in the answer to a question. False when that question is gone, because the thread was cleared or has
    /// moved to another place, so a late answer can't land in the wrong conversation.
    @discardableResult
    public mutating func answer(_ id: Exchange.ID, with text: String, note: String? = nil) -> Bool {
        guard let index = exchanges.firstIndex(where: { $0.id == id }) else { return false }
        exchanges[index].answer = text
        exchanges[index].note = note
        return true
    }

    /// Takes back a question that will get no answer.
    public mutating func withdraw(_ id: Exchange.ID) {
        exchanges.removeAll { $0.id == id }
    }

    /// Starts over, for the same place.
    public mutating func clear() {
        exchanges = []
    }
}
