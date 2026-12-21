import SQLite3
import TOMLKit
import XCTest
import PaletteCore
@testable import PalettePlatform

final class AutoWallpaperTests: XCTestCase {
    private let files = ["a.png", "b.png", "c.png", "d.png", "e.png"]
    private let now = Date(timeIntervalSince1970: 1_000_000)

    // MARK: - Config

    func testConfigDefaultsAndRoundTrip() throws {
        let defaults = ThemingConfig()
        XCTAssertFalse(defaults.autoWallpaper)
        XCTAssertEqual(defaults.autoWallpaperInterval, 60)
        XCTAssertEqual(defaults.autoWallpaperOrder, .sequential)

        let config = ThemingConfig(
            enabled: true,
            source: .theme,
            autoWallpaper: true,
            autoWallpaperInterval: 45,
            autoWallpaperOrder: .shuffleEachCycle
        )
        let rendered = config.render()
        XCTAssertTrue(rendered.contains("source = \"wallpaper\""))
        XCTAssertTrue(rendered.contains("auto_wallpaper = true"))
        XCTAssertTrue(rendered.contains("auto_wallpaper_interval = 45"))
        XCTAssertTrue(rendered.contains("auto_wallpaper_order = \"shuffle_each_cycle\""))

        let table = try XCTUnwrap(try TOMLTable(string: rendered).table("theming"))
        let parsed = ThemingConfig.parse(table)
        XCTAssertTrue(parsed.autoWallpaper)
        XCTAssertEqual(parsed.source, .wallpaper)
        XCTAssertEqual(parsed.autoWallpaperInterval, 45)
        XCTAssertEqual(parsed.autoWallpaperOrder, .shuffleEachCycle)
    }

    func testConfigClampsAndDiagnosesInvalidRotationValues() throws {
        let low = try XCTUnwrap(try TOMLTable(string: """
        [theming]
        auto_wallpaper_interval = 2
        auto_wallpaper_order = "sideways"
        """).table("theming"))
        let parsedLow = ThemingConfig.parse(low)
        XCTAssertEqual(parsedLow.autoWallpaperInterval, 10)
        XCTAssertEqual(parsedLow.autoWallpaperOrder, .sequential)
        let diagnosticsLow = ThemingConfig.diagnostics(for: low)
        XCTAssertEqual(diagnosticsLow.count, 2)
        XCTAssertTrue(diagnosticsLow.contains { $0.message.contains("auto_wallpaper_interval") })
        XCTAssertTrue(diagnosticsLow.contains { $0.message.contains("sideways") })

        let high = try XCTUnwrap(try TOMLTable(string: """
        [theming]
        auto_wallpaper_interval = 9999
        """).table("theming"))
        XCTAssertEqual(ThemingConfig.parse(high).autoWallpaperInterval, 1440)
        XCTAssertTrue(ThemingConfig.diagnostics(for: high).contains {
            $0.message.contains("auto_wallpaper_interval")
        })

        let wrongType = try XCTUnwrap(try TOMLTable(string: """
        [theming]
        auto_wallpaper_interval = "hourly"
        """).table("theming"))
        XCTAssertEqual(ThemingConfig.parse(wrongType).autoWallpaperInterval, 60)
        XCTAssertTrue(ThemingConfig.diagnostics(for: wrongType).contains {
            $0.message.contains("not a number")
        })
    }

    func testAutoWallpaperForcesSourceToWallpaper() {
        let config = ThemingConfig(source: .theme, autoWallpaper: true)
        XCTAssertEqual(config.normalized().source, .wallpaper)
        let disabled = ThemingConfig(source: .theme, autoWallpaper: false)
        XCTAssertEqual(disabled.normalized().source, .theme)
    }

    // MARK: - Order planning

    func testSequentialOrderFollowsFolder() {
        XCTAssertEqual(AutoWallpaperPlanner.orderedFiles(files, mode: .sequential, seed: 7), files)
    }

    func testSeededShuffleIsDeterministic() {
        let first = AutoWallpaperPlanner.shuffled(files, seed: 42)
        let second = AutoWallpaperPlanner.shuffled(files, seed: 42)
        XCTAssertEqual(first, second)
        XCTAssertEqual(Set(first), Set(files))
        XCTAssertNotEqual(first, files)
        XCTAssertTrue([42, 43, 44].contains { seed in
            AutoWallpaperPlanner.shuffled(files, seed: seed) != AutoWallpaperPlanner.shuffled(files, seed: 42)
        })
    }

    func testFreshStateStartsAtCurrentFileOrBeforeTheFirst() {
        let state = AutoWallpaperPlanner.freshState(
            directory: "/walls",
            folder: files,
            mode: .sequential,
            seed: 1,
            currentFile: "c.png",
            now: now,
            intervalMinutes: 60
        )
        XCTAssertEqual(state.currentIndex, 2)
        XCTAssertEqual(state.currentFile, "c.png")
        XCTAssertEqual(state.nextDue, now.addingTimeInterval(3600))

        let start = AutoWallpaperPlanner.freshState(
            directory: "/walls",
            folder: files,
            mode: .sequential,
            seed: 1,
            currentFile: "other.png",
            now: now,
            intervalMinutes: 60
        )
        XCTAssertEqual(start.currentIndex, -1)
        XCTAssertNil(start.currentFile)
    }

    func testManualStateReseedsReshufflesAndResetsPositionAndTimer() {
        let state = AutoWallpaperPlanner.manualState(
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            seed: 99,
            manualFile: "d.png",
            now: now,
            intervalMinutes: 30
        )
        let expected = AutoWallpaperPlanner.shuffled(files, seed: 99)
        XCTAssertEqual(state.files, expected)
        XCTAssertEqual(state.seed, 99)
        XCTAssertEqual(state.currentFile, "d.png")
        XCTAssertEqual(state.currentIndex, expected.firstIndex(of: "d.png"))
        XCTAssertEqual(state.nextDue, now.addingTimeInterval(1800))

        let outside = AutoWallpaperPlanner.manualState(
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            seed: 99,
            manualFile: "external.png",
            now: now,
            intervalMinutes: 30
        )
        XCTAssertEqual(outside.currentIndex, -1)
        XCTAssertNil(outside.currentFile)
    }

    // MARK: - External desktop changes

    private func folderState(currentFile: String? = "a.png", seed: Int64 = 42) -> AutoWallpaperState {
        AutoWallpaperPlanner.freshState(
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            seed: seed,
            currentFile: currentFile,
            now: now,
            intervalMinutes: 60
        )
    }

    func testExternalDesktopStateInsideFolderChangedResetsManual() {
        let base = folderState()
        let next = AutoWallpaperPlanner.externalDesktopState(
            desktopURL: URL(fileURLWithPath: "/walls/d.png"),
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            state: base,
            lastIntendedPath: "/walls/a.png",
            newSeed: 43,
            now: now,
            intervalMinutes: 30
        )
        let expected = AutoWallpaperPlanner.shuffled(files, seed: 43)
        XCTAssertEqual(next?.directory, "/walls")
        XCTAssertEqual(next?.seed, 43)
        XCTAssertEqual(next?.files, expected)
        XCTAssertNotEqual(next?.files, base.files)
        XCTAssertEqual(next?.currentFile, "d.png")
        XCTAssertEqual(next?.currentIndex, expected.firstIndex(of: "d.png"))
        XCTAssertEqual(next?.nextDue, now.addingTimeInterval(1800))
    }

    func testExternalDesktopStateInsideFolderUnchangedReturnsNil() {
        let base = folderState()
        let next = AutoWallpaperPlanner.externalDesktopState(
            desktopURL: URL(fileURLWithPath: "/walls/a.png"),
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            state: base,
            lastIntendedPath: "/walls/a.png",
            newSeed: 43,
            now: now,
            intervalMinutes: 30
        )
        XCTAssertNil(next)
    }

    func testExternalDesktopStateOutsideFromFolderResetsToNoCurrent() {
        let base = folderState()
        let next = AutoWallpaperPlanner.externalDesktopState(
            desktopURL: URL(fileURLWithPath: "/elsewhere/x.png"),
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            state: base,
            lastIntendedPath: "/walls/a.png",
            newSeed: 43,
            now: now,
            intervalMinutes: 30
        )
        let expected = AutoWallpaperPlanner.shuffled(files, seed: 43)
        XCTAssertEqual(next?.seed, 43)
        XCTAssertEqual(next?.files, expected)
        XCTAssertNotEqual(next?.files, base.files)
        XCTAssertEqual(next?.currentIndex, -1)
        XCTAssertNil(next?.currentFile)
        XCTAssertEqual(next?.nextDue, now.addingTimeInterval(1800))
    }

    func testExternalDesktopStateOutsideUnchangedAfterExternalReturnsNil() {
        let state = folderState(currentFile: nil, seed: 43)
        let next = AutoWallpaperPlanner.externalDesktopState(
            desktopURL: URL(fileURLWithPath: "/elsewhere/x.png"),
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            state: state,
            lastIntendedPath: "/elsewhere/x.png",
            newSeed: 44,
            now: now,
            intervalMinutes: 30
        )
        XCTAssertNil(next)
    }

    func testExternalDesktopStateExternalAToBResetsAgain() {
        let state = folderState(currentFile: nil, seed: 43)
        let next = AutoWallpaperPlanner.externalDesktopState(
            desktopURL: URL(fileURLWithPath: "/elsewhere/b.png"),
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            state: state,
            lastIntendedPath: "/elsewhere/a.png",
            newSeed: 44,
            now: now,
            intervalMinutes: 30
        )
        let expected = AutoWallpaperPlanner.shuffled(files, seed: 44)
        XCTAssertEqual(next?.seed, 44)
        XCTAssertEqual(next?.files, expected)
        XCTAssertNotEqual(next?.files, state.files)
        XCTAssertEqual(next?.currentIndex, -1)
        XCTAssertEqual(next?.nextDue, now.addingTimeInterval(1800))
    }

    func testExternalDesktopStateStandardizesPathsAndIgnoresMissingURL() {
        let base = folderState()
        let inside = AutoWallpaperPlanner.externalDesktopState(
            desktopURL: URL(fileURLWithPath: "/walls/../walls/./c.png"),
            directory: "/walls/./",
            folder: files,
            mode: .shuffled,
            state: base,
            lastIntendedPath: "/walls/./a.png",
            newSeed: 43,
            now: now,
            intervalMinutes: 30
        )
        XCTAssertEqual(inside?.currentFile, "c.png")

        let sameInside = AutoWallpaperPlanner.externalDesktopState(
            desktopURL: URL(fileURLWithPath: "/walls/./a.png"),
            directory: "/walls/../walls",
            folder: files,
            mode: .shuffled,
            state: base,
            lastIntendedPath: "/walls/a.png",
            newSeed: 43,
            now: now,
            intervalMinutes: 30
        )
        XCTAssertNil(sameInside)

        let external = folderState(currentFile: nil, seed: 43)
        let unchangedOutside = AutoWallpaperPlanner.externalDesktopState(
            desktopURL: URL(fileURLWithPath: "/elsewhere/./x.png"),
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            state: external,
            lastIntendedPath: "/elsewhere/sub/../x.png",
            newSeed: 44,
            now: now,
            intervalMinutes: 30
        )
        XCTAssertNil(unchangedOutside)

        let missing = AutoWallpaperPlanner.externalDesktopState(
            desktopURL: nil,
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            state: base,
            lastIntendedPath: "/walls/a.png",
            newSeed: 43,
            now: now,
            intervalMinutes: 30
        )
        XCTAssertNil(missing)
    }

    // MARK: - Reconciliation

    func testReconciliationAppendsNewFilesAndDropsDeletedOnes() {
        var state = AutoWallpaperPlanner.freshState(
            directory: "/walls",
            folder: ["a.png", "b.png", "c.png"],
            mode: .sequential,
            seed: 1,
            currentFile: "b.png",
            now: now,
            intervalMinutes: 60
        )
        state = AutoWallpaperPlanner.reconciled(state: state, folder: ["a.png", "c.png", "d.png"])
        XCTAssertEqual(state.files, ["a.png", "c.png", "d.png"])
        XCTAssertEqual(state.currentFile, "c.png", "deleted current advances to the next file")
    }

    func testReconciliationWhenLastCurrentIsDeletedWrapsToFirst() {
        var state = AutoWallpaperPlanner.freshState(
            directory: "/walls",
            folder: ["a.png", "b.png", "c.png"],
            mode: .sequential,
            seed: 1,
            currentFile: "c.png",
            now: now,
            intervalMinutes: 60
        )
        state = AutoWallpaperPlanner.reconciled(state: state, folder: ["a.png", "b.png", "d.png"])
        XCTAssertEqual(state.files, ["a.png", "b.png", "d.png"])
        XCTAssertEqual(state.currentFile, "a.png")
    }

    func testReconciliationKeepsSeedOrderAndNextDue() {
        let original = AutoWallpaperPlanner.freshState(
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            seed: 17,
            now: now,
            intervalMinutes: 60
        )
        let reconciled = AutoWallpaperPlanner.reconciled(state: original, folder: files + ["f.png"])
        XCTAssertEqual(reconciled.seed, 17)
        XCTAssertEqual(reconciled.files, original.files + ["f.png"])
        XCTAssertEqual(reconciled.nextDue, original.nextDue)
    }

    // MARK: - Scheduler math

    func testAdvanceSequentialAdvancesAndWraps() {
        var state = AutoWallpaperPlanner.freshState(
            directory: "/walls",
            folder: files,
            mode: .sequential,
            seed: 1,
            currentFile: "a.png",
            now: now,
            intervalMinutes: 60
        )
        let later = now.addingTimeInterval(3600)
        let next = AutoWallpaperPlanner.advanced(state: state, newSeed: 5, now: later, intervalMinutes: 60)
        XCTAssertEqual(next.currentFile, "b.png")
        XCTAssertEqual(next.nextDue, later.addingTimeInterval(3600))

        state = AutoWallpaperState(
            directory: "/walls",
            mode: .sequential,
            seed: 1,
            files: files,
            currentIndex: files.count - 1,
            nextDue: now
        )
        let wrapped = AutoWallpaperPlanner.advanced(state: state, newSeed: 5, now: later, intervalMinutes: 60)
        XCTAssertEqual(wrapped.currentIndex, 0)
        XCTAssertEqual(wrapped.files, files, "sequential wrap keeps folder order")
        XCTAssertEqual(wrapped.seed, 1)
    }

    func testShuffleEachCycleReshufflesOnlyWhenWrapping() {
        let order = AutoWallpaperPlanner.shuffled(files, seed: 7)
        let state = AutoWallpaperState(
            directory: "/walls",
            mode: .shuffleEachCycle,
            seed: 7,
            files: order,
            currentIndex: order.count - 1,
            nextDue: now
        )
        let later = now.addingTimeInterval(600)
        let wrapped = AutoWallpaperPlanner.advanced(state: state, newSeed: 123, now: later, intervalMinutes: 10)
        XCTAssertEqual(wrapped.currentIndex, 0)
        XCTAssertEqual(wrapped.seed, 123)
        XCTAssertEqual(wrapped.files, AutoWallpaperPlanner.shuffled(order, seed: 123))

        let mid = AutoWallpaperState(
            directory: "/walls",
            mode: .shuffleEachCycle,
            seed: 7,
            files: order,
            currentIndex: 0,
            nextDue: now
        )
        let advanced = AutoWallpaperPlanner.advanced(state: mid, newSeed: 123, now: later, intervalMinutes: 10)
        XCTAssertEqual(advanced.seed, 7, "no reshuffle until the cycle wraps")
        XCTAssertEqual(advanced.files, order)
        XCTAssertEqual(advanced.currentIndex, 1)
    }

    func testShuffledOrderStaysFixedAcrossWrap() {
        let order = AutoWallpaperPlanner.shuffled(files, seed: 7)
        let state = AutoWallpaperState(
            directory: "/walls",
            mode: .shuffled,
            seed: 7,
            files: order,
            currentIndex: order.count - 1,
            nextDue: now
        )
        let wrapped = AutoWallpaperPlanner.advanced(
            state: state,
            newSeed: 999,
            now: now.addingTimeInterval(600),
            intervalMinutes: 10
        )
        XCTAssertEqual(wrapped.seed, 7)
        XCTAssertEqual(wrapped.files, order)
        XCTAssertEqual(wrapped.currentIndex, 0)
    }

    func testMissedDueTimeRotatesOnceAndRestartsFromNow() {
        let longAgo = now.addingTimeInterval(-10 * 24 * 3600)
        let state = AutoWallpaperState(
            directory: "/walls",
            mode: .sequential,
            seed: 1,
            files: files,
            currentIndex: 0,
            nextDue: longAgo
        )
        XCTAssertTrue(AutoWallpaperPlanner.isDue(state, now: now))
        let advanced = AutoWallpaperPlanner.advanced(
            state: state,
            newSeed: 3,
            now: now,
            intervalMinutes: 60
        )
        XCTAssertEqual(advanced.currentIndex, 1, "only one rotation, not days of catch-up")
        XCTAssertEqual(advanced.nextDue, now.addingTimeInterval(3600))
        XCTAssertFalse(AutoWallpaperPlanner.isDue(advanced, now: now))
    }

    // MARK: - Persistence

    private func makeStoreRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-auto-wallpaper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func testRotationStateSurvivesStoreReopen() async throws {
        let root = try makeStoreRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("palette.sqlite").path
        let state = AutoWallpaperState(
            directory: "/walls",
            mode: .shuffleEachCycle,
            seed: 123456789,
            files: ["b.png", "a.png", "c.png"],
            currentIndex: 1,
            nextDue: Date(timeIntervalSince1970: 2_000_000)
        )
        do {
            let store = try PaletteStore(path: path, imagesDirectory: root.appendingPathComponent("images"))
            try await store.saveWallpaperRotation(state)
        }
        let reopened = try PaletteStore(path: path, imagesDirectory: root.appendingPathComponent("images"))
        let loaded = try await reopened.wallpaperRotation(directory: "/walls")
        XCTAssertEqual(loaded, state)
        let missing = try await reopened.wallpaperRotation(directory: "/other")
        XCTAssertNil(missing)
    }

    func testLegacyDatabaseMigratesAndGainsRotationTable() async throws {
        let root = try makeStoreRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("palette.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path.path, &db), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(
                db,
                "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT); INSERT INTO meta VALUES ('legacy', 'kept');",
                nil, nil, nil
            ),
            SQLITE_OK
        )
        sqlite3_close(db)

        let store = try PaletteStore(path: path.path, imagesDirectory: root.appendingPathComponent("images"))
        let legacy = try await store.metaValue("legacy")
        XCTAssertEqual(legacy, "kept")
        let state = AutoWallpaperPlanner.freshState(
            directory: "/walls",
            folder: files,
            mode: .shuffled,
            seed: 5,
            now: now,
            intervalMinutes: 10
        )
        try await store.saveWallpaperRotation(state)
        let loaded = try await store.wallpaperRotation(directory: "/walls")
        XCTAssertEqual(loaded, state)
    }
}
