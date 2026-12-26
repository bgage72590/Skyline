import Foundation
import XCTest
@testable import SkylineCore

/// The daily high and low that were on screen are recorded and scored. Nothing is tuned from them and nothing
/// shown changes. Every number here is made up.
final class DailyShownScoreTests: XCTestCase {
    private let utcTimeZone = TimeZone(identifier: "UTC")!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let place = "x"
    private let skyline = BenchmarkForecastKind.skyline.rawValue

    private func day(_ offset: Int) -> Date {
        let midnight = (t0.timeIntervalSince1970 / 86400).rounded(.down) * 86400
        return Date(timeIntervalSince1970: midnight + Double(offset) * 86400)
    }

    /// Issued at 6 PM the evening before `offset`.
    private func issue(_ offset: Int, high: Double, low: Double, shownHigh: Double?, shownLow: Double?,
                       hoursBefore: Double = 6) -> DailyForecastIssue {
        let highs: [String: Double] = [skyline: high]
        let lows: [String: Double] = [skyline: low]
        return DailyForecastIssue(loc: place, issued: day(offset).addingTimeInterval(-hoursBefore * 3600),
                                  localDay: day(offset), timeZoneIdentifier: "UTC", highs: highs, lows: lows,
                                  shownHighC: shownHigh, shownLowC: shownLow)
    }

    private func observed(_ offset: Int, high: Double, low: Double) -> DailyObservedExtremes {
        DailyObservedExtremes(loc: place, localDay: day(offset), timeZoneIdentifier: "UTC", highC: high, lowC: low,
                              distinctHours: 24, source: "test")
    }

    // MARK: Recording

    func testAnIssueSavedBeforeTheShownValuesDecodesWithNone() throws {
        let old = Data(#"{"loc":"x","issued":1800000000,"localDay":1800057600,"timeZoneIdentifier":"UTC","highs":{"skyline":12},"lows":{"skyline":4}}"#.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let issue = try decoder.decode(DailyForecastIssue.self, from: old)
        XCTAssertNil(issue.shownHighC)
        XCTAssertNil(issue.shownLowC)
        XCTAssertEqual(issue.highs[skyline], 12)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let again = String(decoding: try encoder.encode(issue), as: UTF8.self)
        XCTAssertFalse(again.contains("shown"), "nothing is written for a value that was not recorded")

        let recorded = self.issue(1, high: 12, low: 4, shownHigh: 11.4, shownLow: 4.3)
        let back = try decoder.decode(DailyForecastIssue.self, from: try encoder.encode(recorded))
        XCTAssertEqual(back, recorded)
        XCTAssertEqual(back.shownHighC, 11.4)
        XCTAssertEqual(back.shownLowC, 4.3)
    }

    func testAValueThatIsNotANumberIsNotRecorded() {
        let broken = issue(1, high: 12, low: 4, shownHigh: .nan, shownLow: .infinity)
        XCTAssertNil(broken.shownHighC)
        XCTAssertNil(broken.shownLowC)
    }

    func testTheSamplerRecordsTheShownDayNextToTheUncorrectedOne() throws {
        let om = try OpenMeteoResponse.decode(Fixture.data("om_nyc"))
        let uncorrected: [DailyForecast] = (0..<3).map {
            DailyForecast(date: day($0), weatherCode: 1, high: 12 + Double($0), low: 4 + Double($0))
        }
        // As the correction leaves them: highs down 0.6, lows up 0.3. The third day is shown without one.
        var shown: [DailyForecast] = uncorrected
        shown[0].high -= 0.6; shown[0].low += 0.3
        shown[1].high -= 0.6; shown[1].low += 0.3
        shown.removeLast()

        let issues = ForecastSampler.dailyIssues(location: place, issued: t0, daily: uncorrected, openMeteo: om,
                                                 timeZone: utcTimeZone, shownDaily: shown)
        XCTAssertEqual(issues.count, 3)
        XCTAssertEqual(issues.map { $0.highs[skyline] }, [12, 13, 14], "what is scored and learned from has not moved")
        XCTAssertEqual(issues.map { $0.lows[skyline] }, [4, 5, 6])
        XCTAssertEqual(issues[0].shownHighC ?? -1, 11.4, accuracy: 1e-12)
        XCTAssertEqual(issues[0].shownLowC ?? -1, 4.3, accuracy: 1e-12)
        XCTAssertEqual(issues[1].shownHighC ?? -1, 12.4, accuracy: 1e-12)
        XCTAssertNil(issues[2].shownHighC, "a day that was not handed over has no shown value")
        XCTAssertNil(issues[2].shownLowC)

        let before = ForecastSampler.dailyIssues(location: place, issued: t0, daily: uncorrected, openMeteo: om, timeZone: utcTimeZone)
        XCTAssertTrue(before.allSatisfy { $0.shownHighC == nil && $0.shownLowC == nil })
        var stripped = issues
        for index in stripped.indices { stripped[index].shownHighC = nil; stripped[index].shownLowC = nil }
        XCTAssertEqual(stripped, before, "nothing else about an issue depends on the shown days")
    }

    // MARK: Scoring

    func testTheShownValueIsScoredNextToTheBlendAndTheErrorTheOffsetLearnedFrom() throws {
        // Three finished days. The blend's high ran 1.0, 2.0 and 0.0 warm; the screen showed it 0.5 lower.
        let issues: [DailyForecastIssue] = [
            issue(1, high: 21, low: 9, shownHigh: 20.5, shownLow: 9.4),
            issue(2, high: 24, low: 11, shownHigh: 23.5, shownLow: 11.4),
            issue(3, high: 18, low: 7, shownHigh: 17.5, shownLow: 7.4),
        ]
        let obs: [DailyObservedExtremes] = [
            observed(1, high: 20, low: 10), observed(2, high: 22, low: 12), observed(3, high: 18, low: 8),
        ]
        // The offset was learned from the hourly curve's top against the on-the-hour readings, which here ran
        // 0.3 lower than the daily value did. The third day has no row yet.
        let training: [TrainingRow] = [
            TrainingRow(loc: place, localDay: day(1), target: .dailyHigh, sumE: 0.7, n: 1),
            TrainingRow(loc: place, localDay: day(2), target: .dailyHigh, sumE: 1.7, n: 1),
            TrainingRow(loc: place, localDay: day(1), target: .dailyLow, sumE: -1.2, n: 1),
            TrainingRow(loc: "elsewhere", localDay: day(3), target: .dailyHigh, sumE: 50, n: 1),
            TrainingRow(loc: place, localDay: day(3), target: .h0to6, sumE: 50, n: 10),
        ]
        let score = try XCTUnwrap(BenchmarkScorer.dailyShown(issues: issues, obs: obs, training: training))
        let high = try XCTUnwrap(score.high)
        XCTAssertEqual(high.n, 3)
        XCTAssertEqual(high.blendMAE, 1.0, accuracy: 1e-12)
        XCTAssertEqual(high.blendBias, 1.0, accuracy: 1e-12)
        XCTAssertEqual(high.shownMAE, (0.5 + 1.5 + 0.5) / 3, accuracy: 1e-12)
        XCTAssertEqual(high.shownBias, 0.5, accuracy: 1e-12)
        XCTAssertEqual(high.gain, 1.0 - 2.5 / 3, accuracy: 1e-12)
        XCTAssertEqual(high.learnedN, 2)
        XCTAssertEqual(high.learnedBias ?? -9, 1.2, accuracy: 1e-12)

        let low = try XCTUnwrap(score.low)
        XCTAssertEqual(low.n, 3)
        XCTAssertEqual(low.blendBias, -1.0, accuracy: 1e-12)
        XCTAssertEqual(low.shownBias, -0.6, accuracy: 1e-9)
        XCTAssertEqual(low.shownMAE, 0.6, accuracy: 1e-9)
        XCTAssertEqual(low.learnedN, 1)
        XCTAssertEqual(low.learnedBias ?? -9, -1.2, accuracy: 1e-12)

        var random = SystemRandomNumberGenerator()
        let shuffled = BenchmarkScorer.dailyShown(issues: issues.shuffled(using: &random), obs: obs.shuffled(using: &random),
                                                  training: training.shuffled(using: &random))
        XCTAssertEqual(shuffled, score, "the same days in any order, bit for bit")
    }

    func testOnlyTheDayAheadIssueOfAFinishedDayIsScored() throws {
        let issues: [DailyForecastIssue] = [
            issue(1, high: 30, low: 0, shownHigh: 30, shownLow: 0, hoursBefore: 30),   // two evenings before
            issue(1, high: 21, low: 9, shownHigh: 20, shownLow: 9, hoursBefore: 6),    // the evening before: this one
            issue(1, high: 40, low: 0, shownHigh: 40, shownLow: 0, hoursBefore: -9),   // that morning
            issue(2, high: 25, low: 9, shownHigh: 25, shownLow: 9),                    // a day not finished yet
        ]
        let score = try XCTUnwrap(BenchmarkScorer.dailyShown(issues: issues, obs: [observed(1, high: 20, low: 10)]))
        XCTAssertEqual(score.high?.n, 1)
        XCTAssertEqual(score.high?.shownMAE ?? -1, 0, accuracy: 1e-12)
        XCTAssertEqual(score.high?.blendMAE ?? -1, 1, accuracy: 1e-12)
        XCTAssertNil(score.high?.learnedBias)
        XCTAssertEqual(score.high?.learnedN, 0)
    }

    func testDaysFromBeforeTheShownValueWasRecordedAreLeftOut() throws {
        let issues: [DailyForecastIssue] = [
            issue(1, high: 21, low: 9, shownHigh: nil, shownLow: nil),
            issue(2, high: 24, low: 11, shownHigh: 23, shownLow: nil),
        ]
        let obs: [DailyObservedExtremes] = [observed(1, high: 20, low: 10), observed(2, high: 22, low: 12)]
        let score = try XCTUnwrap(BenchmarkScorer.dailyShown(issues: issues, obs: obs))
        XCTAssertEqual(score.high?.n, 1)
        XCTAssertEqual(score.high?.shownBias ?? -9, 1, accuracy: 1e-12)
        XCTAssertNil(score.low, "no day has a shown low")

        XCTAssertNil(BenchmarkScorer.dailyShown(issues: [issues[0]], obs: obs), "nothing recorded, nothing to say")
        XCTAssertNil(BenchmarkScorer.dailyShown(issues: issues, obs: []))
    }

    // MARK: In the summary

    func testTheSummaryCarriesItAndAnOlderOneDecodesWithout() throws {
        let issues: [DailyForecastIssue] = [issue(1, high: 21, low: 9, shownHigh: 20.5, shownLow: 9.4)]
        let obs: [DailyObservedExtremes] = [observed(1, high: 20, low: 10)]
        let summary = BenchmarkScorer.summary(hourly: [], dailyIssues: issues, dailyObs: obs, station: nil)
        XCTAssertEqual(summary.dailyShown?.high?.shownMAE ?? -1, 0.5, accuracy: 1e-12)
        XCTAssertEqual(summary.dailyShown?.low?.shownMAE ?? -1, 0.6, accuracy: 1e-9)
        // The table the Accuracy screen draws is what it was: the blend's own day-ahead high.
        let row = try XCTUnwrap(summary.rows.first { $0.kind == .skyline })
        XCTAssertEqual(row.highMAE ?? -1, 1, accuracy: 1e-12)

        let back = try JSONDecoder().decode(BenchmarkSummary.self, from: try JSONEncoder().encode(summary))
        XCTAssertEqual(back.dailyShown, summary.dailyShown)

        let old = Data(#"{"rows":[{"kind":"skyline","tempMAE":1.2,"n":24,"dailyN":0}],"metNorwayAttribution":"Data: MET Norway, CC BY 4.0"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(BenchmarkSummary.self, from: old).dailyShown)
        XCTAssertNil(BenchmarkScorer.summary(hourly: [], dailyIssues: [], dailyObs: [], station: nil).dailyShown)
    }

    // MARK: Through the app's own path

    func testTheMeasurementStoresWhatWasShownAndTheCorrectionIsUntouched() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-shown-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(t0)
        let verifier = ForecastVerifier(directory: dir, client: PR1HTTPClient(), now: { clock.now })
        let om = try OpenMeteoResponse.decode(Fixture.data("om_nyc"))
        let today = day(0)
        let uncorrected: [DailyForecast] = (0..<4).map {
            DailyForecast(date: today.addingTimeInterval(Double($0) * 86400), weatherCode: 1, high: 15, low: 5)
        }
        var shown: [DailyForecast] = uncorrected
        for index in shown.indices { shown[index].high = 14.2; shown[index].low = 5.5 }
        await verifier.runMeasurement(key: place, coordinate: Coordinate(latitude: 51.5, longitude: -0.12),
                                      timeZoneIdentifier: "UTC", daily: uncorrected, openMeteo: om, blended: [],
                                      isUS: false, shownDaily: shown)
        let store = BenchmarkStore(directory: dir.appendingPathComponent("benchmark"), client: PR1HTTPClient(),
                                   now: { clock.now })
        let stored = await store.dailyIssues(for: place)
        XCTAssertEqual(stored.count, 3, "today is under way and is not a forecast any more; the three days ahead are kept")
        XCTAssertTrue(stored.allSatisfy { $0.highs[skyline] == 15 && $0.lows[skyline] == 5 })
        XCTAssertTrue(stored.allSatisfy { $0.shownHighC == 14.2 && $0.shownLowC == 5.5 })

        // The correction itself is what it was: daily offsets move a high and a low exactly as before.
        var hourly: [HourlyForecast] = []
        var days: [DailyForecast] = [DailyForecast(date: today, weatherCode: 1, high: 15, low: 5)]
        var current = CurrentConditions(time: t0, temperature: 10, apparentTemperature: 10, humidity: 50, dewPoint: 5,
                                        weatherCode: 1, isDay: true, precipitation: 0, cloudCover: nil, pressure: nil,
                                        windSpeed: 5, windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        let offsets: [CorrectionTarget: Double] = [.dailyHigh: -0.8, .dailyLow: 0.5]
        BiasCorrection.apply(hourly: &hourly, daily: &days, current: &current, issued: t0, timeZone: utcTimeZone, offsets: offsets)
        XCTAssertEqual(days[0].high, 14.2, accuracy: 1e-9)
        XCTAssertEqual(days[0].low, 5.5, accuracy: 1e-9)
    }
}
