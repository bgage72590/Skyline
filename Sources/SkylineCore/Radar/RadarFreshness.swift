import Foundation

/// When an open radar asks for new pictures, and when it may call one "Now".
///
/// Frames used to load when the map appeared, when a setting changed, or at the end of a playing loop. Paused, which is
/// how it opens, the map kept its first picture for as long as the window stayed open, and kept calling it "Now".
public enum RadarFreshness {
    /// New scans arrive every 4 to 10 minutes.
    public static let reloadAfter: TimeInterval = 5 * 60
    /// How often an open map looks at the clock. A reload that failed is tried again then, too.
    public static let checkEvery: TimeInterval = 60
    /// A scan takes a few minutes to finish and a few more to arrive. Past this, the newest one isn't now.
    public static let nowWithin: TimeInterval = 20 * 60

    /// A playing loop reloads itself between passes, so it isn't cut off part way through. One that's stuck gets help.
    public static func isDue(loadedAt: Date?, now: Date, isPlaying: Bool, isScrubbing: Bool) -> Bool {
        guard !isScrubbing else { return false }
        guard let loadedAt else { return true }
        let age = now.timeIntervalSince(loadedAt)
        // A clock that was set back makes everything look new.
        return age < 0 || age >= (isPlaying ? 2 * reloadAfter : reloadAfter)
    }

    /// Whether the newest observed picture is recent enough to be called "Now".
    public static func isCurrent(_ frames: [RadarFrame], now: Date) -> Bool {
        guard let newest = frames.last(where: { !$0.isForecast }) else { return false }
        return now.timeIntervalSince(newest.time) <= nowWithin
    }
}
