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
