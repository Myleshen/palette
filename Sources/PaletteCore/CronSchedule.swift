import Foundation

/// A five-field cron schedule: minute, hour, day-of-month, month, day-of-week.
///
/// Supports `*`, lists, ranges, steps and English month/weekday names. Day of
/// week accepts 0 or 7 for Sunday. Day-of-month and day-of-week follow the
/// standard cron OR rule when both are restricted.
public struct CronSchedule: Equatable, Sendable {
    public let raw: String
    public let minutes: Set<Int>
    public let hours: Set<Int>
    public let daysOfMonth: Set<Int>
    public let months: Set<Int>
    public let daysOfWeek: Set<Int>
    public let dayOfMonthRestricted: Bool
    public let dayOfWeekRestricted: Bool

    private let sortedMinutes: [Int]
    private let sortedHours: [Int]
    private let sortedDaysOfWeek: [Int]

    /// Nine years covers the 8-year gap around a non-leap century such as 2100.
    private static let maxSearchDays = 366 * 9

    private static let monthNames: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]

    private static let weekdayNames: [String: Int] = [
        "sun": 0, "mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6,
    ]

    public enum ParseError: Error, LocalizedError, Equatable, Sendable {
        case fieldCount(Int)
        case invalidField(field: String, value: String, reason: String)

        public var errorDescription: String? {
            switch self {
            case .fieldCount(let count):
                return "expected 5 fields (minute hour day month weekday), got \(count)"
            case .invalidField(let field, let value, let reason):
                return "\(field) field “\(value)” is invalid: \(reason)"
            }
        }
    }

    public static func parse(_ raw: String) throws -> CronSchedule {
        let fields = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else { throw ParseError.fieldCount(fields.count) }

        let minute = try parseField(fields[0], range: 0...59, names: nil, field: "minute")
        let hour = try parseField(fields[1], range: 0...23, names: nil, field: "hour")
        let day = try parseField(fields[2], range: 1...31, names: nil, field: "day-of-month")
        let month = try parseField(fields[3], range: 1...12, names: monthNames, field: "month")
        let weekday = try parseField(fields[4], range: 0...7, names: weekdayNames, field: "day-of-week", sundaySeven: true)

        return CronSchedule(
            raw: fields.joined(separator: " "),
            minutes: minute.values,
            hours: hour.values,
            daysOfMonth: day.values,
            months: month.values,
            daysOfWeek: weekday.values,
            dayOfMonthRestricted: day.restricted,
            dayOfWeekRestricted: weekday.restricted
        )
    }

    private init(
        raw: String,
        minutes: Set<Int>,
        hours: Set<Int>,
        daysOfMonth: Set<Int>,
        months: Set<Int>,
        daysOfWeek: Set<Int>,
        dayOfMonthRestricted: Bool,
        dayOfWeekRestricted: Bool
    ) {
        self.raw = raw
        self.minutes = minutes
        self.hours = hours
        self.daysOfMonth = daysOfMonth
        self.months = months
        self.daysOfWeek = daysOfWeek
        self.dayOfMonthRestricted = dayOfMonthRestricted
        self.dayOfWeekRestricted = dayOfWeekRestricted
        self.sortedMinutes = minutes.sorted()
        self.sortedHours = hours.sorted()
        self.sortedDaysOfWeek = daysOfWeek.sorted()
    }

    // MARK: - Matching

    public func matches(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.minute, .hour, .day, .month, .weekday], from: date)
        return matches(parts)
    }

    public func matches(_ parts: DateComponents) -> Bool {
        guard let minute = parts.minute,
              let hour = parts.hour,
              let day = parts.day,
              let month = parts.month,
              let weekday = parts.weekday else { return false }
        return minutes.contains(minute) && hours.contains(hour) && matchesDay(day: day, month: month, weekday: weekday)
    }

    private func matchesDay(day: Int, month: Int, weekday: Int) -> Bool {
        guard months.contains(month) else { return false }
        let cronWeekday = weekday - 1 // Calendar: 1 = Sunday → cron 0 = Sunday
        let dom = daysOfMonth.contains(day)
        let dow = sortedDaysOfWeek.contains(cronWeekday)
        if dayOfMonthRestricted && dayOfWeekRestricted {
            return dom || dow
        }
        return dom && dow
    }

    // MARK: - Occurrences

    /// The first matching local wall-clock minute strictly after `date`.
    /// Nonexistent DST times are skipped; a repeated wall-clock time is treated
    /// as one occurrence (the first one) instead of firing twice.
    public func nextOccurrence(after date: Date, calendar: Calendar = .current) -> Date? {
        let startDay = calendar.startOfDay(for: date)
        for offset in 0...Self.maxSearchDays {
            guard let dayDate = calendar.date(byAdding: .day, value: offset, to: startDay) else { break }
            let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: dayDate)
            guard let year = parts.year, let month = parts.month,
                  let day = parts.day, let weekday = parts.weekday,
                  matchesDay(day: day, month: month, weekday: weekday) else { continue }

            for hour in sortedHours {
                for minute in sortedMinutes {
                    guard let candidate = candidateDate(
                        year: year, month: month, day: day, hour: hour, minute: minute, calendar: calendar
                    ) else { continue }
                    if candidate > date { return candidate }
                }
            }
        }
        return nil
    }

    /// The latest matching local wall-clock minute at or before `date`.
    public func latestOccurrence(atOrBefore date: Date, calendar: Calendar = .current) -> Date? {
        let startDay = calendar.startOfDay(for: date)
        for offset in 0...Self.maxSearchDays {
            guard let dayDate = calendar.date(byAdding: .day, value: -offset, to: startDay) else { break }
            let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: dayDate)
            guard let year = parts.year, let month = parts.month,
                  let day = parts.day, let weekday = parts.weekday,
                  matchesDay(day: day, month: month, weekday: weekday) else { continue }

            for hour in sortedHours.reversed() {
                for minute in sortedMinutes.reversed() {
                    guard let candidate = candidateDate(
                        year: year, month: month, day: day, hour: hour, minute: minute, calendar: calendar
                    ) else { continue }
                    if candidate <= date { return candidate }
                }
            }
        }
        return nil
    }

    private func candidateDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        calendar: Calendar
    ) -> Date? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = 0
        guard let date = calendar.date(from: components) else { return nil }
        // Calendar normalizes a time that falls in a DST gap to a nearby valid
        // time; reject it unless the wall-clock fields came back unchanged.
        let got = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard got.year == year, got.month == month, got.day == day,
              got.hour == hour, got.minute == minute, got.second == 0 else { return nil }
        return date
    }

    // MARK: - Field parsing

    private static func parseField(
        _ raw: String,
        range: ClosedRange<Int>,
        names: [String: Int]?,
        field: String,
        sundaySeven: Bool = false
    ) throws -> (values: Set<Int>, restricted: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw ParseError.invalidField(field: field, value: raw, reason: "empty field")
        }
        let restricted = trimmed != "*"
        var values = Set<Int>()

        for part in trimmed.split(separator: ",", omittingEmptySubsequences: false) {
            let piece = String(part).trimmingCharacters(in: .whitespaces)
            guard !piece.isEmpty else {
                throw ParseError.invalidField(field: field, value: raw, reason: "empty list item")
            }
            let stepSplit = piece.split(separator: "/", omittingEmptySubsequences: false)
            guard stepSplit.count <= 2 else {
                throw ParseError.invalidField(field: field, value: piece, reason: "too many '/'")
            }
            let base = String(stepSplit[0])
            var step = 1
            if stepSplit.count == 2 {
                let stepText = String(stepSplit[1])
                guard let parsed = Int(stepText), parsed > 0 else {
                    throw ParseError.invalidField(field: field, value: piece, reason: "step must be a positive number")
                }
                step = parsed
            }

            let lower: Int
            let upper: Int
            if base == "*" {
                lower = range.lowerBound
                upper = range.upperBound
            } else if base.contains("-") {
                let bounds = base.split(separator: "-", omittingEmptySubsequences: false)
                guard bounds.count == 2 else {
                    throw ParseError.invalidField(field: field, value: piece, reason: "range needs two endpoints")
                }
                lower = try parseValue(String(bounds[0]), names: names, range: range, field: field, raw: piece)
                upper = try parseValue(String(bounds[1]), names: names, range: range, field: field, raw: piece)
                guard lower <= upper else {
                    throw ParseError.invalidField(field: field, value: piece, reason: "range start is after its end")
                }
            } else {
                lower = try parseValue(base, names: names, range: range, field: field, raw: piece)
                upper = stepSplit.count == 2 ? range.upperBound : lower
            }

            var value = lower
            while value <= upper {
                if sundaySeven && value == 7 {
                    values.insert(0)
                } else {
                    values.insert(value)
                }
                // Stop before a signed overflow for a huge step; the next
                // value would already be past the field's upper bound.
                if step > upper - value { break }
                value += step
            }
        }

        guard !values.isEmpty else {
            throw ParseError.invalidField(field: field, value: raw, reason: "no values matched")
        }
        return (values, restricted)
    }

    private static func parseValue(
        _ token: String,
        names: [String: Int]?,
        range: ClosedRange<Int>,
        field: String,
        raw: String
    ) throws -> Int {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        let value: Int?
        if let named = names?[lower] {
            value = named
        } else if !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber), let number = Int(trimmed) {
            value = number
        } else {
            throw ParseError.invalidField(field: field, value: raw, reason: "“\(trimmed)” is not a number or name")
        }
        guard let value, range.contains(value) else {
            throw ParseError.invalidField(
                field: field,
                value: raw,
                reason: "value must be between \(range.lowerBound) and \(range.upperBound)"
            )
        }
        return value
    }
}
