import Foundation
import PaletteCore

public struct PathRankingSignals: Sendable {
    public var directories: Set<String>
    public var usage: [String: PathUsage]
    public var now: Date
    /// Added to directory rows' scores. `.any` file searches pass a small
    /// negative value so a file wins ties unless the query points at a folder.
    public var directoryScoreDelta: Double

    public init(
        directories: Set<String> = [],
        usage: [String: PathUsage] = [:],
        now: Date = Date(),
        directoryScoreDelta: Double = 0
    ) {
        self.directories = directories
        self.usage = usage
        self.now = now
        self.directoryScoreDelta = directoryScoreDelta
    }
}

/// How often and how recently a path was chosen from the launcher.
public struct PathUsage: Codable, Equatable, Sendable {
    public var uses: Int
    public var lastUsed: Date

    public init(uses: Int, lastUsed: Date) {
        self.uses = uses
        self.lastUsed = lastUsed
    }

    /// `log2(uses + 1)` scaled by recency tiers, capped well below one
    /// `Ranking` band so it reorders near-equal matches instead of overriding
    /// a clearly better text match.
    public func boost(now: Date) -> Double {
        guard uses > 0 else { return 0 }
        let age = max(0, now.timeIntervalSince(lastUsed))
        let tier: Double
        switch age {
        case ..<3_600: tier = 1.0
        case ..<86_400: tier = 0.75
        case ..<(7 * 86_400): tier = 0.45
        case ..<(30 * 86_400): tier = 0.2
        default: tier = 0.05
        }
        return min(120, 12 * log2(Double(min(uses, 1_000)) + 1) * tier)
    }
}

/// Small JSON file under the cache directory: path -> uses/lastUsed. Pruned
/// to the most recent `maxEntries` paths on save.
public struct PathUsageStore: Sendable {
    public static let maxEntries = 2_000
    public let url: URL

    public init(directory: URL) {
        self.url = directory
            .appendingPathComponent("Usage", isDirectory: true)
            .appendingPathComponent("path-usage.json")
    }

    public func load() -> [String: PathUsage] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: PathUsage].self, from: data) else {
            return [:]
        }
        return Self.pruned(decoded)
    }

    public func save(_ usage: [String: PathUsage]) {
        let pruned = Self.pruned(usage)
        guard !pruned.isEmpty, let data = try? JSONEncoder().encode(pruned) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // shortcut: a failed write only means the boost is lost on next launch
        try? data.write(to: url, options: .atomic)
    }

    public static func pruned(_ usage: [String: PathUsage]) -> [String: PathUsage] {
        guard usage.count > maxEntries else { return usage }
        let kept = usage.sorted { lhs, rhs in
            if lhs.value.lastUsed != rhs.value.lastUsed { return lhs.value.lastUsed > rhs.value.lastUsed }
            return lhs.key < rhs.key
        }.prefix(maxEntries)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }
}

public protocol FuzzyPathRanking: Sendable {
    func rank(paths: [String], query: String, limit: Int) async throws -> [String]
    /// Directory-aware ranking with frecency signals. Rankers that only care
    /// about strings inherit a path-only fallback.
    func rank(entries: [PathEntry], query: String, limit: Int, signals: PathRankingSignals) async throws -> [String]
}

public extension FuzzyPathRanking {
    func rank(entries: [PathEntry], query: String, limit: Int, signals: PathRankingSignals) async throws -> [String] {
        _ = signals
        return try await rank(paths: entries.map(\.path), query: query, limit: limit)
    }
}

public enum PathOrdering {
    public static func depth(_ path: String) -> Int {
        path.reduce(into: 0) { if $1 == "/" { $0 += 1 } }
    }

    /// Deliberately not `localizedStandardCompare`: it is ICU-backed and takes
    /// seconds over a 150k-entry snapshot, and a launcher list has no need to
    /// respect collation. Depth is computed once per path rather than on every
    /// comparison. Byte order is stable and cheap.
    public static func shallowest(_ paths: [String], limit: Int) -> [String] {
        paths.map { (depth: depth($0), path: $0) }
            .sorted { lhs, rhs in
                if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
                return lhs.path < rhs.path
            }
            .prefix(limit)
            .map(\.path)
    }
}

/// A path with its folded text and depth computed once, so each keystroke
/// scans strings and numbers instead of re-folding the whole snapshot.
public struct PreparedPath: Sendable {
    public let path: String
    public let isDirectory: Bool
    public let foldedPath: String
    public let foldedBase: String
    public let depth: Int
}

public struct PreparedPathIndex: Sendable {
    public let entries: [PreparedPath]

    public init(entries: [PathEntry]) {
        self.entries = entries.map { entry in
            let foldedPath = Ranking.normalize(entry.path)
            let foldedBase: String
            if let slash = foldedPath.lastIndex(of: "/") {
                foldedBase = String(foldedPath[foldedPath.index(after: slash)...])
            } else {
                foldedBase = foldedPath
            }
            return PreparedPath(
                path: entry.path,
                isDirectory: entry.isDirectory,
                foldedPath: foldedPath,
                foldedBase: foldedBase,
                depth: PathOrdering.depth(entry.path)
            )
        }
    }

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
}

/// In-process path ranker, no external binary:
/// - each query term must match the file name or the full path (so `src main`
///   finds `…/src/main.swift`), with file-name matches boosted above matches
///   that only land in a directory;
/// - shallower paths win ties and take a small depth penalty;
/// - opened paths get a capped log-frequency + recency boost;
/// - an empty query lists recently opened files first, then shallowest paths.
public struct RankingPathRanker: FuzzyPathRanking {
    public init() {}

    public func prepare(_ entries: [PathEntry]) -> PreparedPathIndex {
        PreparedPathIndex(entries: entries)
    }

    public func rank(paths: [String], query: String, limit: Int) async throws -> [String] {
        try await rank(entries: paths.map { PathEntry(path: $0, isDirectory: false) }, query: query, limit: limit, signals: PathRankingSignals())
    }

    public func rank(
        entries: [PathEntry],
        query: String,
        limit: Int,
        signals: PathRankingSignals
    ) async throws -> [String] {
        try await rank(prepared: PreparedPathIndex(entries: entries), query: query, limit: limit, signals: signals)
    }

    public func rank(
        prepared: PreparedPathIndex,
        query: String,
        limit: Int,
        signals: PathRankingSignals
    ) async throws -> [String] {
        let entries = prepared.entries
        guard !entries.isEmpty, limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return emptyQuery(entries: entries, limit: limit, signals: signals)
        }
        let terms = trimmed.split(whereSeparator: \.isWhitespace)
            .map { Ranking.normalize(String($0)) }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return emptyQuery(entries: entries, limit: limit, signals: signals) }

        let hasSlash = terms.contains { $0.contains("/") }
        let termBytes = terms.map { Array($0.utf8) }
        var scored: [(path: String, score: Double, depth: Int)] = []
        scored.reserveCapacity(min(entries.count, 20_000))
        var examined = 0

        for prepared in entries {
            examined += 1
            if examined & 1023 == 0 { try Task.checkCancellation() }
            let foldedPath = prepared.foldedPath
            let foldedBase = prepared.foldedBase
            var total = 0.0
            var matched = true
            for (termIndex, term) in terms.enumerated() {
                let needle = termBytes[termIndex]
                let baseMayMatch = Self.hasSubsequence(needle, in: foldedBase)
                let baseScore = baseMayMatch
                    ? Ranking.score(foldedTerm: term, foldedCandidate: foldedBase)
                    : nil
                if let baseScore, baseScore >= 400, !hasSlash {
                    // Contiguous file-name matches beat path-only matches; no
                    // need to scan the whole path (the common case).
                    total += baseScore + 300
                    continue
                }
                if !baseMayMatch, !Self.hasSubsequence(needle, in: foldedPath) {
                    // Cheap byte-level reject before the full score.
                    matched = false
                    break
                }
                let pathScore = Ranking.score(foldedTerm: term, foldedCandidate: foldedPath)
                if let baseScore {
                    total += max(baseScore + 300, pathScore ?? 0)
                } else if let pathScore {
                    total += pathScore
                } else {
                    matched = false
                    break
                }
            }
            guard matched else { continue }

            var score = total / Double(terms.count)
            score -= min(100, Double(prepared.depth) * 1.5)
            if prepared.isDirectory || signals.directories.contains(prepared.path) {
                score += signals.directoryScoreDelta
            }
            if let usage = signals.usage[prepared.path] {
                score += usage.boost(now: signals.now)
            }
            scored.append((prepared.path, score, prepared.depth))
        }

        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.0001 { return lhs.score > rhs.score }
            if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
            return lhs.path < rhs.path
        }
        return scored.prefix(limit).map(\.path)
    }

    /// Necessary condition for any fuzzy match: every needle byte appears in
    /// order. Byte order preserves character order for UTF-8, so a miss here
    /// rules out exact, prefix, boundary, substring and subsequence matches.
    private static func hasSubsequence(_ needle: [UInt8], in haystack: String) -> Bool {
        guard !needle.isEmpty else { return true }
        var matched = 0
        for byte in haystack.utf8 {
            if byte == needle[matched] {
                matched += 1
                if matched == needle.count { return true }
            }
        }
        return false
    }

    private func emptyQuery(
        entries: [PreparedPath],
        limit: Int,
        signals: PathRankingSignals
    ) -> [String] {
        var recent: [(path: String, boost: Double, depth: Int)] = []
        if !signals.usage.isEmpty {
            recent.reserveCapacity(min(signals.usage.count, 64))
            for entry in entries {
                guard let usage = signals.usage[entry.path] else { continue }
                let boost = usage.boost(now: signals.now)
                guard boost > 0 else { continue }
                recent.append((entry.path, boost, entry.depth))
            }
            recent.sort { lhs, rhs in
                if abs(lhs.boost - rhs.boost) > 0.0001 { return lhs.boost > rhs.boost }
                if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
                return lhs.path < rhs.path
            }
        }
        let recentTake = min(recent.count, min(limit, 20))
        var seen = Set<String>()
        var output: [String] = []
        output.reserveCapacity(limit)
        for item in recent.prefix(recentTake) {
            if seen.insert(item.path).inserted { output.append(item.path) }
        }
        guard output.count < limit else { return output }
        let rest = entries
            .filter { !seen.contains($0.path) }
            .map { (depth: $0.depth, path: $0.path) }
            .sorted { lhs, rhs in
                if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
                return lhs.path < rhs.path
            }
        for item in rest {
            guard output.count < limit else { break }
            output.append(item.path)
        }
        return output
    }
}
