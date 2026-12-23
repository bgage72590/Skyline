import Foundation

/// Role of each city's last network load, and how old its forecast was allowed to get at that moment. The age
/// banner keeps the background threshold until a fresh-cadence attempt is recorded for that city. The next
/// attempt replaces what is stored; nothing clears the book.
public struct FreshAttemptBook: Equatable, Sendable {
    public var lastAttemptRole: [String: RefreshPlanner.Role]
    /// The threshold in force at the last fresh-cadence attempt.
    public private(set) var lastStaleAfter: [String: TimeInterval] = [:]

    public init(lastAttemptRole: [String: RefreshPlanner.Role] = [:]) {
        self.lastAttemptRole = lastAttemptRole
    }

    public mutating func recordAttempt(id: String, role: RefreshPlanner.Role, staleAfter: TimeInterval? = nil) {
        lastAttemptRole[id] = role
        lastStaleAfter[id] = role == .freshCadence ? staleAfter : nil
    }

    /// Background threshold when the city is fresh-cadence but its last attempt was background
    /// (or it has not been attempted). Otherwise the threshold for `currentRole`.
    ///
    /// Opening the window tightens the threshold at once, but what's on screen was fetched on the slower
    /// schedule of a closed one. It keeps the allowance it was fetched under until the refresh that the change
    /// starts has been tried, so nothing fades for the second or two that takes.
    public func displayStaleAfter(id: String, currentRole: RefreshPlanner.Role, refreshMinutes: Int,
                                  reuse: TimeInterval = WeatherService.TTL.forecast) -> TimeInterval {
        guard currentRole == .freshCadence, lastAttemptRole[id] == .freshCadence else {
            return DataAge.staleAfter(refreshMinutes: refreshMinutes, role: .background)
        }
        return max(DataAge.staleAfter(refreshMinutes: refreshMinutes, reuse: reuse), lastStaleAfter[id] ?? 0)
    }
}
