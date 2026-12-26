import Foundation
import XCTest
@testable import SkylineCore

/// Stage 3 display math. No network, no git, and the clock is a date the test names.
final class WinterDisplayTests: XCTestCase {
    private let ny = TimeZone(identifier: "America/New_York")!
    private let imperial = DisplayUnits.imperial
    private let metric = DisplayUnits.metric

    // MARK: Worked storms

    func testE1PrintsTheRangeAndFridayThroughSunday() {
        let storm = storm(e1Days(), candidates: e1Candidates())
        let spoken = line(storm, now: "2026-01-14")
        XCTAssertEqual(spoken.text, "Storm total 11-14 in · Fri-Sun")
        XCTAssertEqual(spoken.accessibility, "Storm total 11 to 14 inches, Friday to Sunday")
        XCTAssertLessThanOrEqual(spoken.text.count, WinterConstants.maxStormLineChars)
        XCTAssertEqual(WinterDisplay.displayText(spoken.text), "Storm total 11–14 in · Fri–Sun")
        XCTAssertFalse(storm.openEnded)
        XCTAssertEqual(storm.days, 3)
        XCTAssertEqual(storm.pointCm, 32, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(storm.lowCm, storm.pointCm)
        XCTAssertGreaterThanOrEqual(storm.highCm, storm.pointCm)
    }

    func testE1MetricPrintsCentimetres() {
        let storm = storm(e1Days(), candidates: e1Candidates())
        let spoken = WinterDisplay.stormLine(storm, units: metric, now: ymd("2026-01-14"), timeZone: ny,
                                             weekday: shortWeekday, spokenWeekday: longWeekday)
        XCTAssertEqual(spoken.text, "Storm total 28-36 cm · Fri-Sun")
        XCTAssertEqual(spoken.accessibility, "Storm total 28 to 36 centimeters, Friday to Sunday")
    }

    func testE1TomorrowWhenTheStormStartsTomorrow() {
        let storm = storm(e1Days(), candidates: e1Candidates())
        let spoken = line(storm, now: "2026-01-15")
        XCTAssertEqual(spoken.text, "Storm total 11-14 in · Tomorrow-Sun")
    }

    func testE2PrintsAboutWhenTheSpreadIsSmall() {
        let days = [day("2026-01-16", snow: 6), day("2026-01-17", snow: 4)]
        let candidates = [
            cand("2026-01-16", mix: 6, nbm: 6.5, kuchera: 5.5),
            cand("2026-01-17", mix: 4, nbm: 4.2, kuchera: 3.8)
        ]
        let storm = storm(days, candidates: candidates)
        XCTAssertEqual(line(storm, now: "2026-01-14").text, "Storm total about 4 in · Fri-Sat")
        let metricLine = WinterDisplay.stormLine(storm, units: metric, now: ymd("2026-01-14"), timeZone: ny,
                                                 weekday: shortWeekday, spokenWeekday: longWeekday)
        XCTAssertEqual(metricLine.text, "Storm total about 10 cm · Fri-Sat")
        XCTAssertEqual(metricLine.accessibility, "Storm total about 10 centimeters, Friday to Saturday")
    }

    func testE3OpenEndedUsesTheFloor() {
        let built = e3(day5: 3)
        XCTAssertTrue(built.openEnded)
        XCTAssertEqual(built.days, 2)
        XCTAssertEqual(line(built, now: "2026-01-14").text.contains("5+ in"), true)
        XCTAssertTrue(line(built, now: "2026-01-14").accessibility.contains("5 or more inches"))
        let metricLine = WinterDisplay.snowAmount(lowCm: built.lowCm, highCm: built.highCm, pointCm: built.pointCm,
                                                  openEnded: true, units: metric)
        XCTAssertEqual(metricLine.text, "14+ cm")
        XCTAssertEqual(metricLine.spoken, "14 or more centimeters")
    }

    func testE3ClosesWhenDay5IsUnderHalfACentimetre() {
        let built = e3(day5: 0.4)
        XCTAssertFalse(built.openEnded)
        XCTAssertFalse(line(built, now: "2026-01-14").text.contains("+"))
    }

    func testE4UnappliedDayIsNotAStormEvenWithALegacyTotal() {
        var days = [day("2026-01-16", snow: 8), day("2026-01-17", snow: 6)]
        days[1].legacySnowfallSum = 6
        let candidates = [
            cand("2026-01-16", mix: 8, nbm: 8, kuchera: 8),
            cand("2026-01-17", mix: 6, nbm: 6, kuchera: 6, applied: false)
        ]
        XCTAssertNil(WinterDisplay.storm(daily: days, candidates: candidates, timeZone: ny))
    }

    func testE4bUnknownNeighbourSuppressesTheLine() {
        let days = [day("2026-01-16", snow: 8), day("2026-01-17", snow: 6), day("2026-01-18", snow: 0.2)]
        let candidates = [
            cand("2026-01-16", mix: 8, nbm: 8, kuchera: 8),
            cand("2026-01-17", mix: 6, nbm: 6, kuchera: 6),
            cand("2026-01-18", mix: 0.2, nbm: nil, kuchera: nil, applied: false)
        ]
        XCTAssertNil(WinterDisplay.storm(daily: days, candidates: candidates, timeZone: ny))
    }

    func testE5ASingleDayIsNotAStorm() {
        let days = [day("2026-01-16", snow: 10)]
        XCTAssertNil(WinterDisplay.storm(daily: days, candidates: [cand("2026-01-16", mix: 10, nbm: 10, kuchera: 10)], timeZone: ny))
    }

    func testE6FourCentimetresIsUnderTheStormFloor() {
        let days = [day("2026-01-16", snow: 2), day("2026-01-17", snow: 2)]
        let candidates = [cand("2026-01-16", mix: 2, nbm: 2, kuchera: 2), cand("2026-01-17", mix: 2, nbm: 2, kuchera: 2)]
        XCTAssertNil(WinterDisplay.storm(daily: days, candidates: candidates, timeZone: ny))
    }

    func testE7IceSuffixWhenEveryStormDayHasIce() {
        let days = [
            day("2026-01-16", snow: 12, ice: 0.5, kind: .snow),
            day("2026-01-17", snow: 18, ice: 0.5, kind: .rainSnow),
            day("2026-01-18", snow: 2, ice: 0.5, kind: .freezingRain)
        ]
        let built = storm(days, candidates: e1Candidates().filter { $0.day != "2026-01-15" })
        let spoken = line(built, now: "2026-01-14")
        XCTAssertEqual(spoken.text, "Storm total 11-14 in · Fri-Sun · ice 0.06 in")
        XCTAssertEqual(spoken.accessibility, "Storm total 11 to 14 inches, Friday to Sunday, ice 0.06 inches")
        XCTAssertLessThanOrEqual(spoken.text.count, WinterConstants.maxStormLineChars)
        XCTAssertEqual(built.iceMm ?? 0, 1.5, accuracy: 1e-9)
    }

    func testIceOnOnlyOneDayOmitsTheSuffix() {
        let days = [
            day("2026-01-16", snow: 12),
            day("2026-01-17", snow: 18, ice: 1.5, kind: .freezingRain),
            day("2026-01-18", snow: 2)
        ]
        let built = storm(days, candidates: e1Candidates().filter { $0.day != "2026-01-15" })
        XCTAssertNil(built.iceMm)
        XCTAssertFalse(line(built, now: "2026-01-14").text.contains("ice"))
    }

    func testAppliedDryDayDoesNotSuppressTheNextRun() {
        let days = [day("2026-01-15", snow: 0), day("2026-01-16", snow: 8), day("2026-01-17", snow: 6)]
        let candidates = [
            cand("2026-01-15", mix: 0, nbm: 0, kuchera: 0),
            cand("2026-01-16", mix: 8, nbm: 8, kuchera: 8),
            cand("2026-01-17", mix: 6, nbm: 6, kuchera: 6)
        ]
        let built = storm(days, candidates: candidates)
        XCTAssertEqual(built.days, 2)
        XCTAssertEqual(built.pointCm, 14, accuracy: 1e-9)
    }

    func testTwoRunsShowTheSoonerOne() {
        let days = [
            day("2026-01-15", snow: 8), day("2026-01-16", snow: 8),
            day("2026-01-17", snow: 0),
            day("2026-01-18", snow: 9), day("2026-01-19", snow: 9)
        ]
        let candidates = days.map { cand(WinterDates.dayString($0.date, timeZone: ny), mix: $0.snowfallSum ?? 0, nbm: $0.snowfallSum, kuchera: $0.snowfallSum) }
        let built = storm(days, candidates: candidates)
        XCTAssertEqual(WinterDates.dayString(built.firstDay, timeZone: ny), "2026-01-15")
        XCTAssertEqual(built.days, 2)
    }

    func testALaterRunShowsWhenTheFirstIsOnlyOneDay() {
        let days = [
            day("2026-01-15", snow: 10),
            day("2026-01-16", snow: 0),
            day("2026-01-17", snow: 8),
            day("2026-01-18", snow: 8)
        ]
        let candidates = days.map { cand(WinterDates.dayString($0.date, timeZone: ny), mix: $0.snowfallSum ?? 0, nbm: $0.snowfallSum, kuchera: $0.snowfallSum) }
        let built = storm(days, candidates: candidates)
        XCTAssertEqual(WinterDates.dayString(built.firstDay, timeZone: ny), "2026-01-17")
    }

    func testASharedUnappliedSeparatorSuppressesBothRuns() {
        let days = [
            day("2026-01-15", snow: 8), day("2026-01-16", snow: 8),
            day("2026-01-17", snow: 0),
            day("2026-01-18", snow: 8), day("2026-01-19", snow: 8)
        ]
        var candidates = days.map { cand(WinterDates.dayString($0.date, timeZone: ny), mix: $0.snowfallSum ?? 0, nbm: $0.snowfallSum, kuchera: $0.snowfallSum) }
        candidates[2].applied = false
        XCTAssertNil(WinterDisplay.storm(daily: days, candidates: candidates, timeZone: ny))
    }

    func testBoundsFollowTheDateNotTheCandidateIndex() {
        let days = [day("2026-01-16", snow: 12), day("2026-01-17", snow: 18)]
        let matched = [
            cand("2026-01-17", mix: 18, nbm: 100, kuchera: 100),
            cand("2026-01-16", mix: 12, nbm: 1, kuchera: 1)
        ]
        let built = storm(days, candidates: matched)
        // Matched by date: Jan 16 is 1–12 cm and Jan 17 is 18–100 cm. Index order would sum to 13.
        XCTAssertEqual(built.lowCm, 19, accuracy: 1e-9)
        XCTAssertEqual(built.highCm, 112, accuracy: 1e-9)
        XCTAssertEqual(built.pointCm, 30, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(built.lowCm, built.pointCm)
        XCTAssertGreaterThanOrEqual(built.highCm, built.pointCm)
    }

    func testHourEndingBelongsToThePreviousLocalDay() {
        let midnight = utc("2026-01-16T05:00:00Z")
        XCTAssertEqual(WinterDates.dayOfHourEnding(midnight, timeZone: ny), "2026-01-15")
        let month = utc("2026-02-01T05:00:00Z")
        XCTAssertEqual(WinterDates.dayOfHourEnding(month, timeZone: ny), "2026-01-31")
    }

    func testSpringForwardHourEndingStaysOnTheLocalDay() {
        // 2026-03-08 07:00 UTC is 03:00 EDT. The hour that ended then started at 01:00 EST.
        XCTAssertEqual(WinterDates.dayOfHourEnding(utc("2026-03-08T07:00:00Z"), timeZone: ny), "2026-03-08")
        XCTAssertEqual(WinterDates.dayOfHourEnding(utc("2026-03-08T05:00:00Z"), timeZone: ny), "2026-03-07")
    }

    // MARK: A1 bounds

    func testBostonGapBoundsContainTheMix() {
        let kuchera = 50.5665666666668
        let nbm = 40.8
        let mix = 52.08880833333342
        let span = WinterDisplay.bounds(kuchera: kuchera, nbm: nbm, mix: mix)
        XCTAssertLessThanOrEqual(span.low, mix)
        XCTAssertGreaterThanOrEqual(span.high, mix)
        XCTAssertGreaterThan(mix, max(kuchera, nbm))
        let days = [day("2026-02-23", snow: mix), day("2026-02-24", snow: 6)]
        let candidates = [
            cand("2026-02-23", mix: mix, nbm: nbm, kuchera: kuchera),
            cand("2026-02-24", mix: 6, nbm: 6, kuchera: 6)
        ]
        let built = storm(days, candidates: candidates)
        XCTAssertLessThanOrEqual(built.lowCm, built.pointCm)
        XCTAssertGreaterThanOrEqual(built.highCm, built.pointCm)
        XCTAssertGreaterThan(built.pointCm, max(kuchera, nbm) + 6)
        let amount = WinterDisplay.snowAmount(lowCm: built.lowCm, highCm: built.highCm, pointCm: built.pointCm,
                                              openEnded: false, units: imperial)
        XCTAssertEqual(amount.text, "about 23 in")
        let roundedPoint = Int((built.pointCm / 2.54).rounded(.toNearestOrAwayFromZero))
        let roundedLow = Int((built.lowCm / 2.54).rounded(.toNearestOrAwayFromZero))
        let roundedHigh = Int((built.highCm / 2.54).rounded(.toNearestOrAwayFromZero))
        XCTAssertLessThanOrEqual(roundedLow, roundedPoint)
        XCTAssertGreaterThanOrEqual(roundedHigh, roundedPoint)
    }

    func testGoldenBoundsContainEveryShownMix() throws {
        let file = try JSONDecoder().decode(GoldenFile.self, from: Fixture.data("winter-totals-golden"))
        var seenBoston = false
        var days = 0
        for sample in file.cases {
            for (ymd, day) in sample.expectedDaily {
                guard let day else { continue }
                days += 1
                let span = WinterDisplay.bounds(kuchera: day.kuchera, nbm: day.nbm, mix: day.mix)
                XCTAssertLessThanOrEqual(span.low, day.mix, "\(sample.name) \(ymd)")
                XCTAssertGreaterThanOrEqual(span.high, day.mix, "\(sample.name) \(ymd)")
                if sample.name == "boston_feb2026_nbm_gap" && ymd == "2026-02-23" {
                    seenBoston = true
                    XCTAssertGreaterThan(day.mix, max(day.kuchera, day.nbm ?? day.kuchera))
                }
            }
        }
        XCTAssertTrue(seenBoston)
        XCTAssertGreaterThan(days, 20)
    }

    func testHalfInchesRoundAwayFromZero() {
        let four = WinterDisplay.snowAmount(lowCm: 4.5 * 2.54, highCm: 4.5 * 2.54, pointCm: 4.5 * 2.54,
                                            openEnded: false, units: imperial)
        let five = WinterDisplay.snowAmount(lowCm: 5.5 * 2.54, highCm: 5.5 * 2.54, pointCm: 5.5 * 2.54,
                                            openEnded: false, units: imperial)
        XCTAssertEqual(four.text, "about 5 in")
        XCTAssertEqual(five.text, "about 6 in")
        XCTAssertEqual(WinterDisplay.iceAmount(mm: 0.25, units: metric).text, "0.3 mm")
        XCTAssertEqual(WinterDisplay.iceCaption(millimetres: 0.25, units: metric), "0.3 mm ice")
        XCTAssertEqual(WinterDisplay.iceAmount(mm: 0.25, units: imperial).text, "0.01 in")
        XCTAssertEqual(WinterDisplay.iceAmount(mm: 3, units: imperial).text, "0.12 in")
        XCTAssertEqual(WinterDisplay.iceAmount(mm: 1.5, units: imperial).text, "0.06 in")
        XCTAssertEqual(WinterDisplay.iceAmount(mm: 1, units: metric).text, "1 mm")
    }

    func testEqualRoundedEndsPrintAbout() {
        var tuning = WinterDisplayTuning.default
        tuning.rangeMinSpreadIn = 0
        tuning.rangeMinSpreadShare = 0
        let amount = WinterDisplay.snowAmount(lowCm: 4.6 * 2.54, highCm: 5.4 * 2.54, pointCm: 5 * 2.54,
                                              openEnded: false, units: imperial, tuning: tuning)
        XCTAssertEqual(amount.text, "about 5 in")
    }

    func testShowRangeFalseForcesAbout() {
        var tuning = WinterDisplayTuning.default
        tuning.showRange = false
        let amount = WinterDisplay.snowAmount(lowCm: 10, highCm: 40, pointCm: 32, openEnded: false,
                                              units: imperial, tuning: tuning)
        XCTAssertTrue(amount.text.hasPrefix("about "))
    }

    func testNilNBMUsesKucheraAndTheMix() {
        let span = WinterDisplay.bounds(kuchera: 10, nbm: nil, mix: 10)
        XCTAssertEqual(span.low, 10, accuracy: 1e-9)
        XCTAssertEqual(span.high, 10, accuracy: 1e-9)
    }

    // MARK: Captions, kinds, labels

    func testCaptionsForMixAndIce() {
        let snow = HourlyDisplay.dailyCaption(weatherCode: 66, snowfallSum: 7.62, precipitationProbability: 40,
                                              units: imperial, winter: display(.snow, ice: nil))
        XCTAssertEqual(snow, .snow("3 in snow"))
        XCTAssertLessThanOrEqual(snow?.text.count ?? 99, WinterConstants.maxCaptionChars)
        let mix = HourlyDisplay.dailyCaption(weatherCode: 66, snowfallSum: 7.62, precipitationProbability: 40,
                                             units: imperial, winter: display(.rainSnow, ice: nil))
        XCTAssertEqual(mix, .mix("3 in mix"))
        XCTAssertEqual(mix?.spoken(iceFromNow: false), "Rain and snow mix, 3 in of snow")
        let ice = HourlyDisplay.dailyCaption(weatherCode: 66, snowfallSum: 2, precipitationProbability: 40,
                                             units: imperial, winter: display(.freezingRain, ice: 3))
        XCTAssertEqual(ice, .ice("0.12 in ice"))
        XCTAssertEqual(ice?.spoken(iceFromNow: true), "Ice from now, 0.12 in")
        XCTAssertEqual(ice?.accessibilityLabel, "Ice, 0.12 in")
        let noIce = HourlyDisplay.dailyCaption(weatherCode: 66, snowfallSum: 0, precipitationProbability: 40,
                                               units: imperial, winter: display(.freezingRain, ice: nil))
        XCTAssertEqual(noIce, .chance("40%"))
        let dust = HourlyDisplay.dailyCaption(weatherCode: 66, snowfallSum: 0.2, precipitationProbability: 30,
                                              units: imperial, winter: display(.sleet, ice: nil, includesSnow: true))
        XCTAssertEqual(dust, .chance("30%"))
        let warm = HourlyDisplay.dailyCaption(weatherCode: 61, snowfallSum: 0.6, precipitationProbability: 50,
                                              units: imperial, winter: nil)
        XCTAssertEqual(warm, .chance("50%"))
    }

    func testDisplayOffLeavesTheCaptionAndTheLabelAlone() {
        let off = HourlyDisplay.dailyCaption(weatherCode: 66, snowfallSum: 7.62, precipitationProbability: 40,
                                             units: imperial, winter: nil)
        XCTAssertEqual(off, .chance("40%"))
        XCTAssertNil(WinterDisplay.conditionLabel(weatherCode: 66, winter: nil, analysed: false))
        XCTAssertEqual(WeatherCondition(wmoCode: 66).description, "Freezing Rain")
        XCTAssertEqual(WinterDisplay.conditionLabel(weatherCode: 71, winter: display(.snow, ice: nil), analysed: true), nil)
    }

    func testDayKindThresholds() {
        XCTAssertEqual(kind([.snow: 20]), .snow)
        XCTAssertEqual(kind([.snow: 6, .rain: 6]), .rainSnow)
        XCTAssertEqual(kind([.snow: 10, .sleet: 3]), .sleet)
        XCTAssertEqual(kind([.snow: 8, .freezing: 1], ice: 1), .freezingRain)
        XCTAssertEqual(kind([.snow: 8, .freezing: 1], ice: nil), .snow)
        XCTAssertNil(kind([.snow: 1, .rain: 10]))
        let one = WinterDisplay.dayKind(counts: [.snow: 1], iceMm: nil)
        XCTAssertEqual(one.kind, .snow)
        XCTAssertTrue(one.includesSnow)
        let dust = WinterDisplay.dayKind(counts: [.snow: 1, .rain: 10], iceMm: nil)
        XCTAssertNil(dust.kind)
        XCTAssertTrue(dust.includesSnow)
    }

    func testFreezingWithNoIceStaysFreezingRain() {
        XCTAssertEqual(kind([.freezing: 6], ice: nil), .freezingRain)
        XCTAssertEqual(WinterDisplay.conditionLabel(weatherCode: 66, winter: display(.freezingRain, ice: nil), analysed: true), "Freezing Rain")
    }

    func testFreezingPlusSnowWithNoIceShowsNoSnowCaption() {
        let classified = WinterDisplay.dayKind(counts: [.freezing: 6, .snow: 3], iceMm: nil)
        XCTAssertEqual(classified.kind, .freezingRain)
        let winter = WinterDayDisplay(kind: .freezingRain, iceMm: nil, wetHours: classified.wetHours,
                                     includesSnow: classified.includesSnow, iceFromNow: false)
        let caption = HourlyDisplay.dailyCaption(weatherCode: 66, snowfallSum: 7.62, precipitationProbability: 40,
                                                 units: imperial, winter: winter)
        XCTAssertEqual(caption, .mix("3 in mix"))
        if case .snow = caption { XCTFail("snow caption") }
    }

    func testShortForecastPhrasesAndOrder() {
        let phrases: [(String, PrecipKind)] = [
            ("Freezing Rain", .freezing), ("Freezing Drizzle", .freezing), ("Light Freezing Rain", .freezing),
            ("Sleet", .sleet), ("Ice Pellets", .sleet),
            ("Wintry Mix", .mix), ("Rain And Snow Likely", .mix), ("Snow And Rain", .mix), ("Rain/Snow", .mix),
            ("Light Snow Likely", .snow), ("Snow", .snow), ("Flurries", .snow), ("Blizzard", .snow),
            ("Rain", .rain), ("Drizzle", .rain), ("Showers", .rain),
            ("WINTRY MIX", .mix), ("Slight Chance Snow", .snow)
        ]
        XCTAssertGreaterThanOrEqual(phrases.count, 14)
        for (text, kind) in phrases {
            XCTAssertEqual(WinterDisplay.kind(fromShortForecast: text), kind, text)
        }
        XCTAssertEqual(WinterDisplay.kind(fromShortForecast: "Freezing Rain and Snow"), .freezing)
        XCTAssertNil(WinterDisplay.kind(fromShortForecast: "Partly Cloudy"))
    }

    func testHourSourceOrder() {
        XCTAssertEqual(classify(precip: 1, code: 66, short: "Rain", grid: "s"), .snow)
        XCTAssertEqual(classify(precip: 1, code: 66, short: "Snow", grid: "n"), .snow)
        XCTAssertEqual(classify(precip: 1, code: 66, short: "Rain", grid: "?"), .rain)
        XCTAssertEqual(classify(precip: 1, code: 66, short: nil, grid: nil), .freezing)
        XCTAssertNil(classify(precip: 0, snow: 0, code: 0, short: "Snow", grid: nil))
        XCTAssertEqual(classify(precip: 0, snow: 0.4, code: 3, short: nil, grid: nil), .snow)
        XCTAssertNil(classify(precip: 0.05, snow: 0, code: 61, short: "Rain", grid: nil))
    }

    func testAssemblePrefersTheGridThenTheShortForecast() {
        let hour = wetHour(time: ymd("2026-01-16").addingTimeInterval(18 * 3600), code: 66, precip: 1)
        let end = hour.time
        let period = NWSPeriod(name: "", startTime: end.addingTimeInterval(-3600), endTime: end, isDaytime: true,
                              temperatureC: -2, probabilityOfPrecipitation: 40, relativeHumidity: nil,
                              windSpeedKmh: nil, windDirection: nil, shortForecast: "Snow", detailedForecast: "")
        let daily = [day("2026-01-16", snow: 3, code: 66)]
        let overlay = WinterGridOverlay(key: "k", fetchedAt: end, firstHourEnding: end,
                                        iceMmByDay: ["2026-01-16": 3], kinds: "z", iceFromNowDay: nil)
        let withGrid = WinterDisplay.assemble(daily: daily, hourly: [hour], candidates: [], nwsHourly: [period],
                                              overlay: overlay, timeZone: ny).daily[0]
        XCTAssertEqual(withGrid.winter?.kind, .freezingRain)
        XCTAssertEqual(withGrid.winter?.iceMm, 3)
        let withNWS = WinterDisplay.assemble(daily: daily, hourly: [hour], candidates: [], nwsHourly: [period],
                                             overlay: nil, timeZone: ny).daily[0]
        XCTAssertEqual(withNWS.winter?.kind, .snow)
        var bare = hour
        bare.snowfall = 0
        let iceOnly = WinterGridOverlay(key: "k", fetchedAt: end, firstHourEnding: end,
                                        iceMmByDay: ["2026-01-16": 3], kinds: "?", iceFromNowDay: nil)
        let fromCode = WinterDisplay.assemble(daily: daily, hourly: [bare], candidates: [], nwsHourly: [],
                                              overlay: iceOnly, timeZone: ny).daily[0]
        XCTAssertEqual(fromCode.winter?.kind, .freezingRain)
        let noIce = WinterDisplay.assemble(daily: daily, hourly: [bare], candidates: [], nwsHourly: [],
                                           overlay: nil, timeZone: ny).daily[0]
        XCTAssertTrue(noIce.winterAnalysed == true)
        XCTAssertEqual(noIce.winter?.kind, .freezingRain)
        let empty = WinterDisplay.assemble(daily: daily, hourly: [], candidates: [], nwsHourly: [],
                                           overlay: nil, timeZone: ny).daily[0]
        XCTAssertNil(empty.winterAnalysed)
        XCTAssertNil(empty.winter)
    }

    func testLabelsFollowTheAnalysedKind() {
        XCTAssertEqual(WinterDisplay.conditionLabel(weatherCode: 66, winter: display(.freezingRain, ice: 1), analysed: true), "Freezing Rain")
        XCTAssertEqual(WinterDisplay.conditionLabel(weatherCode: 67, winter: display(.sleet, ice: nil), analysed: true), "Sleet")
        XCTAssertEqual(WinterDisplay.conditionLabel(weatherCode: 66, winter: display(.sleet, ice: nil, includesSnow: true), analysed: true), "Snow and Sleet")
        XCTAssertEqual(WinterDisplay.conditionLabel(weatherCode: 66, winter: display(.rainSnow, ice: nil), analysed: true), "Rain and Snow")
        XCTAssertEqual(WinterDisplay.conditionLabel(weatherCode: 66, winter: display(.snow, ice: nil), analysed: true), "Snow")
        XCTAssertEqual(WinterDisplay.conditionLabel(weatherCode: 66, winter: nil, analysed: true), "Rain")
    }

    func testOverlayWindowQuestionMarkAndFreshness() {
        var kinds = String(repeating: "n", count: 144)
        kinds.replaceSubrange(kinds.startIndex..<kinds.index(after: kinds.startIndex), with: "s")
        let last = kinds.index(before: kinds.endIndex)
        kinds.replaceSubrange(last..<kinds.endIndex, with: "z")
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let overlay = WinterGridOverlay(key: "k", fetchedAt: first, firstHourEnding: first, iceMmByDay: [:],
                                        kinds: kinds, iceFromNowDay: nil)
        XCTAssertEqual(overlay.kind(atHourEnding: first), .snow)
        XCTAssertEqual(overlay.kind(atHourEnding: first.addingTimeInterval(143 * 3600)), .freezing)
        XCTAssertNil(overlay.kind(atHourEnding: first.addingTimeInterval(-3600)))
        XCTAssertNil(overlay.kind(atHourEnding: first.addingTimeInterval(144 * 3600)))
        var unknown = kinds
        unknown.replaceSubrange(unknown.startIndex..<unknown.index(after: unknown.startIndex), with: "?")
        let open = WinterGridOverlay(key: "k", fetchedAt: first, firstHourEnding: first, iceMmByDay: [:],
                                     kinds: unknown, iceFromNowDay: nil)
        XCTAssertNil(open.kind(atHourEnding: first))
        XCTAssertEqual(WinterDisplay.character(in: open, atHourEnding: first), "?")
        XCTAssertNil(overlay.kind(atHourEnding: first.addingTimeInterval(3600)))
        XCTAssertEqual(WinterDisplay.character(in: overlay, atHourEnding: first.addingTimeInterval(3600)), "n")
        let provider = WinterGridProvider(client: RecordingHTTPClient { _ in Data() }, now: { first })
        provider.box.set(overlay)
        XCTAssertNotNil(provider.overlayIfFresh(key: "k", now: first.addingTimeInterval(2 * 3600 + 59 * 60)))
        XCTAssertNotNil(provider.overlayIfFresh(key: "k", now: first.addingTimeInterval(WinterConstants.overlayMaxAge)))
        XCTAssertNil(provider.overlayIfFresh(key: "k", now: first.addingTimeInterval(3 * 3600 + 60)))
        let aged = provider.overlayIfFresh(key: "k", now: first.addingTimeInterval(2 * 3600))
        XCTAssertEqual(aged?.kind(atHourEnding: first), .snow)
    }

    func testDay0IceStaysOnTheDisplayAndOffTheScorecard() throws {
        let json = """
        {"properties":{"iceAccumulation":{"uom":"wmoUnit:mm","values":[{"validTime":"2026-01-25T13:00:00+00:00/PT16H","value":5}]},
        "snowfallAmount":{"uom":"wmoUnit:mm","values":[]},"quantitativePrecipitation":{"uom":"wmoUnit:mm","values":[]},"weather":{"values":[]}}}
        """
        let parsed = try XCTUnwrap(NWSGrid.parse(Data(json.utf8), timeZone: ny))
        XCTAssertNil(parsed.ice.qualified()["2026-01-25"])
        let shown = parsed.displayIce(today: "2026-01-25")
        XCTAssertEqual(shown.millimetres["2026-01-25"] ?? 0, 5, accuracy: 1e-9)
        XCTAssertEqual(shown.fromNowDay, "2026-01-25")
        let other = parsed.displayIce(today: "2026-01-26")
        XCTAssertNil(other.millimetres["2026-01-25"])
        XCTAssertNil(other.fromNowDay)
    }

    func testSyntheticGridIceIsNotQualified() throws {
        let parsed = try XCTUnwrap(NWSGrid.parse(Fixture.data("winter-nws-grid-synthetic"), timeZone: ny))
        XCTAssertNil(parsed.ice.qualified()["2026-01-25"])
        XCTAssertNil(parsed.kindIfCovered(at: utc("2026-01-17T00:30:00Z")))
        let covered = utc("2026-01-25T00:30:00Z")
        XCTAssertEqual(parsed.kindIfCovered(at: covered), .snow)
    }

    func testStandAloneIceStartsAtTwoAndAHalfMillimetres() {
        let quiet = [day("2026-01-16", snow: 0, ice: 1.2, kind: .freezingRain),
                     day("2026-01-17", snow: 0, ice: 1.2, kind: .freezingRain)]
        XCTAssertNil(WinterDisplay.storm(daily: quiet, candidates: [], timeZone: ny))
        let enough = [day("2026-01-16", snow: 0, ice: 1.25, kind: .freezingRain),
                      day("2026-01-17", snow: 0, ice: 1.25, kind: .freezingRain)]
        let built = WinterDisplay.storm(daily: enough, candidates: [], timeZone: ny)!
        XCTAssertTrue(built.standAloneIce)
        XCTAssertEqual(built.iceMm ?? 0, 2.5, accuracy: 1e-9)
        let spoken = line(built, now: "2026-01-16")
        XCTAssertTrue(spoken.text.hasPrefix("Ice"))
        XCTAssertTrue(spoken.accessibility.contains("0.10 inches"))
    }

    func testDustIceIsStoredAsNil() {
        let hour = wetHour(time: ymd("2026-01-16").addingTimeInterval(18 * 3600), code: 66, precip: 1)
        let overlay = WinterGridOverlay(key: "k", fetchedAt: hour.time, firstHourEnding: hour.time,
                                        iceMmByDay: ["2026-01-16": 0.1], kinds: "z", iceFromNowDay: "2026-01-16")
        let daily = WinterDisplay.assemble(daily: [day("2026-01-16", snow: 0, code: 66)], hourly: [hour],
                                           candidates: [], nwsHourly: [], overlay: overlay, timeZone: ny).daily[0]
        XCTAssertNil(daily.winter?.iceMm)
        XCTAssertEqual(daily.winter?.kind, .freezingRain)
        XCTAssertTrue(daily.winterAnalysed == true)
    }

    func testWorstCaseLineDropsTheDayRangeBeforeTheIce() {
        let storm = WinterStormTotal(firstDay: ymd("2026-01-16"), lastDay: ymd("2026-01-21"), days: 2,
                                     pointCm: 999, lowCm: 999, highCm: 999, openEnded: false, iceMm: 9.99 * 25.4,
                                     standAloneIce: false, iceFromNow: false)
        let spoken = WinterDisplay.stormLine(storm, units: metric, now: ymd("2026-01-14"), timeZone: ny,
                                             weekday: { _, _ in "Wednesday" }, spokenWeekday: { _, _ in "Wednesday" })
        XCTAssertEqual(spoken.text, "Storm total about 999 cm · ice 254 mm")
        let imperialLine = WinterDisplay.stormLine(storm, units: imperial, now: ymd("2026-01-14"), timeZone: ny,
                                                  weekday: { _, _ in "Wednesday" }, spokenWeekday: { _, _ in "Wednesday" })
        XCTAssertEqual(imperialLine.text, "Storm total about 393 in · ice 9.99 in")
        XCTAssertLessThanOrEqual(spoken.text.count, WinterConstants.maxStormLineChars)
        let widget = WinterDisplay.widgetLine(storm, units: metric, now: ymd("2026-01-14"), timeZone: ny,
                                              weekday: { _, _ in "Wednesday" }, spokenWeekday: { _, _ in "Wednesday" },
                                              stale: false)
        XCTAssertEqual(widget?.text, "Storm total about 999 cm")
        XCTAssertLessThanOrEqual(widget?.text.count ?? 99, WinterConstants.maxWidgetStormChars)
    }

    func testWidgetHidesAStaleOrFinishedStorm() {
        let built = storm(e1Days(), candidates: e1Candidates())
        let fresh = WinterDisplay.widgetLine(built, units: imperial, now: ymd("2026-01-14"), timeZone: ny,
                                             weekday: shortWeekday, spokenWeekday: longWeekday, stale: false)
        XCTAssertEqual(fresh?.text, "Storm total 11-14 in · Fri-Sun")
        XCTAssertFalse(fresh?.text.contains("ice") ?? true)
        XCTAssertNil(WinterDisplay.widgetLine(built, units: imperial, now: ymd("2026-01-14"), timeZone: ny,
                                              weekday: shortWeekday, spokenWeekday: longWeekday, stale: true))
        XCTAssertNil(WinterDisplay.widgetLine(built, units: imperial, now: ymd("2026-01-19"), timeZone: ny,
                                              weekday: shortWeekday, spokenWeekday: longWeekday, stale: false))
    }

    func testTuningDefaultsMatchTheConstants() {
        let tuning = WinterDisplayTuning.default
        XCTAssertEqual(tuning.stormMinDays, WinterConstants.stormMinDays)
        XCTAssertEqual(tuning.stormMinTotalCm, WinterConstants.stormMinTotalCm)
        XCTAssertEqual(tuning.stormDayMinCm, WinterConstants.stormDayMinCm)
        XCTAssertEqual(tuning.rangeMinSpreadIn, WinterConstants.rangeMinSpreadIn)
        XCTAssertEqual(tuning.rangeMinSpreadShare, WinterConstants.rangeMinSpreadShare)
        XCTAssertEqual(tuning.iceMinMm, WinterConstants.iceMinMm)
        XCTAssertEqual(tuning.iceStormMinMm, WinterConstants.iceStormMinMm)
        XCTAssertEqual(tuning.typeMinWetHours, WinterConstants.typeMinWetHours)
        XCTAssertEqual(tuning.typeMinWetShare, WinterConstants.typeMinWetShare)
        XCTAssertTrue(tuning.showRange)
        XCTAssertEqual(WinterConstants.stormMinDays, 2)
        XCTAssertEqual(WinterConstants.stormMinTotalCm, 5)
        XCTAssertEqual(WinterConstants.iceMinMm, 0.25)
        XCTAssertEqual(WinterConstants.iceStormMinMm, 2.5)
        XCTAssertEqual(WinterConstants.observationTimeout, 15)
    }

    func testQAOverlayShapesThreeDaysAndOmitsTheIceSuffix() {
        let report = bareReport(days: 6)
        let overlaid = WinterDisplay.applyQA(report, now: ymd("2026-01-15"))
        XCTAssertEqual(overlaid.daily[0].winter?.kind, .snow)
        XCTAssertEqual(overlaid.daily[1].winter?.kind, .rainSnow)
        XCTAssertEqual(overlaid.daily[2].winter?.kind, .freezingRain)
        XCTAssertEqual(overlaid.daily[2].winter?.iceMm, 6.35)
        XCTAssertEqual(overlaid.daily[0].snowfallSum, 6)
        let storm = overlaid.winterStorm!
        XCTAssertNil(storm.iceMm)
        XCTAssertGreaterThanOrEqual(storm.days, 2)
        XCTAssertEqual(WinterDisplay.applyQA(bareReport(days: 1), now: ymd("2026-01-15")).winterStorm, nil)
    }

    func testNilDisplayKeysStayOutOfTheJSON() throws {
        let day = day("2026-01-16", snow: 3)
        let encoded = try JSONEncoder().encode(day)
        let text = String(data: encoded, encoding: .utf8)!
        XCTAssertFalse(text.contains("winter"))
        XCTAssertFalse(text.contains("winterAnalysed"))
        XCTAssertTrue(text.contains("snowfallSum"))
        let back = try JSONDecoder().decode(DailyForecast.self, from: encoded)
        XCTAssertNil(back.winter)
        XCTAssertNil(back.winterAnalysed)
        let old = """
        {"date":0,"weatherCode":71,"high":1,"low":-1,"sources":[],"snowfallSum":3}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(DailyForecast.self, from: old)
        XCTAssertEqual(decoded.snowfallSum, 3)
        XCTAssertNil(decoded.winter)
        let again = String(data: try JSONEncoder().encode(decoded), encoding: .utf8)!
        XCTAssertFalse(again.contains("\"winter\""))
        var report = bareReport(days: 1)
        report.daily[0].snowfallSum = 3
        let reportText = String(data: try JSONEncoder().encode(report), encoding: .utf8)!
        XCTAssertFalse(reportText.contains("winterStorm"))
        let snap = WidgetSnapshot(report: report, locationName: "New York", units: imperial, now: ymd("2026-01-16"))
        let snapText = String(data: try snap.encoded(), encoding: .utf8)!
        for key in ["winterKind", "iceMm", "includesSnow", "iceFromNow", "winterAnalysed", "\"storm\""] {
            XCTAssertFalse(snapText.contains(key), key)
        }
        XCTAssertEqual(snap.version, 1)
        var future = snap
        future.version = 2
        XCTAssertNil(WidgetSnapshot.decode(try future.encoded()))
        let round = try XCTUnwrap(WidgetSnapshot.decode(snap.encoded()))
        XCTAssertEqual(round.days[0].snowfallSum, snap.days[0].snowfallSum)
        XCTAssertNil(round.storm)
    }

    func testDisplaySwitchReadsTheArgumentAndDoesNotWrite() {
        let name = "skyline-display-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        defer { suite.removePersistentDomain(forName: name) }
        XCTAssertTrue(WinterConstants.displayEnabled(defaults: suite, arguments: []))
        XCTAssertFalse(WinterConstants.displayEnabled(defaults: suite, arguments: ["-SkylineWinterDisplay", "NO"]))
        XCTAssertNil(suite.object(forKey: WinterConstants.displayKey))
        suite.set(false, forKey: WinterConstants.displayKey)
        XCTAssertTrue(WinterConstants.displayEnabled(defaults: suite, arguments: ["-SkylineWinterDisplay", "YES"]))
        XCTAssertFalse(WinterConstants.displayQA(arguments: []))
        XCTAssertTrue(WinterConstants.displayQA(arguments: ["-SkylineWinterDisplayQA", "YES"]))
        XCTAssertFalse(WinterConstants.gateOverride(arguments: ["-SkylineWinterGateOverride", "NO"]))
        XCTAssertFalse(SyncDocument.syncedSettingKeys.contains(WinterConstants.displayKey))
        XCTAssertFalse(SyncDocument.syncedSettingKeys.contains("savedLocations.v1"))
    }

    func testViewSourcesKeepTheCaptionHelperAndTheStormFooter() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let menu = try String(contentsOf: root.appendingPathComponent("Sources/Skyline/Views/MenuBarViews.swift"), encoding: .utf8)
        let widget = try String(contentsOf: root.appendingPathComponent("Sources/SkylineWidget/WidgetViews.swift"), encoding: .utf8)
        let publisher = try String(contentsOf: root.appendingPathComponent("Sources/Skyline/Integration/WidgetPublisher.swift"), encoding: .utf8)
        // The order is the report assembly's, in whichever service file holds it. The task is the service's.
        let service = try ServiceSource.file(declaring: "func buildReport(").text
        let wholeService = try ServiceSource.weatherServiceText()
        let provider = try String(contentsOf: root.appendingPathComponent("Sources/SkylineCore/Winter/WinterGridProvider.swift"), encoding: .utf8)
        let start = try XCTUnwrap(menu.range(of: "struct MenuBarLabel"))
        let end = try XCTUnwrap(menu.range(of: "struct MenuBarContentView"))
        XCTAssertFalse(menu[start.lowerBound..<end.lowerBound].contains("WinterDisplay"))
        XCTAssertTrue(menu.contains("dailyCaption"))
        XCTAssertFalse(menu.contains("HourlyDisplay.popText(day)"))
        XCTAssertTrue(widget.contains("showsStorm: false"))
        XCTAssertTrue(widget.contains("frame(width: 64"))
        XCTAssertTrue(widget.contains("minimumScaleFactor(0.7)"))
        XCTAssertTrue(publisher.contains("WinterConstants.displayQA()"))
        let qa = publisher.range(of: "displayQA()")
        let write = publisher.range(of: "data.write")
        XCTAssertLessThan(qa?.lowerBound ?? publisher.endIndex, write?.lowerBound ?? publisher.startIndex)
        XCTAssertLessThan(service.range(of: "history.record")?.lowerBound ?? service.endIndex,
                          service.range(of: "applyQA")?.lowerBound ?? service.startIndex)
        XCTAssertLessThan(service.range(of: "WinterSnapshot(")?.lowerBound ?? service.endIndex,
                          service.range(of: "applyQA")?.lowerBound ?? service.startIndex)
        XCTAssertLessThan(service.range(of: "ForecastSampler.records")?.lowerBound ?? service.endIndex,
                          service.range(of: "applyQA")?.lowerBound ?? service.startIndex)
        XCTAssertTrue(wholeService.contains("winterDisplayTask"))
        XCTAssertTrue(provider.contains("observationTimeout"))
        XCTAssertTrue(provider.contains("inFlight"))
        XCTAssertEqual(WinterConstants.overlayMaxAge, 10800)
    }

    // MARK: Builders

    private func e1Days() -> [DailyForecast] {
        [day("2026-01-15", snow: 0.2), day("2026-01-16", snow: 12), day("2026-01-17", snow: 18), day("2026-01-18", snow: 2)]
    }

    private func e1Candidates() -> [WinterDayCandidate] {
        [
            cand("2026-01-15", mix: 0.2, nbm: 0.2, kuchera: 0.2),
            cand("2026-01-16", mix: 12, nbm: 14, kuchera: 10),
            cand("2026-01-17", mix: 18, nbm: 20, kuchera: 16),
            cand("2026-01-18", mix: 2, nbm: 2.4, kuchera: 1.6)
        ]
    }

    private func e3(day5: Double) -> WinterStormTotal {
        let days = [
            day("2026-01-15", snow: 0), day("2026-01-16", snow: 0), day("2026-01-17", snow: 0),
            day("2026-01-18", snow: 8), day("2026-01-19", snow: 6), day("2026-01-20", snow: day5)
        ]
        var candidates = days.dropLast().map {
            cand(WinterDates.dayString($0.date, timeZone: ny), mix: $0.snowfallSum ?? 0, nbm: $0.snowfallSum, kuchera: $0.snowfallSum)
        }
        candidates.append(cand("2026-01-20", mix: day5, nbm: nil, kuchera: nil, applied: false))
        return storm(days, candidates: candidates)
    }

    private func storm(_ days: [DailyForecast], candidates: [WinterDayCandidate]) -> WinterStormTotal {
        let built = WinterDisplay.storm(daily: days, candidates: candidates, timeZone: ny)
        XCTAssertNotNil(built)
        return built!
    }

    private func line(_ storm: WinterStormTotal, now: String) -> WinterSpoken {
        WinterDisplay.stormLine(storm, units: imperial, now: ymd(now), timeZone: ny,
                               weekday: shortWeekday, spokenWeekday: longWeekday)
    }

    private func ymd(_ text: String) -> Date { WinterDates.startOfDay(text, timeZone: ny)! }

    private func day(_ ymd: String, snow: Double, code: Int = 71, ice: Double? = nil, kind: WinterDayKind? = nil, fromNow: Bool = false) -> DailyForecast {
        var forecast = DailyForecast(date: self.ymd(ymd), weatherCode: code, high: 1, low: -4, precipitationProbability: 40)
        forecast.snowfallSum = snow
        if let kind {
            forecast.winter = WinterDayDisplay(kind: kind, iceMm: ice, wetHours: 4,
                                               includesSnow: kind == .snow || kind == .rainSnow, iceFromNow: fromNow)
            forecast.winterAnalysed = true
        }
        return forecast
    }

    private func cand(_ ymd: String, mix: Double, nbm: Double?, kuchera: Double?, applied: Bool = true) -> WinterDayCandidate {
        WinterDayCandidate(day: ymd, lead: 0, old7: mix, nbm: nbm, kuchera: kuchera, kucheraSfc: nil,
                          mix: mix, shown: mix, validHours: applied ? 24 : 4, applied: applied)
    }

    private func display(_ kind: WinterDayKind, ice: Double?, includesSnow: Bool = false) -> WinterDayDisplay {
        WinterDayDisplay(kind: kind, iceMm: ice, wetHours: 4, includesSnow: includesSnow, iceFromNow: false)
    }

    private func kind(_ counts: [PrecipKind: Int], ice: Double? = nil) -> WinterDayKind? {
        WinterDisplay.dayKind(counts: counts, iceMm: ice).kind
    }

    private func classify(precip: Double, snow: Double = 0, code: Int, short: String?, grid: Character?) -> PrecipKind? {
        WinterDisplay.classifyHour(precipMM: precip, snowCm: snow, tempC: -5, weatherCode: code,
                                  shortForecast: short, grid: grid)
    }

    private func wetHour(time: Date, code: Int, precip: Double) -> HourlyForecast {
        var hour = HourlyForecast(time: time, temperature: -4, precipitationProbability: 40, precipitation: precip,
                                 weatherCode: code, isDay: true)
        hour.snowfall = 0.4
        return hour
    }

    private func utc(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    private func shortWeekday(_ date: Date, _ zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "EEE"
        return formatter.string(from: date)
    }

    private func longWeekday(_ date: Date, _ zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "EEEE"
        return formatter.string(from: date)
    }

    private func bareReport(days: Int) -> WeatherReport {
        let forecasts = (0..<days).map { offset -> DailyForecast in
            let text = String(format: "2026-01-%02d", 15 + offset)
            return day(text, snow: 0, code: 3)
        }
        let current = CurrentConditions(time: ymd("2026-01-15"), temperature: 0, apparentTemperature: 0, humidity: 50,
                                       dewPoint: nil, weatherCode: 3, isDay: true, precipitation: 0, cloudCover: nil,
                                       pressure: nil, windSpeed: 0, windDirection: nil, windGust: nil, visibility: nil,
                                       uvIndex: nil)
        let location = WeatherLocation(name: "New York", region: "NY", country: "United States",
                                      coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
                                      timeZoneIdentifier: "America/New_York", countryCode: "US")
        return WeatherReport(location: location, fetchedAt: ymd("2026-01-15"), timeZoneIdentifier: "America/New_York",
                            current: current, hourly: [], daily: forecasts)
    }
}

private struct GoldenFile: Decodable {
    struct Day: Decodable {
        var kuchera: Double
        var nbm: Double?
        var mix: Double
    }
    struct Case: Decodable {
        var name: String
        var expectedDaily: [String: Day?]
    }
    var cases: [Case]
}
