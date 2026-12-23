import Foundation
import XCTest
@testable import SkylineCore

/// Everyday questions that used to be taken for something else:
/// 1. "What is the best day for a picnic?" for a question about what a picnic is.
/// 2. "Will it cool off by Friday?" for one about the days after Friday, and "over 90" for "finished".
/// 3. A foot of snow with an hour of freezing drizzle in it for no snow.
/// 4. "3 days from now" for now, and 3 PM for 4 PM on a day the clocks change.
final class AskEverydayFixesTests: XCTestCase {
    private let december = ForecastRepliesTests.december
    private let july = ForecastRepliesTests.july

    // MARK: 1. The best day for something

    func testBestDayForOutdoorActivitiesIsNotAnExplanation() {
        let plans: [(question: String, plan: String)] = [
            ("What is the best day for a picnic?", "a picnic"), ("What is the best day for a hike?", "a hike"), ("What is the best day for the beach?", "the beach"),
            ("What is the best day for a barbecue?", "grilling"), ("What is the best day for a barbeque?", "grilling"), ("What is the best day for a round of golf?", "golf"),
            ("What is the best day for a bike ride?", "a bike ride"), ("What is the best day for a run?", "a run"), ("What is the best day for a walk?", "a walk"),
            ("What is the best day for a boat ride?", "being on the water"), ("What is the best day for a game of tennis?", "the game"),
            ("What is the best day for a camping trip?", "camping"), ("What is the best day for an outdoor wedding?", "an outdoor party"),
            ("What is the best day to go for a swim?", "swimming"), ("What is the best day to fly a kite?", "flying a kite"), ("What is the best day to wash a car?", "washing the car"),
            // Other ways to ask for one.
            ("What is a good day for a hike?", "a hike"), ("What is an ideal day for the beach?", "the beach"), ("What would be a nice day for a walk?", "a walk"),
            ("What's the best day for a picnic?", "a picnic"), ("whats the best day for a hike", "a hike"), ("Which day is best for a picnic?", "a picnic"), ("When is the best day for a picnic?", "a picnic"),
            // The pick comes with its reasons.
            ("What is the best day for a picnic, and why?", "a picnic"), ("What is the best day for a picnic? Why?", "a picnic")
        ]
        for (question, plan) in plans {
            XCTAssertNotEqual(focus(question), .explanation, question)
            let answer = said(question, july)
            XCTAssertTrue(answer.hasPrefix("Friday looks like the best day for \(plan): dry, sunny"), "\(question) → \(answer)")
        }
    }

    func testTheBestDayIsPickedFromTheDaysAskedAbout() {
        check(december, [
            ("What is the best day for a picnic?", "Tomorrow is the only good day for a picnic", ["54°F", "4 PM tomorrow"]),
            ("What is the best day for a picnic this weekend?", "No day this weekend works for a picnic.", ["39°F"]),
            ("What is the worst day for a picnic?", "Thursday is the worst day for a picnic.", ["48 mph"]),
            ("What is the best time for a picnic tomorrow?", "Noon to 3 PM tomorrow", ["54°F"]),
            // With no plan it knows, the nicest day will do.
            ("What is a nice day to go out?", "Today has the nicest weather.", []),
            ("What is the best day to plant a tree?", "Today has the nicest weather.", [])
        ])
        check(july, [
            ("What is the best weekend day for a picnic?", "Saturday looks like the best day for a picnic", ["Sunday would also work"]),
            ("What is a nice day to go out?", "Saturday has the nicest weather.", []),
            ("Is a picnic on Friday a good idea, and why?", "Yes. Friday looks good for a picnic", ["sunny"])
        ])
    }

    /// Small words further along don't make it a question about what something is.
    func testAnAFurtherAlongDoesNotAskForAMeaning() {
        check(july, [
            ("What is the chance of a thunderstorm tomorrow?", "Thunderstorms are likely from 4 to 8 PM tomorrow (65%)", []),
            ("What is the forecast for a hike on Friday?", "Friday looks good for a hike", ["sunny"]),
            ("What is the weather going to be like in a few hours?", "Partly cloudy at 4 PM today", ["91°F"]),
            ("What is humidity like tomorrow?", "The dew point is about 74°F tomorrow", ["68 to 88%"]),
            ("What is the UV like tomorrow?", "The UV index reaches 9 tomorrow", [])
        ])
    }

    func testGenuineExplanationsStillClassifyAsExplanation() {
        for question in ["What is a dew point?", "What's a dew point?", "What is wind chill?", "What's wind chill?", "What is UV?", "What is an ice storm?", "What exactly is a wind advisory?",
                         "Why is it raining?", "Why is Friday the best day for a picnic?", "What does freezing drizzle mean?", "Explain what a cold front is"] {
            XCTAssertEqual(focus(question), .explanation, question)
        }
        check(december, [
            ("What is a dew point?", "The dew point is the temperature the air has to cool to", []),
            ("What is wind chill?", "Wind chill is how much colder it feels", []),
            ("Why is Friday the best day for a picnic?", "The forecast doesn't say why.", [])
        ])
    }

    // MARK: 2. Warmer or cooler by a day

    func testCoolOffByFridayComparesAgainstTodayNotLaterDays() {
        // Friday is cooler than today, though Saturday warms up again.
        let friday = june([85, 84, 82, 70, 75, 78, 80])
        for question in ["Will it cool off by Friday?", "Will it cool down by Friday?", "Will it get cooler by Friday?", "Is it going to be colder by Friday?", "Will temperatures drop by Friday?",
                         "Will the temperature fall by Friday?", "Will it cool off on Friday?"] {
            check(friday, [(question, "Yes. Friday is cooler than today, with a high of 70°F against 85°F.", [])])
        }
        for question in ["Will it warm up by Friday?", "Will it heat up by Friday?", "Will temperatures rise by Friday?"] {
            check(friday, [(question, "No. Friday is cooler than today, with a high of 70°F against 85°F.", [])])
        }
        // It cools off on Saturday, and not before.
        check(june([85, 86, 87, 86, 65, 66, 68]), [
            ("Will it cool off by Friday?", "No. Friday is about the same as today, with a high of 86°F against 85°F.", ["65°F Saturday"]),
            ("Will it cool off by Saturday?", "Yes. Saturday is cooler than today, with a high of 65°F against 85°F.", []),
            ("Will it cool off after Friday?", "Yes. Saturday is cooler than Friday, with a high of 65°F against 86°F.", []),
            ("When will it cool off?", "Saturday, with a high of 65°F against 85°F today.", [])
        ])
    }

    func testWarmUpByThursdayComparesAgainstToday() {
        check(june([42, 44, 60, 52, 50, 48, 49]), [
            ("Will it warm up by Thursday?", "Yes. Thursday is warmer than today, with a high of 60°F against 42°F.", []),
            ("Will it get warmer by Thursday?", "Yes. Thursday is warmer than today, with a high of 60°F against 42°F.", []),
            ("Will it warm up before Thursday?", "A little. Tomorrow is warmer than today, with a high of 44°F against 42°F.", ["60°F Thursday"]),
            ("Will it cool off by Thursday?", "No. Thursday is warmer than today, with a high of 60°F against 42°F.", [])
        ])
        // Four degrees is a little, and five is a change.
        check(july, [
            ("Will it warm up by tomorrow?", "A little. Tomorrow is warmer than today, with a high of 95°F against 91°F.", ["82°F Saturday"]),
            ("Will it cool off by Thursday?", "Yes. Thursday is cooler than today, with a high of 86°F against 91°F.", [])
        ])
    }

    /// "After Thursday" starts on Friday, and is measured from Thursday.
    func testAfterADayIsMeasuredFromThatDay() {
        check(december, [
            ("Will it cool off after Thursday?", "Yes. Friday is colder than Thursday, with a high of 37°F against 61°F.", []),
            ("Does it get colder after Thursday?", "Yes. Friday is colder than Thursday, with a high of 37°F against 61°F.", []),
            ("Will it get warmer after Friday?", "Yes. Sunday is warmer than Saturday, with a high of 39°F against 33°F.", []),
            ("Will it cool off after tomorrow?", "Yes. Friday is colder than tomorrow, with a high of 37°F against 55°F.", []),
            ("When will it warm up after today?", "Tomorrow, with a high of 55°F against 46°F today.", []),
            ("Will it warm up after tonight?", "Yes. Tomorrow is warmer than today, with a high of 55°F against 46°F.", []),
            ("Will it be colder after Thursday than today?", "Yes. After Thursday is colder than today, with a high of 41°F against 46°F.", []),
            // Everything else about those days.
            ("Will it rain after today?", "Yes. Rain is expected from 4 PM tomorrow to 2 PM Thursday.", []),
            ("Will it snow after tomorrow?", "Yes. Snow is likely from 5 to 10 AM Friday (75%).", []),
            ("Will it be windy after tomorrow?", "Yes. Gusts reach 48 mph", ["Thursday"]),
            // One day, and an event on a day.
            ("Will it snow the day after tomorrow?", "No.", ["2 PM Thursday"]),
            ("Will it rain after today's game?", "No. Today looks dry.", []),
            // The forecast ends on Monday, so it can't say.
            ("Will it warm up after Monday?", "Cloudy on Monday", ["41°F"])
        ])
        check(july, [
            ("Will it warm up after tomorrow?", "No. Highs stay close to 86°F through Monday.", []),
            ("What is the best day for a picnic after tomorrow?", "Friday looks like the best day for a picnic", [])
        ])
    }

    /// Warm on Wednesday, and cold again by the day asked about: neither a yes nor a no says that.
    func testAChangeThatDoesNotLastIsSpelledOut() {
        check(december, [("Will it warm up by Friday?", "Tomorrow is warmer than today, with a high of 55°F against 46°F, but Friday's high is 37°F.", [])])
    }

    func testWithinADayTheTrendIsAgainstNow() {
        check(december, [
            ("Will it warm up by 3 PM?", "Yes. It's 38°F now and about 46°F at 3 PM today.", []),
            ("Will it cool off by 5 PM?", "No. It's 38°F now and about 45°F at 5 PM today.", []),
            ("When will it warm up today?", "It's 38°F now and about 46°F at 3 PM today.", [])
        ])
    }

    /// An evening cools off from its own afternoon, whichever way the week is going.
    func testAnEveningIsHeldAgainstItsOwnDay() {
        for question in ["Will it cool off tomorrow evening?", "Will it cool off tomorrow night?", "Will it cool off after 5 PM tomorrow?", "Will temperatures drop tomorrow evening?"] {
            check(december, [(question, "A little. Tomorrow night's low is around 38°F, bottoming out near 11 PM. Tomorrow's high is 55°F.", [])])
        }
        check(december, [
            ("Does it cool down Thursday evening?", "Yes. Thursday night's low is around 27°F", ["Thursday's high is 61°F."]),
            ("Does it cool off at night this weekend?", "A little. Saturday night's low is around 19°F", ["Saturday's high is 33°F."]),
            ("Will it cool off by tomorrow evening?", "No. Tomorrow is warmer than today, with a high of 55°F against 46°F.", []),
            // Asked when, a time on that day.
            ("When will it cool off tomorrow?", "Tomorrow night's low is around 38°F, bottoming out near 11 PM.", []),
            ("When will it warm up tomorrow?", "Tomorrow's high is 55°F, around 3 PM.", []),
            ("When will temperatures rise on Friday?", "Friday's high is 37°F, around 3 PM.", [])
        ])
    }

    // MARK: 2. Over a number, and just over

    func testOverTemperatureThresholdIsNotReadAsFinished() {
        let hot = june([84, 94, 88, 82, 80, 79, 81])
        for question in ["Will it be over 90 tomorrow?", "Will it be over 90 degrees tomorrow?", "Will it be over 90° tomorrow?", "Will it be over 90F tomorrow?", "Will it get over 90 tomorrow?",
                         "Is it going to go over 90 tomorrow?", "Will tomorrow be over 90?", "Will it be more than 90 tomorrow?", "Will it be hotter than 90 tomorrow?", "Will it be above 90 tomorrow?"] {
            check(hot, [(question, "Yes. It reaches 90°F around", ["tomorrow", "94°F"])])
        }
        check(hot, [
            ("Will it be over 85 on Thursday?", "Yes. It reaches 85°F around", ["88°F"]),
            ("Will it be over 100 degrees tomorrow?", "No. The warmest it gets is 94°F, around 3 PM tomorrow.", []),
            ("Will it be over 90 on Friday?", "No. The warmest it gets is 82°F, around 3 PM Friday.", []),
            ("Will it be over 90 at 8 AM tomorrow?", "No. It's about", ["at 8 AM tomorrow"]),
            ("Is it over 85 right now?", "No.", ["right now"]),
            ("When will it be over 90?", "It reaches 90°F around", ["tomorrow"]),
            ("Which days will be over 85?", "Tomorrow (94°F) and Thursday (88°F).", []),
            ("Will it be under 90 on Friday?", "Yes. It stays below 90°F on Friday.", ["82°F"])
        ])
        check(june([78, 82, 80, 79, 77, 76, 78]), [("Will it be over 90 tomorrow?", "No. The warmest it gets is 82°F, around 3 PM tomorrow.", [])])
        // 90 itself isn't over 90. It is hitting it.
        check(june([84, 90, 88, 82, 80, 79, 81]), [
            ("Will it be over 90 tomorrow?", "Possibly. It peaks right at 90°F", []),
            ("Will it hit 90 tomorrow?", "Yes. It reaches 90°F", [])
        ])
    }

    func testEachNumberIsHeldAgainstWhatItMeasures() {
        check(december, [
            ("Will the wind be over 20 mph tomorrow?", "No. The wind only reaches 8 mph tomorrow, with gusts up to 14 mph.", []),
            ("Will it be over 20 mph tomorrow?", "No. The wind only reaches 8 mph tomorrow", []),
            ("Will winds be over 20 mph Thursday?", "Yes. The wind reaches 26 mph", ["48 mph"]),
            ("Will winds be over 40 mph Thursday?", "Only in gusts. The wind reaches 26 mph, with gusts up to 48 mph", []),
            ("Will gusts be over 30 mph Thursday?", "Yes. Gusts reach 48 mph", []),
            ("When will the wind be over 20 mph?", "From 6 AM to 3 PM Thursday", ["48 mph"]),
            ("Will we get over an inch of rain?", "Yes. About 1.56 inches", []),
            ("Will we get over 2 inches of rain?", "No. About 1.56 inches", []),
            ("Will we get over a foot of snow?", "No. About 1 inch", ["Friday"]),
            // A yes would read "Yes. About 1 inch."
            ("Will we get over an inch of snow?", "Possibly. About 1 inch", ["Friday"]),
            ("Will we get at least an inch of snow?", "Yes. About 1 inch", ["Friday"]),
            ("Is there over a 50% chance of rain tomorrow?", "Yes. The chance of rain is 70% tomorrow.", []),
            ("Is there over a 90% chance of rain tomorrow?", "No. The chance of rain is 70% tomorrow.", []),
            ("Will the humidity be over 70% tomorrow?", "Yes. The humidity runs from 62% to 92% tomorrow.", []),
            ("Will the rain last over 30 hours?", "No. About 22 hours", ["2 PM Thursday"])
        ])
        check(july, [
            ("Will the heat index be over 100 tomorrow?", "Yes. It feels like 104°F at its hottest", []),
            // Not whether the heat is finished.
            ("Is the heat over 100 tomorrow?", "No. The warmest it gets is 95°F", ["feels like 104°F"]),
            ("Will the UV be over 5 tomorrow?", "Yes. The UV index reaches 9 tomorrow", []),
            ("Will the UV be over 10 tomorrow?", "No. The UV index only reaches 9 tomorrow", []),
            ("Will the dew point be under 60 tomorrow?", "No. The dew point is 74°F tomorrow.", []),
            ("Will the air quality be over 100?", "Yes. The air quality index is 112", []),
            ("Which days will the wind be over 20 mph?", "Tomorrow (gusts up to 40 mph) and Monday (gusts up to 30 mph).", [])
        ])
    }

    /// "Over" is spelled out as above, during, or finished, before anything else reads the question.
    func testWhatOverMeans() {
        for (typed, meant) in [("will it be over 90 tomorrow", "will it be above 90 tomorrow"), ("will gusts go over 40 mph", "will gusts go above 40 mph"),
                               ("over an inch of rain", "above an inch of rain"), ("over half a foot of snow", "above half a foot of snow"), ("will it be under 32", "will it be below 32"),
                               ("is it warmer than 60 out", "is it above 60 out"), ("no more than 2 inches", "below 2 inches"),
                               ("will it rain over the weekend", "will it rain during the weekend"), ("is it dry over lunch", "is it dry during lunch"), ("will it freeze over night", "will it freeze overnight"),
                               // Finished, and nothing to do with a number.
                               ("is the rain over", "is the rain over"), ("when will the storm be over", "when will the storm be over"), ("will it be over by 5", "will it be over by 5"),
                               ("will it be over 3 days from now", "will it be over 3 days from now"), ("will it be over in 2 hours", "will it be over in 2 hours"),
                               ("is it safe for someone over 65", "is it safe for someone over 65"), ("is tomorrow warmer than today", "is tomorrow warmer than today")] {
            XCTAssertEqual(AskQuestion.settled(typed), meant)
        }
    }

    func testGenuineWhenWillItBeOverStillAnswersRainEnding() {
        let raining = week(2026, 6, 16, at: 10) { day, hour in
            day == 0 && (9...13).contains(hour) ? Hour(temp: 65, chance: 90, rain: 3, code: 63) : Hour(temp: Self.curve(60, 76, hour))
        }
        check(raining, [
            ("When will it be over?", "It should end around 1 PM today", []),
            ("When will the rain be over?", "It should end around 1 PM today", []),
            ("Is the rain over?", "No. It's raining now", ["1 PM"]),
            ("Is it over yet?", "No. It's raining now", ["1 PM"]),
            ("Will it be over by 3 PM?", "Yes.", ["1 PM"])
        ])
        check(december, [
            ("Is the rain over?", "Yes. It's dry and cloudy right now.", ["4 PM tomorrow"]),
            ("When will the rain be over?", "It should end around 2 PM Thursday.", ["4 PM tomorrow"]),
            ("When will the storm be over?", "It should end around 2 PM Thursday.", ["4 PM tomorrow"]),
            ("Will the rain be over by Thursday night?", "Yes. It should end around 2 PM Thursday.", []),
            ("Will it rain over the weekend?", "No. This weekend looks dry.", [])
        ])
        check(july, [
            ("Will the storm be over by Friday?", "Yes. Nothing stormy shows up on Friday.", ["4 to 8 PM tomorrow"]),
            ("Will the storm last until Friday?", "No. Nothing stormy shows up on Friday.", ["4 to 8 PM tomorrow"]),
            ("Will the heat be over tomorrow?", "No. It feels like 104°F", ["Heat Advisory"])
        ])
        // Over after a day is over by the end of it.
        check(december, [
            ("Will the rain be over after tomorrow?", "No. It should end around 2 PM Thursday.", []),
            ("Will the storm be over after tomorrow?", "No. It should end around 2 PM Thursday.", []),
            ("Is the storm over after Thursday?", "Yes. It should end around 2 PM Thursday.", []),
            ("Will the rain last after Thursday?", "No. It should end around 2 PM Thursday.", []),
            ("Will the rain last after tomorrow?", "Yes. It should end around 2 PM Thursday.", [])
        ])
        check(july, [
            ("Will the storm be over after tomorrow?", "Yes. It should end around 8 PM tomorrow.", []),
            ("Will the rain be over after Thursday?", "Yes. It should end around 8 PM tomorrow.", [])
        ])
    }

    // MARK: 3. A snowstorm with an icy hour in it

    /// Tuesday, January 13, 2026, 9 AM. A foot of snow from 6 PM tomorrow to 6 AM Thursday, with freezing drizzle at 5 AM only.
    private var snowstorm: ForecastGroundingSnapshot {
        week(2026, 1, 13, at: 9) { day, hour in
            let temp = Self.curve(20, 30, hour)
            if day == 2, hour == 5 { return Hour(temp: temp, chance: 90, rain: 0.4, code: 56, wind: 14, gust: 25) }
            return day == 1 && hour >= 18 || day == 2 && hour <= 6 ? Hour(temp: temp, chance: 95, rain: 2.4, snow: 2.54, code: 75, wind: 18, gust: 30) : Hour(temp: temp, code: 3)
        }
    }

    /// The same Tuesday. Light snow from 1 to 6 PM tomorrow, with freezing rain at 3 PM only.
    private var icySnow: ForecastGroundingSnapshot {
        week(2026, 1, 13, at: 9) { day, hour in
            let temp = Self.curve(22, 30, hour)
            guard day == 1, (13...18).contains(hour) else { return Hour(temp: temp, code: 3) }
            return hour == 15 ? Hour(temp: temp, chance: 90, rain: 1, code: 66, gust: 20) : Hour(temp: temp, chance: 90, rain: 0.8, snow: 0.6, code: 73, gust: 20)
        }
    }

    func testOneHourOfFreezingDrizzleDoesNotHideTwelveInchSnowstorm() {
        let spells = ForecastVoice(snowstorm).spellsAhead
        XCTAssertEqual(spells.count, 1)
        XCTAssertEqual(spells.first?.kind, .ice, "The icy hour is what matters on the roads")
        XCTAssertEqual(spells.first?.hasSnow, true)
        XCTAssertEqual(spells.first?.snowCM ?? 0, 30.5, accuracy: 0.1)
        check(snowstorm, [
            ("Will it snow?", "Yes. Snow mixed with freezing rain or sleet is expected from 6 PM tomorrow to 6 AM Thursday.", ["12 inches"]),
            ("Will it snow tomorrow?", "Yes. Snow mixed with freezing rain or sleet", ["12 inches"]),
            ("Will it snow Thursday?", "Yes. Snow mixed with freezing rain or sleet", ["6 AM Thursday"]),
            ("How much snow are we getting?", "About 12 inches from 6 PM tomorrow to 6 AM Thursday.", []),
            ("Will we get over 6 inches of snow?", "Yes. About 12 inches", []),
            ("When will it start snowing?", "Snow mixed with freezing rain or sleet should start around 6 PM tomorrow", []),
            ("Which day will it snow?", "Snow is in the forecast for tomorrow (95%) and Thursday (95%).", []),
            ("Do I need to shovel?", "Yes. About 12 inches", []),
            ("Will it be snowing hard tomorrow night?", "Yes. The heaviest snow", ["12 inches"]),
            // It hasn't started tonight.
            ("Will it be snowing hard tonight?", "No. There's no snow in the forecast tonight.", ["6 PM tomorrow"])
        ])
        // The water in it is mostly snow, not rain.
        check(snowstorm, [
            ("How much rain will we get?", "About 1.15 inches from 6 PM tomorrow to 6 AM Thursday. That counts about 12 inches of snow, melted.", []),
            ("Will it rain tomorrow?", "No. Snow mixed with freezing rain or sleet", ["12 inches"])
        ])
        // The hour itself is freezing drizzle, and the rest is snow.
        check(snowstorm, [
            ("Will it snow at 5 AM Thursday?", "No. Freezing rain or sleet is expected around 5 AM Thursday, not snow.", []),
            ("Will it snow at 10 PM tomorrow?", "Yes.", [])
        ])
    }

    /// Saying there's snow doesn't take the ice off the roads.
    func testAnIcyHourStillCountsInAnswersAboutSafety() {
        for week in [icySnow, snowstorm] {
            check(week, [
                ("Can my kids walk home from school tomorrow?", "Better not.", ["freezing rain"]),
                ("Will the roads be icy tomorrow?", "Possibly.", ["freezing rain"]),
                ("Will school be cancelled tomorrow?", "Possibly.", ["freezing rain"])
            ])
        }
        check(icySnow, [
            ("Is it safe to drive tomorrow afternoon?", "Better to wait if you can.", ["freezing rain", "6 PM"]),
            ("Could we lose power tomorrow?", "Possibly.", ["ice brings down lines"]),
            ("Will it snow tomorrow?", "Yes. Snow mixed with freezing rain or sleet is expected from 1 to 6 PM tomorrow.", ["1 inch"])
        ])
        check(snowstorm, [
            ("Is it safe to drive home at 7 PM tomorrow?", "Better to wait if you can.", ["freezing rain", "6 AM Thursday"]),
            // Tomorrow's ice is the reason to get ready before tomorrow.
            ("Should I put salt down before tomorrow?", "Yes.", ["freezing rain", "6 PM tomorrow"]),
            ("Do I need to shovel before tomorrow?", "Yes.", ["6 inches"])
        ])
    }

    func testFreezingRainOnItsOwnIsStillNotSnow() {
        let ice = week(2026, 1, 13, at: 9) { day, hour in
            day == 1 && (13...18).contains(hour) ? Hour(temp: 28, chance: 90, rain: 1, code: 66) : Hour(temp: Self.curve(22, 30, hour), code: 3)
        }
        XCTAssertEqual(ForecastVoice(ice).spellsAhead.map(\.hasSnow), [false])
        check(ice, [
            ("Will it snow tomorrow?", "No. Freezing rain or sleet is expected from 1 to 6 PM tomorrow, not snow.", []),
            ("Will the roads be icy tomorrow?", "Possibly. Freezing rain or sleet", [])
        ])
    }

    /// Past the hourly forecast there's only a card for the day, and its one code can be the icy hour's.
    func testADayCardWithAnIcyCodeKeepsItsSnow() throws {
        var cards = snowstorm
        let tomorrow = ForecastVoice(cards).start(ofDay: 1)
        cards.report.hourly.removeAll { $0.time >= tomorrow }
        cards.report.daily[1].weatherCode = 56
        cards.report.daily[2].weatherCode = 56
        let spell = try XCTUnwrap(ForecastVoice(cards).spellsAhead.first)
        XCTAssertEqual(spell.kind, .ice)
        XCTAssertTrue(spell.hasSnow)
        check(cards, [("Will it snow tomorrow?", "Yes. Snow mixed with freezing rain or sleet", ["6 inches"]), ("How much snow tomorrow?", "About 6 inches", [])])
    }

    /// The National Weather Service's hours don't say how much falls.
    func testAnIcySnowstormWithoutAmountsSaysSo() {
        var unsized = snowstorm
        for index in unsized.report.hourly.indices { (unsized.report.hourly[index].snowfall, unsized.report.hourly[index].precipitation) = (nil, nil) }
        for index in unsized.report.daily.indices { (unsized.report.daily[index].snowfallSum, unsized.report.daily[index].precipitationSum) = (nil, nil) }
        XCTAssertEqual(ForecastVoice(unsized).spellsAhead.map(\.isSized), [false])
        check(unsized, [("Will it snow tomorrow?", "Yes. Snow mixed with freezing rain or sleet", []), ("How much snow tomorrow?", "This forecast doesn't say how much", [])])
    }

    // MARK: 4. Days and hours from now

    func testDaysFromNowIsNotReadAsNow() {
        for (question, day) in [("Will it rain 3 days from now?", 3), ("Will it rain three days from now?", 3), ("What will the high be 5 days from now?", 5), ("What will the high be five days from today?", 5),
                                ("Will it rain 1 day from now?", 1), ("Will it snow a couple of days from now?", 2), ("What's the weather in 4 days?", 4), ("What's the weather in four days' time?", 4),
                                ("Is it warmer in 3 days from now?", 3), ("Will it rain a week from now?", 7), ("Will it rain two weeks from now?", 14), ("Will it be hot a month from now?", 30)] {
            let reading = read(question)
            XCTAssertFalse(reading.isNow, question)
            XCTAssertEqual(reading.dayOffset, day, question)
        }
        let wetFriday = week(2026, 6, 16, at: 10) { day, hour in
            day == 3 && (10...16).contains(hour) ? Hour(temp: 60, chance: 90, rain: 3, code: 63) : Hour(temp: Self.curve(58, 76, hour))
        }
        check(wetFriday, [
            ("Will it rain 3 days from now?", "Yes. Rain is expected from 10 AM to 4 PM Friday.", []),
            ("Will it rain 2 days from now?", "No. Thursday looks dry.", []),
            ("Will it rain 5 days from now?", "No. Sunday looks dry.", []),
            ("Will it rain a few days from now?", "Yes. Rain is expected from 10 AM to 4 PM Friday.", [])
        ])
        check(december, [
            ("How hot will it be 2 days from now?", "Thursday's high is 61°F", []),
            ("What will the weather be like 5 days from now?", "Partly cloudy on Sunday", ["39°F"]),
            ("What will the weather be a week from now?", "That's past the end of this forecast", ["December 29"])
        ])
    }

    func testHoursFromNowAreAClockTimeOnTheDayTheyLand() {
        // From 10 AM Tuesday.
        for (question, day, time) in [("Will it rain 2 hours from now?", 0, "today at 12 pm"), ("Will it rain an hour from now?", 0, "today at 11 am"), ("Will it rain twelve hours from now?", 0, "today at 10 pm"),
                                      ("Will it rain 20 hours from now?", 1, "tomorrow at 6 am"), ("Will it rain 48 hours from now?", 2, "thursday at 10 am"), ("Will it rain in 72 hours?", 3, "friday at 10 am")] {
            let reading = read(question)
            XCTAssertFalse(reading.isNow, question)
            XCTAssertEqual(reading.dayOffset, day, question)
            XCTAssertTrue(reading.question.lowercased().contains(time), "\(question) → \(reading.question)")
        }
        check(december, [
            ("What's the temperature 2 hours from now?", "About 43°F at 11 AM today.", []),
            ("Will it rain 48 hours from now?", "Yes. Rain is expected", ["2 PM Thursday"]),
            ("How cold will it be 72 hours from now?", "About 31°F at 9 AM Friday.", [])
        ])
    }

    func testNowIsStillNow() {
        for question in ["Is it raining right now?", "What is the temperature now?", "How windy is it now?", "Is it snowing at the moment?"] { XCTAssertTrue(read(question).isNow, question) }
        XCTAssertFalse(read("Will it rain from now on?").isNow)
        check(december, [
            ("What's the temperature now?", "It's 38°F and cloudy right now", []),
            ("Will it rain between now and Friday?", "Yes. Rain is expected from 4 PM tomorrow to 2 PM Thursday.", []),
            ("Will it rain from now until 5 PM?", "No. It looks dry before 5 PM today.", [])
        ])
    }

    // MARK: 4. The days the clocks change

    /// Clocks go forward an hour at 2 AM on March 8, 2026, and back an hour at 2 AM on November 1. Both are Sundays.
    private let clockChanges: [(month: Int, day: Int, saturday: DateComponents)] = [
        (3, 8, DateComponents(month: 3, day: 7)), (11, 1, DateComponents(month: 10, day: 31))
    ]

    func testDSTSpringForwardAndFallBackWallClockHoursAreExact() throws {
        let cal = ForecastGrounding.calendar(newYork)
        for change in clockChanges {
            let sunday = week(2026, change.month, change.day, at: 0) { _, hour in Hour(temp: Self.curve(38, 55, hour)) }
            let voice = ForecastVoice(sunday)
            for hour in [0, 1, 3, 9, 12, 18, 23, 24, 30, 33] {
                let time = voice.time(day: 0, hour: hour)
                XCTAssertEqual(cal.component(.hour, from: time), hour % 24, "hour \(hour) on \(change.month)/\(change.day)")
                XCTAssertEqual(voice.offset(time), hour / 24, "hour \(hour) on \(change.month)/\(change.day)")
            }
            XCTAssertEqual(voice.end(of: sunday.report.daily[0]), voice.start(ofDay: 1))
            XCTAssertEqual(voice.hours(voice.start(ofDay: 0), voice.start(ofDay: 1)).count, change.month == 3 ? 23 : 25)

            // The hours a question picks, 9 AM to noon. The old rules' resolveWindow is gone with them.
            let start = voice.time(day: 0, hour: 9), end = voice.time(day: 0, hour: 12)
            XCTAssertEqual([start, end].map { cal.component(.hour, from: $0) }, [9, 12])
            XCTAssertEqual(voice.hours(start, end).map { cal.component(.hour, from: $0.time) }, [9, 10, 11])

            // Saturday night runs from 6 PM to 8 AM, whatever the clocks do in the middle of it.
            let saturday = week(2026, change.saturday.month!, change.saturday.day!, at: 12) { _, hour in Hour(temp: Self.curve(38, 55, hour)) }
            let saturdayVoice = ForecastVoice(saturday)
            let night = (start: saturdayVoice.time(day: 0, hour: 18), end: saturdayVoice.time(day: 1, hour: 8))
            XCTAssertEqual([night.start, night.end].map { cal.component(.hour, from: $0) }, [18, 8])
            XCTAssertEqual([night.start, night.end].map { saturdayVoice.offset($0) }, [0, 1])
        }
    }

    func testQuestionsAboutADayTheClocksChange() {
        /// Rain from 3 to 5 PM on the Sunday, and a gust of 50 mph at 5 PM. It's a degree warmer every hour until 11 PM.
        func hour(_ isSunday: Bool, _ hour: Int) -> Hour {
            Hour(temp: Double(30 + hour), chance: isSunday && (15...17).contains(hour) ? 80 : 3, rain: isSunday && (15...17).contains(hour) ? 2 : 0,
                 code: isSunday && (15...17).contains(hour) ? 63 : 1, gust: isSunday && hour == 17 ? 50 : 12)
        }
        for change in clockChanges {
            let before = week(2026, change.saturday.month!, change.saturday.day!, at: 9) { hour($0 == 1, $1) }
            let after = week(2026, change.month, change.day, at: 9) { hour($0 == 0, $1) }
            for (forecast, day) in [(before, "tomorrow"), (after, "today")] {
                check(forecast, [
                    ("When will the rain start \(day)?", "Rain should start around 3 PM \(day)", ["5 PM"]),
                    ("Will it rain at 3 PM \(day)?", "Yes.", ["3 to 5 PM"]),
                    ("Will it rain at 2 PM \(day)?", "No. It looks dry at 2 PM \(day).", []),
                    ("Will it rain at 6 PM \(day)?", "No. It looks dry at 6 PM", []),
                    ("What's the temperature at noon \(day)?", "About 42°F at noon \(day).", []),
                    ("What's the UV at 2 PM \(day)?", "The UV index is 4 at 2 PM \(day)", []),
                    ("How windy will it be at 5 PM \(day)?", "Gusts reach 50 mph, strongest around 5 PM \(day).", []),
                    ("How windy will it be at 4 PM \(day)?", "The wind stays light at 4 PM \(day)", [])
                ])
            }
        }
        // A day later by the clock on the wall isn't 24 hours later.
        let spring = week(2026, 3, 7, at: 9) { hour($0 == 1, $1) }, fall = week(2026, 10, 31, at: 9) { hour($0 == 1, $1) }
        check(spring, [("What's the temperature 24 hours from now?", "About 40°F at 10 AM tomorrow.", []), ("What's the temperature 1 day from now?", "Tomorrow's high is 53°F", [])])
        check(fall, [("What's the temperature 24 hours from now?", "About 38°F at 8 AM tomorrow.", []), ("What's the temperature 1 day from now?", "Tomorrow's high is 53°F", [])])
    }

    /// Rain through every hour of a day lasts all day, with 23 of them or 25.
    func testAllDayRainOnAShortDayAndALongOne() {
        for change in clockChanges {
            let wet = week(2026, change.saturday.month!, change.saturday.day!, at: 9) { day, hour in
                day == 1 ? Hour(temp: 45, chance: 90, rain: 0.8, code: 61) : Hour(temp: Self.curve(38, 55, hour))
            }
            check(wet, [("Will it rain tomorrow?", "Yes. Rain is expected all day tomorrow", []), ("Will it rain on Monday?", "No. Monday looks dry.", [])])
        }
    }

    /// Havana's clocks go forward at midnight, so March 8, 2026 starts at 1 AM.
    func testADayThatStartsAtOneInTheMorning() throws {
        let havana = try XCTUnwrap(TimeZone(identifier: "America/Havana")), cal = ForecastGrounding.calendar(havana)
        let forecast = week(2026, 3, 7, at: 9, in: havana) { day, hour in
            day == 1 && hour == 15 ? Hour(temp: 80, chance: 80, rain: 2, code: 63) : Hour(temp: Double(60 + hour))
        }
        let voice = ForecastVoice(forecast)
        for hour in [9, 15, 23] { XCTAssertEqual(cal.component(.hour, from: voice.time(day: 1, hour: hour)), hour) }
        check(forecast, [
            ("Will it rain at 3 PM tomorrow?", "Yes.", ["3 PM tomorrow"]),
            ("Will it rain at 4 PM tomorrow?", "No. It looks dry at 4 PM tomorrow.", []),
            ("What's the temperature at 9 AM tomorrow?", "About 69°F at 9 AM tomorrow.", [])
        ])
    }

    // MARK: Asking

    private func said(_ question: String, _ forecast: ForecastGroundingSnapshot) -> String {
        ForecastAnswers.draft(question: question, snapshot: forecast).spoken
    }

    /// Each question, how its answer starts, and what else it says.
    private func check(_ forecast: ForecastGroundingSnapshot, _ asks: [(question: String, start: String, says: [String])], line: UInt = #line) {
        for ask in asks {
            let answer = said(ask.question, forecast)
            XCTAssertTrue(answer.hasPrefix(ask.start), "\(ask.question) → \(answer)", line: line)
            for fact in ask.says { XCTAssertTrue(answer.contains(fact), "\(ask.question) → \(answer), without “\(fact)”", line: line) }
        }
    }

    private func focus(_ question: String) -> QuestionFocus { QuestionSketchParser.sketch(question, now: july.now, timeZone: newYork).focus }

    /// Read at 10 AM on Tuesday, June 16, 2026.
    private func read(_ question: String) -> QuestionTime.Reading { QuestionTime.read(question, now: june([80, 80, 80, 80, 80, 80, 80]).now, timeZone: newYork) }

    // MARK: Forecasts

    private let newYork = TimeZone(identifier: "America/New_York")!

    /// One hour, in °F, percent, millimeters of water, centimeters of snow, and mph.
    private struct Hour {
        var temp: Double
        var chance = 3.0
        var rain = 0.0
        var snow = 0.0
        var code = 1
        var wind = 7.0
        var gust = 12.0
    }

    /// Coolest until 6 AM, and warmest at 3 PM.
    private static func curve(_ low: Double, _ high: Double, _ hour: Int) -> Double { low + (high - low) * max(0, sin(Double(hour - 6) / 18 * .pi)) }

    /// Seven dry days with these highs, from Tuesday, June 16, 2026, at 10 AM. Each low is 18° under the high.
    private func june(_ highs: [Double]) -> ForecastGroundingSnapshot {
        week(2026, 6, 16, at: 10) { day, hour in Hour(temp: Self.curve(highs[day] - 18, highs[day], hour)) }
    }

    /// A week built from real hours, one after another, so the day the clocks change has 23 of them, or 25. `make` gets the day, and the hour on the clock.
    private func week(_ year: Int, _ month: Int, _ day: Int, at hour: Int, in zone: TimeZone? = nil, _ make: (Int, Int) -> Hour) -> ForecastGroundingSnapshot {
        let zone = zone ?? newYork, cal = ForecastGrounding.calendar(zone)
        func celsius(_ fahrenheit: Double) -> Double { (fahrenheit - 32) / 1.8 }
        let now = cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        let midnights = (0...7).map { cal.startOfDay(for: cal.date(from: DateComponents(year: year, month: month, day: day + $0, hour: 12))!) }
        var hourly: [HourlyForecast] = [], daily: [DailyForecast] = []
        for offset in 0..<7 {
            let times = Array(stride(from: midnights[offset], to: midnights[offset + 1], by: 3600))
            let hours = times.map { make(offset, cal.component(.hour, from: $0)) }
            for (time, hour) in zip(times, hours) {
                let clock = cal.component(.hour, from: time)
                var item = HourlyForecast(time: time, temperature: celsius(hour.temp), apparentTemperature: celsius(hour.temp), precipitationProbability: hour.chance, precipitation: hour.rain,
                                          weatherCode: hour.code, isDay: (7..<18).contains(clock), uvIndex: (10..<15).contains(clock) ? 4 : 0, windSpeed: hour.wind * 1.609, windDirection: 200,
                                          humidity: 60, dewPoint: celsius(hour.temp - 12), pressure: 1012, visibility: 16_000, windGust: hour.gust * 1.609)
                item.snowfall = hour.snow
                hourly.append(item)
            }
            let worst = hours.max { ($0.rain + $0.snow, $0.chance) < ($1.rain + $1.snow, $1.chance) }!, snow = hours.map(\.snow).reduce(0, +)
            var card = DailyForecast(date: midnights[offset], weatherCode: worst.code, high: celsius(hours.map(\.temp).max()!), low: celsius(hours.map(\.temp).min()!),
                                     precipitationProbability: hours.map(\.chance).max(), precipitationSum: hours.map(\.rain).reduce(0, +), windSpeedMax: hours.map(\.wind).max()! * 1.609)
            if snow > 0 { card.snowfallSum = snow }
            card.sunrise = cal.date(bySettingHour: 7, minute: 0, second: 0, of: times[12])
            card.sunset = cal.date(bySettingHour: 18, minute: 0, second: 0, of: times[12])
            daily.append(card)
        }
        let first = hourly.last { $0.time <= now }!
        let current = CurrentConditions(time: now, temperature: first.temperature, apparentTemperature: first.temperature, humidity: 60, dewPoint: first.dewPoint, weatherCode: first.weatherCode, isDay: true,
                                        precipitation: first.precipitation ?? 0, cloudCover: 60, pressure: 1012, windSpeed: 11, windDirection: 200, windGust: 19, visibility: 16_000, uvIndex: 1)
        let place = WeatherLocation(name: "New York", region: "New York", country: "United States", coordinate: Coordinate(latitude: 40.7, longitude: -74), timeZoneIdentifier: zone.identifier, countryCode: "US")
        let report = WeatherReport(location: place, fetchedAt: now, timeZoneIdentifier: zone.identifier, current: current, hourly: hourly, daily: daily, minutely: [], isOfflineFallback: false)
        return ForecastGroundingSnapshot(report: report, units: .imperial, now: now, accuracy: nil)
    }
}
