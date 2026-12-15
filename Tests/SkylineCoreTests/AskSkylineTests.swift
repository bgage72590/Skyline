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
        XCTAssertEqual(rain, QuestionSketch(tool: .rainTiming, dayOffset: 0, startHour: 15, hours: 2, dayCount: 1, focus: .rain))
        let jacket = QuestionSketchParser.sketch(AskSkylinePresets.questions[1], now: now, timeZone: tz)
        XCTAssertEqual(jacket, QuestionSketch(tool: .hourlyWindow, dayOffset: 0, startHour: 18, hours: 6, dayCount: 1, focus: .jacket))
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
        XCTAssertEqual(week.tool, .dailySummary)
        XCTAssertEqual(week.dayCount, 7)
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

    func testContextCarriesNoForecastNumbers() {
        let snapshot = fixture()
        let context = ForecastContextBuilder.make(question: AskSkylinePresets.questions[0], snapshot: snapshot)
        XCTAssertTrue(context.prompt.contains("Call rainTiming with dayOffset 0, startHour 15, hours 2."))
        XCTAssertTrue(context.prompt.contains("Question: Will it rain during my walk at 3?"))
        XCTAssertTrue(context.prompt.contains("Place: Quartz"))
        XCTAssertTrue(context.instructions.contains("INSUFFICIENT"))
        XCTAssertFalse(context.prompt.contains("106"))
        XCTAssertFalse(context.prompt.contains("41.3"))
        XCTAssertFalse(context.instructions.contains("106"))
        XCTAssertFalse(context.instructions.contains("80%"))
        XCTAssertLessThanOrEqual(context.characterCount, ForecastToolCatalog.preambleCharacterBudget)
        for tool in ForecastToolName.allCases {
            XCTAssertLessThan(ForecastToolCatalog.description(for: tool).count, 140)
        }

        let huge = String(repeating: "a", count: 300) + "ZZZZUNIQUE"
        let clipped = ForecastContextBuilder.make(question: huge, snapshot: snapshot)
        XCTAssertFalse(clipped.prompt.contains("ZZZZUNIQUE"))
        XCTAssertLessThanOrEqual(clipped.characterCount, ForecastToolCatalog.preambleCharacterBudget)

        var alerted = snapshot.report
        alerted.alerts = [WeatherAlert(
            id: "a", event: "Tornado Warning", headline: "UNIQUEHEADLINE", severity: .extreme,
            urgency: nil, areaDescription: nil, description: "UNIQUEALERTNUM99", instruction: nil,
            effective: now, expires: now.addingTimeInterval(3600), ends: nil, senderName: nil
        )]
        let withAlert = ForecastContextBuilder.make(
            question: "Hello",
            snapshot: ForecastGroundingSnapshot(report: alerted, units: snapshot.units, now: now)
        )
        XCTAssertTrue(withAlert.prompt.contains("Tornado Warning"))
        XCTAssertFalse(withAlert.prompt.contains("UNIQUEALERTNUM99"))
        XCTAssertFalse(withAlert.prompt.contains("UNIQUEHEADLINE"))
    }

    func testAnswerGuardRejectsNumbersTheToolDidNotState() {
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "Rain is 80% at 3 PM.", toolText: "rain 80% at 3 PM"))
        XCTAssertFalse(ForecastAnswerGuard.measuresAreInToolText(answer: "Rain is 80% at 4 PM.", toolText: "rain 80% at 3 PM"))
        XCTAssertFalse(ForecastAnswerGuard.measuresAreInToolText(answer: "Rain is 8%.", toolText: "rain 80%"))
        XCTAssertFalse(ForecastAnswerGuard.measuresAreInToolText(answer: "It is 99°F.", toolText: "64°F"))
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "It is 64°F.", toolText: "64°F"))
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "Bring a jacket.", toolText: "anything"))
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "Wind 10 mph.", toolText: "wind 10 mph"))
        XCTAssertFalse(ForecastAnswerGuard.measuresAreInToolText(answer: "Wind 40 mph.", toolText: "wind 10 mph"))
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "About 0.08\" of rain.", toolText: "0.08\""))
        XCTAssertFalse(ForecastAnswerGuard.measuresAreInToolText(answer: "About 1.00\" of rain.", toolText: "0.08\""))
        // Formatting and rounding must not throw away a sentence that restates the tool's number.
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "It's 55°F tonight.", toolText: "55°F"))
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "It's 55.0°F tonight.", toolText: "55°F"))
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "It's 55 degrees.", toolText: "55°F"))
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "It's 55°F tonight.", toolText: "55.4°F"))
        XCTAssertFalse(ForecastAnswerGuard.measuresAreInToolText(answer: "It's 56°F tonight.", toolText: "55.4°F"))
        XCTAssertTrue(ForecastAnswerGuard.measuresAreInToolText(answer: "About 0.1\" of rain.", toolText: "0.08\""))
        XCTAssertFalse(ForecastAnswerGuard.measuresAreInToolText(answer: "About 0\" of rain.", toolText: "0.08\""))
        XCTAssertFalse(ForecastAnswerGuard.measuresAreInToolText(answer: "It is 12 degrees.", toolText: "55°F"))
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

        let echoed = "Coolest feels-like 55°F at 10 PM. Under 60°: yes. Max wind 8 mph. At or above 20 mph: no."
        let replaced = ForecastAnswerComposer.resolve(modelText: echoed, draft: draft)
        XCTAssertEqual(replaced.text, draft.spoken)

        let phrased = "The low tonight is around 43°F and bottoms out near 6 AM."
        let kept = ForecastAnswerComposer.resolve(modelText: phrased, draft: draft)
        XCTAssertEqual(kept.text, phrased)
        XCTAssertTrue(kept.grounded)

        let invented = "Tonight's low is around 12°F, bottoming out near 6 AM."
        let dropped = ForecastAnswerComposer.resolve(modelText: invented, draft: draft)
        XCTAssertEqual(dropped.text, draft.spoken)
        XCTAssertEqual(ForecastAnswerComposer.resolve(modelText: "  ", draft: draft).text, draft.spoken)

        var empty = fixture()
        empty.report.hourly = []
        let missing = ForecastAnswers.draft(question: "whats the low tonight?", snapshot: empty)
        XCTAssertEqual(missing.spoken, "I don't have tonight's low in this forecast.")
        XCTAssertFalse(missing.canAnswer)
        XCTAssertEqual(ForecastAnswerComposer.resolve(modelText: "It will drop to 10°F.", draft: missing).text, missing.spoken)

        let context = ForecastContextBuilder.make(question: "whats the low tonight?", snapshot: snapshot)
        XCTAssertTrue(context.prompt.contains("Call overnightLow with dayOffset 0."))
        XCTAssertFalse(context.prompt.contains("43"))
        XCTAssertFalse(context.instructions.contains("Quote them"))
    }

    func testPresetFallbacksAreNaturalSentences() {
        let snapshot = fixture()
        let rain = ForecastAnswers.draft(question: AskSkylinePresets.questions[0], snapshot: snapshot)
        XCTAssertEqual(rain.spoken, "Yes. Rain is likely near 3 PM, with about an 80% chance.")
        XCTAssertFalse(rain.spoken.contains("Rain:"))

        let jacket = ForecastAnswers.draft(question: AskSkylinePresets.questions[1], snapshot: snapshot)
        XCTAssertEqual(jacket.spoken, "Yes. It feels like about 45°F at its coolest near 6 PM, with wind around 6 mph.")
        XCTAssertFalse(jacket.spoken.contains("Under"))
        XCTAssertFalse(jacket.spoken.contains(": yes"))
        let checklist = "Coolest feels-like 45°F at 6 PM. Under 60°: yes. Max wind 6 mph. At or above 20 mph: no."
        XCTAssertEqual(ForecastAnswerComposer.resolve(modelText: checklist, draft: jacket).text, jacket.spoken)
        let jacketPhrase = "Yes. A jacket is a good idea, since it feels like about 45°F near 6 PM."
        XCTAssertEqual(ForecastAnswerComposer.resolve(modelText: jacketPhrase, draft: jacket).text, jacketPhrase)

        let yard = ForecastAnswers.draft(question: AskSkylinePresets.questions[2], snapshot: snapshot)
        XCTAssertEqual(
            yard.spoken,
            "Wednesday looks like the best day for yard work, with a high around 72°F, wind near 6 mph, and about a 5% chance of rain."
        )
        XCTAssertFalse(yard.spoken.contains("Best outdoor day:"))

        let saturday = ForecastAnswers.draft(question: AskSkylinePresets.questions[3], snapshot: fixture(accuracy: accuracy()))
        XCTAssertEqual(saturday.spoken, "Not very sure about Saturday. The models differ by about 11° on the high.")
        XCTAssertFalse(saturday.spoken.contains("Low confidence:"))
        let quoted = "Low confidence: models differ by 11° on the high."
        XCTAssertEqual(ForecastAnswerComposer.resolve(modelText: quoted, draft: saturday).text, saturday.spoken)
        let surePhrase = "I'm not very sure about Saturday, because the models differ by about 11° on the high."
        XCTAssertEqual(ForecastAnswerComposer.resolve(modelText: surePhrase, draft: saturday).text, surePhrase)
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

    func testSessionUsesTheMockAndSkipsAnUnavailableProvider() async {
        let snapshot = fixture()
        let dead = ScriptedAssistant(kind: .onDevice, state: .unavailable(.modelNotReady), reply: "should not run")
        let skipped = await ForecastAssistantSession.ask(
            question: "Will it rain during my walk at 3?", snapshot: snapshot,
            providers: [dead], preference: .automatic)
        XCTAssertEqual(skipped, .unavailable(.modelNotReady))
        XCTAssertEqual(dead.calls, 0)

        let live = ScriptedAssistant(kind: .onDevice, state: .available, reply: "No rain at 3 PM.")
        let cloud = ScriptedAssistant(kind: .cloud, state: .available, reply: "from the cloud")
        let answered = await ForecastAssistantSession.ask(
            question: "Will it rain during my walk at 3?", snapshot: snapshot,
            providers: [live, cloud], preference: .automatic)
        guard case .answered(let turn, let provider) = answered else {
            return XCTFail("expected an answer, got \(answered)")
        }
        XCTAssertEqual(provider, .onDevice)
        XCTAssertEqual(turn.text, "No rain at 3 PM.")
        XCTAssertEqual(turn.snapshots, ["No rain at 3 PM."])
        XCTAssertEqual(live.calls, 1)
        XCTAssertEqual(cloud.calls, 0)
        XCTAssertTrue(live.prompt.contains("Call rainTiming with dayOffset 0, startHour 15, hours 2."))
        XCTAssertFalse(live.prompt.contains("106"))
        XCTAssertFalse(live.prompt.contains("41.3"))

        let clouded = await ForecastAssistantSession.ask(
            question: "Will it rain during my walk at 3?", snapshot: snapshot,
            providers: [live, cloud], preference: .cloud)
        guard case .answered(_, let chosen) = clouded else { return XCTFail("expected cloud") }
        XCTAssertEqual(chosen, .cloud)

        let blank = await ForecastAssistantSession.ask(
            question: "   ", snapshot: snapshot, providers: [live], preference: .automatic)
        XCTAssertEqual(blank, .empty)
    }

    // MARK: Fixture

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

private final class ScriptedAssistant: ForecastAssistantProvider, @unchecked Sendable {
    let kind: ForecastAssistantKind
    let state: ForecastAssistantAvailability
    let reply: String
    private let lock = NSLock()
    private var _calls = 0
    private var _prompt = ""

    var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }
    var prompt: String { lock.lock(); defer { lock.unlock() }; return _prompt }

    init(kind: ForecastAssistantKind, state: ForecastAssistantAvailability, reply: String) {
        self.kind = kind
        self.state = state
        self.reply = reply
    }

    func availability() -> ForecastAssistantAvailability { state }

    func answer(_ question: ForecastQuestion, onSnapshot: @escaping @Sendable (String) -> Void) async -> ForecastAssistantTurn {
        lock.lock()
        _calls += 1
        _prompt = question.context.prompt
        lock.unlock()
        onSnapshot(reply)
        return ForecastAssistantTurn(text: reply, grounded: true, snapshots: [reply])
    }
}
