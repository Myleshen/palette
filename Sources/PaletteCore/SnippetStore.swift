import Foundation
import TOMLKit

public struct SnippetRecord: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var keywords: [String]
    public var text: String
    public var language: String?
    /// Typed token that auto-expands this snippet when followed by a delimiter.
    public var trigger: String?

    public init(
        id: String,
        title: String,
        keywords: [String] = [],
        text: String,
        language: String? = nil,
        trigger: String? = nil
    ) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.text = text
        self.language = language
        self.trigger = trigger
    }
}

public enum SnippetStoreError: Error, LocalizedError, Equatable {
    case invalidTOML
    case readFailed
    case writeFailed
    case notFound
    case invalidTitle
    case invalidContent
    case invalidTrigger

    public var errorDescription: String? {
        switch self {
        case .invalidTOML:
            return "Snippets file is not valid TOML"
        case .readFailed:
            return "Could not read snippets file"
        case .writeFailed:
            return "Could not write snippets file"
        case .notFound:
            return "Snippet not found"
        case .invalidTitle:
            return "Snippet title must not be empty"
        case .invalidContent:
            return "Snippet content must not contain NUL characters"
        case .invalidTrigger:
            return "Snippet trigger must be a single token of at most 32 printable characters"
        }
    }
}

/// Reads and writes `snippets.toml` using the same on-disk `[[snippet]]` layout
/// as the Snippets plugin, without depending on SnippetsPluginCore.
public struct SnippetStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    // MARK: Load

    public func load() throws -> [SnippetRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let text: String
        do {
            text = try String(contentsOf: fileURL, encoding: .utf8)
        } catch {
            throw SnippetStoreError.readFailed
        }
        let table: TOMLTable
        do {
            table = try TOMLTable(string: text)
        } catch {
            throw SnippetStoreError.invalidTOML
        }
        guard let rawSnippets = table["snippet"] else { return [] }
        guard let entries = rawSnippets.array else {
            throw SnippetStoreError.invalidTOML
        }
        return entries.enumerated().compactMap { index, value in
            guard let row = value.table,
                  let title = row["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty,
                  let body = row["text"]?.string else { return nil }
            let keywords = row["keywords"]?.array?.compactMap { $0.string } ?? []
            let language = row["language"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            return SnippetRecord(
                id: "\(index)-\(title)",
                title: title,
                keywords: keywords,
                text: body,
                language: (language?.isEmpty ?? true) ? nil : language,
                trigger: SnippetTrigger.normalize(row["trigger"]?.string)
            )
        }
    }

    public func list() throws -> [SnippetRecord] {
        try load()
    }

    // MARK: Render and save

    public static func render(_ records: [SnippetRecord]) -> String {
        var lines: [String] = []
        for (index, snippet) in records.enumerated() {
            if index > 0 { lines.append("") }
            lines.append("[[snippet]]")
            lines.append("title = \(quote(snippet.title))")
            lines.append("keywords = [\(snippet.keywords.map(quote).joined(separator: ", "))]")
            if let trigger = snippet.trigger, !trigger.isEmpty {
                lines.append("trigger = \(quote(trigger))")
            }
            lines.append("text = \(quote(snippet.text))")
            if let language = snippet.language, !language.isEmpty {
                lines.append("language = \(quote(language))")
            }
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    public static func renderTOML(_ records: [SnippetRecord]) -> String {
        render(records)
    }

    /// TOML basic-string escaping; control characters use `\uXXXX` so a pasted
    /// CR, tab or NUL never produces a file that fails to parse.
    public static func quote(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            case "\u{08}": escaped += "\\b"
            case "\u{0C}": escaped += "\\f"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    escaped += String(format: "\\u%04X", scalar.value)
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return "\"\(escaped)\""
    }

    public func save(_ records: [SnippetRecord]) throws {
        // TOMLKit's C parser truncates strings at an escaped U+0000, so refuse
        // NUL instead of silently writing a file that loads back truncated.
        for record in records {
            let strings = [record.title, record.text, record.language ?? "", record.trigger ?? ""] + record.keywords
            if strings.contains(where: { $0.contains("\0") }) {
                throw SnippetStoreError.invalidContent
            }
        }
        // Never overwrite a file we could not parse or read.
        if FileManager.default.fileExists(atPath: fileURL.path) {
            _ = try load()
        }
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw SnippetStoreError.writeFailed
        }
        let output = Self.render(records)
        do {
            try output.write(to: fileURL, atomically: true, encoding: .utf8)
        } catch {
            throw SnippetStoreError.writeFailed
        }
    }

    // MARK: Mutation helpers

    /// Parses the trigger argument: nil clears it, an empty string clears it,
    /// and anything else must be a valid trigger token or `invalidTrigger` is
    /// thrown rather than silently dropping the value.
    public static func validatedTrigger(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        guard let trigger = SnippetTrigger.normalize(trimmed) else {
            throw SnippetStoreError.invalidTrigger
        }
        return trigger
    }

    @discardableResult
    public func save(
        id: String?,
        title: String,
        text: String,
        keywords: [String],
        language: String?,
        trigger: String? = nil
    ) throws -> SnippetRecord {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw SnippetStoreError.invalidTitle }
        let normalizedKeywords = keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedLanguage = (trimmedLanguage?.isEmpty ?? true) ? nil : trimmedLanguage
        let normalizedTrigger = try Self.validatedTrigger(trigger)

        var records = try load()
        let savedIndex: Int
        if let id {
            let normalizedID = Self.normalizeID(id)
            guard let index = records.firstIndex(where: { $0.id == normalizedID }) else {
                throw SnippetStoreError.notFound
            }
            records[index] = SnippetRecord(
                id: records[index].id,
                title: trimmedTitle,
                keywords: normalizedKeywords,
                text: text,
                language: normalizedLanguage,
                trigger: normalizedTrigger
            )
            savedIndex = index
        } else {
            savedIndex = records.count
            records.append(SnippetRecord(
                id: "\(savedIndex)-\(trimmedTitle)",
                title: trimmedTitle,
                keywords: normalizedKeywords,
                text: text,
                language: normalizedLanguage,
                trigger: normalizedTrigger
            ))
        }

        let reindexed = records.enumerated().map { index, record in
            SnippetRecord(
                id: "\(index)-\(record.title)",
                title: record.title,
                keywords: record.keywords,
                text: record.text,
                language: record.language,
                trigger: record.trigger
            )
        }
        try save(reindexed)
        return reindexed[savedIndex]
    }

    @discardableResult
    public func delete(id: String) throws -> SnippetRecord {
        let normalizedID = Self.normalizeID(id)
        var records = try load()
        guard let index = records.firstIndex(where: { $0.id == normalizedID }) else {
            throw SnippetStoreError.notFound
        }
        let removed = records.remove(at: index)
        let reindexed = records.enumerated().map { index, record in
            SnippetRecord(
                id: "\(index)-\(record.title)",
                title: record.title,
                keywords: record.keywords,
                text: record.text,
                language: record.language,
                trigger: record.trigger
            )
        }
        try save(reindexed)
        return removed
    }

    private static func normalizeID(_ id: String) -> String {
        id.hasPrefix("snip:") ? String(id.dropFirst(5)) : id
    }
}
