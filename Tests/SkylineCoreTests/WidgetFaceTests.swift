import Foundation
import XCTest
@testable import SkylineCore

/// The widget's three shared rules (audit item 12): the header and the hourly strip agree on "now", a download
/// that changes nothing visible doesn't spend a timeline reload, and a widget given a city of its own shows that
/// city or falls back sensibly.
final class WidgetFaceTests: XCTestCase {
    private let midnight = Date(timeIntervalSince1970: 1_791_691_200) // Oct 11 2026 in New York
    private var morning: Date { clock(9, 30) }

    private func clock(_ hour: Int, _ minute: Int = 0) -> Date { midnight.addingTimeInterval(Double(hour) * 3600 + Double(minute) * 60) }

    private let place = WeatherLocation(name: "New York", region: "New York", country: "United States",
                                        coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                        timeZoneIdentifier: "America/New_York", countryCode: "US")

    /// Two days from midnight. Hour `h` is `h` °C. Now it's `celsius` and light rain.
    private func report(at now: Date, celsius: Double = 18.4, mode: ForecastMode = .blend, alerts: [WeatherAlert] = [],
                        rainAfterMinutes: Int? = nil, hourOffset: Double = 0) -> WeatherReport {
        let hours: [HourlyForecast] = (0...48).map {
            HourlyForecast(time: clock($0), temperature: Double($0) + hourOffset, precipitationProbability: 10, precipitation: 0,
                           weatherCode: 3, isDay: true, pressure: 1010)
        }
        let current = CurrentConditions(time: now, temperature: celsius, apparentTemperature: celsius, humidity: 60, dewPoint: nil,
                                        weatherCode: 61, isDay: true, precipitation: 0, cloudCover: nil, pressure: 1010, windSpeed: 5,
                                        windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        // Eight quarters ahead, as the app asks for.
        let quarter: Double = (now.timeIntervalSince1970 / 900).rounded(.down) * 900
        let minutely: [MinutelyPrecipitation] = (1...8).map { index in
            let time = Date(timeIntervalSince1970: quarter + Double(index) * 900)
            let wet: Bool = rainAfterMinutes.map { time.timeIntervalSince(now) >= Double($0) * 60 } ?? false
            return MinutelyPrecipitation(time: time, precipitation: wet ? 1.2 : 0)
        }
        var out = WeatherReport(location: place, fetchedAt: now, timeZoneIdentifier: "America/New_York", current: current, hourly: hours,
                                daily: (0..<3).map { DailyForecast(date: clock($0 * 24), weatherCode: 3, high: 20, low: 10) },
                                minutely: minutely, alerts: alerts)
        out.forecastMode = mode
        return out
    }

    private func snapshot(at now: Date, name: String = "New York", units: DisplayUnits = .metric, celsius: Double = 18.4,
                          mode: ForecastMode = .blend, alerts: [WeatherAlert] = [], rainAfterMinutes: Int? = nil,
                          hourOffset: Double = 0) -> WidgetSnapshot {
        WidgetSnapshot(report: report(at: now, celsius: celsius, mode: mode, alerts: alerts, rainAfterMinutes: rainAfterMinutes,
                                      hourOffset: hourOffset),
                       locationName: name, units: units, now: now)
    }

    private func warning(_ event: String, _ severity: AlertSeverity = .extreme, ends: Date) -> WeatherAlert {
        WeatherAlert(id: event, event: event, headline: event, severity: severity, urgency: nil, areaDescription: nil,
                     description: nil, instruction: nil, effective: nil, expires: nil, ends: ends, senderName: nil)
    }

    // MARK: The header and the strip agree on "now"

    /// The header used to keep the snapshot's own temperature while the strip's "Now" moved on to the forecast
    /// for the hour under way: 18° above 11° once the app had been quit for an hour.
    func testTheHeaderAndTheStripShowTheSameNowAtEveryAge() {
        for mode in [ForecastMode.blend, .nwsOnly, .metNorwayOnly] {
            let shot: WidgetSnapshot = snapshot(at: morning, mode: mode)
            for minutes in [0, 15, 45, 59, 60, 61, 90, 121, 180, 600, 1400] {
                let later: Date = morning.addingTimeInterval(Double(minutes) * 60)
                let header: WidgetSnapshot.Hour = shot.nowHour(at: later)
                let first: WidgetSnapshot.Hour? = shot.strip(from: later, count: WidgetFace.stripCount).first
                XCTAssertEqual(header.temperature, first?.temperature, "\(mode), \(minutes) min")
                XCTAssertEqual(header.weatherCode, first?.weatherCode, "\(mode), \(minutes) min")
                XCTAssertEqual(header.isDay, first?.isDay, "\(mode), \(minutes) min")
                let face: WidgetFace = shot.face(at: later)
                XCTAssertEqual(face.temperature, face.strip.first?.temperature, "\(mode), \(minutes) min")
                XCTAssertEqual(face.weatherCode, face.strip.first?.weatherCode, "\(mode), \(minutes) min")
            }
        }
    }

    func testNowIsTheReadingWhileFreshAndTheHourUnderWayOnceItIsOld() {
        let shot: WidgetSnapshot = snapshot(at: morning)
        XCTAssertEqual(shot.nowHour(at: morning).temperature, 18.4)
        XCTAssertEqual(shot.nowHour(at: morning.addingTimeInterval(59 * 60)).temperature, 18.4)
        XCTAssertEqual(shot.nowHour(at: morning).weatherCode, 61)
        // 11:30 AM, two hours on: the blend names 11 to 12 by its end.
        let later: WidgetSnapshot.Hour = shot.nowHour(at: clock(11, 30))
        XCTAssertEqual(later.temperature, 12)
        XCTAssertEqual(later.weatherCode, 3)
        XCTAssertEqual(later.time, clock(11, 30))
        XCTAssertEqual(shot.face(at: clock(11, 30)).temperature, "12°")
        XCTAssertEqual(snapshot(at: morning, mode: .nwsOnly).nowHour(at: clock(11, 30)).temperature, 11, "a backup names it by its start")
    }

    /// With no hours left, both fall back to the reading, and the footer says how old it is.
    func testWithNoHoursLeftNowIsTheOldReading() {
        let shot: WidgetSnapshot = snapshot(at: morning)
        let muchLater: Date = clock(24 * 5)
        XCTAssertEqual(shot.strip(from: muchLater, count: 6), [])
        XCTAssertEqual(shot.nowHour(at: muchLater).temperature, 18.4)
        XCTAssertEqual(shot.nowHour(at: muchLater).weatherCode, 61)
        XCTAssertTrue(shot.face(at: muchLater).isStale)
    }

    // MARK: Is a reload worth it

    func testTheFirstSnapshotAlwaysReloads() {
        XCTAssertTrue(WidgetReload.isNeeded(shown: nil, next: snapshot(at: morning), now: morning))
    }

    /// The ordinary case: ten minutes on, the same forecast with a new download time.
    func testADownloadThatChangesNothingVisibleDoesNotReload() {
        let shown: WidgetSnapshot = snapshot(at: morning)
        for minutes in [1, 5, 10, 15, 20, 29] {
            let now: Date = morning.addingTimeInterval(Double(minutes) * 60)
            let next: WidgetSnapshot = snapshot(at: now)
            XCTAssertNotEqual(shown, next, "the files do differ: the download time, and the quarters ahead")
            XCTAssertFalse(WidgetReload.isNeeded(shown: shown, next: next, now: now), "\(minutes) min")
        }
        // A reading that moved by less than the widget prints.
        let now: Date = morning.addingTimeInterval(600)
        XCTAssertFalse(WidgetReload.isNeeded(shown: shown, next: snapshot(at: now, celsius: 18.2), now: now))
        XCTAssertFalse(WidgetReload.isNeeded(shown: shown, next: shown, now: now))
    }

    func testAWarningAlwaysReloads() {
        let now: Date = morning.addingTimeInterval(180)
        let calm: WidgetSnapshot = snapshot(at: morning)
        let tornado: WidgetSnapshot = snapshot(at: now, alerts: [warning("Tornado Warning", ends: clock(10, 30))])
        XCTAssertEqual(tornado.alert, "Tornado Warning")
        XCTAssertTrue(WidgetReload.isNeeded(shown: calm, next: tornado, now: now), "a new warning")
        XCTAssertTrue(WidgetReload.isNeeded(shown: tornado, next: snapshot(at: now.addingTimeInterval(180)), now: now.addingTimeInterval(180)),
                      "a warning withdrawn")
        let other: WidgetSnapshot = snapshot(at: now, alerts: [warning("Flash Flood Warning", ends: clock(10, 30))])
        XCTAssertTrue(WidgetReload.isNeeded(shown: tornado, next: other, now: now), "a different warning")
        // The same warning, now ending sooner: the widget has to take it down at the new time.
        let shorter: WidgetSnapshot = snapshot(at: now, alerts: [warning("Tornado Warning", ends: clock(9, 50))])
        XCTAssertTrue(WidgetReload.isNeeded(shown: tornado, next: shorter, now: now), "ends 40 minutes sooner")
        let longer: WidgetSnapshot = snapshot(at: now, alerts: [warning("Tornado Warning", ends: clock(10, 40))])
        XCTAssertTrue(WidgetReload.isNeeded(shown: tornado, next: longer, now: now), "extended")
        // And the same warning unchanged is not a reason.
        let same: WidgetSnapshot = snapshot(at: now.addingTimeInterval(180), alerts: [warning("Tornado Warning", ends: clock(10, 30))])
        XCTAssertFalse(WidgetReload.isNeeded(shown: tornado, next: same, now: now.addingTimeInterval(180)))
    }

    func testAnythingTheWidgetPrintsReloads() {
        let now: Date = morning.addingTimeInterval(600)
        let shown: WidgetSnapshot = snapshot(at: morning)
        XCTAssertTrue(WidgetReload.isNeeded(shown: shown, next: snapshot(at: now, celsius: 19.6), now: now), "18° to 20°")
        XCTAssertTrue(WidgetReload.isNeeded(shown: shown, next: snapshot(at: now, hourOffset: 1), now: now), "the hours ahead")
        XCTAssertTrue(WidgetReload.isNeeded(shown: shown, next: snapshot(at: now, name: "Chicago"), now: now), "another city")
        XCTAssertTrue(WidgetReload.isNeeded(shown: shown, next: snapshot(at: now, units: .imperial), now: now), "the units")
        XCTAssertTrue(WidgetReload.isNeeded(shown: shown, next: snapshot(at: now, rainAfterMinutes: 30), now: now), "rain on the way")
        var days: WidgetSnapshot = snapshot(at: now)
        days.days[1].high = 27
        XCTAssertTrue(WidgetReload.isNeeded(shown: shown, next: days, now: now), "tomorrow's high")
        var code: WidgetSnapshot = snapshot(at: now)
        code.weatherCode = 0
        XCTAssertTrue(WidgetReload.isNeeded(shown: shown, next: code, now: now), "the sky")
    }

    /// The widget's "Now" and its "Updated…" line depend on how old its data is, so it is never left more than
    /// half an hour behind, even when nothing else moved.
    func testTheWidgetIsNeverLeftMoreThanHalfAnHourBehind() {
        let shown: WidgetSnapshot = snapshot(at: morning)
        let justUnder: Date = morning.addingTimeInterval(WidgetReload.maxDataLag - 1)
        XCTAssertFalse(WidgetReload.isNeeded(shown: shown, next: snapshot(at: justUnder), now: justUnder))
        let at: Date = morning.addingTimeInterval(WidgetReload.maxDataLag)
        XCTAssertTrue(WidgetReload.isNeeded(shown: shown, next: snapshot(at: at), now: at))
        XCTAssertLessThan(WidgetReload.maxDataLag, 3600, "before \"Now\" would switch to the forecast hour")
        // Older data than the widget holds (a saved copy shown while offline): it has to show that.
        XCTAssertTrue(WidgetReload.isNeeded(shown: snapshot(at: at), next: shown, now: at.addingTimeInterval(60)))
    }

    /// Six downloads an hour used to mean six reloads an hour. A steady afternoon now costs two.
    func testASteadyHourCostsTwoReloadsNotSix() {
        var shown: WidgetSnapshot = snapshot(at: morning)
        var reloads = 0
        for step in 1...6 {
            let now: Date = morning.addingTimeInterval(Double(step) * 600)
            let next: WidgetSnapshot = snapshot(at: now)
            if WidgetReload.isNeeded(shown: shown, next: next, now: now) {
                reloads += 1
                shown = next
            }
        }
        XCTAssertEqual(reloads, 2)
    }

    func testTheCalmLineDoesNotCountButRainDoes() {
        XCTAssertEqual(WidgetFace.settled("No rain in the next 90 minutes"), "")
        XCTAssertEqual(WidgetFace.settled("No rain or snow in the next hour"), "")
        XCTAssertEqual(WidgetFace.settled("No snow in the next few minutes"), "")
        XCTAssertEqual(WidgetFace.settled(""), "")
        XCTAssertEqual(WidgetFace.settled("Rain starting in about 20 min"), "Rain starting in about 20 min")
        XCTAssertEqual(WidgetFace.settled("Rain continuing for the next 90 minutes"), WidgetFace.settled("Rain continuing for the next hour"))
        XCTAssertNotEqual(WidgetFace.settled("Rain continuing for the next hour"), "")
        // The fixture really does print the calm line, so the test above isn't passing on an empty one.
        XCTAssertTrue(snapshot(at: morning).rainLine(at: morning).hasPrefix("No rain in the next"), snapshot(at: morning).rainLine(at: morning))
        XCTAssertNotEqual(snapshot(at: morning, rainAfterMinutes: 30).face(at: morning).rainLine, "")
    }

    // MARK: A widget with a city of its own

    private func city(_ index: Int) -> WeatherLocation {
        WeatherLocation(name: "City \(index)", region: "Region", country: "Country",
                        coordinate: Coordinate(latitude: 10 + Double(index), longitude: 20 + Double(index)))
    }

    func testTheCityListIsACopyOfTheSidebar() throws {
        let here = WeatherLocation(id: WeatherLocation.currentLocationID, name: "Springfield", region: "Region", country: "Country",
                                   coordinate: Coordinate(latitude: 1, longitude: 2), isCurrentLocation: true)
        XCTAssertTrue(here.isCurrentLocation)
        let list = WidgetCityList(locations: [here, city(1), city(2), city(1)], menuBarID: city(2).id)
        XCTAssertEqual(list.cities.map(\.name), ["My Location", "City 1", "City 2"], "sidebar order, each once")
        XCTAssertEqual(list.cities.map(\.id), [here.id, city(1).id, city(2).id])
        XCTAssertNil(list.cities[0].detail)
        XCTAssertEqual(list.cities[1].detail, city(1).subtitle)
        XCTAssertEqual(list.menuBarID, city(2).id)
        XCTAssertTrue(list.contains(city(1).id))
        XCTAssertFalse(list.contains(city(3).id))

        let data: Data = try list.encoded()
        XCTAssertEqual(WidgetCityList.decode(data), list)
        XCTAssertEqual(try list.encoded(), data, "the same list writes the same bytes, so an unchanged one isn't rewritten")
        XCTAssertNil(WidgetCityList.decode(Data("not json".utf8)))
        var newer = list
        newer.version = WidgetCityList.version + 1
        XCTAssertNil(WidgetCityList.decode(try newer.encoded()), "a format this widget doesn't know")
    }

    func testEachCityHasItsOwnFileBesideTheMenuBarOne() {
        let ids: [String] = [city(1).id, city(2).id, WeatherLocation.currentLocationID, "40.7128,-74.0060", "40.7128,-74.006",
                             "a/b", "a_b", "a:b", "../../etc/passwd", "", String(repeating: "x", count: 300)]
        let names: [String] = ids.map(WidgetSnapshot.cityFileName)
        XCTAssertEqual(Set(names).count, ids.count, "no two cities share a file: \(names)")
        for name in names {
            XCTAssertTrue(name.hasPrefix(WidgetSnapshot.cityFilePrefix), name)
            XCTAssertTrue(name.hasSuffix(".json"), name)
            XCTAssertLessThan(name.count, 100, name)
            XCTAssertNil(name.range(of: #"[^A-Za-z0-9._-]"#, options: .regularExpression), "safe as a file name: \(name)")
            XCTAssertFalse(name.contains(".."), name)
            XCTAssertNotEqual(name, WidgetSnapshot.fileName)
            XCTAssertNotEqual(name, WidgetCityList.fileName)
        }
        XCTAssertEqual(WidgetSnapshot.cityFileName(id: city(1).id), WidgetSnapshot.cityFileName(id: city(1).id), "the same on every launch")
        XCTAssertEqual(WidgetSnapshot.cityFileName(id: "abc"), "widget-city-abc-e71fa2190541574b.json", "FNV-1a of the id, so it can't drift")
        let home = URL(fileURLWithPath: "/tmp/skyline-widget-home", isDirectory: true)
        XCTAssertEqual(WidgetSnapshot.cityFileURL(id: "abc", home: home).deletingLastPathComponent(),
                       WidgetSnapshot.fileURL(home: home).deletingLastPathComponent(), "the one folder the widget may read")
        XCTAssertEqual(WidgetCityList.fileURL(home: home).deletingLastPathComponent(),
                       WidgetSnapshot.fileURL(home: home).deletingLastPathComponent())
        XCTAssertFalse(WidgetCityList.fileName.hasPrefix(WidgetSnapshot.cityFilePrefix), "or the app's tidy-up would delete the list")
        XCTAssertFalse(WidgetSnapshot.fileName.hasPrefix(WidgetSnapshot.cityFilePrefix))
    }

    func testWhichSnapshotAWidgetShows() {
        let menuBar: WidgetSnapshot = snapshot(at: morning, name: "City 1")
        let own: WidgetSnapshot = snapshot(at: morning, name: "City 2", celsius: 3)
        let list = WidgetCityList(locations: [city(1), city(2), city(3)], menuBarID: city(1).id)
        let files: [String: WidgetSnapshot] = [city(2).id: own]
        typealias Shown = WidgetCityChoice.Resolution
        // No city chosen: what the widget has always shown.
        XCTAssertEqual(resolve(nil, list, files, menuBar), Shown(snapshot: menuBar, source: .menuBar))
        XCTAssertEqual(resolve("", list, files, menuBar), Shown(snapshot: menuBar, source: .menuBar))
        XCTAssertEqual(resolve(nil, nil, [:], menuBar), Shown(snapshot: menuBar, source: .menuBar))
        // Its own city.
        XCTAssertEqual(resolve(city(2).id, list, files, menuBar), Shown(snapshot: own, source: .chosen))
        // The menu-bar city chosen by name, before its own file exists.
        XCTAssertEqual(resolve(city(1).id, list, files, menuBar), Shown(snapshot: menuBar, source: .chosen))
        // In the list with no forecast yet: it says to open Skyline, and doesn't show some other city's weather.
        XCTAssertEqual(resolve(city(3).id, list, files, menuBar), Shown(snapshot: nil, source: .waiting))
        // Removed from Skyline: the menu-bar city, even though its old file is still lying there.
        let removed = WidgetCityList(locations: [city(1), city(3)], menuBarID: city(1).id)
        XCTAssertEqual(resolve(city(2).id, removed, files, menuBar), Shown(snapshot: menuBar, source: .removed))
        XCTAssertEqual(resolve("never-saved", list, files, menuBar), Shown(snapshot: menuBar, source: .removed))
        // No list to check against: its own file if there is one, else the menu-bar city.
        XCTAssertEqual(resolve(city(2).id, nil, files, menuBar), Shown(snapshot: own, source: .chosen))
        XCTAssertEqual(resolve(city(3).id, nil, files, menuBar), Shown(snapshot: menuBar, source: .removed))
        // Nothing written at all yet.
        XCTAssertEqual(resolve(nil, list, files, nil), Shown(snapshot: nil, source: .menuBar))
        XCTAssertEqual(resolve("never-saved", list, files, nil), Shown(snapshot: nil, source: .removed))
    }

    private func resolve(_ chosen: String?, _ list: WidgetCityList?, _ files: [String: WidgetSnapshot],
                         _ menuBar: WidgetSnapshot?) -> WidgetCityChoice.Resolution {
        WidgetCityChoice.resolve(chosenID: chosen, list: list, snapshot: { files[$0] }, menuBar: { menuBar })
    }
}
