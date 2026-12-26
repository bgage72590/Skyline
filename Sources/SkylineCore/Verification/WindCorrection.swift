import Foundation

/// A learned scale for the wind that is shown (audit item 8).
///
/// Every checked forecast hour already holds the blend's wind and the wind the city's station measured, and
/// nothing used the pair: the weights learn from temperature and rain alone. An airport anemometer and a
/// model's 10-metre wind differ in a steady way from city to city, so the same pairs give a factor per lead
/// time, the measured wind over the forecast one.
///
/// Held to the rules the temperature and rain learning follow:
/// * display only. It is applied after the raw blend has been copied for measurement, so the pairs it learns
///   from are always the uncorrected blend and it can't feed on itself;
/// * bounded: a factor stays inside `factorRange`, is pulled toward 1 by `priorHours`, and moves at most
///   `maxStepPerDay` a day;
/// * a lead needs `minHours` checked hours over `minDays` days before it has a factor at all;
/// * held out: each of the last days is graded with a fit that saw only the days before it, and the scale is
///   shown only while that grade says it cut the error. When it stops helping it is switched off;
/// * a station that doesn't stand where the city does teaches nothing (the caller checks the siting rule);
/// * "Reset Accuracy Data" clears it, and `-SkylineWindCorrection NO` switches it off.
public enum WindCorrection {
    public static let defaultsKey = "SkylineWindCorrection"

    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        DefaultsFlag.value(defaults, defaultsKey, default: true)
    }

    /// The most a factor may change the wind: 30% either way.
    public static let factorRange: ClosedRange<Double> = 0.7...1.3
    /// Checked hours (distinct valid hours) a lead needs before it has a factor.
    public static let minHours = 72
    /// Distinct local days those hours have to come from. Hours of one afternoon are one sample of weather.
    public static let minDays = 5
    /// A factor of 1 counts as this many hours, so a lead with little data stays near it.
    static let priorHours = 36.0
    /// The days graded, newest first, and how many of them a verdict needs.
    public static let heldOutWindow = 14
    public static let heldOutMinDays = 7
    /// The cut in mean absolute error (km/h) on the held-out days that switches the scale on.
    public static let onGainKmh = 0.2
    /// Once on, it stays on while it still helps at all.
    static let stayGainKmh = 0.0
    /// The most a factor moves in one local day.
    public static let maxStepPerDay = 0.05
    static let plausibleKmh: ClosedRange<Double> = 0...250
    /// A place whose forecast wind averages less than this has no ratio worth taking (km/h).
    static let minMeanForecastKmh = 2.0

    public enum Phase: String, Codable, Sendable {
        case collecting, on, paused
    }

    /// One factor per lead bucket. A missing bucket is 1.
    public struct Factors: Codable, Hashable, Sendable {
        /// Keyed by `LeadBucket.rawValue`.
        public var byLead: [String: Double]

        public init(byLead: [String: Double] = [:]) { self.byLead = byLead }

        public static let identity = Factors()

        public init(_ factors: [LeadBucket: Double]) {
            byLead = Dictionary(uniqueKeysWithValues: factors.map { ($0.key.rawValue, $0.value) })
        }

        public func factor(for bucket: LeadBucket) -> Double {
            guard let value = byLead[bucket.rawValue], value.isFinite else { return 1 }
            return min(max(value, WindCorrection.factorRange.lowerBound), WindCorrection.factorRange.upperBound)
        }

        /// The factor at a lead time: each bucket's own at its middle, and a straight line between two
        /// middles, so the wind doesn't step where one bucket ends and the next begins.
        public func factor(leadHours: Double) -> Double {
            let lead = leadHours.isFinite ? max(0, leadHours) : 0
            let points = WindCorrection.bucketCentres.map { (hours: $0.hours, value: factor(for: $0.bucket)) }
            guard let first = points.first, let last = points.last else { return 1 }
            if lead <= first.hours { return first.value }
            if lead >= last.hours { return last.value }
            for (a, b) in zip(points, points.dropFirst()) where lead <= b.hours {
                let share = (lead - a.hours) / (b.hours - a.hours)
                return a.value + (b.value - a.value) * share
            }
            return last.value
        }

        public var isIdentity: Bool {
            LeadBucket.allCases.allSatisfy { abs(factor(for: $0) - 1) < 1e-9 }
        }
    }

    /// The middle of each lead bucket, in hours. Day 3+ is read at its third day.
    static let bucketCentres: [(bucket: LeadBucket, hours: Double)] = [
        (.h0to6, 3), (.h6to24, 15), (.day2, 36), (.day3plus, 60),
    ]

    /// What the pairs say today.
    public struct Assessment: Hashable, Sendable {
        /// The fit from every local day before today. Identity where a lead has too little.
        public var fit: Factors
        public var fitOK: Bool
        /// Distinct checked hours behind the fit, over all leads.
        public var trainHours: Int
        /// Held-out days graded, of the last `heldOutWindow`.
        public var gradedDays: Int
        /// Mean absolute wind error on those days (km/h), uncorrected and with that day's fit.
        public var meanRaw: Double
        public var meanCorrected: Double

        /// The cut in mean absolute error (km/h). Positive = the scale helped.
        public var gain: Double { meanRaw - meanCorrected }
    }

    /// One city's saved state.
    public struct Entry: Codable, Hashable, Sendable {
        public var loc: String
        /// What is applied while `phase` is `.on`.
        public var factors: Factors
        /// The city-local day the factors last moved.
        public var appliedOn: String
        public var phase: Phase
        public var heldOutDays: Int
        public var heldOutRawMAE: Double?
        public var heldOutCorrectedMAE: Double?
        public var trainHours: Int
    }

    // MARK: Fitting

    struct Row {
        var valid: Date
        var day: Date
        var bucket: LeadBucket
        var lead: Double
        var forecast: Double
        var observed: Double
        /// One over the rows of this valid hour in this bucket: an hour is forecast at several leads and it
        /// blew as it blew, so its rows share one weight.
        var share: Double
    }

    /// Running sums for one lead bucket.
    struct Sums {
        var forecast = 0.0
        var observed = 0.0
        var hours = 0.0
        var days: Set<Date> = []

        mutating func add(_ row: Row) {
            forecast += row.share * row.forecast
            observed += row.share * row.observed
            hours += row.share
            days.insert(row.day)
        }

        /// Measured over forecast, pulled toward 1 by `priorHours` and held inside `factorRange`.
        var factor: Double? {
            guard hours >= Double(WindCorrection.minHours) - 1e-6, days.count >= WindCorrection.minDays,
                  forecast > 0 else { return nil }
            let mean = forecast / hours
            guard mean >= WindCorrection.minMeanForecastKmh else { return nil }
            let prior = WindCorrection.priorHours * mean
            let raw = (observed + prior) / (forecast + prior)
            guard raw.isFinite else { return nil }
            return min(max(raw, WindCorrection.factorRange.lowerBound), WindCorrection.factorRange.upperBound)
        }
    }

    /// The blend's wind against the measured one, for every checked hour that has both.
    static func rows(_ records: [VerifiedRecord], timeZone: TimeZone) -> [Row] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var dayOf: [Date: Date] = [:]
        var counts: [Date: [LeadBucket: Int]] = [:]
        var rows: [Row] = []
        rows.reserveCapacity(records.count)
        for record in records {
            guard let forecast = record.r.values(.blend)?.w, let observed = record.o.w,
                  forecast.isFinite, observed.isFinite,
                  plausibleKmh.contains(forecast), plausibleKmh.contains(observed) else { continue }
            let lead = record.r.leadHours
            guard lead.isFinite, lead >= 0 else { continue }
            let valid = record.r.valid
            let day = dayOf[valid] ?? calendar.startOfDay(for: valid)
            dayOf[valid] = day
            let bucket = LeadBucket(leadHours: lead)
            counts[valid, default: [:]][bucket, default: 0] += 1
            rows.append(Row(valid: valid, day: day, bucket: bucket, lead: lead, forecast: forecast,
                            observed: observed, share: 1))
        }
        for index in rows.indices {
            let count = counts[rows[index].valid]?[rows[index].bucket] ?? 1
            rows[index].share = 1 / Double(max(1, count))
        }
        return rows
    }

    static func factors(_ sums: [LeadBucket: Sums]) -> Factors {
        var fitted: [LeadBucket: Double] = [:]
        for (bucket, sum) in sums {
            if let factor = sum.factor { fitted[bucket] = factor }
        }
        return Factors(fitted)
    }

    /// Fits today's factors and grades the last days, each with a fit that saw only the days before it.
    ///
    /// One pass over the days, oldest first: a day is graded with the sums so far and then added to them.
    public static func assess(records: [VerifiedRecord], timeZone: TimeZone, now: Date) -> Assessment {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        var byDay: [Date: [Row]] = [:]
        for row in rows(records, timeZone: timeZone) where row.day < today {
            byDay[row.day, default: []].append(row)
        }
        let days = byDay.keys.sorted()
        let window = Set(days.suffix(heldOutWindow))
        var sums: [LeadBucket: Sums] = [:]
        var graded = 0
        var weight = 0.0, raw = 0.0, corrected = 0.0
        for day in days {
            let dayRows = byDay[day] ?? []
            if window.contains(day) {
                let fit = factors(sums)
                if !fit.byLead.isEmpty {
                    graded += 1
                    for row in dayRows {
                        let factor = fit.factor(leadHours: row.lead)
                        weight += row.share
                        raw += row.share * abs(row.forecast - row.observed)
                        corrected += row.share * abs(row.forecast * factor - row.observed)
                    }
                }
            }
            for row in dayRows { sums[row.bucket, default: Sums()].add(row) }
        }
        let fit = factors(sums)
        let hours = sums.values.reduce(0.0) { $0 + $1.hours }
        return Assessment(fit: fit, fitOK: !fit.byLead.isEmpty, trainHours: Int(hours.rounded()),
                          gradedDays: graded,
                          meanRaw: weight > 0 ? raw / weight : 0,
                          meanCorrected: weight > 0 ? corrected / weight : 0)
    }

    /// Fewer than `heldOutMinDays` graded days is collecting, even if it was on. Otherwise on when the cut
    /// clears `onGainKmh`, or it was on and still helps. A miss after on or paused is paused.
    static func nextPhase(was: Phase?, days: Int, gain: Double) -> Phase {
        if days < heldOutMinDays { return .collecting }
        if gain >= onGainKmh || (was == .on && gain > stayGainKmh) { return .on }
        if was == .on || was == .paused { return .paused }
        return .collecting
    }

    /// One day's move from `start` toward `target`: at most `maxStepPerDay` per lead.
    static func step(from start: Factors, toward target: Factors) -> Factors {
        var out: [LeadBucket: Double] = [:]
        for bucket in LeadBucket.allCases {
            let from = start.factor(for: bucket), to = target.factor(for: bucket)
            let moved = from + min(max(to - from, -maxStepPerDay), maxStepPerDay)
            if abs(moved - 1) > 1e-9 { out[bucket] = moved }
        }
        return Factors(out)
    }

    /// The entry after today's assessment. The factors move once per local day, and only while the scale is
    /// on: a city that is collecting or paused holds none.
    static func entry(key: String, previous: Entry?, assessed: Assessment, day: String) -> Entry {
        let phase = nextPhase(was: previous?.phase, days: assessed.gradedDays, gain: assessed.gain)
        var factors = Factors.identity
        if phase == .on, assessed.fitOK {
            let start = previous?.phase == .on ? (previous?.factors ?? .identity) : .identity
            factors = previous?.phase == .on && previous?.appliedOn == day ? start : step(from: start, toward: assessed.fit)
        }
        let scored = assessed.gradedDays > 0
        return Entry(loc: key, factors: factors, appliedOn: day, phase: phase, heldOutDays: assessed.gradedDays,
                     heldOutRawMAE: scored ? assessed.meanRaw : nil,
                     heldOutCorrectedMAE: scored ? assessed.meanCorrected : nil,
                     trainHours: assessed.trainHours)
    }

    // MARK: Applying

    /// Scales the displayed wind and gusts by the factor at each hour's lead, and each day's maxima by the
    /// factors of that day's hours. The gust keeps its ratio to the wind, so it is never below it.
    public static func apply(hourly: inout [HourlyForecast], daily: inout [DailyForecast], factors: Factors,
                             issued: Date, timeZone: TimeZone) {
        guard !factors.isIdentity else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var byDay: [Date: (sum: Double, n: Double)] = [:]
        for index in hourly.indices {
            let lead = hourly[index].time.timeIntervalSince(issued) / 3600
            let factor = factors.factor(leadHours: lead)
            if let wind = hourly[index].windSpeed { hourly[index].windSpeed = scaled(wind, by: factor) }
            if let gust = hourly[index].windGust { hourly[index].windGust = scaled(gust, by: factor) }
            // The day's maxima are about the hours still to come.
            if lead > -1 {
                let day = calendar.startOfDay(for: hourly[index].time)
                let was = byDay[day] ?? (0, 0)
                byDay[day] = (was.sum + factor, was.n + 1)
            }
        }
        for index in daily.indices {
            let day = calendar.startOfDay(for: daily[index].date)
            let factor: Double
            if let hours = byDay[day], hours.n > 0 {
                factor = hours.sum / hours.n
            } else {
                factor = factors.factor(leadHours: day.addingTimeInterval(12 * 3600).timeIntervalSince(issued) / 3600)
            }
            if let wind = daily[index].windSpeedMax { daily[index].windSpeedMax = scaled(wind, by: factor) }
            if let gust = daily[index].windGustMax { daily[index].windGustMax = scaled(gust, by: factor) }
        }
    }

    private static func scaled(_ value: Double, by factor: Double) -> Double {
        guard value.isFinite, factor.isFinite else { return value }
        return max(0, value * factor)
    }

    /// One line for the accuracy log and tests.
    static func statusLine(switchOn: Bool, entry: Entry?) -> String {
        guard switchOn else { return "off: switched off" }
        guard let entry else { return "collecting: no checked wind yet" }
        let raw = entry.heldOutRawMAE ?? 0, corrected = entry.heldOutCorrectedMAE ?? 0
        switch entry.phase {
        case .collecting:
            if entry.heldOutDays >= heldOutMinDays {
                return String(format: "off: not helping yet (wind error %.1f vs %.1f km/h)", raw, corrected)
            }
            return "collecting: \(entry.heldOutDays) of \(heldOutMinDays) held-out days"
        case .on:
            return String(format: "on · held-out wind error %.1f -> %.1f km/h (%d days)", raw, corrected, entry.heldOutDays)
        case .paused:
            return String(format: "off: worse on recent days (%.1f vs %.1f km/h)", raw, corrected)
        }
    }
}

/// `wind-correction.json`: each city's wind factors and held-out verdict. Small, not synced, and read with
/// the other small state, so the first forecast after a launch already has it.
struct WindCorrectionFile: Codable, Equatable, Sendable {
    static let fileName = "wind-correction.json"
    static let formatVersion = 1

    var version: Int = formatVersion
    var entries: [String: WindCorrection.Entry] = [:]

    /// A missing, unreadable or newer file is an empty one.
    static func load(from directory: URL) -> WindCorrectionFile {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)),
              let file = try? JSONDecoder().decode(WindCorrectionFile.self, from: data),
              file.version == formatVersion else { return WindCorrectionFile() }
        return file
    }

    func save(to directory: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }
}
