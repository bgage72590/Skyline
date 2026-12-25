import XCTest
@testable import SkylineCore

/// Rain labels and rain scoring: when a forecast hour is paired with what happened, what a station report has
/// to say to count as precipitation, how rain amounts are scored and weighted, and how a day's rain chance is
/// recorded and checked. Every station, reading and place in here is made up.
final class RainLabelScoringTests: XCTestCase {
    /// 2027-01-15 08:00 UTC, on the hour.
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    /// 2027-01-15 00:00 UTC.
    let day0 = Date(timeIntervalSince1970: 20_833 * 86_400)
    let key = "x"
    let utc = TimeZone(identifier: "UTC")!

    private func tempDir(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("skyline-rain-\(name)-\(UUID().uuidString)")
    }

    /// One station reading `minutes` after `hour`.
    private func reading(_ hour: Date, _ minutes: Double, wet: Bool = false, amount: Double? = nil,
                         feed: StationObservation.Feed = .nwsStation) -> StationObservation {
        StationObservation(time: hour.addingTimeInterval(minutes * 60), temperatureC: 10, windKmh: 8,
                           precipLastHourMM: amount, precipitating: wet, feed: feed)
    }

    private func decoder() -> JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }

    private func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e
    }

    /// The pairs a verifier has saved, read back from its file.
    private func savedPairs(in dir: URL) throws -> [VerifiedRecord] {
        let data = try Data(contentsOf: dir.appendingPathComponent("verified.jsonl"))
        return try data.split(separator: UInt8(ascii: "\n")).map { try decoder().decode(VerifiedRecord.self, from: Data($0)) }
    }

    private func keys(of object: some Encodable) throws -> Set<String> {
        let json = try JSONSerialization.jsonObject(with: encoder().encode(object)) as? [String: Any]
        return Set((json ?? [:]).keys)
    }

    // MARK: R1 — an hour is paired once its label has settled

    func testALabelIsSettledFortyFiveMinutesAfterTheHour() {
        XCTAssertEqual(ObservationAggregator.labelSettleDelay, 45 * 60)
        XCTAssertFalse(ObservationAggregator.labelIsSettled(validTime: t0, latestObservation: t0))
        XCTAssertFalse(ObservationAggregator.labelIsSettled(validTime: t0, latestObservation: t0.addingTimeInterval(44 * 60)))
        XCTAssertTrue(ObservationAggregator.labelIsSettled(validTime: t0, latestObservation: t0.addingTimeInterval(45 * 60)))
        XCTAssertTrue(ObservationAggregator.labelIsSettled(validTime: t0, latestObservation: t0.addingTimeInterval(3 * 3600)))
    }

    /// The readings up to 20 minutes past the hour say dry. The hourly report with 1.5 mm in it is published
    /// after them. Pairing at the first chance saved a dry hour for good.
    func testAnHourIsNotPairedUntilItsObservationsAreIn() async throws {
        let dir = tempDir("wait")
        defer { try? FileManager.default.removeItem(at: dir) }
        let valid = t0.addingTimeInterval(3600)
        let clock = TestClock(valid.addingTimeInterval(25 * 60))
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        await v.record([ForecastRecord(loc: key, issued: t0, valid: valid, f: ["blend": SourceValues(t: 9, pop: 60, p: 0.4)])],
                       key: key)

        let early = stride(from: -55.0, through: 20, by: 5).map { reading(valid, $0) }
        await v.ingest(observations: early, key: key)
        var paired = await v.verifiedCount(for: key)
        var waiting = await v.pendingCount(for: key)
        XCTAssertEqual(paired, 0, "20 minutes past the hour is too soon to label it")
        XCTAssertEqual(waiting, 1, "so the forecast keeps waiting")

        clock.now = valid.addingTimeInterval(70 * 60)
        let complete = stride(from: -55.0, through: 45, by: 5).map { reading(valid, $0) } + [reading(valid, -7, amount: 1.5)]
        await v.ingest(observations: complete, key: key)
        paired = await v.verifiedCount(for: key)
        waiting = await v.pendingCount(for: key)
        XCTAssertEqual(paired, 1)
        XCTAssertEqual(waiting, 0)
        let saved = try XCTUnwrap(try savedPairs(in: dir).first)
        XCTAssertEqual(saved.o.wet, true, "the late hourly report is part of the label")
        XCTAssertEqual(saved.o.p, 1.5)
        XCTAssertEqual(saved.o.measurable, true)
    }

    func testEarlierHoursArePairedWhileTheLatestOneWaits() async throws {
        let dir = tempDir("ladder")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(t0.addingTimeInterval(4 * 3600))
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        let hours = (1...3).map { t0.addingTimeInterval(Double($0) * 3600) }
        await v.record(hours.map { ForecastRecord(loc: key, issued: t0, valid: $0, f: ["blend": SourceValues(t: 9)]) }, key: key)
        // Readings every 5 minutes up to 40 minutes past the third hour: it is 5 minutes short of settled.
        let readings = stride(from: 0.0, through: 3 * 60 + 40, by: 5).map { reading(t0, $0) }
        await v.ingest(observations: readings, key: key)
        let paired = try savedPairs(in: dir).map(\.r.valid).sorted()
        XCTAssertEqual(paired, Array(hours.prefix(2)))
        let waiting = await v.testingPendingRecords().map(\.valid)
        XCTAssertEqual(waiting, [hours[2]])
    }

    /// A station that goes quiet never settles its last hour. The forecast waits 36 hours, as it always did for
    /// late observations, and is then dropped instead of being paired with half a label.
    func testAnHourThatNeverSettlesIsDroppedAfterThirtySixHours() async {
        let dir = tempDir("expire")
        defer { try? FileManager.default.removeItem(at: dir) }
        let valid = t0.addingTimeInterval(3600)
        let clock = TestClock(valid.addingTimeInterval(30 * 60))
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        await v.record([ForecastRecord(loc: key, issued: t0, valid: valid, f: ["blend": SourceValues(t: 9)])], key: key)
        let quiet = stride(from: -55.0, through: 20, by: 5).map { reading(valid, $0) }

        clock.now = valid.addingTimeInterval(35 * 3600)
        await v.ingest(observations: quiet, key: key)
        var waiting = await v.pendingCount(for: key)
        XCTAssertEqual(waiting, 1, "35 hours on, the station may still catch up")

        clock.now = valid.addingTimeInterval(36 * 3600 + 60)
        await v.ingest(observations: quiet, key: key)
        waiting = await v.pendingCount(for: key)
        let paired = await v.verifiedCount(for: key)
        XCTAssertEqual(waiting, 0)
        XCTAssertEqual(paired, 0, "dropped, not paired")
    }

    // MARK: R1 — what the NWS calls precipitation

    /// One observation as api.weather.gov sends it, with these `presentWeather` entries.
    private func nwsObservation(_ weather: [Any], at time: Date? = nil) throws -> Data {
        let stamp = ISO8601DateFormatter().string(from: time ?? t0)
        let properties: [String: Any] = [
            "timestamp": stamp,
            "temperature": ["unitCode": "wmoUnit:degC", "value": 4],
            "windSpeed": ["unitCode": "wmoUnit:km_h-1", "value": 10],
            "precipitationLastHour": ["unitCode": "wmoUnit:mm", "value": NSNull()],
            "presentWeather": weather,
        ]
        return try JSONSerialization.data(withJSONObject: ["features": [["properties": properties]]])
    }

    private func entry(_ weather: String, raw: String? = nil, modifier: String? = nil, intensity: String? = nil,
                       vicinity: Any? = nil) -> [String: Any] {
        var out: [String: Any] = ["weather": weather, "intensity": intensity ?? NSNull(), "modifier": modifier ?? NSNull(),
                                  "rawString": raw ?? NSNull()]
        if let vicinity { out["inVicinity"] = vicinity }
        return out
    }

    private func precipitating(_ weather: [Any], file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
        let obs = try NWSObservationParser.decode(try nwsObservation(weather))
        XCTAssertEqual(obs.count, 1, "the observation is kept whatever its weather says", file: file, line: line)
        return obs.first?.precipitating ?? false
    }

    func testFallingPrecipitationCountsForTheNWS() throws {
        let falling: [[String: Any]] = [
            entry("rain", raw: "-RA", intensity: "light"),
            entry("rain", raw: "+RA", intensity: "heavy"),
            entry("rain", raw: "SHRA", modifier: "showers"),
            entry("drizzle", raw: "DZ"),
            entry("drizzle", raw: "FZDZ", modifier: "freezing"),
            entry("rain", raw: "FZRA", modifier: "freezing"),
            entry("snow", raw: "-SN", intensity: "light"),
            entry("snow", raw: "SHSN", modifier: "showers"),
            entry("snow_grains", raw: "SG"),
            entry("ice_pellets", raw: "PL"),
            entry("hail", raw: "GR"),
            entry("snow_pellets", raw: "GS"),
            // With no report text the name decides.
            entry("rain"), entry("snow"), entry("drizzle"), entry("hail"),
            // Text that can't be read leaves it to the name as well.
            entry("rain", raw: "??"),
        ]
        for one in falling {
            XCTAssertTrue(try precipitating([one]), "\(one)")
        }
    }

    func testBlowingSnowIceCrystalsThunderAndVicinityAreNotPrecipitation() throws {
        let dry: [[String: Any]] = [
            entry("snow", raw: "BLSN", modifier: "blowing"),
            entry("snow", raw: "DRSN", modifier: "low_drifting"),
            // Either the modifier or the text is enough to rule it out.
            entry("snow", modifier: "blowing"),
            entry("snow", modifier: "low_drifting"),
            entry("snow", raw: "BLSN"),
            entry("ice_crystals", raw: "IC"),
            entry("ice_crystals"),
            entry("thunderstorms", raw: "TS"),
            entry("thunderstorms"),
            entry("thunderstorms", raw: "VCTS", vicinity: true),
            entry("rain", raw: "VCSH", modifier: "showers", vicinity: true),
            entry("rain", modifier: "showers", vicinity: true),
            entry("rain", raw: "VCSH", modifier: "showers"),
            entry("fog_mist", raw: "BR"),
            entry("fog", raw: "FZFG", modifier: "freezing"),
            entry("haze", raw: "HZ"),
            entry("squalls", raw: "SQ"),
        ]
        for one in dry {
            XCTAssertFalse(try precipitating([one]), "\(one)")
        }
    }

    /// The API has no modifier for a thunderstorm, so it may name rain in a storm `thunderstorms`. The text says
    /// which it was.
    func testAThunderstormWithRainIsPrecipitation() throws {
        XCTAssertTrue(try precipitating([entry("thunderstorms", raw: "TSRA")]))
        XCTAssertTrue(try precipitating([entry("thunderstorms", raw: "+TSRA", intensity: "heavy")]))
        XCTAssertTrue(try precipitating([entry("thunderstorms", raw: "-TSRAGR", intensity: "light")]))
        XCTAssertFalse(try precipitating([entry("thunderstorms", raw: "TS")]))
        // As the API sends a `+TSRA` report: the storm and its rain as two entries, each with the intensity.
        let storm = entry("thunderstorms", raw: "+TS", intensity: "heavy")
        XCTAssertFalse(try precipitating([storm]), "thunder alone, however heavy")
        XCTAssertTrue(try precipitating([storm, entry("rain", raw: "+RA", intensity: "heavy"), entry("fog_mist", raw: "BR")]))
    }

    /// Any name with "rain", "snow" or "drizzle" somewhere in it used to count.
    func testANameThatOnlyContainsAPrecipitationWordDoesNotCount() throws {
        for name in ["blowing_snow", "drifting_snow", "snow_blowing", "rain_in_vicinity", "freezing_spray", "no_rain"] {
            XCTAssertFalse(try precipitating([entry(name)]), name)
        }
    }

    /// The API's name for METAR `UP` is `unknown`. It counts, and so does the older `unknown_precipitation`,
    /// unless there is report text that can't be read as weather.
    func testUnknownPrecipitationIsCountedWithCare() throws {
        XCTAssertTrue(try precipitating([entry("unknown", raw: "UP")]))
        XCTAssertTrue(try precipitating([entry("unknown", raw: "-UP", intensity: "light")]))
        XCTAssertTrue(try precipitating([entry("unknown")]))
        XCTAssertTrue(try precipitating([entry("unknown_precipitation")]))
        XCTAssertTrue(try precipitating([entry("unknown", raw: "")]))
        XCTAssertFalse(try precipitating([entry("unknown", raw: "XYZ")]))
        XCTAssertFalse(try precipitating([entry("unknown_precipitation", raw: "//")]))
        XCTAssertFalse(try precipitating([entry("unknown", raw: "UP", vicinity: true)]))
    }

    func testOneFallingEntryAmongOthersMakesTheObservationWet() throws {
        XCTAssertTrue(try precipitating([entry("fog_mist", raw: "BR"), entry("rain", raw: "-RA")]))
        XCTAssertTrue(try precipitating([entry("snow", raw: "BLSN", modifier: "blowing"), entry("snow", raw: "-SN")]))
        XCTAssertFalse(try precipitating([entry("snow", raw: "BLSN", modifier: "blowing"), entry("ice_crystals", raw: "IC")]))
        XCTAssertFalse(try precipitating([]))
    }

    /// A field of the wrong type is read as missing. It used to be that one bad entry could fail the decode of
    /// every observation in the answer.
    func testOddPresentWeatherDoesNotLoseTheObservations() throws {
        XCTAssertTrue(try precipitating([entry("rain", raw: "-RA", vicinity: "no")]), "an unreadable flag is no flag")
        XCTAssertTrue(try precipitating(["not an entry", entry("rain", raw: "RA")]))
        XCTAssertFalse(try precipitating([["weather": 7, "rawString": ["RA"]]]))
        XCTAssertFalse(try precipitating([["intensity": NSNull()]]))
        XCTAssertTrue(try precipitating([["weather": "RAIN"]]), "names are matched without regard to case")
    }

    func testTheNWSNamesThatCountAreTheOnesItSends() {
        let kinds = NWSObservationParser.precipitationKinds
        for name in ["rain", "drizzle", "snow", "snow_grains", "ice_pellets", "hail", "snow_pellets", "unknown"] {
            XCTAssertTrue(kinds.contains(name), name)
        }
        for name in ["ice_crystals", "thunderstorms", "fog", "fog_mist", "haze", "smoke", "dust", "sand", "spray", "squalls",
                     "funnel_cloud", "volcanic_ash", "dust_storm", "sand_storm", "dust_whirls"] {
            XCTAssertFalse(kinds.contains(name), name)
        }
    }

    // MARK: R1 — measurable rain, from the amount already saved

    func testMeasurableComesFromTheSavedAmount() {
        XCTAssertEqual(ObservedHour.measurableMM, 0.2)
        XCTAssertEqual(ObservedHour(wet: true, p: 1.5).measurable, true)
        XCTAssertEqual(ObservedHour(wet: true, p: 0.254).measurable, true, "0.01 inch")
        XCTAssertEqual(ObservedHour(wet: true, p: 0.2).measurable, true)
        XCTAssertEqual(ObservedHour(wet: true, p: 0.1).measurable, false, "a trace made the hour wet but measured nothing")
        XCTAssertEqual(ObservedHour(wet: true, p: 0).measurable, false)
        XCTAssertEqual(ObservedHour(wet: false, p: 0).measurable, false)
        XCTAssertEqual(ObservedHour(wet: false).measurable, false, "a dry hour with no amount measured nothing")
        XCTAssertEqual(ObservedHour(p: 0.5).measurable, true, "an amount says so without a label")
        XCTAssertNil(ObservedHour(wet: true).measurable, "wet from present weather alone: nobody knows how much fell")
        XCTAssertNil(ObservedHour(t: 10).measurable)
    }

    /// A line of verified.jsonl as it has always been written. It decodes as before, and writing it back adds
    /// nothing: measurable is worked out, never saved.
    func testSavedPairsKeepTheirFormat() throws {
        let line = #"{"r":{"loc":"40.0000,-75.2000","issued":1767582000,"valid":1767589200,"f":{"icon_seamless":{"t":10,"pop":76,"p":0.5}}},"o":{"t":11,"wet":true,"p":0.3}}"#
        let record = try decoder().decode(VerifiedRecord.self, from: Data(line.utf8))
        XCTAssertEqual(record.o.wet, true)
        XCTAssertEqual(record.o.p, 0.3)
        XCTAssertEqual(record.o.measurable, true)
        XCTAssertEqual(try keys(of: record.o), ["t", "wet", "p"])
        XCTAssertEqual(try keys(of: ObservedHour(t: 3, wet: true)), ["t", "wet"])
        let again = try decoder().decode(VerifiedRecord.self, from: encoder().encode(record))
        XCTAssertEqual(again, record)
    }

    func testAnHourIsWetAtTheMeasurableAmount() {
        func label(_ amount: Double) -> Bool? {
            ObservationAggregator.observe([reading(t0, -7, amount: amount)], validTime: t0)?.wet
        }
        XCTAssertEqual(label(0.2), true)
        XCTAssertEqual(label(0.3), true)
        XCTAssertEqual(label(0.1), false)
        XCTAssertEqual(label(0), false)
    }

    // MARK: R11 — METAR weather is read group by group

    func testGroupsThatReportFallingPrecipitation() {
        let wet = ["RA", "-RA", "+RA", "DZ", "-DZ", "SN", "-SN", "+SN", "SG", "PL", "GR", "GS", "UP", "-UP",
                   "SHRA", "+SHRA", "-SHRA", "SHSN", "SHGS", "SHGR", "SHPL", "TSRA", "+TSRA", "-TSRAGR", "TSSN", "TSGR",
                   "FZRA", "-FZRA", "FZDZ", "FZUP", "RASN", "SNRA", "-RADZ", "RAPL", "-SHRASN", "SH", "-ra"]
        for token in wet {
            XCTAssertTrue(METARParser.isWetToken(token), token)
            XCTAssertEqual(METARWeatherGroup(token)?.isPrecipitating, true, token)
        }
    }

    /// Each of these holds the letters of a precipitation or "wet" code, which is all the old matching looked
    /// for, and none of them is precipitation at the station.
    func testGroupsThatAreNotFallingPrecipitation() {
        let dry = ["BLSN", "+BLSN", "DRSN", "BLDU", "BLSA", "DRSA", "DRDU", "FZFG", "IC", "TS", "VCTS", "VCSH", "VCFG",
                   "VCBLSN", "VCSHRA", "RERA", "RESN", "RESHSN", "RETS", "REFZRA", "BR", "FG", "MIFG", "BCFG", "PRFG", "HZ",
                   "FU", "VA", "DU", "SA", "PY", "SQ", "+FC", "FC", "PO", "DS", "SS", "FZ", "BL", "DR"]
        for token in dry {
            XCTAssertFalse(METARParser.isWetToken(token), token)
            XCTAssertEqual(METARWeatherGroup(token)?.isPrecipitating, false, "\(token) is weather, and not falling")
        }
    }

    func testEverythingElseInAReportIsNotAWeatherGroup() {
        let other = ["SNOCLO", "TSNO", "FZRANO", "RAB05", "SNE32", "NSW", "CAVOK", "AUTO", "COR", "METAR", "SPECI", "NOSIG",
                     "TEMPO", "BECMG", "RMK", "BKN015", "SCT020TCU", "FEW030CB", "OVC008", "NSC", "NCD", "SKC", "CLR",
                     "VV002", "18008KT", "VRB03MPS", "9999", "10SM", "0800", "R24/P2000", "R24/SNOCLO", "M05/M08", "21/15",
                     "Q1012", "A2985", "LFPG", "EGLL", "KJFK", "111230Z", "WS", "RED", "BLU", "//", "////", "", "+", "-",
                     "VC", "RE", "SNSH", "RAX", "RA/SN", "SN,", "TSRAGRSNPLDZ"]
        for token in other {
            XCTAssertNil(METARWeatherGroup(token), token)
            XCTAssertFalse(METARParser.isWetToken(token), token)
        }
    }

    func testAGroupKeepsItsParts() throws {
        let showers = try XCTUnwrap(METARWeatherGroup("-SHRA"))
        XCTAssertEqual(showers.intensity, .light)
        XCTAssertEqual(showers.descriptors, ["SH"])
        XCTAssertEqual(showers.phenomena, ["RA"])
        XCTAssertFalse(showers.inVicinity)
        XCTAssertFalse(showers.isRecent)
        let storm = try XCTUnwrap(METARWeatherGroup("+TSRAGR"))
        XCTAssertEqual(storm.intensity, .heavy)
        XCTAssertEqual(storm.descriptors, ["TS"])
        XCTAssertEqual(storm.phenomena, ["RA", "GR"])
        let nearby = try XCTUnwrap(METARWeatherGroup("VCTS"))
        XCTAssertTrue(nearby.inVicinity)
        XCTAssertEqual(nearby.intensity, .moderate)
        XCTAssertEqual(nearby.phenomena, [])
        let recent = try XCTUnwrap(METARWeatherGroup("RERA"))
        XCTAssertTrue(recent.isRecent)
        XCTAssertEqual(recent.phenomena, ["RA"])
        XCTAssertEqual(try XCTUnwrap(METARWeatherGroup("FZFG")).descriptors, ["FZ"])
        XCTAssertEqual(try XCTUnwrap(METARWeatherGroup("FZFG")).phenomena, ["FG"])
    }

    func testAReportIsWetOnlyWhenAGroupSaysSo() {
        func wet(_ weather: String) -> Bool? {
            METARParser.parse("METAR ENXX 151220Z 02012KT 4000 \(weather) BKN012 M04/M06 Q1002").wet
        }
        XCTAssertEqual(wet("-SN"), true)
        XCTAssertEqual(wet("+SHRA"), true)
        XCTAssertEqual(wet("TSRA"), true)
        XCTAssertEqual(wet("-RA BR"), true)
        XCTAssertEqual(wet("BR -DZ"), true)
        XCTAssertEqual(wet("-SN BLSN"), true, "snow is falling as well as blowing")
        XCTAssertEqual(wet("VCSH -RA"), true)
        XCTAssertEqual(wet("BLSN"), false)
        XCTAssertEqual(wet("DRSN"), false)
        XCTAssertEqual(wet("FZFG"), false)
        XCTAssertEqual(wet("IC"), false)
        XCTAssertEqual(wet("TS"), false)
        XCTAssertEqual(wet("VCTS"), false)
        XCTAssertEqual(wet("VCSH"), false)
        XCTAssertEqual(wet("BR"), false)
        XCTAssertEqual(wet("BLSN IC VCSH"), false)
        XCTAssertNil(METARParser.parse("METAR ENXX 151220Z 02012KT 9999 BKN012 M04/M06 Q1002").wet,
                     "a report with no weather group says nothing either way")
    }

    func testOnlyTheObservationPartOfAReportIsRead() {
        let recent = METARParser.parse("METAR ENXX 151220Z 02012KT 9999 SCT030 04/01 Q1002 RERA")
        XCTAssertEqual(recent.wet, false, "rain that had ended is not rain at the time of the report")
        XCTAssertEqual(METARParser.parse("METAR ENXX 151220Z 02012KT 9999 SCT030 04/01 Q1002 TEMPO 3000 SHRA").wet, nil)
        XCTAssertEqual(METARParser.parse("METAR ENXX 151220Z 02012KT 9999 SCT030 04/01 Q1002 BECMG 4000 -RA").wet, nil)
        XCTAssertEqual(METARParser.parse("KXXX 151253Z 02012KT 10SM SCT030 04/01 A2985 RMK AO2 RAE32 TSNO").wet, nil)
        XCTAssertEqual(METARParser.parse("METAR ENXX 151220Z 02012KT 9999 NSW SCT030 04/01 Q1002").wet, false)
        XCTAssertEqual(METARParser.parse("METAR ENXX 151220Z 00000KT CAVOK 04/01 Q1002").wet, false)
        XCTAssertEqual(METARParser.parse("METAR ENXX 151220Z 02012KT 2000 R24/SNOCLO M04/M06 Q1002").wet, nil,
                       "a closed runway is not snow")
        // The forecast of change an Australian report ends with.
        XCTAssertEqual(METARParser.parse("METAR YXXX 151220Z 16012KT 9999 SCT035 18/11 Q1021 INTER 1230/1530 4000 SHRA").wet, nil)
        XCTAssertEqual(METARParser.parse("METAR YXXX 151220Z 16012KT 9999 SCT035 18/11 Q1021 FM1300 18015KT 9999 -SHRA").wet, nil)
        XCTAssertEqual(METARParser.parse("METAR YXXX 151220Z 16012KT 6000 -RA SCT035 18/11 Q1021 FM1300 18015KT CAVOK").wet, true)
        XCTAssertTrue(METARParser.endsObservation("FM1300"))
        XCTAssertFalse(METARParser.endsObservation("FM13"), "only a change group with its time")
        XCTAssertFalse(METARParser.endsObservation("FMXXXX"))
    }

    /// `VAPO` reads as a weather group (volcanic ash, dust whirls). The station comes off first, whichever way
    /// round the words before it are.
    func testTheStationIdentifierIsNeverReadAsWeather() {
        for report in ["METAR VAPO 151230Z 27005KT 6000 FEW020 30/20 Q1010 NOSIG",
                       "COR METAR VAPO 151230Z 27005KT 6000 FEW020 30/20 Q1010 NOSIG",
                       "METAR COR VAPO 151230Z 27005KT 6000 FEW020 30/20 Q1010 NOSIG",
                       "SPECI VAPO 151230Z 27005KT 6000 FEW020 30/20 Q1010",
                       "VAPO 151230Z 27005KT 6000 FEW020 30/20 Q1010"] {
            let parsed = METARParser.parse(report, reference: t0)
            XCTAssertEqual(parsed.stationID, "VAPO", report)
            XCTAssertNil(parsed.wet, report)
            XCTAssertEqual(parsed.temperatureC, 30, report)
            XCTAssertNotNil(parsed.time, report)
        }
    }

    func testDecodedReportsCarryTheGroupReading() throws {
        func row(_ minute: Int, _ report: String) -> [String: Any] {
            ["icaoId": "ENXX", "obsTime": Int(t0.timeIntervalSince1970) + minute * 60, "temp": -4, "wspd": 12, "rawOb": report]
        }
        let rows = [
            row(0, "METAR ENXX 150800Z 02012KT 4000 BLSN BKN012 M04/M06 Q1002"),
            row(30, "METAR ENXX 150830Z 02012KT 4000 -SN BLSN BKN012 M04/M06 Q1002"),
            row(60, "METAR ENXX 150900Z 02012KT 0400 FZFG VV002 M04/M04 Q1002"),
            row(90, "METAR ENXX 150930Z 02012KT 9999 VCSH SCT030 M02/M06 Q1002"),
            row(120, "METAR ENXX 151000Z 02012KT 9999 SCT030 M02/M06 Q1002"),
        ]
        let decoded = METARClient.decodeMetars(try JSONSerialization.data(withJSONObject: rows), loc: key, reference: t0)
        XCTAssertEqual(decoded.map(\.wet), [false, true, false, false, nil])
        let observations = METARClient.asStationObservations(decoded)
        XCTAssertEqual(observations.map(\.precipitating), [false, true, false, false, false])
        XCTAssertTrue(observations.allSatisfy { $0.feed == .metarReport && $0.precipLastHourMM == nil })
    }

    // MARK: R11 — two METAR reports label an hour

    func testTwoHalfHourlyReportsLabelAnHour() {
        func label(_ readings: [StationObservation]) -> Bool? {
            ObservationAggregator.observe(readings, validTime: t0)?.wet
        }
        XCTAssertEqual(label([reading(t0, -30, feed: .metarReport), reading(t0, 0, feed: .metarReport)]), false)
        XCTAssertEqual(label([reading(t0, -30, wet: true, feed: .metarReport), reading(t0, 0, feed: .metarReport)]), true)
        XCTAssertEqual(label([reading(t0, -40, feed: .metarReport), reading(t0, -10, wet: true, feed: .metarReport)]), true,
                       "a station that reports at 20 and 50 past")
        XCTAssertEqual(label([reading(t0, -30, wet: true, feed: .metarReport), reading(t0, 0, wet: true, feed: .metarReport)]), true)
        // Three reports label an hour as they always did, however close together.
        XCTAssertEqual(label([reading(t0, -9, feed: .metarReport), reading(t0, -4, feed: .metarReport),
                              reading(t0, 0, feed: .metarReport)]), false)
    }

    func testTwoReportsAreNotEnoughWhenTheyAreOneLook() {
        func label(_ readings: [StationObservation]) -> Bool? {
            ObservationAggregator.observe(readings, validTime: t0)?.wet
        }
        XCTAssertNil(label([reading(t0, 0, feed: .metarReport)]), "an hourly station has one report an hour")
        XCTAssertNil(label([reading(t0, -4, feed: .metarReport), reading(t0, 0, feed: .metarReport)]),
                     "a report and its correction four minutes later")
        XCTAssertNil(label([reading(t0, -19, feed: .metarReport), reading(t0, 0, feed: .metarReport)]))
        XCTAssertEqual(label([reading(t0, -20, feed: .metarReport), reading(t0, 0, feed: .metarReport)]), false)
        XCTAssertNil(label([reading(t0, -61, feed: .metarReport), reading(t0, 0, feed: .metarReport)]),
                     "the earlier report belongs to the hour before")
    }

    /// US station readings come every 5 or 20 minutes, so two of them is a gap, and the rule for them is unchanged.
    func testStationReadingsStillNeedThree() {
        func label(_ readings: [StationObservation]) -> Bool? {
            ObservationAggregator.observe(readings, validTime: t0)?.wet
        }
        XCTAssertNil(label([reading(t0, -30), reading(t0, 0)]))
        XCTAssertNil(label([reading(t0, -30, wet: true), reading(t0, 0, wet: true)]))
        XCTAssertNil(label([reading(t0, -30, feed: .metarReport), reading(t0, 0)]), "one of each is not two reports")
        XCTAssertEqual(label([reading(t0, -40), reading(t0, -20), reading(t0, 0)]), false)
        XCTAssertEqual(label([reading(t0, -30), reading(t0, 0, amount: 0.5)]), true, "a measured amount still labels the hour")
        XCTAssertEqual(StationObservation(time: t0, temperatureC: 1, windKmh: nil, precipLastHourMM: nil, precipitating: false).feed,
                       .nwsStation, "a reading is a station reading unless it says otherwise")
    }

    func testStoredRowsBecomeReadingsOfTheRightKind() {
        let report = MetarObservationRecord(loc: key, stationID: "ENXX", time: t0, temperatureC: -4, windKmh: 12, wet: true,
                                            raw: "METAR ENXX 150800Z 02012KT 4000 -SN BKN012 M04/M06 Q1002")
        let station = MetarObservationRecord(loc: key, stationID: "KXXX", time: t0, temperatureC: 4, windKmh: 12, wet: false,
                                             precipMM: 0.8)
        XCTAssertTrue(report.isMETARReport)
        XCTAssertFalse(station.isMETARReport)
        let readings = METARClient.asStationObservations([report, station])
        XCTAssertEqual(readings[0].feed, .metarReport)
        XCTAssertTrue(readings[0].precipitating)
        XCTAssertNil(readings[0].precipLastHourMM)
        XCTAssertEqual(readings[1].feed, .nwsStation)
        XCTAssertEqual(readings[1].precipLastHourMM, 0.8)
        XCTAssertNil(MetarObservationRecord(loc: key, stationID: "KXXX", time: t0, temperatureC: 4, windKmh: nil, wet: nil,
                                            precipMM: .nan).precipMM)
    }

    /// A city abroad, start to finish: half-hourly reports, snow in one hour and only blowing snow in the next.
    /// Both hours used to go unlabelled (two reports), and with three reports the second would have been wet.
    /// An automatic station with no weather sensor writes `//` where the weather goes. A report with no
    /// weather group at all means there was no weather; this one means nobody could tell.
    func testAStationThatCannotTellTheWeatherGivesNoDryLabel() {
        let blind = "METAR YXXX 150730Z AUTO 16012KT 9999 // SCT035 18/11 Q1021"
        let clear = "METAR YXXX 150730Z 16012KT 9999 SCT035 18/11 Q1021"
        let rain = "METAR YXXX 150730Z 16012KT 6000 -RA SCT035 18/11 Q1021"
        XCTAssertTrue(METARParser.weatherIsMissing(blind))
        XCTAssertNil(METARParser.parse(blind).wet)
        XCTAssertEqual(METARParser.parse(blind).temperatureC, 18)
        XCTAssertFalse(METARParser.weatherIsMissing(clear), "no weather to report")
        XCTAssertFalse(METARParser.weatherIsMissing(rain))
        XCTAssertFalse(METARParser.weatherIsMissing("METAR ENXX 150730Z AUTO 02012KT //// ////// 04/01 Q1002"),
                       "visibility and cloud that could not be measured are other groups")
        XCTAssertFalse(METARParser.weatherIsMissing("KXXX 150753Z 02012KT 10SM SCT030 04/01 A2985 RMK AO2 // T00440011"),
                       "remarks are not the observation")
        XCTAssertFalse(METARParser.weatherIsMissing(""))

        func row(_ minutes: Double, _ raw: String) -> MetarObservationRecord {
            let parsed = METARParser.parse(raw)
            return MetarObservationRecord(loc: key, stationID: "YXXX", time: t0.addingTimeInterval(minutes * 60),
                                          temperatureC: parsed.temperatureC, windKmh: parsed.windKmh, wet: parsed.wet, raw: raw)
        }
        func observed(_ rows: [MetarObservationRecord]) -> ObservedHour? {
            ObservationAggregator.observe(METARClient.asStationObservations(rows), validTime: t0)
        }
        XCTAssertEqual(METARClient.asStationObservations([row(-30, blind), row(0, clear), row(0, rain)]).map(\.weatherObserved),
                       [false, true, true])
        XCTAssertEqual(observed([row(-30, clear), row(0, clear)])?.wet, false)
        XCTAssertEqual(observed([row(-30, rain), row(0, clear)])?.wet, true)
        let unseen = observed([row(-30, blind), row(0, blind)])
        XCTAssertNotNil(unseen)
        XCTAssertNil(unseen?.wet, "the hour gets no label")
        XCTAssertEqual(unseen?.t, 18, "and keeps its temperature")
        XCTAssertNil(observed([row(-30, blind), row(0, clear)])?.wet, "one report that saw the weather is not two")
        // Readings from the NWS station feed carry no report text and are read as before.
        XCTAssertTrue(reading(t0, 0).weatherObserved)
    }

    func testACityAbroadGetsRainLabelsFromHalfHourlyReports() async throws {
        let dir = tempDir("abroad")
        defer { try? FileManager.default.removeItem(at: dir) }
        let city = "48.8566,2.3522"
        let clock = TestClock(t0.addingTimeInterval(4 * 3600))
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        let station = MetarStationPick(stationID: "LFXX", coordinate: Coordinate(latitude: 48.9, longitude: 2.4),
                                       distanceKm: 8, pickedAt: clock.now)
        func report(_ minutes: Int, _ weather: String) -> MetarObservationRecord {
            MetarObservationRecord(loc: city, stationID: "LFXX", time: t0.addingTimeInterval(Double(minutes) * 60),
                                   temperatureC: -2, windKmh: 20, wet: METARParser.isWetToken(weather),
                                   raw: "METAR LFXX 150800Z 02012KT 4000 \(weather) BKN012 M02/M04 Q1002")
        }
        // 08:00 … 11:00 UTC. Snow from 08:30 to 09:00, then blowing snow, then nothing.
        let reports = [report(0, "BR"), report(30, "-SN"), report(60, "-SN"), report(90, "BLSN"), report(120, "BLSN"),
                       report(150, "BR"), report(180, "BR")]
        await v.seedBenchmark(station: station, key: city, metars: reports)
        let hours = (1...3).map { t0.addingTimeInterval(Double($0) * 3600) }
        await v.record(hours.map {
            ForecastRecord(loc: city, issued: t0.addingTimeInterval(-6 * 3600), valid: $0,
                           f: ["blend": SourceValues(t: -1, pop: 40), "ecmwf_ifs025": SourceValues(t: -1, pop: 40, p: 0.3)])
        }, key: city)
        await v.runMeasurement(key: city, coordinate: Coordinate(latitude: 48.8566, longitude: 2.3522),
                               timeZoneIdentifier: "Europe/Paris", daily: [],
                               openMeteo: try OpenMeteoResponse.decode(Fixture.data("om_paris")), blended: [], isUS: false)

        let store = BenchmarkStore(directory: dir.appendingPathComponent("benchmark"), client: MockHTTPClient(),
                                   now: { clock.now })
        let checked = await store.metarVerifiedRecords(for: city).sorted { $0.r.valid < $1.r.valid }
        // 11:00 is the newest report, so 10:00 has settled (an hour past it) and 11:00 has not.
        XCTAssertEqual(checked.map(\.r.valid), Array(hours.prefix(2)))
        XCTAssertEqual(checked.map(\.o.wet), [true, false], "snow in the hour to 09:00, blowing snow only in the hour to 10:00")
        XCTAssertEqual(checked.map(\.o.p), [nil, nil], "a METAR measures no hourly amount")
        XCTAssertEqual(checked.map(\.o.measurable), [nil, false])
        let waiting = await v.testingPendingRecords().map(\.valid)
        XCTAssertEqual(waiting, [hours[2]], "the last hour waits for a later report before it is paired for good")
    }

    // MARK: R6 — rain amount is scored against measured rain

    func testAmountOutcomesAreCountedAgainstWhatWasMeasured() {
        var s = SourceScore(source: .icon)
        s.add(SourceValues(p: 1), ObservedHour(wet: true, p: 0.5), weight: 1, day: 1, hour: 24)   // hit
        s.add(SourceValues(p: 0), ObservedHour(wet: true, p: 0.5), weight: 1, day: 1, hour: 25)   // miss
        s.add(SourceValues(p: 1), ObservedHour(wet: false), weight: 1, day: 1, hour: 26)          // false alarm
        s.add(SourceValues(p: 0.1), ObservedHour(wet: false), weight: 1, day: 1, hour: 27)        // correct: 0.1 mm is no call
        s.add(SourceValues(p: 0.2), ObservedHour(wet: true, p: 0.1), weight: 1, day: 2, hour: 48) // a trace: false alarm
        s.add(SourceValues(p: 1), ObservedHour(wet: true), weight: 1, day: 3, hour: 72)           // wet, amount unknown: left out
        s.add(SourceValues(pop: 90), ObservedHour(wet: true, p: 2), weight: 1, day: 3, hour: 73)  // no forecast amount: left out
        XCTAssertEqual(s.amountHits, 1)
        XCTAssertEqual(s.amountMisses, 1)
        XCTAssertEqual(s.amountFalseAlarms, 2)
        XCTAssertEqual(s.amountCorrectNegatives, 1)
        XCTAssertEqual(s.amountN, 5)
        XCTAssertEqual(s.amountWetN, 2)
        XCTAssertEqual(s.amountEventN, 4)
        XCTAssertEqual(s.measuredWetHours, [24, 25])
        XCTAssertEqual(s.measuredWetDays, [1])
        XCTAssertEqual(s.rainDays, [1, 2], "days with an hour that could be scored")
        XCTAssertEqual(s.amountRainN, 0, "the old sums are no longer filled")
        XCTAssertEqual(s.amountRainWrong, 0)
        // The wet-label scores the Accuracy screen shows are counted as before.
        XCTAssertEqual(s.rainN, 7)
        XCTAssertEqual(s.wetHours, 5)
    }

    func testEquitableThreatScoreBiasAndThreatScore() {
        func score(_ hits: Double, _ misses: Double, _ falseAlarms: Double, _ correct: Double) -> SourceScore {
            var s = SourceScore(source: .icon)
            s.amountHits = hits; s.amountMisses = misses; s.amountFalseAlarms = falseAlarms; s.amountCorrectNegatives = correct
            return s
        }
        let mixed = score(20, 10, 30, 140)
        XCTAssertEqual(mixed.amountETS!, 12.5 / 52.5, accuracy: 1e-12)
        XCTAssertEqual(mixed.amountCSI!, 20.0 / 60, accuracy: 1e-12)
        XCTAssertEqual(mixed.amountBias!, 50.0 / 30, accuracy: 1e-12)
        XCTAssertEqual(score(30, 0, 0, 170).amountETS!, 1, accuracy: 1e-12, "every wet hour called and no other")
        // Never forecasting rain, and always forecasting it, both score nothing.
        XCTAssertEqual(score(0, 30, 0, 170).amountETS!, 0, accuracy: 1e-12)
        XCTAssertEqual(score(0, 30, 0, 170).amountBias!, 0, accuracy: 1e-12)
        XCTAssertEqual(score(30, 0, 170, 0).amountETS!, 0, accuracy: 1e-12)
        // Worse than chance is below zero.
        XCTAssertLessThan(score(0, 30, 30, 140).amountETS!, 0)
        XCTAssertNil(SourceScore(source: .icon).amountETS)
        XCTAssertNil(SourceScore(source: .icon).amountBias)
        XCTAssertNil(SourceScore(source: .icon).amountCSI)
        XCTAssertNil(score(0, 0, 0, 100).amountETS, "no rain forecast or measured: nothing to score")
        XCTAssertNil(score(0, 0, 0, 100).amountBias)
        XCTAssertNil(score(50, 0, 0, 0).amountETS, "rain every hour and forecast every hour: chance does as well")
    }

    /// `days` days of 20 hours each at a 3-hour lead. Where it rains the station measures 1 mm.
    /// - Parameters:
    ///   - measured: false leaves the amount out of every wet hour, as a station that reports none does.
    ///   - wet: whether it rains in an hour of a day. The default is two hours every day.
    ///   - call: whether a source forecasts rain, given the day, the hour and whether it rained.
    private func amountRecords(days: Int, measured: Bool = true,
                               wet: (_ day: Int, _ hour: Int) -> Bool = { _, hour in hour == 5 || hour == 6 },
                               _ call: (_ source: VerificationSource, _ day: Int, _ hour: Int, _ wet: Bool) -> Bool)
        -> [VerifiedRecord] {
        var out: [VerifiedRecord] = []
        for day in 0..<days {
            for hour in 0..<20 {
                let valid = day0.addingTimeInterval(Double(day) * 86_400 + Double(hour) * 3600)
                let rained = wet(day, hour)
                var f: [String: SourceValues] = [:]
                for source in [VerificationSource.ecmwf, .icon] {
                    f[source.rawValue] = SourceValues(p: call(source, day, hour, rained) ? 1 : 0)
                }
                let observed = ObservedHour(wet: rained, p: rained && measured ? 1 : nil)
                out.append(VerifiedRecord(ForecastRecord(loc: key, issued: valid.addingTimeInterval(-3 * 3600), valid: valid, f: f),
                                          observed))
            }
        }
        return out
    }

    /// ECMWF here forecasts rain a quarter as often as it falls and is never wrong when it does. ICON catches
    /// every wet hour and also calls three dry hours a day wet.
    private func timidAndBold(days: Int) -> [VerifiedRecord] {
        amountRecords(days: days) { source, day, hour, wet in
            source == .ecmwf ? (wet && hour == 5 && day % 2 == 0) : (wet || (10...12).contains(hour))
        }
    }

    private func rainWeights(_ records: [VerifiedRecord], _ change: (inout AdaptiveWeighting.Config) -> Void = { _ in })
        -> (scores: AccuracyScorer.Scores, weights: BlendWeights) {
        var config = AdaptiveWeighting.Config()
        config.kinds = [.rain]
        change(&config)
        let scores = AccuracyScorer.score(records, now: day0.addingTimeInterval(30 * 86_400), halfLifeDays: 0)
        return (scores, AdaptiveWeighting.weights(from: scores, config: config))
    }

    /// The share of hours called wrong was the old score, and the timid source has the better one: it is wrong
    /// only when it rains, and most hours are dry. It got the larger weight for forecasting too little rain.
    func testForecastingTooLittleRainNoLongerWinsTheWeight() throws {
        let (scores, weights) = rainWeights(timidAndBold(days: 8))
        let timid = try XCTUnwrap(scores.byBucket[.h0to6]?[.ecmwf])
        let bold = try XCTUnwrap(scores.byBucket[.h0to6]?[.icon])
        XCTAssertEqual([timid.amountHits, timid.amountMisses, timid.amountFalseAlarms, timid.amountCorrectNegatives], [4, 12, 0, 144])
        XCTAssertEqual([bold.amountHits, bold.amountMisses, bold.amountFalseAlarms, bold.amountCorrectNegatives], [16, 0, 24, 120])
        // Wrong in 7.5% of hours against 15%: the old score preferred the timid source by two to one.
        XCTAssertEqual((timid.amountMisses + timid.amountFalseAlarms) / timid.amountN, 0.075, accuracy: 1e-12)
        XCTAssertEqual((bold.amountMisses + bold.amountFalseAlarms) / bold.amountN, 0.15, accuracy: 1e-12)
        XCTAssertEqual(timid.amountBias!, 0.25, accuracy: 1e-12)
        XCTAssertEqual(bold.amountBias!, 2.5, accuracy: 1e-12)
        // Skill says the opposite.
        XCTAssertEqual(timid.amountETS!, 3.6 / 15.6, accuracy: 1e-12)
        XCTAssertEqual(bold.amountETS!, 12.0 / 36, accuracy: 1e-12)

        // Each multiplier is skill over mean skill, shrunk by the 16 measured-wet hours: 16 / (16 + 40).
        let mean = (3.6 / 15.6 + 12.0 / 36) / 2
        let shrink = 16.0 / 56
        XCTAssertEqual(weights.multiplier(.rain, .icon, leadHours: 3), 1 + (12.0 / 36 / mean - 1) * shrink, accuracy: 1e-9)
        XCTAssertEqual(weights.multiplier(.rain, .ecmwf, leadHours: 3), 1 + (3.6 / 15.6 / mean - 1) * shrink, accuracy: 1e-9)
        XCTAssertGreaterThan(weights.multiplier(.rain, .icon, leadHours: 3), 1)
        XCTAssertLessThan(weights.multiplier(.rain, .ecmwf, leadHours: 3), 1)
        XCTAssertEqual(weights.multiplier(.rain, .icon, leadHours: 12), 1, "other lead times have no history and stay put")
    }

    func testMoreMeasuredRainMovesTheWeightFurther() {
        let few = rainWeights(timidAndBold(days: 8)).weights.multiplier(.rain, .icon, leadHours: 3)
        let many = rainWeights(timidAndBold(days: 40)).weights.multiplier(.rain, .icon, leadHours: 3)
        XCTAssertGreaterThan(few, 1)
        XCTAssertGreaterThan(many, few, "the same skill, shown on five times the rain")
        XCTAssertLessThan(many, 12.0 / 36 / ((3.6 / 15.6 + 12.0 / 36) / 2), "and still short of the unshrunk ratio")
    }

    func testTheRainWeightWaitsForMeasuredRainOnSeveralDays() {
        // 6 days of two wet hours is 12 measured-wet hours on 6 days: just enough.
        XCTAssertFalse(rainWeights(timidAndBold(days: 6)).weights.isNeutral)
        // 5 days is 10 hours.
        XCTAssertTrue(rainWeights(timidAndBold(days: 5)).weights.isNeutral)
        XCTAssertFalse(rainWeights(timidAndBold(days: 5)) { $0.minMeasuredWetHours = 10 }.weights.isNeutral)
        // Rain on 3 days only, however many hours of it.
        let threeDays = amountRecords(days: 8, wet: { day, hour in day < 3 && hour < 8 }) { source, _, hour, wet in
            source == .icon && wet && hour < 2
        }
        let scored = rainWeights(threeDays)
        XCTAssertEqual(scored.scores.byBucket[.h0to6]?[.icon]?.measuredWetHours.count, 24)
        XCTAssertEqual(scored.scores.byBucket[.h0to6]?[.icon]?.measuredWetDays.count, 3)
        XCTAssertTrue(scored.weights.isNeutral, "one wet spell is not enough to rank the models on")
        XCTAssertFalse(rainWeights(threeDays) { $0.minMeasuredWetDays = 3 }.weights.isNeutral)
    }

    /// Stations abroad report no hourly amount, so their wet hours are wet by present weather alone. There is
    /// nothing measured to score an amount against, and the rain-amount weights stay where they were set by hand.
    func testWetLabelsWithoutAmountsLeaveTheRainWeightAlone() throws {
        let (scores, weights) = rainWeights(amountRecords(days: 30, measured: false) { source, _, _, wet in
            source == .icon ? wet : !wet
        })
        let icon = try XCTUnwrap(scores.byBucket[.h0to6]?[.icon])
        XCTAssertEqual(icon.amountHits + icon.amountMisses, 0, "no wet hour has an amount")
        XCTAssertEqual(icon.amountCorrectNegatives, 30 * 18, "dry hours are still dry")
        XCTAssertTrue(icon.measuredWetHours.isEmpty)
        XCTAssertTrue(weights.isNeutral)
        XCTAssertEqual(icon.wetHours, 60, "the wet-label scores still count the wet hours")
        XCTAssertEqual(icon.wetHoursCaught, 60)
        XCTAssertEqual(icon.hits, 60)
    }

    func testASourceWithNoSkillKeepsAFloorOfWeight() throws {
        // ICON is right every hour. ECMWF calls every dry hour wet and every wet hour dry.
        let (scores, weights) = rainWeights(amountRecords(days: 200) { source, _, _, wet in source == .icon ? wet : !wet })
        let wrong = try XCTUnwrap(scores.byBucket[.h0to6]?[.ecmwf])
        XCTAssertLessThan(wrong.amountETS!, 0)
        XCTAssertEqual(scores.byBucket[.h0to6]?[.icon]?.amountETS, 1)
        let config = AdaptiveWeighting.Config()
        XCTAssertEqual(AdaptiveWeighting.error(.rain, wrong)!.err, 1 / config.rainSkillFloor, accuracy: 1e-9,
                       "skill below the floor counts as the floor")
        XCTAssertEqual(weights.multiplier(.rain, .ecmwf, leadHours: 3), config.floor, accuracy: 1e-12, "and the weight stops at the floor")
        let mean = (1 + config.rainSkillFloor) / 2
        XCTAssertEqual(weights.multiplier(.rain, .icon, leadHours: 3), 1 + (1 / mean - 1) * 400 / 440, accuracy: 1e-9)
    }

    func testTheRainGateReadsEveryScoredHourAndTheShrinkageOnlyTheWetOnes() throws {
        let (scores, _) = rainWeights(timidAndBold(days: 8))
        let bold = try XCTUnwrap(scores.byBucket[.h0to6]?[.icon])
        let evidence = try XCTUnwrap(AdaptiveWeighting.error(.rain, bold))
        XCTAssertEqual(evidence.n, 160)
        XCTAssertEqual(evidence.evidence, 16)
        XCTAssertEqual(evidence.err, 3, accuracy: 1e-9, "one over a skill of a third")
        // Temperature is gated and shrunk on the same count, as before.
        var warm = SourceScore(source: .icon)
        warm.add(SourceValues(t: 12), ObservedHour(t: 10), weight: 1, day: 1, hour: 24)
        let temperature = try XCTUnwrap(AdaptiveWeighting.error(.temperature, warm))
        XCTAssertEqual(temperature.n, 1)
        XCTAssertEqual(temperature.evidence, 1)
        XCTAssertEqual(temperature.err, 2)
    }

    /// `ForecastReplay` builds its scores by hand and fills only the old sums. Until it is ported those are still
    /// read the old way, so its numbers don't change under it. Nothing the app scores takes this path.
    func testAScoreWithOnlyTheOldSumsIsReadTheOldWay() {
        var scores = AccuracyScorer.Scores()
        scores.days = 10
        var good = SourceScore(source: .ecmwf)
        good.amountRainN = 50; good.amountRainWrong = 5; good.rainDays = Set(0..<5)
        var poor = SourceScore(source: .icon)
        poor.amountRainN = 50; poor.amountRainWrong = 20; poor.rainDays = Set(0..<5)
        scores.byBucket[.h0to6] = [.ecmwf: good, .icon: poor]
        var config = AdaptiveWeighting.Config()
        config.kinds = [.rain]
        let weights = AdaptiveWeighting.weights(from: scores, config: config)
        let inverse = (52.0 / 6, 52.0 / 21)
        let mean = (inverse.0 + inverse.1) / 2
        XCTAssertEqual(weights.multiplier(.rain, .ecmwf, leadHours: 3), 1 + (inverse.0 / mean - 1) * 50 / 90, accuracy: 1e-9)
        XCTAssertEqual(weights.multiplier(.rain, .icon, leadHours: 3), 1 + (inverse.1 / mean - 1) * 50 / 90, accuracy: 1e-9)

        // Once a score has measured outcomes, the old sums on it are ignored.
        var both = good
        both.amountHits = 1; both.amountCorrectNegatives = 9
        XCTAssertNil(AdaptiveWeighting.error(.rain, both), "one measured-wet hour is under the gate, and the old sums don't stand in")
    }

    func testEveryScoreFromTheScorerUsesMeasuredRain() {
        let scores = rainWeights(timidAndBold(days: 8)).scores
        for score in Array(scores.overall.values) + scores.byBucket.values.flatMap({ Array($0.values) }) {
            XCTAssertEqual(score.amountRainN, 0)
            XCTAssertGreaterThan(score.amountN, 0)
        }
    }

    // MARK: R6 — a day's rain chance follows the chance weights

    func testTheDailyChanceIsAChanceNotAnAmount() {
        XCTAssertEqual(BlendWeights.kind(of: "precipitation_probability_max"), .pop)
        XCTAssertEqual(BlendWeights.kind(of: "precipitation_probability"), .pop)
        XCTAssertEqual(BlendWeights.kind(of: "precipitation"), .rain)
        XCTAssertEqual(BlendWeights.kind(of: "precipitation_sum"), .rain)
        let learned = BlendWeights(multipliers: [.pop: [.day2: [.ecmwf: 1.4]], .rain: [.day2: [.ecmwf: 0.6]]])
        XCTAssertEqual(learned.multiplier(variable: "precipitation_probability_max", .ecmwf, leadHours: 36), 1.4)
        XCTAssertEqual(learned.multiplier(variable: "precipitation_probability", .ecmwf, leadHours: 36), 1.4)
        XCTAssertEqual(learned.multiplier(variable: "precipitation_sum", .ecmwf, leadHours: 36), 0.6)
        XCTAssertEqual(learned.multiplier(variable: "precipitation", .ecmwf, leadHours: 36), 0.6)
        // Only what was learned moves. The hand-set weight of a source for the day chance is the same as before.
        for source in [ForecastBlender.Source.nws, .model(.ecmwf), .model(.hrrr), .model(.rrfs), .model(.icon)] {
            for lead in [2.0, 12, 36, 96] {
                XCTAssertEqual(ForecastBlender.weight(source, variable: "precipitation_probability_max", leadHours: lead),
                               ForecastBlender.weight(source, variable: "precipitation_probability", leadHours: lead))
            }
        }
    }

    // MARK: R8 — was the day wet

    /// Station readings every `minutes` minutes for `hours` hours from `start`.
    /// - Parameter wet: whether it is precipitating at a reading, given the hours since `start`.
    private func readings(from start: Date, hours: Double, every minutes: Double = 20,
                          feed: StationObservation.Feed = .nwsStation,
                          wet: (Double) -> Bool = { _ in false }) -> [StationObservation] {
        stride(from: 0.0, through: hours * 60, by: minutes).map { minute in
            StationObservation(time: start.addingTimeInterval(minute * 60), temperatureC: 10 + minute / 600, windKmh: 8,
                               precipLastHourMM: nil, precipitating: wet(minute / 60), feed: feed)
        }
    }

    func testADaysRainWindowIsSixToMidnight() throws {
        let hours = LocalDayAggregator.rainDayHours(day: day0, timeZone: utc)
        XCTAssertEqual(hours.count, 18)
        XCTAssertEqual(hours.first, day0.addingTimeInterval(7 * 3600), "the hour that ends at 7 began at 6")
        XCTAssertEqual(hours.last, day0.addingTimeInterval(24 * 3600))
        XCTAssertEqual(LocalDayAggregator.rainDayStartHour, 6)

        // Any time in the day names the day, and the window follows the city's clock.
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let there = LocalDayAggregator.rainDayHours(day: day0.addingTimeInterval(15 * 3600), timeZone: newYork)
        XCTAssertEqual(there.count, 18)
        XCTAssertEqual(there.first, day0.addingTimeInterval((5 + 7) * 3600))
        XCTAssertEqual(there.last, day0.addingTimeInterval((5 + 24) * 3600))

        // The clocks change at 2 AM, before the window opens, so it is 18 hours on those days too.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYork
        for (month, day) in [(3, 14), (11, 7)] {
            let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: 12)))
            let changed = LocalDayAggregator.rainDayHours(day: noon, timeZone: newYork)
            XCTAssertEqual(changed.count, 18)
            XCTAssertEqual(changed.first.map { calendar.component(.hour, from: $0) }, 7)
            XCTAssertEqual(changed.last, LocalDayAggregator.window(forDay: noon, timeZone: newYork).end)
        }
    }

    func testADayIsDryWhenEveryHourWasLookedAtAndNoneWasWet() throws {
        let dry = try XCTUnwrap(LocalDayAggregator.rainDay(readings(from: day0, hours: 25), day: day0, timeZone: utc))
        XCTAssertEqual(dry, LocalDayAggregator.RainDay(wet: false, labeledHours: 18, wetHours: 0, hours: 18))
    }

    func testOneWetHourMakesAWetDay() throws {
        // 1.2 mm in the report at 1:53 PM, and nothing in the present weather.
        let measured = readings(from: day0, hours: 25)
            + [StationObservation(time: day0.addingTimeInterval(14 * 3600 - 7 * 60), temperatureC: 10, windKmh: 8,
                                  precipLastHourMM: 1.2, precipitating: false)]
        XCTAssertEqual(LocalDayAggregator.rainDay(measured, day: day0, timeZone: utc),
                       LocalDayAggregator.RainDay(wet: true, labeledHours: 18, wetHours: 1, hours: 18))
        // Rain seen from 9:20 to 10 PM and never measured.
        let seen = readings(from: day0, hours: 25) { $0 > 21 && $0 <= 22 }
        XCTAssertEqual(LocalDayAggregator.rainDay(seen, day: day0, timeZone: utc),
                       LocalDayAggregator.RainDay(wet: true, labeledHours: 18, wetHours: 1, hours: 18))
        // A trace is not a wet hour.
        let trace = readings(from: day0, hours: 25)
            + [StationObservation(time: day0.addingTimeInterval(14 * 3600 - 7 * 60), temperatureC: 10, windKmh: 8,
                                  precipLastHourMM: 0.1, precipitating: false)]
        XCTAssertEqual(LocalDayAggregator.rainDay(trace, day: day0, timeZone: utc)?.wet, false)
    }

    /// Rain before 6 AM belongs to the night before, and rain after midnight to the next day.
    func testRainOutsideTheWindowIsNotTheDaysRain() throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let midnight = day0.addingTimeInterval(5 * 3600)
        func day(wet: (Double) -> Bool) -> LocalDayAggregator.RainDay? {
            // Readings from midnight to 1:40 the next morning, New York time.
            LocalDayAggregator.rainDay(readings(from: midnight, hours: 25 + 40.0 / 60, wet: wet), day: midnight, timeZone: newYork)
        }
        XCTAssertEqual(day { $0 > 2 && $0 <= 3 }?.wet, false, "rain at 3 AM")
        XCTAssertEqual(day { $0 > 5 && $0 <= 6 }?.wet, false, "rain in the hour that ends at 6 AM")
        XCTAssertEqual(day { $0 > 24.1 }?.wet, false, "rain from 12:20 the next morning")
        XCTAssertEqual(day { $0 > 6 && $0 < 6.5 }?.wet, true, "rain at 6:20 AM")
        XCTAssertEqual(day { $0 > 23.5 && $0 < 23.9 }?.wet, true, "rain at 11:40 PM")
        XCTAssertEqual(day { $0 > 23.5 && $0 < 23.9 }?.wetHours, 1)
        // The window is the city's own: 11:40 PM in New York is 4:40 the next morning in London, the night
        // after London's day.
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let late = readings(from: midnight, hours: 25 + 40.0 / 60) { $0 > 23.5 && $0 < 23.9 }
        XCTAssertEqual(LocalDayAggregator.rainDay(late, day: midnight, timeZone: london)?.wet, false)
    }

    /// A station that reports once an hour gets a label for an hour it measured rain in and none for a dry one.
    /// Calling its wet days wet and leaving its dry days out would make every forecast of rain look right.
    func testADayWithTooFewLabelledHoursIsNeitherWetNorDry() throws {
        let hourly: [StationObservation] = (0...26).map { (hour: Int) -> StationObservation in
            let offset: TimeInterval = Double(hour) * 3600.0 - 7.0 * 60.0
            let precip: Double? = hour == 14 ? 2.0 : nil
            return StationObservation(time: day0.addingTimeInterval(offset), temperatureC: 10, windKmh: 8,
                                      precipLastHourMM: precip, precipitating: hour == 14)
        }
        XCTAssertEqual(LocalDayAggregator.rainDay(hourly, day: day0, timeZone: utc),
                       LocalDayAggregator.RainDay(wet: nil, labeledHours: 1, wetHours: 1, hours: 18))

        // Two hours without a label are allowed, three are not, for a dry day and a wet one alike.
        func missing(_ hoursEnding: [Double], wet: (Double) -> Bool = { _ in false }) -> LocalDayAggregator.RainDay? {
            let kept = readings(from: day0, hours: 25, wet: wet).filter { reading in
                let hour = reading.time.timeIntervalSince(day0) / 3600
                return !hoursEnding.contains { hour > $0 - 1 && hour <= $0 }
            }
            return LocalDayAggregator.rainDay(kept, day: day0, timeZone: utc)
        }
        XCTAssertEqual(LocalDayAggregator.maxUnlabeledHoursPerRainDay, 2)
        XCTAssertEqual(missing([14, 15]), LocalDayAggregator.RainDay(wet: false, labeledHours: 16, wetHours: 0, hours: 18))
        XCTAssertEqual(missing([14, 15, 16]), LocalDayAggregator.RainDay(wet: nil, labeledHours: 15, wetHours: 0, hours: 18))
        XCTAssertEqual(missing([14, 15]) { $0 > 9 && $0 <= 10 },
                       LocalDayAggregator.RainDay(wet: true, labeledHours: 16, wetHours: 1, hours: 18))
        XCTAssertEqual(missing([14, 15, 16]) { $0 > 9 && $0 <= 10 },
                       LocalDayAggregator.RainDay(wet: nil, labeledHours: 15, wetHours: 1, hours: 18))
    }

    func testADayIsNotCalledUntilItsLastHourHasSettled() {
        let midnight = day0.addingTimeInterval(24 * 3600)
        let day = readings(from: day0, hours: 24)
        XCTAssertNil(LocalDayAggregator.rainDay(day, day: day0, timeZone: utc), "readings to midnight")
        XCTAssertNil(LocalDayAggregator.rainDay(day + [reading(midnight, 44)], day: day0, timeZone: utc))
        XCTAssertNotNil(LocalDayAggregator.rainDay(day + [reading(midnight, 45)], day: day0, timeZone: utc))
        XCTAssertNil(LocalDayAggregator.rainDay([], day: day0, timeZone: utc))
    }

    func testHalfHourlyReportsCoverADay() {
        let reports = readings(from: day0, hours: 25, every: 30, feed: .metarReport) { $0 > 16.9 && $0 < 17.1 }
        XCTAssertEqual(LocalDayAggregator.rainDay(reports, day: day0, timeZone: utc),
                       LocalDayAggregator.RainDay(wet: true, labeledHours: 18, wetHours: 1, hours: 18))
        // Two readings an hour from the NWS station feed are not enough for any hour.
        let sparse = readings(from: day0, hours: 25, every: 30) { $0 > 16.9 && $0 < 17.1 }
        XCTAssertEqual(LocalDayAggregator.rainDay(sparse, day: day0, timeZone: utc),
                       LocalDayAggregator.RainDay(wet: nil, labeledHours: 0, wetHours: 0, hours: 18))
    }

    // MARK: R8 — the day's chance is recorded with its high and low

    /// An Open-Meteo answer for a city on UTC: Best Match's hourly rain chance from `start`, one value an hour,
    /// and one daily row for `day`.
    private func openMeteo(day: Date, hourlyFrom start: Date, chances: [Double?], dailyMaximum: Double?) throws -> OpenMeteoResponse {
        func list(_ values: [Double?]) -> String {
            "[" + values.map { $0.map { String($0) } ?? "null" }.joined(separator: ",") + "]"
        }
        let times = chances.indices.map { Optional(start.timeIntervalSince1970 + Double($0) * 3600) }
        let json = """
        {"latitude":50,"longitude":10,"timezone":"UTC","utc_offset_seconds":0,
         "daily":{"time":\(list([day.timeIntervalSince1970])),
                  "temperature_2m_max_best_match":[9],"temperature_2m_min_best_match":[2],
                  "precipitation_probability_max_best_match":\(list([dailyMaximum]))},
         "hourly":{"time":\(list(times)),"precipitation_probability_best_match":\(list(chances))}}
        """
        return try OpenMeteoResponse.decode(Data(json.utf8))
    }

    /// Skyline's own hours from `start`, one an hour, with these rain chances.
    private func blendedHours(from start: Date, chances: [Double?]) -> [HourlyForecast] {
        chances.enumerated().map { index, chance in
            HourlyForecast(time: start.addingTimeInterval(Double(index) * 3600), temperature: 5,
                           precipitationProbability: chance, weatherCode: 3, isDay: true)
        }
    }

    func testADaysIssueCarriesItsRainChances() throws {
        let day = day0.addingTimeInterval(86_400)
        let issued = day0.addingTimeInterval(18 * 3600)
        // Best Match, hour by hour from midnight today to midnight at the end of tomorrow.
        var bestMatch = [Double?](repeating: 10, count: 49)
        bestMatch[24 + 4] = 90    // 4 AM tomorrow: the night before the window
        bestMatch[24 + 6] = 80    // the hour that ends at 6 AM
        bestMatch[24 + 7] = 35
        bestMatch[24 + 24] = 60   // the hour that ends at midnight
        // Skyline's hours from now.
        var blended = [Double?](repeating: 20, count: 31)
        blended[6 + 5] = 95       // 5 AM tomorrow
        blended[6 + 15] = 70      // 3 PM tomorrow
        let daily = [DailyForecast(date: day, weatherCode: 61, high: 8, low: 3, precipitationProbability: 55)]
        let issue = try XCTUnwrap(ForecastSampler.dailyIssues(
            location: key, issued: issued, daily: daily,
            openMeteo: try openMeteo(day: day, hourlyFrom: day0, chances: bestMatch, dailyMaximum: 90),
            timeZone: utc, blendedHourly: blendedHours(from: issued, chances: blended)).first)
        XCTAssertEqual(issue.localDay, day)
        XCTAssertEqual(issue.chances, ["skyline": 55, "best_match": 60],
                       "Skyline's day chance as blended, and Best Match's wettest hour from 6 AM to midnight")
        XCTAssertEqual(issue.rawHourlyPeakChance, 70, "the wettest of Skyline's own hours in the same window")
        XCTAssertEqual(issue.highs["skyline"], 8, "the high and low are recorded as before")
        XCTAssertEqual(issue.highs["best_match"], 9)
        XCTAssertEqual(issue.lows["best_match"], 2)
    }

    func testAChanceIsNotMadeFromPartOfADay() throws {
        let day = day0.addingTimeInterval(86_400)
        let daily = [DailyForecast(date: day, weatherCode: 61, high: 8, low: 3, precipitationProbability: 55)]
        // Hours that stop at noon: Best Match falls back on its daily maximum, and Skyline's hours give no peak.
        let short = try XCTUnwrap(ForecastSampler.dailyIssues(
            location: key, issued: day0.addingTimeInterval(18 * 3600), daily: daily,
            openMeteo: try openMeteo(day: day, hourlyFrom: day0, chances: [Double?](repeating: 30, count: 37), dailyMaximum: 90),
            timeZone: utc, blendedHourly: blendedHours(from: day0.addingTimeInterval(18 * 3600),
                                                       chances: [Double?](repeating: 45, count: 19))).first)
        XCTAssertEqual(short.chances, ["skyline": 55, "best_match": 90])
        XCTAssertNil(short.rawHourlyPeakChance)
        // Hours that begin at 9 AM, as they do for a day already under way: the morning is not in them.
        let late = try XCTUnwrap(ForecastSampler.dailyIssues(
            location: key, issued: day.addingTimeInterval(9 * 3600), daily: daily,
            openMeteo: try openMeteo(day: day, hourlyFrom: day0, chances: [Double?](repeating: 30, count: 49), dailyMaximum: 90),
            timeZone: utc, blendedHourly: blendedHours(from: day.addingTimeInterval(9 * 3600),
                                                       chances: [Double?](repeating: 45, count: 16))).first)
        XCTAssertNil(late.rawHourlyPeakChance)
        XCTAssertEqual(late.chances?["best_match"], 30)

        let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = utc; return c }()
        func series(_ hours: ClosedRange<Int>, _ chance: Double?) -> [(time: Date, chance: Double?)] {
            hours.map { (time: day.addingTimeInterval(Double($0) * 3600), chance: chance) }
        }
        XCTAssertEqual(ForecastSampler.peakChance(series(7...24, 40), day: day, calendar: calendar), 40, "exactly the window")
        XCTAssertNil(ForecastSampler.peakChance(series(8...24, 40), day: day, calendar: calendar), "starts an hour late")
        XCTAssertNil(ForecastSampler.peakChance(series(7...23, 40), day: day, calendar: calendar), "stops an hour early")
        XCTAssertNil(ForecastSampler.peakChance(series(0...30, nil), day: day, calendar: calendar), "hours with no chance in them")
        XCTAssertNil(ForecastSampler.peakChance([], day: day, calendar: calendar))
    }

    func testAChanceThatIsNotANumberIsLeftOut() throws {
        let day = day0.addingTimeInterval(86_400)
        let issued = day0.addingTimeInterval(18 * 3600)
        func issue(_ chance: Double?, bestMatch: Double?, blended: Double?) throws -> DailyForecastIssue {
            try XCTUnwrap(ForecastSampler.dailyIssues(
                location: key, issued: issued,
                daily: [DailyForecast(date: day, weatherCode: 3, high: 8, low: 3, precipitationProbability: chance)],
                openMeteo: try openMeteo(day: day, hourlyFrom: day0, chances: [Double?](repeating: bestMatch, count: 49),
                                         dailyMaximum: bestMatch),
                timeZone: utc, blendedHourly: blendedHours(from: issued, chances: [Double?](repeating: blended, count: 31))).first)
        }
        let none = try issue(nil, bestMatch: nil, blended: nil)
        XCTAssertNil(none.chances, "no chance from anyone: nothing is recorded")
        XCTAssertNil(none.rawHourlyPeakChance)
        XCTAssertFalse(try keys(of: none).contains("chances"), "and the row is written as it always was")
        XCTAssertFalse(try keys(of: none).contains("rawHourlyPeakChance"))

        let odd = try issue(.nan, bestMatch: 250, blended: -5)
        XCTAssertEqual(odd.chances, ["best_match": 100])
        XCTAssertEqual(odd.rawHourlyPeakChance, 0)
        XCTAssertEqual(try issue(140, bestMatch: nil, blended: nil).chances, ["skyline": 100])
        XCTAssertEqual(ForecastSampler.percent(37.5), 37.5)
        XCTAssertNil(ForecastSampler.percent(.infinity))
        XCTAssertNil(ForecastSampler.percent(nil))
    }

    // MARK: R8 — the day's chance is checked against the wet day

    private func chanceIssue(_ day: Date, hoursBefore: Double = 6, skyline: Double? = nil, peak: Double? = nil,
                             bestMatch: Double? = nil) -> DailyForecastIssue {
        var chances: [String: Double] = [:]
        chances["skyline"] = skyline
        chances["best_match"] = bestMatch
        return DailyForecastIssue(loc: key, issued: day.addingTimeInterval(-hoursBefore * 3600), localDay: day,
                                  timeZoneIdentifier: "UTC", highs: ["skyline": 9], lows: ["skyline": 2],
                                  chances: chances.isEmpty ? nil : chances, rawHourlyPeakChance: peak)
    }

    private func observedDay(_ day: Date, wet: Bool?) -> DailyObservedExtremes {
        DailyObservedExtremes(loc: key, localDay: day, timeZoneIdentifier: "UTC", highC: 10, lowC: 3, distinctHours: 24,
                              source: "nws_or_metar", wetDaytime: wet, rainLabeledHours: wet == nil ? 4 : 18)
    }

    func testTheDayAheadChanceIsScoredAgainstTheWetDay() throws {
        let days = (1...7).map { day0.addingTimeInterval(Double($0) * 86_400) }
        let issues = [
            chanceIssue(days[0], skyline: 80, peak: 90, bestMatch: 60),
            chanceIssue(days[1], skyline: 20, peak: 10, bestMatch: 40),
            chanceIssue(days[2], skyline: 40, peak: 30, bestMatch: 50),
            chanceIssue(days[3], skyline: 10, peak: 60, bestMatch: 0),
            // Not read: an earlier forecast for the first day, and one made after that day began.
            chanceIssue(days[0], hoursBefore: 30, skyline: 0, peak: 0, bestMatch: 0),
            chanceIssue(days[0], hoursBefore: -9, skyline: 100, peak: 100, bestMatch: 100),
            // A day whose rain could not be called, and a wet day whose issue is from before chances were kept.
            chanceIssue(days[4], skyline: 100, peak: 100, bestMatch: 100),
            chanceIssue(days[5]),
            // Only Best Match gave a chance.
            chanceIssue(days[6], bestMatch: 100),
        ]
        let observed = [
            observedDay(days[0], wet: true), observedDay(days[1], wet: false), observedDay(days[2], wet: true),
            observedDay(days[3], wet: false), observedDay(days[4], wet: nil), observedDay(days[5], wet: true),
            observedDay(days[6], wet: true),
        ]
        let score = try XCTUnwrap(BenchmarkScorer.dailyChance(issues: issues, obs: observed))
        XCTAssertEqual(score.rows.map(\.series), [.skyline, .skylineHourlyPeak, .skylineRaised, .bestMatch])

        let skyline = try XCTUnwrap(score.row(.skyline))
        XCTAssertEqual(skyline.n, 4)
        XCTAssertEqual(skyline.brier, (0.04 + 0.04 + 0.36 + 0.01) / 4, accuracy: 1e-12)
        XCTAssertEqual(skyline.meanChance, 37.5, accuracy: 1e-12)
        XCTAssertEqual(skyline.wetShare, 50, accuracy: 1e-12)
        XCTAssertEqual(skyline.skill ?? -9, 1 - 0.1125 / 0.25, accuracy: 1e-12)
        XCTAssertFalse(skyline.isVisible, "four days is too few to show")

        let peak = try XCTUnwrap(score.row(.skylineHourlyPeak))
        XCTAssertEqual(peak.brier, (0.01 + 0.01 + 0.49 + 0.36) / 4, accuracy: 1e-12)
        XCTAssertEqual(peak.meanChance, 47.5, accuracy: 1e-12)

        // What the day row shows: the blended chance, raised to the wettest hour when that is higher.
        let raised = try XCTUnwrap(score.row(.skylineRaised))
        XCTAssertEqual(raised.n, 4)
        XCTAssertEqual(raised.brier, (0.01 + 0.04 + 0.36 + 0.36) / 4, accuracy: 1e-12)
        XCTAssertEqual(raised.meanChance, (90 + 20 + 40 + 60) / 4.0, accuracy: 1e-12)

        let bestMatch = try XCTUnwrap(score.row(.bestMatch))
        XCTAssertEqual(bestMatch.n, 5, "each source is scored on the days it gave a chance for")
        XCTAssertEqual(bestMatch.brier, (0.16 + 0.16 + 0.25 + 0 + 0) / 5, accuracy: 1e-12)
        XCTAssertEqual(bestMatch.meanChance, 50, accuracy: 1e-12)
        XCTAssertEqual(bestMatch.wetShare, 60, accuracy: 1e-12)

        // The summary the Accuracy screen reads carries the same score.
        let summary = BenchmarkScorer.summary(hourly: [], dailyIssues: issues, dailyObs: observed, station: nil)
        XCTAssertEqual(summary.dailyChance, score)
        XCTAssertEqual(summary.rows.first(where: { $0.kind == .skyline })?.dailyN, 7,
                       "highs and lows are scored on every day, as before")
    }

    func testNothingIsScoredWithoutAChanceAndAWetOrDryDay() {
        let day = day0.addingTimeInterval(86_400)
        XCTAssertNil(BenchmarkScorer.dailyChance(issues: [], obs: [observedDay(day, wet: true)]))
        XCTAssertNil(BenchmarkScorer.dailyChance(issues: [chanceIssue(day, skyline: 50)], obs: []))
        XCTAssertNil(BenchmarkScorer.dailyChance(issues: [chanceIssue(day, skyline: 50)], obs: [observedDay(day, wet: nil)]))
        XCTAssertNil(BenchmarkScorer.dailyChance(issues: [chanceIssue(day)], obs: [observedDay(day, wet: true)]))
        XCTAssertNil(BenchmarkScorer.dailyChance(issues: [chanceIssue(day, hoursBefore: -1, skyline: 50)],
                                                 obs: [observedDay(day, wet: true)]), "a forecast made after the day began")
        let other = DailyObservedExtremes(loc: "y", localDay: day, timeZoneIdentifier: "UTC", highC: 10, lowC: 3,
                                          distinctHours: 24, source: "metar", wetDaytime: true, rainLabeledHours: 18)
        XCTAssertNil(BenchmarkScorer.dailyChance(issues: [chanceIssue(day, skyline: 50)], obs: [other]), "another city's day")
        let summary = BenchmarkScorer.summary(hourly: [], dailyIssues: [chanceIssue(day)], dailyObs: [observedDay(day, wet: true)],
                                              station: nil)
        XCTAssertNil(summary.dailyChance)
    }

    func testEachSeriesReadsItsOwnChance() {
        let day = day0.addingTimeInterval(86_400)
        let both = chanceIssue(day, skyline: 30, peak: 45, bestMatch: 20)
        XCTAssertEqual(BenchmarkScorer.dailyChance(.skyline, in: both), 30)
        XCTAssertEqual(BenchmarkScorer.dailyChance(.skylineHourlyPeak, in: both), 45)
        XCTAssertEqual(BenchmarkScorer.dailyChance(.skylineRaised, in: both), 45)
        XCTAssertEqual(BenchmarkScorer.dailyChance(.bestMatch, in: both), 20)
        XCTAssertEqual(BenchmarkScorer.dailyChance(.skylineRaised, in: chanceIssue(day, skyline: 60, peak: 45)), 60)
        XCTAssertEqual(BenchmarkScorer.dailyChance(.skylineRaised, in: chanceIssue(day, skyline: 60)), 60,
                       "no hours to raise it to")
        XCTAssertEqual(BenchmarkScorer.dailyChance(.skylineRaised, in: chanceIssue(day, peak: 45)), 45)
        XCTAssertNil(BenchmarkScorer.dailyChance(.skylineRaised, in: chanceIssue(day, bestMatch: 20)))
        XCTAssertNil(BenchmarkScorer.dailyChance(.skyline, in: chanceIssue(day, bestMatch: 20)))
        // A chance outside 0…100 is brought inside it, and one that is not a number is not a chance.
        var odd = chanceIssue(day, skyline: 250, peak: -5)
        XCTAssertEqual(BenchmarkScorer.dailyChance(.skyline, in: odd), 100)
        XCTAssertEqual(BenchmarkScorer.dailyChance(.skylineHourlyPeak, in: odd), 0)
        odd.chances = ["skyline": .nan]
        XCTAssertNil(BenchmarkScorer.dailyChance(.skyline, in: odd))
    }

    func testAChanceScoreSaysHowItCompares() {
        func row(_ brier: Double, wetShare: Double, n: Int = 30) -> DailyChanceScore.Row {
            DailyChanceScore.Row(series: .skyline, brier: brier, meanChance: 40, wetShare: wetShare, n: n)
        }
        XCTAssertEqual(row(0.25, wetShare: 50).skill ?? -9, 0, accuracy: 1e-12, "no better than always saying 50%")
        XCTAssertEqual(row(0, wetShare: 50).skill ?? -9, 1, accuracy: 1e-12)
        XCTAssertEqual(row(0.21, wetShare: 30).skill ?? -9, 0, accuracy: 1e-12, "no better than always saying 30%")
        XCTAssertLessThan(row(0.3, wetShare: 30).skill ?? 9, 0)
        XCTAssertNil(row(0.1, wetShare: 0).skill, "every day dry: nothing to compare with")
        XCTAssertNil(row(0.1, wetShare: 100).skill)
        XCTAssertTrue(row(0.1, wetShare: 30, n: 20).isVisible)
        XCTAssertFalse(row(0.1, wetShare: 30, n: 19).isVisible)
        let score = DailyChanceScore(rows: [row(0.1, wetShare: 30)])
        XCTAssertNotNil(score.row(.skyline))
        XCTAssertNil(score.row(.bestMatch))
    }

    // MARK: R8 — the store works a finished day's rain out and keeps it

    private func savedDays(in dir: URL) throws -> [DailyObservedExtremes] {
        let data = try Data(contentsOf: dir.appendingPathComponent("daily-obs.jsonl"))
        return try data.split(separator: UInt8(ascii: "\n")).map { try decoder().decode(DailyObservedExtremes.self, from: Data($0)) }
    }

    func testAFinishedDayGetsItsRainAndItsChanceAScore() async throws {
        let dir = tempDir("day")
        defer { try? FileManager.default.removeItem(at: dir) }
        let day = day0.addingTimeInterval(86_400)
        let next = day.addingTimeInterval(86_400)
        let clock = TestClock(day0.addingTimeInterval(18 * 3600))
        let store = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { clock.now })
        func issue(for day: Date, skyline: Double, peak: Double, bestMatch: Double) -> DailyForecastIssue {
            DailyForecastIssue(loc: key, issued: clock.now, localDay: day, timeZoneIdentifier: "UTC",
                               highs: ["skyline": 9], lows: ["skyline": 2],
                               chances: ["skyline": skyline, "best_match": bestMatch], rawHourlyPeakChance: peak)
        }
        // The evening before each day, its forecast.
        await store.recordDailyIssues([issue(for: day, skyline: 70, peak: 85, bestMatch: 40)])
        clock.now = day.addingTimeInterval(18 * 3600)
        await store.recordDailyIssues([issue(for: next, skyline: 20, peak: 15, bestMatch: 30)])

        // 35 minutes past midnight the day's temperatures are in. Its last hour's readings are not.
        let rainy = readings(from: day, hours: 25) { $0 > 15 && $0 <= 16 }
        clock.now = day.addingTimeInterval(24 * 3600 + 35 * 60)
        await store.recordNWSTemps(key: key, stationID: "KXXX", obs: rainy.filter { $0.time <= clock.now })
        await store.scoreCompletedDays(key: key, timeZoneIdentifier: "UTC")
        var count = await store.dailyObsCount(for: key)
        XCTAssertEqual(count, 1, "the day's high and low are scored as soon as it has ended")
        var summary = await store.summary(for: key)
        XCTAssertEqual(summary?.rows.first(where: { $0.kind == .skyline })?.dailyN, 1)
        XCTAssertNil(summary?.dailyChance, "its rain is not, until the last hour has settled")
        XCTAssertNil(try savedDays(in: dir).first?.rainLabeledHours)

        // By one o'clock they are.
        clock.now = day.addingTimeInterval(25 * 3600)
        await store.recordNWSTemps(key: key, stationID: "KXXX", obs: rainy)
        await store.scoreCompletedDays(key: key, timeZoneIdentifier: "UTC")
        count = await store.dailyObsCount(for: key)
        XCTAssertEqual(count, 1, "the same row, filled in")
        summary = await store.summary(for: key)
        var chance = try XCTUnwrap(summary?.dailyChance)
        XCTAssertEqual(chance.rows.map(\.n), [1, 1, 1, 1])
        XCTAssertEqual(chance.row(.skyline)?.brier ?? -1, 0.09, accuracy: 1e-12, "70% and it rained")
        XCTAssertEqual(chance.row(.skylineHourlyPeak)?.brier ?? -1, 0.0225, accuracy: 1e-12)
        XCTAssertEqual(chance.row(.skylineRaised)?.brier ?? -1, 0.0225, accuracy: 1e-12)
        XCTAssertEqual(chance.row(.bestMatch)?.brier ?? -1, 0.36, accuracy: 1e-12)
        XCTAssertEqual(chance.row(.skyline)?.wetShare, 100)

        // The file still has the row as it was first written. It is written again with the next flush, once.
        XCTAssertNil(try savedDays(in: dir).first?.wetDaytime)
        await store.releaseIdleHistory()
        let saved = try savedDays(in: dir)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.wetDaytime, true)
        XCTAssertEqual(saved.first?.rainLabeledHours, 18)
        let bytes = try Data(contentsOf: dir.appendingPathComponent("daily-obs.jsonl"))
        await store.scoreCompletedDays(key: key, timeZoneIdentifier: "UTC")
        await store.releaseIdleHistory()
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("daily-obs.jsonl")), bytes, "a day is worked out once")

        // The next day is dry, and all of its readings are in when it is first looked at.
        clock.now = next.addingTimeInterval(25 * 3600)
        await store.recordNWSTemps(key: key, stationID: "KXXX", obs: readings(from: next, hours: 25))
        await store.scoreCompletedDays(key: key, timeZoneIdentifier: "UTC")
        XCTAssertEqual(try savedDays(in: dir).map(\.wetDaytime), [true, false], "so its row is complete when it is written")
        summary = await store.summary(for: key)
        chance = try XCTUnwrap(summary?.dailyChance)
        let skyline = try XCTUnwrap(chance.row(.skyline))
        XCTAssertEqual(skyline.n, 2)
        XCTAssertEqual(skyline.brier, (0.09 + 0.04) / 2, accuracy: 1e-12)
        XCTAssertEqual(skyline.meanChance, 45, accuracy: 1e-12)
        XCTAssertEqual(skyline.wetShare, 50, accuracy: 1e-12)
        XCTAssertEqual(skyline.skill ?? -9, 1 - 0.065 / 0.25, accuracy: 1e-12)
        XCTAssertEqual(chance.row(.skylineHourlyPeak)?.brier ?? -1, 0.0225, accuracy: 1e-12)
        XCTAssertEqual(chance.row(.skylineRaised)?.brier ?? -1, (0.0225 + 0.04) / 2, accuracy: 1e-12)
        XCTAssertEqual(chance.row(.bestMatch)?.brier ?? -1, (0.36 + 0.09) / 2, accuracy: 1e-12)

        // A new launch reads the same score back.
        await store.releaseIdleHistory()
        let relaunched = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { clock.now })
        let reread = await relaunched.summary(for: key)
        XCTAssertEqual(reread, summary)
        count = await relaunched.dailyObsCount(for: key)
        XCTAssertEqual(count, 2)
    }

    /// Abroad a day's rain comes from METAR reports. Two an hour are enough, and a station that could not tell
    /// the weather leaves the day uncalled instead of dry.
    func testADayAbroadIsCalledFromHalfHourlyReports() async throws {
        func scoredDay(_ name: String, weather: (Double) -> String) async throws -> DailyObservedExtremes? {
            let dir = tempDir(name)
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = TestClock(day0.addingTimeInterval(25 * 3600))
            let store = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { clock.now })
            let rows = stride(from: 0.0, through: 25 * 60, by: 30).map { minute -> MetarObservationRecord in
                let raw = "METAR YXXX 150000Z 16012KT 9999 \(weather(minute / 60))SCT035 18/11 Q1021"
                let parsed = METARParser.parse(raw)
                return MetarObservationRecord(loc: key, stationID: "YXXX", time: day0.addingTimeInterval(minute * 60),
                                              temperatureC: parsed.temperatureC, windKmh: parsed.windKmh, wet: parsed.wet, raw: raw)
            }
            await store.seedMetars(rows)
            await store.scoreCompletedDays(key: key, timeZoneIdentifier: "UTC")
            return try savedDays(in: dir).first
        }
        let wet = try await scoredDay("abroad-wet") { $0 == 17 ? "-RA " : "" }
        XCTAssertEqual(wet?.wetDaytime, true, "light rain in the 5 PM report")
        XCTAssertEqual(wet?.rainLabeledHours, 18)
        XCTAssertEqual(wet?.source, "metar")
        let dry = try await scoredDay("abroad-dry") { _ in "" }
        XCTAssertEqual(dry?.wetDaytime, false)
        XCTAssertEqual(dry?.rainLabeledHours, 18)
        let blind = try await scoredDay("abroad-blind") { _ in "// " }
        XCTAssertEqual(blind?.distinctHours, 24, "the day's high and low are scored all the same")
        XCTAssertNil(blind?.wetDaytime)
        XCTAssertEqual(blind?.rainLabeledHours, 0)
    }

    /// The whole path for a US city: the evening forecast is recorded with its chance, the next day's station
    /// readings say whether it rained, and the summary the Accuracy screen reads has the score.
    func testTheVerifierRecordsADaysChanceAndScoresIt() async throws {
        let dir = tempDir("verifier-day")
        defer { try? FileManager.default.removeItem(at: dir) }
        let day = day0.addingTimeInterval(86_400)
        let clock = TestClock(day0.addingTimeInterval(18 * 3600))
        let v = ForecastVerifier(directory: dir, client: MockHTTPClient(), now: { clock.now })
        let place = Coordinate(latitude: 40, longitude: -100)
        var bestMatch = [Double?](repeating: 10, count: 49)
        bestMatch[24 + 15] = 30
        var blended = [Double?](repeating: 20, count: 31)
        blended[6 + 15] = 70
        let om = try openMeteo(day: day, hourlyFrom: day0, chances: bestMatch, dailyMaximum: 30)
        await v.runMeasurement(key: key, coordinate: place, timeZoneIdentifier: "UTC",
                               daily: [DailyForecast(date: day, weatherCode: 61, high: 8, low: 3, precipitationProbability: 55)],
                               openMeteo: om, blended: blendedHours(from: clock.now, chances: blended), isUS: true)
        var summary = await v.benchmarkSummary(key)
        XCTAssertNil(summary?.dailyChance, "nothing to check the forecast against yet")

        // It rains the next afternoon. By one o'clock the morning after, the day's readings are all in.
        clock.now = day.addingTimeInterval(25 * 3600)
        let rainy = readings(from: day, hours: 25) { $0 > 15 && $0 <= 16 }
        await v.runMeasurement(key: key, coordinate: place, timeZoneIdentifier: "UTC", daily: [], openMeteo: om,
                               blended: [], isUS: true, nwsObservations: rainy)
        summary = await v.benchmarkSummary(key)
        let chance = try XCTUnwrap(summary?.dailyChance)
        XCTAssertEqual(chance.rows.map(\.n), [1, 1, 1, 1])
        XCTAssertEqual(chance.row(.skyline)?.brier ?? -1, 0.2025, accuracy: 1e-12, "55% and it rained")
        XCTAssertEqual(chance.row(.skylineHourlyPeak)?.brier ?? -1, 0.09, accuracy: 1e-12, "the wettest hour said 70%")
        XCTAssertEqual(chance.row(.skylineRaised)?.brier ?? -1, 0.09, accuracy: 1e-12)
        XCTAssertEqual(chance.row(.bestMatch)?.brier ?? -1, 0.49, accuracy: 1e-12, "Best Match's wettest hour said 30%")
        XCTAssertEqual(summary?.rows.first(where: { $0.kind == .skyline })?.dailyN, 1, "next to the day's high and low")
    }

    func testStationReadingsKeepTheirAmount() async throws {
        let dir = tempDir("amount")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(t0.addingTimeInterval(3600))
        let store = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { clock.now })
        await store.recordNWSTemps(key: key, stationID: "KXXX", obs: [
            reading(t0, -7, wet: true, amount: 2.4), reading(t0, 0), reading(t0, 5, amount: 0),
        ])
        let stored = await store.metarObservations(for: key)
        XCTAssertEqual(stored.map(\.precipLastHourMM), [2.4, nil, 0])
        XCTAssertEqual(stored.map(\.precipitating), [true, false, false])
        XCTAssertEqual(stored.map(\.feed), [.nwsStation, .nwsStation, .nwsStation])
        XCTAssertEqual(ObservationAggregator.observe(stored, validTime: t0)?.p, 2.4, "the hour is labelled as a forecast hour is")

        let data = try Data(contentsOf: dir.appendingPathComponent("metars.jsonl"))
        let rows = try data.split(separator: UInt8(ascii: "\n")).map { try decoder().decode(MetarObservationRecord.self, from: Data($0)) }
        XCTAssertEqual(rows.map(\.precipMM), [2.4, nil, 0])
        XCTAssertEqual(rows.map(\.isMETARReport), [false, false, false])
    }

    // MARK: Files from before this change, and builds from before it

    /// Lines as the app wrote them before any of these fields existed.
    private let oldIssueLine = #"{"loc":"x","issued":1800036000,"localDay":1800057600,"timeZoneIdentifier":"UTC","highs":{"skyline":9,"best_match":8.5},"lows":{"skyline":2},"rawHourlyMaxC":9.5,"rawHourlyMinC":1.5,"highLowRule":2}"#
    private let oldDayLine = #"{"loc":"x","localDay":1800057600,"timeZoneIdentifier":"UTC","highC":9,"lowC":2,"distinctHours":24,"stationID":"KXXX","source":"nws_or_metar"}"#
    private let oldReadingLine = #"{"loc":"x","stationID":"KXXX","time":1800000000,"temperatureC":4,"windKmh":12,"wet":false}"#
    private let oldReportLine = #"{"loc":"x","stationID":"ENXX","time":1800000000,"temperatureC":-4,"windKmh":12,"wet":true,"raw":"METAR ENXX 150800Z 02012KT 4000 -SN BKN012 M04/M06 Q1002"}"#
    private let oldSummaryText = #"{"rows":[{"kind":"skyline","tempMAE":1.2,"n":30,"dailyN":4}],"stationID":"KXXX","metNorwayAttribution":"Data: MET Norway, CC BY 4.0","pairedHourly":{"kinds":["skyline",1.2],"n":30,"windowDays":3}}"#
    private let oldPairLine = #"{"r":{"loc":"x","issued":1799989200,"valid":1800000000,"f":{"blend":{"t":9,"pop":60,"p":0.4}}},"o":{"t":8.5,"w":12,"wet":true,"p":1.5}}"#

    func testRowsSavedBeforeThisChangeStillRead() throws {
        let issue = try decoder().decode(DailyForecastIssue.self, from: Data(oldIssueLine.utf8))
        XCTAssertEqual(issue.highs, ["skyline": 9, "best_match": 8.5])
        XCTAssertEqual(issue.highLowRule, 2)
        XCTAssertNil(issue.chances)
        XCTAssertNil(issue.rawHourlyPeakChance)

        let day = try decoder().decode(DailyObservedExtremes.self, from: Data(oldDayLine.utf8))
        XCTAssertEqual(day.highC, 9)
        XCTAssertNil(day.wetDaytime)
        XCTAssertNil(day.rainLabeledHours)

        let reading = try decoder().decode(MetarObservationRecord.self, from: Data(oldReadingLine.utf8))
        XCTAssertEqual(reading.wet, false)
        XCTAssertNil(reading.precipMM)
        XCTAssertFalse(reading.isMETARReport)
        XCTAssertTrue(try decoder().decode(MetarObservationRecord.self, from: Data(oldReportLine.utf8)).isMETARReport)

        let summary = try decoder().decode(BenchmarkSummary.self, from: Data(oldSummaryText.utf8))
        XCTAssertEqual(summary.rows.first?.tempMAE, 1.2)
        XCTAssertEqual(summary.pairedHourly?.n, 30)
        XCTAssertNil(summary.dailyChance)

        // A saved pair is read as it was, and whether its rain was measurable comes from the amount in it.
        let pair = try decoder().decode(VerifiedRecord.self, from: Data(oldPairLine.utf8))
        XCTAssertEqual(pair.o, ObservedHour(t: 8.5, w: 12, wet: true, p: 1.5))
        XCTAssertEqual(pair.o.measurable, true)
    }

    func testRowsWithNothingNewInThemAreWrittenAsBefore() throws {
        // Decoded from an old line and written back, each row has exactly the keys it had.
        func keysOfLine(_ line: String) throws -> Set<String> {
            Set(try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]).keys)
        }
        XCTAssertEqual(try keys(of: try decoder().decode(DailyForecastIssue.self, from: Data(oldIssueLine.utf8))),
                       try keysOfLine(oldIssueLine))
        XCTAssertEqual(try keys(of: try decoder().decode(DailyObservedExtremes.self, from: Data(oldDayLine.utf8))),
                       try keysOfLine(oldDayLine))
        XCTAssertEqual(try keys(of: try decoder().decode(MetarObservationRecord.self, from: Data(oldReadingLine.utf8))),
                       try keysOfLine(oldReadingLine))
        XCTAssertEqual(try keys(of: try decoder().decode(MetarObservationRecord.self, from: Data(oldReportLine.utf8))),
                       try keysOfLine(oldReportLine))
        XCTAssertEqual(try keys(of: try decoder().decode(BenchmarkSummary.self, from: Data(oldSummaryText.utf8))),
                       try keysOfLine(oldSummaryText))
        XCTAssertEqual(try keys(of: try decoder().decode(VerifiedRecord.self, from: Data(oldPairLine.utf8)).o), ["t", "w", "wet", "p"])
    }

    /// The rows as a build from before this change declares them. It has to go on reading files this build
    /// has added to: a row with fields it doesn't know must not be a row it can't read.
    private struct EarlierIssue: Decodable {
        var loc: String, issued: Date, localDay: Date, timeZoneIdentifier: String
        var highs: [String: Double], lows: [String: Double]
        var rawHourlyMaxC: Double?, rawHourlyMinC: Double?, highLowRule: Int?
    }
    private struct EarlierDay: Decodable {
        var loc: String, localDay: Date, timeZoneIdentifier: String
        var highC: Double, lowC: Double, distinctHours: Int, stationID: String?, source: String
    }
    private struct EarlierReading: Decodable {
        var loc: String, stationID: String, time: Date
        var temperatureC: Double?, windKmh: Double?, wet: Bool?, raw: String?
    }
    private struct EarlierSummary: Decodable {
        var rows: [BenchmarkSummary.Row]
        var stationID: String?, stationName: String?, stationDistanceKm: Double?
        var metNorwayAttribution: String
        var pairedHourly: PairedHourly?
    }

    func testAnEarlierBuildReadsRowsThisOneWrites() throws {
        let day = day0.addingTimeInterval(86_400)
        let issue = chanceIssue(day, skyline: 55, peak: 70, bestMatch: 60)
        XCTAssertTrue(try keys(of: issue).isSuperset(of: ["chances", "rawHourlyPeakChance"]))
        let earlierIssue = try decoder().decode(EarlierIssue.self, from: encoder().encode(issue))
        XCTAssertEqual(earlierIssue.localDay, day)
        XCTAssertEqual(earlierIssue.highs, ["skyline": 9])

        let observed = observedDay(day, wet: true)
        XCTAssertTrue(try keys(of: observed).isSuperset(of: ["wetDaytime", "rainLabeledHours"]))
        let earlierDay = try decoder().decode(EarlierDay.self, from: encoder().encode(observed))
        XCTAssertEqual(earlierDay.highC, 10)
        XCTAssertEqual(earlierDay.distinctHours, 24)

        let reading = MetarObservationRecord(loc: key, stationID: "KXXX", time: t0, temperatureC: 4, windKmh: 12, wet: true,
                                             precipMM: 1.5)
        XCTAssertTrue(try keys(of: reading).contains("precipMM"))
        let earlierReading = try decoder().decode(EarlierReading.self, from: encoder().encode(reading))
        XCTAssertEqual(earlierReading.temperatureC, 4)
        XCTAssertEqual(earlierReading.wet, true)

        let score = DailyChanceScore(rows: [DailyChanceScore.Row(series: .skylineRaised, brier: 0.1, meanChance: 40,
                                                                 wetShare: 30, n: 25)])
        let summary = BenchmarkSummary(rows: [BenchmarkSummary.Row(kind: .skyline, tempMAE: 1.2, n: 30)], dailyChance: score)
        XCTAssertTrue(try keys(of: summary).contains("dailyChance"))
        let earlierSummary = try decoder().decode(EarlierSummary.self, from: encoder().encode(summary))
        XCTAssertEqual(earlierSummary.rows.first?.n, 30)
        // And this build reads its own rows back whole.
        XCTAssertEqual(try decoder().decode(BenchmarkSummary.self, from: encoder().encode(summary)), summary)
        XCTAssertEqual(try decoder().decode(DailyForecastIssue.self, from: encoder().encode(issue)), issue)
        XCTAssertEqual(try decoder().decode(DailyObservedExtremes.self, from: encoder().encode(observed)), observed)
        XCTAssertEqual(try decoder().decode(MetarObservationRecord.self, from: encoder().encode(reading)), reading)
    }

    func testAStoreOpensFilesFromBeforeThisChangeAndAddsToThem() async throws {
        let dir = tempDir("old-files")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 1800057600 is the day after `day0`; the issue was made at 6 PM on `day0`.
        let day = day0.addingTimeInterval(86_400)
        try Data((oldIssueLine + "\n").utf8).write(to: dir.appendingPathComponent("daily-issues.jsonl"))
        try Data((oldDayLine + "\n").utf8).write(to: dir.appendingPathComponent("daily-obs.jsonl"))
        try Data((oldReadingLine + "\n").utf8).write(to: dir.appendingPathComponent("metars.jsonl"))
        let clock = TestClock(day.addingTimeInterval(25 * 3600))
        let store = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { clock.now })
        var issues = await store.dailyIssues(for: key)
        XCTAssertEqual(issues.count, 1)
        XCTAssertNil(issues.first?.chances)
        var days = await store.dailyObsCount(for: key)
        XCTAssertEqual(days, 1)
        var readings = await store.metarCount(for: key)
        XCTAssertEqual(readings, 1)

        // The old day has no readings to work its rain out from, so it is scored for its high and low only.
        await store.scoreCompletedDays(key: key, timeZoneIdentifier: "UTC")
        await store.forceRecomputeSummaries()
        let summary = await store.summary(for: key)
        XCTAssertEqual(summary?.rows.first(where: { $0.kind == .skyline })?.dailyN, 1)
        XCTAssertNil(summary?.dailyChance)

        // New rows go into the same files, and the old rows stay as they were.
        await store.recordDailyIssues([chanceIssue(day.addingTimeInterval(2 * 86_400), hoursBefore: 23, skyline: 55, peak: 70)])
        await store.recordNWSTemps(key: key, stationID: "KXXX", obs: [reading(day.addingTimeInterval(24 * 3600), 40, amount: 0.5)])
        await store.releaseIdleHistory()
        func rows<Row: Decodable>(_ type: Row.Type, in name: String) throws -> [Row] {
            try Data(contentsOf: dir.appendingPathComponent(name)).split(separator: UInt8(ascii: "\n"))
                .map { try decoder().decode(Row.self, from: Data($0)) }
        }
        let savedIssues = try rows(DailyForecastIssue.self, in: "daily-issues.jsonl")
        XCTAssertEqual(savedIssues.count, 2)
        XCTAssertEqual(savedIssues.first, try decoder().decode(DailyForecastIssue.self, from: Data(oldIssueLine.utf8)))
        XCTAssertEqual(try rows(DailyObservedExtremes.self, in: "daily-obs.jsonl"),
                       [try decoder().decode(DailyObservedExtremes.self, from: Data(oldDayLine.utf8))])
        let savedReadings = try rows(MetarObservationRecord.self, in: "metars.jsonl")
        XCTAssertEqual(savedReadings.count, 2)
        XCTAssertEqual(savedReadings.first, try decoder().decode(MetarObservationRecord.self, from: Data(oldReadingLine.utf8)))
        XCTAssertEqual(savedReadings.last?.precipMM, 0.5)

        issues = await store.dailyIssues(for: key)
        XCTAssertEqual(issues.map { $0.chances?["skyline"] }, [nil, 55])
        days = await store.dailyObsCount(for: key)
        XCTAssertEqual(days, 1)
        readings = await store.metarCount(for: key)
        XCTAssertEqual(readings, 2)
    }
}
