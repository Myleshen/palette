import Foundation
import PaletteCore

public final class EmojiProvider: PaletteProvider, ActionObservingProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "emoji",
        name: "Emoji",
        trigger: "emoji",
        isGlobal: false,
        priority: 15,
        icon: "symbol:face.smiling"
    )

    /// Every emoji macOS itself knows about, with the system names so searches
    /// like "crying" or "heart hands" land on the same pick as Character Viewer.
    private static let entries = EmojiCatalog.searchIndex

    private let usage: EmojiUsageStore

    public init(usageStore: EmojiUsageStore = EmojiUsageStore()) {
        self.usage = usageStore
    }

    public convenience init(usageFile: URL) {
        self.init(usageStore: EmojiUsageStore(fileURL: usageFile))
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = max(1, min(request.limit, 5_000))

        if query.isEmpty {
            // Recently and frequently used emoji first, then the catalog order.
            let ranked = Self.entries.enumerated().map { index, emoji in
                (emoji: emoji, index: index, boost: usage.boost(for: emoji.glyph))
            }
            let ordered = ranked.sorted { lhs, rhs in
                if abs(lhs.boost - rhs.boost) > 0.0001 { return lhs.boost > rhs.boost }
                return lhs.index < rhs.index
            }
            return ordered.prefix(limit).map { item(for: $0.emoji, score: $0.boost) }
        }

        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let foldedTerms = terms.map(Ranking.normalize)
        let loweredTerms = terms.map { $0.lowercased() }
        var literalMatches: [(index: Int, emoji: EmojiSearchEntry, score: Double)] = []
        var fuzzyMatches: [(index: Int, emoji: EmojiSearchEntry, score: Double)] = []
        for (index, emoji) in Self.entries.enumerated() {
            var total: Double = 0
            var literal = true
            var matchedAll = true

            for (termIndex, term) in foldedTerms.enumerated() {
                var best: Double?
                for field in [emoji.foldedName, emoji.foldedAppleName, emoji.foldedGroup] where !field.isEmpty {
                    if let score = Ranking.score(foldedTerm: term, foldedCandidate: field) {
                        best = max(best ?? score, score)
                    }
                }
                guard let best else {
                    matchedAll = false
                    break
                }
                total += best
                if !emoji.searchText.contains(loweredTerms[termIndex]) { literal = false }
            }
            guard matchedAll else { continue }
            let boost = usage.boost(for: emoji.glyph)
            if literal {
                literalMatches.append((index, emoji, total + boost))
            } else {
                fuzzyMatches.append((index, emoji, total + boost))
            }
        }

        // "dragon" also happens to be a subsequence of "Red Triangle Pointed
        // Up". When literal names exist, they are the answer; fuzzy
        // abbreviations such as "drgn" are only used as a fallback.
        var matches = literalMatches.isEmpty ? fuzzyMatches : literalMatches
        matches.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.0001 { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }
        return matches.prefix(limit).map { item(for: $0.emoji, score: $0.score) }
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {}

    /// Paste and copy are host-handled, so the host reports them here.
    public func didPerform(item: PaletteItem, action: PaletteAction) async {
        guard action.kind == .pasteText || action.kind == .copyText else { return }
        usage.record(glyph: item.id)
    }

    private func item(for emoji: EmojiSearchEntry, score: Double) -> PaletteItem {
        let label = (emoji.appleName.isEmpty ? emoji.name : emoji.appleName).capitalized
        // The group already reads in the subtitle; a badge would print it twice.
        let detail = emoji.group.isEmpty ? "Paste emoji" : emoji.group
        return PaletteItem(
            id: emoji.glyph,
            title: "\(emoji.glyph)  \(label)",
            subtitle: detail,
            icon: .symbol("face.smiling"),
            score: score,
            actions: [
                PaletteAction(id: "paste-emoji", title: "Paste Emoji", kind: .pasteText, value: .text(emoji.glyph)),
                PaletteAction(id: "copy-emoji", title: "Copy Emoji", kind: .copyText, value: .text(emoji.glyph)),
            ],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }
}
