import Foundation
import TOMLKit

/// A URL template opened from `/ql <keyword> <arguments>`, stored in
/// `~/.config/palette/quicklinks.toml`. Unlike web apps, quicklinks open in a
/// normal browser window.
public struct Quicklink: Identifiable, Equatable, Sendable {
    /// Row identity only; the file has no ids, so this is not stable across loads.
    public var id: UUID
    public var title: String
    public var url: String
    public var keyword: String
    public var keywords: [String]

    public init(
        id: UUID = UUID(),
        title: String,
        url: String,
        keyword: String = "",
        keywords: [String] = []
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.keyword = keyword
        self.keywords = keywords
    }

    /// True when the first query token addresses this link: its keyword, its
    /// single-word title, or nothing. Keywords are descriptive search terms,
    /// not triggers, so a plain query never gets hijacked by one.
    public func matches(trigger token: String) -> Bool {
        let lowered = token.lowercased()
        guard !lowered.isEmpty else { return false }
        if !keyword.isEmpty, keyword.lowercased() == lowered { return true }
        return !title.isEmpty && title.lowercased() == lowered
    }

    /// The word shown in `/ql <word>` hints.
    public var triggerWord: String {
        keyword.isEmpty ? title : keyword
    }
}

/// Values substituted into a URL template besides the typed arguments.
public struct QuicklinkExpansion: Sendable, Equatable {
    public var clipboard: String
    public var now: Date
    public var uuid: String
    public var home: String
    public var user: String

    public init(
        clipboard: String = "",
        now: Date = Date(),
        uuid: String = UUID().uuidString,
        home: String = NSHomeDirectory(),
        user: String = NSUserName()
    ) {
        self.clipboard = clipboard
        self.now = now
        self.uuid = uuid
        self.home = home
        self.user = user
    }
}

/// Parses, validates and expands quicklink URL templates. Only `http`, `https`
/// and `mailto` are allowed: a user-authored template can never run a shell,
/// read a local file or open an app-specific scheme.
public enum QuicklinkTemplate {
    public static let allowedSchemes: Set<String> = ["http", "https", "mailto"]
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    /// Sample values used only to check that a template builds a valid URL.
    private static let sample = QuicklinkExpansion(
        clipboard: "example",
        now: Date(timeIntervalSince1970: 1_700_000_000),
        uuid: "00000000-0000-0000-0000-000000000000",
        home: "/Users/example",
        user: "example"
    )

    /// Standard percent-encoding for one URL component: space is `%20`, and
    /// `&`, `=`, `/`, `?`, `#` and non-ASCII bytes are encoded too.
    public static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    public static func splitArguments(_ arguments: String) -> [String] {
        arguments.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// True when the template reads at least one typed argument, so `/ql` can
    /// prompt instead of opening a half-empty URL.
    public static func needsArguments(_ template: String) -> Bool {
        let pattern = #"\{\{?\s*(query|argument)(\s+[0-9]+)?\s*\}\}?"#
        return template.range(of: pattern, options: .regularExpression) != nil
    }

    /// Checks a template before it is stored or used. Returns nil when valid.
    public static func validationError(for template: String) -> String? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "URL template is empty." }
        // Spaces are only allowed inside a placeholder (`{argument 1}`); a raw
        // space in the URL itself must be written %20.
        var braceDepth = 0
        for scalar in trimmed.unicodeScalars {
            if scalar == "{" {
                braceDepth += 1
                continue
            }
            if scalar == "}" {
                braceDepth = max(0, braceDepth - 1)
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar) {
                return "URL template cannot contain spaces or control characters; use %20 for a literal space."
            }
            if CharacterSet.whitespaces.contains(scalar), braceDepth == 0 {
                return "URL template cannot contain spaces or control characters; use %20 for a literal space."
            }
        }
        guard let colon = trimmed.firstIndex(of: ":") else {
            return "URL template needs an http, https or mailto scheme."
        }
        let scheme = trimmed[..<colon].lowercased()
        guard !scheme.contains("{"), !scheme.contains("}"), allowedSchemes.contains(scheme) else {
            return "URL template scheme must be http, https or mailto."
        }
        guard expand(trimmed, arguments: "palette test", context: sample) != nil else {
            return "URL template is not a valid URL; check its placeholders."
        }
        return nil
    }

    /// Expands every known placeholder in one pass. Unknown placeholders stay
    /// literal so a typo is visible, and then fail URL validation instead of
    /// being silently dropped.
    public static func expand(
        _ template: String,
        arguments: String,
        context: QuicklinkExpansion = QuicklinkExpansion()
    ) -> String? {
        let args = splitArguments(arguments)
        let formatters = DateFormatters()
        let formatted = formatters.strings(for: context.now)

        func replacement(_ inner: String) -> String? {
            let token = inner.trimmingCharacters(in: .whitespaces)
            switch token {
            case "query", "argument":
                return encode(args.joined(separator: " "))
            case "clipboard":
                return encode(context.clipboard)
            case "date":
                return formatted.date
            case "time":
                return formatted.time
            case "datetime":
                return formatted.datetime
            case "uuid":
                return context.uuid
            case "home":
                return encode(context.home)
            case "user":
                return encode(context.user)
            case "cursor":
                return ""
            default:
                let parts = token.split(whereSeparator: \.isWhitespace)
                if parts.count == 2, parts[0].lowercased() == "argument", let index = Int(parts[1]), index >= 1 {
                    return index <= args.count ? encode(args[index - 1]) : ""
                }
                return nil
            }
        }

        var result = ""
        var index = template.startIndex
        let end = template.endIndex
        while index < end {
            let character = template[index]
            guard character == "{" else {
                result.append(character)
                index = template.index(after: index)
                continue
            }
            let next = template.index(after: index)
            let doubled = next < end && template[next] == "{"
            let openLength = doubled ? 2 : 1
            let close = doubled ? "}}" : "}"
            let innerStart = template.index(index, offsetBy: openLength)
            if let closeRange = template.range(of: close, range: innerStart..<end) {
                let inner = String(template[innerStart..<closeRange.lowerBound])
                if let value = replacement(inner) {
                    result += value
                    index = closeRange.upperBound
                    continue
                }
            }
            result.append(character)
            index = next
        }

        guard !result.contains("{"), !result.contains("}") else { return nil }
        guard let url = URL(string: result),
              let scheme = url.scheme?.lowercased(),
              allowedSchemes.contains(scheme) else { return nil }
        if scheme == "http" || scheme == "https" {
            guard let host = url.host, !host.isEmpty else { return nil }
        } else if scheme == "mailto" {
            guard !url.path.isEmpty || url.host != nil else { return nil }
        }
        return result
    }

    /// `DateFormatter` is not thread-safe, so each call builds its own; URL
    /// templates are expanded a handful of times per query.
    private struct DateFormatters {
        let date: DateFormatter
        let time: DateFormatter
        let datetime: DateFormatter

        init() {
            date = DateFormatter()
            date.dateFormat = "yyyy-MM-dd"
            time = DateFormatter()
            time.dateFormat = "HH:mm"
            datetime = DateFormatter()
            datetime.dateFormat = "yyyy-MM-dd HH:mm"
        }

        func strings(for now: Date) -> (date: String, time: String, datetime: String) {
            date.timeZone = .current
            time.timeZone = .current
            datetime.timeZone = .current
            return (date.string(from: now), time.string(from: now), datetime.string(from: now))
        }
    }
}

public enum QuicklinkStore {
    public enum StoreError: LocalizedError, Equatable {
        case unreadable(String)
        case malformed(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let message):
                return "Could not read quicklinks.toml: \(message)"
            case .malformed(let message):
                return "quicklinks.toml is not valid TOML: \(message)"
            }
        }
    }

    /// A missing file is an empty list. Rows with a missing title or an unsafe
    /// URL template are skipped; a file that is not valid TOML throws so the
    /// caller can report it instead of offering an empty list silently.
    public static func load(from url: URL) throws -> [Quicklink] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw StoreError.unreadable(error.localizedDescription)
        }
        let table: TOMLTable
        do {
            table = try TOMLTable(string: text)
        } catch {
            throw StoreError.malformed(String(describing: error))
        }
        guard let entries = table["quicklink"]?.array else { return [] }
        return entries.compactMap { value in
            guard let row = value.table,
                  let title = row["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty,
                  let template = row["url"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  QuicklinkTemplate.validationError(for: template) == nil else { return nil }
            let keyword = (row["keyword"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let keywords = row["keywords"]?.array?
                .compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty } ?? []
            return Quicklink(title: title, url: template, keyword: keyword, keywords: keywords)
        }
    }
}
