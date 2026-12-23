import Foundation
import PaletteCore
import PalettePathEngine

/// Row filtering for providers that hold a whole list in memory (`/atlas`,
/// `/proj`). Matching and ranking run in-process through `PalettePathEngine`;
/// no external binary is spawned, so matching never empties the list when a
/// tool is missing.
///
/// This only decides *which* rows match. Each provider keeps its own ordering
/// (inbox first, score, newest).
public enum RowFilter {
    /// Indices into `candidates` that match, in no particular order.
    public static func matchingIndices(
        query: String,
        candidates: [String],
        ranker: any FuzzyPathRanking = RankingPathRanker()
    ) async -> [Int] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(candidates.indices) }
        var indexByCandidate: [String: Int] = [:]
        indexByCandidate.reserveCapacity(candidates.count)
        for (index, candidate) in candidates.enumerated() where indexByCandidate[candidate] == nil {
            indexByCandidate[candidate] = index
        }
        guard let ranked = try? await ranker.rank(
            paths: candidates,
            query: trimmed,
            limit: candidates.count
        ) else {
            return rankingIndices(query: trimmed, candidates: candidates)
        }
        return ranked.compactMap { indexByCandidate[$0] }
    }

    /// The in-process fallback, also used by the tests.
    public static func rankingIndices(query: String, candidates: [String]) -> [Int] {
        candidates.indices.filter {
            Ranking.score(query: query, candidate: candidates[$0]) != nil
        }
    }
}

public enum ProviderToolRequirements {
    /// Tools a provider cannot run without. First-party files plugins index
    /// and rank natively, so they have no external tool requirement.
    public static func requirements(for provider: any PaletteProvider) -> [ProviderRequirement] {
        if provider.descriptor.capabilities.contains("files") { return [] }
        return ProviderRequirements.requirements(forProviderID: provider.descriptor.id)
    }
}
