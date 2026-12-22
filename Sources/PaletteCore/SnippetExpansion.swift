import Foundation

public enum SnippetExpansion {
    /// `DateFormatter` is expensive to build and not thread-safe, so one
    /// serialized instance per format is reused across snippets.
    private final class Formatters: @unchecked Sendable {
        private let lock = NSLock()
        private let date: DateFormatter
        private let time: DateFormatter
        private let datetime: DateFormatter

        init() {
            date = DateFormatter()
            date.dateFormat = "yyyy-MM-dd"
            time = DateFormatter()
            time.dateFormat = "HH:mm"
            datetime = DateFormatter()
            datetime.dateFormat = "yyyy-MM-dd HH:mm"
        }

        func strings(for now: Date) -> (date: String, time: String, datetime: String) {
            lock.lock()
            defer { lock.unlock() }
            date.timeZone = .current
            time.timeZone = .current
            datetime.timeZone = .current
            return (
                date.string(from: now),
                time.string(from: now),
                datetime.string(from: now)
            )
        }
    }

    private static let formatters = Formatters()

    /// Expands the small, deterministic placeholder set used by snippets.
    /// Unknown placeholders are left untouched so a typo is visible instead of
    /// silently deleting text.
    public static func expand(
        _ text: String,
        now: Date = Date(),
        clipboard: String = "",
        home: String = NSHomeDirectory(),
        user: String = NSUserName()
    ) -> String {
        let formatted = formatters.strings(for: now)
        var result = text
        let replacements = [
            "{{date}}": formatted.date,
            "{{time}}": formatted.time,
            "{{datetime}}": formatted.datetime,
            "{{clipboard}}": clipboard,
            "{{uuid}}": UUID().uuidString,
            "{{home}}": home,
            "{{user}}": user,
            "{{cursor}}": "",
        ]
        for (placeholder, value) in replacements {
            result = result.replacingOccurrences(of: placeholder, with: value)
        }
        return result
    }
}
