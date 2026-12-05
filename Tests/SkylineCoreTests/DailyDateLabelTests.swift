import Foundation
import XCTest
@testable import SkylineCore

/// Calendar dates on the daily forecast. Process default zone is a foreign city; every assertion passes an explicit zone and locale.
final class DailyDateLabelTests: XCTestCase {
    private final class FailureList: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func add(_ value: String) {
            lock.lock()
            values.append(value)
            lock.unlock()
        }
        var all: [String] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }

    private let enUS = Locale(identifier: "en_US")
    private let enGB = Locale(identifier: "en_GB")
    private let newYork = TimeZone(identifier: "America/New_York")!

    private func withForeignDefault(_ body: () -> Void) {
        let previous = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo")!
        defer { NSTimeZone.default = previous }
        XCTAssertEqual(NSTimeZone.default.identifier, "Asia/Tokyo")
        body()
    }

    private func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ timeZone: TimeZone) -> Date {
        gregorian(timeZone).date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// Saturday 6 December 2025, 8 PM in New York — already Sunday 7 December in Tokyo.
    func testCityTimeZoneNotProcessDefault() {
        withForeignDefault {
            XCTAssertNotEqual(NSTimeZone.default.identifier, newYork.identifier)
            let evening = date(2025, 12, 6, 20, 0, newYork)
            let now = date(2025, 12, 1, 12, 0, newYork)
            let label = DailyDateLabel.label(day: evening, now: now, timeZone: newYork, locale: enUS)
            XCTAssertFalse(label.isToday)
            XCTAssertEqual(label.weekdayTitle, "Sat")
            XCTAssertEqual(label.dateLine, "Dec 6")
            XCTAssertEqual(label.accessibility, "Saturday, December 6")

            let start = gregorian(newYork).startOfDay(for: evening)
            let row = DailyDateLabel.label(day: start, now: now, timeZone: newYork, locale: enUS)
            XCTAssertEqual(row.weekdayTitle, "Sat")
            XCTAssertEqual(row.dateLine, "Dec 6")

            let tokyo = TimeZone(identifier: "Asia/Tokyo")!
            let asProcessZone = DailyDateLabel.label(day: evening, now: now, timeZone: tokyo, locale: enUS)
            XCTAssertEqual(asProcessZone.weekdayTitle, "Sun")
            XCTAssertEqual(asProcessZone.dateLine, "Dec 7")
        }
    }

    func testTodayIsCivilDateAndNextDayIsNotTomorrow() {
        withForeignDefault {
            let now = date(2025, 12, 6, 15, 0, newYork)
            let calendar = gregorian(newYork)
            let today = calendar.startOfDay(for: now)
            let label = DailyDateLabel.label(day: today, now: now, timeZone: newYork, locale: enUS)
            XCTAssertTrue(label.isToday)
            XCTAssertEqual(label.weekdayTitle, "Today")
            XCTAssertEqual(label.dateLine, "Dec 6")
            XCTAssertEqual(label.accessibility, "Today, Saturday, December 6")
            XCTAssertTrue(label.accessibility.hasPrefix("Today, "))

            let next = calendar.date(byAdding: .day, value: 1, to: today)!
            let following = DailyDateLabel.label(day: next, now: now, timeZone: newYork, locale: enUS)
            XCTAssertFalse(following.isToday)
            XCTAssertEqual(following.weekdayTitle, "Sun")
            XCTAssertNotEqual(following.weekdayTitle, "Tomorrow")
            XCTAssertEqual(following.dateLine, "Dec 7")
            XCTAssertEqual(following.accessibility, "Sunday, December 7")
            XCTAssertFalse(following.accessibility.contains("Tomorrow"))
        }
    }

    /// 1:01 AM in the city: yesterday can still be `daily.first`, and it is not today. The real civil day is.
    func testStaleFirstRowAfterMidnightIsNotToday() {
        withForeignDefault {
            XCTAssertEqual(NSTimeZone.default.identifier, "Asia/Tokyo")
            let now = date(2026, 10, 12, 1, 1, newYork)
            let calendar = gregorian(newYork)
            let today = calendar.startOfDay(for: now)
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
            XCTAssertEqual(calendar.component(.day, from: yesterday), 11)
            XCTAssertEqual(calendar.component(.day, from: today), 12)
            XCTAssertFalse(DailyDateLabel.isToday(day: yesterday, now: now, timeZone: newYork))
            XCTAssertTrue(DailyDateLabel.isToday(day: today, now: now, timeZone: newYork))
            let stale = DailyDateLabel.label(day: yesterday, now: now, timeZone: newYork, locale: enUS)
            let current = DailyDateLabel.label(day: today, now: now, timeZone: newYork, locale: enUS)
            XCTAssertEqual(stale.isToday, DailyDateLabel.isToday(day: yesterday, now: now, timeZone: newYork))
            XCTAssertEqual(current.isToday, DailyDateLabel.isToday(day: today, now: now, timeZone: newYork))
            XCTAssertFalse(stale.isToday)
            XCTAssertNotEqual(stale.weekdayTitle, "Today")
            XCTAssertTrue(current.isToday)
            XCTAssertEqual(current.weekdayTitle, "Today")
        }
    }

    func testDSTStartOfDayKeepsCivilDate() {
        withForeignDefault {
            let santiago = TimeZone(identifier: "America/Santiago")!
            // Same wire instant as DSTDailyDateTests.testMidnightTransitionZoneOneEntryPerDay (Sep 6, startOfDay 01:00).
            let sep6 = OpenMeteoResponse.localDailyDate(unixTime: 1_788_667_200, utcOffsetSeconds: -14_400, timeZone: santiago)
            let santiagoCalendar = gregorian(santiago)
            XCTAssertEqual(santiagoCalendar.component(.hour, from: sep6), 1)
            XCTAssertEqual(santiagoCalendar.component(.day, from: sep6), 6)
            XCTAssertEqual(santiagoCalendar.component(.month, from: sep6), 9)
            let santiagoLabel = DailyDateLabel.label(day: sep6, now: sep6, timeZone: santiago, locale: enUS)
            XCTAssertTrue(santiagoLabel.isToday)
            XCTAssertEqual(santiagoLabel.dateLine, "Sep 6")
            XCTAssertFalse(santiagoLabel.dateLine.contains("5"))
            XCTAssertTrue(santiagoLabel.accessibility.contains("September 6"))
            XCTAssertFalse(santiagoLabel.accessibility.contains("September 5"))

            // NYC spring-forward: Mar 9 lands at 01:00 EDT on the wire; the stored day is Mar 9, not Mar 8.
            let spring = OpenMeteoResponse.localDailyDate(unixTime: 1_773_032_400, utcOffsetSeconds: -18_000, timeZone: newYork)
            let springLabel = DailyDateLabel.label(day: spring, now: spring, timeZone: newYork, locale: enUS)
            XCTAssertEqual(gregorian(newYork).component(.day, from: spring), 9)
            XCTAssertEqual(gregorian(newYork).component(.month, from: spring), 3)
            XCTAssertEqual(springLabel.dateLine, "Mar 9")
            XCTAssertTrue(springLabel.accessibility.contains("March 9"))
            XCTAssertFalse(springLabel.dateLine.contains("8"))

            // NYC fall-back: wire time 1_793_592_000 is Nov 1 23:00 EST; the corrected daily instant is Nov 2.
            let rawFall = Date(timeIntervalSince1970: 1_793_592_000)
            XCTAssertEqual(gregorian(newYork).component(.day, from: rawFall), 1)
            XCTAssertEqual(gregorian(newYork).component(.hour, from: rawFall), 23)
            let fall = OpenMeteoResponse.localDailyDate(unixTime: 1_793_592_000, utcOffsetSeconds: -14_400, timeZone: newYork)
            let fallLabel = DailyDateLabel.label(day: fall, now: fall, timeZone: newYork, locale: enUS)
            XCTAssertEqual(gregorian(newYork).component(.day, from: fall), 2)
            XCTAssertEqual(gregorian(newYork).component(.month, from: fall), 11)
            XCTAssertEqual(fallLabel.dateLine, "Nov 2")
            XCTAssertTrue(fallLabel.accessibility.contains("November 2"))
            XCTAssertFalse(fallLabel.accessibility.contains("November 1"))
        }
    }

    /// 11:30 PM in New York on 6 Dec 2026: Auckland is the afternoon of the 7th, Sint Maarten is just after midnight on the 7th.
    func testDateLineFollowsCityWhenTheMacEveningIsTheNextCivilDayAhead() {
        withForeignDefault {
            let now = date(2026, 12, 6, 23, 30, newYork)
            let auckland = TimeZone(identifier: "Pacific/Auckland")!
            let maarten = TimeZone(identifier: "America/Lower_Princes")!

            let nycCalendar = gregorian(newYork)
            let nycToday = nycCalendar.startOfDay(for: now)
            let nycTomorrow = nycCalendar.date(byAdding: .day, value: 1, to: nycToday)!
            let nycTodayLabel = DailyDateLabel.label(day: nycToday, now: now, timeZone: newYork, locale: enUS)
            let nycTomorrowLabel = DailyDateLabel.label(day: nycTomorrow, now: now, timeZone: newYork, locale: enUS)
            XCTAssertTrue(nycTodayLabel.isToday)
            XCTAssertEqual(nycTodayLabel.dateLine, "Dec 6")
            XCTAssertEqual(nycTodayLabel.weekdayTitle, "Today")
            XCTAssertFalse(nycTomorrowLabel.isToday)
            XCTAssertEqual(nycTomorrowLabel.dateLine, "Dec 7")
            XCTAssertNotEqual(nycTomorrowLabel.weekdayTitle, "Tomorrow")

            let aucklandCalendar = gregorian(auckland)
            XCTAssertEqual(aucklandCalendar.component(.day, from: now), 7)
            XCTAssertEqual(aucklandCalendar.component(.hour, from: now), 17)
            let aucklandToday = aucklandCalendar.startOfDay(for: now)
            // Midnight in Auckland is still the previous evening in Tokyo, the process default.
            XCTAssertEqual(gregorian(TimeZone(identifier: "Asia/Tokyo")!).component(.day, from: aucklandToday), 6)
            let aucklandLabel = DailyDateLabel.label(day: aucklandToday, now: now, timeZone: auckland, locale: enUS)
            XCTAssertTrue(aucklandLabel.isToday)
            XCTAssertEqual(aucklandLabel.weekdayTitle, "Today")
            XCTAssertEqual(aucklandLabel.dateLine, "Dec 7")
            XCTAssertFalse(aucklandLabel.dateLine.contains("6"))
            XCTAssertTrue(aucklandLabel.accessibility.hasPrefix("Today, "))
            XCTAssertTrue(aucklandLabel.accessibility.contains("December 7"))

            let maartenCalendar = gregorian(maarten)
            XCTAssertEqual(maartenCalendar.component(.day, from: now), 7)
            XCTAssertEqual(maartenCalendar.component(.hour, from: now), 0)
            XCTAssertEqual(maartenCalendar.component(.minute, from: now), 30)
            let maartenToday = maartenCalendar.startOfDay(for: now)
            let maartenYesterday = maartenCalendar.date(byAdding: .day, value: -1, to: maartenToday)!
            let maartenTodayLabel = DailyDateLabel.label(day: maartenToday, now: now, timeZone: maarten, locale: enUS)
            let maartenYesterdayLabel = DailyDateLabel.label(day: maartenYesterday, now: now, timeZone: maarten, locale: enUS)
            XCTAssertTrue(maartenTodayLabel.isToday)
            XCTAssertEqual(maartenTodayLabel.dateLine, "Dec 7")
            XCTAssertFalse(maartenYesterdayLabel.isToday)
            XCTAssertEqual(maartenYesterdayLabel.dateLine, "Dec 6")
        }
    }

    func testNewYearUsesNowsYearInTheCityZone() {
        withForeignDefault {
            let now = date(2026, 12, 31, 12, 0, newYork)
            let calendar = gregorian(newYork)
            let dec31 = calendar.startOfDay(for: now)
            let jan1 = calendar.date(byAdding: .day, value: 1, to: dec31)!
            let thisYear = DailyDateLabel.label(day: dec31, now: now, timeZone: newYork, locale: enUS)
            let nextYear = DailyDateLabel.label(day: jan1, now: now, timeZone: newYork, locale: enUS)
            XCTAssertTrue(thisYear.isToday)
            XCTAssertEqual(thisYear.dateLine, "Dec 31")
            XCTAssertFalse(thisYear.dateLine.contains("2026"))
            XCTAssertFalse(thisYear.dateLine.contains("2027"))
            XCTAssertEqual(thisYear.accessibility, "Today, Thursday, December 31")
            XCTAssertFalse(thisYear.accessibility.contains("2026"))
            XCTAssertFalse(nextYear.isToday)
            XCTAssertEqual(nextYear.weekdayTitle, "Fri")
            XCTAssertEqual(nextYear.dateLine, "Jan 1, 2027")
            XCTAssertEqual(nextYear.accessibility, "Friday, January 1, 2027")

            // A list that crosses New Year shows the year only on the January rows.
            for offset in -4...5 {
                let day = calendar.date(byAdding: .day, value: offset, to: dec31)!
                let label = DailyDateLabel.label(day: day, now: now, timeZone: newYork, locale: enUS)
                let year = calendar.component(.year, from: day)
                if year == 2026 {
                    XCTAssertFalse(label.dateLine.contains("2026"), label.dateLine)
                    XCTAssertFalse(label.dateLine.contains("2027"), label.dateLine)
                    XCTAssertFalse(label.accessibility.contains("2027"), label.accessibility)
                } else {
                    XCTAssertEqual(year, 2027)
                    XCTAssertTrue(label.dateLine.contains("2027"), label.dateLine)
                    XCTAssertTrue(label.accessibility.contains("2027"), label.accessibility)
                }
            }
        }
    }

    /// Auckland is already 1 Jan 2027 while New York is still 31 Dec 2026. The year follows each city's `now`.
    func testNewYearFollowsTheCityOfNow() {
        withForeignDefault {
            let now = date(2026, 12, 31, 6, 30, newYork)
            let auckland = TimeZone(identifier: "Pacific/Auckland")!
            let aucklandCalendar = gregorian(auckland)
            XCTAssertEqual(aucklandCalendar.component(.year, from: now), 2027)
            XCTAssertEqual(aucklandCalendar.component(.month, from: now), 1)
            XCTAssertEqual(aucklandCalendar.component(.day, from: now), 1)

            let aucklandJan1 = aucklandCalendar.startOfDay(for: now)
            let aucklandDec31 = aucklandCalendar.date(byAdding: .day, value: -1, to: aucklandJan1)!
            let aucklandToday = DailyDateLabel.label(day: aucklandJan1, now: now, timeZone: auckland, locale: enUS)
            let aucklandPrevious = DailyDateLabel.label(day: aucklandDec31, now: now, timeZone: auckland, locale: enUS)
            XCTAssertTrue(aucklandToday.isToday)
            XCTAssertEqual(aucklandToday.dateLine, "Jan 1")
            XCTAssertFalse(aucklandToday.dateLine.contains("2027"))
            XCTAssertFalse(aucklandToday.accessibility.contains("2027"))
            XCTAssertFalse(aucklandPrevious.isToday)
            XCTAssertEqual(aucklandPrevious.dateLine, "Dec 31, 2026")
            XCTAssertTrue(aucklandPrevious.accessibility.contains("2026"))

            let nycCalendar = gregorian(newYork)
            let nycDec31 = nycCalendar.startOfDay(for: now)
            let nycJan1 = nycCalendar.date(byAdding: .day, value: 1, to: nycDec31)!
            let nycToday = DailyDateLabel.label(day: nycDec31, now: now, timeZone: newYork, locale: enUS)
            let nycNext = DailyDateLabel.label(day: nycJan1, now: now, timeZone: newYork, locale: enUS)
            XCTAssertTrue(nycToday.isToday)
            XCTAssertEqual(nycToday.dateLine, "Dec 31")
            XCTAssertFalse(nycToday.accessibility.contains("2026"))
            XCTAssertEqual(nycNext.dateLine, "Jan 1, 2027")
            XCTAssertTrue(nycNext.accessibility.contains("2027"))
        }
    }

    func testBritishLocalePutsTheDayBeforeTheMonth() {
        withForeignDefault {
            let day = date(2025, 12, 6, 20, 0, newYork)
            let now = date(2025, 12, 1, 12, 0, newYork)
            let british = DailyDateLabel.label(day: day, now: now, timeZone: newYork, locale: enGB)
            XCTAssertEqual(british.dateLine, "6 Dec")
            XCTAssertTrue(british.dateLine.hasPrefix("6"))
            let american = DailyDateLabel.label(day: day, now: now, timeZone: newYork, locale: enUS)
            XCTAssertEqual(american.dateLine, "Dec 6")
            // Cache key includes locale: a later en_US format is not stuck on the en_GB pattern.
            let again = DailyDateLabel.label(day: day, now: now, timeZone: newYork, locale: enUS)
            XCTAssertEqual(again.dateLine, "Dec 6")
            XCTAssertEqual(DailyDateLabel.label(day: day, now: now, timeZone: newYork, locale: enGB).dateLine, "6 Dec")
        }
    }

    /// Same timestamps as Batch6FixupTests.testWidgetRollsForwardOvernight (1:01 AM Monday).
    func testWidgetOvernightMondayIsTodayNotTomorrow() {
        withForeignDefault {
            let fixtureNow = Date(timeIntervalSince1970: 1_791_725_400) // 09:30 ET Oct 11 2026
            let written = fixtureNow.addingTimeInterval(13.5 * 3600) // 11 PM Sunday
            let read = written.addingTimeInterval(2 * 3600 + 60) // 1:01 AM Monday
            let calendar = gregorian(newYork)
            XCTAssertEqual(calendar.component(.hour, from: read), 1)
            XCTAssertEqual(calendar.component(.minute, from: read), 1)
            let monday = calendar.startOfDay(for: read)
            let today = DailyDateLabel.label(day: monday, now: read, timeZone: newYork, locale: enUS)
            XCTAssertTrue(today.isToday)
            XCTAssertEqual(today.weekdayTitle, "Today")
            let tuesday = calendar.date(byAdding: .day, value: 1, to: monday)!
            let next = DailyDateLabel.label(day: tuesday, now: read, timeZone: newYork, locale: enUS)
            XCTAssertFalse(next.isToday)
            XCTAssertEqual(next.weekdayTitle, "Tue")
            XCTAssertNotEqual(next.weekdayTitle, "Tomorrow")
        }
    }

    func testFormatterCacheIsSafeAcrossThreads() {
        withForeignDefault {
            let day = date(2025, 12, 6, 20, 0, newYork)
            let now = date(2025, 12, 1, 12, 0, newYork)
            let zone = newYork
            let american = enUS
            let british = enGB
            let group = DispatchGroup()
            let failures = FailureList()
            for _ in 0..<8 {
                group.enter()
                DispatchQueue.global().async {
                    for _ in 0..<50 {
                        let us = DailyDateLabel.label(day: day, now: now, timeZone: zone, locale: american)
                        let gb = DailyDateLabel.label(day: day, now: now, timeZone: zone, locale: british)
                        if us.dateLine != "Dec 6" || us.weekdayTitle != "Sat" || gb.dateLine != "6 Dec" {
                            failures.add("us=\(us.dateLine)/\(us.weekdayTitle) gb=\(gb.dateLine)")
                        }
                    }
                    group.leave()
                }
            }
            XCTAssertEqual(group.wait(timeout: .now() + 15), .success)
            let found = failures.all
            XCTAssertTrue(found.isEmpty, found.joined(separator: "; "))
        }
    }
}
