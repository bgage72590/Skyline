import Foundation

/// What the user turned on in Settings → Notifications (T8, L19). Everything is off by default: the
/// first switch turned on asks macOS for permission.
public struct NotificationPrefs: Codable, Equatable, Sendable {
    public var alerts = false
    public var minimumSeverity: AlertSeverity = .severe
    public var rain = false
    /// One notice in the evening when rain or snow is likely before morning (`NotificationPlanner.overnight`).
    public var rainOvernight = false
    public var morningBriefing = false
    /// Minutes after local midnight (default 7:00 AM).
    public var briefingMinutes = 7 * 60
    public var quietHours = true
    public var quietStartMinutes = 22 * 60
    public var quietEndMinutes = 7 * 60

    public init() {}
    public var anyOn: Bool { alerts || rain || rainOvernight || morningBriefing }

    // Tolerant decoding: a field added later (or removed) keeps the rest of the saved settings instead of
    // resetting every switch to off (Code Reviewer batch 4, NTH 5).
    enum CodingKeys: String, CodingKey {
        case alerts, minimumSeverity, rain, rainOvernight, morningBriefing, briefingMinutes, quietHours
        case quietStartMinutes, quietEndMinutes
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NotificationPrefs()
        alerts = (try? c.decodeIfPresent(Bool.self, forKey: .alerts)) ?? d.alerts
        minimumSeverity = (try? c.decodeIfPresent(AlertSeverity.self, forKey: .minimumSeverity)) ?? d.minimumSeverity
        rain = (try? c.decodeIfPresent(Bool.self, forKey: .rain)) ?? d.rain
        rainOvernight = (try? c.decodeIfPresent(Bool.self, forKey: .rainOvernight)) ?? d.rainOvernight
        morningBriefing = (try? c.decodeIfPresent(Bool.self, forKey: .morningBriefing)) ?? d.morningBriefing
        briefingMinutes = (try? c.decodeIfPresent(Int.self, forKey: .briefingMinutes)) ?? d.briefingMinutes
        quietHours = (try? c.decodeIfPresent(Bool.self, forKey: .quietHours)) ?? d.quietHours
        quietStartMinutes = (try? c.decodeIfPresent(Int.self, forKey: .quietStartMinutes)) ?? d.quietStartMinutes
        quietEndMinutes = (try? c.decodeIfPresent(Int.self, forKey: .quietEndMinutes)) ?? d.quietEndMinutes
    }
}

/// What was already sent, so nothing is repeated. Persisted by the app (small JSON in UserDefaults).
public struct NotificationState: Codable, Equatable, Sendable {
    public enum RainKind: String, Codable, Sendable { case start, stop }
    public struct RainNote: Codable, Equatable, Sendable {
        public var kind: RainKind
        public var sentAt: Date
    }
    /// Alert id → when it ends (forgotten after that).
    public var alerts: [String: Date] = [:]
    /// Location id → last rain notification.
    public var rain: [String: RainNote] = [:]
    /// Location id → local day ("2026-10-12") of the last morning briefing.
    public var briefingDay: [String: String] = [:]
    /// Alert key (id / VTEC event / referenced id) → highest severity already notified, so an update only
    /// notifies again when it gets more severe (QA batch 4, must-fix 1).
    public var alertSeverity: [String: AlertSeverity] = [:]
    /// Location id → the city's local day ("2026-10-12") whose evening rain notice went out.
    public var overnightDay: [String: String] = [:]
    public init() {}

    /// "<location id>|<alert id or VTEC key>".
    public static func alertKey(_ locationID: String, _ key: String) -> String { locationID + "|" + key }
    /// How long a sent alert is remembered after its message ends.
    public static let alertGrace: TimeInterval = 12 * 3600

    enum CodingKeys: String, CodingKey { case alerts, rain, briefingDay, alertSeverity, overnightDay }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alerts = (try? c.decodeIfPresent([String: Date].self, forKey: .alerts)) ?? [:]
        rain = (try? c.decodeIfPresent([String: RainNote].self, forKey: .rain)) ?? [:]
        briefingDay = (try? c.decodeIfPresent([String: String].self, forKey: .briefingDay)) ?? [:]
        alertSeverity = (try? c.decodeIfPresent([String: AlertSeverity].self, forKey: .alertSeverity)) ?? [:]
        overnightDay = (try? c.decodeIfPresent([String: String].self, forKey: .overnightDay)) ?? [:]
    }
}

public struct PlannedNotification: Equatable, Sendable {
    public enum Kind: String, Sendable { case alert, rainStart, rainStop, rainOvernight, briefing }
    public var id: String
    public var kind: Kind
    public var title: String
    public var body: String
    public var locationID: String
    public var alertID: String?
    /// Marked time-sensitive for macOS (extreme warnings only). Quiet hours are a separate rule:
    /// `NotificationPlanner.breaksQuietHours`.
    public var timeSensitive = false
}

/// Decides which notifications a fresh report should produce. Pure logic (formatting injected), so the
/// rules are unit-tested; the app only posts what this returns.
public enum NotificationPlanner {
    /// A storm-based warning must contain the point; zone-based alerts (and alerts without an outline)
    /// already cover it because they came from NWS's point query.
    public static func alertCovers(_ alert: WeatherAlert, _ point: Coordinate) -> Bool {
        guard !alert.outlineIsZone, !alert.polygons.isEmpty else { return true }
        return alert.polygons.contains { contains($0, point) }
    }

    /// Ray casting on longitude/latitude (fine at warning-polygon scale).
    public static func contains(_ ring: [Coordinate], _ p: Coordinate) -> Bool {
        guard ring.count >= 3 else { return false }
        var inside = false
        var j = ring.count - 1
        for i in ring.indices {
            let a = ring[i], b = ring[j]
            if (a.latitude > p.latitude) != (b.latitude > p.latitude) {
                let x = (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude
                if p.longitude < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    static func minutesOfDay(_ date: Date, _ tz: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let c = cal.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    public static func isQuiet(_ date: Date, prefs: NotificationPrefs, timeZone: TimeZone) -> Bool {
        guard prefs.quietHours, prefs.quietStartMinutes != prefs.quietEndMinutes else { return false }
        let m = minutesOfDay(date, timeZone)
        let s = prefs.quietStartMinutes, e = prefs.quietEndMinutes
        return s < e ? (m >= s && m < e) : (m >= s || m < e)
    }

    /// "Unknown" severity counts as Minor, so "All alerts" really means all (QA batch 4).
    static func effectiveSeverity(_ alert: WeatherAlert) -> AlertSeverity {
        alert.severity == .unknown ? .minor : alert.severity
    }

    /// Whether a warning is sent during quiet hours instead of waiting for the morning.
    ///
    /// Extreme always is. Severe is too: a Severe Thunderstorm or Flash Flood Warning at 2 AM is over by 7.
    /// The one exception is a Severe message NWS marks as about the future or the past (a Winter Storm or
    /// Hurricane Watch, days ahead), which loses nothing by waiting. Moderate and Minor always wait.
    public static func breaksQuietHours(_ alert: WeatherAlert) -> Bool {
        switch alert.severity {
        case .extreme:
            return true
        case .severe:
            let urgency = alert.urgency?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return urgency != "future" && urgency != "past"
        case .moderate, .minor, .unknown:
            return false
        }
    }

    /// Don't repeat a rain notification of the same kind within this long.
    public static let rainRepeatAfter: TimeInterval = 2 * 3600

    /// - Parameters:
    ///   - timeZone: the Mac's zone for quiet hours (the user's night, wherever the city is).
    ///   - timeLabel: "4:10 PM" in the report's time zone.
    public static func plan(_ report: WeatherReport, locationName: String, prefs: NotificationPrefs,
                            state: inout NotificationState, now: Date, timeZone: TimeZone = .current,
                            timeLabel: (Date) -> String) -> [PlannedNotification] {
        var out: [PlannedNotification] = []
        let quiet = isQuiet(now, prefs: prefs, timeZone: timeZone)
        let locID = report.location.id
        state.alerts = state.alerts.filter { $0.value > now }
        state.alertSeverity = state.alertSeverity.filter { state.alerts[$0.key] != nil }

        if prefs.alerts {
            for alert in report.activeAlerts(at: now).sorted(by: { $0.severity > $1.severity })
            where Self.effectiveSeverity(alert) >= prefs.minimumSeverity && !alert.isCancellation
                && alertCovers(alert, report.location.coordinate) {
                // NWS re-issues a warning as an update with a new id: the VTEC key (else the references)
                // ties it to the one already sent. An upgrade (watch → warning) has a new key and is news.
                // Cancellations are never sent (Code Reviewer batch 4, M1/M2).
                // Per city (QA batch 5 #3): a warning extended over another saved city is news there.
                let raw = [alert.id] + (alert.trackingKeys.isEmpty ? alert.references : alert.trackingKeys)
                let keys = raw.map { NotificationState.alertKey(locID, $0) }
                // Kept 12 h past the message's end: an alert with only a short `expires` is updated by a new
                // message later, and a Mac that slept past `expires` mustn't announce it again (QA batch 5 #2).
                let until = (alert.endTime ?? now.addingTimeInterval(24 * 3600)).addingTimeInterval(NotificationState.alertGrace)
                // Entries written before keys were per city (batch 5) still count, so upgrading doesn't
                // repeat a warning that's in force.
                for (k, r) in zip(keys, raw) where state.alerts[k] == nil {
                    if let legacy = state.alerts[r] { state.alerts[k] = legacy }
                    if let sev = state.alertSeverity[r] { state.alertSeverity[k] = sev }
                }
                let seen = keys.filter { state.alerts[$0] != nil }
                let sentSeverity = seen.compactMap { state.alertSeverity[$0] }.max()
                // Already sent: an update/extension stays silent unless it became more severe.
                if !seen.isEmpty, sentSeverity.map({ alert.severity <= $0 }) ?? true {
                    for k in keys { state.alerts[k] = max(state.alerts[k] ?? until, until) }
                    continue
                }
                // Quiet hours hold back advisories and watches; held ones go out after, if still active.
                if quiet && !breaksQuietHours(alert) { continue }
                var body = alert.headline ?? alert.areaDescription ?? alert.event
                // NWS headlines usually say "until …" already; don't say it twice (QA batch 4).
                if let end = alert.endTime, !body.localizedCaseInsensitiveContains("until") {
                    body += (body.hasSuffix(".") ? "" : ".") + " Until \(timeLabel(end))."
                }
                out.append(PlannedNotification(id: "alert-\(alert.id)", kind: .alert,
                                               title: "\(alert.event) · \(locationName)",
                                               body: String(body.prefix(240)), locationID: locID, alertID: alert.id,
                                               timeSensitive: alert.severity == .extreme))
                for k in keys {
                    state.alerts[k] = until
                    state.alertSeverity[k] = max(state.alertSeverity[k] ?? alert.severity, alert.severity)
                }
            }
        }

        if prefs.rain, !quiet, let note = rainNote(report, locationName: locationName, state: state, now: now, timeLabel: timeLabel) {
            out.append(note.0)
            state.rain[locID] = NotificationState.RainNote(kind: note.1, sentAt: now)
        }
        return out
    }

    /// "Rain starting in about 20 minutes" / "Rain ending around 4:10 PM" from the 15-minute nowcast.
    /// Each value covers the 15 minutes ending at its time.
    static func rainNote(_ report: WeatherReport, locationName: String, state: NotificationState, now: Date,
                         timeLabel: (Date) -> String) -> (PlannedNotification, NotificationState.RainKind)? {
        let q = report.minutely.filter { $0.time > now }.sorted { $0.time < $1.time }
        guard let first = q.first, first.time.timeIntervalSince(now) <= 15 * 60 else { return nil }
        let kind = report.nowcastKind(at: now)
        let locID = report.location.id
        let last = state.rain[locID]
        // Hysteresis against showers flapping start/stop/start (Code Reviewer batch 4, M3): a new "starting"
        // waits 90 min after any rain notice (2 h after another "starting"); "ending" needs the rain to have
        // lasted about an hour since its "starting" notice, so a passing shower gets one notice, not two.
        func allowed(_ k: NotificationState.RainKind, at eventTime: Date) -> Bool {
            guard let last else { return true }
            let since = now.timeIntervalSince(last.sentAt)
            switch (k, last.kind) {
            case (.start, .start), (.stop, .stop): return since >= rainRepeatAfter
            case (.start, .stop): return since >= 90 * 60
            case (.stop, .start): return eventTime.timeIntervalSince(last.sentAt) >= 60 * 60
            }
        }
        // Same start/stop rule as the nowcast line and the briefing (`Nowcast.rainStart` / `rainEnd`).
        if !Nowcast.isWet(first) {
            guard let startsAt = Nowcast.rainStart(report.minutely, now: now) else { return nil }
            let minutes = Nowcast.minutes(until: startsAt, now: now)
            guard startsAt.timeIntervalSince(now) >= 2.5 * 60, minutes <= 60, allowed(.start, at: startsAt) else { return nil }
            return (PlannedNotification(id: "rain-start-\(locID)-\(Int(startsAt.timeIntervalSince1970))", kind: .rainStart,
                                        title: "\(kind) starting soon · \(locationName)",
                                        body: "\(kind) starting in about \(minutes) minutes.", locationID: locID), .start)
        }
        guard let endsAt = Nowcast.rainEnd(report.minutely, now: now) else { return nil }
        let minutes = endsAt.timeIntervalSince(now) / 60
        guard minutes >= 5, minutes <= 90, allowed(.stop, at: endsAt) else { return nil }
        return (PlannedNotification(id: "rain-stop-\(locID)-\(Int(endsAt.timeIntervalSince1970))", kind: .rainStop,
                                    title: "\(kind) ending · \(locationName)",
                                    body: "\(kind) ending around \(timeLabel(endsAt)).", locationID: locID), .stop)
    }

    /// The morning briefing (L19): once per local day, from the chosen time until 3 hours after it
    /// (a Mac asleep at 7:00 gets it on wake, not at lunchtime).
    public static func briefing(_ report: WeatherReport, locationName: String, summary: String, prefs: NotificationPrefs,
                                state: inout NotificationState, now: Date, timeZone: TimeZone = .current) -> PlannedNotification? {
        guard prefs.morningBriefing else { return nil }
        let m = minutesOfDay(now, timeZone)
        // The 3-hour window wraps past midnight (a 10 PM briefing still goes out at 12:30 AM), and the
        // day it belongs to is the day it was due (QA / Code Reviewer batch 4).
        let elapsed = (m - prefs.briefingMinutes + 1440) % 1440
        guard elapsed < 180 else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: now.addingTimeInterval(-Double(elapsed) * 60))
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let locID = report.location.id
        guard state.briefingDay[locID] != day else { return nil }
        state.briefingDay[locID] = day
        return PlannedNotification(id: "briefing-\(locID)-\(day)", kind: .briefing,
                                   title: "Today in \(locationName)", body: summary, locationID: locID)
    }

    /// The next moment the briefing could be due (today's time if still ahead, else tomorrow's).
    public static func nextBriefing(after now: Date, prefs: NotificationPrefs, timeZone: TimeZone = .current) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let h = prefs.briefingMinutes / 60, m = prefs.briefingMinutes % 60
        // Wall-clock time (correct on DST-change days), today if still ahead, else tomorrow.
        if let today = cal.date(bySettingHour: h, minute: m, second: 0, of: now), today > now { return today }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
        return cal.date(bySettingHour: h, minute: m, second: 0, of: tomorrow) ?? tomorrow
    }

    // MARK: Warnings between refreshes

    /// What the alerts-only pass sends (`RefreshPlanner.AlertPoll`): warnings and nothing else. The report it
    /// plans from has new warnings on a forecast made at the last full refresh, up to an hour ago. Rain notices
    /// wait for a new nowcast, as they do when a saved forecast is shown.
    public static func planAlerts(_ report: WeatherReport, locationName: String, prefs: NotificationPrefs,
                                  state: inout NotificationState, now: Date, timeZone: TimeZone = .current,
                                  timeLabel: (Date) -> String) -> [PlannedNotification] {
        var prefs = prefs
        prefs.rain = false
        return plan(report, locationName: locationName, prefs: prefs, state: &state, now: now, timeZone: timeZone,
                    timeLabel: timeLabel)
    }

    // MARK: Rain overnight

    /// The evening notice may go out from 6 PM until 10 PM, by the city's own clock.
    public static let eveningStartMinutes = 18 * 60
    public static let eveningEndMinutes = 22 * 60
    /// The night it speaks for ends with the hour that ends at 7 AM. After that it's the morning's forecast.
    public static let overnightEndMinutes = 7 * 60

    public static func isEvening(_ date: Date, timeZone: TimeZone) -> Bool {
        let m = minutesOfDay(date, timeZone)
        return m >= eveningStartMinutes && m < eveningEndMinutes
    }

    /// A later hour's chance must be this many points above the hour under way's to count as the night's main rain.
    public static let overnightSurgePoints = 25.0

    /// The evening notice: rain or snow that isn't falling yet and is likely before morning, in the sentence the
    /// city page uses for it ("Rain likely around 2 AM (70%)"). The rain notice above only speaks up within the
    /// hour, and quiet hours hold it back through the night, so rain arriving at 2 AM was never announced.
    ///
    /// When the hour under way is the likely one ("Rain likely now (45%)"), the notice is for the night's main rain
    /// and nothing else: a later hour, ending by 7 AM, that is clearly more than the evening already has
    /// (`overnightSurge`). An evening that is likely now and stays much the same until morning sends nothing, as
    /// before. It used to send nothing in either case, so rain that was 45% at 7 PM and 90% and heavy at 3 AM went
    /// unannounced.
    ///
    /// Once per city and evening. An evening that starts dry by the forecast can still get it later, if the
    /// forecast changes before 10 PM. A saved forecast shown after a failed refresh sends nothing.
    /// - Parameters:
    ///   - timeZone: the Mac's zone, for quiet hours. The evening and the night are the city's.
    ///   - hourLabel: "2 AM" in the report's time zone.
    public static func overnight(_ report: WeatherReport, locationName: String, prefs: NotificationPrefs,
                                 state: inout NotificationState, now: Date, timeZone: TimeZone = .current,
                                 hourLabel: (Date) -> String) -> PlannedNotification? {
        guard prefs.rainOvernight, !report.isOfflineFallback, isEvening(now, timeZone: report.timeZone),
              !isQuiet(now, prefs: prefs, timeZone: timeZone) else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = report.timeZone
        let c = cal.dateComponents([.year, .month, .day], from: now)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let locID = report.location.id
        guard state.overnightDay[locID] != day,
              let timing = RainTiming.next(report, now: now),
              let midnight = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)),
              let morning = cal.date(bySettingHour: overnightEndMinutes / 60, minute: overnightEndMinutes % 60,
                                     second: 0, of: midnight) else { return nil }
        let at: Date, kind: String, body: String
        switch timing.kind {
        case let .starting(start, _, word):
            (at, kind, body) = (start, word, RainTiming.sentence(timing, hourLabel: hourLabel))
        case let .likelyNow(_, word):
            guard let surge = overnightSurge(report, now: now, by: morning) else { return nil }
            let later = RainTiming.word(surge.hour)
            // "heavier around 3 AM (90%)", or "heavier snow around 3 AM (90%)" after an evening of rain.
            let other = later == word.lowercased() ? "" : later
            let more = surge.isHeavier ? ["heavier", other] : [other, "more likely"]
            let chance = surge.hour.precipitationProbability.map { " (\(Int($0.rounded()))%)" } ?? ""
            at = surge.hour.time
            kind = RainTiming.capitalized(later)
            body = RainTiming.sentence(timing, hourLabel: hourLabel) + ", "
                + more.filter { !$0.isEmpty }.joined(separator: " ") + " around \(hourLabel(at))" + chance
        default:
            return nil
        }
        guard at <= morning else { return nil }
        state.overnightDay[locID] = day
        // Hours are named by their end, so one that ends at midnight is still this evening's.
        let when = at > midnight ? "overnight" : "tonight"
        return PlannedNotification(id: "rain-overnight-\(locID)-\(day)", kind: .rainOvernight,
                                   title: "\(kind) \(when) · \(locationName)", body: body + ".", locationID: locID)
    }

    /// The night's main rain, for an evening whose hour under way is already likely: the first later hour, ending by
    /// `morning`, that is likely itself and clearly more than the hour under way. "Clearly more" is one of two things:
    /// * heavier: the hour is heavy by the forecast (`ForecastVoice.isHeavy`: a heavy icon, 4 mm of rain or 2.5 cm of
    ///   snow in the hour) and the hour under way is not; or
    /// * more likely: its chance is at least `overnightSurgePoints` above the hour under way's (45% now, 70% later).
    ///
    /// Nil for a night that goes on as the evening is. Steady rain at 60% all night, or heavy from the start, is no
    /// news at 6 PM, and a notice for it would come every wet evening.
    static func overnightSurge(_ report: WeatherReport, now: Date, by morning: Date) -> (hour: HourlyForecast, isHeavier: Bool)? {
        guard let underWay = report.hourUnderWay(at: now) else { return nil }
        let later = report.hourly.filter { $0.time > underWay.time && $0.time <= morning }.sorted { $0.time < $1.time }
        for hour in later where RainTiming.isLikely(hour) {
            if ForecastVoice.isHeavy(hour), !ForecastVoice.isHeavy(underWay) { return (hour, true) }
            if let chance = RainTiming.shownChance(hour), let before = RainTiming.shownChance(underWay),
               chance - before >= overnightSurgePoints { return (hour, false) }
        }
        return nil
    }

    /// The next time the evening window opens in this zone (today's 6 PM if still ahead, else tomorrow's).
    public static func nextEvening(after now: Date, timeZone: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let h = eveningStartMinutes / 60, m = eveningStartMinutes % 60
        if let today = cal.date(bySettingHour: h, minute: m, second: 0, of: now), today > now { return today }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
        return cal.date(bySettingHour: h, minute: m, second: 0, of: tomorrow) ?? tomorrow
    }
}

/// The buttons on a notification and where each one leads (review 2.2). The identifiers are what macOS hands back
/// when a button is pressed, so they are fixed here and the app only maps them to windows.
public enum NotificationAction: String, Sendable, CaseIterable {
    case showOnMap = "skyline.action.show-on-map"
    case fullAlert = "skyline.action.full-alert"
    case openRadar = "skyline.action.open-radar"

    public var title: String {
        switch self {
        case .showOnMap: "Show on Map"
        case .fullAlert: "Full Alert"
        case .openRadar: "Open Radar"
        }
    }

    /// The set of buttons a kind of notification carries. The morning briefing has none.
    public enum Category: String, Sendable, CaseIterable {
        case alert = "skyline.category.alert"
        case rain = "skyline.category.rain"

        public var actions: [NotificationAction] {
            switch self {
            case .alert: [.showOnMap, .fullAlert]
            case .rain: [.openRadar]
            }
        }
    }

    public static func category(for kind: PlannedNotification.Kind) -> Category? {
        switch kind {
        case .alert: .alert
        case .rainStart, .rainStop, .rainOvernight: .rain
        case .briefing: nil
        }
    }

    /// What the app shows once the city is selected and its window is in front.
    public enum Destination: Equatable, Sendable {
        /// The city's forecast, as before there were buttons.
        case forecast
        /// The warning's full text.
        case alertDetail(String)
        /// The radar map, framed on the warning's outline when there is one to frame.
        case alertOnMap(String)
        /// The radar map.
        case radar
    }

    /// Where a response leads. `actionID` is nil, or one macOS made up, for a click on the notification itself:
    /// that opens a warning's text and otherwise the forecast, as it always has. A button about a warning that
    /// carries no warning id (it never should) falls back the same way.
    public static func destination(actionID: String?, alertID: String?) -> Destination {
        switch actionID.flatMap(NotificationAction.init(rawValue:)) {
        case .showOnMap?: alertID.map(Destination.alertOnMap) ?? .radar
        case .openRadar?: .radar
        case .fullAlert?, nil: alertID.map(Destination.alertDetail) ?? .forecast
        }
    }
}
