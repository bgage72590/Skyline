import Foundation
import Testing
@testable import SkylineCore

/// The times people name, read before the question is matched to a forecast topic.
struct QuestionTimeTests {
    private let tz = TimeZone(identifier: "America/New_York")!
    private var cal: Calendar { ForecastGrounding.calendar(tz) }

    private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: 10))!
    }

    /// Tuesday December 22, 2026, 9:10 AM.
    private func read(_ q: String, last: Int = 6) -> QuestionTime.Reading {
        let now = at(2026, 12, 22)
        return QuestionTime.read(q, now: now, timeZone: tz, lastDay: cal.date(byAdding: .day, value: last, to: now))
    }

    @Test func holidaysBecomeTheDayTheyFallOn() {
        #expect(read("Will it rain on Christmas?").dayOffset == 3)
        #expect(read("Will it rain on Christmas?").question.contains("Friday"))
        #expect(read("What's the weather like on Christmas Eve?").dayOffset == 2)
        #expect(read("Christmas Eve plans").name == "Christmas Eve")
        #expect(read("are we getting a white xmas").dayOffset == 3)
        #expect(read("Is it going to be cold on New Year’s Eve?", last: 9).dayOffset == 9)
        #expect(!read("Is it going to be cold on New Year's Eve?", last: 9).isPastForecast)
        #expect(read("Is it going to be cold on New Year's Eve?").isPastForecast)
        #expect(read("Will it snow on Valentine's Day?").isPastForecast)
        // Decorations are not a date.
        #expect(read("Should I put up the Christmas lights today?").dayOffset == nil)
    }

    @Test func movingHolidaysFallOnTheRightDate() {
        func date(_ q: String, from now: Date) -> Date? {
            QuestionTime.read(q, now: now, timeZone: tz).dayOffset.flatMap { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: now)) }
        }
        let january = at(2026, 1, 2)
        #expect(date("Thanksgiving weather", from: january) == cal.startOfDay(for: at(2026, 11, 26)))
        #expect(date("black friday", from: january) == cal.startOfDay(for: at(2026, 11, 27)))
        #expect(date("easter", from: january) == cal.startOfDay(for: at(2026, 4, 5)))
        #expect(date("easter sunday brunch", from: january) == cal.startOfDay(for: at(2026, 4, 5)))
        #expect(date("easter", from: at(2027, 1, 2)) == cal.startOfDay(for: at(2027, 3, 28)))
        #expect(date("memorial day", from: january) == cal.startOfDay(for: at(2026, 5, 25)))
        #expect(date("labor day", from: january) == cal.startOfDay(for: at(2026, 9, 7)))
        #expect(date("mother's day", from: january) == cal.startOfDay(for: at(2026, 5, 10)))
        #expect(date("july 4th", from: january) == cal.startOfDay(for: at(2026, 7, 4)))
        #expect(QuestionTime.holiday(on: at(2026, 12, 25), timeZone: tz) == "Christmas Day")
        #expect(QuestionTime.holiday(on: at(2026, 12, 23), timeZone: tz) == nil)
    }

    @Test func datesAndDayCounts() {
        #expect(read("weather on the 24th").dayOffset == 2)
        #expect(read("weather on Dec 24").name == "December 24")
        #expect(read("weather on december 26th").dayOffset == 4)
        #expect(read("rain on 12/27?").dayOffset == 5)
        #expect(read("what about the day after tomorrow").dayOffset == 2)
        #expect(read("how cold in 3 days").dayOffset == 3)
        #expect(read("will it rain tomorrow?").dayOffset == nil)
        #expect(read("will it rain tomorrow?").question == "will it rain tomorrow?")
    }

    @Test func partsOfTheDayBecomeClockTimes() {
        #expect(read("Can the kids play outside after school?").question.contains("at 3 pm"))
        #expect(read("What will the temperature be at noon?").question.contains("at 12 pm"))
        #expect(read("What should I wear to dinner tomorrow night?").question.contains("at 6 pm"))
        #expect(read("Will it rain Thursday night?").question.contains("thursday evening"))
        #expect(read("Will it rain in 2 hours?").question.contains("today at 11 am"))
        #expect(QuestionTime.read("rain in 3 hours?", now: at(2026, 12, 22, 22), timeZone: tz).question.contains("tomorrow at 1 am"))
        #expect(read("Is it raining right now?").isNow)
        #expect(!read("Do you know if it will snow?").isNow)
        #expect(read("Did it rain last night?").isHistory)
    }
}
