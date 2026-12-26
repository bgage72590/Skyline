import Foundation

/// Walk-forward replay of the per-city wind scale. Each forecast uses only observations from days before
/// the day it was issued, and the same held-out gate and daily step as the app.
public enum WindReplay {
    public struct Score: Sendable, Equatable {
        public var pairs = 0
        public var correctedPairs = 0
        public var rawError = 0.0
        public var correctedError = 0.0

        public var rawMAE: Double { pairs > 0 ? rawError / Double(pairs) : .nan }
        public var correctedMAE: Double { pairs > 0 ? correctedError / Double(pairs) : .nan }
        public var gain: Double { rawMAE - correctedMAE }

        mutating func add(forecast: Double, observed: Double, factor: Double) {
            pairs += 1
            if abs(factor - 1) > 1e-9 { correctedPairs += 1 }
            rawError += abs(forecast - observed)
            correctedError += abs(forecast * factor - observed)
        }

        mutating func merge(_ other: Score) {
            pairs += other.pairs
            correctedPairs += other.correctedPairs
            rawError += other.rawError
            correctedError += other.correctedError
        }

        func line(_ name: String) -> String {
            guard pairs > 0 else { return "\(name): no wind pairs" }
            return name + String(format: ": %d pairs, %d corrected, wind MAE %.2f -> %.2f km/h, gain %+.2f km/h",
                                 pairs, correctedPairs, rawMAE, correctedMAE, gain)
        }
    }

    public struct Summary: Sendable, Equatable {
        public var overall = Score()
        public var cities: [String: Score] = [:]
        public var leads: [LeadBucket: Score] = [:]

        public var text: String {
            var lines: [String] = ["WIND replay (days before each forecast's issue day only)"]
            lines.append(overall.line("OVERALL"))
            for lead in LeadBucket.allCases {
                if let score = leads[lead] { lines.append(score.line("lead " + lead.rawValue)) }
            }
            for (index, key) in cities.keys.sorted().enumerated() {
                if let score = cities[key] { lines.append(score.line("city \(index + 1)")) }
            }
            return lines.joined(separator: "\n")
        }
    }

    public static func evaluate(_ records: [VerifiedRecord], options: ForecastReplay.Options = .init(),
                                timeZone: TimeZone? = nil) -> Summary {
        var usable: [String: [VerifiedRecord]] = [:]
        for record in records {
            guard let forecast = record.r.values(.blend)?.w, let observed = record.o.w,
                  forecast.isFinite, observed.isFinite,
                  WindCorrection.plausibleKmh.contains(forecast), WindCorrection.plausibleKmh.contains(observed),
                  record.r.leadHours.isFinite, record.r.leadHours >= 0 else { continue }
            usable[record.r.loc, default: []].append(record)
        }
        var summary = Summary()
        for key in usable.keys.sorted() {
            let city = usable[key] ?? []
            let tz: TimeZone
            if let timeZone {
                tz = timeZone
            } else if let coordinate = AppliedTemperatureWeightStore.coordinate(fromLocationKey: key) {
                tz = AppliedTemperatureWeightStore.inferredTimeZone(for: coordinate)
            } else {
                tz = TimeZone(secondsFromGMT: 0)!
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = tz
            var byIssueDay: [Date: [VerifiedRecord]] = [:]
            for record in city {
                byIssueDay[calendar.startOfDay(for: record.r.issued), default: []].append(record)
            }
            let byValid = city.sorted { $0.r.valid < $1.r.valid }
            var previous: WindCorrection.Entry?
            var cityScore = Score()
            for day in byIssueDay.keys.sorted() {
                let cutoff = day.addingTimeInterval(-ForecastVerifier.retentionDays * 86400)
                let start = lowerBound(byValid, cutoff)
                let end = lowerBound(byValid, day)
                let history = Array(byValid[start..<max(start, end)])
                let assessed = WindCorrection.assess(records: history, timeZone: tz, now: day)
                if previous != nil || assessed.trainHours > 0 {
                    previous = WindCorrection.entry(key: key, previous: previous, assessed: assessed,
                                                    day: AppliedTemperatureWeightStore.localDayStamp(day, timeZone: tz))
                }
                let factors: WindCorrection.Factors = previous?.phase == .on ? (previous?.factors ?? .identity) : .identity
                for record in byIssueDay[day] ?? [] where options.scores(record.r.valid) {
                    guard let forecast = record.r.values(.blend)?.w, let observed = record.o.w else { continue }
                    let factor = factors.isIdentity ? 1 : factors.factor(leadHours: record.r.leadHours)
                    cityScore.add(forecast: forecast, observed: observed, factor: factor)
                    summary.leads[record.r.bucket, default: Score()].add(forecast: forecast, observed: observed, factor: factor)
                }
            }
            if cityScore.pairs > 0 {
                summary.cities[key] = cityScore
                summary.overall.merge(cityScore)
            }
        }
        return summary
    }

    private static func lowerBound(_ records: [VerifiedRecord], _ date: Date) -> Int {
        var low = 0
        var high = records.count
        while low < high {
            let mid = low + (high - low) / 2
            if records[mid].r.valid < date { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
