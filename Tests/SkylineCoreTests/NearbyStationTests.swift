import Foundation
import XCTest
@testable import SkylineCore

/// Synthetic station lists and reports in the shapes api.weather.gov sends. No station here is real apart
/// from the allow-listed airports, and none of the readings were ever measured.
enum NearbyFixture {
    static let pin = Coordinate(latitude: 40.71, longitude: -74.01)
    static let pinElevation: Double = 27
    /// 2026-10-11 13:00 UTC.
    static let now = Date(timeIntervalSince1970: 1_791_723_600)

    /// One feature of a station list, `km` north of the pin.
    static func station(_ id: String, _ name: String, provider: String, subProvider: String = "", km: Double,
                        elevation: Double? = 30, geometry: Bool = true, listedMetres: Double? = nil) -> [String: Any] {
        var properties: [String: Any] = ["stationIdentifier": id, "name": name, "provider": provider, "subProvider": subProvider]
        if let elevation {
            let quantity: [String: Any] = ["unitCode": "wmoUnit:m", "value": elevation]
            properties["elevation"] = quantity
        }
        if let listedMetres {
            let quantity: [String: Any] = ["unitCode": "wmoUnit:m", "value": listedMetres]
            properties["distance"] = quantity
        }
        var feature: [String: Any] = ["type": "Feature", "properties": properties]
        if geometry {
            let north: Double = pin.latitude + km / 111.195
            let point: [String: Any] = ["type": "Point", "coordinates": [pin.longitude, north]]
            feature["geometry"] = point
        }
        return feature
    }

    static func list(_ features: [[String: Any]]) -> Data {
        let collection: [String: Any] = ["type": "FeatureCollection", "features": features]
        return (try? JSONSerialization.data(withJSONObject: collection)) ?? Data()
    }

    /// `/stations/{id}/observations/latest`. A nil temperature is sent as `null`, as the feed does.
    static func latest(_ id: String, minutesAgo: Double, temperature: Double?, flag: String?, now: Date = now) -> Data {
        var value: [String: Any] = ["unitCode": "wmoUnit:degC", "value": temperature.map { $0 as Any } ?? NSNull()]
        if let flag { value["qualityControl"] = flag }
        let properties: [String: Any] = [
            "stationId": id, "stationName": "Synthetic \(id)", "provider": "TEST", "subProvider": "",
            "timestamp": ISO8601DateFormatter().string(from: now.addingTimeInterval(-minutesAgo * 60)),
            "temperature": value,
        ]
        let body: [String: Any] = ["type": "Feature", "properties": properties]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    static func candidate(_ id: String, km: Double = 4, provider: String = "HADS") -> NearbyStationCandidate {
        NearbyStationCandidate(stationID: id, name: "Synthetic \(id)", provider: provider, distanceKm: km, elevationDiffM: 3)
    }

    static func input(_ id: String, _ temperature: Double?, flag: String? = "V", minutesAgo: Double = 10,
                      history: [NearbyStationSample] = []) -> NearbyStationQC.Input {
        let reading = NearbyStationReading(stationID: id, observedAt: now.addingTimeInterval(-minutesAgo * 60),
                                           temperatureC: temperature, qualityControl: flag)
        return NearbyStationQC.Input(candidate: candidate(id), reading: reading, history: history)
    }

    static func official(_ temperature: Double, minutesAgo: Double = 5) -> NearbyStationQC.OfficialSample {
        NearbyStationQC.OfficialSample(time: now.addingTimeInterval(-minutesAgo * 60), temperatureC: temperature)
    }
}

/// The rules a nearby reading has to pass (station review, section 2.3), one at a time.
final class NearbyStationQCTests: XCTestCase {
    private typealias F = NearbyFixture
    var now: Date { F.now }

    // MARK: Rule 1: candidates

    func testCandidatesAreNonAirportStationsNearThePin() {
        let features: [[String: Any]] = [
            F.station("KXXX", "Testville International Airport", provider: "ASOS", km: 2),
            F.station("KJFK", "Big Regional Airport", provider: "ASOS", km: 5),
            F.station("KNYC", "City Park", provider: "ASOS", km: 3),
            F.station("AB123", "Creek Gauge", provider: "HADS", km: 4),
            F.station("CW001", "Hilltop", provider: "CWOP", km: 6, elevation: 400),
            F.station("NF004", "Smallfield Municipal Airport", provider: "NonFedAWOS", km: 7),
            F.station("OM005", "Riverside Municipal Airport", provider: "OTHER-MTR", km: 8),
            F.station("RW002", "Forest Ridge", provider: "RAWS", km: 9),
            F.station("MW003", "School Roof", provider: "MesoWest", subProvider: "WEATHERSTEM", km: 12),
            F.station("ZZ999", "Far Away", provider: "HADS", km: 16),
        ]
        let picked = NearbyStationQC.candidates(from: F.list(features), pin: F.pin, pinElevationM: F.pinElevation,
                                                officialStationID: "kxxx")
        XCTAssertEqual(picked.map(\.stationID), ["KNYC", "AB123", "NF004", "RW002"],
                       "nearest first; the official station, the airports, the hilltop and everything past 10 km are out")
        XCTAssertEqual(picked.first?.provider, "ASOS", "an ASOS site that isn't an airport by name is a candidate")
        XCTAssertEqual(picked[1].distanceKm, 4, accuracy: 0.01)
        XCTAssertEqual(picked[1].elevationDiffM, 3)
        XCTAssertEqual(picked[1].name, "Creek Gauge")

        // Fewer than three inside 10 km: the radius widens to 15, and no further.
        let sparse: [[String: Any]] = [features[3], features[7], features[8], features[9]]
        let widened = NearbyStationQC.candidates(from: F.list(sparse), pin: F.pin, pinElevationM: F.pinElevation,
                                                 officialStationID: "KXXX")
        XCTAssertEqual(widened.map(\.stationID), ["AB123", "RW002", "MW003"])
        XCTAssertEqual(widened.last?.subProvider, "WEATHERSTEM")

        XCTAssertTrue(NearbyStationQC.isAirport(provider: "ASOS", name: "Testville International Airport"))
        XCTAssertTrue(NearbyStationQC.isAirport(provider: "", name: "Old Army Airfield"))
        XCTAssertFalse(NearbyStationQC.isAirport(provider: "ASOS", name: "City Park"))
        XCTAssertFalse(NearbyStationQC.isAirport(provider: "RAWS", name: "Airport Road"))
        XCTAssertFalse(NearbyStationQC.isAirport(provider: "hads", name: "Lake At Airfield Dam"))
    }

    func testElevationDistanceAndIdentifiersAreCheckedBeforeAnythingIsAsked() {
        // 150 m is the limit either way.
        let levels: [[String: Any]] = [
            F.station("UP150", "Upper", provider: "HADS", km: 1, elevation: F.pinElevation + 150),
            F.station("UP151", "Too High", provider: "HADS", km: 2, elevation: F.pinElevation + 151),
            F.station("DN150", "Lower", provider: "HADS", km: 3, elevation: F.pinElevation - 150),
            F.station("NOELV", "Unknown Height", provider: "HADS", km: 4, elevation: nil),
        ]
        let known = NearbyStationQC.candidates(from: F.list(levels), pin: F.pin, pinElevationM: F.pinElevation, officialStationID: nil)
        XCTAssertEqual(known.map(\.stationID), ["UP150", "DN150"])
        XCTAssertEqual(known.map(\.elevationDiffM), [150, -150])
        // With no elevation for the pin there is nothing to compare, and distance alone decides.
        let unknown = NearbyStationQC.candidates(from: F.list(levels), pin: F.pin, pinElevationM: nil, officialStationID: nil)
        XCTAssertEqual(unknown.map(\.stationID), ["UP150", "UP151", "DN150", "NOELV"])
        XCTAssertEqual(unknown.map(\.elevationDiffM), [nil, nil, nil, nil])

        // No more than six, a station listed twice counts once, and one with no point uses the list's distance.
        var many: [[String: Any]] = (1...9).map { F.station("ST00\($0)", "Site \($0)", provider: "CWOP", km: Double($0)) }
        many.append(F.station("ST001", "Site 1 again", provider: "CWOP", km: 1))
        many.append(F.station("NOGEO", "No Point", provider: "HADS", km: 0, geometry: false, listedMetres: 2500))
        let capped = NearbyStationQC.candidates(from: F.list(many), pin: F.pin, pinElevationM: F.pinElevation, officialStationID: nil)
        XCTAssertEqual(capped.map(\.stationID), ["ST001", "ST002", "NOGEO", "ST003", "ST004", "ST005"])
        XCTAssertEqual(capped[2].distanceKm, 2.5)
        XCTAssertEqual(NearbyStationQC.maxStations, 6)

        // An identifier that could not go into a request path, a row with none, and a broken row are skipped.
        let bad: [String: Any] = ["type": "Feature", "properties": "not an object"]
        let odd: [[String: Any]] = [
            F.station("../x", "Path", provider: "HADS", km: 1), F.station("", "Empty", provider: "HADS", km: 1), bad,
            F.station("OK001", "Fine", provider: "HADS", km: 2), F.station("NOWAY", "Nowhere", provider: "HADS", km: 0, geometry: false),
        ]
        let safe = NearbyStationQC.candidates(from: F.list(odd), pin: F.pin, pinElevationM: F.pinElevation, officialStationID: nil)
        XCTAssertEqual(safe.map(\.stationID), ["OK001"])
        XCTAssertEqual(NearbyStationQC.candidates(from: Data("not json".utf8), pin: F.pin, pinElevationM: 1, officialStationID: nil), [])
        XCTAssertNil(NearbyStationShadow.latestURL(stationID: "../x"))
        XCTAssertEqual(NearbyStationShadow.latestURL(stationID: "ab123")?.absoluteString,
                       "https://api.weather.gov/stations/AB123/observations/latest")
    }

    // MARK: The latest report

    func testANullTemperatureIsAReadingWithNoTemperature() throws {
        // What a MesoWest station sent when checked live: `value: null`, flag `Z`.
        let empty = try XCTUnwrap(NearbyStationQC.decodeLatest(F.latest("MW003", minutesAgo: 12, temperature: nil, flag: "Z"), stationID: "MW003"))
        XCTAssertNil(empty.temperatureC)
        XCTAssertEqual(empty.qualityControl, "Z")
        XCTAssertEqual(empty.observedAt, now.addingTimeInterval(-12 * 60))
        let full = try XCTUnwrap(NearbyStationQC.decodeLatest(F.latest("AB123", minutesAgo: 3, temperature: 11.7, flag: "v"), stationID: "AB123"))
        XCTAssertEqual(full.temperatureC, 11.7)
        XCTAssertEqual(full.qualityControl, "V")
        XCTAssertEqual(full.stationID, "AB123")
        let unflagged = try XCTUnwrap(NearbyStationQC.decodeLatest(F.latest("AB123", minutesAgo: 3, temperature: 11.7, flag: nil), stationID: "AB123"))
        XCTAssertNil(unflagged.qualityControl)
        // Fahrenheit is not taken as Celsius, and an answer with no time or no sense is no reading.
        let fahrenheit = Data(#"{"properties":{"timestamp":"2026-10-11T12:50:00+00:00","temperature":{"unitCode":"wmoUnit:degF","value":53}}}"#.utf8)
        XCTAssertNil(try XCTUnwrap(NearbyStationQC.decodeLatest(fahrenheit, stationID: "X1")).temperatureC)
        let noTemperature = Data(#"{"properties":{"timestamp":"2026-10-11T12:50:00+00:00"}}"#.utf8)
        XCTAssertNil(try XCTUnwrap(NearbyStationQC.decodeLatest(noTemperature, stationID: "X1")).temperatureC)
        XCTAssertNil(NearbyStationQC.decodeLatest(Data(#"{"properties":{"temperature":{"value":5}}}"#.utf8), stationID: "X1"))
        XCTAssertNil(NearbyStationQC.decodeLatest(Data("<html>".utf8), stationID: "X1"))
    }

    // MARK: Rules 2 and 3

    private func verdict(_ outcome: NearbyStationQC.Outcome, _ id: String) -> NearbyStationQC.Verdict? {
        outcome.verdicts.first { $0.candidate.stationID == id }
    }

    func testAgeFullWeightToThirtyMinutesAndNoneAfterSixty() {
        XCTAssertEqual(NearbyStationQC.ageWeight(0), 1)
        XCTAssertEqual(NearbyStationQC.ageWeight(30 * 60), 1)
        XCTAssertEqual(NearbyStationQC.ageWeight(45 * 60), 0.75, accuracy: 1e-12)
        XCTAssertEqual(NearbyStationQC.ageWeight(60 * 60), 0.5, accuracy: 1e-12)
        let inputs: [NearbyStationQC.Input] = [
            F.input("A", 10, minutesAgo: 30), F.input("B", 10, minutesAgo: 45), F.input("C", 10, minutesAgo: 60),
            F.input("D", 10, minutesAgo: 61), F.input("E", 10, minutesAgo: -6), F.input("G", 10, minutesAgo: -4),
        ]
        let outcome = NearbyStationQC.evaluate(inputs, official: [F.official(10)], now: now)
        XCTAssertEqual(verdict(outcome, "A")?.status, .accepted)
        XCTAssertEqual(verdict(outcome, "B")?.status, .reduced)
        XCTAssertEqual(verdict(outcome, "B")?.weight ?? 0, 0.75, accuracy: 1e-12)
        XCTAssertEqual(verdict(outcome, "C")?.status, .reduced)
        XCTAssertEqual(verdict(outcome, "D")?.rejection, .stale)
        XCTAssertEqual(verdict(outcome, "D")?.weight, 0)
        XCTAssertEqual(verdict(outcome, "E")?.rejection, .future)
        XCTAssertEqual(verdict(outcome, "G")?.status, .accepted, "a clock a few minutes off is not the future")
        XCTAssertEqual(verdict(outcome, "D")?.ageSec ?? 0, 61 * 60, accuracy: 1e-6)
    }

    func testFlagsVAndSPassCIsHalvedAndXQBAreRejected() {
        let inputs: [NearbyStationQC.Input] = [
            F.input("V", 10, flag: "V"), F.input("S", 10.2, flag: "S"), F.input("C", 9.9, flag: "C"),
            F.input("X", 10, flag: "X"), F.input("Q", 10, flag: "Q"), F.input("B", 10, flag: "B"),
        ]
        let outcome = NearbyStationQC.evaluate(inputs, official: [F.official(10)], now: now)
        XCTAssertEqual(verdict(outcome, "V")?.status, .accepted)
        XCTAssertEqual(verdict(outcome, "S")?.status, .accepted)
        XCTAssertEqual(verdict(outcome, "C")?.status, .reduced)
        XCTAssertEqual(verdict(outcome, "C")?.weight, 0.5)
        for id in ["X", "Q", "B"] {
            XCTAssertEqual(verdict(outcome, id)?.status, .rejected, id)
            XCTAssertEqual(verdict(outcome, id)?.rejection, .flagged, id)
        }
        XCTAssertEqual(outcome.consensus?.survivors, 3)
    }

    /// An unflagged reading (`Z`, or no flag) counts only as part of a consensus that held.
    func testAnUnflaggedReadingNeedsTheBuddyCheck() {
        // Two flagged stations and one unflagged that agrees: three survivors, and it is one of them.
        let agreeing: [NearbyStationQC.Input] = [F.input("V1", 10.4), F.input("V2", 10.8), F.input("Z1", 10.6, flag: "Z")]
        let held = NearbyStationQC.evaluate(agreeing, official: [F.official(10)], now: now)
        XCTAssertEqual(verdict(held, "Z1")?.status, .accepted)
        XCTAssertEqual(held.consensus?.survivors, 3)
        // The check is what vouches, not the flags: three that agree hold even when two of them are unflagged.
        let mostlyUnflagged: [NearbyStationQC.Input] = [F.input("V1", 10.4), F.input("Z1", 10.6, flag: "Z"), F.input("N1", 10.5, flag: nil)]
        let vouched = NearbyStationQC.evaluate(mostlyUnflagged, official: [F.official(10)], now: now)
        XCTAssertEqual(vouched.consensus?.survivors, 3)
        XCTAssertEqual(verdict(vouched, "N1")?.status, .accepted)
        // With only one companion the check can't run, so nothing vouches for it.
        let pair: [NearbyStationQC.Input] = [F.input("V1", 10.4), F.input("Z1", 10.6, flag: "Z")]
        let two = NearbyStationQC.evaluate(pair, official: [F.official(10)], now: now)
        XCTAssertEqual(verdict(two, "Z1")?.rejection, .unverified)
        XCTAssertEqual(verdict(two, "V1")?.status, .accepted, "a flagged reading stands by its flag")
        XCTAssertNil(two.consensus)
        // And one that disagrees fails the check itself.
        let off: [NearbyStationQC.Input] = [F.input("V1", 10.4), F.input("V2", 10.8), F.input("V3", 10.5), F.input("Z1", 15, flag: "Z")]
        let failed = NearbyStationQC.evaluate(off, official: [F.official(10)], now: now)
        XCTAssertEqual(verdict(failed, "Z1")?.rejection, .buddy)
        XCTAssertEqual(failed.consensus?.survivors, 3)
    }

    // MARK: Rule 4

    func testRangeAndStep() {
        func sample(_ minutesAgo: Double, _ temperature: Double) -> NearbyStationSample {
            NearbyStationSample(time: now.addingTimeInterval(-minutesAgo * 60), temperatureC: temperature)
        }
        let range: [NearbyStationQC.Input] = [F.input("HOT", 55.1), F.input("COLD", -60.1), F.input("EDGE", 55), F.input("LOW", -60)]
        let ranged = NearbyStationQC.evaluate(range, official: [], now: now)
        XCTAssertEqual(verdict(ranged, "HOT")?.rejection, .outOfRange)
        XCTAssertEqual(verdict(ranged, "COLD")?.rejection, .outOfRange)
        XCTAssertEqual(verdict(ranged, "EDGE")?.status, .accepted)
        XCTAssertEqual(verdict(ranged, "LOW")?.status, .accepted)

        // 9 °C in an hour while the official station held still: a step.
        let steady: [NearbyStationQC.OfficialSample] = [F.official(10, minutesAgo: 70), F.official(10.5, minutesAgo: 8)]
        let jumped = NearbyStationQC.evaluate([F.input("J", 19, history: [sample(70, 10)])], official: steady, now: now)
        XCTAssertEqual(verdict(jumped, "J")?.rejection, .step)
        // 8 °C is allowed, and so is 9 when the official station moved half as far (a front).
        let allowed = NearbyStationQC.evaluate([F.input("J", 18, history: [sample(70, 10)])], official: steady, now: now)
        XCTAssertNotEqual(verdict(allowed, "J")?.rejection, .step)
        let front: [NearbyStationQC.OfficialSample] = [F.official(10, minutesAgo: 70), F.official(14.5, minutesAgo: 8)]
        let withFront = NearbyStationQC.evaluate([F.input("J", 19, history: [sample(70, 10)])], official: front, now: now)
        XCTAssertNotEqual(verdict(withFront, "J")?.rejection, .step)
        // With no official readings there, nothing excuses it.
        let unexcused = NearbyStationQC.evaluate([F.input("J", 19, history: [sample(70, 10)])], official: [], now: now)
        XCTAssertEqual(verdict(unexcused, "J")?.rejection, .step)
        // Over two hours the allowance is two hours' worth, and a first report has nothing to step from.
        let slow = NearbyStationQC.evaluate([F.input("J", 25, history: [sample(130, 10)])], official: steady, now: now)
        XCTAssertNotEqual(verdict(slow, "J")?.rejection, .step)
        let first = NearbyStationQC.evaluate([F.input("J", 40)], official: steady, now: now)
        XCTAssertNotEqual(verdict(first, "J")?.rejection, .step)
    }

    // MARK: Rule 5

    func testAStuckSensorNeedsTheOfficialStationToHaveMoved() {
        func flatHistory(_ temperature: Double) -> [NearbyStationSample] {
            [190.0, 130, 70].map { NearbyStationSample(time: now.addingTimeInterval(-$0 * 60), temperatureC: temperature) }
        }
        let moving: [NearbyStationQC.OfficialSample] = [F.official(8, minutesAgo: 185), F.official(9, minutesAgo: 100), F.official(9.6, minutesAgo: 12)]
        let stuck = NearbyStationQC.evaluate([F.input("S", 12, history: flatHistory(12))], official: moving, now: now)
        XCTAssertEqual(verdict(stuck, "S")?.rejection, .stuck)
        // A still night: the official station sat within 1.5 °C too, and repeats alone prove nothing.
        let still: [NearbyStationQC.OfficialSample] = [F.official(8, minutesAgo: 185), F.official(8.4, minutesAgo: 100), F.official(9.4, minutesAgo: 12)]
        let calm = NearbyStationQC.evaluate([F.input("S", 12, history: flatHistory(12))], official: still, now: now)
        XCTAssertNotEqual(verdict(calm, "S")?.rejection, .stuck)
        // A value that changed inside the three hours, or a run shorter than that, isn't stuck.
        var changed = flatHistory(12)
        changed[1].temperatureC = 12.3
        let alive = NearbyStationQC.evaluate([F.input("S", 12, history: changed)], official: moving, now: now)
        XCTAssertNotEqual(verdict(alive, "S")?.rejection, .stuck)
        let short = NearbyStationQC.evaluate([F.input("S", 12, history: Array(flatHistory(12).suffix(2)))], official: moving, now: now)
        XCTAssertNotEqual(verdict(short, "S")?.rejection, .stuck)
        XCTAssertEqual(NearbyStationQC.stuckSpan, 3 * 3600)
        XCTAssertEqual(NearbyStationQC.stuckOfficialMoveC, 1.5)
    }

    // MARK: Rule 6

    func testTheBuddyCheckIsOnDifferencesFromTheOfficialStationAndUsesTheMedian() throws {
        // Four stations about 2 °C under the airport and one 6 °C over it.
        let inputs: [NearbyStationQC.Input] = [
            F.input("A", 12.9), F.input("B", 13.1), F.input("C", 13.0), F.input("D", 13.4), F.input("WILD", 21),
        ]
        let outcome = NearbyStationQC.evaluate(inputs, official: [F.official(15)], now: now)
        XCTAssertEqual(verdict(outcome, "WILD")?.rejection, .buddy)
        XCTAssertEqual(verdict(outcome, "WILD")?.differenceC ?? 0, 6, accuracy: 1e-9)
        XCTAssertEqual(verdict(outcome, "A")?.differenceC ?? 0, -2.1, accuracy: 1e-9)
        let consensus = try XCTUnwrap(outcome.consensus)
        XCTAssertEqual(consensus.survivors, 4)
        XCTAssertEqual(consensus.medianC, 13.05, accuracy: 1e-9, "the median of 12.9, 13.0, 13.1, 13.4")
        XCTAssertNotEqual(consensus.medianC, (12.9 + 13.0 + 13.1 + 13.4) / 4, "never the mean")
        XCTAssertEqual(consensus.temperatureC, 13.05, accuracy: 1e-9)
        XCTAssertEqual(outcome.officialTemperatureC, 15)
        XCTAssertEqual(outcome.officialAgeSec ?? 0, 300, accuracy: 1e-6)

        // The limit is max(2.5 × 1.4826 × MAD, 1.5 °C): with stations that agree closely, 1.5 °C decides.
        let tight: [NearbyStationQC.Input] = [F.input("A", 13.0), F.input("B", 13.0), F.input("C", 13.1), F.input("IN", 14.5), F.input("OUT", 14.7)]
        let edge = NearbyStationQC.evaluate(tight, official: [F.official(15)], now: now)
        XCTAssertEqual(verdict(edge, "IN")?.status, .accepted, "1.4 from the median of 13.1")
        XCTAssertEqual(verdict(edge, "OUT")?.rejection, .buddy, "1.6 from it")
        // With stations that scatter, the spread decides and a wider one stays in.
        let loose: [NearbyStationQC.Input] = [F.input("A", 11), F.input("B", 12), F.input("C", 13), F.input("D", 14), F.input("E", 15.5)]
        let scattered = NearbyStationQC.evaluate(loose, official: [F.official(13)], now: now)
        XCTAssertEqual(scattered.consensus?.survivors, 5, "MAD 1 allows 3.7 °C")
        XCTAssertEqual(NearbyStationQC.buddyMADScale, 2.5 * 1.4826, accuracy: 1e-12)
        XCTAssertEqual(NearbyStationQC.buddyFloorC, 1.5)
    }

    func testAConsensusNeedsThreeSurvivorsAndStaysWithinThreeDegreesOfTheOfficialReading() throws {
        let two: [NearbyStationQC.Input] = [F.input("A", 13), F.input("B", 13.2), F.input("X", 13.1, flag: "X")]
        XCTAssertNil(NearbyStationQC.evaluate(two, official: [F.official(13)], now: now).consensus, "two survivors")
        // A cold hollow: every station 5 °C under the airport. They agree, and the value shown is held at 3.
        let hollow: [NearbyStationQC.Input] = [F.input("A", 9.9), F.input("B", 10.0), F.input("C", 10.2)]
        let held = try XCTUnwrap(NearbyStationQC.evaluate(hollow, official: [F.official(15)], now: now).consensus)
        XCTAssertEqual(held.medianC, 10.0)
        XCTAssertEqual(held.temperatureC, 12.0, "15 − 3")
        let warm: [NearbyStationQC.Input] = [F.input("A", 20), F.input("B", 20.5), F.input("C", 21)]
        XCTAssertEqual(NearbyStationQC.evaluate(warm, official: [F.official(15)], now: now).consensus?.temperatureC, 18.0)
        // No official reading young enough: nothing to check against, so no consensus and no unflagged survivors.
        let old = NearbyStationQC.evaluate(hollow + [F.input("Z", 10, flag: "Z")], official: [F.official(15, minutesAgo: 61)], now: now)
        XCTAssertNil(old.consensus)
        XCTAssertNil(old.officialTemperatureC)
        XCTAssertEqual(verdict(old, "Z")?.rejection, .unverified)
        XCTAssertEqual(verdict(old, "A")?.status, .accepted)
        XCTAssertNil(verdict(old, "A")?.differenceC)
        XCTAssertEqual(NearbyStationQC.minSurvivors, 3)
        XCTAssertEqual(NearbyStationQC.maxConsensusGapC, 3.0)
    }

    func testTheWeightedMedianIsAMedian() {
        XCTAssertEqual(NearbyStationQC.median([3, 1, 2]), 2)
        XCTAssertEqual(NearbyStationQC.median([4, 1, 3, 2]), 2.5)
        let equal: [(value: Double, weight: Double)] = [(1, 1), (2, 1), (3, 1), (100, 1)]
        XCTAssertEqual(NearbyStationQC.weightedMedian(equal), 2.5, "equal weights: the plain median")
        let odd: [(value: Double, weight: Double)] = [(1, 1), (2, 1), (100, 1)]
        XCTAssertEqual(NearbyStationQC.weightedMedian(odd), 2)
        // Half-weight readings count for half: two of them balance one full one.
        let halves: [(value: Double, weight: Double)] = [(10, 1), (20, 0.5), (30, 0.5), (40, 1)]
        XCTAssertEqual(NearbyStationQC.weightedMedian(halves), 25)
        let leaning: [(value: Double, weight: Double)] = [(10, 1), (11, 1), (30, 0.5)]
        XCTAssertEqual(NearbyStationQC.weightedMedian(leaning), 11)
        XCTAssertNil(NearbyStationQC.weightedMedian([]))
        // In a round: a `C` reading far out doesn't drag the value the way it would in a mean.
        let inputs: [NearbyStationQC.Input] = [F.input("A", 12.0), F.input("B", 12.2), F.input("C", 13.4, flag: "C")]
        XCTAssertEqual(NearbyStationQC.evaluate(inputs, official: [F.official(12)], now: now).consensus?.medianC, 12.2)
    }

    func testAReportThatNeverCameOrHasNoTemperatureIsRejectedCleanly() {
        let missing = NearbyStationQC.Input(candidate: F.candidate("GONE"), reading: nil)
        let inputs: [NearbyStationQC.Input] = [missing, F.input("NULL", nil, flag: "Z"), F.input("A", 10), F.input("B", 10.1), F.input("C", 10.2)]
        let outcome = NearbyStationQC.evaluate(inputs, official: [F.official(10)], now: now)
        XCTAssertEqual(verdict(outcome, "GONE")?.rejection, .noReport)
        XCTAssertNil(verdict(outcome, "GONE")?.ageSec)
        XCTAssertEqual(verdict(outcome, "NULL")?.rejection, .noTemperature)
        XCTAssertEqual(verdict(outcome, "NULL")?.ageSec ?? 0, 600, accuracy: 1e-6)
        XCTAssertNil(verdict(outcome, "NULL")?.differenceC)
        XCTAssertEqual(outcome.consensus?.survivors, 3)
        XCTAssertEqual(outcome.verdicts.map(\.candidate.stationID), ["GONE", "NULL", "A", "B", "C"], "one verdict per station, in order")
        // Nothing at all is still an answer.
        let none = NearbyStationQC.evaluate([], official: [], now: now)
        XCTAssertEqual(none.verdicts, [])
        XCTAssertNil(none.consensus)
    }
}

/// The shadow log: what is asked, what is written, and that nothing else reads it.
final class NearbyStationShadowTests: XCTestCase {
    private typealias F = NearbyFixture
    private var directory: URL!
    private static let stationsURL = URL(string: "https://api.weather.gov/gridpoints/OKX/33,42/stations")!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-nearby-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var _now: Date
        init(_ now: Date) { _now = now }
        var now: Date { lock.lock(); defer { lock.unlock() }; return _now }
        func advance(_ seconds: TimeInterval) { lock.lock(); _now += seconds; lock.unlock() }
    }

    /// Serves a station list and each station's latest report, and keeps what it was asked.
    private final class Stub: HTTPClient, @unchecked Sendable {
        private let lock = NSLock()
        private var _urls: [URL] = []
        private var _headers: [[String: String]] = []
        private var _list = Data()
        private var _latest: [String: Data] = [:]
        /// What a URL this stub doesn't know is answered by, if anything.
        let fallback: (any HTTPClient)?

        init(fallback: (any HTTPClient)? = nil) { self.fallback = fallback }

        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return _urls }
        var headers: [[String: String]] { lock.lock(); defer { lock.unlock() }; return _headers }
        func set(list: Data) { lock.lock(); _list = list; lock.unlock() }
        func set(_ id: String, _ data: Data?) { lock.lock(); _latest[id] = data; lock.unlock() }

        private func answer(_ url: URL, _ headers: [String: String]) -> (known: Bool, data: Data?) {
            lock.lock(); defer { lock.unlock() }
            let parts = url.pathComponents
            if url.path.hasSuffix("/observations/latest"), parts.count >= 4 {
                _urls.append(url); _headers.append(headers)
                return (true, _latest[parts[parts.count - 3]])
            }
            if url.path.hasSuffix("/stations") {
                _urls.append(url); _headers.append(headers)
                return (true, _list)
            }
            return (false, nil)
        }

        func get(_ url: URL, headers: [String: String]) async throws -> Data {
            let found = answer(url, headers)
            if found.known {
                guard let data = found.data else { throw HTTPError.status(404, url) }
                return data
            }
            guard let fallback else { throw HTTPError.status(404, url) }
            return try await fallback.get(url, headers: headers)
        }
    }

    private func logger(_ clock: Clock, enabled: Bool = true, fetches: Bool = true,
                        maxFileBytes: Int = NearbyStationShadow.maxFileBytes) -> NearbyStationShadowLogger {
        NearbyStationShadowLogger(directory: directory, now: { clock.now }, isEnabled: { enabled }, fetches: { fetches },
                                  maxFileBytes: maxFileBytes)
    }

    private func lines() -> [[String: Any]] {
        let data = (try? Data(contentsOf: directory.appendingPathComponent(NearbyStationShadow.file))) ?? Data()
        return data.split(separator: 0x0A).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }

    /// Four non-airport stations around the pin, beside the official airport and another one.
    private func standardList() -> Data {
        F.list([
            F.station("KXXX", "Testville International Airport", provider: "ASOS", km: 2),
            F.station("KJFK", "Big Regional Airport", provider: "ASOS", km: 6),
            F.station("AB123", "Creek Gauge", provider: "HADS", km: 3.04),
            F.station("CW001", "Back Garden", provider: "CWOP", km: 4.46),
            F.station("MW003", "School Roof", provider: "MesoWest", subProvider: "WEATHERSTEM", km: 5.52),
            F.station("RW002", "Forest Ridge", provider: "RAWS", km: 8, elevation: 61),
        ])
    }

    private func official(_ temperature: Double, at clock: Clock, minutesAgo: Double = 7) -> OfficialObservations {
        let readings: [OfficialReading] = [OfficialReading(time: clock.now.addingTimeInterval(-minutesAgo * 60), temperatureC: temperature)]
        return OfficialObservations(stationID: "KXXX", readings: readings, fetchedAt: clock.now)
    }

    private func round(_ log: NearbyStationShadowLogger, key: String = "40.7100,-74.0100", stub: Stub,
                       official: OfficialObservations?) async -> NearbyStationShadowRecord? {
        await log.recordIfDue(key: key, pin: F.pin, pinElevationM: F.pinElevation, stationsURL: Self.stationsURL,
                              official: official, client: stub)
    }

    func testOneRoundPerPlaceEveryFortyFiveMinutes() async throws {
        let clock = Clock(F.now), stub = Stub()
        stub.set(list: standardList())
        stub.set("AB123", F.latest("AB123", minutesAgo: 9, temperature: 13.04, flag: "V"))
        stub.set("CW001", F.latest("CW001", minutesAgo: 4, temperature: 13.4, flag: "Z"))
        stub.set("MW003", F.latest("MW003", minutesAgo: 12, temperature: nil, flag: "Z"))
        stub.set("RW002", F.latest("RW002", minutesAgo: 40, temperature: 12.8, flag: "S"))
        let log = logger(clock)
        let written = await round(log, stub: stub, official: official(15.02, at: clock))
        let record = try XCTUnwrap(written)

        // What was asked: the list once, then each candidate's latest report. Never the airports.
        XCTAssertEqual(stub.urls.map(\.path), [
            "/gridpoints/OKX/33,42/stations", "/stations/AB123/observations/latest", "/stations/CW001/observations/latest",
            "/stations/MW003/observations/latest", "/stations/RW002/observations/latest",
        ])
        XCTAssertEqual(Set(stub.urls.compactMap(\.host)), ["api.weather.gov"])
        XCTAssertTrue(stub.urls.allSatisfy { KnownHosts.isAllowed($0) })
        XCTAssertEqual(Set(stub.headers.map { $0["Accept"] ?? "" }), ["application/geo+json"])

        // What was written.
        XCTAssertEqual(record.key, "40.7100,-74.0100")
        XCTAssertEqual(record.at, F.now)
        XCTAssertEqual(record.officialStationID, "KXXX")
        XCTAssertEqual(record.officialTempC, 15.0)
        XCTAssertEqual(record.officialAgeSec, 420)
        XCTAssertEqual(record.stations.map(\.stationID), ["AB123", "CW001", "MW003", "RW002"])
        XCTAssertEqual(record.stations.map(\.provider), ["HADS", "CWOP", "MesoWest", "RAWS"])
        XCTAssertEqual(record.stations.map(\.subProvider), ["", "", "WEATHERSTEM", ""])
        XCTAssertEqual(record.stations.map(\.distanceKm), [3.0, 4.5, 5.5, 8.0])
        XCTAssertEqual(record.stations.map(\.elevationDiffM), [3, 3, 3, 34])
        XCTAssertEqual(record.stations.map(\.tempC), [13.0, 13.4, nil, 12.8])
        XCTAssertEqual(record.stations.map(\.qualityControl), ["V", "Z", "Z", "S"])
        XCTAssertEqual(record.stations.map(\.ageSec), [540, 240, 720, 2400])
        XCTAssertEqual(record.stations.map(\.qcStatus), [.accepted, .accepted, .rejected, .reduced])
        XCTAssertEqual(record.stations.map(\.rejectionReason), [nil, nil, .noTemperature, nil])
        XCTAssertEqual(record.survivors, 3)
        XCTAssertEqual(record.medianC, 13.0)
        XCTAssertEqual(record.consensusC, 13.0, "2 °C under the airport is inside the 3 °C it may differ by")

        // On disk: one compact line, and it reads back as the same record.
        let onDisk = await log.records()
        XCTAssertEqual(onDisk, [record])
        let line = try XCTUnwrap(lines().first)
        XCTAssertEqual(Set(line.keys), ["k", "t", "os", "oc", "oa", "s", "m", "mr", "n"])
        let first = try XCTUnwrap((line["s"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(first.keys), ["st", "pv", "sp", "km", "dz", "c", "qc", "age", "s"])
        XCTAssertEqual(first["s"] as? String, "ok")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [NearbyStationShadow.file])

        // Every refresh of the next 45 minutes asks for nothing.
        for minutes in [1.0, 20, 44] {
            clock.advance(minutes * 60 - clock.now.timeIntervalSince(F.now))
            let again = await round(log, stub: stub, official: official(15, at: clock))
            XCTAssertNil(again, "\(minutes) min")
        }
        XCTAssertEqual(stub.urls.count, 5)
        // At 45 minutes the stations are asked again. The list is not: it is kept for a day.
        clock.advance(60)
        let later = await round(log, stub: stub, official: official(15, at: clock))
        XCTAssertEqual(later?.at, F.now.addingTimeInterval(NearbyStationShadow.interval))
        XCTAssertEqual(stub.urls.count, 9)
        XCTAssertEqual(stub.urls.filter { $0.path.hasSuffix("/stations") }.count, 1)
        // Those reports are now 49 to 85 minutes old. One is too old, and with two left standing there is no
        // buddy check to vouch for the unflagged one.
        XCTAssertEqual(later?.stations.map(\.rejectionReason), [nil, .unverified, .noTemperature, .stale])
        XCTAssertNil(later?.consensusC)
        // Another place is its own.
        let other = await round(log, key: "40.7128,-74.0060", stub: stub, official: nil)
        XCTAssertEqual(other?.key, "40.7128,-74.0060")
        XCTAssertNil(other?.officialTempC)
        let all = await log.records()
        XCTAssertEqual(all.count, 3)
        XCTAssertTrue((30 * 60...60 * 60).contains(NearbyStationShadow.interval))
    }

    /// A station that sends `null`, one that doesn't answer and one that sends nonsense each get a line that
    /// says so. Nothing is thrown and the round is still written.
    func testANullTemperatureAndAFailedRequestAreWrittenDownAndNothingElseHappens() async throws {
        let clock = Clock(F.now), stub = Stub()
        stub.set(list: standardList())
        stub.set("AB123", F.latest("AB123", minutesAgo: 9, temperature: nil, flag: "Z"))
        stub.set("CW001", nil)
        stub.set("MW003", Data("<html>busy</html>".utf8))
        stub.set("RW002", F.latest("RW002", minutesAgo: 5, temperature: 12.8, flag: nil))
        let written = await round(logger(clock), stub: stub, official: official(15, at: clock))
        let record = try XCTUnwrap(written)
        XCTAssertEqual(record.stations.map(\.tempC), [nil, nil, nil, 12.8])
        XCTAssertEqual(record.stations.map(\.rejectionReason), [.noTemperature, .noReport, .noReport, .unverified])
        XCTAssertEqual(record.stations.map(\.qcStatus), [.rejected, .rejected, .rejected, .rejected])
        XCTAssertEqual(record.stations.map(\.ageSec), [540, nil, nil, 300])
        XCTAssertEqual(record.stations.map(\.qualityControl), ["Z", nil, nil, nil])
        XCTAssertEqual(record.survivors, 0)
        XCTAssertNil(record.consensusC)
        XCTAssertNil(record.medianC)
        let line = try XCTUnwrap(lines().first)
        let stations = try XCTUnwrap(line["s"] as? [[String: Any]])
        XCTAssertNil(stations[0]["c"], "no temperature is no key, not a zero")
        XCTAssertEqual(stations[0]["r"] as? String, "null")
        XCTAssertEqual(stations[1]["r"] as? String, "none")
        XCTAssertNil(line["m"])

        // A list that can't be read, or with nobody near, is no record at all.
        let empty = Stub()
        empty.set(list: Data("{}".utf8))
        let nothing = await round(logger(Clock(F.now)), key: "elsewhere", stub: empty, official: nil)
        XCTAssertNil(nothing)
        XCTAssertEqual(empty.urls.count, 1)
    }

    func testNothingIsAskedWhenItShouldNotBe() async {
        let clock = Clock(F.now), stub = Stub()
        stub.set(list: standardList())
        // Switched off, and in a unit test by default.
        let off = await round(logger(clock, enabled: false), stub: stub, official: nil)
        XCTAssertNil(off)
        let quiet = await round(logger(clock, fetches: false), stub: stub, official: nil)
        XCTAssertNil(quiet)
        let byDefault = await NearbyStationShadowLogger.shared.recordIfDue(
            key: "a", pin: F.pin, pinElevationM: nil, stationsURL: Self.stationsURL, official: nil, client: stub)
        XCTAssertNil(byDefault)
        // A list anywhere but api.weather.gov, even on another allowed host, or not over HTTPS.
        let log = logger(clock)
        for address in ["https://example.com/gridpoints/OKX/33,42/stations", "https://aviationweather.gov/stations",
                        "http://api.weather.gov/gridpoints/OKX/33,42/stations"] {
            let refused = await log.recordIfDue(key: "a", pin: F.pin, pinElevationM: nil, stationsURL: URL(string: address)!,
                                                official: nil, client: stub)
            XCTAssertNil(refused, address)
        }
        // While NWS has asked for a pause: not started, and not counted as a try.
        let held = await log.recordIfDue(key: "a", pin: F.pin, pinElevationM: nil, stationsURL: Self.stationsURL,
                                         official: nil, client: stub) { true }
        XCTAssertNil(held)
        XCTAssertEqual(stub.urls.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let free = await log.recordIfDue(key: "a", pin: F.pin, pinElevationM: nil, stationsURL: Self.stationsURL,
                                         official: nil, client: stub) { false }
        XCTAssertNotNil(free)
    }

    func testTheSwitchFollowsMeasurementAndTheLimitsAreTheShadowLogs() throws {
        let suite = "skyline-nearby-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(NearbyStationShadow.isEnabled(defaults: defaults))
        defaults.set("NO", forKey: NearbyStationShadow.defaultsKey)
        XCTAssertFalse(NearbyStationShadow.isEnabled(defaults: defaults))
        defaults.removeObject(forKey: NearbyStationShadow.defaultsKey)
        defaults.set(false, forKey: AccuracyMeasurement.defaultsKey)
        XCTAssertFalse(NearbyStationShadow.isEnabled(defaults: defaults), "no measurement, no shadow log")
        XCTAssertEqual(NearbyStationShadow.defaultsKey, "SkylineShadowNearbyStations")
        XCTAssertEqual(NearbyStationShadow.retention, 45 * 86400)
        XCTAssertEqual(NearbyStationShadow.maxFileBytes, 1 << 20)
        XCTAssertEqual(NearbyStationShadow.maxPlaces, 256)
        XCTAssertEqual(NearbyStationShadow.file, "nearby-stations.jsonl")
        let folder = NearbyStationShadow.defaultDirectory()
        XCTAssertEqual(folder.lastPathComponent, "shadow")
        XCTAssertEqual(folder.deletingLastPathComponent().lastPathComponent, "verification")
        XCTAssertEqual(folder, ShadowRain.defaultDirectory())
    }

    func testTheFileIsCappedAndPrunedAndARelaunchKeepsTheThrottle() async throws {
        let clock = Clock(F.now), stub = Stub()
        stub.set(list: standardList())
        for id in ["AB123", "CW001", "MW003", "RW002"] { stub.set(id, F.latest(id, minutesAgo: 5, temperature: 12, flag: "V")) }
        let cap = 4000
        let log = logger(clock, maxFileBytes: cap)
        var written = 0
        for _ in 0..<40 {
            for id in ["AB123", "CW001", "MW003", "RW002"] { stub.set(id, F.latest(id, minutesAgo: 5, temperature: 12, flag: "V", now: clock.now)) }
            if await round(log, stub: stub, official: official(12.5, at: clock)) != nil { written += 1 }
            clock.advance(NearbyStationShadow.interval)
        }
        XCTAssertEqual(written, 40)
        let url = directory.appendingPathComponent(NearbyStationShadow.file)
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber).intValue
        XCTAssertLessThanOrEqual(size, cap + 600, "never more than one record past the limit")
        let kept = await log.records()
        XCTAssertLessThan(kept.count, 40)
        XCTAssertEqual(kept.last?.at, clock.now.addingTimeInterval(-NearbyStationShadow.interval), "the newest are the ones kept")
        XCTAssertEqual(kept.map(\.at), kept.map(\.at).sorted())

        // A relaunch a minute after the last round asks for nothing: the file says when that was.
        clock.advance(-NearbyStationShadow.interval + 60)
        let asked = stub.urls.count
        let relaunched = logger(clock, maxFileBytes: cap)
        let early = await round(relaunched, stub: stub, official: nil)
        XCTAssertNil(early)
        XCTAssertEqual(stub.urls.count, asked)

        // 46 days on, the next round drops everything older than 45 days.
        clock.advance(46 * 86400)
        for id in ["AB123", "CW001", "MW003", "RW002"] { stub.set(id, F.latest(id, minutesAgo: 5, temperature: 12, flag: "V", now: clock.now)) }
        let fresh = await round(relaunched, stub: stub, official: nil)
        XCTAssertNotNil(fresh)
        let afterPrune = await relaunched.records()
        XCTAssertEqual(afterPrune.map(\.at), [clock.now])
    }

    /// The station's own earlier reports come back from the file, so a stuck sensor is still caught after a relaunch.
    func testAStationsHistoryCarriesAcrossRoundsAndRelaunches() async throws {
        let clock = Clock(F.now), stub = Stub()
        stub.set(list: standardList())
        var officialReadings: [OfficialReading] = []
        var last: NearbyStationShadowRecord?
        for step in 0..<6 {
            // The official station warms 0.6 °C a round. AB123 reports a new time each round and the same value.
            officialReadings.append(OfficialReading(time: clock.now.addingTimeInterval(-300), temperatureC: 10 + Double(step) * 0.6))
            stub.set("AB123", F.latest("AB123", minutesAgo: 6, temperature: 11.0, flag: "V", now: clock.now))
            for (index, id) in ["CW001", "MW003", "RW002"].enumerated() {
                stub.set(id, F.latest(id, minutesAgo: 6, temperature: 10.2 + Double(step) * 0.6 + Double(index) * 0.1, flag: "V", now: clock.now))
            }
            // A new logger each round: everything it knows about earlier reports is in the file.
            let log = logger(clock)
            last = await round(log, stub: stub, official: OfficialObservations(stationID: "KXXX", readings: officialReadings, fetchedAt: clock.now))
            XCTAssertNotNil(last, "round \(step)")
            if step < 4 { XCTAssertNotEqual(last?.stations.first?.rejectionReason, .stuck, "round \(step): under three hours") }
            clock.advance(NearbyStationShadow.interval)
        }
        // By the fifth round the run is 3 hours long, and the official station has moved 2.4 °C.
        XCTAssertEqual(last?.stations.first?.stationID, "AB123")
        XCTAssertEqual(last?.stations.first?.rejectionReason, .stuck)
        XCTAssertEqual(last?.survivors, 3)
    }

    /// A pin that may be where the Mac is gets whole kilometres: tenths to several stations would place it.
    func testMyLocationDistancesAreCoarse() async throws {
        let clock = Clock(F.now), stub = Stub()
        stub.set(list: standardList())
        let written = await round(logger(clock), key: "here@40.8,-74.0", stub: stub, official: nil)
        let record = try XCTUnwrap(written)
        XCTAssertEqual(record.stations.map(\.distanceKm), [3, 4, 6, 8], "3.04, 4.46, 5.52 and 8 km")
        XCTAssertEqual(record.stations.map(\.rejectionReason), [.noReport, .noReport, .noReport, .noReport])
    }
}

/// Nearby readings are not truth. They have their own types and their own file, and nothing that scores a
/// forecast, weighs a model or corrects a bias can reach them.
final class NearbyStationSeparationTests: XCTestCase {
    private typealias F = NearbyFixture

    private static var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
    }

    private static func swiftFiles() throws -> [(path: String, text: String)] {
        var out: [(path: String, text: String)] = []
        let walk = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let url as URL in walk where url.pathExtension == "swift" {
            out.append((url.path.replacingOccurrences(of: sources.path + "/", with: ""), try String(contentsOf: url, encoding: .utf8)))
        }
        return out
    }

    /// Read from the source itself, so the line holds for code that hasn't been written yet.
    func testNoSourceFileJoinsNearbyReadingsToTruthWeightsOrBias() throws {
        let files = try Self.swiftFiles()
        XCTAssertGreaterThan(files.count, 100, "the search found the sources it is meant to check")
        let own: Set<String> = ["SkylineCore/Services/NearbyStationQC.swift", "SkylineCore/Services/NearbyStationShadowLogger.swift"]
        let glue = "SkylineCore/Services/WeatherService.swift"
        XCTAssertEqual(Set(files.map(\.path)).intersection(own), own)

        // 1. The nearby files name nothing that holds truth, a score, a weight or a correction.
        let scoring: [String] = [
            "StationObservation", "ObservedHour", "VerifiedRecord", "ForecastRecord", "ForecastVerifier", "BenchmarkStore",
            "BiasCorrection", "BlendWeights", "AdaptiveWeighting", "AccuracySync", "AccuracyScorer", "VerifiedHistory",
            "MetarObservationRecord", "ObservationAggregator", "ForecastBlender", "ingest(", "ObservationAnchor.",
        ]
        for file in files where own.contains(file.path) {
            for name in scoring {
                XCTAssertFalse(file.text.contains(name), "\(file.path) mentions \(name)")
            }
        }

        // 2. Nothing else names a nearby type, apart from the one place that starts the shadow log.
        let pattern = try NSRegularExpression(pattern: "(?<![A-Za-z])NearbyStation[A-Za-z]*")
        for file in files where !own.contains(file.path) {
            let text = file.text as NSString
            let names = Set(pattern.matches(in: file.text, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range) })
            if file.path == glue {
                XCTAssertEqual(names, ["NearbyStationShadowLogger", "NearbyStationShadow"],
                               "the service starts the log and handles none of its readings")
            } else {
                XCTAssertEqual(names, [], "\(file.path) reaches into the nearby-station types")
            }
        }

        // 3. A nearby reading has no temperature a scoring type could take: there is no initialiser from it.
        let observations = try XCTUnwrap(files.first { $0.path == "SkylineCore/Verification/Observations.swift" })
        XCTAssertFalse(observations.text.contains("Nearby"))
    }

    /// A round next to a live verifier: its files, its waiting forecasts and its weights are as they were.
    func testARoundChangesNothingTheVerifierOwns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-nearby-sep-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = "40.7100,-74.0100"
        let verifier = ForecastVerifier(directory: root, client: MockHTTPClient(), now: { F.now })
        await verifier.seedVerificationStationMeta(key: key, stationID: "KXXX", fetched: F.now)
        let issued = F.now.addingTimeInterval(-3 * 3600)
        let waiting: [ForecastRecord] = (1...3).map { lead in
            ForecastRecord(loc: key, issued: issued, valid: issued.addingTimeInterval(Double(lead) * 3600),
                           f: [VerificationSource.blend.rawValue: SourceValues(t: 14)])
        }
        await verifier.record(waiting, key: key)

        func state() async throws -> (files: [String: Data], pending: Int, verified: Int, weights: BlendWeights) {
            var files: [String: Data] = [:]
            let walk = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
            for case let url as URL in walk where !url.path.contains("/shadow/") {
                if (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                    files[url.path] = try Data(contentsOf: url)
                }
            }
            let pending = await verifier.pendingCount(for: key)
            let verified = await verifier.verifiedCount(for: key)
            let weights = await verifier.weights(key)
            return (files, pending, verified, weights)
        }
        // Asked once first: the verifier writes the weights it hands out the first time it is asked for them.
        _ = try await state()
        let before = try await state()
        XCTAssertEqual(before.pending, 3)

        // The log sits in the verifier's own folder, as it does in the app, and the stations run 6 °C warm.
        let stub = RecordingHTTPClient { url in
            if url.path.hasSuffix("/observations/latest") {
                let id = url.pathComponents[url.pathComponents.count - 3]
                return F.latest(id, minutesAgo: 5, temperature: 20, flag: "V")
            }
            return F.list([
                F.station("AB123", "Creek Gauge", provider: "HADS", km: 3), F.station("CW001", "Back Garden", provider: "CWOP", km: 4),
                F.station("RW002", "Forest Ridge", provider: "RAWS", km: 5),
            ])
        }
        let log = NearbyStationShadowLogger(directory: root.appendingPathComponent("shadow"), now: { F.now },
                                            isEnabled: { true }, fetches: { true })
        let official = OfficialObservations(stationID: "KXXX", readings: [OfficialReading(time: F.now.addingTimeInterval(-300), temperatureC: 14)],
                                            fetchedAt: F.now)
        let written = await log.recordIfDue(key: key, pin: F.pin, pinElevationM: F.pinElevation,
                                            stationsURL: URL(string: "https://api.weather.gov/gridpoints/OKX/33,42/stations")!,
                                            official: official, client: stub)
        let record = try XCTUnwrap(written)
        XCTAssertEqual(record.survivors, 3)
        XCTAssertEqual(record.medianC, 20)
        XCTAssertEqual(record.consensusC, 17, "held within 3 °C of the official 14")

        let after = try await state()
        XCTAssertEqual(after.files, before.files, "no verification file was written or changed")
        XCTAssertEqual(after.pending, before.pending)
        XCTAssertEqual(after.verified, before.verified)
        XCTAssertEqual(after.weights, before.weights)
        let shadow = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("shadow").path)
        XCTAssertEqual(shadow, [NearbyStationShadow.file])
    }

    /// Through the service: with the log running, a city on screen gets exactly the forecast it gets without it.
    func testTheShadowLogShowsNothing() async throws {
        let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                  coordinate: Coordinate(latitude: 40.71, longitude: -74.01))
        let clock = Date(timeIntervalSince1970: 1_791_725_400)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-nearby-svc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func service(_ client: any HTTPClient, _ log: NearbyStationShadowLogger) -> WeatherService {
            WeatherService(client: client, cache: ResponseCache(directory: nil, now: { clock }), now: { clock },
                           observationFeed: OfficialObservationFeed(now: { clock }, isEnabled: { true }, fetches: { false }),
                           anchorDecay: ObservationAnchorDecayStore(directory: nil), nearbyStations: log)
        }
        let quiet = try await service(MockHTTPClient(), NearbyStationShadowLogger(directory: nil, fetches: { false })).report(for: nyc)

        let forecasts = MockHTTPClient()
        let stations = RecordingHTTPClient { url in
            if url.path.hasSuffix("/observations/latest") {
                let id = url.pathComponents[url.pathComponents.count - 3]
                return F.latest(id, minutesAgo: 5, temperature: 35, flag: "V", now: clock)
            }
            if url.path.hasSuffix("/stations") {
                return F.list([
                    F.station("AB123", "Creek Gauge", provider: "HADS", km: 3), F.station("CW001", "Back Garden", provider: "CWOP", km: 4),
                    F.station("RW002", "Forest Ridge", provider: "RAWS", km: 5),
                ])
            }
            return try await forecasts.get(url, headers: [:])
        }
        let log = NearbyStationShadowLogger(directory: directory, now: { clock }, isEnabled: { true }, fetches: { true })
        let logging = service(stations, log)
        let shown = try await logging.report(for: nyc)
        await logging.waitForNearbyStationsForTesting()

        let records = await log.records()
        XCTAssertEqual(records.count, 1, "the round ran")
        XCTAssertEqual(records.first?.stations.map(\.tempC), [35, 35, 35])
        XCTAssertEqual(stations.urls.filter { $0.path.hasSuffix("/observations/latest") }.count, 3)
        XCTAssertEqual(shown.hourly, quiet.hourly)
        XCTAssertEqual(shown.daily, quiet.daily)
        XCTAssertEqual(shown.current, quiet.current)
        XCTAssertNil(shown.officialObservation)

        // A background city is not on screen, and gets no round.
        let background = NearbyStationShadowLogger(directory: directory.appendingPathComponent("bg"), now: { clock },
                                                   isEnabled: { true }, fetches: { true })
        let other = service(stations, background)
        stations.resetURLs()
        _ = try await other.report(for: nyc, role: .background)
        await other.waitForNearbyStationsForTesting()
        XCTAssertEqual(stations.urls.filter { $0.path.hasSuffix("/observations/latest") }.count, 0)
    }
}
