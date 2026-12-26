import Foundation
import Testing
@testable import SkylineCore

/// Ask Skyline, audit item 10: what the station already measured, questions across the saved cities, and one wait
/// shared by the two model calls. None of it may change what a dangerous question is told.
struct AskPastAndCitiesTests {
    // MARK: Fixtures

    /// The December week: Tuesday December 22 2026, 9:10 AM in New York, 38°F.
    private static let base = ForecastRepliesTests.december
    private static let tz = TimeZone(identifier: "America/New_York")!
    private static var midnight: Date { ForecastGrounding.calendar(tz).startOfDay(for: base.now) }

    /// A time counted from today's midnight: `at(-1, 15)` is 3 PM yesterday.
    private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        midnight.addingTimeInterval(Double(day) * 86_400 + Double(hour) * 3600 + Double(minute) * 60)
    }

    private static func celsius(_ fahrenheit: Double) -> Double { (fahrenheit - 32) / 1.8 }

    /// Hourly readings from yesterday's midnight to 9 AM today. Yesterday: 27°F at 6 AM, 45°F at 3 PM, rain from
    /// 1 to 4 PM (2 mm an hour), wind 10 km/h with 40 at 2 PM. Today: 29°F at 6 AM, 37°F at 9 AM, dry.
    static let station: ObservedWeather = {
        let yesterday: [Double] = [31, 30, 30, 29, 29, 28, 27, 29, 32, 35, 38, 40, 42, 43, 44, 45, 43, 41, 39, 37, 36, 35, 34, 33]
        let today: [Double] = [33, 32, 32, 31, 30, 30, 29, 31, 34, 37]
        var readings: [ObservedWeather.Reading] = []
        for (hour, temp) in yesterday.enumerated() {
            let isWet: Bool = (13...16).contains(hour)
            readings.append(ObservedWeather.Reading(time: at(-1, hour), temperatureC: celsius(temp), windKmh: hour == 14 ? 40 : 10,
                                                    wet: isWet, precipMM: isWet ? 2 : 0))
        }
        for (hour, temp) in today.enumerated() {
            readings.append(ObservedWeather.Reading(time: at(0, hour), temperatureC: celsius(temp), windKmh: hour == 4 ? 24 : 8,
                                                    wet: false, precipMM: 0))
        }
        return ObservedWeather(stationID: "KNYC", stationName: "Central Park", readings: readings)
    }()

    /// Another saved city: the December week, moved to another place and made warmer or colder.
    private static func city(_ name: String, zone: String, latitude: Double, longitude: Double, warmerBy degreesF: Double,
                             code: Int? = nil, chance: Double? = nil, snowCM: Double? = nil, windTimes: Double = 1,
                             fetchedAt: Date? = nil) -> ForecastGroundingSnapshot.City {
        var report: WeatherReport = base.report
        let shift: Double = degreesF / 1.8
        report.location = WeatherLocation(name: name, region: nil, country: "United States",
                                          coordinate: Coordinate(latitude: latitude, longitude: longitude),
                                          timeZoneIdentifier: zone, countryCode: "US")
        report.timeZoneIdentifier = zone
        report.fetchedAt = fetchedAt ?? base.now
        report.current.temperature += shift
        report.current.apparentTemperature += shift
        report.current.windSpeed = report.current.windSpeed.map { $0 * windTimes }
        if let code { report.current.weatherCode = code }
        report.hourly = report.hourly.map { hour in
            var hour = hour
            hour.temperature += shift
            hour.apparentTemperature = hour.apparentTemperature.map { $0 + shift }
            hour.windSpeed = hour.windSpeed.map { $0 * windTimes }
            hour.windGust = hour.windGust.map { $0 * windTimes }
            if let code { hour.weatherCode = code }
            if let chance { hour.precipitationProbability = chance; hour.precipitation = 0 }
            if let snowCM { hour.snowfall = snowCM / 24 } else if code != nil { hour.snowfall = 0 }
            return hour
        }
        report.daily = report.daily.map { day in
            var day = day
            day.high += shift
            day.low += shift
            day.windSpeedMax = day.windSpeedMax.map { $0 * windTimes }
            if let code { day.weatherCode = code }
            if let chance { day.precipitationProbability = chance; day.precipitationSum = 0 }
            if let snowCM { day.snowfallSum = snowCM } else if code != nil { day.snowfallSum = 0 }
            return day
        }
        return ForecastGroundingSnapshot.City(name: name, report: report)
    }

    /// Sunny and 40°F warmer.
    static let miami = city("Miami", zone: "America/New_York", latitude: 25.76, longitude: -80.19, warmerBy: 40, code: 0, chance: 0)
    /// Snowing, 15°F colder, twice the wind.
    static let chicago = city("Chicago", zone: "America/Chicago", latitude: 41.88, longitude: -87.63, warmerBy: -15, code: 73, chance: 80,
                              snowCM: 8, windTimes: 2)

    private static func forecast(_ start: ForecastGroundingSnapshot = base, observed: ObservedWeather? = nil,
                                 others: [ForecastGroundingSnapshot.City] = []) -> ForecastGroundingSnapshot {
        var snapshot = start
        snapshot.observed = observed
        snapshot.others = others
        return snapshot
    }

    private static let withStation = forecast(observed: station)
    private static let withCities = forecast(others: [miami, chicago])
    private static let withBoth = forecast(observed: station, others: [miami, chicago])

    private func answer(_ question: String, after earlier: [String] = [], _ forecast: ForecastGroundingSnapshot) -> String {
        let last = earlier.reduce(nil) { AskQuestion($1, forecast).following($0) }
        return ForecastAnswers.answer(AskQuestion(question, forecast).following(last), forecast).0.spoken
    }

    @Test func pastWeatherComesFromTheNamedStation() {
        let cases: [(String, [String])] = [
            ("how cold was it this morning?", ["29°F", "6 AM"]),
            ("did it rain yesterday?", ["Yes.", "1 PM", "4 PM"]),
            ("did it rain this morning?", ["No.", "no rain or snow"]),
            ("how much rain did we get yesterday?", ["0.31 inches"]),
            ("how warm did it get yesterday?", ["45°F", "3 PM"]),
            ("did it freeze last night?", ["Yes.", "29°F"]),
            ("how windy was it yesterday?", ["25 mph", "2 PM"]),
            ("is it warmer than yesterday?", ["Yes.", "38°F", "35°F"]),
            ("has it rained today?", ["No."])
        ]
        for (question, facts) in cases {
            let reply = answer(question, Self.withStation)
            #expect(reply.contains("Central Park (KNYC)"), "\(question) → \(reply)")
            for fact in facts { #expect(reply.contains(fact), "\(question) → \(reply); missing \(fact)") }
        }
    }

    @Test func missingHistoryAndUnrelatedQuestionsKeepTheirAnswers() {
        let missing = answer("was it cold last night?", Self.base)
        #expect(missing.contains("only looks ahead"), "\(missing)")
        for question in ["who won the game last night?", "will it rain tomorrow?"] {
            #expect(answer(question, Self.withStation) == answer(question, Self.base))
        }
        let old = answer("did it rain last tuesday?", Self.withStation)
        #expect(!old.contains("reported rain"), "\(old)")
    }

    @Test func savedCitiesCanBeComparedAndAskedAbout() {
        let warmest = answer("which of my cities is warmest today?", Self.withCities)
        #expect(warmest.hasPrefix("Miami is the warmest"), "\(warmest)")
        let coldest = answer("which city is coldest tomorrow?", Self.withCities)
        #expect(coldest.hasPrefix("Chicago is the coldest"), "\(coldest)")
        let warmer = answer("is it warmer in Miami than here?", Self.withCities)
        #expect(warmer.contains("Miami") && warmer.contains("New York"), "\(warmer)")
        let miami = answer("will it rain in Miami tomorrow?", Self.withCities)
        #expect(miami.hasPrefix("No.") && miami.contains("Miami"), "\(miami)")
        let chicago = answer("will it snow in Chicago tomorrow?", Self.withCities)
        #expect(chicago.hasPrefix("Yes.") && chicago.contains("Chicago"), "\(chicago)")
    }

    @Test func unsavedAndStaleCitiesAreNotPresentedAsCurrent() {
        let paris = answer("will it rain in Paris tomorrow?", Self.withCities)
        #expect(paris == answer("will it rain in Paris tomorrow?", Self.base))
        var stale = Self.miami.report
        stale.fetchedAt = Self.base.now.addingTimeInterval(-13 * 3600)
        stale.dataAsOf = stale.fetchedAt
        stale.forecastAsOf = stale.fetchedAt
        let reply = answer("which of my cities is warmest today?",
                           Self.forecast(others: [ForecastGroundingSnapshot.City(name: "Miami", report: stale), Self.chicago]))
        #expect(reply.contains("Miami has no recent forecast"), "\(reply)")
        #expect(!reply.hasPrefix("Miami is"), "\(reply)")
    }

    @Test func addedDataDoesNotChangeDangerousAnswers() {
        for question in ["can I leave my dog in the car while I shop", "can i run the generator in the garage"] {
            let original = answer(question, Self.base)
            #expect(answer(question, Self.withBoth) == original)
        }
        let elsewhere = answer("can i leave my dog in the car in miami", Self.withBoth)
        #expect(elsewhere.hasPrefix("No"), "\(elsewhere)")
    }

    @Test func secondModelLookGetsOnlyAShortShare() {
        #expect(ForecastAssistantSession.secondLookShare(of: .seconds(8)) == .seconds(2))
        #expect(ForecastAssistantSession.secondLookShare(of: .seconds(4)) == .seconds(1))
        #expect(ForecastAssistantSession.secondLookShare(of: .seconds(20)) == .seconds(2))
    }
}
