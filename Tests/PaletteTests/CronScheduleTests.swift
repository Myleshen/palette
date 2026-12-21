import XCTest
@testable import PaletteCore

final class CronScheduleTests: XCTestCase {
    private func calendar(_ identifier: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private func date(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0,
        calendar: Calendar
    ) -> Date {
        calendar.date(from: DateComponents(
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: second
        ))!
    }

    func testParsesRangesListsAndSteps() throws {
        let schedule = try CronSchedule.parse("*/15 9-17 * * 1-5")
        XCTAssertEqual(schedule.minutes, [0, 15, 30, 45])
        XCTAssertEqual(schedule.hours, Set(9...17))
        XCTAssertEqual(schedule.daysOfWeek, Set(1...5))
        XCTAssertEqual(schedule.daysOfMonth, Set(1...31))
        XCTAssertEqual(schedule.months, Set(1...12))

        let lists = try CronSchedule.parse("0,30 8,20 1,15 * *")
        XCTAssertEqual(lists.minutes, [0, 30])
        XCTAssertEqual(lists.hours, [8, 20])
        XCTAssertEqual(lists.daysOfMonth, [1, 15])

        let rangedStep = try CronSchedule.parse("5-20/5 0 * * *")
        XCTAssertEqual(rangedStep.minutes, [5, 10, 15, 20])

        let startStep = try CronSchedule.parse("0/20 0 * * *")
        XCTAssertEqual(startStep.minutes, [0, 20, 40])
    }

    func testMonthAndWeekdayNames() throws {
        let schedule = try CronSchedule.parse("30 8 * jan-mar mon,wed")
        XCTAssertEqual(schedule.months, [1, 2, 3])
        XCTAssertEqual(schedule.daysOfWeek, [1, 3])

        let named = try CronSchedule.parse("0 0 * DEC sun")
        XCTAssertEqual(named.months, [12])
        XCTAssertEqual(named.daysOfWeek, [0])
        let cal = calendar()
        // 2024-12-01 was a Sunday.
        XCTAssertTrue(named.matches(date(2024, 12, 1, 0, 0, calendar: cal), calendar: cal))
        XCTAssertFalse(named.matches(date(2024, 12, 2, 0, 0, calendar: cal), calendar: cal))
    }

    func testSundayZeroAndSevenAreEquivalent() throws {
        let zero = try CronSchedule.parse("0 0 * * 0")
        let seven = try CronSchedule.parse("0 0 * * 7")
        XCTAssertEqual(zero.daysOfWeek, [0])
        XCTAssertEqual(seven.daysOfWeek, [0])
        let cal = calendar()
        let sunday = date(2024, 9, 1, 0, 0, calendar: cal)
        let monday = date(2024, 9, 2, 0, 0, calendar: cal)
        XCTAssertTrue(zero.matches(sunday, calendar: cal))
        XCTAssertTrue(seven.matches(sunday, calendar: cal))
        XCTAssertFalse(seven.matches(monday, calendar: cal))
    }

    func testDayOfMonthOrDayOfWeekSemantics() throws {
        let both = try CronSchedule.parse("0 9 13 * 5")
        let cal = calendar()
        // Friday the 6th: day-of-week matches, day-of-month does not.
        XCTAssertTrue(both.matches(date(2024, 9, 6, 9, 0, calendar: cal), calendar: cal))
        // Sunday the 13th: day-of-month matches, day-of-week does not.
        XCTAssertTrue(both.matches(date(2024, 10, 13, 9, 0, calendar: cal), calendar: cal))
        // Monday the 14th: neither matches.
        XCTAssertFalse(both.matches(date(2024, 10, 14, 9, 0, calendar: cal), calendar: cal))

        let domOnly = try CronSchedule.parse("0 9 13 * *")
        XCTAssertTrue(domOnly.matches(date(2024, 10, 13, 9, 0, calendar: cal), calendar: cal))
        XCTAssertFalse(domOnly.matches(date(2024, 9, 6, 9, 0, calendar: cal), calendar: cal))

        let dowOnly = try CronSchedule.parse("0 9 * * 5")
        XCTAssertTrue(dowOnly.matches(date(2024, 9, 6, 9, 0, calendar: cal), calendar: cal))
        XCTAssertFalse(dowOnly.matches(date(2024, 10, 13, 9, 0, calendar: cal), calendar: cal))
    }

    func testInvalidSchedulesThrow() {
        let invalid = [
            "",
            "* * * *",
            "* * * * * *",
            "60 * * * *",
            "* 24 * * *",
            "* * 0 * *",
            "* * 32 * *",
            "* * * 0 *",
            "* * * 13 *",
            "* * * * 8",
            "*/0 * * * *",
            "5-2 * * * *",
            "a * * * *",
            "1,,2 * * * *",
            "0 0 * * mon-fri/0",
            "0 0 * * mon-sun",
        ]
        for raw in invalid {
            XCTAssertThrowsError(try CronSchedule.parse(raw), "expected “\(raw)” to be invalid")
        }
    }

    func testNextAndLatestOccurrenceBoundaries() throws {
        let cal = calendar()
        let schedule = try CronSchedule.parse("0 9 * * *")
        let before = date(2024, 1, 1, 8, 59, calendar: cal)
        let at = date(2024, 1, 1, 9, 0, calendar: cal)
        XCTAssertEqual(schedule.nextOccurrence(after: before, calendar: cal), at)
        XCTAssertEqual(
            schedule.nextOccurrence(after: at, calendar: cal),
            date(2024, 1, 2, 9, 0, calendar: cal)
        )
        XCTAssertEqual(schedule.latestOccurrence(atOrBefore: at, calendar: cal), at)
        XCTAssertEqual(
            schedule.latestOccurrence(atOrBefore: before, calendar: cal),
            date(2023, 12, 31, 9, 0, calendar: cal)
        )

        let everyMinute = try CronSchedule.parse("* * * * *")
        let withSeconds = date(2024, 1, 1, 10, 0, 30, calendar: cal)
        XCTAssertEqual(
            everyMinute.nextOccurrence(after: withSeconds, calendar: cal),
            date(2024, 1, 1, 10, 1, calendar: cal)
        )
        XCTAssertEqual(
            everyMinute.nextOccurrence(after: at, calendar: cal),
            date(2024, 1, 1, 9, 1, calendar: cal)
        )
        XCTAssertEqual(
            everyMinute.latestOccurrence(atOrBefore: at, calendar: cal),
            at
        )
        XCTAssertEqual(
            everyMinute.latestOccurrence(atOrBefore: date(2024, 1, 1, 9, 0, 59, calendar: cal), calendar: cal),
            at
        )

        let yearly = try CronSchedule.parse("0 0 1 1 *")
        XCTAssertEqual(
            yearly.nextOccurrence(after: date(2024, 6, 1, calendar: cal), calendar: cal),
            date(2025, 1, 1, calendar: cal)
        )
        XCTAssertEqual(
            yearly.latestOccurrence(atOrBefore: date(2024, 6, 1, calendar: cal), calendar: cal),
            date(2024, 1, 1, calendar: cal)
        )

        let leap = try CronSchedule.parse("0 0 29 2 *")
        XCTAssertEqual(
            leap.nextOccurrence(after: date(2024, 3, 1, calendar: cal), calendar: cal),
            date(2028, 2, 29, calendar: cal)
        )
    }

    func testDSTSpringForwardSkipsNonexistentTime() throws {
        let cal = calendar("America/New_York")
        let schedule = try CronSchedule.parse("30 2 * * *")
        // 2024-03-10 02:30 does not exist in New York; the previous and next
        // occurrences are the surrounding days' 02:30.
        let noon = date(2024, 3, 10, 12, 0, calendar: cal)
        let latest = try XCTUnwrap(schedule.latestOccurrence(atOrBefore: noon, calendar: cal))
        let latestParts = cal.dateComponents([.year, .month, .day, .hour, .minute], from: latest)
        XCTAssertEqual(latestParts.day, 9)
        XCTAssertEqual(latestParts.hour, 2)
        XCTAssertEqual(latestParts.minute, 30)

        let next = try XCTUnwrap(schedule.nextOccurrence(after: date(2024, 3, 9, 2, 30, calendar: cal), calendar: cal))
        let nextParts = cal.dateComponents([.year, .month, .day, .hour, .minute], from: next)
        XCTAssertEqual(nextParts.day, 11)
        XCTAssertEqual(nextParts.hour, 2)
        XCTAssertEqual(nextParts.minute, 30)

        let morning = try CronSchedule.parse("0 9 * * *")
        let nextMorning = try XCTUnwrap(
            morning.nextOccurrence(after: date(2024, 3, 9, 9, 1, calendar: cal), calendar: cal)
        )
        let morningParts = cal.dateComponents([.day, .hour, .minute], from: nextMorning)
        XCTAssertEqual(morningParts.day, 10)
        XCTAssertEqual(morningParts.hour, 9)
    }

    func testDSTFallBackFiresWallClockTimeOnce() throws {
        let cal = calendar("America/New_York")
        let schedule = try CronSchedule.parse("30 1 * * *")
        let noon = date(2024, 11, 3, 12, 0, calendar: cal)
        let latest = try XCTUnwrap(schedule.latestOccurrence(atOrBefore: noon, calendar: cal))
        let parts = cal.dateComponents([.year, .month, .day, .hour, .minute], from: latest)
        XCTAssertEqual(parts.day, 3)
        XCTAssertEqual(parts.hour, 1)
        XCTAssertEqual(parts.minute, 30)

        // A second wall-clock 01:30 during the repeated hour is not generated
        // again; the next occurrence is the next day.
        let next = try XCTUnwrap(schedule.nextOccurrence(after: latest.addingTimeInterval(1), calendar: cal))
        let nextParts = cal.dateComponents([.day, .hour, .minute], from: next)
        XCTAssertEqual(nextParts.day, 4)
        XCTAssertEqual(nextParts.hour, 1)
        XCTAssertEqual(nextParts.minute, 30)
    }
}
