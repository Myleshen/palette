import XCTest
import Foundation
import PaletteCore
import PalettePathEngine

final class PathRankingTests: XCTestCase {
    private func rank(
        _ paths: [String],
        query: String,
        limit: Int = 10,
        signals: PathRankingSignals = PathRankingSignals()
    ) async throws -> [String] {
        let entries = paths.map { path in
            PathEntry(path: path, isDirectory: signals.directories.contains(path))
        }
        return try await RankingPathRanker().rank(entries: entries, query: query, limit: limit, signals: signals)
    }

    func testMultiTermQueryMatchesPathSegments() async throws {
        let paths = [
            "/home/src/main.swift",
            "/home/src/other/main.swift",
            "/home/src/readme.md",
            "/home/deep/src/nested/main.swift",
        ]
        let ranked = try await rank(paths, query: "src main")
        XCTAssertEqual(ranked.first, "/home/src/main.swift", "shallower src/main wins")
        XCTAssertEqual(Set(ranked), Set(["/home/src/main.swift", "/home/src/other/main.swift", "/home/deep/src/nested/main.swift"]))
        XCTAssertFalse(ranked.contains("/home/src/readme.md"), "every term must match")
        let shallow = try XCTUnwrap(ranked.firstIndex(of: "/home/src/other/main.swift"))
        let deep = try XCTUnwrap(ranked.firstIndex(of: "/home/deep/src/nested/main.swift"))
        XCTAssertLessThan(shallow, deep, "depth penalty keeps the shallower path ahead")
    }

    func testFileNameMatchBeatsDirectoryOnlyMatch() async throws {
        let paths = ["/tmp/app/notes.txt", "/tmp/notes-app.txt"]
        let ranked = try await rank(paths, query: "app")
        XCTAssertEqual(ranked.first, "/tmp/notes-app.txt")
    }

    func testExactPrefixAndDepthOrdering() async throws {
        let ranked = try await rank(["/tmp/kitty.swift", "/tmp/kit", "/tmp/kitty"], query: "kitty")
        XCTAssertEqual(ranked.first, "/tmp/kitty", "exact file name wins")
        XCTAssertFalse(ranked.contains("/tmp/kit"))

        let depths = try await rank(["/tmp/a/b/c/kitty", "/tmp/kitty"], query: "kitty")
        XCTAssertEqual(depths, ["/tmp/kitty", "/tmp/a/b/c/kitty"], "equal matches prefer the shallower path")

        // Equal scores tie-break deterministically by depth then path bytes.
        let tied = try await rank(["/tmp/b/x.txt", "/tmp/a/x.txt"], query: "x")
        XCTAssertEqual(tied, ["/tmp/a/x.txt", "/tmp/b/x.txt"])
        let repeated = try await rank(["/tmp/b/x.txt", "/tmp/a/x.txt"], query: "x")
        XCTAssertEqual(repeated, tied)
    }

    func testEmptyQueryIsShallowFirstWithRecentSelectionsFirst() async throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let paths = ["/tmp/a/deep/file.txt", "/tmp/top.txt", "/tmp/mid/other.txt"]
        let plain = try await rank(paths, query: "", signals: PathRankingSignals(now: now))
        XCTAssertEqual(plain, ["/tmp/top.txt", "/tmp/mid/other.txt", "/tmp/a/deep/file.txt"], "shallowest breadth order")

        let used = try await rank(
            paths,
            query: "",
            signals: PathRankingSignals(
                usage: ["/tmp/a/deep/file.txt": PathUsage(uses: 5, lastUsed: now)],
                now: now
            )
        )
        XCTAssertEqual(used.first, "/tmp/a/deep/file.txt", "recently opened file leads the empty list")
        XCTAssertEqual(Set(used), Set(paths))
    }

    func testFrecencyBoostUsesLogFrequencyAndRecencyTiers() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let freshOnce = PathUsage(uses: 1, lastUsed: now).boost(now: now)
        let freshOften = PathUsage(uses: 7, lastUsed: now).boost(now: now)
        let weekOld = PathUsage(uses: 7, lastUsed: now.addingTimeInterval(-3 * 86_400)).boost(now: now)
        let monthOld = PathUsage(uses: 7, lastUsed: now.addingTimeInterval(-60 * 86_400)).boost(now: now)
        let never = PathUsage(uses: 0, lastUsed: now).boost(now: now)

        XCTAssertEqual(never, 0)
        XCTAssertGreaterThan(freshOften, freshOnce, "log2(uses+1) grows with uses")
        XCTAssertGreaterThan(freshOften, weekOld, "same uses: fresher ranks higher")
        XCTAssertGreaterThan(weekOld, monthOld, "same uses: older drops a recency tier")
        XCTAssertGreaterThan(freshOnce, monthOld, "a fresh single use beats a month-old frequent one")
        XCTAssertLessThanOrEqual(PathUsage(uses: 100_000, lastUsed: now).boost(now: now), 120,
                                 "frecency stays capped below a ranking band")
        XCTAssertEqual(freshOften, 12 * log2(8), accuracy: 0.0001)
    }

    func testFrecencyReordersEqualMatches() async throws {
        let now = Date(timeIntervalSince1970: 5_000_000)
        let paths = ["/tmp/a/notes.md", "/tmp/b/notes.md"]
        let signals = PathRankingSignals(
            usage: ["/tmp/b/notes.md": PathUsage(uses: 2, lastUsed: now)],
            now: now
        )
        let ranked = try await rank(paths, query: "notes", signals: signals)
        XCTAssertEqual(ranked, ["/tmp/b/notes.md", "/tmp/a/notes.md"])
    }

    func testDirectoryDeltaBreaksDirectoryAndFileTies() async throws {
        let dir = "/tmp/dir1/notes"
        let file = "/tmp/dir2/notes"
        let paths = [dir, file]
        let preferFile = try await rank(
            paths,
            query: "notes",
            signals: PathRankingSignals(directories: [dir], directoryScoreDelta: -12)
        )
        XCTAssertEqual(preferFile.first, file)
        let preferDir = try await rank(
            paths,
            query: "notes",
            signals: PathRankingSignals(directories: [dir], directoryScoreDelta: 12)
        )
        XCTAssertEqual(preferDir.first, dir)
    }

    func testCancelledRankingThrows() async throws {
        let paths = (0..<5000).map { "/tmp/dir\($0)/file\($0).txt" }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await RankingPathRanker().rank(
                entries: paths.map { PathEntry(path: $0, isDirectory: false) },
                query: "file",
                limit: 10,
                signals: PathRankingSignals()
            )
        }
        do {
            _ = try await task.value
            XCTFail("cancelled ranking should throw")
        } catch is CancellationError {
            // expected
        }
    }

    func testUsageStoreRoundTripAndPrune() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("palette-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PathUsageStore(directory: dir)
        XCTAssertTrue(store.load().isEmpty)

        let base = Date(timeIntervalSince1970: 10_000)
        var usage: [String: PathUsage] = [:]
        for index in 0..<(PathUsageStore.maxEntries + 5) {
            usage["/tmp/file-\(index)"] = PathUsage(uses: 1, lastUsed: base.addingTimeInterval(Double(index)))
        }
        store.save(usage)
        let loaded = store.load()
        XCTAssertEqual(loaded.count, PathUsageStore.maxEntries)
        XCTAssertNil(loaded["/tmp/file-0"], "oldest entry is pruned")
        XCTAssertNotNil(loaded["/tmp/file-\(PathUsageStore.maxEntries + 4)"])
    }

    func testChangeWatcherDebouncesFileSystemEvents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fired = expectation(description: "watcher fired")
        fired.assertForOverFulfill = false
        let watcher = try XCTUnwrap(PathChangeWatcher(paths: [root.path], latency: 0.05, debounce: 0.1) {
            fired.fulfill()
        })
        defer { watcher.stop() }
        // Give FSEvents a moment to register, then write from another process:
        // the watcher uses IgnoreSelf so its own process's writes are ignored.
        Thread.sleep(forTimeInterval: 0.15)
        for index in 0..<5 {
            let file = root.appendingPathComponent("f\(index).txt").path
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
            process.arguments = [file]
            try process.run()
            process.waitUntilExit()
        }
        wait(for: [fired], timeout: 5)
    }
}
