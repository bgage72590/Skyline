import Foundation
import Testing
@testable import SkylineCore

/// An open radar keeps up, and only calls a recent picture "Now".
struct RadarFreshnessTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func frames(newest minutesAgo: Double, forecast: Bool = false) -> [RadarFrame] {
        let scans = (0..<6).reversed().map { now.addingTimeInterval(-(minutesAgo + Double($0) * 5) * 60) }
        var out = IEMRidge.frames(site: "OKX", scans: scans, range: .oneHour)
        if forecast, var next = out.last { next.isForecast = true; next.time = now.addingTimeInterval(3600); out.append(next) }
        return out
    }

    @Test func aPausedMapReloadsEveryFiveMinutes() {
        #expect(RadarFreshness.isDue(loadedAt: nil, now: now, isPlaying: false, isScrubbing: false), "the first load failed")
        for (minutes, due) in [(0.0, false), (4.9, false), (5, true), (180, true)] {
            #expect(RadarFreshness.isDue(loadedAt: now.addingTimeInterval(-minutes * 60), now: now, isPlaying: false, isScrubbing: false) == due, "\(minutes)")
        }
        #expect(RadarFreshness.isDue(loadedAt: now.addingTimeInterval(3600), now: now, isPlaying: false, isScrubbing: false), "the clock was set back")
    }

    /// The loop reloads between passes. A reload in the middle would cut it off, and nobody wants one under their finger.
    @Test func playingAndScrubbingAreLeftAlone() {
        #expect(!RadarFreshness.isDue(loadedAt: now.addingTimeInterval(-7 * 60), now: now, isPlaying: true, isScrubbing: false))
        #expect(RadarFreshness.isDue(loadedAt: now.addingTimeInterval(-11 * 60), now: now, isPlaying: true, isScrubbing: false), "a stuck loop gets help")
        #expect(!RadarFreshness.isDue(loadedAt: now.addingTimeInterval(-3 * 3600), now: now, isPlaying: false, isScrubbing: true))
    }

    @Test func onlyARecentPictureIsNow() {
        #expect(RadarFreshness.isCurrent(frames(newest: 8), now: now))
        #expect(!RadarFreshness.isCurrent(frames(newest: 25), now: now))
        #expect(!RadarFreshness.isCurrent(frames(newest: 25, forecast: true), now: now), "a forecast frame doesn't make an old scan new")
        #expect(!RadarFreshness.isCurrent([], now: now))
    }
}
