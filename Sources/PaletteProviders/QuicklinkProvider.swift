import Foundation
import PaletteCore
import PalettePlatform

/// URL templates with arguments from `~/.config/palette/quicklinks.toml`.
/// `/ql` lists them; `/ql <keyword> <arguments>` resolves one directly, and a
/// plain query that starts with a keyword resolves it too. Links open in a
/// normal browser window (no web-app mode).
public final class QuicklinkProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "quicklink",
        name: "Quicklinks",
        trigger: "ql",
        isGlobal: true,
        priority: 45,
        icon: "symbol:link",
        keywords: ["quicklink", "url", "template"]
    )

    private let fileURL: URL
    private let bridge: HostBridge
    private let cacheLock = NSLock()
    private var cached: (key: String, links: [Quicklink])?

    public init(
        fileURL: URL = PalettePaths.resolve().quicklinksFile,
        bridge: HostBridge
    ) {
        self.fileURL = fileURL
        self.bridge = bridge
    }

    private func loadQuicklinks() throws -> [Quicklink] {
        let key = Self.fileKey(fileURL)
        cacheLock.lock()
        if let cached, cached.key == key {
            let links = cached.links
            cacheLock.unlock()
            return links
        }
        cacheLock.unlock()
        let loaded = try QuicklinkStore.load(from: fileURL)
        cacheLock.lock()
        cached = (key, loaded)
        cacheLock.unlock()
        return loaded
    }

    private static func fileKey(_ url: URL) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return "missing"
        }
        let mtime = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        return "\(mtime)|\(size)"
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let links: [Quicklink]
        do {
            links = try loadQuicklinks()
        } catch {
            // Settings and the setup row surface the file; searching only logs
            // it so a broken file does not fail every query.
            Log.shared.warn(error.localizedDescription, source: "quicklink")
            return request.isBound ? [setupRow(parseError: error.localizedDescription)] : []
        }
        guard !links.isEmpty else {
            return request.isBound ? [setupRow(parseError: nil)] : []
        }
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Global providers run on every plain search; an empty query should
        // not fill the launcher with every quicklink.
        if !request.isBound && query.isEmpty { return [] }

        let clipboard: String
        if links.contains(where: { Self.usesClipboard($0.url) }) {
            clipboard = await bridge.readClipboard(kind: .text, concealedOk: false)?.text ?? ""
        } else {
            clipboard = ""
        }
        let context = QuicklinkExpansion(clipboard: clipboard)

        if let resolved = Self.resolveKeyword(query, links: links) {
            return [Self.item(
                for: resolved.link,
                arguments: resolved.arguments,
                context: context,
                provider: descriptor,
                score: 2_000
            )]
        }

        if request.terms.isEmpty {
            guard request.isBound else { return [] }
            return links.map { Self.item(for: $0, arguments: "", context: context, provider: descriptor) }
        }

        return links.compactMap { link in
            let haystack = ([link.title, link.keyword] + link.keywords + [link.url]).joined(separator: " ")
            guard Ranking.score(terms: request.terms, candidate: haystack) != nil else { return nil }
            return Self.item(for: link, arguments: "", context: context, provider: descriptor)
        }
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        // `.openURL` and `.copyText` actions are performed by the host; the
        // prompt-for-arguments flow is handled there too so success hides the
        // panel and failures stay visible in it.
    }

    // MARK: - Parsing

    /// `/ql gh palette ui` -> the link addressed by `gh` with arguments
    /// `palette ui`. Title-only links match when the title is one token.
    static func resolveKeyword(_ query: String, links: [Quicklink]) -> (link: Quicklink, arguments: String)? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let token = String(trimmed.prefix { !$0.isWhitespace })
        guard let link = links.first(where: { $0.matches(trigger: token) }) else { return nil }
        let arguments = String(trimmed.dropFirst(token.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (link, arguments)
    }

    static func usesClipboard(_ template: String) -> Bool {
        template.range(of: #"\{\{?\s*clipboard\s*\}\}?"#, options: .regularExpression) != nil
    }

    // MARK: - Rows

    static func item(
        for link: Quicklink,
        arguments: String,
        context: QuicklinkExpansion,
        provider: ProviderDescriptor,
        score: Double = 1_000
    ) -> PaletteItem {
        let args = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if QuicklinkTemplate.needsArguments(link.url), args.isEmpty {
            return promptItem(for: link, provider: provider, score: score)
        }
        guard let expanded = QuicklinkTemplate.expand(link.url, arguments: args, context: context),
              let url = URL(string: expanded),
              let scheme = url.scheme?.lowercased(),
              QuicklinkTemplate.allowedSchemes.contains(scheme) else {
            return invalidItem(for: link, provider: provider, score: score)
        }
        let title = args.isEmpty ? link.title : "\(link.title): \(args)"
        return PaletteItem(
            id: "quicklink:\(link.id.uuidString)",
            title: title,
            subtitle: expanded,
            icon: .symbol("link"),
            badge: "QUICKLINK",
            score: score,
            actions: [
                PaletteAction(id: "open", title: "Open Quicklink", kind: .openURL, value: .text(expanded)),
                PaletteAction(id: "copy-url", title: "Copy URL", kind: .copyText, value: .text(expanded)),
            ],
            providerID: provider.id,
            providerName: provider.name
        )
    }

    static func promptItem(for link: Quicklink, provider: ProviderDescriptor, score: Double = 1_000) -> PaletteItem {
        let trigger = link.triggerWord
        let value = [
            "template": link.url,
            "title": link.title,
            "keyword": trigger,
        ]
        return PaletteItem(
            id: "quicklink:\(link.id.uuidString):prompt",
            title: link.title,
            subtitle: "Type arguments with /ql \(trigger) … · \(link.url)",
            icon: .symbol("link.badge.plus"),
            badge: "QUICKLINK",
            score: score,
            actions: [PaletteAction(id: "quicklink-prompt", title: "Enter Arguments…", kind: .custom, value: .object(value))],
            providerID: provider.id,
            providerName: provider.name
        )
    }

    private static func invalidItem(for link: Quicklink, provider: ProviderDescriptor, score: Double) -> PaletteItem {
        let title = "Quicklink URL is not valid"
        return PaletteItem(
            id: "quicklink:\(link.id.uuidString):invalid",
            title: title,
            subtitle: link.url,
            icon: .symbol("exclamationmark.triangle"),
            badge: "QUICKLINK",
            score: score,
            actions: [],
            trouble: ItemTrouble(title: title, detail: link.url),
            providerID: provider.id,
            providerName: provider.name
        )
    }

    private func setupRow(parseError: String?) -> PaletteItem {
        let title = parseError == nil ? "Add a quicklink" : "Fix quicklinks.toml"
        let subtitle = parseError ?? "Create \(fileURL.path) with [[quicklink]] entries"
        return PaletteItem(
            id: "quicklink:setup",
            title: title,
            subtitle: subtitle,
            icon: .symbol("doc.badge.plus"),
            badge: "SETUP",
            score: 10_000,
            actions: [PaletteAction(
                id: "open",
                title: "Open Quicklinks File",
                kind: .openPathWith,
                value: .object(["path": fileURL.path, "create": "true"])
            )],
            trouble: parseError.map { ItemTrouble(title: title, detail: $0) },
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    public static let example = """
    # ~/.config/palette/quicklinks.toml
    # /ql lists these; /ql <keyword> <arguments> opens one directly.
    #
    # Placeholders:
    #   {query} or {argument}  all arguments, URL-encoded
    #   {argument 1}           one whitespace-separated argument (1-based)
    #   {clipboard} or {{clipboard}}  current clipboard text, URL-encoded
    #   {{date}}, {{time}}, {{datetime}}, {{uuid}}, {{home}}, {{user}}
    # Only http, https and mailto URLs are allowed.
    #
    # [[quicklink]]
    # title = "GitHub Search"
    # url = "https://github.com/search?q={query}"
    # keyword = "gh"
    # keywords = ["code", "repos"]
    #
    # [[quicklink]]
    # title = "Open Repository"
    # url = "https://github.com/{argument 1}"
    # keyword = "repo"
    """
}
