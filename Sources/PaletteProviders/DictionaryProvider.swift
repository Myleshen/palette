import CoreServices
import Foundation
import PaletteCore

/// Dictionary lookup through the system dictionary services. No network, no
/// API key; the definition comes from the dictionaries installed on this Mac.
public final class DictionaryProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "dict",
        name: "Dictionary",
        trigger: "dict",
        isGlobal: false,
        priority: 56,
        icon: "symbol:book"
    )

    public typealias Lookup = @Sendable (String) async -> String?

    private let lookup: Lookup

    public init(lookup: @escaping Lookup = { await DictionaryProvider.systemLookup($0) }) {
        self.lookup = lookup
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let word = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else {
            return [Self.message(
                id: "dict-hint",
                title: "Look up a word",
                subtitle: "Type a word or phrase after /dict",
                icon: "book"
            )]
        }
        let definition = await lookup(word)
        guard let formatted = Self.format(definition: definition) else {
            return [Self.message(
                id: "dict-missing",
                title: "No definition for “\(Self.truncate(Self.singleLine(word), to: 48))”",
                subtitle: "Check the spelling or try another word",
                icon: "book.closed"
            )]
        }
        return [PaletteItem(
            id: "dict:\(word.lowercased())",
            title: formatted.title,
            subtitle: formatted.subtitle,
            icon: .symbol("book"),
            badge: "DICT",
            group: descriptor.name,
            score: 1_000,
            actions: [
                PaletteAction(id: "copy-definition", title: "Copy Definition", kind: .copyText, value: .text(formatted.preview)),
                PaletteAction(id: "copy-word", title: "Copy Word", kind: .copyText, value: .text(word)),
            ],
            preview: .text(formatted.preview),
            providerID: descriptor.id,
            providerName: descriptor.name
        )]
    }

    // MARK: - Pure helpers

    public static func systemLookup(_ word: String) async -> String? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let range = CFRange(location: 0, length: (trimmed as NSString).length)
        return DCSCopyTextDefinition(nil, trimmed as CFString, range)?
            .takeRetainedValue() as String?
    }

    /// Collapses all whitespace runs, including newlines, into single spaces.
    public static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func truncate(_ text: String, to limit: Int) -> String {
        guard text.count > limit, limit > 0 else { return text }
        return String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Empty or whitespace-only output is no definition. Otherwise the
    /// definition is folded to one line and split into a row title and a
    /// longer subtitle; the preview keeps the original line breaks.
    public static func format(definition: String?) -> (title: String, subtitle: String, preview: String)? {
        guard let raw = definition?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let line = singleLine(raw)
        guard !line.isEmpty else { return nil }
        let title = truncate(line, to: 96)
        let subtitleText = line.count > 96 ? truncate(String(line.dropFirst(96)).trimmingCharacters(in: .whitespaces), to: 160) : "Copy to clipboard"
        return (title, subtitleText, raw)
    }

    private static func message(id: String, title: String, subtitle: String, icon: String) -> PaletteItem {
        PaletteItem(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(icon),
            score: 10_000,
            actions: [],
            providerID: "dict",
            providerName: "Dictionary"
        )
    }
}
