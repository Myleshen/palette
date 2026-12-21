import Foundation
import PaletteCore
import PalettePlatform
import PaletteProviders
import PaletteRuntime

/// Output of one search, after the same post-processing the launcher panel
/// applies to `RegistrySearchResult`.
public struct PaletteSearchResult: Sendable {
    public var items: [PaletteItem]
    public var parsed: ParsedQuery
    public var diagnostics: [Diagnostic]
    public var timedOutProviders: [String]
    public var isBang: Bool

    public init(
        items: [PaletteItem],
        parsed: ParsedQuery,
        diagnostics: [Diagnostic] = [],
        timedOutProviders: [String] = [],
        isBang: Bool = false
    ) {
        self.items = items
        self.parsed = parsed
        self.diagnostics = diagnostics
        self.timedOutProviders = timedOutProviders
        self.isBang = isBang
    }

    /// The wire `parsed{scope,text}` payload for socket clients.
    public var parsedQuery: PaletteParsedQuery {
        PaletteParsedQuery(scope: parsed.providerID ?? "global", text: parsed.text)
    }

    /// The first non-info diagnostic, as the panel's status line shows it.
    public var statusMessage: String? {
        diagnostics.first(where: { $0.level != .info })?.message
    }

    /// Panel hint shown when one or more providers missed the global deadline.
    public var slowHint: String? {
        timedOutProviders.isEmpty ? nil : "Some sources are still loading — use a /trigger for the slow one"
    }
}

/// Pure search post-processing shared with the socket backend. Mirrors
/// `SearchController.performSearch` and `applyPartial` so CLI/MCP searches
/// return the same rows in the same order as the panel.
public enum PaletteSearchPipeline {
    // MARK: Request normalization

    /// Canonicalizes a socket `bound` trigger (optional leading prefix, any
    /// case) against the registry's parser. Unknown triggers are invalid params.
    public static func normalizeBound(_ raw: String, parser: QueryParser) throws -> String {
        var trigger = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !parser.prefix.isEmpty, trigger.hasPrefix(parser.prefix) {
            trigger = String(trigger.dropFirst(parser.prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trigger.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "bound must be a non-empty provider trigger")
        }
        let lowered = trigger.lowercased()
        guard let entry = parser.triggers.first(where: { $0.trigger.lowercased() == lowered }) else {
            throw JSONRPCError(code: .invalidParams, message: "Unknown provider trigger '\(trigger)'")
        }
        return entry.trigger
    }

    /// Turns a socket search request into the raw launcher query the panel
    /// would have received. `bound` prepends the provider trigger token.
    public static func rawQuery(for request: PaletteSearchRequest, registry: ProviderRegistry) throws -> String {
        guard let bound = request.bound else { return request.query }
        let trigger = try normalizeBound(bound, parser: registry.parser)
        let text = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = registry.parser.prefix
        return text.isEmpty ? prefix + trigger : prefix + trigger + " " + text
    }

    // MARK: Search

    public static func run(
        raw: String,
        scope: String? = nil,
        selectedIDs: Set<String> = [],
        limit: Int? = nil,
        registry: ProviderRegistry,
        configuration: PaletteConfig,
        store: PaletteStore? = nil,
        onPartial: (@Sendable (RegistryPartialUpdate) -> Void)? = nil
    ) async -> PaletteSearchResult {
        // `!keyword query` goes straight to a search engine; providers never
        // see it, and the list is the bang row (or the matching engines).
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("!") {
            let rows = BangResolver.items(for: raw, engines: configuration.webSearchEngines)
            return PaletteSearchResult(
                items: limitRows(rows, limit: limit),
                parsed: registry.parser.parse(raw),
                isBang: true
            )
        }

        let result: RegistrySearchResult
        if let scope {
            result = await registry.search(
                providerID: scope,
                text: raw,
                selectedIDs: selectedIDs,
                onPartial: onPartial
            )
        } else {
            result = await registry.search(
                raw: raw,
                selectedIDs: selectedIDs,
                onPartial: onPartial
            )
        }

        var boosts: [String: Double] = [:]
        if let store,
           let fetched = try? await store.frecencyBoosts(for: result.items.map(\.stableID)) {
            boosts = fetched
        }
        // Learned ordering is a tie-breaker for a short plain query only; a
        // bound /trigger search or a scoped provider never learns or boosts.
        if scope == nil, !result.parsed.isBound, configuration.learningEnabled,
           let prefix = QueryMemory.learnablePrefix(result.parsed.text),
           let store,
           let learned = try? await store.learnedBoosts(
               prefixHash: QueryMemory.digest(prefix),
               itemKeys: result.items.map(\.stableID)
           ) {
            for (stableID, boost) in learned {
                boosts[stableID, default: 0] += boost
            }
        }

        let merged: [PaletteItem]
        if result.parsed.isBound {
            merged = result.items.map { item in
                var copy = item
                copy.score += boosts[item.stableID] ?? 0
                return copy
            }
        } else {
            merged = Ranking.merge(result.items, boosts: boosts)
        }

        // The empty-query screen is the app list: only apps and pinned items,
        // never unpinned web apps, sessions, or search suggestions.
        let appOnly = result.parsed.providerID == "apps"
        let isEmptySearch = (!result.parsed.isBound || appOnly)
            && result.parsed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var visible: [PaletteItem]
        if isEmptySearch {
            let pins = merged.filter { item in
                item.actions.contains { $0.id == "unpin-item" }
            }
            let pinnedIDs = Set(pins.map(\.stableID))
            var apps = merged.filter {
                $0.providerID == "apps" && !pinnedIDs.contains($0.stableID)
            }
            switch configuration.appSort {
            case .alphabetical:
                apps.sort {
                    $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
            case .frequent:
                var counts: [String: Int] = [:]
                if let store, let fetched = try? await store.useCounts(for: apps.map(\.stableID)) {
                    counts = fetched
                }
                apps.sort {
                    let lhs = counts[$0.stableID] ?? 0
                    let rhs = counts[$1.stableID] ?? 0
                    if lhs != rhs { return lhs > rhs }
                    return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
            }
            visible = pins + apps
        } else {
            visible = merged
        }

        // Provider discovery belongs to plain searches only.
        if !result.parsed.isBound {
            let providerRows = providerMatches(query: result.parsed.text, registry: registry)
            if !providerRows.isEmpty {
                visible = (visible + providerRows).sorted {
                    if $0.score != $1.score { return $0.score > $1.score }
                    return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
            }
        }

        return PaletteSearchResult(
            items: limitRows(visible, limit: limit),
            parsed: result.parsed,
            diagnostics: result.diagnostics,
            timedOutProviders: result.timedOutProviders
        )
    }

    // MARK: Partial streaming

    /// Same merge rules as `SearchController.applyPartial`: bound providers
    /// replace the whole list with their accumulated snapshot; global partials
    /// swap one provider's rows and keep the list ordered by score then title.
    public static func mergePartial(
        existing: [PaletteItem],
        update: RegistryPartialUpdate,
        bound: Bool
    ) -> [PaletteItem] {
        if bound {
            return update.items.isEmpty ? existing : update.items
        }
        let others = existing.filter { $0.providerID != update.providerID }
        var rows = others + update.items
        guard !rows.isEmpty else { return existing }
        rows.sort {
            if abs($0.score - $1.score) > 0.0001 { return $0.score > $1.score }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        return rows
    }

    public static func limitRows(_ rows: [PaletteItem], limit: Int?) -> [PaletteItem] {
        guard let limit else { return rows }
        return Array(rows.prefix(max(0, limit)))
    }

    // MARK: Provider discovery

    /// One row per provider whose name or trigger matches the query.
    public static func providerMatches(query: String, registry: ProviderRegistry) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return registry.providers.compactMap { provider in
            let descriptor = provider.descriptor
            guard let trigger = descriptor.trigger,
                  let score = Ranking.score(query: trimmed, candidate: "\(descriptor.name) \(trigger)")
            else { return nil }
            let icon = descriptor.icon.flatMap { raw -> IconSpec? in
                guard raw.hasPrefix("symbol:") else { return nil }
                return .symbol(String(raw.dropFirst("symbol:".count)))
            }
            return PaletteItem(
                id: "provider:\(descriptor.id)",
                title: descriptor.name,
                subtitle: "/\(trigger)",
                icon: icon ?? .symbol("square.grid.2x2"),
                badge: "PROVIDER",
                group: "Providers",
                score: score,
                actions: [PaletteAction(
                    id: "enter-provider",
                    title: "Open \(descriptor.name)",
                    kind: .custom,
                    value: .text(trigger)
                )],
                providerID: "providers",
                providerName: "Palette"
            )
        }
    }
}
