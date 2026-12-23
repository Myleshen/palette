import Foundation
import XCTest
import PaletteCore
import PalettePlatform
import PalettePathEngine
@testable import PaletteProviders
import PaletteRuntime
import BitwardenPluginCore
import PalettePluginSDK
import GitHubPluginCore
import FilesPluginCore
import SnippetsPluginCore
import ThemePluginCore

private actor ScaleBridge: HostBridge {
    private(set) var notes: [String] = []

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }

    func notify(_ message: String) async {
        notes.append(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}


private struct ScaleBitwardenHost: BitwardenHost {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async throws {}
    func beginProgress(_ message: String) async {}
    func openTerminal(command: [String]) async throws -> Bool { true }
}

/// Minimal PaletteProvider adapter so the registry budget test still exercises
/// the bundled GitHub core once the native provider is gone.
private final class GitHubCoreScaleProvider: PaletteProvider {
    let core: GitHubCore
    let kind: GitHubKind
    let descriptor: ProviderDescriptor

    init(core: GitHubCore, kind: GitHubKind) {
        self.core = core
        self.kind = kind
        self.descriptor = ProviderDescriptor(
            id: "github",
            name: "GitHub",
            trigger: "gh",
            priority: 44,
            icon: "symbol:chevron.left.forwardslash.chevron.right",
            group: ProviderGroup(id: "github", name: "GitHub", order: 10),
            extraTriggers: ["ghp", "ghi", "gha", "ghn", "ghr", "ghb"],
            capabilities: ["codehost"]
        )
    }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let rows = await core.search(kind: kind, query: request.text)
        return rows.map { row in
            PaletteItem(
                id: row.id,
                title: row.title,
                subtitle: row.subtitle,
                badge: row.badge,
                group: row.group,
                score: row.score ?? 0,
                providerID: descriptor.id,
                providerName: descriptor.name
            )
        }
    }
}

/// Minimal PaletteProvider adapter so the scale/registry budgets exercise the
/// bundled files core once the native paths provider is gone.
private final class FilesCoreScaleProvider: PaletteProvider {
    let core: FilesPluginCore
    let descriptor: ProviderDescriptor

    init(
        core: FilesPluginCore,
        id: String = "neo",
        name: String = "Editor",
        trigger: String = "edit"
    ) {
        self.core = core
        self.descriptor = ProviderDescriptor(
            id: id,
            name: name,
            trigger: trigger,
            priority: 60,
            icon: "symbol:pencil",
            capabilities: ["files"]
        )
    }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let rows = try await core.search(
            query: request.text,
            isBound: request.isBound,
            limit: request.limit
        )
        return rows.map { row in
            PaletteItem(
                id: row.id,
                title: row.title,
                subtitle: row.subtitle,
                badge: row.badge,
                score: row.score ?? 0,
                providerID: descriptor.id,
                providerName: descriptor.name
            )
        }
    }
}

private struct ScaleSnippetsHost: SnippetsHost {
    func readClipboard() async throws -> String { "" }
    func writeClipboard(_ text: String) async throws {}
    func notify(_ message: String) async throws {}
}

/// Minimal adapter so the registry budget exercises the bundled theme core.
private final class ThemeCoreScaleProvider: PaletteProvider {
    let core: ThemeCore
    let descriptor = ProviderDescriptor(
        id: "theme",
        name: "Themes",
        trigger: "theme",
        priority: 5,
        icon: "symbol:circle.lefthalf.filled"
    )

    init(core: ThemeCore) {
        self.core = core
    }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let rows = await core.search(query: request.text, currentThemeID: nil, themingEnabled: false)
        return rows.map { row in
            PaletteItem(
                id: row.id,
                title: row.title,
                subtitle: row.subtitle,
                badge: row.badge,
                group: row.group,
                score: row.score ?? 0,
                providerID: descriptor.id,
                providerName: descriptor.name
            )
        }
    }
}

/// Minimal adapter so the registry budget exercises the bundled snippet core.
private final class SnippetsCoreScaleProvider: PaletteProvider {
    let core: SnippetsCore
    let descriptor = ProviderDescriptor(
        id: "snip",
        name: "Snippets",
        trigger: "snip",
        priority: 59,
        icon: "symbol:doc.text"
    )

    init(core: SnippetsCore) {
        self.core = core
    }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let rows = try await core.search(query: request.text, isBound: request.isBound, host: ScaleSnippetsHost())
        return rows.map { row in
            PaletteItem(
                id: row.id,
                title: row.title,
                subtitle: row.subtitle,
                badge: row.badge,
                group: row.group,
                score: row.score ?? 0,
                providerID: descriptor.id,
                providerName: descriptor.name
            )
        }
    }
}

private func elapsedMilliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000
        + Double(duration.components.attoseconds) / 1e15
}

private func timed<T>(_ body: () async throws -> T) async rethrows -> (T, Double) {
    let clock = ContinuousClock()
    let start = clock.now
    let value = try await body()
    return (value, elapsedMilliseconds(start.duration(to: clock.now)))
}

private func report(
    _ provider: String,
    entries: Int,
    cold: Double?,
    warm: Double?,
    results: Int,
    status: String = "PASS"
) {
    let coldText = cold.map { String(format: "%.1f", $0) } ?? "-"
    let warmText = warm.map { String(format: "%.1f", $0) } ?? "-"
    print("SCALE\t\(provider)\t\(entries)\t\(coldText)\t\(warmText)\t\(results)\t\(status)")
}

private func withFakeBin<T>(_ bin: URL, _ body: () async throws -> T) async rethrows -> T {
    let original = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    setenv("PATH", bin.path + ":" + original, 1)
    ToolLocator.shared.configure(extraPaths: [bin.path])
    defer {
        setenv("PATH", original, 1)
        ToolLocator.shared.configure(extraPaths: [])
    }
    return try await body()
}

final class ProviderScaleTests: XCTestCase {
    override func setUpWithError() throws {
        // The synthetic 1000-entry fixtures run in the normal local `swift test`
        // gate before a PR; the shared CI runners skip them so pipeline time
        // stays down.
        if ProcessInfo.processInfo.environment["CI"] != nil {
            throw XCTSkip("provider scale tests are local-only")
        }
    }
    override class func tearDown() {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            await ScaleFixtureBox.shared.cleanup()
            semaphore.signal()
        }
        semaphore.wait()
        super.tearDown()
    }

    private func fixture() async throws -> ScaleFixtures {
        try await ScaleFixtureBox.shared.fixtures()
    }

    // MARK: - Paths

    private func waitForPathsSnapshot(
        _ core: FilesPluginCore,
        minimum: Int,
        timeout: TimeInterval = 15
    ) async throws -> [PluginRow] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let rows = try await core.search(query: "", isBound: true, limit: 2000)
            if rows.count >= minimum { return rows }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        return try await core.search(query: "", isBound: true, limit: 2000)
    }

    private func makeFilesCore(fixture: ScaleFixtures) throws -> FilesPluginCore {
        let cacheDir = fixture.root.appendingPathComponent("paths-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        return FilesPluginCore(
            configuration: FilesPluginConfiguration(
                id: "neo",
                kind: .any,
                scopeName: "scale",
                maxResults: 2000,
                freeform: false,
                maxEntries: 150_000,
                refreshInterval: 300,
                homeIndexingAllowed: true
            ),
            scope: Scope(roots: [fixture.filesDir.path], exclude: [], maxDepth: 4),
            cacheDirectory: cacheDir
        )
    }

    func testFilesPluginCoreOnThousandFiles() async throws {
        let fx = try await fixture()
        let core = try makeFilesCore(fixture: fx)

        let clock = ContinuousClock()
        let start = clock.now
        await core.prewarm()
        let items = try await waitForPathsSnapshot(core, minimum: 1000)
        let cold = elapsedMilliseconds(start.duration(to: clock.now))
        XCTAssertGreaterThanOrEqual(items.count, 1000)
        XCTAssertEqual(items.count, 1000)

        let (warmItems, warm) = try await timed {
            try await core.search(query: "", isBound: true, limit: 2000)
        }
        XCTAssertEqual(warmItems.count, 1000)

        let filtered = try await core.search(query: "scale-file-0999", isBound: true, limit: 20)
        XCTAssertEqual(filtered.first?.title, "scale-file-0999.txt")

        // The native walker and in-process ranker, no fd/fzf required.
        let entries = try await NativeEnumerator().enumerateEntries(
            scope: Scope(roots: [fx.filesDir.path], exclude: [], maxDepth: 4),
            kind: .any
        )
        XCTAssertEqual(entries.count, 1000)
        let (ranked, rankTime) = try await timed {
            try await RankingPathRanker().rank(entries: entries, query: "scale-file-0999", limit: 10, signals: PathRankingSignals())
        }
        XCTAssertTrue(ranked.contains { $0.hasSuffix("scale-file-0999.txt") })

        XCTAssertLessThan(cold, 10_000)
        XCTAssertLessThan(warm, 1_000)
        XCTAssertLessThan(rankTime, 5_000)
        report("paths (native+ranking)", entries: 1000, cold: cold, warm: warm, results: items.count)
        report("paths (native ranker)", entries: 1000, cold: rankTime, warm: nil, results: ranked.count)
    }

    /// Ranking a large synthetic snapshot must stay interactive. This is a
    /// loose budget: it catches accidental quadratic work, not micro-speed.
    func testPathRankerLargeSnapshotSpeed() async throws {
        var entries: [PathEntry] = []
        entries.reserveCapacity(50_000)
        for dir in 0..<500 {
            for file in 0..<100 {
                let path = "/Users/scale/dev/project-\(dir)/src/module-\(file)/scale-file-\(dir)-\(file).swift"
                entries.append(PathEntry(path: path, isDirectory: false))
            }
        }
        let ranker = RankingPathRanker()
        let (prepared, prepareMs) = try await timed {
            ranker.prepare(entries)
        }
        let (ranked, elapsed) = try await timed {
            try await ranker.rank(
                prepared: prepared,
                query: "scale-file-499-99",
                limit: 20,
                signals: PathRankingSignals()
            )
        }
        XCTAssertEqual(ranked.first?.hasSuffix("scale-file-499-99.swift"), true)
        XCTAssertLessThan(elapsed, 3_000, "50k-entry query took \(elapsed) ms")
        report("paths (native ranker 50k query)", entries: entries.count, cold: elapsed, warm: nil, results: ranked.count)
        XCTAssertLessThan(prepareMs, 10_000, "one-time snapshot preparation took \(prepareMs) ms")
    }

    // MARK: - Clipboard

    func testClipboardProviderThousandRows() async throws {
        let fx = try await fixture()
        let provider = ClipboardProvider(store: fx.clipboardStore, bridge: ScaleBridge())
        let request = SearchRequest(text: "ScaleClip", limit: 5000, isBound: true)

        let (items, cold) = try await timed { try await provider.search(request) }
        XCTAssertEqual(items.count, 1000)
        let (warmItems, warm) = try await timed { try await provider.search(request) }
        XCTAssertEqual(warmItems.count, 1000)

        let empty = try await provider.search(SearchRequest(text: "", limit: 5000, isBound: true))
        XCTAssertEqual(empty.count, 500, "the clipboard browser caps an empty listing at 500 rows")
        let needle = try await provider.search(SearchRequest(text: "ScaleClip 0999", limit: 20, isBound: true))
        XCTAssertGreaterThanOrEqual(needle.count, 1)

        XCTAssertLessThan(cold, 5_000)
        XCTAssertLessThan(warm, 500)
        report("clip", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    // MARK: - Git

    func testGitProviderSixtyReposThousandDirtyFiles() async throws {
        guard ToolLocator.shared.path(for: "git") != nil else {
            throw XCTSkip("git is required for the git scale test")
        }
        let fx = try await fixture()
        let launcher = await MainActor.run { LauncherService() }
        let provider = GitProvider(
            launcher: launcher,
            bridge: ScaleBridge(),
            roots: [fx.gitRoot.path],
            maxRepos: 60
        )

        let (items, cold) = try await timed {
            try await provider.search(SearchRequest(text: "", limit: 5000, isBound: true))
        }
        XCTAssertEqual(items.count, 60)
        XCTAssertTrue(items.allSatisfy { $0.subtitle?.contains("17 changes") == true })
        XCTAssertGreaterThanOrEqual(fx.repoPaths.count * ScaleFixtures.dirtyPerRepo, 1000)

        let (warmItems, warm) = try await timed {
            try await provider.search(SearchRequest(text: "", limit: 5000, isBound: true))
        }
        XCTAssertEqual(warmItems.count, 60)

        let filtered = try await provider.search(SearchRequest(text: "repo-05", limit: 20, isBound: true))
        XCTAssertTrue(filtered.contains { $0.title == "repo-05" })
        let none = try await provider.search(SearchRequest(text: "zzzznomatch", limit: 20, isBound: true))
        XCTAssertTrue(none.isEmpty)

        // The maxRepos seam caps the listing without touching the default.
        let capped = GitProvider(
            launcher: launcher,
            bridge: ScaleBridge(),
            roots: [fx.gitRoot.path],
            maxRepos: 5
        )
        let cappedItems = try await capped.search(SearchRequest(text: "", limit: 5000, isBound: true))
        XCTAssertEqual(cappedItems.count, 5)

        XCTAssertLessThan(cold, 20_000)
        XCTAssertLessThan(warm, 500)
        report("git", entries: 1020, cold: cold, warm: warm, results: items.count)
    }

    // MARK: - GitHub

    func testGitHubProviderThousandRowJSON() async throws {
        let fx = try await fixture()
        let payload = fx.ghReposJSON
        let core = GitHubCore(
            run: { _, _, _ in
                try await Task.sleep(for: .milliseconds(150))
                return ProcessResult(status: 0, stdout: payload, stderr: Data())
            },
            resolveTool: { _ in "/usr/bin/gh" },
            cwd: { "/tmp/not-a-repo" },
            devxRoots: { [] },
            home: { "/Users/test" }
        )
        let (rows, cold) = try await timed { await core.search(kind: .repos, query: "") }
        XCTAssertEqual(rows.count, 1000)
        let (warmRows, warm) = try await timed { await core.search(kind: .repos, query: "") }
        XCTAssertEqual(warmRows.count, 1000)
        let filtered = await core.search(kind: .repos, query: "repo-0999")
        XCTAssertTrue(filtered.contains { $0.title == "repo-0999" })
        XCTAssertLessThan(filtered.count, 100, "local matching narrows the 1000-row listing")

        XCTAssertGreaterThanOrEqual(cold, 140)
        XCTAssertLessThan(warm, 100)
        report("gh (repo list)", entries: 1000, cold: cold, warm: warm, results: rows.count)
    }

    // MARK: - Atlas

    func testAtlasProviderThousandEntries() async throws {
        let fx = try await fixture()
        let bridge = ScaleBridge()
        let provider = AtlasProvider(
            bridge: bridge,
            stateFile: fx.atlasStateFile,
            previewDirectory: fx.atlasPreviewDir,
            home: fx.atlasHome.path,
            toolPath: { "/usr/bin/true" }
        )
        let request = SearchRequest(text: "", limit: 5000, isBound: true)
        let (items, cold) = try await timed { try await provider.search(request) }
        XCTAssertEqual(items.count, 100, "atlas renders at most 100 rows")
        let (warmItems, warm) = try await timed { try await provider.search(request) }
        XCTAssertEqual(warmItems.count, 100)
        let deep = try await provider.search(SearchRequest(text: "note-0999", limit: 20, isBound: true))
        XCTAssertEqual(deep.first?.title, "Note 0999")

        XCTAssertLessThan(cold, 5_000)
        XCTAssertLessThan(warm, 500)
        report("atlas", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    // MARK: - Emoji / themes / files

    func testEmojiProviderFullCatalog() async throws {
        let entries = EmojiCatalog.all.count
        XCTAssertGreaterThanOrEqual(entries, 1000)
        let provider = EmojiProvider()
        let (items, cold) = try await timed {
            try await provider.search(SearchRequest(text: "", limit: 5000, isBound: true))
        }
        XCTAssertEqual(items.count, entries)
        let (searched, warm) = try await timed {
            try await provider.search(SearchRequest(text: "dragon", limit: 20, isBound: true))
        }
        XCTAssertFalse(searched.isEmpty)
        XCTAssertLessThan(cold, 2_000)
        XCTAssertLessThan(warm, 1_000)
        report("emoji", entries: entries, cold: cold, warm: warm, results: items.count)
    }

    func testThemeCoreThousandThemes() async throws {
        let fx = try await fixture()
        let core = ThemeCore(themesDirectory: fx.themesDir, bundledThemesDirectory: nil)
        let (items, cold) = try await timed {
            await core.search(query: "", currentThemeID: nil, themingEnabled: false)
        }
        XCTAssertGreaterThanOrEqual(items.count, 1000)
        let (warmItems, warm) = try await timed {
            await core.search(query: "", currentThemeID: nil, themingEnabled: false)
        }
        XCTAssertEqual(warmItems.count, items.count)
        let filtered = await core.search(query: "Scale 0999", currentThemeID: nil, themingEnabled: false)
        XCTAssertTrue(filtered.contains { $0.title == "Scale 0999" })

        XCTAssertLessThan(cold, 10_000)
        XCTAssertLessThan(warm, 500)
        report("theme", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    func testBookmarkSnippetCommandProvidersThousandRows() async throws {
        let fx = try await fixture()
        let launcher = await MainActor.run { LauncherService() }
        let bridge = ScaleBridge()

        let bookmark = BookmarkProvider(fileURL: fx.bookmarksFile)
        let (bookmarks, bookmarkCold) = try await timed {
            try await bookmark.search(SearchRequest(text: "", limit: 5000, isBound: true))
        }
        XCTAssertEqual(bookmarks.count, 1000)
        let (_, bookmarkWarm) = try await timed {
            try await bookmark.search(SearchRequest(text: "", limit: 5000, isBound: true))
        }
        XCTAssertLessThan(bookmarkCold, 5_000)
        XCTAssertLessThan(bookmarkWarm, 1_000)
        report("bookmark", entries: 1000, cold: bookmarkCold, warm: bookmarkWarm, results: bookmarks.count)

        let snippet = SnippetsCore(fileURL: fx.snippetsFile)
        let (snippets, snippetCold) = try await timed {
            try await snippet.search(query: "", isBound: true, host: ScaleSnippetsHost())
        }
        XCTAssertEqual(snippets.count, 1000)
        let (_, snippetWarm) = try await timed {
            try await snippet.search(query: "", isBound: true, host: ScaleSnippetsHost())
        }
        XCTAssertLessThan(snippetCold, 5_000)
        XCTAssertLessThan(snippetWarm, 1_000)
        report("snip", entries: 1000, cold: snippetCold, warm: snippetWarm, results: snippets.count)

        let command = CommandProvider(launcher: launcher, bridge: bridge, fileURL: fx.commandsFile)
        let (commands, commandCold) = try await timed {
            try await command.search(SearchRequest(text: "", limit: 5000, isBound: true))
        }
        XCTAssertEqual(commands.count, 1000)
        let (_, commandWarm) = try await timed {
            try await command.search(SearchRequest(text: "", limit: 5000, isBound: true))
        }
        XCTAssertLessThan(commandCold, 5_000)
        XCTAssertLessThan(commandWarm, 1_000)
        report("cmd", entries: 1000, cold: commandCold, warm: commandWarm, results: commands.count)
    }

    // MARK: - External provider

    func testExternalProviderThousandRowsNDJSON() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/env"),
              ToolLocator.shared.path(for: "python3") != nil
                || FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else {
            throw XCTSkip("python3 is required for the external provider scale test")
        }
        let fx = try await fixture()
        let manifest = ProviderManifest(
            id: "scale-ext",
            name: "Scale External",
            trigger: "scale",
            engine: "command",
            command: ["/usr/bin/env", "python3", fx.externalScript.path],
            timeoutMs: 5_000,
            directory: fx.externalScript.deletingLastPathComponent()
        )
        let provider = ExternalProvider(manifest: manifest, host: ScaleBridge())
        let request = SearchRequest(text: "", limit: 5000, isBound: true)
        let (items, cold) = try await timed { try await provider.search(request) }
        XCTAssertEqual(items.count, 1000)
        let (warmItems, warm) = try await timed { try await provider.search(request) }
        XCTAssertEqual(warmItems.count, 1000)
        await provider.shutdown()

        XCTAssertLessThan(cold, 5_000)
        XCTAssertLessThan(warm, 1_000)
        report("external (NDJSON)", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    // MARK: - Apps / SSH / cheatsheets / screenshots

    func testAppsProviderThousandBundles() async throws {
        let fx = try await fixture()
        let launcher = await MainActor.run { LauncherService() }
        let index = AppIndex(roots: [fx.appsRoot.path])
        let provider = AppProvider(index: index, launcher: launcher, bridge: ScaleBridge())
        let request = SearchRequest(text: "", limit: 5000, isBound: true)
        let (items, cold) = try await timed { try await provider.search(request) }
        XCTAssertEqual(items.count, 1000)
        let (warmItems, warm) = try await timed { try await provider.search(request) }
        XCTAssertEqual(warmItems.count, 1000)
        let filtered = try await provider.search(SearchRequest(text: "Scale App 0999", limit: 20, isBound: true))
        XCTAssertEqual(filtered.first?.title, "Scale App 0999")

        XCTAssertLessThan(cold, 5_000)
        XCTAssertLessThan(warm, 500)
        report("apps", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    func testSSHProviderThousandHosts() async throws {
        let fx = try await fixture()
        let launcher = await MainActor.run { LauncherService() }
        let provider = SSHProvider(launcher: launcher, terminalApp: "kitty", configURL: fx.sshConfig)
        let request = SearchRequest(text: "", limit: 5000, isBound: true)
        let (items, cold) = try await timed { try await provider.search(request) }
        XCTAssertEqual(items.count, 1000)
        let (warmItems, warm) = try await timed { try await provider.search(request) }
        XCTAssertEqual(warmItems.count, 1000)
        let filtered = try await provider.search(SearchRequest(text: "host-0999", limit: 20, isBound: true))
        XCTAssertTrue(filtered.contains { $0.title == "host-0999" })
        let none = try await provider.search(SearchRequest(text: "zzzznomatch", limit: 20, isBound: true))
        XCTAssertTrue(none.isEmpty)

        XCTAssertLessThan(cold, 5_000)
        XCTAssertLessThan(warm, 500)
        report("ssh", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    func testCheatsheetProviderThousandFiles() async throws {
        let fx = try await fixture()
        let provider = CheatsheetProvider(
            config: CheatsheetConfig(folders: [fx.cheatsheetsDir.path], extensions: ["md"])
        )
        let request = SearchRequest(text: "", limit: 5000, isBound: true)
        let (items, cold) = try await timed { try await provider.search(request) }
        XCTAssertEqual(items.count, 80, "cheatsheets render at most 80 rows")
        let (warmItems, warm) = try await timed { try await provider.search(request) }
        XCTAssertEqual(warmItems.count, 80)
        let deep = try await provider.search(SearchRequest(text: "cheat-0999", limit: 20, isBound: true))
        XCTAssertEqual(deep.first?.title, "cheat-0999.md")

        XCTAssertLessThan(cold, 5_000)
        XCTAssertLessThan(warm, 500)
        report("cheat", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    func testShotsProviderThousandScreenshots() async throws {
        let fx = try await fixture()
        let service = await MainActor.run {
            var config = CaptureConfig()
            config.directory = fx.screenshotsDir.path
            config.gallery = "all"
            return CaptureService(config: config)
        }
        let provider = ShotsProvider(service: service, bridge: ScaleBridge())
        let request = SearchRequest(text: "", limit: 5000, isBound: true)
        let (items, cold) = try await timed { try await provider.search(request) }
        XCTAssertEqual(items.count, 60, "captures render at most 60 rows")
        let (warmItems, warm) = try await timed { try await provider.search(request) }
        XCTAssertEqual(warmItems.count, 60)
        let deep = try await provider.search(SearchRequest(text: "shot-0999", limit: 20, isBound: true))
        XCTAssertEqual(deep.first?.title, "shot-0999.png")

        XCTAssertLessThan(cold, 5_000)
        XCTAssertLessThan(warm, 500)
        report("shots", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    // MARK: - Shell-out providers with injected fakes

    func testPortProviderThousandListeners() async throws {
        let fx = try await fixture()
        let launcher = await MainActor.run { LauncherService() }
        let payload = Data(fx.lsofPayload.utf8)
        let provider = PortProvider(
            launcher: launcher,
            bridge: ScaleBridge(),
            run: { args, _, _ in
                if args.contains("-d") {
                    return ProcessResult(status: 0, stdout: Data(), stderr: Data())
                }
                try await Task.sleep(for: .milliseconds(150))
                return ProcessResult(status: 0, stdout: payload, stderr: Data())
            }
        )
        let request = SearchRequest(text: "", limit: 5000, isBound: true)
        let (items, cold) = try await timed { try await provider.search(request) }
        XCTAssertEqual(items.count, 1000)
        let (warmItems, warm) = try await timed { try await provider.search(request) }
        XCTAssertEqual(warmItems.count, 1000)
        let filtered = try await provider.search(SearchRequest(text: "3999", limit: 20, isBound: true))
        XCTAssertTrue(filtered.contains { $0.title == "localhost:3999" })

        XCTAssertGreaterThanOrEqual(cold, 140)
        XCTAssertLessThan(warm, 100)
        report("port", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    func testDockerProviderThousandContainers() async throws {
        let fx = try await fixture()
        let launcher = await MainActor.run { LauncherService() }
        let dockerPath = fx.fakeBin.appendingPathComponent("docker").path
        let provider = DockerProvider(
            launcher: launcher,
            terminalApp: "kitty",
            bridge: ScaleBridge(),
            resolveTool: { dockerPath }
        )
        let request = SearchRequest(text: "", limit: 5000, isBound: true)
        let (items, cold) = try await timed { try await provider.search(request) }
        XCTAssertEqual(items.count, 1000)
        let (warmItems, warm) = try await timed { try await provider.search(request) }
        XCTAssertEqual(warmItems.count, 1000)
        let filtered = try await provider.search(SearchRequest(text: "container-0999", limit: 20, isBound: true))
        XCTAssertTrue(filtered.contains { $0.title == "container-0999" })

        XCTAssertGreaterThanOrEqual(cold, 140)
        XCTAssertLessThan(warm, 100)
        report("docker", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    func testZellijProviderThousandSessions() async throws {
        let fx = try await fixture()
        let launcher = await MainActor.run { LauncherService() }
        try await withFakeBin(fx.fakeBin) {
            let provider = ZellijProvider(terminal: "kitty", launcher: launcher, bridge: ScaleBridge())
            let request = SearchRequest(text: "", limit: 5000, isBound: true)
            let (items, cold) = try await timed { try await provider.search(request) }
            XCTAssertEqual(items.count, 1002, "1000 sessions plus the Work and New rows")
            let (warmItems, warm) = try await timed { try await provider.search(request) }
            XCTAssertEqual(warmItems.count, 1002)
            let filtered = try await provider.search(SearchRequest(text: "scale-session-0999", limit: 20, isBound: true))
            XCTAssertTrue(filtered.contains { $0.title == "scale-session-0999" })

            XCTAssertGreaterThanOrEqual(cold, 140)
            XCTAssertLessThan(warm, 100)
            report("zj", entries: 1000, cold: cold, warm: warm, results: items.count)
        }
    }

    func testBitwardenProviderThousandItems() async throws {
        let fx = try await fixture()
        let bwPath = fx.fakeBin.appendingPathComponent("bw").path
        let vault = BitwardenVault(persistCache: false, session: "scale-session")
        let service = BitwardenService(
            vault: vault,
            environment: [:],
            resolveTool: { bwPath }
        )
        let host = ScaleBitwardenHost()
        let request = SearchRequest(text: "", limit: 5000, isBound: true, trigger: "bw")
        let (items, cold) = try await timed {
            await service.search(request, kind: .passwords, host: host)
        }
        XCTAssertEqual(items.count, 1000)
        let (warmItems, warm) = try await timed {
            await service.search(request, kind: .passwords, host: host)
        }
        XCTAssertEqual(warmItems.count, 1000)
        let filtered = await service.search(
            SearchRequest(text: "Scale Item 0999", limit: 20, isBound: true, trigger: "bw"),
            kind: .passwords,
            host: host
        )
        XCTAssertTrue(filtered.contains { $0.title == "Scale Item 0999" })

        XCTAssertGreaterThanOrEqual(cold, 140)
        XCTAssertLessThan(warm, 100)
        report("bw", entries: 1000, cold: cold, warm: warm, results: items.count)
    }

    func testProjectProviderThousandProjectsAndWorktrees() async throws {
        let fx = try await fixture()
        let launcher = await MainActor.run { LauncherService() }
        try await withFakeBin(fx.fakeBin) {
            let provider = ProjectProvider(launcher: launcher, bridge: ScaleBridge(), terminal: "kitty")
            let request = SearchRequest(text: "", limit: 5000, isBound: true)
            let (items, cold) = try await timed { try await provider.search(request) }
            XCTAssertEqual(items.count, 1002, "two action rows plus 1000 projects")
            let (warmItems, warm) = try await timed { try await provider.search(request) }
            XCTAssertEqual(warmItems.count, 1002)
            let filtered = try await provider.search(SearchRequest(text: "p0999", limit: 20, isBound: true))
            XCTAssertTrue(filtered.contains { $0.title == "p0999" })

            let stateValue = await ProjectProvider.gitState(path: fx.worktreeMain.path)
            let state = try XCTUnwrap(stateValue)
            XCTAssertEqual(state.worktrees.count, 1 + ScaleFixtures.worktreeCount)
            XCTAssertFalse(state.branch.isEmpty)

            XCTAssertGreaterThanOrEqual(cold, 140)
            XCTAssertLessThan(warm, 100)
            report("proj", entries: 1000, cold: cold, warm: warm, results: items.count)
        }
    }

    // MARK: - Registry-level budgets

    func testRegistryDeadlineAndBoundSearchBudgets() async throws {
        let fx = try await fixture()
        let launcher = await MainActor.run { LauncherService() }
        try await withFakeBin(fx.fakeBin) {
            let bridge = ScaleBridge()
            let filesCore = try makeFilesCore(fixture: fx)
            await filesCore.prewarm()
            _ = try await waitForPathsSnapshot(filesCore, minimum: 1000)
            let paths = FilesCoreScaleProvider(core: filesCore)

            let ghPayload = fx.ghReposJSON
            let lsofPayload = Data(fx.lsofPayload.utf8)
            let externalManifest = ProviderManifest(
                id: "scale-ext",
                name: "Scale External",
                trigger: "scale",
                engine: "command",
                command: ["/usr/bin/env", "python3", fx.externalScript.path],
                timeoutMs: 5_000,
                directory: fx.externalScript.deletingLastPathComponent()
            )

            // Scripts and caches are warmed once, matching a user who has
            // already opened each provider before typing.
            let git = GitProvider(launcher: launcher, bridge: bridge, roots: [fx.gitRoot.path], maxRepos: 60)
            let gitWarm = try await git.search(SearchRequest(text: "", limit: 5000, isBound: true))
            XCTAssertEqual(gitWarm.count, 60)

            let port = PortProvider(
                launcher: launcher,
                bridge: bridge,
                run: { args, _, _ in
                    if args.contains("-d") { return ProcessResult(status: 0, stdout: Data(), stderr: Data()) }
                    return ProcessResult(status: 0, stdout: lsofPayload, stderr: Data())
                }
            )
            let dockerPath = fx.fakeBin.appendingPathComponent("docker").path
            let docker = DockerProvider(
                launcher: launcher,
                terminalApp: "kitty",
                bridge: bridge,
                resolveTool: { dockerPath }
            )
            let gh = GitHubCoreScaleProvider(
                core: GitHubCore(
                    run: { _, _, _ in ProcessResult(status: 0, stdout: ghPayload, stderr: Data()) },
                    resolveTool: { _ in "/usr/bin/gh" },
                    cwd: { "/tmp/not-a-repo" },
                    devxRoots: { [] },
                    home: { "/Users/test" }
                ),
                kind: .repos
            )
            let zj = ZellijProvider(terminal: "kitty", launcher: launcher, bridge: bridge)
            let proj = ProjectProvider(launcher: launcher, bridge: bridge, terminal: "kitty")
            let external = ExternalProvider(manifest: externalManifest, host: bridge)
            let shotsService = await MainActor.run {
                var config = CaptureConfig()
                config.directory = fx.screenshotsDir.path
                config.gallery = "all"
                return CaptureService(config: config)
            }
            let providers: [any PaletteProvider] = [
                AppProvider(index: AppIndex(roots: [fx.appsRoot.path]), launcher: launcher, bridge: bridge),
                ClipboardProvider(store: fx.clipboardStore, bridge: bridge),
                git,
                gh,
                AtlasProvider(
                    bridge: bridge,
                    stateFile: fx.atlasStateFile,
                    previewDirectory: fx.atlasPreviewDir,
                    home: fx.atlasHome.path,
                    toolPath: { "/usr/bin/true" }
                ),
                EmojiProvider(),
                ThemeCoreScaleProvider(core: ThemeCore(themesDirectory: fx.themesDir, bundledThemesDirectory: nil)),
                BookmarkProvider(fileURL: fx.bookmarksFile),
                SnippetsCoreScaleProvider(core: SnippetsCore(fileURL: fx.snippetsFile)),
                CommandProvider(launcher: launcher, bridge: bridge, fileURL: fx.commandsFile),
                external,
                SSHProvider(launcher: launcher, terminalApp: "kitty", configURL: fx.sshConfig),
                CheatsheetProvider(config: CheatsheetConfig(folders: [fx.cheatsheetsDir.path], extensions: ["md"])),
                ShotsProvider(service: shotsService, bridge: bridge),
                port,
                docker,
                zj,
                proj,
                paths,
            ]
            // Warm every provider once (the fixture scripts sleep on the first
            // invocation; the second query must hit the cache).
            for provider in providers {
                _ = try await provider.search(SearchRequest(text: "", limit: 5000, isBound: true))
            }

            let ids = providers.map(\.descriptor.id)
            let registry = ProviderRegistry(
                providers: providers,
                prefix: "/",
                aliases: ["neo": ["neo", "neof"]],
                global: ids
            )

            // The 300 ms deadline is the contract: the search must come back
            // near it with the fastest providers' rows. On a loaded CI runner
            // several heavy 1000-row providers can lose the race; locally none
            // may time out.
            let onCI = ProcessInfo.processInfo.environment["CI"] != nil
            let (emptyResult, emptyMs) = await timed { await registry.search(raw: "") }
            if onCI {
                XCTAssertLessThan(emptyResult.timedOutProviders.count, ids.count / 2,
                                  "\(emptyResult.timedOutProviders)")
            } else {
                XCTAssertTrue(emptyResult.timedOutProviders.isEmpty, "\(emptyResult.timedOutProviders)")
            }
            XCTAssertGreaterThan(emptyResult.items.count, 0)
            let (textResult, textMs) = await timed { await registry.search(raw: "scale") }
            if onCI {
                XCTAssertLessThan(textResult.timedOutProviders.count, ids.count / 2,
                                  "\(textResult.timedOutProviders)")
            } else {
                XCTAssertTrue(textResult.timedOutProviders.isEmpty, "\(textResult.timedOutProviders)")
            }
            XCTAssertLessThan(emptyMs, 500, "global empty query must finish inside the 300 ms deadline (+scheduling slack)")
            XCTAssertLessThan(textMs, 500, "global text query must finish inside the 300 ms deadline (+scheduling slack)")
            print(String(format: "SCALE\tregistry-global\t-\t%.1f\t%.1f\t%d\tPASS",
                         emptyMs, textMs, emptyResult.items.count))

            let boundQueries: [(id: String, query: String)] = [
                ("clip", "/clip ScaleClip"),
                ("git", "/git"),
                ("ghr", "/ghr"),
                ("atlas", "/atlas"),
                ("emoji", "/emoji"),
                ("theme", "/theme"),
                ("bookmark", "/bookmark"),
                ("snip", "/snip"),
                ("cmd", "/cmd"),
                ("external", "/scale"),
                ("ssh", "/ssh"),
                ("cheat", "/cheat"),
                ("shots", "/shots"),
                ("port", "/port"),
                ("docker", "/docker"),
                ("zj", "/zj"),
                ("proj", "/proj"),
                ("paths", "/neo"),
            ]
            var slowest = 0.0
            for entry in boundQueries {
                let (result, ms) = await timed { await registry.search(raw: entry.query) }
                XCTAssertFalse(result.items.isEmpty, "\(entry.query) returned no rows")
                XCTAssertLessThan(ms, 10_000, "\(entry.query) exceeded the 10 s bound deadline")
                slowest = max(slowest, ms)
            }
            let (neoFiltered, neoMs) = await timed { await registry.search(raw: "/neof scale-file-0999") }
            XCTAssertTrue(neoFiltered.items.contains { $0.title == "scale-file-0999.txt" })
            slowest = max(slowest, neoMs)
            XCTAssertLessThan(slowest, 10_000)
            print(String(format: "SCALE\tregistry-bound-max\t-\t%.1f\t-\t-\tPASS", slowest))

            await external.shutdown()
        }
    }
}
