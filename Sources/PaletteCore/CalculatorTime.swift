import Foundation

/// Pure clock, timezone and date math. All answers are anchored by the injected
/// `now` and `timeZone`, so tests run against a fixed clock.
enum CalculatorTime {
    private struct Place {
        let identifier: String
        let name: String
    }

    private struct ResolvedZone {
        let identifier: String
        let name: String
        let timeZone: TimeZone
    }

    private static let cities: [String: Place] = [
        // Asia
        "tokyo": Place(identifier: "Asia/Tokyo", name: "Tokyo"),
        "osaka": Place(identifier: "Asia/Tokyo", name: "Osaka"),
        "seoul": Place(identifier: "Asia/Seoul", name: "Seoul"),
        "beijing": Place(identifier: "Asia/Shanghai", name: "Beijing"),
        "shanghai": Place(identifier: "Asia/Shanghai", name: "Shanghai"),
        "shenzhen": Place(identifier: "Asia/Shanghai", name: "Shenzhen"),
        "hong kong": Place(identifier: "Asia/Hong_Kong", name: "Hong Kong"),
        "taipei": Place(identifier: "Asia/Taipei", name: "Taipei"),
        "singapore": Place(identifier: "Asia/Singapore", name: "Singapore"),
        "bangkok": Place(identifier: "Asia/Bangkok", name: "Bangkok"),
        "jakarta": Place(identifier: "Asia/Jakarta", name: "Jakarta"),
        "kuala lumpur": Place(identifier: "Asia/Kuala_Lumpur", name: "Kuala Lumpur"),
        "manila": Place(identifier: "Asia/Manila", name: "Manila"),
        "hanoi": Place(identifier: "Asia/Ho_Chi_Minh", name: "Hanoi"),
        "ho chi minh": Place(identifier: "Asia/Ho_Chi_Minh", name: "Ho Chi Minh City"),
        "kolkata": Place(identifier: "Asia/Kolkata", name: "Kolkata"),
        "calcutta": Place(identifier: "Asia/Kolkata", name: "Kolkata"),
        "mumbai": Place(identifier: "Asia/Kolkata", name: "Mumbai"),
        "delhi": Place(identifier: "Asia/Kolkata", name: "Delhi"),
        "new delhi": Place(identifier: "Asia/Kolkata", name: "New Delhi"),
        "bangalore": Place(identifier: "Asia/Kolkata", name: "Bangalore"),
        "bengaluru": Place(identifier: "Asia/Kolkata", name: "Bengaluru"),
        "hyderabad": Place(identifier: "Asia/Kolkata", name: "Hyderabad"),
        "chennai": Place(identifier: "Asia/Kolkata", name: "Chennai"),
        "karachi": Place(identifier: "Asia/Karachi", name: "Karachi"),
        "lahore": Place(identifier: "Asia/Karachi", name: "Lahore"),
        "dhaka": Place(identifier: "Asia/Dhaka", name: "Dhaka"),
        "kathmandu": Place(identifier: "Asia/Kathmandu", name: "Kathmandu"),
        "colombo": Place(identifier: "Asia/Colombo", name: "Colombo"),
        "dubai": Place(identifier: "Asia/Dubai", name: "Dubai"),
        "abu dhabi": Place(identifier: "Asia/Dubai", name: "Abu Dhabi"),
        "riyadh": Place(identifier: "Asia/Riyadh", name: "Riyadh"),
        "doha": Place(identifier: "Asia/Qatar", name: "Doha"),
        "tehran": Place(identifier: "Asia/Tehran", name: "Tehran"),
        "jerusalem": Place(identifier: "Asia/Jerusalem", name: "Jerusalem"),
        "tel aviv": Place(identifier: "Asia/Jerusalem", name: "Tel Aviv"),
        "istanbul": Place(identifier: "Europe/Istanbul", name: "Istanbul"),
        "tbilisi": Place(identifier: "Asia/Tbilisi", name: "Tbilisi"),
        "almaty": Place(identifier: "Asia/Almaty", name: "Almaty"),
        "ulaanbaatar": Place(identifier: "Asia/Ulaanbaatar", name: "Ulaanbaatar"),

        // Europe
        "london": Place(identifier: "Europe/London", name: "London"),
        "manchester": Place(identifier: "Europe/London", name: "Manchester"),
        "edinburgh": Place(identifier: "Europe/London", name: "Edinburgh"),
        "dublin": Place(identifier: "Europe/Dublin", name: "Dublin"),
        "paris": Place(identifier: "Europe/Paris", name: "Paris"),
        "berlin": Place(identifier: "Europe/Berlin", name: "Berlin"),
        "munich": Place(identifier: "Europe/Berlin", name: "Munich"),
        "frankfurt": Place(identifier: "Europe/Berlin", name: "Frankfurt"),
        "madrid": Place(identifier: "Europe/Madrid", name: "Madrid"),
        "barcelona": Place(identifier: "Europe/Madrid", name: "Barcelona"),
        "rome": Place(identifier: "Europe/Rome", name: "Rome"),
        "milan": Place(identifier: "Europe/Rome", name: "Milan"),
        "amsterdam": Place(identifier: "Europe/Amsterdam", name: "Amsterdam"),
        "brussels": Place(identifier: "Europe/Brussels", name: "Brussels"),
        "vienna": Place(identifier: "Europe/Vienna", name: "Vienna"),
        "zurich": Place(identifier: "Europe/Zurich", name: "Zurich"),
        "geneva": Place(identifier: "Europe/Zurich", name: "Geneva"),
        "stockholm": Place(identifier: "Europe/Stockholm", name: "Stockholm"),
        "oslo": Place(identifier: "Europe/Oslo", name: "Oslo"),
        "copenhagen": Place(identifier: "Europe/Copenhagen", name: "Copenhagen"),
        "helsinki": Place(identifier: "Europe/Helsinki", name: "Helsinki"),
        "warsaw": Place(identifier: "Europe/Warsaw", name: "Warsaw"),
        "prague": Place(identifier: "Europe/Prague", name: "Prague"),
        "budapest": Place(identifier: "Europe/Budapest", name: "Budapest"),
        "athens": Place(identifier: "Europe/Athens", name: "Athens"),
        "lisbon": Place(identifier: "Europe/Lisbon", name: "Lisbon"),
        "porto": Place(identifier: "Europe/Lisbon", name: "Porto"),
        "kyiv": Place(identifier: "Europe/Kyiv", name: "Kyiv"),
        "kiev": Place(identifier: "Europe/Kyiv", name: "Kyiv"),
        "bucharest": Place(identifier: "Europe/Bucharest", name: "Bucharest"),
        "moscow": Place(identifier: "Europe/Moscow", name: "Moscow"),
        "reykjavik": Place(identifier: "Atlantic/Reykjavik", name: "Reykjavik"),

        // Americas
        "new york": Place(identifier: "America/New_York", name: "New York"),
        "nyc": Place(identifier: "America/New_York", name: "New York"),
        "boston": Place(identifier: "America/New_York", name: "Boston"),
        "washington": Place(identifier: "America/New_York", name: "Washington"),
        "washington dc": Place(identifier: "America/New_York", name: "Washington, DC"),
        "philadelphia": Place(identifier: "America/New_York", name: "Philadelphia"),
        "miami": Place(identifier: "America/New_York", name: "Miami"),
        "atlanta": Place(identifier: "America/New_York", name: "Atlanta"),
        "detroit": Place(identifier: "America/Detroit", name: "Detroit"),
        "toronto": Place(identifier: "America/Toronto", name: "Toronto"),
        "montreal": Place(identifier: "America/Toronto", name: "Montreal"),
        "chicago": Place(identifier: "America/Chicago", name: "Chicago"),
        "dallas": Place(identifier: "America/Chicago", name: "Dallas"),
        "houston": Place(identifier: "America/Chicago", name: "Houston"),
        "austin": Place(identifier: "America/Chicago", name: "Austin"),
        "minneapolis": Place(identifier: "America/Chicago", name: "Minneapolis"),
        "denver": Place(identifier: "America/Denver", name: "Denver"),
        "salt lake city": Place(identifier: "America/Denver", name: "Salt Lake City"),
        "phoenix": Place(identifier: "America/Phoenix", name: "Phoenix"),
        "las vegas": Place(identifier: "America/Los_Angeles", name: "Las Vegas"),
        "los angeles": Place(identifier: "America/Los_Angeles", name: "Los Angeles"),
        "la": Place(identifier: "America/Los_Angeles", name: "Los Angeles"),
        "san francisco": Place(identifier: "America/Los_Angeles", name: "San Francisco"),
        "sf": Place(identifier: "America/Los_Angeles", name: "San Francisco"),
        "san diego": Place(identifier: "America/Los_Angeles", name: "San Diego"),
        "seattle": Place(identifier: "America/Los_Angeles", name: "Seattle"),
        "portland": Place(identifier: "America/Los_Angeles", name: "Portland"),
        "vancouver": Place(identifier: "America/Vancouver", name: "Vancouver"),
        "anchorage": Place(identifier: "America/Anchorage", name: "Anchorage"),
        "honolulu": Place(identifier: "Pacific/Honolulu", name: "Honolulu"),
        "hawaii": Place(identifier: "Pacific/Honolulu", name: "Hawaii"),
        "mexico city": Place(identifier: "America/Mexico_City", name: "Mexico City"),
        "bogota": Place(identifier: "America/Bogota", name: "Bogotá"),
        "lima": Place(identifier: "America/Lima", name: "Lima"),
        "santiago": Place(identifier: "America/Santiago", name: "Santiago"),
        "buenos aires": Place(identifier: "America/Argentina/Buenos_Aires", name: "Buenos Aires"),
        "sao paulo": Place(identifier: "America/Sao_Paulo", name: "São Paulo"),
        "rio de janeiro": Place(identifier: "America/Sao_Paulo", name: "Rio de Janeiro"),
        "caracas": Place(identifier: "America/Caracas", name: "Caracas"),
        "panama": Place(identifier: "America/Panama", name: "Panama"),
        "havana": Place(identifier: "America/Havana", name: "Havana"),

        // Africa
        "cairo": Place(identifier: "Africa/Cairo", name: "Cairo"),
        "lagos": Place(identifier: "Africa/Lagos", name: "Lagos"),
        "nairobi": Place(identifier: "Africa/Nairobi", name: "Nairobi"),
        "johannesburg": Place(identifier: "Africa/Johannesburg", name: "Johannesburg"),
        "cape town": Place(identifier: "Africa/Johannesburg", name: "Cape Town"),
        "casablanca": Place(identifier: "Africa/Casablanca", name: "Casablanca"),
        "accra": Place(identifier: "Africa/Accra", name: "Accra"),
        "addis ababa": Place(identifier: "Africa/Addis_Ababa", name: "Addis Ababa"),
        "algiers": Place(identifier: "Africa/Algiers", name: "Algiers"),
        "tunis": Place(identifier: "Africa/Tunis", name: "Tunis"),

        // Oceania
        "sydney": Place(identifier: "Australia/Sydney", name: "Sydney"),
        "melbourne": Place(identifier: "Australia/Melbourne", name: "Melbourne"),
        "brisbane": Place(identifier: "Australia/Brisbane", name: "Brisbane"),
        "perth": Place(identifier: "Australia/Perth", name: "Perth"),
        "adelaide": Place(identifier: "Australia/Adelaide", name: "Adelaide"),
        "auckland": Place(identifier: "Pacific/Auckland", name: "Auckland"),
        "wellington": Place(identifier: "Pacific/Auckland", name: "Wellington"),
        "fiji": Place(identifier: "Pacific/Fiji", name: "Fiji"),
    ]

    // Common abbreviations. Ambiguous ones (IST, CST for China) are left out or
    // the subtitle names the exact IANA zone so the assumption is visible.
    private static let zoneAliases: [String: String] = [
        "utc": "UTC", "gmt": "GMT", "z": "UTC",
        "et": "America/New_York", "est": "America/New_York", "edt": "America/New_York",
        "ct": "America/Chicago", "cst": "America/Chicago", "cdt": "America/Chicago",
        "mt": "America/Denver", "mst": "America/Denver", "mdt": "America/Denver",
        "pt": "America/Los_Angeles", "pst": "America/Los_Angeles", "pdt": "America/Los_Angeles",
        "akst": "America/Anchorage", "akdt": "America/Anchorage",
        "hst": "Pacific/Honolulu",
        "ast": "America/Halifax", "adt": "America/Halifax",
        "bst": "Europe/London", "cet": "Europe/Paris", "cest": "Europe/Paris",
        "jst": "Asia/Tokyo", "kst": "Asia/Seoul", "hkt": "Asia/Hong_Kong",
        "sgt": "Asia/Singapore", "msk": "Europe/Moscow",
        "aest": "Australia/Sydney", "aedt": "Australia/Sydney",
        "acst": "Australia/Adelaide", "acdt": "Australia/Adelaide",
        "awst": "Australia/Perth", "nzst": "Pacific/Auckland", "nzdt": "Pacific/Auckland",
    ]

    private static let knownIdentifiers: [String: String] = {
        var map: [String: String] = [:]
        for identifier in TimeZone.knownTimeZoneIdentifiers {
            map[identifier.lowercased()] = identifier
        }
        return map
    }()

    static func solve(_ text: String, now: Date, timeZone: TimeZone) -> Calculator.Answer? {
        if let answer = timeInPlace(text, now: now) { return answer }
        if let answer = zoneConversion(text, now: now) { return answer }
        if let answer = daysBetween(text, now: now, timeZone: timeZone) { return answer }
        if let answer = dateShift(text, now: now, timeZone: timeZone) { return answer }
        if let answer = dateDifference(text, now: now, timeZone: timeZone) { return answer }
        return nil
    }

    // MARK: - "time in tokyo"

    private static func timeInPlace(_ text: String, now: Date) -> Calculator.Answer? {
        let pattern = #"^(?:what\s+time\s+is\s+it\s+in|what(?:'s| is)\s+the\s+time\s+in|time\s+in)\s+(.+?)\s*\??$"#
        guard let match = Calculator.regexMatches(pattern, in: text).first,
              let raw = Calculator.capture(match, 1, in: text),
              let resolved = resolveZone(raw)
        else { return nil }
        let zone = resolved.timeZone
        let time = formatter("HH:mm", timeZone: zone).string(from: now)
        let day = formatter("EEE, d MMM yyyy", timeZone: zone).string(from: now)
        let offset = offsetLabel(seconds: zone.secondsFromGMT(for: now))
        return Calculator.Answer(
            title: "\(time) · \(resolved.name)",
            detail: "\(resolved.identifier) (\(offset)) · \(day)",
            value: nil
        )
    }

    // MARK: - "10am est to pst", "3pm london to tokyo"

    private static func zoneConversion(_ text: String, now: Date) -> Calculator.Answer? {
        let head = #"^(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)?\s+(.+)$"#
        guard let match = Calculator.regexMatches(head, in: text).first,
              let hourText = Calculator.capture(match, 1, in: text),
              let rest = Calculator.capture(match, 4, in: text),
              var hour = Int(hourText)
        else { return nil }
        let minute = Calculator.capture(match, 2, in: text).flatMap(Int.init) ?? 0
        let meridiem = Calculator.capture(match, 3, in: text)?
            .lowercased()
            .replacingOccurrences(of: ".", with: "")
        guard (0...59).contains(minute) else { return nil }

        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            if meridiem == "am" {
                hour = hour == 12 ? 0 : hour
            } else {
                hour = hour == 12 ? 12 : hour + 12
            }
        } else {
            guard (0...23).contains(hour) else { return nil }
        }

        let normalized = rest
            .replacingOccurrences(of: "->", with: " -> ")
            .replacingOccurrences(of: "→", with: " -> ")
        let tokens = normalized.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count >= 3 else { return nil }
        let separators: Set<String> = ["to", "in", "into", "as", "->"]
        for (index, token) in tokens.enumerated() where index > 0 && index < tokens.count - 1 {
            guard separators.contains(token.lowercased()) else { continue }
            let left = tokens[..<index].joined(separator: " ")
            let right = tokens[(index + 1)...].joined(separator: " ")
            guard let source = resolveZone(left), let target = resolveZone(right) else { continue }
            if let answer = convertTime(hour: hour, minute: minute, source: source, target: target, now: now) {
                return answer
            }
        }
        return nil
    }

    private static func convertTime(
        hour: Int,
        minute: Int,
        source: ResolvedZone,
        target: ResolvedZone,
        now: Date
    ) -> Calculator.Answer? {
        let sourceCalendar = calendar(for: source.timeZone)
        let today = sourceCalendar.dateComponents([.year, .month, .day], from: now)
        var components = DateComponents()
        components.year = today.year
        components.month = today.month
        components.day = today.day
        components.hour = hour
        components.minute = minute
        components.second = 0
        guard let instant = sourceCalendar.date(from: components) else { return nil }

        let targetTime = formatter("HH:mm", timeZone: target.timeZone).string(from: instant)
        let targetDay = formatter("EEE, d MMM yyyy", timeZone: target.timeZone).string(from: instant)
        let sourceTime = formatter("HH:mm", timeZone: source.timeZone).string(from: instant)
        return Calculator.Answer(
            title: "\(targetTime) \(shortName(for: target.timeZone, at: instant))",
            detail: "\(sourceTime) \(source.identifier) → \(target.identifier) · \(targetDay)",
            value: nil
        )
    }

    // MARK: - "days until 2026-12-25", "days since 2026-01-01"

    private static func daysBetween(_ text: String, now: Date, timeZone: TimeZone) -> Calculator.Answer? {
        let pattern = #"^(?:days?|how\s+many\s+days)\s+(until|till|to|before|since|from)\s+(.+)$"#
        guard let match = Calculator.regexMatches(pattern, in: text).first,
              let keyword = Calculator.capture(match, 1, in: text)?.lowercased(),
              let rawDate = Calculator.capture(match, 2, in: text)
        else { return nil }
        let cal = calendar(for: timeZone)
        guard let target = parseRelativeDate(rawDate, now: now, calendar: cal) else { return nil }
        let today = cal.startOfDay(for: now)
        let backwards = keyword == "since" || keyword == "from"
        let from = backwards ? target : today
        let to = backwards ? today : target
        guard let days = cal.dateComponents([.day], from: from, to: to).day else { return nil }
        let title: String
        if days >= 0 {
            title = "\(days) \(days == 1 ? "day" : "days")"
        } else {
            title = "\(-days) \(days == -1 ? "day" : "days") ago"
        }
        let targetText = formatter("EEE, d MMM yyyy", timeZone: timeZone).string(from: target)
        let todayText = formatter("EEE, d MMM yyyy", timeZone: timeZone).string(from: today)
        return Calculator.Answer(
            title: title,
            detail: "\(targetText) · from \(todayText)",
            value: Double(days)
        )
    }

    // MARK: - "today + 30 days", "2026-12-25 - 2 weeks"

    private static func dateShift(_ text: String, now: Date, timeZone: TimeZone) -> Calculator.Answer? {
        let pattern = #"^(today|tomorrow|yesterday|\d{4}[-/]\d{1,2}[-/]\d{1,2})\s*([+-])\s*(\d+)\s*(day|days|week|weeks|month|months|year|years)$"#
        guard let match = Calculator.regexMatches(pattern, in: text).first,
              let baseRaw = Calculator.capture(match, 1, in: text),
              let sign = Calculator.capture(match, 2, in: text),
              let amountText = Calculator.capture(match, 3, in: text),
              let amount = Int(amountText), amount <= 1_000_000,
              let unit = Calculator.capture(match, 4, in: text)?.lowercased()
        else { return nil }
        let cal = calendar(for: timeZone)
        guard let base = parseRelativeDate(baseRaw, now: now, calendar: cal) else { return nil }
        let component: Calendar.Component
        let value: Int
        switch unit {
        case "day", "days": component = .day; value = amount
        case "week", "weeks": component = .day; value = amount * 7
        case "month", "months": component = .month; value = amount
        default: component = .year; value = amount
        }
        let signed = sign == "-" ? -value : value
        guard let result = cal.date(byAdding: component, value: signed, to: base) else { return nil }
        let day = cal.startOfDay(for: result)
        let iso = formatter("yyyy-MM-dd", timeZone: timeZone).string(from: day)
        let long = formatter("EEEE, d MMMM yyyy", timeZone: timeZone).string(from: day)
        return Calculator.Answer(title: iso, detail: "\(long) · \(text)", value: nil)
    }

    // MARK: - "2026-12-25 - 2026-01-01"

    static func claimsDateArithmetic(_ text: String) -> Bool {
        !Calculator.regexMatches(#"^(\d{4}[-/]\d{1,2}[-/]\d{1,2})\s*-\s*(\d{4}[-/]\d{1,2}[-/]\d{1,2})$"#, in: text).isEmpty
    }

    private static func dateDifference(_ text: String, now: Date, timeZone: TimeZone) -> Calculator.Answer? {
        let pattern = #"^(\d{4}[-/]\d{1,2}[-/]\d{1,2})\s*-\s*(\d{4}[-/]\d{1,2}[-/]\d{1,2})$"#
        guard let match = Calculator.regexMatches(pattern, in: text).first,
              let firstRaw = Calculator.capture(match, 1, in: text),
              let secondRaw = Calculator.capture(match, 2, in: text)
        else { return nil }
        let cal = calendar(for: timeZone)
        guard let first = parseDate(firstRaw, calendar: cal), let second = parseDate(secondRaw, calendar: cal) else { return nil }
        // Left minus right: 2026-12-25 - 2026-01-01 is +358 days.
        guard let days = cal.dateComponents([.day], from: second, to: first).day else { return nil }
        let unit = abs(days) == 1 ? "day" : "days"
        let firstISO = formatter("yyyy-MM-dd", timeZone: timeZone).string(from: first)
        let secondISO = formatter("yyyy-MM-dd", timeZone: timeZone).string(from: second)
        return Calculator.Answer(
            title: "\(days) \(unit)",
            detail: "\(secondISO) → \(firstISO)",
            value: Double(days)
        )
    }

    // MARK: - Helpers

    private static func resolveZone(_ raw: String) -> ResolvedZone? {
        let key = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !key.isEmpty else { return nil }
        if let place = cities[key], let zone = TimeZone(identifier: place.identifier) {
            return ResolvedZone(identifier: place.identifier, name: place.name, timeZone: zone)
        }
        if let identifier = knownIdentifiers[key], let zone = TimeZone(identifier: identifier) {
            return ResolvedZone(identifier: identifier, name: identifier, timeZone: zone)
        }
        // `knownTimeZoneIdentifiers` lists legacy names (Asia/Calcutta) that
        // TimeZone still accepts modern aliases for (Asia/Kolkata).
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("/"), let zone = TimeZone(identifier: trimmed) {
            return ResolvedZone(identifier: zone.identifier, name: zone.identifier, timeZone: zone)
        }
        if let identifier = zoneAliases[key], let zone = TimeZone(identifier: identifier) {
            return ResolvedZone(identifier: identifier, name: identifier, timeZone: zone)
        }
        return nil
    }

    private static func calendar(for timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    private static func parseDate(_ raw: String, calendar: Calendar) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = Calculator.regexMatches(#"^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$"#, in: text).first,
              let yearText = Calculator.capture(match, 1, in: text), let year = Int(yearText),
              let monthText = Calculator.capture(match, 2, in: text), let month = Int(monthText),
              let dayText = Calculator.capture(match, 3, in: text), let day = Int(dayText),
              (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        guard let date = calendar.date(from: components) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return calendar.startOfDay(for: date)
    }

    private static func parseRelativeDate(_ raw: String, now: Date, calendar: Calendar) -> Date? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let today = calendar.startOfDay(for: now)
        switch key {
        case "today": return today
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: today).map(calendar.startOfDay(for:))
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today).map(calendar.startOfDay(for:))
        default: return parseDate(raw, calendar: calendar)
        }
    }

    private static func offsetLabel(seconds: Int) -> String {
        if seconds == 0 { return "GMT" }
        let sign = seconds < 0 ? "-" : "+"
        let total = abs(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if minutes == 0 { return "GMT\(sign)\(hours)" }
        return String(format: "GMT%@%d:%02d", sign, hours, minutes)
    }

    private static func shortName(for zone: TimeZone, at date: Date) -> String {
        let style: TimeZone.NameStyle = zone.isDaylightSavingTime(for: date) ? .shortDaylightSaving : .shortStandard
        if let name = zone.localizedName(for: style, locale: Locale(identifier: "en_US_POSIX")) {
            return name
        }
        return offsetLabel(seconds: zone.secondsFromGMT(for: date))
    }
}
