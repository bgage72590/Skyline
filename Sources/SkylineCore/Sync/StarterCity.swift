import Foundation

/// The city a new Mac starts with (New York), so its window isn't empty while macOS asks about location.
///
/// Nobody chose it, so it stays on this Mac: it isn't synced, and it makes way when the user's own cities
/// arrive. It used to be sent as a city the user had added, so setting up a new Mac put New York on all of
/// them. It also isn't sent when there is no sync file yet: on a new Mac that can just mean iCloud Drive
/// hasn't caught up, and the file it wrote would be merged into the real one.
///
/// Once the user does something with it (picks it in search, pins it to the menu bar, turns on its
/// notifications), or another Mac turns out to have it, it's a city like any other and the mark is dropped.
/// Macs set up before the mark existed have none, so their New York stays the synced city it already is.
public struct StarterCity: Codable, Equatable, Sendable {
    /// Per Mac, never synced.
    public static let defaultsKey = "starterCity.v1"
    /// How long after a Mac's first launch the user's synced cities may take its place. Later it's a city they
    /// have been looking at, and shouldn't vanish because another Mac added one.
    public static let replaceableFor: TimeInterval = 7 * 86400

    public var id: String
    /// When this Mac was given it.
    public var since: Date

    public init(id: String, since: Date) {
        self.id = id
        self.since = since
    }

    /// This Mac's cities as the other Macs should hear of them.
    public static func syncable(_ saved: [WeatherLocation], starter: StarterCity?) -> [WeatherLocation] {
        saved.filter { $0.id != starter?.id }
    }

    /// Whether the other Macs should hear that this one removed `id`. Not for a starter nobody chose, which was
    /// only ever here: when the user's own list arrived after the removal, a New York they had chosen went
    /// with it, on every Mac.
    public static func sharesRemoval(of id: String, starter: StarterCity?) -> Bool {
        id != starter?.id
    }

    /// This Mac's list once the synced cities are applied, and the mark if the starter is still only that.
    public static func settle(saved: [WeatherLocation], synced: [WeatherLocation], starter: StarterCity?,
                              now: Date = Date()) -> (cities: [WeatherLocation], starter: StarterCity?) {
        guard let starter, let city = saved.first(where: { $0.id == starter.id }) else { return (synced, nil) }
        if LocationList.existingDuplicate(of: city, in: synced) != nil { return (synced, nil) }
        // Alone on a new Mac: the user's cities take its place. An empty synced list never empties this one.
        if !synced.isEmpty, saved.count == 1, now.timeIntervalSince(starter.since) < replaceableFor {
            return (synced, nil)
        }
        // It keeps its place: at the top, unless the user has moved it below others.
        let above = saved.prefix { $0.id != starter.id }.compactMap { c in synced.firstIndex { $0.id == c.id } }.max()
        var cities = synced
        cities.insert(city, at: above.map { $0 + 1 } ?? 0)
        return (cities, starter)
    }
}
