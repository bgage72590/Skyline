import Foundation

// Nearby stations that are not the city's official one (station review, Part 2, phase 1).
//
// These types are their own on purpose. A nearby reading is never an official observation: nothing here
// converts to the scoring types, and nothing in scoring, the weights or the bias correction reads these.
// `NearbyStationSeparationTests` holds that line.

/// A station near the pin that is not an airport and not the city's official station.
public struct NearbyStationCandidate: Codable, Hashable, Sendable {
    public var stationID: String
    public var name: String?
    /// The network NWS got it from: `HADS`, `RAWS`, `CWOP`, `MesoWest`, `NonFedAWOS`, `ASOS`, or empty.
    public var provider: String
    public var subProvider: String
    public var distanceKm: Double
    /// Station minus pin, in metres. Nil when either elevation is unknown.
    public var elevationDiffM: Double?

    public init(stationID: String, name: String? = nil, provider: String = "", subProvider: String = "",
                distanceKm: Double, elevationDiffM: Double? = nil) {
        self.stationID = stationID
        self.name = name
        self.provider = provider
        self.subProvider = subProvider
        self.distanceKm = distanceKm
        self.elevationDiffM = elevationDiffM
    }
}

/// One station's latest report, as api.weather.gov `/stations/{id}/observations/latest` gave it.
public struct NearbyStationReading: Hashable, Sendable {
    public var stationID: String
    public var observedAt: Date
    /// Nil when the feed sent `null`, which it does (a MesoWest station, flag `Z`, checked live).
    public var temperatureC: Double?
    /// The MADIS flag on the temperature: `V`, `S`, `C`, `Z`, `X`, `Q`, `B`. Nil when there was none.
    public var qualityControl: String?

    public init(stationID: String, observedAt: Date, temperatureC: Double?, qualityControl: String? = nil) {
        self.stationID = stationID
        self.observedAt = observedAt
        self.temperatureC = temperatureC.flatMap { $0.isFinite ? $0 : nil }
        self.qualityControl = qualityControl
    }
}

/// An earlier temperature from one station, for the step and stuck-sensor checks.
public struct NearbyStationSample: Hashable, Sendable {
    public var time: Date
    public var temperatureC: Double

    public init(time: Date, temperatureC: Double) {
        self.time = time
        self.temperatureC = temperatureC
    }
}

public enum NearbyStationQCStatus: String, Codable, Hashable, Sendable {
    /// Passed every rule at full weight.
    case accepted = "ok"
    /// Passed, at reduced weight: a `C` flag, or a reading 30 to 60 minutes old.
    case reduced = "reduced"
    case rejected = "rejected"
}

public enum NearbyStationRejection: String, Codable, Hashable, Sendable {
    /// The request failed or the answer could not be read.
    case noReport = "none"
    /// The report had no temperature (`value: null`).
    case noTemperature = "null"
    case stale = "stale"
    /// Stamped later than the clock allows.
    case future = "future"
    /// `X`, `Q` or `B`.
    case flagged = "flag"
    case outOfRange = "range"
    /// Moved more than 8 °C an hour while the official station did not move half as much.
    case step = "step"
    /// The same value for 3 hours while the official station moved 1.5 °C.
    case stuck = "stuck"
    /// Too far from what the other stations say about the official one.
    case buddy = "buddy"
    /// Unflagged, and there was no buddy check to pass: no official reading, or too few stations.
    case unverified = "unverified"
}

/// The rules a nearby reading has to pass before it could ever be shown (station review, section 2.3).
/// Pure: no clock, no network, no files.
public enum NearbyStationQC {
    // Rule 1
    public static let maxDistanceKm = 10.0
    /// The radius when fewer than `minCandidates` stations are inside `maxDistanceKm`.
    public static let widenedDistanceKm = 15.0
    public static let minCandidates = 3
    public static let maxElevationDiffM = 150.0
    public static let maxStations = 6
    // Rule 2
    public static let fullWeightAge: TimeInterval = 30 * 60
    public static let maxAge: TimeInterval = 60 * 60
    public static let maxFutureSkew: TimeInterval = 5 * 60
    // Rule 3
    public static let fullWeightFlags: Set<String> = ["V", "S"]
    public static let halfWeightFlags: Set<String> = ["C"]
    public static let rejectedFlags: Set<String> = ["X", "Q", "B"]
    // Rule 4
    public static let plausibleC: ClosedRange<Double> = -60...55
    public static let maxStepCPerHour = 8.0
    /// The earlier sample a step is measured from is at least this much older, and at most `stepMaxSpan`.
    static let stepMinSpan: TimeInterval = 10 * 60
    static let stepMaxSpan: TimeInterval = 2 * 3600
    // Rule 5
    public static let stuckSpan: TimeInterval = 3 * 3600
    public static let stuckOfficialMoveC = 1.5
    static let sameValueC = 0.05
    /// An official sample this near a time stands for the official temperature then.
    static let officialMatch: TimeInterval = 40 * 60
    // Rule 6
    public static let buddyMADScale = 2.5 * 1.4826
    public static let buddyFloorC = 1.5
    public static let minSurvivors = 3
    /// The consensus is never further than this from the official reading (°C).
    public static let maxConsensusGapC = 3.0
    /// The official reading the others are compared with is at most this old.
    public static let maxOfficialAge: TimeInterval = 60 * 60

    // MARK: Rule 1: which stations

    /// One row of an api.weather.gov station list.
    struct ListedStation: Hashable {
        var id: String
        var name: String?
        var provider: String
        var subProvider: String
        var coordinate: Coordinate?
        var elevationM: Double?
        /// `properties.distance`, in km. Only the list that hangs off `/points` carries it.
        var listedDistanceKm: Double?
    }

    /// Reads a GeoJSON station list: the `observationStations` list of a `/points` answer, or any
    /// `/stations` list. A row with no identifier is skipped, and a list that can't be read is empty.
    static func decodeStations(_ data: Data) -> [ListedStation] {
        struct Quantity: Decodable {
            var value: Double?
            var unitCode: String?
        }
        struct Geometry: Decodable { var coordinates: [Double]? }
        struct Properties: Decodable {
            var stationIdentifier: String?
            var name: String?
            var provider: String?
            var subProvider: String?
            var elevation: Quantity?
            var distance: Quantity?
        }
        struct Feature: Decodable {
            var properties: Properties
            var geometry: Geometry?
        }
        struct List: Decodable { var features: [Lossy<Feature>] }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { return [] }
        return list.features.compactMap { row -> ListedStation? in
            guard let feature = row.value, let id = feature.properties.stationIdentifier, isStationID(id) else { return nil }
            var coordinate: Coordinate?
            if let c = feature.geometry?.coordinates, c.count >= 2, c[0].isFinite, c[1].isFinite {
                coordinate = Coordinate(latitude: c[1], longitude: c[0])
            }
            func metres(_ quantity: Quantity?) -> Double? {
                guard let quantity, let value = quantity.value, value.isFinite, quantity.unitCode == "wmoUnit:m" else { return nil }
                return value
            }
            return ListedStation(id: id, name: feature.properties.name, provider: feature.properties.provider ?? "",
                                 subProvider: feature.properties.subProvider ?? "", coordinate: coordinate,
                                 elevationM: metres(feature.properties.elevation),
                                 listedDistanceKm: metres(feature.properties.distance).map { $0 / 1000 })
        }
    }

    /// Letters and digits only, so an identifier from a list can go into a request path as it is.
    static func isStationID(_ id: String) -> Bool {
        id.range(of: "^[A-Za-z0-9]{2,12}$", options: .regularExpression) != nil
    }

    /// Networks whose stations are not airports whatever they are called.
    static let nonAirportProviders: Set<String> = ["HADS", "RAWS", "CWOP", "MESOWEST", "NONFEDAWOS"]

    /// An airport: its name reads as one and its network isn't one of `nonAirportProviders`. Central Park
    /// (ASOS, not an airport by name) and a HADS gauge that happens to be named for an airfield are not.
    public static func isAirport(provider: String, name: String?) -> Bool {
        guard NWSObservationParser.isAirportName(name ?? "") else { return false }
        return !nonAirportProviders.contains(provider.uppercased())
    }

    /// Up to six non-airport stations near the pin, nearest first.
    ///
    /// Within 10 km, or 15 km when fewer than three are that close, and within 150 m of the pin's elevation.
    /// A station with no elevation is left out when the pin's is known, as the siting rule does. The
    /// official station is never one of them.
    public static func candidates(from list: Data, pin: Coordinate, pinElevationM: Double?,
                                  officialStationID: String?) -> [NearbyStationCandidate] {
        candidates(from: decodeStations(list), pin: pin, pinElevationM: pinElevationM,
                   officialStationID: officialStationID)
    }

    static func candidates(from stations: [ListedStation], pin: Coordinate, pinElevationM: Double?,
                           officialStationID: String?) -> [NearbyStationCandidate] {
        var seen = Set<String>()
        let eligible = stations.compactMap { station -> NearbyStationCandidate? in
            let id = station.id.uppercased()
            if let officialStationID, id == officialStationID.uppercased() { return nil }
            guard !isAirport(provider: station.provider, name: station.name) else { return nil }
            let distance = station.coordinate.map { NexradStation.distanceKm(pin, $0) } ?? station.listedDistanceKm
            guard let distance, distance.isFinite, distance >= 0, distance <= widenedDistanceKm else { return nil }
            var diff: Double?
            if let pinElevationM, pinElevationM.isFinite {
                guard let elevation = station.elevationM else { return nil }
                diff = elevation - pinElevationM
            }
            if let diff, abs(diff) > maxElevationDiffM { return nil }
            guard seen.insert(id).inserted else { return nil }
            return NearbyStationCandidate(stationID: station.id, name: station.name, provider: station.provider,
                                          subProvider: station.subProvider, distanceKm: distance, elevationDiffM: diff)
        }
        .sorted { ($0.distanceKm, $0.stationID) < ($1.distanceKm, $1.stationID) }
        let close = eligible.filter { $0.distanceKm <= maxDistanceKm }
        return Array((close.count < minCandidates ? eligible : close).prefix(maxStations))
    }

    // MARK: The latest report

    /// Reads `/stations/{id}/observations/latest`. Nil when the answer has no readable time. A `null`
    /// temperature is a reading with no temperature, not an error.
    public static func decodeLatest(_ data: Data, stationID: String) -> NearbyStationReading? {
        struct Temperature: Decodable {
            var value: Double?
            var unitCode: String?
            var qualityControl: String?
        }
        struct Properties: Decodable {
            var timestamp: String?
            var temperature: Temperature?
        }
        struct Latest: Decodable { var properties: Properties }
        guard let latest = try? JSONDecoder().decode(Latest.self, from: data),
              let stamp = latest.properties.timestamp, let time = NWSDate.parse(stamp) else { return nil }
        let temperature = latest.properties.temperature
        // Only degrees Celsius are taken as they are. Another unit is a reading with no usable temperature.
        let isCelsius = temperature?.unitCode.map { $0.hasSuffix("degC") } ?? true
        let flag = temperature?.qualityControl?.trimmingCharacters(in: .whitespaces).uppercased()
        return NearbyStationReading(stationID: stationID, observedAt: time,
                                    temperatureC: isCelsius ? temperature?.value : nil,
                                    qualityControl: (flag?.isEmpty ?? true) ? nil : flag)
    }

    // MARK: Rules 2 to 6

    /// The official station's temperature at one time. Its own type: built from the official readings for
    /// comparison only, and nothing here hands a nearby reading back the other way.
    public struct OfficialSample: Hashable, Sendable {
        public var time: Date
        public var temperatureC: Double

        public init(time: Date, temperatureC: Double) {
            self.time = time
            self.temperatureC = temperatureC
        }
    }

    public struct Input: Hashable, Sendable {
        public var candidate: NearbyStationCandidate
        /// Nil when the station's latest report could not be fetched or read.
        public var reading: NearbyStationReading?
        /// The station's earlier temperatures, in any order.
        public var history: [NearbyStationSample]

        public init(candidate: NearbyStationCandidate, reading: NearbyStationReading?,
                    history: [NearbyStationSample] = []) {
            self.candidate = candidate
            self.reading = reading
            self.history = history
        }
    }

    public struct Verdict: Hashable, Sendable {
        public var candidate: NearbyStationCandidate
        public var reading: NearbyStationReading?
        public var ageSec: Double?
        public var status: NearbyStationQCStatus
        public var rejection: NearbyStationRejection?
        /// 1 at full weight, less for a `C` flag or an older reading, 0 when rejected.
        public var weight: Double
        /// The reading minus the official one. Nil without either.
        public var differenceC: Double?
    }

    public struct Consensus: Hashable, Sendable {
        /// The median of the survivors, held within `maxConsensusGapC` of the official reading.
        public var temperatureC: Double
        /// The same before it was held there.
        public var medianC: Double
        public var survivors: Int
    }

    public struct Outcome: Hashable, Sendable {
        public var verdicts: [Verdict]
        /// Nil with fewer than `minSurvivors` survivors, or with no official reading to check them against.
        public var consensus: Consensus?
        /// The official temperature the stations were compared with.
        public var officialTemperatureC: Double?
        public var officialAgeSec: Double?
    }

    /// Runs rules 2 to 6 over one round of reports.
    ///
    /// - Parameters:
    ///   - official: the official station's recent temperatures, in any order. The newest at most
    ///     `maxOfficialAge` old is what the others are compared with; the older ones say how far the official
    ///     station moved, for the step and stuck checks.
    public static func evaluate(_ inputs: [Input], official: [OfficialSample], now: Date) -> Outcome {
        let officialSeries = official.filter { $0.temperatureC.isFinite && $0.time <= now.addingTimeInterval(maxFutureSkew) }
            .sorted { $0.time < $1.time }
        let officialNow = officialSeries.last.flatMap { now.timeIntervalSince($0.time) <= maxOfficialAge ? $0 : nil }

        var verdicts = inputs.map { input -> Verdict in
            var verdict = Verdict(candidate: input.candidate, reading: input.reading, ageSec: nil, status: .rejected,
                                  rejection: nil, weight: 0, differenceC: nil)
            guard let reading = input.reading else { verdict.rejection = .noReport; return verdict }
            let age = now.timeIntervalSince(reading.observedAt)
            verdict.ageSec = age
            guard let temperature = reading.temperatureC else { verdict.rejection = .noTemperature; return verdict }
            if let officialNow { verdict.differenceC = temperature - officialNow.temperatureC }
            // Rule 2: age.
            guard age >= -maxFutureSkew else { verdict.rejection = .future; return verdict }
            guard age <= maxAge else { verdict.rejection = .stale; return verdict }
            // Rule 3: the flag. An unflagged reading goes on, and is settled by the buddy check.
            let flag = reading.qualityControl?.uppercased() ?? ""
            guard !rejectedFlags.contains(flag) else { verdict.rejection = .flagged; return verdict }
            // Rule 4: range, then step.
            guard plausibleC.contains(temperature) else { verdict.rejection = .outOfRange; return verdict }
            if isStep(reading: reading, temperature: temperature, history: input.history, official: officialSeries) {
                verdict.rejection = .step
                return verdict
            }
            // Rule 5: stuck.
            if isStuck(reading: reading, temperature: temperature, history: input.history, official: officialSeries) {
                verdict.rejection = .stuck
                return verdict
            }
            verdict.weight = ageWeight(age) * (halfWeightFlags.contains(flag) ? 0.5 : 1)
            verdict.status = verdict.weight < 1 ? .reduced : .accepted
            return verdict
        }

        // Rule 6: the buddy check, on each station's difference from the official reading.
        let standing = verdicts.indices.filter { verdicts[$0].status != .rejected && verdicts[$0].differenceC != nil }
        var checked = false
        if officialNow != nil, standing.count >= minSurvivors {
            checked = true
            let differences = standing.compactMap { verdicts[$0].differenceC }
            let middle = median(differences)
            let spread = median(differences.map { abs($0 - middle) })
            let limit = max(buddyMADScale * spread, buddyFloorC)
            for index in standing where abs((verdicts[index].differenceC ?? 0) - middle) > limit {
                reject(&verdicts[index], .buddy)
            }
        }
        var survivors = verdicts.indices.filter { verdicts[$0].status != .rejected }
        let consensusHolds = checked && survivors.count >= minSurvivors
        // An unflagged reading counts only as part of a consensus that held.
        if !consensusHolds {
            for index in survivors where !isFlagged(verdicts[index].reading) { reject(&verdicts[index], .unverified) }
            survivors = verdicts.indices.filter { verdicts[$0].status != .rejected }
        }

        var consensus: Consensus?
        if consensusHolds, let officialNow {
            let values = survivors.compactMap { index in
                verdicts[index].reading?.temperatureC.map { (value: $0, weight: verdicts[index].weight) }
            }
            if let middle = weightedMedian(values) {
                let low = officialNow.temperatureC - maxConsensusGapC, high = officialNow.temperatureC + maxConsensusGapC
                consensus = Consensus(temperatureC: min(max(middle, low), high), medianC: middle, survivors: survivors.count)
            }
        }
        return Outcome(verdicts: verdicts, consensus: consensus, officialTemperatureC: officialNow?.temperatureC,
                       officialAgeSec: officialNow.map { now.timeIntervalSince($0.time) })
    }

    private static func reject(_ verdict: inout Verdict, _ reason: NearbyStationRejection) {
        verdict.status = .rejected
        verdict.rejection = reason
        verdict.weight = 0
    }

    /// True for a reading whose flag vouches for it (`V`, `S`, `C`). `Z`, no flag and any other letter don't.
    static func isFlagged(_ reading: NearbyStationReading?) -> Bool {
        let flag = reading?.qualityControl?.uppercased() ?? ""
        return fullWeightFlags.contains(flag) || halfWeightFlags.contains(flag)
    }

    /// Rule 2: 1 up to 30 minutes, falling in a line to 0.5 at 60. Past that the reading is rejected.
    public static func ageWeight(_ age: TimeInterval) -> Double {
        guard age > fullWeightAge else { return 1 }
        let late = min(1, (age - fullWeightAge) / (maxAge - fullWeightAge))
        return 1 - 0.5 * late
    }

    /// The official temperature nearest `time`, when a sample is within `officialMatch` of it.
    static func officialTemperature(at time: Date, in official: [OfficialSample]) -> Double? {
        official.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
            .flatMap { abs($0.time.timeIntervalSince(time)) <= officialMatch ? $0.temperatureC : nil }
    }

    /// Rule 4: more than 8 °C an hour since the station's last earlier report, unless the official station
    /// moved at least half as far over the same stretch. With no official samples there, nothing excuses it.
    static func isStep(reading: NearbyStationReading, temperature: Double, history: [NearbyStationSample],
                       official: [OfficialSample]) -> Bool {
        let earlier = history.filter {
            let span = reading.observedAt.timeIntervalSince($0.time)
            return span >= stepMinSpan && span <= stepMaxSpan && $0.temperatureC.isFinite
        }
        guard let previous = earlier.max(by: { $0.time < $1.time }) else { return false }
        let hours = max(1, reading.observedAt.timeIntervalSince(previous.time) / 3600)
        let change = abs(temperature - previous.temperatureC)
        guard change > maxStepCPerHour * hours else { return false }
        if let then = officialTemperature(at: previous.time, in: official),
           let after = officialTemperature(at: reading.observedAt, in: official), abs(after - then) >= change / 2 {
            return false
        }
        return true
    }

    /// Rule 5: every report of the last 3 hours shows the same value, the run goes back at least that far, and
    /// the official station moved 1.5 °C or more meanwhile. Repeats alone prove nothing: the official feed
    /// itself repeats for hours on a still night.
    static func isStuck(reading: NearbyStationReading, temperature: Double, history: [NearbyStationSample],
                        official: [OfficialSample]) -> Bool {
        let earlier = history.filter { $0.time < reading.observedAt }.sorted { $0.time > $1.time }
        var runStart = reading.observedAt
        for sample in earlier {
            guard abs(sample.temperatureC - temperature) <= sameValueC else { break }
            runStart = sample.time
        }
        guard reading.observedAt.timeIntervalSince(runStart) >= stuckSpan else { return false }
        let meanwhile = official.filter { $0.time >= runStart && $0.time <= reading.observedAt }.map(\.temperatureC)
        guard let high = meanwhile.max(), let low = meanwhile.min() else { return false }
        return high - low >= stuckOfficialMoveC
    }

    /// The middle value, or the mean of the two middle ones. 0 for an empty list.
    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    /// The value at which half the weight lies on each side. Equal weights give the plain median, and a
    /// split that falls exactly between two values gives their midpoint. Never a mean of them all.
    static func weightedMedian(_ values: [(value: Double, weight: Double)]) -> Double? {
        let sorted = values.filter { $0.weight > 0 && $0.value.isFinite }.sorted { $0.value < $1.value }
        let total = sorted.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var running = 0.0
        for (index, entry) in sorted.enumerated() {
            running += entry.weight
            if abs(running - total / 2) <= 1e-9 * total, index + 1 < sorted.count {
                return (entry.value + sorted[index + 1].value) / 2
            }
            if running > total / 2 { return entry.value }
        }
        return sorted.last?.value
    }
}
