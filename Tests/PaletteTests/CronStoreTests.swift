import XCTest
@testable import PaletteCore
@testable import PalettePlatform

final class CronStoreTests: XCTestCase {
    private func makeStore() throws -> (PaletteStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-cron-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try PaletteStore(path: root.appendingPathComponent("palette.sqlite").path)
        return (store, root)
    }

    private func run(
        id: String = UUID().uuidString,
        scriptID: String = "one",
        startedAt: TimeInterval,
        exitCode: Int? = 0,
        signal: Int? = nil,
        spawnError: String? = nil,
        status: CronRunStatus = .success,
        output: String = "",
        truncated: Bool = false,
        trigger: CronRunTrigger = .scheduled
    ) -> CronRun {
        CronRun(
            id: id,
            scriptID: scriptID,
            scriptName: "Script \(scriptID)",
            startedAt: Date(timeIntervalSince1970: startedAt),
            finishedAt: Date(timeIntervalSince1970: startedAt + 2),
            exitCode: exitCode,
            signal: signal,
            spawnError: spawnError,
            status: status,
            output: output,
            truncated: truncated,
            trigger: trigger
        )
    }

    func testPruneKeepsNewestPerScript() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        for index in 1...5 {
            _ = try await store.insertCronRun(
                run(id: "a\(index)", scriptID: "a", startedAt: Double(index), output: "out-\(index)"),
                keep: 2
            )
        }
        // Another script's history is independent.
        _ = try await store.insertCronRun(run(id: "b1", scriptID: "b", startedAt: 10, output: "b-out"), keep: 2)
        _ = try await store.insertCronRun(run(id: "b2", scriptID: "b", startedAt: 11, output: "b-out-2"), keep: 2)

        let aRuns = try await store.cronRuns(scriptID: "a")
        XCTAssertEqual(aRuns.map(\.id), ["a5", "a4"])
        XCTAssertEqual(aRuns.map(\.output), ["out-5", "out-4"])
        let latestA = try await store.latestCronRun(scriptID: "a")
        XCTAssertEqual(latestA?.id, "a5")
        let bRuns = try await store.cronRuns(scriptID: "b")
        XCTAssertEqual(bRuns.map(\.id), ["b2", "b1"])

        // Insert without a keep leaves the existing rows alone.
        _ = try await store.insertCronRun(run(id: "a6", scriptID: "a", startedAt: 6, output: "out-6"))
        let allA = try await store.cronRuns(scriptID: "a")
        XCTAssertEqual(allA.count, 3)

        try await store.pruneCronRuns(scriptID: "a", keeping: 1)
        let pruned = try await store.cronRuns(scriptID: "a")
        XCTAssertEqual(pruned.map(\.id), ["a6"])
    }

    func testRunFieldsRoundTrip() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let failed = run(
            id: "failed-id",
            scriptID: "one",
            startedAt: 100,
            exitCode: 7,
            status: .failed,
            output: "line1\nline2\n",
            truncated: true,
            trigger: .manual
        )
        _ = try await store.insertCronRun(failed, keep: 5)
        let firstLatest = try await store.latestCronRun(scriptID: "one")
        let loaded = try XCTUnwrap(firstLatest)
        XCTAssertEqual(loaded, failed)

        let spawn = run(
            id: "spawn-id",
            scriptID: "two",
            startedAt: 200,
            exitCode: nil,
            spawnError: "Working directory does not exist",
            status: .spawnError
        )
        _ = try await store.insertCronRun(spawn, keep: 5)
        let spawnLatest = try await store.latestCronRun(scriptID: "two")
        let loadedSpawn = try XCTUnwrap(spawnLatest)
        XCTAssertEqual(loadedSpawn, spawn)

        let killed = run(
            id: "killed-id",
            scriptID: "three",
            startedAt: 300,
            exitCode: nil,
            signal: 9,
            status: .failed
        )
        _ = try await store.insertCronRun(killed, keep: 5)
        let killedLatest = try await store.latestCronRun(scriptID: "three")
        let loadedKilled = try XCTUnwrap(killedLatest)
        XCTAssertEqual(loadedKilled, killed)
        XCTAssertEqual(loadedKilled.statusText, "failed · signal 9")
    }

    func testStateRoundTripPruneAndDelete() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let slot = Date(timeIntervalSince1970: 1_000)
        let updated = Date(timeIntervalSince1970: 2_000)
        try await store.setCronLastSlot(
            scriptID: "one",
            slot: slot,
            schedule: "*/5 * * * *",
            enabled: false,
            at: updated
        )
        let fetchedState = try await store.cronState(scriptID: "one")
        let state = try XCTUnwrap(fetchedState)
        XCTAssertEqual(state.lastSlot, slot)
        XCTAssertEqual(state.schedule, "*/5 * * * *")
        XCTAssertFalse(state.enabled)
        XCTAssertEqual(state.updatedAt, updated)

        // Upsert keeps one row and updates fields.
        try await store.setCronLastSlot(
            scriptID: "one",
            slot: Date(timeIntervalSince1970: 3_000),
            schedule: "0 9 * * *",
            enabled: true,
            at: Date(timeIntervalSince1970: 4_000)
        )
        try await store.setCronLastSlot(scriptID: "two", slot: slot, schedule: "* * * * *", at: updated)
        let all = try await store.cronStates()
        XCTAssertEqual(Set(all.keys), ["one", "two"])
        XCTAssertEqual(all["one"]?.lastSlot, Date(timeIntervalSince1970: 3_000))
        XCTAssertEqual(all["one"]?.enabled, true)

        try await store.pruneCronState(keeping: ["two"])
        let pruned = try await store.cronStates()
        XCTAssertEqual(Set(pruned.keys), ["two"])

        _ = try await store.insertCronRun(run(id: "t1", scriptID: "two", startedAt: 1), keep: 5)
        try await store.deleteCronData(scriptID: "two")
        let noState = try await store.cronState(scriptID: "two")
        XCTAssertNil(noState)
        let noRuns = try await store.cronRuns(scriptID: "two")
        XCTAssertTrue(noRuns.isEmpty)
    }
}
