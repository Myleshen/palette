import Darwin
import Foundation
import PaletteCore
import PalettePathEngine
import PalettePluginSDK

/// Host services the files plugin needs. The executable adapts this to
/// `PluginContext`; tests use an in-memory double.
public protocol FilesHost: Sendable {
    func openTerminal(command: [String]) async throws -> Bool
}

public struct FilesPluginConfiguration: Sendable, Equatable {
    public var id: String
    public var kind: PathKind
    public var scopeName: String
    public var openWith: String
    public var secondary: String
    public var maxResults: Int
    public var terminalApp: String
    public var freeform: Bool
    /// Hard cap on one walk; the disk cache refuses bigger snapshots.
    public var maxEntries: Int
    /// How long an in-memory snapshot is served before a background refresh.
    public var refreshInterval: TimeInterval
    /// The 2.18 home-indexing consent. The whole-home walk is skipped without it.
    public var homeIndexingAllowed: Bool
    /// Home directory used for `~` expansion and display.
    public var home: String

    public init(
        id: String = "files",
        kind: PathKind = .any,
        scopeName: String = "home",
        openWith: String = "neovide",
        secondary: String = "reveal",
        maxResults: Int = 50,
        terminalApp: String = "kitty",
        freeform: Bool = false,
        maxEntries: Int = FDEnumerator.defaultMaxEntries,
        refreshInterval: TimeInterval = 300,
        homeIndexingAllowed: Bool = false,
        home: String = NSHomeDirectory()
    ) {
        self.id = id
        self.kind = kind
        self.scopeName = scopeName
        self.openWith = openWith
        self.secondary = secondary
        self.maxResults = maxResults
        self.terminalApp = terminalApp
        self.freeform = freeform
        self.maxEntries = maxEntries
        self.refreshInterval = refreshInterval
        self.homeIndexingAllowed = homeIndexingAllowed
        self.home = home
    }
}

public struct FilesResolvedSettings: Sendable {
    public var configuration: FilesPluginConfiguration
    public var scope: Scope
    public var cacheDirectory: URL
}

/// Maps the generic `initialize`/`reload` settings dictionary onto the files
/// plugin configuration and the configured scope.
public enum FilesPluginSettings {
    public static func resolve(
        settings: [String: JSONValue],
        pluginID: String,
        defaultHome: String,
        defaultCacheDirectory: URL
    ) -> FilesResolvedSettings {
        let homeRaw = settings["home"]?.stringValue ?? defaultHome
        let home: String
        if homeRaw == "~" {
            home = defaultHome
        } else if homeRaw.hasPrefix("~/") {
            home = defaultHome + String(homeRaw.dropFirst(1))
        } else {
            home = homeRaw.count > 1 && homeRaw.hasSuffix("/")
                ? String(homeRaw.dropLast())
                : homeRaw
        }

        let kind = settings["kind"]?.stringValue.flatMap(PathKind.init(rawValue:)) ?? .any
        let scopeName = settings["scope_name"]?.stringValue
            ?? settings["scope"]?.stringValue
            ?? "home"
        let openWithRaw = settings["open_with"]?.stringValue ?? "editor"
        let openWith = openWithRaw == "editor"
            ? (settings["editor_open_with"]?.stringValue ?? "neovide")
            : openWithRaw
        let secondary = settings["secondary"]?.stringValue ?? "reveal"
        let maxResults = max(1, settings["max_results"]?.intValue ?? 50)
        let terminalApp = settings["terminal_app"]?.stringValue ?? "kitty"
        let freeform = settings["freeform"]?.boolValue ?? false
        let maxEntries = max(1, settings["max_entries"]?.intValue ?? FDEnumerator.defaultMaxEntries)
        let refreshInterval = max(0, settings["refresh_interval"]?.doubleValue ?? 300)
        let homeIndexingAllowed = settings["indexing_home_consent"]?.boolValue ?? false
        let cacheDirectory: URL
        if let rawCache = settings["cache_dir"]?.stringValue, !rawCache.isEmpty {
            cacheDirectory = URL(fileURLWithPath: PathExpansion.expand(rawCache, home: home), isDirectory: true)
        } else {
            cacheDirectory = defaultCacheDirectory
        }

        let configuration = FilesPluginConfiguration(
            id: pluginID,
            kind: kind,
            scopeName: scopeName,
            openWith: openWith,
            secondary: secondary,
            maxResults: maxResults,
            terminalApp: terminalApp,
            freeform: freeform,
            maxEntries: maxEntries,
            refreshInterval: refreshInterval,
            homeIndexingAllowed: homeIndexingAllowed,
            home: home
        )
        let scope = resolveScope(settings: settings, name: scopeName, home: home)
        return FilesResolvedSettings(
            configuration: configuration,
            scope: scope,
            cacheDirectory: cacheDirectory
        )
    }

    static func resolveScope(settings: [String: JSONValue], name: String, home: String) -> Scope {
        let realHome = (NSHomeDirectory() as NSString).standardizingPath
        let useConfiguredHome = home != realHome
        func expandRoots(_ roots: [String]) -> [String] {
            useConfiguredHome
                ? roots.map { PathExpansion.expand($0, home: home) }
                : roots
        }
        if let rawScopes = settings["scopes"]?.objectValue,
           let raw = rawScopes[name]?.objectValue {
            let roots = expandRoots((raw["roots"]?.arrayValue ?? []).compactMap(\.stringValue))
            let exclude = (raw["exclude"]?.arrayValue ?? []).compactMap(\.stringValue)
            let include = (raw["include"]?.arrayValue ?? []).compactMap(\.stringValue)
            let includeHidden = raw["include_hidden"]?.boolValue ?? false
            let maxDepth = max(1, raw["max_depth"]?.intValue ?? 12)
            let respectGitignore = raw["respect_gitignore"]?.boolValue ?? false
            return Scope(
                roots: roots,
                exclude: exclude,
                include: include,
                includeHidden: includeHidden,
                maxDepth: maxDepth,
                respectGitignore: respectGitignore
            )
        }
        let fallback: Scope = name == "home" ? .home : .projects
        return Scope(
            roots: expandRoots(fallback.roots),
            exclude: fallback.exclude,
            include: fallback.include,
            includeHidden: fallback.includeHidden,
            maxDepth: fallback.maxDepth,
            respectGitignore: fallback.respectGitignore
        )
    }
}

/// One scope's paths, ready to rank: the flat list plus the directory flags
/// captured during the walk.
private struct PathSnapshot: Sendable {
    let paths: [String]
    let directories: Set<String>
    /// True when the rows came from a live walk, which already validated them.
    let verified: Bool
    let builtAt: Date

    init(entries: [PathEntry], verified: Bool, builtAt: Date = Date()) {
        var paths: [String] = []
        paths.reserveCapacity(entries.count)
        var directories: Set<String> = []
        directories.reserveCapacity(entries.count / 8)
        for entry in entries {
            paths.append(entry.path)
            if entry.isDirectory { directories.insert(entry.path) }
        }
        self.paths = paths
        self.directories = directories
        self.verified = verified
        self.builtAt = builtAt
    }
}

/// The last good snapshot plus the one in-flight refresh. A keystroke reads
/// the snapshot under the lock and never waits on `fd`.
private final class PathIndexState: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: PathSnapshot?
    private var refreshing = false
    private var diskLoad: Task<Void, Never>?
    private var homeAllowed: Bool

    init(homeAllowed: Bool) {
        self.homeAllowed = homeAllowed
    }

    func current() -> PathSnapshot? {
        lock.withLock { snapshot }
    }

    func setHomeAllowed(_ allowed: Bool) {
        lock.withLock { homeAllowed = allowed }
    }

    func homeIsAllowed() -> Bool {
        lock.withLock { homeAllowed }
    }

    func storeLoaded(_ loaded: PathSnapshot) {
        lock.withLock {
            // A walk that finished first is newer than the disk cache.
            if snapshot == nil { snapshot = loaded }
        }
    }

    func diskLoadTask() -> Task<Void, Never>? {
        lock.withLock { diskLoad }
    }

    func setDiskLoad(_ task: Task<Void, Never>) {
        lock.withLock { diskLoad = task }
    }

    /// Returns true when this call owns the refresh.
    func beginRefresh() -> Bool {
        lock.withLock {
            guard !refreshing else { return false }
            refreshing = true
            return true
        }
    }

    /// Returns true when a refresh was in flight, so exactly one completion
    /// notifies the host.
    func finishRefresh(_ fresh: PathSnapshot) -> Bool {
        lock.withLock {
            snapshot = fresh
            let wasRefreshing = refreshing
            refreshing = false
            return wasRefreshing
        }
    }

    func endRefresh() {
        lock.withLock { refreshing = false }
    }
}

/// First-party `files` capability core: the ported paths engine. Search reads
/// an in-memory snapshot, browses directories for trailing `/`, offers exact
/// freeform paths and refreshes over `fd`/`fzf` in the background.
public final class FilesPluginCore: @unchecked Sendable {
    /// Custom action ids `invoke` handles; `term-here` is handled by the host.
    public static let handledCustomActions: Set<String> = ["install"]
    public static let hostHandledCustomActions: Set<String> = ["term-here"]
    /// Below this a per-keystroke `fzf` process costs more than a scan.
    public static let fzfThreshold = 20_000

    private struct State {
        var configuration: FilesPluginConfiguration
        var scope: Scope
        var cacheDirectory: URL
        var diskCache: PathDiskCache
        var index: PathIndexState
        var generation: Int
    }

    private let stateLock = NSLock()
    private var state: State
    private let defaultHome: String
    private let defaultCacheDirectory: URL
    private let enumerator: any PathEnumerating
    private let ranker: any FuzzyPathRanking
    private let toolPath: @Sendable (String) -> String?
    private let onIndexUpdated: @Sendable () -> Void

    public init(
        configuration: FilesPluginConfiguration,
        scope: Scope,
        cacheDirectory: URL,
        enumerator: any PathEnumerating = FDEnumerator(),
        ranker: any FuzzyPathRanking = FzfRanker(),
        toolPath: @escaping @Sendable (String) -> String? = { ToolLocator.shared.path(for: $0) },
        onIndexUpdated: @escaping @Sendable () -> Void = {}
    ) {
        self.defaultHome = configuration.home
        self.defaultCacheDirectory = cacheDirectory
        self.enumerator = enumerator
        self.ranker = ranker
        self.toolPath = toolPath
        self.onIndexUpdated = onIndexUpdated
        self.state = State(
            configuration: configuration,
            scope: scope,
            cacheDirectory: cacheDirectory,
            diskCache: PathDiskCache(directory: cacheDirectory),
            index: PathIndexState(homeAllowed: configuration.homeIndexingAllowed),
            generation: 0
        )
    }

    /// Applies refreshed settings from `initialize`/`reload`. Scope and cache
    /// changes reset the in-memory snapshot; editor/secondary changes only
    /// affect new rows.
    public func apply(settings: [String: JSONValue]) {
        let previous = currentState()
        let resolved = FilesPluginSettings.resolve(
            settings: settings,
            pluginID: previous.configuration.id,
            defaultHome: defaultHome,
            defaultCacheDirectory: defaultCacheDirectory
        )
        let configChanged = resolved.configuration.home != previous.configuration.home
            || resolved.configuration.kind != previous.configuration.kind
            || resolved.configuration.maxEntries != previous.configuration.maxEntries
            || resolved.configuration.refreshInterval != previous.configuration.refreshInterval
            || resolved.configuration.homeIndexingAllowed != previous.configuration.homeIndexingAllowed
        let scopeChanged = resolved.scope != previous.scope
        let cacheChanged = resolved.cacheDirectory != previous.cacheDirectory
        let consentEnabled = !previous.configuration.homeIndexingAllowed
            && resolved.configuration.homeIndexingAllowed

        let next: State
        if configChanged || scopeChanged || cacheChanged {
            next = State(
                configuration: resolved.configuration,
                scope: resolved.scope,
                cacheDirectory: resolved.cacheDirectory,
                diskCache: PathDiskCache(directory: resolved.cacheDirectory),
                index: PathIndexState(homeAllowed: resolved.configuration.homeIndexingAllowed),
                generation: previous.generation + 1
            )
        } else {
            var updated = previous
            updated.configuration = resolved.configuration
            updated.index.setHomeAllowed(resolved.configuration.homeIndexingAllowed)
            next = updated
        }
        stateLock.withLock { state = next }
        if consentEnabled, indexesHomeFolder(next) {
            let snapshot = currentState()
            Task { await self.loadDiskCache(snapshot) }
            startRefresh(snapshot)
        }
    }

    private func currentState() -> State {
        stateLock.withLock { state }
    }

    private func isCurrent(generation: Int) -> Bool {
        stateLock.withLock { state.generation == generation }
    }

    /// `fd` is required; `fzf` is optional and only used above the threshold.
    private func pathToolMissing() -> [String] {
        toolPath("fd") == nil ? ["fd"] : []
    }

    /// True when this plugin walks the whole home folder, which is the walk
    /// that raises macOS folder prompts.
    private func indexesHomeFolder(_ snapshot: State) -> Bool {
        let home = snapshot.configuration.home
        let standardized = (home as NSString).standardizingPath
        return snapshot.scope.expandedRoots.contains { root in
            root == home || root == standardized
                || FDEnumerator.canonicalPath(root) == FDEnumerator.canonicalPath(home)
        }
    }

    private func canIndex(_ snapshot: State) -> Bool {
        !indexesHomeFolder(snapshot) || snapshot.index.homeIsAllowed()
    }

    /// Loads the disk cache and refreshes now. The walk itself never runs on
    /// the caller's actor and never blocks a query.
    public func prewarm() async {
        let snapshot = currentState()
        guard toolPath("fd") != nil, canIndex(snapshot) else { return }
        await loadDiskCache(snapshot)
        if let current = snapshot.index.current(),
           current.verified,
           Date().timeIntervalSince(current.builtAt) < snapshot.configuration.refreshInterval {
            return
        }
        startRefresh(snapshot)
    }

    /// Identifies the walk: every field that changes which paths `fd` sees.
    private func scopeSignature(_ snapshot: State) -> String {
        [
            snapshot.configuration.kind.rawValue,
            snapshot.scope.roots.joined(separator: ","),
            snapshot.scope.exclude.joined(separator: ","),
            snapshot.scope.include.joined(separator: ","),
            "hidden:\(snapshot.scope.includeHidden)",
            "depth:\(snapshot.scope.maxDepth)",
            "gitignore:\(snapshot.scope.respectGitignore)",
        ].joined(separator: "|")
    }

    // MARK: - Search

    public func search(query: String, isBound: Bool, limit: Int) async throws -> [PluginRow] {
        let snapshot = currentState()
        let missing = pathToolMissing()
        if !missing.isEmpty {
            guard isBound else { return [] }
            return [installRow(missing: missing, configuration: snapshot.configuration)]
        }

        let indexingAllowed = canIndex(snapshot)
        if indexingAllowed,
           let browsed = try await browseItems(
               for: query,
               limit: limit,
               state: snapshot
           ) {
            return browsed
        }

        if indexingAllowed, let indexed = await snapshotServingRefresh(snapshot) {
            return try await rankedItems(
                snapshot: indexed,
                query: query,
                limit: limit,
                state: snapshot
            )
        }

        guard isBound else { return freeformItems(for: query, state: snapshot) }
        let fallback = indexingAllowed
            ? indexingRow(configuration: snapshot.configuration)
            : homeConsentRow(configuration: snapshot.configuration)
        return freeformItems(for: query, state: snapshot) + [fallback]
    }

    /// The last snapshot, never waiting on a walk. A stale one is served as-is
    /// while exactly one refresh runs in the background.
    private func snapshotServingRefresh(_ snapshot: State) async -> PathSnapshot? {
        if let current = snapshot.index.current() {
            if !current.verified
                || Date().timeIntervalSince(current.builtAt) >= snapshot.configuration.refreshInterval {
                startRefresh(snapshot)
            }
            return current
        }
        await loadDiskCache(snapshot)
        if let current = snapshot.index.current() {
            startRefresh(snapshot)
            return current
        }
        startRefresh(snapshot)
        return nil
    }

    /// One JSON decode per launch, off the main thread, shared by every
    /// keystroke that lands while it is still running.
    private func loadDiskCache(_ snapshot: State) async {
        let task: Task<Void, Never>
        if let existing = snapshot.index.diskLoadTask() {
            task = existing
        } else {
            let disk = snapshot.diskCache
            let signature = scopeSignature(snapshot)
            let index = snapshot.index
            task = Task.detached(priority: .utility) {
                guard let entries = disk.load(signature: signature) else { return }
                index.storeLoaded(PathSnapshot(entries: entries, verified: false))
            }
            snapshot.index.setDiskLoad(task)
        }
        await task.value
    }

    private func startRefresh(_ snapshot: State) {
        guard canIndex(snapshot), snapshot.index.beginRefresh() else { return }
        let enumerator = self.enumerator
        let scope = snapshot.scope
        let kind = snapshot.configuration.kind
        let cap = max(1, snapshot.configuration.maxEntries)
        let signature = scopeSignature(snapshot)
        let disk = snapshot.diskCache
        let index = snapshot.index
        let generation = snapshot.generation
        let providerID = snapshot.configuration.id
        let scopeLabel = scope.roots.joined(separator: ",")

        // The start line always lands, so a hung build leaves a breadcrumb in
        // palette.log; the finish line carries the size and duration.
        Log.shared.info("Index build started scope=\(scopeLabel) cap=\(cap)", source: "paths")
        Task.detached(priority: .utility) { [weak self] in
            let started = Date()
            do {
                let walk = try await enumerator.walk(scope: scope, kind: kind, maxEntries: cap)
                try Task.checkCancellation()
                let entries = walk.entries
                let duration = Date().timeIntervalSince(started)
                // A timed-out walk is a partial success: use it only if it
                // learned at least as much as the snapshot already cached.
                if walk.partial {
                    let previous = index.current()?.paths.count ?? 0
                    if entries.isEmpty || entries.count < previous {
                        index.endRefresh()
                        Log.shared.warn(
                            "Index build timed out scope=\(scopeLabel) entries=\(entries.count) after \(String(format: "%.1f", duration))s; kept previous snapshot (\(previous) entries)",
                            source: "paths"
                        )
                        return
                    }
                }
                disk.save(entries, signature: signature)
                let finished = index.finishRefresh(PathSnapshot(entries: entries, verified: true))
                Log.shared.info(
                    "Index build finished scope=\(scopeLabel) entries=\(entries.count) duration=\(String(format: "%.1f", duration))s\(walk.partial ? " partial=1" : "")",
                    source: "paths"
                )
                if finished, self?.isCurrent(generation: generation) != false {
                    self?.onIndexUpdated()
                }
                _ = providerID
            } catch {
                index.endRefresh()
                Log.shared.warn(
                    "Index build failed scope=\(scopeLabel) after \(String(format: "%.1f", Date().timeIntervalSince(started)))s: \(error.localizedDescription)",
                    source: "paths"
                )
            }
        }
    }

    private func rankedItems(
        snapshot: PathSnapshot,
        query: String,
        limit: Int,
        state: State
    ) async throws -> [PluginRow] {
        let configuration = state.configuration
        let resultLimit = min(configuration.maxResults, max(1, limit))
        let ranker: any FuzzyPathRanking = snapshot.paths.count < Self.fzfThreshold
            || toolPath("fzf") == nil
            ? RankingPathRanker()
            : self.ranker
        let ranked = try await ranker.rank(
            paths: snapshot.paths,
            query: query,
            limit: resultLimit
        )

        var rows = ranked.enumerated().map { index, path in
            item(
                for: path,
                rank: index,
                isDirectory: snapshot.verified ? snapshot.directories.contains(path) : nil,
                state: state
            )
        }
        for extra in freeformItems(for: query, state: state) where !rows.contains(where: { $0.id == extra.id }) {
            rows.insert(extra, at: 0)
        }
        return rows
    }

    // MARK: - Invoke

    public func invoke(
        actionID: String,
        actionValue: JSONValue?,
        host: any FilesHost
    ) async throws -> PluginInvokeResult {
        let value = actionValue?.stringValue
        guard actionID == "install" || value == "install" else {
            return PluginInvokeResult()
        }
        let opened = try await host.openTerminal(command: ["brew", "install", "fd", "fzf"])
        return opened
            ? PluginInvokeResult()
            : PluginInvokeResult(ok: false, message: "Could not open a terminal")
    }

    // MARK: - Capability helpers

    /// Roots of the active scope, expanded and canonical for callers.
    public func roots() -> [String] {
        currentState().scope.expandedRoots.map { FDEnumerator.canonicalPath($0) }
    }

    public var scopeName: String {
        currentState().configuration.scopeName
    }

    public var kind: PathKind {
        currentState().configuration.kind
    }

    public func capabilitySearch(params: JSONValue?) async throws -> [PluginRow] {
        let object = params?.objectValue ?? [:]
        let query = object["query"]?.stringValue ?? ""
        // A single JSON-RPC response must stay under the 1 MiB frame cap.
        let requested = object["limit"]?.intValue ?? 50
        let limit = max(1, min(requested, 500))
        return try await search(query: query, isBound: true, limit: limit)
    }

    // MARK: - Rows

    private struct Metadata {
        var isDirectory: Bool
        var size: Int?
        var modified: Double?
    }

    private func metadata(for path: String, fallbackIsDirectory: Bool?) -> Metadata {
        var info = stat()
        guard stat(path, &info) == 0 else {
            return Metadata(isDirectory: fallbackIsDirectory ?? false, size: nil, modified: nil)
        }
        let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
        return Metadata(
            isDirectory: isDirectory,
            size: isDirectory ? nil : Int(info.st_size),
            modified: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        )
    }

    /// `known` comes straight from the enumeration, which already stat'ed the
    /// path; browse and freeform rows pass nil.
    private func item(
        for path: String,
        rank: Int,
        isDirectory known: Bool? = nil,
        state: State
    ) -> PluginRow {
        let configuration = state.configuration
        let metadata = metadata(for: path, fallbackIsDirectory: known)
        let isDirectory = known ?? metadata.isDirectory
        let name = (path as NSString).lastPathComponent
        let trimmed = PathExpansion.displayPath(path, home: configuration.home)
        let ext = (path as NSString).pathExtension

        var actions: [PluginAction] = [
            PluginAction(
                id: "open",
                title: "Open with \(configuration.openWith)",
                kind: "open_path_with",
                value: .object(["path": .string(path), "app": .string(configuration.openWith)])
            ),
        ]

        switch configuration.secondary.lowercased() {
        case "open":
            actions.append(PluginAction(id: "open-default", title: "Open", kind: "open_path", value: .string(path)))
        case "copy":
            actions.append(PluginAction(id: "copy", title: "Copy Path", kind: "copy_text", value: .string(path)))
        default:
            actions.append(PluginAction(id: "reveal", title: "Reveal in Finder", kind: "reveal", value: .string(path)))
        }

        if !actions.contains(where: { $0.kind == "reveal" }) {
            actions.append(PluginAction(id: "reveal-extra", title: "Reveal in Finder", kind: "reveal", value: .string(path)))
        }
        if !actions.contains(where: { $0.kind == "copy_text" }) {
            actions.append(PluginAction(id: "copy-extra", title: "Copy Path", kind: "copy_text", value: .string(path)))
        }
        let terminalPath = isDirectory ? path : (path as NSString).deletingLastPathComponent
        actions.append(PluginAction(
            id: "term-here",
            title: "Open in Embedded Terminal",
            kind: "custom",
            value: .object(["path": .string(terminalPath)])
        ))

        // Editor rows should not pretend a second project opens in its own
        // window when the editor can only reuse the one that is open.
        let subtitle = EditorLaunch.reusesOpenWindow(app: configuration.openWith)
            ? trimmed + " · reuses the open window"
            : trimmed

        return PluginRow(
            id: path,
            title: name,
            subtitle: subtitle,
            icon: isDirectory ? .symbol("folder.fill") : .file(path),
            badge: isDirectory ? "folder" : (ext.isEmpty ? nil : ext.uppercased()),
            score: 1_000 - Double(rank),
            preview: .files([path]),
            path: path,
            isDirectory: isDirectory,
            size: metadata.size,
            modified: metadata.modified,
            actions: actions
        )
    }

    private func directoryWithinScope(_ dir: String, scope: Scope) -> Bool {
        let target = FDEnumerator.canonicalPath(dir)
        for root in scope.expandedRoots {
            let canonical = FDEnumerator.canonicalPath(root)
            if target == canonical { return true }
            let prefix = canonical == "/" ? "/" : canonical + "/"
            if target.hasPrefix(prefix) { return true }
        }
        return false
    }

    /// `~/dev/` browses that directory breadth-first: direct children first,
    /// then the next level. This keeps navigation predictable instead of
    /// letting fzf scatter deep paths above the folder you are standing in.
    private func browseItems(
        for query: String,
        limit: Int,
        state: State
    ) async throws -> [PluginRow]? {
        guard canIndex(state) else { return nil }
        let configuration = state.configuration
        let scope = state.scope
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix("/"), !trimmed.isEmpty else { return nil }

        let dir: String
        if trimmed.hasPrefix("/") {
            dir = (trimmed as NSString).standardizingPath
        } else if trimmed.hasPrefix("~") {
            dir = PathExpansion.expand(trimmed, home: configuration.home)
        } else {
            dir = ((configuration.home + "/" + trimmed) as NSString).standardizingPath
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        if !configuration.freeform, !directoryWithinScope(dir, scope: scope) {
            return nil
        }

        let browseScope = Scope(
            roots: [dir],
            exclude: scope.exclude,
            include: scope.include,
            includeHidden: scope.includeHidden,
            maxDepth: min(scope.maxDepth, 3),
            respectGitignore: scope.respectGitignore
        )
        var paths = try await enumerator.enumerate(scope: browseScope, kind: configuration.kind)
        try Task.checkCancellation()

        let manager = FileManager.default
        paths.sort { lhs, rhs in
            let lhsDepth = lhs.dropFirst(dir.count).filter { $0 == "/" }.count
            let rhsDepth = rhs.dropFirst(dir.count).filter { $0 == "/" }.count
            if lhsDepth != rhsDepth { return lhsDepth < rhsDepth }
            var lhsDir: ObjCBool = false
            var rhsDir: ObjCBool = false
            manager.fileExists(atPath: lhs, isDirectory: &lhsDir)
            manager.fileExists(atPath: rhs, isDirectory: &rhsDir)
            if lhsDir.boolValue != rhsDir.boolValue { return lhsDir.boolValue }
            return (lhs as NSString).lastPathComponent.localizedStandardCompare((rhs as NSString).lastPathComponent) == .orderedAscending
        }
        let cap = max(1, min(configuration.maxResults, max(1, limit)))
        return paths.prefix(cap).enumerated().map { index, path in
            item(for: path, rank: -1_000 + index, state: state)
        }
    }

    private func freeformItems(for query: String, state: State) -> [PluginRow] {
        let configuration = state.configuration
        guard configuration.freeform else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasSuffix("/") else { return [] }

        let expanded: String
        if trimmed.hasPrefix("/") {
            expanded = (trimmed as NSString).standardizingPath
        } else if trimmed.hasPrefix("~") {
            expanded = PathExpansion.expand(trimmed, home: configuration.home)
        } else if trimmed.hasPrefix("./") || trimmed.hasPrefix("../") || trimmed.contains("/") {
            expanded = ((configuration.home + "/" + trimmed) as NSString).standardizingPath
        } else {
            expanded = configuration.home + "/" + trimmed
        }

        guard PathFilter.isUsable(expanded, expected: configuration.kind) else { return [] }
        return [item(for: expanded, rank: -1_000, state: state)]
    }

    private func indexingRow(configuration: FilesPluginConfiguration) -> PluginRow {
        PluginRow(
            id: "\(configuration.id):indexing",
            title: "Indexing files…",
            subtitle: "Results appear when the \(configuration.scopeName) scan finishes",
            icon: .symbol("hourglass"),
            score: 10_000
        )
    }

    private func homeConsentRow(configuration: FilesPluginConfiguration) -> PluginRow {
        PluginRow(
            id: "\(configuration.id):home-consent",
            title: "Home indexing is off",
            subtitle: "Turn on “Index my home folder” in Settings › File indexing",
            icon: .symbol("lock.shield"),
            score: 10_000,
            trouble: PluginTrouble(
                title: "Home indexing is off",
                detail: "Palette only walks ~ after you opt in.",
                settingsAnchor: "providers-indexing"
            )
        )
    }

    private func installRow(
        missing: [String],
        configuration: FilesPluginConfiguration
    ) -> PluginRow {
        PluginRow(
            id: "install-tools",
            title: "Install fd",
            subtitle: "Missing \(missing.joined(separator: " and ")) — run brew install fd fzf",
            icon: .symbol("exclamationmark.triangle"),
            score: 10_000,
            actions: [
                PluginAction(
                    id: "install",
                    title: "Open Terminal and Install",
                    kind: "custom",
                    value: .string("install")
                ),
            ]
        )
    }
}
