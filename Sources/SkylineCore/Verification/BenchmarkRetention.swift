import Foundation

/// Which rows of the comparison store are worth keeping. `BenchmarkStore` applies these rules; they are plain
/// functions over the rows so they can be checked without files.
///
/// Rows nothing reads any more go first, which changes no score. Only if the rest is still over the size limit does
/// the history get shorter, and then every kind of row gives up its oldest days together.
enum BenchmarkRetention {
    /// A trim for size stops at this share of the limit. Stopping just under it put the next save over it again.
    static let lowWater = 0.8
    /// Hourly correction grades the last 15 local days of a city's own forecasts, so 16 days cover any time zone.
    static let learningDays = 16
    /// Station readings pair forecasts for two days and score a day once it ends. After that they only prove the
    /// station reported on 7 different days.
    static let metarDays = 10
    /// Readings this young all stay. Older ones thin out to one per half hour (US stations report every 5 minutes).
    static let everyMetarDays = 4

    // MARK: Rows nothing reads any more

    /// True for each issue that a later one, made before the same day began, replaced: the daily scores and the
    /// daily correction read only the last issue before a day.
    static func replaced(_ issues: [DailyForecastIssue]) -> [Bool] {
        struct Day: Hashable { var loc: String; var start: Int }
        func day(_ issue: DailyForecastIssue) -> Day {
            Day(loc: issue.loc, start: Int(issue.localDay.timeIntervalSince1970.rounded()))
        }
        var last: [Day: Date] = [:]
        for issue in issues where issue.issued < issue.localDay {
            let key = day(issue)
            last[key] = max(last[key] ?? .distantPast, issue.issued)
        }
        return issues.map { issue in last[day(issue)].map { issue.issued < $0 } ?? false }
    }

    /// True for each pair the comparison doesn't read: it takes one forecast per source and hour, the last one made
    /// at least an hour ahead. Pairs a city still learns from always stay, because correction learns from every lead.
    static func replaced(_ pairs: [BenchmarkHourlyPair], learning: (BenchmarkHourlyPair) -> Bool) -> [Bool] {
        struct Hour: Hashable { var loc: String; var kind: BenchmarkForecastKind; var valid: Date }
        func hour(_ pair: BenchmarkHourlyPair) -> Hour { Hour(loc: pair.loc, kind: pair.kind, valid: pair.valid) }
        var read: [Hour: Int] = [:]
        for (i, pair) in pairs.enumerated() where pair.valid.timeIntervalSince(pair.issued) >= 3600 {
            if let current = read[hour(pair)], pairs[current].issued >= pair.issued { continue }
            read[hour(pair)] = i
        }
        return pairs.enumerated().map { i, pair in
            guard let kept = read[hour(pair)], kept != i else { return false }
            return !learning(pair)
        }
    }

    /// True for each station reading older than `everyMetarDays` that isn't the nearest to its half hour.
    static func replaced(_ metars: [MetarObservationRecord], now: Date) -> [Bool] {
        struct Slot: Hashable { var loc: String; var stationID: String; var halfHour: Int }
        func slot(_ row: MetarObservationRecord) -> (key: Slot, away: Double) {
            let halfHours = row.time.timeIntervalSince1970 / 1800
            return (Slot(loc: row.loc, stationID: row.stationID, halfHour: Int(halfHours.rounded())),
                    abs(halfHours - halfHours.rounded()))
        }
        let young = now.addingTimeInterval(-Double(everyMetarDays) * 86400)
        var nearest: [Slot: (row: Int, away: Double)] = [:]
        for (i, row) in metars.enumerated() where row.time < young && row.temperatureC != nil {
            let (key, away) = slot(row)
            if let current = nearest[key], current.away <= away { continue }
            nearest[key] = (i, away)
        }
        return metars.enumerated().map { i, row in
            guard row.time < young, let kept = nearest[slot(row).key] else { return false }
            return kept.row != i
        }
    }

    // MARK: Size

    /// One kind of row, for sharing out the size limit.
    struct Kind {
        /// How many rows are 0, 1, 2… whole days old.
        var rowsByAge: [Int]
        var bytesPerRow: Double
        /// Days its readers need. They go only when there's no room for them.
        var neededDays = 0
        /// Days that stay whatever happens.
        var leastDays = 0

        init(ages: [Int], bytesPerRow: Double, neededDays: Int = 0, leastDays: Int = 0) {
            rowsByAge = Array(repeating: 0, count: (ages.max() ?? -1) + 1)
            for age in ages { rowsByAge[age] += 1 }
            self.bytesPerRow = bytesPerRow
            self.neededDays = neededDays
            self.leastDays = leastDays
        }

        /// Days this kind keeps in a window of `window` days. Below zero the needed days shrink as well.
        func days(_ window: Int) -> Int {
            max(leastDays, window >= 0 ? max(window, neededDays) : neededDays + window)
        }

        func bytes(_ window: Int) -> Double {
            Double(rowsByAge.prefix(days(window)).reduce(0, +)) * bytesPerRow
        }
    }

    /// The longest window whose rows fit in `room` bytes, or the shortest there is.
    static func window(for kinds: [Kind], room: Double) -> Int {
        let longest = kinds.map(\.rowsByAge.count).max() ?? 0
        let shortest = -(kinds.map(\.neededDays).max() ?? 0)
        return stride(from: longest, through: shortest, by: -1).first { window in
            kinds.reduce(0) { $0 + $1.bytes(window) } <= room
        } ?? shortest
    }
}
