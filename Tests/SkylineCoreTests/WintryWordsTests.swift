import Foundation
import XCTest
@testable import SkylineCore

/// The rain card, the notifications, the widget and the spoken answers name what falls: snow, sleet and freezing rain
/// aren't "rain". And no MET Norway symbol ends up as "Unknown" under a plain cloud (review section 4).
final class WintryWordsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_791_725_400) // 9:30 AM in New York, Oct 11 2026
    private let nyc = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                      coordinate: Coordinate(latitude: 40.71, longitude: -74.01), timeZoneIdentifier: "America/New_York")
    /// Dry until 10:00, then half an hour of something.
    private let startsAtTen: [Double] = [0, 0, 0.5, 0.6, 0, 0, 0, 0, 0]

    // MARK: The rain card

    func testTheRainCardNamesWhatFalls() {
        let cases: [(code: Int, temperature: Double, word: String)] = [
            (73, -3, "Snow"), (71, 1, "Snow"), (77, -5, "Snow"), (85, -1, "Snow"), (86, -1, "Snow"),
            (68, 1, "Sleet"), (69, 1, "Sleet"), (83, 1, "Sleet"), (84, 1, "Sleet"),
            (66, -1, "Freezing rain"), (67, -1, "Freezing rain"), (56, -1, "Freezing rain"),
            (95, 22, "Storms"), (61, 9, "Rain"), (53, 9, "Rain"), (81, 9, "Rain"),
            // A dry icon with a high chance goes by the temperature.
            (3, -4, "Snow"), (3, 1, "Rain or snow"), (3, 9, "Rain"),
        ]
        for (code, temperature, word) in cases {
            let later = report((0..<14).map { hour($0, temperature, chance: $0 == 6 ? 70 : 5, code: $0 == 6 ? code : 3) })
            XCTAssertEqual(card(later), "\(word) likely around 3 PM (70%)", "code \(code) at \(temperature)°")
            let soon = report((0..<14).map { hour($0, temperature, chance: $0 == 1 ? 70 : 5, code: $0 == 1 ? code : 3) })
            XCTAssertEqual(card(soon), "\(word) likely now (70%)", "code \(code) at \(temperature)°")
            let doubtful = report((0..<14).map { hour($0, temperature, chance: $0 == 6 ? 25 : 5, code: 3) })
            XCTAssertEqual(card(doubtful), "Small chance of \(kind(at: temperature)) (25%) in the next 12 hours")
        }
        let unlikely = report((0..<14).map { hour($0, 1, chance: $0 == 6 ? 25 : 5, code: $0 == 6 ? 73 : 3) })
        XCTAssertEqual(card(unlikely), "Small chance of snow (25%) in the next 12 hours")
    }

    func testADryDaySaysWhatIsNotComing() {
        XCTAssertEqual(card(report((0..<14).map { hour($0, -6, chance: 5) })), "No snow expected in the next 12 hours")
        XCTAssertEqual(card(report((0..<14).map { hour($0, Double($0) - 4, chance: 5) })), "No rain or snow expected in the next 12 hours")
        XCTAssertEqual(card(report((0..<14).map { hour($0, 9, chance: 5) })), "No rain expected in the next 12 hours")
        XCTAssertEqual(card(report((0..<14).map { hour($0, -6) })), "Chance of snow unavailable right now")
    }

    func testTheHeadlineSaysTheSame() {
        let snowy = report((0..<14).map { hour($0, -3, chance: $0 >= 6 ? 80 : 5, code: $0 >= 6 ? 73 : 3) })
        let headline = Briefing.headline(snowy, now: now, hourLabel: label, units: .metric)
        XCTAssertEqual(headline, "Snow likely around 3 PM (80%).")
        XCTAssertFalse(IntentText.weather(snowy, name: "NYC", units: .metric, now: now).lowercased().contains("rain"))
    }

    // MARK: The next two hours

    func testTheQuarterHoursGoByTheIconsNotTheTemperature() {
        // Snow at 1 °C is common, and used to be announced as rain.
        for (code, temperature, word) in [(73, 1.0, "Snow"), (69, 1, "Sleet"), (66, -1, "Freezing rain"), (61, 1, "Rain"), (95, 20, "Rain")] {
            let report = report((0..<14).map { hour($0, temperature, chance: 60, code: code) }, minutely: startsAtTen, temperature: temperature)
            XCTAssertEqual(card(report), "\(word) starting in about 30 min", "code \(code)")
            XCTAssertEqual(IntentText.rain(report, name: "NYC", now: now), "NYC: \(word) starting in about 30 min.")
            XCTAssertEqual(WidgetSnapshot(report: report, locationName: "NYC", units: .metric, now: now).rainLine(at: now),
                           "\(word) starting in about 30 min")

            var prefs = NotificationPrefs(), state = NotificationState()
            prefs.rain = true
            let note = NotificationPlanner.plan(report, locationName: "NYC", prefs: prefs, state: &state, now: now,
                                                timeZone: nyc.timeZone, timeLabel: label).first
            XCTAssertEqual(note?.title, "\(word) starting soon · NYC")
            XCTAssertEqual(note?.body, "\(word) starting in about 30 minutes.")
        }
        // No icon is wet: the temperature decides, as before.
        let cold = report((0..<14).map { hour($0, -3, chance: 5) }, minutely: startsAtTen, temperature: -3)
        XCTAssertEqual(card(cold), "Snow starting in about 30 min")
    }

    func testTheHeaderIconFollowsTheIconsAhead() {
        let wet = (1...4).map { MinutelyPrecipitation(time: now.addingTimeInterval(Double($0) * 900), precipitation: 0.3) }
        func header(_ temperature: Double, ahead: Int?) -> Int {
            Nowcast.reconcileCurrent(code: 3, minutely: wet, now: now, temperature: temperature,
                                     hours: ahead.map { [(now.addingTimeInterval(1800), $0)] } ?? [])
        }
        XCTAssertEqual(header(1, ahead: 73), 71)
        XCTAssertEqual(header(1, ahead: 69), 68)
        XCTAssertEqual(header(-1, ahead: 66), 66)
        XCTAssertEqual(header(1, ahead: 61), 61)
        XCTAssertEqual(header(1, ahead: 3), 61, "no wet icon: the temperature decides, as before")
        XCTAssertEqual(header(-1, ahead: nil), 71)
    }

    func testTheWidgetSaysWhatIsNotComing() {
        func line(_ temperature: Double) -> String {
            let report = report((0..<14).map { hour($0, temperature, chance: 5) }, minutely: Array(repeating: 0, count: 9), temperature: temperature)
            return WidgetSnapshot(report: report, locationName: "NYC", units: .metric, now: now).rainLine(at: now)
        }
        XCTAssertEqual(line(-6), "No snow in the next 2 hours")
        XCTAssertEqual(line(1), "No rain or snow in the next 2 hours")
        XCTAssertEqual(line(18), "No rain in the next 2 hours")
    }

    func testSpokenAnswers() {
        func answer(_ temperature: Double, chance: Double, code: Int, minutely: [Double] = []) -> String {
            IntentText.rain(report((0..<14).map { hour($0, temperature, chance: chance, code: code) }, minutely: minutely, temperature: temperature),
                            name: "NYC", now: now)
        }
        XCTAssertEqual(answer(-3, chance: 70, code: 73), "NYC: 70% chance of snow in the next 2 hours.")
        XCTAssertEqual(answer(1, chance: 70, code: 68), "NYC: 70% chance of sleet in the next 2 hours.")
        XCTAssertEqual(answer(9, chance: 10, code: 3), "NYC: 10% chance of rain in the next 2 hours.")
        // With a dry 15-minute forecast the answer is the rain card's sentence, in the same word for what falls. It was
        // "no snow expected in the next 2 hours", from the quarter hours alone (rain-model review 5.2).
        XCTAssertEqual(answer(-3, chance: 5, code: 3, minutely: Array(repeating: 0, count: 9)), "NYC: No snow expected in the next 12 hours.")
        XCTAssertEqual(answer(-3, chance: 70, code: 73, minutely: Array(repeating: 0, count: 9)), "NYC: Snow likely around 12 PM (70%).")
    }

    // MARK: Icons and titles

    func testTheCardsIconAndTitleFollowTheWeather() {
        func symbol(_ code: Int, minutely: [Double] = [], ahead: Int = 3) -> String {
            MenuSummary.rainSymbol(report((0..<14).map { hour($0, 0, chance: 60, code: ahead) }, minutely: minutely, current: code), now: now)
        }
        XCTAssertEqual(symbol(73), "cloud.snow.fill")
        XCTAssertEqual(symbol(69), "cloud.sleet.fill")
        XCTAssertEqual(symbol(65), "cloud.heavyrain.fill")
        XCTAssertEqual(symbol(3), "umbrella")
        XCTAssertEqual(symbol(3, minutely: startsAtTen, ahead: 73), "cloud.snow.fill", "due within two hours")
        XCTAssertEqual(symbol(3, minutely: startsAtTen, ahead: 61), "cloud.rain.fill")

        func title(_ code: Int) -> String { MenuSummary.chanceTitle(DailyForecast(date: now, weatherCode: code, high: 1, low: -4)) }
        XCTAssertEqual(title(73), "Snow today")
        XCTAssertEqual(title(69), "Sleet today")
        XCTAssertEqual(title(63), "Rain today")
        XCTAssertEqual(title(3), "Rain today")
    }

    // MARK: MET Norway's symbols

    /// Every symbol in MET Norway's list, two of them with its own typo, in every time-of-day variant.
    func testEveryMETNorwaySymbolHasAName() {
        let sky = ["clearsky": 0, "fair": 1, "partlycloudy": 2, "cloudy": 3, "fog": 45]
        for (symbol, code) in sky { XCTAssertEqual(MetNorwayDisplay.weatherCode(symbol: symbol), code, symbol) }

        let names = [
            "lightrain": "Light Rain", "rain": "Rain", "heavyrain": "Heavy Rain",
            "lightrainshowers": "Light Rain", "rainshowers": "Rain", "heavyrainshowers": "Heavy Rain",
            "lightsleet": "Light Sleet", "sleet": "Sleet", "heavysleet": "Sleet",
            "lightsleetshowers": "Light Sleet Showers", "sleetshowers": "Sleet Showers", "heavysleetshowers": "Sleet Showers",
            "lightsnow": "Light Snow", "snow": "Snow", "heavysnow": "Heavy Snow",
            "lightsnowshowers": "Snow Showers", "snowshowers": "Snow Showers", "heavysnowshowers": "Heavy Snow Showers",
        ]
        var symbols = names
        for symbol in names.keys { symbols[symbol + "andthunder"] = "Thunderstorms" }
        symbols["lightssleetshowersandthunder"] = "Thunderstorms"
        symbols["lightssnowshowersandthunder"] = "Thunderstorms"
        XCTAssertEqual(symbols.count, 38)
        for (symbol, name) in symbols {
            for suffix in ["", "_day", "_night", "_polartwilight"] {
                let condition = WeatherCondition(wmoCode: MetNorwayDisplay.weatherCode(symbol: symbol + suffix))
                XCTAssertEqual(condition.description, name, symbol + suffix)
                XCTAssertTrue(condition.isPrecipitation, symbol + suffix)
                XCTAssertNotNil(condition.precipitationWord, symbol + suffix)
                for isDay in [true, false] {
                    XCTAssertFalse(["cloud.fill", "questionmark"].contains(condition.symbolName(isDay: isDay)), symbol + suffix)
                }
                if name.contains("Sleet") { XCTAssertEqual(condition.symbolName(isDay: true), "cloud.sleet.fill") }
                if name.contains("Snow") { XCTAssertEqual(condition.symbolName(isDay: true), "cloud.snow.fill") }
            }
        }
    }

    func testSleetReachesTheScreenAsSleet() throws {
        let hours = (0..<14).map { MetNorwayDisplay.Hour(time: now.addingTimeInterval(Double($0) * 3600 - 1800), temperatureC: 1, precipMM: 1, symbolCode: "sleet") }
        let parts = try XCTUnwrap(MetNorwayDisplay.build(hours: hours, coordinate: nyc.coordinate, timeZone: nyc.timeZone, now: now))
        var report = WeatherReport(location: nyc, fetchedAt: now, timeZoneIdentifier: nyc.timeZone.identifier, current: parts.current,
                                   hourly: parts.hourly, daily: parts.daily)
        report.forecastMode = .metNorwayOnly
        XCTAssertEqual(report.current.condition.description, "Sleet")
        XCTAssertEqual(report.current.condition.symbolName(isDay: true), "cloud.sleet.fill")
        XCTAssertEqual(card(report), "Sleet continuing for the next 12 hours")
        XCTAssertEqual(report.daily.first.map(MenuSummary.chanceTitle), "Sleet today")
    }

    /// Ask Skyline has no word for sleet but "a mix of rain and snow": neither half of it is left out.
    func testAskSkylineCallsSleetAMix() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = nyc.timeZone
        let midnight = calendar.startOfDay(for: now), tomorrow = midnight.addingTimeInterval(86_400)
        for (code, noun) in [(69, "a mix of rain and snow"), (83, "a mix of rain and snow"), (73, "snow"), (63, "rain")] {
            var report = report((0..<12).map { hour($0, 1, chance: (5...8).contains($0) ? 80 : 5, code: (5...8).contains($0) ? code : 3) })
            // Tomorrow has no hours, only its day.
            report.daily = [midnight, tomorrow].map { DailyForecast(date: $0, weatherCode: code, high: 3, low: -1, precipitationProbability: 80) }
            let snapshot = ForecastGroundingSnapshot(report: report, units: .metric, now: now)
            let voice = ForecastVoice(snapshot)
            XCTAssertEqual(voice.story(now, tomorrow).spells.map(\.noun), [noun], "today, code \(code)")
            XCTAssertEqual(voice.story(tomorrow, tomorrow.addingTimeInterval(86_400)).spells.map(\.noun), [noun], "tomorrow, code \(code)")
            let reply = try XCTUnwrap(ForecastReplies(AskQuestion("What's falling this afternoon?", snapshot)).answer()).text
            XCTAssertTrue(reply.hasPrefix("\(RainTiming.capitalized(noun)) is likely from 2 to 5 PM today (80%)."), "code \(code): \(reply)")
        }
    }

    // MARK: Helpers

    /// `offset` hours from 9 AM. Its values cover the hour that ends then.
    private func hour(_ offset: Int, _ temperature: Double, chance: Double? = nil, code: Int = 3) -> HourlyForecast {
        HourlyForecast(time: now.addingTimeInterval(Double(offset) * 3600 - 1800), temperature: temperature,
                       precipitationProbability: chance, weatherCode: code, isDay: true)
    }

    private func report(_ hours: [HourlyForecast], minutely: [Double] = [], temperature: Double = 5, current code: Int = 3) -> WeatherReport {
        let current = CurrentConditions(time: now, temperature: temperature, apparentTemperature: temperature, humidity: 80, dewPoint: nil,
                                        weatherCode: code, isDay: true, precipitation: 0, cloudCover: nil, pressure: nil, windSpeed: 5,
                                        windDirection: nil, windGust: nil, visibility: nil, uvIndex: nil)
        let quarters = minutely.enumerated().map { i, amount in
            MinutelyPrecipitation(time: now.addingTimeInterval(Double(i + 1) * 900), precipitation: amount)
        }
        return WeatherReport(location: nyc, fetchedAt: now, timeZoneIdentifier: nyc.timeZone.identifier, current: current, hourly: hours,
                             daily: [], minutely: quarters)
    }

    private func kind(at temperature: Double) -> String { temperature <= 0 ? "snow" : temperature < 2.8 ? "rain or snow" : "rain" }

    private func card(_ report: WeatherReport) -> String? { MenuSummary.rainTiming(report, now: now, hourLabel: label) }

    private func label(_ time: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = nyc.timeZone
        f.dateFormat = "h a"
        return f.string(from: time)
    }
}
