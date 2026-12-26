import Foundation
import XCTest
@testable import SkylineCore

/// What counts as truth: readings quality control threw out are not used, a station has to be an official
/// one and near enough, a place with none has no truth, and two Macs' copies of one forecast count once.
/// The replies and readings here are made up. The stations are big airports and ids no airport has.
final class TruthQualityTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let newYork = ForecastReplay.newYorkKey
    private let midtown = Coordinate(latitude: 40.75, longitude: -73.99)
    private let stationsURL = URL(string: "https://api.weather.gov/gridpoints/OKX/33,42/stations")!

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: BiasCorrection.Switch.defaultsKey)
        UserDefaults.standard.removeObject(forKey: AccuracyMeasurement.defaultsKey)
        super.tearDown()
    }

    private func day(_ offset: Int) -> Date {
        let midnight = (t0.timeIntervalSince1970 / 86400).rounded(.down) * 86400
        return Date(timeIntervalSince1970: midnight + Double(offset) * 86400)
    }

    private func scratch(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("skyline-truth-quality-\(name)-\(UUID().uuidString)")
    }

    private struct Listed {
        var id: String
        var name: String
        var provider: String
        var longitude: Double
        var latitude: Double
    }

    private let laGuardia = Listed(id: "KLGA", name: "New York, La Guardia Airport", provider: "ASOS", longitude: -73.88, latitude: 40.78)
    private let kennedy = Listed(id: "KJFK", name: "New York, Kennedy International Airport", provider: "ASOS", longitude: -73.76, latitude: 40.64)
    private let centralPark = Listed(id: "KNYC", name: "New York City, Central Park", provider: "ASOS", longitude: -73.97, latitude: 40.78)
    private let philadelphia = Listed(id: "KPHL", name: "Philadelphia International Airport", provider: "ASOS", longitude: -75.24, latitude: 39.87)
    private let gauge = Listed(id: "SFOC1", name: "A RIVER GAUGE", provider: "HADS", longitude: -73.99, latitude: 40.75)
    private let mast = Listed(id: "FHMC1", name: "A FIRE WEATHER MAST", provider: "RAWS", longitude: -73.98, latitude: 40.76)
    private let smallField = Listed(id: "K12N", name: "Made-Up Municipal Airport", provider: "NonFedAWOS", longitude: -74.02, latitude: 40.74)

    /// A gridpoint `/stations` reply in the shape api.weather.gov sends.
    private func list(_ stations: [Listed]) -> Data {
        let features: [String] = stations.map { station in
            #"{"type":"Feature","geometry":{"type":"Point","coordinates":[\#(station.longitude),\#(station.latitude)]},"#
                + #""properties":{"stationIdentifier":"\#(station.id)","name":"\#(station.name)","provider":"\#(station.provider)","#
                + #""elevation":{"unitCode":"wmoUnit:m","value":6}}}"#
        }
        return Data(#"{"type":"FeatureCollection","features":[\#(features.joined(separator: ","))]}"#.utf8)
    }

    private func picked(_ stations: [Listed], near point: Coordinate?, preferring: String? = nil) throws -> String? {
        try NWSObservationParser.verificationStation(list(stations), near: point, preferring: preferring)?.id
    }

    // MARK: T6a: quality control

    func testWhichQualityFlagsAreTruth() {
        // MADIS: V verified, C coarse pass, S screened, Z not checked, G subjective good, T virtual temperature.
        for flag in ["V", "C", "S", "Z", "G", "T", "v", " z "] {
            XCTAssertTrue(NWSObservationParser.passesQualityControl(flag), flag)
        }
        // X failed, Q questioned, B subjective bad.
        for flag in ["X", "Q", "B", "x", " q", "b\n"] {
            XCTAssertFalse(NWSObservationParser.passesQualityControl(flag), flag)
        }
        XCTAssertTrue(NWSObservationParser.passesQualityControl(nil), "older replies carry no flag")
        XCTAssertTrue(NWSObservationParser.passesQualityControl(""))
        XCTAssertTrue(NWSObservationParser.passesQualityControl("N"), "a letter never seen must not end all checking")
    }

    private func observation(_ minute: Int, temperature: String, wind: String? = nil, rain: String? = nil,
                             station: String = #""stationId":"KLGA""#) -> String {
        let stamp = String(format: "2027-01-15T12:%02d:00+00:00", minute)
        var fields = [#""timestamp":"\#(stamp)""#, station, #""temperature":\#(temperature)"#]
        if let wind { fields.append(#""windSpeed":\#(wind)"#) }
        if let rain { fields.append(#""precipitationLastHour":\#(rain)"#) }
        return #"{"properties":{\#(fields.joined(separator: ","))}}"#
    }

    private func value(_ number: Double, _ flag: String?, unit: String = "wmoUnit:degC") -> String {
        let quality = flag.map { #","qualityControl":"\#($0)""# } ?? ""
        return #"{"unitCode":"\#(unit)","value":\#(number)\#(quality)}"#
    }

    func testAReadingQualityControlThrewOutIsReadAsMissing() throws {
        let features: [String] = [
            observation(0, temperature: value(4.4, "V"), wind: value(10, "V", unit: "wmoUnit:km_h-1")),
            observation(5, temperature: value(21.0, "X"), wind: value(12, "V", unit: "wmoUnit:km_h-1")),
            observation(10, temperature: value(4.5, "Q"), wind: value(90, "B", unit: "wmoUnit:km_h-1"),
                        rain: value(40, "X", unit: "wmoUnit:mm")),
            observation(15, temperature: value(4.6, "C"), rain: value(0.5, "S", unit: "wmoUnit:mm")),
            observation(20, temperature: value(4.7, "Z"), wind: value(5, "G", unit: "wmoUnit:m_s-1")),
            observation(25, temperature: value(4.8, nil)),
            observation(30, temperature: value(4.9, "T")),
        ]
        let readings = try NWSObservationParser.decode(Data(#"{"features":[\#(features.joined(separator: ","))]}"#.utf8))
        XCTAssertEqual(readings.count, 7, "the reading stays; only the value that failed goes")
        XCTAssertEqual(readings.map(\.temperatureC), [4.4, nil, nil, 4.6, 4.7, 4.8, 4.9])
        XCTAssertEqual(readings.map(\.windKmh), [10, 12, nil, nil, 18, nil, nil])
        XCTAssertEqual(readings.map(\.precipLastHourMM), [nil, nil, nil, 0.5, nil, nil, nil])
    }

    func testARejectedTemperatureIsNeverAnHoursTruth() throws {
        // On the hour the sensor read 21°, flagged as failed. Five minutes earlier it read 4.4°, verified.
        let features: [String] = [
            observation(55, temperature: value(4.4, "V")).replacingOccurrences(of: "T12:", with: "T11:"),
            observation(0, temperature: value(21.0, "X")),
        ]
        let readings = try NWSObservationParser.decode(Data(#"{"features":[\#(features.joined(separator: ","))]}"#.utf8))
        let noon = try XCTUnwrap(NWSDate.parse("2027-01-15T12:00:00+00:00"))
        let hour = try XCTUnwrap(ObservationAggregator.observe(readings, validTime: noon))
        XCTAssertEqual(hour.t, 4.4)
        XCTAssertEqual(hour.stationID, "KLGA")

        let onlyBad = try NWSObservationParser.decode(Data(#"{"features":[\#(features[1])]}"#.utf8))
        XCTAssertNil(ObservationAggregator.observe(onlyBad, validTime: noon), "nothing usable, so the hour is not checked")
    }

    func testAFlagOrValueOfAnotherTypeDoesNotLoseTheList() throws {
        let features: [String] = [
            observation(0, temperature: #"{"unitCode":"wmoUnit:degC","value":4.4,"qualityControl":7}"#),
            observation(5, temperature: #"{"unitCode":"wmoUnit:degC","value":null,"qualityControl":"V"}"#),
            observation(10, temperature: #"{"unitCode":"wmoUnit:degC","value":"warm","qualityControl":"V"}"#),
            observation(15, temperature: value(4.6, "V"), station: #""station":"https://api.weather.gov/stations/KJFK""#),
        ]
        let readings = try NWSObservationParser.decode(Data(#"{"features":[\#(features.joined(separator: ","))]}"#.utf8))
        XCTAssertEqual(readings.map(\.temperatureC), [4.4, nil, nil, 4.6])
        XCTAssertEqual(readings.map(\.stationID), ["KLGA", "KLGA", "KLGA", "KJFK"], "an older reply names its station by address")
    }

    // MARK: T6b: how far a station may be

    func testAnAirportTooFarAwayIsNotTheStation() throws {
        XCTAssertEqual(NWSObservationParser.maxVerificationStationKm, 50)
        XCTAssertEqual(NWSObservationParser.maxVerificationStationKm, METARClient.maxStationDistanceKm, "the cap a station abroad is held to")
        // Philadelphia's airport is some 130 km from midtown Manhattan.
        XCTAssertNil(try picked([philadelphia], near: midtown), "the nearest airport used to be taken however far it was")
        XCTAssertEqual(try picked([philadelphia, kennedy], near: midtown), "KJFK")
        XCTAssertEqual(try picked([kennedy, laGuardia], near: midtown), "KLGA", "the nearest inside the cap")

        // Just inside and just outside, due north of the point (111.2 km to a degree).
        var edge = laGuardia
        edge.longitude = midtown.longitude
        edge.latitude = midtown.latitude + 49.5 / 111.2
        XCTAssertEqual(try picked([edge], near: midtown), "KLGA")
        edge.latitude = midtown.latitude + 50.5 / 111.2
        XCTAssertNil(try picked([edge], near: midtown))
    }

    func testWithoutAPointTheListsOwnOrderDecides() throws {
        XCTAssertEqual(try picked([gauge, philadelphia, kennedy], near: nil), "KPHL", "the first official station on the list")
    }

    func testTheStationTheCitysPairsAlreadyUseIsKept() throws {
        let both = [laGuardia, kennedy]
        XCTAssertEqual(try picked(both, near: midtown), "KLGA")
        XCTAssertEqual(try picked(both, near: midtown, preferring: "kjfk "), "KJFK", "a Mac choosing again joins the others")
        XCTAssertEqual(try picked([laGuardia, philadelphia], near: midtown, preferring: "KPHL"), "KLGA", "not when it is too far")
        XCTAssertEqual(try picked([laGuardia, centralPark], near: midtown, preferring: "KNYC"), "KLGA", "nor when it is not an airport")
        XCTAssertEqual(try picked(both, near: midtown, preferring: "KXXX"), "KLGA", "nor when it is not on the list")
    }

    // MARK: T6c: no official station, no truth

    func testAListWithNoOfficialStationGivesNone() throws {
        XCTAssertNil(try picked([gauge, mast], near: midtown), "the first entry of any network used to stand in")
        XCTAssertNil(try picked([gauge, centralPark], near: midtown), "an ASOS that is not at an airport")
        XCTAssertNil(try picked([], near: midtown))
        XCTAssertNil(try picked([gauge], near: nil))
        XCTAssertEqual(try NWSObservationParser.firstStation(list([gauge, mast]))?.id, "SFOC1", "the list itself still reads")
        XCTAssertThrowsError(try NWSObservationParser.verificationStation(Data("not a list".utf8), near: midtown),
                             "a reply that can't be read is not a list without a station")
    }

    func testAnAirportThatIsNotASOSStandsInOnlyWhenNoASOSAirportIsNear() throws {
        XCTAssertTrue(NWSObservationParser.isAviationStation(id: "K12N", provider: "NonFedAWOS", name: "Made-Up Municipal Airport"))
        XCTAssertTrue(NWSObservationParser.isAviationStation(id: "K12N", provider: "OTHER-MTR", name: "Made-Up Municipal Airport"))
        XCTAssertFalse(NWSObservationParser.isAviationStation(id: "K12N", provider: "OTHER-MTR", name: "Made-Up Harbor"))
        XCTAssertFalse(NWSObservationParser.isAviationStation(id: "SFOC1", provider: "NonFedAWOS", name: "Made-Up Municipal Airport"))
        XCTAssertFalse(NWSObservationParser.isAviationStation(id: "K12N", provider: "CWOP", name: "Made-Up Municipal Airport"))
        XCTAssertFalse(NWSObservationParser.isAviationStation(id: "K12N", provider: nil, name: "Made-Up Municipal Airport"))
        XCTAssertFalse(NWSObservationParser.isASOSAirport(id: "K12N", provider: "NonFedAWOS", name: "Made-Up Municipal Airport"))

        XCTAssertEqual(try picked([gauge, smallField], near: midtown), "K12N")
        XCTAssertEqual(try picked([smallField, kennedy], near: midtown), "KJFK", "an ASOS airport inside the cap comes first, nearer or not")
        XCTAssertEqual(try picked([smallField, philadelphia], near: midtown), "K12N", "an ASOS airport outside it does not count")
    }

    /// Serves one stations list and readings for whatever station is asked, and remembers what was asked.
    private func client(stations: Data?) -> RecordingHTTPClient {
        let start = t0
        return RecordingHTTPClient { url in
            let text = url.absoluteString
            if text.contains("/observations") {
                let stamps: [String] = (0..<36).map { i in
                    ISO8601DateFormatter().string(from: start.addingTimeInterval(Double(i) * 600 - 4 * 3600))
                }
                let features: [String] = stamps.map {
                    #"{"properties":{"timestamp":"\#($0)","temperature":{"unitCode":"wmoUnit:degC","value":10,"qualityControl":"V"}}}"#
                }
                return Data(#"{"features":[\#(features.joined(separator: ","))]}"#.utf8)
            }
            if text.hasSuffix("/stations"), let stations { return stations }
            throw URLError(.timedOut)
        }
    }

    /// Two forecasts that came due an hour ago, so the next look goes for readings.
    private func due(_ key: String) -> [ForecastRecord] {
        let values: [String: SourceValues] = [VerificationSource.blend.rawValue: SourceValues(t: 11)]
        return [ForecastRecord(loc: key, issued: t0.addingTimeInterval(-6 * 3600), valid: t0.addingTimeInterval(-2 * 3600), f: values),
                ForecastRecord(loc: key, issued: t0.addingTimeInterval(-6 * 3600), valid: t0.addingTimeInterval(-3600), f: values)]
    }

    func testAPlaceWithNoOfficialStationGoesUncheckedAndItsWeightsStayAsShipped() async throws {
        let dir = scratch("none")
        defer { try? FileManager.default.removeItem(at: dir) }
        let http = client(stations: list([gauge, mast, centralPark]))
        let verifier = ForecastVerifier(directory: dir, client: http, now: { [t0] in t0 })
        await verifier.record(due(newYork), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: stationsURL, near: midtown, cityElevationM: 10)

        let station = await verifier.verificationStationID(for: newYork)
        XCTAssertNil(station)
        XCTAssertFalse(http.urls.contains { $0.absoluteString.contains("/observations") }, "no readings are asked of anyone")
        let report = await verifier.report(newYork)
        XCTAssertNil(report.stationID)
        XCTAssertEqual(report.verifiedPairs, 0)
        XCTAssertEqual(report.pendingForecasts, 2)
        XCTAssertTrue(report.weights.isNeutral)
        let benchmark = await verifier.benchmarkStation(for: newYork)
        XCTAssertNil(benchmark)

        // The list is not asked again on every refresh.
        let asked = http.urls.filter { $0.absoluteString.hasSuffix("/stations") }.count
        await verifier.verifyIfDue(key: newYork, stationsURL: stationsURL, near: midtown, cityElevationM: 10)
        XCTAssertEqual(http.urls.filter { $0.absoluteString.hasSuffix("/stations") }.count, asked)
    }

    func testAStationThatStoodInIsLetGoWithWhatItTaught() async throws {
        let dir = scratch("stood-in")
        defer { try? FileManager.default.removeItem(at: dir) }
        let http = client(stations: list([gauge, mast]))
        let clock = TestClock(t0)
        let verifier = ForecastVerifier(directory: dir, client: http, now: { clock.now })
        // An earlier build took the gauge, the first entry of the list, and learned from it.
        await verifier.seedVerificationStationMeta(key: newYork, stationID: "SFOC1", stationName: "A RIVER GAUGE",
                                                   fetched: t0.addingTimeInterval(-3600))
        let stoodIn = MetarStationPick(stationID: "SFOC1", coordinate: midtown, elevationM: 10, distanceKm: 1,
                                       elevationDeltaM: 0, pickedAt: t0)
        await verifier.seedBenchmark(station: stoodIn, key: newYork, cityElevationM: 10)
        await verifier.testingSeedVerified(lopsided(newYork))
        let learned = await verifier.weights(newYork, timeZoneIdentifier: "America/New_York")
        XCTAssertFalse(learned.isNeutral, "the fixture has something to learn")

        await verifier.record(due(newYork), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: stationsURL, near: midtown, cityElevationM: 10)
        let station = await verifier.verificationStationID(for: newYork)
        XCTAssertNil(station, "an id no airport has is not kept, however lately it was fetched")
        XCTAssertFalse(http.urls.contains { $0.absoluteString.contains("SFOC1") }, "and nothing more is asked of it")
        let benchmark = await verifier.benchmarkStation(for: newYork)
        XCTAssertNil(benchmark)
        let siting = await verifier.usStationSitingOK(for: newYork)
        XCTAssertEqual(siting, false)

        // The weights walk back to the shipped ones, a step a day.
        var last = learned
        for dayAhead in 1...12 {
            clock.now = t0.addingTimeInterval(Double(dayAhead) * 86400)
            last = await verifier.weights(newYork, timeZoneIdentifier: "America/New_York")
        }
        XCTAssertTrue(last.isNeutral)
    }

    func testAStandInIsReplacedWhenTheListHasAnAirport() async throws {
        let dir = scratch("replaced")
        defer { try? FileManager.default.removeItem(at: dir) }
        let http = client(stations: list([gauge, kennedy, laGuardia]))
        let verifier = ForecastVerifier(directory: dir, client: http, now: { [t0] in t0 })
        await verifier.seedVerificationStationMeta(key: newYork, stationID: "SFOC1", fetched: t0.addingTimeInterval(-3600))
        await verifier.record(due(newYork), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: stationsURL, near: midtown, cityElevationM: 10)
        let station = await verifier.verificationStationID(for: newYork)
        XCTAssertEqual(station, "KLGA")
        XCTAssertFalse(http.urls.contains { $0.absoluteString.contains("SFOC1") })
        XCTAssertTrue(http.urls.contains { $0.absoluteString.contains("stations/KLGA/observations") })
        let pairs = await verifier.syncFile().pairs
        XCTAssertEqual(pairs.count, 2)
        XCTAssertEqual(Set(pairs.map(\.o.stationID)), ["KLGA"])
    }

    func testAListThatCannotBeReadKeepsAnAirportAndNeverAStandIn() async throws {
        for (cached, expected) in [("KLGA", "KLGA"), ("SFOC1", nil)] as [(String, String?)] {
            let dir = scratch("unread")
            defer { try? FileManager.default.removeItem(at: dir) }
            let http = client(stations: nil)
            let verifier = ForecastVerifier(directory: dir, client: http, now: { [t0] in t0 })
            // Fetched eight days ago: past its week, so the list is asked again, and the request fails.
            await verifier.seedVerificationStationMeta(key: newYork, stationID: cached, fetched: t0.addingTimeInterval(-8 * 86400))
            await verifier.record(due(newYork), key: newYork)
            await verifier.verifyIfDue(key: newYork, stationsURL: stationsURL, near: midtown, cityElevationM: 10)
            let asked = http.urls.filter { $0.absoluteString.contains("/observations") }
            XCTAssertEqual(asked.isEmpty, expected == nil, cached)
            XCTAssertTrue(asked.allSatisfy { $0.absoluteString.contains("stations/KLGA/") }, cached)
            let kept = await verifier.verificationStationID(for: newYork)
            XCTAssertEqual(kept, cached, "an outage does not erase what was cached")
        }
    }

    func testAMacChoosingAgainTakesTheStationTheCitysPairsUse() async throws {
        let dir = scratch("joins")
        defer { try? FileManager.default.removeItem(at: dir) }
        let http = client(stations: list([laGuardia, kennedy]))
        let verifier = ForecastVerifier(directory: dir, client: http, now: { [t0] in t0 })
        // The other Macs' pairs, synced in, were checked at Kennedy.
        let values: [String: SourceValues] = [VerificationSource.blend.rawValue: SourceValues(t: 11)]
        let theirs: [VerifiedRecord] = (1...30).map { h in
            let valid = t0.addingTimeInterval(-Double(h + 2) * 3600)
            return VerifiedRecord(ForecastRecord(loc: newYork, issued: valid.addingTimeInterval(-3 * 3600), valid: valid, f: values),
                                  ObservedHour(t: 10, stationID: "KJFK"))
        }
        await verifier.testingSeedVerified(theirs)
        await verifier.record(due(newYork), key: newYork)
        await verifier.verifyIfDue(key: newYork, stationsURL: stationsURL, near: midtown, cityElevationM: 10)
        let station = await verifier.verificationStationID(for: newYork)
        XCTAssertEqual(station, "KJFK", "La Guardia is nearer; the city's truth is already Kennedy")
    }

    // MARK: T6b: the siting rule for US weights

    /// Ten finished days, 24 hours each, three hours ahead: ECMWF nearly right, GFS four degrees off.
    private func lopsided(_ key: String) -> [VerifiedRecord] {
        var out: [VerifiedRecord] = []
        for d in 1...10 {
            for h in 0..<24 {
                let valid = day(-d).addingTimeInterval(Double(h) * 3600)
                let values: [String: SourceValues] = [
                    VerificationSource.ecmwf.rawValue: SourceValues(t: 10.2),
                    VerificationSource.gfs.rawValue: SourceValues(t: 14),
                    VerificationSource.nws.rawValue: SourceValues(t: 10.4),
                    VerificationSource.blend.rawValue: SourceValues(t: 11),
                ]
                out.append(VerifiedRecord(
                    ForecastRecord(loc: key, issued: valid.addingTimeInterval(-3 * 3600), valid: valid, f: values),
                    ObservedHour(t: 10)))
            }
        }
        return out
    }

    private func usWeights(stationKm: Double?, elevationM: Double = 10) async -> (weights: BlendWeights, siting: Bool?) {
        let dir = scratch("siting")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let verifier = ForecastVerifier(directory: dir, client: PR1HTTPClient(), now: { [t0] in t0 })
        await verifier.testingSeedVerified(lopsided(newYork))
        if let stationKm {
            let station = MetarStationPick(stationID: "KLGA", coordinate: midtown, elevationM: elevationM,
                                           distanceKm: stationKm, elevationDeltaM: elevationM - 10, pickedAt: t0)
            await verifier.seedBenchmark(station: station, key: newYork, cityElevationM: 10)
        }
        _ = await verifier.corrections(newYork, timeZoneIdentifier: "America/New_York", cityElevationM: 10, isUS: true)
        let weights = await verifier.weights(newYork, timeZoneIdentifier: "America/New_York")
        let siting = await verifier.usStationSitingOK(for: newYork)
        return (weights, siting)
    }

    func testUSWeightsLearnOnlyFromAStationThatPassesTheSitingRule() async {
        let near = await usWeights(stationKm: 8)
        XCTAssertEqual(near.siting, true)
        XCTAssertGreaterThan(near.weights.multiplier(.temperature, .ecmwf, leadHours: 3),
                             near.weights.multiplier(.temperature, .gfs, leadHours: 3))

        // 40 km is inside the 50 a station may be checked against, and outside the 25 learning asks for.
        let far = await usWeights(stationKm: 40)
        XCTAssertEqual(far.siting, false)
        XCTAssertTrue(far.weights.isNeutral, "as a station abroad that fails the rule already taught nothing")

        let high = await usWeights(stationKm: 8, elevationM: 400)
        XCTAssertEqual(high.siting, false, "390 m above the city")
        XCTAssertTrue(high.weights.isNeutral)

        // Until the station's distance is known there is nothing to judge, and the weights learn as before.
        let unknown = await usWeights(stationKm: nil)
        XCTAssertNil(unknown.siting)
        XCTAssertEqual(unknown.weights, near.weights)
    }

    func testAPlaceAbroadDoesNotRecordUSSiting() async {
        let dir = scratch("abroad")
        defer { try? FileManager.default.removeItem(at: dir) }
        let verifier = ForecastVerifier(directory: dir, client: PR1HTTPClient(), now: { [t0] in t0 })
        let london = "51.5000,-0.1200"
        let station = MetarStationPick(stationID: "EGLL", coordinate: Coordinate(latitude: 51.5, longitude: -0.5),
                                       elevationM: 10, distanceKm: 40, elevationDeltaM: 0, pickedAt: t0)
        await verifier.seedBenchmark(station: station, key: london, cityElevationM: 10)
        _ = await verifier.corrections(london, timeZoneIdentifier: "Europe/London", cityElevationM: 10)
        let siting = await verifier.usStationSitingOK(for: london)
        XCTAssertNil(siting)
    }

    // MARK: T6d: two Macs' copies count once toward the 300 pairs

    /// Eight finished days of twenty hours, each forecast twice. `apart` is how long after the first the
    /// second was issued: minutes for another Mac's copy, three hours for the same Mac's next forecast.
    private func pool(_ key: String, apart: TimeInterval) -> [VerifiedRecord] {
        var out: [VerifiedRecord] = []
        let values: [String: SourceValues] = [VerificationSource.blend.rawValue: SourceValues(t: 12)]
        for d in 1...8 {
            for h in 1...20 {
                let valid = day(-d).addingTimeInterval(Double(h) * 3600)
                let first = valid.addingTimeInterval(-5 * 3600)
                out.append(VerifiedRecord(ForecastRecord(loc: key, issued: first, valid: valid, f: values), ObservedHour(t: 10)))
                // The second copy read another thermometer: 5° where the first read 10°.
                out.append(VerifiedRecord(ForecastRecord(loc: key, issued: first.addingTimeInterval(apart), valid: valid, f: values),
                                          ObservedHour(t: 5)))
            }
        }
        return out
    }

    private func gate(apart: TimeInterval) async throws -> (status: CorrectionStatus, rows: [TrainingRow]) {
        let dir = scratch("pool")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(t0)
        let verifier = ForecastVerifier(directory: dir, client: PR1HTTPClient(), now: { clock.now })
        await verifier.testingSeedVerified(pool("x", apart: apart))
        let station = MetarStationPick(stationID: "KXXX", coordinate: Coordinate(latitude: 40, longitude: -74),
                                       elevationM: 10, distanceKm: 5, elevationDeltaM: 0, pickedAt: t0)
        await verifier.seedBenchmark(station: station, key: "x", cityElevationM: 10)
        _ = await verifier.corrections("x", timeZoneIdentifier: "UTC", cityElevationM: 10)
        let statuses = await verifier.correctionStatuses("x")
        let status = try XCTUnwrap(statuses.first { $0.target == .h0to6 })
        let store = BenchmarkStore(directory: dir.appendingPathComponent("benchmark"), client: PR1HTTPClient(),
                                   now: { clock.now })
        let rows = await store.trainingRows(for: "x", target: .h0to6).filter { $0.hourBlock == nil }
        return (status, rows)
    }

    func testAnotherMacsCopyOfAForecastDoesNotCountTowardThePairGate() async throws {
        XCTAssertEqual(BiasCorrection.hourlyGatePairs, 300)
        // 320 stored records are 160 forecasts: ten minutes apart, the second is another Mac's copy.
        let copies = try await gate(apart: 600)
        XCTAssertEqual(copies.status.nPairs, 160)
        XCTAssertFalse(copies.status.gated)
        XCTAssertEqual(copies.status.line, "off (8/7 days · 160/300 pairs)")
        XCTAssertEqual(copies.rows.count, 8)
        XCTAssertTrue(copies.rows.allSatisfy { $0.n == 20 })
        // As in scoring, the earliest copy's reading is the one kept: 12 forecast against 10 observed.
        for row in copies.rows { XCTAssertEqual(row.sumE, 40, accuracy: 1e-9) }
    }

    func testOneMacsOwnNextForecastStillCounts() async throws {
        // Three hours apart they are two forecasts of the same hour, as before.
        let own = try await gate(apart: 3 * 3600)
        XCTAssertEqual(own.status.nPairs, 320)
        XCTAssertEqual(own.rows.count, 8)
        XCTAssertTrue(own.rows.allSatisfy { $0.n == 40 })
        XCTAssertFalse(own.status.line.hasPrefix("off ("), "past the gate: \(own.status.line)")
    }

    func testSixtyAndNinetyMinutesApartFollowTheScoringRule() async throws {
        let within = try await gate(apart: 89 * 60)
        XCTAssertEqual(within.status.nPairs, 160)
        let beyond = try await gate(apart: 90 * 60)
        XCTAssertEqual(beyond.status.nPairs, 320)
    }
}
