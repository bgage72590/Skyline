import Foundation
import XCTest
@testable import SkylineCore

/// Accuracy-page invariants. Tests only: they lock the display rules, they do not add product behavior.
final class AccuracyPageInvariantTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_006_400)

    // MARK: I1 — collecting copy never counts past its own window

    func testPopStatusLineNeverSaysCollectingAtOrPastTheWindow() {
        for days in 0...40 {
            for phase in [PopCalibration.Phase.collecting, .on, .paused] {
                for switchOn in [false, true] {
                    for ready in [false, true] {
                        let line = PopCalibration.statusLine(
                            switchOn: switchOn, trainingReady: ready, phase: phase,
                            days: days, rawBrier: 0.029, calBrier: 0.030)
                        guard line.hasPrefix("collecting: ") else { continue }
                        let parts = line.split(separator: " ")
                        XCTAssertGreaterThanOrEqual(parts.count, 4, line)
                        let n = Int(parts[1])
                        let m = Int(parts[3])
                        XCTAssertNotNil(n, line)
                        XCTAssertNotNil(m, line)
                        if let n, let m {
                            XCTAssertLessThan(n, m, line)
                        }
                    }
                }
            }
        }
    }

    // MARK: I2 — fixture daily sources show up in the daily high/low table

    func testFixtureDailySourcesAppearInTheDailyTable() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let om = try OpenMeteoResponse.decode(try Fixture.data("om_nyc"))
        let periods = try NWSPeriod.decodeList(try Fixture.data("nws_forecast"))
        let blended = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: periods, timeZone: tz)
        let blendIssues = try fixtureIssues(days: blended, openMeteo: om, timeZone: tz)
        assertNWSSourcesWereRecorded(on: blended, issues: blendIssues)

        let only = NWSOnlyForecast.dailyForecasts(
            periods: periods, hourly: [], coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
            timeZone: tz, now: blended.first?.date ?? t0)
        let onlyIssues = try fixtureIssues(days: only, openMeteo: om, timeZone: tz)
        assertNWSSourcesWereRecorded(on: only, issues: onlyIssues)

        var recorded: Set<String> = []
        for issue in blendIssues + onlyIssues {
            recorded.formUnion(issue.highs.keys)
            recorded.formUnion(issue.lows.keys)
        }
        XCTAssertTrue(recorded.contains(BenchmarkForecastKind.nws.rawValue))
        XCTAssertTrue(recorded.contains(BenchmarkForecastKind.skyline.rawValue))
        XCTAssertTrue(recorded.contains(BenchmarkForecastKind.bestMatch.rawValue))

        let summary = summaryWithTwentyDays(keys: recorded, sample: blendIssues + onlyIssues)
        let table = dailyTableKinds(summary)
        for key in recorded {
            let kind = try XCTUnwrap(BenchmarkForecastKind(rawValue: key), key)
            XCTAssertTrue(table.contains(kind), "\(kind.displayName) has fixture daily issues but is missing from the daily table")
        }
    }

    // MARK: I3 — station hourly n follows verified hours, not the pending remainder

    func testStationHourlyNMatchesVerifiedPairsNotPendingRemainder() async throws {
        let verifiedCount = 80
        let postPairingPending = 6
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = t0
        let key = "40.7100,-74.0100"
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock })
        var rows: [VerifiedRecord] = []
        for hour in 0..<verifiedCount {
            let valid = clock.addingTimeInterval(-Double(verifiedCount - hour) * 3600)
            rows.append(tempRecord(loc: key, valid: valid, blend: 12, nws: 11, best: 13, observed: 10))
        }
        await v.testingSeedVerified(rows)
        var pending: [BenchmarkHourlyPair] = []
        for hour in 0..<postPairingPending {
            let valid = clock.addingTimeInterval(-Double(verifiedCount + 5 + hour) * 3600)
            pending.append(BenchmarkHourlyPair(loc: key, issued: valid.addingTimeInterval(-2 * 3600), valid: valid,
                                              kind: .skyline, forecastC: 12, observedC: 10))
        }
        await v.seedBenchmark(key: key, hourly: pending)
        let summary = await v.benchmarkSummary(key, hourlyPairingEnabled: true)
        let paired = try XCTUnwrap(summary?.pairedHourly)
        XCTAssertGreaterThanOrEqual(paired.n, Int(Double(verifiedCount) * 0.9))
        XCTAssertEqual(paired.n, verifiedCount)
        XCTAssertNotEqual(paired.n, postPairingPending)
        XCTAssertGreaterThan(paired.n, postPairingPending)
    }

    // MARK: I4 — the span caption is the real data span

    func testWindowCaptionMatchesRealSpanNotRetention() {
        let start = t0
        var pairs: [BenchmarkHourlyPair] = []
        for hour in Array(0..<19) + [76] {
            let valid = start.addingTimeInterval(Double(hour) * 3600)
            pairs.append(BenchmarkHourlyPair(loc: "L", issued: valid.addingTimeInterval(-2 * 3600), valid: valid,
                                             kind: .skyline, forecastC: 1, observedC: 0))
        }
        let paired = BenchmarkScorer.pairedHourly(pairs, loc: "L")
        let real = BenchmarkScorer.pairedWindowDays(minValid: start, maxValid: start.addingTimeInterval(76 * 3600))
        XCTAssertEqual(paired.windowDays, real)
        XCTAssertNotEqual(paired.windowDays, BenchmarkStore.retentionDays)
        let caption = AccuracyCorrectionCopy.hourlyComparisonLines(n: paired.n, windowDays: paired.windowDays)[0]
        XCTAssertEqual(caption, "Compared on the same \(paired.n) hours over \(Int(real)) days")
        XCTAssertFalse(caption.contains("\(Int(BenchmarkStore.retentionDays))"))
        XCTAssertFalse(caption.contains("(last "))
        let view = try? repoFile("Sources/Skyline/Views/AccuracyViews.swift")
        XCTAssertTrue(view?.contains("hourlyComparisonLines") == true)
        XCTAssertFalse(view?.contains("(last ") == true)
    }

    // MARK: I5 — summary and station grade the same Skyline hourly temperature

    func testSummaryAndStationShareSkylineHourlyMAEOnTheSameHours() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = t0
        let key = "40.7100,-74.0100"
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock })
        var rows: [VerifiedRecord] = []
        var rawAbs = 0.0
        var correctedAbs = 0.0
        let count = 36
        for hour in 0..<count {
            let valid = clock.addingTimeInterval(-Double(count - hour) * 3600)
            let observed = 10.0
            let blend = observed + 1.0 + Double(hour % 5) * 0.25
            let corrected = blend - 1.0
            rawAbs += abs(blend - observed)
            correctedAbs += abs(corrected - observed)
            rows.append(tempRecord(loc: key, valid: valid, blend: blend, nws: observed + 0.5,
                                   best: observed + 1.5, observed: observed))
        }
        await v.testingSeedVerified(rows)
        await v.seedBenchmark(key: key, hourly: [
            BenchmarkHourlyPair(loc: key, issued: clock.addingTimeInterval(-100 * 3600),
                                valid: clock.addingTimeInterval(-98 * 3600), kind: .skyline,
                                forecastC: 0, observedC: 0),
        ])
        let scored = AccuracyScorer.score(rows, now: clock, halfLifeDays: 0)
        let summaryMAE = try XCTUnwrap(scored.overall[.blend]?.tempMAE)
        let stationSummary = await v.benchmarkSummary(key)
        let stationMAE = try XCTUnwrap(stationSummary?.pairedHourly?.kinds[.skyline])
        let rawMAE = rawAbs / Double(count)
        let correctedMAE = correctedAbs / Double(count)
        XCTAssertEqual(summaryMAE, rawMAE, accuracy: 1e-9)
        XCTAssertEqual(stationMAE, summaryMAE, accuracy: 1e-9)
        XCTAssertNotEqual(stationMAE, correctedMAE, accuracy: 1e-6)
        let stationCount = stationSummary?.pairedHourly?.n
        XCTAssertEqual(stationCount, count)
    }

    // MARK: Helpers

    /// Kinds the daily high/low table shows. Mirrors `AccuracyViews.dailyBenchmarkRows` (dailyN >= 20 and a high or low).
    private func dailyTableKinds(_ summary: BenchmarkSummary) -> Set<BenchmarkForecastKind> {
        Set(summary.rows.compactMap { row in
            guard row.dailyN >= 20, row.highMAE != nil || row.lowMAE != nil else { return nil }
            return row.kind
        })
    }

    private func fixtureIssues(days: [DailyForecast], openMeteo om: OpenMeteoResponse,
                               timeZone: TimeZone) throws -> [DailyForecastIssue] {
        let issued = try XCTUnwrap(days.map(\.date).min()).addingTimeInterval(-36 * 3600)
        return ForecastSampler.dailyIssues(location: "40.7100,-74.0100", issued: issued, daily: days,
                                           openMeteo: om, timeZone: timeZone)
    }

    private func assertNWSSourcesWereRecorded(on days: [DailyForecast], issues: [DailyForecastIssue]) {
        XCTAssertEqual(days.count, issues.count)
        for (day, issue) in zip(days, issues) {
            let nws = day.sources.first { $0.name == "National Weather Service" || $0.name.hasPrefix("NWS") }
            if nws?.high != nil {
                XCTAssertEqual(issue.highs[BenchmarkForecastKind.nws.rawValue], nws?.high)
            }
            if nws?.low != nil {
                XCTAssertEqual(issue.lows[BenchmarkForecastKind.nws.rawValue], nws?.low)
            }
            XCTAssertNotNil(issue.highs[BenchmarkForecastKind.skyline.rawValue])
            XCTAssertNotNil(issue.lows[BenchmarkForecastKind.skyline.rawValue])
        }
        XCTAssertTrue(days.contains { $0.sources.contains { $0.name == "National Weather Service" || $0.name.hasPrefix("NWS") } })
    }

    private func summaryWithTwentyDays(keys: Set<String>, sample: [DailyForecastIssue]) -> BenchmarkSummary {
        var highs: [String: Double] = [:]
        var lows: [String: Double] = [:]
        for issue in sample {
            for (key, value) in issue.highs where keys.contains(key) { highs[key] = value }
            for (key, value) in issue.lows where keys.contains(key) { lows[key] = value }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let origin = cal.startOfDay(for: t0)
        var issues: [DailyForecastIssue] = []
        var obs: [DailyObservedExtremes] = []
        for offset in 0..<20 {
            let localDay = cal.date(byAdding: .day, value: offset, to: origin)!
            issues.append(DailyForecastIssue(
                loc: "40.7100,-74.0100", issued: localDay.addingTimeInterval(-3600), localDay: localDay,
                timeZoneIdentifier: "UTC", highs: highs, lows: lows))
            obs.append(DailyObservedExtremes(
                loc: "40.7100,-74.0100", localDay: localDay, timeZoneIdentifier: "UTC",
                highC: 10, lowC: 0, distinctHours: 24, source: "nws"))
        }
        return BenchmarkScorer.summary(hourly: [], dailyIssues: issues, dailyObs: obs, station: nil)
    }

    private func tempRecord(loc: String, valid: Date, blend: Double, nws: Double, best: Double,
                            observed: Double) -> VerifiedRecord {
        let f: [String: SourceValues] = [
            VerificationSource.blend.rawValue: SourceValues(t: blend),
            VerificationSource.nws.rawValue: SourceValues(t: nws),
            VerificationSource.bestMatch.rawValue: SourceValues(t: best),
        ]
        return VerifiedRecord(
            ForecastRecord(loc: loc, issued: valid.addingTimeInterval(-2 * 3600), valid: valid, f: f),
            ObservedHour(t: observed))
    }

    private func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("acc-inv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func repoFile(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }
}
