import Foundation

/// Result of expanding a snippet template. `cursorUTF16Offset` is where the
/// first `{{cursor}}` sat in `text`, so auto-expansion can put the caret back
/// there after typing.
public struct ExpandedSnippet: Equatable, Sendable {
    public var text: String
    public var cursorUTF16Offset: Int?

    public init(text: String, cursorUTF16Offset: Int? = nil) {
        self.text = text
        self.cursorUTF16Offset = cursorUTF16Offset
    }
}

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
    private static let cursorToken = "{{cursor}}"

    /// Expands the small, deterministic placeholder set used by snippets.
    /// Unknown placeholders are left untouched so a typo is visible instead of
    /// silently deleting text. `{{cursor}}` is removed from the text and its
    /// position reported instead.
    public static func expandWithCursor(
        _ text: String,
        now: Date = Date(),
        clipboard: String = "",
        home: String = NSHomeDirectory(),
        user: String = NSUserName()
    ) -> ExpandedSnippet {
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
        ]
        for (placeholder, value) in replacements {
            result = result.replacingOccurrences(of: placeholder, with: value)
        }
        var cursorOffset: Int?
        if let first = result.range(of: cursorToken) {
            cursorOffset = first.lowerBound.utf16Offset(in: result)
        }
        result = result.replacingOccurrences(of: cursorToken, with: "")
        return ExpandedSnippet(text: result, cursorUTF16Offset: cursorOffset)
    }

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
        expandWithCursor(text, now: now, clipboard: clipboard, home: home, user: user).text
    }
}
