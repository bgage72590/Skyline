import Foundation
import XCTest
@testable import SkylineCore

/// The alerts-only pass: which cities it asks about and how often, what one answer changes in a report, what
/// `NotificationPlanner` sends from it, and that the service asks NWS for warnings and nothing else.
final class AlertPollTests: XCTestCase {
    private typealias Poll = RefreshPlanner.AlertPoll

    private let start = Date(timeIntervalSince1970: 1_791_725_400) // 9:30 AM in New York, October 11 2026
    private let ny = TimeZone(identifier: "America/New_York")!
    private let nyc = WeatherLocation(name: "New York", region: "New York", country: "United States",
                                      coordinate: Coordinate(latitude: 40.7128, longitude: -74.0060),
                                      timeZoneIdentifier: "America/New_York", countryCode: "US")
    private let chicago = WeatherLocation(name: "Chicago", region: "Illinois", country: "United States",
                                          coordinate: Coordinate(latitude: 41.8781, longitude: -87.6298),
                                          timeZoneIdentifier: "America/Chicago", countryCode: "US")
    private let london = WeatherLocation(name: "London", region: nil, country: "United Kingdom",
                                         coordinate: Coordinate(latitude: 51.5074, longitude: -0.1278),
                                         timeZoneIdentifier: "Europe/London", countryCode: "GB")

    private var warningsOn: NotificationPrefs { var p = NotificationPrefs(); p.alerts = true; return p }

    private func timeLabel(_ date: Date) -> String {
        let f = DateFormatter(); f.timeZone = ny; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h:mm a"
        return f.string(from: date)
    }

    private func report(_ location: WeatherLocation, check: AlertCheck?, alerts: [WeatherAlert] = [],
                        minutely: [MinutelyPrecipitation] = [], madeAt: Date? = nil) -> WeatherReport {
        let made = madeAt ?? start
        let current = CurrentConditions(time: made, temperature: 12, apparentTemperature: 12, humidity: 60, dewPoint: nil,
                                        weatherCode: 3, isDay: true, precipitation: 0, cloudCover: nil, pressure: nil,
                                        windSpeed: 5, windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        var r = WeatherReport(location: location, fetchedAt: made, timeZoneIdentifier: location.timeZoneIdentifier ?? "UTC",
                              current: current, hourly: [], daily: [], minutely: minutely, alerts: alerts)
        r.alertCheck = check
        return r
    }

    private func warning(_ id: String, _ severity: AlertSeverity = .extreme, event: String = "Tornado Warning",
                         ends: Date? = nil) -> WeatherAlert {
        WeatherAlert(id: id, event: event, headline: "\(event) for the area.", severity: severity, urgency: nil,
                     areaDescription: nil, description: nil, instruction: nil, effective: nil, expires: nil,
                     ends: ends ?? start.addingTimeInterval(2 * 3600), senderName: nil)
    }

    private func due(at now: Date, cities: [WeatherLocation], notify: [WeatherLocation], prefs: NotificationPrefs? = nil,
                     authorized: Bool = true, reports: [String: WeatherReport], lastAsked: [String: Date] = [:],
                     loading: Set<String> = []) -> [String] {
        Poll.due(now: now, cities: cities, notifyIDs: Set(notify.map(\.id)), prefs: prefs ?? warningsOn,
                 authorized: authorized, reports: reports, lastAsked: lastAsked, loading: loading).map(\.name)
    }

    // MARK: Which cities, and when

    func testThePaceIsInsideTwoToFiveMinutes() {
        XCTAssertTrue((2 * 60...5 * 60).contains(Poll.interval))
        XCTAssertLessThan(Poll.recent, Poll.interval, "or a pass that wakes a second early skips every other turn")
        XCTAssertGreaterThan(Poll.recent, 0)
        // The longest a notifying city goes unasked: a full refresh just under `recent` before one pass, then the next.
        XCTAssertLessThanOrEqual(Poll.recent + Poll.interval, 5 * 60)
        // A full refresh is content with a copy the last pass made, so the two never ask twice.
        XCTAssertLessThan(Poll.interval, WeatherService.TTL.alerts)
    }

    func testThePassIsOffUnlessWarningsAreOnAndAllowed() {
        let old = report(nyc, check: .checked(start.addingTimeInterval(-3600)))
        var rainOnly = NotificationPrefs(); rainOnly.rain = true; rainOnly.rainOvernight = true; rainOnly.morningBriefing = true
        XCTAssertFalse(Poll.isOn(prefs: NotificationPrefs(), authorized: true))
        XCTAssertFalse(Poll.isOn(prefs: rainOnly, authorized: true), "rain notices and the briefing don't need it")
        XCTAssertFalse(Poll.isOn(prefs: warningsOn, authorized: false), "macOS would show nothing")
        XCTAssertTrue(Poll.isOn(prefs: warningsOn, authorized: true))
        XCTAssertEqual(due(at: start, cities: [nyc], notify: [nyc], prefs: rainOnly, reports: [nyc.id: old]), [])
        XCTAssertEqual(due(at: start, cities: [nyc], notify: [nyc], authorized: false, reports: [nyc.id: old]), [])
        XCTAssertEqual(due(at: start, cities: [nyc], notify: [nyc], reports: [nyc.id: old]), ["New York"])
    }

    func testOnlyCitiesThatNotifyAndThatHaveAWarningService() {
        let old = AlertCheck.checked(start.addingTimeInterval(-3600))
        let reports = [nyc.id: report(nyc, check: old), chicago.id: report(chicago, check: old),
                       london.id: report(london, check: .notCovered)]
        XCTAssertEqual(due(at: start, cities: [nyc, chicago, london], notify: [nyc, london], reports: reports), ["New York"],
                       "Chicago doesn't notify, and NWS issues nothing for London")
        XCTAssertEqual(due(at: start, cities: [nyc, chicago, london], notify: [], reports: reports), [])
        XCTAssertEqual(due(at: start, cities: [chicago, nyc, chicago, nyc], notify: [nyc, chicago], reports: reports),
                       ["Chicago", "New York"], "list order, each city once")
    }

    func testACityWithNothingOnScreenOrAFullLoadUnderWayIsLeftAlone() {
        let old = report(nyc, check: .checked(start.addingTimeInterval(-3600)))
        XCTAssertEqual(due(at: start, cities: [nyc], notify: [nyc], reports: [:]), [],
                       "its first full load brings the warnings")
        XCTAssertEqual(due(at: start, cities: [nyc], notify: [nyc], reports: [nyc.id: old], loading: [nyc.id]), [],
                       "the full refresh asks for them itself")
        XCTAssertEqual(due(at: start, cities: [nyc], notify: [nyc], reports: [nyc.id: old], loading: [chicago.id]), ["New York"])
    }

    // MARK: What is on screen (audit item 3)

    private func shown(at now: Date, cities: [WeatherLocation], notify: [WeatherLocation] = [], prefs: NotificationPrefs? = nil,
                       authorized: Bool = true, menuBar: WeatherLocation? = nil, viewed: WeatherLocation? = nil,
                       windowVisible: Bool = false, reports: [String: WeatherReport], lastAsked: [String: Date] = [:],
                       loading: Set<String> = []) -> [String] {
        Poll.displayDue(now: now, cities: cities, notifyIDs: Set(notify.map(\.id)), prefs: prefs ?? warningsOn,
                        authorized: authorized, menuBarID: menuBar?.id, viewedID: viewed?.id, windowVisible: windowVisible,
                        reports: reports, lastAsked: lastAsked, loading: loading).map(\.name)
    }

    private func town(_ index: Int) -> WeatherLocation {
        WeatherLocation(name: "Town \(index)", region: "Kansas", country: "United States",
                        coordinate: Coordinate(latitude: 38.0 + Double(index) * 0.05, longitude: -98.0),
                        timeZoneIdentifier: "America/Chicago", countryCode: "US")
    }

    /// The widget and the dropdown show the menu-bar city's warnings whether or not macOS lets Skyline notify.
    func testTheMenuBarCityIsAskedAboutWithoutNotificationPermission() {
        let old = AlertCheck.checked(start.addingTimeInterval(-3600))
        let reports: [String: WeatherReport] = [nyc.id: report(nyc, check: old), chicago.id: report(chicago, check: old)]
        let cities: [WeatherLocation] = [nyc, chicago]
        // Refused by macOS, and the switch off: `due` asks for nothing, as it always has.
        XCTAssertEqual(due(at: start, cities: cities, notify: [nyc, chicago], authorized: false, reports: reports), [])
        XCTAssertEqual(shown(at: start, cities: cities, notify: [nyc, chicago], authorized: false, menuBar: nyc, reports: reports), ["New York"])
        XCTAssertEqual(shown(at: start, cities: cities, prefs: NotificationPrefs(), menuBar: chicago, reports: reports), ["Chicago"])
        XCTAssertEqual(shown(at: start, cities: cities, prefs: NotificationPrefs(), authorized: false, reports: reports), [],
                       "no menu-bar city, no window: nothing on screen to keep fresh")
    }

    func testTheCityBeingLookedAtIsAskedAboutToo() {
        let old = AlertCheck.checked(start.addingTimeInterval(-3600))
        let reports: [String: WeatherReport] = [nyc.id: report(nyc, check: old), chicago.id: report(chicago, check: old),
                                                london.id: report(london, check: .notCovered)]
        let cities: [WeatherLocation] = [nyc, chicago, london]
        XCTAssertEqual(shown(at: start, cities: cities, authorized: false, menuBar: nyc, viewed: chicago, windowVisible: true, reports: reports),
                       ["New York", "Chicago"])
        XCTAssertEqual(shown(at: start, cities: cities, authorized: false, menuBar: nyc, viewed: nyc, windowVisible: true,
                             reports: reports, lastAsked: [chicago.id: start.addingTimeInterval(-60)]),
                       ["New York"], "one city in both roles is asked about once")
        XCTAssertEqual(shown(at: start, cities: cities, authorized: false, menuBar: london, viewed: london, reports: reports), [],
                       "NWS issues nothing for London, on screen or not")
    }

    /// With warnings on and allowed, the cities that notify are asked about exactly as `due` asks.
    func testNotifyingCitiesKeepTheirPace() {
        let old = AlertCheck.checked(start.addingTimeInterval(-Poll.recent))
        let reports: [String: WeatherReport] = [nyc.id: report(nyc, check: old), chicago.id: report(chicago, check: old)]
        let cities: [WeatherLocation] = [nyc, chicago]
        XCTAssertEqual(shown(at: start, cities: cities, notify: [nyc, chicago], reports: reports),
                       due(at: start, cities: cities, notify: [nyc, chicago], reports: reports))
        XCTAssertEqual(shown(at: start, cities: cities, notify: [chicago], reports: reports), ["Chicago"])
        XCTAssertEqual(shown(at: start, cities: cities, notify: [chicago], reports: reports, loading: [chicago.id]), [])
    }

    func testAFastCityJustCheckedIsNotAskedAgain() {
        func asked(_ secondsAgo: TimeInterval) -> [String] {
            shown(at: start, cities: [nyc], authorized: false, menuBar: nyc,
                  reports: [nyc.id: report(nyc, check: .checked(start.addingTimeInterval(-secondsAgo)))])
        }
        XCTAssertEqual(asked(5), [])
        XCTAssertEqual(asked(Poll.recent - 1), [])
        XCTAssertEqual(asked(Poll.recent), ["New York"])
    }

    /// The rest of the list is only kept fresh while its badges are on screen, and at a third of the pace.
    func testOtherCitiesAreAskedAboutSlowlyAndOnlyWhileTheWindowShows() {
        func asked(_ secondsAgo: TimeInterval, windowVisible: Bool) -> [String] {
            shown(at: start, cities: [nyc, chicago], authorized: false, menuBar: nyc, windowVisible: windowVisible,
                  reports: [nyc.id: report(nyc, check: .checked(start.addingTimeInterval(-10))),
                            chicago.id: report(chicago, check: .checked(start.addingTimeInterval(-secondsAgo)))])
        }
        XCTAssertEqual(asked(3600, windowVisible: false), [], "nobody can see Chicago's badge")
        XCTAssertEqual(asked(Poll.recent, windowVisible: true), [], "the fast pace isn't for it")
        XCTAssertEqual(asked(Poll.slowRecent - 1, windowVisible: true), [])
        XCTAssertEqual(asked(Poll.slowRecent, windowVisible: true), ["Chicago"])
        // Every third pass, and never slower than about ten minutes.
        XCTAssertGreaterThan(Poll.slowRecent, 2 * Poll.interval)
        XCTAssertLessThanOrEqual(Poll.slowRecent, 3 * Poll.interval)
        XCTAssertLessThanOrEqual(Poll.slowRecent + Poll.interval, 12 * 60)
    }

    /// Sixteen saved cities are never asked about in one burst: a few each pass, the longest unasked first.
    func testALongListIsSpreadOverSeveralPasses() {
        let towns: [WeatherLocation] = (0..<16).map(town)
        XCTAssertTrue(towns.allSatisfy(\.isLikelyInNWSCoverage))
        var checked: [String: Date] = [:]
        for (index, city) in towns.enumerated() { checked[city.id] = start.addingTimeInterval(-3600 - Double(index)) }
        func reports() -> [String: WeatherReport] {
            var out: [String: WeatherReport] = [:]
            for city in towns { out[city.id] = report(city, check: .checked(checked[city.id] ?? start)) }
            return out
        }
        let first: [String] = shown(at: start, cities: towns, authorized: false, menuBar: towns[0], windowVisible: true, reports: reports())
        XCTAssertEqual(first.count, 1 + Poll.slowBatch)
        XCTAssertEqual(first.first, "Town 0", "the menu-bar city leads, at its own pace")
        XCTAssertEqual(Array(first.dropFirst()), (0..<Poll.slowBatch).map { "Town \(15 - $0)" }, "then the ones unasked longest")

        // An hour of passes: no pass asks about more than the menu-bar city and one batch, every city is asked
        // about, and none is asked about more often than its pace allows.
        var asks: [String: [Date]] = [:]
        var now = start
        while now < start.addingTimeInterval(3600) {
            let names: [String] = shown(at: now, cities: towns, authorized: false, menuBar: towns[0], windowVisible: true, reports: reports())
            XCTAssertLessThanOrEqual(names.count, 1 + Poll.slowBatch)
            for name in names {
                asks[name, default: []].append(now)
                if let city = towns.first(where: { $0.name == name }) { checked[city.id] = now }
            }
            now = now.addingTimeInterval(Poll.interval)
        }
        XCTAssertEqual(asks.count, 16)
        for (name, times) in asks where name != "Town 0" {
            let gaps: [TimeInterval] = zip(times, times.dropFirst()).map { $1.timeIntervalSince($0) }
            XCTAssertTrue(gaps.allSatisfy { $0 >= Poll.slowRecent }, "\(name): \(gaps)")
            XCTAssertTrue(gaps.allSatisfy { $0 <= 15 * 60 }, "\(name): \(gaps)")
        }
        let total: Int = asks.values.reduce(0) { $0 + $1.count }
        // The menu-bar city every pass (20), and fifteen others about every nine minutes.
        XCTAssertLessThanOrEqual(total, 20 + 15 * 7, "about two requests a minute at the very most")
    }

    func testWarningsJustDownloadedAreNotAskedForAgain() {
        func asked(_ secondsAgo: TimeInterval) -> [String] {
            due(at: start, cities: [nyc], notify: [nyc],
                reports: [nyc.id: report(nyc, check: .checked(start.addingTimeInterval(-secondsAgo)))])
        }
        XCTAssertEqual(asked(5), [], "a full refresh finished five seconds ago")
        XCTAssertEqual(asked(Poll.recent - 1), [])
        XCTAssertEqual(asked(Poll.recent), ["New York"])
        XCTAssertEqual(asked(Poll.interval - 4), ["New York"], "the last pass, when this one wakes a little early")
        XCTAssertEqual(asked(3600), ["New York"])
    }

    func testAFailedOrMissingCheckIsDue() {
        for check in [AlertCheck.failed(nil), .failed(start.addingTimeInterval(-10)), nil] {
            XCTAssertEqual(due(at: start, cities: [nyc], notify: [nyc], reports: [nyc.id: report(nyc, check: check)]),
                           ["New York"], "\(String(describing: check))")
        }
        XCTAssertNil(Poll.checkedAt(report(nyc, check: .failed(start))), "the last time it worked isn't a check")
        XCTAssertNil(Poll.checkedAt(report(nyc, check: .notCovered)))
        XCTAssertNil(Poll.checkedAt(nil))
        XCTAssertEqual(Poll.checkedAt(report(nyc, check: .checked(start))), start)
    }

    /// A try that failed still counts as asking: the next one waits its turn, and doesn't follow on its heels.
    func testTriesAreSpacedEvenWhenTheyFail() {
        let failing = [nyc.id: report(nyc, check: .failed(nil))]
        func asked(_ secondsAgo: TimeInterval) -> [String] {
            due(at: start, cities: [nyc], notify: [nyc], reports: failing,
                lastAsked: [nyc.id: start.addingTimeInterval(-secondsAgo)])
        }
        XCTAssertEqual(asked(30), [])
        XCTAssertEqual(asked(Poll.recent), ["New York"])
        // The newer of the two times decides.
        let checked = [nyc.id: report(nyc, check: .checked(start.addingTimeInterval(-10)))]
        XCTAssertEqual(due(at: start, cities: [nyc], notify: [nyc], reports: checked,
                           lastAsked: [nyc.id: start.addingTimeInterval(-3600)]), [])
    }

    /// Half an hour of passes for one city that notifies: one request each pass, except the pass right after a
    /// full refresh, and the gap between two requests never passes five minutes.
    func testCadenceOverHalfAnHour() {
        var checkedAt = start                // the full refresh at launch
        var asks: [Date] = [start]
        let fullRefreshAt = start.addingTimeInterval(10 * 60 + 100) // "Refresh every 10 minutes", 80 s before a pass
        var didRefresh = false
        var now = start
        while now < start.addingTimeInterval(30 * 60) {
            now = now.addingTimeInterval(Poll.interval)
            if !didRefresh, fullRefreshAt < now { checkedAt = fullRefreshAt; asks.append(fullRefreshAt); didRefresh = true }
            let cities = due(at: now, cities: [nyc, chicago], notify: [nyc],
                             reports: [nyc.id: report(nyc, check: .checked(checkedAt)),
                                       chicago.id: report(chicago, check: .checked(start))])
            XCTAssertFalse(cities.contains("Chicago"))
            if cities == ["New York"] { checkedAt = now.addingTimeInterval(2); asks.append(now) } // 2 s on the wire
        }
        XCTAssertEqual(asks.count, 11, "ten passes, one of them skipped, and two full refreshes")
        let gaps = zip(asks.dropFirst(), asks).map { $0.timeIntervalSince($1) }
        XCTAssertLessThanOrEqual(gaps.max() ?? .infinity, 5 * 60)
        XCTAssertEqual(gaps.filter { $0 == Poll.interval }.count, 8)
    }

    // MARK: What one answer changes in the report

    func testNewWarningsReplaceTheListAndNothingElse() {
        let before = report(nyc, check: .checked(start), alerts: [warning("old", event: "Flood Watch")])
        let later = start.addingTimeInterval(Poll.interval)
        let after = Poll.merged(before, alerts: [warning("new")], check: .checked(later), now: later)
        XCTAssertEqual(after.alerts.map(\.id), ["new"])
        XCTAssertEqual(after.alertCheck, .checked(later))
        XCTAssertTrue(after.knowsAlerts)
        // The forecast is the one from the last full refresh, and still says so.
        XCTAssertEqual(after.fetchedAt, before.fetchedAt)
        XCTAssertEqual(after.dataAsOf, before.dataAsOf)
        XCTAssertEqual(after.freshnessDate, before.freshnessDate)
        XCTAssertEqual(after.current, before.current)
        var same = after; same.alerts = before.alerts; same.alertCheck = before.alertCheck
        XCTAssertEqual(same, before)
        // A warning that was cancelled leaves an empty list, known to be empty.
        let cleared = Poll.merged(after, alerts: [], check: .checked(later.addingTimeInterval(180)), now: later.addingTimeInterval(180))
        XCTAssertTrue(cleared.alerts.isEmpty)
        XCTAssertTrue(cleared.knowsAlerts)
    }

    func testAnAnswerOlderThanTheReportsOwnIsDropped() {
        let later = start.addingTimeInterval(200)
        let refreshed = report(nyc, check: .checked(later), alerts: [warning("newest")])
        XCTAssertEqual(Poll.merged(refreshed, alerts: [], check: .checked(start), now: later), refreshed,
                       "a full refresh finished while the pass was on its way")
        XCTAssertEqual(Poll.merged(refreshed, alerts: [], check: .checked(later), now: later), refreshed)
        XCTAssertEqual(Poll.merged(refreshed, alerts: [], check: .notCovered, now: later), refreshed)
    }

    func testAFailedTryKeepsTheWarningsOnScreen() {
        let shown = report(nyc, check: .checked(start), alerts: [warning("tornado")])
        // Inside the 20 minutes the service itself allows, nothing changes.
        let soon = start.addingTimeInterval(WeatherService.alertGrace - 1)
        XCTAssertEqual(Poll.merged(shown, alerts: [], check: .failed(nil), now: soon), shown)
        // After that the page says they couldn't be checked, and since when. The warning stays until it ends.
        let late = start.addingTimeInterval(WeatherService.alertGrace)
        let stale = Poll.merged(shown, alerts: [], check: .failed(nil), now: late)
        XCTAssertEqual(stale.alerts.map(\.id), ["tornado"])
        XCTAssertEqual(stale.alertCheck, .failed(start))
        XCTAssertFalse(stale.knowsAlerts)
        XCTAssertEqual(AlertCheckText.note(stale), "Couldn't check for weather warnings since 9:30 AM.")
        // The service fell back to the copy the report already shows: the same.
        XCTAssertEqual(Poll.merged(shown, alerts: [warning("tornado")], check: .failed(start), now: late), stale)
        // Still failing three minutes on: no further change, so nothing redraws.
        XCTAssertEqual(Poll.merged(stale, alerts: [], check: .failed(nil), now: late.addingTimeInterval(180)), stale)
    }

    func testAFailedTryWithANewerSavedCopyShowsThatCopy() {
        // Saved by an older build: no record of a check, and warnings from who knows when.
        let unknown = report(nyc, check: nil, alerts: [warning("ancient")])
        let copyTime = start.addingTimeInterval(-40 * 60)
        let merged = Poll.merged(unknown, alerts: [warning("saved")], check: .failed(copyTime), now: start)
        XCTAssertEqual(merged.alerts.map(\.id), ["saved"])
        XCTAssertEqual(merged.alertCheck, .failed(copyTime))
        // Nothing saved either: what's on screen stays, marked as unchecked.
        let none = Poll.merged(unknown, alerts: [], check: .failed(nil), now: start)
        XCTAssertEqual(none.alerts.map(\.id), ["ancient"])
        XCTAssertEqual(none.alertCheck, .failed(nil))
        // A report that already failed keeps its newer time over an older copy's.
        let failed = report(nyc, check: .failed(start.addingTimeInterval(-25 * 60)), alerts: [warning("shown")])
        let older = Poll.merged(failed, alerts: [warning("saved")], check: .failed(copyTime), now: start)
        XCTAssertEqual(older.alerts.map(\.id), ["shown"])
        XCTAssertEqual(older.alertCheck, .failed(start.addingTimeInterval(-25 * 60)))
    }

    // MARK: What the notification planner sends from it

    func testAWarningFoundBetweenRefreshesNotifiesOnce() {
        var state = NotificationState()
        var shown = report(nyc, check: .checked(start))
        XCTAssertTrue(NotificationPlanner.planAlerts(shown, locationName: "New York", prefs: warningsOn, state: &state,
                                                     now: start, timeZone: ny, timeLabel: timeLabel).isEmpty)
        // Three minutes later the pass finds a tornado warning. The next full refresh is seven minutes away.
        let pass1 = start.addingTimeInterval(Poll.interval)
        XCTAssertEqual(due(at: pass1, cities: [nyc], notify: [nyc], reports: [nyc.id: shown]), ["New York"])
        shown = Poll.merged(shown, alerts: [warning("tornado-1")], check: .checked(pass1), now: pass1)
        let sent = NotificationPlanner.planAlerts(shown, locationName: "New York", prefs: warningsOn, state: &state,
                                                  now: pass1, timeZone: ny, timeLabel: timeLabel)
        XCTAssertEqual(sent.map(\.kind), [.alert])
        XCTAssertEqual(sent.first?.id, "alert-tornado-1")
        XCTAssertEqual(sent.first?.title, "Tornado Warning · New York")
        XCTAssertEqual(sent.first?.body, "Tornado Warning for the area. Until 11:30 AM.")
        XCTAssertEqual(sent.first?.alertID, "tornado-1")
        XCTAssertEqual(sent.first?.locationID, nyc.id)
        XCTAssertEqual(sent.first?.timeSensitive, true)
        // The next pass sees the same warning, and so does the full refresh after it: neither repeats it.
        let pass2 = pass1.addingTimeInterval(Poll.interval)
        shown = Poll.merged(shown, alerts: [warning("tornado-1")], check: .checked(pass2), now: pass2)
        XCTAssertTrue(NotificationPlanner.planAlerts(shown, locationName: "New York", prefs: warningsOn, state: &state,
                                                     now: pass2, timeZone: ny, timeLabel: timeLabel).isEmpty)
        let refreshed = report(nyc, check: .checked(pass2), alerts: [warning("tornado-1")], madeAt: start.addingTimeInterval(600))
        XCTAssertTrue(NotificationPlanner.plan(refreshed, locationName: "New York", prefs: warningsOn, state: &state,
                                               now: start.addingTimeInterval(600), timeZone: ny, timeLabel: timeLabel).isEmpty)
    }

    func testThePassKeepsTheUsualRulesForWarnings() {
        var prefs = warningsOn // severe and up by default
        var state = NotificationState()
        let pass = start.addingTimeInterval(Poll.interval)
        let both = Poll.merged(report(nyc, check: .checked(start)),
                               alerts: [warning("advisory", .moderate, event: "Wind Advisory"), warning("storm", .severe, event: "Severe Thunderstorm Warning")],
                               check: .checked(pass), now: pass)
        XCTAssertEqual(NotificationPlanner.planAlerts(both, locationName: "New York", prefs: prefs, state: &state, now: pass,
                                                      timeZone: ny, timeLabel: timeLabel).map(\.alertID), ["storm"])
        // Quiet hours let Severe and Extreme warnings through, from the pass as from a full refresh. An advisory waits.
        let night = start.addingTimeInterval(14 * 3600) // 11:30 PM
        var nightState = NotificationState()
        let atNight = Poll.merged(report(nyc, check: .checked(night.addingTimeInterval(-200)), madeAt: night.addingTimeInterval(-200)),
                                  alerts: [warning("storm", .severe, event: "Severe Thunderstorm Warning", ends: night.addingTimeInterval(3600)),
                                           warning("advisory", .moderate, event: "Wind Advisory", ends: night.addingTimeInterval(3600)),
                                           warning("tornado", .extreme, ends: night.addingTimeInterval(3600))],
                                  check: .checked(night), now: night)
        var everything = prefs; everything.minimumSeverity = .minor
        XCTAssertEqual(NotificationPlanner.planAlerts(atNight, locationName: "New York", prefs: everything, state: &nightState, now: night,
                                                      timeZone: ny, timeLabel: timeLabel).map(\.alertID), ["tornado", "storm"])
        // Switched off, the planner sends nothing (and the pass wouldn't have run).
        prefs.alerts = false
        var offState = NotificationState()
        XCTAssertTrue(NotificationPlanner.planAlerts(both, locationName: "New York", prefs: prefs, state: &offState, now: pass,
                                                     timeZone: ny, timeLabel: timeLabel).isEmpty)
    }

    /// The pass plans from a forecast made at the last full refresh. A rain notice from that older nowcast waits.
    func testThePassNeverSendsARainNotice() {
        var prefs = warningsOn; prefs.rain = true
        let first = (start.timeIntervalSince1970 / 900).rounded(.down) * 900 + 900
        let rainSoon = [0, 0, 0.3, 0.6, 0.5, 0.2].enumerated().map {
            MinutelyPrecipitation(time: Date(timeIntervalSince1970: first + Double($0.offset) * 900), precipitation: $0.element)
        }
        let wet = report(nyc, check: .checked(start), alerts: [warning("tornado")], minutely: rainSoon)
        var full = NotificationState()
        XCTAssertEqual(NotificationPlanner.plan(wet, locationName: "New York", prefs: prefs, state: &full, now: start,
                                                timeZone: ny, timeLabel: timeLabel).map(\.kind), [.alert, .rainStart],
                       "a full refresh sends both")
        var passState = NotificationState()
        XCTAssertEqual(NotificationPlanner.planAlerts(wet, locationName: "New York", prefs: prefs, state: &passState, now: start,
                                                      timeZone: ny, timeLabel: timeLabel).map(\.kind), [.alert])
        XCTAssertNil(passState.rain[nyc.id], "so the full refresh can still send it")
        XCTAssertEqual(NotificationPlanner.plan(wet, locationName: "New York", prefs: prefs, state: &passState, now: start,
                                                timeZone: ny, timeLabel: timeLabel).map(\.kind), [.rainStart])
    }

    // MARK: What the service asks for

    private func feature(_ event: String, ends minutes: Double = 120) -> String {
        func at(_ m: Double) -> String { ISO8601DateFormatter().string(from: start.addingTimeInterval(m * 60)) }
        return #"{"properties":{"id":"\#(event)","event":"\#(event)","severity":"Extreme","status":"Actual","effective":"\#(at(-90))","onset":"\#(at(-60))","ends":"\#(at(minutes))"}}"#
    }

    private func feed(_ features: String...) -> Data { Data(#"{"features":[\#(features.joined(separator: ","))]}"#.utf8) }

    private func service(_ clock: TestClock, warnings: @escaping @Sendable () throws -> Data) -> (WeatherService, RecordingHTTPClient) {
        let http = RecordingHTTPClient { url in
            if url.path.hasPrefix("/alerts") { return try warnings() }
            return try await MockHTTPClient().get(url, headers: [:])
        }
        return (WeatherService(client: http, cache: ResponseCache(directory: nil, now: { clock.now }), now: { clock.now }), http)
    }

    private func alertRequests(_ http: RecordingHTTPClient) -> Int { http.urls.filter { $0.path.hasPrefix("/alerts") }.count }

    func testThePassAsksNWSForWarningsAndNothingElse() async throws {
        let clock = TestClock(start), tornado = feed(feature("Tornado Warning"))
        let (service, http) = service(clock) { tornado }
        let answer = await service.alerts(for: nyc)
        XCTAssertEqual(answer?.alerts.map(\.event), ["Tornado Warning"])
        XCTAssertEqual(answer?.check, .checked(start))
        XCTAssertEqual(http.urls.count, 1, "no forecast, no air quality, no radar, no /points lookup")
        XCTAssertEqual(http.urls.first?.host, "api.weather.gov")
        XCTAssertEqual(http.urls.first?.path.hasPrefix("/alerts"), true)
        // No warning service for the place: nothing is asked at all.
        let abroad = await service.alerts(for: london)
        XCTAssertNil(abroad)
        XCTAssertEqual(http.urls.count, 1)
    }

    func testACopyYoungerThanTwoMinutesAnswersWithoutARequest() async throws {
        let clock = TestClock(start), tornado = feed(feature("Tornado Warning"))
        let (service, http) = service(clock) { tornado }
        _ = await service.alerts(for: nyc)
        clock.now = start.addingTimeInterval(Poll.recent - 1)
        let reused = await service.alerts(for: nyc)
        XCTAssertEqual(reused?.check, .checked(start), "it says when it was downloaded, not when it was asked for")
        XCTAssertEqual(alertRequests(http), 1)
        // The next pass is a real request, though a full refresh would still be happy with the copy.
        clock.now = start.addingTimeInterval(Poll.interval)
        let again = await service.alerts(for: nyc)
        XCTAssertEqual(again?.check, .checked(clock.now))
        XCTAssertEqual(alertRequests(http), 2)
    }

    /// The pass and a full refresh ask about the same point, so each uses the other's copy.
    func testThePassAndAFullRefreshShareOneCopy() async throws {
        let clock = TestClock(start), tornado = feed(feature("Tornado Warning"))
        let (service, http) = service(clock) { tornado }
        let here = WeatherLocation(id: WeatherLocation.currentLocationID, name: "New York",
                                   coordinate: Coordinate(latitude: 40.7128, longitude: -74.0060),
                                   timeZoneIdentifier: "America/New_York", isCurrentLocation: true, countryCode: "US")
        for city in [nyc, here] {
            http.resetURLs()
            let full = try await service.report(for: city)
            XCTAssertEqual(alertRequests(http), 1, city.id)
            // A pass a minute after the refresh costs nothing, and the planner wouldn't have asked anyway.
            clock.now = clock.now.addingTimeInterval(60)
            XCTAssertEqual(Poll.due(now: clock.now, cities: [city], notifyIDs: [city.id], prefs: warningsOn, authorized: true,
                                    reports: [city.id: full]), [], city.id)
            let answer = await service.alerts(for: city)
            XCTAssertEqual(answer?.check, full.alertCheck, city.id)
            XCTAssertEqual(alertRequests(http), 1, city.id)
            // A pass later on asks once, and the full refresh two minutes after it reuses that.
            clock.now = clock.now.addingTimeInterval(Poll.interval)
            _ = await service.alerts(for: city)
            XCTAssertEqual(alertRequests(http), 2, city.id)
            clock.now = clock.now.addingTimeInterval(120)
            let next = try await service.report(for: city, forceRefresh: false)
            XCTAssertEqual(alertRequests(http), 2, city.id)
            XCTAssertEqual(next.alertCheck, .checked(clock.now.addingTimeInterval(-120)), city.id)
            clock.now = clock.now.addingTimeInterval(3600)
        }
    }

    /// Half an hour of passes for two cities, one of which notifies: ten small requests, all for that city's
    /// warnings, and the report on screen follows them.
    func testHalfAnHourOfPassesEndToEnd() async throws {
        final class Feed: @unchecked Sendable { var data = Data() }
        let clock = TestClock(start), source = Feed()
        source.data = feed()
        let (service, http) = service(clock) { source.data }
        var reports = [nyc.id: try await service.report(for: nyc), chicago.id: try await service.report(for: chicago)]
        let made = reports[nyc.id]?.fetchedAt
        http.resetURLs()
        var state = NotificationState()
        var sent: [PlannedNotification] = []
        for pass in 1...10 {
            clock.now = start.addingTimeInterval(Double(pass) * Poll.interval)
            if pass == 4 { source.data = feed(feature("Tornado Warning")) }
            if pass == 8 { source.data = feed() }
            for city in Poll.due(now: clock.now, cities: [nyc, chicago], notifyIDs: [nyc.id], prefs: warningsOn,
                                 authorized: true, reports: reports) {
                guard let answer = await service.alerts(for: city), let shown = reports[city.id] else { continue }
                let merged = Poll.merged(shown, alerts: answer.alerts, check: answer.check, now: clock.now)
                reports[city.id] = merged
                sent += NotificationPlanner.planAlerts(merged, locationName: city.name, prefs: warningsOn, state: &state,
                                                       now: clock.now, timeZone: ny, timeLabel: timeLabel)
            }
            XCTAssertEqual(reports[nyc.id]?.activeAlerts(at: clock.now).map(\.event), (4..<8).contains(pass) ? ["Tornado Warning"] : [],
                           "pass \(pass)")
            XCTAssertEqual(reports[nyc.id]?.alertCheck, .checked(clock.now), "pass \(pass)")
        }
        XCTAssertEqual(http.urls.count, 10)
        XCTAssertEqual(alertRequests(http), 10)
        XCTAssertEqual(Set(http.urls.map(\.absoluteString)).count, 1, "one city, one address")
        XCTAssertEqual(sent.map(\.title), ["Tornado Warning · New York"], "once, at the pass that found it")
        XCTAssertEqual(reports[chicago.id]?.alertCheck, .checked(start), "a city that doesn't notify waits for its refresh")
        XCTAssertEqual(reports[nyc.id]?.fetchedAt, made, "the forecast was never reloaded")
    }

    func testWhenNWSCannotBeReachedTheReportSaysSo() async throws {
        final class Line: @unchecked Sendable { var isDown = false }
        let clock = TestClock(start), line = Line(), tornado = feed(feature("Tornado Warning", ends: 300))
        let (service, http) = service(clock) { if line.isDown { throw URLError(.timedOut) }; return tornado }
        var shown = try await service.report(for: nyc)
        XCTAssertEqual(shown.alertCheck, .checked(start))
        line.isDown = true
        // Three minutes on the copy is still counted as current, so nothing changes.
        clock.now = start.addingTimeInterval(Poll.interval)
        var answer = await service.alerts(for: nyc)
        XCTAssertEqual(answer?.check, .checked(start))
        XCTAssertEqual(Poll.merged(shown, alerts: answer?.alerts ?? [], check: answer?.check ?? .notCovered, now: clock.now), shown)
        // After twenty minutes of failures the warning is still shown, with the note that it couldn't be checked.
        clock.now = start.addingTimeInterval(21 * 60)
        answer = await service.alerts(for: nyc)
        XCTAssertEqual(answer?.check, .failed(start))
        shown = Poll.merged(shown, alerts: answer?.alerts ?? [], check: answer?.check ?? .notCovered, now: clock.now)
        XCTAssertEqual(shown.activeAlerts(at: clock.now).map(\.event), ["Tornado Warning"])
        XCTAssertEqual(AlertCheckText.note(shown)?.hasPrefix("Couldn't check for weather warnings since "), true)
        XCTAssertGreaterThan(alertRequests(http), 1)
        // Back again: current, and no note.
        line.isDown = false
        clock.now = clock.now.addingTimeInterval(Poll.interval)
        answer = await service.alerts(for: nyc)
        shown = Poll.merged(shown, alerts: answer?.alerts ?? [], check: answer?.check ?? .notCovered, now: clock.now)
        XCTAssertEqual(shown.alertCheck, .checked(clock.now))
        XCTAssertNil(AlertCheckText.note(shown))
        // A city never checked, with NWS down: an empty answer that says it's unknown.
        line.isDown = true
        let never = await service.alerts(for: chicago)
        XCTAssertEqual(never?.alerts, [])
        XCTAssertEqual(never?.check, .failed(nil))
    }

    /// NWS says "slow down": the warnings' own back-off holds, and the passes inside it send nothing.
    func testThePassRespectsASlowDownFromNWS() async throws {
        final class Line: @unchecked Sendable { var isBusy = false }
        let clock = TestClock(start), line = Line(), none = feed()
        let (service, http) = service(clock) {
            if line.isBusy { throw HTTPError.throttled(503, URL(string: "https://api.weather.gov/alerts")!, retryAfter: 600) }
            return none
        }
        _ = await service.alerts(for: nyc)
        line.isBusy = true
        clock.now = start.addingTimeInterval(Poll.interval)
        _ = await service.alerts(for: nyc)
        XCTAssertEqual(alertRequests(http), 2)
        clock.now = start.addingTimeInterval(2 * Poll.interval)
        let held = await service.alerts(for: nyc)
        XCTAssertEqual(alertRequests(http), 2, "inside the ten minutes NWS asked for")
        XCTAssertEqual(held?.check, .checked(start), "the copy from six minutes ago still counts")
        line.isBusy = false
        clock.now = start.addingTimeInterval(600 + Poll.interval + 1)
        let after = await service.alerts(for: nyc)
        XCTAssertEqual(alertRequests(http), 3)
        XCTAssertEqual(after?.check, .checked(clock.now))
    }
}
