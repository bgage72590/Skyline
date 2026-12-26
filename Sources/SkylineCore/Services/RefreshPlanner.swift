import Foundation

/// Pure refresh planning: city roles, due lists, stagger spacing, ⌘R targets, and the daily-limit
/// retry owner. Roles are computed per call and never stored on `WeatherLocation`.
public enum RefreshPlanner {
    public enum Role: Equatable, Sendable {
        /// Viewed ∪ menu-bar ∪ notify cities: 10-min OM TTL (or notify-reuse while hidden).
        case freshCadence
        /// Everyone else: `WeatherService.TTL.background`.
        case background
    }

    public struct Due: Equatable, Sendable {
        /// Fresh-cadence cities due now (loaded directly).
        public var fresh: [String]
        /// Background cities due by TTL or issuance (append to the store's stagger queue).
        public var background: [String]

        public init(fresh: [String] = [], background: [String] = []) {
            self.fresh = fresh; self.background = background
        }
    }

    // MARK: The refresh loop's pace

    /// Minutes between the refresh loop's wake-ups. With the window closed only the menu bar is left, and the
    /// loop slows to twice the setting, at least 30 min. Alert and rain notifications keep the normal pace
    /// (a 30-min gap would miss "rain in 20 min").
    public static func loopMinutes(refreshMinutes: Int, windowOpen: Bool, notifying: Bool) -> Int {
        windowOpen || notifying ? refreshMinutes : max(refreshMinutes * 2, 30)
    }

    /// How old a forecast a refresh of a fresh-cadence city keeps (`WeatherService` picks its cache lifetime by the
    /// same rule). A city that notifies while the window is hidden is loaded mostly for its warnings.
    public static func forecastReuse(windowVisible: Bool, isNotifyCity: Bool) -> TimeInterval {
        !windowVisible && isNotifyCity ? WeatherService.TTL.notifyReuseHidden : WeatherService.TTL.forecast
    }

    /// Minimum gap between background network refreshes (≥15 s + per-city jitter).
    public static let staggerBase: TimeInterval = 15

    public static func staggerDelay(for id: String) -> TimeInterval {
        staggerBase + FetchRetryPolicy.jitter(for: id)
    }

    /// Spacing across hide / wake / restart: never fire sooner than `staggerDelay` after the last dequeue.
    public static func nextDequeueDelay(lastDequeueAt: Date?, now: Date, id: String) -> TimeInterval {
        guard let last = lastDequeueAt else { return 0 }
        return max(0, last.addingTimeInterval(staggerDelay(for: id)).timeIntervalSince(now))
    }

    /// Skip ids already queued or currently loading (in-flight dedupe).
    public static func shouldEnqueue(id: String, queued: Set<String>, loading: Set<String>) -> Bool {
        !queued.contains(id) && !loading.contains(id)
    }

    /// Fresh-cadence = viewed ∪ menu-bar ∪ notify (when notifications are on). Everyone else is background.
    public static func role(for id: String, viewedID: String?, menuBarID: String?,
                            notifyIDs: Set<String>) -> Role {
        if id == viewedID || id == menuBarID || notifyIDs.contains(id) { return .freshCadence }
        return .background
    }

    public static func roles(cities: [WeatherLocation], viewedID: String?, menuBarID: String?,
                             notifyIDs: Set<String>) -> [String: Role] {
        Dictionary(uniqueKeysWithValues: cities.map {
            ($0.id, role(for: $0.id, viewedID: viewedID, menuBarID: menuBarID, notifyIDs: notifyIDs))
        })
    }

    /// Age of the Open-Meteo pair a report shows; nil = it shows none, so the city is due.
    /// A stand-in (NWS or MET Norway alone) is always due. The launch warm-up makes one for every city with
    /// nothing recent on disk, and counting the stand-in's own data (seconds old) as the pair kept other
    /// cities on it until `TTL.background` had passed, 3 h later. Now it stays only until the stagger queue
    /// reaches the city, or Open-Meteo answers again.
    public static func pairAge(of report: WeatherReport, now: Date) -> TimeInterval? {
        switch report.forecastMode {
        case .nwsOnly, .metNorwayOnly: return nil
        case .blend, nil: return now.timeIntervalSince(report.forecastAsOf ?? report.dataAsOf)
        }
    }

    /// Cities whose OM pair is due. `pairAges[id]` = age of the pair; nil = no pair.
    /// Background TTL-due applies whether the window is visible or hidden (Decision 2).
    /// Issuance-only due only when `windowVisible` (store only sets wantsIssuance then).
    /// While hidden, a city that notifies is due every time: the service reuses its forecast for `notifyReuseHidden`
    /// and only asks for warnings. Waiting for the forecast to age left a new warning unseen for up to 30 minutes.
    public static func due(now: Date = Date(),
                           cities: [WeatherLocation],
                           pairAges: [String: TimeInterval],
                           roles: [String: Role],
                           wantsIssuance: [String: Bool] = [:],
                           forecastTTL: TimeInterval = WeatherService.TTL.forecast,
                           backgroundTTL: TimeInterval = WeatherService.TTL.effectiveBackground(),
                           windowVisible: Bool = true,
                           notifyIDs: Set<String> = []) -> Due {
        var fresh: [String] = []
        var background: [String] = []
        var seen = Set<String>()
        for city in cities {
            let id = city.id
            guard seen.insert(id).inserted else { continue }
            let role = roles[id] ?? .background
            let age = pairAges[id]
            switch role {
            case .freshCadence:
                if !windowVisible && notifyIDs.contains(id) || age == nil || age! >= forecastTTL { fresh.append(id) }
            case .background:
                let ttlDue = age == nil || age! >= backgroundTTL
                let issueDue = windowVisible && wantsIssuance[id] == true
                if ttlDue || issueDue { background.append(id) }
            }
        }
        return Due(fresh: fresh, background: background)
    }

    /// Re-check at dequeue: still due under current ages / role / window / daily-limit.
    public static func stillDue(id: String,
                                pairAge: TimeInterval?,
                                role: Role,
                                wantsIssuance: Bool,
                                windowVisible: Bool,
                                dailyLimited: Bool,
                                forecastTTL: TimeInterval = WeatherService.TTL.forecast,
                                backgroundTTL: TimeInterval = WeatherService.TTL.effectiveBackground(),
                                isNotify: Bool = false) -> Bool {
        _ = id
        if dailyLimited, role == .background { return false }
        switch role {
        case .freshCadence:
            return !windowVisible && isNotify || pairAge == nil || pairAge! >= forecastTTL
        case .background:
            let ttlDue = pairAge == nil || pairAge! >= backgroundTTL
            let issueDue = windowVisible && wantsIssuance
            return ttlDue || issueDue
        }
    }

    /// On hide: keep queue entries still due under hidden rules (no report or TTL-due).
    /// Drop issuance-only extras.
    public static func retainOnHide(ids: [String],
                                    pairAges: [String: TimeInterval],
                                    backgroundTTL: TimeInterval = WeatherService.TTL.effectiveBackground()) -> [String] {
        ids.filter { id in
            guard let age = pairAges[id] else { return true }
            return age >= backgroundTTL
        }
    }

    /// Dropdown backstop: filter stale → oldest first (no report first) → cap.
    /// Pass age only for cities with a report; `missing` = no-report ids. `order` is saved-list order.
    public static func dropdownStale(ages: [String: TimeInterval],
                                     missing: Set<String> = [],
                                     thresholds: [String: TimeInterval],
                                     order: [String],
                                     cap: Int = 5) -> [String] {
        let stale = order.filter { id in
            if missing.contains(id) { return true }
            guard let age = ages[id] else { return false }
            let threshold = thresholds[id] ?? WeatherService.TTL.effectiveBackground()
            return age >= threshold
        }
        let sorted = stale.sorted { a, b in
            let missingA = missing.contains(a)
            let missingB = missing.contains(b)
            if missingA != missingB { return missingA && !missingB }
            let ageA = ages[a] ?? 0
            let ageB = ages[b] ?? 0
            if ageA != ageB { return ageA > ageB }
            return (order.firstIndex(of: a) ?? 0) < (order.firstIndex(of: b) ?? 0)
        }
        return Array(sorted.prefix(max(0, cap)))
    }

    /// ⌘R / toolbar force targets: distinct ids of {selected, menuBar}. Nil menu-bar → viewed only.
    public static func manualRefreshTargets(selected: WeatherLocation?,
                                            menuBar: WeatherLocation?,
                                            saved: [WeatherLocation] = []) -> [WeatherLocation] {
        var out: [WeatherLocation] = []
        var seen = Set<String>()
        for loc in [selected, menuBar].compactMap({ $0 }) {
            if seen.insert(loc.id).inserted { out.append(loc) }
        }
        _ = saved
        return out
    }

    /// ⌥-click on Refresh: every city, each once. The one on screen and the menu-bar city come first, so the
    /// forecast being looked at is the first to change; the rest follow in sidebar order.
    public static func refreshAllTargets(selected: WeatherLocation?, menuBar: WeatherLocation?,
                                         all: [WeatherLocation]) -> [WeatherLocation] {
        var out: [WeatherLocation] = []
        var seen = Set<String>()
        for loc in [selected, menuBar].compactMap({ $0 }) + all {
            if seen.insert(loc.id).inserted { out.append(loc) }
        }
        return out
    }

    /// The Refresh button's tooltip. It used to say "Refresh all locations (⌘R)" while ⌘R reloaded two.
    public static func refreshHelp(selected: WeatherLocation?, menuBar: WeatherLocation?) -> String {
        let both = manualRefreshTargets(selected: selected, menuBar: menuBar).count > 1
        return "Refresh this city\(both ? " and the menu-bar city" : "") (⌘R). ⌥-click to refresh all."
    }

    // MARK: Warnings between refreshes

    /// The alerts-only pass. A full refresh comes every "Refresh every" minutes, 10 to 60, and a warning issued just
    /// after one used to wait for the next. This pass asks NWS for the warnings alone, one small request per city
    /// that notifies or is on screen (`displayDue`). The forecast, air quality and radar are not asked for.
    public enum AlertPoll {
        /// Seconds between passes.
        public static let interval: TimeInterval = 3 * 60
        /// Warnings downloaded less than this long ago are current: a full refresh or the last pass has just asked.
        /// Shorter than `interval`, or a pass that woke a second early would skip every other turn.
        public static let recent: TimeInterval = 2 * 60

        /// Whether the pass runs at all: "Weather warnings" is on and macOS lets Skyline notify.
        public static func isOn(prefs: NotificationPrefs, authorized: Bool) -> Bool {
            prefs.alerts && authorized
        }

        /// When a report's warnings were downloaded. Nil when they couldn't be, or where none are issued.
        public static func checkedAt(_ report: WeatherReport?) -> Date? {
            guard case .checked(let at)? = report?.alertCheck else { return nil }
            return at
        }

        /// The cities to ask about now, in list order, each once.
        /// - Parameters:
        ///   - notifyIDs: the cities whose notifications are on.
        ///   - reports: what each city shows. A city with nothing yet is left to its first full load.
        ///   - lastAsked: when a pass last asked for each city, answered or not.
        ///   - loading: cities a full refresh is loading right now; it asks for their warnings itself.
        public static func due(now: Date, cities: [WeatherLocation], notifyIDs: Set<String>,
                               prefs: NotificationPrefs, authorized: Bool,
                               reports: [String: WeatherReport], lastAsked: [String: Date] = [:],
                               loading: Set<String> = []) -> [WeatherLocation] {
            guard isOn(prefs: prefs, authorized: authorized) else { return [] }
            var seen = Set<String>()
            return cities.filter { city in
                guard notifyIDs.contains(city.id), city.isLikelyInNWSCoverage, !loading.contains(city.id),
                      let report = reports[city.id], seen.insert(city.id).inserted else { return false }
                let last = [checkedAt(report), lastAsked[city.id]].compactMap { $0 }.max()
                return last.map { now.timeIntervalSince($0) >= recent } ?? true
            }
        }

        // MARK: What is on screen (audit item 3)

        /// Seconds between checks of a saved city that is neither notifying, in the menu bar, nor on screen, while
        /// the main window is showing. Every third pass, so a sidebar badge is at most about ten minutes behind.
        public static let slowRecent: TimeInterval = 8.5 * 60
        /// The most slow-paced cities one pass asks about. Sixteen saved cities take three passes, not one burst.
        public static let slowBatch = 6

        /// The cities a pass asks about, whether or not macOS lets Skyline notify.
        ///
        /// `due` asks for the cities that send notifications, and for none when "Weather warnings" is off or
        /// macOS has refused. But the widget, the dropdown and the page show warnings too, and they used to wait
        /// for the next full refresh: 10 to 60 minutes, or up to two hours with the window closed and the
        /// notification switches off. So the menu-bar city and the city being looked at are always asked about
        /// at the pass's own pace, and the rest of the list every third pass while the window is showing.
        ///
        /// This only decides what is fetched. Whether a notification is posted is still `isOn` and the city's own
        /// setting, checked where it is posted.
        /// - Parameters:
        ///   - menuBarID: the city the menu bar and the widget show.
        ///   - viewedID: the city open in the main window. Nil when the window isn't showing.
        ///   - windowVisible: whether the main window, with its sidebar badges, is showing.
        /// - Returns: the fast-paced cities in list order, then the slow-paced ones, longest unasked first.
        public static func displayDue(now: Date, cities: [WeatherLocation], notifyIDs: Set<String>,
                                      prefs: NotificationPrefs, authorized: Bool,
                                      menuBarID: String?, viewedID: String?, windowVisible: Bool,
                                      reports: [String: WeatherReport], lastAsked: [String: Date] = [:],
                                      loading: Set<String> = []) -> [WeatherLocation] {
            let notifying = isOn(prefs: prefs, authorized: authorized) ? notifyIDs : []
            var seen = Set<String>()
            var fast: [WeatherLocation] = []
            var slow: [(city: WeatherLocation, last: Date?)] = []
            for city in cities {
                guard city.isLikelyInNWSCoverage, !loading.contains(city.id), let report = reports[city.id],
                      seen.insert(city.id).inserted else { continue }
                let last = [checkedAt(report), lastAsked[city.id]].compactMap { $0 }.max()
                let age = last.map { now.timeIntervalSince($0) }
                if notifying.contains(city.id) || city.id == menuBarID || (viewedID != nil && city.id == viewedID) {
                    if age.map({ $0 >= recent }) ?? true { fast.append(city) }
                } else if windowVisible, age.map({ $0 >= slowRecent }) ?? true {
                    slow.append((city, last))
                }
            }
            // Never asked sorts first. Equal times keep list order (the sort is stable).
            let rest = slow.sorted { ($0.last ?? .distantPast) < ($1.last ?? .distantPast) }.prefix(slowBatch).map(\.city)
            return fast + rest
        }

        /// The report with the warnings a pass fetched in place of its own. The forecast and the time it was made
        /// stay as they were, so nothing about its age changes.
        public static func merged(_ report: WeatherReport, alerts: [WeatherAlert], check: AlertCheck,
                                  now: Date) -> WeatherReport {
            var out = report
            let mine = checkedAt(report)
            switch check {
            case .notCovered:
                return report
            case .checked(let at):
                // A full refresh that finished while this was on its way has the newer list.
                if let mine, mine >= at { return report }
                out.alerts = alerts
                out.alertCheck = check
            case .failed(let last):
                // Checked recently enough to count as current: the rule the service applies to its own copy.
                if let mine, now.timeIntervalSince(mine) < WeatherService.alertGrace { return report }
                let known: Date? = switch report.alertCheck {
                case .checked(let at)?: at
                case .failed(let at)?: at
                case .notCovered?, nil: nil
                }
                // The warnings on screen stay unless the saved copy is the newer list: each has its own end time,
                // and an old list beats none. What changes is that the page says they couldn't be checked.
                if let last, known.map({ last > $0 }) ?? true { out.alerts = alerts }
                out.alertCheck = .failed([known, last].compactMap { $0 }.max())
            }
            return out
        }
    }

    /// Only the viewed city (else the menu-bar city) schedules a daily-limit probe/retry.
    public static func retryOwner(viewed: WeatherLocation?, menuBar: WeatherLocation?) -> WeatherLocation? {
        viewed ?? menuBar
    }

    /// Whether the 10-min store guard applies: only fresh-cadence with no explicit allowNetwork.
    public static func appliesStoreGuard(role: Role?, allowNetwork: Bool?) -> Bool {
        allowNetwork == nil && (role == nil || role == .freshCadence)
    }

    /// The store guard: true when the report on screen was made too recently to load the city again.
    /// Its forecast has to be recent as well. A report made a minute ago can carry a forecast from the cache
    /// that is hours old (the launch warm-up, a city whose warnings alone were checked), and going by the
    /// report's own time made a refresh that was due wait for the next wake-up of the loop.
    /// A hidden city that notifies only asks for warnings, and those go out of date sooner.
    public static func storeGuardHolds(_ report: WeatherReport, now: Date, windowVisible: Bool,
                                       isNotifyCity: Bool) -> Bool {
        let made = now.timeIntervalSince(report.fetchedAt)
        if !windowVisible && isNotifyCity { return made < WeatherService.TTL.alerts }
        return made < WeatherService.TTL.forecast && report.freshnessAge(at: now) < WeatherService.TTL.forecast
    }
}
