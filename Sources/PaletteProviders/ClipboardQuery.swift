import Foundation
import PaletteCore

/// Parsed clipboard browser query. Filters (`kind:image`, `tag:work`,
/// `pin:true`, `is:pinned`, bare `text:`) narrow the candidates; every other
/// word, including "images", stays ordinary fuzzy search text.
struct ClipboardQuery: Equatable, Sendable {
    var terms: [String] = []
    var kind: ClipboardKind?
    var tags: [String] = []
    var pinned: Bool?

    var hasFilters: Bool { kind != nil || !tags.isEmpty || pinned != nil }

    static func parse(_ raw: String) -> ClipboardQuery {
        var query = ClipboardQuery()
        for token in raw.split(whereSeparator: \.isWhitespace).map(String.init) {
            if token.hasPrefix("#"), token.count > 1 {
                query.tags.append(contentsOf: foldedTags(String(token.dropFirst())))
                continue
            }
            guard let colon = token.firstIndex(of: ":") else {
                query.terms.append(token)
                continue
            }
            let key = token[..<colon].lowercased()
            let value = String(token[token.index(after: colon)...])
            let folded = value.lowercased()
            switch key {
            case "kind":
                if let parsedKind = parseKind(folded) {
                    query.kind = parsedKind
                } else {
                    query.terms.append(token)
                }
            case "tag":
                let tags = foldedTags(value)
                if tags.isEmpty { query.terms.append(token) } else { query.tags.append(contentsOf: tags) }
            case "pin", "pinned":
                if value.isEmpty {
                    query.pinned = true
                } else if let pinned = bool(folded) {
                    query.pinned = pinned
                } else {
                    query.terms.append(token)
                }
            case "is":
                switch folded {
                case "pinned", "pin": query.pinned = true
                case "unpinned": query.pinned = false
                default:
                    if let parsedKind = parseKind(folded) {
                        query.kind = parsedKind
                    } else {
                        query.terms.append(token)
                    }
                }
            case "text", "image", "images", "files":
                if value.isEmpty || bool(folded) == true {
                    query.kind = parseKind(key == "images" ? "image" : key)
                } else {
                    query.terms.append(token)
                }
            default:
                query.terms.append(token)
            }
        }
        return query
    }

    func matches(_ entryKind: ClipboardKind, pinned entryPinned: Bool, keywords entryKeywords: [String]) -> Bool {
        if let kind, kind != entryKind { return false }
        if let pinned, pinned != entryPinned { return false }
        for tag in tags where !entryKeywords.contains(tag) { return false }
        return true
    }

    private static func foldedTags(_ raw: String) -> [String] {
        ClipboardKeywords.normalize(raw).map(Ranking.normalize).filter { !$0.isEmpty }
    }

    private static func parseKind(_ value: String) -> ClipboardKind? {
        switch value {
        case "text": return .text
        case "image", "images": return .image
        case "files", "file": return .files
        default: return nil
        }
    }

    private static func bool(_ value: String) -> Bool? {
        switch value {
        case "true", "yes", "1", "on": return true
        case "false", "no", "0", "off": return false
        default: return nil
        }
    }
}
