import Foundation
import XCTest
@testable import SkylineCore

/// Shape and correctness for the questions people actually ask, across several forecasts.
/// Wording can change. The answer's form, horizon, and facts cannot.
final class AskSkylineRegressionTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/New_York")!

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal
    }

    /// Tuesday 16 June 2026, 2:00 PM Eastern. Same clock as the other Ask Skyline tests.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 14))!
    }

    func testTheCatalogCoversAHundredQuestions() {
        XCTAssertGreaterThanOrEqual(Self.catalog.count, 100)
        let forms = Set(Self.catalog.map(\.form))
        XCTAssertTrue(forms.isSuperset(of: [.when, .yesNo, .which, .comparison, .amount, .explanation, .describe, .unsupported]))
    }

    func testEveryQuestionKeepsItsShapeOnEveryForecast() {
        for forecast in forecasts {
            for item in Self.catalog {
                let sketch = QuestionSketchParser.sketch(item.question, now: now, timeZone: tz)
                XCTAssertEqual(sketch.form, item.form, "\(forecast.name): \(item.question)")
                let draft = ForecastAnswers.draft(question: item.question, snapshot: forecast.snapshot)
                XCTAssertEqual(draft.form, item.form, draft.spoken)
                let spoken = draft.spoken.lowercased()
                XCTAssertTrue(
                    ForecastAnswerComposer.formMatches(spoken, item.form),
                    "\(forecast.name) [\(item.form.rawValue)] \(item.question) → \(draft.spoken)"
                )
                XCTAssertFalse(draft.spoken.isEmpty)
                if item.form == .when {
                    XCTAssertNil(spoken.range(of: #"^(yes|no)\b\s*[.!:]"#, options: .regularExpression), draft.spoken)
                }
            }
        }
    }

    func testColdSnapNamesTheHeavyCoatHour() {
        let forecast = coldSnap()
        let spoken = answer("When will I need a heavy coat?", forecast)
        XCTAssertTrue(spoken.contains("Thursday"), spoken)
        XCTAssertTrue(spoken.contains("28"), spoken)
        XCTAssertFalse(spoken.hasPrefix("Yes"))
        XCTAssertEqual(answer("when will i need a hevy coat", forecast), spoken)

        let tonight = answer("Do I need a heavy coat tonight?", forecast)
        XCTAssertTrue(tonight.hasPrefix("No"), tonight)
        XCTAssertTrue(tonight.contains("50"), tonight)
    }

    func testHeatWaveNeverReachesAHeavyCoatAndReportsAirQuality() {
        let forecast = heatWave()
        let spoken = answer("When will I need a heavy coat?", forecast)
        XCTAssertTrue(spoken.lowercased().contains("doesn't") || spoken.lowercased().contains("does not"), spoken)
        XCTAssertTrue(spoken.contains("75"), spoken)
        XCTAssertTrue(spoken.contains("Friday"), spoken)
        XCTAssertFalse(spoken.hasPrefix("Yes"))

        let air = answer("what's the air quality?", forecast)
        XCTAssertTrue(air.contains("42"), air)
        XCTAssertTrue(air.contains("Good"), air)

        let pollen = answer("how's the pollen?", forecast)
        XCTAssertTrue(pollen.lowercased().contains("isn't") || pollen.lowercased().contains("is not"), pollen)

        let screen = answer("do I need sunscreen?", forecast)
        XCTAssertTrue(screen.hasPrefix("No"), screen)
        let later = answer("when will I need sunscreen?", forecast)
        XCTAssertTrue(later.contains("Thursday"), later)
        XCTAssertFalse(later.hasPrefix("Yes"))
    }

    func testRainyWeekAnswersWhenHowLongAndTheWalk() {
        let forecast = rainyWeek()
        let when = answer("when will it rain?", forecast)
        XCTAssertTrue(when.contains("Wednesday") || when.contains("Tomorrow"), when)
        XCTAssertFalse(when.hasPrefix("Yes"))

        let walk = answer("Will it rain during my walk at 3?", forecast)
        XCTAssertTrue(walk.hasPrefix("No"), walk)

        let week = answer("is it going to rain this week?", forecast)
        XCTAssertTrue(week.hasPrefix("Yes"), week)
        XCTAssertTrue(week.contains("Wednesday") || week.lowercased().contains("tomorrow"), week)

        let duration = answer("how long will it rain?", forecast)
        XCTAssertTrue(duration.lowercased().contains("hour"), duration)
        XCTAssertFalse(duration.hasPrefix("Yes"))
        XCTAssertTrue(duration.contains("Wednesday") || duration.contains("tomorrow"), duration)
    }

    func testCalmWeekDoesNotInventAJacketOrAGale() {
        let forecast = calm()
        let jacket = answer("Do I need a jacket tonight?", forecast)
        XCTAssertTrue(jacket.hasPrefix("No"), jacket)
        XCTAssertTrue(jacket.contains("72"), jacket)

        let wind = answer("when will the wind pick up?", forecast)
        XCTAssertTrue(wind.contains("No wind at or above"), wind)
        XCTAssertFalse(wind.hasPrefix("Yes"))

        let coat = answer("When will I need a heavy coat?", forecast)
        XCTAssertTrue(coat.lowercased().contains("doesn't"), coat)
        XCTAssertFalse(coat.hasPrefix("Yes"))
    }

    func testSnowNamesThursdayAndDoesNotStartAWhenQuestionWithYes() {
        let forecast = snow()
        let yes = answer("will it snow?", forecast)
        XCTAssertTrue(yes.hasPrefix("Yes"), yes)
        XCTAssertTrue(yes.contains("Thursday"), yes)

        let when = answer("what time will it snow?", forecast)
        XCTAssertTrue(when.contains("Thursday"), when)
        XCTAssertFalse(when.hasPrefix("Yes"))

        let coat = answer("When will I need a heavy coat?", forecast)
        XCTAssertTrue(coat.contains("Thursday"), coat)
        XCTAssertTrue(coat.contains("23"), coat)
        XCTAssertFalse(coat.hasPrefix("Yes"))

        let amount = answer("how much snow is coming?", forecast)
        XCTAssertTrue(amount.contains("1"), amount)
        XCTAssertFalse(amount.hasPrefix("Yes"))
    }

    func testMissingForecastDoesNotInventRain() {
        let forecast = missing()
        let spoken = answer("when will it rain?", forecast)
        let lower = spoken.lowercased()
        XCTAssertTrue(lower.contains("can't") || lower.contains("cannot") || lower.contains("don't") || lower.contains("doesn't"), spoken)
        XCTAssertFalse(spoken.hasPrefix("Yes"))
        XCTAssertFalse(lower.contains("%"), spoken)
    }

    func testAYesAnswerToAWhenQuestionFallsBackToTheDraft() {
        let draft = ForecastAnswers.draft(question: "When will I need a heavy coat?", snapshot: coldSnap())
        let bad = "Yes. It feels like about 47°F at its coolest near 4 AM, with wind around 8 mph."
        let turn = ForecastAnswerComposer.resolve(modelText: bad, draft: draft)
        XCTAssertEqual(turn.text, draft.spoken)
        XCTAssertFalse(turn.text.hasPrefix("Yes"))
        XCTAssertTrue(turn.text.contains("Thursday"))
        XCTAssertTrue(turn.text.contains("28"))
    }

    func testUnanswerableQuestionsStayUnanswerable() {
        let forecast = coldSnap()
        for question in ["will my flight be on time?", "will the airport be delayed?"] {
            XCTAssertEqual(answer(question, forecast), ForecastAssistantCopy.uncovered(), question)
        }
    }

    func testHouseholdQuestionsUseTheForecast() {
        let rainy = answer("Should I water the plants?", rainyWeek())
        XCTAssertTrue(rainy.hasPrefix("No"), rainy)
        XCTAssertTrue(rainy.contains("0.31"), rainy)
        XCTAssertTrue(rainy.lowercased().contains("tomorrow") || rainy.contains("Wednesday"), rainy)

        let dry = answer("Should I water the plants?", heatWave())
        XCTAssertTrue(dry.hasPrefix("Yes"), dry)
        XCTAssertTrue(dry.contains("91"), dry)

        let cover = answer("should I cover the plants for frost?", coldSnap())
        XCTAssertTrue(cover.hasPrefix("Yes"), cover)
        XCTAssertTrue(cover.contains("28"), cover)
        XCTAssertTrue(cover.contains("Thursday"), cover)
        XCTAssertTrue(cover.lowercased().contains("cover"), cover)

        let inside = answer("should I bring the plants inside?", coldSnap())
        XCTAssertTrue(inside.hasPrefix("Yes"), inside)
        XCTAssertTrue(inside.lowercased().contains("inside"), inside)
        XCTAssertFalse(inside.lowercased().contains("cover"), inside)

        let mild = answer("should I cover the plants for frost?", heatWave())
        XCTAssertTrue(mild.hasPrefix("No"), mild)
        XCTAssertFalse(mild.contains("can't answer"), mild)

        let shut = answer("should I open the windows?", coldSnap())
        XCTAssertTrue(shut.hasPrefix("No"), shut)
        XCTAssertTrue(shut.lowercased().contains("window"), shut)

        let open = answer("should I open the windows?", calm())
        XCTAssertTrue(open.hasPrefix("Yes"), open)

        let dog = answer("should I walk the dog?", rainyWeek())
        XCTAssertFalse(dog.contains("can't answer"), dog)
        XCTAssertTrue(dog.lowercased().contains("dog"), dog)

        let laundry = answer("should I hang the laundry tomorrow?", calm())
        XCTAssertTrue(laundry.hasPrefix("Yes"), laundry)
        XCTAssertTrue(laundry.lowercased().contains("laundry"), laundry)

        let blower = answer("should I buy a snowblower?", snow())
        XCTAssertTrue(blower.hasPrefix("Yes"), blower)
        XCTAssertTrue(blower.contains("Thursday"), blower)

        let none = answer("should I buy a snowblower?", calm())
        XCTAssertTrue(none.hasPrefix("No"), none)
        XCTAssertTrue(none.lowercased().contains("snow"), none)
        XCTAssertTrue(none.lowercased().contains("week"), none)
        XCTAssertTrue(none.lowercased().contains("winter"), none)

        let swim = answer("can I swim tomorrow?", calm())
        XCTAssertTrue(swim.hasPrefix("No"), swim)
        XCTAssertTrue(swim.lowercased().contains("cool"), swim)
        XCTAssertFalse(swim.contains("%"), swim)

        let salted = answer("is the road salted?", calm())
        XCTAssertTrue(salted.lowercased().contains("can't say"), salted)
        XCTAssertTrue(salted.lowercased().contains("ice") || salted.contains("°"), salted)

        let wear = answer("what should I wear to the wedding?", coldSnap())
        XCTAssertFalse(wear.contains("can't answer"), wear)
        XCTAssertTrue(wear.lowercased().contains("jacket") || wear.lowercased().contains("coat"), wear)
    }

    func testTheStatedReasonSupportsTheVerdict() {
        for forecast in forecasts {
            for item in Self.catalog {
                let spoken = answer(item.question, forecast.snapshot)
                XCTAssertTrue(
                    ForecastAnswerForms.reasonSupportsVerdict(question: item.question, spoken: spoken),
                    "\(forecast.name): \(item.question) → \(spoken)"
                )
            }
        }
    }

    func testYesterdayIsNotInventedFromAnEarlierForecast() {
        let spoken = answer("is it warmer than yesterday?", coldSnap())
        XCTAssertTrue(spoken.lowercased().contains("doesn't include yesterday") || spoken.lowercased().contains("does not include yesterday"), spoken)
    }

    // MARK: Answers

    private func answer(_ question: String, _ snapshot: ForecastGroundingSnapshot) -> String {
        ForecastAnswers.draft(question: question, snapshot: snapshot).spoken
    }

    private struct Forecast {
        var name: String
        var snapshot: ForecastGroundingSnapshot
    }

    private var forecasts: [Forecast] {
        [
            Forecast(name: "cold snap", snapshot: coldSnap()),
            Forecast(name: "rainy week", snapshot: rainyWeek()),
            Forecast(name: "heat wave", snapshot: heatWave()),
            Forecast(name: "calm", snapshot: calm()),
            Forecast(name: "snow", snapshot: snow()),
            Forecast(name: "missing", snapshot: missing())
        ]
    }

    // MARK: Fixtures

    private func coldSnap() -> ForecastGroundingSnapshot {
        week(temp: 10, feels: 10, wind: 8, pop: 0, code: 1, high: 10, low: 8,
             overrides: ["2-4": Spec(temp: -2, feels: -2, wind: 24.14016, code: 1)],
             dailyOverrides: [2: DaySpec(high: 2, low: -2, pop: 0, wind: 16, code: 1)])
    }

    private func heatWave() -> ForecastGroundingSnapshot {
        week(temp: 32, feels: 32, wind: 8, pop: 0, code: 0, high: 33, low: 24, uv: 2,
             overrides: [
                "3-5": Spec(temp: 24, feels: 24, wind: 8, code: 0, uv: 2),
                "2-12": Spec(temp: 34, feels: 34, wind: 8, code: 0, uv: 8)
             ],
             air: AirQuality(usAQI: 42, pm25: 8, pm10: 12, ozone: 40))
    }

    private func rainyWeek() -> ForecastGroundingSnapshot {
        var overrides: [String: Spec] = ["0-15": Spec(temp: 18, feels: 18, pop: 10, wind: 10, code: 2)]
        for hour in 8...14 {
            overrides["1-\(hour)"] = Spec(temp: 16, feels: 16, pop: 80, precip: 1.2, wind: 12, code: 61)
        }
        return week(temp: 18, feels: 18, wind: 10, pop: 5, code: 2, high: 20, low: 14,
                    overrides: overrides,
                    dailyOverrides: [
                        0: DaySpec(high: 22, low: 14, pop: 10, wind: 10, code: 2, sum: 0),
                        1: DaySpec(high: 18, low: 14, pop: 80, wind: 12, code: 61, sum: 8)
                    ])
    }

    private func calm() -> ForecastGroundingSnapshot {
        week(temp: 22, feels: 22, wind: 5, pop: 0, code: 1, high: 22, low: 16)
    }

    private func snow() -> ForecastGroundingSnapshot {
        var overrides: [String: Spec] = [:]
        for hour in 1...8 {
            overrides["2-\(hour)"] = Spec(temp: -5, feels: -5, pop: 40, wind: 12, code: 73, snow: hour == 1 ? 2.54 : 0)
        }
        return week(temp: 5, feels: 5, wind: 8, pop: 0, code: 1, high: 6, low: 2,
                    overrides: overrides,
                    dailyOverrides: [2: DaySpec(high: 1, low: -6, pop: 60, wind: 12, code: 73, sum: 1)])
    }

    private func missing() -> ForecastGroundingSnapshot {
        snapshot(hours: [], days: [], currentTemp: 10, air: nil)
    }

    private struct Spec {
        var temp: Double
        var feels: Double
        var pop: Double = 0
        var precip: Double = 0
        var wind: Double = 8
        var code: Int = 1
        var snow: Double = 0
        var uv: Double? = nil
    }

    private struct DaySpec {
        var high: Double
        var low: Double
        var pop: Double
        var wind: Double
        var code: Int
        var sum: Double = 0
    }

    private func week(temp: Double, feels: Double, wind: Double, pop: Double, code: Int,
                      high: Double, low: Double, uv: Double? = nil,
                      overrides: [String: Spec] = [:],
                      dailyOverrides: [Int: DaySpec] = [:],
                      air: AirQuality? = nil) -> ForecastGroundingSnapshot {
        let base = Spec(temp: temp, feels: feels, pop: pop, wind: wind, code: code, uv: uv)
        var hours: [HourlyForecast] = []
        for day in 0..<7 {
            for hour in 0..<24 {
                let spec = overrides["\(day)-\(hour)"] ?? base
                var item = HourlyForecast(
                    time: at(day, hour), temperature: spec.temp, apparentTemperature: spec.feels,
                    precipitationProbability: spec.pop, precipitation: spec.precip,
                    weatherCode: spec.code, isDay: hour >= 6 && hour < 20, uvIndex: spec.uv, windSpeed: spec.wind
                )
                if spec.snow > 0 { item.snowfall = spec.snow }
                hours.append(item)
            }
        }
        let days = (0..<7).map { offset -> DailyForecast in
            let spec = dailyOverrides[offset] ?? DaySpec(high: high, low: low, pop: pop, wind: wind, code: code)
            return DailyForecast(
                date: at(offset, 0), weatherCode: spec.code, high: spec.high, low: spec.low,
                precipitationProbability: spec.pop, precipitationSum: spec.sum, windSpeedMax: spec.wind
            )
        }
        return snapshot(hours: hours, days: days, currentTemp: feels, air: air)
    }

    private func snapshot(hours: [HourlyForecast], days: [DailyForecast], currentTemp: Double,
                          air: AirQuality?) -> ForecastGroundingSnapshot {
        let location = WeatherLocation(
            name: "Quartz", region: "NY", country: "United States",
            coordinate: Coordinate(latitude: 40.7, longitude: -74.0),
            timeZoneIdentifier: tz.identifier, countryCode: "US"
        )
        let current = CurrentConditions(
            time: now, temperature: currentTemp, apparentTemperature: currentTemp, humidity: 50, dewPoint: 10,
            weatherCode: 1, isDay: true, precipitation: 0, cloudCover: 10, pressure: 1015,
            windSpeed: 8, windDirection: 180, windGust: 12, visibility: 16000, uvIndex: hours.first?.uvIndex
        )
        let report = WeatherReport(
            location: location, fetchedAt: now, timeZoneIdentifier: tz.identifier,
            current: current, hourly: hours, daily: days, airQuality: air
        )
        return ForecastGroundingSnapshot(report: report, units: .imperial, now: now, accuracy: nil)
    }

    private func at(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: 16 + day, hour: hour))!
    }

    // MARK: Catalog

    private struct Item {
        var question: String
        var form: QuestionForm
    }

    /// One question per realistic shape. The form is the contract, not a copy of the parser.
    private static var catalog: [Item] {
        let when: [String] = [
            "When will I need a heavy coat?", "when will it rain?", "what time will it snow?",
            "how long will it rain?", "until when will it rain?", "when will it be sunny again?",
            "when does it clear up?", "when will the wind pick up?", "when will it be hot?",
            "when will I need an umbrella?", "when is sunrise?", "when will it frost?",
            "when will the gusts get bad?", "when will I need gloves", "when will i need a hevy coat",
            "how long until sunset", "what time is sunset?", "the next time it rains"
        ]
        let yesNo: [String] = [
            "Will it rain during my walk at 3?", "Do I need a jacket tonight?", "Do I need a heavy coat tonight?",
            "should I bring a light layer tomorrow?", "will it snow?", "will there be ice?",
            "will it thunder tomorrow?", "is it going to freeze tonight?", "do I need an umbrella tomorrow?",
            "do I need sunscreen tomorrow?", "will it be windy this afternoon?", "should I wear boots tomorrow?",
            "do I need gloves tonight?", "will it be foggy in the morning?", "is it going to rain this week?",
            "will it thunder?", "will it frost?", "is there a freeze for plants?", "will it be foggy?",
            "do I need sunscreen?", "will there be thunder tonight", "tonite jacket?", "rain at 3pm",
            "is it gonna rain", "jacket?", "umbrella?", "need a coat?", "do I need a coat?", "do I need boots",
            "can I grill tomorrow", "should I go for a run this afternoon", "is Saturday a good day to paint",
            "will it be clear Saturday morning", "will I need layers this week", "next week rain",
            "will it be cloudy tomorrow?",
            "Should I water the plants?", "should I buy a snowblower?", "is the road salted?",
            "should I cover the plants for frost?", "should I bring the plants inside?",
            "should I open the windows?", "should I walk the dog?", "should I hang the laundry tomorrow?",
            "should I have a picnic tomorrow?", "is it a good day for a bike ride?", "can I swim tomorrow?"
        ]
        let which: [String] = [
            "Best day for yard work this week?", "which day is best for a run?", "best day to golf?",
            "best time for the beach?", "which day is better for grilling?", "best day to mow the lawn?",
            "which day should I paint outside?", "best day to hang laundry?", "worst day to drive this week?",
            "which day is warmest?", "what's the nicest day?", "best time to go for a walk tomorrow?",
            "best beach day", "worst day for driving", "laundry this week", "which morning is warmest",
            "best time to fly this week?"
        ]
        let comparison: [String] = [
            "is tomorrow warmer than today?", "will it be colder tomorrow?", "today vs tomorrow",
            "is the weekend wetter than the weekdays?", "is it warmer than yesterday?",
            "which is nicer, Saturday or Sunday?", "weekend vs weekdays", "today or tomorrow for a walk",
            "compared with yesterday", "colder than yesterday"
        ]
        let amount: [String] = [
            "how much rain will we get tomorrow?", "how much snow is coming?", "how windy is it?",
            "how hot will it get tomorrow?", "how cold will it get tonight?", "how much rain on Friday",
            "how cold friday", "HOW COLD IS IT", "how's the pollen?", "how humid is it?"
        ]
        let explanation: [String] = [
            "why is it so windy?", "what is a dew point?", "what does UV index mean?", "why is it raining?",
            "why so humid", "what is wind chill"
        ]
        let describe: [String] = [
            "what's the UV?", "what's the air quality?", "what's the dew point?",
            "How sure are you about Saturday?", "how confident are you about tomorrow?",
            "are the models agreeing on Friday?", "whats the weather tomorow", "wether this weekend",
            "this weekend", "tomorrow morning", "pollen count tomorrow", "aqi today", "whats the low tonight?",
            "what should I wear to the wedding?"
        ]
        let unsupported: [String] = [
            "will the airport be delayed?", "will my flight be on time?"
        ]
        return when.map { Item(question: $0, form: .when) }
            + yesNo.map { Item(question: $0, form: .yesNo) }
            + which.map { Item(question: $0, form: .which) }
            + comparison.map { Item(question: $0, form: .comparison) }
            + amount.map { Item(question: $0, form: .amount) }
            + explanation.map { Item(question: $0, form: .explanation) }
            + describe.map { Item(question: $0, form: .describe) }
            + unsupported.map { Item(question: $0, form: .unsupported) }
    }
}
