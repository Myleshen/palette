import Foundation
import PaletteCore
import PalettePluginSDK
import TOMLKit

/// Host services the snippet plugin needs. The executable adapts this to
/// `PluginContext`; tests use an in-memory double.
public protocol SnippetsHost: Sendable {
    func readClipboard() async throws -> String
    func writeClipboard(_ text: String) async throws
    func notify(_ message: String) async throws
}

/// User snippets with safe, deterministic placeholder expansion. Snippets live
/// in `$PALETTE_CONFIG_DIR/snippets.toml`; nothing is executed.
public struct SnippetsCore: Sendable {
    public struct Snippet: Identifiable, Equatable, Sendable {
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

    /// Custom action ids `invoke` handles; `snippet-scratch` stays host-side.
    public static let handledCustomActions: Set<String> = ["snippet-copy", "snippet-raw"]
    public static let hostHandledCustomActions: Set<String> = ["snippet-scratch"]

    public let fileURL: URL
    private let cache = Cache()

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var key: String?
        private var snippets: [SnippetsCore.Snippet]?

        func value(for key: String) -> [SnippetsCore.Snippet]? {
            lock.lock()
            defer { lock.unlock() }
            guard self.key == key else { return nil }
            return snippets
        }

        func store(_ snippets: [SnippetsCore.Snippet], for key: String) {
            lock.lock()
            self.key = key
            self.snippets = snippets
            lock.unlock()
        }

        func clear() {
            lock.lock()
            key = nil
            snippets = nil
            lock.unlock()
        }
    }

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    private static func fileKey(_ url: URL) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return "missing"
        }
        let mtime = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        return "\(mtime)|\(size)"
    }

    // MARK: - Search and rows

    public func search(query: String, isBound: Bool, host: any SnippetsHost) async throws -> [PluginRow] {
        let snippets = load()
        guard !snippets.isEmpty else { return isBound ? [setupRow()] : [] }
        let matched = Self.filter(snippets, query: query)
        let clipboard = try await clipboardIfNeeded(for: matched.map(\.text), host: host)
        return matched.map { row(for: $0, clipboard: clipboard) }
    }

    private static func filter(_ snippets: [Snippet], query: String) -> [Snippet] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return snippets }
        return snippets.filter { snippet in
            let haystack = ([snippet.title, snippet.trigger ?? ""] + snippet.keywords + [snippet.text])
                .joined(separator: " ")
            return Ranking.score(query: trimmed, candidate: haystack) != nil
        }
    }

    private func clipboardIfNeeded(for texts: [String], host: any SnippetsHost) async throws -> String {
        guard texts.contains(where: { $0.contains("{{clipboard}}") }) else { return "" }
        return try await host.readClipboard()
    }

    private func row(for snippet: Snippet, clipboard: String) -> PluginRow {
        let preview = SnippetExpansion.expand(snippet.text, clipboard: clipboard)
        return PluginRow(
            id: "snip:\(snippet.id)",
            title: snippet.title,
            subtitle: String(snippet.text.replacingOccurrences(of: "\n", with: " ").prefix(120)),
            icon: .symbol("text.badge"),
            badge: "SNIPPET",
            score: 1_000,
            preview: .text(preview),
            body: snippet.text,
            language: snippet.language,
            placeholders: Self.placeholders(in: snippet.text),
            actions: [
                // Enter pastes; expansion is already resolved above.
                PluginAction(id: "snippet-paste", title: "Paste", kind: "paste_text", value: .string(preview)),
                PluginAction(id: "snippet-copy", title: "Copy Expanded", kind: "custom", value: .string(snippet.text)),
                PluginAction(id: "snippet-raw", title: "Copy Raw", kind: "custom", value: .string(snippet.text)),
                PluginAction(id: "snippet-scratch", title: "Open Expanded in Scratchpad", kind: "custom", value: .string(snippet.text)),
            ]
        )
    }

    private func setupRow() -> PluginRow {
        PluginRow(
            id: "snip:setup",
            title: "Add a snippet",
            subtitle: "Create \(fileURL.path)",
            icon: .symbol("doc.badge.plus"),
            badge: "SETUP",
            score: 10_000,
            preview: .text(Self.example),
            actions: [
                PluginAction(
                    id: "open",
                    title: "Open Snippets File",
                    kind: "open_path_with",
                    value: .object(["path": .string(fileURL.path), "create": .string("true")])
                ),
            ]
        )
    }

    // MARK: - Invoke

    public func invoke(
        actionID: String,
        actionValue: JSONValue?,
        host: any SnippetsHost
    ) async throws -> PluginInvokeResult {
        switch actionID {
        case "snippet-copy":
            guard let raw = actionValue?.stringValue else { return PluginInvokeResult() }
            let clipboard = raw.contains("{{clipboard}}") ? try await host.readClipboard() : ""
            let expanded = SnippetExpansion.expand(raw, clipboard: clipboard)
            try await host.writeClipboard(expanded)
            try await host.notify("Snippet copied")
            return PluginInvokeResult()
        case "snippet-raw":
            guard let raw = actionValue?.stringValue else { return PluginInvokeResult() }
            try await host.writeClipboard(raw)
            try await host.notify("Snippet copied")
            return PluginInvokeResult()
        default:
            return PluginInvokeResult()
        }
    }

    // MARK: - Capability operations

    public func capabilityList(params: JSONValue?, host: any SnippetsHost) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        let query = object["query"]?.stringValue ?? ""
        let snippets = try loadOrThrow()
        var matched = Self.filter(snippets, query: query)
        if let limit = object["limit"]?.intValue {
            matched = Array(matched.prefix(max(0, limit)))
        }
        let clipboard = try await clipboardIfNeeded(for: matched.map(\.text), host: host)
        return .object([
            "items": .array(matched.map { row(for: $0, clipboard: clipboard).jsonValue }),
        ])
    }

    public func capabilityExpand(params: JSONValue?, host: any SnippetsHost) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        var raw: String?
        if let text = object["text"]?.stringValue {
            raw = text
        } else if let id = object["id"]?.stringValue, !id.isEmpty {
            let normalized = Self.normalizeID(id)
            let snippets = try loadOrThrow()
            guard let snippet = snippets.first(where: { $0.id == normalized }) else {
                throw JSONRPCError(code: .invalidParams, message: "snippets.expand: unknown snippet id '\(id)'")
            }
            raw = snippet.text
        }
        guard let raw else {
            throw JSONRPCError(code: .invalidParams, message: "snippets.expand needs text or id")
        }
        let clipboard: String
        if let supplied = object["clipboard"]?.stringValue {
            clipboard = supplied
        } else if raw.contains("{{clipboard}}") {
            clipboard = try await host.readClipboard()
        } else {
            clipboard = ""
        }
        return .object([
            "text": .string(SnippetExpansion.expand(raw, clipboard: clipboard)),
        ])
    }

    public func capabilitySave(params: JSONValue?) throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        guard let rawTitle = object["title"]?.stringValue else {
            throw JSONRPCError(code: .invalidParams, message: "snippets.save needs a title")
        }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "snippets.save title must not be empty")
        }
        guard let text = object["text"]?.stringValue else {
            throw JSONRPCError(code: .invalidParams, message: "snippets.save needs text")
        }
        var keywordsUpdate: [String]?
        if let rawKeywords = object["keywords"] {
            guard let array = rawKeywords.arrayValue,
                  array.allSatisfy({ $0.stringValue != nil }) else {
                throw JSONRPCError(code: .invalidParams, message: "snippets.save keywords must be an array of strings")
            }
            keywordsUpdate = array.compactMap(\.stringValue)
        }
        var languageProvided = false
        var languageValue: String?
        if let rawLanguage = object["language"] {
            languageProvided = true
            if case .null = rawLanguage {
                languageValue = nil
            } else if let string = rawLanguage.stringValue {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                languageValue = trimmed.isEmpty ? nil : trimmed
            } else {
                throw JSONRPCError(code: .invalidParams, message: "snippets.save language must be a string")
            }
        }
        var triggerProvided = false
        var triggerValue: String?
        if let rawTrigger = object["trigger"] {
            triggerProvided = true
            if case .null = rawTrigger {
                triggerValue = nil
            } else if let string = rawTrigger.stringValue {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    triggerValue = nil
                } else if let normalized = SnippetTrigger.normalize(trimmed) {
                    triggerValue = normalized
                } else {
                    throw JSONRPCError(
                        code: .invalidParams,
                        message: "snippets.save trigger must be one printable token without whitespace (at most 32 characters)"
                    )
                }
            } else {
                throw JSONRPCError(code: .invalidParams, message: "snippets.save trigger must be a string or null")
            }
        }

        var snippets = try loadOrThrow()
        if let rawID = object["id"]?.stringValue, !rawID.isEmpty {
            let normalized = Self.normalizeID(rawID)
            guard let index = snippets.firstIndex(where: { $0.id == normalized }) else {
                throw JSONRPCError(code: .invalidParams, message: "snippets.save: unknown snippet id '\(rawID)'")
            }
            let existing = snippets[index]
            let updated = Snippet(
                id: "\(index)-\(title)",
                title: title,
                keywords: keywordsUpdate ?? existing.keywords,
                text: text,
                language: languageProvided ? languageValue : existing.language,
                trigger: triggerProvided ? triggerValue : existing.trigger
            )
            snippets[index] = updated
            try write(snippets)
            return .object([
                "id": .string(updated.id),
                "ok": .bool(true),
            ])
        }
        let index = snippets.count
        let created = Snippet(
            id: "\(index)-\(title)",
            title: title,
            keywords: keywordsUpdate ?? [],
            text: text,
            language: languageValue,
            trigger: triggerValue
        )
        snippets.append(created)
        try write(snippets)
        return .object([
            "id": .string(created.id),
            "ok": .bool(true),
        ])
    }

    // MARK: - Storage

    /// Old search behavior: unreadable or malformed files simply yield no
    /// snippets. Mutating capability ops use `loadOrThrow` so a broken file is
    /// reported instead of overwritten.
    public func load() -> [Snippet] {
        (try? loadOrThrow()) ?? []
    }

    public func loadOrThrow() throws -> [Snippet] {
        let key = Self.fileKey(fileURL)
        if let cached = cache.value(for: key) { return cached }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cache.store([], for: key)
            return []
        }
        let text: String
        do {
            text = try String(contentsOf: fileURL, encoding: .utf8)
        } catch {
            throw JSONRPCError(code: .internalError, message: "Could not read \(fileURL.path): \(error.localizedDescription)")
        }
        let table: TOMLTable
        do {
            table = try TOMLTable(string: text)
        } catch {
            throw JSONRPCError(code: .internalError, message: "snippets.toml is not valid TOML: \(error.localizedDescription)")
        }
        let snippets = Self.snippets(from: table)
        cache.store(snippets, for: key)
        return snippets
    }

    private static func snippets(from table: TOMLTable) -> [Snippet] {
        guard let entries = table["snippet"]?.array else { return [] }
        return entries.enumerated().compactMap { index, value in
            guard let row = value.table,
                  let title = row["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty,
                  let body = row["text"]?.string else { return nil }
            let keywords = row["keywords"]?.array?.compactMap { $0.string } ?? []
            let language = row["language"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Snippet(
                id: "\(index)-\(title)",
                title: title,
                keywords: keywords,
                text: body,
                language: (language?.isEmpty ?? true) ? nil : language,
                trigger: SnippetTrigger.normalize(row["trigger"]?.string)
            )
        }
    }

    private func write(_ snippets: [Snippet]) throws {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw JSONRPCError(code: .internalError, message: "Could not create \(directory.path): \(error.localizedDescription)")
        }
        var lines: [String] = []
        for (index, snippet) in snippets.enumerated() {
            if index > 0 { lines.append("") }
            lines.append("[[snippet]]")
            lines.append("title = \(Self.quote(snippet.title))")
            lines.append("keywords = [\(snippet.keywords.map(Self.quote).joined(separator: ", "))]")
            if let trigger = snippet.trigger, !trigger.isEmpty {
                lines.append("trigger = \(Self.quote(trigger))")
            }
            lines.append("text = \(Self.quote(snippet.text))")
            if let language = snippet.language, !language.isEmpty {
                lines.append("language = \(Self.quote(language))")
            }
        }
        let output = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        do {
            try output.write(to: fileURL, atomically: true, encoding: .utf8)
        } catch {
            throw JSONRPCError(code: .internalError, message: "Could not write \(fileURL.path): \(error.localizedDescription)")
        }
        cache.clear()
    }

    private static func normalizeID(_ id: String) -> String {
        id.hasPrefix("snip:") ? String(id.dropFirst(5)) : id
    }

    /// TOML basic-string escaping; control characters use `\uXXXX` so a pasted
    /// CR, tab or NUL never produces a file that fails to parse.
    static func quote(_ value: String) -> String {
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

    // MARK: - Placeholders

    public static let placeholderNames: [String] = [
        "date", "time", "datetime", "clipboard", "uuid", "home", "user", "cursor",
    ]

    /// Known placeholder names in order of first appearance, deduplicated.
    public static func placeholders(in text: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        var searchStart = text.startIndex
        while let open = text.range(of: "{{", range: searchStart..<text.endIndex) {
            guard let close = text.range(of: "}}", range: open.upperBound..<text.endIndex) else { break }
            let name = String(text[open.upperBound..<close.lowerBound])
            if placeholderNames.contains(name), seen.insert(name).inserted {
                result.append(name)
            }
            searchStart = close.upperBound
        }
        return result
    }

    public static let example = """
    # ~/.config/palette/snippets.toml
    #
    # [[snippet]]
    # title = "Email signature"
    # keywords = ["mail", "signature"]
    # trigger = ";sig"
    # text = "Best,\nMyles\n{{date}}{{cursor}}"
    #
    # Placeholders:
    #   {{date}} {{time}} {{datetime}} {{clipboard}} {{uuid}} {{home}} {{user}} {{cursor}}
    #
    # Type a trigger followed by a space, tab or newline in any app to expand it.
    # Turn on Settings > General > Snippets (or [snippets] auto_expand in config.toml).
    """
}
