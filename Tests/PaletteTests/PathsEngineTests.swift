import XCTest
import Foundation
import PaletteCore
import PalettePathEngine
import PalettePluginSDK
import FilesPluginCore

final class PathsEngineTests: XCTestCase {
    // MARK: - Native enumerator

    func testNativeEnumeratorReadsTemporaryTree() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-paths-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        try manager.createDirectory(at: root.appendingPathComponent("Sources/Alpha"), withIntermediateDirectories: true)
        try manager.createDirectory(at: root.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try "let a = 1".write(to: root.appendingPathComponent("Sources/Alpha/App.swift"), atomically: true, encoding: .utf8)
        try "ignored".write(to: root.appendingPathComponent("node_modules/ignored.js"), atomically: true, encoding: .utf8)
        try "readme".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "hidden".write(to: root.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try manager.createDirectory(at: root.appendingPathComponent(".hidden-dir"), withIntermediateDirectories: true)
        try "inside".write(to: root.appendingPathComponent(".hidden-dir/secret.txt"), atomically: true, encoding: .utf8)

        let scope = Scope(roots: [root.path], exclude: ["node_modules"], maxDepth: 8)
        let entries = try await NativeEnumerator().enumerateEntries(scope: scope, kind: .any)
        let paths = entries.map(\.path)
        XCTAssertTrue(paths.contains { $0.hasSuffix("App.swift") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("README.md") })
        XCTAssertFalse(paths.contains { $0.contains("node_modules") })
        XCTAssertFalse(paths.contains { $0.hasSuffix(".env") }, "hidden files are skipped by default")
        XCTAssertFalse(paths.contains { $0.contains(".hidden-dir") }, "hidden directories are not walked")
        let app = try XCTUnwrap(entries.first { $0.path.hasSuffix("App.swift") })
        XCTAssertFalse(app.isDirectory)
        let alpha = try XCTUnwrap(entries.first { $0.path.hasSuffix("Alpha") })
        XCTAssertTrue(alpha.isDirectory)

        // include_hidden opts hidden files and folders back in.
        let hiddenScope = Scope(roots: [root.path], exclude: ["node_modules"], includeHidden: true, maxDepth: 8)
        let hiddenPaths = try await NativeEnumerator().enumerate(scope: hiddenScope, kind: .any)
        XCTAssertTrue(hiddenPaths.contains { $0.hasSuffix(".env") })
        XCTAssertTrue(hiddenPaths.contains { $0.hasSuffix("secret.txt") })
    }

    func testNativeEnumeratorFiltersKindsAndSkipsSymlinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-kinds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("palette-outside-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: outside) }
        try manager.createDirectory(at: root.appendingPathComponent("Dir/Sub"), withIntermediateDirectories: true)
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)
        try "x".write(to: root.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: outside.appendingPathComponent("outside.txt"), atomically: true, encoding: .utf8)
        try manager.createSymbolicLink(atPath: root.appendingPathComponent("link-dir").path, withDestinationPath: outside.path)
        try manager.createSymbolicLink(atPath: root.appendingPathComponent("link-file").path, withDestinationPath: root.appendingPathComponent("file.txt").path)
        try manager.createSymbolicLink(atPath: root.appendingPathComponent("broken").path, withDestinationPath: root.appendingPathComponent("missing.txt").path)

        let scope = Scope(roots: [root.path], exclude: [], maxDepth: 8)
        let directories = try await NativeEnumerator().enumerate(scope: scope, kind: .directories)
        XCTAssertTrue(directories.contains { $0.hasSuffix("/Dir") })
        XCTAssertTrue(directories.contains { $0.hasSuffix("/Sub") })
        XCTAssertFalse(directories.contains { $0.hasSuffix("link-dir") }, "directory symlinks are not walked or emitted for directories-only")
        XCTAssertFalse(directories.contains { $0.hasSuffix("file.txt") })

        let files = try await NativeEnumerator().enumerate(scope: scope, kind: .files)
        XCTAssertTrue(files.contains { $0.hasSuffix("file.txt") })
        XCTAssertFalse(files.contains { $0.hasSuffix("link-file") })
        XCTAssertFalse(files.contains { $0.hasSuffix("broken") })
        XCTAssertFalse(files.contains { $0.contains("outside.txt") }, "a symlinked folder must not be followed")

        let any = try await NativeEnumerator().enumerateEntries(scope: scope, kind: .any)
        XCTAssertFalse(any.contains { $0.path.contains("outside.txt") })
        XCTAssertFalse(any.contains { $0.path.hasSuffix("broken") }, "broken symlinks are dropped")
        let linkDir = try XCTUnwrap(any.first { $0.path.hasSuffix("link-dir") })
        XCTAssertTrue(linkDir.isDirectory, "a valid symlink to a folder appears as one entry, not traversed")
        let linkFile = try XCTUnwrap(any.first { $0.path.hasSuffix("link-file") })
        XCTAssertFalse(linkFile.isDirectory)
    }

    func testNativeEnumeratorRespectsGitignore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-gitignore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        try manager.createDirectory(at: root.appendingPathComponent("build"), withIntermediateDirectories: true)
        try manager.createDirectory(at: root.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try "build/\nignored.txt\n!keep.log\n*.tmp\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "nested/\n".write(to: root.appendingPathComponent("Sources/.gitignore"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("build/generated.swift"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("ignored.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("keep.log"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("scratch.tmp"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("Sources/main.swift"), atomically: true, encoding: .utf8)
        try manager.createDirectory(at: root.appendingPathComponent("Sources/nested"), withIntermediateDirectories: true)
        try "x".write(to: root.appendingPathComponent("Sources/nested/deep.swift"), atomically: true, encoding: .utf8)

        // Default scope does not read .gitignore.
        let plain = try await NativeEnumerator().enumerate(
            scope: Scope(roots: [root.path], exclude: [], maxDepth: 8),
            kind: .any
        )
        XCTAssertTrue(plain.contains { $0.hasSuffix("ignored.txt") })
        XCTAssertTrue(plain.contains { $0.hasSuffix("generated.swift") })

        let scope = Scope(roots: [root.path], exclude: [], maxDepth: 8, respectGitignore: true)
        let entries = try await NativeEnumerator().enumerate(scope: scope, kind: .any)
        XCTAssertTrue(entries.contains { $0.hasSuffix("main.swift") })
        XCTAssertTrue(entries.contains { $0.hasSuffix("keep.log") }, "negation re-includes a file")
        XCTAssertFalse(entries.contains { $0.hasSuffix("ignored.txt") })
        XCTAssertFalse(entries.contains { $0.hasSuffix("scratch.tmp") })
        XCTAssertFalse(entries.contains { $0.contains("/build") }, "ignored directory is not descended")
        XCTAssertFalse(entries.contains { $0.hasSuffix("deep.swift") }, "nested .gitignore applies inside Sources")
    }

    func testNativeEnumeratorDepthLimitAndCap() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-depth-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("a/b/c/d"),
            withIntermediateDirectories: true
        )
        for depth in ["a", "a/b", "a/b/c", "a/b/c/d"] {
            try "x".write(to: root.appendingPathComponent(depth + "/file.txt"), atomically: true, encoding: .utf8)
        }
        let limited = try await NativeEnumerator().enumerate(
            scope: Scope(roots: [root.path], exclude: [], maxDepth: 3),
            kind: .files
        )
        let parents = Set(limited.map { (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent })
        XCTAssertEqual(parents, ["a", "b"])
        XCTAssertTrue(limited.allSatisfy { !$0.contains("/c/") })

        for index in 0..<30 {
            try "".write(to: root.appendingPathComponent("flat-\(index).txt"), atomically: true, encoding: .utf8)
        }
        let capped = try await NativeEnumerator().enumerateEntries(
            scope: Scope(roots: [root.path], exclude: [], maxDepth: 3),
            kind: .files,
            maxEntries: 10
        )
        XCTAssertEqual(capped.count, 10, "the walk must stop at the cap")
        XCTAssertTrue(capped.allSatisfy { !$0.isDirectory })
    }

    func testNativeEnumeratorCancellationTimeoutAndPermissions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-cancel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        try manager.createDirectory(at: root.appendingPathComponent("readable"), withIntermediateDirectories: true)
        try manager.createDirectory(at: root.appendingPathComponent("locked"), withIntermediateDirectories: true)
        try "x".write(to: root.appendingPathComponent("readable/ok.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("locked/secret.txt"), atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.appendingPathComponent("locked").path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("locked").path) }

        // Permission errors are skipped, not thrown.
        let scope = Scope(roots: [root.path], exclude: [], maxDepth: 4)
        let readable = try await NativeEnumerator().enumerate(scope: scope, kind: .files)
        XCTAssertTrue(readable.contains { $0.hasSuffix("ok.txt") })
        XCTAssertFalse(readable.contains { $0.hasSuffix("secret.txt") })

        // A pre-cancelled task throws CancellationError.
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await NativeEnumerator().walk(scope: scope, kind: .any, maxEntries: 100)
        }
        do {
            _ = try await task.value
            XCTFail("cancelled walk must throw")
        } catch is CancellationError {
            // expected
        }

        // Deadline: a zero timeout marks the walk partial before it collects.
        let partial = try await NativeEnumerator(timeout: 0).walk(scope: scope, kind: .any, maxEntries: 100)
        XCTAssertTrue(partial.partial, "a timed-out walk reports partial results")
        XCTAssertTrue(partial.entries.isEmpty)
    }

    func testDirectoryBrowseIsBreadthFirst() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-browse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        try manager.createDirectory(at: root.appendingPathComponent("Alpha/Deep"), withIntermediateDirectories: true)
        try manager.createDirectory(at: root.appendingPathComponent("Beta"), withIntermediateDirectories: true)
        try "x".write(to: root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)

        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-browse-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let core = FilesPluginCore(
            configuration: FilesPluginConfiguration(
                id: "browse", kind: .any,
                scopeName: "test", maxResults: 50, freeform: true
            ),
            scope: Scope(roots: [root.path], exclude: [], maxDepth: 8),
            cacheDirectory: cacheDir
        )
        let items = try await core.search(query: root.path + "/", isBound: true, limit: 50)
        let names = items.map(\.title)
        let alpha = try XCTUnwrap(names.firstIndex(of: "Alpha"))
        let deep = try XCTUnwrap(names.firstIndex(of: "Deep"))
        XCTAssertLessThan(alpha, deep, "Direct children must come before grandchildren")
        XCTAssertTrue(names.contains("Beta"))
        XCTAssertTrue(names.contains("note.txt"))
    }

    func testPathFilterRejectsPartialAndBrokenEntries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-filter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let good = root.appendingPathComponent("project")
        let bracket = root.appendingPathComponent("[")
        try manager.createDirectory(at: good, withIntermediateDirectories: true)
        try "".write(to: bracket, atomically: true, encoding: .utf8)
        let broken = root.appendingPathComponent("broken-link")
        try manager.createSymbolicLink(atPath: broken.path, withDestinationPath: root.appendingPathComponent("missing").path)

        XCTAssertTrue(PathFilter.isUsable(good.path, expected: .directories))
        XCTAssertFalse(PathFilter.isUsable(bracket.path, expected: .files))
        let flags = root.appendingPathComponent("[flags]")
        try "".write(to: flags, atomically: true, encoding: .utf8)
        XCTAssertFalse(PathFilter.isUsable(flags.path, expected: .files))
        XCTAssertFalse(PathFilter.isUsable(broken.path, expected: .files))
    }

    /// A home walk must never enter the iCloud/TCC folders that block in
    /// `open(2)`, even when the config lists its own excludes.
    func testHomeScopeExcludesStalledICloudFolders() {
        let home = NSHomeDirectory()
        let scope = Scope(roots: ["~"], exclude: [])
        for name in ["Desktop", "Documents", "Downloads", "Library", ".Trash", "CloudStorage", "Mobile Documents", "Containers"] {
            XCTAssertTrue(scope.exclude.contains(name), "\(name) must be excluded from a ~ walk")
            XCTAssertTrue(scope.fdExcludeBasenames.contains(name), "the walker must be told to skip \(name)")
        }
        XCTAssertFalse(scope.matcher.allows(path: home + "/Desktop/notes.md", isDirectory: false, root: home))
        XCTAssertFalse(scope.matcher.allows(path: home + "/Library/CloudStorage/iCloud Drive/x.md", isDirectory: false, root: home))
        XCTAssertTrue(scope.matcher.allows(path: home + "/dev/project/main.swift", isDirectory: false, root: home))

        // Naming the folder as the root is still an explicit opt-in.
        let explicit = Scope(roots: [home + "/Desktop"])
        XCTAssertTrue(explicit.matcher.allows(path: home + "/Desktop/notes.md", isDirectory: false, root: home + "/Desktop"))
        XCTAssertFalse(explicit.exclude.contains("Desktop"))
    }

    // MARK: - Cache, snapshot and refresh behaviour

    func testPartialWalkWithNoSnapshotIsUsed() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-partial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let enumerator = ScriptedEnumerator(results: [
            PathWalk(entries: [
                PathEntry(path: "/tmp/alpha.md", isDirectory: false),
                PathEntry(path: "/tmp/beta.md", isDirectory: false),
            ], partial: true),
        ])
        let core = await makeProbeCore(enumerator: enumerator, cacheDir: cacheDir)

        let items = try await itemsWhenIndexed(core)
        XCTAssertEqual(Set(items.map(\.title)), ["alpha.md", "beta.md"], "a timed-out walk still feeds the index")
    }

    func testPartialWalkKeepsTheFullerPreviousSnapshot() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-partial-keep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let enumerator = ScriptedEnumerator(results: [
            PathWalk(entries: [
                PathEntry(path: "/tmp/alpha.md", isDirectory: false),
                PathEntry(path: "/tmp/beta.md", isDirectory: false),
                PathEntry(path: "/tmp/gamma.md", isDirectory: false),
            ]),
            PathWalk(entries: [PathEntry(path: "/tmp/alpha.md", isDirectory: false)], partial: true),
        ])
        let core = await makeProbeCore(enumerator: enumerator, cacheDir: cacheDir, refreshInterval: 0)
        _ = try await itemsWhenIndexed(core, text: "alpha")
        // Zero TTL: this query starts the timed-out refresh.
        _ = try await core.search(query: "", isBound: true, limit: 10)
        try await waitUntil { await enumerator.walkCount() >= 2 }
        try await Task.sleep(nanoseconds: 50_000_000)

        let items = try await core.search(query: "", isBound: true, limit: 10)
        XCTAssertEqual(
            Set(items.map(\.title)),
            ["alpha.md", "beta.md", "gamma.md"],
            "a thinner partial walk must not shrink the index"
        )
    }

    func testDiskCacheRoundTripAndInvalidation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("palette-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = PathDiskCache(directory: directory)
        let entries = [
            PathEntry(path: "/tmp/project", isDirectory: true),
            PathEntry(path: "/tmp/notes.md", isDirectory: false),
        ]

        XCTAssertNil(cache.load(signature: "missing"))
        cache.save(entries, signature: "kind=any|roots=~")
        XCTAssertEqual(Set(cache.load(signature: "kind=any|roots=~") ?? []), Set(entries))
        // A different scope must not serve another scope's paths.
        XCTAssertNil(cache.load(signature: "kind=any|roots=~/dev"))
        // A file older than the max age is ignored, forcing a fresh walk.
        let stale = Date().addingTimeInterval(PathDiskCache.maxAge + 60)
        XCTAssertNil(cache.load(signature: "kind=any|roots=~", now: stale))
        // The snapshot is a single SQLite file under Paths/.
        let files = try FileManager.default.contentsOfDirectory(
            at: directory.appendingPathComponent("Paths"),
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files.first?.pathExtension, "sqlite")

        // Corrupt cache files are ignored, not thrown.
        try Data("not a database".utf8).write(to: files[0])
        XCTAssertNil(cache.load(signature: "kind=any|roots=~"))
    }

    func testSearchReusesDiskCacheAcrossInstances() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-reuse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let enumerator = CountingEnumerator(entries: [
            PathEntry(path: "/tmp/project", isDirectory: true),
            PathEntry(path: "/tmp/notes.md", isDirectory: false),
        ])

        // A fresh instance stands in for the next app launch / reload. The
        // first query on a cold cache returns the indexing row, so wait for the
        // background walk before checking the disk copy.
        let first = await makeProbeCore(enumerator: enumerator, cacheDir: cacheDir)
        let firstItems = try await itemsWhenIndexed(first)
        XCTAssertEqual(enumerator.walks, 1)
        XCTAssertEqual(Set(firstItems.map(\.title)), ["project", "notes.md"])

        let second = await makeProbeCore(enumerator: enumerator, cacheDir: cacheDir)
        let started = Date()
        let secondItems = try await second.search(query: "", isBound: true, limit: 10)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(Set(secondItems.map(\.title)), ["project", "notes.md"], "served from the disk cache, not a walk")
        XCTAssertLessThan(elapsed, 1.0, "the cached snapshot must not wait for a walk")

        // The disk copy is stale by design; it still refreshes in the background.
        try await waitUntil { enumerator.walks == 2 }
    }

    func testConcurrentSearchesShareOneWalk() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-dedupe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let enumerator = CountingEnumerator(entries: [PathEntry(path: "/tmp/project", isDirectory: true)])
        let core = await makeProbeCore(enumerator: enumerator, cacheDir: cacheDir)

        async let a = core.search(query: "", isBound: true, limit: 10)
        async let b = core.search(query: "proj", isBound: true, limit: 10)
        _ = try await (a, b)
        try await waitUntil { enumerator.walks == 1 }
        _ = try await core.search(query: "proj", isBound: true, limit: 10)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(enumerator.walks, 1, "Concurrent keystrokes must join one walk")
    }

    func testFirstQueryReturnsIndexingRowAndRefreshReplacesIt() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-first-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let gate = GateEnumerator(entries: [
            PathEntry(path: "/tmp/alpha.md", isDirectory: false),
        ])
        let updated = expectation(description: "index updated")
        let core = await makeProbeCore(enumerator: gate, cacheDir: cacheDir, onIndexUpdated: { updated.fulfill() })

        let started = Date()
        let first = try await core.search(query: "alpha", isBound: true, limit: 10)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5, "a cold query must not wait for the walk")
        XCTAssertEqual(first.map(\.title), ["Indexing files…"])

        await gate.release()
        await fulfillment(of: [updated], timeout: 5)
        let items = try await core.search(query: "alpha", isBound: true, limit: 10)
        XCTAssertEqual(items.map(\.title), ["alpha.md"], "the finished walk re-runs the query")
    }

    func testStaleSnapshotIsServedWithoutWaiting() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-stale-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let gate = GateEnumerator(entries: [
            PathEntry(path: "/tmp/alpha.md", isDirectory: false),
        ], open: true)
        // Zero TTL: every query is stale, so a refresh always starts.
        let core = await makeProbeCore(enumerator: gate, cacheDir: cacheDir, refreshInterval: 0)
        _ = try await itemsWhenIndexed(core, text: "alpha")
        await gate.close()

        let started = Date()
        let items = try await core.search(query: "alpha", isBound: true, limit: 10)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(items.map(\.title), ["alpha.md"], "the old snapshot is served while the refresh runs")
        XCTAssertLessThan(elapsed, 0.2, "a stale snapshot must not wait on the walk")
        try await waitUntil { await gate.walkCount() == 2 }
        await gate.release()
    }

    func testPrewarmStartsBackgroundWalk() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-prewarm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let enumerator = CountingEnumerator(entries: [
            PathEntry(path: "/tmp/alpha.md", isDirectory: false),
        ])
        let core = await makeProbeCore(enumerator: enumerator, cacheDir: cacheDir)
        await core.prewarm()
        try await waitUntil { enumerator.walks == 1 }
        let items = try await itemsWhenIndexed(core, text: "alpha")
        XCTAssertEqual(items.map(\.title), ["alpha.md"])
    }

    func testSelectionIsPersistedAndBoosted() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-frecency-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let a = "/tmp/a/notes.md"
        let b = "/tmp/b/notes.md"
        let enumerator = CountingEnumerator(entries: [
            PathEntry(path: a, isDirectory: false),
            PathEntry(path: b, isDirectory: false),
        ])
        let core = await makeProbeCore(enumerator: enumerator, cacheDir: cacheDir, ranker: RankingPathRanker())
        _ = try await itemsWhenIndexed(core)

        let before = try await core.search(query: "notes", isBound: true, limit: 10)
        XCTAssertEqual(before.map(\.id), [a, b], "path order breaks the initial tie")

        _ = try await core.invoke(actionID: "open", actionValue: nil, itemID: b)
        let store = PathUsageStore(directory: cacheDir)
        try await waitUntil { store.load()[b]?.uses == 1 }

        let after = try await core.search(query: "notes", isBound: true, limit: 10)
        XCTAssertEqual(after.map(\.id), [b, a], "the previously selected file moves ahead of an equal match")

        // A fresh core loads the usage from disk and still prefers b.
        let reloaded = await makeProbeCore(
            enumerator: CountingEnumerator(entries: [PathEntry(path: a, isDirectory: false), PathEntry(path: b, isDirectory: false)]),
            cacheDir: cacheDir,
            ranker: RankingPathRanker()
        )
        _ = try await itemsWhenIndexed(reloaded)
        let persisted = try await reloaded.search(query: "notes", isBound: true, limit: 10)
        XCTAssertEqual(persisted.map(\.id), [b, a])
    }

    // MARK: - Helpers

    private func itemsWhenIndexed(
        _ core: FilesPluginCore,
        text: String = "",
        limit: Int = 10,
        timeout: TimeInterval = 5
    ) async throws -> [PluginRow] {
        let deadline = Date().addingTimeInterval(timeout)
        var latest: [PluginRow] = []
        while Date() < deadline {
            latest = try await core.search(query: text, isBound: true, limit: limit)
            if !latest.contains(where: { $0.id.hasSuffix(":indexing") }) { return latest }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("index did not finish within \(timeout)s; last rows: \(latest.map(\.title))")
        return latest
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("condition not met within \(timeout)s")
    }

    private func makeProbeCore(
        enumerator: any PathEnumerating,
        cacheDir: URL,
        ranker: any FuzzyPathRanking = PrefixRanker(),
        refreshInterval: TimeInterval = 300,
        onIndexUpdated: @escaping @Sendable () -> Void = {}
    ) async -> FilesPluginCore {
        return FilesPluginCore(
            configuration: FilesPluginConfiguration(
                id: "probe", kind: .any, scopeName: "probe",
                refreshInterval: refreshInterval
            ),
            scope: Scope(roots: ["/tmp"]),
            cacheDirectory: cacheDir,
            enumerator: enumerator,
            ranker: ranker,
            onIndexUpdated: onIndexUpdated
        )
    }
}

/// Blocks the walk until `release()`, so a test can observe the indexing row
/// and the stale snapshot while the refresh is in flight.
private actor GateEnumerator: PathEnumerating {
    private let entries: [PathEntry]
    private var open: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var walks = 0

    init(entries: [PathEntry], open: Bool = false) {
        self.entries = entries
        self.open = open
    }

    func release() {
        open = true
        let waiters = self.waiters
        self.waiters = []
        for waiter in waiters { waiter.resume() }
    }

    func close() {
        open = false
    }

    func walkCount() -> Int {
        walks
    }

    private func waitForRelease() async {
        guard !open else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func enumerate(scope: Scope, kind: PathKind) async throws -> [String] {
        entries.map(\.path)
    }

    func enumerateEntries(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> [PathEntry] {
        walks += 1
        await waitForRelease()
        return Array(entries.prefix(maxEntries))
    }
}

private final class CountingEnumerator: PathEnumerating, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let entries: [PathEntry]

    var walks: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    init(entries: [PathEntry]) {
        self.entries = entries
    }

    func enumerate(scope: Scope, kind: PathKind) async throws -> [String] {
        entries.map(\.path)
    }

    func enumerateEntries(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> [PathEntry] {
        lock.withLock { count += 1 }
        try await Task.sleep(nanoseconds: 50_000_000)
        return entries
    }
}

private struct PrefixRanker: FuzzyPathRanking {
    func rank(paths: [String], query: String, limit: Int) async throws -> [String] {
        Array(paths.prefix(limit))
    }
}

/// Returns the walks in order, so a test can follow a good build with a
/// timed-out one.
private actor ScriptedEnumerator: PathEnumerating {
    private let results: [PathWalk]
    private var walks = 0

    init(results: [PathWalk]) {
        self.results = results
    }

    func walkCount() -> Int { walks }

    func enumerate(scope: Scope, kind: PathKind) async throws -> [String] {
        results.first?.entries.map(\.path) ?? []
    }

    func walk(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> PathWalk {
        let index = min(walks, results.count - 1)
        walks += 1
        return results[index]
    }
}
