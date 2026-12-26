import Foundation
import XCTest
@testable import SkylineCore

/// One truth station per city. Two big cities and two big airports stand in; every reading is made up.
final class TruthStationTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let city = "40.7128,-74.0060"
    private let other = "39.9526,-75.1652"
    private let near = "KJFK"
    private let far = "KLGA"

    private func hour(_ h: Double) -> Date { t0.addingTimeInterval(h * 3600) }

    /// A checked pair valid at hour `h`, issued `lead` hours and `minutes` earlier.
    private func pair(_ h: Double, station: String?, observed: Double, lead: Double = 3, minutes: Double = 0,
                      loc: String? = nil, forecast: Double = 12) -> VerifiedRecord {
        let valid = hour(h)
        let values: [String: SourceValues] = [VerificationSource.blend.rawValue: SourceValues(t: forecast)]
        return VerifiedRecord(
            ForecastRecord(loc: loc ?? city, issued: valid.addingTimeInterval(-lead * 3600 + minutes * 60),
                           valid: valid, f: values),
            ObservedHour(t: observed, stationID: station))
    }

    private func sightings(_ station: String, _ hours: [Double]) -> [TruthStation.Sighting] {
        hours.map { TruthStation.Sighting(stationID: station, valid: hour($0)) }
    }

    private func hours(_ range: Range<Int>) -> [Double] { range.map(Double.init) }

    // MARK: Old records and files

    func testAPairSavedBeforeTheStationWasKeptDecodesWithNone() throws {
        let old = Data(#"{"t":10.5,"w":7,"wet":false,"p":0}"#.utf8)
        let hour = try JSONDecoder().decode(ObservedHour.self, from: old)
        XCTAssertNil(hour.stationID)
        XCTAssertEqual(hour.t, 10.5)
        XCTAssertEqual(hour.wet, false)

        let line = Data(#"{"r":{"loc":"40.7128,-74.0060","issued":1800000000,"valid":1800010800,"f":{"blend":{"t":11}}},"o":{"t":10}}"#.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let record = try decoder.decode(VerifiedRecord.self, from: line)
        XCTAssertNil(record.o.stationID)
        XCTAssertEqual(record.o.t, 10)
    }

    func testThePairWritesItsStationUnderOneShortKeyAndNothingWithoutOne() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let without = String(decoding: try encoder.encode(ObservedHour(t: 10, wet: false)), as: UTF8.self)
        XCTAssertEqual(without, #"{"t":10,"wet":false}"#, "a pair with no station is written as it always was")
        let with = String(decoding: try encoder.encode(ObservedHour(t: 10, stationID: near)), as: UTF8.self)
        XCTAssertEqual(with, #"{"s":"KJFK","t":10}"#)
        let back = try JSONDecoder().decode(ObservedHour.self, from: Data(with.utf8))
        XCTAssertEqual(back.stationID, near)
    }

    func testStationIdsAreStoredOneWay() {
        XCTAssertEqual(ObservedHour(t: 1, stationID: "  kjfk\n").stationID, "KJFK")
        XCTAssertNil(ObservedHour(t: 1, stationID: "   ").stationID)
        XCTAssertNil(ObservedHour(t: 1, stationID: nil).stationID)
        XCTAssertEqual(TruthStation.normalized("klga"), "KLGA")
        XCTAssertNil(TruthStation.normalized(""))
    }

    // MARK: Recording

    func testAnHourCarriesTheStationItsTemperatureCameFrom() {
        let valid = hour(5)
        let readings: [StationObservation] = [
            StationObservation(time: valid.addingTimeInterval(-600), temperatureC: 9, windKmh: 5,
                               precipLastHourMM: nil, precipitating: false, stationID: far),
            StationObservation(time: valid.addingTimeInterval(-60), temperatureC: 10, windKmh: nil,
                               precipLastHourMM: nil, precipitating: false, stationID: near),
        ]
        let named = ObservationAggregator.observe(readings, validTime: valid, stationID: "KXXX")
        XCTAssertEqual(named?.t, 10)
        XCTAssertEqual(named?.stationID, near, "the reading names its own station")

        let unnamed: [StationObservation] = [
            StationObservation(time: valid, temperatureC: 10, windKmh: nil, precipLastHourMM: nil, precipitating: false),
        ]
        XCTAssertEqual(ObservationAggregator.observe(unnamed, validTime: valid, stationID: "kxxx")?.stationID, "KXXX",
                       "else the station the readings were asked of")
        XCTAssertNil(ObservationAggregator.observe(unnamed, validTime: valid)?.stationID)
    }

    func testTheVerifierStoresTheStationWithEachPair() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-truth-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(t0)
        let verifier = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        let forecasts: [ForecastRecord] = (1...4).map { h in
            ForecastRecord(loc: city, issued: t0, valid: hour(Double(h)),
                           f: [VerificationSource.blend.rawValue: SourceValues(t: 11)])
        }
        await verifier.record(forecasts, key: city)
        clock.now = hour(6)
        let readings: [StationObservation] = (0..<70).map { i in
            StationObservation(time: t0.addingTimeInterval(Double(i) * 300), temperatureC: 10, windKmh: nil,
                               precipLastHourMM: nil, precipitating: false)
        }
        await verifier.ingest(observations: readings, key: city, stationID: near)
        let stored = await verifier.syncFile().pairs
        XCTAssertEqual(stored.count, 4)
        XCTAssertEqual(Set(stored.map(\.o.stationID)), [near])

        // It is in verified.jsonl too, so it survives a relaunch.
        let text = try String(contentsOf: dir.appendingPathComponent("verified.jsonl"), encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: #""s":"KJFK""#).count - 1, 4)
        let truth = await verifier.truthStationID(for: city)
        XCTAssertEqual(truth, near)
    }

    // MARK: Sync

    func testTheSyncFileCarriesStationsAndIsUnchangedWithoutThem() throws {
        let plain: [VerifiedRecord] = [pair(1, station: nil, observed: 10), pair(2, station: nil, observed: 11)]
        let plainData = try AccuracyFile(pairs: plain).encoded()
        let plainJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: plainData) as? [String: Any])
        XCTAssertNil(plainJSON["stations"], "a file with no stations has no station table")
        let plainGroups = try XCTUnwrap(plainJSON["g"] as? [[String: Any]])
        XCTAssertTrue(plainGroups.allSatisfy { $0["s"] == nil })
        XCTAssertEqual(plainJSON["v"] as? Int, AccuracyFile.currentFormat, "the format number has not moved")
        XCTAssertEqual(Set(try XCTUnwrap(AccuracyFile.decode(plainData)).pairs), Set(plain))

        let mixed: [VerifiedRecord] = [
            pair(1, station: near, observed: 10), pair(2, station: far, observed: 11),
            pair(3, station: nil, observed: 12), pair(1, station: far, observed: 4, loc: other),
        ]
        let data = try AccuracyFile(pairs: mixed).encoded()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["stations"] as? [String], [near, far])
        XCTAssertEqual(Set(try XCTUnwrap(AccuracyFile.decode(data)).pairs), Set(mixed))
    }

    func testAnOlderBuildReadsAFileWithStations() throws {
        // What a build from before stations decodes: the same keys, minus the two it does not know.
        struct OldWire: Decodable {
            struct Group: Decodable { var l: Int; var i: Int64; var r: [[Double?]] }
            var v: Int; var locs: [String]; var models: [String]; var g: [Group]
        }
        let data = try AccuracyFile(pairs: [pair(1, station: near, observed: 10)]).encoded()
        let old = try JSONDecoder().decode(OldWire.self, from: data)
        XCTAssertEqual(old.v, 1)
        XCTAssertEqual(old.g.first?.r.first?[1], 10, "the observed temperature is where it always was")
    }

    func testAStationListThatDoesNotLineUpIsReadWithoutStations() throws {
        let text = #"{"v":1,"locs":["40.7128,-74.0060"],"models":["blend"],"stations":["KJFK"],"g":[{"l":0,"i":1800000000,"r":[[3600,10,null,null,null,0,11,null,null,null],[7200,9,null,null,null,0,11,null,null,null]],"s":[0]}]}"#
        let file = try XCTUnwrap(AccuracyFile.decode(Data(text.utf8)))
        XCTAssertEqual(file.pairs.count, 2, "the pairs still read")
        XCTAssertTrue(file.pairs.allSatisfy { $0.o.stationID == nil })

        let pointsNowhere = text.replacingOccurrences(of: #""s":[0]"#, with: #""s":[7,-1]"#)
        let second = try XCTUnwrap(AccuracyFile.decode(Data(pointsNowhere.utf8)))
        XCTAssertEqual(second.pairs.count, 2)
        XCTAssertTrue(second.pairs.allSatisfy { $0.o.stationID == nil })
    }

    func testMergingWithACopyAnOlderBuildWroteKeepsTheStation() {
        let mine = pair(1, station: near, observed: 10)
        var stripped = mine
        stripped.o.stationID = nil
        for merged in [AccuracySync.merge([mine], [stripped]), AccuracySync.merge([stripped], [mine])] {
            XCTAssertEqual(merged.count, 1)
            XCTAssertEqual(merged.first?.o.stationID, near)
        }
        // Another reading of the same forecast is not the same pair with its station missing.
        var different = stripped
        different.o.t = 3
        let kept = AccuracySync.merge([different], [mine])
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(AccuracySync.merge([mine], [different]), kept, "either order gives the same record")
        if kept.first?.o.t == 3 { XCTAssertNil(kept.first?.o.stationID) } else { XCTAssertEqual(kept.first?.o.stationID, near) }
    }

    // MARK: Packed history

    func testThePackedHistoryGivesBackEachPairsStation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-truth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let records: [VerifiedRecord] = [
            pair(1, station: near, observed: 10), pair(2, station: nil, observed: 11),
            pair(3, station: far, observed: 12), pair(4, station: near, observed: 13),
            pair(1, station: far, observed: 2, loc: other),
        ]
        var history = VerifiedHistory()
        for record in records { history.append(record) }
        XCTAssertEqual(history.records(for: city), records.filter { $0.r.loc == city })

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var lines = Data()
        for record in records { lines.append(try encoder.encode(record)); lines.append(0x0A) }
        let jsonl = dir.appendingPathComponent("verified.jsonl")
        try lines.write(to: jsonl)
        let shards = dir.appendingPathComponent("verified-shards", isDirectory: true)
        let since = t0.addingTimeInterval(-86400)
        let built = VerifiedHistory.loadOrBuild(jsonlURL: jsonl, shardDirectory: shards, since: since).history
        let again = VerifiedHistory.loadOrBuild(jsonlURL: jsonl, shardDirectory: shards, since: since).history
        for loaded in [built, again] {
            XCTAssertEqual(loaded.residentCityCount, 0, "read back from the packed files")
            XCTAssertEqual(loaded.records(for: city), records.filter { $0.r.loc == city })
            XCTAssertEqual(loaded.records(for: other), records.filter { $0.r.loc == other })
        }
    }

    func testPackedFilesFromBeforeStationsAreBuiltAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-truth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let records: [VerifiedRecord] = [pair(1, station: near, observed: 10), pair(2, station: near, observed: 11)]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var lines = Data()
        for record in records { lines.append(try encoder.encode(record)); lines.append(0x0A) }
        let jsonl = dir.appendingPathComponent("verified.jsonl")
        try lines.write(to: jsonl)
        let shards = dir.appendingPathComponent("verified-shards", isDirectory: true)
        let since = t0.addingTimeInterval(-86400)
        _ = VerifiedHistory.loadOrBuild(jsonlURL: jsonl, shardDirectory: shards, since: since)

        // Mark the manifest as the previous build's and break the city file: only a rebuild can read it.
        let manifestURL = shards.appendingPathComponent("manifest.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        XCTAssertEqual(manifest["version"] as? Int, 2)
        manifest["version"] = 1
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        let files = try FileManager.default.contentsOfDirectory(at: shards, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "vbin" { try Data("VHC1 old layout".utf8).write(to: file) }

        let rebuilt = VerifiedHistory.loadOrBuild(jsonlURL: jsonl, shardDirectory: shards, since: since).history
        XCTAssertEqual(rebuilt.records(for: city), records)
    }

    // MARK: Which station

    func testTheCityStartsOnTheLowestIdSeenInTheFirst36Hours() {
        XCTAssertLessThan(near, far, "the two ids these tests use, in order")
        let timeline = TruthStation.timeline(sightings(near, hours(0..<30)) + sightings(far, hours(0..<30)))
        XCTAssertEqual(timeline.current, near)
        XCTAssertEqual(timeline.spans, [TruthStation.Span(stationID: near, after: .distantPast)])
        XCTAssertTrue(timeline.switches.isEmpty)

        // Seen 36 hours after the first pair, it still starts the city. An hour later it does not.
        let justInTime = TruthStation.timeline(sightings(far, hours(0..<60)) + sightings(near, hours(36..<60)))
        XCTAssertEqual(justInTime.current, near)
        let late = TruthStation.timeline(sightings(far, hours(0..<60)) + sightings(near, hours(37..<60)))
        XCTAssertEqual(late.current, far)
        XCTAssertEqual(late.spans.count, 1, "and a station that keeps reporting is not left for one that turned up later")
    }

    func testHowManyPairsEachStationHasDoesNotDecide() {
        // One Mac sleeps for a night and the other gets ahead. The city must not change station for that.
        let even = TruthStation.timeline(sightings(near, hours(0..<48)) + sightings(far, hours(0..<48)))
        let behind = TruthStation.timeline(sightings(near, hours(0..<20) + hours(40..<48)) + sightings(far, hours(0..<48)))
        let farBehind = TruthStation.timeline(sightings(near, hours(0..<5)) + sightings(far, hours(0..<40)))
        for timeline in [even, behind, farBehind] {
            XCTAssertEqual(timeline.current, near)
            XCTAssertEqual(timeline.spans.count, 1)
        }
    }

    func testTheSetsOldestPairsAgingOutDoesNotMoveTheCity() {
        // Six days of two stations side by side. The lower id was silent for a day in the middle, which is
        // not long enough to lose the city. Wherever the oldest day is cut off, the answer is the same.
        let nearHours = hours(0..<60) + hours(84..<144)
        let farHours = hours(0..<144)
        for cut in stride(from: 0.0, through: 96.0, by: 6.0) {
            let timeline = TruthStation.timeline(sightings(near, nearHours.filter { $0 >= cut })
                                                 + sightings(far, farHours.filter { $0 >= cut }))
            XCTAssertEqual(timeline.current, near, "cut at hour \(cut)")
            XCTAssertEqual(timeline.spans.count, 1, "cut at hour \(cut)")
        }
    }

    func testEveryMacArrivesAtTheSameStationWhateverOrderThePairsCame() {
        let mine = sightings(near, hours(0..<40)) + sightings(far, hours(90..<130))
        let theirs = sightings(far, hours(5..<10)) + sightings(near, hours(20..<50))
        let expected = TruthStation.timeline(mine + theirs)
        XCTAssertEqual(TruthStation.timeline(theirs + mine), expected)
        XCTAssertEqual(TruthStation.timeline(Array((mine + theirs).reversed())), expected)
        XCTAssertEqual(TruthStation.timeline(mine + theirs + mine + theirs), expected, "a pair held twice counts once")
        XCTAssertEqual(expected.spans.map(\.stationID), [near, far])
    }

    func testNoPairNamingAStationMeansNoTimeline() {
        let timeline = TruthStation.timeline([])
        XCTAssertTrue(timeline.isEmpty)
        XCTAssertNil(timeline.current)
        XCTAssertNil(timeline.station(at: t0))
        XCTAssertTrue(timeline.accepts(stationID: near, valid: t0), "with nothing to go by, every pair is scored")
    }

    // MARK: The 36 hours

    func testTheStationDoesNotChangeBefore36HoursOfSilence() {
        // The city's station was last heard at hour 47. The other one reports through hour 82: 35 hours.
        let timeline = TruthStation.timeline(sightings(near, hours(0..<48)) + sightings(far, hours(10..<83)))
        XCTAssertEqual(timeline.current, near)
        XCTAssertTrue(timeline.switches.isEmpty)
        XCTAssertFalse(timeline.accepts(stationID: far, valid: hour(60)))
        XCTAssertTrue(timeline.accepts(stationID: near, valid: hour(40)))
    }

    func testTheStationChangesOnceTheSilenceReaches36Hours() {
        XCTAssertEqual(TruthStation.silenceBeforeSwitch, 36 * 3600)
        let timeline = TruthStation.timeline(sightings(near, hours(0..<48)) + sightings(far, hours(10..<84)))
        XCTAssertEqual(timeline.current, far)
        XCTAssertEqual(timeline.switches, [TruthStation.Switch(from: near, to: far, after: hour(47))])
        // The change counts from the old station's last pair, so the hours of the silence are scored.
        XCTAssertTrue(timeline.accepts(stationID: far, valid: hour(48)))
        XCTAssertTrue(timeline.accepts(stationID: far, valid: hour(83)))
        XCTAssertFalse(timeline.accepts(stationID: far, valid: hour(47)), "while both reported, the first one counts")
        XCTAssertTrue(timeline.accepts(stationID: near, valid: hour(47)))
        XCTAssertFalse(timeline.accepts(stationID: far, valid: hour(20)))
        XCTAssertEqual(timeline.station(at: hour(20)), near)
        XCTAssertEqual(timeline.station(at: hour(60)), far)
    }

    func testAGapWithNoOtherStationReportingChangesNothing() {
        // Two days without a pair from anyone (the Mac was asleep), then the same station again.
        let asleep = TruthStation.timeline(sightings(near, hours(0..<10) + hours(60..<70)) + sightings(far, hours(0..<5)))
        XCTAssertEqual(asleep.current, near)
        XCTAssertTrue(asleep.switches.isEmpty)

        // The other station spoke only in the first 36 hours of the gap.
        let early = TruthStation.timeline(sightings(near, hours(0..<10) + hours(60..<70)) + sightings(far, hours(0..<40)))
        XCTAssertEqual(early.spans.count, 1)
        XCTAssertEqual(early.current, near, "the other was last heard 30 hours into the gap")
        let nearFirst = TruthStation.timeline(sightings(near, hours(0..<45) + hours(100..<110)) + sightings(far, hours(46..<80)))
        XCTAssertEqual(nearFirst.current, near, "heard for 34 hours of the gap, never at or past the 36th")
    }

    func testTheCityCanComeBack() {
        let timeline = TruthStation.timeline(sightings(near, hours(0..<24) + hours(120..<200))
                                             + sightings(far, hours(10..<80)))
        XCTAssertEqual(timeline.spans.map(\.stationID), [near, far, near])
        XCTAssertEqual(timeline.switches.map(\.after), [hour(23), hour(79)])
    }

    // MARK: Filtering

    func testOnlyTheCitysStationIsScoredAndOldPairsStay() {
        let records: [VerifiedRecord] = [
            pair(1, station: near, observed: 10), pair(1, station: far, observed: 2, minutes: -5),
            pair(2, station: near, observed: 11), pair(2, station: nil, observed: 11.5, lead: 6),
            pair(3, station: near, observed: 12), pair(3, station: far, observed: 3, minutes: -5),
            pair(1, station: far, observed: 20, loc: other), pair(2, station: far, observed: 21, loc: other),
        ]
        let kept = TruthStation.filtered(records)
        // The second city has only ever used the station the first one leaves out.
        let expected = records.filter { $0.r.loc == other || $0.o.stationID != far }
        XCTAssertEqual(kept, expected, "each city keeps its own station, in the order given")
        XCTAssertTrue(kept.contains { $0.o.stationID == nil }, "a pair saved before stations is still scored")

        let untouched: [VerifiedRecord] = [pair(1, station: nil, observed: 10), pair(2, station: nil, observed: 11)]
        XCTAssertEqual(TruthStation.filtered(untouched), untouched)
    }

    func testTheOtherStationIsTakenOutBeforeTheCopiesAreCollapsed() {
        // Two Macs check the same forecasts, minutes apart, against two stations. The Mac on the wrong
        // station issues first, so the collapse alone keeps its reading for every hour.
        var history = VerifiedHistory()
        var all: [VerifiedRecord] = []
        for h in 0..<30 {
            let right = pair(Double(h), station: near, observed: 10, minutes: 10)
            all.append(right)
            history.append(right)
            guard h < 12 else { continue }
            let wrong = pair(Double(h), station: far, observed: 2)
            all.append(wrong)
            history.append(wrong)
        }
        let before = AccuracySync.collapsedForScoring(all)
        XCTAssertEqual(before.filter { $0.o.t == 2 }.count, 12, "what scoring read before: the truth jumps")

        let scored = history.collapsedForScoring(for: city)
        XCTAssertEqual(scored.count, 30, "one pair an hour")
        XCTAssertTrue(scored.allSatisfy { $0.o.t == 10 && $0.o.stationID == near })
        XCTAssertEqual(history.truthTimeline(for: city).current, near)
        XCTAssertEqual(history.records(for: city).count, 42, "nothing is deleted; the other pairs are only not scored")
    }

    // MARK: Through the verifier

    func testTheVerifierScoresOneStationAndLogsAChange() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-truth-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(hour(50))
        let verifier = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        var first: [VerifiedRecord] = []
        for h in 0..<48 {
            first.append(pair(Double(h), station: near, observed: 2))
            if h > 0 { first.append(pair(Double(h), station: far, observed: 10, minutes: 10)) }
        }
        await verifier.testingSeedVerified(first)
        let start = await verifier.truthStationID(for: city)
        XCTAssertEqual(start, near)
        let report = await verifier.report(city)
        XCTAssertEqual(report.verifiedPairs, 48)
        XCTAssertEqual(report.overall[.blend]?.tempMAE ?? -1, 10, accuracy: 1e-9, "12 forecast against 2 observed, every hour")
        let none = await verifier.truthStationChanges(for: city)
        XCTAssertTrue(none.isEmpty)

        // That Mac goes quiet. 35 hours on, the other has far more pairs, and nothing has changed.
        clock.now = hour(90)
        await verifier.testingSeedVerified((48..<83).map { pair(Double($0), station: far, observed: 10, minutes: 10) })
        let waiting = await verifier.truthStationID(for: city)
        XCTAssertEqual(waiting, near)
        let quiet = await verifier.report(city)
        XCTAssertEqual(quiet.verifiedPairs, 48, "the silent station's hours stay the truth until the change")

        // The 36th hour.
        await verifier.testingSeedVerified([pair(83, station: far, observed: 10, minutes: 10)])
        let moved = await verifier.truthStationID(for: city)
        XCTAssertEqual(moved, far)
        let changes = await verifier.truthStationChanges(for: city)
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes.first?.from, near)
        XCTAssertEqual(changes.first?.to, far)
        XCTAssertEqual(changes.first?.after, hour(47))
        XCTAssertEqual(changes.first?.noted, hour(90))
        let after = await verifier.report(city)
        XCTAssertEqual(after.verifiedPairs, 48 + 36, "the hours of the silence are scored against the new station")

        // The change is on disk, and asking again does not log it twice.
        _ = await verifier.truthStationChanges(for: city)
        let reopened = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        let persisted = await reopened.truthStationChanges(for: city)
        XCTAssertEqual(persisted, changes)
    }
}
