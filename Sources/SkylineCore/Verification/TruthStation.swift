import Foundation

/// One truth station per city.
///
/// Each Mac picks and caches its own verification station, and a checked pair used to say nothing about which
/// station its reading came from. Two Macs on two stations then scored the same city hour against two
/// different temperatures, and the cross-Mac collapse kept whichever copy was issued first, so the truth
/// series jumped between stations from hour to hour.
///
/// A pair now carries its station (`ObservedHour.stationID`), and scoring and learning read one station at
/// a time. Which one is worked out here from the pairs alone, so every Mac that holds the same merged set
/// arrives at the same answer, whatever order the pairs reached it in:
///
/// 1. The city starts on the lowest id among the stations seen in the first 36 hours of the set.
/// 2. It stays there. Another station's pairs for the same hours are left out of scoring.
/// 3. It moves only when its station has said nothing for 36 hours while another kept reporting. The move
///    is to the lowest id among the stations heard in that silence, and counts from the old station's last
///    pair, so the hours of the silence are scored against a station that was there for them.
///
/// The lowest id is an arbitrary choice and a deliberate one. It does not depend on how many pairs each Mac
/// has collected, so a city whose two Macs are on two stations does not change station when one of them
/// sleeps for a night and the other gets ahead, or when a late sync fills the first one's hours back in.
/// It also holds as the oldest pairs age out: the start of the set moves a day at a time, and the only way
/// the lowest id stops being among the first stations seen is the 36-hour silence that rule 3 moves on.
/// Two stations do not last in any case. A Mac choosing its station again takes the city's current one
/// when it can (`NWSObservationParser.verificationStation(_:near:preferring:)`).
///
/// Pairs saved before the station was kept have no id. Nothing can be said about them, so they are scored
/// as before.
public enum TruthStation {
    /// How long a city's station has to be silent, while another reports, before the city changes station.
    public static let silenceBeforeSwitch: TimeInterval = 36 * 3600

    /// A station id as it is stored: trimmed, upper case, nil when empty.
    public static func normalized(_ id: String?) -> String? {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !id.isEmpty else { return nil }
        return id
    }

    /// One pair's station and valid hour.
    public struct Sighting: Hashable, Sendable {
        public var stationID: String
        public var valid: Date

        public init(stationID: String, valid: Date) {
            self.stationID = stationID; self.valid = valid
        }
    }

    /// A stretch of hours scored against one station: those valid after `after`, up to the next span.
    public struct Span: Hashable, Sendable {
        public var stationID: String
        /// Exclusive. `.distantPast` on the first span.
        public var after: Date

        public init(stationID: String, after: Date) {
            self.stationID = stationID; self.after = after
        }
    }

    /// A change of station.
    public struct Switch: Hashable, Sendable {
        public var from: String
        public var to: String
        /// The old station's last pair. Hours after it are scored against `to`.
        public var after: Date
    }

    /// A city's truth station over time. Empty when no pair says which station it came from.
    public struct Timeline: Hashable, Sendable {
        /// Oldest first.
        public var spans: [Span]

        public init(spans: [Span] = []) { self.spans = spans }

        public var isEmpty: Bool { spans.isEmpty }

        /// The station scoring reads now.
        public var current: String? { spans.last?.stationID }

        /// The station an hour is scored against. Nil when the timeline is empty.
        public func station(at valid: Date) -> String? {
            spans.last { $0.after < valid }?.stationID ?? spans.first?.stationID
        }

        /// Whether a pair from `stationID`, valid at `valid`, is scored. A pair with no station always is.
        public func accepts(stationID: String?, valid: Date) -> Bool {
            guard let stationID, let wanted = station(at: valid) else { return true }
            return stationID == wanted
        }

        public func accepts(_ record: VerifiedRecord) -> Bool {
            accepts(stationID: record.o.stationID, valid: record.r.valid)
        }

        public var switches: [Switch] {
            zip(spans, spans.dropFirst()).map { Switch(from: $0.stationID, to: $1.stationID, after: $1.after) }
        }
    }

    /// The timeline of one city's pairs. A function of the set of sightings only: their order and any
    /// repeats change nothing.
    public static func timeline(_ sightings: [Sighting]) -> Timeline {
        var times: [String: [Double]] = [:]
        for sighting in Set(sightings) {
            times[sighting.stationID, default: []].append(sighting.valid.timeIntervalSinceReferenceDate)
        }
        guard !times.isEmpty else { return Timeline() }
        for id in Array(times.keys) { times[id]?.sort() }
        let ids = times.keys.sorted()
        let first = ids.compactMap { times[$0]?.first }.min() ?? 0

        // Seen within 36 hours of the first pair. `ids` is sorted, so the first is the lowest.
        let starters = ids.filter { id in
            guard let earliest = times[id]?.first else { return false }
            return earliest - first <= silenceBeforeSwitch
        }
        guard var current = starters.first else { return Timeline() }
        var spans = [Span(stationID: current, after: .distantPast)]
        var from = -Double.infinity
        // Each pass ends the timeline or moves to a station with a pair later than `from`, so it terminates.
        while true {
            let own = (times[current] ?? []).filter { $0 > from }
            var change: (last: Double, to: String)?
            for (i, last) in own.enumerated() {
                let next = i + 1 < own.count ? own[i + 1] : Double.infinity
                guard next - last > silenceBeforeSwitch else { continue }
                // Another station has to report once the silence has lasted 36 hours, and before this one
                // is heard again.
                let silentFrom = last + silenceBeforeSwitch
                let heard = ids.filter { $0 != current }.compactMap { id in
                    times[id]?.first { $0 >= silentFrom && $0 < next }
                }.min()
                guard let heard else { continue }
                // Heard in the silence, up to the report that ended the wait. Lowest id first.
                let candidate = ids.first { id in
                    id != current && (times[id] ?? []).contains { $0 > last && $0 <= heard }
                }
                if let candidate { change = (last, candidate) }
                break
            }
            guard let change else { break }
            current = change.to
            from = change.last
            spans.append(Span(stationID: current, after: Date(timeIntervalSinceReferenceDate: change.last)))
        }
        return Timeline(spans: spans)
    }

    /// The timeline of pairs that all belong to one city.
    public static func timeline(of records: [VerifiedRecord]) -> Timeline {
        timeline(records.compactMap { record in
            record.o.stationID.map { Sighting(stationID: $0, valid: record.r.valid) }
        })
    }

    /// The pairs scoring reads: each city's own timeline decides which of its pairs stay. Order is kept.
    public static func filtered(_ records: [VerifiedRecord]) -> [VerifiedRecord] {
        guard records.contains(where: { $0.o.stationID != nil }) else { return records }
        let timelines = Dictionary(grouping: records, by: \.r.loc).mapValues(timeline(of:))
        return records.filter { timelines[$0.r.loc]?.accepts($0) ?? true }
    }
}
