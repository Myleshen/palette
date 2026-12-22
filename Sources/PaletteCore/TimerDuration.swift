import Foundation

/// Parsing and formatting for `/timer` durations.
///
/// Accepts `25m`, `90s`, `1h30m`, `1h 30m`, `1:30` (minutes:seconds) and a bare
/// number, which means minutes.
public enum TimerDuration {
    /// Longest duration `/timer` accepts (ten years). Keeps a typo or an
    /// overflowing numeric string from producing an unbounded deadline.
    public static let maxSeconds: TimeInterval = 10 * 365 * 24 * 60 * 60

    public static func parse(_ raw: String) -> TimeInterval? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: " ", with: "")

        if text.contains(":") {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 || parts.count == 3,
                  let last = Double(parts[parts.count - 1]),
                  let minutes = Double(parts[parts.count - 2]),
                  last.isFinite, minutes.isFinite,
                  last >= 0, last < 60, minutes >= 0 else { return nil }
            let total: Double
            if parts.count == 3 {
                guard minutes < 60,
                      let hours = Double(parts[0]),
                      hours.isFinite, hours >= 0 else { return nil }
                total = hours * 3600 + minutes * 60 + last
            } else {
                total = minutes * 60 + last
            }
            guard total.isFinite, total <= maxSeconds else { return nil }
            return total
        }

        if let minutes = Double(text) {
            guard minutes.isFinite, minutes > 0, minutes <= maxSeconds / 60 else { return nil }
            return minutes * 60
        }

        var total: TimeInterval = 0
        var digits = ""
        for character in text {
            if character.isNumber || character == "." {
                digits.append(character)
                continue
            }
            guard let value = Double(digits), value.isFinite, value >= 0 else { return nil }
            switch character {
            case "h": total += value * 3600
            case "m": total += value * 60
            case "s": total += value
            default: return nil
            }
            guard total.isFinite, total <= maxSeconds else { return nil }
            digits = ""
        }
        guard digits.isEmpty, total > 0 else { return nil }
        return total
    }

    /// `25:00` under an hour, `1:05:00` above it.
    public static func format(_ interval: TimeInterval) -> String {
        let seconds = clampedSeconds(interval, roundingUp: true)
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%d:%02d", minutes, remainder)
    }

    /// Human label for a duration, e.g. `25 minutes` or `1 hour 30 minutes`.
    public static func label(_ interval: TimeInterval) -> String {
        let seconds = clampedSeconds(interval, roundingUp: false)
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
        if parts.isEmpty { parts.append("\(seconds) second\(seconds == 1 ? "" : "s")") }
        return parts.joined(separator: " ")
    }

    /// Clamps before the `Int` conversion so a huge or non-finite elapsed time
    /// formats instead of trapping.
    private static func clampedSeconds(_ interval: TimeInterval, roundingUp: Bool) -> Int {
        guard interval.isFinite else { return interval > 0 ? Int.max : 0 }
        guard interval > 0 else { return 0 }
        let value = roundingUp ? interval.rounded(.up) : interval
        guard value < Double(Int.max) else { return Int.max }
        return Int(value)
    }
}
