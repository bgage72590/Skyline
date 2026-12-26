import Foundation

/// Learns, per city, how long the observation anchor is worth keeping (temperature review, T1).
///
/// The anchor assumes a forecast's error fades as `exp(-lead / 6 h)` and stops at 12 hours. That held on
/// average and not everywhere: San Francisco got slightly worse at 4 to 12 hours. So each city measures it.
/// When a report is anchored, the hours ahead are written down as they stood before the anchor. When the
/// station later reports those hours, the error each one had is compared with the anchor that was in hand:
/// the share of the anchor that was still there, `Σ(anchor × error) / Σ(anchor²)`, is the weight that would
/// have been right at that lead.
///
/// Three bands of lead keep that share as decayed sums. From them a city gets its own decay, and a horizon
/// that stops at 6 or 3 hours when the later bands show the anchor no longer helps. A city with too little
/// measured keeps the defaults exactly.
public enum ObservationAnchorDecay {
    /// Upper edges of the lead bands, in hours: up to 3, up to 6, up to 12.
    public static let bandEdgesHours: [Double] = [3, 6, 12]
    /// The lead each band's share is read at: the mean lead of the hours that fall in it, which are an hour
    /// apart and start anywhere in the first hour.
    static let bandCentresHours: [Double] = [1.5, 4.5, 9]
    /// Each new sample leaves this much of the older ones: about the last 1,000 count.
    static let memory = 0.999
    /// A band says nothing until it has this many samples.
    public static let minSamples = 150.0
    /// The default counts as this many samples, so a band moves away from it slowly.
    static let priorSamples = 100.0
    /// A band whose share is below this isn't worth anchoring.
    static let minUsefulShare = 0.05
    static let decayRangeHours: ClosedRange<Double> = 2...12
    /// An anchor smaller than this teaches nothing about how it fades (°C).
    static let minAnchorC = 0.25

    /// Decayed sums for one band of lead.
    public struct Band: Codable, Hashable, Sendable {
        /// Σ anchor × error, where error is the un-anchored displayed forecast minus the reading.
        public var sae = 0.0
        /// Σ anchor².
        public var saa = 0.0
        public var n = 0.0

        public init(sae: Double = 0, saa: Double = 0, n: Double = 0) {
            self.sae = sae
            self.saa = saa
            self.n = n
        }

        mutating func add(anchor: Double, error: Double) {
            sae = sae * memory + anchor * error
            saa = saa * memory + anchor * anchor
            n = n * memory + 1
        }

        /// The measured share pulled toward the default by `priorSamples`. Nil until there is enough.
        func share(defaultShare: Double) -> Double? {
            guard n >= minSamples, saa > 1e-9 else { return nil }
            return (n * (sae / saa) + priorSamples * defaultShare) / (n + priorSamples)
        }
    }

    static func band(leadHours: Double) -> Int? {
        guard leadHours > 0 else { return nil }
        return bandEdgesHours.firstIndex { leadHours <= $0 }
    }

    /// A city's decay and horizon from its three bands.
    ///
    /// The horizon stops before the first band that has been measured and whose share is too small: below
    /// `minUsefulShare`, or less than half of what the decay fitted so far would apply there, which is the
    /// point where anchoring an hour makes it worse. The decay is fitted to the bands that are kept.
    public static func parameters(bands: [Band]) -> ObservationAnchor.Parameters {
        let standard = ObservationAnchor.Parameters.standard
        guard bands.count == bandEdgesHours.count else { return standard }
        var decays: [(hours: Double, weight: Double)] = []
        func fitted() -> Double {
            let total = decays.reduce(0) { $0 + $1.weight }
            guard total > 0 else { return standard.decayHours }
            let mean = decays.reduce(0) { $0 + $1.hours * $1.weight } / total
            return min(max(mean, decayRangeHours.lowerBound), decayRangeHours.upperBound)
        }
        var horizon = bandEdgesHours[0]
        for (index, band) in bands.enumerated() {
            let centre = bandCentresHours[index]
            if let share = band.share(defaultShare: exp(-centre / standard.decayHours)) {
                // The nearest band is always anchored: the reading is at most 90 minutes old there.
                if index > 0, share < max(minUsefulShare, 0.5 * exp(-centre / fitted())) { break }
                decays.append((-centre / log(min(max(share, 0.05), 0.95)), band.n))
            }
            horizon = bandEdgesHours[index]
        }
        guard !decays.isEmpty || horizon != standard.maxLeadHours else { return standard }
        return ObservationAnchor.Parameters(decayHours: fitted(), maxLeadHours: horizon)
    }
}

/// Keeps each city's bands and the anchored reports still waiting for their hours to be observed.
///
/// One small file, `observation-anchor.json`, beside the verification log. Not synced, never read by
/// scoring, the weights or the bias correction, and nothing here reaches the network.
public actor ObservationAnchorDecayStore {
    /// The app's. It keeps nothing on disk in a unit test.
    public static let shared = ObservationAnchorDecayStore(
        directory: RRFSBackfill.automaticallyFetch ? ObservationAnchorDecayStore.defaultDirectory() : nil)

    public static let fileName = "observation-anchor.json"
    /// One anchored report per city in this long is written down.
    public static let issueSpacing: TimeInterval = 3600
    /// A report still waiting after this long is dropped: the station never reported its hours.
    static let issueMaxAge: TimeInterval = 36 * 3600
    static let maxIssuesPerCity = 16
    static let maxPlaces = 256
    /// Hours ahead written down per report: through the 12-hour band, whatever the city's own horizon.
    static let hoursAhead = 12

    /// `…/verification/anchor`.
    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return SkylineIdentity.verificationDirectory(identity: SkylineIdentity.bundleID, base: base)
            .appendingPathComponent("anchor", isDirectory: true)
    }

    /// One anchored report: the anchor in hand and the hours ahead as they were shown before it.
    struct Issue: Codable, Hashable {
        var issued: Date
        var anchorC: Double
        /// The first hour in `temps`. The rest follow an hour apart.
        var first: Date
        var temps: [Double]
        /// How many of `temps` have been looked at.
        var done = 0
    }

    struct City: Codable, Hashable {
        var bands = [ObservationAnchorDecay.Band](repeating: .init(), count: ObservationAnchorDecay.bandEdgesHours.count)
        var issues: [Issue] = []
        var updated = Date.distantPast
    }

    private let directory: URL?
    private var cities: [String: City] = [:]
    private var loaded = false

    /// - Parameter directory: nil keeps everything in memory.
    public init(directory: URL?) {
        self.directory = directory
    }

    /// The city's decay and horizon, after scoring any waiting hours that `readings` now cover.
    public func parameters(for key: String, resolvingWith readings: [OfficialReading] = [],
                           now: Date) -> ObservationAnchor.Parameters {
        load()
        if resolve(key, readings: readings, now: now) { save() }
        return ObservationAnchorDecay.parameters(bands: cities[key]?.bands ?? [])
    }

    /// Writes down an anchored report, unless this city has one from the last hour.
    /// - Parameter unanchored: the displayed hours before the anchor moved them.
    public func note(key: String, issued: Date, anchorC: Double, unanchored: [HourlyForecast]) {
        guard anchorC.isFinite, abs(anchorC) >= ObservationAnchorDecay.minAnchorC else { return }
        load()
        var city = cities[key] ?? City()
        if let last = city.issues.last, issued.timeIntervalSince(last.issued) < Self.issueSpacing,
           issued >= last.issued { return }
        // The run of whole hours that starts with the first one after the clock.
        var temps: [Double] = []
        var first: Date?
        for hour in unanchored.sorted(by: { $0.time < $1.time }) where hour.time > issued {
            let expected = first.map { $0.addingTimeInterval(Double(temps.count) * 3600) } ?? hour.time
            guard hour.time == expected, hour.temperature.isFinite, temps.count < Self.hoursAhead else { break }
            if first == nil { first = hour.time }
            temps.append(hour.temperature)
        }
        guard let first, !temps.isEmpty else { return }
        city.issues.append(Issue(issued: issued, anchorC: anchorC, first: first, temps: temps))
        if city.issues.count > Self.maxIssuesPerCity { city.issues.removeFirst(city.issues.count - Self.maxIssuesPerCity) }
        city.updated = issued
        cities[key] = city
        trim()
        save()
    }

    /// Scores the waiting hours a reading now exists for. An hour the station has passed without a reading
    /// near it (`ObservationAggregator.instantTolerance`) is skipped.
    private func resolve(_ key: String, readings: [OfficialReading], now: Date) -> Bool {
        guard var city = cities[key], !city.issues.isEmpty else { return false }
        let tolerance = ObservationAggregator.instantTolerance
        let newest = readings.map(\.time).max()
        var changed = false
        for index in city.issues.indices {
            var issue = city.issues[index]
            while issue.done < issue.temps.count, let newest {
                let valid = issue.first.addingTimeInterval(Double(issue.done) * 3600)
                // Not until the readings run past the hour: a later one may be nearer to it.
                guard newest >= valid.addingTimeInterval(tolerance) else { break }
                let near = readings.filter { abs($0.time.timeIntervalSince(valid)) <= tolerance }
                    .min { abs($0.time.timeIntervalSince(valid)) < abs($1.time.timeIntervalSince(valid)) }
                let lead = valid.timeIntervalSince(issue.issued) / 3600
                if let near, ObservationAnchor.isPlausible(near.temperatureC),
                   let band = ObservationAnchorDecay.band(leadHours: lead) {
                    city.bands[band].add(anchor: issue.anchorC, error: issue.temps[issue.done] - near.temperatureC)
                }
                issue.done += 1
                changed = true
            }
            city.issues[index] = issue
        }
        let before = city.issues.count
        city.issues.removeAll { $0.done >= $0.temps.count || now.timeIntervalSince($0.issued) > Self.issueMaxAge }
        changed = changed || city.issues.count != before
        if changed {
            city.updated = now
            cities[key] = city
        }
        return changed
    }

    /// Forgets every city's measured decay and the reports waiting to be scored, and deletes the file
    /// ("Reset Accuracy Data"). Every city is back on the default decay and horizon.
    public func reset() {
        loaded = true
        cities = [:]
        if let directory {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.fileName))
        }
    }

    /// Past `maxPlaces`, the cities touched longest ago go.
    private func trim() {
        guard cities.count > Self.maxPlaces else { return }
        let newest = cities.sorted { $0.value.updated > $1.value.updated }.prefix(Self.maxPlaces / 2)
        cities = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }

    // MARK: Tests

    func bands(for key: String) -> [ObservationAnchorDecay.Band] {
        load()
        return cities[key]?.bands ?? []
    }

    func waitingIssues(for key: String) -> Int {
        load()
        return cities[key]?.issues.count ?? 0
    }

    func seed(bands: [ObservationAnchorDecay.Band], key: String) {
        load()
        cities[key, default: City()].bands = bands
    }

    // MARK: The file

    private struct File: Codable {
        var version = 1
        var cities: [String: City]
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let directory,
              let data = try? Data(contentsOf: directory.appendingPathComponent(Self.fileName)) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let file = try? decoder.decode(File.self, from: data), file.version == 1 { cities = file.cities }
    }

    private func save() {
        guard let directory else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(File(cities: cities)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }
}
