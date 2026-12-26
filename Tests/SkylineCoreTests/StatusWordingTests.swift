import Foundation
import XCTest
@testable import SkylineCore

/// Two lines people read or hear without opening the app: the updater's status in Settings (audit item 11) and
/// what the menu-bar item says to VoiceOver and in its tooltip (audit item 13).
final class StatusWordingTests: XCTestCase {
    private typealias Status = AutoUpdateStatus

    private let checked = "Dec 26, 2026 at 9:41 AM"

    // MARK: The updater's line

    /// Every outcome the updater can report, with and without a build and a check time, switched on and off.
    private func everyLine() -> [(reason: AutoUpdateReason?, line: Status.Line)] {
        var out: [(AutoUpdateReason?, Status.Line)] = []
        let reasons: [AutoUpdateReason?] = AutoUpdateReason.allCases.map { $0 } + [nil]
        let builds: [(Int, Int)] = [(0, 0), (352, 351), (351, 351), (0, 351)]
        for reason in reasons {
            for (build, installed) in builds {
                for lastCheck in [checked, nil] as [String?] {
                    for enabled in [true, false] {
                        out.append((reason, Status.line(reason: reason, build: build, installedBuild: installed,
                                                        lastCheck: lastCheck, enabled: enabled)))
                    }
                }
            }
        }
        return out
    }

    func testEveryReasonHasASentenceAndNoCodeLeaks() {
        XCTAssertGreaterThanOrEqual(AutoUpdateReason.allCases.count, 25, "the list this test walks")
        // Words that only mean something to whoever wrote the updater.
        let jargon: [String] = ["symlink", "translocat", "preflight", "probe", "sidecar", "reason=", "in flight", "inflight", "dest "]
        for (reason, line) in everyLine() {
            let name = reason?.rawValue ?? "none yet"
            XCTAssertFalse(line.text.isEmpty, name)
            XCTAssertFalse(Status.leaksCode(line.text), "\(name): \(line.text)")
            XCTAssertFalse(line.text.contains("_"), "\(name): \(line.text)")
            XCTAssertFalse(line.text.contains("Last update check"), "\(name): \(line.text)")
            for word in jargon { XCTAssertFalse(line.text.lowercased().contains(word), "\(name) says “\(word)”: \(line.text)") }
            if let reason, reason.rawValue.contains("_") {
                XCTAssertFalse(line.text.lowercased().contains(reason.rawValue), "\(name): \(line.text)")
            }
            // A sentence: a capital to start and a full stop or an ellipsis to end.
            XCTAssertTrue(line.text.first?.isUppercase == true, "\(name): \(line.text)")
            XCTAssertTrue(line.text.hasSuffix(".") || line.text.hasSuffix("…"), "\(name): \(line.text)")
        }
    }

    /// The check that the test above relies on does catch the old line.
    func testTheLeakCheckCatchesTheOldWording() {
        for reason in AutoUpdateReason.allCases where reason.rawValue.contains("_") {
            XCTAssertTrue(Status.leaksCode("Last update check: \(reason.rawValue)."), reason.rawValue)
            XCTAssertTrue(Status.leaksCode("Stopped (\(reason.rawValue))"), reason.rawValue)
        }
        XCTAssertTrue(Status.leaksCode("Last update check: ok."))
        XCTAssertFalse(Status.leaksCode("You’re up to date. Last checked \(checked)."))
    }

    func testUpToDateSaysSoAndWhen() {
        for reason in [AutoUpdateReason.notNewer, .ok] {
            let line: Status.Line = Status.line(reason: reason, build: 351, installedBuild: 351, lastCheck: checked)
            XCTAssertEqual(line.text, "You’re up to date. Last checked \(checked).")
            XCTAssertEqual(line.tone, .fine)
        }
        XCTAssertEqual(Status.line(reason: .notNewer).text, "You’re up to date.")
    }

    func testAWaitingUpdateNamesItsBuildAndWhatItWaitsFor() {
        let window: Status.Line = Status.line(reason: .windowVisible, build: 352, installedBuild: 351, lastCheck: checked)
        XCTAssertEqual(window.text, "Build 352 is ready. It installs once Skyline’s windows have been closed for a couple of minutes.")
        XCTAssertEqual(window.tone, .waiting)
        let radar: Status.Line = Status.line(reason: .radarPlaying, build: 352, installedBuild: 351)
        XCTAssertEqual(radar.text, "Build 352 is ready. It installs once the radar is paused.")
        // No build number to give: it doesn't invent one, and never names the build already running.
        XCTAssertTrue(Status.line(reason: .quietPeriod).text.hasPrefix("A newer version is ready."))
        XCTAssertTrue(Status.line(reason: .dropdownOpen, build: 351, installedBuild: 351).text.hasPrefix("A newer version is ready."))
        XCTAssertEqual(Status.line(reason: .downloadRequested, build: 352, installedBuild: 351).text, "Build 352 is downloading from iCloud.")
        for reason in [AutoUpdateReason.windowVisible, .dropdownOpen, .quietPeriod, .radarPlaying, .scrubbing, .inFlight,
                       .notCurrent, .timedOut, .feedChanged, .downloadRequested] {
            XCTAssertEqual(Status.line(reason: reason, build: 352, installedBuild: 351).tone, .waiting, reason.rawValue)
        }
    }

    func testRealProblemsAreMarkedAndSayWhatToDo() {
        let problems: [AutoUpdateReason] = [.badBuild, .preflightFailed, .inconsistentFolder, .probeFailed, .installFailed,
                                            .destNotAllowed, .notShareIdentity, .notApp, .symlink, .parentNotWritable,
                                            .translocated, .readOnly, .releasesDirRefused]
        for reason in problems {
            XCTAssertEqual(Status.line(reason: reason, build: 352, installedBuild: 351).tone, .problem, reason.rawValue)
        }
        XCTAssertTrue(Status.line(reason: .translocated).text.contains("Move it to an Applications folder"))
        XCTAssertTrue(Status.line(reason: .releasesDirRefused).text.contains("iCloud Drive"))
        XCTAssertTrue(Status.line(reason: .badBuild, build: 352, installedBuild: 351).text.hasPrefix("Build 352 didn’t pass its check"))
        XCTAssertTrue(Status.line(reason: .badBuild).text.hasPrefix("The last build didn’t pass its check"))
        // Every reason is one of the three tones, and the three lists above and below cover all of them.
        let fine: [AutoUpdateReason] = [.notNewer, .ok, .disabled]
        let waiting: [AutoUpdateReason] = [.windowVisible, .dropdownOpen, .quietPeriod, .radarPlaying, .scrubbing, .inFlight,
                                           .notCurrent, .timedOut, .feedChanged, .downloadRequested]
        XCTAssertEqual(Set(problems + fine + waiting), Set(AutoUpdateReason.allCases))
        for reason in fine { XCTAssertEqual(Status.line(reason: reason).tone, .fine, reason.rawValue) }
    }

    func testSwitchedOffOnlyAProblemIsStillWorthSaying() {
        XCTAssertEqual(Status.line(reason: nil, enabled: false).text, "Automatic updates are off.")
        XCTAssertEqual(Status.line(reason: .notNewer, lastCheck: checked, enabled: false).text, "Automatic updates are off.")
        XCTAssertEqual(Status.line(reason: .windowVisible, build: 352, installedBuild: 351, enabled: false).text, "Automatic updates are off.")
        XCTAssertEqual(Status.line(reason: .disabled).text, "Automatic updates are off.")
        XCTAssertEqual(Status.line(reason: .installFailed, enabled: false).tone, .problem, "a manual update that failed")
        XCTAssertEqual(Status.line(reason: nil).text, "Automatic updates are on.")
        XCTAssertEqual(Status.line(reason: nil, lastCheck: checked).text, "Last checked \(checked).")
    }

    // MARK: The menu-bar item's words

    private let now = Date(timeIntervalSince1970: 1_791_725_400)

    private func report(celsius: Double, code: Int = 2, alerts: [WeatherAlert] = []) -> WeatherReport {
        let current = CurrentConditions(time: now, temperature: celsius, apparentTemperature: celsius, humidity: 60, dewPoint: nil,
                                        weatherCode: code, isDay: true, precipitation: 0, cloudCover: nil, pressure: nil,
                                        windSpeed: 5, windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        let place = WeatherLocation(name: "New York", region: "New York", country: "United States",
                                    coordinate: Coordinate(latitude: 40.7128, longitude: -74.0060),
                                    timeZoneIdentifier: "America/New_York", countryCode: "US")
        return WeatherReport(location: place, fetchedAt: now, timeZoneIdentifier: "America/New_York", current: current,
                             hourly: [], daily: [], minutely: [], alerts: alerts)
    }

    private func warning(_ event: String, _ severity: AlertSeverity, endsIn seconds: TimeInterval = 3600) -> WeatherAlert {
        WeatherAlert(id: event, event: event, headline: event, severity: severity, urgency: nil, areaDescription: nil,
                     description: nil, instruction: nil, effective: nil, expires: nil, ends: now.addingTimeInterval(seconds), senderName: nil)
    }

    func testTheLabelSaysTheTemperatureAndTheCity() {
        XCTAssertEqual(MenuBarSpokenLabel.text(temperature: "42°", city: "New York"), "Skyline — 42° in New York.")
        XCTAssertEqual(MenuBarSpokenLabel.text(temperature: "42°F", city: "New York", condition: "Partly Cloudy"),
                       "Skyline — 42°F in New York, Partly Cloudy.")
        XCTAssertEqual(MenuBarSpokenLabel.text(temperature: "42°F", city: "New York", condition: "Partly Cloudy", alert: "Tornado Warning"),
                       "Skyline — 42°F in New York, Partly Cloudy. Tornado Warning in effect.")
        XCTAssertEqual(MenuBarSpokenLabel.text(temperature: "42°F", city: nil), "Skyline — 42°F.")
        XCTAssertEqual(MenuBarSpokenLabel.text(temperature: "42°F", city: "  ", condition: "", alert: " "), "Skyline — 42°F.")
        XCTAssertEqual(MenuBarSpokenLabel.text(temperature: "42°F", city: "New York", isStale: true),
                       "Skyline — 42°F in New York. Not updated recently.")
    }

    func testBeforeTheFirstForecastItIsJustTheName() {
        XCTAssertEqual(MenuBarSpokenLabel.text(temperature: nil, city: "New York"), "Skyline")
        XCTAssertEqual(MenuBarSpokenLabel.text(temperature: " ", city: "New York", alert: "Tornado Warning"), "Skyline")
        XCTAssertEqual(MenuBarSpokenLabel.text(report: nil, city: "New York", units: .imperial, isStale: false, now: now), "Skyline")
    }

    func testTheLabelFollowsTheReportAndTheUnits() {
        let plain: WeatherReport = report(celsius: 5.6)
        let imperial: String = MenuBarSpokenLabel.text(report: plain, city: "New York", units: .imperial, isStale: false, now: now)
        XCTAssertEqual(imperial, "Skyline — 42°F in New York, \(plain.current.condition.description).")
        let metric: String = MenuBarSpokenLabel.text(report: plain, city: "My Location", units: .metric, isStale: false, now: now)
        XCTAssertTrue(metric.hasPrefix("Skyline — 6°C in My Location, "), metric)
        let warmer: String = MenuBarSpokenLabel.text(report: report(celsius: 10), city: "New York", units: .imperial, isStale: false, now: now)
        XCTAssertTrue(warmer.hasPrefix("Skyline — 50°F in New York"), "a new reading is a new label: \(warmer)")
    }

    func testTheLabelNamesTheMostSevereWarningInForce() {
        let stormy: WeatherReport = report(celsius: 5.6, alerts: [warning("Wind Advisory", .moderate), warning("Tornado Warning", .extreme),
                                                                 warning("Severe Thunderstorm Warning", .severe)])
        XCTAssertEqual(MenuBarSpokenLabel.topAlert(stormy, now: now), "Tornado Warning")
        XCTAssertTrue(MenuBarSpokenLabel.text(report: stormy, city: "New York", units: .imperial, isStale: false, now: now)
            .hasSuffix(" Tornado Warning in effect."))
        // One that has ended, and one below Moderate, aren't announced.
        let over: WeatherReport = report(celsius: 5.6, alerts: [warning("Tornado Warning", .extreme, endsIn: -60), warning("Special Statement", .minor)])
        XCTAssertNil(MenuBarSpokenLabel.topAlert(over, now: now))
        XCTAssertFalse(MenuBarSpokenLabel.text(report: over, city: "New York", units: .imperial, isStale: false, now: now).contains("in effect"))
    }
    func testOnlyActiveSevereAndExtremeWarningsMarkTheMenuBar() {
        XCTAssertFalse(MenuBarSpokenLabel.showsWarningMark(report: report(celsius: 5.6), now: now))
        for severity: AlertSeverity in [.unknown, .minor, .moderate] {
            XCTAssertFalse(MenuBarSpokenLabel.showsWarningMark(report: report(celsius: 5.6, alerts: [warning("Advisory", severity)]), now: now))
        }
        for severity: AlertSeverity in [.severe, .extreme] {
            XCTAssertTrue(MenuBarSpokenLabel.showsWarningMark(report: report(celsius: 5.6, alerts: [warning("Warning", severity)]), now: now))
            XCTAssertFalse(MenuBarSpokenLabel.showsWarningMark(report: report(celsius: 5.6, alerts: [warning("Warning", severity, endsIn: -60)]), now: now))
        }
    }
}
