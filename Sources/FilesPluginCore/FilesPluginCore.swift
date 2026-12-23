import Darwin
import Foundation
import PaletteCore
import PalettePathEngine
import PalettePluginSDK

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
        maxEntries: Int = NativeEnumerator.defaultMaxEntries,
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

/// Host services file actions need. The executable adapts this to
/// `PluginContext`; tests use a recording double.
public protocol FilesActionHost: Sendable {
    func prompt(title: String, placeholder: String?) async -> String?
    func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool
    func notify(_ message: String, level: String) async
}

public extension FilesActionHost {
    func notify(_ message: String) async {
        await notify(message, level: "info")
    }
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
        let maxEntries = max(1, settings["max_entries"]?.intValue ?? NativeEnumerator.defaultMaxEntries)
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

/// One scope's paths, ready to rank: the flat list plus directory flags
/// captured during the walk.
private struct PathSnapshot: Sendable {
    let entries: [PathEntry]
    let prepared: PreparedPathIndex
    let directories: Set<String>
    /// True when the rows came from a live walk, which already validated them.
    let verified: Bool
    let builtAt: Date

    init(entries: [PathEntry], verified: Bool, builtAt: Date = Date()) {
        var directories: Set<String> = []
        directories.reserveCapacity(entries.count / 8)
        for entry in entries where entry.isDirectory {
            directories.insert(entry.path)
        }
        self.entries = entries
        self.prepared = PreparedPathIndex(entries: entries)
        self.directories = directories
        self.verified = verified
        self.builtAt = builtAt
    }
}

/// The last good snapshot plus the one in-flight refresh. A keystroke reads
/// the snapshot under the lock and never waits on the walk.
private final class PathIndexState: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: PathSnapshot?
    private var refreshing = false
    private var dirty = false
    private var watcher: PathChangeWatcher?
    private var watcherGeneration: Int?
    private var diskLoad: Task<Void, Never>?
    private var homeAllowed: Bool

    init(homeAllowed: Bool) {
        self.homeAllowed = homeAllowed
    }

    deinit {
        watcher?.stop()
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
            dirty = false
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
        lock.withLock {
            refreshing = false
            dirty = false
        }
    }

    /// FSEvents saw a change. Keeps the current snapshot (stale-while-
    /// revalidate) and returns true when no refresh is already running.
    func noteChange() -> Bool {
        lock.withLock {
            dirty = true
            return !refreshing
        }
    }

    func isDirty() -> Bool {
        lock.withLock { dirty }
    }

    /// Installs one watcher per state generation; older streams are released
    /// when settings replace the state.
    func installWatcher(generation: Int, make: () -> PathChangeWatcher?) {
        let needed = lock.withLock { watcherGeneration != generation }
        guard needed else { return }
        let created = make()
        let old: PathChangeWatcher? = lock.withLock {
            let previous = watcher
            watcher = created
            watcherGeneration = created == nil ? nil : generation
            return previous
        }
        old?.stop()
    }
}

/// Loaded learned path usage, shared by the snapshot/refresh paths.
private final class PathUsageState: @unchecked Sendable {
    let store: PathUsageStore
    private let lock = NSLock()
    private var usage: [String: PathUsage]

    init(store: PathUsageStore) {
        self.store = store
        self.usage = store.load()
    }

    func snapshot() -> [String: PathUsage] {
        lock.withLock { usage }
    }

    func record(path: String, now: Date) -> ([String: PathUsage], PathUsageStore) {
        lock.withLock {
            var entry = usage[path] ?? PathUsage(uses: 0, lastUsed: now)
            entry.uses = min(entry.uses + 1, 10_000)
            entry.lastUsed = now
            usage[path] = entry
            if usage.count > PathUsageStore.maxEntries * 2 {
                usage = PathUsageStore.pruned(usage)
            }
            return (usage, store)
        }
    }
}

/// First-party `files` capability core: the native paths engine. Search reads
/// an in-memory snapshot, browses directories for trailing `/`, offers exact
/// freeform paths, ranks in-process, and refreshes over a native walk in the
/// background (with FSEvents invalidation and a SQLite disk snapshot).
public final class FilesPluginCore: @unchecked Sendable {
    /// Custom action ids `invoke` handles; `term-here` is handled by the host.
    public static let handledCustomActions: Set<String> = [
        "trash", "rename", "duplicate", "move-to", "copy-to",
        "trash-selected", "move-selected", "copy-selected",
    ]
    public static let hostHandledCustomActions: Set<String> = ["term-here"]

    private struct State {
        var configuration: FilesPluginConfiguration
        var scope: Scope
        var cacheDirectory: URL
        var diskCache: PathDiskCache
        var index: PathIndexState
        var usage: PathUsageState
        var generation: Int
    }

    private let stateLock = NSLock()
    private var state: State
    private let usageSaveQueue = DispatchQueue(label: "dev.myleshen.palette.files.usage", qos: .utility)
    private let defaultHome: String
    private let defaultCacheDirectory: URL
    private let enumerator: any PathEnumerating
    private let ranker: any FuzzyPathRanking
    /// FSEvents invalidation is enabled for the real native walker; tests
    /// injecting scripted enumerators opt out so a shared /tmp watcher cannot
    /// trigger extra walks behind their back.
    private let watchesFileSystem: Bool
    private let onIndexUpdated: @Sendable () -> Void

    public init(
        configuration: FilesPluginConfiguration,
        scope: Scope,
        cacheDirectory: URL,
        enumerator: any PathEnumerating = NativeEnumerator(),
        ranker: any FuzzyPathRanking = RankingPathRanker(),
        watchesFileSystem: Bool? = nil,
        onIndexUpdated: @escaping @Sendable () -> Void = {}
    ) {
        self.defaultHome = configuration.home
        self.defaultCacheDirectory = cacheDirectory
        self.enumerator = enumerator
        self.ranker = ranker
        self.watchesFileSystem = watchesFileSystem ?? (enumerator is NativeEnumerator)
        self.onIndexUpdated = onIndexUpdated
        self.state = State(
            configuration: configuration,
            scope: scope,
            cacheDirectory: cacheDirectory,
            diskCache: PathDiskCache(directory: cacheDirectory),
            index: PathIndexState(homeAllowed: configuration.homeIndexingAllowed),
            usage: PathUsageState(store: PathUsageStore(directory: cacheDirectory)),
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
                usage: PathUsageState(store: PathUsageStore(directory: resolved.cacheDirectory)),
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

    /// True when this plugin walks the whole home folder, which is the walk
    /// that raises macOS folder prompts.
    private func indexesHomeFolder(_ snapshot: State) -> Bool {
        let home = snapshot.configuration.home
        let standardized = (home as NSString).standardizingPath
        return snapshot.scope.expandedRoots.contains { root in
            root == home || root == standardized
                || PathCanonical.canonicalPath(root) == PathCanonical.canonicalPath(home)
        }
    }

    private func canIndex(_ snapshot: State) -> Bool {
        !indexesHomeFolder(snapshot) || snapshot.index.homeIsAllowed()
    }

    /// Loads the disk cache and refreshes now. The walk itself never runs on
    /// the caller's actor and never blocks a query.
    public func prewarm() async {
        let snapshot = currentState()
        guard canIndex(snapshot) else { return }
        await loadDiskCache(snapshot)
        if let current = snapshot.index.current(),
           current.verified,
           !snapshot.index.isDirty(),
           Date().timeIntervalSince(current.builtAt) < snapshot.configuration.refreshInterval {
            return
        }
        startRefresh(snapshot)
    }

    /// Identifies the walk: every field that changes which paths the walker
    /// sees, including the walker version.
    private func scopeSignature(_ snapshot: State) -> String {
        [
            "walker:native1",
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

    public func search(
        query: String,
        isBound: Bool,
        limit: Int,
        selectedIDs: Set<String> = []
    ) async throws -> [PluginRow] {
        let snapshot = currentState()
        let indexingAllowed = canIndex(snapshot)
        if indexingAllowed,
           let browsed = try await browseItems(
               for: query,
               limit: limit,
               state: snapshot
           ) {
            return withSelectionRow(browsed, selectedIDs: selectedIDs, configuration: snapshot.configuration)
        }

        if indexingAllowed, let indexed = await snapshotServingRefresh(snapshot) {
            let rows = try await rankedItems(
                snapshot: indexed,
                query: query,
                limit: limit,
                state: snapshot
            )
            return withSelectionRow(rows, selectedIDs: selectedIDs, configuration: snapshot.configuration)
        }

        guard isBound else {
            return withSelectionRow(
                freeformItems(for: query, state: snapshot),
                selectedIDs: selectedIDs,
                configuration: snapshot.configuration
            )
        }
        let fallback = indexingAllowed
            ? indexingRow(configuration: snapshot.configuration)
            : homeConsentRow(configuration: snapshot.configuration)
        return withSelectionRow(
            freeformItems(for: query, state: snapshot) + [fallback],
            selectedIDs: selectedIDs,
            configuration: snapshot.configuration
        )
    }

    /// Multi-select uses the host's `selectedIDs` (toggled with Space on the
    /// rows marked selectable). While at least one visible file row is
    /// selected, prepend one action row with the batch operations.
    private func withSelectionRow(
        _ rows: [PluginRow],
        selectedIDs: Set<String>,
        configuration: FilesPluginConfiguration
    ) -> [PluginRow] {
        guard !selectedIDs.isEmpty else { return rows }
        let selected = rows
            .filter { $0.path != nil && $0.selectable == true && selectedIDs.contains($0.id) }
            .map(\.id)
        guard !selected.isEmpty else { return rows }
        return [selectionRow(paths: selected, configuration: configuration)] + rows
    }

    private func selectionRow(paths: [String], configuration: FilesPluginConfiguration) -> PluginRow {
        let count = paths.count
        let noun = count == 1 ? "item" : "items"
        let values: JSONValue = .array(paths.map { .string($0) })
        return PluginRow(
            id: "\(configuration.id):selection",
            title: "\(count) \(noun) selected",
            subtitle: "Copy Paths, Move to Trash, Move to…, Copy to… in ⌘K",
            icon: .symbol("checkmark.circle"),
            badge: "\(count) SELECTED",
            score: 20_000,
            actions: [
                PluginAction(
                    id: "copy-selected-paths",
                    title: count == 1 ? "Copy Path" : "Copy \(count) Paths",
                    kind: "copy_text",
                    value: .string(paths.joined(separator: "\n"))
                ),
                PluginAction(id: "move-selected", title: "Move \(count) to…", kind: "custom", value: values),
                PluginAction(id: "copy-selected", title: "Copy \(count) to…", kind: "custom", value: values),
                PluginAction(id: "trash-selected", title: "Move \(count) to Trash…", kind: "custom", value: values),
            ]
        )
    }

    /// The last snapshot, never waiting on a walk. A stale one is served as-is
    /// while exactly one refresh runs in the background.
    private func snapshotServingRefresh(_ snapshot: State) async -> PathSnapshot? {
        if let current = snapshot.index.current() {
            if !current.verified
                || snapshot.index.isDirty()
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

    /// One SQLite snapshot read per launch, off the main thread, shared by every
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
        let watchPaths = scope.expandedRoots.filter { root in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        let watchFileSystem = self.watchesFileSystem
        let eventFilter = self.makeEventFilter(scope: scope)
        let scopeLabel = scope.roots.joined(separator: ",")
        // The start line always lands, so a hung walk leaves a breadcrumb in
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
                    let previous = index.current()?.entries.count ?? 0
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
                if watchFileSystem {
                    index.installWatcher(generation: generation) {
                        PathChangeWatcher(paths: watchPaths, eventFilter: eventFilter) { [weak self] in
                            self?.fileSystemChanged(generation: generation)
                        }
                    }
                }
                Log.shared.info(
                    "Index build finished scope=\(scopeLabel) entries=\(entries.count) duration=\(String(format: "%.1f", duration))s\(walk.partial ? " partial=1" : "")",
                    source: "paths"
                )
                if finished, self?.isCurrent(generation: generation) != false {
                    self?.onIndexUpdated()
                }
                if index.isDirty(), self?.isCurrent(generation: generation) == true {
                    self?.startRefresh(self?.currentState() ?? snapshot)
                }
            } catch {
                index.endRefresh()
                Log.shared.warn(
                    "Index build failed scope=\(scopeLabel) after \(String(format: "%.1f", Date().timeIntervalSince(started)))s: \(error.localizedDescription)",
                    source: "paths"
                )
            }
        }
    }

    /// Filters FSEvents paths the same way the walk ignores them, so writes to
    /// excluded folders, hidden state/cache dirs and out-of-scope paths never
    /// trigger a refresh loop.
    private func makeEventFilter(scope: Scope) -> @Sendable (String) -> Bool {
        let roots = scope.expandedRoots.map { PathCanonical.canonicalPath($0) }
        let includeHidden = scope.includeHidden
        let excludes = Set(scope.fdExcludeBasenames)
        let maxDepth = max(1, scope.maxDepth)
        return { path in
            let standardized = (path as NSString).standardizingPath
            guard let root = roots.first(where: { root in
                root == "/" || standardized == root || standardized.hasPrefix(root + "/")
            }) else { return false }
            let prefix = root == "/" ? "/" : root + "/"
            guard standardized.hasPrefix(prefix) else { return true }
            let relative = String(standardized.dropFirst(prefix.count))
            let components = relative.split(separator: "/")
            if components.count > maxDepth { return false }
            for component in components {
                let name = String(component)
                if !includeHidden, name.hasPrefix(".") { return false }
                if excludes.contains(name) { return false }
            }
            return true
        }
    }

    /// FSEvents debounced a change: keep serving the snapshot and refresh.
    private func fileSystemChanged(generation: Int) {
        guard isCurrent(generation: generation) else { return }
        let snapshot = currentState()
        guard snapshot.generation == generation else { return }
        if snapshot.index.noteChange() {
            startRefresh(snapshot)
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
        let signals = PathRankingSignals(
            directories: snapshot.directories,
            usage: state.usage.snapshot(),
            now: Date(),
            // `/edit` mixes files and folders: prefer a file when the query
            // matches both equally. `/editf` is directories-only already.
            directoryScoreDelta: configuration.kind == .any ? -12 : 0
        )
        let ranked: [String]
        if let defaultRanker = ranker as? RankingPathRanker {
            ranked = try await defaultRanker.rank(
                prepared: snapshot.prepared,
                query: query,
                limit: resultLimit,
                signals: signals
            )
        } else {
            ranked = try await ranker.rank(
                entries: snapshot.entries,
                query: query,
                limit: resultLimit,
                signals: signals
            )
        }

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

    /// Every successful activation of a files row is a selection signal for
    /// frecency ranking. The host performs the actual open/reveal/copy; file
    /// operations come back here as custom actions.
    public func invoke(
        actionID: String,
        actionValue: JSONValue?,
        itemID: String = "",
        host: (any FilesActionHost)? = nil
    ) async throws -> PluginInvokeResult {
        if Self.handledCustomActions.contains(actionID) {
            return await performFileAction(
                actionID: actionID,
                actionValue: actionValue,
                itemID: itemID,
                host: host
            )
        }
        recordSelection(path: itemID)
        return PluginInvokeResult()
    }

    // MARK: - File operations

    private func performFileAction(
        actionID: String,
        actionValue: JSONValue?,
        itemID: String,
        host: (any FilesActionHost)?
    ) async -> PluginInvokeResult {
        guard let host else {
            return PluginInvokeResult(ok: false, message: "File actions need a host")
        }
        let paths = FileOperations.paths(from: actionValue)
        switch actionID {
        case "trash":
            return await trash(path: paths.first, host: host)
        case "trash-selected":
            return await trashSelected(paths: paths, host: host)
        case "rename":
            guard paths.count == 1 else {
                return await reportFailure("Action needs one path", host: host)
            }
            return await rename(path: paths[0], host: host)
        case "duplicate":
            guard paths.count == 1 else {
                return await reportFailure("Action needs one path", host: host)
            }
            return await duplicate(path: paths[0], host: host)
        case "move-to":
            guard paths.count == 1 else {
                return await reportFailure("Action needs one path", host: host)
            }
            return await transfer(path: paths[0], move: true, host: host)
        case "copy-to":
            guard paths.count == 1 else {
                return await reportFailure("Action needs one path", host: host)
            }
            return await transfer(path: paths[0], move: false, host: host)
        case "move-selected":
            return await transferSelected(paths: paths, move: true, host: host)
        case "copy-selected":
            return await transferSelected(paths: paths, move: false, host: host)
        default:
            return PluginInvokeResult()
        }
    }

    private func reportFailure(_ message: String, host: any FilesActionHost) async -> PluginInvokeResult {
        await host.notify(message, level: "error")
        return PluginInvokeResult(ok: false, message: message)
    }

    private func errorMessage(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func trash(path: String?, host: any FilesActionHost) async -> PluginInvokeResult {
        guard let path else { return await reportFailure("Action is missing a path", host: host) }
        let source: URL
        do {
            source = try FileOperations.validateSource(path)
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
        let confirmed = await host.confirm(
            title: "Move “\(source.lastPathComponent)” to the Trash?",
            message: "You can restore it from the Trash.",
            confirmTitle: "Move to Trash",
            destructive: true
        )
        guard confirmed else { return PluginInvokeResult() }
        do {
            _ = try FileOperations.trash(source.path)
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
        invalidateAfterMutation()
        await host.notify("Moved “\(source.lastPathComponent)” to the Trash")
        return PluginInvokeResult()
    }

    private func trashSelected(paths: [String], host: any FilesActionHost) async -> PluginInvokeResult {
        guard !paths.isEmpty else {
            return await reportFailure("No items are selected", host: host)
        }
        let sources: [URL]
        do {
            sources = try paths.map { try FileOperations.validateSource($0) }
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
        let count = sources.count
        let confirmed = await host.confirm(
            title: "Move \(count) \(count == 1 ? "item" : "items") to the Trash?",
            message: "You can restore them from the Trash.",
            confirmTitle: "Move to Trash",
            destructive: true
        )
        guard confirmed else { return PluginInvokeResult() }
        var moved = 0
        do {
            for source in sources {
                _ = try FileOperations.trash(source.path)
                moved += 1
            }
        } catch {
            if moved > 0 { invalidateAfterMutation() }
            let prefix = moved > 0 ? "Moved \(moved) of \(count); " : ""
            return await reportFailure("\(prefix)\(errorMessage(error))", host: host)
        }
        invalidateAfterMutation()
        await host.notify("Moved \(count) \(count == 1 ? "item" : "items") to the Trash")
        return PluginInvokeResult()
    }

    private func rename(path: String, host: any FilesActionHost) async -> PluginInvokeResult {
        let source: URL
        do {
            source = try FileOperations.validateSource(path)
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
        guard let entered = await host.prompt(
            title: "Rename “\(source.lastPathComponent)”",
            placeholder: source.lastPathComponent
        ) else { return PluginInvokeResult() }
        do {
            let destination = try FileOperations.rename(source.path, to: entered)
            if destination.path == source.path {
                await host.notify("Name unchanged")
                return PluginInvokeResult()
            }
            invalidateAfterMutation()
            await host.notify("Renamed “\(source.lastPathComponent)” to “\(destination.lastPathComponent)”")
            return PluginInvokeResult()
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
    }

    private func duplicate(path: String, host: any FilesActionHost) async -> PluginInvokeResult {
        let source: URL
        do {
            source = try FileOperations.validateSource(path)
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
        do {
            let destination = try FileOperations.duplicate(source.path)
            invalidateAfterMutation()
            await host.notify("Duplicated as “\(destination.lastPathComponent)”")
            return PluginInvokeResult()
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
    }

    private func transfer(path: String, move: Bool, host: any FilesActionHost) async -> PluginInvokeResult {
        let source: URL
        do {
            source = try FileOperations.validateSource(path)
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
        let verb = move ? "Move" : "Copy"
        guard let entered = await host.prompt(
            title: "\(verb) “\(source.lastPathComponent)” to folder",
            placeholder: "~/Desktop"
        ) else { return PluginInvokeResult() }
        do {
            let destination = move
                ? try FileOperations.move(source.path, toDirectory: entered, home: configurationHome())
                : try FileOperations.copy(source.path, toDirectory: entered, home: configurationHome())
            invalidateAfterMutation()
            await host.notify("\(move ? "Moved" : "Copied") “\(source.lastPathComponent)” to “\(destination.lastPathComponent)”")
            return PluginInvokeResult()
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
    }

    private func transferSelected(paths: [String], move: Bool, host: any FilesActionHost) async -> PluginInvokeResult {
        guard !paths.isEmpty else {
            return await reportFailure("No items are selected", host: host)
        }
        let sources: [URL]
        do {
            sources = try paths.map { try FileOperations.validateSource($0) }
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
        let verb = move ? "Move" : "Copy"
        let count = sources.count
        guard let entered = await host.prompt(
            title: "\(verb) \(count) \(count == 1 ? "item" : "items") to folder",
            placeholder: "~/Desktop"
        ) else { return PluginInvokeResult() }
        do {
            _ = try FileOperations.validateDestinationDirectory(entered, home: configurationHome())
        } catch {
            return await reportFailure(errorMessage(error), host: host)
        }
        var destinations: [URL] = []
        do {
            for source in sources {
                let destination = move
                    ? try FileOperations.move(source.path, toDirectory: entered, home: configurationHome())
                    : try FileOperations.copy(source.path, toDirectory: entered, home: configurationHome())
                destinations.append(destination)
            }
        } catch {
            if !destinations.isEmpty { invalidateAfterMutation() }
            let prefix = destinations.isEmpty ? "" : "\(move ? "Moved" : "Copied") \(destinations.count) of \(count); "
            return await reportFailure("\(prefix)\(errorMessage(error))", host: host)
        }
        invalidateAfterMutation()
        await host.notify("\(move ? "Moved" : "Copied") \(count) \(count == 1 ? "item" : "items")")
        return PluginInvokeResult()
    }

    private func configurationHome() -> String {
        currentState().configuration.home
    }

    /// A mutation makes the in-memory snapshot stale. Mark it dirty and use
    /// the existing background refresh path; a refresh already running picks
    /// the dirty flag up when it finishes.
    private func invalidateAfterMutation() {
        let snapshot = currentState()
        if snapshot.index.noteChange() {
            startRefresh(snapshot)
        }
    }

    private func recordSelection(path: String, now: Date = Date()) {
        guard path.hasPrefix("/") else { return }
        let state = currentState()
        let (usage, store) = state.usage.record(path: path, now: now)
        usageSaveQueue.async {
            store.save(usage)
        }
    }

    // MARK: - Capability helpers

    /// Roots of the active scope, expanded and canonical for callers.
    public func roots() -> [String] {
        currentState().scope.expandedRoots.map { PathCanonical.canonicalPath($0) }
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
        let fileActionValue: JSONValue = .object(["path": .string(path)])
        actions.append(PluginAction(id: "rename", title: "Rename…", kind: "custom", value: fileActionValue))
        actions.append(PluginAction(id: "duplicate", title: "Duplicate", kind: "custom", value: fileActionValue))
        actions.append(PluginAction(id: "move-to", title: "Move to…", kind: "custom", value: fileActionValue))
        actions.append(PluginAction(id: "copy-to", title: "Copy to…", kind: "custom", value: fileActionValue))
        actions.append(PluginAction(id: "trash", title: "Move to Trash…", kind: "custom", value: fileActionValue))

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
            selectable: true,
            path: path,
            isDirectory: isDirectory,
            size: metadata.size,
            modified: metadata.modified,
            actions: actions
        )
    }

    private func directoryWithinScope(_ dir: String, scope: Scope) -> Bool {
        let target = PathCanonical.canonicalPath(dir)
        for root in scope.expandedRoots {
            let canonical = PathCanonical.canonicalPath(root)
            if target == canonical { return true }
            let prefix = canonical == "/" ? "/" : canonical + "/"
            if target.hasPrefix(prefix) { return true }
        }
        return false
    }

    /// `~/dev/` browses that directory breadth-first: direct children first,
    /// then the next level. This keeps navigation predictable instead of
    /// letting deep matches scatter above the folder you are standing in.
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
}
