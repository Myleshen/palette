import Foundation

/// Free-form tags attached to clipboard history rows. Tags are stored
/// comma-separated in SQLite and compared case/diacritic-insensitively through
/// `Ranking.normalize`.
public enum ClipboardKeywords {
    public static let maxCount = 20
    public static let maxLength = 32

    /// Splits comma or whitespace separated input, trims each tag, drops a
    /// leading `#`, removes duplicates and caps length and count.
    public static func normalize(_ raw: String) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for piece in raw.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            var tag = String(piece).trimmingCharacters(in: .whitespacesAndNewlines)
            while tag.hasPrefix("#") { tag.removeFirst() }
            guard !tag.isEmpty else { continue }
            if tag.count > maxLength { tag = String(tag.prefix(maxLength)) }
            let key = Ranking.normalize(tag)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(tag)
            if result.count == maxCount { break }
        }
        return result
    }

    public static func serialize(_ tags: [String]) -> String {
        normalize(tags.joined(separator: ",")).joined(separator: ",")
    }

    public static func parse(stored: String) -> [String] {
        normalize(stored)
    }
}
