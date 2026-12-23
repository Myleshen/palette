import Foundation

/// What the frontmost app exposed when the Actions-for-selection hotkey ran.
/// Captured before the panel opens, then read by `SelectionProvider`.
public enum SelectionCaptureResult: Equatable, Sendable {
    case text(String)
    case files([String])
    case empty
    case accessibilityDenied
    case failed(String)
}

/// Thread-safe holder for the last captured selection. The app owns one box
/// and the provider reads it during search, so a reload does not lose context.
public final class SelectionContextBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: SelectionCaptureResult?

    public init(_ initial: SelectionCaptureResult? = nil) {
        value = initial
    }

    public var current: SelectionCaptureResult? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public func set(_ result: SelectionCaptureResult) {
        lock.lock()
        value = result
        lock.unlock()
    }
}

public enum SelectionText {
    /// The selection as one openable http(s) URL, or nil. A URL surrounded by
    /// prose, or with any whitespace inside it, is not treated as a link.
    public static func openableURL(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else { return nil }
        return url
    }
}

public enum FinderSelection {
    /// AppleScript that prints the Finder selection as newline-separated POSIX
    /// paths. Newlines avoid the commas AppleScript would otherwise use, which
    /// would split file names containing a comma.
    public static let script = """
    tell application "Finder"
        set chosen to selection as alias list
        set output to ""
        repeat with itemAlias in chosen
            set output to output & POSIX path of itemAlias & linefeed
        end repeat
        return output
    end tell
    """

    /// Parses the script output. Only absolute paths are kept, so an error
    /// message that leaked into stdout can never become a file row.
    public static func parsePaths(_ output: String) -> [String] {
        output
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty && $0.hasPrefix("/") }
    }
}
