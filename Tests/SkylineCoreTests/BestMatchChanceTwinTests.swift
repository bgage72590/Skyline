import Foundation
import XCTest
@testable import SkylineCore

/// best_match's rain chance is another model's number. In the lower 48 it is GFS's, and the blend already
/// counted that once. In Alaska it is ECMWF's and in Europe ICON's, then ECMWF's: there it was counted
/// again, as a model of its own with the largest weight. These tests hold the blend, the learner and the
/// replay to one vote for one number.
final class BestMatchChanceTwinTests: XCTestCase {
    /// Two days of chances that move hour by hour, and a second series that is never the first one's value.
    private let showery: [Double] = [5, 10, 20, 35, 50, 65, 80, 70, 55, 40, 30, 20, 15, 10, 5, 0, 0, 10, 25, 45, 60, 40, 20, 10]
    private let passing: [Double] = [0, 5, 15, 30, 45, 60, 75, 85, 60, 45, 35, 25, 10, 5, 0, 5, 10, 15, 20, 30, 50, 55, 30, 15]

    private func column(_ day: [Double], days: Int = 2) -> [Double?] {
        (0..<days).flatMap { _ in day }.map { Optional($0) }
    }
    private func steady(_ value: Double, hours: Int = 48) -> [Double?] { Array(repeating: value, count: hours) }

    // MARK: Whose number is it

    func testLower48ChanceIsGFS() {
        let twins = ForecastBlender.bestMatchChanceTwins(column(showery), among: [
            (.ecmwf, column(passing)), (.gfs, column(showery)), (.icon, steady(30)),
        ])
        XCTAssertEqual(twins, [.gfs])
    }

    func testAlaskaChanceIsECMWF() {
        let twins = ForecastBlender.bestMatchChanceTwins(column(showery), among: [
            (.ecmwf, column(showery)), (.gfs, column(passing)), (.icon, steady(30)),
        ])
        XCTAssertEqual(twins, [.ecmwf])
    }

    func testChanceCanBeICON() {
        let twins = ForecastBlender.bestMatchChanceTwins(column(showery), among: [
            (.ecmwf, column(passing)), (.gfs, steady(30)), (.icon, column(showery)),
        ])
        XCTAssertEqual(twins, [.icon])
    }

    /// A reply for Paris had ICON's chance for five days, three hours that were nobody's, then ECMWF's.
    func testEuropeChanceIsOneModelThenAnother() {
        let icon = column(showery, days: 3), ecmwf = column(passing, days: 3)
        var bestMatch = icon
        for hour in 36..<39 { bestMatch[hour] = 99 }
        for hour in 39..<72 { bestMatch[hour] = ecmwf[hour] }
        let twins = ForecastBlender.bestMatchChanceTwins(bestMatch, among: [
            (.ecmwf, ecmwf), (.gfs, steady(30, hours: 72)), (.icon, icon),
        ])
        XCTAssertEqual(twins, [.icon, .ecmwf])
    }

    func testAChanceOfItsOwnHasNoTwin() {
        let own = column(showery).map { $0.map { min(100, $0 + 7) } }
        let twins = ForecastBlender.bestMatchChanceTwins(own, among: [
            (.ecmwf, column(showery)), (.gfs, column(passing)), (.icon, steady(30)),
        ])
        XCTAssertEqual(twins, [])
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(column(showery), among: []), [])
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins([], among: [(.gfs, column(showery))]), [])
    }

    /// Everybody says 0% in a dry spell, and two models can both sit on 1% all night. Neither shows whose
    /// number best_match has.
    func testADrySpellOrAFlatNightShowsNothing() {
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(steady(0), among: [(.gfs, steady(0)), (.ecmwf, steady(0))]), [])
        let flat: [Double?] = (0..<48).map { $0 % 2 == 0 ? 0 : 1 }
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(flat, among: [(.ecmwf, flat)]), [])
        // Two different chances above zero are still too few.
        let two: [Double?] = (0..<48).map { $0 % 3 == 0 ? 0 : ($0 % 3 == 1 ? 1 : 2) }
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(two, among: [(.ecmwf, two)]), [])
        let three: [Double?] = (0..<48).map { Double($0 % 4) }
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(three, among: [(.ecmwf, three)]), [.ecmwf])
    }

    func testTheSameNumbersMustRunForHalfADay() {
        func agreeing(for hours: Int) -> [Double?] {
            var other = column(passing)
            for hour in 0..<hours { other[hour] = showery[hour] }
            return other
        }
        XCTAssertEqual(ForecastBlender.chanceTwinMinRun, 12)
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(column(showery), among: [(.gfs, agreeing(for: 11))]), [])
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(column(showery), among: [(.gfs, agreeing(for: 12))]), [.gfs])
    }

    func testAnHourThatDiffersStartsTheCountAgain() {
        // Eight hours the same, one apart, eight the same: sixteen in all, and never twelve in a row.
        var broken = column(passing)
        for hour in 0..<17 where hour != 8 { broken[hour] = showery[hour] }
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(column(showery), among: [(.gfs, broken)]), [])
        // So does an hour the other model has no chance for, and a column that stops early.
        var gap = column(showery)
        gap[8] = nil
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(Array(column(showery).prefix(17)), among: [(.gfs, gap)]), [])
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(column(showery), among: [(.gfs, Array(column(showery).prefix(11)))]), [])
    }

    func testAnHourBestMatchLacksIsPassedOver() {
        var holes = column(showery)
        for hour in [2, 5, 9] { holes[hour] = nil }
        // Hours 0 to 14 hold twelve values, all GFS's.
        var gfs = column(passing)
        for hour in 0..<15 { gfs[hour] = showery[hour] }
        XCTAssertEqual(ForecastBlender.bestMatchChanceTwins(holes, among: [(.gfs, gfs)]), [.gfs])
    }

    // MARK: One vote for one number

    func testBestMatchLosesItsVoteWhereItIsATwinsNumber() {
        typealias Sample = (model: ForecastModel, value: Double?, weight: Double)
        func weights(_ samples: [Sample]) -> [ForecastModel: Double] {
            Dictionary(uniqueKeysWithValues: samples.map { ($0.model, $0.weight) })
        }
        let hour: [Sample] = [(.bestMatch, 40, 2.5), (.ecmwf, 40, 0.75), (.gfs, 10, 0.5), (.icon, 40, 0.5)]
        let counted = ForecastBlender.chanceCountedOnce(hour, twins: [.ecmwf])
        XCTAssertEqual(weights(counted), [.bestMatch: 0, .ecmwf: 0.75, .gfs: 0.5, .icon: 0.5])
        XCTAssertEqual(counted.map(\.value), hour.map(\.value), "no value is changed or dropped")
        XCTAssertEqual(counted.map(\.model), hour.map(\.model))

        // ICON has the same 40 here by chance. It is no twin, so that alone drops nothing.
        XCTAssertEqual(weights(ForecastBlender.chanceCountedOnce(hour, twins: [.gfs])), weights(hour))
        XCTAssertEqual(weights(ForecastBlender.chanceCountedOnce(hour, twins: [])), weights(hour))
        // Passing from one model to the next, best_match's number is nobody's and keeps its vote.
        let between: [Sample] = [(.bestMatch, 55, 2.5), (.ecmwf, 40, 0.75), (.icon, 70, 0.5)]
        XCTAssertEqual(weights(ForecastBlender.chanceCountedOnce(between, twins: [.ecmwf, .icon])), weights(between))
        // A twin with no chance this hour carries nothing, so best_match's stands.
        let alone: [Sample] = [(.bestMatch, 40, 2.5), (.ecmwf, nil, 0.75), (.gfs, 10, 0.5)]
        XCTAssertEqual(weights(ForecastBlender.chanceCountedOnce(alone, twins: [.ecmwf])), weights(alone))
        let missing: [Sample] = [(.bestMatch, nil, 2.5), (.ecmwf, 40, 0.75)]
        XCTAssertEqual(weights(ForecastBlender.chanceCountedOnce(missing, twins: [.ecmwf])), weights(missing))
    }

    // MARK: The hourly blend

    /// The chance the blend should give an hour: each model's number at its own weight.
    private func expected(_ chances: [ForecastModel: Double], leadHours: Double) -> Double {
        var sum = 0.0, total = 0.0
        for (model, chance) in chances {
            let weight = ForecastBlender.precipitationWeight(.model(model), leadHours: leadHours)
            sum += chance * weight
            total += weight
        }
        return sum / total
    }

    private func reply(at place: Coordinate, days: Int = 2, bestMatch: [Double?], ecmwf: [Double?], gfs: [Double?],
                       icon: [Double?], bestMatchTemperature: Double = 10, hrrr: Bool = false) -> SyntheticReply {
        var reply = SyntheticReply(hours: days * 24, at: place)
        reply.add(.bestMatch, temperature: bestMatchTemperature, chance: bestMatch)
        reply.add(.ecmwf, temperature: 11, chance: ecmwf)
        reply.add(.gfs, temperature: 12, chance: gfs)
        reply.add(.icon, temperature: 13, chance: icon)
        // Open-Meteo's HRRR chance column is the GFS family's.
        if hrrr { reply.add(.hrrr, temperature: 12, chance: gfs) }
        return reply
    }

    func testAlaskaBlendCountsECMWFOnce() throws {
        let built = reply(at: RainTestPlace.anchorage, bestMatch: column(showery), ecmwf: column(showery),
                          gfs: column(passing), icon: steady(30))
        let hours = ForecastBlender.blendHourly(openMeteo: built.response, nwsHourly: [], now: built.start)
        XCTAssertEqual(hours.count, 48)
        var moved = 0
        for (i, hour) in hours.enumerated() {
            let lead = Double(i), chance = try XCTUnwrap(hour.precipitationProbability)
            let day = i % 24
            let once = expected([.ecmwf: showery[day], .gfs: passing[day], .icon: 30], leadHours: lead)
            let twice = expected([.bestMatch: showery[day], .ecmwf: showery[day], .gfs: passing[day], .icon: 30], leadHours: lead)
            XCTAssertEqual(chance, once, accuracy: 1e-9, "hour \(i)")
            if abs(once - twice) > 1 { moved += 1 }
        }
        XCTAssertGreaterThan(moved, 24, "counted twice, most hours would have come out more than a point away")

        // In the first three hours ECMWF's number had 3.25 of 4.25 of the say. It has 0.75 of 1.75.
        let third = try XCTUnwrap(hours[3].precipitationProbability)
        XCTAssertEqual(third, (35 * 0.75 + 30 * 0.5 + 30 * 0.5) / 1.75, accuracy: 1e-9)
        // The spread still looks at every number there is.
        XCTAssertEqual(try XCTUnwrap(hours[6].precipitationProbabilitySpread), 80 - 30, accuracy: 1e-9)
    }

    func testLower48BlendIsWhatItWas() throws {
        // best_match is GFS in temperature and in chance, as every reply for the lower 48 has it.
        let built = reply(at: RainTestPlace.newYork, bestMatch: column(showery), ecmwf: column(passing),
                          gfs: column(showery), icon: steady(30), bestMatchTemperature: 12, hrrr: true)
        let hours = ForecastBlender.blendHourly(openMeteo: built.response, nwsHourly: [], now: built.start)
        for (i, hour) in hours.enumerated() {
            let day = i % 24
            let once = expected([.gfs: showery[day], .ecmwf: passing[day], .icon: 30], leadHours: Double(i))
            XCTAssertEqual(try XCTUnwrap(hour.precipitationProbability), once, accuracy: 1e-9, "hour \(i)")
        }
    }

    /// The old test let temperature decide. A best_match whose temperature is its own and whose chance is
    /// GFS's was a second vote for GFS's chance.
    func testChanceIsJudgedApartFromTemperature() throws {
        let built = reply(at: RainTestPlace.newYork, bestMatch: column(showery), ecmwf: column(passing),
                          gfs: column(showery), icon: steady(30), bestMatchTemperature: 10)
        let hours = ForecastBlender.blendHourly(openMeteo: built.response, nwsHourly: [], now: built.start)
        for (i, hour) in hours.enumerated() {
            let day = i % 24
            let once = expected([.gfs: showery[day], .ecmwf: passing[day], .icon: 30], leadHours: Double(i))
            XCTAssertEqual(try XCTUnwrap(hour.precipitationProbability), once, accuracy: 1e-9, "hour \(i)")
            // Its temperature is still a model's of its own.
            XCTAssertEqual(hour.temperatureSpread ?? 0, 3, accuracy: 1e-9)
        }
    }

    func testAnIndependentBestMatchKeepsItsVote() throws {
        let own = column(showery).map { $0.map { min(100, $0 + 7) } }
        let built = reply(at: RainTestPlace.london, bestMatch: own, ecmwf: column(showery), gfs: column(passing), icon: steady(30))
        let hours = ForecastBlender.blendHourly(openMeteo: built.response, nwsHourly: [], now: built.start)
        for (i, hour) in hours.enumerated() {
            let day = i % 24
            let all = expected([.bestMatch: min(100, showery[day] + 7), .ecmwf: showery[day], .gfs: passing[day], .icon: 30],
                               leadHours: Double(i))
            XCTAssertEqual(try XCTUnwrap(hour.precipitationProbability), all, accuracy: 1e-9, "hour \(i)")
        }
    }

    func testEuropeBlendDropsTheVoteHourByHour() throws {
        let icon = column(showery, days: 3), ecmwf = column(passing, days: 3)
        var bestMatch = icon
        for hour in 36..<39 { bestMatch[hour] = 99 }
        for hour in 39..<72 { bestMatch[hour] = ecmwf[hour] }
        let built = reply(at: RainTestPlace.paris, days: 3, bestMatch: bestMatch, ecmwf: ecmwf, gfs: steady(2, hours: 72), icon: icon)
        let hours = ForecastBlender.blendHourly(openMeteo: built.response, nwsHourly: [], now: built.start)
        XCTAssertEqual(hours.count, 72)
        for (i, hour) in hours.enumerated() {
            let day = i % 24
            var voters: [ForecastModel: Double] = [.ecmwf: passing[day], .gfs: 2, .icon: showery[day]]
            if (36..<39).contains(i) { voters[.bestMatch] = 99 }
            XCTAssertEqual(try XCTUnwrap(hour.precipitationProbability), expected(voters, leadHours: Double(i)),
                           accuracy: 1e-9, "hour \(i)")
        }
    }

    // MARK: The daily blend

    /// A model's chance for a day is the peak of its hours from 6 AM to midnight: the ones ending at 7, 8 …
    /// and at midnight, which is the next day's first row.
    private func peak(_ day: [Double]) -> Double { ((7...23).map { day[$0] } + [day[0]]).max()! }

    func testDailyChanceCountsTheTwinOnce() throws {
        var built = reply(at: RainTestPlace.anchorage, days: 3, bestMatch: column(showery, days: 3),
                          ecmwf: column(showery, days: 3), gfs: column(passing, days: 3), icon: steady(30, hours: 72))
        built.addDays(2, models: [.bestMatch, .ecmwf, .gfs, .icon])
        let days = ForecastBlender.blendDaily(openMeteo: built.response, nwsPeriods: [], timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(days.count, 2)
        // Daily weights: best_match 2, ECMWF 1.5, GFS and ICON 1.
        let once = (peak(showery) * 1.5 + peak(passing) + 30) / 3.5
        let twice = (peak(showery) * 3.5 + peak(passing) + 30) / 5.5
        XCTAssertNotEqual(once, twice, accuracy: 0.5)
        for day in days {
            XCTAssertEqual(try XCTUnwrap(day.precipitationProbability), once, accuracy: 1e-9)
        }
    }

    func testDailyChanceKeepsAnIndependentBestMatch() throws {
        let own = column(showery, days: 3).map { $0.map { min(100, $0 + 7) } }
        var built = reply(at: RainTestPlace.london, days: 3, bestMatch: own, ecmwf: column(showery, days: 3),
                          gfs: column(passing, days: 3), icon: steady(30, hours: 72))
        built.addDays(2, models: [.bestMatch, .ecmwf, .gfs, .icon])
        let days = ForecastBlender.blendDaily(openMeteo: built.response, nwsPeriods: [], timeZone: TimeZone(identifier: "UTC")!)
        let all = ((peak(showery) + 7) * 2 + peak(showery) * 1.5 + peak(passing) + 30) / 5.5
        XCTAssertEqual(try XCTUnwrap(days.first?.precipitationProbability), all, accuracy: 1e-9)
    }

    /// Past the hours the reply holds, a day's chance is Open-Meteo's own daily maximum. The twin is known
    /// from the hours, and the same number is still counted once.
    func testDailyMaximumBeyondTheHoursIsCountedOnceToo() throws {
        var built = reply(at: RainTestPlace.anchorage, bestMatch: column(showery), ecmwf: column(showery),
                          gfs: column(passing), icon: steady(30))
        built.addDays(3, models: [.bestMatch, .ecmwf, .gfs, .icon])
        built.setDaily("precipitation_probability_max", .bestMatch, [80, 80, 70])
        built.setDaily("precipitation_probability_max", .ecmwf, [80, 80, 70])
        built.setDaily("precipitation_probability_max", .gfs, [85, 85, 20])
        built.setDaily("precipitation_probability_max", .icon, [30, 30, 40])
        let days = ForecastBlender.blendDaily(openMeteo: built.response, nwsPeriods: [], timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(try XCTUnwrap(days[2].precipitationProbability), (70 * 1.5 + 20 + 40) / 3.5, accuracy: 1e-9)
    }

    // MARK: The learner

    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    /// Four days of eight hourly forecasts an hour ahead, three of them wet each day.
    private func learnerRows(_ chances: (Int) -> [VerificationSource: Double]) -> [VerifiedRecord] {
        var rows: [VerifiedRecord] = []
        for day in 0..<4 {
            for hour in 0..<8 {
                let index = day * 8 + hour
                let valid = now.addingTimeInterval(-Double(3 - day) * 86400 - Double(8 - hour) * 3600)
                rows.append(rainRecord(valid: valid, lead: 1, chances: chances(index), wet: hour < 3))
            }
        }
        return rows
    }

    private func varied(_ index: Int) -> Double { showery[index % 24] }
    private func other(_ index: Int) -> Double { passing[index % 24] }

    func testTwinIsWhicheverModelBestMatchRepeats() {
        let gfs = learnerRows { [.nws: 30, .ecmwf: self.other($0), .icon: 35, .gfs: self.varied($0), .bestMatch: self.varied($0)] }
        XCTAssertEqual(PopWeightLearner.bestMatchTwin(gfs), .gfs)
        let ecmwf = learnerRows { [.nws: 30, .ecmwf: self.varied($0), .icon: 35, .gfs: self.other($0), .bestMatch: self.varied($0)] }
        XCTAssertEqual(PopWeightLearner.bestMatchTwin(ecmwf), .ecmwf)
        let icon = learnerRows { [.nws: 30, .ecmwf: 35, .icon: self.varied($0), .gfs: self.other($0), .bestMatch: self.varied($0)] }
        XCTAssertEqual(PopWeightLearner.bestMatchTwin(icon), .icon)
        let own = learnerRows { [.nws: 30, .ecmwf: self.other($0), .icon: 35, .gfs: 32, .bestMatch: self.varied($0) + 7] }
        XCTAssertNil(PopWeightLearner.bestMatchTwin(own))
        for (rows, independent) in [(gfs, false), (ecmwf, false), (icon, false), (own, true)] {
            XCTAssertEqual(PopWeightLearner.bestMatchIsIndependentVoter(rows), independent)
        }
        XCTAssertEqual(PopWeightLearner.bestMatchTwin([VerifiedRecord]()), .gfs, "nothing to hold it against: the old stand-in")
    }

    /// The old test asked only whether best_match was GFS. In Alaska it isn't, so ECMWF's number voted
    /// twice, each time with a learned weight.
    func testAlaskaProposalHasNoVoteForBestMatch() {
        let rows = learnerRows { [.nws: 30, .ecmwf: self.varied($0), .icon: 35, .gfs: self.other($0), .bestMatch: self.varied($0)] }
        let proposal = PopWeightLearner.proposal(records: rows, now: now)
        let near = proposal[.h0to6]
        XCTAssertNotNil(near?[.ecmwf])
        XCTAssertNotNil(near?[.gfs])
        XCTAssertNotNil(near?[.icon])
        XCTAssertNotNil(near?[.nws])
        XCTAssertNil(near?[.bestMatch])

        let own = learnerRows { [.nws: 30, .ecmwf: self.other($0), .icon: 35, .gfs: 32, .bestMatch: self.varied($0) + 7] }
        XCTAssertNotNil(PopWeightLearner.proposal(records: own, now: now)[.h0to6]?[.bestMatch])
    }

    func testRepeatingIsJudgedOnTheHoursBothHave() {
        func rows(differing: Int) -> [VerifiedRecord] {
            (0..<100).map { i in
                let valid = now.addingTimeInterval(-Double(i + 1) * 3600)
                let chance = showery[i % 24]
                return rainRecord(valid: valid, lead: 1,
                                  chances: [.ecmwf: chance, .gfs: passing[i % 24], .bestMatch: i < differing ? chance + 3 : chance],
                                  wet: i % 4 == 0)
            }
        }
        XCTAssertEqual(PopWeightConfig.independentBestMatchShare, 0.03)
        XCTAssertEqual(PopWeightLearner.bestMatchTwin(rows(differing: 0)), .ecmwf)
        XCTAssertEqual(PopWeightLearner.bestMatchTwin(rows(differing: 3)), .ecmwf, "three hours in a hundred apart is still a copy")
        XCTAssertNil(PopWeightLearner.bestMatchTwin(rows(differing: 4)))

        // Chances are held to 0…100 before they are compared, and a chance that isn't a number is not counted.
        var counts: [VerificationSource: PopWeightLearner.TwinCount] = [:]
        PopWeightLearner.count(rainRecord(valid: now, lead: 1, chances: [.ecmwf: 100, .bestMatch: 120, .icon: -5], wet: true),
                               into: &counts)
        XCTAssertEqual(counts[.ecmwf], PopWeightLearner.TwinCount(both: 1, differ: 0))
        XCTAssertEqual(counts[.icon], PopWeightLearner.TwinCount(both: 1, differ: 1))
        XCTAssertNil(counts[.gfs])
        var dirty = rainRecord(valid: now, lead: 1, chances: [.ecmwf: 40, .bestMatch: 40], wet: true)
        dirty.r.f[VerificationSource.bestMatch.rawValue]?.pop = .nan
        PopWeightLearner.count(dirty, into: &counts)
        XCTAssertEqual(counts[.ecmwf]?.both, 1)
    }

    /// The model best_match repeats can borrow best_match's number in an hour where it has none of its own.
    /// No other model can: in Alaska a missing GFS chance is not ECMWF's.
    func testOnlyTheTwinBorrowsBestMatchsNumber() {
        // ECMWF has its own chance in one row of four: 8 rows, too few to vote. With the borrowed ones it has all 32.
        let thin = learnerRows { index in
            var chances: [VerificationSource: Double] = [.nws: 30, .icon: 35, .gfs: self.other(index), .bestMatch: self.varied(index)]
            if index % 4 == 0 { chances[.ecmwf] = self.varied(index) }
            return chances
        }
        XCTAssertEqual(PopWeightLearner.bestMatchTwin(thin), .ecmwf)
        let filled = PopWeightLearner.proposal(records: thin, now: now)[.h0to6]
        XCTAssertNotNil(filled?[.ecmwf])
        XCTAssertNil(filled?[.bestMatch])

        // GFS has a chance in one row of four: too few to vote, and best_match's are not lent to it.
        let sparse = learnerRows { index in
            var chances: [VerificationSource: Double] = [.nws: 30, .icon: 35, .ecmwf: self.varied(index), .bestMatch: self.varied(index)]
            if index % 4 == 0 { chances[.gfs] = self.other(index) }
            return chances
        }
        XCTAssertEqual(PopWeightLearner.bestMatchTwin(sparse), .ecmwf)
        let unfilled = PopWeightLearner.proposal(records: sparse, now: now)[.h0to6]
        XCTAssertNotNil(unfilled?[.ecmwf])
        XCTAssertNil(unfilled?[.gfs])

        // Before gfs_seamless was stored, best_match was the only NOAA chance: it still stands in for GFS.
        let legacy = learnerRows { [.nws: 30, .icon: 35, .ecmwf: self.other($0), .bestMatch: self.varied($0)] }
        XCTAssertEqual(PopWeightLearner.bestMatchTwin(legacy), .gfs)
        let stoodIn = PopWeightLearner.proposal(records: legacy, now: now)[.h0to6]
        XCTAssertNotNil(stoodIn?[.gfs])
        XCTAssertNil(stoodIn?[.bestMatch])
    }

    // MARK: The replay

    /// Two days of hourly forecasts an hour ahead for an Alaska key: too few for any learned weight, so
    /// the replayed chance is the fixed-weight blend. ECMWF, and best_match with it, is the poor forecaster.
    func testReplayCountsTheRepeatedChanceOnce() {
        let start = SyntheticReply.midnight
        var records: [VerifiedRecord] = []
        var once: [Double] = [], twice: [Double] = [], outcomes: [Bool] = []
        for i in 0..<48 {
            let wet = i % 3 == 0
            let poor = wet ? 20.0 + Double(i % 5) : 70.0 + Double(i % 7)
            let good = wet ? 85.0 : 10.0
            records.append(rainRecord(valid: start.addingTimeInterval(Double(i + 1) * 3600), lead: 1,
                                      chances: [.bestMatch: poor, .ecmwf: poor, .gfs: good, .icon: good], wet: wet))
            once.append(expected([.ecmwf: poor, .gfs: good, .icon: good], leadHours: 1))
            twice.append(expected([.bestMatch: poor, .ecmwf: poor, .gfs: good, .icon: good], leadHours: 1))
            outcomes.append(wet)
        }
        func brier(_ chances: [Double]) -> Double {
            zip(chances, outcomes).map { chance, wet in pow(chance / 100 - (wet ? 1 : 0), 2) }.reduce(0, +) / Double(chances.count)
        }
        // The first two forecasts are issued before any hour has been checked, and nothing is known of best_match yet.
        let walked = Array(twice.prefix(2)) + Array(once.dropFirst(2))
        let summary = ForecastReplay.evaluate(records)
        XCTAssertEqual(summary.rainPairs, 48)
        XCTAssertEqual(summary.newBrier, brier(walked), accuracy: 1e-12)
        XCTAssertEqual(summary.oldBrier, brier(walked), accuracy: 1e-12, "both policies blend the chance the same way")
        XCTAssertLessThan(brier(once), brier(twice) - 0.05, "the case must tell the two apart")
    }
}
