import Foundation
import XCTest
@testable import SkylineCore

/// Accuracy page fixes: calibration label, derived hourly pairing, NWS daily match, copy.
final class AccuracyPageFixesTests: XCTestCase {
    private let nyc = "40.7100,-74.0100"
    private let paris = "48.8566,2.3522"
    /// On the UTC hour. Far from the real clock, so a `Date()` cutoff would drop every row.
    private let t0 = Date(timeIntervalSince1970: 1_700_006_400)
    private var suites: [String] = []

    override func tearDown() {
        for name in suites {
            UserDefaults().removePersistentDomain(forName: name)
        }
        suites.removeAll()
        super.tearDown()
    }

    // MARK: T1 — calibration label

    func testCollectingLabelSaysNotHelpingOnceTheWindowIsFull() {
        let full = PopCalibration.statusLine(switchOn: true, trainingReady: true, phase: .collecting,
                                              days: 14, rawBrier: 0.029, calBrier: 0.029)
        XCTAssertEqual(full, "off: not helping yet (Brier 0.029 vs 0.029, needs a ≥0.001 cut)")
        let exact = PopCalibration.statusLine(switchOn: true, trainingReady: true, phase: .collecting,
                                               days: 7, rawBrier: 0.029, calBrier: 0.029)
        XCTAssertEqual(exact, full)
        XCTAssertEqual(PopCalibration.statusLine(switchOn: true, trainingReady: true, phase: .collecting,
                                                 days: 3, rawBrier: 0, calBrier: 0),
                       "collecting: 3 of 7 held-out days")
        XCTAssertEqual(PopCalibration.statusLine(switchOn: true, trainingReady: true, phase: .on,
                                                 days: 14, rawBrier: 0.071, calBrier: 0.064),
                       "on · held-out Brier 0.071 -> 0.064 (14 days)")
        XCTAssertEqual(PopCalibration.statusLine(switchOn: true, trainingReady: true, phase: .paused,
                                                 days: 14, rawBrier: 0.062, calBrier: 0.061),
                       "off: worse on recent days (0.062 vs 0.061)")
        XCTAssertEqual(PopCalibration.statusLine(switchOn: false, trainingReady: true, phase: .collecting,
                                                 days: 14, rawBrier: 0.029, calBrier: 0.029),
                       "off: switched off")
        XCTAssertEqual(PopCalibration.statusLine(switchOn: true, trainingReady: false, phase: .collecting,
                                                 days: 14, rawBrier: 0.029, calBrier: 0.029),
                       "off: not enough rainy hours yet")
    }

    // MARK: T1b — phase stays collecting; only the words and the log reason change

    func testNoGainStaysCollectingAndLogSaysNoHeldOutGain() async throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "UTC"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let now = try XCTUnwrap(cal.date(byAdding: .day, value: 40, to: start))
        let rows = popSeries(start: start, days: 40)
        let assessed = PopCalibration.assess(records: rows, timeZone: tz, now: now)
        XCTAssertEqual(assessed.gradedDays, 14)
        XCTAssertLessThan(assessed.gain, PopCalibration.heldOutOnGain)

        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        await v.testingSeedVerified(rows)
        await v.refreshPopCalibration(nyc, timeZoneIdentifier: "UTC")

        let loaded = PopCalibrationFile.load(from: dir)
        let entry = try XCTUnwrap(loaded.file.entry(for: nyc))
        XCTAssertEqual(entry.phase, .collecting)
        XCTAssertEqual(entry.heldOutDays, 14)
        let status = await v.popCalibrationStatus(nyc)
        let line = try XCTUnwrap(status)
        XCTAssertTrue(line.hasPrefix("off: not helping yet"), line)
        let logged = try XCTUnwrap(loaded.file.log.last)
        XCTAssertEqual(logged.state, "collecting")
        XCTAssertEqual(logged.reason, "no held-out gain")
        let raw = try String(contentsOf: dir.appendingPathComponent(PopCalibrationFile.fileName), encoding: .utf8)
        XCTAssertTrue(raw.contains("\"phase\":\"collecting\""), raw)
    }

    func testShortCollectingWindowKeepsTheOldReason() async throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "UTC"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let now = try XCTUnwrap(cal.date(byAdding: .day, value: 16, to: start))
        let rows = popSeries(start: start, days: 16)
        let assessed = PopCalibration.assess(records: rows, timeZone: tz, now: now)
        XCTAssertEqual(assessed.gradedDays, 3)

        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { now })
        await v.testingSeedVerified(rows)
        await v.refreshPopCalibration(nyc, timeZoneIdentifier: "UTC")
        let loaded = PopCalibrationFile.load(from: dir)
        XCTAssertEqual(loaded.file.entry(for: nyc)?.phase, .collecting)
        XCTAssertEqual(loaded.file.log.last?.reason, "held-out days < 7")
        let shortStatus = await v.popCalibrationStatus(nyc)
        XCTAssertEqual(shortStatus, "collecting: 3 of 7 held-out days")
        let raw = try String(contentsOf: dir.appendingPathComponent(PopCalibrationFile.fileName), encoding: .utf8)
        XCTAssertTrue(raw.contains("\"phase\":\"collecting\""), raw)
    }

    // MARK: T2 — NWS daily name

    func testNWSDailyIssuesMatchTheRealProviderName() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let json = #"""
        {"latitude":40,"longitude":-74,"timezone":"UTC","utc_offset_seconds":0,
         "daily":{"time":[86400],
                  "temperature_2m_max_best_match":[20],"temperature_2m_max_ecmwf_ifs025":[10],
                  "temperature_2m_min_best_match":[8],"temperature_2m_min_ecmwf_ifs025":[4],
                  "weather_code_best_match":[0],"precipitation_probability_max_best_match":[10]},
         "hourly":{"time":[86400],"temperature_2m_best_match":[15],"temperature_2m_ecmwf_ifs025":[12]}}
        """#
        let om = try OpenMeteoResponse.decode(Data(json.utf8))
        let day = Date(timeIntervalSince1970: 86_400)
        let nws = nwsPeriods(day: day, high: 30, low: 5)
        let blended = ForecastBlender.blendDaily(openMeteo: om, nwsPeriods: nws, timeZone: tz)
        let blendedDay = try XCTUnwrap(blended.first)
        let blendedName = blendedDay.sources.first { $0.name == ForecastSampler.nwsDailySourceName }
        XCTAssertEqual(blendedName?.name, "National Weather Service")
        let fromBlend = ForecastSampler.dailyIssues(location: nyc, issued: day, daily: blended,
                                                    openMeteo: om, timeZone: tz)
        XCTAssertEqual(fromBlend.first?.highs["nws"], 30)
        XCTAssertEqual(fromBlend.first?.lows["nws"], 5)

        let only = NWSOnlyForecast.dailyForecasts(periods: nwsPeriods(day: day, high: 22, low: 8),
                                                 hourly: [], coordinate: Coordinate(latitude: 40, longitude: -74),
                                                 timeZone: tz, now: day)
        XCTAssertEqual(only.first?.sources.first?.name, ForecastSampler.nwsDailySourceName)
        let fromNWS = ForecastSampler.dailyIssues(location: nyc, issued: day, daily: only, openMeteo: om, timeZone: tz)
        XCTAssertEqual(fromNWS.first?.highs["nws"], 22)
        XCTAssertEqual(fromNWS.first?.lows["nws"], 8)

        var named = DailyForecast(date: day, weatherCode: 3, high: 20.5, low: 9.5)
        named.sources = [SourceReading(name: "National Weather Service", high: 20.5, low: 9.5, weight: 2.5)]
        let hand = ForecastSampler.dailyIssues(location: nyc, issued: day, daily: [named], openMeteo: om, timeZone: tz)
        XCTAssertEqual(hand.first?.highs["nws"], 20.5)
        XCTAssertEqual(hand.first?.lows["nws"], 9.5)

        var prefix = DailyForecast(date: day, weatherCode: 3, high: 21, low: 10)
        prefix.sources = [SourceReading(name: "NWS OKX", high: 21, low: 10, weight: 2)]
        let prefixed = ForecastSampler.dailyIssues(location: nyc, issued: day, daily: [prefix], openMeteo: om, timeZone: tz)
        XCTAssertEqual(prefixed.first?.highs["nws"], 21)
        XCTAssertEqual(prefixed.first?.lows["nws"], 10)

        var other = DailyForecast(date: day, weatherCode: 3, high: 15, low: 5)
        other.sources = [SourceReading(name: "Open-Meteo Best Match", high: 15, low: 5, weight: 2)]
        let missed = ForecastSampler.dailyIssues(location: nyc, issued: day, daily: [other], openMeteo: om, timeZone: tz)
        XCTAssertNil(missed.first?.highs["nws"])
        XCTAssertNil(missed.first?.lows["nws"])
    }

    // MARK: T4 — derived pairing is display-only

    func testDerivedPairingUnionsStoreAndVerifiedWithoutWriting() async throws {
        let name = "accuracy-pairing-\(UUID().uuidString)"
        suites.append(name)
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        suite.removePersistentDomain(forName: name)
        suite.set("NO", forKey: AccuracyHourlyPairing.defaultsKey)
        let pairingEnabled = AccuracyHourlyPairing.isEnabled(defaults: suite)
        XCTAssertFalse(pairingEnabled)

        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = t0
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock },
                                 hourlyPairingEnabled: { pairingEnabled })
        let us = nyc
        var verified: [VerifiedRecord] = []
        for hour in 0..<200 {
            let valid = clock.addingTimeInterval(-Double(200 - hour) * 3600)
            verified.append(tempRecord(loc: us, valid: valid, blend: 12, nws: 11, best: 13, observed: 10))
        }
        for hour in 0..<25 {
            let valid = clock.addingTimeInterval(-60 * 86400 - Double(hour) * 3600)
            verified.append(tempRecord(loc: us, valid: valid, blend: 100, nws: 100, best: 100, observed: 0))
        }
        await v.testingSeedVerified(verified)

        var met: [BenchmarkHourlyPair] = []
        for hour in 0..<30 {
            let valid = clock.addingTimeInterval(-Double(30 - hour) * 3600)
            met.append(BenchmarkHourlyPair(loc: us, issued: valid.addingTimeInterval(-2 * 3600), valid: valid,
                                           kind: .metNorway, forecastC: 10.5, observedC: 10))
        }
        await v.seedBenchmark(key: us, hourly: met)

        var parisRows: [BenchmarkHourlyPair] = []
        for hour in 0..<30 {
            let valid = clock.addingTimeInterval(-Double(30 - hour) * 3600)
            let issued = valid.addingTimeInterval(-2 * 3600)
            for kind in [BenchmarkForecastKind.skyline, .nws, .bestMatch, .metNorway] {
                let forecast = kind == .skyline ? 14.0 : 11.0
                parisRows.append(BenchmarkHourlyPair(loc: paris, issued: issued, valid: valid, kind: kind,
                                                     forecastC: forecast, observedC: 10))
            }
        }
        await v.seedBenchmark(key: paris, hourly: parisRows)

        _ = await v.corrections(us, timeZoneIdentifier: "UTC")
        let reportBefore = await v.report(us)
        let weightsBefore = await v.weights(us)
        let statusBefore = await v.correctionStatuses(us)
        let popBefore = await v.popCalibrationStatus(us)
        let digestBefore = try treeDigest(dir)

        let stored = try storedSummary(dir, key: us)
        let off = await v.benchmarkSummary(us)
        XCTAssertEqual(off, stored, "a NO flag returns the stored summary with no derived pairs")

        // The budget is the in-memory pairing, not a cold read of verified.jsonl (L1).
        let started = Date()
        let timed = ForecastVerifier.derivedPairedHourly(stored: met, verified: verified, key: us, now: clock)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 0.25, "derived pairing over this fixture stays under 250 ms")
        let on = await v.benchmarkSummary(us, hourlyPairingEnabled: true)
        let again = await v.benchmarkSummary(us, hourlyPairingEnabled: true)
        XCTAssertEqual(on, again)
        XCTAssertEqual(on?.pairedHourly, Optional(timed))

        let paired = try XCTUnwrap(on?.pairedHourly)
        XCTAssertEqual(paired.n, 30)
        XCTAssertEqual(paired.kinds[.skyline] ?? -1, 2, accuracy: 1e-9)
        XCTAssertEqual(paired.kinds[.nws] ?? -1, 1, accuracy: 1e-9)
        XCTAssertEqual(paired.kinds[.bestMatch] ?? -1, 3, accuracy: 1e-9)
        XCTAssertEqual(paired.kinds[.metNorway] ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(paired.windowDays, 2)
        XCTAssertNotEqual(on?.pairedHourly?.n, off?.pairedHourly?.n)

        let parisOn = await v.benchmarkSummary(paris, hourlyPairingEnabled: true)
        let parisOff = await v.benchmarkSummary(paris, hourlyPairingEnabled: false)
        XCTAssertEqual(parisOn, parisOff)
        XCTAssertEqual(parisOn?.pairedHourly?.n, 30)
        XCTAssertEqual(parisOn?.pairedHourly?.kinds[.skyline] ?? -1, 4, accuracy: 1e-9)

        let reportAfter = await v.report(us)
        let weightsAfter = await v.weights(us)
        let statusesAfter = await v.correctionStatuses(us)
        let popAfter = await v.popCalibrationStatus(us)
        XCTAssertEqual(try treeDigest(dir), digestBefore)
        XCTAssertEqual(reportAfter, reportBefore)
        XCTAssertEqual(weightsAfter, weightsBefore)
        XCTAssertEqual(statusesAfter, statusBefore)
        XCTAssertEqual(popAfter, popBefore)
        _ = await v.benchmarkSummary(us, hourlyPairingEnabled: false)
        let reportOff = await v.report(us)
        let weightsOff = await v.weights(us)
        let statusesOff = await v.correctionStatuses(us)
        let popOff = await v.popCalibrationStatus(us)
        XCTAssertEqual(try treeDigest(dir), digestBefore)
        XCTAssertEqual(reportOff, reportBefore)
        XCTAssertEqual(weightsOff, weightsBefore)
        XCTAssertEqual(statusesOff, statusBefore)
        XCTAssertEqual(popOff, popBefore)
    }

    func testDerivedCutoffUsesInjectedNow() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = t0
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock })
        let key = "cutoff"
        var rows: [VerifiedRecord] = []
        for hour in 0..<30 {
            let valid = clock.addingTimeInterval(-Double(30 - hour) * 3600)
            rows.append(tempRecord(loc: key, valid: valid, blend: 12, nws: 11, best: 13, observed: 10))
        }
        for hour in 0..<25 {
            let valid = clock.addingTimeInterval(-60 * 86400 - Double(hour) * 3600)
            rows.append(tempRecord(loc: key, valid: valid, blend: 100, nws: 100, best: 100, observed: 0))
        }
        await v.testingSeedVerified(rows)
        await v.seedBenchmark(key: key, hourly: [
            BenchmarkHourlyPair(loc: key, issued: clock.addingTimeInterval(-4 * 3600),
                                valid: clock.addingTimeInterval(-2 * 3600), kind: .skyline,
                                forecastC: 12, observedC: 10),
        ])
        let cutoffSummary = await v.benchmarkSummary(key, hourlyPairingEnabled: true)
        let paired = try XCTUnwrap(cutoffSummary?.pairedHourly)
        XCTAssertEqual(paired.n, 30, "hours older than retention stay out of the derived set")
        XCTAssertEqual(paired.windowDays, 2)
        XCTAssertEqual(paired.kinds[.skyline] ?? -1, 2, accuracy: 1e-9)
        XCTAssertNil(paired.kinds[.metNorway])
    }

    // MARK: T5 — real span and captions

    func testWindowDaysRoundUpAndCaptions() {
        let start = t0
        let end = start.addingTimeInterval(3.2 * 86400)
        XCTAssertEqual(BenchmarkScorer.pairedWindowDays(minValid: start, maxValid: end), 4)
        XCTAssertEqual(BenchmarkScorer.pairedHourly([], loc: "L").windowDays, BenchmarkStore.retentionDays)
        XCTAssertEqual(BenchmarkStore.retentionDays, 45)

        var pairs: [BenchmarkHourlyPair] = []
        for hour in Array(0..<19) + [76] {
            let valid = start.addingTimeInterval(Double(hour) * 3600)
            pairs.append(BenchmarkHourlyPair(loc: "L", issued: valid.addingTimeInterval(-2 * 3600), valid: valid,
                                             kind: .skyline, forecastC: 1, observedC: 0))
        }
        let paired = BenchmarkScorer.pairedHourly(pairs, loc: "L")
        XCTAssertEqual(paired.n, 20)
        XCTAssertEqual(paired.windowDays, 4)

        let small = AccuracyCorrectionCopy.hourlyComparisonLines(n: 23, windowDays: 4)
        XCTAssertEqual(small, [
            "Compared on the same 23 hours over 4 days",
            AccuracyCorrectionCopy.smallSampleCaption,
        ])
        let large = AccuracyCorrectionCopy.hourlyComparisonLines(n: 150, windowDays: 6)
        XCTAssertEqual(large, ["Compared on the same 150 hours over 6 days"])
        XCTAssertFalse(large.joined(separator: "\n").contains("Small sample"))
        XCTAssertEqual(AccuracyCorrectionCopy.hourlyComparisonLines(n: 100, windowDays: 5).count, 1)
        XCTAssertEqual(AccuracyCorrectionCopy.hourlyComparisonLines(n: 99, windowDays: 5).count, 2)
    }

    // MARK: T6 — a sparse kind drops out only under 20 shared hours

    func testSparseBestMatchDropsOnlyBelowTwentyHours() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = t0
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock })
        let dropped = "sparse-drop"
        let kept = "sparse-keep"
        var rows: [VerifiedRecord] = []
        for hour in 0..<40 {
            let valid = t0.addingTimeInterval(-Double(40 - hour) * 3600)
            rows.append(tempRecord(loc: dropped, valid: valid, blend: 12, nws: 11,
                                   best: hour >= 21 ? 13 : nil, observed: 10))
            rows.append(tempRecord(loc: kept, valid: valid, blend: 12, nws: 11,
                                   best: hour < 25 ? 13 : nil, observed: 10))
        }
        await v.testingSeedVerified(rows)
        for key in [dropped, kept] {
            await v.seedBenchmark(key: key, hourly: [
                BenchmarkHourlyPair(loc: key, issued: t0.addingTimeInterval(-100 * 3600),
                                    valid: t0.addingTimeInterval(-98 * 3600), kind: .skyline,
                                    forecastC: 12, observedC: 10),
            ])
        }
        let droppedSummary = await v.benchmarkSummary(dropped)
        let without = try XCTUnwrap(droppedSummary?.pairedHourly)
        XCTAssertEqual(without.n, 40)
        XCTAssertEqual(Set(without.kinds.keys), [.skyline, .nws])
        let keptSummary = await v.benchmarkSummary(kept)
        let with = try XCTUnwrap(keptSummary?.pairedHourly)
        XCTAssertEqual(with.n, 25)
        XCTAssertEqual(Set(with.kinds.keys), [.skyline, .nws, .bestMatch])
    }

    // MARK: T7 — copy pins

    func testCopyConstantsAndViewSource() throws {
        XCTAssertEqual(AccuracyCorrectionCopy.benchmarkSmallSample, 100)
        XCTAssertEqual(AccuracyCorrectionCopy.smallSampleCaption,
                       "Small sample so far: the order can change as more hours are collected.")
        XCTAssertEqual(AccuracyCorrectionCopy.nwsDailyPending, "NWS daily scores appear after 20 days of data.")
        XCTAssertEqual(AccuracyCorrectionCopy.biasDaysFootnote,
                       "n = days of checked forecasts behind each row; it differs a little because each row only counts days with enough data at that lead time.")
        XCTAssertEqual(AccuracyCorrectionCopy.bestMatchFootnote,
                       "† Open-Meteo's Best Match often just repeats GFS or HRRR, so it is scored only on the hours it differs.")
        XCTAssertEqual(AccuracyCorrectionCopy.bestMatchFootnoteAccessibility,
                       "Note: Open-Meteo's Best Match often just repeats GFS or HRRR, so it is scored only on the hours it differs.")
        XCTAssertEqual(AccuracyCorrectionCopy.bestMatchAccessibilityName, "Best Match, see note")
        XCTAssertEqual(
            AccuracyCorrectionCopy.bestMatchFootnoteAccessibility,
            "Note: " + AccuracyCorrectionCopy.bestMatchFootnote.dropFirst(2))
        XCTAssertEqual(AccuracyCorrectionCopy.hrrrFootnoteSuffix,
                       " HRRR gives no rain probability and only looks about 2 days ahead, so it has no Brier score and fewer hours.")
        XCTAssertTrue(AccuracyCorrectionCopy.benchmarkBlurb.hasSuffix(
            " Best Match is Open-Meteo's automatic pick of one model."))

        let lines = AccuracyCorrectionCopy.howItWorksLines(stationPhrase: "nearest NWS station", minDays: 3)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("nearest NWS station"))
        XCTAssertTrue(lines[1].contains("50% or better"))
        XCTAssertTrue(lines[2].hasPrefix("After 3+ days"))
        XCTAssertTrue(lines[2].hasSuffix(AccuracyCorrectionCopy.howItWorksSuffix + AccuracyCorrectionCopy.rainHowItWorksSuffix))
        XCTAssertEqual(VerificationSource.bestMatch.displayName, "Best Match")

        let view = try repoFile("Sources/Skyline/Views/AccuracyViews.swift")
        XCTAssertTrue(view.contains("DisclosureGroup(\"How this page works\""))
        XCTAssertFalse(view.contains("How it works: every few hours"))
        XCTAssertTrue(view.contains("\"Best Match †\""))
        XCTAssertTrue(view.contains("scoresCaption"))
        XCTAssertTrue(view.contains("rainScoresCaption"))
        XCTAssertTrue(view.contains("id: \\.offset"))
        XCTAssertFalse(view.contains("compactMap { $0.nDays }"))
        XCTAssertTrue(view.contains("biasFootnoteDays"))
    }

    // MARK: T8 — bias-days footnote

    func testBiasDaysFootnoteSkipsRowsThatAreNotInUse() {
        XCTAssertFalse(AccuracyCorrectionCopy.showsBiasDaysFootnote([]))
        XCTAssertFalse(AccuracyCorrectionCopy.showsBiasDaysFootnote([48]))
        XCTAssertFalse(AccuracyCorrectionCopy.showsBiasDaysFootnote([48, 48, 48]))
        XCTAssertTrue(AccuracyCorrectionCopy.showsBiasDaysFootnote([48, 48, 47, 46]))

        let mixed = [
            AccuracyCorrectionCopy.BiasFootnoteRow(nDays: 48, gated: true, autoOff: false, sitingOK: true, switchOn: true),
            AccuracyCorrectionCopy.BiasFootnoteRow(nDays: 48, gated: true, autoOff: false, sitingOK: true, switchOn: true),
            AccuracyCorrectionCopy.BiasFootnoteRow(nDays: 0, gated: false, autoOff: false, sitingOK: true, switchOn: true),
            AccuracyCorrectionCopy.BiasFootnoteRow(nDays: 3, gated: true, autoOff: true, sitingOK: true, switchOn: true),
            AccuracyCorrectionCopy.BiasFootnoteRow(nDays: 4, gated: true, autoOff: false, sitingOK: false, switchOn: true),
            AccuracyCorrectionCopy.BiasFootnoteRow(nDays: 5, gated: true, autoOff: false, sitingOK: true, switchOn: false),
        ]
        let counted = AccuracyCorrectionCopy.biasFootnoteDays(mixed)
        XCTAssertEqual(counted, [48, 48])
        XCTAssertFalse(AccuracyCorrectionCopy.showsBiasDaysFootnote(counted))
        let uneven = AccuracyCorrectionCopy.biasFootnoteDays([
            AccuracyCorrectionCopy.BiasFootnoteRow(nDays: 48, gated: true, autoOff: false, sitingOK: true, switchOn: true),
            AccuracyCorrectionCopy.BiasFootnoteRow(nDays: 46, gated: true, autoOff: false, sitingOK: true, switchOn: true),
            AccuracyCorrectionCopy.BiasFootnoteRow(nDays: 0, gated: false, autoOff: false, sitingOK: true, switchOn: true),
        ])
        XCTAssertEqual(uneven, [48, 46])
        XCTAssertTrue(AccuracyCorrectionCopy.showsBiasDaysFootnote(uneven))
    }

    // MARK: A9 — Neo files, only when SKYLINE_QA_DIR is set

    func testQADirectoryDerivedPairingAgreesWithPython() async throws {
        guard let raw = ProcessInfo.processInfo.environment["SKYLINE_QA_DIR"], !raw.isEmpty else {
            throw XCTSkip("SKYLINE_QA_DIR not set")
        }
        let source = URL(fileURLWithPath: raw, isDirectory: true)
        let verification = resolveVerificationDirectory(source)
        XCTAssertTrue(FileManager.default.fileExists(atPath: verification.appendingPathComponent("verified.jsonl").path))
        let copy = try makeDir()
        defer { try? FileManager.default.removeItem(at: copy) }
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: verification, to: copy)
        let now = Date()
        let v = ForecastVerifier(directory: copy, client: MockHTTPClient(), now: { now })
        // One My Location and one saved city, whichever this Mac has.
        let places = usKeys(in: copy)
        let keys = [places.first { $0.hasPrefix("here@") }, places.first { !$0.hasPrefix("here@") }].compactMap { $0 }
        XCTAssertFalse(keys.isEmpty, "no place in the United States to compare")
        for key in keys {
            let coldStarted = Date()
            _ = await v.benchmarkSummary(key, hourlyPairingEnabled: true)
            let coldMs = Date().timeIntervalSince(coldStarted) * 1000
            let started = Date()
            let summary = await v.benchmarkSummary(key, hourlyPairingEnabled: true)
            let ms = Date().timeIntervalSince(started) * 1000
            let paired = summary?.pairedHourly
            print("QA \(key) n=\(paired?.n ?? -1) windowDays=\(paired?.windowDays ?? -1) coldMs=\(coldMs) warmMs=\(ms) mae=\(paired?.kinds ?? [:])")
            XCTAssertLessThan(ms, 250, key)
            let expected = try pythonPairing(verification: copy, key: key, now: now)
            XCTAssertEqual(paired?.n ?? -1, expected.n, key)
            for kind in [BenchmarkForecastKind.skyline, .nws, .bestMatch, .metNorway] {
                let got = paired?.kinds[kind]
                let want = expected.mae[kind.rawValue]
                if got == nil && want == nil { continue }
                XCTAssertEqual(got ?? .nan, want ?? .nan, accuracy: 1e-9, "\(key) \(kind.rawValue)")
            }
        }
    }

    // MARK: Helpers

    private func popSeries(start: Date, days: Int) -> [VerifiedRecord] {
        var rows: [VerifiedRecord] = []
        for day in 0..<days {
            for hour in 0..<24 {
                let valid = start.addingTimeInterval(Double(day) * 86400 + Double(hour) * 3600)
                let wet = hour % 2 == 0
                let f: [String: SourceValues] = [
                    VerificationSource.blend.rawValue: SourceValues(pop: 50),
                    VerificationSource.nws.rawValue: SourceValues(pop: 50),
                ]
                rows.append(VerifiedRecord(
                    ForecastRecord(loc: nyc, issued: valid.addingTimeInterval(-6 * 3600), valid: valid, f: f),
                    ObservedHour(wet: wet)))
            }
        }
        return rows
    }

    private func tempRecord(loc: String, valid: Date, blend: Double, nws: Double?, best: Double?,
                            observed: Double) -> VerifiedRecord {
        var f: [String: SourceValues] = [VerificationSource.blend.rawValue: SourceValues(t: blend)]
        if let nws { f[VerificationSource.nws.rawValue] = SourceValues(t: nws) }
        if let best { f[VerificationSource.bestMatch.rawValue] = SourceValues(t: best) }
        return VerifiedRecord(
            ForecastRecord(loc: loc, issued: valid.addingTimeInterval(-2 * 3600), valid: valid, f: f),
            ObservedHour(t: observed))
    }

    private func nwsPeriods(day: Date, high: Double, low: Double) -> [NWSPeriod] {
        [
            NWSPeriod(name: "Tonight", startTime: day.addingTimeInterval(-6 * 3600),
                      endTime: day.addingTimeInterval(6 * 3600), isDaytime: false, temperatureC: low,
                      probabilityOfPrecipitation: 0, relativeHumidity: nil, windSpeedKmh: nil,
                      windDirection: nil, shortForecast: "Clear", detailedForecast: ""),
            NWSPeriod(name: "Friday", startTime: day.addingTimeInterval(6 * 3600),
                      endTime: day.addingTimeInterval(18 * 3600), isDaytime: true, temperatureC: high,
                      probabilityOfPrecipitation: 20, relativeHumidity: nil, windSpeedKmh: nil,
                      windDirection: nil, shortForecast: "Sunny", detailedForecast: "Sunny."),
        ]
    }

    private func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("acc-page-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func treeDigest(_ root: URL) throws -> String {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return "empty"
        }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files.append(url)
            }
        }
        files.sort { $0.path < $1.path }
        if files.isEmpty { return "empty" }
        let paths = files.map(\.path)
        let proc = Process()
        // sha256sum is Linux. macOS CI has shasum. The digest is compared within one run.
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/sha256sum") {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/sha256sum")
            proc.arguments = paths
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
            proc.arguments = ["-a", "256"] + paths
        }
        let pipe = Pipe()
        proc.standardOutput = pipe
        let err = Pipe()
        proc.standardError = err
        try proc.run()
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard proc.terminationStatus == 0 else {
            let message = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "AccuracyPageFixesTests", code: Int(proc.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func storedSummary(_ dir: URL, key: String) throws -> BenchmarkSummary? {
        let url = dir.appendingPathComponent("benchmark/summaries.json")
        let data = try Data(contentsOf: url)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let all = try dec.decode([String: BenchmarkSummary].self, from: data)
        return all[key]
    }

    private func repoFile(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    private func resolveVerificationDirectory(_ source: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: source.appendingPathComponent("verified.jsonl").path) { return source }
        return source.appendingPathComponent("verification", isDirectory: true)
    }

    private func usKeys(in verification: URL) -> [String] {
        let url = verification.appendingPathComponent("benchmark/summaries.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        guard let all = try? dec.decode([String: BenchmarkSummary].self, from: data) else { return [] }
        return all.keys.sorted().filter(AppliedTemperatureWeightStore.isUSALocationKey)
    }

    private struct PythonPairing {
        var n: Int
        var mae: [String: Double]
    }

    private func pythonPairing(verification: URL, key: String, now: Date) throws -> PythonPairing {
        let script = """
        import json, sys
        root, key, now = sys.argv[1], sys.argv[2], float(sys.argv[3])
        cutoff = now - 45 * 86400
        def load(path):
            rows = []
            try:
                fh = open(path)
            except FileNotFoundError:
                return rows
            for line in fh:
                line = line.strip()
                if line:
                    rows.append(json.loads(line))
            return rows
        def on_hour(t):
            return abs(t % 3600) < 1e-3
        pairs = []
        for row in load(root + "/benchmark/hourly.jsonl"):
            if row.get("loc") == key:
                pairs.append(row)
        for rec in load(root + "/verified.jsonl"):
            r, o = rec.get("r") or {}, rec.get("o") or {}
            if r.get("loc") != key or o.get("t") is None or r.get("valid", 0) < cutoff:
                continue
            f = r.get("f") or {}
            obs = o["t"]
            issued, valid = r["issued"], r["valid"]
            mapping = (("skyline", "blend", True), ("nws", "nws", False), ("best_match", "best_match", False))
            for kind, src, uncorr in mapping:
                block = f.get(src) or {}
                if block.get("t") is None:
                    continue
                item = {"kind": kind, "issued": issued, "valid": valid, "forecastC": block["t"], "observedC": obs}
                if uncorr:
                    item["uncorrectedC"] = block["t"]
                pairs.append(item)
        filtered = []
        seen = set()
        for p in pairs:
            lead = p["valid"] - p["issued"]
            if not on_hour(p["valid"]) or lead < 3600:
                continue
            dup = (p["kind"], p["issued"], p["valid"])
            if dup in seen:
                continue
            seen.add(dup)
            filtered.append(p)
        latest = {}
        for p in filtered:
            k = (p["kind"], p["valid"])
            cur = latest.get(k)
            if cur is None or p["issued"] > cur["issued"]:
                latest[k] = p
        by = {}
        for (kind, valid), p in latest.items():
            by.setdefault(kind, {})[valid] = p
        shared = set(by.get("skyline", {}))
        included = ["skyline"] if len(shared) >= 20 else []
        if included:
            for kind in ("met_norway", "nws", "best_match"):
                hours = set(by.get(kind, {}))
                inter = shared & hours
                if len(inter) >= 20:
                    shared = inter
                    included.append(kind)
        mae = {}
        if included:
            for kind in included:
                rows = [by[kind][h] for h in shared]
                mae[kind] = sum(abs(r["forecastC"] - r["observedC"]) for r in rows) / len(rows)
        print(json.dumps({"n": len(shared) if included else 0, "mae": mae}))
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", script, verification.path, key, String(now.timeIntervalSince1970)]
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        try proc.run()
        proc.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let error = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(proc.terminationStatus, 0, error + text)
        let data = Data(text.utf8)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let n = obj?["n"] as? Int ?? -1
        let mae = obj?["mae"] as? [String: Double] ?? [:]
        return PythonPairing(n: n, mae: mae)
    }
}
