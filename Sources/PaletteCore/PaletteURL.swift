import Foundation

/// The small, explicit allowlist of `palette://` links Palette understands.
/// Nothing here runs a shell or opens an arbitrary application.
public enum PaletteURLCommand: Equatable, Sendable {
    /// `palette://search?q=<text>` opens the launcher pre-filled.
    case search(query: String)
    /// `palette://provider/<trigger>?q=<text>` opens one provider trigger.
    case provider(trigger: String, query: String)
    /// `palette://quicklink/<keyword>?arg=<text>` opens the quicklink resolved
    /// for that keyword with its argument pre-filled.
    case quicklink(keyword: String, argument: String)
}

public enum PaletteURL {
    public static let scheme = "palette"
    public static let maxInputLength = 4096
    public static let maxArgumentLength = 2000
    public static let quicklinkTrigger = "ql"

    /// Parses a `palette://` URL. Unknown hosts, missing or oversized values,
    /// control characters and malformed trigger tokens return nil.
    public static func parse(_ raw: String) -> PaletteURLCommand? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxInputLength,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == scheme else { return nil }
        let host = (components.host ?? "").lowercased()
        let items = components.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            items.first { $0.name.lowercased() == name }?.value
        }
        func clean(_ value: String, allowEmpty: Bool) -> String? {
            guard value.count <= maxArgumentLength else { return nil }
            if value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                return nil
            }
            if !allowEmpty, value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nil
            }
            return value
        }
        func pathToken() -> String? {
            let parts = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard parts.count == 1, isValidToken(parts[0]) else { return nil }
            return parts[0]
        }

        switch host {
        case "search":
            guard let query = queryValue("q").flatMap({ clean($0, allowEmpty: false) }) else { return nil }
            return .search(query: query)
        case "provider":
            guard let trigger = pathToken() else { return nil }
            let rawQuery = queryValue("q") ?? ""
            guard let query = clean(rawQuery, allowEmpty: true) else { return nil }
            return .provider(trigger: trigger, query: query)
        case "quicklink":
            guard let keyword = pathToken() else { return nil }
            let rawArgument = queryValue("arg") ?? ""
            guard let argument = clean(rawArgument, allowEmpty: true) else { return nil }
            return .quicklink(keyword: keyword, argument: argument)
        default:
            return nil
        }
    }

    /// Trigger words and quicklink keywords follow the same rule as provider
    /// aliases: one bare token, no path separators or whitespace.
    public static func isValidToken(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 64
            && value.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    }

    /// The internal launcher query a parsed link opens.
    public static func query(
        for command: PaletteURLCommand,
        prefix: String,
        quicklinkTrigger: String = PaletteURL.quicklinkTrigger
    ) -> String {
        let effectivePrefix = prefix.isEmpty ? "/" : prefix
        switch command {
        case .search(let query):
            return query
        case .provider(let trigger, let query):
            return effectivePrefix + trigger + (query.isEmpty ? " " : " " + query)
        case .quicklink(let keyword, let argument):
            let trimmed = argument.trimmingCharacters(in: .whitespacesAndNewlines)
            return effectivePrefix + quicklinkTrigger + " " + keyword + (trimmed.isEmpty ? "" : " " + trimmed)
        }
    }
}
