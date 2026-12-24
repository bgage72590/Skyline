import Foundation
import XCTest
@testable import SkylineCore

final class AskSkylineUXTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/New_York")!

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal
    }

    private func date(year: Int = 2026, month: Int = 6, day: Int = 16, hour: Int = 14) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func makeSnapshot(
        now: Date,
        hourlyModifier: ((Int, inout HourlyForecast) -> Void)? = nil,
        alerts: [WeatherAlert] = [],
        emptyHourly: Bool = false
    ) -> ForecastGroundingSnapshot {
        let day0 = calendar.startOfDay(for: now)
        var hours: [HourlyForecast] = []
        if !emptyHourly {
            for offset in 0..<72 {
                let time = calendar.date(byAdding: .hour, value: offset, to: day0)!
                var h = HourlyForecast(
                    time: time,
                    temperature: 20,
                    apparentTemperature: 20,
                    precipitationProbability: 5,
                    precipitation: 0,
                    weatherCode: 2,
                    isDay: (6..<20).contains(offset % 24),
                    uvIndex: 4,
                    windSpeed: 10,
                    windDirection: 180,
                    humidity: 50,
                    windGust: 14
                )
                hourlyModifier?(offset, &h)
                hours.append(h)
            }
        }
        let days: [DailyForecast] = (0..<7).map { offset in
            let dayDate = calendar.date(byAdding: .day, value: offset, to: day0)!
            return DailyForecast(
                date: dayDate,
                weatherCode: 2,
                high: 24,
                low: 14,
                precipitationProbability: 10,
                precipitationSum: 0,
                windSpeedMax: 14
            )
        }
        let location = WeatherLocation(
            id: "40.7000,-74.0000",
            name: "Quartz",
            region: "NY",
            country: "United States",
            coordinate: Coordinate(latitude: 40.7, longitude: -74.0),
            timeZoneIdentifier: tz.identifier,
            countryCode: "US"
        )
        let current = CurrentConditions(
            time: now, temperature: 20, apparentTemperature: 20, humidity: 50, dewPoint: 10,
            weatherCode: 2, isDay: true, precipitation: 0, cloudCover: 25, pressure: 1015,
            windSpeed: 10, windDirection: 180, windGust: 14, visibility: 16000, uvIndex: 4
        )
        let report = WeatherReport(
            location: location, fetchedAt: now, timeZoneIdentifier: tz.identifier,
            current: current, hourly: hours, daily: days, alerts: alerts
        )
        return ForecastGroundingSnapshot(report: report, units: .imperial, now: now, accuracy: nil)
    }

    // MARK: - 2.5 Ask Skyline without Apple Intelligence

    func testRuleBasedQuestionsSucceedWithNoProvidersOnUnsupportedMac() async {
        let now = date(hour: 14)
        let snapshot = makeSnapshot(now: now) { offset, h in
            if offset == 16 {
                h.precipitationProbability = 85
                h.precipitation = 3.0
                h.weatherCode = 61
            }
        }
        for question in ["When does the rain start?", "Do I need a jacket tonight?", "What's tomorrow looking like?"] {
            let outcome = await ForecastAssistantSession.ask(
                question: question,
                snapshot: snapshot,
                providers: [],
                preference: .automatic
            )
            guard case .answered(let turn, let provider) = outcome else {
                return XCTFail("Expected rule-based answer for \(question), got \(outcome)")
            }
            XCTAssertTrue(turn.grounded)
            XCTAssertFalse(turn.text.isEmpty)
            XCTAssertNil(provider)
            XCTAssertNil(turn.note)
        }
    }

    func testUnsettledQuestionWithoutProviderReturnsForecastAndAppropriateNote() async {
        let now = date(hour: 14)
        let snapshot = makeSnapshot(now: now)
        let unusual = "can we launch the model rocket tomorrow"

        // Unsupported OS (empty providers): forecast + forecastAlone note, no futile suggestion to enable AI.
        let unsupported = await ForecastAssistantSession.ask(
            question: unusual, snapshot: snapshot, providers: [], preference: .automatic
        )
        guard case .answered(let turn1, let provider1) = unsupported else {
            return XCTFail("Expected fallback answer, got \(unsupported)")
        }
        XCTAssertNil(provider1)
        XCTAssertEqual(turn1.text, ForecastAnswers.draft(question: unusual, snapshot: snapshot).spoken)
        XCTAssertEqual(turn1.note, ForecastAssistantCopy.unread(.unsupportedOS, isForecast: true))
        XCTAssertFalse(turn1.note?.contains("Apple Intelligence") ?? true)

        // Apple Intelligence disabled: includes helpful on-device tip.
        let disabledProvider = PrewarmSpyProvider(state: .unavailable(.appleIntelligenceNotEnabled))
        let disabled = await ForecastAssistantSession.ask(
            question: unusual, snapshot: snapshot, providers: [disabledProvider], preference: .automatic
        )
        guard case .answered(let turn2, let provider2) = disabled else {
            return XCTFail("Expected fallback answer, got \(disabled)")
        }
        XCTAssertNil(provider2)
        XCTAssertEqual(turn2.note, ForecastAssistantCopy.unread(.appleIntelligenceNotEnabled, isForecast: true))
        XCTAssertTrue(turn2.note?.contains("Apple Intelligence") ?? false)
    }

    func testUnconfirmedGoAheadIsWithdrawnWithoutProvider() async {
        let now = date(hour: 14)
        let snapshot = makeSnapshot(now: now)
        // A yes/no plan question for an unrecognized activity whose draft would need a second look.
        let question = "can i take the canoe over the little dam tomorrow"
        let outcome = await ForecastAssistantSession.ask(
            question: question, snapshot: snapshot, providers: [], preference: .automatic
        )
        guard case .answered(let turn, let provider) = outcome else {
            return XCTFail("Expected answer, got \(outcome)")
        }
        XCTAssertNil(provider)
        XCTAssertFalse(turn.text.hasPrefix("Yes."), "Unconfirmed go-ahead must be withdrawn without a model: \(turn.text)")
    }

    // MARK: - 2.6 Visible Q&A history (AskSkylineThread)

    func testThreadTracksHistoryFollowUpsLimitAndPlaceIsolation() {
        var thread = AskSkylineThread()
        XCTAssertTrue(thread.isEmpty)
        XCTAssertFalse(thread.isWaiting)

        // Ask and answer 7 questions -> capped at AskSkylineThread.limit (6)
        for i in 1...7 {
            let id = thread.ask("Question \(i)?", about: "city-a")
            XCTAssertNotNil(id)
            XCTAssertTrue(thread.isWaiting)
            // Overlapping ask while waiting is rejected
            XCTAssertNil(thread.ask("Overlap?", about: "city-a"))
            XCTAssertTrue(thread.answer(id!, with: "Answer \(i).", note: i == 7 ? "Note" : nil))
            XCTAssertFalse(thread.isWaiting)
        }
        let cityA = thread.exchanges(about: "city-a")
        XCTAssertEqual(cityA.count, AskSkylineThread.limit)
        XCTAssertEqual(cityA.first?.question, "Question 2?")
        XCTAssertEqual(cityA.last?.question, "Question 7?")
        XCTAssertEqual(cityA.last?.note, "Note")
        XCTAssertEqual(thread.earlier, ["Question 2?", "Question 3?", "Question 4?", "Question 5?", "Question 6?", "Question 7?"])

        // Another city sees no exchanges from city-a
        XCTAssertTrue(thread.exchanges(about: "city-b").isEmpty)

        // Asking about city-b starts a fresh thread; late answer for old city-a id is ignored
        let oldID = cityA.last!.id
        let newID = thread.ask("Rain in B?", about: "city-b")
        XCTAssertNotNil(newID)
        XCTAssertFalse(thread.answer(oldID, with: "Stale answer"))
        XCTAssertEqual(thread.exchanges(about: "city-b").count, 1)
        XCTAssertTrue(thread.exchanges(about: "city-b").first?.isPending == true)

        // Withdraw removes pending question
        thread.withdraw(newID!)
        XCTAssertTrue(thread.isEmpty)

        // Clear empties thread
        let id2 = thread.ask("Wind?", about: "city-b")!
        thread.answer(id2, with: "Calm.")
        XCTAssertEqual(thread.exchanges(about: "city-b").count, 1)
        thread.clear()
        XCTAssertTrue(thread.isEmpty)
    }

    // MARK: - 2.7 Context-aware starter prompts

    func testStarterPromptsAdaptToEveningAndNeverSuggestPastWalk() async {
        // 8 PM on a Tuesday, calm/dry forecast
        let evening = makeSnapshot(now: date(hour: 20))
        let prompts = AskSkylinePresets.starterPrompts(for: evening)
        XCTAssertEqual(prompts.count, AskSkylinePresets.limit)
        XCTAssertFalse(prompts.contains { $0.contains("walk at 3") })
        for prompt in prompts {
            let outcome = await ForecastAssistantSession.ask(
                question: prompt, snapshot: evening, providers: [], preference: .automatic
            )
            guard case .answered(let turn, let provider) = outcome else {
                return XCTFail("Starter prompt failed: \(prompt)")
            }
            XCTAssertNil(provider, prompt)
            XCTAssertNil(turn.note, "Starter prompt should be settled by rules alone: \(prompt)")
            XCTAssertFalse(turn.text.isEmpty, prompt)
        }
    }

    func testStarterPromptsPrioritizeActiveAlertRainSnowAndWind() async {
        // 1. Active warning comes first
        let now = date(hour: 10)
        let alert = WeatherAlert(
            id: "w-1",
            event: "Winter Storm Warning",
            headline: "Winter Storm Warning",
            severity: .severe,
            urgency: "Immediate",
            areaDescription: "Quartz",
            description: "Heavy snow expected.",
            instruction: "Stay off the roads.",
            effective: now.addingTimeInterval(-3600),
            expires: now.addingTimeInterval(6 * 3600),
            ends: now.addingTimeInterval(6 * 3600),
            senderName: "NWS"
        )
        let withAlert = makeSnapshot(now: now, alerts: [alert])
        let alertPrompts = AskSkylinePresets.starterPrompts(for: withAlert)
        XCTAssertFalse(alertPrompts.isEmpty)
        XCTAssertTrue(
            alertPrompts[0].contains("Winter Storm Warning") || alertPrompts[0].contains("weather alert"),
            "Expected alert prompt first, got \(alertPrompts)"
        )

        // 2. Upcoming rain puts rain timing near the front
        let withRain = makeSnapshot(now: now) { offset, h in
            if offset == 14 || offset == 15 {
                h.precipitationProbability = 85
                h.precipitation = 4.0
                h.weatherCode = 63
            }
        }
        let rainPrompts = AskSkylinePresets.starterPrompts(for: withRain)
        XCTAssertTrue(rainPrompts.contains("When does the rain start?"), "Expected rain start prompt, got \(rainPrompts)")

        // 3. Snow puts snow prompt in the starters
        let withSnow = makeSnapshot(now: date(month: 1, day: 15, hour: 9)) { offset, h in
            h.temperature = -3
            h.apparentTemperature = -7
            if offset == 14 || offset == 15 || offset == 16 {
                h.precipitationProbability = 90
                h.precipitation = 3.0
                h.snowfall = 3.0
                h.weatherCode = 73
            }
        }
        let snowPrompts = AskSkylinePresets.starterPrompts(for: withSnow)
        XCTAssertTrue(
            snowPrompts.contains { $0.lowercased().contains("snow") },
            "Expected snow prompt, got \(snowPrompts)"
        )

        // 4. Strong wind puts wind prompt in the starters
        let withWind = makeSnapshot(now: now) { offset, h in
            if offset >= 14 && offset <= 17 {
                h.windSpeed = 42
                h.windGust = 65
            }
        }
        let windPrompts = AskSkylinePresets.starterPrompts(for: withWind)
        XCTAssertTrue(
            windPrompts.contains { $0.lowercased().contains("wind") },
            "Expected wind prompt, got \(windPrompts)"
        )

        // 5. Empty hourly returns no prompts
        let empty = makeSnapshot(now: now, emptyHourly: true)
        XCTAssertTrue(AskSkylinePresets.starterPrompts(for: empty).isEmpty)

        // Verify every generated prompt across all scenarios is settled by rules without any model provider
        for (label, snap) in [("alert", withAlert), ("rain", withRain), ("snow", withSnow), ("wind", withWind)] {
            for prompt in AskSkylinePresets.starterPrompts(for: snap) {
                let outcome = await ForecastAssistantSession.ask(
                    question: prompt, snapshot: snap, providers: [], preference: .automatic
                )
                guard case .answered(let turn, let provider) = outcome else {
                    return XCTFail("[\(label)] failed: \(prompt)")
                }
                XCTAssertNil(provider, "[\(label)] \(prompt)")
                XCTAssertNil(turn.note, "[\(label)] starter prompt wasn't settled by rules: \(prompt)")
            }
        }
    }

    // MARK: - 2.8 Focus prewarm

    func testSessionPrewarmCallsAvailableProviderAndSkipsUnavailable() async {
        let ready = PrewarmSpyProvider(state: .available)
        await ForecastAssistantSession.prewarm(providers: [ready], preference: .automatic)
        XCTAssertEqual(ready.prewarms, 1)

        let unavailable = PrewarmSpyProvider(state: .unavailable(.deviceNotEligible))
        await ForecastAssistantSession.prewarm(providers: [unavailable], preference: .automatic)
        XCTAssertEqual(unavailable.prewarms, 0)

        // Empty providers is a safe no-op
        await ForecastAssistantSession.prewarm(providers: [], preference: .automatic)
    }
}

private final class PrewarmSpyProvider: ForecastAssistantProvider, @unchecked Sendable {
    let kind: ForecastAssistantKind = .onDevice
    let state: ForecastAssistantAvailability
    private let lock = NSLock()
    private var _prewarms = 0

    var prewarms: Int { lock.withLock { _prewarms } }

    init(state: ForecastAssistantAvailability) {
        self.state = state
    }

    func availability() -> ForecastAssistantAvailability { state }

    func read(_ question: String) async throws -> AskReading {
        AskReading(subject: .other)
    }

    func prewarm() async {
        lock.withLock { _prewarms += 1 }
    }
}
