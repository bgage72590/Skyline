import Foundation
import XCTest
@testable import SkylineCore

final class AskSkylineTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/New_York")!

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal
    }

    /// Tuesday 16 June 2026, 2:00 PM Eastern.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 14))!
    }

    func testPresetsPickTheToolTheQuestionNeeds() {
        let expected: [ForecastToolName] = [.rainTiming, .hourlyWindow, .dailySummary, .confidence]
        XCTAssertEqual(AskSkylinePresets.questions.count, expected.count)
        XCTAssertGreaterThanOrEqual(AskSkylinePresets.questions.count, 2)
        XCTAssertLessThanOrEqual(AskSkylinePresets.questions.count, 4)
        for (question, tool) in zip(AskSkylinePresets.questions, expected) {
            XCTAssertEqual(QuestionSketchParser.sketch(question, now: now, timeZone: tz).tool, tool, question)
        }
        let rain = QuestionSketchParser.sketch(AskSkylinePresets.questions[0], now: now, timeZone: tz)
        XCTAssertEqual(rain, QuestionSketch(tool: .rainTiming, dayOffset: 0, startHour: 15, hours: 2, dayCount: 1, focus: .rain, form: .yesNo))
        let jacket = QuestionSketchParser.sketch(AskSkylinePresets.questions[1], now: now, timeZone: tz)
        XCTAssertEqual(jacket, QuestionSketch(tool: .hourlyWindow, dayOffset: 0, startHour: 18, hours: 6, dayCount: 1, focus: .jacket, form: .yesNo))
        let yard = QuestionSketchParser.sketch(AskSkylinePresets.questions[2], now: now, timeZone: tz)
        XCTAssertEqual(yard.dayOffset, 0)
        XCTAssertEqual(yard.dayCount, 7)
        let saturday = QuestionSketchParser.sketch(AskSkylinePresets.questions[3], now: now, timeZone: tz)
        XCTAssertEqual(saturday.dayOffset, 4)
        XCTAssertEqual(saturday.tool, .confidence)
    }

    func testClockHoursAndAWalkThatAlreadyStarted() {
        XCTAssertEqual(QuestionSketchParser.clockHour(in: "at 3pm"), 15)
        XCTAssertEqual(QuestionSketchParser.clockHour(in: "3am"), 3)
        XCTAssertEqual(QuestionSketchParser.clockHour(in: "at 15"), 15)
        let later = calendar.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 16, minute: 30))!
        let rolled = QuestionSketchParser.sketch("Will it rain at 3?", now: later, timeZone: tz)
        XCTAssertEqual(rolled.startHour, 15)
        XCTAssertEqual(rolled.dayOffset, 1)
        let late = calendar.date(bySettingHour: 21, minute: 0, second: 0, of: now)!
        let tonight = QuestionSketchParser.sketch("Do I need a jacket tonight?", now: late, timeZone: tz)
        XCTAssertEqual(tonight.startHour, 21)
        XCTAssertEqual(tonight.hours, 3)
        let week = QuestionSketchParser.sketch("Will it rain this week?", now: now, timeZone: tz)
        XCTAssertEqual(week.tool, .rainTiming)
        XCTAssertEqual(week.dayCount, 7)
        XCTAssertEqual(week.form, .yesNo)
    }

    func testRainWindowUsesOnlyThoseHours() {
        let result = ForecastGrounding.rainTiming(
            ForecastToolArguments(dayOffset: 0, startHour: 15, hours: 2), fixture())
        XCTAssertTrue(result.canAnswer)
        XCTAssertTrue(result.text.contains("3 PM 64°F feels 61°F rain 80% 0.08\" wind 10 mph Light Rain rain-spread 65pts"), result.text)
        XCTAssertTrue(result.text.contains("Rain: yes at 3 PM (80%)."), result.text)
        XCTAssertTrue(result.text.contains("15-min: 3:15 PM 0.02\"."), result.text)
        XCTAssertFalse(result.text.contains("106"), "hours outside the window must not be included")
        XCTAssertLessThanOrEqual(result.text.count, ForecastToolCatalog.resultCharacterBudget)

        let dry = ForecastGrounding.rainTiming(ForecastToolArguments(dayOffset: 0, startHour: 14, hours: 1), fixture())
        XCTAssertTrue(dry.text.contains("Rain: no. Highest chance 10% at 2 PM."), dry.text)

        let missing = ForecastGrounding.rainTiming(ForecastToolArguments(dayOffset: 12, startHour: 15, hours: 2), fixture())
        XCTAssertFalse(missing.canAnswer)
        XCTAssertTrue(missing.text.hasPrefix("INSUFFICIENT:"))
    }

    func testHourlyWindowReportsTheJacketLineAndClampsTheLength() {
        let night = ForecastGrounding.hourlyWindow(ForecastToolArguments(dayOffset: 0, startHour: 18, hours: 6), fixture())
        XCTAssertTrue(night.canAnswer)
        XCTAssertTrue(night.text.contains("Coolest feels-like 45°F at 6 PM. Under 60°: yes. Max wind 6 mph. At or above 20 mph: no."), night.text)
        XCTAssertFalse(night.text.contains("106"))

        let wide = ForecastGrounding.hourlyWindow(ForecastToolArguments(dayOffset: 0, startHour: 8, hours: 50), fixture())
        XCTAssertTrue(wide.text.contains("8 AM"), wide.text)
        XCTAssertFalse(wide.text.contains("4 PM"), wide.text)
        XCTAssertFalse(wide.text.contains("11 PM"), wide.text)
    }

    func testDailySummaryPicksTheOutdoorDayInCode() {
        let result = ForecastGrounding.dailySummary(ForecastToolArguments(dayOffset: 0, dayCount: 7), fixture())
        XCTAssertTrue(result.canAnswer)
        XCTAssertTrue(result.text.contains("Best outdoor day: Wed (rain 5%, high 72°F, wind 6 mph)."), result.text)
        XCTAssertTrue(result.text.contains("Mon high"), result.text)
        XCTAssertTrue(result.text.contains("rain n/a"), result.text)
        XCTAssertFalse(result.text.contains("106"))
        XCTAssertLessThanOrEqual(result.text.count, ForecastToolCatalog.resultCharacterBudget)

        let none = ForecastGrounding.dailySummary(ForecastToolArguments(dayOffset: 9, dayCount: 1), fixture())
        XCTAssertFalse(none.canAnswer)
        XCTAssertTrue(none.text.hasPrefix("INSUFFICIENT:"))
    }

    func testConfidenceUsesSpreadModelsAndAccuracy() {
        let result = ForecastGrounding.confidence(ForecastToolArguments(dayOffset: 4), fixture(accuracy: accuracy()))
        XCTAssertTrue(result.canAnswer)
        XCTAssertTrue(result.text.contains("Low confidence: models differ by 11° on the high."), result.text)
        XCTAssertTrue(result.text.contains("Sources: NWS 68°F, HRRR 79°F, ECMWF 68°F."), result.text)
        XCTAssertTrue(result.text.contains("Model highs that day: HRRR 68°F, GFS 77°F. Highs differ by 9°."), result.text)
        XCTAssertTrue(result.text.contains("Local accuracy: blend temperatures off by about 3° over 30 days (40 verified hours). Rain caught 75% of rainy hours."), result.text)
        XCTAssertFalse(result.text.contains("210"), "the blend series is not a model disagreement")
        XCTAssertFalse(result.text.contains("Skyline blend"))

        var single = fixture()
        var days = single.report.daily
        let saturday = days.firstIndex { calendar.isDate($0.date, inSameDayAs: day(4)) }!
        days[saturday].sources = [SourceReading(name: "NWS", high: 20, low: 10, weight: 1)]
        days[saturday].highSpread = nil
        single.report.daily = days
        single.report.modelSeries = []
        let only = ForecastGrounding.confidence(ForecastToolArguments(dayOffset: 4), single)
        XCTAssertTrue(only.text.contains("Medium confidence: only one forecast available for this day."), only.text)

        let bare = ForecastGrounding.confidence(ForecastToolArguments(dayOffset: 4), fixture())
        XCTAssertTrue(bare.text.contains("Local accuracy: no verified history for this place yet."), bare.text)

        let demo = ForecastGrounding.confidence(ForecastToolArguments(dayOffset: 4), fixture(accuracy: accuracy(demo: true)))
        XCTAssertTrue(demo.text.contains("Local accuracy: demo numbers, not real checks."), demo.text)

        let far = ForecastGrounding.confidence(ForecastToolArguments(dayOffset: 12), fixture())
        XCTAssertFalse(far.canAnswer)
        XCTAssertTrue(far.text.hasPrefix("INSUFFICIENT:"))
    }

    func testUnknownToolAndOfflineCopy() {
        let unknown = ForecastGrounding.call(name: "forecast", arguments: ForecastToolArguments(), snapshot: fixture())
        XCTAssertFalse(unknown.canAnswer)
        XCTAssertTrue(unknown.text.contains("Unknown tool"))
        let offline = ForecastGrounding.rainTiming(
            ForecastToolArguments(dayOffset: 0, startHour: 15, hours: 1), fixture(offline: true))
        XCTAssertTrue(offline.text.hasPrefix("Saved forecast (offline)."), offline.text)
    }

    /// The model reads the question and nothing else: no place, no numbers, no alert text.
    func testTheModelSeesOnlyTheQuestion() async {
        var report = fixture().report
        report.alerts = [WeatherAlert(
            id: "a", event: "Tornado Warning", headline: "UNIQUEHEADLINE", severity: .extreme,
            urgency: nil, areaDescription: nil, description: "UNIQUEALERTNUM99", instruction: nil,
            effective: now, expires: now.addingTimeInterval(3600), ends: nil, senderName: nil
        )]
        let snapshot = ForecastGroundingSnapshot(report: report, units: .imperial, now: now)
        let model = ScriptedAssistant(reading: AskReading(subject: .plan, isOutdoors: true))
        _ = await ForecastAssistantSession.ask(
            question: " Can the roofers work tomorrow? ", snapshot: snapshot, providers: [model], preference: .automatic)
        XCTAssertEqual(model.prompt, "Question: Can the roofers work tomorrow?")
        XCTAssertNil(AskReading.instructions.rangeOfCharacter(from: .decimalDigits))

        let huge = String(repeating: "a", count: 300) + "ZZZZUNIQUE"
        XCTAssertFalse(AskReading.prompt(huge).contains("ZZZZUNIQUE"))
        XCTAssertLessThanOrEqual(AskReading.prompt(huge).count, 310)
    }

    /// However the model reads a question, every number in the answer is the forecast's own.
    func testNoReadingCanPutANumberInTheAnswerThatTheForecastDoesNotHave() {
        let snapshot = fixture()
        let hours = snapshot.report.hourly, days = snapshot.report.daily, units = snapshot.units
        let temps = hours.flatMap { [$0.temperature, $0.apparentTemperature ?? $0.temperature] } + days.flatMap { [$0.high, $0.low] }
            + [snapshot.report.current.temperature, snapshot.report.current.apparentTemperature]
        let coldest = temps.map(units.temperature).min()!.rounded(), hottest = temps.map(units.temperature).max()!.rounded()
        let chances = Set((hours.compactMap(\.precipitationProbability) + days.compactMap(\.precipitationProbability)).map { Int($0.rounded()) })
        func numbers(_ pattern: String, _ text: String) -> [Double] {
            let regex = try! NSRegularExpression(pattern: pattern)
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).flatMap { Double(text[$0]) }
            }
        }
        for reading in AskReading.all {
            for question in ["Can the roofers work tomorrow?", "when should I flush the radiator", "is this a good week for my telescope?"] {
                let text = ForecastReplies(AskQuestion(question, snapshot)).answer(reading).text
                XCTAssertFalse(text.isEmpty, question)
                for value in numbers(#"(-?\d+)°F"#, text) { XCTAssertTrue((coldest...hottest).contains(value), "\(text) \(reading)") }
                for value in numbers(#"(\d+)%"#, text) { XCTAssertTrue(chances.contains(Int(value)), "\(text) \(reading)") }
            }
        }
    }

    func testLowTonightUsesTheOvernightLowNotTheJacketLine() {
        var snapshot = fixture()
        snapshot.report.hourly.append(HourlyForecast(
            time: at(1, 6), temperature: 6, apparentTemperature: 4,
            precipitationProbability: 0, precipitation: 0, weatherCode: 0,
            isDay: false, windSpeed: 8
        ))
        let sketch = QuestionSketchParser.sketch("whats the low tonight?", now: now, timeZone: tz)
        XCTAssertEqual(sketch.tool, .overnightLow)
        XCTAssertEqual(sketch.focus, .overnightLow)
        XCTAssertEqual(sketch.dayOffset, 0)

        let draft = ForecastAnswers.draft(question: "whats the low tonight?", snapshot: snapshot)
        XCTAssertEqual(draft.spoken, "Tonight's low is around 43°F, bottoming out near 6 AM.")
        XCTAssertFalse(draft.spoken.localizedCaseInsensitiveContains("feels-like"))
        XCTAssertFalse(draft.spoken.contains("Under"))
        XCTAssertTrue(draft.canAnswer)

        var empty = fixture()
        empty.report.hourly = []
        let missing = ForecastAnswers.draft(question: "whats the low tonight?", snapshot: empty)
        XCTAssertEqual(missing.spoken, "I don't have tonight's low in this forecast.")
        XCTAssertFalse(missing.canAnswer)
    }

    func testPresetAnswersAreNaturalSentences() {
        let snapshot = fixture()
        let rain = ForecastAnswers.draft(question: AskSkylinePresets.questions[0], snapshot: snapshot)
        XCTAssertEqual(rain.spoken, "Yes. Rain is likely around 3 PM today (80%).")
        XCTAssertFalse(rain.spoken.contains("Rain:"))

        let jacket = ForecastAnswers.draft(question: AskSkylinePresets.questions[1], snapshot: snapshot)
        XCTAssertEqual(jacket.spoken, "Yes. It feels like 45°F tonight.")
        XCTAssertFalse(jacket.spoken.contains("Under"))
        XCTAssertFalse(jacket.spoken.contains(": yes"))

        let yard = ForecastAnswers.draft(question: AskSkylinePresets.questions[2], snapshot: snapshot)
        XCTAssertEqual(
            yard.spoken,
            "Tomorrow looks like the best day for yard work: dry, partly cloudy, a high of 72°F, light wind. Sunday and Monday would also work. Rain is likely around 3 PM today (80%)."
        )
        XCTAssertFalse(yard.spoken.contains("Best outdoor day:"))

        let saturday = ForecastAnswers.draft(question: AskSkylinePresets.questions[3], snapshot: fixture(accuracy: accuracy()))
        XCTAssertEqual(saturday.spoken, "Not very sure about Saturday. The models differ by about 11° on the high.")
        XCTAssertFalse(saturday.spoken.contains("Low confidence:"))
    }

    func testProviderSelectionAndAvailability() {
        XCTAssertTrue(ForecastAssistantGate.availability(.available).isAvailable)
        XCTAssertEqual(ForecastAssistantGate.availability(.modelNotReady).reason, .modelNotReady)
        XCTAssertEqual(ForecastAssistantGate.availability(.appleIntelligenceNotEnabled).reason, .appleIntelligenceNotEnabled)
        XCTAssertEqual(ForecastAssistantGate.presentation(.unavailable(.unsupportedOS)), .hidden)
        XCTAssertEqual(ForecastAssistantGate.presentation(.unavailable(.deviceNotEligible)), .hidden)
        let off = ForecastAssistantCopy.explanation(.appleIntelligenceNotEnabled)
        XCTAssertEqual(ForecastAssistantGate.presentation(.unavailable(.appleIntelligenceNotEnabled)), .explain(off))
        XCTAssertEqual(
            ForecastAssistantGate.presentation(.unavailable(.modelNotReady)),
            .explain(ForecastAssistantCopy.explanation(.modelNotReady))
        )
        XCTAssertEqual(ForecastAssistantGate.presentation(.provider(.onDevice)), .ready)
        XCTAssertEqual(ForecastAssistantRouter.select(preference: .automatic, candidates: []), .unavailable(.unsupportedOS))

        let on = ForecastAssistantCandidate(kind: .onDevice, availability: .available)
        let down = ForecastAssistantCandidate(kind: .onDevice, availability: .unavailable(.appleIntelligenceNotEnabled))
        let cloud = ForecastAssistantCandidate(kind: .cloud, availability: .available)
        let noKey = ForecastAssistantCandidate(kind: .cloud, availability: .unavailable(.notConfigured))

        XCTAssertEqual(ForecastAssistantRouter.select(preference: .automatic, candidates: [on]), .provider(.onDevice))
        XCTAssertEqual(ForecastAssistantRouter.select(preference: .automatic, candidates: [on, cloud]), .provider(.onDevice))
        XCTAssertEqual(ForecastAssistantRouter.select(preference: .automatic, candidates: [down, cloud]), .provider(.cloud))
        XCTAssertEqual(ForecastAssistantRouter.select(preference: .onDevice, candidates: [down, cloud]), .unavailable(.appleIntelligenceNotEnabled))
        XCTAssertEqual(ForecastAssistantRouter.select(preference: .cloud, candidates: [on, cloud]), .provider(.cloud))
        XCTAssertEqual(ForecastAssistantRouter.select(preference: .cloud, candidates: [on, noKey]), .provider(.onDevice))
        XCTAssertEqual(ForecastAssistantRouter.select(preference: .cloud, candidates: [noKey]), .unavailable(.notConfigured))
        XCTAssertEqual(ForecastAssistantRouter.select(preference: .onDevice, candidates: [cloud]), .unavailable(.unsupportedOS))
    }

    func testPreferenceKeyIsNewAndUnknownValuesFallBack() {
        XCTAssertEqual(ForecastAssistantPreferenceStore.defaultsKey, "askSkyline.provider.v1")
        XCTAssertNotEqual(ForecastAssistantPreferenceStore.defaultsKey, "savedLocations.v1")
        let suite = "ask-skyline-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ForecastAssistantPreferenceStore.read(defaults), .automatic)
        defaults.set("cloud", forKey: ForecastAssistantPreferenceStore.defaultsKey)
        XCTAssertEqual(ForecastAssistantPreferenceStore.read(defaults), .cloud)
        defaults.set("nope", forKey: ForecastAssistantPreferenceStore.defaultsKey)
        XCTAssertEqual(ForecastAssistantPreferenceStore.read(defaults), .automatic)
    }

    /// The question is one no rule knows, so the model has to say what weather it takes.
    private static let unusual = "Can the roofers work tomorrow?"

    private func spoken(_ outcome: ForecastAssistantOutcome) -> String? {
        guard case .answered(let turn, _) = outcome else { return nil }
        return turn.text
    }

    func testSessionUsesTheMockAndSkipsAnUnavailableProvider() async {
        let snapshot = fixture()
        let dead = ScriptedAssistant(state: .unavailable(.modelNotReady), reading: AskReading(subject: .plan, isOutdoors: true))
        let skipped = await ForecastAssistantSession.ask(
            question: Self.unusual, snapshot: snapshot, providers: [dead], preference: .automatic)
        XCTAssertEqual(skipped, .unavailable(.modelNotReady))
        XCTAssertEqual(dead.calls, 0)

        let live = ScriptedAssistant(reading: AskReading(subject: .plan, isOutdoors: true, needsCalm: true, light: .day))
        let cloud = ScriptedAssistant(kind: .cloud, reading: AskReading(subject: .other))
        let answered = await ForecastAssistantSession.ask(
            question: Self.unusual, snapshot: snapshot, providers: [live, cloud], preference: .automatic)
        guard case .answered(let turn, let provider) = answered else {
            return XCTFail("expected an answer, got \(answered)")
        }
        XCTAssertEqual(provider, .onDevice)
        XCTAssertEqual(live.calls, 1)
        XCTAssertEqual(cloud.calls, 0)
        XCTAssertTrue(turn.text.hasPrefix("Yes. Tomorrow looks good: dry"), turn.text)

        let clouded = await ForecastAssistantSession.ask(
            question: Self.unusual, snapshot: snapshot, providers: [live, cloud], preference: .cloud)
        guard case .answered(_, let chosen) = clouded else { return XCTFail("expected cloud") }
        XCTAssertEqual(chosen, .cloud)

        let blank = await ForecastAssistantSession.ask(
            question: "   ", snapshot: snapshot, providers: [live], preference: .automatic)
        XCTAssertEqual(blank, .empty)
    }

    func testAQuestionTheForecastSettlesNeverReachesTheModel() async {
        let snapshot = fixture()
        let model = ScriptedAssistant(reading: AskReading(subject: .other))
        for question in AskSkylinePresets.questions + ["What's the weather tomorrow?", "when is sunset?", "how windy is it?"] {
            let outcome = await ForecastAssistantSession.ask(
                question: question, snapshot: snapshot, providers: [model], preference: .automatic)
            XCTAssertEqual(spoken(outcome), ForecastAnswers.draft(question: question, snapshot: snapshot).spoken, question)
        }
        XCTAssertEqual(model.calls, 0)
    }

    func testAStuckModelIsLeftBehind() async {
        let snapshot = fixture(), start = ContinuousClock.now
        let outcome = await ForecastAssistantSession.ask(
            question: Self.unusual, snapshot: snapshot, providers: [StuckAssistant()], preference: .automatic, patience: .milliseconds(100))
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        XCTAssertEqual(spoken(outcome), ForecastAnswers.draft(question: Self.unusual, snapshot: snapshot).spoken)
    }

    /// The model can refuse, time out, or be busy. The person still gets that day's forecast.
    func testAModelThatFailsLeavesTheForecastForThatDay() async {
        let broken = ScriptedAssistant(reading: nil)
        let outcome = await ForecastAssistantSession.ask(
            question: Self.unusual, snapshot: fixture(), providers: [broken], preference: .automatic)
        XCTAssertEqual(broken.calls, 1)
        let text = spoken(outcome) ?? ""
        XCTAssertTrue(text.contains("72°F"), text)
        XCTAssertFalse(text.hasPrefix("Yes"), text)
        XCTAssertFalse(text.hasPrefix("No"), text)
    }

    func testAFollowUpKeepsTheTopicOrTheDay() async {
        let snapshot = fixture()
        let model = ScriptedAssistant(reading: AskReading(subject: .other))
        func ask(_ question: String, after earlier: [String]) async -> String {
            spoken(await ForecastAssistantSession.ask(
                question: question, earlier: earlier, snapshot: snapshot, providers: [model], preference: .automatic)) ?? ""
        }
        let rain = await ask("What about tomorrow?", after: ["Will it rain today?"])
        XCTAssertEqual(rain, ForecastAnswers.draft(question: "Will it rain tomorrow?", snapshot: snapshot).spoken)
        let wind = await ask("And the wind?", after: ["What's the weather tomorrow?"])
        XCTAssertEqual(wind, ForecastAnswers.draft(question: "And the wind tomorrow?", snapshot: snapshot).spoken)
        let fresh = await ask("Will it rain today?", after: ["How windy is it tomorrow?"])
        XCTAssertEqual(fresh, ForecastAnswers.draft(question: "Will it rain today?", snapshot: snapshot).spoken)
        XCTAssertEqual(model.calls, 0)
    }

    func testSunnyAgainAnswersFromTheSkyNotTheTemperature() {
        let question = "when will it be sunny again?"
        let sketch = QuestionSketchParser.sketch(question, now: now, timeZone: tz)
        XCTAssertEqual(sketch.tool, .sky)
        XCTAssertEqual(sketch.focus, .sky)
        XCTAssertEqual(sketch.detail, "sunny")
        XCTAssertEqual(sketch.dayCount, 7)
        XCTAssertEqual(sketch.dayOffset, 0)

        let snapshot = fairfieldSky()
        let result = ForecastGrounding.call(tool: sketch.tool, arguments: sketch.arguments, snapshot: snapshot)
        XCTAssertTrue(result.canAnswer)
        XCTAssertEqual(result.text, "Mostly cloudy through Wednesday night; clear Thursday morning.")
        XCTAssertFalse(result.text.contains("°"))
        XCTAssertFalse(result.text.localizedCaseInsensitiveContains("temperature"))
        XCTAssertFalse(result.text.contains("58"))
        XCTAssertFalse(result.text.contains("61"))

        let spoken = ForecastAnswers.draft(question: question, snapshot: snapshot).spoken
        XCTAssertTrue(spoken.contains("Thursday"), spoken)
        XCTAssertFalse(spoken.contains("°"), spoken)
    }

    func testSkyQuestionsDoNotFallBackToAnUnrelatedFact() {
        let cloudy = fairfieldSky()
        let tomorrow = QuestionSketchParser.sketch("will it be cloudy tomorrow?", now: now, timeZone: tz)
        XCTAssertEqual(tomorrow.tool, .sky)
        XCTAssertEqual(tomorrow.focus, .sky)
        XCTAssertEqual(tomorrow.detail, "cloudy")
        XCTAssertEqual(tomorrow.dayOffset, 1)
        XCTAssertEqual(tomorrow.dayCount, 1)
        XCTAssertEqual(ForecastGrounding.sky(tomorrow.arguments, cloudy).text, "Tomorrow looks cloudy.")

        let clears = QuestionSketchParser.sketch("when does it clear up?", now: now, timeZone: tz)
        XCTAssertEqual(clears.tool, .sky)
        XCTAssertEqual(clears.focus, .sky)
        XCTAssertEqual(clears.detail, "clear")
        var breaking = cloudy
        breaking.report.hourly = breaking.report.hourly.map { hour in
            var copy = hour
            if calendar.isDate(hour.time, inSameDayAs: at(2, 8)), calendar.component(.hour, from: hour.time) >= 8 {
                copy.weatherCode = 2
            }
            return copy
        }
        XCTAssertEqual(
            ForecastGrounding.sky(clears.arguments, breaking).text,
            "Mostly cloudy through Wednesday night; partly cloudy Thursday morning."
        )

        var overcast = cloudy
        overcast.report.hourly = overcast.report.hourly.map { hour in
            var copy = hour
            copy.weatherCode = 3
            copy.isDay = calendar.component(.hour, from: hour.time) >= 6 && calendar.component(.hour, from: hour.time) < 20
            return copy
        }
        overcast.report.daily = overcast.report.daily.map { day in
            var copy = day
            copy.weatherCode = 3
            return copy
        }
        let none = QuestionSketchParser.sketch("when will it be sunny again?", now: now, timeZone: tz)
        XCTAssertEqual(ForecastGrounding.sky(none.arguments, overcast).text, "No sunny period shows up in this forecast.")

        let afternoon = QuestionSketchParser.sketch("will it be cloudy this afternoon?", now: now, timeZone: tz)
        XCTAssertEqual(afternoon.tool, .sky)
        XCTAssertEqual(ForecastGrounding.sky(afternoon.arguments, overcast).text, "This afternoon looks cloudy.")
    }

    func testOtherTopicsAnswerFromTheirOwnFacts() {
        let wind = QuestionSketchParser.sketch("how windy is it?", now: now, timeZone: tz)
        XCTAssertEqual(wind.tool, .wind)
        var breezy = fixture()
        for index in breezy.report.hourly.indices {
            let hour = calendar.component(.hour, from: breezy.report.hourly[index].time)
            if (14..<20).contains(hour) {
                breezy.report.hourly[index].windSpeed = hour == 14 ? 16.09344 : 32.18688
                breezy.report.hourly[index].windGust = 48.28032
            }
        }
        let windText = ForecastGrounding.wind(wind.arguments, breezy).text
        XCTAssertEqual(windText, "Wind Tuesday 2 PM–7 PM is 10 to 20 mph. Gusts 30 mph.")
        XCTAssertFalse(windText.contains("°"))

        let calm = QuestionSketchParser.sketch("when will the wind die down?", now: now, timeZone: tz)
        XCTAssertEqual(calm.tool, .wind)
        XCTAssertEqual(calm.focus, .wind)
        XCTAssertEqual(calm.detail, "when")
        XCTAssertEqual(
            ForecastGrounding.wind(calm.arguments, fixture()).text,
            "No wind at or above 20 mph shows up in this forecast."
        )

        let snow = QuestionSketchParser.sketch("will it snow?", now: now, timeZone: tz)
        XCTAssertEqual(snow.tool, .snowIce)
        XCTAssertEqual(snow.focus, .snowIce)
        XCTAssertEqual(snow.detail, "snow")
        XCTAssertNotEqual(snow.tool, .rainTiming)
        var snowy = extendedHours(code: 3)
        for index in snowy.report.hourly.indices {
            let day = calendar.dateComponents([.day], from: at(0, 0), to: snowy.report.hourly[index].time).day ?? 0
            let hour = calendar.component(.hour, from: snowy.report.hourly[index].time)
            let falling = (day == 1 && hour >= 20) || (day == 2 && hour <= 6)
            if falling {
                snowy.report.hourly[index].weatherCode = 73
                snowy.report.hourly[index].snowfall = (day == 1 && hour == 20) ? 2.54 : 0
            }
        }
        XCTAssertEqual(
            ForecastGrounding.snowIce(snow.arguments, snowy).text,
            "Snow from Wednesday 8 PM to Thursday 6 AM, about 1 in."
        )
        XCTAssertEqual(ForecastGrounding.snowIce(snow.arguments, fixture()).text, "No snow shows up in this forecast.")

        let ice = QuestionSketchParser.sketch("will there be freezing rain?", now: now, timeZone: tz)
        XCTAssertEqual(ice.tool, .snowIce)
        XCTAssertEqual(ice.focus, .snowIce)
        XCTAssertEqual(ice.detail, "ice")
        var icy = extendedHours(code: 3)
        for index in icy.report.hourly.indices {
            let day = calendar.dateComponents([.day], from: at(0, 0), to: icy.report.hourly[index].time).day ?? 0
            let hour = calendar.component(.hour, from: icy.report.hourly[index].time)
            if day == 2 && (5...8).contains(hour) { icy.report.hourly[index].weatherCode = 66 }
        }
        XCTAssertEqual(
            ForecastGrounding.snowIce(ice.arguments, icy).text,
            "Freezing Rain from Thursday 5 AM to Thursday 8 AM."
        )

        let muggy = QuestionSketchParser.sketch("what's the dew point?", now: now, timeZone: tz)
        XCTAssertEqual(muggy.tool, .humidity)
        var damp = fixture()
        for index in damp.report.hourly.indices {
            let hour = calendar.component(.hour, from: damp.report.hourly[index].time)
            if (14..<20).contains(hour) {
                damp.report.hourly[index].dewPoint = 20
                damp.report.hourly[index].humidity = hour < 17 ? 70 : 80
            }
        }
        XCTAssertEqual(
            ForecastGrounding.humidity(muggy.arguments, damp).text,
            "Dew point Tuesday 2 PM–7 PM is 68°F (Muggy). Humidity 70 to 80%."
        )

        let sunrise = QuestionSketchParser.sketch("when is sunrise?", now: now, timeZone: tz)
        XCTAssertEqual(sunrise.tool, .daylight)
        XCTAssertEqual(sunrise.focus, .daylight)
        XCTAssertEqual(sunrise.detail, "sunrise")
        var sun = fixture()
        sun.report.daily[0].sunset = at(0, 20).addingTimeInterval(30 * 60)
        sun.report.daily[1].sunrise = at(1, 5).addingTimeInterval(30 * 60)
        XCTAssertEqual(ForecastGrounding.daylight(sunrise.arguments, sun).text, "Sunrise is 5:30 AM Wednesday.")
        let sunset = QuestionSketchParser.sketch("when is sunset?", now: now, timeZone: tz)
        XCTAssertEqual(ForecastGrounding.daylight(sunset.arguments, sun).text, "Sunset is 8:30 PM Tuesday.")
        XCTAssertEqual(
            ForecastGrounding.daylight(ForecastToolArguments(focus: "both"), sun).text,
            "Sunset is 8:30 PM Tuesday. Sunrise is 5:30 AM Wednesday."
        )
        XCTAssertEqual(ForecastGrounding.daylight(sunrise.arguments, fixture()).text, "Sunrise isn't in this forecast.")

        let uv = QuestionSketchParser.sketch("what's the UV?", now: now, timeZone: tz)
        XCTAssertEqual(uv.tool, .uv)
        var bright = fixture()
        bright.report.current.uvIndex = nil
        bright.report.daily[0].uvIndexMax = 7
        XCTAssertEqual(ForecastGrounding.uv(uv.arguments, bright).text, "UV Tuesday peaks at 7 (high).")
        bright.report.daily[0].uvIndexMax = nil
        XCTAssertEqual(ForecastGrounding.uv(uv.arguments, bright).text, "UV isn't in this forecast.")

        let nicest = QuestionSketchParser.sketch("what's the nicest day?", now: now, timeZone: tz)
        XCTAssertEqual(nicest.tool, .dailySummary)
        XCTAssertEqual(nicest.focus, .outdoor)
        XCTAssertEqual(nicest.detail, "nicest")
        XCTAssertEqual(nicest.dayCount, 7)
        XCTAssertEqual(
            ForecastGrounding.dailySummary(nicest.arguments, fixture()).text,
            "Best outdoor day: Wed (rain 5%, high 72°F, wind 6 mph)."
        )

        let weekend = QuestionSketchParser.sketch("what's the weekend look like?", now: now, timeZone: tz)
        XCTAssertEqual(weekend.tool, .dailySummary)
        XCTAssertEqual(weekend.focus, .outdoor)
        XCTAssertEqual(weekend.detail, "weekend")
        XCTAssertEqual(weekend.dayOffset, 4)
        XCTAssertEqual(weekend.dayCount, 2)
        let weekendText = ForecastGrounding.dailySummary(weekend.arguments, fixture()).text
        XCTAssertTrue(weekendText.contains("Sat through Sun"), weekendText)
        XCTAssertTrue(weekendText.contains("Sat high"), weekendText)
        XCTAssertFalse(weekendText.contains("106"))
        let beyond = ForecastGrounding.dailySummary(
            ForecastToolArguments(dayOffset: 7, dayCount: 2, focus: "weekend"), fixture())
        XCTAssertEqual(beyond.text, "This forecast doesn't reach the weekend.")
    }

    func testUncoveredQuestionsDoNotQuoteAnotherFact() async {
        let question = "will my flight be on time?"
        let sketch = QuestionSketchParser.sketch(question, now: now, timeZone: tz)
        XCTAssertEqual(sketch.tool, .unsupported)
        let direct = ForecastGrounding.call(tool: .unsupported, arguments: sketch.arguments, snapshot: fixture())
        XCTAssertEqual(direct.text, ForecastAssistantCopy.uncovered())
        XCTAssertFalse(direct.text.contains("°"))
        XCTAssertTrue(direct.text.contains("sun and clouds"))
        XCTAssertTrue(direct.text.contains("weekend"))

        let trap = ScriptedAssistant(reading: AskReading(subject: .weather))
        let outcome = await ForecastAssistantSession.ask(
            question: question, snapshot: fixture(), providers: [trap], preference: .automatic)
        guard case .answered(let turn, _) = outcome else { return XCTFail("expected a decline, got \(outcome)") }
        XCTAssertEqual(trap.calls, 0)
        XCTAssertEqual(turn.text, ForecastAssistantCopy.uncovered())
        XCTAssertFalse(turn.text.contains("58"))
    }

    func testCommonQuestionsRouteToTheFactThatAnswersThem() {
        let routes: [(String, ForecastToolName)] = [
            ("when will it be sunny again?", .sky),
            ("will it be cloudy tomorrow?", .sky),
            ("when does it clear up?", .sky),
            ("how windy is it?", .wind),
            ("will it snow?", .snowIce),
            ("will there be ice?", .snowIce),
            ("what's the humidity?", .humidity),
            ("what's the dew point?", .humidity),
            ("when is sunrise?", .daylight),
            ("when is sunset?", .daylight),
            ("what's the UV?", .uv),
            ("what's the nicest day?", .dailySummary),
            ("what's the weekend look like?", .dailySummary),
            ("Will it rain during my walk at 3?", .rainTiming),
            ("Do I need a jacket tonight?", .hourlyWindow),
            ("Best day for yard work this week?", .dailySummary),
            ("How sure are you about Saturday?", .confidence),
            ("what's the temperature?", .hourlyWindow),
            ("what's the weather tomorrow?", .dailySummary),
            ("will my flight be on time?", .unsupported),
            ("Should I water the plants?", .dailySummary)
        ]
        for (question, tool) in routes {
            XCTAssertEqual(QuestionSketchParser.sketch(question, now: now, timeZone: tz).tool, tool, question)
        }
        let watering = ForecastAnswers.draft(question: "Should I water the plants?", snapshot: fixture())
        XCTAssertTrue(watering.spoken.hasPrefix("No"), watering.spoken)
        XCTAssertTrue(watering.spoken.contains("0.20"), watering.spoken)
        XCTAssertTrue(watering.spoken.contains("80"), watering.spoken)
        let wedding = ForecastAnswers.draft(question: "what should I wear to the wedding?", snapshot: fixture())
        XCTAssertTrue(wedding.spoken.lowercased().contains("coat"), wedding.spoken)
        XCTAssertTrue(wedding.spoken.contains("45"), wedding.spoken)
        XCTAssertFalse(wedding.spoken.contains("can't answer"), wedding.spoken)

        let tomorrow = QuestionSketchParser.sketch("what's the weather tomorrow?", now: now, timeZone: tz)
        XCTAssertEqual(tomorrow.dayOffset, 1)
        XCTAssertEqual(tomorrow.tool, .dailySummary)
    }

    func testTodayActivitiesNameTheDryWindow() {
        let snapshot = fixture()
        let dog = ForecastAnswers.draft(question: "should I walk the dog?", snapshot: snapshot).spoken
        XCTAssertTrue(dog.hasPrefix("Yes"), dog)
        XCTAssertTrue(dog.lowercased().contains("dog"), dog)
        XCTAssertTrue(dog.lowercased().contains("now"), dog)
        XCTAssertTrue(dog.contains("3 PM"), dog)
        XCTAssertTrue(dog.contains("4 PM"), dog)
        XCTAssertTrue(ForecastAnswerForms.reasonSupportsVerdict(question: "should I walk the dog?", spoken: dog), dog)

        let run = ForecastAnswers.draft(question: "should I go for a run this afternoon", snapshot: snapshot).spoken
        XCTAssertTrue(run.hasPrefix("Yes"), run)
        XCTAssertTrue(run.lowercased().contains("now"), run)
        XCTAssertTrue(run.contains("3 PM"), run)
        XCTAssertTrue(run.contains("4 PM"), run)

        let swim = ForecastAnswers.draft(question: "can I swim tomorrow?", snapshot: snapshot).spoken
        XCTAssertTrue(swim.hasPrefix("No"), swim)
        XCTAssertTrue(swim.lowercased().contains("cool"), swim)
        XCTAssertFalse(swim.contains("5%"), swim)
        XCTAssertTrue(ForecastAnswerForms.reasonSupportsVerdict(question: "can I swim tomorrow?", spoken: swim), swim)

        let inside = ForecastAnswers.draft(question: "should I bring the plants inside?", snapshot: snapshot).spoken
        XCTAssertFalse(inside.lowercased().contains("cover"), inside)
        XCTAssertTrue(inside.lowercased().contains("outside") || inside.lowercased().contains("inside"), inside)

        let cover = ForecastAnswers.draft(question: "should I cover the plants for frost?", snapshot: snapshot).spoken
        XCTAssertTrue(cover.lowercased().contains("cover"), cover)

        let blower = ForecastAnswers.draft(question: "should I buy a snowblower?", snapshot: snapshot).spoken
        XCTAssertTrue(blower.hasPrefix("No"), blower)
        XCTAssertTrue(blower.lowercased().contains("week"), blower)
        XCTAssertTrue(blower.lowercased().contains("winter"), blower)
    }

    // MARK: Fixture

    /// Tuesday 2 PM, cloudy until Thursday morning, the shape of the Fairfield screenshot.
    private func fairfieldSky() -> ForecastGroundingSnapshot {
        var snapshot = extendedHours(code: 3)
        snapshot.report.location.name = "Fairfield"
        snapshot.report.current.cloudCover = 80
        snapshot.report.hourly = snapshot.report.hourly.map { hour in
            var copy = hour
            let day = calendar.dateComponents([.day], from: at(0, 0), to: hour.time).day ?? 0
            let clock = calendar.component(.hour, from: hour.time)
            if day == 1 && clock == 2 {
                copy.weatherCode = 0
                copy.isDay = false
            }
            if day == 2 && clock >= 8 {
                copy.weatherCode = 0
                copy.isDay = clock < 20
            }
            return copy
        }
        return snapshot
    }

    private func extendedHours(code: Int) -> ForecastGroundingSnapshot {
        var snapshot = fixture()
        var hours: [HourlyForecast] = []
        for day in 0..<4 {
            for hour in 0..<24 {
                hours.append(HourlyForecast(
                    time: at(day, hour), temperature: 15, apparentTemperature: 14,
                    precipitationProbability: 10, precipitation: 0, weatherCode: code,
                    isDay: hour >= 6 && hour < 20, windSpeed: 10
                ))
            }
        }
        snapshot.report.hourly = hours
        return snapshot
    }


    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
    }

    private func at(_ offset: Int, _ hour: Int) -> Date {
        calendar.date(byAdding: .hour, value: hour, to: day(offset))!
    }

    private func accuracy(demo: Bool = false) -> AccuracyReport {
        var score = SourceScore(source: .blend)
        score.tempN = 40
        score.tempAbs = 60
        score.hits = 15
        score.misses = 5
        score.wetHours = 20
        score.wetHoursCaught = 15
        return AccuracyReport(
            status: .ready, daysCollected: 30, verifiedPairs: 40, pendingForecasts: 0,
            stationID: "KJFK", stationName: "JFK", overall: [.blend: score], byBucket: [:],
            recentWinner: nil, recentWinnerMAE: nil, weights: .neutral, minDays: 14, isDemo: demo
        )
    }

    private func fixture(accuracy: AccuracyReport? = nil, offline: Bool = false) -> ForecastGroundingSnapshot {
        var hours: [HourlyForecast] = (0..<24).map { hour in
            var item = HourlyForecast(
                time: at(0, hour), temperature: 15, apparentTemperature: 14,
                precipitationProbability: 0, precipitation: 0, weatherCode: 3,
                isDay: hour >= 6 && hour < 20, windSpeed: 10
            )
            item.precipitationProbabilitySpread = 10
            return item
        }
        hours[8].temperature = 41.3
        hours[14].temperature = 20
        hours[14].apparentTemperature = 19
        hours[14].precipitationProbability = 10
        hours[14].windSpeed = 16
        hours[14].weatherCode = 2
        hours[15].temperature = 18
        hours[15].apparentTemperature = 16
        hours[15].precipitationProbability = 80
        hours[15].precipitation = 2
        hours[15].windSpeed = 16
        hours[15].weatherCode = 61
        hours[15].precipitationProbabilitySpread = 65
        hours[16].temperature = 17
        hours[16].apparentTemperature = 16
        hours[16].precipitationProbability = 10
        hours[16].windSpeed = 16
        hours[16].weatherCode = 3
        for hour in 18..<24 {
            hours[hour].temperature = 9
            hours[hour].apparentTemperature = 7
            hours[hour].windSpeed = 10
            hours[hour].weatherCode = 2
            hours[hour].precipitationProbability = 0
        }
        let saturdaySources = [
            SourceReading(name: "NWS", high: 20, low: 10, weight: 2.5),
            SourceReading(name: "HRRR", high: 26, low: 11, weight: 3),
            SourceReading(name: "ECMWF", high: 20, low: 10, weight: 1.5)
        ]
        let days = [
            makeDay(0, high: 30, low: 20, pop: 80, sum: 5, wind: 10, code: 61),
            makeDay(1, high: 22, low: 12, pop: 5, sum: 0, wind: 10, code: 2),
            makeDay(2, high: 35, low: 22, pop: 5, sum: 0, wind: 10, code: 0),
            makeDay(3, high: 21, low: 12, pop: 10, sum: 0, wind: 50, code: 2),
            makeDay(4, high: 23, low: 12, pop: 20, sum: 0, wind: 12, code: 3, sources: saturdaySources, spread: 6),
            makeDay(5, high: 22, low: 12, pop: 10, sum: 0, wind: 8, code: 2),
            makeDay(6, high: 22, low: 12, pop: nil, sum: nil, wind: 5, code: 2)
        ]
        let location = WeatherLocation(
            name: "Quartz", region: "NY", country: "United States",
            coordinate: Coordinate(latitude: 40.7, longitude: -74.0),
            timeZoneIdentifier: tz.identifier, countryCode: "US"
        )
        let current = CurrentConditions(
            time: now, temperature: 20, apparentTemperature: 19, humidity: 50, dewPoint: 10,
            weatherCode: 2, isDay: true, precipitation: 0, cloudCover: 20, pressure: 1015,
            windSpeed: 10, windDirection: 180, windGust: 15, visibility: 16000, uvIndex: 4
        )
        var report = WeatherReport(
            location: location, fetchedAt: now, timeZoneIdentifier: tz.identifier,
            current: current, hourly: hours, daily: days,
            minutely: [MinutelyPrecipitation(time: at(0, 15).addingTimeInterval(15 * 60), precipitation: 0.4)],
            isOfflineFallback: offline
        )
        let sat15 = at(4, 15)
        let sat16 = at(4, 16)
        report.modelSeries = [
            ModelSeries(name: "HRRR", times: [sat15, sat16], temperatures: [20, 20]),
            ModelSeries(name: "GFS", times: [sat15, sat16], temperatures: [25, 25]),
            ModelSeries(name: "Skyline blend", isBlend: true, times: [sat15], temperatures: [99])
        ]
        return ForecastGroundingSnapshot(report: report, units: .imperial, now: now, accuracy: accuracy)
    }

    private func makeDay(_ offset: Int, high: Double, low: Double, pop: Double?, sum: Double?,
                         wind: Double?, code: Int, sources: [SourceReading] = [], spread: Double? = nil) -> DailyForecast {
        var day = DailyForecast(
            date: self.day(offset), weatherCode: code, high: high, low: low,
            precipitationProbability: pop, precipitationSum: sum, windSpeedMax: wind, highSpread: spread
        )
        day.sources = sources
        return day
    }
}

/// A model that never answers, and doesn't stop when it's told to.
private struct StuckAssistant: ForecastAssistantProvider {
    let kind = ForecastAssistantKind.onDevice
    func availability() -> ForecastAssistantAvailability { .available }
    func read(_ question: String) async throws -> AskReading {
        await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
        return AskReading(subject: .other)
    }
}

/// Stands in for the on-device model: it reads every question the same way, or fails when `reading` is nil.
private final class ScriptedAssistant: ForecastAssistantProvider, @unchecked Sendable {
    struct Busy: Error {}

    let kind: ForecastAssistantKind
    let state: ForecastAssistantAvailability
    let reading: AskReading?
    private let lock = NSLock()
    private var _calls = 0
    private var _prompt = ""

    var calls: Int { lock.withLock { _calls } }
    var prompt: String { lock.withLock { _prompt } }

    init(kind: ForecastAssistantKind = .onDevice, state: ForecastAssistantAvailability = .available, reading: AskReading?) {
        self.kind = kind
        self.state = state
        self.reading = reading
    }

    func availability() -> ForecastAssistantAvailability { state }

    func read(_ question: String) async throws -> AskReading {
        lock.withLock { _calls += 1; _prompt = question }
        guard let reading else { throw Busy() }
        return reading
    }
}

private extension AskReading {
    /// Every way the model can fill in the form.
    static var all: [AskReading] {
        var out: [AskReading] = []
        for subject in Subject.allCases {
            for warmth in Warmth.allCases {
                for light in Light.allCases {
                    for bits in 0..<8 {
                        out.append(AskReading(subject: subject, isOutdoors: bits & 1 > 0, needsCalm: bits & 2 > 0,
                                              needsClearSky: bits & 4 > 0, warmth: warmth, light: light))
                    }
                }
            }
        }
        return out
    }
}
